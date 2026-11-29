//! Links a gc-libs archive (runtime_host) against tests/native/runtime_host_stub.c.
const std = @import("std");

extern fn rt_alloc(size: i64) ?*anyopaque;
extern fn rt_free(p: ?*anyopaque, size: i64) void;
extern fn rt_gc_name() [*:0]const u8;

pub fn main() !void {
    const p = rt_alloc(32) orelse return error.AllocFailed;
    rt_free(p, 32);
    const name = std.mem.span(rt_gc_name());
    if (name.len == 0) return error.EmptyName;
    std.debug.print("runtime_host_link {s}\n", .{name});
}
