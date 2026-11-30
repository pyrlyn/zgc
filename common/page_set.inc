// Object address sets for the cycle collectors (perceus/gc.c's deferred roots, the garbage past the
// collection's stack in trial_deletion.inc): one bit per 8 bytes of address space instead of an 8-byte
// pointer per member. C port of src/common/page_set.zig. Included after object.inc.
// Whether an object is a member is kept in its header by the callers (add needs a non-member, remove a member).
#include <stdint.h>
#include <stdlib.h>

/* A bitmap per 2^PS_SHIFT bytes of address space that holds a member, found through a hash table. */
#define PS_SHIFT 14
#define PS_WORDS ((1u << PS_SHIFT) / 8 / 64)
#define PS_INITIAL_PAGES 64      /* first capacity of the page arrays */
#define PS_INITIAL_SLOTS 128     /* first size of the hash table (a power of two, > 2 x pages) */
#define PS_NO_KEY UINTPTR_MAX
typedef uint64_t PsBits[PS_WORDS];
typedef struct {
    uintptr_t *keys;
    PsBits **maps;
    size_t len, cap;
    uint32_t *table;     /* open addressing; 0 or the index of the page plus one */
    size_t slots, count;
    uintptr_t last_key;  /* the page looked up last (PS_NO_KEY: none) */
    PsBits *last;
} PageSet;
#define PAGE_SET_INIT { .last_key = PS_NO_KEY }

static inline size_t ps_bit(uintptr_t a) { return (a >> 3) & (PS_WORDS * 64 - 1); }
static inline size_t ps_slot(const PageSet *s, uintptr_t key) {
    uint64_t h = (uint64_t)key * 0x9E3779B97F4A7C15ull;   /* Fibonacci hashing */
    return (size_t)(h ^ (h >> 15)) & (s->slots - 1);
}
static void *ps_mem(void *p, size_t n) {
    p = realloc(p, n);
    if (!p) rt_panic("OutOfMemoryError");
    return p;
}
static void ps_place(PageSet *s, size_t e) {
    size_t i = ps_slot(s, s->keys[e]);
    while (s->table[i]) i = (i + 1) & (s->slots - 1);
    s->table[i] = (uint32_t)(e + 1);
}
static void ps_rehash(PageSet *s) {
    free(s->table);
    s->slots = s->slots ? s->slots * 2 : PS_INITIAL_SLOTS;
    s->table = calloc(s->slots, sizeof *s->table);
    if (!s->table) rt_panic("OutOfMemoryError");
    for (size_t e = 0; e < s->len; e++) ps_place(s, e);
}
/* Makes the page of `key` the last one looked up; 0 when it has none and `insert` is off. */
__attribute__((noinline)) static int ps_lookup(PageSet *s, uintptr_t key, int insert) {
    if (s->slots) {
        for (size_t i = ps_slot(s, key); s->table[i]; i = (i + 1) & (s->slots - 1)) {
            size_t e = s->table[i] - 1;
            if (s->keys[e] != key) continue;
            s->last_key = key;
            s->last = s->maps[e];
            return 1;
        }
    }
    if (!insert) return 0;
    if (s->len == s->cap) {
        s->cap = s->cap ? s->cap * 2 : PS_INITIAL_PAGES;
        s->keys = ps_mem(s->keys, s->cap * sizeof *s->keys);
        s->maps = ps_mem(s->maps, s->cap * sizeof *s->maps);
    }
    /* malloc, not the tracing pool: taking a slab there can start a collection (RG_TRACE_GROW_HOOK). */
    PsBits *map = calloc(1, sizeof *map);
    if (!map) rt_panic("OutOfMemoryError");
    s->keys[s->len] = key;
    s->maps[s->len] = map;
    s->len++;
    if (s->len * 2 > s->slots) ps_rehash(s); else ps_place(s, s->len - 1);
    s->last_key = key;
    s->last = map;
    return 1;
}
/* `p` must not be a member. */
static inline void ps_add(PageSet *s, void *p) {
    uintptr_t a = (uintptr_t)p;
    if (__builtin_expect(a >> PS_SHIFT != s->last_key, 0)) ps_lookup(s, a >> PS_SHIFT, 1);
    size_t i = ps_bit(a);
    (*s->last)[i >> 6] |= 1ull << (i & 63);
    s->count++;
}
/* `p` must be a member. */
static void ps_remove(PageSet *s, void *p) {
    uintptr_t a = (uintptr_t)p;
    if (a >> PS_SHIFT != s->last_key && !ps_lookup(s, a >> PS_SHIFT, 0)) return;
    size_t i = ps_bit(a);
    (*s->last)[i >> 6] &= ~(1ull << (i & 63));
    s->count--;
}
static void ps_clear(PageSet *s) {
    for (size_t e = 0; e < s->len; e++) free(s->maps[e]);
    free(s->keys);
    free(s->maps);
    free(s->table);
    *s = (PageSet)PAGE_SET_INIT;
}

/* A walk over a set nothing is added to meanwhile; members may be removed, and those removed before the
 * walk reaches them are not returned. */
typedef struct { size_t page, word; uint64_t left; } PsCursor;
static void *ps_next(PsCursor *c, const PageSet *s) {
    for (;;) {
        if (c->left) {
            uint64_t live = c->left & (*s->maps[c->page])[c->word - 1];
            c->left = live & (live - 1);
            if (!live) continue;
            size_t b = (size_t)__builtin_ctzll(live);
            return (void *)((s->keys[c->page] << PS_SHIFT) + ((c->word - 1) * 64 + b) * 8);
        }
        if (c->word == PS_WORDS) { c->page++; c->word = 0; }
        if (c->page >= s->len) return NULL;
        c->left = (*s->maps[c->page])[c->word];
        c->word++;
    }
}
