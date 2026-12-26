# Native Epoch + Spindle experiment

**Recommendation: experimental opt-in only.** Parallel marking is functional in
the native regression suite, but the measured total process time and worst
pause do not justify changing the default. There is no general speedup claim.

## Scope and ownership

- `-Depoch-spindle=true` lazily imports the actual Apache-2.0 Zig package at
  [Spindle de138698](https://github.com/pyrlyn/spindle/commit/de138698c7643a2929a0b2c3f18b629d56794dac).
  The default and non-Epoch collectors do not require this dependency; Epoch is
  native-only.
- A persistent state-machine pool performs only bounded major MarkGray batches.
  The collector owns the pool; helpers read edges and atomically update trial
  counts and first-mark bits. Per-task stacks are merged after joining; log
  application, Scan, validation, Sigma/Delta, destruction and return to the
  mutator remain on the collector. Traversal callbacks must be safe on worker
  threads, including concurrent access to reference fields; no collector
  mutation or release from a traversal callback. The C ABI is unchanged.
- `ZGC_THREADS=1` selects serial marking even in the enabled build. Small
  detections and fine-grained debug polling remain serial. Parallel tasks can
  traverse high-degree objects, so a batch bound counts objects, not edges;
  this is not a hard real-time pause guarantee.
- v2 caps each batch at the existing 2048-object polling interval and the
  remaining poll budget, sizes chunks to at least 256 objects, and uses at most
  twice the actual worker count. No parallel Scan or blackening closure was
  attempted: they have additional lifetime, transitive closure and ordering risks.

## Measurement

Baseline ZGC `fae7b4a90149ed0434fc0e005a7fd4af83386669`; initial candidate
`3f741085866c19b8a016b988b6a4f7bfb18e4e8a`; coarse-batch candidate source
`186c1500a0b10d37786936c704d71f1194f4414e` (benchmark binary built before
comment, immutable pin URL and documentation changes, same runtime code and
Spindle source tree). Linux x86-64 cloud, AMD EPYC 9V45, Zig 0.17.1, GCC 14.2.
Identical existing C workloads and standalone host, compiled `-O3 -DDEFERRED`,
linking the respective Zig ReleaseFast static Epoch archives. Affinity CPUs
2–6, one process at a time, fixed seed randomized within each paired triplet,
three repeats. Default-only Epoch actually marks on one collector thread even
when `ZGC_THREADS=4`. Enabled mode uses four pool workers when marking qualifies.

The reported ratios are medians of *per-round candidate / baseline* ratios;
lower is better. Mutator time is the harness's `nanos`; full process time is
wall time from spawn to exit including drain. Pause p99/max and VmHWM RSS come
from the same invocation; raw data also includes wait4 RSS/CPU and counters.
This is an exploratory shared-cloud sample, not a confidence interval, a
tail-latency certification, or a benchmark of consuming language runtimes.

### Coarser batch (v2), 36 runs

| Workload | Mutator time | Full wall | p99 pause | Max pause | VmHWM RSS |
|---|---:|---:|---:|---:|---:|
| live_heap_churn | 0.999 | 1.104 | 0.494 | 3.306 | 0.672 |
| big_live_churn | 0.824 | 1.085 | 0.808 | 1.805 | 1.049 |
| huge_live_churn | 0.717 | 1.290 | 1.060 | 1.609 | 0.970 |
| wide_graph_churn | 1.048 | 1.254 | 1.218 | 1.932 | 0.991 |

All variants and repeats agree on checksums and reclaim 4,000,000 objects in
each of these traced workloads. v2 exercised 99, 977–978, 4884–4886 and
3870–3893 actual batches respectively. Four worker indices were observed.
For big and huge the measured mutator time is lower, but full wall time is
higher for all four cases, max pause grows 1.61–3.31x, and RSS gains are not
consistent. Collection timing and queue behavior vary across runs.

### Initial batch size (v1), 63 runs

| Workload | Mutator time, 4 workers | Full wall | p99 pause | Max pause | VmHWM RSS |
|---|---:|---:|---:|---:|---:|
| alloc_throughput | 1.164 | 1.155 | 0.858 | 0.858 | 1.131 |
| short_lived | 0.993 | 0.990 | 0.760 | 0.760 | 1.133 |
| cyclic_garbage | 0.873 | 0.884 | 0.792 | 1.688 | 1.074 |
| live_heap_churn | 0.961 | 1.104 | 0.863 | 3.113 | 0.978 |
| big_live_churn | 1.313 | 1.738 | 2.121 | 2.573 | 0.981 |
| huge_live_churn | 1.097 | 1.663 | 0.641 | 2.252 | 0.980 |
| wide_graph_churn | 1.116 | 1.454 | 0.993 | 2.328 | 1.000 |

The three-way pilot included enabled build with one worker, with zero batches.
Even the serial fallback measurements varied materially; the first three
workloads executed zero parallel batches in either enabled variant, so those
ratios do not measure speedup from the pool. See raw paired data below.

## Reproduction

Build the baseline and candidate in separate clean worktrees. Zig 0.17.1
reported `HttpConnectionClosing` when fetching the public URL directly in
this cloud. `python3 scripts/fetch_spindle.py` downloads the immutable archive,
repackages it without the enclosing directory, and verifies the manifest hash
through `zig fetch`. This is a package-cache workaround, not a vendored or
modified dependency. It was verified with the package cache and extracted
package absent; the enabled archive then built 4/4 steps. The existing CI
matrices run this prefetch only before the explicit opt-in tests. Use
`zig build gc-libs -Dgc=epoch` for baseline and
`zig build gc-libs -Dgc=epoch -Depoch-spindle=true` for enabled. For v1 use the
initial commit and package content above. Compile the original baseline C driver
against each archive:

```sh
gcc -O3 -DDEFERRED -I"$BASE" "$BASE/bench/workloads/workloads.c" \
    "$BASE/common/standalone_host.c" "$TREE/zig-out/lib/libgc-epoch.a" \
    -o "$BIN_DIR/workloads-repo" -lpthread -lm
# Repeat with TREE pointing to v1 and v2, names workloads-candidate and workloads-v2.
(cd "$BIN_DIR" && taskset -c 2-6 python3 "$CANDIDATE/docs/benchmarks/spindle-epoch/paired-run.py" v1)
(cd "$BIN_DIR" && taskset -c 2-6 python3 "$CANDIDATE/docs/benchmarks/spindle-epoch/paired-run.py" v2)
```

Use external taskset and `--rounds` for a different affinity or sample size.
Run from a fresh directory containing the fixed trusted binary names. The runner records actual output, rejects failed invocations and checksum mismatch,
and preserves incremental results. The original run's binaries SHA-256:

- baseline: `60d1191a6ada61bedf0fd210123f3216236925e9fc6c7302dab9965fba03a3e4`
- v1: `aa69acd177d8515a88d337a166406995cd461613635f78cee1ef0954c0682fef`
- v2: `18b88c945734808a7e709edc4e9d2a17b74fa586cb3ddc13a34bad87c2b972b5`

Raw results: [v1](spindle-epoch/v1.json), [v2](spindle-epoch/v2.json).

## Adoption gate

Keep the existing serial default. Prioritize correctness and no lost objects,
then max/p99 pause and end-to-end throughput, then RSS and mutator time.
The present experiment does not pass that performance gate. Before adopting
Spindle by default, measure repeated independent runs on production workloads
and platforms, exercise thread-safe runtime callback contracts, and reduce
join/drain and worst-pause overhead. Do not optimize by weakening ownership or
verification.

## Local regression evidence

On Linux x86-64 with Zig 0.17.1:

- Default `zig build test -j2 --summary all`: 51/51 steps, all five collector
  suites OK, 7 unit tests passed and 2 expected skips. Run with the package
  extraction directory and package archive cache temporarily absent.
- `zig build gc-bc -Dgc=perceus -Dtarget=wasm32-wasi`: 4/4 steps, including
  actual wasm32-wasi bitcode compilation.
- Enabled Epoch at `ZGC_THREADS=1`: 19/19 steps, 758,217 reclaimed, 0 batches.
- Enabled Epoch at `ZGC_THREADS=4`: 19/19 steps, 758,217 reclaimed, 261
  batches, four distinct worker indices.
- Enabled Epoch four-worker leakcheck: 19/19 steps, 758,217 reclaimed, 259
  batches, four worker indices, 6 unit tests passed and 3 expected skips.
- The C runtime-host link and C Epoch address-space checks pass. All 18
  defined `rt_*` symbols from the baseline native static archive are identical
  in the enabled archive; no new `rt_*` exports. The 134 tracked source and
  packaging files in the downloaded immutable Spindle main archive match
  the exact source tree used for local tests byte-for-byte.

No macOS or Windows native execution was measured in this experiment.
