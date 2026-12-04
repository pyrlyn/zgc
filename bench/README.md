# GC benchmarks

Standalone collector measurements are described below. Historical compiler-based benchmarks and their original fixtures now live in [ZKotlin](https://github.com/pyrlyn/zkotlin/tree/main/native/gc/c/bench).

## Shared-edge traversal regression

`tests/archive/unit/traversal.c` checks live reference-count restoration, exact cycle reclamation,
and bounded traversal scratch space for a ring with 64 references per node to its successor. It also
checks a queued sibling restored by ScanBlack. The native suite and the standalone C checks run corresponding cases for `default` and
`incremental` at `-O1`, `-O3`, and under ASan. From the repository root, benchmark a larger ring with:

```sh
clang -O3 -I. tests/archive/unit/traversal.c common/standalone_host.c -o /tmp/gc-traversal
/usr/bin/time -l /tmp/gc-traversal 32768
# Add -DTEST_INCREMENTAL to select the incremental collector.
```

The explicit size enables benchmark mode (all correctness assertions remain, except the scratch-space
limit that the old collector fails). On Apple M3 Max, Apple clang 21.0.0, compared with `09daa04`,
medians of nine interleaved runs on 2026-10-31 were:

| GC | traversal scratch, before → after | peak RSS, MiB | total GC pause, ms | maximum GC pause, ms |
|---|---:|---:|---:|---:|
| default | 16 MiB → 2 KiB | 40.8 → 23.0 | 39.93 → 15.99 | 20.37 → 8.46 |
| incremental | 16 MiB → 2 KiB | 40.5 → 22.9 | 40.37 → 17.11 | 21.50 → 8.60 |

This deliberately stresses shared edges; it is not a general workload speedup or a hard pause bound.
Seven interleaved runs of the existing `cycles`, `lru`, and `trees` Kotlin benchmarks retained their
checksums; median kernel times changed from 49.09/116.79/122.86 ms to 48.45/113.50/122.10 ms, within
the usual 3–5% noise. Other compiler tests were running during these measurements.

## Standalone workloads vs Boehm (no ZKotlin checkout)

`workloads/` holds C ports of the original reference workload scenarios on the `zgc.h` interface. `workloads/build.sh` builds every
collector configuration (C reference, Zig `gc-libs` in default / `-Dpool` / `-Dplain-malloc` modes, and
Boehm). `workloads/run.py` runs them interleaved (Linux only), and `workloads/report.py` writes the tables
and SVG charts. Latest results: [docs/benchmarks/zgc/](../docs/benchmarks/zgc/README.md).
