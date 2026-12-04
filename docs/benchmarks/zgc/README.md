# zgc collectors vs Boehm GC (bdwgc)

Measured 2026-12-02, 18:55–19:12 EET, on `main` at `bcf60e5` plus the harness in
[`bench/workloads/`](../../../bench/workloads/). All numbers come from these runs. Raw data:
[`raw.jsonl`](raw.jsonl). Medians: [`summary.csv`](summary.csv), [`ops.csv`](ops.csv). Every table:
[`tables.md`](tables.md).

## Environment

| | |
|---|---|
| VM | Lima `zjit-bench` (limactl 2.2.0), `vmType: vz`, aarch64, template `ubuntu-26.04`, no host mounts |
| Guest OS | Ubuntu 26.04 LTS, Linux 7.0.0-28-generic |
| Resources | 2 vCPU, 4 GiB RAM (MemTotal 3.8 GiB), 12 GiB disk, no swap |
| Host | Apple M3 Max, 64 GiB, macOS 27.0.1 (only the VM ran benchmarks) |
| Load | 1-minute load average ≤ 1.6 during the runs. The epoch collector thread counts toward it |
| C compiler | Ubuntu clang 21.1.8: `-O3 -flto -fuse-ld=lld`, with the collector compiled together with the program, as `zkotlinc` does |
| Zig | 0.17.1 (official tarball). `zig build gc-libs` (ReleaseFast static libs, no LTO), linked into the same C drivers with `clang -O3` |
| Boehm | bdwgc 8.2.12 (the version `bench/third_party/boehm/mise.toml` pins), built from the release tarball with clang `-O2` and default `configure` (POSIX threads) |
| Runtime | `artifacts/c-baseline/host/kx_runtime_host.c` at the recorded benchmark revision (clock, panic, pause percentiles, exit collection) |

The VM keeps the runs away from host noise. Its 2 vCPUs and 4 GiB match the zjit benchmarks run on the same VM.

## Method

- **Workloads** ([`bench/workloads/workloads.c`](../../../bench/workloads/workloads.c)) are C ports of
  Kotlin reference workload fixtures (now in the ZKotlin consumer checkout). The sizes match. They use the object/ownership contract (then `kxgc.h`, now `zgc.h`) that `zkotlinc` generates,
  the way `bench/ops/ops.c` does: inline RC, or the deferred-RC log calls for `epoch`. Classes follow
  `NativeBackend.cyclic`: P, H and T are acyclic; N, D and W are possibly cyclic.
  `wide_graph_churn` is ported but was not run here, because of its time and memory on 4 GiB.
- **Runs** ([`run.py`](../../../bench/workloads/run.py)): one warm-up, then 5 timed runs per (case,
  configuration), interleaved over configurations, with `KX_GC_STATS=1` at the recorded revision (now `ZGC_STATS=1`). Each value is the median of
  the 5 runs.
  - **time**: the program's own `nanos=`, covering the same region as the Kotlin `t0..t1`.
  - **Malloc/s**: objects allocated divided by time.
  - **peak RSS**: the program's `VmHWM`.
  - **average RSS**: one extra run, sampled from `/proc/<pid>/statm` every 2 ms.
  - **pauses**: the collector's `gc-stats` line (max and p99).
- **Per-operation costs** (`bench/ops/ops.c`, N = 4,000,000, 5 rounds): `alloc_drop` is the allocation
  latency (allocate and drop one object). `rc_pair`, `field_store` and `lru_move` are mutator costs.
- **Configurations** (every collector and mode found in the code):
  - C reference: `c-perceus`, `c-incremental`, `c-rc`, `c-epoch` and `c-epoch-t1`
    (`KX_GC_THREADS=1` at the recorded revision; now `ZGC_THREADS=1`). The two `c-epoch` builds do not run here; see Caveats.
  - Zig port: `zig-{rc,perceus,incremental,epoch,compact}` in three modes: default, `-pool` (`-Dpool`)
    and `-plain-malloc` (`-Dplain-malloc`).
  - Baseline: `c-boehm` (`bench/third_party/boehm`).
- **Reproduce** (inside the VM, from the repository root):
  `BDWGC_DIR=... OUT=~/zgc-bin OPT="-O3 -flto -fuse-ld=lld" bench/workloads/build.sh`, then
  `bench/workloads/run.py --bin-dir ~/zgc-bin --out ~/zgc-results --configs ...`, then
  `bench/workloads/report.py ~/zgc-results/raw.jsonl docs/benchmarks/zgc`.

## Charts

zgc vs Boehm: [throughput and latency](vs-boehm-throughput-latency.svg), [memory](vs-boehm-memory.svg),
[pauses](vs-boehm-pauses.svg). All collectors and modes against each other:
[throughput and latency](collectors-throughput-latency.svg), [memory](collectors-memory.svg),
[pauses](collectors-pauses.svg).

Each chart also has a PNG with the same name. They are drawn by
[`charts/zgc_charts.py`](../charts/zgc_charts.py) from `summary.json` with the shared
[pyrlyn-charts](https://github.com/pyrlyn/benchcharts) library (Python standard library only). Install it
with `python3 -m pip install -r docs/benchmarks/charts/requirements.txt` and regenerate them with
`python3 docs/benchmarks/charts/zgc_charts.py` (`report.py` calls it too). CI regenerates the SVGs and fails
if they differ from the committed ones. The SVG is always written; the
PNG needs Chrome or Chromium, `rsvg-convert`, `resvg` or `cairosvg`, and is skipped with a warning if none is
installed. Accent blue is zgc, gray is Boehm GC.

## Comparison with `bench/zig/baselines.zon`

`baselines.zon` holds real `zkotlinc` programs, C epoch on an Apple M3 Max at load 4.5–11. Absolute
numbers differ, so compare the epoch / Boehm time ratios.

| case | baselines.zon (C epoch, Mac) | here (Zig epoch, VM) |
|---|---:|---:|
| alloc_throughput | 0.45x | 0.69x |
| cyclic_garbage | 0.51x | 0.44x |
| live_heap_churn | 0.37x | 0.15x |
| big_live_churn | 0.49x | 0.13x |
| huge_live_churn | 0.46x | 0.11x |

The direction matches everywhere: epoch is faster than Boehm. The gap is larger on the big heaps here.
`cyclic_garbage` peak RSS is still above Boehm, as `baselines.zon` notes (4.1 vs 3.4 MiB there, 4.5 vs
2.0 MiB here).

## Caveats

- **C ports, not real ZKotlin programs.** There is no Perceus reuse and no drop-at-last-use, and
  ArrayList storage is allocated once at full size. The ports follow the generated code shape but
  are not compiler output.
- **The C `epoch` does not run on Linux aarch64.** It panics with `epoch GC: heap address outside the
  page bitmap`, because its page bitmap covers a 47-bit address space and this kernel maps the heap
  above it (48-bit VA). It ran on macOS. Epoch numbers here are therefore from the Zig port.
- **The Zig port has no LTO into the program.** It is a static library with `lto = none`, while the C
  collectors are LTO-compiled with the driver. The README marks the port "Not performance-ready".
- **`rc` never collects cycles.** Its speed and memory on the cyclic workloads include leaked garbage
  (for example 124 MiB on `cyclic_garbage`).
- **`compact` keeps no statistics.** Its pauses are unknown ("n/a"), not zero.
- **What a pause means differs by collector.** For `epoch` it is mutator time at epoch boundaries
  (frees and back-pressure); detection runs on its own thread. For Boehm it is the time between
  bdwgc's collection start and end events.
- **Max pause includes the exit collection.** The runtime runs a full collection at exit, as ZKotlin's
  `runtime.c` does, and its pause is counted. On the big heaps it can be the max pause, so p99 shows
  steady-state pauses better. RC-only collectors report 0 because they never pause.
- **No tail latency per allocation.** Allocation latency is the per-operation average from `ops.c`.
- **Small VM.** 2 vCPUs and 4 GiB, with one run set per configuration; treat ±5% as noise.
