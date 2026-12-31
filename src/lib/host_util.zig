//! Shared host allocation and environment helpers.
//! Only the standalone host exports runtime callbacks; runtime_host uses the consumer runtime's C symbols.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

extern fn rt_panic(msg: [*:0]const u8) noreturn;
pub fn oom() noreturn {
    rt_panic("OutOfMemoryError");
}
pub fn malloc(n: usize) *anyopaque {
    return c.malloc(n) orelse oom();
}
pub fn calloc(n: usize) *anyopaque {
    return c.calloc(1, n) orelse oom();
}
/// `n` must be non-zero: realloc(p, 0) may legally return NULL (glibc frees p),
/// which this non-null signature cannot express. Size-0 callers go through
/// `memRealloc` / `rt_gc_mem_realloc`, which handle it.
pub fn realloc(p: ?*anyopaque, n: usize) *anyopaque {
    std.debug.assert(n != 0);
    return c.realloc(p, n) orelse oom();
}

// The rt_gc_mem_* allocators. C regions.inc: NULL is a valid result for n == 0 (malloc(0) /
// realloc(p, 0) may return it); only a failed non-empty request is OutOfMemoryError.
pub fn memAlloc(n: usize) ?*anyopaque {
    const p = c.malloc(n);
    if (p == null and n != 0) oom();
    return p;
}
pub fn memCalloc(n: usize) ?*anyopaque {
    const p = c.calloc(1, n);
    if (p == null and n != 0) oom();
    return p;
}
pub fn memRealloc(p: ?*anyopaque, n: usize) ?*anyopaque {
    const q = c.realloc(p, n);
    if (q == null and n != 0) oom();
    return q;
}
pub fn free(p: ?*anyopaque) void {
    c.free(p);
}
/// The number in environment variable `name`: an optional sign and decimal digits. A negative number
/// is 0. Unset, empty, not a number or outside i64 gives `default_val`, unchanged, so a negative
/// `default_val` tells "no value" from every value. The same rule as `zgc_env_i64` in common/object.inc.
pub fn getenv_i64(name: [*:0]const u8, default_val: i64) i64 {
    const e = std.mem.span(c.getenv(name) orelse return default_val);
    // parseInt accepts digit separators ("1_000"), which C does not.
    if (std.mem.indexOfScalar(u8, e, '_') != null) return default_val;
    return @max(std.fmt.parseInt(i64, e, 10) catch return default_val, 0);
}
pub fn getenv_present(name: [*:0]const u8) bool {
    const e = c.getenv(name) orelse return false;
    return e[0] != 0 and e[0] != '0';
}
/// Peak RSS in KiB. Linux `ru_maxrss` is already KiB; Darwin reports bytes. On wasm, linear
/// memory never shrinks, so its current size is the peak.
pub fn peakRssKb() i64 {
    if (comptime builtin.cpu.arch.isWasm()) return @intCast(@wasmMemorySize(0) * 64);
    const ru = std.posix.getrusage(c.rusage.SELF);
    if (builtin.os.tag == .macos) return @divTrunc(ru.maxrss, 1024);
    return ru.maxrss;
}

test "getenv_i64 takes plain numbers, negative as 0 and anything else as unset" {
    const env = struct {
        extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
        extern fn unsetenv(name: [*:0]const u8) c_int;
    };
    const name = "ZGC_TEST_NUMBER";
    defer _ = env.unsetenv(name);
    // tests/native/epoch_c_env.c has the same table for the C reader.
    const cases = [_]struct { [*:0]const u8, i64 }{
        .{ "250", 250 },
        .{ "+250", 250 },
        .{ "007", 7 },
        .{ "0", 0 },
        .{ "-0", 0 },
        .{ "-5", 0 },
        .{ "9223372036854775807", std.math.maxInt(i64) },
        .{ "-9223372036854775808", 0 },
        .{ "9223372036854775808", -1 },
        .{ "-9223372036854775809", -1 },
        .{ "", -1 },
        .{ "-", -1 },
        .{ "+-5", -1 },
        .{ "abc", -1 },
        .{ "5ms", -1 },
        .{ " 5", -1 },
        .{ "5 ", -1 },
        .{ "1_000", -1 },
        .{ "1.5", -1 },
        .{ "0x10", -1 },
    };
    for (cases) |case| {
        try std.testing.expectEqual(0, env.setenv(name, case[0], 1));
        try std.testing.expectEqual(case[1], getenv_i64(name, -1));
    }
    _ = env.unsetenv(name);
    try std.testing.expectEqual(42, getenv_i64(name, 42));
}
