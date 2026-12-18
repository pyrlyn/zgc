// The three graph passes of Bacon & Rajan synchronous cycle collection ("trial deletion"), shared by
// the default and incremental implementations. Included after object.inc. The including file defines
// the root buffer and drives the passes:
//
//   MarkRoots    mark_gray(root)      subtract every internal reference: walk the subgraph reachable
//                                     from the root, coloring it GRAY and decrementing each child's count.
//   ScanRoots    scan(root)           a GRAY object whose count is still > 0 is referenced from outside
//                                     the subgraph: restore it and everything it reaches (scan_black);
//                                     a GRAY object at 0 becomes WHITE (garbage candidate).
//   CollectRoots collect_white(root)  move every WHITE object to `garbage` and its acyclic children to
//                                     `acyclic`.
//
// After CollectRoots the caller releases the acyclic children (release_acyclic_children) and the untraced
// fields of every garbage object (vtab->relo), and only then frees the garbage, because garbage objects may
// still point at each other. No reference is released during CollectRoots: a release can run generated
// code that frees a root of this collection, or buffers it, while the CollectRoots loop still reads it.
// Iterative (explicit stacks) so deep structures cannot overflow the C stack.

#ifndef CC_CLAIM_SKIPS_BUFFERED
#error "define CC_CLAIM_SKIPS_BUFFERED (0 or 1) before including trial_deletion.inc"
#endif

// Generations (CC_GENERATIONS 1, perceus and incremental): an object ScanBlack restored is old (OLD_BIT). A minor
// collection (cc_minor) stops at objects that were old when it started: MarkGray decrements the edge
// to one but does not go into it, ScanBlack restores that edge without going into it either. An old
// object then counts as referenced from outside, which only keeps more objects, so a minor collection
// frees nothing live; what it cannot see is garbage that goes through an old object, which the
// caller leaves to a major collection (cc_minor 0: the classic passes, over every root). The edges
// from minor garbage to old objects stay decremented, as in a major collection, but nothing has
// looked at those objects: they go on cc_lost; buffer_lost buffers the ones that still have references
// as possible roots before the garbage is freed, and release_lost frees the ones at zero.
#ifndef CC_GENERATIONS
#define CC_GENERATIONS 0
#endif
#define OLD_BIT (1ULL << 35)   /* restored by a collection (header bits 35-63 belong to the collector) */
#define LOST_BIT (1ULL << 36)  /* on cc_lost */
static int cc_minor;           /* the running collection stops at old objects */
static int cc_hit_old;         /* ... and has reached one */
static PtrStack cc_lost;       /* old objects minor garbage referenced */
static inline int is_old(void *obj) { return (*header(obj) & OLD_BIT) != 0; }
static inline int skips_old(void *obj) { return CC_GENERATIONS && cc_minor && is_old(obj); }
static inline void promote(void *obj) { if (CC_GENERATIONS) *header(obj) |= OLD_BIT; }

#include "page_set.inc"

/* The pass entry points below are called once per root from the root loops and again from the deferred-set
 * walks; with two callers LLVM left them out of line, and the call per root made every C incremental step
 * slower (kt cyclic_garbage: +30% pause time), so they are always inlined. */
#define CC_PASS static inline __attribute__((always_inline))

static PtrStack cc_work;      /* MarkGray / Scan / CollectWhite work list */
static PtrStack cc_blacken;   /* ScanBlack work list (separate: scan_black runs inside scan) */
/* Garbage found by CollectWhite, freed by the caller: the first CC_GARBAGE_STACK_MAX objects in cc_garbage,
 * the rest in cc_garbage_set (page_set.inc, about 1/64 of their memory). A stack is the faster of the two;
 * an unbounded one grew by doubling to 8 bytes per object on a big dying structure (the exit collection of
 * kt big_live_churn: a 16 MiB list, the old and the new block resident while realloc copied). */
#define CC_GARBAGE_STACK_MAX ((512u << 10) / sizeof(void *))
static PtrStack cc_garbage;
static PageSet cc_garbage_set = PAGE_SET_INIT;
static PtrStack cc_acyclic;   /* acyclic children of garbage, released after CollectRoots */
static size_t cc_traced;      /* objects visited by mark_gray in the current collection */

/* Claim before pushing: multiple incoming edges need one visit but one decrement per edge. */
static void mark_gray_claim(void *obj) {
    if (color(obj) == GRAY) return;
    set_color(obj, GRAY);
    stack_push(&cc_work, obj);
}
/* MarkGray child visitor: trial-delete every internal reference, even to a queued child. */
static void mark_gray_child(void *child) {
    if (!child || !is_cyclic(child)) return;
    (*header(child))--;
    if (skips_old(child)) { cc_hit_old = 1; return; }
    mark_gray_claim(child);
}
CC_PASS void mark_gray(void *root) {
    size_t traced = 0;
    mark_gray_claim(root);
    while (cc_work.len) {
        void *obj = stack_pop(&cc_work);
        CC_VISIT(obj);
        traced++;
        vtab(obj)->trav(obj, mark_gray_child);
    }
    cc_traced += traced;
}

/* ScanBlack child visitor: undo the trial deletion and restore the child. */
static void scan_black_child(void *child) {
    if (!child || !is_cyclic(child)) return;
    (*header(child))++;
    if (color(child) != BLACK && !skips_old(child)) { set_color(child, BLACK); promote(child); stack_push(&cc_blacken, child); }
}
static void scan_black(void *obj) {
    set_color(obj, BLACK);
    promote(obj);
    stack_push(&cc_blacken, obj);
    while (cc_blacken.len) { void *x = stack_pop(&cc_blacken); vtab(x)->trav(x, scan_black_child); }
}

/* WHITE also marks queued scan candidates. A positive count still restores the object when popped;
 * another candidate's ScanBlack may restore it sooner, in which case the queued entry is skipped. */
static void scan_claim(void *obj) {
    if (color(obj) != GRAY) return;
    set_color(obj, WHITE);
    stack_push(&cc_work, obj);
}
static void scan_child(void *child) { if (child && is_cyclic(child)) scan_claim(child); }
CC_PASS void scan(void *root) {
    scan_claim(root);
    while (cc_work.len) {
        void *obj = stack_pop(&cc_work);
        if (color(obj) != WHITE) continue;
        if (ref_count(obj) > 0) scan_black(obj);   /* externally referenced: live */
        else vtab(obj)->trav(obj, scan_child);
    }
}

/* Claims a WHITE object for collection by coloring it BLACK when pushed, so each garbage object is
 * collected exactly once. With CC_CLAIM_SKIPS_BUFFERED a buffered WHITE object is left alone (default
 * GC: it is a root of this same collection and will be claimed from there). The incremental GC claims
 * buffered objects too and lets their own slice free them. */
static int collect_white_claim(void *obj) {
    if (color(obj) != WHITE) return 0;
    if (CC_CLAIM_SKIPS_BUFFERED && is_buffered(obj)) return 0;
    set_color(obj, BLACK);
    stack_push(&cc_work, obj);
    return 1;
}
static void collect_white_child(void *child) {
    if (!child) return;
    if (!is_cyclic(child)) stack_push(&cc_acyclic, child);
    else if (!collect_white_claim(child) && skips_old(child) && !(*header(child) & LOST_BIT)) {
        *header(child) |= LOST_BIT;
        stack_push(&cc_lost, child);
    }
}
/* Out of line: the set is the rare case, and ps_add inlined into collect_white's loop costs every collection. */
__attribute__((noinline)) static void spill_garbage(void *obj) { ps_add(&cc_garbage_set, obj); }
static inline void push_garbage(void *obj) {
    if (cc_garbage.len == cc_garbage.cap && cc_garbage.cap >= CC_GARBAGE_STACK_MAX) spill_garbage(obj);
    else stack_push(&cc_garbage, obj);
}
CC_PASS void collect_white(void *root) {
    if (!collect_white_claim(root)) return;
    /* A list or map traversed here gives its elements up to the collector (runtime.c rt_list_trav), so the
     * garbage object's relo frees only its memory. */
    rt_trav_mode = RT_TRAV_RELEASE;
    while (cc_work.len) {
        void *obj = stack_pop(&cc_work);
        vtab(obj)->trav(obj, collect_white_child);
        push_garbage(obj); /* freed after all roots are processed: other garbage may still point here */
    }
    rt_trav_mode = RT_TRAV_SCAN;
}
/* Drops the garbage objects' references to acyclic children through the normal RC path. */
static void release_acyclic_children(void) {
    while (cc_acyclic.len) { void *child = stack_pop(&cc_acyclic); vtab(child)->rel(child); }
}
#if CC_GENERATIONS
/* Before the garbage of a minor collection is freed: an object of cc_lost that still has references is a
 * possible root, and buffered from here on. Freeing the garbage may release its last reference (an acyclic
 * child or an untraced field of the garbage that holds it too): a buffered object is then left to the
 * collector, where one that is not would be freed under this list, and release_lost would read its freed
 * header. The ones at zero stay on cc_lost for release_lost: nothing refers to them. */
static void buffer_lost(void) {
    size_t dead = 0;
    for (size_t i = 0; i < cc_lost.len; i++) {
        void *obj = cc_lost.items[i];
        *header(obj) &= ~LOST_BIT;
        if (ref_count(obj) == 0) cc_lost.items[dead++] = obj;
        else rt_cc_possible_root(obj);
    }
    cc_lost.len = dead;
}
/* After the garbage of a minor collection is freed: what buffer_lost left on cc_lost is at zero and released
 * through the normal RC path (it is old, so nothing of this collection points to it any more). A release may
 * reach the objects buffer_lost buffered: a buffered object is not freed under this list. One at zero is
 * reachable from none of them. */
static void release_lost(void) {
    for (size_t i = 0; i < cc_lost.len; i++) { void *obj = cc_lost.items[i]; (*header(obj))++; vtab(obj)->rel(obj); }
    cc_lost.len = 0;
}
#endif

/* Adaptive trigger. CC_THRESHOLD buffered roots start a collection. A collection whose trial deletion
 * traced far more objects than it reclaimed (the roots were live, e.g. relinked list nodes in a cache)
 * doubles the threshold, up to CC_MAX_THRESHOLD, so live structures are not re-traced every 10k
 * decrements. "Unproductive" = reclaimed < traced / CC_PRODUCTIVE_RATIO. A collection that reclaimed at
 * least traced / CC_SHRINK_RATIO halves the threshold; in between it stays. A reset to CC_THRESHOLD after
 * any productive collection re-traced a live structure behind the roots at 10k, 20k, 40k, ... roots until
 * the threshold was back (kt live_heap_churn: 0.53 s, 0.27 s halving).
 * Below CC_THRESHOLD: the threshold starts at CC_MIN_THRESHOLD and may halve down to it only after a
 * "pure" collection, one where at most 1 / CC_PURE_RATIO of what it traced was live; any other outcome
 * puts it back to CC_THRESHOLD at least. Every buffered root of short-lived cyclic garbage holds its
 * garbage until the collection, and the collection's garbage list holds one entry per object, so the
 * threshold bounds that memory (kt cyclic_garbage, 4 objects per root: 4.4 -> 2.8 MiB peak). Collections
 * that trace live data keep the CC_THRESHOLD floor (a 2500 floor for them: live_heap_churn +20% time). */
#define CC_THRESHOLD 10000
#define CC_MIN_THRESHOLD (CC_THRESHOLD / 4)
#define CC_MAX_THRESHOLD (1u << 18)
#define CC_PRODUCTIVE_RATIO 4
#define CC_SHRINK_RATIO 2
#define CC_PURE_RATIO 8
static size_t cc_threshold = CC_MIN_THRESHOLD;
static void adapt_threshold(size_t reclaimed) {
    /* Mostly garbage: at most 1/CC_PURE_RATIO of what was traced stayed live. Not written as
     * `live = traced > reclaimed ? traced - reclaimed : 0`: clang folds that into @llvm.usub.sat,
     * which is not supported by all consumer LLVM-bitcode translators. */
    int pure = reclaimed >= cc_traced || (cc_traced - reclaimed) * CC_PURE_RATIO <= cc_traced;
    size_t floor = pure ? CC_MIN_THRESHOLD : CC_THRESHOLD;
    if (reclaimed * CC_PRODUCTIVE_RATIO < cc_traced) { if (cc_threshold < CC_MAX_THRESHOLD) cc_threshold *= 2; }
    else if (reclaimed * CC_SHRINK_RATIO >= cc_traced) cc_threshold /= 2;
    if (cc_threshold < floor) cc_threshold = floor;
}
