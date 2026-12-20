//! The view models of the two diagnosis widgets: `verdict` (a banner and the ranked problems,
//! worked out from one wide row of numbers and the widget's `checks`) and `graph` (nodes and
//! edges, laid out left to right, with the hit test of both). Pure, so it is tested.
const std = @import("std");
const schema = @import("schema.zig");
const tf = @import("transform.zig");
const view = @import("view.zig");
const insight = @import("insight.zig");
const Value = std.json.Value;
const Sev = view.Sev;

// ---------------------------------------------------------------- verdict

pub const Issue = struct {
    label: []const u8,
    /// "31 s", or "no data".
    value_text: []const u8,
    value: ?f64,
    sev: Sev,
    /// "warn at 5 s · crit at 30 s"
    threshold: []const u8,
    why: []const u8,
    check: []const u8,
    /// How far past its line: for ranking within one severity.
    ratio: f64,
};

pub const Verdict = struct {
    sev: Sev,
    headline: []const u8,
    crit: usize,
    warn: usize,
    unknown: usize,
    ok: usize,
    /// Worst first: crit, warn, no data, ok.
    issues: []const Issue,
};

fn num(v: ?Value) ?f64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn str(o: std.json.ObjectMap, k: []const u8) []const u8 {
    const v = o.get(k) orelse return "";
    return if (v == .string) v.string else "";
}

fn rank(s: Sev) u8 {
    return switch (s) {
        .crit => 0,
        .warn => 1,
        .none => 2,
        .ok => 3,
    };
}

/// The checks of a `verdict` widget against the first row of `t`. A check whose column is not in
/// the row, or is empty, is "no data": a metric that is missing must not look healthy.
pub fn verdict(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Verdict {
    const checks = w.obj.object.get("checks") orelse return emptyVerdict();
    if (checks != .array) return emptyVerdict();
    var out: std.ArrayList(Issue) = .empty;
    var v: Verdict = .{ .sev = .ok, .headline = "", .crit = 0, .warn = 0, .unknown = 0, .ok = 0, .issues = &.{} };
    for (checks.array.items) |cv| {
        if (cv != .object) continue;
        const o = cv.object;
        const col = str(o, "col");
        const warn = num(o.get("warn"));
        const crit = num(o.get("crit"));
        const lower = if (o.get("lower_is_worse")) |b| b == .bool and b.bool else false;
        const unit = str(o, "unit");
        const dec: ?u8 = if (num(o.get("decimals"))) |d| @intFromFloat(@max(0, @min(6, d))) else null;
        var value: ?f64 = null;
        var cell: tf.Cell = .none;
        if (t.col(col)) |ci| if (t.rows.len > 0) {
            cell = t.rows[0][ci];
            value = cell.asNum();
        };
        const sev: Sev = if (value == null) .none else if (warn == null and crit == null) .ok else blk: {
            const name = tf.stateOf(value, warn, crit, lower);
            break :blk if (std.mem.eql(u8, name, "crit")) .crit else if (std.mem.eql(u8, name, "warn")) .warn else .ok;
        };
        const num_text = try view.cellText(a, cell, dec, true);
        const text = if (value == null) "no data" else if (unit.len > 0) try std.fmt.allocPrint(a, "{s}{s}{s}", .{ num_text, if (unit[0] == '%') "" else " ", unit }) else num_text;
        var th_buf: std.Io.Writer.Allocating = .init(a);
        if (warn) |x| try th_buf.writer.print("{s} at {s}", .{ if (lower) "warn below" else "warn", try view.cellText(a, .{ .num = x }, null, true) });
        if (crit) |x| try th_buf.writer.print("{s}{s} at {s}", .{ if (warn != null) " · " else "", if (lower) "crit below" else "crit", try view.cellText(a, .{ .num = x }, null, true) });
        const line: ?f64 = if (sev == .crit) crit else if (sev == .warn) warn else null;
        const ratio: f64 = if (value != null and line != null and line.? != 0)
            (if (lower) line.? / @max(value.?, 1e-9) else value.? / line.?)
        else
            0;
        try out.append(a, .{
            .label = str(o, "label"),
            .value_text = text,
            .value = value,
            .sev = sev,
            .threshold = th_buf.written(),
            .why = str(o, "why"),
            .check = str(o, "check"),
            .ratio = ratio,
        });
        switch (sev) {
            .crit => v.crit += 1,
            .warn => v.warn += 1,
            .none => v.unknown += 1,
            .ok => v.ok += 1,
        }
    }
    std.mem.sort(Issue, out.items, {}, struct {
        fn lt(_: void, l: Issue, r: Issue) bool {
            if (rank(l.sev) != rank(r.sev)) return rank(l.sev) < rank(r.sev);
            return l.ratio > r.ratio;
        }
    }.lt);
    v.issues = out.items;
    v.sev = if (v.crit > 0) .crit else if (v.warn > 0) .warn else if (v.unknown > 0 and v.ok == 0) .none else .ok;
    v.headline = if (v.crit > 0) "CRITICAL" else if (v.warn > 0) "DEGRADED" else if (v.unknown > 0 and v.ok == 0) "NO DATA" else "HEALTHY";
    return v;
}

fn emptyVerdict() Verdict {
    return .{ .sev = .none, .headline = "NO CHECKS", .crit = 0, .warn = 0, .unknown = 0, .ok = 0, .issues = &.{} };
}

// ---------------------------------------------------------------- graph

pub const Node = struct {
    label: []const u8,
    sub: []const u8,
    value_text: []const u8,
    sev: Sev,
    depth: usize,
    /// The node's center as fractions of the drawing (0 to 1).
    x: f32,
    y: f32,
    parent: ?usize,
};

pub const Edge = struct { from: usize, to: usize, label: []const u8, sev: Sev };

pub const Graph = struct { nodes: []const Node, edges: []const Edge, depths: usize };

fn sevOf(c: tf.Cell) Sev {
    return switch (c) {
        .str => |s| if (std.mem.eql(u8, s, "crit")) .crit else if (std.mem.eql(u8, s, "warn")) .warn else if (std.mem.eql(u8, s, "ok")) .ok else .none,
        else => .none,
    };
}

fn cellOr(a: std.mem.Allocator, t: tf.Table, r: []const tf.Cell, name: []const u8) ![]const u8 {
    if (name.len == 0) return "";
    const ci = t.col(name) orelse return "";
    if (r[ci] == .none) return "";
    return view.cellText(a, r[ci], null, true);
}

/// Rows to nodes (`node`), joined to their `parent` by name. A parent that is not in the rows
/// makes the node a root. At most `n` nodes (default 24).
/// The worst of a row's `health` checks ({col, warn, crit, lower_is_worse}); none when there are
/// no checks or no number to judge.
fn healthOf(w: schema.Widget, t: tf.Table, r: []const tf.Cell) Sev {
    const hv = w.obj.object.get("health") orelse return .none;
    if (hv != .array) return .none;
    var worst: Sev = .none;
    for (hv.array.items) |cv| {
        if (cv != .object) continue;
        const ci = t.col(str(cv.object, "col")) orelse continue;
        const v = r[ci].asNum() orelse continue;
        const lower = if (cv.object.get("lower_is_worse")) |b| b == .bool and b.bool else false;
        const name = tf.stateOf(v, num(cv.object.get("warn")), num(cv.object.get("crit")), lower);
        const s: Sev = if (std.mem.eql(u8, name, "crit")) .crit else if (std.mem.eql(u8, name, "warn")) .warn else .ok;
        if (worst == .none or rank(s) < rank(worst)) worst = s;
    }
    return worst;
}

pub fn graph(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Graph {
    const ni = t.col(view.fieldStr(w, "node")).?;
    const pcol = view.fieldStr(w, "parent");
    const pi: ?usize = if (pcol.len > 0) t.col(pcol) else null;
    const scol = view.fieldStr(w, "state");
    const si: ?usize = if (scol.len > 0) t.col(scol) else null;
    const ecol = view.fieldStr(w, "edge_state");
    const ei: ?usize = if (ecol.len > 0) t.col(ecol) else null;
    const count = @min(t.rows.len, if (view.fieldNum(w, "n")) |x| @as(usize, @intFromFloat(@max(1, @min(48, x)))) else 24);
    const nodes = try a.alloc(Node, count);
    const parents = try a.alloc(?usize, count);
    for (t.rows[0..count], 0..) |r, i| {
        const label = try view.cellText(a, r[ni], null, false);
        var parent: ?usize = null;
        if (pi) |p| if (r[p] != .none) {
            const pname = try view.cellText(a, r[p], null, false);
            for (t.rows[0..count], 0..) |q, k| {
                if (k != i and std.mem.eql(u8, try view.cellText(a, q[ni], null, false), pname)) parent = k;
            }
        };
        parents[i] = parent;
        const vtext = try cellOr(a, t, r, view.fieldStr(w, "value"));
        const unit = view.fieldStr(w, "unit");
        nodes[i] = .{
            .label = label,
            .sub = try cellOr(a, t, r, view.fieldStr(w, "sub")),
            .value_text = if (unit.len > 0 and vtext.len > 0) try std.fmt.allocPrint(a, "{s} {s}", .{ vtext, unit }) else vtext,
            .sev = if (si) |s| sevOf(r[s]) else healthOf(w, t, r),
            .depth = 0,
            .x = 0,
            .y = 0,
            .parent = parent,
        };
    }
    // Depth: steps to a root (a cycle is cut after `count` steps).
    var depths: usize = 1;
    for (nodes, 0..) |*nd, i| {
        var d: usize = 0;
        var at = parents[i];
        while (at) |p| : (at = parents[p]) {
            d += 1;
            if (d > count) break;
        }
        nd.depth = d;
        depths = @max(depths, d + 1);
    }
    // Rows within a depth, in the order given; parents' order is kept by the input order.
    for (0..depths) |d| {
        var n_at: usize = 0;
        for (nodes) |nd| {
            if (nd.depth == d) n_at += 1;
        }
        var k: usize = 0;
        for (nodes) |*nd| {
            if (nd.depth != d) continue;
            nd.x = (@as(f32, @floatFromInt(d)) + 0.5) / @as(f32, @floatFromInt(depths));
            nd.y = (@as(f32, @floatFromInt(k)) + 0.5) / @as(f32, @floatFromInt(n_at));
            k += 1;
        }
    }
    var edges: std.ArrayList(Edge) = .empty;
    const ecl = view.fieldStr(w, "edge");
    const evi: ?usize = if (view.fieldStr(w, "edge_value").len > 0) t.col(view.fieldStr(w, "edge_value")) else null;
    const eunit = view.fieldStr(w, "edge_unit");
    const elower = if (w.obj.object.get("edge_lower_is_worse")) |b| b == .bool and b.bool else false;
    for (nodes, 0..) |nd, i| {
        const p = nd.parent orelse continue;
        const r = t.rows[i];
        var label = try cellOr(a, t, r, ecl);
        var sev: Sev = if (ei) |e| sevOf(r[e]) else nd.sev;
        if (evi) |e| if (r[e].asNum()) |v| {
            if (label.len == 0) {
                const n = try view.cellText(a, r[e], null, true);
                label = if (eunit.len > 0) try std.fmt.allocPrint(a, "{s} {s}", .{ n, eunit }) else n;
            }
            if (ei == null and (view.fieldNum(w, "edge_warn") != null or view.fieldNum(w, "edge_crit") != null)) {
                const name = tf.stateOf(v, view.fieldNum(w, "edge_warn"), view.fieldNum(w, "edge_crit"), elower);
                sev = if (std.mem.eql(u8, name, "crit")) .crit else if (std.mem.eql(u8, name, "warn")) .warn else .ok;
            }
        };
        try edges.append(a, .{ .from = p, .to = i, .label = label, .sev = sev });
    }
    return .{ .nodes = nodes, .edges = edges.items, .depths = depths };
}

/// The node under (`px`, `py`) in a drawing `w` by `h` points whose nodes are `nw` by `nh`.
pub fn nodeAt(g: Graph, w: f32, h: f32, nw: f32, nh: f32, px: f32, py: f32) ?usize {
    for (g.nodes, 0..) |n, i| {
        const cx = n.x * w;
        const cy = n.y * h;
        if (px >= cx - nw / 2 and px <= cx + nw / 2 and py >= cy - nh / 2 and py <= cy + nh / 2) return i;
    }
    return null;
}

/// The edge nearest (`px`, `py`) within `reach` points, from the right side of its parent to the
/// left side of its child.
pub fn edgeAt(g: Graph, w: f32, h: f32, nw: f32, px: f32, py: f32, reach: f32) ?usize {
    var best: ?usize = null;
    var best_d = reach;
    for (g.edges, 0..) |e, i| {
        const a = g.nodes[e.from];
        const b = g.nodes[e.to];
        const d = insight.segmentDistance(px, py, a.x * w + nw / 2, a.y * h, b.x * w - nw / 2, b.y * h);
        if (d <= best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn widgetOf(a: std.mem.Allocator, json: []const u8) !schema.Widget {
    const v = try std.json.parseFromSliceLeaky(Value, a, json, .{});
    return .{ .kind = std.meta.stringToEnum(schema.WidgetKind, v.object.get("type").?.string).?, .obj = v };
}

fn table(a: std.mem.Allocator, cols: []const []const u8, rows: []const []const tf.Cell) !tf.Table {
    const cs = try a.alloc(tf.Column, cols.len);
    for (cols, 0..) |c, i| cs[i] = .{ .name = c };
    const rs = try a.alloc([]const tf.Cell, rows.len);
    for (rows, 0..) |r, i| rs[i] = try a.dupe(tf.Cell, r);
    return .{ .cols = cs, .rows = rs };
}

test "verdict: the worst check sets the headline and the list is ranked" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try widgetOf(a,
        \\{"type":"verdict","checks":[
        \\ {"label":"Cache hit","col":"cache","warn":97,"crit":90,"lower_is_worse":true,"unit":"%"},
        \\ {"label":"Replica lag","col":"lag","warn":5,"crit":30,"unit":"s","why":"w","check":"c"},
        \\ {"label":"Deadlocks","col":"dead","warn":1,"crit":5},
        \\ {"label":"XID age","col":"missing","warn":1,"crit":2}]}
    );
    const t = try table(a, &.{ "cache", "lag", "dead" }, &.{&.{ .{ .num = 95 }, .{ .num = 61 }, .{ .num = 0 } }});
    const v = try verdict(a, w, t);
    try testing.expectEqual(Sev.crit, v.sev);
    try testing.expectEqualStrings("CRITICAL", v.headline);
    try testing.expectEqual(@as(usize, 1), v.crit);
    try testing.expectEqual(@as(usize, 1), v.warn);
    try testing.expectEqual(@as(usize, 1), v.unknown);
    try testing.expectEqual(@as(usize, 1), v.ok);
    try testing.expectEqualStrings("Replica lag", v.issues[0].label);
    try testing.expectEqualStrings("61 s", v.issues[0].value_text);
    try testing.expectEqualStrings("warn at 5 · crit at 30", v.issues[0].threshold);
    try testing.expectEqualStrings("Cache hit", v.issues[1].label);
    try testing.expectEqualStrings("no data", v.issues[2].value_text);
    try testing.expectEqualStrings("Deadlocks", v.issues[3].label);
}

test "verdict: all quiet is healthy, all missing is no data" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try widgetOf(a, "{\"type\":\"verdict\",\"checks\":[{\"label\":\"Deadlocks\",\"col\":\"dead\",\"warn\":1,\"crit\":5}]}");
    const ok = try verdict(a, w, try table(a, &.{"dead"}, &.{&.{.{ .num = 0 }}}));
    try testing.expectEqualStrings("HEALTHY", ok.headline);
    const none = try verdict(a, w, try table(a, &.{"other"}, &.{&.{.{ .num = 0 }}}));
    try testing.expectEqualStrings("NO DATA", none.headline);
    try testing.expectEqual(Sev.none, none.sev);
}

test "graph: depth, layout and hit tests" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try widgetOf(a, "{\"type\":\"graph\",\"node\":\"pod\",\"parent\":\"from\",\"state\":\"state\",\"edge\":\"lag\",\"edge_state\":\"lag_state\"}");
    const s = tf.Cell{ .str = "primary" };
    _ = s;
    const t = try table(a, &.{ "pod", "from", "state", "lag", "lag_state" }, &.{
        &.{ .{ .str = "pg-2" }, .none, .{ .str = "ok" }, .none, .none },
        &.{ .{ .str = "pg-1" }, .{ .str = "pg-2" }, .{ .str = "ok" }, .{ .str = "0.4 s" }, .{ .str = "ok" } },
        &.{ .{ .str = "pg-10" }, .{ .str = "pg-2" }, .{ .str = "crit" }, .{ .str = "61 s" }, .{ .str = "crit" } },
        &.{ .{ .str = "orphan" }, .{ .str = "nobody" }, .none, .none, .none },
    });
    const g = try graph(a, w, t);
    try testing.expectEqual(@as(usize, 2), g.depths);
    try testing.expectEqual(@as(usize, 0), g.nodes[0].depth);
    try testing.expectEqual(@as(usize, 1), g.nodes[1].depth);
    try testing.expectEqual(@as(usize, 0), g.nodes[3].depth);
    try testing.expectEqual(@as(usize, 2), g.edges.len);
    try testing.expectEqual(Sev.crit, g.edges[1].sev);
    try testing.expectEqualStrings("61 s", g.edges[1].label);
    // Hit tests in a 400 x 200 drawing with 80 x 30 nodes.
    const n1 = g.nodes[1];
    try testing.expectEqual(@as(?usize, 1), nodeAt(g, 400, 200, 80, 30, n1.x * 400, n1.y * 200));
    try testing.expectEqual(@as(?usize, null), nodeAt(g, 400, 200, 80, 30, 399, 1));
    const mid_x = (g.nodes[0].x * 400 + 40 + g.nodes[2].x * 400 - 40) / 2;
    const mid_y = (g.nodes[0].y * 200 + g.nodes[2].y * 200) / 2;
    try testing.expectEqual(@as(?usize, 1), edgeAt(g, 400, 200, 80, mid_x, mid_y, 8));
    try testing.expectEqual(@as(?usize, null), edgeAt(g, 400, 200, 80, 390, 190, 8));
}

test "graph: node health and edge values come from numbers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try widgetOf(a,
        \\{"type":"graph","node":"pod","parent":"from","edge_value":"lag","edge_unit":"s","edge_warn":5,"edge_crit":30,
        \\ "health":[{"col":"cpu","warn":70,"crit":90},{"col":"up","warn":0.5,"crit":0.5,"lower_is_worse":true}]}
    );
    const t = try table(a, &.{ "pod", "from", "lag", "cpu", "up" }, &.{
        &.{ .{ .str = "p" }, .none, .none, .{ .num = 20 }, .{ .num = 1 } },
        &.{ .{ .str = "r1" }, .{ .str = "p" }, .{ .num = 0.4 }, .{ .num = 95 }, .{ .num = 1 } },
        &.{ .{ .str = "r2" }, .{ .str = "p" }, .{ .num = 12 }, .{ .num = 10 }, .{ .num = 0 } },
    });
    const g = try graph(a, w, t);
    try testing.expectEqual(Sev.ok, g.nodes[0].sev);
    try testing.expectEqual(Sev.crit, g.nodes[1].sev);
    try testing.expectEqual(Sev.crit, g.nodes[2].sev);
    try testing.expectEqualStrings("0.4 s", g.edges[0].label);
    try testing.expectEqual(Sev.ok, g.edges[0].sev);
    try testing.expectEqual(Sev.warn, g.edges[1].sev);
}
