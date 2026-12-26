/* Host stubs for symbols declared "provided by the runtime" in zgc.h.
 * Used only to compile/run the original C collectors and C benches/tests
 * standalone. This file is NOT part of the GC and does not modify any collector.
 * Uses clock_gettime_nsec_np CLOCK_UPTIME_RAW on macOS
 * and uses CLOCK_MONOTONIC on Linux. Pause-percentile bookkeeping matches
 * the historical reference host so ZGC_STATS=1 output is comparable. */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#endif
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "zgc.h"

int rt_rel_draining;
_Thread_local int rt_trav_mode;
int rt_relo_owner;

int64_t rt_nanos(void) {
#if defined(__APPLE__)
    /* Monotonic uptime clock. */
    uint64_t nsec = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (nsec == 0) abort();
    return (int64_t)nsec;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) abort();
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
#endif
}

void rt_panic(const char *msg) {
    fflush(stdout);
    fprintf(stderr, "ZGC panic: %s\n", msg);
    exit(1);
}

static int64_t *gc_pauses;
static size_t gc_pauses_len, gc_pauses_cap;

void rt_gc_note_pause(int64_t pause_ns) {
    if (gc_pauses_len == gc_pauses_cap) {
        size_t cap = gc_pauses_cap ? gc_pauses_cap * 2 : 1024;
        int64_t *p = realloc(gc_pauses, cap * sizeof *p);
        if (!p) return;
        gc_pauses = p;
        gc_pauses_cap = cap;
    }
    gc_pauses[gc_pauses_len++] = pause_ns;
}

static int cmp_i64(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}

static double gc_pause_pct(double q) {
    if (!gc_pauses_len) return 0;
    size_t i = (size_t)(q * gc_pauses_len + 0.999999);
    if (i < 1) i = 1;
    if (i > gc_pauses_len) i = gc_pauses_len;
    return gc_pauses[i - 1] / 1e6;
}

static void phase_pause(const char *name, size_t begin, size_t end) {
    size_t n = end - begin;
    if (n) qsort(gc_pauses + begin, n, sizeof *gc_pauses, cmp_i64);
    double max = n ? gc_pauses[end - 1] / 1e6 : 0;
    size_t idx = n ? (size_t)(.99 * n + .999999) - 1 : 0;
    double p99 = n ? gc_pauses[begin + idx] / 1e6 : 0;
    fprintf(stderr, "phase_%s_count=%zu phase_%s_p99_ms=%.6f phase_%s_max_ms=%.6f\n", name, n, name, p99, name, max);
}

__attribute__((destructor)) static void rt_exit_flush(void) {
    const size_t pre_count = gc_pauses_len;
    const int64_t t0 = rt_nanos();
    rt_gc_collect();
    const int64_t t1 = rt_nanos();
    fprintf(stderr, "final_collect_ns=%lld\n", (long long)(t1 - t0));
    phase_pause("workload", 0, pre_count);
    phase_pause("final", pre_count, gc_pauses_len);
#ifdef __linux__
    FILE *f = fopen("/proc/self/status", "r");
    char line[256];
    while (f && fgets(line, sizeof line, f)) if (!strncmp(line, "VmHWM:", 6))
        fprintf(stderr, "final_vmhwm_kib=%lld\n", atoll(line + 6));
    if (f) fclose(f);
#endif
    fflush(stdout);
    const char *e = getenv("ZGC_STATS");
    if (e && *e && *e != '0') {
        ZgcStats st;
        rt_gc_stats(&st);
        qsort(gc_pauses, gc_pauses_len, sizeof *gc_pauses, cmp_i64);
        fprintf(stderr, "gc-stats: gc=%s collections=%lld reclaimed=%lld pause_total=%.3f pause_max=%.3f pause_p50=%.3f pause_p99=%.3f\n",
                rt_gc_name(), (long long)st.collections, (long long)st.reclaimed,
                st.pause_ns_total / 1e6, st.pause_ns_max / 1e6, gc_pause_pct(0.50), gc_pause_pct(0.99));
    }
}
