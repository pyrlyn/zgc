/* Minimal runtime.c stand-in so tests can link a gc-libs archive (runtime_host.zig). */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int rt_rel_draining;
int rt_relo_owner;
#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Thread_local int rt_trav_mode;
#else
int rt_trav_mode;
#endif

int64_t rt_nanos(void) { return 0; }

void rt_panic(const char *msg) {
    fprintf(stderr, "%s\n", msg);
    abort();
}

void rt_gc_note_pause(int64_t pause_ns) { (void)pause_ns; }

void rt_leak_obj(int64_t delta) { (void)delta; }
