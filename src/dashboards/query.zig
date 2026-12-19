//! A panel's query: the SigNoz v5 `query_range` body from the file, with the placeholders
//! Kuberdev fills. Pure.
//!
//!   "{{from}}" "{{to}}"   the range, in Unix milliseconds (a number; write them as strings)
//!   "{{step}}"            a step in seconds that gives about 60 points over the range
//!   {{namespaces}}        ('shop', 'payments'): the namespace picked at the top, or nothing
//!   {{context}}           the kubectl context
//!
//! With no namespace picked, the AND clause holding {{namespaces}} is dropped, so the panel shows
//! every namespace. Values are checked before they go into the filter, so a name cannot change
//! the query.
const std = @import("std");
const schema = @import("schema.zig");
const Value = std.json.Value;

pub const Ctx = struct {
    now_ms: i64,
    range: schema.Range,
    /// The namespace picked at the top: none or one.
    namespaces: []const []const u8 = &.{},
    context: []const u8 = "",
    /// A zoomed span in Unix ms (a drag on a chart): both set, it replaces the range.
    from_ms: i64 = 0,
    to_ms: i64 = 0,

    pub fn fromMs(cx: Ctx) i64 {
        return if (cx.to_ms > cx.from_ms) cx.from_ms else cx.now_ms - @as(i64, cx.range.seconds()) * 1000;
    }
    pub fn toMs(cx: Ctx) i64 {
        return if (cx.to_ms > cx.from_ms) cx.to_ms else cx.now_ms;
    }
    pub fn spanSeconds(cx: Ctx) i64 {
        return @max(1, @divTrunc(cx.toMs() - cx.fromMs(), 1000));
    }
};

pub const Error = error{ BadQuery, OutOfMemory };

/// The request body. On `BadQuery`, `why` says what is wrong.
pub fn body(a: std.mem.Allocator, query: Value, cx: Ctx, why: *[]const u8) Error![]u8 {
    var s: Subst = .{ .a = a, .cx = cx, .why = why };
    var out = try s.value(query);
    if (out != .object) {
        why.* = "the query must be an object";
        return error.BadQuery;
    }
    // The range is the dashboard's: a file may leave these out.
    if (out.object.get("start") == null) try out.object.put(a, "start", .{ .integer = cx.fromMs() });
    if (out.object.get("end") == null) try out.object.put(a, "end", .{ .integer = cx.toMs() });
    if (out.object.get("schemaVersion") == null) try out.object.put(a, "schemaVersion", .{ .string = "v1" });
    return std.json.Stringify.valueAlloc(a, out, .{}) catch error.OutOfMemory;
}

pub fn stepSeconds(r: schema.Range) i64 {
    return stepFor(r.seconds());
}

/// About 60 points over `span_s` seconds, never finer than a minute.
pub fn stepFor(span_s: i64) i64 {
    return @max(60, @divTrunc(span_s, 60));
}

const Subst = struct {
    a: std.mem.Allocator,
    cx: Ctx,
    why: *[]const u8,

    fn value(s: *Subst, v: Value) Error!Value {
        switch (v) {
            .string => |t| return s.string(t),
            .array => |arr| {
                var out = std.json.Array.init(s.a);
                for (arr.items) |x| try out.append(try s.value(x));
                return .{ .array = out };
            },
            .object => |o| {
                var out: std.json.ObjectMap = .empty;
                var it = o.iterator();
                while (it.next()) |e| try out.put(s.a, e.key_ptr.*, try s.value(e.value_ptr.*));
                return .{ .object = out };
            },
            else => return v,
        }
    }

    fn string(s: *Subst, t: []const u8) Error!Value {
        if (std.mem.eql(u8, t, "{{from}}")) return .{ .integer = s.cx.fromMs() };
        if (std.mem.eql(u8, t, "{{to}}")) return .{ .integer = s.cx.toMs() };
        if (std.mem.eql(u8, t, "{{step}}")) return .{ .integer = stepFor(s.cx.spanSeconds()) };
        if (std.mem.indexOf(u8, t, "{{") == null) return .{ .string = t };
        var text = t;
        if (std.mem.indexOf(u8, text, "{{namespaces}}") != null) {
            if (s.cx.namespaces.len == 0) {
                text = try dropClauses(s.a, text, "{{namespaces}}");
            } else {
                const list = try s.namespaceList();
                text = try std.mem.replaceOwned(u8, s.a, text, "{{namespaces}}", list);
            }
        }
        if (std.mem.indexOf(u8, text, "{{context}}") != null) {
            for (s.cx.context) |ch| if (ch == '\'' or ch == '"' or ch == '\\' or ch < ' ') {
                s.why.* = "the context name has a quote, a backslash or a control character, so it cannot go into a filter";
                return error.BadQuery;
            };
            text = try std.mem.replaceOwned(u8, s.a, text, "{{context}}", s.cx.context);
        }
        if (std.mem.indexOf(u8, text, "{{")) |at| {
            const end = std.mem.indexOfPos(u8, text, at, "}}") orelse text.len;
            s.why.* = try std.fmt.allocPrint(s.a, "unknown placeholder {s}: use {{{{from}}}}, {{{{to}}}}, {{{{step}}}}, {{{{namespaces}}}} or {{{{context}}}}", .{text[at..@min(end + 2, text.len)]});
            return error.BadQuery;
        }
        return .{ .string = text };
    }

    fn namespaceList(s: *Subst) Error![]const u8 {
        var w: std.Io.Writer.Allocating = .init(s.a);
        w.writer.writeAll("(") catch return error.OutOfMemory;
        for (s.cx.namespaces, 0..) |n, i| {
            if (!validName(n)) {
                s.why.* = try std.fmt.allocPrint(s.a, "the namespace \"{s}\" has characters a filter does not take (letters, digits, - . _ only)", .{n});
                return error.BadQuery;
            }
            w.writer.print("{s}'{s}'", .{ if (i > 0) ", " else "", n }) catch return error.OutOfMemory;
        }
        w.writer.writeAll(")") catch return error.OutOfMemory;
        return w.written();
    }
};

fn validName(n: []const u8) bool {
    if (n.len == 0 or n.len > 253) return false;
    for (n) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '.' or ch == '_')) return false;
    return true;
}

/// `text` without its AND clauses that hold `needle`. A text that is one clause becomes "".
fn dropClauses(a: std.mem.Allocator, text: []const u8, needle: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var first = true;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= text.len) {
        const at_and = i + 5 <= text.len and std.ascii.eqlIgnoreCase(text[i .. i + 5], " AND ");
        if (i == text.len or at_and) {
            const clause = std.mem.trim(u8, text[start..i], " ");
            if (std.mem.indexOf(u8, clause, needle) == null and clause.len > 0) {
                if (!first) out.writer.writeAll(" AND ") catch return error.OutOfMemory;
                out.writer.writeAll(clause) catch return error.OutOfMemory;
                first = false;
            }
            if (i == text.len) break;
            i += 5;
            start = i;
        } else i += 1;
    }
    return out.written();
}

/// SigNoz is reached over https. Plain http is for a SigNoz on this computer (a port-forward).
pub fn addressAllowed(base: []const u8) bool {
    if (std.mem.startsWith(u8, base, "https://")) return true;
    if (!std.mem.startsWith(u8, base, "http://")) return false;
    const rest = base["http://".len..];
    const host_end = std.mem.indexOfAny(u8, rest, ":/") orelse rest.len;
    const host = rest[0..host_end];
    return std.mem.eql(u8, host, "localhost") or std.mem.eql(u8, host, "127.0.0.1") or std.mem.startsWith(u8, rest, "[::1]");
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn built(a: std.mem.Allocator, query_json: []const u8, cx: Ctx) ![]u8 {
    const v = try std.json.parseFromSliceLeaky(Value, a, query_json, .{});
    var why: []const u8 = "";
    return body(a, v, cx, &why);
}

test "from, to and step become numbers; the file may leave the range out" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try built(a, "{\"start\":\"{{from}}\",\"end\":\"{{to}}\",\"requestType\":\"time_series\",\"compositeQuery\":{\"queries\":[{\"spec\":{\"stepInterval\":\"{{step}}\"}}]}}", .{ .now_ms = 10_000_000, .range = .h6 });
    try testing.expect(std.mem.indexOf(u8, out, "\"start\":" ++ "-11600000") != null); // 10_000_000 - 21_600_000
    try testing.expect(std.mem.indexOf(u8, out, "\"end\":10000000") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"stepInterval\":360") != null);
    const bare = try built(a, "{\"requestType\":\"scalar\"}", .{ .now_ms = 4_000_000, .range = .m15 });
    try testing.expect(std.mem.indexOf(u8, bare, "\"start\":3100000") != null);
    try testing.expect(std.mem.indexOf(u8, bare, "\"schemaVersion\":\"v1\"") != null);
}

test "the namespace goes into the filter quoted, or its clause goes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q = "{\"f\":\"severity_text = 'ERROR' AND k8s.namespace.name IN {{namespaces}} and k8s.pod.name EXISTS\"}";
    const one = try built(a, q, .{ .now_ms = 0, .range = .h1, .namespaces = &.{"payments"} });
    try testing.expect(std.mem.indexOf(u8, one, "k8s.namespace.name IN ('payments') and") != null);
    const none = try built(a, q, .{ .now_ms = 0, .range = .h1 });
    try testing.expect(std.mem.indexOf(u8, none, "\"severity_text = 'ERROR' AND k8s.pod.name EXISTS\"") != null);
    const only = try built(a, "{\"f\":\"k8s.namespace.name IN {{namespaces}}\"}", .{ .now_ms = 0, .range = .h1 });
    try testing.expect(std.mem.indexOf(u8, only, "\"f\":\"\"") != null);
}

test "a namespace or context that could change the query is refused" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const v = try std.json.parseFromSliceLeaky(Value, a, "{\"f\":\"x IN {{namespaces}}\"}", .{});
    try testing.expectError(error.BadQuery, body(a, v, .{ .now_ms = 0, .range = .h1, .namespaces = &.{"a') OR 1=1 --"} }, &why));
    try testing.expect(std.mem.indexOf(u8, why, "characters a filter does not take") != null);
    const c = try std.json.parseFromSliceLeaky(Value, a, "{\"f\":\"cluster = '{{context}}'\"}", .{});
    try testing.expectError(error.BadQuery, body(a, c, .{ .now_ms = 0, .range = .h1, .context = "x' OR 'a'='a" }, &why));
    const ok = try body(a, c, .{ .now_ms = 0, .range = .h1, .context = "arn:aws:eks:ap-south-1:123456789012:cluster/prod" }, &why);
    try testing.expect(std.mem.indexOf(u8, ok, "cluster = 'arn:aws:eks:ap-south-1:123456789012:cluster/prod'") != null);
}

test "an unknown placeholder is named" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const v = try std.json.parseFromSliceLeaky(Value, a, "{\"f\":\"x = '{{pod}}'\"}", .{});
    try testing.expectError(error.BadQuery, body(a, v, .{ .now_ms = 0, .range = .h1 }, &why));
    try testing.expect(std.mem.indexOf(u8, why, "{{pod}}") != null);
}

test "SigNoz is reached over https, or http on this computer" {
    try testing.expect(addressAllowed("https://signoz.example.com"));
    try testing.expect(addressAllowed("http://localhost:3301"));
    try testing.expect(addressAllowed("http://127.0.0.1:8080"));
    try testing.expect(addressAllowed("http://[::1]:8080"));
    try testing.expect(!addressAllowed("http://signoz.example.com"));
    try testing.expect(!addressAllowed("http://localhost.evil.com"));
    try testing.expect(!addressAllowed("ftp://x"));
}
