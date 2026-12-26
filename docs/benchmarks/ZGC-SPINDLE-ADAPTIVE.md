# Epoch + Spindle: synchronous drain and measured background policy

**Keep opt-in; do not claim a strict global performance regression pass.**
The original parallel experiment spent too much time in synchronous MarkGray.
The follow-up preserves serial full collection, uses Spindle's checked
bulk ranges for eligible background major work, and learns whether to dispatch
from measured marking cost. It is still experimental.

## Revisions and methodology

- Baseline ZGC: fae7b4a90149ed0434fc0e005a7fd4af83386669.
- Original opt-in #56: 026e434a67f15854ede0af8aebd8947c5a550485.
- Serial full-cycle hybrid: 6007950e4a24d3e70598820374e0f550e7ba66a2.
- Bulk background range integration: 12d648af1c8bb3d4ce001f36bae67c0526801c9d.
- Final adaptive runtime: 4a63a3cd3aa9dfaa9752651310d68a11d630ed85.
- Spindle package exact public commit 750fce8ff9431b381f48183533ed4f6c922aee27 (ancestor of Spindle #40,
  package source byte-identical to the tested extraction). Downloaded archive and
  packaged source/manifest/license matched. Zig package hash
  spindle-0.1.0-heaAMFsYCwDPwV_gMBFyjqliu0gjGERiRdk_OwMhJvPb.

Linux x86-64, Zig 0.17.1 ReleaseFast; existing GCC -O3 -DDEFERRED C workload
harness with a measurement-only host that times final collection and samples
peak RSS afterwards. CPUs 2–6; ZGC_THREADS=4; one process at a time, three
randomized paired rounds. Report median of within-round candidate/base ratios;
lower is better. No confidence interval or guarantee from this shared-machine
sample. A separate forced-background fixture uses the exact existing
400,000-operation deferred ring stress, same fixture on all revisions, seven
randomized paired rounds, asserts no wrong/non-freed objects. The final
candidate's forced native regression still exercises actual workers independently
of its adaptive policy.

## What changed

1. Full-cycle collection requested synchronously uses serial MarkGray, reusing
   Epoch's existing collector-owned header writes and traversal order.
2. Eligible background marking uses the checked Spindle one-shot range API,
   retained per-worker stacks, and merges after all callback borrows end.
   Keep the existing 2048-object collector poll budget and atomic CRC/mark updates.
3. Learn a serial cost and visits/root first; only probe predicted marking
   of at least 32,768 visits and 1 ms after three serial samples. Reuse the
   measured faster path only at a 20% margin; retry after 64 eligible
   detections or twice the work. Time the complete eligible MarkGray
   phase, not each edge. The original C Epoch's cost/hysteresis is the design
   reference, not a cross-language speed comparison. Explicit full collection
   does not consult this policy. The ordinary default has no Spindle import.

## Final comparison, 63 standard workload invocations

| workload | old #56 wall | adaptive wall | adaptive final collect | adaptive workload p99 | adaptive final RSS |
|---|---:|---:|---:|---:|---:|
| alloc_throughput | 1.030 | 1.036 | 1.501 | — | 1.136 |
| short_lived | 0.665 | 0.855 | 2.649 | — | 1.126 |
| cyclic_garbage | 0.977 | 1.061 | 1.081 | 1.949 | 1.133 |
| live_heap_churn | 1.337 | 0.907 | 0.383 | 1.217 | 1.057 |
| big_live_churn | 1.432 | 1.095 | 1.008 | 1.277 | 1.008 |
| huge_live_churn | 1.554 | 1.156 | 1.022 | 1.232 | 1.004 |
| wide_graph_churn | 1.076 | 0.831 | 0.922 | 0.943 | 1.008 |

All checksums agreed; each traced workload reclaimed 4,000,000 objects.
No background batches executed in the adaptive standard workloads, so
variation during the mutator region cannot be attributed to a parallel
speedup. Compared with the original experiment, big/huge/wide full wall
ratios are 0.764/0.918/0.857 and final collect 0.652/0.729/0.584.
Compared with plain Epoch, big/huge full wall is still 9.5%/15.6% slower
in this sample; cyclic p99 also regresses. No strict five percent gate.
Tiny workloads' RSS percentage is relative to ~1.4 MiB base: median
1,380/1,388 KiB base and 1,568 KiB adaptive.

An earlier four-variant 84-run comparison
([raw data](spindle-adaptive/four-variants.json)) likewise exercised zero
background batches in the hybrid/bulk variants. Do not treat it as a
measurement of the new background API.

## Actual background-major stress

The focused real GC fixture forces major detection while mutating live rings.
All 42 paired invocations across the two comparisons allocated and freed
326,997 objects, reclaimed 239,466 cycles/objects, with no incorrect
frees or failed checks.

| Comparison | mutator ratio | total fixture ratio | process wall ratio |
|---|---:|---:|---:|
| Hybrid fixed pool / base (first run) | 4.221 | 4.333 | 4.098 |
| Bulk fixed pool / base (first run) | 3.439 | 2.960 | 2.805 |
| Bulk fixed pool / hybrid (first run) | 0.836 | 0.822 | 0.831 |
| Bulk fixed pool / base (second run) | 3.695 | 4.349 | 4.148 |
| Adaptive / base (second run) | 0.986 | 0.988 | 1.040 |
| Adaptive / fixed bulk (second run) | 0.262 | 0.254 | 0.284 |

Fixed bulk exercised 179–199 batches in the first run and 4 worker indices;
the adaptive variant chose serial on 79–99 eligible detections each repeat,
zero parallel batches in this fixture. One adaptive/base total pair was 3.97x,
so a near-baseline median is not a strict no-regression guarantee. The useful
improvement is avoiding an unjustified parallel decision: the policy does
not manufacture speedup by dispatching cheap graph work.

## Functional and compatibility

Final adaptive source: policy unit tests 3/3; default all collectors
53/53 steps, 10 unit passes and 2 expected skips; Perceus wasm32-wasi bitcode
4/4; enabled Epoch worker 1, worker 4, leakcheck each 21/21 with 758,217
reclaimed and SUITE OK. One-worker: zero batches, 105 serial full detections;
four-worker: 170 batches/4 actual workers, 105 serial full detections;
leakcheck: 186 batches/4 workers, 105 serial full detections. Exact 18 defined
baseline rt_* symbols match enabled final archive. Source pin verified against
the downloaded immutable public package.

Spindle #40 independently tested all legacy benchmark schedules and
[documents its evidence](https://github.com/pyrlyn/spindle/pull/40), with
five actual hosted CI jobs successful (Linux standard/evented, Windows,
macOS standard/evented). Its synthetic eight-item inline probe improves
dispatch cost, not whole-collector performance.

## Reproduce

Build ReleaseFast static libraries for baseline, original and candidate
with zig build gc-libs -Dgc=epoch (enable -Depoch-spindle=true for opted-in
variants). Compile the original C driver and measurement host in
[spindle-adaptive](spindle-adaptive/) against each library:

    gcc -O3 -DDEFERRED -I"$BASE" "$BASE/bench/workloads/workloads.c"         docs/benchmarks/spindle-adaptive/standalone_host_phase.c         "$TREE/zig-out/lib/libgc-epoch.a" -o "$BIN" -lpthread -lm
    # In a fresh directory, stage trusted executables with fixed names:
    cp "$BASE_BIN" workloads-repo
    cp "$OLD_BIN" workloads-candidate
    cp "$FINAL_BIN" workloads-adaptive
    taskset -c 2-6 python3 "$FINAL/docs/benchmarks/spindle-epoch/paired-run.py" adaptive

The focused background test patches are measurement-only. In separate clean
worktrees apply the corresponding background-base/hybrid/bulk/adaptive.patch
to the exact source revisions listed above, then build:

    zig build background-major-probe -Dgc=epoch -Doptimize=ReleaseFast
    # For the hybrid, bulk and adaptive worktrees append -Depoch-spindle=true.
    # In a fresh directory, stage trusted executables with fixed names:
    cp "$BASE/zig-out/bin/gc-test-epoch" background-base
    cp "$BULK/zig-out/bin/gc-test-epoch" background-bulk
    cp "$FINAL/zig-out/bin/gc-test-epoch" background-adaptive
    taskset -c 2-6 python3 "$FINAL/docs/benchmarks/spindle-adaptive/background-paired.py" adaptive

Raw: [final standard](spindle-adaptive/final-adaptive.json),
[forced background](spindle-adaptive/background-forced.json),
[adaptive background](spindle-adaptive/background-adaptive.json).
