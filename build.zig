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

    // The version lives in build.zig.zon only; the app reads it from here.
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);

    // Ghostty's terminal library, the build for the system and CPU being built for (all are
    // pinned in vendor/myzig-terminal/src/myzig-plugin.json). It is installed beside the app.
    const linux = target.result.os.tag == .linux;
    const x86 = target.result.cpu.arch == .x86_64;
    const ghostty_vt = if (linux)
        (if (x86) "resources/libghostty-vt-linux-amd64.so" else "resources/libghostty-vt-linux-arm64.so")
    else if (x86) "resources/libghostty-vt-x86_64.dylib" else "resources/libghostty-vt.dylib";
    const ghostty_vt_name = if (linux) "libghostty-vt.so" else "libghostty-vt.dylib";

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "myzig", .module = myzig },
            .{ .name = "mainthread", .module = mainthread },
            .{ .name = "terminal", .module = terminal },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });

    // The release script builds for an older macOS than the build machine's, and for both CPUs
    // (-Dtarget=aarch64-macos.13.0, -Dtarget=x86_64-macos.13.0).
    // Zig then stops looking in the system SDK on its own, so the frameworks and libobjc are pointed out here.
    if (!target.query.isNativeOs() and target.result.os.tag == .macos and b.graph.host.result.os.tag == .macos) {
        const sdk = std.mem.trimEnd(u8, b.run(&.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" }), "\n");
        root.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
        root.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
    }

    const exe = b.addExecutable(.{
        .name = "Kuberdev",
        .root_module = root,
    });
    exe.dead_strip_dylibs = true;
    b.installArtifact(exe);
    b.installBinFile(ghostty_vt, ghostty_vt_name);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the native Zig Kuberdev app").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setEnvironmentVariable("MYZIG_GHOSTTY_VT", ghostty_vt);
    b.step("test", "Run Kuberdev Zig tests").dependOn(&run_tests.step);

    const kuberdev_core_module = b.createModule(.{
        .root_source_file = b.path("src/core_tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const core_tests = b.addTest(.{ .root_module = kuberdev_core_module });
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
    run_terminal_tests.setEnvironmentVariable("MYZIG_GHOSTTY_VT", ghostty_vt);
    b.step("test-terminal", "Run native PTY and Ghostty terminal tests").dependOn(&run_terminal_tests.step);

    // Read-only live measurement of the Kubernetes loader: `zig build load-report -- <context>`.
    // Debug parsing is several times slower than the shipped app, so Debug builds use ReleaseSafe.
    const load_report = b.addExecutable(.{ .name = "kuberdev-load-report", .root_module = b.createModule(.{
        .root_source_file = b.path("src/load_report.zig"),
        .target = target,
        .optimize = if (optimize == .debug) .safe else optimize,
        .link_libc = true,
    }) });
    const run_load_report = b.addRunArtifact(load_report);
    run_load_report.addPassthruArgs();
    b.step("load-report", "Load one Kubernetes context read-only and print counts, issues and timings").dependOn(&run_load_report.step);
}
