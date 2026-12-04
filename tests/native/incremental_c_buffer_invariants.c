/* Check the deferred-set cleanup classification without freeing objects. */
#include "../../incremental/gc.c"
#include <assert.h>

int main(void) {
    uint64_t black_live = 3, purple_live = 2, black_zero = 0;
    set_color(&purple_live, PURPLE);
    set_buffered(&black_live);
    set_buffered(&purple_live);
    set_buffered(&black_zero);
    ps_add(&cc_deferred, &black_live);
    ps_add(&cc_deferred, &purple_live);
    ps_add(&cc_deferred, &black_zero);

    discard_restored_deferred_roots();

    assert(cc_deferred.count == 2);
    assert(ref_count(&black_live) == 3 && color(&black_live) == BLACK && !is_buffered(&black_live));
    assert(ref_count(&purple_live) == 2 && color(&purple_live) == PURPLE && is_buffered(&purple_live));
    assert(ref_count(&black_zero) == 0 && color(&black_zero) == BLACK && is_buffered(&black_zero));
    PsCursor cursor = {0};
    int seen_purple = 0, seen_zero = 0;
    for (void *root; (root = ps_next(&cursor, &cc_deferred));) {
        assert(root != &black_live);
        seen_purple += root == &purple_live;
        seen_zero += root == &black_zero;
    }
    assert(seen_purple == 1 && seen_zero == 1);
    ps_clear(&cc_deferred); /* no synthetic metadata is passed to collector callbacks */
    puts("C incremental deferred-buffer invariant OK");
    return 0;
}
