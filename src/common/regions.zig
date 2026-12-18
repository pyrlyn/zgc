//! RC and tracing regions. Port of `common/regions.inc` (non-leak-check path) with another pool.
//! C bump-allocates every size class from one shared 64 KiB slab and reuses a freed block only for its
//! own class, so memory freed by one class never serves another. Here each 16 KiB page holds a single
//! class, and a page whose blocks are all free goes back to a stock that every class takes pages from:
//! compaction without moving objects (zgc.h visitors receive child values, not field addresses, and
//! generated code holds raw pointers, so an object can never be relocated).
//! Allocation and free stay C's: a free-list pop or a bump, and a push onto the class's free list.
//! Pages are counted only when the stock runs dry, by walking the free lists (`Pages`).
//! Counting on every free (the epoch collector's slab scheme) touched the page header of each block
//! freed outside the current page, and each allocation then switched pages: freeing and replacing
//! objects in random order, as an LRU cache does, was 3-8 times slower natively and 1.8 times in wasm.
//! On wasm the RC region (`rt_alloc`) has a pool of its own instead of malloc; both pools take pages
//! from the same stock.
//!
//! Build options mirror the C preprocessor switches: -Dleakcheck enables tagged prefixes,
//! region counters and traversal validation; -Dpool pools the RC region natively too; -Dplain-malloc
//! selects malloc instead of the tracing pool. All default to false.
//! The `leakcheck.add()` hook (rt_leak_obj; no-op unless -Dleakcheck) counts every object alloc/free
//! in both regions, so a consumer `--leak-check` gets counts without the tagged-prefix mode.
const std = @import("std");
const builtin = @import("builtin");
const c_std = std.c;
extern "c" fn fdopen(fd: c_int, mode: [*:0]const u8) ?*c_std.FILE;
var err_stream: ?*c_std.FILE = null;
fn errStream() ?*c_std.FILE {
    if (err_stream == null) err_stream = fdopen(2, "w");
    return err_stream;
}
const abi = @import("zgc");
const host = @import("host");
const leak = @import("leakcheck");
const options = @import("host_options");
pub const RT_LEAKCHECK: bool = options.leakcheck;
pub const RT_POOL: bool = options.pool;
pub const RT_PLAIN_MALLOC: bool = options.plain_malloc;

const RT_CLASSES: usize = 32;
const RT_SIZE_CLASS_SHIFT: u6 = 3;
const is_wasm = builtin.cpu.arch.isWasm();

/// Pool page: blocks of one size class after a header. Aligned to its size, so a block finds its
/// page by masking its address.
pub const PAGE: usize = 16 << 10;
/// Pages come from the system in chunks. Natively, a 1 MiB mapping, which becomes resident only as its
/// pages are used. On wasm, `memory.grow` (through malloc, the allocator's 16-byte header made a 64 KiB
/// request a 128 KiB block), by an eighth of the pages carved so far, from one 64 KiB wasm page up to
/// 1 MiB: once JS has read `memory.buffer`, each grow costs 4-90 us under V8 and about 1 ms under Bun,
/// so a heap that keeps growing grows in fewer steps, while a small one stays small.
const CHUNK: usize = 1 << 20;
const WASM_PAGE: usize = 64 << 10;

const PageHdr = struct {
    /// The next page of the stock, or of the pages a walk found blocks of (`prev`: the one before,
    /// among those).
    next: ?*PageHdr,
    prev: ?*PageHdr,
    walk: u32,
    cls: u16,
    /// Walk scratch (`Pages.step`): the page's free blocks found in walk `walk`: their count, and
    /// the first and the last as offsets in the page (which keeps the header at 32 bytes).
    nfree: u16,
    head: u16,
    tail: u16,

    inline fn block(pg: *PageHdr, off: u16) *anyopaque {
        return @ptrCast(@as([*]u8, @ptrCast(pg)) + off);
    }
};
/// Blocks start after the header, at 8-byte granularity like C's slab blocks.
const HDR: usize = std.mem.alignForward(usize, @sizeOf(PageHdr), 16);
comptime {
    std.debug.assert(HDR == 32);
}

inline fn classOf(size: i64) usize {
    return (@as(usize, @intCast(size)) + 7) >> RT_SIZE_CLASS_SHIFT;
}

inline fn pageOf(p: *anyopaque) *PageHdr {
    return @ptrFromInt(@intFromPtr(p) & ~(PAGE - 1));
}

/// A free block's first word: the next free block of its class.
inline fn link(p: *anyopaque) *?*anyopaque {
    return @ptrCast(@alignCast(p));
}

fn capacity(cls: usize) u16 {
    return @intCast((PAGE - HDR) / (cls << RT_SIZE_CLASS_SHIFT));
}

// Deterministic unit-only injection. No production hook, environment switch
// or global allocator replacement: exercised only at the new fallible edges.
var test_fail_system_alloc = false;
inline fn systemAllocDenied() bool {
    return builtin.is_test and test_fail_system_alloc;
}
fn tryMalloc(size: usize) ?*anyopaque {
    if (systemAllocDenied()) return null;
    return c_std.malloc(size);
}

/// Returns the start of a new chunk, or null without invoking rt_panic.
fn tryNewChunk(size: usize) ?usize {
    if (systemAllocDenied()) return null;
    if (comptime is_wasm) {
        const page = @wasmMemoryGrow(0, size / WASM_PAGE);
        if (page < 0) return null;
        return @as(usize, @intCast(page)) * WASM_PAGE;
    }
    const p = std.heap.page_allocator.rawAlloc(size, .fromByteUnits(PAGE), @returnAddress()) orelse return null;
    return @intFromPtr(p);
}

fn chunkSize(carved: usize) usize {
    if (comptime !is_wasm) return CHUNK;
    const eighth = std.mem.alignForward(usize, carved * PAGE / 8, WASM_PAGE);
    return std.math.clamp(eighth, WASM_PAGE, CHUNK);
}

const no_page: [*]u8 = @ptrFromInt(PAGE);

const Class = struct {
    /// Free blocks, then the bump range of the current page: empty when there is none. Pointers, not
    /// addresses: a block made from an integer may alias anything to the compiler (see `Pages.class`).
    free: ?*anyopaque = null,
    ptr: [*]u8 = no_page,
    end: [*]u8 = no_page,
    /// The page being bumped through, which a walk leaves to its class.
    page: ?*PageHdr = null,
    /// `free` and `page` as the last walk left them: while both are unchanged, no page of the class
    /// can have become free since, and walks skip it.
    walked_free: ?*anyopaque = null,
    walked_page: ?*PageHdr = null,
};

/// Free blocks a walk sorts per page taken: a walk never stalls an allocation for long (4096 blocks
/// scattered over a large heap take about 0.25 ms), and still sorts more blocks than a page holds.
const WALK_STEP: usize = 4096;
/// How many blocks ahead a walk prefetches along the stride between the last two blocks it sorted.
/// A wrong guess (a scattered list) costs one useless prefetch per block; in order, the walk stops
/// waiting for memory on each block.
const WALK_PREFETCH_BLOCKS: usize = 32;
/// Bytes handed out between two walks at least.
const WALK_GAP: usize = 4 * PAGE;

/// Pages for every pool: those walks found free, then the rest of the newest chunk.
/// A walk goes over the classes one at a time. It takes a class's free list and sorts its blocks by
/// page, `WALK_STEP` at a time whenever a page is needed and the stock is empty. A page goes to the
/// stock as soon as its last block is sorted; the other pages go back to the class, grouped by page,
/// when its list is done. (Pages used to wait for the end of the list as well: a class with 100000
/// free blocks then took 25 new pages from the system before its own came back, at every walk, and
/// a program moving between object sizes grew until each class held its peak: 80 MiB for 28.)
const Pages = struct {
    empty: ?*PageHdr = null,
    chunk_ptr: usize = 0,
    chunk_end: usize = 0,
    /// Pages carved from chunks (memory is never returned to the system).
    carved: usize = 0,
    /// Bytes of the pages taken since the last walk began, and bytes of the free blocks that walk gave
    /// back to their classes, plus pages a class took back from the stock (the walk gained nothing
    /// for those). The next walk waits until as many bytes, and `WALK_GAP` more, were handed out, so
    /// walking costs at most one block per 8 bytes allocated; and walks skip classes whose lists did
    /// not change.
    handed: usize = 0,
    kept: usize = 0,
    /// The walk's number (never 0, which marks pages no walk has counted), the next class it goes
    /// to, and the class it is in (`classAt` index, `NO_CLASS` between classes): blocks still to sort
    /// and pages already found. Classes are kept as indexes, never pointers stored in memory: a pool
    /// whose address escapes may alias every object, and the compiler then reloads its free lists
    /// around each object store on the inlined fast paths.
    walk: u32 = 0,
    walking: bool = false,
    next_class: usize = 0,
    class: usize = NO_CLASS,
    unsorted: ?*anyopaque = null,
    found: ?*PageHdr = null,

    fn tryTake(self: *Pages, cls: usize) ?*PageHdr {
        if (self.empty == null) {
            if (!self.walking and self.handed >= self.kept + WALK_GAP) self.begin();
            if (self.walking) self.step();
        }
        if (self.empty) |pg| {
            self.handed += PAGE;
            self.empty = pg.next;
            if (pg.cls == cls) self.kept += PAGE;
            return pg;
        }
        if (self.chunk_ptr == self.chunk_end) {
            const size = chunkSize(self.carved);
            const c = tryNewChunk(size) orelse return null;
            self.chunk_ptr = c;
            self.chunk_end = c + size;
        }
        const pg = self.chunk_ptr;
        self.chunk_ptr = pg + PAGE;
        self.carved += 1;
        self.handed += PAGE;
        return @ptrFromInt(pg);
    }

    fn begin(self: *Pages) void {
        self.walk +%= 1;
        if (self.walk == 0) self.walk = 1;
        self.walking = true;
        self.next_class = 0;
        self.handed = 0;
        self.kept = 0;
    }

    /// Sorts up to `WALK_STEP` blocks, finishing and entering classes on the way.
    noinline fn step(self: *Pages) void {
        var budget = WALK_STEP;
        while (true) {
            if (self.class == NO_CLASS) {
                if (self.next_class == POOLS * RT_CLASSES) {
                    self.walking = false;
                    return;
                }
                const i = self.next_class;
                self.next_class += 1;
                const next = classAt(i);
                if (next.free == null or (next.free == next.walked_free and next.page == next.walked_page)) continue;
                self.class = i;
                self.unsorted = next.free;
                self.found = null;
                next.free = null;
                continue;
            }
            const c = classAt(self.class);
            const cap = capacity(self.class % RT_CLASSES + 1);
            var last: usize = 0;
            // The list is sorted a run at a time: the blocks that follow each other on one page.
            // Their links already chain them, so the run goes in front of the page's blocks with a
            // single store, into its last block (a page whose blocks are all found needs none).
            // Blocks freed in the order they were allocated come in runs of a page each, and the
            // walk then only reads them.
            while (self.unsorted) |first| {
                if (budget == 0) return;
                const pg = pageOf(first);
                if (pg.walk != self.walk) {
                    pg.* = .{ .next = self.found, .prev = null, .walk = self.walk, .cls = pg.cls, .nfree = 0, .head = 0, .tail = 0 };
                    if (self.found) |f| f.prev = pg;
                    self.found = pg;
                }
                const before = pg.head;
                pg.head = @intCast(@intFromPtr(first) - @intFromPtr(pg));
                var b = first;
                var nfree = pg.nfree;
                const next = while (true) {
                    budget -= 1;
                    nfree += 1;
                    // A dependent pointer chase, but blocks freed in the order they were allocated
                    // sit at a fixed stride: fetch the block that stride predicts ahead.
                    const a = @intFromPtr(b);
                    const ahead = a +% (a -% last) *% WALK_PREFETCH_BLOCKS;
                    last = a;
                    // Not on wasm: wasm has no prefetch, and bitcode translators may reject @llvm.prefetch.
                    if (comptime !is_wasm) {
                        if (ahead != 0) @prefetch(@as([*]const u8, @ptrFromInt(ahead)), .{ .rw = .read });
                    }
                    const n = link(b).*;
                    const more = if (n) |p| pageOf(p) == pg else false;
                    if (!more or budget == 0 or nfree == cap) break n;
                    b = n.?;
                };
                self.unsorted = next;
                pg.nfree = nfree;
                if (nfree == cap and pg != c.page) {
                    if (pg.prev) |q| q.next = pg.next else self.found = pg.next;
                    if (pg.next) |n| n.prev = pg.prev;
                    pg.walk = 0;
                    pg.next = self.empty;
                    self.empty = pg;
                    continue;
                }
                link(b).* = if (before == 0) null else pg.block(before);
                if (before == 0) pg.tail = @intCast(@intFromPtr(b) - @intFromPtr(pg));
            }
            self.finish(classAt(self.class), self.class % RT_CLASSES + 1);
            self.class = NO_CLASS;
        }
    }

    /// The pages left: one whose blocks were all on the list goes to the stock now (the class was
    /// bumping through it when its last block was sorted, and is not any more), the rest back to the
    /// class, in front of the blocks it freed meanwhile.
    fn finish(self: *Pages, c: *Class, cls: usize) void {
        const cap = capacity(cls);
        var next = self.found;
        while (next) |pg| {
            next = pg.next;
            pg.walk = 0;
            if (pg.nfree == cap and pg != c.page) {
                pg.next = self.empty;
                self.empty = pg;
            } else {
                link(pg.block(pg.tail)).* = c.free;
                c.free = pg.block(pg.head);
                self.kept += @as(usize, pg.nfree) * (cls << RT_SIZE_CLASS_SHIFT);
            }
        }
        c.walked_free = c.free;
        c.walked_page = c.page;
    }
};

var pages = Pages{};

/// Called when a class needs a page and the stock has none: the pool walks its free lists or takes
/// memory from the system next. A collector may free blocks first; what it allocates from the pools
/// meanwhile comes back here.
pub var grow_hook: ?*const fn () void = null;

const POOLS: usize = if (rc_pooled) 2 else 1;
const NO_CLASS = std.math.maxInt(usize);

/// Class `i % RT_CLASSES + 1` of pool `i / RT_CLASSES` (0 tracing, 1 RC).
fn classAt(i: usize) *Class {
    const cls = i % RT_CLASSES + 1;
    if (rc_pooled and i >= RT_CLASSES) return &rc_pool.classes[cls];
    return &trace_pool.classes[cls];
}

const Pool = struct {
    classes: [RT_CLASSES + 1]Class = @splat(.{}),
    /// The pool's `classAt` index base: 0 tracing, 1 RC.
    id: usize,

    inline fn alloc(self: *Pool, size: i64) *anyopaque {
        const cls = classOf(size);
        if (cls > RT_CLASSES) return host.malloc(@intCast(size));
        const c = &self.classes[cls];
        const bytes = cls << RT_SIZE_CLASS_SHIFT;
        std.debug.assert(bytes != 0); // objects have a header: size 0 is not an object
        if (take(c, bytes)) |p| return p;
        // The retry loop around refill stays out of line: inside this inlined path it made every
        // allocation save callee-saved registers for the call (short_lived 18% slower under perceus).
        return allocSlow(self.id, cls);
    }

    inline fn take(c: *Class, bytes: usize) ?*anyopaque {
        if (c.free) |p| {
            c.free = link(p).*;
            return p;
        }
        if (@intFromPtr(c.end) - @intFromPtr(c.ptr) >= bytes) {
            const p = c.ptr;
            c.ptr = p + bytes;
            return @ptrCast(@alignCast(p));
        }
        return null;
    }

    noinline fn allocSlow(id: usize, cls: usize) *anyopaque {
        const c = classAt(id * RT_CLASSES + cls - 1);
        while (true) {
            if (!tryRefill(id, cls, true)) host.oom();
            if (take(c, cls << RT_SIZE_CLASS_SHIFT)) |p| return p;
        }
    }

    // The new RC try rail uses the same class/free representation. The
    // legacy fast path remains non-optional and its grow-hook behavior stays.
    fn tryAlloc(self: *Pool, size: i64, n: usize) ?*anyopaque {
        if (n > RT_CLASSES << RT_SIZE_CLASS_SHIFT) return tryMalloc(n);
        const cls = classOf(size); // n was checked positive and small
        const c = &self.classes[cls];
        while (true) {
            if (take(c, cls << RT_SIZE_CLASS_SHIFT)) |p| return p;
            if (!tryRefill(self.id, cls, false)) {
                // A page walk may have returned reusable blocks to this
                // class before system growth failed. Use them rather than
                // reporting an avoidable OOM.
                return take(c, cls << RT_SIZE_CLASS_SHIFT);
            }
        }
    }

    inline fn free(self: *Pool, p: *anyopaque, size: i64) void {
        const cls = classOf(size);
        if (cls > RT_CLASSES) {
            host.free(p);
            return;
        }
        std.debug.assert(pageOf(p).cls == cls); // freed with the size it was allocated with
        const c = &self.classes[cls];
        link(p).* = c.free;
        c.free = p;
    }

    /// The class has neither a free block nor room for another in its page (the rest, less than one
    /// block, is abandoned as in C pool_alloc): it gets a free block, or a page from the stock or a
    /// chunk to bump through. Takes the pool index rather than its address; returns only whether
    /// progress was possible, not an object address (see `Pages.class`).
    noinline fn tryRefill(id: usize, cls: usize, comptime allow_hook: bool) bool {
        const i = id * RT_CLASSES + cls - 1;
        const c = classAt(i);
        if (comptime allow_hook) if (pages.empty == null) if (grow_hook) |hook| {
            hook();
            if (c.free != null or @intFromPtr(c.end) - @intFromPtr(c.ptr) >= cls << RT_SIZE_CLASS_SHIFT) return true;
        };
        // A walk holds this class's free blocks: use those it has not sorted yet. A block taken
        // there is live when the walk counts its page.
        if (pages.class == i) {
            if (pages.unsorted) |p| {
                pages.unsorted = link(p).*;
                link(p).* = null;
                c.free = p;
                return true;
            }
            // All sorted. The walk goes on only when the stock is empty, and emptied pages now
            // reach the stock while a class is being sorted: the class takes the free blocks of
            // its other pages back here, before it takes a page.
            pages.finish(c, cls);
            pages.class = NO_CLASS;
            if (c.free != null) return true;
        }
        const pg = pages.tryTake(cls) orelse return false;
        pg.* = .{ .next = null, .prev = null, .walk = 0, .cls = @intCast(cls), .nfree = 0, .head = 0, .tail = 0 };
        const base: [*]u8 = @ptrCast(pg);
        c.page = pg;
        c.ptr = base + HDR;
        c.end = base + PAGE;
        return true;
    }
};

/// The tracing region (C `trace_pool`).
var trace_pool = Pool{ .id = 0 };

/// The RC region on wasm, as with C's `RT_POOL`. Zig's wasm32 libc malloc (std.heap.BrkAllocator)
/// keeps a 16-byte header and rounds every block to a power of two: a 40-byte object took a 64-byte
/// slot. Its own pool keeps traced objects apart from short-lived acyclic ones, as in C, while
/// taking pages from the same stock. Natively it stays libc malloc, one of C's object allocators
/// (C defaults to mimalloc).
var rc_pool = Pool{ .id = 1 };
// `--alloc pool` / `-Dpool` (-Dpool) pools the RC region natively as well; `--alloc malloc` (-Dplain-malloc) keeps both
// regions on malloc on wasm too, as a wasi-libc malloc baseline expects.
const rc_pooled = RT_POOL or (is_wasm and !RT_PLAIN_MALLOC);

// ---- RT_LEAKCHECK: region tags and counters (`-Dleakcheck`, consumer `--leak-check`) ---------
pub const RG_RC: i64 = 0x5243; // "RC"
pub const RG_TRACE: i64 = 0x5452; // "TR"
const RG_INDEX_RC = 0;
const RG_INDEX_TRACE = 1;
const RG_PREFIX: usize = 16; // tag word + padding, keeps 16-byte alignment

pub const Counters = struct {
    alloc: [2]i64 = .{ 0, 0 },
    free: [2]i64 = .{ 0, 0 },
    visits: i64 = 0,
    visits_outside: i64 = 0,
    runs: i64 = 0,
};
pub var counters: Counters = .{};
var report_registered = false;
extern "c" fn atexit(f: *const fn () callconv(.c) void) c_int;
extern "c" fn fprintf(stream: ?*c_std.FILE, fmt: [*:0]const u8, ...) c_int;
extern "c" fn fflush(stream: ?*c_std.FILE) c_int;

fn ensureReport() void {
    // A `zig build test` unit binary talks to the build runner over its test protocol, and Zig
    // 0.17 fails such a run on any stderr output: the exit report made `-Dleakcheck` red.
    if (builtin.is_test) return;
    if (report_registered) return;
    report_registered = true;
    _ = atexit(&reportAtExit);
}
fn reportAtExit() callconv(.c) void {
    report();
}

/// C uses destructor(200) so this report follows runtime.c leak-check output.
pub fn report() void {
    const counters_v = counters;
    _ = fprintf(errStream(), "region: rc allocated=%lld freed=%lld traced=0\n", counters_v.alloc[RG_INDEX_RC], counters_v.free[RG_INDEX_RC]);
    _ = fprintf(errStream(), "region: trace allocated=%lld freed=%lld\n", counters_v.alloc[RG_INDEX_TRACE], counters_v.free[RG_INDEX_TRACE]);
    _ = fprintf(errStream(), "region: collector runs=%lld visits=%lld outside-trace=%lld\n", counters_v.runs, counters_v.visits, counters_v.visits_outside);
    if (counters_v.visits_outside != 0) {
        _ = fprintf(errStream(), "region: FAIL collector touched RC-region objects\n");
        _ = fflush(errStream());
        c_std._exit(4);
    }
}
inline fn rgTag(raw: *anyopaque, tag: i64) *anyopaque {
    const w: *i64 = @ptrCast(@alignCast(raw));
    w.* = tag;
    return @ptrFromInt(@intFromPtr(raw) + RG_PREFIX);
}
inline fn rgRaw(p: *anyopaque, tag: i64) *anyopaque {
    const raw: *i64 = @ptrFromInt(@intFromPtr(p) - RG_PREFIX);
    if (raw.* != tag) {
        _ = fprintf(errStream(), "region: object %p freed into the wrong region\n", p);
        _ = fflush(errStream());
        c_std.abort();
    }
    raw.* = 0;
    return raw;
}
inline fn rgIsTrace(p: *anyopaque) bool {
    const raw: *const i64 = @ptrFromInt(@intFromPtr(p) - RG_PREFIX);
    return raw.* == RG_TRACE;
}

/// CC_VISIT(p): call once per object the collector traverses (C: trial_deletion mark_gray loop).
/// No-op unless RT_LEAKCHECK.
pub inline fn visit(p: *anyopaque) void {
    if (!RT_LEAKCHECK) return;
    counters.visits += 1;
    if (!rgIsTrace(p)) counters.visits_outside += 1;
}
/// Counter C declares (cc_runs) but never increments; available for collectors that want it.
pub inline fn noteRun() void {
    if (RT_LEAKCHECK) counters.runs += 1;
}

// ---- region entry points ----------------------------------------------------------------------
pub fn rtAlloc(size: i64) *anyopaque {
    if (RT_LEAKCHECK) {
        ensureReport();
        leak.add(1);
        counters.alloc[RG_INDEX_RC] += 1;
        return rgTag(host.malloc(@as(usize, @intCast(size)) + RG_PREFIX), RG_RC);
    }
    if (comptime rc_pooled) return rc_pool.alloc(size);
    return host.malloc(@intCast(size));
}

/// Fallible acyclic allocation for the plain Zig RC collector. The caller
/// owns a successful block, frees it via rtFree with exactly the same size,
/// and initializes its object header as with rtAlloc. No object or leak
/// counters are published until memory has been acquired.
pub fn rtTryAlloc(size: i64) ?*anyopaque {
    if (size <= 0) return null;
    const n = std.math.cast(usize, size) orelse return null;
    if (RT_LEAKCHECK) {
        const full = std.math.add(usize, n, RG_PREFIX) catch return null;
        const raw = tryMalloc(full) orelse return null;
        const p = rgTag(raw, RG_RC);
        ensureReport();
        leak.add(1);
        counters.alloc[RG_INDEX_RC] += 1;
        return p;
    }
    if (comptime rc_pooled) {
        // rtFree uses classOf(size), whose rounding must also be representable.
        if (n > std.math.maxInt(usize) - 7) return null;
        return rc_pool.tryAlloc(size, n);
    }
    return tryMalloc(n);
}

pub fn rtFree(p: ?*anyopaque, size: i64) void {
    const q = p orelse return;
    if (RT_LEAKCHECK) {
        leak.add(-1);
        counters.free[RG_INDEX_RC] += 1;
        host.free(rgRaw(q, RG_RC));
        return;
    }
    if (comptime rc_pooled) {
        rc_pool.free(q, size);
        return;
    }
    host.free(q);
}

pub inline fn rtAllocTrace(size: i64) *anyopaque {
    if (RT_LEAKCHECK) {
        ensureReport();
        leak.add(1);
        counters.alloc[RG_INDEX_TRACE] += 1;
        mallocGrow(size);
        return rgTag(host.malloc(@as(usize, @intCast(size)) + RG_PREFIX), RG_TRACE);
    }
    if (RT_PLAIN_MALLOC) {
        mallocGrow(size);
        return host.malloc(@intCast(size));
    }
    return trace_pool.alloc(size);
}

pub inline fn rtFreeTrace(p: ?*anyopaque, size: i64) void {
    const q = p orelse return;
    if (RT_LEAKCHECK) {
        leak.add(-1);
        counters.free[RG_INDEX_TRACE] += 1;
        malloc_live -= @intCast(size);
        host.free(rgRaw(q, RG_TRACE));
        return;
    }
    if (RT_PLAIN_MALLOC) {
        malloc_live -= @intCast(size);
        return host.free(q);
    }
    trace_pool.free(q, size);
}

/// Collector metadata from the tracing region (the root-buffer, deferred and cycle-set bitmap pages of
/// common/page_set.zig). Same memory as `rtAllocTrace`, but not a program object: `--leak-check`
/// (`rt_leak_obj`) and the region's object counters do not count it, so a set page that outlives the
/// last object is not reported as a leaked object. Free with `metaFreeTrace`.
pub inline fn metaAllocTrace(size: i64) *anyopaque {
    if (RT_LEAKCHECK) {
        mallocGrow(size);
        return rgTag(host.malloc(@as(usize, @intCast(size)) + RG_PREFIX), RG_TRACE);
    }
    return rtAllocTrace(size);
}

pub inline fn metaFreeTrace(p: *anyopaque, size: i64) void {
    if (RT_LEAKCHECK) {
        malloc_live -= @intCast(size);
        host.free(rgRaw(p, RG_TRACE));
        return;
    }
    rtFreeTrace(p, size);
}

// Without the pool (-Dleakcheck, -Dplain-malloc) the tracing region still reports its growth in pages
// of the live bytes' high-water mark: the incremental collector starts major cycles and frees dead
// deferred roots on `grow_hook` and `debugPoolPages`, and would otherwise never do so in these modes.
var malloc_live: usize = 0;
var malloc_pages: usize = 0;

inline fn mallocGrow(size: i64) void {
    const n: usize = @intCast(size);
    if (malloc_live + n > malloc_pages * PAGE) mallocGrowSlow(n);
    malloc_live += n;
}

noinline fn mallocGrowSlow(n: usize) void {
    @branchHint(.cold);
    if (grow_hook) |hook| {
        hook();
        // The hook may have freed objects: grow only by what is still missing.
        if (malloc_live + n <= malloc_pages * PAGE) return;
    }
    malloc_pages = std.math.divCeil(usize, malloc_live + n, PAGE) catch unreachable;
}

/// Pool pages carved from the system so far.
pub fn debugPoolPages() usize {
    if (RT_LEAKCHECK or RT_PLAIN_MALLOC) return malloc_pages;
    return pages.carved;
}

pub const memAlloc = host.memAlloc;
pub const memCalloc = host.memCalloc;
pub const memRealloc = host.memRealloc;

pub fn memFree(p: ?*anyopaque) void {
    host.free(p);
}

pub fn notDeferred(what: [*:0]const u8) noreturn {
    host.rt_panic(what);
}

extern var zgc_test_leak_live: i64;

test "fallible RC allocation failure is transactional and retryable" {
    const before = counters;
    const live_before = zgc_test_leak_live;
    // Large block uses malloc even in pooled mode. Inject only the actual
    // fallible system edge, not a fabricated result at the public API.
    test_fail_system_alloc = true;
    defer test_fail_system_alloc = false;
    try std.testing.expect(rtTryAlloc(0) == null);
    try std.testing.expect(rtTryAlloc(-1) == null);
    try std.testing.expect(rtTryAlloc(4096) == null);
    if (@sizeOf(usize) < @sizeOf(i64)) {
        try std.testing.expect(rtTryAlloc(std.math.maxInt(i64)) == null);
    }
    try std.testing.expectEqualDeep(before, counters);
    try std.testing.expectEqual(live_before, zgc_test_leak_live);
    test_fail_system_alloc = false;
    const p = rtTryAlloc(4096) orelse return error.UnexpectedAllocationFailure;
    const word: *u64 = @ptrCast(@alignCast(p));
    word.* = 0x123456789abcdef0;
    try std.testing.expectEqual(@as(u64, 0x123456789abcdef0), word.*);
    if (RT_LEAKCHECK) {
        try std.testing.expectEqual(before.alloc[RG_INDEX_RC] + 1, counters.alloc[RG_INDEX_RC]);
        try std.testing.expectEqual(live_before + 1, zgc_test_leak_live);
    }
    rtFree(p, 4096);
    if (RT_LEAKCHECK) {
        try std.testing.expectEqual(before.free[RG_INDEX_RC] + 1, counters.free[RG_INDEX_RC]);
        try std.testing.expectEqual(live_before, zgc_test_leak_live);
    } else try std.testing.expectEqualDeep(before, counters);
}

test "fallible chunk failure does not publish page or handed counters" {
    var fresh = Pages{};
    test_fail_system_alloc = true;
    defer test_fail_system_alloc = false;
    try std.testing.expect(fresh.tryTake(4) == null);
    try std.testing.expectEqual(@as(usize, 0), fresh.carved);
    try std.testing.expectEqual(@as(usize, 0), fresh.handed);
    try std.testing.expectEqual(@as(usize, 0), fresh.chunk_ptr);
    try std.testing.expectEqual(@as(usize, 0), fresh.chunk_end);
    try std.testing.expect(fresh.empty == null);
}

test "fallible pooled small allocation is compatible with legacy free list" {
    if (RT_LEAKCHECK or !rc_pooled) return error.SkipZigTest;
    const size = 32;
    const p = rtTryAlloc(size) orelse return error.UnexpectedAllocationFailure;
    rtFree(p, size);
    test_fail_system_alloc = true;
    defer test_fail_system_alloc = false;
    // The fallible rail still uses available blocks when system growth fails.
    const q = rtTryAlloc(size) orelse return error.UnexpectedAllocationFailure;
    try std.testing.expectEqual(p, q);
    rtFree(q, size);
    test_fail_system_alloc = false;
    const old = rtAlloc(size);
    try std.testing.expectEqual(q, old);
    rtFree(old, size);
}

test "pooled try allocation exhausts existing pages without abort and recovers" {
    if (RT_LEAKCHECK or !rc_pooled) return error.SkipZigTest;
    const size = 256;
    // Ensure at least one page exists, then prohibit acquiring new chunks.
    const first = rtTryAlloc(size) orelse return error.UnexpectedAllocationFailure;
    rtFree(first, size);
    var held: [2 * CHUNK / size + 64]*anyopaque = undefined;
    var count: usize = 0;
    test_fail_system_alloc = true;
    defer {
        for (held[0..count]) |p| rtFree(p, size);
        test_fail_system_alloc = false;
    }
    while (count < held.len) {
        const p = rtTryAlloc(size) orelse break;
        held[count] = p;
        count += 1;
    }
    try std.testing.expect(count > 0 and count < held.len);
    // Another attempt may finish a pool walk, but no new page or object
    // can be delivered by the denied system allocation.
    const carved_before_retry = pages.carved;
    try std.testing.expect(rtTryAlloc(size) == null);
    try std.testing.expectEqual(carved_before_retry, pages.carved);
    count -= 1;
    const released = held[count];
    rtFree(released, size);
    const recovered = rtTryAlloc(size) orelse return error.PoolDidNotRecover;
    try std.testing.expectEqual(released, recovered);
    held[count] = recovered;
    count += 1;
}

test "pool reuses same size class" {
    if (RT_LEAKCHECK or RT_PLAIN_MALLOC) return error.SkipZigTest;
    const a = rtAllocTrace(32);
    const b = rtAllocTrace(32);
    try std.testing.expect(a != b);
    rtFreeTrace(a, 32);
    const c = rtAllocTrace(32);
    try std.testing.expect(c == a);
    rtFreeTrace(b, 32);
    rtFreeTrace(c, 32);
}

test "pool large sizes and alignment" {
    const big = rtAllocTrace(RT_CLASSES * 8 + 1);
    rtFreeTrace(big, RT_CLASSES * 8 + 1);
    const x = rtAllocTrace(8);
    try std.testing.expect(@intFromPtr(x) % 8 == 0);
    rtFreeTrace(x, 8);
}

test "region tags and visit accounting" {
    const t = rgTag(host.malloc(32 + RG_PREFIX), RG_TRACE);
    const r = rgTag(host.malloc(32 + RG_PREFIX), RG_RC);
    try std.testing.expect(@intFromPtr(t) % 16 == 0);
    try std.testing.expect(rgIsTrace(t) and !rgIsTrace(r));
    host.free(rgRaw(t, RG_TRACE));
    host.free(rgRaw(r, RG_RC));
}

test "rtFree and rtFreeTrace ignore null pointers" {
    const before = counters;
    const live_before = zgc_test_leak_live;
    const malloc_before = malloc_live;
    rtFree(null, 64);
    rtFreeTrace(null, 64);
    try std.testing.expectEqualDeep(before, counters);
    try std.testing.expectEqual(live_before, zgc_test_leak_live);
    try std.testing.expectEqual(malloc_before, malloc_live);
    try std.testing.expectEqual(errStream(), errStream());
}
