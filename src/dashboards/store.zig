//! The dashboards folder: reading every `<name>.dashboard.json` in it, what the person decided
//! about each file (Keep or Disable), and the agent documents Kuberdev leaves in it. No UI, no
//! network; the folder's path comes in as a string, so a test can use a temporary one.
//!
//! Reading is flat on purpose: one folder, no subfolders, so one watcher sees every change.
const std = @import("std");
const schema = @import("schema.zig");

pub const docs_rev = 2;
const rev_prefix = "<!-- kuberdev-docs-rev: ";

pub const doc_files = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "AGENTS.md", .text = @embedFile("docs/AGENTS.md") },
    .{ .name = "DATA.md", .text = @embedFile("docs/DATA.md") },
};

pub const examples = [_]struct { name: []const u8, text: []const u8, blurb: []const u8 }{
    .{ .name = "service-health.dashboard.json", .text = @embedFile("docs/examples/service-health.dashboard.json"), .blurb = "Requests, errors and latency per service · 7 panels" },
    .{ .name = "pod-error-logs.dashboard.json", .text = @embedFile("docs/examples/pod-error-logs.dashboard.json"), .blurb = "Error logs per pod and per service · 6 panels" },
    .{ .name = "ingress-alb.dashboard.json", .text = @embedFile("docs/examples/ingress-alb.dashboard.json"), .blurb = "Status codes and latency at the ingress · 5 panels" },
};

pub const Entry = struct {
    /// The file's name without `.dashboard.json`.
    name: []const u8,
    /// A hash of the bytes: the same file has the same hash.
    hash: u64,
    bytes: []const u8,
    parsed: schema.Parsed,
};

/// Everything one scan found. Owned by `arena`; free it with `deinit`.
pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,
    /// Dashboard files left out because the folder holds more than the limit.
    skipped: usize = 0,

    pub fn deinit(sn: *Snapshot, gpa: std.mem.Allocator) void {
        sn.arena.deinit();
        gpa.destroy(sn);
    }

    pub fn find(sn: *const Snapshot, name: []const u8) ?*const Entry {
        for (sn.entries) |*e| if (std.mem.eql(u8, e.name, name)) return e;
        return null;
    }
};

/// Reads the folder. A missing folder is an empty snapshot. Runs on any thread.
pub fn scan(gpa: std.mem.Allocator, io: std.Io, dir_path: []const u8) !*Snapshot {
    const sn = try gpa.create(Snapshot);
    errdefer gpa.destroy(sn);
    sn.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .entries = &.{} };
    errdefer sn.arena.deinit();
    const a = sn.arena.allocator();
    var out: std.ArrayList(Entry) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return sn;
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .file and e.kind != .sym_link) continue;
        if (schema.nameOf(e.name) == null) continue;
        try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(x, y);
        }
    }.lt);
    for (names.items) |file| {
        if (out.items.len >= schema.limits.dashboards) {
            sn.skipped += 1;
            continue;
        }
        const name = schema.nameOf(file).?;
        // One byte over the limit is enough to say "too large" without reading a huge file.
        const bytes = dir.readFileAlloc(io, file, a, .limited(schema.limits.file_bytes + 1)) catch |er| {
            try out.append(a, .{ .name = name, .hash = 0, .bytes = "", .parsed = .{ .err = .{ .msg = if (er == error.StreamTooLong) try std.fmt.allocPrint(a, "the file is larger than {d} KB", .{schema.limits.file_bytes / 1024}) else try std.fmt.allocPrint(a, "could not read the file ({s})", .{@errorName(er)}) } } });
            continue;
        };
        try out.append(a, .{ .name = name, .hash = std.hash.Wyhash.hash(0, bytes), .bytes = bytes, .parsed = schema.parse(a, name, bytes) });
    }
    sn.entries = out.items;
    return sn;
}

// ---------------------------------------------------------------- Keep and Disable

pub const Status = enum { keep, disabled };

pub const Decision = struct { name: []const u8, hash: u64, status: Status };

/// What was decided about each file, kept in dashboards-state.tsv (name, hash in hex, status).
pub const Decisions = struct {
    items: std.ArrayList(Decision) = .empty,

    pub fn find(d: *const Decisions, name: []const u8) ?*Decision {
        for (d.items.items) |*x| if (std.mem.eql(u8, x.name, name)) return x;
        return null;
    }

    /// Records a decision, replacing an earlier one for the same file. Strings are copied.
    pub fn set(d: *Decisions, gpa: std.mem.Allocator, name: []const u8, hash: u64, status: Status) !void {
        if (d.find(name)) |x| {
            x.hash = hash;
            x.status = status;
            return;
        }
        try d.items.append(gpa, .{ .name = try gpa.dupe(u8, name), .hash = hash, .status = status });
    }

    pub fn parse(d: *Decisions, gpa: std.mem.Allocator, text: []const u8) !void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            var f = std.mem.splitScalar(u8, std.mem.trimEnd(u8, raw, "\r"), '\t');
            const name = f.next() orelse continue;
            const hash = std.fmt.parseInt(u64, f.next() orelse continue, 16) catch continue;
            const status = std.meta.stringToEnum(Status, f.next() orelse continue) orelse continue;
            if (schema.nameOf(name) != null or name.len == 0) continue; // names are stems
            try d.set(gpa, name, hash, status);
        }
    }

    pub fn format(d: *const Decisions, w: *std.Io.Writer) !void {
        for (d.items.items) |x| try w.print("{s}\t{x}\t{s}\n", .{ x.name, x.hash, @tagName(x.status) });
    }
};

pub const Review = enum { settled, new, changed, disabled };

/// Whether a file needs a look: new (no decision), changed (decided on other bytes), or settled.
pub fn review(d: *const Decisions, e: *const Entry) Review {
    const x = d.find(e.name) orelse return .new;
    if (x.status == .disabled) return .disabled;
    return if (x.hash == e.hash) .settled else .changed;
}

// ---------------------------------------------------------------- the documents

/// Writes AGENTS.md and DATA.md into the folder when they are missing or from an older Kuberdev,
/// and the examples (in `examples/`) when missing. A file with the current revision is left
/// alone, and dashboards are never touched. Runs on any thread.
pub fn installDocs(io: std.Io, dir_path: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, dir_path) catch return;
    var dir = cwd.openDir(io, dir_path, .{}) catch return;
    defer dir.close(io);
    for (doc_files) |f| {
        var buf: [96]u8 = undefined;
        const have = dir.readFile(io, f.name, &buf) catch "";
        if (have.len > 0 and revOf(have) >= docs_rev) continue;
        dir.writeFile(io, .{ .sub_path = f.name, .data = f.text }) catch {};
    }
    dir.createDirPath(io, "examples") catch return;
    for (examples) |x| {
        var sub: [128]u8 = undefined;
        const p = std.fmt.bufPrint(&sub, "examples/{s}", .{x.name}) catch continue;
        if (dir.access(io, p, .{})) |_| continue else |_| {}
        dir.writeFile(io, .{ .sub_path = p, .data = x.text }) catch {};
    }
}

/// The revision a document says it is, or 0.
pub fn revOf(head: []const u8) u32 {
    const first = std.mem.sliceTo(head, '\n');
    if (!std.mem.startsWith(u8, first, rev_prefix)) return 0;
    const rest = first[rev_prefix.len..];
    const end = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
    return std.fmt.parseInt(u32, rest[0..end], 10) catch 0;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn tmpPath(a: std.mem.Allocator, tmp: *std.testing.TmpDir, sub: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, sub });
}

const good =
    \\{"schema":"kuberdev-dashboard/1","title":"One","panels":[{"title":"A","widget":{"type":"text","text":"hi"}}]}
;

test "a scan finds dashboard files, in order, and nothing else" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "b.dashboard.json", .data = good });
    try tmp.dir.writeFile(io, .{ .sub_path = "A.dashboard.json", .data = "{" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.md", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".hidden.dashboard.json", .data = good });
    try tmp.dir.createDirPath(io, "sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/c.dashboard.json", .data = good });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const sn = try scan(testing.allocator, io, try tmpPath(arena.allocator(), &tmp, ""));
    defer sn.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), sn.entries.len);
    try testing.expectEqualStrings("A", sn.entries[0].name);
    try testing.expect(sn.entries[0].parsed == .err);
    try testing.expectEqualStrings("b", sn.entries[1].name);
    try testing.expect(sn.entries[1].parsed == .ok);
    try testing.expect(sn.find("b") != null);
    try testing.expect(sn.find("c") == null);
}

test "a file written after the first scan shows up in the next one" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const path = try tmpPath(arena.allocator(), &tmp, "");
    const first = try scan(testing.allocator, io, path);
    defer first.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), first.entries.len);
    try tmp.dir.writeFile(io, .{ .sub_path = "late.dashboard.json", .data = good });
    const second = try scan(testing.allocator, io, path);
    defer second.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), second.entries.len);
    try testing.expectEqualStrings("One", second.entries[0].parsed.ok.title);
    // An edit changes the hash; the same bytes keep it.
    try tmp.dir.writeFile(io, .{ .sub_path = "late.dashboard.json", .data = good });
    const same = try scan(testing.allocator, io, path);
    defer same.deinit(testing.allocator);
    try testing.expectEqual(second.entries[0].hash, same.entries[0].hash);
    try tmp.dir.writeFile(io, .{ .sub_path = "late.dashboard.json", .data = " " ++ good });
    const edited = try scan(testing.allocator, io, path);
    defer edited.deinit(testing.allocator);
    try testing.expect(second.entries[0].hash != edited.entries[0].hash);
}

test "a missing folder is empty, and a huge file is refused without being parsed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try scan(testing.allocator, io, try tmpPath(a, &tmp, "nope"));
    defer none.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), none.entries.len);
    const big = try a.alloc(u8, schema.limits.file_bytes + 10);
    @memset(big, ' ');
    try tmp.dir.writeFile(io, .{ .sub_path = "big.dashboard.json", .data = big });
    const sn = try scan(testing.allocator, io, try tmpPath(a, &tmp, ""));
    defer sn.deinit(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, sn.entries[0].parsed.err.msg, "larger than 256 KB") != null);
}

test "decisions round-trip and say what needs a look" {
    const gpa = testing.allocator;
    var d: Decisions = .{};
    defer {
        for (d.items.items) |x| gpa.free(x.name);
        d.items.deinit(gpa);
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const e: Entry = .{ .name = "one", .hash = 0xabc, .bytes = good, .parsed = schema.parse(a, "one", good) };
    try testing.expectEqual(Review.new, review(&d, &e));
    try d.set(gpa, "one", 0xabc, .keep);
    try testing.expectEqual(Review.settled, review(&d, &e));
    const edited: Entry = .{ .name = "one", .hash = 0xdef, .bytes = good, .parsed = e.parsed };
    try testing.expectEqual(Review.changed, review(&d, &edited));
    try d.set(gpa, "one", 0xabc, .disabled);
    try testing.expectEqual(Review.disabled, review(&d, &edited));
    try d.set(gpa, "two", 0x1f, .keep);
    var w: std.Io.Writer.Allocating = .init(gpa);
    defer w.deinit();
    try d.format(&w.writer);
    try testing.expectEqualStrings("one\tabc\tdisabled\ntwo\t1f\tkeep\n", w.written());
    var back: Decisions = .{};
    defer {
        for (back.items.items) |x| gpa.free(x.name);
        back.items.deinit(gpa);
    }
    try back.parse(gpa, w.written());
    try testing.expectEqual(@as(usize, 2), back.items.items.len);
    try testing.expectEqual(Status.keep, back.find("two").?.status);
    // Bad lines are skipped.
    try back.parse(gpa, "junk\nx\tnothex\tkeep\ny\t1\tmaybe\n");
    try testing.expectEqual(@as(usize, 2), back.items.items.len);
}

test "the documents are written once, refreshed when older, and dashboards are left alone" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try tmpPath(a, &tmp, "dash");
    try tmp.dir.createDirPath(io, "dash");
    try tmp.dir.writeFile(io, .{ .sub_path = "dash/mine.dashboard.json", .data = good });
    try tmp.dir.writeFile(io, .{ .sub_path = "dash/AGENTS.md", .data = "# an old copy\n" });
    installDocs(io, path);
    const agents = try tmp.dir.readFileAlloc(io, "dash/AGENTS.md", a, .limited(1 << 20));
    try testing.expectEqual(@as(u32, docs_rev), revOf(agents));
    try testing.expect((try tmp.dir.readFileAlloc(io, "dash/DATA.md", a, .limited(1 << 20))).len > 100);
    try testing.expect((try tmp.dir.readFileAlloc(io, "dash/examples/service-health.dashboard.json", a, .limited(1 << 20))).len > 100);
    try testing.expectEqualStrings(good, try tmp.dir.readFileAlloc(io, "dash/mine.dashboard.json", a, .limited(1 << 20)));
    // A copy at the current revision is the person's to keep.
    const mine = try std.fmt.allocPrint(a, "{s}{d} -->\nmy notes\n", .{ rev_prefix, docs_rev });
    try tmp.dir.writeFile(io, .{ .sub_path = "dash/AGENTS.md", .data = mine });
    installDocs(io, path);
    try testing.expectEqualStrings(mine, try tmp.dir.readFileAlloc(io, "dash/AGENTS.md", a, .limited(1 << 20)));
}

test "every shipped example is a valid dashboard" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (examples) |x| {
        const d = switch (schema.parse(arena.allocator(), schema.nameOf(x.name).?, x.text)) {
            .ok => |d| d,
            .err => |e| {
                std.debug.print("{s}: {s} (line {d})\n", .{ x.name, e.msg, e.line });
                return error.TestUnexpectedResult;
            },
        };
        for (d.panels) |p| if (p.problem) |why| {
            std.debug.print("{s}: panel \"{s}\": {s}\n", .{ x.name, p.title, why });
            return error.TestUnexpectedResult;
        };
    }
    try testing.expect(revOf(doc_files[0].text) >= 1);
}
