const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Strip debug information");

    const myzig_dependency = b.dependency("myzig", .{
        .target = target,
        .optimize = optimize,
    });
    const myzig = myzig_dependency.module("myzig");
    const mainthread = myzig_dependency.module("mainthread");

    const terminal = b.createModule(.{
        .root_source_file = b.path("vendor/myzig-terminal/src/terminal.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "myzig", .module = myzig },
            .{ .name = "mainthread", .module = mainthread },
        },
    });

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "myzig", .module = myzig },
            .{ .name = "mainthread", .module = mainthread },
            .{ .name = "terminal", .module = terminal },
        },
    });

    const exe = b.addExecutable(.{
        .name = "Goldfish",
        .root_module = root,
    });
    exe.dead_strip_dylibs = true;
    b.installArtifact(exe);
    b.installBinFile("resources/libghostty-vt.dylib", "libghostty-vt.dylib");

    // The Signal Graphite rebuild, developed beside the current app until it replaces it.
    const next_root = b.createModule(.{
        .root_source_file = b.path("src/main_next.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "myzig", .module = myzig },
            .{ .name = "mainthread", .module = mainthread },
            .{ .name = "terminal", .module = terminal },
        },
    });
    const exe_next = b.addExecutable(.{ .name = "GoldfishNext", .root_module = next_root });
    exe_next.dead_strip_dylibs = true;
    const next_step = b.step("next", "Build the Signal Graphite rebuild (GoldfishNext)");
    next_step.dependOn(&b.addInstallArtifact(exe_next, .{}).step);
    next_step.dependOn(&b.addInstallBinFile(b.path("resources/libghostty-vt.dylib"), "libghostty-vt.dylib").step);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the native Zig Goldfish app").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setEnvironmentVariable("MYZIG_GHOSTTY_VT", "resources/libghostty-vt.dylib");
    b.step("test", "Run Goldfish Zig tests").dependOn(&run_tests.step);

    const goldfish_core_module = b.createModule(.{
        .root_source_file = b.path("src/core_tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const core_tests = b.addTest(.{ .root_module = goldfish_core_module });
    b.step("test-core", "Run Kubernetes and AWS core tests").dependOn(&b.addRunArtifact(core_tests).step);

    const topology_module = b.createModule(.{
        .root_source_file = b.path("src/topology_tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const topology_tests = b.addTest(.{ .root_module = topology_module });
    b.step("test-topology", "Run the topology chain builder tests").dependOn(&b.addRunArtifact(topology_tests).step);

    const terminal_tests = b.addTest(.{ .root_module = terminal });
    const run_terminal_tests = b.addRunArtifact(terminal_tests);
    run_terminal_tests.setEnvironmentVariable("MYZIG_GHOSTTY_VT", "resources/libghostty-vt.dylib");
    b.step("test-terminal", "Run native PTY and Ghostty terminal tests").dependOn(&run_terminal_tests.step);

    // Read-only live measurement of the Kubernetes loader: `zig build load-report -- <context>`.
    // Debug parsing is several times slower than the shipped app, so Debug builds use ReleaseSafe.
    const load_report = b.addExecutable(.{ .name = "goldfish-load-report", .root_module = b.createModule(.{
        .root_source_file = b.path("src/load_report.zig"),
        .target = target,
        .optimize = if (optimize == .debug) .safe else optimize,
        .link_libc = true,
    }) });
    const run_load_report = b.addRunArtifact(load_report);
    run_load_report.addPassthruArgs();
    b.step("load-report", "Load one Kubernetes context read-only and print counts, issues and timings").dependOn(&run_load_report.step);
}
