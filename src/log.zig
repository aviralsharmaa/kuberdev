//! Kuberdev session log.
//!
//! Every launch writes ~/Library/Logs/Kuberdev/kuberdev.log; the nine launches before it are kept
//! as kuberdev.1.log … kuberdev.9.log (1 is the previous one). Each line is a single write(2) on
//! an unbuffered file, so nothing is lost when the app dies. stderr points at the same file, so
//! Zig panics, segmentation-fault stack traces, and AppKit/NSLog messages land there too.
//! Console.app shows the folder under Log Reports. Nothing secret is ever logged: no tokens,
//! no Secret values, no credentials.
const std = @import("std");
const builtin = @import("builtin");
const places = @import("places.zig");

pub const keep = 10;

var fd: std.c.fd_t = -1;
var started_ms: i64 = 0;
var path_buf: [1024]u8 = undefined;
var path_len: usize = 0;
var dir_buf: [1024]u8 = undefined;
var dir_len: usize = 0;

/// This launch's log file, "" before `start`.
pub fn path() []const u8 {
    return path_buf[0..path_len];
}

/// ~/Library/Logs/Kuberdev, "" before `start`.
pub fn dir() []const u8 {
    return dir_buf[0..dir_len];
}

pub fn enabled() bool {
    return fd >= 0;
}

pub fn nowMs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.REALTIME, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

/// Milliseconds since `start`.
pub fn uptimeMs() i64 {
    return nowMs() - started_ms;
}

/// Formats into `buf` with a terminating zero, for C calls.
fn z(buf: []u8, comptime fmt: []const u8, args: anytype) ?[:0]const u8 {
    if (buf.len == 0) return null;
    const out = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch return null;
    buf[out.len] = 0;
    return buf[0..out.len :0];
}

/// Opens this launch's log, rotates the earlier ones, and points stderr at it.
pub fn start(io: std.Io, version: []const u8) void {
    started_ms = nowMs();
    const home = std.mem.span(std.c.getenv("HOME") orelse return);
    const d = std.fmt.bufPrint(&dir_buf, "{s}/" ++ places.logs, .{home}) catch return;
    dir_len = d.len;
    std.Io.Dir.cwd().createDirPath(io, d) catch return;

    // Did the last launch end cleanly? Its log ends with SESSION END when it did.
    var cur: [1024]u8 = undefined;
    const current = z(&cur, "{s}/kuberdev.log", .{d}) orelse return;
    const had_previous = std.c.access(current, 0) == 0;
    const previous_clean = !had_previous or endedCleanly(current);

    var i: usize = keep - 1;
    while (i > 0) : (i -= 1) {
        var from: [1024]u8 = undefined;
        var to: [1024]u8 = undefined;
        const f = if (i == 1) z(&from, "{s}/kuberdev.log", .{d}) else z(&from, "{s}/kuberdev.{d}.log", .{ d, i - 1 });
        const t = z(&to, "{s}/kuberdev.{d}.log", .{ d, i });
        if (f != null and t != null) _ = std.c.rename(f.?, t.?);
    }

    fd = std.c.open(current, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .APPEND = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o644));
    if (fd < 0) return;
    const p = std.fmt.bufPrint(&path_buf, "{s}", .{current}) catch "";
    path_len = p.len;
    // Panics, segfault traces and NSLog go to stderr: into the log too.
    _ = std.c.dup2(fd, 2);

    info("app", "SESSION START · Kuberdev {s} · pid {d} · {s} build", .{ version, std.c.getpid(), @tagName(@import("builtin").mode) });
    systemLine(io);
    info("app", "log {s}", .{path()});
    envLine("PATH");
    envLine("KUBECONFIG");
    envLine("AWS_PROFILE");
    envLine("AWS_REGION");
    if (!previous_clean) {
        warn("app", "the previous launch ended unexpectedly · its log is {s}/kuberdev.1.log", .{d});
        if (builtin.os.tag == .macos) if (newestCrashReport(io, home)) |report| warn("app", "newest macOS crash report: {s}", .{report});
    }
}

fn envLine(comptime name: [:0]const u8) void {
    if (std.c.getenv(name)) |v| info("env", "{s}={s}", .{ name, std.mem.span(v) }) else info("env", "{s} not set", .{name});
}

/// Writes SESSION END: the next launch then knows this one did not crash.
pub fn finish(reason: []const u8) void {
    info("app", "SESSION END · {s} · ran {d} s · peak memory {d} MB", .{ reason, @divTrunc(uptimeMs(), 1000), peakMemoryMb() });
}

fn endedCleanly(p: [:0]const u8) bool {
    const f = std.c.open(p, .{ .ACCMODE = .RDONLY }, @as(std.c.mode_t, 0));
    if (f < 0) return true;
    defer _ = std.c.close(f);
    const size = std.c.lseek(f, 0, std.c.SEEK.END);
    if (size <= 0) return true;
    const take: i64 = @min(size, 4096);
    _ = std.c.lseek(f, size - take, std.c.SEEK.SET);
    var buf: [4096]u8 = undefined;
    const n = std.c.read(f, &buf, @intCast(take));
    if (n <= 0) return true;
    return std.mem.indexOf(u8, buf[0..@intCast(n)], "SESSION END") != null;
}

var report_buf: [1024]u8 = undefined;

/// The newest Kuberdev-*.ips in ~/Library/Logs/DiagnosticReports (names sort by time).
fn newestCrashReport(io: std.Io, home: []const u8) ?[]const u8 {
    var b: [1024]u8 = undefined;
    const reports = std.fmt.bufPrint(&b, "{s}/Library/Logs/DiagnosticReports", .{home}) catch return null;
    var d = std.Io.Dir.cwd().openDir(io, reports, .{ .iterate = true }) catch return null;
    defer d.close(io);
    var it = d.iterate();
    var best: [256]u8 = undefined;
    var best_len: usize = 0;
    while (it.next(io) catch null) |e| {
        if (!std.mem.startsWith(u8, e.name, "Kuberdev-") or !std.mem.endsWith(u8, e.name, ".ips")) continue;
        if (e.name.len > best.len) continue;
        if (best_len == 0 or std.mem.order(u8, e.name, best[0..best_len]) == .gt) {
            @memcpy(best[0..e.name.len], e.name);
            best_len = e.name.len;
        }
    }
    if (best_len == 0) return null;
    return std.fmt.bufPrint(&report_buf, "{s}/{s}", .{ reports, best[0..best_len] }) catch null;
}

/// "macOS 26.5.2 · Mac15,6 · 11 CPUs · 18 GB memory", or on Linux the distribution's name.
fn systemLine(io: std.Io) void {
    const cpus = std.Thread.getCpuCount() catch 0;
    const gb = (std.process.totalSystemMemory() catch 0) >> 30;
    if (builtin.os.tag == .macos) {
        var os_buf: [64]u8 = undefined;
        var model_buf: [64]u8 = undefined;
        info("app", "macOS {s} · {s} · {d} CPUs · {d} GB memory", .{ sysctlText("kern.osproductversion", &os_buf), sysctlText("hw.model", &model_buf), cpus, gb });
    } else {
        var buf: [4096]u8 = undefined;
        info("app", "{s} · {s} · {d} CPUs · {d} GB memory", .{ linuxName(io, &buf), @tagName(builtin.cpu.arch), cpus, gb });
    }
}

/// PRETTY_NAME from /etc/os-release, such as "Ubuntu 24.04.1 LTS".
fn linuxName(io: std.Io, buf: []u8) []const u8 {
    const text = std.Io.Dir.cwd().readFile(io, "/etc/os-release", buf) catch return "Linux";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "PRETTY_NAME=")) return std.mem.trim(u8, l["PRETTY_NAME=".len..], "\"");
    return "Linux";
}

fn sysctlText(comptime name: [:0]const u8, buf: []u8) []const u8 {
    var len: usize = buf.len;
    if (std.c.sysctlbyname(name, buf.ptr, &len, null, 0) != 0 or len == 0) return "?";
    return std.mem.sliceTo(buf[0..len], 0);
}

/// The largest resident memory this process has had, in MB.
pub fn peakMemoryMb() i64 {
    var ru: std.c.rusage = undefined;
    if (std.c.getrusage(0, &ru) != 0) return 0;
    // macOS reports bytes, Linux kilobytes.
    const bytes: i64 = @as(i64, @intCast(ru.maxrss)) * (if (builtin.os.tag == .macos) 1 else 1024);
    return @divTrunc(bytes, 1 << 20);
}

// ---------------------------------------------------------------- lines

pub fn info(comptime scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    line("INFO ", scope, fmt, args);
}

pub fn warn(comptime scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    line("WARN ", scope, fmt, args);
}

pub fn err(comptime scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    line("ERROR", scope, fmt, args);
}

/// "2026-12-10 14:01:18.123Z INFO  [kube] message", written in one call.
fn line(level: []const u8, scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (fd < 0) return;
    var buf: [2048]u8 = undefined;
    const ms = nowMs();
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@divTrunc(ms, 1000)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    const prefix = std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z {s} [{s}] ", .{
        yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(), @as(u64, @intCast(@mod(ms, 1000))), level, scope,
    }) catch return;
    if (std.fmt.bufPrint(buf[prefix.len .. buf.len - 1], fmt, args)) |msg| {
        buf[prefix.len + msg.len] = '\n';
        _ = std.c.write(fd, &buf, prefix.len + msg.len + 1);
    } else |_| {
        // Longer than the stack buffer: format on the heap.
        const msg = std.fmt.allocPrint(std.heap.page_allocator, fmt, args) catch return;
        defer std.heap.page_allocator.free(msg);
        _ = std.c.write(fd, &buf, prefix.len);
        _ = std.c.write(fd, msg.ptr, msg.len);
        _ = std.c.write(fd, "\n", 1);
    }
}

/// `std.log` goes to the session log (`std_options.logFn`).
pub fn stdLog(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    const text = switch (level) {
        .err => "ERROR",
        .warn => "WARN ",
        .info => "INFO ",
        .debug => "DEBUG",
    };
    line(text, @tagName(scope), format, args);
}

/// The panic handler: the message goes to the log, then Zig's default handler prints the stack
/// trace (to stderr, which is the log) and aborts.
pub fn panicked(msg: []const u8, first_trace_addr: ?usize) noreturn {
    line("PANIC", "app", "{s}", .{msg});
    std.debug.defaultPanic(msg, first_trace_addr);
}
