//! A dashboard file (`<name>.dashboard.json`, schema `kuberdev-dashboard/1`): what it may hold
//! and the checks a file passes before Kuberdev draws it. Pure: no UI, no network. The format is
//! documented for agents in docs/dashboards/AGENTS.md; keep the two in step.
//!
//! A bad file never reaches the screen half-read. A problem in the file as a whole (not JSON, a
//! wrong schema) rejects the file with a line and column; a problem in one panel marks only that
//! panel, so the rest of the dashboard still draws.
const std = @import("std");
const Value = std.json.Value;

pub const schema_id = "kuberdev-dashboard/1";
pub const file_suffix = ".dashboard.json";

pub const limits = struct {
    pub const file_bytes = 256 * 1024;
    pub const panels = 40;
    pub const steps = 20;
    /// Builder queries in one panel's request (was 4; a diagnosis panel reads many metrics).
    pub const queries = 24;
    pub const rows = 5000;
    pub const response_bytes = 8 * 1024 * 1024;
    pub const dashboards = 64;
    pub const refresh_min_s = 15;
    pub const title = 80;
};

pub const Range = enum {
    m15,
    h1,
    h6,
    h24,
    d7,

    pub const all = std.meta.tags(Range);

    pub fn label(r: Range) []const u8 {
        return switch (r) {
            .m15 => "15m",
            .h1 => "1h",
            .h6 => "6h",
            .h24 => "24h",
            .d7 => "7d",
        };
    }

    pub fn seconds(r: Range) u32 {
        return switch (r) {
            .m15 => 15 * 60,
            .h1 => 3600,
            .h6 => 6 * 3600,
            .h24 => 24 * 3600,
            .d7 => 7 * 24 * 3600,
        };
    }

    pub fn parse(text: []const u8) ?Range {
        for (all) |r| if (std.mem.eql(u8, r.label(), text)) return r;
        return null;
    }
};

pub const Refresh = enum {
    off,
    s15,
    s30,
    m1,
    m5,

    pub const all = std.meta.tags(Refresh);

    pub fn label(r: Refresh) []const u8 {
        return switch (r) {
            .off => "off",
            .s15 => "15s",
            .s30 => "30s",
            .m1 => "1m",
            .m5 => "5m",
        };
    }

    pub fn seconds(r: Refresh) u32 {
        return switch (r) {
            .off => 0,
            .s15 => 15,
            .s30 => 30,
            .m1 => 60,
            .m5 => 300,
        };
    }

    pub fn parse(text: []const u8) ?Refresh {
        for (all) |r| if (std.mem.eql(u8, r.label(), text)) return r;
        return null;
    }
};

pub const WidgetKind = enum {
    stat,
    timeseries,
    bar,
    table,
    statusgrid,
    gauge,
    heatmap,
    toplist,
    text,
    // Added in the combined branch: see docs/dashboards/AGENTS.md "Diagnosis widgets".
    verdict,
    graph,

    pub const all = std.meta.tags(WidgetKind);

    /// The fields a widget must name, as columns of the table the transform ends with.
    pub fn required(k: WidgetKind) []const []const u8 {
        return switch (k) {
            .stat => &.{"value"},
            .timeseries => &.{ "x", "y" },
            .bar => &.{ "label", "value" },
            .table => &.{},
            .statusgrid => &.{ "label", "value" },
            .gauge => &.{"value"},
            .heatmap => &.{ "x", "y", "value" },
            .toplist => &.{ "label", "value" },
            .text => &.{"text"},
            .verdict => &.{},
            .graph => &.{"node"},
        };
    }

    /// The other fields it reads, all optional.
    pub fn optional(k: WidgetKind) []const []const u8 {
        return switch (k) {
            .stat => &.{ "unit", "sub", "warn", "crit", "state", "decimals", "lower_is_worse" },
            .timeseries => &.{ "series", "unit", "threshold" },
            .bar => &.{ "unit", "warn", "crit", "state", "n" },
            .table => &.{ "columns", "n", "state" },
            .statusgrid => &.{ "state", "warn", "crit", "unit", "n" },
            .gauge => &.{ "max", "unit", "warn", "crit" },
            .heatmap => &.{"unit"},
            .toplist => &.{ "unit", "n", "warn", "crit", "state" },
            .text => &.{},
            .verdict => &.{ "checks", "title", "n" },
            .graph => &.{ "parent", "state", "sub", "edge", "edge_state", "edge_value", "edge_unit", "edge_warn", "edge_crit", "edge_lower_is_worse", "health", "value", "unit", "n" },
        };
    }
};

pub const Op = enum { select, map, filter, group, sum, rate, compute, sort, top, unit, state, join, append, parent };

pub const Step = struct {
    op: Op,
    args: Value, // the step's object
};

pub const Grid = struct { x: u8 = 0, y: u16 = 0, w: u8 = 6, h: u8 = 3 };

pub const Widget = struct {
    kind: WidgetKind,
    obj: Value,
};

pub const Panel = struct {
    id: []const u8,
    title: []const u8,
    grid: Grid,
    query: ?Value,
    steps: []const Step,
    widget: Widget,
    /// The panel as written (an object), for "View JSON" and "Copy for agent".
    json: Value,
    /// Why this panel cannot run, in a sentence naming the field; null when it is fine.
    problem: ?[]const u8 = null,
    /// Changes when the panel's query, transform or widget change: results are kept across a
    /// reload only when it is the same.
    sig: u64 = 0,
};

pub const Dashboard = struct {
    /// The file's name without `.dashboard.json`.
    name: []const u8,
    title: []const u8,
    description: []const u8,
    refresh: Refresh,
    range: Range,
    panels: []const Panel,
};

pub const FileError = struct {
    msg: []const u8,
    line: u64 = 0,
    col: u64 = 0,
};

pub const Parsed = union(enum) {
    ok: Dashboard,
    err: FileError,
};

/// The dashboard's name for a file name, or null when it is not a dashboard file. Names are
/// letters, digits, `-`, `_` and `.`, never starting with a dot.
pub fn nameOf(file: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, file, file_suffix)) return null;
    const stem = file[0 .. file.len - file_suffix.len];
    if (stem.len == 0 or stem[0] == '.' or stem.len > 80) return null;
    for (stem) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.')) return null;
    return stem;
}

/// Reads one dashboard file. Everything it returns lives in `a` (an arena the caller owns).
pub fn parse(a: std.mem.Allocator, name: []const u8, bytes: []const u8) Parsed {
    if (bytes.len > limits.file_bytes) return fail(a, "the file is larger than {d} KB", .{limits.file_bytes / 1024});
    var diag: std.json.Diagnostics = .{};
    var scanner = std.json.Scanner.initCompleteInput(a, bytes);
    scanner.enableDiagnostics(&diag);
    const root = std.json.parseFromTokenSourceLeaky(Value, a, &scanner, .{}) catch |e| {
        return .{ .err = .{ .msg = std.fmt.allocPrint(a, "not valid JSON ({s})", .{@errorName(e)}) catch "not valid JSON", .line = diag.getLine(), .col = diag.getColumn() } };
    };
    if (root != .object) return fail(a, "the file must hold one JSON object", .{});
    const obj = root.object;
    const sch = str(obj, "schema") orelse return fail(a, "\"schema\" is missing: it must be \"{s}\"", .{schema_id});
    if (!std.mem.eql(u8, sch, schema_id)) return fail(a, "\"schema\" is \"{s}\": this Kuberdev reads \"{s}\"", .{ sch, schema_id });
    const title = str(obj, "title") orelse return fail(a, "\"title\" is missing", .{});
    if (title.len == 0 or title.len > limits.title) return fail(a, "\"title\" must be 1 to {d} characters", .{limits.title});
    var refresh: Refresh = .off;
    if (obj.get("refresh")) |v| {
        refresh = (if (v == .string) Refresh.parse(v.string) else null) orelse
            return fail(a, "\"refresh\" must be one of off, 15s, 30s, 1m, 5m (nothing faster than {d} s)", .{limits.refresh_min_s});
    }
    var range: Range = .h1;
    if (obj.get("range")) |v| {
        range = (if (v == .string) Range.parse(v.string) else null) orelse
            return fail(a, "\"range\" must be one of 15m, 1h, 6h, 24h, 7d", .{});
    }
    const pv = obj.get("panels") orelse return fail(a, "\"panels\" is missing: it is a list of panels", .{});
    if (pv != .array) return fail(a, "\"panels\" must be a list", .{});
    if (pv.array.items.len == 0) return fail(a, "\"panels\" is empty: add at least one panel", .{});
    if (pv.array.items.len > limits.panels) return fail(a, "\"panels\" has {d} panels: the most is {d}", .{ pv.array.items.len, limits.panels });
    const panels = a.alloc(Panel, pv.array.items.len) catch return fail(a, "out of memory", .{});
    var cursor: Cursor = .{};
    for (pv.array.items, 0..) |p, i| panels[i] = panel(a, p, i, &cursor);
    markOverlaps(a, panels);
    return .{ .ok = .{
        .name = name,
        .title = title,
        .description = str(obj, "description") orelse "",
        .refresh = refresh,
        .range = range,
        .panels = panels,
    } };
}

fn fail(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) Parsed {
    return .{ .err = .{ .msg = std.fmt.allocPrint(a, fmt, args) catch "invalid dashboard" } };
}

fn str(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

/// The state a panel's checks share: where we are, and why a check failed.
const Ctx = struct {
    a: std.mem.Allocator,
    index: usize,
    why: []const u8 = "",

    fn no(c: *Ctx, comptime fmt: []const u8, args: anytype) error{Bad} {
        const head = std.fmt.allocPrint(c.a, "panels[{d}]", .{c.index}) catch "panel";
        const tail = std.fmt.allocPrint(c.a, fmt, args) catch "invalid";
        c.why = std.fmt.allocPrint(c.a, "{s}{s}", .{ head, tail }) catch tail;
        return error.Bad;
    }
};

/// Where the next panel without a grid goes: left to right, then the next row.
const Cursor = struct { x: u32 = 0, y: u32 = 0, row_h: u32 = 0 };

fn panel(a: std.mem.Allocator, v: Value, index: usize, cur: *Cursor) Panel {
    var p: Panel = .{
        .id = std.fmt.allocPrint(a, "p{d}", .{index + 1}) catch "p",
        .title = "(panel)",
        .grid = .{},
        .query = null,
        .steps = &.{},
        .widget = .{ .kind = .text, .obj = .null },
        .json = v,
    };
    var c: Ctx = .{ .a = a, .index = index };
    check(&c, &p, v, cur) catch {
        p.problem = c.why;
        return p;
    };
    p.sig = signature(a, v);
    return p;
}

fn check(c: *Ctx, p: *Panel, v: Value, cur: *Cursor) error{Bad}!void {
    if (v != .object) return c.no(" must be an object", .{});
    const o = v.object;
    if (str(o, "id")) |id| p.id = id;
    if (str(o, "title")) |t| p.title = t;
    p.grid = try gridOf(c, o.get("grid"), cur);
    const t = str(o, "title") orelse return c.no(": \"title\" is missing", .{});
    if (t.len == 0 or t.len > limits.title) return c.no(".title must be 1 to {d} characters", .{limits.title});
    try unknownKeys(c, "", o, &.{ "id", "title", "grid", "query", "transform", "widget" });
    const wv = o.get("widget") orelse return c.no(": \"widget\" is missing", .{});
    p.widget = try widgetOf(c, wv);
    if (p.widget.kind == .text) return;
    const q = o.get("query") orelse return c.no(": \"query\" is missing", .{});
    try queryShape(c, q);
    p.query = q;
    if (o.get("transform")) |tv| p.steps = try stepsOf(c, tv);
}

fn unknownKeys(c: *Ctx, at: []const u8, o: std.json.ObjectMap, known: []const []const u8) error{Bad}!void {
    var it = o.iterator();
    next: while (it.next()) |e| {
        for (known) |k| if (std.mem.eql(u8, k, e.key_ptr.*)) continue :next;
        var list: std.Io.Writer.Allocating = .init(c.a);
        for (known, 0..) |k, i| list.writer.print("{s}{s}", .{ if (i > 0) ", " else "", k }) catch {};
        return c.no("{s}: unknown field \"{s}\". It takes: {s}", .{ at, e.key_ptr.*, list.written() });
    }
}

fn gridOf(c: *Ctx, v: ?Value, cur: *Cursor) error{Bad}!Grid {
    var g: Grid = .{};
    var explicit = false;
    if (v) |gv| {
        if (gv != .object) return c.no(".grid must be an object like {{\"x\":0,\"y\":0,\"w\":6,\"h\":3}}", .{});
        const o = gv.object;
        try unknownKeys(c, ".grid", o, &.{ "x", "y", "w", "h" });
        if (o.get("w")) |w| g.w = try small(c, "w", w, 1, 12);
        if (o.get("h")) |h| g.h = try small(c, "h", h, 1, 8);
        if (o.get("x")) |x| {
            g.x = try small(c, "x", x, 0, 11);
            explicit = true;
        }
        if (o.get("y")) |y| {
            g.y = @intCast(try small(c, "y", y, 0, 200));
            explicit = true;
        }
        if (@as(u32, g.x) + g.w > 12) return c.no(".grid: x + w is {d}; the grid is 12 columns wide", .{@as(u32, g.x) + g.w});
    }
    if (explicit) {
        // Later panels without a grid continue below this one.
        cur.x = 0;
        cur.y = @max(cur.y, @as(u32, g.y) + g.h);
        cur.row_h = 0;
        return g;
    }
    if (cur.x + g.w > 12) {
        cur.y += cur.row_h;
        cur.x = 0;
        cur.row_h = 0;
    }
    g.x = @intCast(cur.x);
    g.y = @intCast(@min(cur.y, 200));
    cur.x += g.w;
    cur.row_h = @max(cur.row_h, g.h);
    return g;
}

fn small(c: *Ctx, name: []const u8, v: Value, lo: u8, hi: u8) error{Bad}!u8 {
    if (v != .integer or v.integer < lo or v.integer > hi) return c.no(".grid.{s} must be a whole number from {d} to {d}", .{ name, lo, hi });
    return @intCast(v.integer);
}

/// Panels whose grids cross are an error in the later one: rows are drawn one after the other and
/// an overlap would hide a panel.
fn markOverlaps(a: std.mem.Allocator, panels: []Panel) void {
    for (panels, 0..) |*p, i| {
        if (p.problem != null) continue;
        for (panels[0..i]) |q| {
            if (q.problem != null) continue;
            const ax = @as(u32, p.grid.x);
            const bx = @as(u32, q.grid.x);
            const cross_x = ax < bx + q.grid.w and bx < ax + p.grid.w;
            const cross_y = p.grid.y < q.grid.y + q.grid.h and q.grid.y < p.grid.y + p.grid.h;
            if (cross_x and cross_y) {
                p.problem = std.fmt.allocPrint(a, "grid overlaps \"{s}\". Panels that start on the same y make one row: give them the same h, and start the next row at y + h", .{q.title}) catch "grid overlap";
                break;
            }
            if (p.grid.y == q.grid.y and p.grid.h != q.grid.h) {
                p.problem = std.fmt.allocPrint(a, "grid: starts on the same y as \"{s}\" but has another h ({d} and {d}); panels in one row need the same h", .{ q.title, p.grid.h, q.grid.h }) catch "grid height";
                break;
            }
        }
    }
}

fn isNum(v: Value) bool {
    return v == .integer or v == .float;
}

fn widgetOf(c: *Ctx, v: Value) error{Bad}!Widget {
    if (v != .object) return c.no(".widget must be an object with a \"type\"", .{});
    const o = v.object;
    const tname = str(o, "type") orelse return c.no(".widget.type is missing: one of stat, timeseries, bar, table, statusgrid, gauge, heatmap, toplist, text, verdict, graph", .{});
    const kind = std.meta.stringToEnum(WidgetKind, tname) orelse
        return c.no(".widget.type \"{s}\" is not a widget: use stat, timeseries, bar, table, statusgrid, gauge, heatmap, toplist, text, verdict or graph", .{tname});
    var known: std.ArrayList([]const u8) = .empty;
    known.append(c.a, "type") catch return c.no(": out of memory", .{});
    for (kind.required()) |k| known.append(c.a, k) catch {};
    for (kind.optional()) |k| known.append(c.a, k) catch {};
    // Any widget may say what to check when it looks wrong: shown in the detail drawer.
    if (kind != .text) known.append(c.a, "hint") catch {};
    try unknownKeys(c, ".widget", o, known.items);
    if (o.get("hint")) |hv| if (hv != .string) return c.no(".widget.hint has the wrong type: text", .{});
    for (kind.required()) |k| {
        const f = o.get(k) orelse return c.no(".widget.{s} is missing: a {s} widget needs it", .{ k, tname });
        if (f != .string or f.string.len == 0) return c.no(".widget.{s} must be a column name (a string)", .{k});
    }
    for (kind.optional()) |k| {
        const f = o.get(k) orelse continue;
        const ok = if (std.mem.eql(u8, k, "warn") or std.mem.eql(u8, k, "crit") or std.mem.eql(u8, k, "threshold") or std.mem.eql(u8, k, "max") or std.mem.eql(u8, k, "n") or std.mem.eql(u8, k, "decimals") or std.mem.eql(u8, k, "edge_warn") or std.mem.eql(u8, k, "edge_crit"))
            isNum(f)
        else if (std.mem.eql(u8, k, "columns") or std.mem.eql(u8, k, "checks") or std.mem.eql(u8, k, "health"))
            f == .array
        else if (std.mem.eql(u8, k, "lower_is_worse") or std.mem.eql(u8, k, "edge_lower_is_worse"))
            f == .bool
        else
            f == .string;
        if (!ok) return c.no(".widget.{s} has the wrong type", .{k});
    }
    return .{ .kind = kind, .obj = v };
}

fn queryShape(c: *Ctx, q: Value) error{Bad}!void {
    if (q != .object) return c.no(".query must be a SigNoz v5 query_range body (an object)", .{});
    const o = q.object;
    const rt = str(o, "requestType") orelse return c.no(".query.requestType is missing: use time_series, scalar or raw", .{});
    if (!(std.mem.eql(u8, rt, "time_series") or std.mem.eql(u8, rt, "scalar") or std.mem.eql(u8, rt, "raw")))
        return c.no(".query.requestType \"{s}\" is not supported: use time_series, scalar or raw", .{rt});
    const cq = o.get("compositeQuery") orelse return c.no(".query.compositeQuery is missing", .{});
    if (cq != .object) return c.no(".query.compositeQuery must be an object", .{});
    const qs = cq.object.get("queries") orelse return c.no(".query.compositeQuery.queries is missing", .{});
    if (qs != .array or qs.array.items.len == 0) return c.no(".query.compositeQuery.queries must be a list with one query", .{});
    if (qs.array.items.len > limits.queries) return c.no(".query.compositeQuery.queries has {d} queries: the most is {d}", .{ qs.array.items.len, limits.queries });
}

fn stepsOf(c: *Ctx, t: Value) error{Bad}![]const Step {
    if (t != .array) return c.no(".transform must be a list of steps", .{});
    if (t.array.items.len > limits.steps) return c.no(".transform has {d} steps: the most is {d}", .{ t.array.items.len, limits.steps });
    const out = c.a.alloc(Step, t.array.items.len) catch return c.no(": out of memory", .{});
    for (t.array.items, 0..) |sv, i| {
        if (sv != .object) return c.no(".transform[{d}] must be an object with an \"op\"", .{i});
        const name = str(sv.object, "op") orelse return c.no(".transform[{d}].op is missing", .{i});
        const op = std.meta.stringToEnum(Op, name) orelse
            return c.no(".transform[{d}].op \"{s}\" is not a step: use select, map, filter, group, sum, rate, compute, sort, top, unit, state, join, append or parent", .{ i, name });
        try stepArgs(c, i, op, sv.object);
        out[i] = .{ .op = op, .args = sv };
    }
    return out;
}

fn needStr(c: *Ctx, i: usize, o: std.json.ObjectMap, key: []const u8) error{Bad}!void {
    const v = o.get(key) orelse return c.no(".transform[{d}]: \"{s}\" is missing", .{ i, key });
    if (v != .string or v.string.len == 0) return c.no(".transform[{d}].{s} must be a string", .{ i, key });
}

fn stepArgs(c: *Ctx, i: usize, op: Op, o: std.json.ObjectMap) error{Bad}!void {
    const at = std.fmt.allocPrint(c.a, ".transform[{d}]", .{i}) catch "";
    switch (op) {
        .select => {
            try unknownKeys(c, at, o, &.{ "op", "path" });
            try needStr(c, i, o, "path");
        },
        .map => {
            try unknownKeys(c, at, o, &.{ "op", "fields", "each" });
            const f = o.get("fields") orelse return c.no("{s}: \"fields\" is missing: {{\"column\": \"expression\", ...}}", .{at});
            if (f != .object or f.object.count() == 0) return c.no("{s}.fields must be an object with at least one column", .{at});
            var it = f.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* != .string) return c.no("{s}.fields.{s} must be an expression (a string)", .{ at, e.key_ptr.* });
            if (o.get("each")) |e| if (e != .string) return c.no("{s}.each must be a path (a string)", .{at});
        },
        .filter => {
            try unknownKeys(c, at, o, &.{ "op", "col", "is", "value" });
            try needStr(c, i, o, "col");
            try needStr(c, i, o, "is");
            const cmp = o.get("is").?.string;
            const known = [_][]const u8{ "==", "!=", ">", ">=", "<", "<=", "contains", "startswith", "exists" };
            var ok = false;
            for (known) |k| ok = ok or std.mem.eql(u8, k, cmp);
            if (!ok) return c.no("{s}.is \"{s}\" is not a test: use ==, !=, >, >=, <, <=, contains, startswith or exists", .{ at, cmp });
            if (!std.mem.eql(u8, cmp, "exists") and o.get("value") == null) return c.no("{s}: \"value\" is missing", .{at});
        },
        .group => {
            try unknownKeys(c, at, o, &.{ "op", "by", "agg" });
            const by = o.get("by") orelse return c.no("{s}: \"by\" is missing: a list of columns", .{at});
            if (by != .array) return c.no("{s}.by must be a list of column names", .{at});
            for (by.array.items) |b| if (b != .string) return c.no("{s}.by must hold column names", .{at});
            const agg = o.get("agg") orelse return c.no("{s}: \"agg\" is missing: a list of {{\"col\",\"fn\",\"as\"}}", .{at});
            if (agg != .array or agg.array.items.len == 0) return c.no("{s}.agg must be a list with at least one aggregate", .{at});
            for (agg.array.items) |ag| {
                if (ag != .object) return c.no("{s}.agg must hold objects like {{\"col\":\"v\",\"fn\":\"sum\",\"as\":\"total\"}}", .{at});
                try unknownKeys(c, at, ag.object, &.{ "col", "fn", "as" });
                try needStr(c, i, ag.object, "col");
                try needStr(c, i, ag.object, "fn");
                if (aggFn(ag.object.get("fn").?.string) == null) return c.no("{s}.agg.fn \"{s}\" is not an aggregate: use sum, avg, min, max, count, first or last", .{ at, ag.object.get("fn").?.string });
            }
        },
        .sum => {
            try unknownKeys(c, at, o, &.{ "op", "col", "as", "by" });
            try needStr(c, i, o, "col");
        },
        .rate => {
            try unknownKeys(c, at, o, &.{ "op", "col", "per", "as" });
            try needStr(c, i, o, "col");
            try needStr(c, i, o, "per");
            const per = o.get("per").?.string;
            if (!(std.mem.eql(u8, per, "min") or std.mem.eql(u8, per, "sec"))) return c.no("{s}.per must be \"min\" or \"sec\"", .{at});
        },
        .compute => {
            try unknownKeys(c, at, o, &.{ "op", "as", "expr" });
            try needStr(c, i, o, "as");
            try needStr(c, i, o, "expr");
        },
        .sort => {
            try unknownKeys(c, at, o, &.{ "op", "col", "order" });
            try needStr(c, i, o, "col");
            if (o.get("order")) |ov| if (ov != .string or !(std.mem.eql(u8, ov.string, "asc") or std.mem.eql(u8, ov.string, "desc")))
                return c.no("{s}.order must be \"asc\" or \"desc\"", .{at});
        },
        .top => {
            try unknownKeys(c, at, o, &.{ "op", "n" });
            const n = o.get("n") orelse return c.no("{s}: \"n\" is missing", .{at});
            if (n != .integer or n.integer < 1 or n.integer > 1000) return c.no("{s}.n must be a whole number from 1 to 1000", .{at});
        },
        .unit => {
            try unknownKeys(c, at, o, &.{ "op", "col", "from", "to" });
            try needStr(c, i, o, "col");
            try needStr(c, i, o, "to");
        },
        .state => {
            try unknownKeys(c, at, o, &.{ "op", "col", "warn", "crit", "as", "lower_is_worse" });
            try needStr(c, i, o, "col");
            const w = o.get("warn");
            const cr = o.get("crit");
            if (w == null and cr == null) return c.no("{s}: give \"warn\" or \"crit\" (or both)", .{at});
            if ((w != null and !isNum(w.?)) or (cr != null and !isNum(cr.?))) return c.no("{s}: warn and crit are numbers", .{at});
        },
        .append => {
            try unknownKeys(c, at, o, &.{ "op", "path", "fields" });
            try needStr(c, i, o, "path");
            const f = o.get("fields") orelse return c.no("{s}: \"fields\" is missing: {{\"column\": \"expression\", ...}}", .{at});
            if (f != .object or f.object.count() == 0) return c.no("{s}.fields must be an object with at least one column", .{at});
            var it = f.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* != .string) return c.no("{s}.fields.{s} must be an expression (a string)", .{ at, e.key_ptr.* });
        },
        .parent => {
            try unknownKeys(c, at, o, &.{ "op", "by", "name", "where", "is", "as" });
            for ([_][]const u8{ "by", "name", "where", "is", "as" }) |k| try needStr(c, i, o, k);
        },
        .join => {
            try unknownKeys(c, at, o, &.{ "op", "path", "on", "key", "value", "as" });
            try needStr(c, i, o, "path");
            try needStr(c, i, o, "on");
            try needStr(c, i, o, "as");
        },
    }
}

pub const AggFn = enum { sum, avg, min, max, count, first, last };

pub fn aggFn(name: []const u8) ?AggFn {
    return std.meta.stringToEnum(AggFn, name);
}

fn signature(a: std.mem.Allocator, v: Value) u64 {
    const text = std.json.Stringify.valueAlloc(a, v, .{}) catch return 0;
    return std.hash.Wyhash.hash(0, text);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn expectErr(bytes: []const u8, contains: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    switch (parse(arena.allocator(), "t", bytes)) {
        .ok => return error.TestExpectedError,
        .err => |e| try testing.expect(std.mem.indexOf(u8, e.msg, contains) != null),
    }
}

const minimal =
    \\{"schema":"kuberdev-dashboard/1","title":"T","panels":[
    \\ {"title":"A","widget":{"type":"text","text":"hi"}}]}
;

test "a minimal dashboard parses, with the defaults" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const d = parse(arena.allocator(), "t", minimal).ok;
    try testing.expectEqualStrings("T", d.title);
    try testing.expectEqual(Range.h1, d.range);
    try testing.expectEqual(Refresh.off, d.refresh);
    try testing.expectEqual(@as(usize, 1), d.panels.len);
    try testing.expect(d.panels[0].problem == null);
}

test "file-level problems reject the file with a reason" {
    try expectErr("{", "not valid JSON");
    try expectErr("[]", "one JSON object");
    try expectErr("{\"title\":\"x\"}", "\"schema\" is missing");
    try expectErr("{\"schema\":\"kuberdev-dashboard/9\",\"title\":\"x\"}", "kuberdev-dashboard/1");
    try expectErr("{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"x\",\"refresh\":\"5s\",\"panels\":[{}]}", "nothing faster than 15");
    try expectErr("{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"x\",\"range\":\"2h\",\"panels\":[{}]}", "\"range\"");
    try expectErr("{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"x\",\"panels\":[]}", "empty");
}

test "a JSON error carries its line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const e = parse(arena.allocator(), "t", "{\n \"a\": 1,\n \"b\": ,\n}").err;
    try testing.expectEqual(@as(u64, 3), e.line);
}

test "a panel with a problem is marked and the others still parse" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const bytes =
        \\{"schema":"kuberdev-dashboard/1","title":"T","panels":[
        \\ {"title":"bad","widget":{"type":"pie"}},
        \\ {"title":"ok","widget":{"type":"text","text":"hi"}}]}
    ;
    const d = parse(arena.allocator(), "t", bytes).ok;
    try testing.expect(std.mem.indexOf(u8, d.panels[0].problem.?, "pie") != null);
    try testing.expect(d.panels[1].problem == null);
}

test "widget fields are checked, unknown ones named" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = "{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"T\",\"panels\":[{\"title\":\"A\",\"query\":{\"requestType\":\"scalar\",\"compositeQuery\":{\"queries\":[{}]}},\"widget\":";
    const cases = [_]struct { w: []const u8, why: []const u8 }{
        .{ .w = "{\"type\":\"stat\"}", .why = "widget.value is missing" },
        .{ .w = "{\"type\":\"stat\",\"value\":\"v\",\"color\":\"red\"}", .why = "unknown field \"color\"" },
        .{ .w = "{\"type\":\"stat\",\"value\":3}", .why = "must be a column name" },
        .{ .w = "{\"type\":\"gauge\",\"value\":\"v\",\"max\":\"x\"}", .why = "widget.max has the wrong type" },
    };
    for (cases) |cs| {
        const bytes = try std.fmt.allocPrint(a, "{s}{s}}}]}}", .{ base, cs.w });
        const d = parse(a, "t", bytes).ok;
        try testing.expect(std.mem.indexOf(u8, d.panels[0].problem.?, cs.why) != null);
    }
}

test "steps are checked: closed list, arguments, count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = "{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"T\",\"panels\":[{\"title\":\"A\",\"query\":{\"requestType\":\"scalar\",\"compositeQuery\":{\"queries\":[{}]}},\"widget\":{\"type\":\"stat\",\"value\":\"v\"},\"transform\":";
    const cases = [_]struct { t: []const u8, why: []const u8 }{
        .{ .t = "[{\"op\":\"exec\"}]", .why = "not a step" },
        .{ .t = "[{\"op\":\"select\"}]", .why = "\"path\" is missing" },
        .{ .t = "[{\"op\":\"top\",\"n\":0}]", .why = "from 1 to 1000" },
        .{ .t = "[{\"op\":\"filter\",\"col\":\"a\",\"is\":\"~\",\"value\":1}]", .why = "not a test" },
        .{ .t = "[{\"op\":\"group\",\"by\":[\"a\"],\"agg\":[{\"col\":\"v\",\"fn\":\"median\"}]}]", .why = "not an aggregate" },
        .{ .t = "[{\"op\":\"sort\",\"col\":\"a\",\"direction\":\"up\"}]", .why = "unknown field \"direction\"" },
        .{ .t = "[{\"op\":\"state\",\"col\":\"a\"}]", .why = "warn" },
        .{ .t = "{}", .why = "must be a list" },
    };
    for (cases) |cs| {
        const bytes = try std.fmt.allocPrint(a, "{s}{s}}}]}}", .{ base, cs.t });
        const d = parse(a, "t", bytes).ok;
        try testing.expect(d.panels[0].problem != null);
        try testing.expect(std.mem.indexOf(u8, d.panels[0].problem.?, cs.why) != null);
    }
    // Too many steps.
    var many: std.Io.Writer.Allocating = .init(a);
    try many.writer.writeAll(base);
    try many.writer.writeAll("[");
    for (0..limits.steps + 1) |i| try many.writer.print("{s}{{\"op\":\"top\",\"n\":5}}", .{if (i > 0) "," else ""});
    try many.writer.writeAll("]}]}");
    const d = parse(a, "t", many.written()).ok;
    try testing.expect(std.mem.indexOf(u8, d.panels[0].problem.?, "the most is 20") != null);
}

test "the grid flows left to right and rejects overlaps" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes =
        \\{"schema":"kuberdev-dashboard/1","title":"T","panels":[
        \\ {"title":"A","grid":{"w":4,"h":2},"widget":{"type":"text","text":"a"}},
        \\ {"title":"B","grid":{"w":4,"h":2},"widget":{"type":"text","text":"b"}},
        \\ {"title":"C","grid":{"w":6,"h":2},"widget":{"type":"text","text":"c"}},
        \\ {"title":"D","grid":{"x":2,"y":0,"w":4,"h":2},"widget":{"type":"text","text":"d"}},
        \\ {"title":"E","grid":{"x":0,"y":4,"w":6,"h":3},"widget":{"type":"text","text":"e"}},
        \\ {"title":"F","grid":{"x":6,"y":4,"w":6,"h":2},"widget":{"type":"text","text":"f"}}]}
    ;
    const d = parse(a, "t", bytes).ok;
    try testing.expectEqual(@as(u8, 4), d.panels[1].grid.x);
    try testing.expectEqual(@as(u8, 0), d.panels[2].grid.x); // 4 + 4 + 6 > 12: next row
    try testing.expectEqual(@as(u16, 2), d.panels[2].grid.y);
    try testing.expect(std.mem.indexOf(u8, d.panels[3].problem.?, "overlaps") != null);
    try testing.expect(std.mem.indexOf(u8, d.panels[5].problem.?, "same y") != null);
}

test "file names" {
    try testing.expectEqualStrings("payments-slo", nameOf("payments-slo.dashboard.json").?);
    try testing.expect(nameOf(".hidden.dashboard.json") == null);
    try testing.expect(nameOf("notes.json") == null);
    try testing.expect(nameOf("a b.dashboard.json") == null);
    try testing.expect(nameOf("AGENTS.md") == null);
}

test "a panel's signature changes with its content only" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = parse(a, "t", minimal).ok.panels[0].sig;
    const same = parse(a, "t", minimal).ok.panels[0].sig;
    const other = parse(a, "t", "{\"schema\":\"kuberdev-dashboard/1\",\"title\":\"T\",\"panels\":[{\"title\":\"A\",\"widget\":{\"type\":\"text\",\"text\":\"ho\"}}]}").ok.panels[0].sig;
    try testing.expectEqual(one, same);
    try testing.expect(one != other);
}
