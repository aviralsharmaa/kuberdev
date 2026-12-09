const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Strip debug information");

    const myzig = b.dependency("myzig", .{
        .target = target,
        .optimize = optimize,
    }).module("myzig");

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{.{ .name = "myzig", .module = myzig }},
    });

    const exe = b.addExecutable(.{
        .name = "Cluster",
        .root_module = root,
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the native Zig Cluster app").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run Cluster Zig tests").dependOn(&b.addRunArtifact(tests).step);

    const quantity_module = b.createModule(.{
        .root_source_file = b.path("src/quantity.zig"),
        .target = target,
        .optimize = optimize,
    });
    const command_module = b.createModule(.{
        .root_source_file = b.path("src/command.zig"),
        .target = target,
        .optimize = optimize,
    });
    const kubernetes_module = b.createModule(.{
        .root_source_file = b.path("src/kubernetes.zig"),
        .target = target,
        .optimize = optimize,
    });
    const core_tests_module = b.createModule(.{
        .root_source_file = b.path("tests/core_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quantity", .module = quantity_module },
            .{ .name = "command", .module = command_module },
            .{ .name = "kubernetes", .module = kubernetes_module },
        },
    });
    const core_tests = b.addTest(.{ .root_module = core_tests_module });
    b.step("test-core", "Run dependency-free Zig core tests").dependOn(&b.addRunArtifact(core_tests).step);
}
