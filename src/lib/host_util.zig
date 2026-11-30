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
pub fn getenv_i64(name: [*:0]const u8, default_val: i64) i64 {
    const e = c.getenv(name) orelse return default_val;
    if (e[0] == 0) return default_val;
    return std.fmt.parseInt(i64, std.mem.span(e), 10) catch default_val;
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
