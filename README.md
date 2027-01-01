> [!WARNING]
> **In development.** This project has no stable release yet.

<h1><picture><source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg"><img src="assets/logo.svg" width="32" height="32" align="absmiddle" alt=""></picture> zgc: General-purpose garbage collector (GC)</h1>

`zgc` ([pyrlyn/zgc](https://github.com/pyrlyn/zgc)) is a general-purpose garbage collection and memory management library implemented in Zig and C. It provides interchangeable collectors for language runtimes and native applications that implement the object and ownership contract in [`zgc.h`](zgc.h). Existing integrations include [ZKotlin](https://github.com/pyrlyn/zkotlin) and [Stator](https://github.com/pyrlyn/stator). The Zig package and ABI module are named `zgc`. See [migration notes](docs/MIGRATION.md) for the source/package naming break.

## Benchmarks

zgc collectors vs [Boehm GC](https://github.com/bdwgc/bdwgc) 8.2.12 on C ports of the GC micro benchmarks
(standalone C workloads, same sizes and public object ABI). Medians of 5 runs; lower is better.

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

The public C contract is [`zgc.h`](zgc.h). It defines `ZGC_API_VERSION`; consumers check it at compile
time. Any change to an exported signature or object layout requires an ABI version bump and coordinated consumer updates.

[ZKotlin](https://github.com/pyrlyn/zkotlin) pins an exact commit of this repository as a Zig package
(`zgc` in `build.zig.zon`, with the content hash). After the package has been fetched once — or
copied into Zig's global cache — `zig build` is offline: there is no network
fetch on a normal build. ZKotlin builds the Zig collectors with `zig build gc-libs` (static
`libgc-<name>.a`, using [`src/runtime_host.zig`](src/runtime_host.zig) so the collector links against
ZKotlin's `compiler/runtime/runtime.c`) or `zig build gc-bc` (LLVM bitcode for `--target=js`).
C collectors remain in this tree and can still be compiled together with the program
(`--gc-runtime=c`).

Other consumers (for example [pyrlyn/stator](https://github.com/pyrlyn/stator)) depend on the same
`zgc` package the same way.

## Working on the GC

The native Zig suite is standalone in this repository (official Zig **0.17.1**):

```
zig version                         # must print 0.17.1
zig build test                      # native suite, all collectors, plus gc-libs / gc-bc / runtime_host link
zig build test -Dgc=perceus         # one collector
ZGC_THREADS=4 zig build test -Dgc=epoch -Depoch-spindle=true # experimental native MarkGray backend
zig build test -Dgc=perceus -Dperceus-generations=false # explicit embedded metadata mode
zig build test -Dleakcheck          # region tags, counters, traversal validation
zig build test -Dpool               # pool the RC region natively
zig build test -Dplain-malloc       # malloc for the tracing region (and RC on wasm)
zig build gc-libs                   # libgc-{epoch,perceus,incremental,compact,rc}.a
zig build gc-bc                     # libgc-*.bc for --target=js
zig build --release=fast
./zig-out/bin/gc-ops-perceus 4000000
```

Language-specific integration tests belong in their consuming projects. In particular, the Kotlin fixtures and compiler-based harnesses are maintained in [ZKotlin native/gc/c](https://github.com/pyrlyn/zkotlin/tree/main/native/gc/c). Existing consumer pins remain immutable; update them through tested consumer PRs.

### Experimental native Epoch/Spindle backend

The default Epoch implementation stays single-collector-thread and does not
fetch Spindle. An opt-in native build with `-Depoch-spindle=true` pins the
Apache-2.0 Spindle package to an exact commit and uses its persistent
state-machine pool for bounded background major MarkGray ranges, selected
by measured work and a conservative cost policy. Synchronous full-cycle
collection retains Epoch’s serial MarkGray path. Set `ZGC_THREADS=1`
to keep the serial path; higher values include the collector and helpers.
Scan, log application, validation, object destruction and the C ABI remain
unchanged. Requires thread-safe traversal callbacks as for concurrent Epoch;
this is not a new default or a performance guarantee. If Zig 0.17.1 cannot
fetch the immutable package URL, run `python3 scripts/fetch_spindle.py` from
the checkout to prewarm and verify its package cache, then repeat the build. See
[initial experiment](docs/benchmarks/ZGC-SPINDLE.md) and
[adaptive follow-up](docs/benchmarks/ZGC-SPINDLE-ADAPTIVE.md).

### Embedded Zig Perceus header metadata

By default every collector owns upper header bits beyond the common count/color/
buffered fields. A runtime that owns these bits can explicitly select the
non-generational **Zig Perceus** mode (`-Dperceus-generations=false`) and import
the matching module with `gc_options.perceus_generations = false`. In this mode,
trial deletion remains synchronous and precise, but it neither interprets nor
writes bits 35–63. The module exports `generations_enabled` and
`consumer_metadata_mask` so embedders can verify the contract at compile time.
This option does not change other collectors or the default mode.

## Overview

The memory manager is a separate, replaceable component. The consumer runtime and generated or native code use the interface in [`zgc.h`](zgc.h); one implementation is linked into each program.

| `--gc=` | Implementation | Cycles | Notes |
|---|---|---|---|
| `perceus` | [`perceus/gc.c`](perceus/gc.c) | collected | Perceus-style RC + synchronous trial-deletion cycle collector over the tracing region (Bacon & Rajan). The original built-in GC. |
| `incremental` | [`incremental/gc.c`](incremental/gc.c) | collected | `perceus` with the root buffer processed in slices of 64 under a per-step time budget (`ZGC_BUDGET_US`, default 500 us); falls back to one pass when a single slice already exceeds the budget. Steps are minor (stop at old objects) or major, with perceus' generation rules ([docs/architecture.md](docs/architecture.md#6-incremental-collector)). The Zig port ([`src/incremental.zig`](src/incremental.zig)) is another algorithm: trial deletion that leaves the counts alone and runs between any two objects of its work, so a step stays within the budget whatever the size of the live graph; it also runs as wasm32-wasi under JS ([docs/zig-port.md](docs/zig-port.md#incremental-interleaved-trial-deletion)). |
| `epoch` | [`epoch/gc.c`](epoch/gc.c) | collected | **Default** (also `--gc=default`). Deferred RC for possibly cyclic objects: the program logs reference operations per epoch, a background thread applies them and runs concurrent cycle detection with Delta/Sigma validation. See [`docs/architecture.md`](docs/architecture.md#7-epoch-collector-deferred-rc-background-cycle-collection). |
| `rc` | [`rc/gc.c`](rc/gc.c) | leak | Same RC and regions, no cycle collector. Baseline for the collector's cost. |
| `compact` | [`src/compact.zig`](src/compact.zig) (Zig only; [`compact/caps`](compact/caps)) | collected | Small synchronous trial-deletion collector with no statistics and no clock. ZKotlin's default for `--target=js`, where (on wasm) its objects come from libc malloc with no pool; natively they come from the shared region pools like every other collector's. |

Full description (object layout, RC + Perceus, regions, cycle collector, ownership rules):
[`docs/architecture.md`](docs/architecture.md).
All documentation, as an Obsidian vault: [`docs/Home.md`](docs/Home.md).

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
| `zgc.h` | the interface between generated code, runtime and implementation |
| `common/regions.inc` | RC and tracing regions, `rt_gc_mem_*` (RC implementations) |
| `common/object.inc` | header/vtable accessors, colors, pointer stack |
| `common/trial_deletion.inc` | MarkGray / Scan / CollectWhite passes and the adaptive threshold |
| `<name>/gc.c`, `<name>/caps`, `<name>/config.sh` | C reference implementation |
| `src/` | native Zig collectors (same ABI), plus `src/runtime_host.zig`, `src/lib/` and `src/compact.zig` |
| `tests/` | language-independent C and native Zig tests |
| `tests/native/` | Zig suite against the Zig collectors |
| `docs/` | architecture, plans |
| `artifacts/` | frozen C baseline and Zig bench logs |

## Environment variables

| variable | when | effect |
|---|---|---|
| `ZGC_STATS=1` | run | print GC statistics to stderr at exit |
| `ZGC_BUDGET_US` | run | per-step budget of `incremental` (default 500). In the Zig port a step is the budget plus one batch of candidates, see [docs/zig-port.md](docs/zig-port.md#incremental-interleaved-trial-deletion) |
| `ZGC_FREE_BUDGET_US` | run | `epoch`: freeing budget per epoch boundary (default half of `ZGC_TARGET_PAUSE_US`: 1500; in the Zig port a quarter of the target, which defaults to 1000: 250) |
| `ZGC_THREADS` | run | `epoch`: collector threads (default min(cores, 4)) |
| `ZGC_MAX_QUEUED` | run | `epoch`: logs the collector may lag before the program waits (default: adaptive, 2-16) |
| `ZGC_EXIT_DRAIN` | run | `epoch`: `1` drains the queue at exit in any build |
| `ZGC_EARLY_SCAN` | run | C `epoch`: queued log entries early validation may scan for a candidate batch before it waits for the queue (default 32 x 32768; 0 disables early validation) |
| `ZGC_EARLY_SCAN_PER_MEMBER` | run | C `epoch`: at most this many queued entries per batch member, too (default 2; 0: no such bound) |

The C and the Zig collectors read a number the same way: an optional sign and decimal digits, nothing
else. A negative number counts as 0. A value that is not a number (`abc`, `5ms`, empty) or does not fit
64 bits counts as not set, so the default applies. Each variable is read once.

## Selecting an implementation

Link one C implementation (`<name>/gc.c`) and provide the host callbacks in
`zgc.h`, or build the Zig static archives with `zig build gc-libs -Dgc=<name>`
and link the corresponding `libgc-<name>.a`. The consumer decides which collector
to select. Compiler-specific command-line flags live in that compiler's docs.

## Interface (`zgc.h`)

- Objects: `rt_alloc` / `rt_free` (acyclic classes), `rt_alloc_trace` / `rt_free_trace` (possibly cyclic
  classes), `rt_cc_possible_root` (traced object decremented to a non-zero count), `rt_cc_dead`.
- Runtime storage that may hold references (ArrayList storage, HashMap values, arrays):
  `rt_gc_mem_alloc` / `calloc` / `realloc` / `free`, so a tracing collector sees every reference.
- `rt_gc_collect` (also at exit), `rt_gc_name`, `rt_gc_stats` (collections, reclaimed, total/max pause).
  `ZGC_STATS=1 ./program` prints them to stderr at exit.
- Object layout shared with the code generator: header word (low 32 bits = count, bits 32-33 color,
  bit 34 buffered) and vtable `{rel, trav, relo, freemem, cyclic}`. Retain/release fast paths stay
  inlined in generated code; an implementation that never sets the buffered bit gets plain RC.

## Adding an implementation

Create `<name>/gc.c` (C) or `src/<name>.zig` (Zig) implementing every function in `zgc.h` (`common/regions.inc` provides
the RC regions, `common/object.inc` + `common/trial_deletion.inc` the cycle collector passes), a `caps` file (`cycles`, `precise`, `asan`: what the tests may expect) and, if it needs
extra clang flags, a `config.sh` that prints them. `tests/` (C via the Zig runner) and `zig build test` (native Zig) picks it up automatically.

## Tests

Native Zig tests are `zig build test` (see above); C reference checks use
`bench/perf/check.sh` with the standalone C host. Compiler-specific integration
tests are maintained and run by the respective consumer.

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
   It requires that this PR is an ancestor of the current main, the version is
   unchanged, and both Linux/macOS CI jobs succeeded on that exact current main
   push commit. It tags that verified commit, including any later approved fixes;
   a change to main during dispatch/checks fails closed.

The repository must permit Actions to create pull requests. No release is
published by the preparation step, and the workflow does not merge PRs.
The C ABI version is independent of the package/release version.
