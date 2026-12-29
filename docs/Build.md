---
title: Build and test
tags:
  - zgc
  - guide
---

# Build and test

## Toolchain

| Tool | Version | Where it is set |
|---|---|---|
| Zig | 0.17.1 | [`mise.toml`](../mise.toml) (`zig = "0.17.1"`), `minimum_zig_version` in [`build.zig.zon`](../build.zig.zon) |
| mise | at least 2026.12.15 | `min_version` in `mise.toml`; CI installs the same version |
| Python 3 | not pinned | the scripts under `scripts/`, `bench/` and `docs/benchmarks/charts/` |
| clang | not pinned | only for the C reference checks and the C benchmarks |

`build.zig` and [[zig-port]] say to use the official 0.17.1 release and not `0.18.0-dev`.
`scripts/macos/install-zig-0.17.1.sh` installs that release into `.zig-0.17.1/` on a Mac.

The package has no dependencies to fetch.

## Build steps

From the header of [`build.zig`](../build.zig):

```sh
zig version                         # must print 0.17.1
zig build                           # compile every collector's test and bench binaries, and the archives
zig build test                      # run the native regression for all collectors
zig build test -Dgc=perceus         # one collector
zig build test -Dleakcheck          # region tags, counters, traversal validation
zig build test -Dpool               # pool the RC region natively
zig build test -Dplain-malloc       # malloc for the tracing region (and RC on wasm)
zig build bench                     # build and run the ops benches
zig build gc-libs                   # static libs for a consumer runtime
zig build gc-bc                     # LLVM bitcode of those libs
zig build --release=fast
```

| Step | What it does |
|---|---|
| default (install) | Installs `gc-test-<gc>`, `gc-ops-<gc>`, `gc-cycles-<gc>`, `gc-phases-<gc>`, `gc-churn-<gc>` and `gc-drop-<gc>` into `zig-out/bin/`, and `libgc-<gc>.a` into `zig-out/lib/`. |
| `test` | Runs the unit tests of `src/host.zig` and `src/common/regions.zig`, the C regression tests (C `epoch` address space, C `incremental` buffer invariants, C `perceus` and `incremental` lost objects), `gc-test-<gc>` for each selected collector, the `runtime-host-link` and `fallible-rc-link` checks, and builds `gc-libs` and `gc-bc`. |
| `bench` | Runs `gc-ops-<gc>` for each selected collector. A Debug build is switched to ReleaseFast for the bench binaries. |
| `gc-libs` | Installs `libgc-<gc>.a`: the collector linked with `src/runtime_host.zig`, ReleaseFast, without LTO bitcode so that `clang -flto` can link it. |
| `gc-bc` | Installs `lib/libgc-<gc>.bc`, built ReleaseSmall. |
| `test-runtime-host` | Links one archive against `tests/native/runtime_host_stub.c`. |
| `test-fallible-rc` | Runs the regions unit tests and the C link test for `rt_rc_try_alloc` ([[FALLIBLE_RC]]). |

## Build options

| Option | Default | Effect |
|---|---|---|
| `-Dgc=<name>` | all | Build and test one collector: `rc`, `perceus`, `incremental`, `epoch` or `compact`. |
| `-Dleakcheck` | off | Region tags, counters, traversal validation and the `rt_leak_obj` hook. |
| `-Dpool` | off | Pool the RC region natively. |
| `-Dplain-malloc` | off | malloc for the tracing region, and for the RC region on wasm. |
| `-Dperceus-generations=<bool>` | true | `false` builds the non-generational Zig `perceus` that leaves header bits 35-63 to the embedder. |
| `-Dbench-object-size=<n>` | 40 | Object bytes for `gc-ops` (minimum 40). |
| `-Dbench-live=<n>` | 65536 | Live objects for `gc-ops` (a power of two). |
| `-Dwasm-stack-size=<n>` | 1 MiB | Shadow stack of the wasm binaries. |
| `-Dstrip=<bool>` | optimized wasm builds | Strip debug info. |
| `-Dtarget`, `-Doptimize`, `--release` | host, Debug | The standard Zig options. |

Full LTO is used for the bench binaries on ELF, COFF and wasm. On Mach-O they are ReleaseFast
without LTO, because Zig 0.17.1 cannot do LLVM LTO there.

## wasm32-wasi

```sh
zig build --release=fast -Dtarget=wasm32-wasi --prefix zig-out-wasm
node scripts/wasm/run.mjs zig-out-wasm/bin/gc-test-incremental.wasm
```

`epoch` is not built for wasm, because it needs threads. On a wasm cross-build the `test` step
does not build `gc-libs` and `gc-bc`, and the native C link tests are skipped. More in
[[zig-port#wasm32-wasi / JS]].

## C reference checks

[`bench/perf/check.sh`](../bench/perf/check.sh) is the correctness gate for both implementations:

```sh
bench/perf/check.sh            # exit status 0 = all green
```

It runs `zig build test` in the four allocation modes, then compiles the C collectors with
`common/standalone_host.c` and runs `tests/archive/unit/gc_unit.c` (`-O1`, `-O3`),
`tests/archive/unit/traversal.c` (`-O1`, `-O3`, ASan) and `tests/archive/incremental/one_pass.c`.
With `ZKOTLIN_ROOT` set to a built ZKotlin checkout it also compiles and runs ZKotlin's GC
fixtures against this tree. See [[bench/perf/README|bench/perf/README]].

## Python script tests

```sh
python3 scripts/test_release_version.py
python3 -m unittest discover -s scripts -p 'test_zbmk*.py'
python3 scripts/macos/test_compare.py
```

## Benchmark tasks

`mise.toml` defines four tasks, all wrappers around `scripts/zbmk_bench.py` ([[ZBMK]]):

| Task | Runs |
|---|---|
| `mise run bench` | `python3 scripts/zbmk_bench.py run` |
| `mise run bench-charts` | `python3 scripts/zbmk_bench.py charts` |
| `mise run bench-validate` | `python3 scripts/zbmk_bench.py validate` |
| `mise run bench-smoke` | `python3 scripts/zbmk_bench.py smoke` |

The repository defines no lint or format task.

## What CI runs

[`ci.yml`](../.github/workflows/ci.yml) runs on pushes to `main`, pull requests and manual dispatch,
first on `ubuntu-latest` and, if that passed, on `macos-latest`:

```sh
python3 scripts/test_release_version.py
zig version
zig build test --summary all
zig build test -Dleakcheck --summary all
zig build test -Dpool --summary all
zig build test -Dplain-malloc --summary all
zig build test -Dgc=perceus -Dperceus-generations=false --summary all
zig build test -Dgc=perceus -Dperceus-generations=false -Dleakcheck --summary all
zig build test -Dgc=perceus -Dperceus-generations=false -Dpool --summary all
zig build test -Dgc=perceus -Dperceus-generations=false -Dplain-malloc --summary all
```

[`benchmark-charts.yml`](../.github/workflows/benchmark-charts.yml) runs when `docs/benchmarks/**`
or `bench/workloads/report.py` changes; on a pull request `ci.yml` calls it before the tests. It installs
`docs/benchmarks/charts/requirements.txt`, runs
`docs/benchmarks/charts/zgc_charts.py --no-png` and fails if a committed SVG differs.

A pull request starts CI once, when it is opened, reopened or marked ready for review; drafts and
later pushes start nothing. To run it for the last commit, comment `/ci` or `run ci` on the pull
request ([`ci-command.yml`](../.github/workflows/ci-command.yml)).

[`release.yml`](../.github/workflows/release.yml) is run by hand. Its `prepare` operation opens a
version pull request and its `publish` operation tags a verified commit of `main`. The procedure
is in the "Releasing" section of the [README](../README.md).

> [!note]
> CI does not run the C reference checks, the wasm build or the Python tests for the zbmk
> scripts. Run `bench/perf/check.sh` locally when a change touches the C collectors.
