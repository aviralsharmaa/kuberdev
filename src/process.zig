const std = @import("std");

pub const Tool = enum { kubectl, aws };

pub const Located = struct {
    buffer: [std.Io.Dir.max_path_bytes]u8 = undefined,
    len: usize = 0,

    pub fn path(location: *const Located) []const u8 {
        return location.buffer[0..location.len];
    }

    fn init(value: []const u8) ?Located {
        if (value.len == 0 or value.len > std.Io.Dir.max_path_bytes) return null;
        var result: Located = .{};
        @memcpy(result.buffer[0..value.len], value);
        result.len = value.len;
        return result;
    }
};

pub fn locate(io: std.Io, tool: Tool) ?Located {
    const name = switch (tool) {
        .kubectl => "kubectl",
        .aws => "aws",
    };

    // Packaged helpers are resolved relative to Contents/MacOS, independent
    // of the process working directory and Finder's restricted PATH.
    var executable_dir_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    if (std.process.executableDirPath(io, &executable_dir_buffer)) |length| {
        var candidate_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (join(&candidate_buffer, &.{ executable_dir_buffer[0..length], "..", "Resources", "bin", name })) |candidate| {
            if (executable(io, candidate)) return Located.init(candidate);
        }
    } else |_| {}

    if (environment("HOME")) |home| {
        const home_directories = [_][]const u8{
            ".local/bin",
            "bin",
            ".rd/bin",
            "Library/Application Support/Goldfish/bin",
        };
        for (home_directories) |directory| {
            var candidate_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
            if (join(&candidate_buffer, &.{ home, directory, name })) |candidate| {
                if (executable(io, candidate)) return Located.init(candidate);
            }
        }
    }

    const standard_directories = [_][]const u8{
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/local/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
        "/Applications/Docker.app/Contents/Resources/bin",
        "/Applications/OrbStack.app/Contents/Resources/bin",
        "/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin",
        "/usr/local/aws-cli",
    };
    for (standard_directories) |directory| {
        var candidate_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (join(&candidate_buffer, &.{ directory, name })) |candidate| {
            if (executable(io, candidate)) return Located.init(candidate);
        }
    }

    // Keep the caller's PATH as a final source. Finder often supplies only
    // system directories, but shells and development launches may add tools.
    if (environment("PATH")) |path_value| {
        var directories = std.mem.tokenizeScalar(u8, path_value, ':');
        while (directories.next()) |directory| {
            var candidate_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
            if (join(&candidate_buffer, &.{ directory, name })) |candidate| {
                if (executable(io, candidate)) return Located.init(candidate);
            }
        }
    }
    return null;
}

fn environment(name: [*:0]const u8) ?[]const u8 {
    const raw = std.c.getenv(name) orelse return null;
    const value = std.mem.span(raw);
    return if (value.len > 0) value else null;
}

fn executable(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{ .execute = true }) catch return false;
    return true;
}

fn join(buffer: []u8, parts: []const []const u8) ?[]const u8 {
    var length: usize = 0;
    for (parts, 0..) |raw, index| {
        const part = std.mem.trim(u8, raw, "/");
        const absolute_first = index == 0 and std.mem.startsWith(u8, raw, "/");
        if (absolute_first) {
            if (length >= buffer.len) return null;
            buffer[length] = '/';
            length += 1;
        } else if (index > 0 and length > 0 and buffer[length - 1] != '/') {
            if (length >= buffer.len) return null;
            buffer[length] = '/';
            length += 1;
        }
        if (length + part.len > buffer.len) return null;
        @memcpy(buffer[length .. length + part.len], part);
        length += part.len;
    }
    return buffer[0..length];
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

pub fn run(gpa: std.mem.Allocator, io: std.Io, executable_path: []const u8, args: []const []const u8) !Result {
    return runWithTimeout(gpa, io, executable_path, args, 45);
}

pub fn runWithTimeout(gpa: std.mem.Allocator, io: std.Io, executable_path: []const u8, args: []const []const u8, timeout_seconds: i64) !Result {
    const argv = try gpa.alloc([]const u8, args.len + 1);
    defer gpa.free(argv);
    argv[0] = executable_path;
    @memcpy(argv[1..], args);
    const result = try std.process.run(gpa, io, .{
        .argv = argv,
        .stdout_limit = .limited(32 * 1024 * 1024),
        .stderr_limit = .limited(4 * 1024 * 1024),
        .timeout = .{ .duration = .{ .raw = .fromSeconds(timeout_seconds), .clock = .awake } },
    });
    const code: u8 = switch (result.term) {
        .exited => |value| value,
        else => 255,
    };
    return .{ .stdout = result.stdout, .stderr = result.stderr, .code = code };
}

test "joins executable search paths" {
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/opt/homebrew/bin/kubectl", join(&buffer, &.{ "/opt/homebrew/bin", "kubectl" }).?);
    try std.testing.expectEqualStrings("Users/me/.local/bin/aws", join(&buffer, &.{ "Users/me", ".local/bin", "aws" }).?);
}

test "runs without a shell" {
    var result = try run(std.testing.allocator, std.testing.io, "/usr/bin/printf", &.{ "%s", "$(uname); echo injected" });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$(uname); echo injected", result.stdout);
    try std.testing.expectEqual(@as(u8, 0), result.code);
}
