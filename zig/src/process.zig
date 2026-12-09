const std = @import("std");

pub const Tool = enum { kubectl, aws };

pub fn locate(io: std.Io, tool: Tool) ?[]const u8 {
    const kubectl = [_][]const u8{
        "/opt/homebrew/bin/kubectl",
        "/usr/local/bin/kubectl",
        "/Applications/Docker.app/Contents/Resources/bin/kubectl",
        "/Applications/OrbStack.app/Contents/Resources/bin/kubectl",
        "/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/kubectl",
        "/usr/bin/kubectl",
    };
    const aws = [_][]const u8{
        "/opt/homebrew/bin/aws",
        "/usr/local/bin/aws",
        "/usr/local/aws-cli/aws",
        "/usr/bin/aws",
    };
    const paths: []const []const u8 = switch (tool) {
        .kubectl => &kubectl,
        .aws => &aws,
    };
    for (paths) |path| {
        std.Io.Dir.cwd().access(io, path, .{ .execute = true }) catch continue;
        return path;
    }
    return null;
}

pub const Result = struct {
    stdout: []u8,
    stderr: []u8,
    code: u8,

    pub fn deinit(r: *Result, gpa: std.mem.Allocator) void {
        gpa.free(r.stdout);
        gpa.free(r.stderr);
        r.* = undefined;
    }
};

pub fn run(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) !Result {
    const argv = try gpa.alloc([]const u8, args.len + 1);
    defer gpa.free(argv);
    argv[0] = executable;
    @memcpy(argv[1..], args);
    const result = try std.process.run(gpa, io, .{
        .argv = argv,
        .stdout_limit = .limited(32 * 1024 * 1024),
        .stderr_limit = .limited(4 * 1024 * 1024),
        .timeout = .{ .duration = .{ .raw = .fromSeconds(45), .clock = .awake } },
    });
    const code: u8 = switch (result.term) {
        .exited => |value| value,
        else => 255,
    };
    return .{ .stdout = result.stdout, .stderr = result.stderr, .code = code };
}

test "finds installed tools without Finder PATH" {
    try std.testing.expect(locate(std.testing.io, .kubectl) != null);
    try std.testing.expect(locate(std.testing.io, .aws) != null);
}

test "runs without a shell" {
    var result = try run(std.testing.allocator, std.testing.io, "/usr/bin/printf", &.{ "%s", "$(uname); echo injected" });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$(uname); echo injected", result.stdout);
    try std.testing.expectEqual(@as(u8, 0), result.code);
}
