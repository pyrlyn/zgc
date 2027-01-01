---
title: Overview
tags:
  - zgc
  - overview
---

# Overview

## What zgc is

zgc is a garbage collection and memory management library written in Zig and C. It does not
define a language or a runtime. It defines a contract, the C header [`zgc.h`](../zgc.h), and
ships several collectors that implement it:

- an **object layout**: a 64-bit header word (reference count in the low 32 bits, color and
  buffered bits above it) followed by a pointer to a vtable that starts with `ZgcVTab`;
- the **functions a collector exports** (`rt_alloc`, `rt_alloc_trace`, `rt_cc_possible_root`,
  `rt_gc_collect`, ...);
- the **callbacks the host runtime provides** (`rt_panic`, `rt_nanos`, `rt_gc_note_pause` and a
  few variables).

Retain and release fast paths stay in the consumer's own code. Only the slow paths (allocation,
a count that reaches zero, a traced object decremented to a non-zero count) reach the collector.
A program links exactly one collector. The details are in [[architecture]].

## Who it is for

Language runtimes and native applications that manage objects by reference counting and need
cycle collection behind it. The README names two consumers,
[ZKotlin](https://github.com/pyrlyn/zkotlin) and [Stator](https://github.com/pyrlyn/stator),
which pin this repository as a Zig package. Much of the vocabulary in the docs and the sources
(`zkotlinc`, `NativeBackend.cyclic`, `--gc=`, `--leak-check`, `runtime.c`) comes from ZKotlin,
the first consumer.

## Collectors

| Name | C reference | Zig | Reclaims cycles | In short |
|---|---|---|---|---|
| `rc` | [`rc/gc.c`](../rc/gc.c) | [`src/rc.zig`](../src/rc.zig) | no | Plain reference counting. Cycles leak. The baseline for a collector's cost. |
| `perceus` | [`perceus/gc.c`](../perceus/gc.c) | [`src/perceus.zig`](../src/perceus.zig) | yes | Reference counting plus synchronous trial deletion, with minor and major collections. |
| `incremental` | [`incremental/gc.c`](../incremental/gc.c) | [`src/incremental.zig`](../src/incremental.zig) | yes | Cycle collection in steps under a time budget. The C file and the Zig file use different algorithms. |
| `epoch` | [`epoch/gc.c`](../epoch/gc.c) | [`src/epoch.zig`](../src/epoch.zig) | yes | Deferred reference counting for traced objects: the program logs operations, a background thread applies them and detects cycles. |
| `compact` | none | [`src/compact.zig`](../src/compact.zig) | yes | Small synchronous trial-deletion collector with no statistics, no clock and no environment. Zig only. |

Each collector directory has a `caps` file listing what tests may expect of it: `cycles`,
`precise`, `asan`, and `deferred` for `epoch`.

## Current state

- The Zig package is version 0.1.0 (`build.zig.zon`, `RELEASE_VERSION`). `ZGC_API_VERSION` is 1
  and is independent of the package version.
- The repository holds two implementations of the same ABI. The C sources are the reference;
  [[zig-port]] records the commit they are frozen at. `build.zig` builds the Zig collectors and
  compiles C collector sources only for two regression tests.
- CI runs the native Zig suite for every collector on Linux and macOS, in the default,
  `-Dleakcheck`, `-Dpool` and `-Dplain-malloc` modes (see [[Build]]).
- The Zig collectors also build for `wasm32-wasi`, except `epoch`, which needs threads.
- [[zig-port]] ends with the verdict that the port is not ready as a replacement for the C
  collectors on performance, and the README marks it "Not performance-ready".
- The Zig `epoch` runs its collector on one thread. The C collector's parallel MarkGray and
  Scan, incremental major, side-minor and early validation are not ported
  ([[zig-port#Remaining / unportable (not silently dropped)]]).
- Language-specific tests and compiler-driven benchmark harnesses are not in this repository.
  They are maintained in ZKotlin.

## Planned

Only what the documents in this repository state:

- Thread-local allocation buffers are described in [[next-epochs-tlab]] and are not started.
- A per-epoch nursery is proposed in [[next-epoch-nursery]] and is not prototyped. Instruction
  counts put its goal out of reach.
- The zbmk and pyrlyn-charts pins are to move to tags once those tools are tagged ([[ZBMK]]).

## Relation to other pyrlyn projects

zgc has no build dependencies: `build.zig.zon` lists none, and the collectors need only the Zig
standard library and libc.

- [zkotlin](https://github.com/pyrlyn/zkotlin) and [stator](https://github.com/pyrlyn/stator)
  consume zgc. `bench/perf/` can optionally drive a built ZKotlin checkout through
  `ZKOTLIN_ROOT`; without it those suites are skipped.
- [zbmk](https://github.com/pyrlyn/zbmk) and
  [benchcharts](https://github.com/pyrlyn/benchcharts) (the `pyrlyn-charts` library) are optional
  benchmark tooling, pinned in [`scripts/zbmk_bench.py`](../scripts/zbmk_bench.py) and
  [`docs/benchmarks/charts/requirements.txt`](benchmarks/charts/requirements.txt).
- Renovate takes its configuration from `pyrlyn/.github` ([`renovate.json`](../renovate.json)).
