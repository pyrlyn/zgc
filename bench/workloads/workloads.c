// C ports of the Kotlin GC micro benchmarks (original reference microbench fixtures) on the zgc.h interface, in the code shape
// zkotlinc generates (as bench/ops/ops.c does), so every collector and Boehm can run them standalone with
// common/standalone_host.c, without a ZKotlin checkout.
//   workloads <case>   case: alloc_throughput short_lived cyclic_garbage live_heap_churn big_live_churn
//                            huge_live_churn wide_graph_churn
// Prints "checksum=<s> nanos=<t>" like the Kotlin programs (t covers the same region as their t0..t1).
// Class classification follows NativeBackend.cyclic (docs/architecture.md): P, H, T are acyclic (no var
// field on a class cycle), N, D, W are possibly cyclic (traced). -DDEFERRED: epoch code shape for traced
// objects (rt_gc_log_inc / rt_gc_log_dec / release store + rt_gc_write_barrier), inline RC otherwise.
// Not modelled: Perceus reuse and drop-at-last-use, ArrayList growth (storage is allocated at full size).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "zgc.h"

typedef struct Obj { uint64_t hdr; ZgcVTab *vt; } Obj;

/* ---- acyclic objects: RC region, inline counts (both code shapes) ---- */
typedef struct P { uint64_t hdr; ZgcVTab *vt; int64_t x, y; } P;
typedef struct H { uint64_t hdr; ZgcVTab *vt; P *p; } H;
typedef struct T { uint64_t hdr; ZgcVTab *vt; struct T *l, *r; int64_t v; } T;

static void p_rel(void *o) { P *p = o; if (p && --p->hdr == 0) rt_free(p, sizeof(P)); }
static void t_rel(void *o) {
    T *t = o;
    if (t && --t->hdr == 0) { t_rel(t->l); t_rel(t->r); rt_free(t, sizeof(T)); }
}
static void no_trav(void *p, zgc_visit_fn f) { (void)p; (void)f; }
static void no_relo(void *p) { (void)p; }
static void p_free(void *p) { rt_free(p, sizeof(P)); }
static void t_free(void *p) { rt_free(p, sizeof(T)); }
static ZgcVTab p_vt = { p_rel, no_trav, no_relo, p_free, NULL };
static ZgcVTab h_vt = { NULL, no_trav, no_relo, NULL, NULL };
static ZgcVTab t_vt = { t_rel, no_trav, no_relo, t_free, NULL };

/* ---- traced objects: N (1 ref), D (2 refs), W (4 refs) ---- */
typedef struct N { uint64_t hdr; ZgcVTab *vt; int64_t id; struct N *next; } N;
typedef struct D { uint64_t hdr; ZgcVTab *vt; int64_t id; struct D *prev, *next; } D;
typedef struct W { uint64_t hdr; ZgcVTab *vt; int64_t id; struct W *a, *b, *c, *d; } W;

static void n_trav(void *p, zgc_visit_fn f) { f(((N *)p)->next); }
static void d_trav(void *p, zgc_visit_fn f) { f(((D *)p)->prev); f(((D *)p)->next); }
static void w_trav(void *p, zgc_visit_fn f) { W *w = p; f(w->a); f(w->b); f(w->c); f(w->d); }
static void n_free(void *p) { rt_free_trace(p, sizeof(N)); }
static void d_free(void *p) { rt_free_trace(p, sizeof(D)); }
static void w_free(void *p) { rt_free_trace(p, sizeof(W)); }
static void tr_rel(void *p);
static ZgcVTab n_vt = { tr_rel, n_trav, no_relo, n_free, (void *)1 };
static ZgcVTab d_vt = { tr_rel, d_trav, no_relo, d_free, (void *)1 };
static ZgcVTab w_vt = { tr_rel, w_trav, no_relo, w_free, (void *)1 };

#ifdef DEFERRED
#define RETAIN(p) do { void *_r = (p); if (_r) rt_gc_log_inc(_r); } while (0)
#define RELEASE(p) do { void *_r = (p); if (_r) rt_gc_log_dec(_r); } while (0)
static void tr_rel(void *p) { if (p) rt_gc_log_dec(p); }
#define STORE(o, f, v) do { __typeof__(v) _v = (v); __typeof__(o) _o = (o); RETAIN(_v); __typeof__(v) _old = _o->f; \
    __atomic_store_n(&_o->f, _v, __ATOMIC_RELEASE); rt_gc_write_barrier(_o); RELEASE(_old); } while (0)
#else
static void tr_visit_rel(void *c) { tr_rel(c); }
static void tr_rel(void *p) {
    if (!p) return;
    Obj *o = p; uint64_t c1 = o->hdr - 1;
    if ((c1 & ZGC_CNT_MASK) != 0) {
        if (c1 & ZGC_BUF_BIT) { o->hdr = c1 | (3ULL << ZGC_COLOR_SHIFT); return; }
        o->hdr = c1 | (3ULL << ZGC_COLOR_SHIFT); rt_cc_possible_root(p); return;
    }
    o->hdr = c1; o->vt->trav(p, tr_visit_rel); o->vt->relo(p);
    if (o->hdr & ZGC_BUF_BIT) { o->hdr &= ~(3ULL << ZGC_COLOR_SHIFT); return; }
    o->vt->freemem(p);
}
#define RETAIN(p) do { Obj *_r = (Obj *)(p); if (_r) _r->hdr++; } while (0)
#define RELEASE(p) tr_rel(p)
#define STORE(o, f, v) do { __typeof__(v) _v = (v); __typeof__(o) _o = (o); RETAIN(_v); __typeof__(v) _old = _o->f; \
    _o->f = _v; RELEASE(_old); } while (0)
#endif

static N *new_n(int64_t id, N *next) { N *o = rt_alloc_trace(sizeof(N)); o->hdr = 1; o->vt = &n_vt; o->id = id; RETAIN(next); o->next = next; return o; }
static D *new_d(int64_t id, D *prev, D *next) {
    D *o = rt_alloc_trace(sizeof(D)); o->hdr = 1; o->vt = &d_vt; o->id = id;
    RETAIN(prev); RETAIN(next); o->prev = prev; o->next = next; return o;
}
static W *new_w(int64_t id) { W *o = rt_alloc_trace(sizeof(W)); o->hdr = 1; o->vt = &w_vt; o->id = id; o->a = o->b = o->c = o->d = NULL; return o; }

static int64_t alloc_throughput(void) {
    H *h = rt_alloc(sizeof(H)); h->hdr = 1; h->vt = &h_vt; h->p = NULL;
    int64_t s = 0;
    for (int64_t i = 0; i < 20000000; i++) {
        P *p = rt_alloc(sizeof(P)); p->hdr = 1; p->vt = &p_vt; p->x = i; p->y = i + 1;
        P *old = h->p; h->p = p; p_rel(old);          /* the new object's count moves into the field */
        s += h->p->x;
    }
    return s;
}

static T *make(int64_t d) {
    T *l = d == 0 ? NULL : make(d - 1), *r = d == 0 ? NULL : make(d - 1);
    T *t = rt_alloc(sizeof(T)); t->hdr = 1; t->vt = &t_vt; t->l = l; t->r = r; t->v = d == 0 ? 1 : d;
    return t;
}
static int64_t sum(T *t) { return t ? t->v + sum(t->l) + sum(t->r) : 0; }
static int64_t short_lived(void) {
    int64_t s = 0;
    for (int i = 0; i < 20000; i++) { T *t = make(8); s += sum(t); t_rel(t); }
    return s;
}

static int64_t cyclic_garbage(void) {
    int64_t s = 0;
    for (int64_t k = 0; k < 2000000; k++) { N *x = new_n(k, NULL); STORE(x, next, x); s += x->id; RELEASE(x); }
    for (int64_t k = 0; k < 500000; k++) {
        N *a = new_n(1, NULL), *b = new_n(2, a), *c = new_n(3, b), *d = new_n(4, c);
        STORE(a, next, d); s += a->next->id;
        RELEASE(a); RELEASE(b); RELEASE(c); RELEASE(d);
    }
    return s;
}

/* live_heap_churn / big_live_churn (n, mul 1 / 7) and huge_live_churn (n, mul 5 / 7919). */
static int64_t live_churn(int64_t n, int64_t mx, int64_t mp) {
    D **live = rt_gc_mem_calloc(sizeof(D *) * (size_t)n);   /* ArrayList storage (scanned by Boehm) */
    D *prev = NULL;
    for (int64_t i = 0; i < n; i++) {
        D *d = new_d(i, prev, NULL);
        if (prev) STORE(prev, next, d);
        RETAIN(d); live[i] = d;
        RELEASE(prev); prev = d;                                 /* local `prev` takes over d's count */
    }
    RELEASE(prev);
    int64_t s = 0;
    for (int64_t k = 0; k < 2000000; k++) {
        D *a = new_d(k, NULL, NULL), *b = new_d(1, a, a); STORE(a, next, b); STORE(a, prev, b);
        D *x = live[(k * mx) % n]; RETAIN(x);
        STORE(x, prev, live[(k * mp) % n]);
        s += b->id + x->id;
        RELEASE(x); RELEASE(a); RELEASE(b);
    }
    return s;
}

static uint64_t lcg(uint64_t *r) { *r = *r * 6364136223846793005ULL + 1442695040888963407ULL; return *r >> 33; }
static int64_t wide_graph_churn(void) {
    const int64_t n = 10000000;
    W **all = rt_gc_mem_calloc(sizeof(W *) * (size_t)n);
    uint64_t r = 12345;
    for (int64_t i = 0; i < n; i++) {
        W *w = new_w(i);
        if (i > 0) {
            STORE(w, a, all[lcg(&r) % (uint64_t)i]); STORE(w, b, all[lcg(&r) % (uint64_t)i]);
            STORE(w, c, all[lcg(&r) % (uint64_t)i]); STORE(w, d, all[lcg(&r) % (uint64_t)i]);
        }
        all[i] = w;                                              /* the list takes over the local's count */
    }
    int64_t s = 0;
    for (int64_t k = 0; k < 2000000; k++) {
        W *p = new_w(k), *q = new_w(1); STORE(q, a, p); STORE(p, a, q);
        W *x = all[lcg(&r) % (uint64_t)n]; RETAIN(x);
        STORE(x, b, all[lcg(&r) % (uint64_t)n]);
        s += q->id + x->id;
        RELEASE(x); RELEASE(p); RELEASE(q);
    }
    return s;
}

int main(int argc, char **argv) {
    const char *c = argc > 1 ? argv[1] : "";
    int64_t t0 = rt_nanos(), s;
    if (!strcmp(c, "alloc_throughput")) s = alloc_throughput();
    else if (!strcmp(c, "short_lived")) s = short_lived();
    else if (!strcmp(c, "cyclic_garbage")) s = cyclic_garbage();
    else if (!strcmp(c, "live_heap_churn")) s = live_churn(200000, 1, 7);
    else if (!strcmp(c, "big_live_churn")) s = live_churn(2000000, 1, 7);
    else if (!strcmp(c, "huge_live_churn")) s = live_churn(10000000, 5, 7919);
    else if (!strcmp(c, "wide_graph_churn")) s = wide_graph_churn();
    else { fprintf(stderr, "unknown case '%s'\n", c); return 2; }
    int64_t t1 = rt_nanos();
    printf("checksum=%lld nanos=%lld\n", (long long)s, (long long)(t1 - t0));
#ifdef __linux__
    /* Peak RSS of this process image (VmHWM is reset by exec, unlike the parent's wait4 ru_maxrss, which
     * also counts the forking runner's memory before exec). */
    FILE *f = fopen("/proc/self/status", "r"); char line[256];
    while (f && fgets(line, sizeof line, f)) if (!strncmp(line, "VmHWM:", 6)) printf("vmhwm_kib=%lld\n", atoll(line + 6));
    if (f) fclose(f);
#endif
    return 0;
}
