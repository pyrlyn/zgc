//! Bacon & Rajan trial-deletion passes. Port of `common/trial_deletion.inc`.
const host = @import("host");
const obj = @import("object.zig");
const regions = @import("regions.zig");
const page_set = @import("page_set.zig");
const builtin = @import("builtin");

pub const CC_THRESHOLD: usize = 10000;

/// The class layout behind a vtable's is-cyclic slot: { u32 n, u32 size, u32 relo, u32 offsets[n] } (n reference
/// fields, object size in bytes, whether the class's relo hook releases anything)
/// (NativeBackend.kt cyclicSlot), or null when the slot is the plain marker 1 and the class is traced by its
/// trav hook (classes with traced list/map fields, --target=js, hand-written vtables in tests).
pub inline fn layout(o: *anyopaque) ?[*]const u32 {
    const c = obj.vtab(o).cyclic;
    if (@intFromPtr(c) == 1) return null;
    return @ptrCast(@alignCast(c));
}

/// Calls visit(self, child) for every traced child of o: straight from the layout when there is one, else
/// through the class's trav hook and the C-callable wrapper cb.
inline fn forChildren(self: anytype, o: *anyopaque, comptime visit: anytype, cb: obj.VisitFn) void {
    if (layout(o)) |lay| {
        const base = @intFromPtr(o);
        var i: u32 = 0;
        while (i < lay[0]) : (i += 1) {
            const slot: *const ?*anyopaque = @ptrFromInt(base + lay[3 + i]);
            visit(self, slot.*);
        }
    } else if (obj.vtab(o).trav) |trav| trav(o, cb);
}
/// Most entries the gray record may hold before collectCycles in perceus.zig falls back to tracing from the roots:
/// 512 KiB keeps native peak RSS where it was without the record on huge live graphs (bench bigheap). Unbounded
/// on wasm (no RSS budget there, and the record is where most of its cycles/bigheap gain is), which also drops the
/// root-tracing fallback from wasm modules.
/// The limit is PtrStack's capacity at a 512 KiB block: at 512 KiB / 8 the record grew to a 1 MiB block for its last
/// four entries.
pub const GRAY_RECORD_MAX: ?usize = if (builtin.cpu.arch.isWasm()) null else ((512 << 10) - obj.ALLOC_SLACK) / @sizeOf(usize);
/// Garbage objects a collection lists in a stack (8 bytes each, a 512 KiB block: PtrStack's capacity there) before the rest goes to a bitmap set
/// (common/page_set.zig, about 1/64 of their memory): a stack is the faster of the two (kt cyclic_garbage, which
/// frees ~16k objects per collection, 15% slower all in the set), but one collection that frees a large structure
/// grew it to 8 bytes per object (perceus' exit collection of kt big_live_churn's 2M-node list: 16 MiB).
pub const GARBAGE_STACK_MAX: usize = ((512 << 10) - obj.ALLOC_SLACK) / @sizeOf(usize);
pub const CC_MAX_THRESHOLD: usize = 1 << 18;
pub const CC_PRODUCTIVE_RATIO: usize = 4;
/// A collection that reclaimed at least 1 / CC_SHRINK_RATIO of what it traced halves the threshold (perceus;
/// incremental.zig shrinks its own the same way); in between it stays. A reset to CC_THRESHOLD after any
/// productive collection (C) re-traced a live structure behind the roots at 10000, 20000, 40000, ... roots
/// until the threshold was back (kt live_heap_churn: 0.52 s, 0.26 s halving).
pub const CC_SHRINK_RATIO: usize = 2;
/// Below CC_THRESHOLD (`common/trial_deletion.inc`): the threshold starts at CC_MIN_THRESHOLD and may halve
/// down to it only after a "pure" collection, one where at most 1 / CC_PURE_RATIO of what it traced was live;
/// any other outcome puts it back to CC_THRESHOLD at least. Every buffered root of short-lived cyclic garbage
/// holds its garbage until the collection, and the collection's garbage list one entry per object, so the
/// threshold bounds that memory (kt cyclic_garbage). Collections that trace live data keep the CC_THRESHOLD
/// floor (a lower one for them: kt live_heap_churn +20% time in C).
pub const CC_MIN_THRESHOLD: usize = CC_THRESHOLD / 4;
pub const CC_PURE_RATIO: usize = 8;

/// The minor root threshold after a collection that traced `traced` objects and reclaimed `reclaimed`
/// (perceus' TrialDeletion.adaptThreshold, incremental.zig's cycles).
pub fn nextThreshold(threshold: usize, traced: usize, reclaimed: usize) usize {
    const live = traced -| reclaimed;
    const floor = if (live * CC_PURE_RATIO <= traced) CC_MIN_THRESHOLD else CC_THRESHOLD;
    var t = threshold;
    if (reclaimed * CC_PRODUCTIVE_RATIO < traced) {
        if (t < CC_MAX_THRESHOLD) t *= 2;
    } else if (reclaimed * CC_SHRINK_RATIO >= traced) t /= 2;
    return @max(floor, t);
}

/// Generations (`common/trial_deletion.inc`, CC_GENERATIONS): an object scanBlack restored is old. A minor
/// collection (`minor`) stops at objects that were old when it started: markGray decrements the edge to
/// one without going into it, scanBlack restores the edge without going into it. Edges from minor garbage
/// to old objects stay decremented; those objects go on `lost`: bufferLost buffers the ones that still
/// have references as possible roots before the garbage is freed, and releaseLost frees the ones at zero. perceus.zig defers the old roots, and the live roots of a
/// minor collection that reached an old object, to a major one (`minor` false: the classic passes).
pub const OLD_BIT: u64 = 1 << 35;
/// On `lost` (header bits 35-63 belong to the collector).
pub const LOST_BIT: u64 = 1 << 36;
pub inline fn isOld(o: *anyopaque) bool {
    return obj.header(o).* & OLD_BIT != 0;
}

pub fn TrialDeletion(comptime claim_skips_buffered: bool) type {
    return TrialDeletionWithGenerations(claim_skips_buffered, true);
}

pub fn TrialDeletionWithGenerations(comptime claim_skips_buffered: bool, comptime generations_enabled: bool) type {
    return struct {
        const Self = @This();

        work: obj.PtrStack = .{},
        blacken: obj.PtrStack = .{},
        /// What collectWhite / collectGray found garbage, freed by the caller once the collection is done: the
        /// first GARBAGE_STACK_MAX objects in `garbage`, the rest in `garbage_set`.
        garbage: obj.PtrStack = .{},
        garbage_set: page_set.PageSet = .{},
        acyclic: obj.PtrStack = .{},
        /// Every object markGray colored gray, in visit order (perceus: scanGray / collectGray walk it instead of
        /// the graph). Empty when record is false; markGray clears record when the set outgrows GRAY_RECORD_MAX.
        gray: obj.PtrStack = .{},
        record: bool = false,
        traced: usize = 0,
        threshold: usize = CC_MIN_THRESHOLD,
        /// The running collection stops at old objects, and `hit_old`: it has reached one.
        minor: bool = false,
        hit_old: bool = false,
        /// Old objects that minor garbage referenced (LOST_BIT set), for releaseLost.
        lost: obj.PtrStack = .{},

        /// C visitors close over file-scope stacks; Zig visitors are C pointers.
        /// A plain global like C's statics (the synchronous collectors run on the mutator
        /// and are not reentrant across threads); `threadlocal` cost a `_tlv_get_addr`
        /// call per visited edge on Darwin.
        pub var current: ?*Self = null;

        pub fn activate(self: *Self) void {
            current = self;
        }

        pub fn markGray(self: *Self, root: *anyopaque) void {
            self.markGrayClaim(root);
            while (self.work.len != 0) {
                const o = self.work.pop().?;
                self.traced += 1;
                if (self.record) {
                    if (GRAY_RECORD_MAX != null and self.gray.len >= GRAY_RECORD_MAX.?) {
                        self.record = false;
                        self.gray.len = 0;
                    } else self.gray.push(o);
                }
                regions.visit(o);
                forChildren(self, o, markGrayVisit, markGrayChild);
            }
        }

        inline fn markGrayClaim(self: *Self, o: *anyopaque) void {
            if (obj.color(o) == obj.GRAY) return;
            obj.setColor(o, obj.GRAY);
            self.work.push(o);
        }

        fn markGrayChild(child: ?*anyopaque) callconv(.c) void {
            markGrayVisit(current.?, child);
        }
        inline fn markGrayVisit(self: *Self, child: ?*anyopaque) void {
            if (child) |ch| {
                if (obj.isCyclic(ch)) {
                    obj.header(ch).* -= 1;
                    if (self.skipsOld(ch)) {
                        self.hit_old = true;
                        return;
                    }
                    self.markGrayClaim(ch);
                }
            }
        }

        inline fn skipsOld(self: *Self, o: *anyopaque) bool {
            return generations_enabled and self.minor and isOld(o);
        }

        pub fn scanBlack(self: *Self, o: *anyopaque) void {
            obj.setColor(o, obj.BLACK);
            if (generations_enabled) obj.header(o).* |= OLD_BIT;
            self.blacken.push(o);
            while (self.blacken.len != 0) {
                const x = self.blacken.pop().?;
                forChildren(self, x, scanBlackVisit, scanBlackChild);
            }
        }

        fn scanBlackChild(child: ?*anyopaque) callconv(.c) void {
            scanBlackVisit(current.?, child);
        }
        inline fn scanBlackVisit(self: *Self, child: ?*anyopaque) void {
            const ch = child orelse return;
            if (!obj.isCyclic(ch)) return;
            obj.header(ch).* += 1;
            if (obj.color(ch) != obj.BLACK and !self.skipsOld(ch)) {
                obj.setColor(ch, obj.BLACK);
                if (generations_enabled) obj.header(ch).* |= OLD_BIT;
                self.blacken.push(ch);
            }
        }

        inline fn scanClaim(self: *Self, o: *anyopaque) void {
            if (obj.color(o) != obj.GRAY) return;
            obj.setColor(o, obj.WHITE);
            self.work.push(o);
        }

        pub fn scan(self: *Self, root: *anyopaque) void {
            self.scanClaim(root);
            while (self.work.len != 0) {
                const o = self.work.pop().?;
                if (obj.color(o) != obj.WHITE) continue;
                if (obj.refCount(o) > 0) self.scanBlack(o) else forChildren(self, o, scanVisit, scanChild);
                regions.visit(o);
            }
        }

        fn scanChild(child: ?*anyopaque) callconv(.c) void {
            scanVisit(current.?, child);
        }
        inline fn scanVisit(self: *Self, child: ?*anyopaque) void {
            if (child) |ch| {
                if (obj.isCyclic(ch)) self.scanClaim(ch);
            }
        }

        /// The stack's capacity check is the only test on the fast path: a separate length limit and `PageSet.add`
        /// inlined into the collect loops made every collection slower (kt cyclic_garbage +7%), also those that
        /// never fill the stack.
        inline fn addGarbage(self: *Self, o: *anyopaque) void {
            if (self.garbage.len == self.garbage.cap and self.garbage.cap >= GARBAGE_STACK_MAX) {
                @branchHint(.unlikely);
                return self.spillGarbage(o);
            }
            self.garbage.push(o);
        }
        noinline fn spillGarbage(self: *Self, o: *anyopaque) void {
            self.garbage_set.add(o);
        }

        inline fn collectWhiteClaim(self: *Self, o: *anyopaque) bool {
            if (obj.color(o) != obj.WHITE) return false;
            if (claim_skips_buffered and obj.isBuffered(o)) return false;
            obj.setColor(o, obj.BLACK);
            self.work.push(o);
            return true;
        }

        pub fn collectWhite(self: *Self, root: *anyopaque) void {
            if (!self.collectWhiteClaim(root)) return;
            host.rt_trav_mode = 1; // RT_TRAV_RELEASE
            while (self.work.len != 0) {
                const o = self.work.pop().?;
                forChildren(self, o, collectWhiteVisit, collectWhiteChild);
                regions.visit(o);
                self.addGarbage(o);
            }
            host.rt_trav_mode = 0; // RT_TRAV_SCAN
        }

        fn collectWhiteChild(child: ?*anyopaque) callconv(.c) void {
            collectWhiteVisit(current.?, child);
        }
        inline fn collectWhiteVisit(self: *Self, child: ?*anyopaque) void {
            const ch = child orelse return;
            if (obj.isCyclic(ch)) {
                if (!self.collectWhiteClaim(ch)) self.lose(ch);
            } else {
                self.acyclic.push(ch);
            }
        }

        /// scan over the recorded gray set: every gray object whose count stayed positive after markGray is
        /// externally referenced, so it and everything it reaches is restored (scanBlack); what is still gray
        /// is garbage and turns white. Same coloring as scan() from every root, without re-tracing the garbage.
        pub fn scanGray(self: *Self) void {
            var i: usize = 0;
            while (i < self.gray.len) : (i += 1) {
                const o = self.gray.at(i).?;
                if (obj.color(o) == obj.GRAY and obj.refCount(o) > 0) self.scanBlack(o);
            }
            i = 0;
            while (i < self.gray.len) : (i += 1) {
                const o = self.gray.at(i).?;
                if (obj.color(o) == obj.GRAY) obj.setColor(o, obj.WHITE);
                regions.visit(o);
            }
        }

        /// collectWhite over the recorded gray set, after the caller cleared the buffered bit of every root:
        /// each white object becomes garbage and queues its acyclic children; its cyclic children are either
        /// garbage themselves (queued by their own entry) or live.
        pub fn collectGray(self: *Self) void {
            host.rt_trav_mode = 1; // RT_TRAV_RELEASE
            var i: usize = 0;
            while (i < self.gray.len) : (i += 1) {
                const o = self.gray.at(i).?;
                if (obj.color(o) != obj.WHITE) continue;
                obj.setColor(o, obj.BLACK);
                forChildren(self, o, acyclicVisit, acyclicChild);
                regions.visit(o);
                self.addGarbage(o);
            }
            host.rt_trav_mode = 0; // RT_TRAV_SCAN
            self.gray.len = 0;
        }

        fn acyclicChild(child: ?*anyopaque) callconv(.c) void {
            acyclicVisit(current.?, child);
        }
        inline fn acyclicVisit(self: *Self, child: ?*anyopaque) void {
            const ch = child orelse return;
            if (!obj.isCyclic(ch)) self.acyclic.push(ch) else if (obj.color(ch) != obj.WHITE) self.lose(ch);
        }

        /// A cyclic child of garbage that is not garbage: in a minor collection an old one goes on `lost`.
        inline fn lose(self: *Self, ch: *anyopaque) void {
            if (!self.skipsOld(ch) or obj.header(ch).* & LOST_BIT != 0) return;
            obj.header(ch).* |= LOST_BIT;
            self.lost.push(ch);
        }

        /// Before the garbage of a minor collection is freed: an object of `lost` that still has references
        /// is a possible root, and buffered from here on. Freeing the garbage may release its last reference
        /// (an acyclic child or an untraced field of the garbage that holds it too): a buffered object is then
        /// left to the collector, where one that is not would be freed under this list, and releaseLost would
        /// read its freed header. The ones at zero stay on `lost` for releaseLost: nothing refers to them.
        pub fn bufferLost(self: *Self, possible_root: *const fn (?*anyopaque) callconv(.c) void) void {
            if (!generations_enabled) return;
            var dead: usize = 0;
            var i: usize = 0;
            while (i < self.lost.len) : (i += 1) {
                const o = self.lost.at(i).?;
                obj.header(o).* &= ~LOST_BIT;
                if (obj.refCount(o) == 0) {
                    self.lost.set(dead, o);
                    dead += 1;
                } else possible_root(o);
            }
            self.lost.len = dead;
        }

        /// After the garbage of a minor collection is freed: what bufferLost left on `lost` is at zero and
        /// released through the normal RC path (it is old, so nothing of this collection points to it any
        /// more). A release may reach the objects bufferLost buffered: a buffered object is not freed under
        /// this list. One at zero is reachable from none of them.
        pub fn releaseLost(self: *Self) void {
            if (!generations_enabled) return;
            var i: usize = 0;
            while (i < self.lost.len) : (i += 1) {
                const o = self.lost.at(i).?;
                obj.header(o).* += 1;
                if (obj.vtab(o).rel) |rel| rel(o);
            }
            self.lost.len = 0;
        }

        pub fn releaseAcyclicChildren(self: *Self) void {
            while (self.acyclic.len != 0) {
                const child = self.acyclic.pop().?;
                if (obj.vtab(child).rel) |rel| rel(child);
            }
        }

        pub fn adaptThreshold(self: *Self, reclaimed: usize) void {
            self.threshold = nextThreshold(self.threshold, self.traced, reclaimed);
        }
    };
}
