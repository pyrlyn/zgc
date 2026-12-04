<h1><picture><source media="(prefers-color-scheme: dark)" srcset="brand/logo-dark.svg"><img src="brand/logo.svg" width="32" height="32" alt="" align="absmiddle"></picture> zgc: General-purpose garbage collector (GC)</h1>

`zgc` ([pyrlyn/zgc](https://github.com/pyrlyn/zgc)) is a general-purpose garbage collection and memory management library implemented in Zig and C. It provides interchangeable collectors for language runtimes and native applications that implement the object and ownership contract in [`kxgc.h`](kxgc.h). Existing integrations include [ZKotlin](https://github.com/pyrlyn/zkotlin) and [Stator](https://github.com/pyrlyn/stator). The Zig package name remains `kxgc` for compatibility.

## Benchmarks

zgc collectors vs [Boehm GC](https://github.com/bdwgc/bdwgc) 8.2.12 on C ports of the GC micro benchmarks
(`bench/micro/*.kt`, same sizes, `kxgc.h` code shape). Medians of 5 runs; lower is better.

**Environment.** Lima VM (`vz`, aarch64) with Ubuntu 26.04 LTS (Linux 7.0.0-28), 2 vCPU and 4 GiB RAM,
on an Apple M3 Max host. The VM keeps the runs away from host noise. Compilers: clang 21.1.8 (`-O3
-flto` for the C collectors and Boehm's wrapper) and Zig 0.17.1 (`gc-libs`, ReleaseFast). Full setup,
method and every table: [docs/benchmarks/zgc/](docs/benchmarks/zgc/README.md). The same workload binaries can also be run with [zbmk](https://github.com/pyrlyn/zbmk) and drawn with [pyrlyn-charts](https://github.com/pyrlyn/benchcharts); see [docs/benchmarks/ZBMK.md](docs/benchmarks/ZBMK.md).

![Throughput and allocation latency, zgc vs Boehm](docs/benchmarks/zgc/vs-boehm-throughput-latency.svg)
![Peak and average RSS, zgc vs Boehm](docs/benchmarks/zgc/vs-boehm-memory.svg)
![GC pauses, zgc vs Boehm](docs/benchmarks/zgc/vs-boehm-pauses.svg)

All collectors and build modes against each other (C reference, Zig port, `-Dpool`, `-Dplain-malloc`):
[throughput and latency](docs/benchmarks/zgc/collectors-throughput-latency.svg),
[memory](docs/benchmarks/zgc/collectors-memory.svg), [pauses](docs/benchmarks/zgc/collectors-pauses.svg).

| workload | Boehm: time, peak RSS, p99 / max pause | best zgc (cycle-collecting) | zgc vs Boehm |
|---|---|---|---|
| `alloc_throughput` (20M short-lived objects) | 126 ms, 1.7 MiB, 0.02 ms | `zig-perceus-pool` 38.8 ms (515M allocs/s); `c-perceus` 80.6 ms | 0.31x time (0.63–0.70x without `-Dpool`), 0.7–0.8x RSS |
| `short_lived` (20k trees of depth 8) | 149 ms, 1.8 MiB, 0.03 ms | `zig-perceus-pool` 70.4 ms; `c-perceus` 197 ms | 0.47x with `-Dpool`; **Boehm wins** without it (1.31–1.43x) |
| `cyclic_garbage` (2M self loops + 500k rings) | 388 ms, 2.0 MiB, 0.09 / 0.42 ms | `zig-compact` 32.3 ms; `c-perceus` 56.9 ms, 1.4 MiB | 0.08–0.15x time, 0.7x RSS; `zig-epoch` 170 ms with **4.5 MiB peak (2.2x Boehm)** |
| `live_heap_churn` (200k live list) | 1,484 ms, 39 MiB, 17.3 / 20.9 ms | `zig-perceus` 99.8 ms; `zig-epoch` 0.08 / 5.0 ms pauses | 0.07x time, 0.36–0.45x RSS, p99 pause ~180–220x lower |
| `big_live_churn` (2M live list) | 2,110 ms, 466 MiB, 325 ms | `zig-perceus-pool` 214 ms; `zig-epoch` 99 MiB, p99 0.08 ms | 0.10x time, 0.21x RSS; `zig-compact` ≈ Boehm time |
| `huge_live_churn` (10M live list) | 4,008 ms, 1,861 MiB, 1,303 ms | `zig-epoch` 446 ms, 471 MiB, p99 0.07 ms | 0.11x time, 0.25x RSS; **`zig-compact` 4.4x slower** (17.5 s) |
| `ops.c` alloc_drop (allocation latency) | 55.6 ns | Zig port 4.7–4.9 ns, C 9.3 ns | 4–12x lower (`zig-epoch` 13.7 ns); on `rc_pair` Boehm (1.37 ns) beats the C collectors (2.27–2.80 ns), the Zig port is at 1.18 ns |

**Conclusions.**
- Every cycle-collecting zgc collector beats Boehm on time on every workload with two exceptions.
  On `short_lived` only the `-Dpool` builds of rc, perceus, incremental and compact beat it. On the
  large live heaps (`big_live_churn`, `huge_live_churn`) `compact` matches Boehm or is slower.
- On live heaps zgc uses 0.2–0.8x Boehm's peak RSS. `epoch`'s p99 pauses are 2–4 orders of magnitude
  lower than Boehm's.
- Boehm keeps a smaller peak on `cyclic_garbage` than `epoch`.
- `-Dpool` is the biggest lever for acyclic allocation: 2.3–3x faster, except `epoch`, which it does not
  change. `-Dplain-malloc` costs 1.6–3.1x on the cycle workloads for perceus, incremental and compact, and
  little for `epoch`.

**Caveats.**
- These are C ports, not real ZKotlin programs: no Perceus reuse, and ArrayList storage is allocated up front.
- The C `epoch` panics on Linux aarch64 (`heap address outside the page bitmap`: 47-bit page bitmap vs a
  48-bit VA), so epoch numbers are from the Zig port.
- The Zig port has no LTO into the program and is marked "Not performance-ready".
- `rc` leaks cycles (124 MiB on `cyclic_garbage`), and `compact` keeps no pause statistics.
- The max pause includes the exit collection.

## How consumers use this repository

The only contract is [`kxgc.h`](kxgc.h). It defines `KXGC_API_VERSION`; consumers check it at compile
time. Any change to a signature or to the object layout is a breaking change: bump the version and
update each consumer in the same pin-bump PR.

[ZKotlin](https://github.com/pyrlyn/zkotlin) pins an exact commit of this repository as a Zig package
(`kxgc` in `build.zig.zon`, with the content hash). After the package has been fetched once — or
copied into Zig's global cache — `zig build` is offline: there is no network
fetch on a normal build. ZKotlin builds the Zig collectors with `zig build gc-libs` (static
`libgc-<name>.a`, using [`src/runtime_host.zig`](src/runtime_host.zig) so the collector links against
ZKotlin's `compiler/runtime/runtime.c`) or `zig build gc-bc` (LLVM bitcode for `--target=js`).
C collectors remain in this tree and can still be compiled together with the program
(`--gc-runtime=c`).

Other consumers (for example [pyrlyn/stator](https://github.com/pyrlyn/stator)) depend on the same
`kxgc` package the same way.

## Working on the GC

The native Zig suite is standalone in this repository (official Zig **0.17.1**):

```
zig version                         # must print 0.17.1
zig build test                      # native suite, all collectors, plus gc-libs / gc-bc / runtime_host link
zig build test -Dgc=perceus         # one collector
zig build test -Dleakcheck          # region tags, counters, traversal validation
zig build test -Dpool               # pool the RC region natively
zig build test -Dplain-malloc       # malloc for the tracing region (and RC on wasm)
zig build gc-libs                   # libgc-{epoch,perceus,incremental,compact,rc}.a
zig build gc-bc                     # libgc-*.bc for --target=js
zig build --release=fast
./zig-out/bin/gc-ops-perceus 4000000
```

Kotlin-program tests and end-to-end benches still need a ZKotlin checkout; run them there against a
pin of this repository (`compiler/test.sh` and the GC / wasm / js benches). To release a GC change:
merge it here, then open a ZKotlin PR that bumps the `kxgc` package pin and runs those suites.

## Overview

The memory manager is a separate, replaceable component. The runtime (`compiler/runtime/runtime.c`) and
the code generated by `zkotlinc` use only the interface in [`kxgc.h`](kxgc.h); one implementation is
linked into every program.

| `--gc=` | Implementation | Cycles | Notes |
|---|---|---|---|
| `perceus` | [`perceus/gc.c`](perceus/gc.c) | collected | Perceus-style RC + synchronous trial-deletion cycle collector over the tracing region (Bacon & Rajan). The original built-in GC. |
| `incremental` | [`incremental/gc.c`](incremental/gc.c) | collected | `perceus` with the root buffer processed in slices of 64 under a per-step time budget (`KX_GC_BUDGET_US`, default 500 us); falls back to one pass when a single slice already exceeds the budget. Steps are minor (stop at old objects) or major, with perceus' generation rules ([docs/architecture.md](docs/architecture.md#6-incremental-collector)). The Zig port ([`src/incremental.zig`](src/incremental.zig)) is another algorithm: trial deletion that leaves the counts alone and runs between any two objects of its work, so a step stays within the budget whatever the size of the live graph; it also runs as wasm32-wasi under JS ([docs/zig-port.md](docs/zig-port.md#incremental-interleaved-trial-deletion)). |
| `epoch` | [`epoch/gc.c`](epoch/gc.c) | collected | **Default** (also `--gc=default`). Deferred RC for possibly cyclic objects: the program logs reference operations per epoch, a background thread applies them and runs concurrent cycle detection with Delta/Sigma validation. See [`docs/architecture.md`](docs/architecture.md#7-epoch-collector-deferred-rc-background-cycle-collection). |
| `rc` | [`rc/gc.c`](rc/gc.c) | leak | Same RC and regions, no cycle collector. Baseline for the collector's cost. |
| `compact` | [`src/compact.zig`](src/compact.zig) (Zig only; [`compact/caps`](compact/caps)) | collected | Small synchronous trial-deletion collector with no statistics and no clock. ZKotlin's default for `--target=js`, where (on wasm) its objects come from libc malloc with no pool; natively they come from the shared region pools like every other collector's. |

Full description (object layout, RC + Perceus, regions, cycle collector, ownership rules):
[`docs/architecture.md`](docs/architecture.md).

## Native Zig port (in progress)

Zig **0.17.1** (official latest 0.17, 2026-11-02,
https://ziglang.org/download/). Not `0.17.0` via mise and not `0.18.0-dev`
(master). C sources remain the immutable reference (SHA
`21f34a960f8b56d1dcdf1ab55b8e5e14e4e8ff31`). Status:
[`docs/zig-port.md`](docs/zig-port.md). **Not performance-ready.**

```
zig version                         # must print 0.17.1
zig build test                      # native suite, all collectors
zig build --release=fast
./zig-out/bin/gc-ops-perceus 4000000
```

Local Mac C vs Zig (same machine only): [`scripts/macos/`](scripts/macos/).
Mac C medians already reported:
[`artifacts/macos-local/c-reported/`](artifacts/macos-local/c-reported/).
Paired Mac Zig timings are not in this repo yet. Linux VM logs are not Mac.

## Layout

| path | contents |
|---|---|
| `kxgc.h` | the interface between generated code, runtime and implementation |
| `common/regions.inc` | RC and tracing regions, `rt_gc_mem_*` (RC implementations) |
| `common/object.inc` | header/vtable accessors, colors, pointer stack |
| `common/trial_deletion.inc` | MarkGray / Scan / CollectWhite passes and the adaptive threshold |
| `<name>/gc.c`, `<name>/caps`, `<name>/config.sh` | C reference implementation |
| `src/` | native Zig collectors (same ABI), plus `src/runtime_host.zig`, `src/lib/` and `src/compact.zig` |
| `tests/` | unit and Kotlin tests for every implementation |
| `tests/native/` | Zig suite against the Zig collectors |
| `docs/` | architecture, plans |
| `artifacts/` | frozen C baseline and Zig bench logs |

## Environment variables

| variable | when | effect |
|---|---|---|
| `ZGC` | compile | default for `--gc` (unset: `epoch`) |
| `ZGC_DIR` | compile | directory with implementations |
| `KX_GC_STATS=1` | run | print GC statistics to stderr at exit |
| `KX_GC_BUDGET_US` | run | per-step budget of `incremental` (default 500). In the Zig port a step is the budget plus one batch of candidates, see [docs/zig-port.md](docs/zig-port.md#incremental-interleaved-trial-deletion) |
| `KX_GC_FREE_BUDGET_US` | run | `epoch`: freeing budget per epoch boundary (default half of `KX_GC_TARGET_PAUSE_US`: 1500; in the Zig port a quarter of the target, which defaults to 1000: 250) |
| `KX_GC_THREADS` | run | `epoch`: collector threads (default min(cores, 4)) |
| `KX_GC_MAX_QUEUED` | run | `epoch`: logs the collector may lag before the program waits (default: adaptive, 2-16) |
| `KX_GC_EXIT_DRAIN` | run | `epoch`: `1` drains the queue at exit in any build |
| `KX_GC_EARLY_SCAN` | run | C `epoch`: queued log entries early validation may scan for a candidate batch before it waits for the queue (default 32 x 32768; 0 disables early validation) |
| `KX_GC_EARLY_SCAN_PER_MEMBER` | run | C `epoch`: at most this many queued entries per batch member, too (default 2; 0: no such bound) |

`ZGC` and `ZGC_DIR` are the canonical names used by `zkotlinc`. The deprecated `ZKOTLIN_GC` and `ZKOTLIN_GC_DIR`
names, and after them `NEWKOTLIN_GC` and `NEWKOTLIN_GC_DIR`, are still read when the new name is unset or empty.
(`ZKOTLIN_BDWGC_DIR`, with `NEWKOTLIN_BDWGC_DIR` as its fallback, is the Boehm benchmark helper's variable.)

## Selecting an implementation

```sh
bin/zkotlinc --gc=perceus Main.kt -o main    # or: --gc perceus
ZGC=rc bin/zkotlinc Main.kt -o main          # default when --gc is absent
bin/zkotlinc Main.kt -o main                 # epoch (no --gc, no ZGC)
bin/zkotlinc --gc=perceus Main.kt -o main    # the pre-epoch default collector
```

ZKotlin's native default is `DEFAULT_GC` in `compiler/src/driver/Main.kt` (`epoch`). `--gc=default` / `ZGC=default`
resolve to that default. The old default collector is `perceus` (renamed from `default`; result files in `bench/results`
recorded before the rename label it `default`).

`zkotlinc` compiles `<name>/gc.c` (C) or `src/<name>.zig` (Zig) together with the runtime and the program in one
`clang -O3 -flto` invocation, so the default implementation is inlined exactly as before (no extra cost).
`ZGC_DIR` overrides the directory with implementations (default: `<runtime dir>/../gc`).

## Interface (`kxgc.h`)

- Objects: `rt_alloc` / `rt_free` (acyclic classes), `rt_alloc_trace` / `rt_free_trace` (possibly cyclic
  classes), `rt_cc_possible_root` (traced object decremented to a non-zero count), `rt_cc_dead`.
- Runtime storage that may hold references (ArrayList storage, HashMap values, arrays):
  `rt_gc_mem_alloc` / `calloc` / `realloc` / `free`, so a tracing collector sees every reference.
- `rt_gc_collect` (also at exit), `rt_gc_name`, `rt_gc_stats` (collections, reclaimed, total/max pause).
  `KX_GC_STATS=1 ./program` prints them to stderr at exit.
- Object layout shared with the code generator: header word (low 32 bits = count, bits 32-33 color,
  bit 34 buffered) and vtable `{rel, trav, relo, freemem, cyclic}`. Retain/release fast paths stay
  inlined in generated code; an implementation that never sets the buffered bit gets plain RC.

## Adding an implementation

Create `<name>/gc.c` (C) or `src/<name>.zig` (Zig) implementing every function in `kxgc.h` (`common/regions.inc` provides
the RC regions, `common/object.inc` + `common/trial_deletion.inc` the cycle collector passes), a `caps` file (`cycles`, `precise`, `asan`: what the tests may expect) and, if it needs
extra clang flags, a `config.sh` that prints them. `tests/` (C via the Zig runner) and `zig build test` (native Zig) picks it up automatically.

## Tests

Native Zig tests are `zig build test` (see above). C-interface and Kotlin-program tests still live under
`tests/` and are run from a ZKotlin checkout against a pin of this repository (they need `zkotlinc`
and `runtime.c`). Tests marked `// gc-needs: cycles` are skipped for implementations that do not reclaim cycles.
`GCS="perceus rc"` limits the C/Kotlin set.

**All new GC tests are written in Zig** in [`tests/zig`](tests/zig/README.md): a 1:1 port of `run.sh`
(`zig build ported`, verified against it by `compare.sh`), new unit tests of the C interface
(`zig build gc`), coverage (`zig build coverage`) and source-level mutation testing (`tests/zig/mutation`).

Benchmarks comparing implementations: [`bench/`](bench/README.md).

## License

Apache License 2.0 — see [LICENSE](LICENSE).

For embedders of the **plain Zig RC** archive, the optional
[`rt_rc_try_alloc` API](docs/FALLIBLE_RC.md) returns NULL on allocation
failure rather than invoking the existing fatal OOM callback. Successful
blocks use the original `rt_free` path. Existing APIs and collector
selection are unchanged.


## Releasing

Use **Actions → Release → Run workflow** on `main`:

1. Choose `prepare` and `initial` for the first `v0.1.0` release, or choose
   `major`, `minor`, or `patch` for subsequent releases. The workflow creates
   a version-only branch and PR, updating the Zig package version and
   `RELEASE_VERSION`. It explicitly dispatches CI for the branch because
   PRs created by the workflow token do not trigger ordinary PR workflows.
2. Review and merge the PR through the normal checks, then wait for **CI** on
   the exact merged commit in `main`.
3. Run the workflow again with `publish` and the merged version PR number.
   It checks version agreement, ancestry, PR contents, and both exact Linux and
   macOS CI jobs before creating an immutable tag target and GitHub Release.

The repository must permit Actions to create pull requests. No release is
published by the preparation step, and the workflow does not merge PRs.
The C ABI version is independent of the package/release version.
