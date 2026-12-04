// ZGC public C interface: language-independent object and ownership contract.
// A consumer provides the host callbacks and links one collector implementation.
// C sources can be linked together with a runtime/program using LTO.
//
// Object layout shared with the code generator or native host:
//   word 0: header. Low 32 bits = reference count. For objects of possibly cyclic classes ("traced"
//           objects) bits 32-33 are a color and bit 34 a "buffered" flag owned by the implementation;
//           generated code only (a) sets the color to 3 when a decrement leaves a non-zero count and
//           calls rt_cc_possible_root unless the buffered bit is set, and (b) on a zero count releases
//           the fields and then frees the object with rt_free_trace unless the buffered bit is set
//           (then it clears the color to 0 and leaves the object to the implementation).
//           An implementation that never sets the buffered bit gets plain reference counting.
//   word 1: vtable pointer (ZgcVTab below).
// Retain / release fast paths are inlined by the code generator (Perceus: drop at last use, reuse,
// no RC for stack-allocated / immutable locals); only the slow paths below reach the implementation.
#ifndef ZGC_H
#define ZGC_H
/* API version of this header. Bump on any change to a signature or to the object layout above;
 * Consumers should check it at compile time. */
#define ZGC_API_VERSION 1
#include <stddef.h>
#include <stdint.h>

typedef void (*zgc_visit_fn)(void *);
/* vtable prefix of every class: release, trace traced children, release untraced fields, free memory, is-cyclic. */
typedef struct {
    void (*rel)(void *);                /* drop one reference (decrement; at zero release fields and free) */
    void (*trav)(void *, zgc_visit_fn);  /* call visit on every reference field (may be NULL children) */
    void (*relo)(void *);               /* release fields the collector does not trace (acyclic, lists...) */
    void (*freemem)(void *);            /* return the object's memory; fields must already be released */
    void *cyclic;                       /* non-NULL iff the class is possibly cyclic (traced): (void *)1, or a
                                           layout { u32 n, size, relo; u32 offsets[n] } of its only traced
                                           fields that the Zig trial deletion reads instead of calling trav */
} ZgcVTab;

/* Header word bits (see layout above). Color values: common/object.inc. */
#define ZGC_CNT_MASK 0xffffffffULL       /* reference count: bits 0-31 */
#define ZGC_COLOR_SHIFT 32               /* color: bits 32-33 */
#define ZGC_BUF_BIT (1ULL << 34)         /* in the collector's root buffer */

// ---- objects ----
void *rt_alloc(int64_t size);                 /* acyclic object (count 1 set by caller) */
/* Optional extension provided by the Zig plain-RC archive only (not C
 * collectors, traced/epoch/perceus/incremental/compact variants).
 * Valid positive size: returns an uninitialized acyclic object block or
 * NULL on OOM/unrepresentable size, never calls rt_panic for that failure.
 * Nonpositive sizes also return NULL. On success initialize the header as
 * for rt_alloc and release with rt_free(p,size). Do not free NULL.
 * On failure no object/leak allocation is recorded. */
void *rt_rc_try_alloc(int64_t size);
void rt_free(void *p, int64_t size);          /* acyclic object whose count reached zero */
void *rt_alloc_trace(int64_t size);           /* possibly cyclic object */
void rt_free_trace(void *p, int64_t size);    /* possibly cyclic object whose count reached zero */
void rt_cc_possible_root(void *p);            /* traced object decremented to a non-zero count */
void rt_cc_dead(void *p);                     /* traced object at zero count, fields already released */
/* Traced object p (count unchanged) may have become the last way into a garbage cycle, as after a decrement:
 * a release of a collection left only p's field holding it. No-op at count zero. */
void rt_gc_root_hint(void *p);

// ---- deferred RC (only called by code generated for GCs with the "deferred" capability, e.g. epoch) ----
void rt_gc_log_inc(void *p);                  /* retain of a traced object */
void rt_gc_log_dec(void *p);                  /* release of a traced object */
void rt_gc_write_barrier(void *obj);          /* after a reference store into a field of traced obj */
/* Runtime memory (an ArrayList or HashMap held by a traced object, or its storage) that the concurrent
 * collector may still be reading: freed once the collector has taken a log handed after this call. */
void rt_gc_free_later(void *p);

// ---- runtime memory that may hold object references (ArrayList storage, HashMap values, arrays) ----
void *rt_gc_mem_alloc(size_t n);
void *rt_gc_mem_calloc(size_t n);             /* zeroed */
void *rt_gc_mem_realloc(void *p, size_t n);
void rt_gc_mem_free(void *p);

// ---- lifecycle, collection, statistics ----
void rt_gc_collect(void);                     /* full collection; also run at program exit */
const char *rt_gc_name(void);
typedef struct {
    int64_t collections;                      /* collector runs */
    int64_t reclaimed;                        /* objects reclaimed by the collector (not by RC) */
    int64_t pause_ns_total, pause_ns_max;     /* time spent in the collector */
} ZgcStats;
void rt_gc_stats(ZgcStats *out);

// ---- provided by the runtime ----
void rt_panic(const char *msg) __attribute__((noreturn));
int64_t rt_nanos(void);
/* Records one collector pause for the pause percentiles printed with ZGC_STATS=1. */
void rt_gc_note_pause(int64_t pause_ns);
/* Non-zero while the runtime releases objects that a deep release deferred (rt_rel_defer). They sit at count
 * zero with their fields unreleased, as no object does in a collection, where a release runs to the end
 * before the next step: a buffered one would pass for dead. A collection must not start meanwhile. */
extern int rt_rel_draining;
/* Deferred RC: how rt_list_trav_owned / rt_map_trav_owned treat a collection held by the traversed object
 * (per thread, set by the implementation around trav calls). RT_TRAV_SCAN (0): visit its elements if the
 * object is its owner and holds the only reference. RT_TRAV_RELEASE: the same, and the collector takes over
 * those element references (the object is dead), which the object's relo must then not release again.
 * RT_TRAV_FREE: the mutator frees a dead object: visit exactly when the collector took them over. */
enum { RT_TRAV_SCAN = 0, RT_TRAV_RELEASE = 1, RT_TRAV_FREE = 2 };
extern _Thread_local int rt_trav_mode;
/* Deferred RC: a relo sets it when the dead object owned a collection (runtime.c); the implementation then
 * keeps the object's memory until the logs that may still name it have been applied. */
extern int rt_relo_owner;
#ifdef RT_LEAKCHECK
void rt_leak_obj(int64_t d);                  /* live object counter for --leak-check */
#endif
#endif
