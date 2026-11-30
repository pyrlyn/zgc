// Original (pre-epoch default) KotlinX memory manager (zkotlinc --gc=perceus; was --gc=default before epoch became the default): Perceus-style reference counting (fast paths
// inlined by the code generator) + a synchronous trial-deletion cycle collector (Bacon & Rajan 2001)
// over the tracing region.
//
// Only objects of possibly cyclic classes (on a field cycle with a `var` field; vtable->cyclic != NULL)
// take part. A decrement to a non-zero count makes the object a possible root: generated code colors it
// PURPLE and calls rt_cc_possible_root, which buffers it once. When the buffer reaches the adaptive
// threshold, and at program exit, the collector runs MarkRoots / ScanRoots / CollectRoots over all
// buffered roots in one pause. Everything else (acyclic classes, lists, maps, builders) is plain RC.
// ArrayList/HashMap fields are traversed from their owner while it holds the only reference (architecture.md §5).
// Docs: compiler/gc/docs/architecture.md.
#include <stdint.h>
#include <stdlib.h>
#define RG_TRACE_GROW_HOOK cc_on_grow
#include "../common/regions.inc"
#include "../common/object.inc"
#define CC_CLAIM_SKIPS_BUFFERED 1
#define CC_GENERATIONS 1
#include "../common/trial_deletion.inc"

static PtrStack cc_roots;     /* buffered possible roots (each has the buffered bit set) */
static int cc_running;        /* re-entrancy guard: releases during a collection must not start another */
static int cc_force_major;    /* rt_gc_collect: every collection is a major one */
static KxGcStats gc_stats;

/* Generations (trial_deletion.inc). A collection is minor unless a major one is due: it takes the roots
 * buffered since the last one and stops at old objects. Its old roots, and its live roots if it reached
 * an old object (garbage may go through it), stay buffered in cc_deferred for the next major collection,
 * which takes them with the new roots and goes everywhere. A major collection is due when
 *   - as many roots are deferred as 1 / CC_MAJOR_TRACED_RATIO of the objects the last major one traced
 *     (CC_THRESHOLD at least), times cc_major_mult: a live structure behind the roots is traced once per
 *     that many roots, not at every threshold (kt big_live_churn: 36 collections each re-traced its
 *     2M-node list). A major collection that reclaimed less than 1 / CC_PRODUCTIVE_RATIO of what it
 *     traced doubles cc_major_mult, up to CC_MAJOR_MULT_MAX; a productive one resets it to 1. Or
 *   - the tracing region has grown by 1 / CC_MAJOR_GROWTH_RATIO since the last one (CC_MAJOR_GROWTH_MIN
 *     slabs at least): a decrement of a buffered object does not reach the collector, so garbage behind
 *     a deferred root shows only in the heap's growth. The pool checks before it takes a slab
 *     (RG_TRACE_GROW_HOOK). Without the pool (--leak-check, --alloc malloc) only the first rule applies.
 * cc_deferred is a bitmap set (common/page_set.inc: about one bit per 8 bytes of the deferred objects' memory,
 * not an 8-byte pointer each, which grew to 16 MiB on kt big_live_churn's 2M-node live list) that the major
 * collection walks in place: a deferred root is buffered and not in cc_roots, so it is in neither twice.
 * rt_gc_collect runs major collections only. */
#define CC_MAJOR_TRACED_RATIO 4
#define CC_MAJOR_GROWTH_RATIO 2
#define CC_MAJOR_GROWTH_MIN 16     /* slabs: 1 MiB */
#define CC_MAJOR_MULT_MAX 4
/* Roots past the deferral limit before it is due. At CC_MAJOR_MULT_MAX = CC_MAJOR_TRACED_RATIO the limit is
 * what the last major collection traced, and live-data churn that touches every old object defers about that
 * many roots (kt live_heap_churn: the 200k list): without headroom a few young roots more decided whether
 * another major collection re-traced the list to reclaim < 1%. */
#define CC_MAJOR_HEADROOM CC_THRESHOLD
static size_t cc_major_mult = 1;
static PageSet cc_deferred = PAGE_SET_INIT;   /* buffered roots left to the next major collection */
static size_t cc_major_traced;     /* objects the last major collection traced */
static size_t cc_major_slabs;      /* rg_trace_slabs() after the last major collection */

static int grow_due(void) {
    size_t grown = rg_trace_slabs() - cc_major_slabs, at = cc_major_slabs / CC_MAJOR_GROWTH_RATIO;
    return grown >= (at > CC_MAJOR_GROWTH_MIN ? at : CC_MAJOR_GROWTH_MIN);
}
static int major_due(void) {
    if (cc_deferred.count == 0) return 0;
    size_t at = cc_major_traced / CC_MAJOR_TRACED_RATIO;
    return cc_deferred.count >= (at > CC_THRESHOLD ? at : CC_THRESHOLD) * cc_major_mult + CC_MAJOR_HEADROOM || grow_due();
}

static void collect_cycles(void);

static void cc_on_grow(void) {
    if (!cc_running && !rt_rel_draining && cc_deferred.count && grow_due()) collect_cycles();
}

void rt_cc_possible_root(void *obj) {
    set_color(obj, PURPLE);
    if (is_buffered(obj)) return;
    set_buffered(obj);
    stack_push(&cc_roots, obj);
    if (cc_roots.len >= cc_threshold && !cc_running && !rt_rel_draining) collect_cycles();
}

/* Count reached zero and the children were released: free now, unless the root buffer still holds it
 * (then MarkRoots frees it when it takes it out of the buffer). */
void rt_cc_dead(void *obj) {
    set_color(obj, BLACK);
    if (!is_buffered(obj)) vtab(obj)->freemem(obj);
}

/* Out of line: deferring is rare next to the roots mark_roots and CollectRoots go through. */
__attribute__((noinline)) static void defer_root(void *root) { ps_add(&cc_deferred, root); }

/* MarkRoots: keep the roots that are still PURPLE with a live count and mark-gray them. Every other root
 * leaves the buffer; if it died while buffered (BLACK, count 0) it is freed here. Returns the kept count. */
static size_t mark_roots(void **roots, size_t n) {
    size_t kept = 0;
    for (size_t i = 0; i < n; i++) {
        void *root = roots[i];
        if (color(root) == PURPLE && ref_count(root) > 0) {
            if (cc_minor && is_old(root)) defer_root(root);   /* stays buffered */
            else { mark_gray(root); roots[kept++] = root; }
        } else {
            clear_buffered(root);
            if (color(root) == BLACK && ref_count(root) == 0) vtab(root)->freemem(root);
        }
    }
    return kept;
}

/* MarkRoots over the deferred roots of a major collection: the live purple ones stay in the set and are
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

/* Releases the acyclic children and untraced fields of all garbage, then frees it. Returns the number of
 * objects freed. */
static size_t free_garbage(void) {
    release_acyclic_children();
    PsCursor c = {0};
    for (size_t i = 0; i < cc_garbage.len; i++) vtab(cc_garbage.items[i])->relo(cc_garbage.items[i]);
    for (void *g; (g = ps_next(&c, &cc_garbage_set));) vtab(g)->relo(g);
    for (size_t i = 0; i < cc_garbage.len; i++) vtab(cc_garbage.items[i])->freemem(cc_garbage.items[i]);
    c = (PsCursor){0};
    for (void *g; (g = ps_next(&c, &cc_garbage_set));) vtab(g)->freemem(g);
    size_t freed = cc_garbage.len + cc_garbage_set.count;
    cc_garbage.len = 0;
    if (cc_garbage_set.len) ps_clear(&cc_garbage_set);
    return freed;
}

static void collect_cycles(void) {
    if (cc_running) return;
    int major = cc_force_major || major_due();
    if (cc_roots.len == 0 && !(major && cc_deferred.count)) return;
    cc_running = 1;
    int64_t start = rt_nanos();
#ifdef RT_LEAKCHECK
    cc_runs++;
#endif
    PtrStack roots = cc_roots; cc_roots = (PtrStack){0};   /* new possible roots go to a fresh buffer */
    cc_minor = !major;
    cc_hit_old = 0;
    cc_traced = 0;
    roots.len = mark_roots(roots.items, roots.len);
    /* A major collection also takes the deferred roots, walking the set in place (a minor one only adds to
     * it): mark_deferred leaves the live purple ones in it, and nothing is added until it is cleared. */
    if (major) mark_deferred();
    PsCursor c = {0};
    for (size_t i = 0; i < roots.len; i++) scan(roots.items[i]);    /* ScanRoots */
    if (major) for (void *r; (r = ps_next(&c, &cc_deferred));) scan(r);
    for (size_t i = 0; i < roots.len; i++) {                       /* CollectRoots */
        void *root = roots.items[i];
        /* A live root of a minor collection that reached an old object: deferred (ScanBlack made it old). */
        if (cc_hit_old && color(root) == BLACK) { set_color(root, PURPLE); defer_root(root); continue; }
        clear_buffered(root);
        collect_white(root);
    }
    if (major) {
        c = (PsCursor){0};
        for (void *r; (r = ps_next(&c, &cc_deferred));) { clear_buffered(r); collect_white(r); }
        ps_clear(&cc_deferred);   /* before the garbage, some of it deferred roots, is freed */
    }
    size_t reclaimed = free_garbage();
    release_lost();
    free(roots.items);
    if (major) {
        cc_major_traced = cc_traced;
        cc_major_slabs = rg_trace_slabs();
        if (reclaimed * CC_PRODUCTIVE_RATIO >= cc_traced) cc_major_mult = 1;
        else if (cc_major_mult < CC_MAJOR_MULT_MAX) cc_major_mult *= 2;
    }
    else adapt_threshold(reclaimed);   /* the threshold paces minor collections */
    cc_minor = 0;
    gc_stats.collections++;
    gc_stats.reclaimed += (int64_t)reclaimed;
    stats_add_pause(&gc_stats, rt_nanos() - start);
    cc_running = 0;
    if (cc_roots.len >= cc_threshold || major_due()) collect_cycles();   /* freeing garbage buffered new roots */
}

/* Runs until the buffers are empty: freeing garbage can buffer the roots of garbage it alone kept reachable. */
void rt_gc_collect(void) {
    if (cc_running) return;
    cc_force_major = 1;
    while (cc_roots.len || cc_deferred.count) collect_cycles();
    cc_force_major = 0;
}
const char *rt_gc_name(void) { return "perceus"; }
void rt_gc_stats(KxGcStats *out) { *out = gc_stats; }
