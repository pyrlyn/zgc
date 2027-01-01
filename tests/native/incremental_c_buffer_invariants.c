/* Check the deferred-set cleanup classification without freeing objects, and the step budget from
 * ZGC_BUDGET_US. */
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
    /* ZGC_BUDGET_US past INT64_MAX / 1000 saturates instead of overflowing the product. */
    setenv("ZGC_BUDGET_US", "9223372036854775807", 1);
    cc_budget_ns = -1;
    assert(budget_ns() == INT64_MAX);
    setenv("ZGC_BUDGET_US", "250", 1);
    cc_budget_ns = -1;
    assert(budget_ns() == 250000);
    assert(zgc_us_to_ns(INT64_MIN) == INT64_MIN && zgc_us_to_ns(-2) == -2000);
    /* Not a number is the default, a negative number 0, and either way the variable is read once. */
    static const struct { const char *value; int64_t ns; } cases[] = {
        { "abc", CC_DEFAULT_BUDGET_US * 1000 }, { "5ms", CC_DEFAULT_BUDGET_US * 1000 }, { "", CC_DEFAULT_BUDGET_US * 1000 },
        { "0", 0 }, { "-5", 0 },
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        setenv("ZGC_BUDGET_US", cases[i].value, 1);
        cc_budget_ns = -1;
        assert(budget_ns() == cases[i].ns);
        setenv("ZGC_BUDGET_US", "9", 1);
        assert(budget_ns() == cases[i].ns);
    }
    unsetenv("ZGC_BUDGET_US");
    cc_budget_ns = -1;
    assert(budget_ns() == CC_DEFAULT_BUDGET_US * 1000);
    puts("C incremental deferred-buffer invariant OK");
    return 0;
}
