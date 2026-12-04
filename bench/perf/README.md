# Wall-time / peak-RSS benchmark and correctness gate

`run.sh` measures every collector the way a user sees it: process wall time and peak RSS
(`/usr/bin/time -l` on macOS, `-v` on Linux), median of `RUNS` (default 5) runs after one warm-up.

| suite | program | collectors | sizes (small / medium / large) |
|---|---|---|---|
| `c` | `bench/ops/ops.c` (C collectors, `clang -O3 -flto`, host stub `artifacts/c-baseline/host`) | rc perceus incremental epoch | N = 100k / 1M / 4M ops |
| `zig` | `bench/native/ops.zig` | all Zig collectors | N = 100k / 1M / 4M ops |
| `zig` | `bench/native/churn.zig` (65536 live, random replace) | all | 10M / 50M / 100M iterations |
| `zig` | `bench/native/phases.zig` (size-class phases) | all | 10k / 100k / 400k live |
| `zig` | `bench/native/drop.zig` (mass death under deferred RC) | epoch | 100k / 1M / 2M live |
| `zig` | `bench/native/cycles.zig` (all scenarios in one process) | perceus incremental compact | N = 100k / 1M / 2M |
| `kt-c`, `kt-zig` | `native/gc/c/bench/micro/*.kt` from the ZKotlin checkout compiled by ZKotlin against this tree's C sources / Zig libs | epoch perceus incremental (`huge_live_churn`, `wide_graph_churn`: epoch only) | fixed |

```sh
ZKOTLIN_ROOT=~/path/to/built/zkotlin bench/perf/run.sh bench/results/perf/<name>.tsv   # full, ~10 min
QUICK=1 RUNS=3 ZKOTLIN_ROOT=... bench/perf/run.sh out.tsv                             # largest sizes only
python3 bench/perf/summary.py out.tsv                                                 # medians
python3 bench/perf/summary.py --compare before.tsv after.tsv                          # before/after table
ZKOTLIN_ROOT=... bench/perf/check.sh                                                  # tests, exit 0 = green
```

Without `ZKOTLIN_ROOT` the Kotlin suites (and the Kotlin half of `check.sh`) are skipped. The TSV keeps every
run and every metric the programs print (ns/op, checksums, pauses); `<out>.tsv.meta` records commit,
machine, toolchain and load average.

`check.sh` runs the Zig suite in all four CI allocation modes, the C unit/traversal/one-pass tests
(-O1, -O3, ASan), and with `ZKOTLIN_ROOT` every `native/gc/c/tests/{kt,epoch,incremental}/*.kt` in ZKotlin program on the C and
the Zig runtime, plus `--leak-check` builds for collectors with the `precise` capability.

## Results: perf/2x-speed-half-memory (2026-11-30)

Apple M3 Max, macOS 27.0, Zig 0.17.1, Apple clang 21. The machine was shared with other jobs
(1-minute load 8-12 during the final pair), so treat about ±10% per case as noise.

| file | what |
|---|---|
| `baseline-main-5180e36.tsv` | main before the work, 00:37 UTC (load ~11) |
| `main-5180e36-rerun-20261130.tsv` | the same main tree again, measured right before the branch (load 11-12) |
| `branch-9281913.tsv` | this branch, right after the main rerun (load 8-11) |
| `compare-main-vs-branch-9281913.md` | back-to-back pair: main rerun vs branch, per case |
| `compare-baseline-vs-branch-9281913.md` | the morning baseline vs branch |
| `claude-loop-journal.md` | the iteration journal: every hypothesis, kept or reverted, with numbers |

Geometric means over all 103 cases: **1.43x faster, peak RSS x0.91** (back-to-back pair); 1.37x and x0.90 against
the earlier baseline. The 2x / x0.5 targets were not reached. Most remaining cases are bound by work the
benchmark defines (live data: ops keeps 65536 x 40 B, phases 400k x up to 256 B, drop a 2M-object chain;
an empty macOS process is ~2.2 MiB) rather than by collector overhead.
