/* Actual C ABI against Zig plain-RC archive. Never requests system OOM. */
#include "kxgc.h"
#include <stdint.h>
#include <stddef.h>
int main(void) {
    if (rt_rc_try_alloc(0) || rt_rc_try_alloc(-1)) return 1;
    uint64_t *p = rt_rc_try_alloc(32);
    if (!p) return 2;
    p[0] = UINT64_C(0x123456789abcdef0);
    if (p[0] != UINT64_C(0x123456789abcdef0)) return 3;
    rt_free(p, 32);
    p = rt_rc_try_alloc(4096);
    if (!p) return 4;
    p[511] = UINT64_C(0xdeadbeef);
    if (p[511] != UINT64_C(0xdeadbeef)) return 5;
    rt_free(p, 4096);
    /* Existing fatal ABI still works on valid input and frees identically. */
    p = rt_alloc(32);
    if (!p) return 6;
    rt_free(p, 32);
    return 0;
}
