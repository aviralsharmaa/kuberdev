const std = @import("std");
const places = @import("places.zig");

pub const Tool = enum { kubectl, aws, tsh, gcloud, az };

/// The environment children are started with, once set: this process's, with a PATH that
/// finds the tools kubeconfig exec plugins call (Finder gives apps only the system folders)
/// and the KUBECONFIG of the files added in the setup. Null: this process's own.
var child_environ: std.atomic.Value(?*const std.process.Environ.Map) = .init(null);

/// Sets the environment later children get. The map must outlive every child started with it.
pub fn setChildEnvironment(map: ?*const std.process.Environ.Map) void {
    child_environ.store(map, .release);
}

/// The folders tools are looked for in, after the app's own bundle: the same list for the
/// PATH children get, so an exec plugin finds what Kuberdev itself found.
pub fn searchPath(a: std.mem.Allocator, home: []const u8, inherited: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (home_directories) |d| try out.print(a, "{s}/{s}:", .{ home, d });
    for (standard_directories) |d| try out.print(a, "{s}:", .{d});
    var it = std.mem.tokenizeScalar(u8, inherited, ':');
    while (it.next()) |d| {
        var have = std.mem.tokenizeScalar(u8, out.items, ':');
        const dup = while (have.next()) |h| {
            if (std.mem.eql(u8, h, d)) break true;
        } else false;
        if (!dup) try out.print(a, "{s}:", .{d});
    }
    if (out.items.len > 0) out.items.len -= 1;
    return out.toOwnedSlice(a);
}

const home_directories = [_][]const u8{
    ".local/bin",
    "bin",
    ".rd/bin",
    places.support ++ "/bin",
    "google-cloud-sdk/bin",
};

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
    "/opt/homebrew/share/google-cloud-sdk/bin",
    "/snap/bin",
    "/home/linuxbrew/.linuxbrew/bin",
};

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
    const name = @tagName(tool);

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
        for (home_directories) |directory| {
            var candidate_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
            if (join(&candidate_buffer, &.{ home, directory, name })) |candidate| {
                if (executable(io, candidate)) return Located.init(candidate);
            }
        }
    }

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

/// A non-empty environment variable of this process, or null.
pub fn environmentValue(name: [*:0]const u8) ?[]const u8 {
    return environment(name);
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

pub const RunOptions = struct {
    /// Hard deadline for the whole run, spawn to exit. Unlike `runWithTimeout`, which bounds
    /// each read, a child that keeps trickling output is still stopped at this deadline.
    timeout_ms: i64 = 45_000,
    /// The child is stopped and `error.Canceled` returned as soon as either flag is true.
    /// Checked every `poll_interval_ms` while the child runs.
    cancel: ?*const std.atomic.Value(bool) = null,
    abort: ?*const std.atomic.Value(bool) = null,
    stdout_limit: usize = 512 * 1024 * 1024,
    stderr_limit: usize = 4 * 1024 * 1024,
};

/// How often a running child is checked for cancellation.
pub const poll_interval_ms: i64 = 50;

/// Runs `executable_path` without a shell, collecting stdout and stderr, and stops it (SIGTERM,
/// then reaps it) when the deadline passes or a cancel flag is set. Safe to call from many
/// threads at once. The caller owns the returned buffers.
pub fn runCancelable(gpa: std.mem.Allocator, io: std.Io, executable_path: []const u8, args: []const []const u8, options: RunOptions) !Result {
    if (stopRequested(options)) return error.Canceled;
    const argv = try gpa.alloc([]const u8, args.len + 1);
    defer gpa.free(argv);
    argv[0] = executable_path;
    @memcpy(argv[1..], args);

    var child = try std.process.spawn(io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .environ_map = child_environ.load(.acquire),
    });
    defer child.kill(io);

    var multi_reader_buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: std.Io.File.MultiReader = undefined;
    multi_reader.init(gpa, io, multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();
    const stdout_reader = multi_reader.reader(0);
    const stderr_reader = multi_reader.reader(1);

    const deadline: std.Io.Clock.Timestamp = .fromNow(io, .{ .raw = .fromMilliseconds(options.timeout_ms), .clock = .awake });
    while (true) {
        if (stopRequested(options)) return error.Canceled;
        const remaining_ms = deadline.durationFromNow(io).raw.toMilliseconds();
        if (remaining_ms <= 0) return error.Timeout;
        const slice: std.Io.Clock.Timestamp = .fromNow(io, .{ .raw = .fromMilliseconds(@min(remaining_ms, poll_interval_ms)), .clock = .awake });
        multi_reader.fill(64 * 1024, .{ .deadline = slice }) catch |err| switch (err) {
            error.Timeout => continue,
            error.EndOfStream => break,
            else => |e| return e,
        };
        if (stdout_reader.buffered().len > options.stdout_limit) return error.StreamTooLong;
        if (stderr_reader.buffered().len > options.stderr_limit) return error.StreamTooLong;
    }
    try multi_reader.checkAnyError();

    const term = try child.wait(io);
    const stdout = try multi_reader.toOwnedSlice(0);
    errdefer gpa.free(stdout);
    const stderr = try multi_reader.toOwnedSlice(1);
    const code: u8 = switch (term) {
        .exited => |value| value,
        else => 255,
    };
    return .{ .stdout = stdout, .stderr = stderr, .code = code };
}

fn stopRequested(options: RunOptions) bool {
    if (options.cancel) |flag| if (flag.load(.acquire)) return true;
    if (options.abort) |flag| if (flag.load(.acquire)) return true;
    return false;
}

test "joins executable search paths" {
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/opt/homebrew/bin/kubectl", join(&buffer, &.{ "/opt/homebrew/bin", "kubectl" }).?);
    try std.testing.expectEqualStrings("Users/me/.local/bin/aws", join(&buffer, &.{ "Users/me", ".local/bin", "aws" }).?);
}

test "children get the search path, then the folders they already had" {
    const p = try searchPath(std.testing.allocator, "/Users/me", "/usr/bin:/custom/bin");
    defer std.testing.allocator.free(p);
    try std.testing.expect(std.mem.startsWith(u8, p, "/Users/me/.local/bin:"));
    try std.testing.expect(std.mem.endsWith(u8, p, ":/custom/bin"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, p, ":/usr/bin:"));
}

test "runs without a shell" {
    var result = try run(std.testing.allocator, std.testing.io, "/usr/bin/printf", &.{ "%s", "$(uname); echo injected" });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$(uname); echo injected", result.stdout);
    try std.testing.expectEqual(@as(u8, 0), result.code);
}

test "cancelable run collects large output and the exit code" {
    var result = try runCancelable(std.testing.allocator, std.testing.io, "/bin/dd", &.{ "if=/dev/zero", "bs=1048576", "count=8" }, .{ .timeout_ms = 20_000 });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 8 * 1024 * 1024), result.stdout.len);
    try std.testing.expectEqual(@as(u8, 0), result.code);

    var failed = try runCancelable(std.testing.allocator, std.testing.io, "/bin/sh", &.{ "-c", "echo nope >&2; exit 3" }, .{});
    defer failed.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 3), failed.code);
    try std.testing.expectEqualStrings("nope\n", failed.stderr);
}

test "cancelable run stops at its deadline" {
    const io = std.testing.io;
    const started = std.Io.Clock.awake.now(io);
    try std.testing.expectError(error.Timeout, runCancelable(std.testing.allocator, io, "/bin/sleep", &.{"10"}, .{ .timeout_ms = 200 }));
    try std.testing.expect(started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds() < 3_000);
}

test "cancelable run stops when its flag is set" {
    const io = std.testing.io;
    var cancel: std.atomic.Value(bool) = .init(false);
    const setter = try std.Thread.spawn(.{}, struct {
        fn run(flag: *std.atomic.Value(bool), thread_io: std.Io) void {
            std.Io.Clock.Duration.sleep(.{ .raw = .fromMilliseconds(150), .clock = .awake }, thread_io) catch {};
            flag.store(true, .release);
        }
    }.run, .{ &cancel, io });
    defer setter.join();
    const started = std.Io.Clock.awake.now(io);
    try std.testing.expectError(error.Canceled, runCancelable(std.testing.allocator, io, "/bin/sleep", &.{"10"}, .{ .cancel = &cancel }));
    try std.testing.expect(started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds() < 3_000);
}
