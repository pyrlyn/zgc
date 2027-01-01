---
title: "Proposal: per-epoch nursery with bump allocation"
tags:
  - zgc
  - research
---

# Proposal: per-epoch nursery with bump allocation (not prototyped; its goal is out of reach by instruction counts)

Measurements on `gc-epoch-smooth` (bench/results/gc-epoch-smooth/): peak RSS of the epoch GC is the live
heap plus collector stacks that all fill during a major (huge_live_churn: slabs ~386 MiB, deferred list
128 MiB, im-seen 128 MiB, worker stacks 130 MiB). Releasing empty stacks after a major cut the peak only
963 -> 934 MiB, because the peak is the major itself. On nkbench, epoch and default are within noise except
cycles/lru, so the remaining throughput cost is per-object: every allocation and death goes through size-class
free lists, and every retain/release of a traced object is a log entry.

Idea: allocate traced objects of the current epoch into a per-epoch bump region (nursery). Retain/release
of an object whose epoch is the current one updates its count directly (no log entry); only objects that
survive the epoch boundary (count > 0 or reachable from an older object, found by the write barrier that
already logs modified objects) are evacuated or promoted in place; the rest of the region is reset in one
step and its pages reused. Why it should help: most objects in nkbench cases die young (alloc, closures,
strings, trees), so they would cost one bump and no free-list traffic or log entries; free lists, the
deferred list and im-seen would only see promoted objects, which also shrinks the major's stacks.
Risk: Kotlin/Native-style interior pointers from C stacks need pinning (a promoted-in-place flag instead of
moving), and finalizer-like `rel` calls of dying nursery objects must still run (acyclic fields); that is the
part that makes this a rewrite rather than a flag. Measurable goal: nkbench epoch geomean <= 0.9 of main
2c9e4a9 and huge_live_churn peak RSS <= 800 MiB; if a prototype cannot reach that, the per-object cost is
not the bottleneck and this direction should be dropped.

## Ceiling by instruction counts (2027-01-01)

These are instruction counts, **not timings**. They show how much of each nkbench case a nursery could remove
at most, without building one.

The proposal moves *traced* objects, those that can be part of a cycle. Only 3 of the 17 nkbench cases
allocate any: `bigheap`, `cycles` and `lru`. `alloc`, `free` and `trees` allocate 5 to 15 million objects
each, but ZKotlin proves them acyclic, so they go through `rt_alloc` to `malloc` and never reach the epoch
collector. `closures` and `strings` allocate nothing through the collector. The idea above counted on
`alloc`, `closures`, `strings` and `trees`.

| Case | Mutator instructions | In the traced path | Left if that path cost nothing |
| --- | ---: | ---: | ---: |
| `bigheap` | 1239 M | 24.2% | 0.758 |
| `cycles` | 1175 M | 50.9% | 0.491 |
| `lru` | 1659 M | 55.3% | 0.447 |
| the other 14 | | 0% | 1.000 |
| **Geomean of 17** | | | **0.900** |

"The traced path" is every collector instruction on the mutator thread for traced objects: allocation, free,
the retain and release log, and the write barrier. A nursery cannot remove all of it. Older objects still need
the log and the barrier (for old and young objects together, 46.6 of the 55.3 points in `lru`), and a bump
allocation is not free: with 10 instructions for each traced allocation the geomean is 0.904. The goal was at
most 0.9, and the limit itself is 0.8999 before rounding.

The memory goal does not depend on a nursery: [[zig-port]] records 740 MiB for `huge_live_churn` with the Zig
epoch collector, below the limit of 800 MiB.

Recommendation: drop the proposal as it stands. What would move the geomean is a bump region for the *acyclic*
objects of `alloc`, `free` and `trees`, whose time goes to `malloc` and `free`. That is another design, for
the reference-counted path and not for the epoch collector.

What the counts cannot show: cache misses, a mutator that waits for the collector, and work on the collector
thread. A prototype with timings on a quiet machine could still come out differently.

How it was measured: each case built by the ZKotlin compiler for x86_64 Linux with `--gc=epoch` and the C
collector that ZKotlin pins (zgc 2093b2e), `clang -O3` 18.1.3 without LTO so that collector functions stay
visible, one run under `valgrind --tool=callgrind --separate-threads=yes` (3.22.0). Counts per case:
[counts.csv](../bench/results/epoch-nursery-ceiling/counts.csv).
