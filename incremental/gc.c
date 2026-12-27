// Incremental cycle collector (Perceus-style RC + Bacon & Rajan
// trial deletion) with the root buffer processed in slices under a per-step time budget.
//
// A step takes buffered roots in slices of CC_SLICE and runs MarkRoots / ScanRoots / CollectRoots on each
// slice (trial deletion is correct for any subset of the candidate roots). After each slice it checks the
// budget (ZGC_BUDGET_US, default 500 us); unprocessed roots stay buffered for the next step, which runs
// after CC_STEP_ROOTS more candidate roots. A garbage object that is still in the buffer (a later slice's
// root) is released but not freed: it is left black with count zero, exactly like rt_cc_dead, and its
// own slice frees it. Program exit and rt_gc_collect run all slices without a budget.
// Bound: one slice is atomic, so a slice whose roots reach a huge live graph can still exceed the budget;
// when the first slice of a step already does, the step finishes in one pass (as the default GC would),
// because every further slice would re-trace the same graph.
#include <stdint.h>
#include <stdlib.h>
#define RG_TRACE_GROW_HOOK cc_on_grow
#include "../common/regions.inc"
#include "../common/object.inc"
#define CC_CLAIM_SKIPS_BUFFERED 0   /* later slices' roots are claimed too; their own slice frees them */
#define CC_GENERATIONS 1
#include "../common/trial_deletion.inc"

#define CC_SLICE 64                       /* roots per atomic slice */
#define CC_STEP_ROOTS 2000                /* new roots before an unfinished step resumes */
#define CC_DEFAULT_BUDGET_US 500          /* ZGC_BUDGET_US default */

static PtrStack cc_roots;                 /* buffered possible roots (each has the buffered bit set) */
static size_t cc_trigger = CC_MIN_THRESHOLD;  /* buffer length that starts the next step (cc_threshold's start) */
static int cc_running;                    /* re-entrancy guard */
static int64_t cc_budget_ns = -1;         /* per-step budget, read lazily from ZGC_BUDGET_US */
static ZgcStats gc_stats;

static void collect_step(int full);

/* Generations (trial_deletion.inc), as in perceus/gc.c: a step is minor unless a major one is due. A minor
 * step's slices stop at old objects; a slice's old roots, and its live roots if it reached an old object,
 * stay buffered in cc_deferred for the next major step, which takes them with the new roots and goes
 * everywhere (in budgeted slices like any step). A major step is due when
 *   - as many roots are deferred as 1 / CC_MAJOR_TRACED_RATIO of the objects the last completed major step
 *     traced (CC_THRESHOLD at least), times cc_major_mult (doubles after an unproductive major step, up to
 *     CC_MAJOR_MULT_MAX; a productive one halves it: a major step that is productive on the young garbage it
 *     also takes would otherwise bring the next ones back at once to re-trace the old data, kt
 *     live_heap_churn: two more majors over its 200k list, each reclaiming < 1%), or
 *   - the tracing region has grown by 1 / CC_MAJOR_GROWTH_RATIO since the last major step (CC_MAJOR_GROWTH_MIN
 *     slabs at least; the pool checks before it takes a slab, RG_TRACE_GROW_HOOK).
 * cc_deferred is a bitmap set (common/page_set.inc), as in perceus/gc.c: about one bit per 8 bytes of the
 * deferred objects' memory instead of an 8-byte pointer each. A deferred root is buffered and in no root array.
 * rt_gc_collect runs major steps only. */
#define CC_MAJOR_TRACED_RATIO 4
#define CC_MAJOR_GROWTH_RATIO 2
#define CC_MAJOR_GROWTH_MIN 16     /* slabs: 1 MiB */
#define CC_MAJOR_MULT_MAX 4
/* Roots past the deferral limit before it is due. At CC_MAJOR_MULT_MAX = CC_MAJOR_TRACED_RATIO the limit is
 * what the last major step traced, and live-data churn that touches every old object defers about that
 * many roots (kt live_heap_churn: the 200k list): without headroom a few young roots more decided whether
 * another major step re-traced the list to reclaim < 1%. */
#define CC_MAJOR_HEADROOM CC_THRESHOLD
static size_t cc_major_mult = 1;
static PageSet cc_deferred = PAGE_SET_INIT;   /* buffered roots left to the next major step */
static size_t cc_major_traced;     /* objects the last completed major step traced */
static size_t cc_major_slabs;      /* rg_trace_slabs() after the last completed major step */
static int cc_force_major;         /* rt_gc_collect: every step is a major one */

static int grow_due(void) {
    size_t grown = rg_trace_slabs() - cc_major_slabs, at = cc_major_slabs / CC_MAJOR_GROWTH_RATIO;
    return grown >= (at > CC_MAJOR_GROWTH_MIN ? at : CC_MAJOR_GROWTH_MIN);
}
static int major_due(void) {
    if (cc_deferred.count == 0) return 0;
    size_t at = cc_major_traced / CC_MAJOR_TRACED_RATIO;
    return cc_deferred.count >= (at > CC_THRESHOLD ? at : CC_THRESHOLD) * cc_major_mult + CC_MAJOR_HEADROOM || grow_due();
}

/* Out of line: deferring is rare next to the roots a slice goes through. */
__attribute__((noinline)) static void defer_root(void *root) { ps_add(&cc_deferred, root); }

static void cc_on_grow(void) {
    if (!cc_running && !rt_rel_draining && cc_deferred.count && grow_due()) collect_step(0);
}

void rt_cc_possible_root(void *obj) {
    set_color(obj, PURPLE);
    if (is_buffered(obj)) return;
    set_buffered(obj);
    stack_push(&cc_roots, obj);
    if (cc_roots.len >= cc_trigger && !cc_running && !rt_rel_draining) collect_step(0);
}

/* Count reached zero and the children were released: free now, unless the root buffer still holds it. */
void rt_cc_dead(void *obj) {
    set_color(obj, BLACK);
    if (!is_buffered(obj)) vtab(obj)->freemem(obj);
}

/* MarkRoots for one slice. Keeps (moved to the front of `roots`) the roots that are still PURPLE with a
 * live count and mark-grays them; the old ones of a minor slice stay buffered where they are (deferred,
 * see collect_slice). Every other root leaves the buffer here (its entry becomes NULL): it was either
 * re-blackened by a later increment (still live, nothing to do) or died while buffered (BLACK, count 0),
 * in which case this is the moment it gets freed. Returns the number of roots kept. */
static size_t mark_roots(void **roots, size_t n) {
    size_t kept = 0;
    for (size_t i = 0; i < n; i++) {
        void *root = roots[i];
        if (color(root) == PURPLE && ref_count(root) > 0) {
            if (cc_minor && is_old(root)) continue;
            mark_gray(root);
            roots[i] = roots[kept];   /* a deferred root or NULL */
            roots[kept++] = root;
            continue;
        }
        roots[i] = NULL;
        clear_buffered(root);
        if (color(root) == BLACK && ref_count(root) == 0) vtab(root)->freemem(root);
    }
    return kept;
}

/* MarkRoots over the deferred roots of an unbounded major slice: the live purple ones stay in the set and are
 * mark-grayed; every other one leaves it and the buffer (freed if it died while buffered). */
static void mark_deferred(void) {
    PsCursor c = {0};
    for (void *root; (root = ps_next(&c, &cc_deferred));) {
        if (color(root) == PURPLE && ref_count(root) > 0) { mark_gray(root); continue; }
        ps_remove(&cc_deferred, root);
        clear_buffered(root);
        if (color(root) == BLACK && ref_count(root) == 0) vtab(root)->freemem(root);
    }
}

/* ScanRoots + CollectRoots over the kept roots, in the order of Bacon & Rajan: every root is scanned
 * before any root leaves the buffer, and only then is garbage collected from each root. A live root of a
 * minor slice that reached an old object stays buffered and deferred (ScanBlack made it old); the
 * entries of the others become NULL. */
/* With `with_set` (a major slice: nothing is deferred) the deferred roots mark_deferred kept take part too,
 * walked in place, and the set is empty afterwards. */
static void scan_and_collect_roots(void **roots, size_t kept, int with_set) {
    PsCursor c = {0};
    for (size_t i = 0; i < kept; i++) scan(roots[i]);
    if (with_set) for (void *r; (r = ps_next(&c, &cc_deferred));) scan(r);
    for (size_t i = 0; i < kept; i++) {
        void *root = roots[i];
        if (cc_hit_old && color(root) == BLACK) set_color(root, PURPLE);
        else clear_buffered(root);
    }
    c = (PsCursor){0};
    if (with_set) for (void *r; (r = ps_next(&c, &cc_deferred));) clear_buffered(r);
    for (size_t i = 0; i < kept; i++) {
        if (is_buffered(roots[i])) continue;
        collect_white(roots[i]);
        roots[i] = NULL;
    }
    if (!with_set) return;
    c = (PsCursor){0};
    for (void *r; (r = ps_next(&c, &cc_deferred));) collect_white(r);
    ps_clear(&cc_deferred);
}

/* Releases the acyclic children and untraced fields of everything CollectWhite found, then frees it. Garbage
 * that is still buffered (a root of a later slice) is left BLACK with count 0 and freed by that slice's
 * mark_roots. Returns the number of objects freed now. */
static size_t free_garbage(void) {
    release_acyclic_children();
    PsCursor c = {0};
    for (size_t i = 0; i < cc_garbage.len; i++) vtab(cc_garbage.items[i])->relo(cc_garbage.items[i]);
    for (void *g; (g = ps_next(&c, &cc_garbage_set));) vtab(g)->relo(g);
    size_t freed = 0;
    for (size_t i = 0; i < cc_garbage.len; i++) {
        void *obj = cc_garbage.items[i];
        if (is_buffered(obj)) continue;
        vtab(obj)->freemem(obj);
        freed++;
    }
    c = (PsCursor){0};
    for (void *g; (g = ps_next(&c, &cc_garbage_set));) {
        if (is_buffered(g)) continue;
        vtab(g)->freemem(g);
        freed++;
    }
    cc_garbage.len = 0;
    if (cc_garbage_set.len) ps_clear(&cc_garbage_set);
    return freed;
}

/* Full trial deletion over one slice roots[0..n) (all buffered, PURPLE or BLACK), plus every deferred root
 * with `with_set`. Returns objects freed. The deferred roots are left in roots[0..n) and every other entry
 * is NULL. */
static size_t collect_slice(void **roots, size_t n, int with_set) {
    cc_hit_old = 0;
    size_t kept = mark_roots(roots, n);
    if (with_set) mark_deferred();
    scan_and_collect_roots(roots, kept, with_set);
    buffer_lost();   /* before the garbage is freed: its releases may reach them */
    size_t freed = free_garbage();
    release_lost();
    return freed;
}

static int64_t budget_ns(void) {
    if (cc_budget_ns < 0) {
        const char *env = getenv("ZGC_BUDGET_US");
        cc_budget_ns = zgc_us_to_ns(env && *env ? atoll(env) : CC_DEFAULT_BUDGET_US);
    }
    return cc_budget_ns;
}

static inline size_t min_size(size_t a, size_t b) { return a < b ? a : b; }

/* Runs slices over the deferred roots (a major step) and roots[0..len), and returns how many of roots[0..len)
 * were processed. Bounded mode stops after the first slice that ends over budget, with one exception: if the
 * very first slice is already over budget, the cost is a large graph shared by the roots (re-traced by every
 * slice), so slicing would multiply work without shortening the pause; the step then takes all remaining
 * roots (with every deferred root, walked in place) as one slice, as does an unbounded step from the start.
 * A bounded major step slices the deferred roots first (they reach the old, large graphs, so the first slice
 * tells): a slice takes up to CC_SLICE of them out of the set, and the ones the step does not reach stay
 * there. The deferred roots of a minor slice go into the set. */
static size_t run_slices(void **roots, size_t len, int unbounded, int major, int64_t start, int64_t budget,
                         size_t *reclaimed) {
    size_t done = 0, slices = 0;
    void *taken[CC_SLICE];
    PsCursor c = {0};   /* nothing is added to the set during a major step */
    while (done < len || (major && cc_deferred.count)) {
        if (!unbounded && major && cc_deferred.count) {
            size_t n = 0;
            for (void *r; n < CC_SLICE && (r = ps_next(&c, &cc_deferred));) { ps_remove(&cc_deferred, r); taken[n++] = r; }
            *reclaimed += collect_slice(taken, n, 0);   /* a major slice defers nothing */
        } else {
            size_t n = unbounded ? len - done : min_size(len - done, CC_SLICE);
            *reclaimed += collect_slice(roots + done, n, unbounded && major);
            for (size_t i = done; i < done + n; i++) if (roots[i]) defer_root(roots[i]);
            done += n;
        }
        slices++;
        if (unbounded || rt_nanos() - start <= budget) continue;
        if (slices > 1) break;
        unbounded = 1;
    }
    return done;
}

/* Puts roots that a bounded step did not reach back into the (fresh) buffer; they keep the buffered bit.
 * A live root that an earlier slice scanned black leaves the buffer now, as its own slice would have done.
 * It must not stay: once the program drops it, a step started while its fields are being released would
 * take the black count-zero object for a dead one (mark_roots) and free it under the release. */
static void requeue_roots(void **roots, size_t from, size_t len) {
    for (size_t i = from; i < len; i++) {
        void *root = roots[i];
        if (color(root) == BLACK && ref_count(root) > 0) clear_buffered(root);
        else stack_push(&cc_roots, root);
    }
}

/* A partially completed major step may also have restored live roots in the
 * deferred bitmap. Apply the same buffer-membership rule as requeue_roots:
 * retain purple candidates and zero-count entries, not restored live roots. */
static void discard_restored_deferred_roots(void) {
    PsCursor c = {0};
    for (void *root; (root = ps_next(&c, &cc_deferred));) {
        if (color(root) == BLACK && ref_count(root) > 0) {
            ps_remove(&cc_deferred, root);
            clear_buffered(root);
        }
    }
}

/* Next trigger: an unfinished step resumes after CC_STEP_ROOTS more roots, otherwise the adaptive threshold. */
static void schedule_next_step(size_t roots_left) {
    cc_trigger = roots_left ? cc_roots.len + CC_STEP_ROOTS : cc_threshold;
}

/* One collector step: slices until the buffer (and in a major step the deferred set) is empty or (unless
 * `full`) the budget is spent. The buffer is detached first, so roots buffered while freeing garbage go to a
 * fresh buffer. */
static void collect_step(int full) {
    if (cc_running || (cc_roots.len == 0 && !(cc_deferred.count && (cc_force_major || major_due())))) return;
    cc_running = 1;
    int64_t budget = budget_ns();
    int64_t start = rt_nanos();
#ifdef RT_LEAKCHECK
    cc_runs++;
#endif
    int major = cc_force_major || major_due();
    PtrStack roots = cc_roots; cc_roots = (PtrStack){0};
    cc_minor = !major;
    size_t reclaimed = 0;
    cc_traced = 0;
    size_t done = run_slices(roots.items, roots.len, full, major, start, budget, &reclaimed);
    cc_minor = 0;
    requeue_roots(roots.items, done, roots.len);
    if (major && cc_deferred.count) discard_restored_deferred_roots();
    size_t left = roots.len - done + (major ? cc_deferred.count : 0);
    free(roots.items);
    if (!major) adapt_threshold(reclaimed);   /* the threshold paces minor steps */
    else if (left == 0) {
        cc_major_traced = cc_traced;
        cc_major_slabs = rg_trace_slabs();
        if (reclaimed * CC_PRODUCTIVE_RATIO >= cc_traced) cc_major_mult = cc_major_mult > 1 ? cc_major_mult / 2 : 1;
        else if (cc_major_mult < CC_MAJOR_MULT_MAX) cc_major_mult *= 2;
    }
    schedule_next_step(left);
    gc_stats.collections++;
    gc_stats.reclaimed += (int64_t)reclaimed;
    stats_add_pause(&gc_stats, rt_nanos() - start);
    cc_running = 0;
}

/* Runs until the buffers are empty: freeing garbage can buffer the roots of garbage it alone kept reachable. */
void rt_gc_collect(void) {
    if (cc_running) return;
    cc_force_major = 1;
    while (cc_roots.len || cc_deferred.count) collect_step(1);
    cc_force_major = 0;
}
const char *rt_gc_name(void) { return "incremental"; }
void rt_gc_stats(ZgcStats *out) { *out = gc_stats; }
