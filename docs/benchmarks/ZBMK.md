---
title: Running the zgc benchmarks with zbmk
tags:
  - zgc
  - guide
---

# Running the zgc benchmarks with zbmk

The published charts at the top of the [README](../../README.md) still come from
[`bench/workloads/run.py`](../../bench/workloads/run.py) and
[`charts/zgc_charts.py`](charts/zgc_charts.py), measured on the Lima VM described
in [[docs/benchmarks/zgc/README|zgc/README.md]]. This document is the **zbmk** path: the same
`workloads.<config>` binaries are run by [zbmk](https://github.com/pyrlyn/zbmk)
and the JSON report is drawn by [pyrlyn-charts](https://github.com/pyrlyn/benchcharts).

zbmk is not released as a tagged install yet, so this repository pins git revision
`985d0db469eb583807146893c127b0f641b2f8ae` and installs it into `.tools/bin` (gitignored). pyrlyn-charts is pinned
to `185ae4578c3ce4db594e1494c71e60ecb1d8e8eb` (the merge commit of pyrlyn/benchcharts#1). **TODO:** switch both
pins to `v0.1.0` once those tags exist. The pins live in
[`scripts/zbmk_bench.py`](../../scripts/zbmk_bench.py).

## How it works

- [`suites/vs-boehm.toml`](../../suites/vs-boehm.toml) compares the Zig epoch
  collector (`zgc`) with Boehm GC (`boehm`) on the six C micro-benchmark ports.
- [`suites/collectors.toml`](../../suites/collectors.toml) includes every
  configuration `bench/workloads/build.sh` produces (C and Zig collectors, pool
  and plain-malloc modes, `c-epoch-t1` with `ZGC_THREADS=1`).
- [`suites/smoke.toml`](../../suites/smoke.toml) is a tiny portable `/bin/sh` loop
  used only to check that zbmk and pyrlyn-charts are wired up.
- Binaries are expected at `.tools/bench-bin/workloads.<config>` (or `$ZBMK_BIN_DIR`
  if you copy or symlink that tree there). zbmk uses `wait4` for peak RSS, so the
  Linux-only `/proc` sampler in `run.py` is not required for a zbmk run.
- `mise run bench` runs `vs-boehm` and copies the JSON report to
  [`zbmk-report.json`](zbmk-report.json). `mise run bench-charts` draws SVG into
  [`charts/`](charts/) with `--ours zgc`.

## Run

```sh
# 1. Build the workload binaries (Linux is how the published numbers were taken)
BDWGC_DIR=... OUT=.tools/bench-bin OPT="-O3 -flto" bench/workloads/build.sh

# 2. Run the headline comparison and draw charts
mise run bench
mise run bench-charts

# Optional: every collector configuration
python3 scripts/zbmk_bench.py run --suite collectors
```

`python3 scripts/zbmk_bench.py run -- --runs 1 --warmups 0 --bench alloc_throughput`
is a quicker check once the binaries exist. Set `ZBMK_BIN` to a zbmk executable of
the pinned revision to skip `cargo install`.

## Disable

The existing `bench/workloads/` path is unchanged and remains the source of the
README charts until a VM campaign using zbmk is committed. To skip zbmk, do not
run the `bench` / `bench-charts` tasks. To run only one runtime, pass
`-- --runtime zgc`. A missing binary makes that runtime `unavailable`. To take a
runtime out of the suite file, set `status = "unavailable"` on it.

## Test

```sh
python3 -m unittest discover -s scripts -p 'test_zbmk*.py'
python3 scripts/zbmk_bench.py validate
python3 scripts/zbmk_bench.py smoke
```

`validate` only parses the suite files. `smoke` does not need the workload
binaries and does not overwrite published data.

## Limitations

- Official numbers on the Lima VM have not been re-collected with zbmk in this
  change; do not treat a local `mise run bench` as a replacement for
  `docs/benchmarks/zgc/summary.json`.
- zbmk measures process wall time; `run.py` also records the program's own
  `nanos=` region, `VmHWM`, GC pause stats and a separate average-RSS sample.
  Those fields are not in a zbmk invoke report, so the existing `zgc_charts.py`
  pipeline stays the way to redraw the published vs-Boehm / collectors charts.
- `c-epoch-t1` sets `ZGC_THREADS=1` through `scripts/zbmk_invoke.py`, because
  a zbmk suite cannot yet declare per-runtime environment variables.
- GitHub Actions in the pyrlyn organisation is blocked by billing; no new CI job
  is added. The existing Benchmark charts workflow still checks the published
  SVG charts and now pins pyrlyn-charts to `185ae4578c3ce4db594e1494c71e60ecb1d8e8eb`.
