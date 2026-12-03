/* Provides rt_leak_obj for standalone unit tests when -Dleakcheck is on.
 * Collector suites define their own export; runtime_host_stub.c defines it for gc-libs links. */
#include <stdint.h>
int64_t zgc_test_leak_live;
void rt_leak_obj(int64_t delta) { zgc_test_leak_live += delta; }
