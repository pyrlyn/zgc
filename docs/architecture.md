# zgc memory management: architecture

This document explains how memory is managed in programs compiled by the ZKotlin compiler
(`zkotlinc`). For the list of implementations and how to select one, see [`../README.md`](../README.md).

## 1. Layers

```
generated code (ZKotlin NativeBackend.kt)   inlined retain/release fast paths, Perceus drop/reuse, stack allocation
        |  calls only kxgc.h
runtime (ZKotlin compiler/runtime/runtime.c) strings, ArrayList, HashMap, arrays, exceptions, exit hook
        |  calls only kxgc.h
memory manager (<name>/gc.c or src/<name>.zig)   allocation regions, slow paths, cycle collection, statistics
```

This repository holds the memory manager. The runtime and the code generator live in
[pyrlyn/zkotlin](https://github.com/pyrlyn/zkotlin). With `--gc-runtime=c`, `zkotlinc` compiles the
runtime, the selected `<name>/gc.c` and the program in one `clang -O3 -flto` invocation, so slow
paths can be inlined across the boundary. With `--gc-runtime=zig` (ZKotlin's default) it links
`libgc-<name>.a` from `zig build gc-libs`.

## 2. Object layout

Every heap object of a Kotlin class starts with two words:

| word | contents |
|---|---|
| 0 | header (below) |
| 1 | pointer to the class vtable (`KxVTab` prefix, then interface method slots) |
| 2.. | fields |

Header word:

| bits | meaning | owner |
|---|---|---|
| 0-31 | reference count (`KX_CNT_MASK`) | generated code (and the collector during trial deletion) |
| 32-33 | color (`KX_COLOR_SHIFT`): BLACK 0, GRAY 1, WHITE 2, PURPLE 3 | collector; generated code sets PURPLE / BLACK |
| 34 | buffered (`KX_BUF_BIT`): the object is in the root buffer | implementation only |
| 35-63 | owned by the collector; generated code keeps them (perceus: 35 old, 36 lost; epoch and the Zig incremental use their own) | implementation only |

Color and buffered bits are meaningful only for *traced* objects (possibly cyclic classes).

`KxVTab` (all implementations rely on it):

| slot | meaning |
|---|---|
| `rel` | drop one reference: decrement, and at zero release the fields and free |
| `trav(obj, visit)` | call `visit` on every reference field (children may be NULL) |
| `relo` | release the fields the collector does not trace (acyclic objects, lists, strings, ...) |
| `freemem` | return the memory; fields must already be released |
| `cyclic` | non-NULL iff the class is possibly cyclic |

## 3. Reference counting and Perceus

The compiler does precise RC with the Perceus optimizations:

- **Drop at last use**: a reference is released right after its last use, not at scope end.
- **Reuse (FBIP)**: if an object dies just before an allocation of the same size, its memory is reused
  in place (`@relf.C` releases only its fields).
- **No RC** for stack-allocated (non-escaping) objects and for immutable locals that are borrowed.

The retain/release fast paths are inlined: null check, increment or decrement, and the zero test.
Only two cases leave generated code:

1. count reaches zero: release the fields, then `rt_free` (acyclic) or `rt_free_trace` (traced). For a
   traced object that is buffered, generated code (an inlined copy of `rt_cc_dead`) only colors it BLACK
   and leaves it to the implementation, which frees it when it takes it out of the buffer.
2. a traced object is decremented to a non-zero count: it may be the only external reference into a
   now-unreachable cycle, so generated code colors it PURPLE and, unless already buffered, calls
   `rt_cc_possible_root`.

An implementation that never sets the buffered bit gets plain RC (`rc`).

Releasing a field can free its object, so `@relz.C` frames nest once per node of a chain. `@relz.C` compares
the stack pointer with `rt_rel_limit` (4 MiB below the start of the program, or half the stack limit if that
is less; classes with no class, interface or list field cannot nest and skip the check). Past it, it calls
`rt_rel_defer` with the object, still at count zero with its fields unreleased. The first such call empties
the runtime's pending stack before it returns, with the limit moved below its own frame by an eighth of that
room, so the C stack stays bounded and no pending object outlives that call. Because a parent can now be freed before a
deferred child, and a buffered child at count zero looks dead to `mark_roots` once it is black, `default` and
`incremental` start no collection while `rt_rel_draining` is set; the roots buffered meanwhile trigger one
at the next possible root.

## 4. Regions

The compiler classifies each class (`NativeBackend.cyclic`): a class that lies on a cycle of
class-typed fields containing at least one `var` field is *possibly cyclic*; subclasses inherit that.
Everything else is acyclic and can never be part of a reference cycle.

- **RC region** (`rt_alloc` / `rt_free`): acyclic objects. Freed the instant the count is zero, never
  buffered, never traced. Backed by the object allocator (mimalloc by default, malloc, or the pool with
  `RT_POOL`).
- **Tracing region** (`rt_alloc_trace` / `rt_free_trace`): possibly cyclic objects. The cycle collector
  only ever visits this region. Backed by size-class slabs (8-byte classes up to 256 bytes, 64 KiB slabs).

With `--alloc malloc` (ASan and macOS `leaks` builds) both regions use malloc so the tools see every
object. With `--leak-check` (`RT_LEAKCHECK`) each object carries a 16-byte region tag, frees into the
wrong region abort, and any collector visit outside the tracing region fails the run (exit 4).
Implementation: [`common/regions.inc`](../common/regions.inc).

Runtime containers that store references (ArrayList storage, HashMap values, arrays) are allocated with
`rt_gc_mem_*`, so a tracing collector can scan them.

## 5. Cycle collector (default)

Bacon & Rajan 2001, synchronous trial deletion
([`common/trial_deletion.inc`](../common/trial_deletion.inc)):

1. **Buffering.** `rt_cc_possible_root` sets the buffered bit and appends the object to the root buffer.
2. **Trigger.** When the buffer holds `cc_threshold` roots (10 000, adaptive up to 2^18) or at exit.
3. **MarkRoots.** Roots that are no longer PURPLE or have count 0 leave the buffer (and are freed if they
   died while buffered). For each remaining root, `mark_gray` walks the traced subgraph, colors it GRAY
   and decrements every internal reference.
4. **ScanRoots.** `scan`: a GRAY object with count > 0 is referenced from outside, so it and everything it
   reaches are restored (`scan_black`, re-incrementing counts). GRAY objects at 0 become WHITE.
5. **CollectRoots.** `collect_white` moves WHITE objects to the garbage list and their acyclic children to
   a list of their own. Nothing is released yet: a release can free or buffer a root of this collection
   while the loop over the roots still reads it.
6. **Free.** First the references to acyclic children go through the normal RC path, then `relo` on every
   garbage object, then `freemem` on all of them (garbage may still point to other garbage until
   everything is released).

Ownership rules:
- A buffered object is owned by the root buffer: nobody else may free it. Whoever removes it from the
  buffer clears the bit and takes over freeing it.
- A collection is never re-entered (`cc_running`); roots buffered while freeing garbage go to a fresh
  buffer and may trigger another collection right after. `rt_gc_collect` and program exit repeat until the
  buffer stays empty.
- All passes use explicit stacks; deep structures cannot overflow the C stack.
- MarkGray and Scan claim objects when queued, so shared children and repeated edges do not add
  duplicate work entries. MarkGray still subtracts every edge and ScanBlack restores every edge.
  During Scan, WHITE includes queued candidates: a positive count restores the candidate to BLACK;
  candidates already restored by another ScanBlack are skipped when popped. CollectWhite runs only
  after Scan finishes. Pending traversal entries are bounded by visited objects, rather than edges.

Adaptive threshold: if a collection reclaimed less than 1/4 of what it traced (the roots were live, e.g.
relinked LRU nodes), the threshold doubles, up to 2^18; one that reclaimed at least half of what it traced
halves it, down to 10 000, and one in between leaves it. (A reset to 10 000 after any productive collection
re-traced a live structure behind the roots at 10k, 20k, 40k, ... roots: kt `live_heap_churn` ran 2x slower.)
In `perceus` and `incremental` (C and Zig) the threshold starts at 2 500 (`CC_MIN_THRESHOLD`) and only a *pure*
collection, one where at most 1/8 (`CC_PURE_RATIO`) of what it traced was live, may halve it below
10 000; any other outcome puts it back to 10 000 at least. A root of short-lived cyclic garbage holds its
garbage until the collection, and CollectWhite lists every garbage object, so on pure garbage the
threshold bounds that memory (kt `cyclic_garbage`, 4 objects per root: C perceus 4.4 → 2.8 MiB, incremental
3.7 → 2.6 MiB, Zig perceus 4.9 → 2.9 MiB, incremental 4.0 → 2.6 MiB; `live_heap_churn` C incremental
33.5 → 24.8 MiB). Collections that trace live data keep the
10 000 floor: a 2 500 floor for them cost `live_heap_churn` 20% time. More minor collections promote more
young objects that are live at that moment (C perceus `live_heap_churn` +6% peak RSS).
In `perceus` and C `incremental` the threshold paces minor collections only (below).

Generations (`perceus`, C and Zig, and C `incremental`, section 6; `CC_GENERATIONS` in `trial_deletion.inc`). An
object `scan_black` restored is *old* (header bit 35). A **minor** collection takes the roots buffered since
the last one and stops at objects that were old when it started: MarkGray decrements the edge to an old
object but does not go into it, ScanBlack restores that edge without going into it. An old object thus
counts as referenced from outside, which can only keep more objects alive, never free a live one. What a
minor collection cannot see is garbage that goes through an old object, so its old roots, and its live
roots when it reached an old object, stay buffered in a deferred set for the next **major** collection,
which takes them with the new roots and runs the classic passes everywhere. Edges from minor garbage to old
objects stay decremented, as in a major collection; those objects (header bit 36 while listed) are then
released through the RC path if their count is zero, else buffered as possible roots. A major collection
is due when
- as many roots are deferred as 1/4 (`CC_MAJOR_TRACED_RATIO`) of what the last major collection traced
  (10 000 at least), times a multiplier that an unproductive major collection (it reclaimed less than 1/4
  of what it traced) doubles up to 4 (`CC_MAJOR_MULT_MAX`) and a productive one resets to 1 (halves, in C `incremental`: a
  major step productive on the young garbage it also takes otherwise brought the next ones back at once), plus 10 000
  roots of headroom in C and in Zig `perceus` (`CC_MAJOR_HEADROOM`): at the maximum multiplier the limit is what the last major
  collection traced, and churn that touches every old object defers about that many roots, so without it a
  few young roots more decided whether another major collection re-traced the list (kt `live_heap_churn`:
  majors that reclaimed < 1%); or
- the tracing region has grown by half (`CC_MAJOR_GROWTH_RATIO`) since the last one, 1 MiB at least
  (`CC_MAJOR_GROWTH_MIN`): a decrement of a buffered object does not reach the collector, so garbage behind
  a deferred root only shows in the heap's growth. The pool checks this before it takes a slab
  (`RG_TRACE_GROW_HOOK` in `regions.inc`, `regions.grow_hook` in Zig). With `--leak-check` or
  `--alloc malloc` the C tracing region has no pool, and only the first rule applies.

`rt_gc_collect` and program exit run major collections only, so the leak check stays exact. kt
`big_live_churn` (2M live list nodes relinked): 36 collections each re-traced the list, 2.0 s → 0.4 s;
`live_heap_churn` 0.26 → 0.10 s. Both C and Zig `perceus` keep the deferred roots in a bitmap set
(`common/page_set.inc`, `src/common/page_set.zig`, Zig `incremental`'s sets: one bit per 8 bytes of the
16 KiB pages that hold a member, found through a hash table), which the major collection walks in place; a
deferred root is buffered and not in the root buffer, so it is never in both. (As a root stack, 8 bytes per
deferred root, it cost +4-8% peak RSS on those benches.) The C bitmaps come from `calloc`, not the tracing
pool, whose slab take can start a collection. The other per-object lists are bounded the same way: the
garbage list of a collection is a stack up to a 512 KiB block (`CC_GARBAGE_STACK_MAX`, Zig
`GARBAGE_STACK_MAX`) and a bitmap set past it (the exit collection of kt `big_live_churn`'s 2M-node list
grew a 16 MiB list), and in Zig the gray record stops at the capacity of a 512 KiB block (`GRAY_RECORD_MAX`;
at 512 KiB / 8 it grew to a 1 MiB block for four entries).
The set paths are out of line, so collections that never fill the stacks run the same code as before
(inlined, `PageSet.add` slowed kt `cyclic_garbage` by 7-12%), and the passes the set walks call are forced
inline (`CC_PASS` in C: as second callers LLVM outlined them, +30% pause time on kt `cyclic_garbage`).
Zig `perceus` peak RSS: kt `big_live_churn` 145 → 131 MiB, `live_heap_churn` 23.7 → 23.0 MiB, zig `cycles`
55 → 44 MiB; C `perceus`: kt `big_live_churn` 156 → 119 MiB, `live_heap_churn` 24.5 → 22.4 MiB, C `ops`
5.8 → 5.4 MiB.

An ArrayList/HashMap field of a traced object is traversed only from its owner and only while its count is
1 (sole ownership). Every traced object that stores the collection in a field is recorded as a holder
(`rt_list_hold` / `rt_map_hold`); the first is the owner, and when it overwrites the field or dies the next
holder takes over (`rt_list_disown` / `rt_map_disown`). A release that brings a shared collection back to
count 1 makes the owner a possible root (`rt_gc_root_hint`), because the release of a local alias, or of
the last other holder, may be the last chance to see the cycle: with "move at last use" the owner itself
may never get a decrement. Collect-white takes over the elements of a collection it visited
(`rt_trav_mode` = `RT_TRAV_RELEASE` sets `ctrav`), so the owner's `relo` only frees its memory.

## 6. Incremental collector

This section describes `incremental/gc.c`. The Zig port (`src/incremental.zig`) is another algorithm:
it never modifies the counts, runs between any two objects of its work and validates candidates in
batches, so a step does not grow with the live graph. See `docs/zig-port.md`, "incremental: interleaved
trial deletion".

`incremental` processes the root buffer in slices of 64 roots; trial deletion is correct for any subset
of candidate roots. After each slice it checks the time budget (`KX_GC_BUDGET_US`, default 500 us). Left
over roots stay buffered and the next step starts after 2000 new roots, except live ones an earlier slice
already scanned black: those leave the buffer, because BLACK in the buffer must keep meaning dead. A garbage
object that is a root of a later slice is released but left BLACK with count 0 (like `rt_cc_dead`); its own slice frees it. If the
very first slice already exceeds the budget, the step finishes in one pass, since every further slice
would re-trace the same large graph. `rt_gc_collect` and program exit run without a budget.

A step is minor or major with the generation rules of section 5 (same constants, `CC_GENERATIONS 1`): each
slice of a minor step stops at old objects and defers its old roots, and its live roots if it reached an old
object; a major step takes the deferred roots with the new ones, in budgeted slices like any step, and only
a major step that finished updates the major pacing. The deferred roots are a bitmap set, as in `perceus`
(section 5), and so is the garbage list past 512 KiB: a minor slice defers its roots into the set, an
unbounded major slice walks the set in place, and a bounded major step slices the set first (up to 64
roots taken out of it per slice, with a cursor kept over the step; the roots it does not reach stay
deferred). `rt_gc_collect` and program exit run major steps only. kt `big_live_churn` 2.1 s → 0.42 s
(pause p50 41 ms → 0.1 ms), `live_heap_churn` 0.22 → 0.13 s; with the set, peak RSS of kt
`big_live_churn` 159 → 121 MiB, `live_heap_churn` 24.8 → 23.2 MiB, C `ops` 6.1 → 5.2 MiB.

## 7. Epoch collector (deferred RC, background cycle collection)

`epoch` (caps `cycles precise asan deferred`) moves all reference counting of possibly cyclic objects and
all cycle collection to a background thread (Bacon & Rajan, "Concurrent Cycle Collection in Reference
Counted Systems", 2001). The driver reads the `deferred` cap and sets `NativeBackend.deferredRc`, which
changes the generated code for traced (cyclic) classes only:

- retain/release of a traced object append `pointer | op` to the current epoch log
  (`rt_gc_log_inc` / `rt_gc_log_dec`); acyclic objects keep the inline Perceus fast paths;
- a reference store into a traced object is a release store followed by `rt_gc_write_barrier(obj)`
  (logs "modified"); the collector reads fields with acquire loads (`trav.C`);
- values of unknown dynamic class go through `rt_retain_dyn`, which checks `vtable->cyclic`;
- FBIP reuse is disabled for traced classes (their count is not known to the mutator).

`rt_gc_write_barrier` is an empty function in every other implementation and is never emitted for them.

ArrayList and HashMap fields of traced objects (lists and maps whose elements may close a cycle) stay
reference counted on the mutator, but the collector traverses them, so cycles through them are reclaimed:

- every traced object that stores a collection in a field becomes a holder (`rt_list_own` /
  `rt_map_own`), the first one its owner; an overwrite or the owner's death passes ownership to the next
  holder (`rt_list_disown` / `rt_map_disown`). The collector visits the elements only from the owner and
  only while the count is 1, as the other collectors do (section 5);
- a release that leaves the count at 1 logs a root hint for the owner (`rt_gc_root_hint`, op `OP_ROOT`),
  applied like a decrement that leaves the count unchanged. The memory of a dead owner that a logged hint
  or write barrier may still name waits (`m_held`) until the collector has applied that log; members of a
  freed cycle get count 0, so such a hint sees them dead;
- every mutation of an owned collection, and every retain or release of it, calls
  `rt_gc_write_barrier(owner)`, so a Sigma/Delta test that read stale contents fails;
- the mutator publishes an element before the new length (release); the collector reads length, then
  storage (acquire). Grown storage is copied, not reallocated, and the old block, like the memory of a
  freed owned collection, goes through `rt_gc_free_later`: it is freed once the collector has taken the
  log that was current, so a traversal still reading it never sees freed memory;
- when the collector frees a passing cycle it takes over the element references of the owned collections
  it visited (`rt_trav_mode` = `RT_TRAV_RELEASE` sets `ctrav`), and the owner's `relo` then only frees
  their memory.

Epoch boundary (log full: adaptive size, at most 32768 entries in C and 8192 in Zig; a log that made 1024
traced allocations ends at its next entry, so allocation-heavy logs do not hold back more dead cells than
the queue needs): the mutator hands the log over (one mutex round-trip) and frees
dead objects returned by the collector under `KX_GC_FREE_BUDGET_US` (default half the target pause, 1.5 ms); allocation also frees
two returned objects per call. If the collector is more than `KX_GC_MAX_QUEUED` logs behind (adaptive 2-16
by default, starting at 4; 256 KiB each), the boundary waits (back-pressure); that wait is counted as a pause.
The Zig port (`src/epoch.zig`) targets a 1 ms pause, frees for a quarter of it and waits for at most 2/5 of it,
and its collector applies queued logs in the middle of a detection or a cascade (8192-entry logs, 64 KiB):
see `docs/zig-port.md`, "epoch: pauses, returned objects, slabs".

The collector, per log: applies all increments, then all decrements (single mutator, so no count drops to
zero early), marking each touched object dirty; count zero frees the object (its traced children are
decremented, the memory goes back to the mutator), non-zero buffers it as a possible root. When the buffer
is large it runs trial deletion; each white component becomes a candidate set. When the detection ends,
each set gets the Sigma test (sum of member counts equals the member-to-member edges). All sets of one
detection form one batch (one allocation), validated once a log handed over after the detection has been
applied: the Delta test (no member dirty). Passing sets are freed, failing members are re-buffered.
The Zig port counts Sigma while CollectWhite builds each set and credits references from a newer set of
the same detection into an older one (validated newest first); see [`zig-port.md`](zig-port.md).

The order matters. A candidate can be a live object: the trace counts an edge the mutator stored after the
last applied log, and the object looks white. Sigma reads current fields but counts as of the
last applied log, so while the mutator runs it can pass on a store whose increment is still queued, and the
queued log then hits freed memory. Run before the hand-off count is read, every store Sigma saw is covered by
the later Delta test, which proves the counts it read were current. Sigma after Delta proves nothing.

The mutator also runs between MarkGray and Scan, so an object that lost the edge MarkGray reached it through
stays gray or white with its CRC. Every object MarkGray visited is therefore listed, and anything not in a
candidate set is reset once CollectWhite is done: MarkGray does not trace through a gray object, and a cycle
counted short of an edge looks live for good. For the same reason the root buffer ignores colors: a root
waiting there can be recolored by another root's trace, and is detected from anyway.

Trial deletion counts in the CRC field (header bits 40-63) the references coming from traversed objects
and compares it with the real count, so real counts are never disturbed. MarkGray and Scan run in parallel
on the collector thread plus `KX_GC_THREADS - 1` helpers (default `min(cores, 4)`), with atomic header
updates (CAS on the color, atomic add on the CRC) and shared work stealing; CollectWhite, validation and
log application stay on the collector thread, separated from the parallel phases by a barrier.
Scan does not walk down from the roots (Bacon & Rajan): every object MarkGray grayed is a root or on a
worker's marked list, so each worker scans its own marked list in marking order after the roots, and a
white object's children are not traversed. An object found externally referenced still blackens what it
reaches, white or not yet scanned, so the outcome is the same; on garbage this saves one walk of every edge
(kt `live_heap_churn` 0.21 -> 0.17 s, `big_live_churn` 0.30 -> 0.27 s, `cyclic_garbage` 0.13 -> 0.11 s). The
incremental major keeps the depth-first Scan (it lists visited objects in `im_seen`, not per worker).
Parallel phases are used for major detections of at least 2048 roots; small and minor detections run on
the collector thread alone (measured: more threads only add synchronization there).

Generations: an object that Scan finds externally referenced (black) is promoted to the old generation
(header bit 39, `stable`). An increment or write barrier only marks it dirty, since neither can make it
garbage. A decrement that leaves it alive also keeps it in the old generation (`KX_GC_DEFER_LIVE`, default
on): it is marked dirty and goes straight to the deferred list below instead of becoming a minor root. A
detection already proved it externally referenced, and on live-data churn (lru: every pointer swap
decrements live neighbours) re-tracing it in minors found nothing and cost most of the collector time.
Deferred live roots wait in a batch: once it holds at least 4096 objects and 1/8 of the old generation
(or 65536 objects), they are demoted and handed to the next minor detection, so garbage cycles reached
through old objects do not wait for a major (`cycles` peak RSS 25 -> 16.6 MiB). A flush whose minor found
almost only live data doubles the ratio (up to 1/4096; lru), one that found garbage resets it
(`KX_GC_DEFER_FLUSH`, default 8). Deferred objects that die meanwhile are zombies; once at least 4096 exist
and they make up half of the waiting lists, the collector sweeps the lists and returns their memory. With `KX_GC_DEFER_LIVE=0` a decrement demotes the object, as before. A minor detection treats
stable objects as opaque live objects, so it never re-traces the live graph: its cost is proportional to
the objects touched since the last scan. Garbage cycles that run through stable objects are still found:
a root whose minor detection stopped at a stable object and did not turn white stays buffered in a
deferred list, and a major detection (stable objects traced like any other) processes the deferred roots
once four times as many roots have been deferred as there are stable objects, so its cost is amortized
O(1) per root. An object whose count drops to zero while it is listed (root buffer or deferred list)
releases its children at once and stays as a zombie until its list entry is removed, so dead chains do
not keep each other alive until the next major detection.

Program exit does not drain the queue: the process exits and the OS reclaims the memory. Builds that
inspect the heap at exit drain it stop-the-world first: `--leak-check`, `--alloc malloc` (ASan and
macOS `leaks` builds), or any build with `KX_GC_EXIT_DRAIN=1`.

Traced objects use 64 KiB-aligned size-class slabs registered in a page bitmap (one bit per 64 KiB page,
256 MiB of lazily touched virtual memory), so the collector recognizes traced pointers without
dereferencing them (acyclic objects may be freed concurrently). A class allocates first from up to
4 KiB of cells the mutator freed since the last boundary (newest first, still in the cache; each
boundary hands them back to their slabs), then from its current slab, then from its partial slabs
oldest first (a slab joins the tail when its first cell is freed, so refill gets one that has had time
to collect frees). Random free-and-replace (`gc-churn-epoch`) went from 10.2 to 2.7 ns per operation.
The unit test `gc_unit.c`
(immediate-RC protocol) is skipped for `deferred` implementations.

## 8. Statistics and environment

| variable | effect |
|---|---|
| `ZKOTLIN_GC` | compile time: default for `--gc` (unset: ZKotlin's native default is `epoch`) |
| `ZKOTLIN_GC_DIR` | compile time: directory with C implementations (`zkotlinc`; if unset, it looks in its own tree, `native/gc/c` relative to the runtime) |
| `KX_GC_STATS=1` | run time: print `gc-stats: gc=... collections=... reclaimed=... pause_total=... pause_max=...` (ms) at exit |
| `KX_GC_BUDGET_US` | run time, `incremental` only: per-step budget in microseconds (default 500) |
| `KX_GC_FREE_BUDGET_US` | run time, `epoch` only: time per epoch boundary for freeing returned objects (default half of `KX_GC_TARGET_PAUSE_US`: 1500; Zig port: a quarter of its 1000, 250) |
| `KX_GC_BOUNDARY_KEEP` | run time, `epoch` only: returned dead objects an epoch boundary leaves to allocation-paced freeing (default 16384; 0 frees everything at the boundary) |
| `KX_GC_THREADS` | run time, `epoch` only: collector threads for parallel trial deletion (default min(cores, 4)) |
| `KX_GC_MAX_QUEUED` | run time, `epoch` only: logs the collector may fall behind before the program waits (default: adaptive, 2-16) |
| `KX_GC_EXIT_DRAIN=1` | run time, `epoch` only: drain the queue at exit even without `--leak-check` / `--alloc malloc` |
| `KX_GC_EARLY_SCAN` | run time, C `epoch` only: early validation frees a candidate batch before the queue is applied when no queued log names a member or a member's traced child; it scans at most this many queued entries (default 32 x 32768; 0 disables it) |
| `KX_GC_EARLY_SCAN_PER_MEMBER` | run time, C `epoch` only: early validation also scans at most this many queued entries per batch member (default 2; 0: no such bound), so the scan costs no more than the member set it is checked against: a whole queue scanned for each small batch was most of the collector's time (kt live_heap_churn 0.31 -> 0.20 s) |
| `KX_GC_DEBUG=1` | run time, `epoch` only: print epoch/detection/validation counters at each full collection |

`ZKOTLIN_GC` and `ZKOTLIN_GC_DIR` are the names `zkotlinc` reads. The deprecated `NEWKOTLIN_GC` and
`NEWKOTLIN_GC_DIR` names (and `NEWKOTLIN_BDWGC_DIR` for the Boehm benchmark helper) are still used
when the corresponding `ZKOTLIN_` name is unset or empty. C `epoch` also reads further `KX_GC_*`
knobs; see `epoch/gc.c`.

## 9. Adding an implementation

1. Create `<name>/gc.c` (C) or `src/<name>.zig` (Zig) implementing every function of `kxgc.h`. RC
   implementations include `common/regions.inc`; cycle collectors add `common/object.inc` and
   `common/trial_deletion.inc`.
2. Add `<name>/caps` listing what tests may expect: `cycles` (reclaims cycles), `precise`
   (zero live objects under `--leak-check`), `asan` (works under ASan), `deferred` (generated code logs RC
   operations on traced objects through `rt_gc_log_inc`/`rt_gc_log_dec`/`rt_gc_write_barrier`).
3. If a C implementation needs extra clang flags, add an executable `<name>/config.sh` that prints them.
4. Run `zig build test` for the Zig collectors. C-interface and Kotlin-program tests under `tests/`
   need a ZKotlin checkout (`zkotlinc` and `runtime.c`); see [`../README.md`](../README.md#tests) and
   the benchmarks below.

## 10. Testing and benchmarking

- `zig build test` at the repository root: native Zig collectors (`tests/native`), including the
  `-Dleakcheck`, `-Dpool` and `-Dplain-malloc` allocation modes used in CI.
- C-interface and Kotlin-program tests live under `tests/` (`tests/archive`, `tests/kt`,
  `tests/epoch`, `tests/incremental`, and the C-via-Zig harness in [`tests/zig`](../tests/zig/README.md)).
  They need a ZKotlin checkout (`zkotlinc` and `runtime.c`). `GCS="perceus incremental"` limits the
  C/Kotlin set. Tests marked `// gc-needs: cycles` are skipped without the `cycles` cap. Some of those
  scripts still contain pre-extraction path strings (`compiler/gc`, `compiler/runtime`, `compiler/build`).
- In this repository, native benches are `zig build bench` and [`../bench/perf/`](../bench/perf/README.md).
  Kotlin / end-to-end scripts (`bench/compare.sh`, `bench/micro.sh`, `bench/zig`) also need a ZKotlin
  checkout; see [`../bench/README.md`](../bench/README.md).
- Results are appended, one file per benchmark, under `bench/results/`.
