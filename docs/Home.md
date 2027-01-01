---
title: zgc documentation
tags:
  - zgc
  - moc
---

# zgc documentation

Map of the notes in this vault. The repository root is the vault; notes live in `docs/`.

## Start here

- [[Overview]]: what zgc is, who uses it, what works today and what is planned.
- [[Usage]]: choosing a collector, linking it, the `zgc.h` entry points, environment variables.
- [[Build]]: toolchain, build steps and options, tests, what CI runs.

## Design

- [[architecture]]: object layout, reference counting, regions, the cycle collectors, the
  incremental and epoch collectors, statistics.
- [[Modules]]: every source directory and module, its entry points and what it depends on.
- [[zig-port]]: the native Zig port: what is ported, where it differs from the C reference, the
  pool, wasm32-wasi, measurements.

## Reference

- [[FALLIBLE_RC]]: the optional `rt_rc_try_alloc` extension of the Zig plain RC archive.
- [[MIGRATION]]: the rename from the pre-release `kxgc` names to `zgc`.

## Plan

- [[remaining-work]]: what is left, by priority, and what is in progress.

## Proposals

- [[next-epochs-tlab]]: the design sketch behind the `epoch` collector, and the TLAB follow-up.
- [[next-epoch-nursery]]: a per-epoch nursery with bump allocation (not prototyped; instruction counts say to drop it).

## Benchmarks

- [[docs/benchmarks/zgc/README|zgc collectors vs Boehm GC]]: environment, method, charts, caveats.
- [[tables]]: every result table of that run (written by `bench/workloads/report.py`).
- [[ZBMK]]: running the same workload binaries with zbmk and drawing them with pyrlyn-charts.
- [[bench/README|bench/]]: the standalone workloads and the shared-edge traversal regression.
- [[bench/ops/README|bench/ops/]]: per-operation micro-benchmarks.
- [[bench/perf/README|bench/perf/]]: wall-time and peak-RSS benchmark and the correctness gate.
- [[bench/third_party/boehm/README|bench/third_party/boehm/]]: the Boehm baseline wrapper.

## Tests and scripts

- [[tests/native/README|tests/native/]]: the native Zig suite.
- [[scripts/macos/README|scripts/macos/]]: paired C and Zig runs on a local Mac.

## Recorded measurements

- [[artifacts/c-baseline/README|artifacts/c-baseline/]]: frozen C baseline from before the port.
- [[artifacts/epoch20/README|artifacts/epoch20/]]: epoch allocation size classes.
- [[artifacts/macos-local/README|artifacts/macos-local/]]: destination for local Mac results.
- [[artifacts/macos-local/c-reported/README|artifacts/macos-local/c-reported/]]: Mac C medians.

## Reviews

- [[2026-12-27-review-notes|Review notes (Dec 27)]]: remarks from the third review pass.

## Root files

- [README](../README.md): benchmarks summary, collector table, environment variables, releasing.
- [AGENTS.md](../AGENTS.md): repository rules, including how this documentation is kept.
- [zgc.h](../zgc.h): the public C interface.
- [LICENSE](../LICENSE) and [NOTICE](../NOTICE): Apache License 2.0.
- [brand/README.md](../brand/README.md): the logo files and how to use them.
