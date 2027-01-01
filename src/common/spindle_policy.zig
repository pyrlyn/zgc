//! Collector-owned MarkGray policy. Like C Epoch, learn measured per-visit
//! costs and require a margin before using helpers. Costs cover the complete
//! marking phase (including dispatch/poll), so no per-edge clock read.
const std = @import("std");

pub const Policy = struct {
    const min_probe_visits: f64 = 32768;
    const min_probe_ns: f64 = 1_000_000;
    const retry_interval: usize = 64;
    const parallel_margin: f64 = 0.8;

    visits_per_root: f64 = 1,
    serial_ns: f64 = 0,
    parallel_ns: f64 = 0,
    serial_samples: usize = 0,
    serial_since_probe: usize = 0,
    last_probe_visits: f64 = 0,

    fn smooth(old: f64, sample: f64) f64 {
        return if (old == 0) sample else (old * 3 + sample) / 4;
    }

    pub fn predictedVisits(p: Policy, roots: usize) f64 {
        return @as(f64, @floatFromInt(roots)) * p.visits_per_root;
    }

    pub fn useParallel(p: Policy, roots: usize) bool {
        const work = p.predictedVisits(roots);
        if (p.serial_samples < 3 or work < min_probe_visits or p.serial_ns * work < min_probe_ns) return false;
        if (p.parallel_ns != 0 and p.parallel_ns < p.serial_ns * parallel_margin) return true;
        // Initial probe only after serial calibration; retry after a cooldown
        // or a much larger frontier. Do not repeatedly pay for a lost bet.
        return p.parallel_ns == 0 or p.serial_since_probe >= retry_interval or
            work >= 2 * p.last_probe_visits;
    }

    pub fn observe(p: *Policy, roots: usize, visits: usize, ns: i64, parallel: bool) void {
        if (roots == 0 or visits == 0 or ns <= 0) return;
        const v: f64 = @floatFromInt(visits);
        const per_visit = @as(f64, @floatFromInt(ns)) / v;
        p.visits_per_root = smooth(p.visits_per_root, v / @as(f64, @floatFromInt(roots)));
        if (parallel) {
            p.parallel_ns = smooth(p.parallel_ns, per_visit);
            p.serial_since_probe = 0;
            p.last_probe_visits = v;
        } else {
            p.serial_ns = smooth(p.serial_ns, per_visit);
            p.serial_samples +|= 1;
            p.serial_since_probe +|= 1;
        }
    }
};

test "learn serial first and avoid small or cheap work" {
    var p: Policy = .{};
    try std.testing.expect(!p.useParallel(100000));
    for (0..3) |_| p.observe(60000, 60000, 6_000_000, false);
    try std.testing.expect(!p.useParallel(2048));
    try std.testing.expect(p.useParallel(60000));
}

test "slow probe backs off; much larger work and periodic retry are allowed" {
    var p: Policy = .{};
    for (0..3) |_| p.observe(60000, 60000, 6_000_000, false);
    p.observe(60000, 60000, 12_000_000, true);
    try std.testing.expect(!p.useParallel(60000));
    try std.testing.expect(p.useParallel(150_000));
    for (0..64) |_| p.observe(60000, 60000, 6_000_000, false);
    try std.testing.expect(p.useParallel(60000));
}

test "measured winning parallel phase repeats for eligible work" {
    var p: Policy = .{};
    for (0..3) |_| p.observe(60000, 60000, 6_000_000, false);
    p.observe(60000, 60000, 3_000_000, true);
    try std.testing.expect(p.useParallel(60000));
    try std.testing.expect(!p.useParallel(100));
}
