//! Kubeconfig files Kuberdev adds to the ones kubectl reads by itself (~/.kube/config, or the
//! files in $KUBECONFIG). Only their paths are kept, one per line, in
//! ~/Library/Application Support/Kuberdev/kubeconfigs.txt. A file is read only to check that it
//! is a kubeconfig and to count its contexts; nothing in it is kept or logged.
const std = @import("std");
const places = @import("places.zig");

pub const max_added = 32;

pub const Check = union(enum) {
    missing,
    unreadable,
    not_kubeconfig,
    contexts: usize,

    /// In a few words, for the setup's tables and toasts.
    pub fn text(ch: Check, buf: []u8) []const u8 {
        return switch (ch) {
            .missing => "file not found",
            .unreadable => "cannot be read",
            .not_kubeconfig => "not a kubeconfig",
            .contexts => |n| std.fmt.bufPrint(buf, "{d} context{s}", .{ n, if (n == 1) "" else "s" }) catch "kubeconfig",
        };
    }
};

/// `path` with a leading "~/" replaced by `home`.
pub fn expand(buf: []u8, home: []const u8, path: []const u8) ?[]const u8 {
    const p = std.mem.trim(u8, path, " \t\r\n\"'");
    if (std.mem.eql(u8, p, "~")) return std.fmt.bufPrint(buf, "{s}", .{home}) catch null;
    if (std.mem.startsWith(u8, p, "~/")) return std.fmt.bufPrint(buf, "{s}/{s}", .{ home, p[2..] }) catch null;
    return std.fmt.bufPrint(buf, "{s}", .{p}) catch null;
}

/// `path` with `home` shown as "~", for display.
pub fn tilde(buf: []u8, home: []const u8, path: []const u8) []const u8 {
    if (home.len > 1 and std.mem.startsWith(u8, path, home) and (path.len == home.len or path[home.len] == '/'))
        return std.fmt.bufPrint(buf, "~{s}", .{path[home.len..]}) catch path;
    return path;
}

/// The files kubectl reads without Kuberdev: the entries of $KUBECONFIG, or ~/.kube/config.
pub fn defaults(a: std.mem.Allocator, home: []const u8, env: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, env, ':');
    while (it.next()) |p| try out.append(a, p);
    if (out.items.len == 0) try out.append(a, try std.fmt.allocPrint(a, "{s}/.kube/config", .{home}));
    return out.toOwnedSlice(a);
}

/// The KUBECONFIG every kubectl call should get: kubectl's own files first (so its current
/// context stays the default), then the added ones. Null when nothing is added.
pub fn value(a: std.mem.Allocator, home: []const u8, env: []const u8, added: []const []const u8) !?[]u8 {
    if (added.len == 0) return null;
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const base = try defaults(scratch.allocator(), home, env);
    var out: std.ArrayList(u8) = .empty;
    for (base) |p| {
        if (out.items.len > 0) try out.append(a, ':');
        try out.appendSlice(a, p);
    }
    for (added) |p| {
        if (contains(base, p)) continue;
        if (out.items.len > 0) try out.append(a, ':');
        try out.appendSlice(a, p);
    }
    return try out.toOwnedSlice(a);
}

pub fn contains(list: []const []const u8, path: []const u8) bool {
    for (list) |p| if (std.mem.eql(u8, p, path)) return true;
    return false;
}

/// Whether `path` is a kubeconfig, and how many contexts it has.
pub fn check(a: std.mem.Allocator, io: std.Io, path: []const u8) Check {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(8 << 20)) catch |e| return switch (e) {
        error.FileNotFound, error.NotDir => .missing,
        else => .unreadable,
    };
    defer a.free(bytes);
    return if (countContexts(bytes)) |n| .{ .contexts = n } else .not_kubeconfig;
}

/// The number of contexts in a kubeconfig (YAML or JSON), or null when `bytes` is not one.
pub fn countContexts(bytes: []const u8) ?usize {
    const t = std.mem.trimStart(u8, bytes, " \t\r\n");
    if (t.len > 0 and t[0] == '{') {
        if (std.mem.indexOf(u8, bytes, "\"clusters\"") == null) return null;
        if (std.mem.indexOf(u8, bytes, "\"contexts\"") == null) return null;
        return std.mem.count(u8, bytes, "\"context\":") + std.mem.count(u8, bytes, "\"context\" :");
    }
    var has_clusters = false;
    var has_contexts = false;
    var in_contexts = false;
    var item_indent: ?usize = null;
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \t\r");
        const body = std.mem.trimStart(u8, line, " ");
        if (body.len == 0 or body[0] == '#') continue;
        if (line[0] != ' ' and line[0] != '-') {
            in_contexts = std.mem.startsWith(u8, line, "contexts:");
            if (in_contexts) has_contexts = true;
            if (std.mem.startsWith(u8, line, "clusters:")) has_clusters = true;
            item_indent = null;
            continue;
        }
        if (!in_contexts or !std.mem.startsWith(u8, body, "-")) continue;
        const indent = line.len - body.len;
        if (item_indent == null) item_indent = indent;
        if (indent == item_indent.?) n += 1;
    }
    return if (has_clusters and has_contexts) n else null;
}

/// Kubeconfigs in ~/.kube other than those in `skip`: what the setup offers to add.
pub fn found(a: std.mem.Allocator, io: std.Io, home: []const u8, skip: []const []const u8) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    const dir_path = try std.fmt.allocPrint(a, "{s}/.kube", .{home});
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return out.toOwnedSlice(a);
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (out.items.len >= 24) break;
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        if (contains(skip, path)) continue;
        const ch = check(a, io, path);
        if (ch != .contexts) continue;
        try out.append(a, .{ .path = path, .contexts = ch.contexts });
    }
    std.mem.sort(Found, out.items, {}, struct {
        fn lt(_: void, x: Found, y: Found) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.lt);
    return out.toOwnedSlice(a);
}

pub const Found = struct { path: []const u8, contexts: usize };

/// The saved list's path.
pub fn listPath(buf: []u8, home: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/kubeconfigs.txt", .{home}) catch null;
}

/// The saved paths, one per line; blank lines and "#" comments are skipped.
pub fn parseList(a: std.mem.Allocator, bytes: []const u8) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const p = std.mem.trim(u8, raw, " \t\r");
        if (p.len == 0 or p[0] == '#' or out.items.len >= max_added) continue;
        try out.append(a, try a.dupe(u8, p));
    }
    return out.toOwnedSlice(a);
}

test "contexts are counted in YAML and JSON kubeconfigs, and other files are refused" {
    const yaml =
        \\apiVersion: v1
        \\kind: Config
        \\clusters:
        \\- cluster:
        \\    server: https://a.example
        \\  name: a
        \\contexts:
        \\- context:
        \\    cluster: a
        \\    user: me
        \\    namespace: web
        \\  name: a
        \\# a comment
        \\- context:
        \\    cluster: a
        \\    user: other
        \\  name: b
        \\current-context: a
        \\users:
        \\- name: me
        \\  user:
        \\    exec:
        \\      args:
        \\      - eks
        \\
    ;
    try std.testing.expectEqual(@as(?usize, 2), countContexts(yaml));
    const indented = "clusters:\n  - name: a\ncontexts:\n  - name: a\n    context:\n      cluster: a\n";
    try std.testing.expectEqual(@as(?usize, 1), countContexts(indented));
    try std.testing.expectEqual(@as(?usize, 0), countContexts("clusters: []\ncontexts: []\n"));
    const json =
        \\{"kind":"Config","clusters":[{"name":"a","cluster":{"server":"https://a"}}],
        \\ "contexts":[{"name":"a","context":{"cluster":"a"}},{"name":"b","context":{"cluster":"a"}}]}
    ;
    try std.testing.expectEqual(@as(?usize, 2), countContexts(json));
    try std.testing.expectEqual(@as(?usize, null), countContexts("name: my-app\nversion: 2\n"));
    try std.testing.expectEqual(@as(?usize, null), countContexts("{\"name\":\"x\"}"));
}

test "added files come after kubectl's own, without repeats" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(try value(a, "/Users/me", "", &.{}) == null);
    // With a leak-checking allocator: only the returned value is the caller's.
    const v = (try value(std.testing.allocator, "/Users/me", "", &.{"/Users/me/work.yaml"})).?;
    defer std.testing.allocator.free(v);
    try std.testing.expectEqualStrings("/Users/me/.kube/config:/Users/me/work.yaml", v);
    try std.testing.expectEqualStrings(
        "/a:/b:/c",
        (try value(a, "/Users/me", "/a:/b", &.{ "/b", "/c" })).?,
    );
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/me/.kube/x", expand(&buf, "/Users/me", " ~/.kube/x ").?);
    try std.testing.expectEqualStrings("/etc/k", expand(&buf, "/Users/me", "'/etc/k'").?);
    try std.testing.expectEqualStrings("~/.kube/x", tilde(&buf, "/Users/me", "/Users/me/.kube/x"));
    try std.testing.expectEqualStrings("/Users/meg/x", tilde(&buf, "/Users/me", "/Users/meg/x"));
    const list = try parseList(a, "# Kuberdev\n/a\n\n  /b  \n");
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("/b", list[1]);
}

test "files in ~/.kube are offered when they are kubeconfigs" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, ".kube");
    try tmp.dir.writeFile(io, .{ .sub_path = ".kube/config", .data = "clusters: []\ncontexts:\n- name: a\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".kube/staging.yaml", .data = "clusters: []\ncontexts:\n- name: s\n- name: t\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".kube/notes.txt", .data = "hello\n" });
    const home = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const skip = [_][]const u8{try std.fmt.allocPrint(a, "{s}/.kube/config", .{home})};
    const list = try found(a, io, home, &skip);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expect(std.mem.endsWith(u8, list[0].path, "/.kube/staging.yaml"));
    try std.testing.expectEqual(@as(usize, 2), list[0].contexts);
    try std.testing.expect(check(a, io, try std.fmt.allocPrint(a, "{s}/.kube/nope", .{home})) == .missing);
}
