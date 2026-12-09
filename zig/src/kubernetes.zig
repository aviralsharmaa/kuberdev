const std = @import("std");
const process = @import("process.zig");

pub const Snapshot = struct {
    kubectl_found: bool = false,
    current_context: [192]u8 = undefined,
    current_context_len: usize = 0,
    contexts: usize = 0,
    nodes: usize = 0,
    pods: usize = 0,
    namespaces: usize = 0,
    workloads: usize = 0,
    warnings: usize = 0,
    issue: [256]u8 = undefined,
    issue_len: usize = 0,

    pub fn context(s: *const Snapshot) []const u8 {
        return s.current_context[0..s.current_context_len];
    }

    pub fn issueText(s: *const Snapshot) []const u8 {
        return s.issue[0..s.issue_len];
    }
};

pub fn load(gpa: std.mem.Allocator, io: std.Io) Snapshot {
    var snapshot: Snapshot = .{};
    const kubectl = process.locate(io, .kubectl) orelse {
        setIssue(&snapshot, "kubectl was not found in standard macOS locations");
        return snapshot;
    };
    snapshot.kubectl_found = true;

    if (run(gpa, io, kubectl, &.{ "config", "get-contexts", "-o", "name" })) |output| {
        defer gpa.free(output);
        snapshot.contexts = countLines(output);
    } else |_| {}

    if (run(gpa, io, kubectl, &.{ "config", "current-context" })) |output| {
        defer gpa.free(output);
        const value = std.mem.trim(u8, output, " \t\r\n");
        snapshot.current_context_len = @min(value.len, snapshot.current_context.len);
        @memcpy(snapshot.current_context[0..snapshot.current_context_len], value[0..snapshot.current_context_len]);
    } else |err| {
        setIssue(&snapshot, @errorName(err));
        return snapshot;
    }

    const context = snapshot.context();
    snapshot.nodes = countResource(gpa, io, kubectl, context, &.{ "get", "nodes", "-o", "name" });
    snapshot.pods = countResource(gpa, io, kubectl, context, &.{ "get", "pods", "-A", "-o", "name" });
    snapshot.namespaces = countResource(gpa, io, kubectl, context, &.{ "get", "namespaces", "-o", "name" });
    snapshot.workloads = countResource(gpa, io, kubectl, context, &.{ "get", "deployments,statefulsets,daemonsets,replicasets,jobs,cronjobs", "-A", "-o", "name" });
    snapshot.warnings = countResource(gpa, io, kubectl, context, &.{ "get", "events", "-A", "--field-selector", "type=Warning", "-o", "name" });
    return snapshot;
}

fn countResource(gpa: std.mem.Allocator, io: std.Io, kubectl: []const u8, context: []const u8, args: []const []const u8) usize {
    const argv = gpa.alloc([]const u8, args.len + 2) catch return 0;
    defer gpa.free(argv);
    argv[0] = "--context";
    argv[1] = context;
    @memcpy(argv[2..], args);
    const output = run(gpa, io, kubectl, argv) catch return 0;
    defer gpa.free(output);
    return countLines(output);
}

fn run(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) ![]u8 {
    const result = try process.run(gpa, io, executable, args);
    defer gpa.free(result.stderr);
    if (result.code != 0) {
        gpa.free(result.stdout);
        return error.CommandFailed;
    }
    return result.stdout;
}

fn countLines(output: []const u8) usize {
    var count: usize = 0;
    var it = std.mem.tokenizeScalar(u8, output, '\n');
    while (it.next()) |line| if (std.mem.trim(u8, line, " \t\r").len > 0) {
        count += 1;
    };
    return count;
}

fn setIssue(snapshot: *Snapshot, text: []const u8) void {
    snapshot.issue_len = @min(text.len, snapshot.issue.len);
    @memcpy(snapshot.issue[0..snapshot.issue_len], text[0..snapshot.issue_len]);
}

test "line counting" {
    try std.testing.expectEqual(@as(usize, 2), countLines("pod/a\npod/b\n"));
    try std.testing.expectEqual(@as(usize, 0), countLines("\n"));
}
