/* How the C collectors read numeric environment variables: zgc_env_i64 (common/object.inc) against the
 * table of the `getenv_i64` test in src/lib/host_util.zig, and every documented numeric variable of
 * epoch/gc.c with a number, zero, a negative number and text. The collector reads its variables once per
 * process, so each environment gets a process of its own. incremental_c_buffer_invariants.c does the same
 * for ZGC_BUDGET_US. */
#include "../../epoch/gc.c"

#include <stdio.h>
#include <sys/wait.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

static void check_reader(void) {
    static const struct { const char *text; int64_t want; } cases[] = {
        { "250", 250 }, { "+250", 250 }, { "007", 7 }, { "0", 0 }, { "-0", 0 }, { "-5", 0 },
        { "9223372036854775807", INT64_MAX }, { "-9223372036854775808", 0 },
        { "9223372036854775808", -1 }, { "-9223372036854775809", -1 },
        { "", -1 }, { "-", -1 }, { "+-5", -1 }, { "abc", -1 }, { "5ms", -1 }, { " 5", -1 }, { "5 ", -1 },
        { "1_000", -1 }, { "1.5", -1 }, { "0x10", -1 },
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        setenv("ZGC_TEST_NUMBER", cases[i].text, 1);
        int64_t got = zgc_env_i64("ZGC_TEST_NUMBER", -1);
        if (got != cases[i].want) { printf("FAIL \"%s\" read as %lld\n", cases[i].text, (long long)got); failures++; }
    }
    unsetenv("ZGC_TEST_NUMBER");
    CHECK(zgc_env_i64("ZGC_TEST_NUMBER", 42) == 42);
}

static const char *const names[] = {
    "ZGC_TARGET_PAUSE_US", "ZGC_FREE_BUDGET_US", "ZGC_MAX_QUEUED", "ZGC_LOG_CAP", "ZGC_SLAB_KEEP",
    "ZGC_THREADS", "ZGC_BOUNDARY_KEEP", "ZGC_EARLY_SCAN", "ZGC_EARLY_SCAN_PER_MEMBER",
};
enum { NAMES = sizeof names / sizeof *names };
typedef struct { int64_t v[NAMES]; } Settings;   /* in the order of `names` */

typedef struct { uint64_t hdr; ZgcVTab *vt; } Node;
static void node_rel(void *p) { rt_gc_log_dec(p); }
static void node_trav(void *p, zgc_visit_fn visit) { (void)p; (void)visit; }
static void node_relo(void *p) { (void)p; }
static void node_free(void *p) { rt_free_trace(p, sizeof(Node)); }
static ZgcVTab node_vt = { node_rel, node_trav, node_relo, node_free, (void *)1 };

/* One epoch with a dead object in it, then a full collection, which waits for the collector thread. */
static Settings run_epoch(void) {
    static Slab in_use = { .live = 1 };
    Node *n = rt_alloc_trace(sizeof *n);
    *n = (Node){ 1, &node_vt };
    node_rel(n);
    stack_push(&slab_pending, &in_use);   /* slab_flush reads ZGC_SLAB_KEEP when there is a slab to look at */
    boundary();
    rt_gc_collect();
    return (Settings){ { q_target_ns, free_budget_ns, q_fixed ? (int64_t)max_queued : 0,
                         log_cap_fixed ? (int64_t)log_cap : 0, slab_keep, n_threads, boundary_keep,
                         early_scan_max, early_scan_per_member } };
}
static void set_all(const char *text) {
    for (int i = 0; i < NAMES; i++) { if (text) setenv(names[i], text, 1); else unsetenv(names[i]); }
}
static int same(const Settings *got, const Settings *want, const char *text, const char *when) {
    int ok = 1;
    for (int i = 0; i < NAMES; i++) if (got->v[i] != want->v[i]) {
        printf("FAIL %s=%s: %lld, expected %lld (%s)\n", names[i], text ? text : "(unset)", (long long)got->v[i], (long long)want->v[i], when);
        ok = 0;
    }
    return ok;
}
static void check_settings(const char *text, Settings want) {
    fflush(stdout);
    pid_t pid = fork();
    if (pid == 0) {
        set_all(text);
        setenv("ZGC_EXIT_DRAIN", "1", 1);   /* rt_gc_collect waits for the collector */
        Settings got = run_epoch();
        int ok = same(&got, &want, text, "first epoch");
        set_all("9");
        got = run_epoch();
        ok &= same(&got, &want, text, "read again after the environment changed");
        fflush(stdout);
        _Exit(!ok);
    }
    int status = -1;
    CHECK(pid > 0 && waitpid(pid, &status, 0) == pid && status == 0);
}

int main(void) {
    check_reader();

    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    const Settings unset = { { 3000000, 1500000, 0, 0, SLAB_RESIDENT_KEEP, cores < 4 ? cores : 4,
                               BOUNDARY_KEEP_DEFAULT, EARLY_SCAN_MAX, EARLY_SCAN_PER_MEMBER } };
    const Settings zero = { { 0, 0, 0, 0, 0, 1, 0, 0, 0 } };   /* 0: adaptive queue and log, one thread */
    const Settings three = { { 3000, 3000, 3, 3, 3, 3, 3, 3, 3 } };
    check_settings(NULL, unset);
    check_settings("abc", unset);
    check_settings("5ms", unset);
    check_settings("", unset);
    check_settings("0", zero);
    check_settings("-5", zero);
    check_settings("3", three);

    printf("%s gc-epoch-c-env\n", failures ? "FAIL" : "PASS");
    fflush(stdout);
    if (failures) _Exit(1);   /* skip the exit-time collection */
    return 0;
}
