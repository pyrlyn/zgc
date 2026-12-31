---
title: Usage
tags:
  - zgc
  - guide
---

# Usage

zgc is a library. A consumer implements the object contract of [`zgc.h`](../zgc.h), provides a
few host callbacks and links one collector. There is no installer and no command-line tool; the
executables the build produces are tests and benchmarks.

## 1. Choose a collector

| Collector | Use it when |
|---|---|
| `epoch` | Pauses matter. Cycle detection runs on a background thread. The consumer must emit the deferred-RC calls (`rt_gc_log_inc`, `rt_gc_log_dec`, `rt_gc_write_barrier`) for traced objects. Needs threads. |
| `perceus` | A synchronous collector is acceptable. Trial deletion runs in the program's thread. |
| `incremental` | Collection in the program's thread should be split into steps under a time budget. |
| `compact` | Single-threaded targets where code size counts. Keeps no statistics. Zig only. |
| `rc` | No cycle collection is wanted. Reference cycles leak. |

A collector's `caps` file (and `pub const caps` in the Zig source) says whether it reclaims
cycles (`cycles`), reports zero live objects under leak checking (`precise`), works under ASan
(`asan`) and needs the deferred-RC calls (`deferred`). How each one works: [[architecture]].

## 2. Link it

**C reference collector.** Compile `<name>/gc.c` together with the runtime and the program.
This is how [`bench/workloads/build.sh`](../bench/workloads/build.sh) builds the C benchmarks,
with the standalone host standing in for a runtime:

```sh
clang -O3 -flto -I. bench/ops/ops.c common/standalone_host.c perceus/gc.c -o ops.c-perceus -lpthread
```

For a collector with the `deferred` capability the same script adds `-DDEFERRED`, which makes
the benchmark program emit the log calls.

**Zig static archive.** Build the archives and link one:

```sh
zig build gc-libs                   # zig-out/lib/libgc-{rc,perceus,incremental,epoch,compact}.a
zig build gc-libs -Dgc=perceus      # one collector
clang -O3 -I. bench/ops/ops.c common/standalone_host.c zig-out/lib/libgc-perceus.a -o ops.zig-perceus -lpthread -lm
```

The archive contains the collector and `src/runtime_host.zig`, which declares the host callbacks
`extern`. `zig build gc-bc` writes the same libraries as LLVM bitcode (`lib/libgc-<name>.bc`).

**Zig package.** `build.zig` exposes the modules `zgc` (the ABI), `host`, `runtime_host` and one
module per collector (`rc`, `perceus`, `incremental`, `epoch`, `compact`). It also exports
`configureCollector(b, lib, with_leakcheck)`, which attaches the leak-check hook module to a
collector library that a consumer builds itself. The README describes how ZKotlin pins an exact
commit of this repository in its `build.zig.zon`.

## 3. Provide the host callbacks

The runtime side of `zgc.h`:

| Symbol | Purpose |
|---|---|
| `void rt_panic(const char *msg)` | Fatal error, including out of memory. Does not return. |
| `int64_t rt_nanos(void)` | Monotonic clock. |
| `void rt_gc_note_pause(int64_t pause_ns)` | Receives each collector pause. |
| `int rt_rel_draining` | Non-zero while the runtime releases objects that a deep release deferred. A collection does not start meanwhile. |
| `_Thread_local int rt_trav_mode` | Deferred RC: how the runtime's collection traversal treats a held collection (`RT_TRAV_SCAN`, `RT_TRAV_RELEASE`, `RT_TRAV_FREE`). |
| `int rt_relo_owner` | Deferred RC: set by a `relo` when the dead object owned a collection. |
| `void rt_leak_obj(int64_t d)` | Live object counter. Only with `RT_LEAKCHECK` in C or `-Dleakcheck` in Zig. |

[`common/standalone_host.c`](../common/standalone_host.c) is a complete C host and
[`tests/native/runtime_host_stub.c`](../tests/native/runtime_host_stub.c) a minimal one.

## 4. Follow the object contract

Every object starts with the header word and a vtable pointer. The consumer keeps retain and
release inline and calls the collector on the slow paths. This is the test object of
[`tests/native/suite.zig`](../tests/native/suite.zig), a possibly cyclic class with one reference
field:

```zig
const Obj = extern struct {
    hdr: u64,
    vt: *abi.VTab,
    next: ?*Obj,
    val: i64,
};

fn objRel(p: ?*anyopaque) callconv(.c) void {
    const o: *Obj = @ptrCast(@alignCast(p orelse return));
    const c1 = o.hdr -% 1;
    if (c1 & abi.CNT_MASK != 0) {
        if (c1 & abi.BUF_BIT != 0) {
            o.hdr = c1 | (@as(u64, 3) << abi.COLOR_SHIFT);
            return;
        }
        o.hdr = c1;
        gc.rt_cc_possible_root(p);
        return;
    }
    o.hdr = c1;
    objRel(o.next);
    objRelo(p);
    if (o.hdr & abi.BUF_BIT != 0) {
        o.hdr &= ~(@as(u64, 3) << abi.COLOR_SHIFT);
        return;
    }
    objFree(p);
}

var vt: abi.VTab = .{ .rel = objRel, .trav = objTrav, .relo = objRelo, .freemem = objFree, .cyclic = @ptrFromInt(1) };

fn newObj(v: i64) *Obj {
    const o: *Obj = @ptrCast(@alignCast(gc.rt_alloc_trace(@sizeOf(Obj)).?));
    o.* = .{ .hdr = 1, .vt = &vt, .next = null, .val = v };
    return o;
}
```

A release that leaves a non-zero count reports the object as a possible root, unless it is
already buffered. A release that reaches zero releases the fields and frees the object, unless
it is buffered, in which case the collector frees it. Here `objFree` calls
`gc.rt_free_trace(p, @sizeOf(Obj))` and `objTrav` passes `next` to the visitor.

## Entry points

| Group | Functions |
|---|---|
| Acyclic objects | `rt_alloc`, `rt_free` |
| Possibly cyclic (traced) objects | `rt_alloc_trace`, `rt_free_trace`, `rt_cc_possible_root`, `rt_cc_dead`, `rt_gc_root_hint` |
| Deferred RC (`epoch`) | `rt_gc_log_inc`, `rt_gc_log_dec`, `rt_gc_write_barrier`, `rt_gc_free_later` |
| Runtime memory that may hold references | `rt_gc_mem_alloc`, `rt_gc_mem_calloc`, `rt_gc_mem_realloc`, `rt_gc_mem_free` |
| Collection and statistics | `rt_gc_collect`, `rt_gc_name`, `rt_gc_stats` (fills `ZgcStats`) |

Two functions exist outside the common contract:

- `rt_rc_try_alloc(size)` is exported only by the Zig plain RC archive. It returns `NULL` on
  allocation failure instead of calling `rt_panic`. See [[FALLIBLE_RC]].
- `rt_gc_idle_step(budget_us)` is exported only by the Zig `incremental` collector and is not in
  `zgc.h`. It runs one bounded step and returns the number of roots still buffered.
  See [[zig-port#incremental: interleaved trial deletion]].

Consumers check `ZGC_API_VERSION` at compile time. It is 1.

## Environment variables

Variables are read at run time. The tables in the [README](../README.md) and in
[[architecture#8. Statistics and environment]] give their effects and defaults. Who reads what:

| Variable | Read by |
|---|---|
| `ZGC_STATS` | The host, not the collector. `common/standalone_host.c` prints the `gc-stats:` line to stderr at exit when it is set and not `0`. The Zig `epoch` then also drains its queue at exit. |
| `ZGC_BUDGET_US` | `incremental`, C and Zig. |
| `ZGC_TARGET_PAUSE_US`, `ZGC_FREE_BUDGET_US`, `ZGC_MAX_QUEUED`, `ZGC_EXIT_DRAIN`, `ZGC_LOG_CAP`, `ZGC_SLAB_KEEP`, `ZGC_SLAB_RELEASE`, `ZGC_MADVISE`, `ZGC_DEBUG` | `epoch`, C and Zig. |
| `ZGC_THREADS`, `ZGC_BOUNDARY_KEEP`, `ZGC_EARLY_SCAN`, `ZGC_EARLY_SCAN_PER_MEMBER` | C `epoch` only. The Zig `epoch` has one collector thread. |

`rc`, `perceus` and `compact` read no environment variables. The C `epoch` reads further tuning
variables that the tables do not list; they are the `getenv` and `zgc_env_i64` calls in
[`epoch/gc.c`](../epoch/gc.c).

C and Zig read numbers by one rule, `zgc_env_i64` in [`common/object.inc`](../common/object.inc) and
`getenv_i64` in [`src/lib/host_util.zig`](../src/lib/host_util.zig):

| Value | Counts as |
|---|---|
| Optional sign and decimal digits, zero or more | The number. |
| Negative number | 0. |
| Not a number (`abc`, `5ms`, `1_000`, spaces, empty), or outside 64 bits | Not set: the default. |

What 0 means depends on the variable: no time for a budget, one thread for `ZGC_THREADS`, the adaptive
default for `ZGC_MAX_QUEUED` and `ZGC_LOG_CAP`. A variable is read once per process.

## Test and benchmark executables

After `zig build --release=fast` the binaries are in `zig-out/bin/`:

| Executable | Arguments | What it does |
|---|---|---|
| `gc-test-<gc>` | none | The native regression suite for that collector. |
| `gc-ops-<gc>` | `[N] [op]` | Per-operation costs: `rc_pair`, `field_store`, `alloc_drop`, `lru_move`. `N` defaults to 4000000. Prints ns per operation, pause totals and peak RSS. |
| `gc-cycles-<gc>` | `[N] [scenario]` | Cycle-collector workload. Scenarios: `garbage`, `shared_1k`, `shared_20k`, `shared_200k`, `ring_10k`, `ring_100k`, `ring_1m`. |
| `gc-phases-<gc>` | `[live] [rounds] [keep_every]` | Size-class phases: memory freed by one size class reused by the next. |
| `gc-churn-<gc>` | `[live] [iters]` | Random free-and-replace of live objects. |
| `gc-drop-<gc>` | `[live] [rounds] [churn]` | Mass death under deferred RC (`epoch`). |

```sh
zig build --release=fast
./zig-out/bin/gc-ops-perceus 4000000
```

The wasm builds run under a JavaScript engine through the WASI host in `scripts/wasm/`:

```sh
node scripts/wasm/run.mjs zig-out-wasm/bin/gc-cycles-incremental.wasm 1000000 shared_1k
```

Comparing against Boehm GC and drawing the charts is covered by
[[docs/benchmarks/zgc/README|the benchmark method]] and [[ZBMK]].
