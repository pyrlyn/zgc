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
| `kt-c`, `kt-zig` | `bench/micro/*.kt` compiled by ZKotlin against this tree's C sources / Zig libs | epoch perceus incremental (`huge_live_churn`, `wide_graph_churn`: epoch only) | fixed |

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
(-O1, -O3, ASan), and with `ZKOTLIN_ROOT` every `tests/{kt,epoch,incremental}/*.kt` program on the C and
the Zig runtime, plus `--leak-check` builds for collectors with the `precise` capability.
