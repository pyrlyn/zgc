---
title: Remaining work
tags:
  - zgc
  - reference
---

# Remaining work

State as of 2026-12-31, main `bb0e481`: zgc is in development. Version 0.1.0 is prepared in the files, but there
is no tag and no release yet. CI is green on Linux and macOS. The C collectors are the reference; the Zig port
passes the native tests and is not yet level on performance (see [[zig-port#Verdict]]).

This note lists what is left, by priority. The linked notes and issues hold the detail.

## P1

- [ ] **Publish v0.1.0.** Consumers can pin a tag that contains the memory fixes of December. Done when the
  Release workflow has published the version from [#35](https://github.com/pyrlyn/zgc/pull/35) on a green main.
  Source: [README, Releasing](../README.md#releasing).
- [ ] **Move the consumers past the memory fixes.** Done when ZKotlin, Stator and ZDaslang pin a commit with
  [#45](https://github.com/pyrlyn/zgc/pull/45), [#46](https://github.com/pyrlyn/zgc/pull/46) and
  [#58](https://github.com/pyrlyn/zgc/pull/58) and pass their tests. Source: the last point of
  [#32](https://github.com/pyrlyn/zgc/issues/32).

## P2

- [ ] **Zig epoch collector level with C.** Done when `alloc_drop` is within noise of C and parallel marking,
  incremental major, side-minor and early validation are ported or shown to be unnecessary. Source: [[zig-port]].
- [ ] **TLABs in the epoch collector.** Done when the acceptance list of the issue is met. Source:
  [[next-epochs-tlab]], [zkotlin#6](https://github.com/pyrlyn/zkotlin/issues/6).

## P3

- [ ] **Per-epoch nursery.** Done when a prototype meets the goal in the proposal, or the proposal is marked as
  dropped with the numbers. Source: [[next-epoch-nursery]].
- [ ] **One rule for environment values.** Done when the C and Zig collectors treat invalid and negative values
  alike, with tests. Source: [[2026-12-27-review-notes]].
- [ ] **Language-neutral core.** The names are done ([[MIGRATION]]). Done when the consumers are validated and the
  notes no longer describe the collectors in the terms of one consumer. Source:
  [#32](https://github.com/pyrlyn/zgc/issues/32).
- [ ] **Benchmark tools pinned to tags.** Done when `scripts/zbmk_bench.py` names a release of pyrlyn-charts.
  Source: [scripts/zbmk_bench.py](../scripts/zbmk_bench.py).

## In progress

- Experiment with bulk ranges in parallel marking, not for merge as it is: draft
  [#56](https://github.com/pyrlyn/zgc/pull/56).
