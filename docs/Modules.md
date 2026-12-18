---
title: Modules
tags:
  - zgc
  - module
---

# Modules

What each part of the repository is, where its entry points are and what it depends on. The
algorithms are described in [[architecture]] and [[zig-port]]; this note is the map.

## How the Zig modules fit together

`build.zig` wires named modules. A collector imports the ABI, a host, the leak-check hook and the
build options. Which host it gets decides what the result is: the standalone host for tests and
benchmarks, or the consumer adapter for the static archives.

```mermaid
flowchart TD
    subgraph collectors["Collector (one per program)"]
        rc[src/rc.zig]
        perceus[src/perceus.zig]
        incremental[src/incremental.zig]
        epoch[src/epoch.zig]
        compact[src/compact.zig]
    end
    subgraph common["src/common"]
        regions[regions.zig]
        object[object.zig]
        td[trial_deletion.zig]
        pageset[page_set.zig]
    end
    abi[src/zgc.zig]
    host["host: src/host.zig or src/runtime_host.zig"]
    util[src/lib/host_util.zig]
    leak[src/lib/leakcheck.zig]
    opts[src/lib/host_options.zig]

    rc --> regions
    rc --> object
    perceus --> regions
    perceus --> object
    perceus --> td
    perceus --> pageset
    incremental --> regions
    incremental --> object
    incremental --> td
    incremental --> pageset
    epoch --> regions
    epoch --> object
    compact --> regions
    td --> pageset
    pageset --> regions
    collectors --> abi
    collectors --> host
    regions --> leak
    regions --> opts
    leak --> opts
    host --> util
```

## Public contract

| Path | Purpose |
|---|---|
| [`zgc.h`](../zgc.h) | The C interface: `ZGC_API_VERSION`, `ZgcVTab`, the header bit masks, the collector functions, `ZgcStats`, and the symbols the runtime provides. |
| [`src/zgc.zig`](../src/zgc.zig) | Zig mirror of the header: `api_version`, `CNT_MASK`, `COLOR_SHIFT`, `BUF_BIT`, the four colors, `TRAV_*`, `VTab`, `Stats`, `VTAB_OFFSET`. Exposed as the `zgc` module. |

A change to an exported signature or to the object layout requires a bump of `ZGC_API_VERSION`.

## C reference collectors

Each is one translation unit that a C consumer compiles together with its runtime and program.

| Path | Purpose | Includes |
|---|---|---|
| [`rc/gc.c`](../rc/gc.c) | Plain reference counting, no cycle collector. | `common/regions.inc` |
| [`perceus/gc.c`](../perceus/gc.c) | Synchronous trial deletion over the tracing region. | `regions.inc`, `object.inc`, `trial_deletion.inc` |
| [`incremental/gc.c`](../incremental/gc.c) | Trial deletion over slices of the root buffer under `ZGC_BUDGET_US`. | `regions.inc`, `object.inc`, `trial_deletion.inc` |
| [`epoch/gc.c`](../epoch/gc.c) | Deferred RC with a background collector thread. Has its own slab allocator. | `zgc.h`, `object.inc` |
| `<name>/caps` | One line of capabilities: `cycles`, `precise`, `asan`, `deferred`. `compact/caps` exists although `compact` has no C file. | |

Shared C includes in [`common/`](../common):

| Path | Purpose |
|---|---|
| `regions.inc` | The RC and tracing regions and `rt_gc_mem_*`. Switches: `RT_LEAKCHECK`, `RT_POOL`, `RT_PLAIN_MALLOC`. |
| `object.inc` | Header and vtable accessors, colors, a pointer stack. |
| `trial_deletion.inc` | MarkGray, Scan and CollectWhite passes, the adaptive threshold, generations. |
| `page_set.inc` | Bitmap set of object addresses, included by `trial_deletion.inc`. |
| `standalone_host.c` | The runtime symbols of `zgc.h` for running the C collectors, tests and benchmarks without a consumer runtime. Runs a collection at exit and prints the `gc-stats:` line when `ZGC_STATS` is set. Not part of a collector. |

## Zig collectors

Every collector exports the full `zgc.h` function set with `pub export fn` and declares
`pub const name` and `pub const caps`. Functions a collector does not support are still exported:
outside `epoch`, the deferred-RC log calls `rt_gc_log_inc` and `rt_gc_log_dec` panic and
`rt_gc_write_barrier` does nothing.

| Path | Purpose | Notes |
|---|---|---|
| [`src/rc.zig`](../src/rc.zig) | Port of `rc/gc.c`. | The only archive that exports `rt_rc_try_alloc` ([[FALLIBLE_RC]]). |
| [`src/perceus.zig`](../src/perceus.zig) | Port of `perceus/gc.c`. | Exports `generations_enabled` and `consumer_metadata_mask`; `-Dperceus-generations=false` selects the non-generational mode that leaves header bits 35-63 to the embedder. |
| [`src/incremental.zig`](../src/incremental.zig) | Interleaved trial deletion that never modifies the counts. | A different algorithm from the C file ([[zig-port#incremental: interleaved trial deletion]]). Also exports `rt_gc_idle_step`, which is not in `zgc.h`. |
| [`src/epoch.zig`](../src/epoch.zig) | Port of `epoch/gc.c` on one collector thread. | Not built for wasm. Differences from C: [[zig-port#epoch: pauses, returned objects, slabs]]. |
| [`src/compact.zig`](../src/compact.zig) | Trial deletion over one flat candidate set. | No C original. `rt_gc_stats` returns zeros. Uses the shared pools natively and libc malloc on wasm. |

## Zig shared modules

| Path | Purpose |
|---|---|
| [`src/common/regions.zig`](../src/common/regions.zig) | The RC and tracing regions. Keeps the C region API but has its own pool: 16 KiB single-class pages and a stock of empty pages shared by all classes ([[zig-port#Pool]]). Reads the build options `leakcheck`, `pool` and `plain_malloc`. |
| [`src/common/object.zig`](../src/common/object.zig) | Port of `object.inc`: header and vtable accessors and `PtrStack`. |
| [`src/common/trial_deletion.zig`](../src/common/trial_deletion.zig) | Port of `trial_deletion.inc`. Reads class layouts from the vtable `cyclic` slot when it holds one, and calls `trav` otherwise. |
| [`src/common/page_set.zig`](../src/common/page_set.zig) | `PageSet`: one bit per 8 bytes of each 16 KiB page that holds a member. |

## Hosts and build glue

| Path | Purpose |
|---|---|
| [`src/host.zig`](../src/host.zig) | Standalone host: exports `rt_nanos`, `rt_panic`, `rt_gc_note_pause`, `rt_rel_draining`, `rt_relo_owner` and `rt_trav_mode`, and keeps a pause histogram for percentiles. Used by the test and benchmark executables. |
| [`src/runtime_host.zig`](../src/runtime_host.zig) | Consumer adapter: declares the same symbols `extern`, so they come from the consumer's runtime. Used by `gc-libs` and `gc-bc`. |
| [`src/lib/host_util.zig`](../src/lib/host_util.zig) | Allocation, environment and peak-RSS helpers shared by both hosts. |
| [`src/lib/host_options.zig`](../src/lib/host_options.zig) | Re-exports the build options from a `gc_options` module, with a default for `perceus_generations`. |
| [`src/lib/leakcheck.zig`](../src/lib/leakcheck.zig) | Calls the runtime's `rt_leak_obj` when `-Dleakcheck` is set, and nothing otherwise. |
| [`build.zig`](../build.zig) | Declares the modules, the test, bench, library and bitcode steps, and `configureCollector` for consumer builds. See [[Build]]. |

`host.zig` and `runtime_host.zig` must not be linked into the same executable.

## Tests

| Path | Purpose |
|---|---|
| [`tests/native/suite.zig`](../tests/native/suite.zig) | The shared suite, built once per collector as `gc-test-<gc>`. |
| [`tests/native/compact.zig`](../tests/native/compact.zig) | The suite for `compact`, which keeps no statistics. |
| `tests/native/epoch_c_address_space.c` | Drives the C `epoch` collector with page addresses above 2^47. |
| `tests/native/incremental_c_buffer_invariants.c` | Checks the C `incremental` collector's deferred root membership. |
| `tests/native/c_lost_object.c` | Drives a minor collection of the C `perceus` and `incremental` collectors whose garbage releases the last reference to an old object. |
| `tests/native/runtime_host_link.zig`, `runtime_host_stub.c` | Link one `gc-libs` archive against a stub runtime. |
| `tests/native/fallible_rc_link.c` | Calls `rt_rc_try_alloc` in the Zig plain RC archive from C. |
| `tests/native/rt_leak_obj_stub.c` | Supplies `rt_leak_obj` for the regions unit tests. |
| [`tests/archive/`](../tests/archive) | The original C tests (`gc_unit.c`, `traversal.c`, `one_pass.c`), run by `bench/perf/check.sh`. |

More in [[tests/native/README|tests/native/README]].

## Benchmarks

| Path | Purpose |
|---|---|
| [`bench/native/`](../bench/native) | Zig workloads built per collector: `ops`, `cycles`, `phases`, `churn`, `drop`. `cycles.sh` runs every cycles scenario. |
| [`bench/ops/`](../bench/ops) | `ops.c`, the C per-operation micro-benchmark. |
| [`bench/workloads/`](../bench/workloads) | C ports of the workload scenarios, with `build.sh`, `run.py` (Linux only) and `report.py`. |
| [`bench/perf/`](../bench/perf) | `run.sh` (wall time and peak RSS), `summary.py`, `check.sh`. |
| [`bench/third_party/boehm/`](../bench/third_party/boehm) | A collector wrapper over bdwgc, used only as a benchmark baseline. |
| [`bench/results/`](../bench/results) | Recorded TSV results and comparisons. |
| [`suites/`](../suites) | zbmk suite files: `vs-boehm.toml`, `collectors.toml`, `smoke.toml` ([[ZBMK]]). |
| [`docs/benchmarks/charts/zgc_charts.py`](benchmarks/charts/zgc_charts.py) | Draws the published SVG charts from `docs/benchmarks/zgc/summary.json`. |
| [`artifacts/`](../artifacts) | Frozen logs and JSON from earlier measurement runs. |

Details: [[bench/README|bench/README]], [[bench/ops/README|bench/ops/README]] and
[[bench/perf/README|bench/perf/README]].

## Scripts

| Path | Purpose |
|---|---|
| [`scripts/wasm/`](../scripts/wasm) | `wasi.mjs`, a dependency-free WASI preview1 host, and `run.mjs`, which runs a `wasm32-wasi` binary and passes `ZGC_*` variables through. |
| [`scripts/macos/`](../scripts/macos) | Local Mac C baseline, Zig regression and bench scripts, and `compare.py`. |
| `scripts/zbmk_bench.py`, `scripts/zbmk_invoke.py` | The zbmk runner behind the `mise` bench tasks. |
| `scripts/release_version.py` | Version computation for the Release workflow. |
| `scripts/test_*.py` | Unit tests for the Python scripts. |

The Mac workflow is described in [[scripts/macos/README|scripts/macos/README]].
