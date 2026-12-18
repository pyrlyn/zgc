//! Perceus RC + synchronous trial deletion. Port of `perceus/gc.c`.
const std = @import("std");
const abi = @import("zgc");
const host = @import("host");
const regions = @import("common/regions.zig");
const obj = @import("common/object.zig");
const td_mod = @import("common/trial_deletion.zig");
const page_set = @import("common/page_set.zig");
const options = @import("host_options");

pub const name = "perceus";
pub const caps = .{ .cycles = true, .precise = true, .asan = true, .deferred = false };

/// Only explicitly configured non-generational Zig Perceus reserves upper
/// header metadata for its embedding runtime. Default collectors own it.
pub const generations_enabled = options.perceus_generations;
pub const consumer_metadata_mask: u64 = if (generations_enabled) 0 else ~(abi.CNT_MASK | abi.COLOR_MASK | abi.BUF_BIT);

const TD = td_mod.TrialDeletionWithGenerations(true, generations_enabled);
var td = TD{};
var cc_roots = obj.PtrStack{};
var cc_running: bool = false;
var gc_stats = abi.Stats{};

/// Generations (perceus/gc.c): a collection is minor unless a major one is due. A minor collection takes
/// the roots buffered since the last one and stops at old objects; its old roots, and its live roots if it
/// reached an old object, stay buffered in `cc_deferred` for the next major collection, which takes them
/// with the new roots and goes everywhere. `cc_deferred` is a bitmap set (common/page_set.zig: about one bit
/// per 8 bytes of the objects' pages, where a root stack took 8 bytes per root: kt big_live_churn defers
/// its 2M-node live list) that the major collection walks in place: a deferred root is buffered and not in
/// `cc_roots`, so it is in neither twice, and its memory stays until the major collection takes it. A major collection is due when as many roots are deferred as
/// 1 / CC_MAJOR_TRACED_RATIO of what the last major one traced (CC_THRESHOLD at least), times
/// `cc_major_mult` (doubled up to CC_MAJOR_MULT_MAX by a major collection that reclaimed less than
/// 1 / CC_PRODUCTIVE_RATIO of what it traced, reset to 1 by a productive one), or when the pool
/// has grown by 1 / CC_MAJOR_GROWTH_RATIO since (CC_MAJOR_GROWTH_MIN pages at least): a decrement of a
/// buffered object does not reach the collector, so garbage behind a deferred root shows only in the
/// heap's growth. The pool checks before it takes a page (`regions.grow_hook`). rt_gc_collect runs major
/// collections only.
const CC_MAJOR_TRACED_RATIO: usize = 4;
const CC_MAJOR_GROWTH_RATIO: usize = 2;
/// Pool pages (16 KiB): 1 MiB.
const CC_MAJOR_GROWTH_MIN: usize = 64;
const CC_MAJOR_MULT_MAX: usize = 4;
/// Roots past the deferral limit before it is due. At CC_MAJOR_MULT_MAX = CC_MAJOR_TRACED_RATIO the limit is
/// what the last major collection traced, and live-data churn that touches every old object defers about that
/// many roots (kt live_heap_churn: the 200k list): without headroom a few young roots more decided whether
/// another major collection re-traced the list to reclaim < 1% (perceus/gc.c).
const CC_MAJOR_HEADROOM: usize = td_mod.CC_THRESHOLD;
var cc_major_mult: usize = 1;
var cc_deferred = page_set.PageSet{};
var cc_force_major: bool = false;
/// Objects the last major collection traced, and the pool's pages after it.
var cc_major_traced: usize = 0;
var cc_major_pages: usize = 0;

fn growDue() bool {
    const grown = regions.debugPoolPages() -| cc_major_pages;
    return grown >= @max(CC_MAJOR_GROWTH_MIN, cc_major_pages / CC_MAJOR_GROWTH_RATIO);
}
fn majorDue() bool {
    if (!generations_enabled or cc_deferred.count == 0) return false;
    return cc_deferred.count >= @max(td_mod.CC_THRESHOLD, cc_major_traced / CC_MAJOR_TRACED_RATIO) * cc_major_mult + CC_MAJOR_HEADROOM or growDue();
}
fn onGrow() void {
    if (!cc_running and host.rt_rel_draining == 0 and majorDue()) collectCycles();
}

pub export fn rt_alloc(size: i64) ?*anyopaque {
    return regions.rtAlloc(size);
}
pub export fn rt_free(p: ?*anyopaque, size: i64) void {
    regions.rtFree(p, size);
}
pub inline fn allocTrace(size: i64) ?*anyopaque {
    return regions.rtAllocTrace(size);
}
pub export fn rt_alloc_trace(size: i64) ?*anyopaque {
    return allocTrace(size);
}
pub inline fn freeTrace(p: ?*anyopaque, size: i64) void {
    regions.rtFreeTrace(p, size);
}
pub export fn rt_free_trace(p: ?*anyopaque, size: i64) void {
    freeTrace(p, size);
}
pub export fn rt_gc_mem_alloc(n: usize) ?*anyopaque {
    return regions.memAlloc(n);
}
pub export fn rt_gc_mem_calloc(n: usize) ?*anyopaque {
    return regions.memCalloc(n);
}
pub export fn rt_gc_mem_realloc(p: ?*anyopaque, n: usize) ?*anyopaque {
    return regions.memRealloc(p, n);
}
pub export fn rt_gc_mem_free(p: ?*anyopaque) void {
    regions.memFree(p);
}

pub export fn rt_cc_possible_root(p: ?*anyopaque) void {
    // Out of line like C's separate translation unit: once `PtrStack.push` became small this
    // got inlined into release paths, giving every release a stack frame (+30% on rc_pair).
    @call(.never_inline, possibleRoot, .{p});
}

fn possibleRoot(p: ?*anyopaque) void {
    const o = p orelse return;
    obj.setColor(o, obj.PURPLE);
    if (obj.isBuffered(o)) return;
    obj.setBuffered(o);
    cc_roots.push(o);
    if (cc_roots.len >= td.threshold and !cc_running and host.rt_rel_draining == 0) collectCycles();
}

pub export fn rt_cc_dead(p: ?*anyopaque) void {
    const o = p orelse return;
    obj.setColor(o, obj.BLACK);
    if (!obj.isBuffered(o)) {
        if (obj.vtab(o).freemem) |f| f(o);
    }
}

/// Compacts the live purple roots of `roots[0..n)` to the front. Freeing a root can buffer new roots,
/// which `possibleRoot` appends after `n` (and may move `roots.items`).
fn markRoots(roots: *obj.PtrStack, n: usize) usize {
    var kept: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const root = roots.at(i).?;
        if (obj.color(root) == obj.PURPLE and obj.refCount(root) > 0) {
            if (generations_enabled and td.minor and td_mod.isOld(root)) {
                deferRoot(root); // stays buffered
                continue;
            }
            if (generations_enabled) {
                @call(.always_inline, TD.markGray, .{ &td, root }); // see deferredPass
            } else td.markGray(root);
            roots.set(kept, root);
            kept += 1;
        } else {
            obj.clearBuffered(root);
            if (obj.color(root) == obj.BLACK and obj.refCount(root) == 0) {
                if (obj.vtab(root).freemem) |f| f(root);
            }
        }
    }
    return kept;
}

/// Out of line: deferring is rare next to the roots markRoots and releaseRoot go through, and `PageSet.add`
/// inlined into both loops made minor collections that defer nothing slower (kt cyclic_garbage).
noinline fn deferRoot(root: *anyopaque) void {
    cc_deferred.add(root);
}

/// MarkRoots over the deferred roots of a major collection: the live purple ones stay in the set and are
/// mark-grayed; every other one leaves it and the buffer (freed if it died while buffered).
fn markDeferred() void {
    var c = page_set.Cursor{};
    while (c.next(&cc_deferred)) |root| {
        if (obj.color(root) == obj.PURPLE and obj.refCount(root) > 0) {
            td.markGray(root);
            continue;
        }
        cc_deferred.remove(root);
        obj.clearBuffered(root);
        if (obj.color(root) == obj.BLACK and obj.refCount(root) == 0) {
            if (obj.vtab(root).freemem) |f| f(root);
        }
    }
}

/// ScanRoots (`scan`), and CollectRoots with (`collect`) or without (`release`, the gray record collects)
/// collectWhite, over the deferred roots of a major collection. These are second callers of markGray, scan and
/// collectWhite, which LLVM then left out of line in the root loops too: a call per root made every minor
/// collection slower (kt cyclic_garbage, all minor: +12%), so collectCycles and markRoots inline them always.
fn deferredPass(comptime pass: enum { scan, release, collect }) void {
    var c = page_set.Cursor{};
    while (c.next(&cc_deferred)) |r| switch (pass) {
        .scan => td.scan(r),
        .release => obj.clearBuffered(r),
        .collect => {
            obj.clearBuffered(r);
            td.collectWhite(r);
        },
    };
}

fn freeGarbage() usize {
    td.releaseAcyclicChildren();
    const spilled = td.garbage_set.count != 0;
    for (td.garbage.items[0..td.garbage.len]) |g| reloGarbage(g.?);
    if (spilled) garbageSetPass(.relo);
    for (td.garbage.items[0..td.garbage.len]) |g| freeGarbageObject(g.?);
    if (spilled) garbageSetPass(.free);
    const freed = td.garbage.len + td.garbage_set.count;
    td.garbage.len = 0;
    if (spilled) td.garbage_set.clear();
    return freed;
}

/// freeGarbage over the garbage past the stack (td_mod.GARBAGE_STACK_MAX), out of line like its filling.
noinline fn garbageSetPass(comptime pass: enum { relo, free }) void {
    var c = page_set.Cursor{};
    while (c.next(&td.garbage_set)) |g| switch (pass) {
        .relo => reloGarbage(g),
        .free => freeGarbageObject(g),
    };
}

inline fn reloGarbage(g: *anyopaque) void {
    if (td_mod.layout(g)) |lay| {
        if (lay[2] == 0) return; // @relo.C would release nothing
    }
    if (obj.vtab(g).relo) |relo| relo(g);
}

inline fn freeGarbageObject(g: *anyopaque) void {
    // @free.C is rt_free_trace(g, size): with the layout's size the pool free is inlined here.
    if (td_mod.layout(g)) |lay| freeTrace(g, lay[1]) else if (obj.vtab(g).freemem) |f| f(g);
}

/// A live root of a minor collection that reached an old object goes to `cc_deferred` (scanBlack made it
/// old) and keeps its buffered bit; any other root lets go of it. Returns whether the root stays buffered.
fn releaseRoot(root: *anyopaque) bool {
    if (generations_enabled and td.hit_old and obj.color(root) == obj.BLACK) {
        obj.setColor(root, obj.PURPLE);
        deferRoot(root);
        return true;
    }
    obj.clearBuffered(root);
    return false;
}

fn collectCycles() void {
    if (cc_running) return;
    const major = generations_enabled and (cc_force_major or majorDue());
    if (cc_roots.len == 0 and !(major and cc_deferred.count != 0)) return;
    cc_running = true;
    if (generations_enabled) regions.grow_hook = onGrow; // deferred roots come from a collection
    const start = host.rt_nanos();
    // This collection's roots are cc_roots[0..n). Roots buffered while it runs are appended after
    // them and kept for the next one, in the same buffer. C moves them to a fresh buffer, which then
    // regrew from its initial capacity to the threshold (a realloc and copy per doubling) every time.
    const roots = &cc_roots;
    const n = roots.len;
    td.traced = 0;
    td.minor = generations_enabled and !major;
    td.hit_old = false;
    td.activate();
    td.record = true;
    const kept = markRoots(roots, n);
    // A major collection also takes the deferred roots, walking the set in place (a minor one only adds
    // to it): markDeferred leaves the live purple ones in it, and nothing is added until it is cleared.
    if (major) markDeferred();
    var i: usize = 0;
    if (td_mod.GRAY_RECORD_MAX == null or td.record) {
        // Every gray object is in td.gray: scan and collect walk that list instead of re-tracing from the roots.
        td.scanGray();
        while (i < kept) : (i += 1) _ = releaseRoot(roots.at(i).?);
        if (major) deferredPass(.release);
        td.collectGray();
    } else {
        while (i < kept) : (i += 1) {
            const root = roots.at(i).?;
            if (generations_enabled) @call(.always_inline, TD.scan, .{ &td, root }) else td.scan(root);
        }
        if (major) deferredPass(.scan);
        i = 0;
        while (i < kept) : (i += 1) {
            const root = roots.at(i).?;
            if (!releaseRoot(root)) {
                if (generations_enabled) @call(.always_inline, TD.collectWhite, .{ &td, root }) else td.collectWhite(root);
            }
        }
        if (major) deferredPass(.collect);
    }
    if (major) cc_deferred.clear(); // before the garbage, some of it deferred roots, is freed
    td.bufferLost(rt_cc_possible_root); // before the garbage is freed: its releases may reach them
    const reclaimed = freeGarbage();
    td.releaseLost();
    const late = roots.len - n;
    @memmove(roots.items[0..late], roots.items[n..roots.len]);
    roots.len = late;
    if (major) {
        cc_major_traced = td.traced;
        cc_major_pages = regions.debugPoolPages();
        if (reclaimed * td_mod.CC_PRODUCTIVE_RATIO >= td.traced) {
            cc_major_mult = 1;
        } else if (cc_major_mult < CC_MAJOR_MULT_MAX) cc_major_mult *= 2;
    } else td.adaptThreshold(reclaimed); // the threshold paces minor collections
    td.minor = false;
    // A drain (no collection while it runs) or a threshold since lowered can leave the buffer far
    // larger than the next collection needs: free it, as C does after every collection.
    if (roots.cap > 2 * @max(td.threshold, late) + obj.PTR_STACK_INITIAL_CAPACITY) {
        var fresh = obj.PtrStack{};
        for (roots.items[0..late]) |r| fresh.push(r);
        roots.deinit();
        roots.* = fresh;
    }
    gc_stats.collections += 1;
    gc_stats.reclaimed += @intCast(reclaimed);
    obj.statsAddPause(&gc_stats, host.rt_nanos() - start);
    cc_running = false;
    if (cc_roots.len >= td.threshold or majorDue()) collectCycles();
}

pub export fn rt_gc_collect() void {
    if (cc_running) return;
    if (generations_enabled) {
        cc_force_major = true;
        while (cc_roots.len != 0 or cc_deferred.count != 0) collectCycles();
        cc_force_major = false;
    } else {
        while (cc_roots.len != 0) collectCycles();
    }
}
pub export fn rt_gc_name() [*:0]const u8 {
    return "perceus";
}
pub export fn rt_gc_stats(out: *abi.Stats) void {
    out.* = gc_stats;
}

pub inline fn logInc(p: ?*anyopaque) void {
    _ = p;
    host.rt_panic("rt_gc_log_inc without deferred RC");
}
pub inline fn logDec(p: ?*anyopaque) void {
    _ = p;
    host.rt_panic("rt_gc_log_dec without deferred RC");
}
pub inline fn writeBarrier(o: ?*anyopaque) void {
    _ = o;
}
pub export fn rt_gc_log_inc(p: ?*anyopaque) void {
    logInc(p);
}
pub export fn rt_gc_log_dec(p: ?*anyopaque) void {
    logDec(p);
}
pub export fn rt_gc_write_barrier(o: ?*anyopaque) void {
    writeBarrier(o);
}
pub export fn rt_gc_root_hint(p: ?*anyopaque) void {
    const o = p orelse return;
    if ((obj.header(o).* & abi.CNT_MASK) != 0) rt_cc_possible_root(o);
}
pub export fn rt_gc_free_later(p: ?*anyopaque) void {
    _ = p;
    host.rt_panic("rt_gc_free_later without deferred RC");
}

/// For the traversal test: pending work-stack capacity in bytes.
pub fn debugWorkBytes() usize {
    return td.work.cap * @sizeOf(?*anyopaque);
}

pub fn debugRefCount(p: *anyopaque) u64 {
    return obj.refCount(p);
}
pub fn debugColor(p: *anyopaque) u2 {
    return obj.color(p);
}
pub fn debugIsBuffered(p: *anyopaque) bool {
    return obj.isBuffered(p);
}
pub fn debugInitialCap() usize {
    return obj.PTR_STACK_INITIAL_CAPACITY;
}
/// For the root-buffer test: capacity of the pending possible-root buffer.
pub fn debugRootsCap() usize {
    return cc_roots.cap;
}
/// For the gray-record test: entries markGray records before it falls back to tracing from the roots;
/// null on wasm, where the record has no limit.
pub const debugGrayRecordMax: ?usize = td_mod.GRAY_RECORD_MAX;
/// For bench/native/cycles.zig: possible roots currently buffered.
pub fn debugRootsLen() usize {
    return cc_roots.len;
}
pub const debugPoolPages = regions.debugPoolPages;
