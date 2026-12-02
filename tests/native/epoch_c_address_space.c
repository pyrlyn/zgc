/* Regression test for epoch/gc.c: the page bitmap covers the whole 48-bit user address space.
 *
 * It once covered 47 bits, so on Linux aarch64, where user memory is mapped just below 2^48, the first
 * traced allocation panicked with "epoch GC: heap address outside the page bitmap". The test includes the
 * collector to reach its address bookkeeping and registers synthetic page addresses above 2^47. The
 * bitmap and the slab directory never dereference an address, so no memory has to exist there, and the
 * test does not depend on where the kernel places the heap. Before the fix it died in reg_add. */
#include "../../epoch/gc.c"

#include <stdio.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

/* Page addresses around the old 47-bit limit and at the top of the 48-bit space (the last page). */
enum { OLD_VA_BITS = 47, USER_VA_BITS = 48 };   /* independent of the collector's own constants on purpose */
#define VA_47 ((uintptr_t)1 << OLD_VA_BITS)
#define VA_48 ((uintptr_t)1 << USER_VA_BITS)

int main(void) {
    /* A real traced object first: allocates the bitmap and registers its own (low or high) page. */
    void *real = rt_alloc_trace(32);
    CHECK(real != NULL && is_traced(real));

    const uintptr_t pages[] = { VA_47 - PAGE, VA_47, VA_47 + PAGE, VA_48 - PAGE };
    for (size_t i = 0; i < sizeof pages / sizeof *pages; i++) {
        CHECK(!is_traced((void *)pages[i]));
        reg_add(pages[i]);
        CHECK(is_traced((void *)pages[i]));
        CHECK(is_traced((void *)(pages[i] + PAGE - 1)));   /* any address inside the page */
        CHECK(slab_of((void *)pages[i]) == NULL);          /* no slab there: the directory is not indexed out of range */
    }
    CHECK(!is_traced((void *)(VA_47 + 2 * PAGE)));   /* a neighbouring page stays unregistered */
    CHECK(!is_traced((void *)(VA_47 - 2 * PAGE)));
    /* Outside the covered space: never traced, never a slab, and no out-of-range read. */
    CHECK(!is_traced((void *)VA_48));
    CHECK(!is_traced((void *)UINTPTR_MAX));
    CHECK(slab_of((void *)VA_48) == NULL);
    CHECK(slab_of((void *)UINTPTR_MAX) == NULL);
    CHECK(!is_traced(NULL));

    printf("%s gc-epoch-c-address-space\n", failures ? "FAIL" : "PASS");
    fflush(stdout);
    if (failures) _Exit(1);   /* skip the exit-time collection */
    return 0;
}
