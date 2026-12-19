//! What each widget shows, worked out from the rows the transform made: the text of a stat, the
//! points of a line, the cells of a grid. Pure, so it is tested; the page only draws it.
const std = @import("std");
const schema = @import("schema.zig");
const tf = @import("transform.zig");
const fmt = @import("fmt.zig");
const Value = std.json.Value;

pub const Sev = enum { none, ok, warn, crit };

pub const max_series = 6;
pub const heat_w = 60;
pub const heat_h = 12;

// ---------------------------------------------------------------- widget fields

fn field(w: schema.Widget, name: []const u8) ?Value {
    return w.obj.object.get(name);
}

pub fn fieldStr(w: schema.Widget, name: []const u8) []const u8 {
    const v = field(w, name) orelse return "";
    return if (v == .string) v.string else "";
}

pub fn fieldNum(w: schema.Widget, name: []const u8) ?f64 {
    const v = field(w, name) orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn fieldBool(w: schema.Widget, name: []const u8) bool {
    const v = field(w, name) orelse return false;
    return v == .bool and v.bool;
}

/// Why this widget cannot draw `t`: a column it names is missing. Null when it can.
pub fn checkColumns(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) ?[]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (w.kind.required()) |k| {
        if (w.kind == .text) break;
        names.append(a, k) catch return null;
    }
    if (fieldStr(w, "state").len > 0) names.append(a, "state") catch {};
    if (w.kind == .timeseries and fieldStr(w, "series").len > 0) names.append(a, "series") catch {};
    for (names.items) |k| {
        const col = fieldStr(w, k);
        if (col.len == 0) continue;
        if (t.col(col) == null) return missing(a, k, col, t);
    }
    if (w.kind == .table) if (field(w, "columns")) |cs| if (cs == .array) for (cs.array.items) |c| {
        if (c == .string and t.col(c.string) == null) return missing(a, "columns", c.string, t);
    };
    return null;
}

fn missing(a: std.mem.Allocator, key: []const u8, col: []const u8, t: tf.Table) []const u8 {
    var have: std.Io.Writer.Allocating = .init(a);
    for (t.cols, 0..) |c, i| have.writer.print("{s}{s}", .{ if (i > 0) ", " else "", c.name }) catch {};
    return std.fmt.allocPrint(a, "widget.{s}: column \"{s}\" is not in the rows. The rows have: {s}", .{ key, col, if (have.written().len == 0) "(no columns)" else have.written() }) catch "a column is missing";
}

// ---------------------------------------------------------------- severity

fn sevOfName(s: []const u8) Sev {
    if (std.mem.eql(u8, s, "crit")) return .crit;
    if (std.mem.eql(u8, s, "warn")) return .warn;
    return .ok;
}

/// The state of row `r`: from the widget's `state` column, else from `warn` / `crit` against
/// `value`, else none.
pub fn rowSev(w: schema.Widget, t: tf.Table, r: []const tf.Cell, value: ?f64) Sev {
    const sc = fieldStr(w, "state");
    if (sc.len > 0) if (t.col(sc)) |i| return switch (r[i]) {
        .str => |s| sevOfName(s),
        else => .ok,
    };
    const warn = fieldNum(w, "warn");
    const crit = fieldNum(w, "crit");
    if (warn == null and crit == null) return .none;
    return sevOfName(tf.stateOf(value, warn, crit, fieldBool(w, "lower_is_worse")));
}

// ---------------------------------------------------------------- stat, gauge

pub const Stat = struct {
    text: []const u8,
    unit: []const u8,
    sub: []const u8,
    sev: Sev,
    value: ?f64,
};

pub fn stat(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Stat {
    const ci = t.col(fieldStr(w, "value")).?;
    var out: Stat = .{ .text = "–", .unit = "", .sub = fieldStr(w, "sub"), .sev = .none, .value = null };
    out.unit = if (fieldStr(w, "unit").len > 0) fieldStr(w, "unit") else t.cols[ci].unit;
    if (t.rows.len == 0) return out;
    const cell = t.rows[0][ci];
    out.value = cell.asNum();
    out.text = try cellText(a, cell, if (fieldNum(w, "decimals")) |d| @intFromFloat(@max(0, @min(6, d))) else null, true);
    out.sev = rowSev(w, t, t.rows[0], out.value);
    return out;
}

/// A cell as text. Numbers: `decimals` when given, else enough for about three digits.
pub fn cellText(a: std.mem.Allocator, c: tf.Cell, decimals: ?u8, compact: bool) ![]const u8 {
    switch (c) {
        .none => return "–",
        .str => |s| return s,
        .num => |n| {
            var buf: [64]u8 = undefined;
            const s = if (decimals) |d| fmt.number(&buf, n, d, compact) else if (compact) fmt.auto(&buf, n) else fmt.number(&buf, n, fmt.decimalsFor(n), false);
            return a.dupe(u8, s);
        },
    }
}

pub const Gauge = struct { frac: f32, text: []const u8, unit: []const u8, sev: Sev, max: f64 };

pub fn gauge(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Gauge {
    const ci = t.col(fieldStr(w, "value")).?;
    const max = fieldNum(w, "max") orelse 100;
    var g: Gauge = .{ .frac = 0, .text = "–", .unit = if (fieldStr(w, "unit").len > 0) fieldStr(w, "unit") else t.cols[ci].unit, .sev = .none, .max = max };
    if (t.rows.len == 0) return g;
    const v = t.rows[0][ci].asNum() orelse return g;
    g.frac = @floatCast(std.math.clamp(if (max > 0) v / max else 0, 0, 1));
    g.text = try cellText(a, t.rows[0][ci], null, true);
    g.sev = rowSev(w, t, t.rows[0], v);
    return g;
}

// ---------------------------------------------------------------- bars, top list, grid

pub const Item = struct { label: []const u8, text: []const u8, value: f64, frac: f32, sev: Sev };

/// One item per row, in order, at most `n` (the widget's `n` or `default_n`). `frac` is the value
/// against the largest value.
pub fn items(a: std.mem.Allocator, w: schema.Widget, t: tf.Table, default_n: usize) ![]Item {
    const li = t.col(fieldStr(w, "label")).?;
    const vi = t.col(fieldStr(w, "value")).?;
    const n: usize = if (fieldNum(w, "n")) |x| @intFromFloat(@max(1, @min(1000, x))) else default_n;
    const count = @min(n, t.rows.len);
    const out = try a.alloc(Item, count);
    var max: f64 = 0;
    for (t.rows[0..count]) |r| max = @max(max, r[vi].asNum() orelse 0);
    const unit = if (fieldStr(w, "unit").len > 0) fieldStr(w, "unit") else t.cols[vi].unit;
    for (t.rows[0..count], 0..) |r, i| {
        const v = r[vi].asNum() orelse 0;
        const num = try cellText(a, r[vi], null, true);
        out[i] = .{
            .label = try cellText(a, r[li], null, false),
            .text = if (unit.len > 0) try std.fmt.allocPrint(a, "{s}{s}{s}", .{ num, if (unit[0] == '%' or unit[0] == '/') "" else " ", unit }) else num,
            .value = v,
            .frac = @floatCast(if (max > 0) @max(0, v) / max else 0),
            .sev = rowSev(w, t, r, v),
        };
    }
    return out;
}

// ---------------------------------------------------------------- table

pub const TableView = struct {
    cols: []const []const u8,
    /// Per column: right-aligned (numbers).
    numeric: []const bool,
    rows: []const []const []const u8,
    sev: []const Sev,
};

pub fn table(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !TableView {
    var idx: std.ArrayList(usize) = .empty;
    if (field(w, "columns")) |cs| if (cs == .array and cs.array.items.len > 0) {
        for (cs.array.items) |c| if (c == .string) if (t.col(c.string)) |i| try idx.append(a, i);
    };
    if (idx.items.len == 0) {
        const sc = fieldStr(w, "state");
        for (t.cols, 0..) |c, i| if (!(sc.len > 0 and std.mem.eql(u8, c.name, sc))) try idx.append(a, i);
    }
    const n: usize = if (fieldNum(w, "n")) |x| @intFromFloat(@max(1, @min(1000, x))) else 50;
    const count = @min(n, t.rows.len);
    const names = try a.alloc([]const u8, idx.items.len);
    const numeric = try a.alloc(bool, idx.items.len);
    for (idx.items, 0..) |ci, k| {
        names[k] = if (t.cols[ci].unit.len > 0) try std.fmt.allocPrint(a, "{s} ({s})", .{ t.cols[ci].name, t.cols[ci].unit }) else t.cols[ci].name;
        numeric[k] = count > 0 and t.rows[0][ci] == .num;
    }
    const rows = try a.alloc([]const []const u8, count);
    const sev = try a.alloc(Sev, count);
    for (t.rows[0..count], 0..) |r, ri| {
        const cells = try a.alloc([]const u8, idx.items.len);
        for (idx.items, 0..) |ci, k| cells[k] = try cellText(a, r[ci], null, false);
        rows[ri] = cells;
        sev[ri] = rowSev(w, t, r, null);
    }
    return .{ .cols = names, .numeric = numeric, .rows = rows, .sev = sev };
}

// ---------------------------------------------------------------- time series

pub const Point = struct { x: f64, y: f64 };

pub const Line = struct { name: []const u8, points: []const Point, last: f64 };

pub const Chart = struct {
    lines: []const Line,
    x_min: f64,
    x_max: f64,
    y_max: f64,
    /// More series than `max_series` were in the rows.
    more: usize,
    unit: []const u8,
};

pub fn chart(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Chart {
    const xi = t.col(fieldStr(w, "x")).?;
    const yi = t.col(fieldStr(w, "y")).?;
    const si: ?usize = if (fieldStr(w, "series").len > 0) t.col(fieldStr(w, "series")) else null;
    var names: std.ArrayList([]const u8) = .empty;
    var pts: std.ArrayList(std.ArrayList(Point)) = .empty;
    for (t.rows) |r| {
        const x = r[xi].asNum() orelse continue;
        const y = r[yi].asNum() orelse continue;
        const name: []const u8 = if (si) |s| (try cellText(a, r[s], null, false)) else "";
        var at: ?usize = null;
        for (names.items, 0..) |nm, k| if (std.mem.eql(u8, nm, name)) {
            at = k;
            break;
        };
        if (at == null) {
            at = names.items.len;
            try names.append(a, name);
            try pts.append(a, .empty);
        }
        try pts.items[at.?].append(a, .{ .x = x, .y = y });
    }
    var lines = try a.alloc(Line, names.items.len);
    var ymax: f64 = 0;
    var xmin: f64 = std.math.inf(f64);
    var xmax: f64 = -std.math.inf(f64);
    for (names.items, 0..) |nm, k| {
        const p = pts.items[k].items;
        std.mem.sort(Point, p, {}, struct {
            fn lt(_: void, l: Point, r: Point) bool {
                return l.x < r.x;
            }
        }.lt);
        lines[k] = .{ .name = nm, .points = p, .last = p[p.len - 1].y };
    }
    // The six with the highest last value stay: the others would be a tangle.
    std.mem.sort(Line, lines, {}, struct {
        fn gt(_: void, l: Line, r: Line) bool {
            return l.last > r.last;
        }
    }.gt);
    const keep = @min(lines.len, max_series);
    for (lines[0..keep]) |l| for (l.points) |p| {
        ymax = @max(ymax, p.y);
        xmin = @min(xmin, p.x);
        xmax = @max(xmax, p.x);
    };
    if (fieldNum(w, "threshold")) |th| ymax = @max(ymax, th);
    if (keep == 0) {
        xmin = 0;
        xmax = 1;
    }
    return .{
        .lines = lines[0..keep],
        .x_min = xmin,
        .x_max = if (xmax > xmin) xmax else xmin + 1,
        .y_max = if (ymax > 0) ymax else 1,
        .more = lines.len - keep,
        .unit = if (fieldStr(w, "unit").len > 0) fieldStr(w, "unit") else t.cols[yi].unit,
    };
}

// ---------------------------------------------------------------- heat map

pub const Heat = struct {
    w: usize,
    h: usize,
    /// Row-major, 0 to 1; NaN where the table had no cell.
    cells: []const f32,
    x_labels: []const []const u8,
    y_labels: []const []const u8,
    max: f64,
};

pub fn heat(a: std.mem.Allocator, w: schema.Widget, t: tf.Table) !Heat {
    const xi = t.col(fieldStr(w, "x")).?;
    const yi = t.col(fieldStr(w, "y")).?;
    const vi = t.col(fieldStr(w, "value")).?;
    var xs: std.ArrayList(tf.Cell) = .empty;
    var ys: std.ArrayList(tf.Cell) = .empty;
    for (t.rows) |r| {
        try addDistinct(a, &xs, r[xi]);
        try addDistinct(a, &ys, r[yi]);
    }
    std.mem.sort(tf.Cell, xs.items, {}, struct {
        fn lt(_: void, l: tf.Cell, r: tf.Cell) bool {
            return tf.cmpCell(l, r) == .lt;
        }
    }.lt);
    std.mem.sort(tf.Cell, ys.items, {}, struct {
        fn lt(_: void, l: tf.Cell, r: tf.Cell) bool {
            return tf.cmpCell(l, r) == .lt;
        }
    }.lt);
    // The newest columns and the first rows fit the grid; the rest is cut.
    const x0 = if (xs.items.len > heat_w) xs.items.len - heat_w else 0;
    const xv = xs.items[x0..];
    const yv = ys.items[0..@min(ys.items.len, heat_h)];
    const cells = try a.alloc(f32, xv.len * yv.len);
    @memset(cells, std.math.nan(f32));
    var max: f64 = 0;
    for (t.rows) |r| max = @max(max, r[vi].asNum() orelse 0);
    for (t.rows) |r| {
        const v = r[vi].asNum() orelse continue;
        const cx = indexOf(xv, r[xi]) orelse continue;
        const cy = indexOf(yv, r[yi]) orelse continue;
        cells[cy * xv.len + cx] = @floatCast(if (max > 0) @max(0, v) / max else 0);
    }
    const xl = try a.alloc([]const u8, xv.len);
    for (xv, 0..) |c, i| xl[i] = try cellText(a, c, null, false);
    const yl = try a.alloc([]const u8, yv.len);
    for (yv, 0..) |c, i| yl[i] = try cellText(a, c, null, false);
    return .{ .w = xv.len, .h = yv.len, .cells = cells, .x_labels = xl, .y_labels = yl, .max = max };
}

fn addDistinct(a: std.mem.Allocator, list: *std.ArrayList(tf.Cell), c: tf.Cell) !void {
    if (indexOf(list.items, c) == null) try list.append(a, c);
}

fn indexOf(list: []const tf.Cell, c: tf.Cell) ?usize {
    for (list, 0..) |x, i| if (tf.cmpCell(x, c) == .eq) return i;
    return null;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

const fx_logs_ts = @embedFile("fixtures/logs_timeseries.json");
const fx_logs_scalar = @embedFile("fixtures/logs_scalar.json");

fn widgetOf(a: std.mem.Allocator, json: []const u8) !schema.Widget {
    const v = try std.json.parseFromSliceLeaky(Value, a, json, .{});
    return .{ .kind = std.meta.stringToEnum(schema.WidgetKind, v.object.get("type").?.string).?, .obj = v };
}

fn tableOf(a: std.mem.Allocator, cols: []const []const u8, rows: []const []const tf.Cell) !tf.Table {
    const cs = try a.alloc(tf.Column, cols.len);
    for (cols, 0..) |c, i| cs[i] = .{ .name = c };
    return .{ .cols = cs, .rows = rows };
}

test "a stat reads its first row, colors by warn and crit, and keeps the column's unit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const tf.Cell{&.{.{ .num = 412.3 }}};
    var t = try tableOf(a, &.{"p99"}, &rows);
    const cols = try a.dupe(tf.Column, t.cols);
    cols[0].unit = "ms";
    t.cols = cols;
    const w = try widgetOf(a, "{\"type\":\"stat\",\"value\":\"p99\",\"warn\":300,\"crit\":1000,\"sub\":\"above target\"}");
    const s = try stat(a, w, t);
    try testing.expectEqualStrings("412", s.text);
    try testing.expectEqualStrings("ms", s.unit);
    try testing.expectEqual(Sev.warn, s.sev);
    try testing.expectEqualStrings("above target", s.sub);
    const low = try widgetOf(a, "{\"type\":\"stat\",\"value\":\"p99\",\"warn\":500,\"lower_is_worse\":true,\"decimals\":1}");
    const s2 = try stat(a, low, t);
    try testing.expectEqualStrings("412.3", s2.text);
    try testing.expectEqual(Sev.warn, s2.sev);
    const none = try widgetOf(a, "{\"type\":\"stat\",\"value\":\"p99\"}");
    try testing.expectEqual(Sev.none, (try stat(a, none, t)).sev);
    // No rows is a dash, not a crash.
    const empty = try tableOf(a, &.{"p99"}, &.{});
    try testing.expectEqualStrings("–", (try stat(a, w, empty)).text);
}

test "the widget's columns are checked against the rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try tableOf(a, &.{ "service", "errors" }, &.{});
    const ok = try widgetOf(a, "{\"type\":\"bar\",\"label\":\"service\",\"value\":\"errors\"}");
    try testing.expect(checkColumns(a, ok, t) == null);
    const bad = try widgetOf(a, "{\"type\":\"bar\",\"label\":\"svc\",\"value\":\"errors\"}");
    const why = checkColumns(a, bad, t).?;
    try testing.expect(std.mem.indexOf(u8, why, "column \"svc\" is not in the rows. The rows have: service, errors") != null);
    const st = try widgetOf(a, "{\"type\":\"bar\",\"label\":\"service\",\"value\":\"errors\",\"state\":\"state\"}");
    try testing.expect(checkColumns(a, st, t) != null);
    const tb = try widgetOf(a, "{\"type\":\"table\",\"columns\":[\"service\",\"nope\"]}");
    try testing.expect(std.mem.indexOf(u8, checkColumns(a, tb, t).?, "\"nope\"") != null);
    const txt = try widgetOf(a, "{\"type\":\"text\",\"text\":\"hi\"}");
    try testing.expect(checkColumns(a, txt, t) == null);
}

test "bars scale to the largest value and take their state from a column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const tf.Cell{
        &.{ .{ .str = "payments-worker" }, .{ .num = 22 }, .{ .str = "crit" } },
        &.{ .{ .str = "checkout" }, .{ .num = 11 }, .{ .str = "warn" } },
        &.{ .{ .str = "search" }, .{ .num = 1 }, .{ .str = "ok" } },
    };
    const t = try tableOf(a, &.{ "service", "errors", "state" }, &rows);
    const w = try widgetOf(a, "{\"type\":\"bar\",\"label\":\"service\",\"value\":\"errors\",\"state\":\"state\",\"n\":2}");
    const out = try items(a, w, t, 10);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqual(@as(f32, 1), out[0].frac);
    try testing.expectEqual(@as(f32, 0.5), out[1].frac);
    try testing.expectEqual(Sev.crit, out[0].sev);
    try testing.expectEqual(Sev.warn, out[1].sev);
    try testing.expectEqualStrings("22", out[0].text);
}

test "a chart sorts its points, splits lines and keeps the six highest" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows: std.ArrayList([]const tf.Cell) = .empty;
    // Points arrive newest first, as SigNoz sometimes sends them.
    for (0..8) |s| for (0..3) |i| {
        const cells = try a.alloc(tf.Cell, 3);
        cells[0] = .{ .str = try std.fmt.allocPrint(a, "svc{d}", .{s}) };
        cells[1] = .{ .num = @floatFromInt((3 - i) * 1000) };
        cells[2] = .{ .num = @floatFromInt(s * 10 + (3 - i)) };
        try rows.append(a, cells);
    };
    const t = try tableOf(a, &.{ "service", "t", "v" }, rows.items);
    const w = try widgetOf(a, "{\"type\":\"timeseries\",\"x\":\"t\",\"y\":\"v\",\"series\":\"service\",\"threshold\":500}");
    const c = try chart(a, w, t);
    try testing.expectEqual(@as(usize, max_series), c.lines.len);
    try testing.expectEqual(@as(usize, 2), c.more);
    try testing.expectEqualStrings("svc7", c.lines[0].name);
    try testing.expectEqual(@as(f64, 1000), c.lines[0].points[0].x);
    try testing.expectEqual(@as(f64, 3000), c.lines[0].points[2].x);
    try testing.expectEqual(@as(f64, 1000), c.x_min);
    try testing.expectEqual(@as(f64, 500), c.y_max);
    // Rows without a number are skipped; no rows is an empty chart.
    const none = try chart(a, w, try tableOf(a, &.{ "service", "t", "v" }, &.{}));
    try testing.expectEqual(@as(usize, 0), none.lines.len);
}

test "a table picks its columns and colors rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const tf.Cell{
        &.{ .{ .str = "POST /charge" }, .{ .num = 890 }, .{ .str = "crit" } },
        &.{ .{ .str = "GET /cart" }, .{ .num = 31 }, .{ .str = "ok" } },
    };
    const t = try tableOf(a, &.{ "route", "ms", "state" }, &rows);
    const w = try widgetOf(a, "{\"type\":\"table\",\"state\":\"state\"}");
    const v = try table(a, w, t);
    try testing.expectEqual(@as(usize, 2), v.cols.len); // the state column is not shown
    try testing.expectEqualStrings("890", v.rows[0][1]);
    try testing.expect(v.numeric[1] and !v.numeric[0]);
    try testing.expectEqual(Sev.crit, v.sev[0]);
    const cols = try widgetOf(a, "{\"type\":\"table\",\"columns\":[\"ms\",\"route\"],\"n\":1}");
    const v2 = try table(a, cols, t);
    try testing.expectEqualStrings("ms", v2.cols[0]);
    try testing.expectEqual(@as(usize, 1), v2.rows.len);
}

test "a gauge is a fraction of its max" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const tf.Cell{&.{.{ .num = 78 }}};
    const t = try tableOf(a, &.{"cpu"}, &rows);
    const w = try widgetOf(a, "{\"type\":\"gauge\",\"value\":\"cpu\",\"warn\":75,\"crit\":90}");
    const g = try gauge(a, w, t);
    try testing.expectApproxEqAbs(@as(f32, 0.78), g.frac, 1e-6);
    try testing.expectEqual(Sev.warn, g.sev);
    try testing.expectEqualStrings("78", g.text);
}

test "a heat map has one cell per x and y, newest columns kept" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows: std.ArrayList([]const tf.Cell) = .empty;
    for (0..heat_w + 6) |x| for (0..2) |y| {
        const cells = try a.alloc(tf.Cell, 3);
        cells[0] = .{ .num = @floatFromInt(x) };
        cells[1] = .{ .str = if (y == 0) "fast" else "slow" };
        cells[2] = .{ .num = @floatFromInt(if (y == 0) 10 else x) };
        try rows.append(a, cells);
    };
    const t = try tableOf(a, &.{ "t", "bucket", "n" }, rows.items);
    const w = try widgetOf(a, "{\"type\":\"heatmap\",\"x\":\"t\",\"y\":\"bucket\",\"value\":\"n\"}");
    const h = try heat(a, w, t);
    try testing.expectEqual(@as(usize, heat_w), h.w);
    try testing.expectEqual(@as(usize, 2), h.h);
    try testing.expectEqualStrings("6", h.x_labels[0]);
    try testing.expectEqualStrings("fast", h.y_labels[0]);
    try testing.expectEqual(@as(f32, 1), h.cells[heat_w - 1 + heat_w]);
    try testing.expectApproxEqAbs(@as(f32, 10.0 / @as(f32, heat_w + 5)), h.cells[0], 1e-6);
}

test "the fixture answers become widget rows end to end" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const resp = try std.json.parseFromSliceLeaky(Value, a, fx_logs_scalar, .{});
    const steps_v = try std.json.parseFromSliceLeaky(Value, a, "[{\"op\":\"select\",\"path\":\"data.data.results[0].data\"},{\"op\":\"map\",\"fields\":{\"service\":\"[0]\",\"errors\":\"[1]\"}},{\"op\":\"state\",\"col\":\"errors\",\"warn\":10,\"crit\":50}]", .{});
    const steps = try a.alloc(schema.Step, steps_v.array.items.len);
    for (steps_v.array.items, 0..) |x, i| steps[i] = .{ .op = std.meta.stringToEnum(schema.Op, x.object.get("op").?.string).?, .args = x };
    var traces: std.ArrayList(tf.Trace) = .empty;
    var fail: tf.Failure = .{};
    const t = try tf.run(a, resp, steps, .{}, &traces, &fail);
    const w = try widgetOf(a, "{\"type\":\"bar\",\"label\":\"service\",\"value\":\"errors\",\"state\":\"state\"}");
    try testing.expect(checkColumns(a, w, t) == null);
    const out = try items(a, w, t, 10);
    try testing.expectEqualStrings("payments-api", out[0].label);
    try testing.expectEqual(Sev.crit, out[0].sev);
    try testing.expectEqual(Sev.warn, out[1].sev);
    try testing.expectEqual(Sev.ok, out[2].sev);
    _ = fx_logs_ts;
}
