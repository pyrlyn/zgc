/* A minor collection of a C collector with generations (perceus; incremental with ZGC_TEST_INCREMENTAL)
 * whose garbage holds an old object twice: in a traced field and through an acyclic child. Freeing the
 * garbage releases the old object's last reference: it must not be freed under the list of old objects the
 * garbage referenced (cc_lost). */
#ifdef ZGC_TEST_INCREMENTAL
#include "../../incremental/gc.c"
#else
#include "../../perceus/gc.c"
#endif
#include <stdio.h>

typedef struct GBox GBox;
typedef struct GNode { uint64_t hdr; ZgcVTab *vt; struct GNode *a, *b; GBox *box; uint64_t pad[8]; } GNode;
struct GBox { uint64_t hdr; ZgcVTab *vt; GNode *ref; };

static size_t node_freed, old_freed;
static GNode *old_node;
static void box_rel(void *p);
static void node_free(void *p) {
    node_freed++;
    if (p == old_node) old_freed++;
    rt_free_trace(p, sizeof(GNode));
}
static void node_trav(void *p, zgc_visit_fn visit) {
    GNode *n = p;
    visit(n->a);
    visit(n->b);
    visit(n->box);
}
static void node_relo(void *p) { (void)p; }
/* What generated code does (zgc.h). */
static void node_rel(void *p) {
    GNode *o = p;
    if (!o) return;
    uint64_t c1 = o->hdr - 1;
    if (c1 & ZGC_CNT_MASK) {
        if (c1 & ZGC_BUF_BIT) { o->hdr = c1 | (3ULL << ZGC_COLOR_SHIFT); return; }
        o->hdr = c1;
        rt_cc_possible_root(o);
        return;
    }
    o->hdr = c1;
    node_rel(o->a);
    node_rel(o->b);
    box_rel(o->box);
    if (o->hdr & ZGC_BUF_BIT) { o->hdr &= ~(3ULL << ZGC_COLOR_SHIFT); return; }
    node_free(o);
}
static void box_rel(void *p) {
    GBox *b = p;
    if (!b || --b->hdr) return;
    node_rel(b->ref);
    rt_free(b, sizeof(GBox));
}
static ZgcVTab node_vt = { node_rel, node_trav, node_relo, node_free, (void *)1 };
static ZgcVTab box_vt = { box_rel, 0, 0, 0, 0 };
static GNode *node_new(void) {
    GNode *n = rt_alloc_trace(sizeof(GNode));
    *n = (GNode){ .hdr = 1, .vt = &node_vt };
    return n;
}

int main(void) {
    int fails = 0;
    /* A major collection finds old_node live: it is old from then on. */
    GNode *old = node_new();
    old->hdr++;
    node_rel(old);
    rt_gc_collect();
    if (ref_count(old) != 1 || is_buffered(old)) { fprintf(stderr, "FAIL old object left unbuffered\n"); fails++; }
    /* Young garbage g, a self cycle, takes the reference held here and holds another through a box. */
    GNode *g = node_new();
    g->a = g;
    g->hdr++;
    g->b = old;
    GBox *box = rt_alloc(sizeof(GBox));
    *box = (GBox){ 1, &box_vt, old };
    old->hdr++;
    g->box = box;
    old_node = old;
    node_rel(g);
    /* rt_gc_collect runs major collections only: garbage self cycles fill the root buffer until the
     * threshold starts a minor one. */
    size_t fillers = 0;
    for (; node_freed == 0 && fillers < (1u << 19); fillers++) {
        GNode *f = node_new();
        f->a = f;
        f->hdr++;
        node_rel(f);
    }
    if (node_freed == 0) { fprintf(stderr, "FAIL no minor collection\n"); return 1; }
    if (old_freed != 0 && cc_roots.len != 0) {
        fprintf(stderr, "FAIL old object buffered as a possible root after it was freed\n");
        return 1;
    }
    rt_gc_collect();
    if (old_freed != 1) { fprintf(stderr, "FAIL old object freed %zu times\n", old_freed); fails++; }
    if (node_freed != fillers + 2) { fprintf(stderr, "FAIL %zu nodes freed, %zu expected\n", node_freed, fillers + 2); fails++; }
    if (fails) return 1;
    printf("C %s lost-object OK\n", rt_gc_name());
    return 0;
}
