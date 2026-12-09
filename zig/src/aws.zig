const std = @import("std");
const process = @import("process.zig");

pub const Snapshot = struct {
    aws_found: bool = false,
    profiles: usize = 0,
    issue: [160]u8 = undefined,
    issue_len: usize = 0,

    pub fn issueText(s: *const Snapshot) []const u8 {
        return s.issue[0..s.issue_len];
    }
};

pub fn load(gpa: std.mem.Allocator, io: std.Io) Snapshot {
    var snapshot: Snapshot = .{};
    const aws = process.locate(io, .aws) orelse {
        setIssue(&snapshot, "AWS CLI was not found in standard macOS locations");
        return snapshot;
    };
    snapshot.aws_found = true;
    var result = process.run(gpa, io, aws, &.{ "configure", "list-profiles", "--no-cli-pager" }) catch |err| {
        setIssue(&snapshot, @errorName(err));
        return snapshot;
    };
    defer result.deinit(gpa);
    if (result.code != 0) {
        setIssue(&snapshot, "AWS CLI could not list profiles");
        return snapshot;
    }
    var lines = std.mem.tokenizeScalar(u8, result.stdout, '\n');
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len > 0) snapshot.profiles += 1;
    }
    return snapshot;
}

fn setIssue(snapshot: *Snapshot, text: []const u8) void {
    snapshot.issue_len = @min(text.len, snapshot.issue.len);
    @memcpy(snapshot.issue[0..snapshot.issue_len], text[0..snapshot.issue_len]);
}
