//! Object address sets for the cycle collectors (src/incremental.zig's root buffer and cycle sets,
//! src/perceus.zig's deferred roots and the garbage past its stack): one bit per 8 bytes instead of
//! an 8-byte pointer per member.
const std = @import("std");
const host = @import("host");
const regions = @import("regions.zig");

/// A set of object addresses: a bitmap per 16 KiB of address space that holds a member, found
/// through a hash table. Whether an object is a member is kept in its header by the callers.
const SET_SHIFT: u6 = 14;
const SET_WORDS: usize = (1 << SET_SHIFT) / 8 / 64;
/// A pool block of the largest size class.
const SET_BYTES: usize = SET_WORDS * 8;
const Bits = [SET_WORDS]u64;
const NO_KEY = std.math.maxInt(usize);
/// Set while a set takes a bitmap from the pool: a collector's grow hook must not start a cycle then.
pub var growing = false;
pub const PageSet = struct {
    keys: [*]usize = undefined,
    maps: [*]*Bits = undefined,
    len: usize = 0,
    cap: usize = 0,
    /// Open addressing; 0 or the index of the page plus one.
    table: [*]u32 = undefined,
    slots: usize = 0,
    count: usize = 0,
    last_key: usize = NO_KEY,
    last: *Bits = undefined,

    inline fn bitOf(a: usize) usize {
        return (a >> 3) & (SET_WORDS * 64 - 1);
    }

    /// `p` must not be a member.
    pub inline fn add(self: *PageSet, p: *anyopaque) void {
        const a = @intFromPtr(p);
        if (a >> SET_SHIFT != self.last_key) {
            @branchHint(.unlikely);
            _ = self.lookup(a >> SET_SHIFT, true);
        }
        const i = bitOf(a);
        self.last[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
        self.count += 1;
    }

    /// `p` must be a member.
    pub fn remove(self: *PageSet, p: *anyopaque) void {
        const a = @intFromPtr(p);
        if (a >> SET_SHIFT != self.last_key and !self.lookup(a >> SET_SHIFT, false)) return;
        const i = bitOf(a);
        self.last[i >> 6] &= ~(@as(u64, 1) << @intCast(i & 63));
        self.count -= 1;
    }

    inline fn slotOf(self: *const PageSet, key: usize) usize {
        const h = key *% @as(usize, @truncate(0x9E3779B97F4A7C15));
        return (h ^ (h >> 15)) & (self.slots - 1);
    }

    /// Makes the page of `key` the last one looked up; false when it has none and `insert` is off.
    noinline fn lookup(self: *PageSet, key: usize, insert: bool) bool {
        if (self.slots != 0) {
            var i = self.slotOf(key);
            while (self.table[i] != 0) : (i = (i + 1) & (self.slots - 1)) {
                const e = self.table[i] - 1;
                if (self.keys[e] != key) continue;
                self.last_key = key;
                self.last = self.maps[e];
                return true;
            }
        }
        if (!insert) return false;
        if (self.len == self.cap) {
            const cap = if (self.cap == 0) 64 else self.cap * 2;
            const k = if (self.cap == 0) host.malloc(cap * @sizeOf(usize)) else host.realloc(@ptrCast(self.keys), cap * @sizeOf(usize));
            const m = if (self.cap == 0) host.malloc(cap * @sizeOf(*Bits)) else host.realloc(@ptrCast(self.maps), cap * @sizeOf(*Bits));
            self.keys = @ptrCast(@alignCast(k));
            self.maps = @ptrCast(@alignCast(m));
            self.cap = cap;
        }
        // The pool may come back here for memory (`onGrow`): not for a cycle, this set is in pieces.
        growing = true;
        const map: *Bits = @ptrCast(@alignCast(regions.metaAllocTrace(SET_BYTES)));
        growing = false;
        map.* = @splat(0);
        self.keys[self.len] = key;
        self.maps[self.len] = map;
        self.len += 1;
        if (self.len * 2 > self.slots) self.rehash() else self.place(self.len - 1);
        self.last_key = key;
        self.last = map;
        return true;
    }

    fn place(self: *PageSet, e: usize) void {
        var i = self.slotOf(self.keys[e]);
        while (self.table[i] != 0) i = (i + 1) & (self.slots - 1);
        self.table[i] = @intCast(e + 1);
    }

    fn rehash(self: *PageSet) void {
        if (self.slots != 0) host.free(@ptrCast(self.table));
        self.slots = if (self.slots == 0) 128 else self.slots * 2;
        self.table = @ptrCast(@alignCast(host.calloc(self.slots * @sizeOf(u32))));
        var e: usize = 0;
        while (e < self.len) : (e += 1) self.place(e);
    }

    pub fn clear(self: *PageSet) void {
        var e: usize = 0;
        while (e < self.len) : (e += 1) regions.metaFreeTrace(self.maps[e], SET_BYTES);
        if (self.cap != 0) {
            host.free(@ptrCast(self.keys));
            host.free(@ptrCast(self.maps));
        }
        if (self.slots != 0) host.free(@ptrCast(self.table));
        self.* = .{};
    }
};

/// A walk over a set nothing is added to meanwhile; members may be removed, and those removed
/// before the walk reaches them are not returned.
pub const Cursor = struct {
    page: usize = 0,
    word: usize = 0,
    left: u64 = 0,

    pub fn next(c: *Cursor, s: *const PageSet) ?*anyopaque {
        while (true) {
            if (c.left != 0) {
                const live = c.left & s.maps[c.page][c.word - 1];
                c.left = live & (live -% 1);
                if (live == 0) continue;
                const b: usize = @ctz(live);
                return @ptrFromInt((s.keys[c.page] << SET_SHIFT) + ((c.word - 1) * 64 + b) * 8);
            }
            if (c.word == SET_WORDS) {
                c.page += 1;
                c.word = 0;
            }
            if (c.page >= s.len) return null;
            c.left = s.maps[c.page][c.word];
            c.word += 1;
        }
    }
};
