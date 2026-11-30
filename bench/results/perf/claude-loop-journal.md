# zgc perf loop journal

## Iteration 1: KEPT (commit e954479)
Hypothesis: the trial-deletion root threshold (perceus C+Zig, incremental C) resets to 10000 after any
productive collection, so a live structure behind the roots is re-traced at 10k, 20k, 40k, ... roots.
Halve it instead (the policy src/incremental.zig already had), as named constant CC_SHRINK_RATIO = 2.
Files: common/trial_deletion.inc, src/common/trial_deletion.zig, src/incremental.zig (literal -> constant),
docs/architecture.md, docs/zig-port.md.
Result (interleaved A/B vs HEAD, ~/Grok/zgc-perf-notes/ab/ab.sh, median of 5): kt live_heap_churn
c-incremental 2.09x, c-perceus 1.92x, zig-perceus 1.96x; zig cycles perceus 1.13x; all else 1.00x; RSS
unchanged. Estimated geomean +3.9% speed, RSS 1.00.
Quick runs (iter-1 = iter-1b, iter-1c) vs baseline: 1.01x / 0.93x speed, RSS 1.00 / 1.02. Load was 12-23,
unchanged collectors moved +-25%, so whole-suite geomeans are noise at this load. Use A/B for decisions.

Also tried in this iteration (NOT kept, patch runs/iter-1-heapterm.patch, run runs/iter-1-heapterm.tsv):
the threshold also rises to at least traced / CC_TRACED_PER_ROOT after an unproductive collection
(heap-proportional cap above 2^18). K=2: geomean 1.12x speed, RSS 1.01; big_live_churn c-incr 2.94x,
c-perceus 2.56x, zig-perceus 2.39x, BUT RSS c-incremental 1.50x, c-perceus 1.21x, zig-perceus 1.13x
(more buffered roots = more buffered garbage pairs; inherent). K=4: only ~1.25x time, RSS still +7..25%.
Breaks the per-case 10% rule; only revisit with a memory-neutral variant (e.g. C incremental's per-step
fresh root buffer + work stacks cost more than perceus at the same threshold).

Findings for later iterations:
- kt-zig wide_graph_churn (8.5 s vs kt-c 3.0 s): ~5 s is the exit drain (rt_exit_flush -> rt_gc_collect
  -> fullCycle trial deletion over ~12M objects; a giant cyclic SCC from the x.b rewiring is real garbage).
  The C epoch skips the exit drain unless leak-check / malloc / KX_GC_EXIT_DRAIN (5.3 s with it too);
  Zig always drains (exitDrain() exists but is unused). Porting that policy = skipping exit work, which
  the rules forbid; a faster drain (parallel / prefetching fullCycle) is fair game.
- Small kt benches (alloc_throughput, short_lived: ~80 ms of 20M alloc+free at ~4 ns, ~2.2 MiB RSS) are
  bounded by mimalloc/runtime work and the process floor.
- perceus big_live_churn: 36 collections, each re-tracing the 2M-node live list (all time in
  collectCycles); the build phase is O(n^2 / threshold).

## Iteration 2: KEPT (commit 2e6b27f)
Hypothesis: the Zig compact collector takes every object from libc malloc (by design, for the JS output).
Natively that is ~34 ns per random free+replace (perceus pool: 2 ns), and macOS malloc never lets memory
freed by one size class serve another (phases: 318 MiB vs 104 MiB for pooled collectors). Route compact's
rt_alloc/rt_free/allocTrace/freeTrace through common/regions.zig natively; keep libc malloc on wasm, which
is the only target zkotlinc --target=js builds (`zig build gc-bc -Dtarget=wasm32-wasi`, see zkotlin
bin/zkotlinc), so the JS bitcode has no pool code. Comptime switch `pooled = !isWasm`.
Files: src/compact.zig, README.md.
Checks: zig build test, zig build test -Dleakcheck (region counts balanced), gc-bc wasm32 build, check.sh
check_fail=0. Checksums unchanged (churn sum 3276895586787).
Quick run iter-2 (load ~10) vs baseline: speedup 1.14x, RSS ratio 0.96 (vs best/iter-1: 1.13x, 0.97).
  zig churn compact 3.426 -> 0.194 s (17.7x), RSS 8.41 -> 4.83
  zig phases compact 0.254 -> 0.135 s (1.88x), RSS 318.2 -> 104.2 (0.33)
  zig ops compact 1.55x (RSS 0.90), zig cycles compact 1.36x (RSS 0.81)
  vs best, the cases below -10% were all epoch (c ops 0.89x, kt-c live_heap_churn 0.83x, zig ops 0.67x),
  none of which is touched by compact.zig; rerun of zig ops epoch: 1.10-1.28 s (best 1.09, base 1.31) = noise.
Notes for later: remaining gaps by time: zig churn epoch (1.05 s vs 0.2 s for perceus/rc), c ops epoch
(1.87 vs 0.66), zig ops epoch (1.3 vs 0.62), kt-zig wide_graph_churn exit drain (see iter 1). RSS: most
cases are live-data or process-floor bound (ops 65536x40 B live; small kt benches ~2.2 MiB).

## Iteration 3: KEPT (commit c0d60cb)
Hypothesis: epoch's slab allocator is slow under random frees (zig churn epoch 10.2 ns/op vs 1.9 for
perceus/rc). Profile (sample + otool): (a) partial list was LIFO -> refill took the slab with one
free cell, refill nearly every alloc; (b) after FIFO fix (8.6 ns, refills gone) the rest is the
serial pointer chase through cold free-list cells. Fix: FIFO partial lists (tail pointer) + a per-class
mutator cache of recently freed cells (HOT_CLASS_BYTES = 4 KiB, newest first), drained to slabs at
every boundary and in rt_gc_collect. Both C (epoch/gc.c) and Zig (src/epoch.zig).
FIFO alone: churn 10.2 -> 8.6, ops/phases neutral (A/B). With cache: churn 2.7 ns/op.
Files: epoch/gc.c, src/epoch.zig, docs/architecture.md, docs/zig-port.md.
Checks: zig build test, -Dleakcheck, check.sh check_fail=0 (only KNOWN-FAIL pre-existing).
Quick run iter-3 (load ~6) vs baseline: speedup 1.18x, RSS 0.96. vs best (iter-2): 1.04x, RSS 1.00.
  zig churn epoch 1.026 -> 0.284 s (3.61x), zig ops epoch 1.63 -> 1.10 (1.48x), c ops epoch 2.11 -> 1.74
  (1.21x), kt-c live_heap_churn epoch 1.14x, kt-c big_live_churn epoch RSS 0.94. No case < 0.93x.
Notes: zig ops epoch profile is dominated by collector-side work (releaseChildren, applyTaken,
processReturns, handoff), not the allocator: next candidate for epoch ops. kt-zig wide_graph_churn exit
drain still the biggest single wall-time case.

## Iteration 4: KEPT (commit 293f841)
Hypothesis: perceus (C + Zig) re-traces the whole live structure behind its roots at every collection
(kt big_live_churn: 36 collections x 2M-node list); Zig incremental avoids this with generations
(0.69 s vs 2.0 s). Port a minimal generational rule into the classic count-modifying passes:
OLD_BIT (35) set by scan_black; minor collections skip old objects (MarkGray decrements the edge but
does not enter, ScanBlack restores without entering); old roots + live roots of a minor that hit an
old object -> cc_deferred (stay buffered); edges from minor garbage to old objects -> cc_lost (LOST_BIT
36), then rel() if count 0 else possible root. Major due: deferred >= max(10000, last_major_traced/4)
x mult (1..4, doubles after unproductive major) or trace pool grew by half (>= 1 MiB) since last
major (new Pool.slabs + RG_TRACE_GROW_HOOK in regions.inc; regions.grow_hook in Zig).
rt_gc_collect = majors only (leak-check exact, traversal-count tests unchanged).
First version without the mult: live_heap_churn regressed 0.25 -> 0.34 s (majors every 50k roots on a
200k live list were more frequent than the old 2^18 threshold); the mult fixed it (0.09 s).
Files: common/regions.inc, common/trial_deletion.inc (CC_GENERATIONS, off for C incremental),
perceus/gc.c, src/common/trial_deletion.zig, src/perceus.zig, docs/architecture.md, docs/zig-port.md, README.md.
Checks: check.sh check_fail=0; stress ~/Grok/zgc-perf-notes/stress/gen_stress.kt (3M random ops on old
graph with young cycles through old objects): checksum = epoch's, leak-check OK on C and Zig, peak RSS
+2% vs HEAD C perceus, 0.32 -> 0.25 s.
Quick run iter-4 (load ~6) vs baseline: speedup 1.29x, RSS 0.96. vs best (iter-3): 1.09x, RSS 1.00.
  kt-c big_live_churn perceus 4.97x (RSS 1.07), kt-zig big_live_churn perceus 4.81x (RSS 1.06),
  kt-zig live_heap_churn perceus 2.67x, kt-c live_heap_churn perceus 2.35x, zig cycles perceus 1.14x
  (RSS 1.08), c ops perceus RSS 1.06 (deferred buffer, 8 B per deferred root).
  Lowest vs best: kt-c big_live_churn epoch 0.90x, c ops incremental 0.92x: code paths unchanged
  (epoch does not include regions.inc; incremental has CC_GENERATIONS 0) = noise.
Notes for later: C incremental big_live_churn (2.1 s) could get the same (needs slice-aware deferral);
the deferred PtrStack could be a bitmap (Zig incremental) to win back the +6-8% RSS;
kt-zig wide_graph_churn exit drain (5 s, epoch detect, memory-bound pointer chasing) still largest.

[operator note 04:18 Kyiv] Between ~04:09 and ~04:15 an extra check.sh ran from outside the loop (rebuilt zig-out/lib in ~/Grok/zgc-perf from the same tree). Measurements taken in that window may be noisy; rerun if one looked off.

## Iteration 5: KEPT (commit abe9448)
Hypothesis: C incremental big_live_churn (2.1 s) re-traces the 2M-node live list at every step, like
perceus did before iter 4; Zig incremental (generational) takes 0.70 s. Port perceus' minor/major rule
to incremental/gc.c per slice (CC_GENERATIONS 1, cc_deferred, same major pacing constants, grow hook;
only a completed major step updates major pacing; rt_gc_collect = major steps only).
Files: incremental/gc.c, common/trial_deletion.inc (comment), docs/architecture.md, README.md.
First version (deferral pushed into a separate cc_deferred): c ops incremental RSS 5.41 -> 6.39 MiB (1.18).
Cause: steady state of ops = every live node buffered; at HEAD that is one 65536-entry cc_roots, here
cc_deferred (60000) plus a second cc_roots array refilled to the inherited threshold (40000) -> two
512 KiB arrays. Tried: merge smaller into larger at major (6.3), running the deferred buffer as a second
pass in the major instead of merging (6.15, but exit pause 194 -> 354 ms: list traced twice; dropped),
reusing the major's buffer as the empty deferred buffer (6.0, but retains touched empty pages),
CC_MAJOR_MULT_MAX 2 (ops 0.66 -> 1.6 s: majors every 32k deferred during rc_pair; with 4, deferral
reaches an equilibrium where every node stays buffered and possible_root returns at once, same as HEAD's
2^18 threshold). Kept: in-place deferral (mark_roots partitions kept roots to the slice front, NULLs
dropped ones; non-NULL entries compacted to the buffer prefix after each slice; step buffer merged into
cc_deferred, larger absorbs smaller): ops RSS 5.81 (1.08).
Checks: check.sh check_fail=0 (67 incremental PASS); gen_stress checksum = epoch's, --leak-check balanced.
Quick run iter-5 (load ~7) vs baseline: speedup 1.35x, RSS 0.97. vs best (iter-4): 1.04x, RSS 1.00.
  kt-c big_live_churn incremental 2.128 -> 0.419 s (5.07x, RSS 1.07; pause p50 41 -> 0.1 ms, max 219 -> 194)
  kt-c live_heap_churn incremental 0.218 -> 0.125 (1.75x); c ops incremental RSS 1.08
  kt-c cyclic_garbage incremental 0.93x in the run; A/B 0.061 -> 0.064 s (~4%, real, small)
  kt-c huge_live_churn epoch 0.88x vs best: untouched code; reruns 0.95-0.97 = iter-3; best's 0.84 was lucky.
Notes for later: the remaining big wall-time case is still kt-zig wide_graph_churn (8.3 s, exit drain);
RSS geomean is essentially live-data / process-floor bound (phases ~102 MiB live, ops 65536 x 40 B,
small kt benches ~2.2 MiB); the 0.5x RSS target cannot be met without dropping live data.

## Iteration 6: KEPT (commit 084c44f)
Hypothesis: the C epoch mutator is ~2x slower than Zig epoch on every kt-c case (live_heap 0.31 vs
0.155 s program time) because it waits on back-pressure (handoff cond_wait = 80% of the main thread):
the collector thread is saturated, and KX_GC_DEBUG showed validate=129 ms of ~290 ms collector time,
with every batch validated early (early ok=6345). try_early scans all queued log entries (~16000)
for each ~600-member batch. KX_GC_EARLY_SCAN=0 gave live_heap 0.30->0.22, big_live 0.50->0.31,
huge 0.94->0.64, RSS unchanged.
Tried first (reverted): build the hash set from the queued entries once per try_early call and probe
members/children against it: no gain (the cost is entries x calls either way).
Kept: a batch goes early only if entries <= EARLY_SCAN_PER_MEMBER (2) x members (env
KX_GC_EARLY_SCAN_PER_MEMBER, 0 = no bound); otherwise it waits for the queue as before.
K sweep: 1 = 2 (cyclic 0.13), 4 left cyclic at 0.15; live_heap/big_live same for 1-4.
Files: epoch/gc.c, README.md, docs/architecture.md (env tables, also documented KX_GC_EARLY_SCAN).
Checks: check.sh check_fail=0; checksums unchanged; c ops epoch A/B unchanged (1.58-1.81 s noise).
Quick runs iter-6 / iter-6b vs baseline: speedup 1.38x / 1.38x, RSS 0.97 / 0.97.
vs best (iter-5): 1.020x (exact 1.0203) / 1.02x, RSS 1.00.
  kt-c live_heap_churn epoch 1.58x / 1.51x, huge_live_churn 1.42x / 1.43x, big_live_churn 1.40x (RSS 0.94),
  wide_graph_churn 1.13x / 1.16x, cyclic_garbage 1.09x / 1.10x. Lowest: 0.95x zig ops epoch (Zig, untouched)
  / 0.96x kt-c big_live perceus (untouched) = noise.
Rejected without implementing:
- Pool the RC region natively by default (Zig -Dpool): kt alloc_throughput 80 -> 50 ms, short_lived 78 -> 60
  ms (12 small kt cases are mimalloc + dyld-stub bound). But the RC region allocator is the consumer's
  `--alloc` choice (zkotlinc default mimalloc, passes -Dpool / -DRT_POOL for --alloc pool): overriding it
  changes documented semantics. Not done.
Profiles / notes for later:
- Zig incremental vs Zig perceus (kt cyclic 0.095 vs 0.05, live_heap 0.163 vs 0.093, big_live 0.71 vs
  0.37): per-phase timing (cyclic, 4M objects): take 11, mark 15, scan 8, collect 41 ms (freeGarbage 23);
  big_live: mark 148, collect 342 (free 125). Many passes over each object (set bitmap walks), nothing
  single dominates; would need a redesign (e.g. fewer passes, fusing fields+memory stages).
- Zig epoch exit drain (kt-zig wide 4.8 s, huge 1.0 s, big_live 0.5 s): ~9 passes over the dying graph
  (markGray, scan, collectWhite, settle, closeSets count, copy, validate dirty, freeCycleChild, reset,
  mutator free); fusing closeSets' count into collectWhite would save ~12%; only parallel detection
  would move the geomean.
- C epoch collector is still the bottleneck in kt-c (pauses = back-pressure); remaining validate cost
  with early still on for small queues (cyclic 54 ms vs 21 with early off).

## Iteration 7: REVERTED (patch runs/iter-7-credited-sigma.patch)
Hypothesis: the Zig epoch exit drain (kt-zig wide 4.8 s, big_live 0.54 s, huge 1.0 s) wastes work.
Instrumented fullCycle: on wide and big_live the first major detection finds the whole dying graph
(5.97M / 2.0M members) but the giant set fails the Sigma test, because a few small garbage sets
collected after it point into it (their edges count as external). Only 9 / 355 objects are freed, and a
second full detection retraces everything (wide: detect 1.79 s + 2.02 s, validate 0.07 + 0.40 s).
huge_live has one detection (10M list, 0.70 s detect + 0.18 s validate): unaffected.
Change (src/epoch.zig only): closeSets runs the Sigma test newest set first and credits references
from newer sets of the same batch into older ones (Batch.credits, lazily allocated k words only when
such an edge exists); validate goes newest set first; freeCycleChild decrements a credited child
without touching it and decrements the credit; a set is freed only when its credit is back to 0 (else it
fails like before; a member whose count reached 0 that way is released as dead). Ids that may alias
after a CRC wrap disable credits (sets needing them then fail, as before).
Also tried first (not kept): a prefetch lookahead ring (8 children) in mgChild/cwChild/countChild:
wide 8.4 -> 8.0 s, but huge/big_live program time +15-20% (ring overhead on lists).
Checks (credited Sigma): zig build test, -Dleakcheck, gc-bc wasm32, check.sh check_fail=0;
gen_stress kt-zig epoch checksum 549783166449 = kt-c epoch, --leak-check OK.
A/B: kt-zig wide 8.37 -> 6.54 s (RSS 1009 -> 975 MiB), big_live 0.78 -> 0.69 s (user 0.98 -> 0.74).
Quick run iter-7 vs baseline: speedup 1.39x, RSS 0.97. vs best (iter-6): 1.01x, RSS 1.00.
  kt-zig big_live_churn epoch 1.41x (RSS 0.95), kt-zig wide_graph_churn epoch 1.33x (RSS 0.96);
  lowest zig drop epoch 0.91x: A/B 5 runs base vs patch identical (0.18-0.21 s) = noise.
Reverted: real per-case gain but only ~1.1% on the geomean (2 of 57 cases), below the 2% rule.
C epoch: KX_GC_DEBUG shows fail-sigma=0 on every kt-c bench (C skips the exit drain by default), so
porting it to C would not move a measured case (it would help C with KX_GC_EXIT_DRAIN / leak-check).
Notes for later: the patch is a clean candidate to bundle with another exit-drain improvement (e.g.
parallel MarkGray/Scan in Zig, which C has: KX_GC_THREADS cost model); after it the wide drain is one
detection (~1.9 s) + validate 0.4 s. The 12 small kt cases are mimalloc / process-floor bound.

## Iteration 8: REVERTED (patch runs/iter-8-fused-credited-sigma.patch)
Hypothesis: the Zig epoch detection (and so the exit drain) spends a whole traversal of every
candidate in closeSets just for the Sigma test; collectWhite already visits exactly those edges, and
any count/edge that changes afterwards does so by a logged op on a member (DIRTY -> Delta fails). Count
sum and internal edges inside cwChild, drop closeSets' pass. Bundled with iter 7's credited Sigma,
re-done in the fused form (credits counted in cwChild into older sets of the open batch; disabled when
set ids from the oldest pending batch to now span >= CRC_MAX, so no CRC alias can be credited;
validate newest first as in iter 7).
Files: src/epoch.zig, docs/zig-port.md, docs/architecture.md.
Checks: zig build test, -Dleakcheck, gc-bc wasm32, check.sh check_fail=0; gen_stress checksum
549783166449 on kt-c and kt-zig epoch, --leak-check balanced on both.
A/B kt-zig epoch (3 rounds each, head / fusion only / fusion+credits):
  wide 8.33 / 7.74 / 6.02 s, big_live 0.73 / 0.67 / 0.48, huge 1.45 / 1.36 / 1.37,
  live_heap 0.17 / 0.16 / 0.16, cyclic 0.09 / 0.08 / 0.09. Checksums unchanged, RSS -3% wide/big_live.
Quick runs vs baseline: iter-8 1.40x RSS 0.97, iter-8b 1.40x RSS 0.97.
vs best (iter-6): iter-8 1.0209x RSS 0.9988; rerun iter-8b 1.0160x RSS 0.9994.
  kt-zig big_live epoch 1.53/1.57x, wide 1.40/1.40x, live_heap 1.11/1.09x. Lowest: c ops epoch 0.96/0.94x
  (C, untouched), zig drop epoch 0.96 (acyclic, no detection) = noise.
Reverted: the A/B per-case gains give ~1.5% on the geomean (ln sum 0.86 / 57); the rerun did not
confirm 2%. Fusion alone is ~0.8%.
Also tried and dropped in this iteration (zig ops epoch, 1.1 s vs 0.6 for the others):
- prefetch 8 entries ahead in applyLog's decrement pass: lru_move within noise.
- collector spins 50 us on the queue before sleeping on cv_work: sys 0.13 -> 0.02 s but lru_move no
  faster (both threads saturated); collector applyLog is the throughput limit.
- KX_GC_LOG_CAP sweep: 8192 gives lru_move 37 -> 23 ns, zig ops 1.10 -> 0.81 s, but RSS +0.4-0.7 MiB
  (the comment at LOG_CAP already records that trade); C ops epoch is insensitive to the cap (collector
  apply = 1.1 s of 1.6 s, lru 57 ns vs Zig 36: C applyLog is slower per entry than Zig's).
Notes for later: the saved patch is ready (+1.5%); it needs one more independent gain in the same
release to clear 2%, e.g. port Zig's faster apply path to C epoch ops, or parallel MarkGray/Scan in
the Zig drain (C has it).

## Iteration 9: KEPT (commit 14c0508)
Hypothesis: the Zig epoch exit drain is the remaining Zig-vs-C gap in both time and peak RSS
(kt-zig big_live 185 MiB vs kt-c 124, live_heap 27 vs 20, huge 822 vs 670; C skips the drain). RSS
probes (getrusage maxrss at each drain phase, huge_live) showed the drain adding ~320 MiB on top of
the program's 546 MiB peak: c_work grown to 16.7M entries (Scan's scanChild pushed every MARKED child,
so a doubly linked list left one stale `prev` entry per node; MarkGray also kept every marked object
on both c_marked and c_work, and the ArrayList root pushes all 10M at once), plus cw_m and its batch copy.
Changes (src/epoch.zig, docs/zig-port.md, docs/architecture.md), bundled with iter 8's saved patch
(fused + credited Sigma, +1.5% alone):
- scanChild pushes gray children only (only MarkGray makes objects gray; scanOne skipped others anyway);
- MarkGray is breadth-first over c_marked (no c_work during mark); mgChild no longer pushes c_work;
- closeSets hands cw_m's buffer to the batch when cap > MARKED_KEEP instead of copying;
- rt_gc_collect frees published returns while the full cycle runs (publishReturns broadcasts cv_done
  when full_req); `returned` counts those so the outer loop still runs another round for their logs.
  Alone this was only +1-5% on 3 drain cases (huge's returns appear in validate's last loop).
A/B vs iter-8 binaries (R=3): huge 1.42 -> 1.25 s, 820 -> 738 MiB; big_live 0.47 -> 0.44, 176 -> 159;
wide 6.01 -> 5.65, 929 -> 871; live_heap 0.17 -> 0.16, 25.8 -> ~23.5 (RSS varies +-2 MiB run to run).
Remaining drain growth on huge: the major's root list (deferred bitmap drained into c_roots, 80 MiB)
and cw_m members (80 MiB) coexist during CollectWhite; returns lag the mutator by ~20 MiB.
Checks: zig build test, -Dleakcheck, gc-bc wasm32, check.sh check_fail=0; gen_stress kt-zig epoch
checksum 549783166449, --leak-check OK.
Quick runs vs baseline: iter-9 1.41x RSS 0.96, iter-9b 1.41x RSS 0.96.
vs best (iter-6): iter-9 1.0221x RSS 0.9937; rerun iter-9b 1.0243x RSS 0.9947.
  kt-zig big_live epoch 1.68/1.67x (RSS 0.88/0.86), wide 1.47/1.48x (0.91/0.90), huge 1.17/1.17x
  (0.90/0.93), live_heap 1.12/1.07x (0.88/0.88). Outliers in untouched code: zig cycles perceus RSS
  1.08/1.06, kt-c big_live epoch RSS 1.06 (baseline 132.4; best's 124.5 was low) = noise.
best.tsv = iter-9b.
Notes for later:
- C epoch scan_child has the same stale-push pattern (plus im_note for incremental majors); C skips the
  drain in measured runs, but in-run detections / KX_GC_EXIT_DRAIN would benefit.
- Small kt benches (24 cases, ~0.09 s, ~2.2 MiB): rt_alloc is a direct malloc call into mimalloc
  (zkotlinc --alloc default); nothing in zgc to trim there.
- Drain peak could drop another ~80 MiB on huge if CollectWhite's members could reuse the root list.

## Iteration 10: REVERTED (patch runs/iter-10-fullbatch-deferswap.patch)
Hypothesis: the Zig incremental collector's collector time is ~2x Zig perceus' (kt cyclic 76 vs 32 ms of
pauses). Phase probe (take/mark/scan/collect/free ms): cyclic 11/15/8/18/22, big_live 50/148/50/218/135. On
big_live, 367 ms of the 0.68 s run is the exit rt_gc_collect: the first major's first batch (one seed)
holds 1,999,999 of the 2M list nodes; the missing node (node 0, which only random `prev` links reach)
points into it, so the whole list fails the check and a second major traces it again. Same at exit of
live_heap (200k nodes). No in-program batch fails on any kt bench.
Changes:
- src/incremental.zig collect(): in a full step (no pause budget) a batch that would fail (read-only
  anyExternal pass) takes in more seeds, the limit doubling, while seeds remain; a batch that passes stays
  CC_BATCH seeds. (First version, one unbounded batch in full steps: same time, but kt cyclic RSS +8% from
  the batch array at exit.) docs/zig-port.md.
- Bundled, peak RSS: Zig perceus major copied cc_deferred onto cc_roots while both were alive; now the
  larger buffer takes the smaller's roots (std.mem.swap). Same in perceus/gc.c (C uses a fresh roots buffer
  per collection, so only ~1% there). docs/architecture.md.
Checks: zig build test, -Dleakcheck (same regions-unit stderr failure as HEAD), gc-bc wasm32, check.sh
check_fail=0; gen_stress kt-zig incremental + perceus checksum 549783166449, --leak-check OK.
A/B: kt-zig incremental big_live 0.69 -> 0.51 s (RSS =), live_heap 0.16 -> 0.15; kt-zig perceus big_live
176 -> 152 MiB, live_heap 30.0 -> 24.9 MiB, zig cycles perceus 62.3 -> 57.6, zig ops perceus 6.53 -> 6.08,
c ops perceus 6.03 -> 5.98; times unchanged.
Quick run iter-10 vs baseline: 1.42x, RSS 0.95. vs best (iter-9b): speed 1.0046x, RSS 0.9898.
  kt-zig big_live incremental 1.36x; RSS kt-zig big_live perceus 0.87, live_heap perceus 0.83, zig cycles
  perceus 0.93, zig ops perceus 0.93. Lowest: zig ops epoch 0.90x (untouched, known noisy).
Reverted: real per-case gains, but +0.5% speed / -1.0% RSS on the geomean, both below the 2% rule.
Notes for later:
- The patch is clean and ready to bundle (-1% RSS, +0.5% speed).
- Remaining RSS gaps vs baseline are the 8 B-per-root deferred PtrStack of C perceus / C incremental
  (kt-c big_live 154-155 vs 144.6 MiB, c ops 5.7-5.9 vs 5.4): a bitmap deferred set (as Zig incremental
  has) would win ~0.6% RSS geomean. C ops epoch 9.1 MiB vs 5.4 for the others: KX_GC_LOG_CAP=1024 makes
  it worse (14 MiB), so its RSS sits in the queue/log design, not one buffer.
- Zig incremental in-program costs (cyclic 19 ns/object vs perceus 8) are spread over take/mark/scan/
  collect/free passes and bitmap cursors; no single hot spot.

## Iteration 11: REVERTED (patch runs/iter-11-alloccut-fullbatch-deferswap.patch)
Hypothesis: C epoch ops peaks at 9.1 MiB against 6.3 for Zig epoch (live set 2.6 MiB). KX_GC_DEBUG: C slabs
3.5 MiB vs Zig 2.75: allocation-heavy logs hold dead cells until applied (alloc_drop alone 8.6 vs 6.6 MiB).
Zig ends a log after ALLOC_CUT (1024) traced allocations (allocCut); C had no cut. Ported it: rt_alloc_trace
counts down alloc_left, alloc_cut() lowers the per-log limit log_lim (snapshot of log_cap at log_new, as in
Zig; log_op compares against log_lim instead of the atomic log_cap). KX_GC_DEBUG prints alloc-cuts.
Bundled with iter 10's saved patch (Zig incremental full-step batch growth + perceus deferred swap).
Files: epoch/gc.c, docs/architecture.md (+ iter-10 files).
Also measured and not taken: KX_GC_LOG_CAP 8192 / 4096 on top of the cut: RSS within noise (7.5-8.4),
C lru_move 57 -> 68-70 ns at 8192 (C applyLog per-log overhead), so the C LOG_CAP stays 32768.
Malloc vs mmap'd logs: not pursued (pages untouched by small logs are not resident either way).
Small kt benches: confirmed bound by libmimalloc.dylib (zkotlinc --alloc default, dyld stub per call,
~84 instructions per alloc+free iteration); zgc code is not on that path.
A/B (R=3): c ops epoch RSS 9.1 -> 8.45 MiB, alloc_drop 14.7 -> 12.0 ns/op; kt-c wide RSS 912 -> 891 MiB;
kt-c cyclic / live_heap / big_live / huge / short_lived unchanged. Checks: check.sh check_fail=0.
Quick run iter-11 vs baseline: 1.42x, RSS 0.95. vs best (iter-9b): speed 1.0073x, RSS 0.9873.
  c ops epoch 1.15x (RSS 0.93), kt-zig big_live incremental 1.36x, RSS kt-zig live_heap perceus 0.83,
  kt-zig big_live perceus 0.87, kt-c big_live epoch 0.94, zig ops perceus 0.93. Lowest: zig drop epoch
  0.95x (untouched).
Reverted: +0.7% speed / -1.3% RSS on the geomean, both below the 2% rule (the alloc cut adds ~0.3% RSS
over iter 10's patch alone).
Notes for later:
- The bundled patch is clean and ready (-1.3% RSS, +0.7% speed). Missing ~0.7% RSS: a bitmap deferred
  set for C perceus / C incremental (c ops 5.8 vs 5.4 MiB, kt-c big_live 155 vs 145) would close it.
- Both geomean targets (2x, 0.5x) are out of reach: the 12 small kt cases (alloc_throughput, short_lived) are mimalloc / process-floor
  bound, phases/drop/cycles/huge/wide are live-data bound.

## Iteration 12: KEPT (commit 7545627)
Hypothesis: on pure cyclic garbage, C perceus / C incremental peak RSS is set by the minor root threshold
(10000): every buffered root holds its garbage until the collection, plus CollectWhite's 8 B-per-object
cc_garbage list (kt cyclic_garbage perceus: 40000 garbage objects per 10000 roots, garbage_cap 65536).
A sweep of CC_THRESHOLD (10000 / 5000 / 2500): cyclic perceus 4.45 / 3.34 / 2.83 MiB, but live_heap +20% time
and big_live +8 MiB, so not as a global floor.
Change: threshold starts at CC_MIN_THRESHOLD (CC_THRESHOLD / 4) and only a "pure" collection (live <= traced /
CC_PURE_RATIO, 8) may halve it below CC_THRESHOLD; any other outcome restores the 10000 floor. C incremental's
initial cc_trigger follows. First A/B: live_heap perceus 0.83x time: instrumented majors 6 -> 10, each
reclaiming 0.05-0.5%. Cause (pre-existing knife edge): at cc_major_mult = 4 = CC_MAJOR_TRACED_RATIO the
deferral limit equals what the last major traced (200k), and live churn defers ~every old node, so a few
dozen young roots decided whether a major re-traced the list. Fix: CC_MAJOR_HEADROOM (= CC_THRESHOLD) roots
added to the limit in perceus/gc.c and incremental/gc.c (alone: live_heap perceus RSS 0.97, c ops incr 0.95).
Bundled with the saved iter-11 patch (Zig incremental batch growth, perceus deferred swap, C epoch alloc cut).
Files: common/trial_deletion.inc, perceus/gc.c, incremental/gc.c, docs/architecture.md (+ iter-11 files).
Zig collectors unchanged for the threshold (they keep the 10000 floor; documented).
Checks: check.sh check_fail=0; gen_stress kt-c perceus + incremental checksum 549783166449, --leak-check OK.
A/B (5 rounds, C only): cyclic perceus RSS 0.633, incr 0.700; live_heap incr RSS 0.739 (time 1.2x),
live_heap perceus RSS 1.059 (+9 trace slabs: more minors promote more young pairs live at that moment),
big_live RSS perceus 1.010 / incr 1.024, c ops incr RSS 1.045; times equal.
Quick run iter-12 vs baseline: 1.42x, RSS 0.93. vs best (iter-9b): speed 1.0085x, RSS 0.9709.
  kt-c cyclic perceus RSS 0.64, cyclic incr 0.70, live_heap incr 0.74 (1.08x), kt-zig big_live incr 1.35x,
  kt-zig big_live perceus RSS 0.87, live_heap perceus 0.83, c ops epoch RSS 0.93; worst c ops incr RSS 1.05.
best.tsv = iter-12.
Also profiled and not pursued:
- C epoch ops lru_move (75% of c ops epoch): mutator busy ~80%, back-pressure waits ~14%, collector apply
  3.6 ns/entry over 92847 short logs; the rest is header writes by the collector on the lines the mutator
  reads (design-bound). Zig lru 43 ns vs C 52-58 on the same machine state.
- perceus exit drain on big_live: cc_garbage grows to 2M entries (+~9 MiB over the 146 MiB in-program peak);
  freeing garbage before all CollectWhite passes finish is unsafe (later passes read garbage headers).
Notes for later:
- Port the pure-garbage floor + headroom to Zig perceus (src/common/trial_deletion.zig adaptThreshold,
  src/perceus.zig majorDue) and Zig incremental (own threshold logic, src/incremental.zig ~576-591):
  kt-zig cyclic perceus 4.88 MiB / incremental 3.98 MiB should drop like C.
- C deferred bitmap still open (c ops perceus/incr 5.7-6.1 vs 5.4 MiB baseline).

## Iteration 13: REVERTED (patch runs/iter-13-zig-pure-floor.patch)
Hypothesis: port iter 12's pure-garbage threshold floor (start at CC_MIN_THRESHOLD = 2500, halve below
10000 only after a collection with live <= traced / CC_PURE_RATIO) to Zig perceus (TrialDeletion) and Zig
incremental (shared td_mod.nextThreshold), plus CC_MAJOR_HEADROOM in src/perceus.zig majorDue (same
MULT_MAX = TRACED_RATIO = 4 knife edge as C; Zig incremental's MAJOR_MULT_MAX is 16, so not there).
Files: src/common/trial_deletion.zig, src/incremental.zig, src/perceus.zig.
Checks: zig build test SUITE OK (check.sh / quick run not done: reverted on the A/B).
A/B (R=5, ab/build13.sh): kt-zig cyclic_garbage perceus RSS 4.9 -> 2.9 MiB (0.60), incremental 4.0 -> 2.6
(0.65, 1.12x), zig cycles perceus RSS 0.96 (1.05x); live_heap / phases / cycles incr / big_live incr flat.
REGRESSION: kt-zig big_live_churn perceus 145.2 -> 164.2 MiB (1.13), deterministic (env padding, purge
delay: no change). Not the headroom (without it: 164), not the roots-buffer shrink rule (pinned to
CC_THRESHOLD: 164). Same pool pages (5425) and same exit-major work; collections 543 -> 2064 (churn minors
are pure garbage pairs, so the threshold sits at 2500). An external ps timeline shows the difference is
malloc reuse: at HEAD the deferred PtrStack's growth to 1.84M entries (~15 MiB) during churn lands in
freed-but-resident memory (RSS 122 -> 125), with the floor it takes fresh pages (128 -> 144), and the exit
major's garbage list adds fresh 16 MiB again. Any getrusage probe inside collectCycles made it vanish
(146 MiB), so it is layout/heap-state sensitive.
Reverted: best-case geomean ~ -1.7% RSS (2 kt cases + cycles; below 2%) and one deterministic +13% case.
Notes for later:
- The patch is clean; it needs a fix for big-buffer peaks first. Root cause candidate: PtrStack growth by
  realloc doubling of 8-16 MiB buffers (deferred, td.garbage) whose placement depends on prior heap state.
  kt-c big_live perceus/incremental (156 / 159 vs 145 baseline) are likely the same kind of peak: a
  deferred set that does not grow a 16 MiB array (bitmap / chunked stack), or a garbage list reusing the
  consumed root prefix, could fix both and make this port keepable.

## Iteration 14: KEPT (commit d7034ac)
Hypothesis: Zig perceus' 8-byte-per-object buffers (deferred roots PtrStack, each collection's garbage
PtrStack) set peaks on big structures and made iter 13's pure-floor port fail (big_live +13% via their
placement). Replace them with Zig incremental's bitmap PageSet and re-apply runs/iter-13-zig-pure-floor.patch.
Changes: src/common/page_set.zig (PageSet/Cursor moved from incremental.zig unchanged, `growing` flag shared);
perceus cc_deferred = PageSet walked in place by majors (markDeferred, deferredPass; deferRoot noinline);
td.garbage = stack up to a 512 KiB block (GARBAGE_STACK_MAX), PageSet past it (spill folded into the
capacity check, set paths noinline); GRAY_RECORD_MAX = capacity of a 512 KiB block; iter-13 patch on top.
Files: src/common/{page_set,trial_deletion}.zig, src/perceus.zig, src/incremental.zig, docs/architecture.md,
docs/zig-port.md.
Lessons (A/B with best-of-5 program nanos, ab/quick14.sh + ab/cmp14.sh):
- First version (all garbage in the set, deferred set) cost kt cyclic_garbage perceus +15-20% though it
  defers nothing: (a) the new major-path callers made LLVM outline markGray / collectWhite (call per root,
  +12%), fixed with @call(.always_inline) at the hot sites; (b) PageSet.add / a separate length test
  inlined into collectGray / collectWhite (+6-7%), fixed by spilling only when len == cap >= max, out of
  line. Final: cyclic ~+2%, live_heap ~flat, big_live perceus time 0.93-0.94x (exit major walks sets).
- Deferred set alone made big_live WORSE (145 -> 155): the exit major's 16 MiB garbage list then landed
  on fresh pages; a getrusage probe moved it back to 139 (malloc-placement sensitive). Bounding the
  garbage list removed the effect for good (130.7 deterministic).
- With the floor, live_heap perceus went 22.8 -> 25.1: minors at 80k roots grew the gray record to 1 MiB
  because GRAY_RECORD_MAX (65536) sat 4 entries past the 512 KiB block's capacity (65532). Aligning it:
  23.0. Tried and dropped: spilling drain-time roots into the deferred set (no effect: the exit roots
  were not the cause).
- zig ops perceus RSS 5.8 -> 6.2 with the deferred set: same buffers at the end, one pool page more;
  with a probe compiled in it is 5.71 (malloc placement of the 256/512 KiB root / gray buffers).
Checks: zig build test, -Dleakcheck balanced, check.sh check_fail=0 (iter-14-check.log, iter-14b-check.log).
Quick runs vs baseline: iter-14 1.43x RSS 0.92 (without the gray fix), iter-14b 1.42x RSS 0.91,
iter-14c 1.43x RSS 0.91.
vs best (iter-12): iter-14b speed 1.0034x RSS 0.9780; rerun iter-14c 1.0047x RSS 0.9786.
  kt-zig cyclic perceus RSS 0.60, cyclic incremental 0.66, zig cycles perceus 0.80, kt-zig big_live
  perceus 0.90 (time 0.93-0.94x), live_heap perceus 0.97 (1.03-1.06x); worst: zig ops perceus RSS 1.07.
  kt-c big_live epoch RSS 0.94 in all three runs (untouched; best's 132 vs 124 now) helps ~0.1%.
best.tsv = iter-14c.
Notes for later:
- C perceus could take the same bitmap deferred set + bounded garbage list (kt-c big_live perceus 156 vs
  145 baseline, c ops perceus 5.8 vs 5.4); needs a C PageSet in common/.
- C GRAY / garbage stacks: check the same 512 KiB-vs-capacity off-by-slack in common/trial_deletion.inc.
- Zig perceus live_heap: with the floor the threshold climbs to 80k roots late in the run (1 MiB root
  buffer); pacing, not buffers.

## Iteration 15: REVERTED (patch runs/iter-15-c-epoch-mut-line.patch)
Survey first (no code change), to find what is left with >= 2% potential:
- kt-zig epoch wide / huge / big_live: wall 5.70 / 1.23 / 0.45 s vs program nanos 3.42 / 0.43 / 0.22 s:
  the exit drain is 2.3 / 0.8 / 0.24 s (the C epoch skips it by default; forced with
  KX_GC_EXIT_DRAIN=1 the C drain is slower: 3.7 / 0.95 / 0.5 s). Drain profile (huge): collector detect
  ~65% (cwChild, mgChild, scanChild, trav), validate + freeCycleChild ~35%, mutator rt_free_trace runs
  alongside. Single-threaded and memory-bound; halving it would be ~1.6% speed geomean (wide+huge+big_live).
- The drain also sets these cases' peak RSS (temporary getrusage probes in detect): huge 632 MiB before
  the exit detection -> 783 after collectWhite (cw_m: 10M members = 80 MB, grown by realloc doubling to
  128 MiB cap, old+new block both resident) -> 833 final (returned-object chunks pile up while the
  mutator frees: ~+50 MB); big_live 124 -> 147 (Scan's c_work 16 MiB) -> 162 (cw_m 16 MiB) -> 170;
  wide 759 -> 824 (roots) -> 870 (cw_m 64 MiB) -> 912. Fixing all of it (pre-sized cw_m, members array
  handed to the mutator as the return list) is ~ -0.5% RSS geomean: not pursued alone.
- kt-c wide in-program is faster than kt-zig (2.7 vs 3.4 s) because C epoch runs MarkGray/Scan on 4
  threads (mg_child / sb_child on helpers); porting parallel detection to Zig: ~0.8% est. Big port.
- Small kt cases: a trivial Kotlin hello (println only) is 2.31-2.33 MB RSS under every collector and
  runtime = the 12 alloc_throughput / short_lived cases: process + runtime floor (kt-zig epoch +0.15 MB).
- zig ops rc / perceus / incremental lru_move 23 ns: the bench's own pointer work (rc collects nothing,
  perceus differs by 0.6 ns); c ops rc / perceus / incremental likewise: mutator-bound, ~1.0x is the floor.
Hypothesis: C epoch ops (1.58 s vs Zig epoch 1.07 s; lru_move 52-62 vs 36 ns, alloc_drop 12 vs 9.7) suffers
the false sharing the Zig port fixed with its cache-line-aligned `Mutator` struct: in the C binary
`alloc_left` shared a line with the mutex `mu`, `cur` with `q_head` / `full_done`.
Change: epoch/gc.c only: cur, log_lim, alloc_left, t_allocs/t_frees, ret_local/ret_pos, in_boundary,
slab_release, bump, free_list, slab_cur, hot, hot_bytes in one `mut` struct aligned to 128 B
(Apple line size) with a trailing pad.
A/B (5 alternating rounds, c ops epoch 4M): base rc_pair 3.05-3.23, alloc_drop 11.9-12.8, lru 51.8-61.6,
wall 1.49-1.83 s; new 3.12-3.71, 12.7-13.6, 58.4-65.6, 1.62-1.74 s: no gain (alloc_drop slightly worse).
kt-c epoch live_heap / big_live / cyclic: identical (0.21 / 0.30 / 0.12-0.13 s).
Reverted (no correctness gate / quick run: falsified on the A/B). False sharing is not what limits C
epoch ops; the C collector's apply rate is (see iteration 8 notes).
Notes for later:
- The remaining time geomean levers are each ~1%: Zig exit drain (parallel MarkGray/Scan port, C has
  it), Zig epoch drain memory (~0.5% RSS), C perceus/incremental bitmap deferred set (~1% RSS).
  Bundle two of them in one release to clear the 2% rule.
- C epoch ops: compare the C collector's apply loop instruction by instruction with Zig's
  (applyLog/decApply, collector_main inlines apply_log); the mutator side is not the difference.

## Iteration 16: REVERTED (patch runs/iter-16-walk-prefetch.patch)
Survey: zig phases rc / perceus / incremental / compact take 0.133 s against 0.074 for epoch, with the same
total CPU (epoch's slabs keep per-slab counts; the shared Zig pool reclaims pages by walking free lists).
`sample` of gc-phases-rc 400000 400: Pages.step (the lazy-reclaim walk in src/common/regions.zig) is 72% of
the time. Its inner loop is a dependent pointer chase over the class's free list, one miss per block.
The C pool (common/regions.inc) has no walk, so this is Zig only.
Hypothesis: blocks freed in allocation order sit at a fixed stride along the list, so a software
prefetch along the stride between the last two blocks hides the chase latency.
Change: src/common/regions.zig Pages.step prefetches (write) a + (a - last) * WALK_PREFETCH_BLOCKS;
WALK_PREFETCH_BLOCKS = 32 (named constant; sweep 4 / 8 / 16 / 32 / 64: rc 12.2 / 11.7 / 10.4 / 9.6 / 9.8
ns per object, from 13.1). docs/zig-port.md (Lazy reclaim). Also tried and dropped: a local cursor
instead of `self.unsorted` in the loop (no change, 9.5 ns).
Checks: zig build test SUITE OK, check.sh check_fail=0 (iter-16-check.log). Checksums unchanged.
Quick runs vs baseline: iter-16 1.45x RSS 0.92, iter-16b 1.45x RSS 0.91.
vs best (iter-14c), exact geomeans: iter-16 speed 1.0184 RSS 1.0012; rerun iter-16b 1.0193 RSS 0.9999.
  zig phases compact 1.37/1.38x, rc 1.35/1.34x, perceus 1.32/1.32x, incremental 1.31/1.33x; RSS unchanged.
  Lowest: 0.94-0.96x on untouched cases with no walk (kt-zig live_heap epoch, zig cycles perceus,
  kt-zig short_lived perceus), different cases in each run = noise.
Reverted: confirmed and real, but +1.8-1.9% on the speed geomean, under the 2% rule.
Notes for later:
- The patch is clean and ready (+1.9% speed, RSS neutral). Bundle it with any other gain >= ~0.2%
  (e.g. iter 10/11-style RSS work, or C perceus/incremental bitmap deferred set) to clear 2%.
- phases pool cases are still 9.6 ns per object against epoch's 6.7: what is left in step is the
  store into each block (relinking per page) and page-header updates; a count-only first pass
  (skipping the relink when every counted page turns out empty) could cut it further.

## Iteration 17: KEPT (commit c652f91)
Hypothesis: iter 16's walk prefetch (+1.9%, saved patch) plus one more cut in the same walk clears 2%:
Pages.step rewrote every block's link (reversing each page's blocks into a page-local list). Sort a
run at a time instead (consecutive list blocks on one page): their links already chain them, so a run
costs one store into its last block (linked to the page's previous head; first run sets `tail`), and a
page whose blocks are all found costs none. `pg.walk` / page init checked once per run; nfree kept in a
register over the run; prefetch now .read (the walk no longer writes the blocks).
Files: src/common/regions.zig (Pages.step), docs/zig-port.md (Lazy reclaim).
Profile first: with the prefetch, step still 63% of gc-phases-rc 400000 2000 (`sample`); loop
disassembly showed the list cursor stored/reloaded through `self` each block (iter 16 found a local
cursor alone did not help: memory-bound).
A/B (7 alternating rounds, gc-phases 400000, 24 rounds): rc 9.4-9.8 -> 8.9-9.3, perceus 9.6-9.9 ->
8.9-9.3 ns/obj. At 400 rounds only ~2% (prefetch-distance sweep 8/64/128 not better than 32; noisy).
Tried: removing the store outright segfaults (c.page's list is relinked through it) - not a shortcut.
Checks: zig build test SUITE OK; -Dleakcheck output identical to HEAD (same intentional imbalances);
check.sh check_fail=0 (iter-17-check.log). Checksums unchanged.
Quick runs vs baseline: iter-17 1.46x RSS 0.92, iter-17b 1.46x RSS 0.91.
vs best (iter-14c): iter-17 speed 1.0221 RSS 1.0010; rerun iter-17b 1.0246 RSS 1.0008.
  zig phases compact 1.44-1.45x, rc 1.40-1.42x, perceus 1.40-1.41x, incremental 1.35-1.39x.
  Lowest 0.95x on untouched cases, different in each run (zig ops epoch, kt-zig short_lived epoch) = noise.
  RSS worst kt-c big_live_churn epoch 1.06 both runs: C, untouched; iter-14c had the lucky 124 MiB (see iter 14).
best.tsv = iter-17b.
Notes for later:
- Remaining phases pool gap: 9.1 vs epoch 6.3 ns/obj; the walk is now a read-only chase. Runs that
  cross a page boundary mispredict the prefetch for the last 32 blocks of each page (256 B class: half
  the page); a per-run prefetch of the next run start is impossible without the link, so the next lever
  is per-page free counts at free time (design change to the free fast path, measure short_lived).
- Still open: Zig epoch drain memory (~0.5% RSS), C perceus/incremental bitmap deferred set (~1% RSS),
  Zig parallel MarkGray/Scan (~0.8% speed).

## Iteration 18: REVERTED (patch runs/iter-18-c-pageset.patch)
Hypothesis: the C perceus / C incremental peaks above baseline (kt-c big_live 156 / 159 vs 144.6 MiB, c ops
5.78 / 6.11 vs 5.4) are their 8-byte-per-object collector buffers, as in Zig before iter 14: the deferred
PtrStack and the unbounded cc_garbage list (16 MiB on big_live's exit major, realloc doubling).
Changes: common/page_set.inc (C port of src/common/page_set.zig; bitmaps from calloc, not the trace pool,
whose slab take can start a collection); trial_deletion.inc: cc_garbage bounded to CC_GARBAGE_STACK_MAX
(512 KiB), the rest spilled (noinline) into cc_garbage_set; perceus/gc.c: cc_deferred is a PageSet walked in
place by majors (mark_deferred, scan / collect passes, cleared before the garbage is freed), defer_root
noinline; incremental/gc.c: cc_deferred PageSet, minor slices defer into it, an unbounded major slice walks
it in place (collect_slice with_set), a bounded major step slices the set first (CC_SLICE taken out per
slice, persistent cursor; the rest stays deferred); merge_deferred gone. Docs NOT yet updated in the patch
(README / docs/architecture.md need the C deferred-set + garbage-bound text).
Lesson: with second callers (set walks) LLVM outlined mark_gray / scan / collect_white in incremental:
kt-c cyclic incr pause total 43 -> 56 ms (+30%); fixed with CC_PASS (always_inline) on the three.
Checks: check.sh check_fail=0 (iter-18-check.log), zig build test SUITE OK, gen_stress kt-c perceus +
incremental checksum 549783166449, --leak-check OK on both.
A/B (ab/build18.sh + run18.sh, RSS deterministic): big_live perceus 156.0 -> 118.9, incr 159.0 -> 120.6
(garbage bound alone: incr 147.3), live_heap perceus 24.5 -> 22.4, incr 24.8 -> 23.2, c ops perceus
5.78 -> 5.38, incr 6.09 -> 5.23, cyclic unchanged.
Quick run iter-18 vs baseline: 1.45x, RSS 0.90. vs best (iter-17b): speed 0.9931, RSS 0.9841.
  RSS: kt-c big_live incr 0.76, perceus 0.76, c ops incr 0.86, live_heap perceus 0.91, c ops perceus 0.93,
  live_heap incr 0.94; sum over the touched cases = -1.6% on the geomean (so a rerun cannot reach 2%).
  Time: kt-c live_heap incr 0.91x (real: 0.11 -> 0.12-0.13 in A/B), big_live perceus 0.96x, live_heap
  perceus 0.97x; others below 0.95 untouched Zig (kt-zig live_heap perceus 0.93, zig ops epoch 0.93) = noise.
Reverted: -1.6% RSS, below the 2% rule.
live_heap incr cause (DBG trace of steps): HEAD's big major counted 475k traced for a 200k list (a first
slice over budget traced the list, then the unbounded rest traced it again), which made it "unproductive"
(mult 2) and kept majors away; with the set the same major counted 276k (productive, mult 1, limit 79k
deferred), so two more majors at 200k / 400k traced reclaimed ~1.8k each. Also the exit major is slower
(8.3 vs 5.6 ms for ~200k objects: three set walks + garbage-set spill/walk).
Notes for later:
- The patch is clean and ready (-1.6% RSS, ~-0.2% speed). Bundle it with Zig epoch drain memory (pre-sized
  cw_m / members handed back as the return list; kt-zig big_live epoch 161 vs kt-c 124, huge 764 vs 677,
  live_heap 24 vs 19.5: ~ -1% RSS) to clear 2%, and add the docs.
- Before keeping: fix live_heap incr (e.g. count cc_traced once per object in a step that goes unbounded
  after an over-budget first slice, or treat a re-traced first slice as unproductive for pacing).

## Iteration 19: KEPT (commit 98a8179)
Hypothesis: bundle iter 18's saved C patch (bitmap deferred set + bounded garbage list for C perceus /
incremental, -1.6% RSS) with the Zig epoch drain-memory cut noted in iter 15 (members array grown by
realloc doubling + a second copy of every freed member in return chunks) to clear 2% RSS.
Changes: runs/iter-18-c-pageset.patch applied as is (C). incremental/gc.c: a productive major step
halves cc_major_mult instead of resetting it to 1 (fix for iter 18's live_heap incr regression: the DBG
trace showed the major with 111k young roots reclaiming 74.5k of 274k traced = 27% > 25% "productive",
mult 4 -> 1, then two majors re-traced the 200k list for ~1.8k each; with halving one of them goes;
0.12 s -> ~0.104 vs HEAD 0.099 in program nanos). src/epoch.zig: `Members` = list of RetChunks
(push as cheap as PtrStack.push; chunk len sealed at batch take); Batch.chunks; validateReady walks the
chunks down with the sets without dividing and hands a chunk (compacted: validate nulls zombie and
failed-set slots; copied into c_ret's tail if it fits, else spliced) once the set holding its first
member is tested; validate takes per-chunk slices; spanSegs mallocs the slice list for multi-chunk sets.
Docs: docs/architecture.md (C deferred set / garbage bound / incremental halving), docs/zig-port.md.
Lessons (A/B: ab/i19/{build,rebuild-zig}.sh + wall.py, interleaved wall medians):
- kt-zig live_heap / cyclic sets are ~2 members (live_heap: 2M sets for 4.2M members): per-set and
  per-member overheads matter. Per-member `g / 254` (memberSlot) and a member-walk cursor cost
  5-9% on live_heap / cyclic / big_live epoch.
- The biggest one: validate with TWO call sites (single-chunk + spanning) was no longer inlined:
  +6-9% on all three. One call site (segs = &one or spanSegs) fixed live_heap (+1%).
- Ruled out by experiment: return order (descending / ascending / reversed in chunk), handover vs
  copy-return, fresh vs recycled chunk memory. Instruction counts are useless here (spin waits:
  +-75M between runs of one binary). cyclic_garbage epoch is still ~+5% (cause not found).
Checks: zig build test SUITE OK, -Dleakcheck SUITE OK, check.sh check_fail=0 (iter-19d-check.log).
Quick runs vs best (iter-17b): iter-19 (v1) speed 0.9968 RSS 0.9751; iter-19b (+halving) 0.9906 /
0.9762; iter-19c (walk cursor) 0.9954 / 0.9760; iter-19d (final) 0.9964 / 0.9766.
iter-19d vs baseline: 1.46x, RSS 0.89.
  RSS: kt-c big_live incr 0.76, perceus 0.76, c ops incr 0.86, kt-zig huge epoch 0.86 (764 -> 658),
  live_heap epoch 0.89, kt-c live_heap perceus 0.91, kt-zig big_live epoch 0.93, wide epoch 0.94.
  Slowest: kt-c live_heap incr 0.94x, kt-zig live_heap epoch 0.95x, cyclic epoch 0.95x.
  c ops epoch RSS 1.07 is noise (C epoch includes neither changed file; best had a lucky 7.97 median).
best.tsv = iter-19d.
Notes for later:
- kt-zig cyclic_garbage epoch +5%: 3912 detections of ~1000 members; candidates: per-detection
  chunk-pointer PtrStack malloc, the per-detection partial last chunk spliced as its own return chunk
  (mutator frees a 6-item chunk), cw_ends count().
- iter-16/17-style Zig phases work and the Zig parallel MarkGray/Scan port (~0.8%) remain.

## Iteration 20: REVERTED (patch runs/iter-20-compact-threshold.patch)
Hypothesis: compact (src/compact.zig) still resets its root threshold to THRESHOLD_MIN (1000) after any
productive collection, the pattern iter 1 fixed for perceus / incremental: with a live structure behind
the roots (bench/native/cycles.zig shared_20k / shared_200k) it re-traces the structure at 1000, 2000,
4000, ... roots. Per-scenario profile (gc-cycles-<gc> 2000000): compact shared_20k 104 / shared_200k 136
ns per cycle vs perceus 39 / 40; garbage and ring scenarios compact is the fastest.
First version (halve when g >= s / 2, stay in between) breaks tests/native/compact.zig thresholdGrowth
("productive collection resets the threshold", 100 self-loops after THRESHOLD_MAX), which is off-limits.
Final: unproductive (g < s/4) doubles as before; pure (live <= s / PURE_RATIO, 8) resets to THRESHOLD_MIN as
before; mostly-garbage with live data (g >= s / SHRINK_RATIO, 2) halves; in between stays.
shared_20k 104 -> 77, shared_200k 136 -> 70 ns per cycle; gc-cycles-compact 0.675 -> 0.48 s, RSS =.
Files: src/compact.zig only (docs had no text on compact's threshold; source comment updated).
Checks: zig build test SUITE OK, check.sh check_fail=0 (iter-20-check.log).
Quick run iter-20 vs baseline: 1.46x, RSS 0.89. vs best (iter-19d): speed 1.0015, RSS 0.9993.
  zig cycles compact 1.39x (RSS 0.98); no other case outside +-5%.
Reverted: real (+0.6% expected from the one case), below the 2% rule.
Also profiled (no change): Zig incremental per-object cost (kt cyclic 73 ms pauses vs C incremental 46,
perceus 33). sample of gc-cycles-incremental garbage: step 55% (take ~100, mark ~200, scan ~125,
collect+freeGarbage ~440 samples of 593), children objTrav / garbageChild / batchChild / markChild
70-90 each, PageSet.lookup ~5: spread over the passes, as iter 6 / 10 found. compact ring_1m RSS 51 vs
perceus 43 MiB = its flat gray-set array (1M pointers), inherent to compact's small-code design.
Notes for later:
- The compact patch is clean and test-compatible (+0.6% speed): bundle it with another ~1.5% gain.

## Iteration 21: REVERTED (patch runs/iter-21-retchunk-pool.patch)
Hypothesis: Zig epoch's own peak RSS on small kt benches is allocator overhead, not live data. kt-zig
cyclic_garbage epoch 5.2 MiB vs incremental 2.7. vmmap at exit (lldb `br s -n exit` + vmmap): the
"IOAccelerator" region (128 MiB + 896 MiB reserved, tag 100) is the kt runtime's mimalloc arena:
1.86 MiB resident for epoch vs 0.54 incremental; Untagged (slabs + mmap'd logs) 1.31 vs 0.34 MiB
(slab chunk 1.06 MiB). MIMALLOC_SHOW_STATS=1 works on the kt binaries: pages touched epoch 1.8 MiB,
incremental 0.15, perceus 0.56; alloc_throughput / short_lived epoch 0.46 vs 0.12 (no RSS effect there).
Temporary malloc_size accounting in host_util showed the collector's host.malloc data peaks at only
0.47 MiB, so ~1.3 MiB is mimalloc pages: return chunks malloc'd on the collector thread and freed on
the mutator (cross-thread frees), plus one page per size class per thread (ends arrays 4-8 KiB,
Members PtrStack 2 KiB, occasional 16-128 KiB stacks). MIMALLOC_PURGE_DELAY=0 / ARENA_EAGER_COMMIT=0: no change.
Change (src/epoch.zig): a mutex-guarded pool of up to 256 freed RetChunks (chunkNew / chunkFree) for
RetList.grow, Members.grow, retTake, handChunk, processReturns.
A/B (3 rounds, kt-zig epoch, old = HEAD binaries): cyclic_garbage RSS 4.95 -> 4.86 MiB (mimalloc
touched 1.8 -> 1.2 MiB), time same; alloc_throughput, short_lived, live_heap, big_live unchanged
(noise). (A new binary's first run is 0.15-0.3 s slower: first-exec cost, ignore.)
Reverted without a quick run (as iter 15): ~2% on one case of 57 = ~0.04% on the RSS geomean.
Also checked (no change): zig ops rc/perceus/incremental are bench-bound (lru_move ~23 ns of the
bench's own random pointer work, 5 reps x 4 ops x 4M = the 0.6 s); zig ops epoch alloc_drop spends
2/3 of the mutator in boundary -> processReturns (freeing returned objects, by design). zig phases
(400k x up to 256 B = ~102 MiB live) is live-bound at 104 MiB for every collector. kt-zig wide
epoch: program 3.40 s + exit drain ~2.3 s (pause_max 2322 ms) vs kt-c 2.75 s with no drain.
Notes for later: the remaining epoch-vs-incremental RSS gap on kt cyclic (2.5 MiB) is ~1.2 MiB
mimalloc pages + ~0.75 MiB slab overhead; only worth it bundled with something that moves more
cases. The geomean targets (2.0x, 0.5) look out of reach: ~25 of 57 cases are at the process floor,
mutator- or live-bound (kt alloc_throughput / short_lived x6 each suite, zig/c ops rc/perceus/incr,
zig churn rc/perceus/incr, zig phases x5, huge/wide live sets).

## Iteration 22: REVERTED (no patch kept; A/B only, no quick run)
Hypothesis: the Zig epoch exit drain (kt-zig wide 2.3 s, huge 0.8 s, big_live 0.24 s) is latency-bound in
Scan and CollectWhite, which go depth-first over `c_work` (the object popped next is the one just pushed,
so each pop waits for its children's headers). `sample` of the wide drain (3 s window): cwChild 416,
scanChild 370, freeCycleChild 221, trav.W 175, mgChild only 119 (MarkGray is breadth-first over
c_marked and overlaps its misses). otool: scanChild's hot instruction is the branch right after
`ldr x8,[x0]` (child header), i.e. the miss.
Tried (src/epoch.zig only, A/B ab/i22/{rebuild,run}.sh, 3 alternating rounds vs HEAD binaries):
 a) prefetch the children's headers when scanChild / cwChild push an object: no lead (DFS pops it at
    once): wide 5.70 -> 5.80, others +0-5%.
 b) a lookahead window (PREFETCH_AHEAD 8) between c_work and the traversal: popped objects get a
    prefetching trav and are traversed 8 pops later: wide 5.72 -> 5.53 s (-3%), huge/big_live =,
    but live_heap 0.16 -> 0.21 (+30%) and cyclic 0.10 -> 0.12 (+20%): the extra trav per object costs
    more than it saves on the ~2-member sets of the small benches. Best case worth ~0.06% geomean.
 (Bug to remember: obj.PtrStack.pop() does not check for empty, `pop() orelse` underflows.)
Also profiled (no change):
- huge drain: ~80 ns/object over ~5 passes of a list in allocation order: not miss-latency bound.
- Zig incremental (temporary counters): big_live majors=9 traced 6.44M (exit one ~4M), minors=2024
  traced 5.38M for 4.0M reclaimed; live_heap majors=6 traced 0.70M, minors traced 4.18M for 4.0M;
  cyclic minors traced 4.0M = reclaimed. Pacing is fine; the gap to perceus is per-object cost
  (cyclic 18 vs 8 ns). gc-cycles-incremental garbage with the phases noinline: freeGarbage 243 self,
  nextHeld (bitmap cursor) 194, take 135, collect 128, mark 125, markChild 122, objTrav 115,
  batchChild 95, garbageChild 86, scan 56 of ~1545: 7 passes + per-object set ops, no single hot spot.
- kt-zig cyclic epoch 4.89 MiB: slabs ever mapped 1.06 MiB (68 x 16 KiB, garbage backlog peaks ~35k
  cells) + mimalloc cross-thread pages (iter 21); C epoch maps 0.2 MiB of slabs.
Notes for later:
- Ready-to-bundle patches: runs/iter-20-compact-threshold.patch (+0.6% speed), runs/iter-21-retchunk-pool.patch
  (~0.04% RSS). No other lever >= 1% found that fits one iteration: Zig incremental needs a pass /
  set restructuring (fuse take into the pending->snap swap, letGo without per-object bitmap removes
  behind the cursor, fields+memory stages) for ~1.4% if it got halfway to perceus on kt cyclic /
  live_heap / big_live and zig cycles; Zig parallel MarkGray/Scan (~0.8%) is the other.

## Iteration 23: KEPT (commit 56a50a5)
Hypothesis: epoch Scan (Zig and C) walks depth first from the roots and traverses the children of every
object it makes white, one more walk of every edge on garbage (a cache miss per child). Every object
MarkGray grayed is a root or on a marked list (Zig c_marked, C per-worker `marked`), so Scan can go
down those lists in marking order and skip the white objects' children; scanBlack still blackens what
an externally referenced object reaches (white or not yet scanned), so the coloring is the same. A
marked object the DFS would no longer reach (edge dropped after MarkGray) gets scanned too: at worst a
wrong candidate, which validation rejects.
Changes: src/epoch.zig (detect: Scan over roots then c_marked; scanOne no trav for white; scanChild
removed). epoch/gc.c (Worker.scan_cur; phase_loop refills the work stack from the worker's own marked
list SCAN_REFILL = 4 * SHARE_CHUNK at a time during PHASE_SCAN outside the incremental major, so
sharing still works; scan_one traverses white children only while c_im). Bundled iter 20's saved
compact threshold patch (src/compact.zig). Docs: docs/architecture.md, docs/zig-port.md.
Survey first (no change kept): C epoch dec_apply always_inline into apply_log (as Zig decApply):
c ops rc_pair 3.2 -> 2.4, alloc_drop 12.1 -> 10.6, lru_move unchanged (the bulk), kt-c big_live/huge
-4%: ~0.15% geomean. C epoch logs mmap'd instead of malloc'd: kt-c cyclic epoch 3.8 -> 3.7 MiB only;
the rest of its mimalloc pages (1.5 MiB vs 0.9 incremental) are per-detection mallocs (2/4/10 KiB
blocks, 3.3K detections). Both saved in runs/iter-23-c-decinline-logmap.patch.
A/B (ab/i23/{run,zrun}.sh, 3 alternating rounds): kt-zig epoch big_live 0.46 -> 0.38 s (RSS 150 -> 142),
huge 1.27 -> 1.11, wide 5.72 -> 5.15 (RSS 825 -> 840), cyclic -10%, live_heap 0.16 -> 0.145; kt-c epoch
live_heap 0.205 -> 0.165, big_live 0.30 -> 0.27, cyclic 0.13 -> 0.11, huge -3%, wide =; c ops epoch =.
Checks: zig build test SUITE OK, -Dleakcheck SUITE OK, check.sh check_fail=0 (iter-23-check.log).
Quick runs vs best (iter-19d): iter-23 speed 1.0171 RSS 0.9987; rerun iter-23b 1.0216 RSS 0.9997.
iter-23b vs baseline: 1.49x, RSS 0.89.
  Gains (iter-23 / 23b): zig cycles compact 1.41/1.38x, kt-zig big_live epoch 1.15/1.20, kt-c live_heap
  epoch 1.17/1.17, kt-zig huge 1.13/1.14, wide 1.12/1.11, kt-c big_live epoch 1.10/1.10, kt-c cyclic
  epoch 1.06/1.10, kt-zig cyclic epoch 1.06/1.09, kt-zig live_heap epoch 1.08/1.06.
  Worst: untouched perceus/incremental cases 0.97 (load ~7, both runs); kt-c big_live epoch RSS 1.06 in
  23b is the known 124/132 MiB bimodality (seen in old and new binaries in the A/B).
Kept: the rerun clears 2% (first run 1.7%: the touched cases gained the same in both runs; the
difference is drift in untouched cases). best.tsv = iter-23b.
Notes for later:
- C incremental major (im_step) still uses the DFS Scan; it lists visited objects in im_seen, so the same
  change could apply there (kt-c huge/wide majors), if im_seen order is usable.
- runs/iter-23-c-decinline-logmap.patch (~0.15% speed + ~0.05% RSS) is ready to bundle.

## Iteration 24: REVERTED (patch runs/iter-24-c-mark-prefetch.patch, A/B only, no quick run)
Hypothesis: kt-c wide_graph_churn epoch (2.76 s, 1.08x, the biggest C wall time) is collector-bound and the
C MarkGray/Scan loop waits one cache miss per child header; a software-pipelined prefetch over the deep
work stack (a minor detection's roots) hides it.
Profile first: KX_GC_STATS pause_total 1.95 s of 2.7 s; `sample`: the mutator spends 1063 of 1294 samples
in boundary -> handoff (backpressure, KX_GC_DEBUG backpressure total 1.92 s); collector: apply 749 ms,
detect 1758 ms (mark 948, scan 638), validate 46 ms. 4046 minor detections, minor-visits 14.49M for
roots 14.35M (each root ~1 visit: ~10M phase-1 objects visited once to be promoted plus 4M garbage, about
the minimum), members 4M, majors 0. Parallel in 377 detections, ns/visit serial 64.9 vs parallel 57.1
(4 threads, load ~10). Hot spots: mg_child / sb_child on the child-header load.
Change (epoch/gc.c phase_loop): with work.len > 2 * PF_AHEAD (8), prefetch the object 2 * PF_AHEAD
pops ahead and, during Mark, trav the one PF_AHEAD ahead with a prefetching visitor.
A/B (ab/i24/{rebuild,run}.sh, 3 alternating rounds, kt-c epoch, old = HEAD):
 a) header + children prefetch: wide 2.71 -> 2.66 s (-2%), huge 0.63 -> 0.70 s (+11%), big_live
    0.28 -> 0.30, live_heap 0.17 -> 0.20, cyclic 0.12 -> 0.13.
 b) header-only prefetch: wide 2.78 -> 2.71 (noise), the others +2-5% (noise).
Reverted: no gain beyond noise on wide, and (a) regresses huge (pops ahead push children, so the extra
trav is wasted). Third prefetch attempt in detection loops (iter 7, 22, 24): drop the idea.
Notes for later:
- kt-c wide is throughput-bound on the collector (apply + detect ~2.5 s, mutator idle); remaining levers
  are parallel efficiency (64.9 vs 57.1 ns/visit with 4 threads: contention or load?) and apply (749 ms,
  random-heap inc/dec). Worth measuring ns/visit parallel on an idle machine before acting.
