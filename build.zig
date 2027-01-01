//! Native Zig build for the ZGC collectors.
//! Requires official Zig 0.17.1 (https://ziglang.org/download/ dated 2026-11-02).
//! Do not use 0.18.0-dev (master).
//!
//!   zig build                        # compile every collector's test + bench binaries
//!   zig build test                   # run native regression for all collectors
//!   zig build test -Dgc=perceus      # one collector
//!   zig build test -Dleakcheck       # region tags / counters / traversal validation
//!   zig build test -Dpool            # pool the RC region natively
//!   zig build test -Dplain-malloc    # malloc for the tracing region (and RC on wasm)
//!   zig build bench                  # optimized ops benches (ReleaseFast; LTO on ELF/COFF only)
//!   zig build gc-libs                # static libs for a consumer runtime (runtime_host; link with runtime.c)
//!   zig build gc-bc                  # LLVM bitcode of those libs for WebAssembly translation
const std = @import("std");

const all_gcs = [_][]const u8{ "rc", "perceus", "incremental", "epoch", "compact" };

/// Attach the leak-check hook module to a consumer-built collector library.
pub fn configureCollector(b: *std.Build, lib: *std.Build.Step.Compile, with_leakcheck: bool) void {
    const options = b.addOptions();
    options.addOption(bool, "leakcheck", with_leakcheck);
    options.addOption(bool, "pool", false);
    options.addOption(bool, "plain_malloc", false);
    const host_options = b.createModule(.{ .root_source_file = b.path("src/lib/host_options.zig") });
    host_options.addImport("gc_options", options.createModule());
    const leakcheck = b.createModule(.{ .root_source_file = b.path("src/lib/leakcheck.zig") });
    leakcheck.addImport("host_options", host_options);
    lib.root_module.addImport("leakcheck", leakcheck);
    lib.linkLibC();
}

fn addEpochSpindle(b: *std.Build, mod: *std.Build.Module, collector: []const u8, enabled: bool, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize) void {
    if (!enabled or !std.mem.eql(u8, collector, "epoch")) return;
    const dep = b.lazyDependency("spindle", .{ .target = target, .optimize = optimize }) orelse return;
    mod.addImport("spindle", dep.module("spindle"));
}

pub fn build(b: *std.Build) void {
    const with_leakcheck = b.option(bool, "leakcheck", "Enable C runtime leak-check ABI hooks") orelse false;
    const with_pool = b.option(bool, "pool", "Enable pooled RT allocations") orelse false;
    const with_plain_malloc = b.option(bool, "plain-malloc", "Use malloc for tracing allocations") orelse false;
    const with_perceus_generations = b.option(bool, "perceus-generations", "Enable generational mode in the Zig Perceus collector") orelse true;
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const with_epoch_spindle = b.option(bool, "epoch-spindle", "Experimental native Epoch MarkGray worker pool using Spindle") orelse false;
    if (with_epoch_spindle and target.result.cpu.arch.isWasm()) @panic("epoch-spindle requires native threads");
    const options = b.addOptions();
    options.addOption(bool, "leakcheck", with_leakcheck);
    options.addOption(bool, "epoch_spindle", with_epoch_spindle);
    options.addOption(bool, "pool", with_pool);
    options.addOption(bool, "plain_malloc", with_plain_malloc);
    options.addOption(bool, "perceus_generations", with_perceus_generations);
    const host_options = b.createModule(.{ .root_source_file = b.path("src/lib/host_options.zig") });
    host_options.addImport("gc_options", options.createModule());
    const leakcheck = b.createModule(.{ .root_source_file = b.path("src/lib/leakcheck.zig") });
    leakcheck.addImport("host_options", host_options);
    const only = b.option([]const u8, "gc", "Collector to build/test (default: all)");
    const bench_options = b.addOptions();
    bench_options.addOption(usize, "object_size", b.option(usize, "bench-object-size", "Ops object bytes (minimum 40; default 40)") orelse 40);
    bench_options.addOption(usize, "live_count", b.option(usize, "bench-live", "Ops live objects (power of two; default 65536)") orelse 65536);

    const zgc = b.addModule("zgc", .{ .root_source_file = b.path("src/zgc.zig") });
    const host = b.addModule("host", .{
        .root_source_file = b.path("src/host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    host.addImport("host_options", host_options);
    const runtime_host = b.addModule("runtime_host", .{
        .root_source_file = b.path("src/runtime_host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    runtime_host.addImport("host_options", host_options);

    inline for (all_gcs) |g| {
        const mod = b.addModule(g, .{
            .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        mod.addImport("zgc", zgc);
        mod.addImport("host", host);
        mod.addImport("leakcheck", leakcheck);
        mod.addImport("host_options", host_options);
        addEpochSpindle(b, mod, g, with_epoch_spindle, target, optimize);
    }

    const test_step = b.step("test", "Run native Zig GC regression for selected collectors");
    const bench_step = b.step("bench", "Build and run native ops benches (ReleaseFast)");
    const libs_step = b.step("gc-libs", "Install static libs (runtime_host) for a consumer runtime");
    const bc_step = b.step("gc-bc", "Install LLVM bitcode of the runtime_host libs for WebAssembly translation");
    const bench_opt: std.builtin.Optimize = if (optimize == .debug) .fast else optimize;
    // Zig 0.17.1: LLVM LTO needs LLD. The self-hosted Mach-O linker cannot do LLVM LTO
    // ("error: LTO requires using LLD"). Keep full LTO on ELF/COFF; keep ReleaseFast on Darwin.
    const ops_lto: std.zig.LtoMode = switch (target.result.ofmt) {
        .elf, .coff, .wasm => .full,
        else => .none,
    };
    const host_fast = b.createModule(.{
        .root_source_file = b.path("src/host.zig"),
        .target = target,
        .optimize = bench_opt,
        .link_libc = true,
    });
    host_fast.addImport("host_options", host_options);

    const lib_opt: std.builtin.Optimize = .fast;
    // The gc-bc bitcode (--target=js) is ReleaseSmall: JS size matters there, and the collector's hot helpers are
    // `inline fn`, so it runs as fast as ReleaseFast.
    const bc_opt: std.builtin.Optimize = .small;
    const zgc_lib = b.createModule(.{ .root_source_file = b.path("src/zgc.zig") });
    const runtime_host_lib = b.createModule(.{
        .root_source_file = b.path("src/runtime_host.zig"),
        .target = target,
        .optimize = lib_opt,
        .link_libc = true,
    });
    zgc_lib.addImport("host_options", host_options);
    runtime_host_lib.addImport("host_options", host_options);

    // wasm32-wasi (Node/Bun/Deno/browser via scripts/wasm/run.mjs) is single-threaded: no pthreads,
    // so `epoch` (background collector threads) is not built there.
    const is_wasm = target.result.cpu.arch.isWasm();
    // The shadow stack sits at the bottom of linear memory, so its whole size is resident memory of
    // every wasm instance. Zig's default is 16 MiB; the collectors use explicit work stacks. Optimized
    // tests and benches peak under 32 KiB of it, the Debug test suite near 180 KiB (suite.zig `objRel`
    // recurses down a 1000-object chain), so keep at least 256 KiB for Debug. Overflowing it traps
    // (stack-first layout).
    const wasm_stack = b.option(u64, "wasm-stack-size", "wasm shadow stack bytes (default 1 MiB)") orelse 1 << 20;
    // DWARF is ~94% of an optimized wasm module (1.2 MiB of 1.3 MiB) and engines keep the module bytes.
    const strip_opt = b.option(bool, "strip", "Strip debug info (default: optimized wasm builds)");

    // Unit tests for hosts and region modes (pool reuse, leak-check tags). These live in `test { }`
    // blocks and were previously unhooked from `zig build test`.
    const host_unit = b.addTest(.{
        .name = "host-unit",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    host_unit.root_module.addImport("host_options", host_options);
    const run_host_unit = b.addRunArtifact(host_unit);
    run_host_unit.has_side_effects = true;
    test_step.dependOn(&run_host_unit.step);

    const regions_unit = b.addTest(.{
        .name = "regions-unit",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/common/regions.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "zgc", .module = zgc },
                .{ .name = "host", .module = host },
                .{ .name = "leakcheck", .module = leakcheck },
                .{ .name = "host_options", .module = host_options },
            },
        }),
    });
    regions_unit.root_module.addCSourceFile(.{
        .file = b.path("tests/native/rt_leak_obj_stub.c"),
        .flags = &.{"-std=c11"},
    });
    const run_regions_unit = b.addRunArtifact(regions_unit);
    run_regions_unit.has_side_effects = true;
    test_step.dependOn(&run_regions_unit.step);
    if (!is_wasm and (only == null or std.mem.eql(u8, only.?, "epoch"))) {
        const policy_unit = b.addTest(.{
            .name = "spindle-mark-policy",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/common/spindle_policy.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        const run_policy_unit = b.addRunArtifact(policy_unit);
        test_step.dependOn(&run_policy_unit.step);
    }

    // The C epoch collector's address bookkeeping (page bitmap, slab directory) at heap addresses above
    // 2^47, where Linux aarch64 maps user memory. The test includes epoch/gc.c, so it needs the standalone
    // runtime stub; epoch has background threads, so it is not built for wasm.
    if (!is_wasm and (only == null or std.mem.eql(u8, only.?, "epoch"))) {
        const epoch_c_va = b.addExecutable(.{
            .name = "gc-test-epoch-c-address-space",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        epoch_c_va.root_module.addCSourceFiles(.{
            .files = &.{ "tests/native/epoch_c_address_space.c", "common/standalone_host.c" },
            .flags = &.{ "-std=gnu11", "-I." },
        });
        epoch_c_va.root_module.addIncludePath(b.path("."));
        const run_epoch_c_va = b.addRunArtifact(epoch_c_va);
        run_epoch_c_va.has_side_effects = true;
        test_step.dependOn(&run_epoch_c_va.step);
    }

    // How the C epoch collector reads its environment. It forks a process per environment.
    if (!is_wasm and (only == null or std.mem.eql(u8, only.?, "epoch"))) {
        const epoch_c_env = b.addExecutable(.{
            .name = "gc-test-epoch-c-env",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        epoch_c_env.root_module.addCSourceFiles(.{
            .files = &.{ "tests/native/epoch_c_env.c", "common/standalone_host.c" },
            .flags = &.{ "-std=gnu11", "-I." },
        });
        epoch_c_env.root_module.addIncludePath(b.path("."));
        const run_epoch_c_env = b.addRunArtifact(epoch_c_env);
        run_epoch_c_env.has_side_effects = true;
        test_step.dependOn(&run_epoch_c_env.step);
    }

    // The C incremental collector's deferred root membership classification.
    if (!is_wasm and (only == null or std.mem.eql(u8, only.?, "incremental"))) {
        const incremental_c_invariants = b.addExecutable(.{
            .name = "gc-test-incremental-c-buffer-invariants",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        incremental_c_invariants.root_module.addCSourceFiles(.{
            .files = &.{ "tests/native/incremental_c_buffer_invariants.c", "common/standalone_host.c" },
            .flags = &.{ "-std=gnu11", "-I." },
        });
        incremental_c_invariants.root_module.addIncludePath(b.path("."));
        const run_incremental_c_invariants = b.addRunArtifact(incremental_c_invariants);
        run_incremental_c_invariants.has_side_effects = true;
        test_step.dependOn(&run_incremental_c_invariants.step);
    }

    // The C generational collectors' list of old objects that minor garbage referenced (cc_lost): one that
    // loses its last reference while the garbage is freed. A Debug build checks undefined behavior too: the
    // first allocation from the empty region pool (common/regions.inc pool_alloc).
    if (!is_wasm) for ([_][]const u8{ "perceus", "incremental" }) |g| {
        if (only) |want| if (!std.mem.eql(u8, want, g)) continue;
        const c_lost_object = b.addExecutable(.{
            .name = b.fmt("gc-test-{s}-c-lost-object", .{g}),
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        const base_flags = [_][]const u8{ "-std=gnu11", "-I." };
        c_lost_object.root_module.addCSourceFiles(.{
            .files = &.{ "tests/native/c_lost_object.c", "common/standalone_host.c" },
            .flags = if (std.mem.eql(u8, g, "incremental")) &(base_flags ++ [_][]const u8{"-DZGC_TEST_INCREMENTAL"}) else &base_flags,
        });
        c_lost_object.root_module.addIncludePath(b.path("."));
        const run_c_lost_object = b.addRunArtifact(c_lost_object);
        run_c_lost_object.has_side_effects = true;
        test_step.dependOn(&run_c_lost_object.step);
    };

    var first_lib: ?*std.Build.Step.Compile = null;

    for (all_gcs) |g| {
        if (only) |want| if (!std.mem.eql(u8, want, g)) continue;
        if (is_wasm and std.mem.eql(u8, g, "epoch")) continue;

        const coll = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        coll.addImport("zgc", zgc);
        coll.addImport("host", host);
        coll.addImport("leakcheck", leakcheck);
        coll.addImport("host_options", host_options);
        addEpochSpindle(b, coll, g, with_epoch_spindle, target, optimize);

        const suite = b.addExecutable(.{
            .name = b.fmt("gc-test-{s}", .{g}),
            .root_module = b.createModule(.{
                // compact keeps no statistics, which the shared suite checks: it has its own tests.
                .root_source_file = b.path(if (std.mem.eql(u8, g, "compact")) "tests/native/compact.zig" else "tests/native/suite.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .strip = if (strip_opt) |v| v else if (is_wasm and optimize != .debug) true else null,
                .imports = &.{
                    .{ .name = "collector", .module = coll },
                    .{ .name = "zgc", .module = zgc },
                    .{ .name = "host", .module = host },
                },
            }),
        });
        if (is_wasm) suite.stack_size = wasm_stack;
        b.installArtifact(suite);

        const run = b.addRunArtifact(suite);
        run.has_side_effects = true;
        test_step.dependOn(&run.step);

        const bcoll = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
            .target = target,
            .optimize = bench_opt,
            .link_libc = true,
        });
        bcoll.addImport("zgc", zgc);
        bcoll.addImport("host", host_fast);
        bcoll.addImport("leakcheck", leakcheck);
        bcoll.addImport("host_options", host_options);
        addEpochSpindle(b, bcoll, g, with_epoch_spindle, target, bench_opt);

        const ops = b.addExecutable(.{
            .name = b.fmt("gc-ops-{s}", .{g}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/native/ops.zig"),
                .target = target,
                .optimize = bench_opt,
                .link_libc = true,
                .strip = if (strip_opt) |v| v else if (is_wasm) true else null,
                .imports = &.{
                    .{ .name = "collector", .module = bcoll },
                    .{ .name = "zgc", .module = zgc },
                    .{ .name = "host", .module = host_fast },
                },
            }),
        });
        ops.lto = ops_lto;
        if (is_wasm) ops.stack_size = wasm_stack;
        ops.root_module.addOptions("bench_options", bench_options);
        b.installArtifact(ops);

        const run_ops = b.addRunArtifact(ops);
        run_ops.addPassthruArgs();
        run_ops.has_side_effects = true;
        bench_step.dependOn(&run_ops.step);

        // Cycle-collector workload (perceus / incremental; epoch and rc print "skipped"), and size-class
        // phases (peak memory when memory freed by one size class must serve the next), and random churn
        // (free and replace objects in random order), and mass death under deferred RC (epoch; the others
        // print "skipped").
        for ([_][]const u8{ "cycles", "phases", "churn", "drop" }) |bench| {
            const exe = b.addExecutable(.{
                .name = b.fmt("gc-{s}-{s}", .{ bench, g }),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.fmt("bench/native/{s}.zig", .{bench})),
                    .target = target,
                    .optimize = bench_opt,
                    .link_libc = true,
                    .strip = if (strip_opt) |v| v else if (is_wasm) true else null,
                    .imports = &.{
                        .{ .name = "collector", .module = bcoll },
                        .{ .name = "zgc", .module = zgc },
                        .{ .name = "host", .module = host_fast },
                    },
                }),
            });
            exe.lto = ops_lto;
            if (is_wasm) exe.stack_size = wasm_stack;
            b.installArtifact(exe);
        }

        // How the collectors that read the environment take its values (`test { }` in the collector's file).
        if (!is_wasm and (std.mem.eql(u8, g, "incremental") or std.mem.eql(u8, g, "epoch"))) {
            const coll_unit = b.addTest(.{
                .name = b.fmt("{s}-unit", .{g}),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
                    .target = target,
                    .optimize = optimize,
                    .link_libc = true,
                    .imports = &.{
                        .{ .name = "zgc", .module = zgc },
                        .{ .name = "host", .module = host },
                        .{ .name = "leakcheck", .module = leakcheck },
                        .{ .name = "host_options", .module = host_options },
                    },
                }),
                .filters = &.{"environment"}, // the tests of common/regions.zig run in regions-unit
            });
            coll_unit.root_module.addCSourceFile(.{
                .file = b.path("tests/native/rt_leak_obj_stub.c"),
                .flags = &.{"-std=c11"},
            });
            const run_coll_unit = b.addRunArtifact(coll_unit);
            run_coll_unit.has_side_effects = true;
            test_step.dependOn(&run_coll_unit.step);
        }

        // Static library for a consumer runtime: collector + runtime_host (extern → runtime.c).
        const coll_rt = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
            .target = target,
            .optimize = lib_opt,
            .link_libc = true,
        });
        coll_rt.addImport("zgc", zgc_lib);
        coll_rt.addImport("host", runtime_host_lib);
        coll_rt.addImport("leakcheck", leakcheck);
        coll_rt.addImport("host_options", host_options);
        addEpochSpindle(b, coll_rt, g, with_epoch_spindle, target, lib_opt);

        const lib = b.addLibrary(.{
            .name = b.fmt("gc-{s}", .{g}),
            .linkage = .static,
            .root_module = coll_rt,
        });
        // Keep the archive free of Zig LTO bitcode so clang -flto can link it with runtime.c.
        lib.lto = .none;
        const install_lib = b.addInstallArtifact(lib, .{});
        libs_step.dependOn(&install_lib.step);
        b.getInstallStep().dependOn(&install_lib.step);
        if (first_lib == null) first_lib = lib;

        // LLVM bitcode of the same library for single-threaded targets (single-threaded collectors only).
        const bc_mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}.zig", .{g})),
            .target = target,
            .optimize = bc_opt,
            .link_libc = true,
        });
        bc_mod.addImport("zgc", zgc_lib);
        bc_mod.addImport("host", runtime_host_lib);
        bc_mod.addImport("leakcheck", leakcheck);
        bc_mod.addImport("host_options", host_options);
        addEpochSpindle(b, bc_mod, g, with_epoch_spindle, target, bc_opt);
        const bc_lib = b.addLibrary(.{ .name = b.fmt("gc-{s}-bc", .{g}), .linkage = .static, .root_module = bc_mod });
        bc_lib.lto = .none;
        const bc = b.addInstallFile(bc_lib.getEmittedLlvmBc(), b.fmt("lib/libgc-{s}.bc", .{g}));
        bc_step.dependOn(&bc.step);
    }

    // Link one gc-libs archive against a stub runtime to prove runtime_host's externs resolve.
    // Skip on wasm: the stub is a native C program.
    if (!is_wasm) if (first_lib) |lib| {
        const link = b.addExecutable(.{
            .name = "runtime-host-link",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/native/runtime_host_link.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        link.root_module.addCSourceFile(.{ .file = b.path("tests/native/runtime_host_stub.c"), .flags = &.{"-std=c11"} });
        link.root_module.linkLibrary(lib);
        const run_link = b.addRunArtifact(link);
        run_link.has_side_effects = true;
        const link_step = b.step("test-runtime-host", "Link a stub runtime against libgc-* (runtime_host)");
        link_step.dependOn(&run_link.step);
        test_step.dependOn(&run_link.step);
        libs_step.dependOn(&lib.step);
        // first_lib is plain RC when all collectors or RC alone are selected.
        // Other archives intentionally do not expose the optional try ABI.
        if (only == null or std.mem.eql(u8, only.?, "rc")) {
            const fallible_link = b.addExecutable(.{
                .name = "fallible-rc-link",
                .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
            });
            fallible_link.root_module.addCSourceFiles(.{
                .files = &.{ "tests/native/fallible_rc_link.c", "tests/native/runtime_host_stub.c" },
                .flags = &.{"-std=c11"},
            });
            fallible_link.root_module.addIncludePath(b.path("."));
            fallible_link.root_module.linkLibrary(lib);
            const run_fallible = b.addRunArtifact(fallible_link);
            run_fallible.has_side_effects = true;
            const fallible_step = b.step("test-fallible-rc", "Run unit failure injection and actual RC C ABI link");
            fallible_step.dependOn(&run_regions_unit.step);
            fallible_step.dependOn(&run_fallible.step);
            test_step.dependOn(&run_fallible.step);
        }
    };

    // Building the archives and bitcode is part of the default test (skipped on wasm cross-builds:
    // gc-bc is already the wasm product when -Dtarget=wasm32-wasi).
    if (!is_wasm) {
        test_step.dependOn(libs_step);
        test_step.dependOn(bc_step);
    }
}
