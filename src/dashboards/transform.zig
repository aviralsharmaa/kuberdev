//! The transform: a closed list of declarative steps that turn SigNoz's answer into the table a
//! widget draws. Nothing here runs code from a file: each step is data (`select`, `map`,
//! `filter`, `group`, `sum`, `rate`, `compute`, `sort`, `top`, `unit`, `state`) read by this
//! interpreter. A step that cannot work stops the run and names itself, with what it found.
//!
//! The answer is JSON until a `map` makes rows of it; every later step works on rows.
const std = @import("std");
const schema = @import("schema.zig");
const fmt = @import("fmt.zig");
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

pub const Cell = union(enum) {
    none,
    num: f64,
    str: []const u8,

    pub fn asNum(c: Cell) ?f64 {
        return switch (c) {
            .num => |n| n,
            .str => |s| std.fmt.parseFloat(f64, std.mem.trim(u8, s, " ")) catch null,
            .none => null,
        };
    }
};

pub const Column = struct { name: []const u8, unit: []const u8 = "" };

pub const Table = struct {
    cols: []const Column = &.{},
    rows: []const []const Cell = &.{},

    pub fn col(t: Table, name: []const u8) ?usize {
        for (t.cols, 0..) |c, i| if (std.mem.eql(u8, c.name, name)) return i;
        return null;
    }
};

/// What a step did, for the import preview and the panel editor.
pub const Trace = struct {
    op: []const u8,
    /// The step's arguments, short.
    arg: []const u8,
    /// "5 rows · {service: payments-api, errors: 1320}".
    out: []const u8,
};

pub const Failure = struct {
    /// 1-based; 0 when the problem is not in a step (a widget's column, the answer itself).
    step: usize = 0,
    op: []const u8 = "",
    msg: []const u8 = "",
};

pub const Env = struct {
    range_seconds: f64 = 3600,
};

pub const Stage = union(enum) { json: Value, table: Table };

pub const RunError = error{ StepFailed, OutOfMemory };

/// Runs `steps` on the answer. On `StepFailed`, `fail` says which and why. `traces` gets one entry
/// per step that ran.
pub fn run(a: std.mem.Allocator, response: Value, steps: []const schema.Step, env: Env, traces: *std.ArrayList(Trace), fail: *Failure) RunError!Table {
    var st: Stage = .{ .json = response };
    for (steps, 0..) |step, i| {
        var r: Runner = .{ .a = a, .env = env, .fail = fail, .n = i + 1, .op = @tagName(step.op), .response = response };
        st = r.apply(st, step) catch |e| switch (e) {
            error.StepFailed => return error.StepFailed,
            error.OutOfMemory => return error.OutOfMemory,
        };
        try traces.append(a, .{ .op = @tagName(step.op), .arg = argText(a, step.args) catch return error.OutOfMemory, .out = describe(a, st) catch return error.OutOfMemory });
    }
    switch (st) {
        .table => |t| return t,
        .json => {
            fail.* = .{ .step = 0, .op = "", .msg = "the transform ends with JSON, not rows: add a \"map\" step that names the columns the widget uses" };
            if (steps.len == 0) fail.msg = "there is no \"transform\": the answer is JSON, so a \"map\" step is needed to make rows of it";
            return error.StepFailed;
        },
    }
}

fn argText(a: std.mem.Allocator, args: Value) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var it = args.object.iterator();
    var first = true;
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key_ptr.*, "op")) continue;
        if (!first) try out.writer.writeAll(" · ");
        first = false;
        try out.writer.print("{s} ", .{e.key_ptr.*});
        switch (e.value_ptr.*) {
            .string => |s| try out.writer.writeAll(s),
            else => try std.json.Stringify.value(e.value_ptr.*, .{}, &out.writer),
        }
    }
    return clip(a, out.written(), 140);
}

fn clip(a: std.mem.Allocator, s: []const u8, max: usize) ![]const u8 {
    if (s.len <= max) return s;
    var end = max;
    while (end > 0 and s[end] & 0xc0 == 0x80) end -= 1;
    return std.fmt.allocPrint(a, "{s}…", .{s[0..end]});
}

/// A line about a stage: how many rows, and the first one.
pub fn describe(a: std.mem.Allocator, st: Stage) ![]const u8 {
    switch (st) {
        .json => |v| switch (v) {
            .array => |arr| return std.fmt.allocPrint(a, "{d} item{s}", .{ arr.items.len, if (arr.items.len == 1) "" else "s" }),
            .object => |o| {
                var keys: std.Io.Writer.Allocating = .init(a);
                var it = o.iterator();
                var n: usize = 0;
                while (it.next()) |e| : (n += 1) {
                    if (n == 8) {
                        try keys.writer.writeAll(", …");
                        break;
                    }
                    try keys.writer.print("{s}{s}", .{ if (n > 0) ", " else "", e.key_ptr.* });
                }
                return std.fmt.allocPrint(a, "object with {s}", .{keys.written()});
            },
            else => return std.fmt.allocPrint(a, "a value", .{}),
        },
        .table => |t| {
            var out: std.Io.Writer.Allocating = .init(a);
            try out.writer.print("{d} row{s}", .{ t.rows.len, if (t.rows.len == 1) "" else "s" });
            if (t.rows.len > 0) {
                try out.writer.writeAll(" · {");
                for (t.cols, 0..) |c, i| {
                    if (i == 6) {
                        try out.writer.writeAll(", …");
                        break;
                    }
                    try out.writer.print("{s}{s}: ", .{ if (i > 0) ", " else "", c.name });
                    try writeCell(&out.writer, t.rows[0][i]);
                }
                try out.writer.writeAll("}");
            }
            return clip(a, out.written(), 160);
        },
    }
}

pub fn writeCell(w: *std.Io.Writer, c: Cell) !void {
    switch (c) {
        .none => try w.writeAll("–"),
        .num => |n| {
            var b: [64]u8 = undefined;
            try w.writeAll(fmt.number(&b, n, 3, false));
        },
        .str => |s| try w.writeAll(s),
    }
}

// ---------------------------------------------------------------- the interpreter

const Runner = struct {
    a: std.mem.Allocator,
    env: Env,
    fail: *Failure,
    n: usize,
    op: []const u8,
    /// The whole answer, for `join`, which reads a second list out of it.
    response: Value = .null,

    fn no(r: *Runner, comptime f: []const u8, args: anytype) RunError {
        r.fail.* = .{ .step = r.n, .op = r.op, .msg = std.fmt.allocPrint(r.a, f, args) catch "out of memory" };
        return error.StepFailed;
    }

    fn apply(r: *Runner, st: Stage, step: schema.Step) RunError!Stage {
        const o = step.args.object;
        if (step.op == .select) {
            const v = switch (st) {
                .json => |j| j,
                .table => return r.no("select works on the answer's JSON, but an earlier step already made rows", .{}),
            };
            return .{ .json = try r.select(v, o.get("path").?.string) };
        }
        if (step.op == .map) {
            const v = switch (st) {
                .json => |j| j,
                .table => return r.no("map makes rows from JSON, but an earlier step already made rows", .{}),
            };
            return .{ .table = try r.map(v, o) };
        }
        const t = switch (st) {
            .table => |t| t,
            .json => return r.no("{s} works on rows, but the data is still JSON: add a \"map\" step before it", .{r.op}),
        };
        return .{ .table = switch (step.op) {
            .filter => try r.filter(t, o),
            .group => try r.group(t, o),
            .sum => try r.sumStep(t, o),
            .rate => try r.rate(t, o),
            .compute => try r.compute(t, o),
            .sort => try r.sort(t, o),
            .top => try r.top(t, o),
            .unit => try r.unit(t, o),
            .state => try r.state(t, o),
            .join => try r.join(t, o),
            .append => try r.append(t, o),
            .parent => try r.parent(t, o),
            .select, .map => unreachable,
        } };
    }

    // ---- select

    fn select(r: *Runner, v: Value, path: []const u8) RunError!Value {
        var why: []const u8 = "";
        return resolve(r.a, v, path, &why) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Missing => r.no("path \"{s}\": {s}", .{ path, why }),
        };
    }

    // ---- map

    fn map(r: *Runner, v: Value, o: ObjectMap) RunError!Table {
        const fields = o.get("fields").?.object;
        const each: ?[]const u8 = if (o.get("each")) |e| e.string else null;
        var outer: std.ArrayList(Value) = .empty;
        switch (v) {
            .array => |arr| try outer.appendSlice(r.a, arr.items),
            .object => try outer.append(r.a, v),
            else => return r.no("the data is a single value, not a list of items to map", .{}),
        }
        const cols = try r.a.alloc(Column, fields.count());
        var it = fields.iterator();
        var ci: usize = 0;
        while (it.next()) |e| : (ci += 1) cols[ci] = .{ .name = e.key_ptr.* };
        var rows: std.ArrayList([]const Cell) = .empty;
        for (outer.items, 0..) |item, oi| {
            if (each) |path| {
                var why: []const u8 = "";
                const inner = resolve(r.a, item, path, &why) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Missing => return r.no("each \"{s}\" in item {d}: {s}", .{ path, oi, why }),
                };
                if (inner != .array) return r.no("each \"{s}\" in item {d} is not a list", .{ path, oi });
                for (inner.array.items) |sub| try r.row(&rows, fields, .{ .inner = sub, .outer = item }, oi);
            } else try r.row(&rows, fields, .{ .inner = item, .outer = item }, oi);
            if (rows.items.len > schema.limits.rows) return r.no("more than {d} rows: narrow the query or add a limit", .{schema.limits.rows});
        }
        return .{ .cols = cols, .rows = rows.items };
    }

    fn row(r: *Runner, rows: *std.ArrayList([]const Cell), fields: ObjectMap, cx: EvalCtx, index: usize) RunError!void {
        const cells = try r.a.alloc(Cell, fields.count());
        var it = fields.iterator();
        var i: usize = 0;
        while (it.next()) |e| : (i += 1) {
            var why: []const u8 = "";
            cells[i] = evalField(r.a, e.value_ptr.*.string, cx, &why) catch |er| switch (er) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Bad => return r.no("column \"{s}\" = {s} (item {d}): {s}", .{ e.key_ptr.*, e.value_ptr.*.string, index, why }),
            };
        }
        try rows.append(r.a, cells);
    }

    // ---- columns

    fn need(r: *Runner, t: Table, name: []const u8) RunError!usize {
        return t.col(name) orelse {
            var list: std.Io.Writer.Allocating = .init(r.a);
            for (t.cols, 0..) |c, i| list.writer.print("{s}{s}", .{ if (i > 0) ", " else "", c.name }) catch {};
            return r.no("column \"{s}\" not found. The rows have: {s}", .{ name, list.written() });
        };
    }

    fn withColumn(r: *Runner, t: Table, c: Column, values: []Cell) RunError!Table {
        // Replaces a column of that name, or adds one.
        if (t.col(c.name)) |i| {
            const rows = try r.a.alloc([]const Cell, t.rows.len);
            for (t.rows, 0..) |src, k| {
                const cells = try r.a.dupe(Cell, src);
                cells[i] = values[k];
                rows[k] = cells;
            }
            const cols = try r.a.dupe(Column, t.cols);
            cols[i] = c;
            return .{ .cols = cols, .rows = rows };
        }
        const cols = try r.a.alloc(Column, t.cols.len + 1);
        @memcpy(cols[0..t.cols.len], t.cols);
        cols[t.cols.len] = c;
        const rows = try r.a.alloc([]const Cell, t.rows.len);
        for (t.rows, 0..) |src, k| {
            const cells = try r.a.alloc(Cell, src.len + 1);
            @memcpy(cells[0..src.len], src);
            cells[src.len] = values[k];
            rows[k] = cells;
        }
        return .{ .cols = cols, .rows = rows };
    }

    // ---- join

    /// Adds column `as` from a second list of the answer: the item whose `key` (default `[0]`)
    /// equals this row's `on` column gives its `value` (default `[1]`). No match: an empty value.
    fn join(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const on = try r.need(t, o.get("on").?.string);
        const key_expr = if (o.get("key")) |k| k.string else "[0]";
        const val_expr = if (o.get("value")) |k| k.string else "[1]";
        var why: []const u8 = "";
        const path = o.get("path").?.string;
        const list = resolve(r.a, r.response, path, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Missing => return r.no("path \"{s}\": {s}", .{ path, why }),
        };
        if (list != .array) return r.no("path \"{s}\" is not a list of rows", .{path});
        const vals = try r.a.alloc(Cell, t.rows.len);
        for (vals) |*v| v.* = .none;
        for (list.array.items) |item| {
            var w2: []const u8 = "";
            const kc = evalField(r.a, key_expr, .{ .inner = item, .outer = item }, &w2) catch continue;
            for (t.rows, 0..) |cells, i| {
                if (cmpCell(cells[on], kc) != .eq) continue;
                vals[i] = evalField(r.a, val_expr, .{ .inner = item, .outer = item }, &w2) catch .none;
            }
        }
        return r.withColumn(t, .{ .name = o.get("as").?.string }, vals);
    }

    // ---- append

    /// Adds rows from a second list of the answer. `fields` names columns the table already has;
    /// each is read from the item (the others stay empty).
    fn append(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const path = o.get("path").?.string;
        const fields = o.get("fields").?.object;
        var why: []const u8 = "";
        const list = resolve(r.a, r.response, path, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Missing => return r.no("path \"{s}\": {s}", .{ path, why }),
        };
        if (list != .array) return r.no("path \"{s}\" is not a list of rows", .{path});
        const idx = try r.a.alloc(usize, fields.count());
        var it = fields.iterator();
        var k: usize = 0;
        while (it.next()) |e| : (k += 1) idx[k] = try r.need(t, e.key_ptr.*);
        var rows: std.ArrayList([]const Cell) = .empty;
        try rows.appendSlice(r.a, t.rows);
        for (list.array.items, 0..) |item, ii| {
            const cells = try r.a.alloc(Cell, t.cols.len);
            for (cells) |*c| c.* = .none;
            var f = fields.iterator();
            var j: usize = 0;
            while (f.next()) |e| : (j += 1) {
                var w2: []const u8 = "";
                cells[idx[j]] = evalField(r.a, e.value_ptr.*.string, .{ .inner = item, .outer = item }, &w2) catch |er| switch (er) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Bad => return r.no("column \"{s}\" = {s} (item {d}): {s}", .{ e.key_ptr.*, e.value_ptr.*.string, ii, w2 }),
                };
            }
            try rows.append(r.a, cells);
            if (rows.items.len > schema.limits.rows) return r.no("more than {d} rows: narrow the query or add a limit", .{schema.limits.rows});
        }
        return .{ .cols = t.cols, .rows = rows.items };
    }

    // ---- parent

    /// Adds column `as`: for a row whose `where` column is not `is`, the `name` of the row of the
    /// same `by` group whose `where` is `is` (the group's primary); empty for that row itself.
    fn parent(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const by = try r.need(t, o.get("by").?.string);
        const name = try r.need(t, o.get("name").?.string);
        const wh = try r.need(t, o.get("where").?.string);
        const is = o.get("is").?.string;
        const vals = try r.a.alloc(Cell, t.rows.len);
        for (t.rows, 0..) |cells, i| {
            vals[i] = .none;
            if (isCell(cells[wh], is)) continue;
            for (t.rows) |q| {
                if (isCell(q[wh], is) and cmpCell(q[by], cells[by]) == .eq) {
                    vals[i] = q[name];
                    break;
                }
            }
        }
        return r.withColumn(t, .{ .name = o.get("as").?.string }, vals);
    }

    // ---- filter

    fn filter(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const ci = try r.need(t, o.get("col").?.string);
        const is = o.get("is").?.string;
        const want = o.get("value");
        var kept: std.ArrayList([]const Cell) = .empty;
        for (t.rows) |cells| {
            if (try r.keep(cells[ci], is, want)) try kept.append(r.a, cells);
        }
        return .{ .cols = t.cols, .rows = kept.items };
    }

    fn keep(r: *Runner, c: Cell, is: []const u8, want: ?Value) RunError!bool {
        if (std.mem.eql(u8, is, "exists")) return c != .none;
        const w = want.?;
        const eq = std.mem.eql;
        if (eq(u8, is, "contains") or eq(u8, is, "startswith")) {
            if (w != .string) return r.no("\"{s}\" compares with text: \"value\" must be a string", .{is});
            const text = switch (c) {
                .str => |s| s,
                .num, .none => return false,
            };
            return if (eq(u8, is, "contains")) std.mem.indexOf(u8, text, w.string) != null else std.mem.startsWith(u8, text, w.string);
        }
        // Numbers compare as numbers when both sides are; otherwise as text.
        const wn: ?f64 = switch (w) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            .string => |s| std.fmt.parseFloat(f64, s) catch null,
            else => null,
        };
        if (c.asNum()) |cn| if (wn) |n| return compareNum(cn, is, n);
        const ws: []const u8 = if (w == .string) w.string else return r.no("\"value\" must be a number or a string", .{});
        const cs: []const u8 = switch (c) {
            .str => |s| s,
            else => return eq(u8, is, "!="),
        };
        const ord = std.mem.order(u8, cs, ws);
        return compareOrd(ord, is);
    }

    // ---- group, sum

    const Acc = struct {
        sum: f64 = 0,
        n_num: usize = 0,
        n: usize = 0,
        min: f64 = std.math.inf(f64),
        max: f64 = -std.math.inf(f64),
        first: Cell = .none,
        last: Cell = .none,
    };

    fn group(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const by_v = o.get("by").?.array.items;
        const by = try r.a.alloc(usize, by_v.len);
        for (by_v, 0..) |b, i| by[i] = try r.need(t, b.string);
        const agg_v = o.get("agg").?.array.items;
        const specs = try r.a.alloc(AggSpec, agg_v.len);
        for (agg_v, 0..) |ag, i| {
            const col_name = ag.object.get("col").?.string;
            specs[i] = .{
                .col = try r.need(t, col_name),
                .fn_ = schema.aggFn(ag.object.get("fn").?.string).?,
                .as = if (ag.object.get("as")) |x| x.string else col_name,
            };
        }
        return r.grouped(t, by, specs);
    }

    const AggSpec = struct { col: usize, fn_: schema.AggFn, as: []const u8 };

    fn grouped(r: *Runner, t: Table, by: []const usize, specs: []const AggSpec) RunError!Table {
        var index: std.StringArrayHashMapUnmanaged(usize) = .empty;
        var keys: std.ArrayList([]const Cell) = .empty;
        var accs: std.ArrayList([]Acc) = .empty;
        for (t.rows) |cells| {
            var gk: std.Io.Writer.Allocating = .init(r.a);
            for (by) |bi| {
                switch (cells[bi]) {
                    .none => gk.writer.writeAll("\x00n") catch return error.OutOfMemory,
                    .num => |n| gk.writer.print("\x00#{d}", .{n}) catch return error.OutOfMemory,
                    .str => |s| gk.writer.print("\x00s{s}", .{s}) catch return error.OutOfMemory,
                }
            }
            const gop = try index.getOrPut(r.a, gk.written());
            if (!gop.found_existing) {
                gop.value_ptr.* = keys.items.len;
                const kc = try r.a.alloc(Cell, by.len);
                for (by, 0..) |bi, k| kc[k] = cells[bi];
                try keys.append(r.a, kc);
                const acc = try r.a.alloc(Acc, specs.len);
                @memset(acc, .{});
                try accs.append(r.a, acc);
            }
            const acc = accs.items[gop.value_ptr.*];
            for (specs, 0..) |sp, k| {
                const c = cells[sp.col];
                const x = &acc[k];
                x.n += 1;
                if (x.n == 1) x.first = c;
                x.last = c;
                if (c.asNum()) |v| {
                    x.sum += v;
                    x.n_num += 1;
                    x.min = @min(x.min, v);
                    x.max = @max(x.max, v);
                }
            }
        }
        const cols = try r.a.alloc(Column, by.len + specs.len);
        for (by, 0..) |bi, i| cols[i] = t.cols[bi];
        for (specs, 0..) |sp, i| cols[by.len + i] = .{ .name = sp.as, .unit = if (sp.fn_ == .count) "" else t.cols[sp.col].unit };
        const rows = try r.a.alloc([]const Cell, keys.items.len);
        for (keys.items, 0..) |kc, gi| {
            const cells = try r.a.alloc(Cell, cols.len);
            @memcpy(cells[0..by.len], kc);
            for (specs, 0..) |sp, k| {
                const x = accs.items[gi][k];
                cells[by.len + k] = switch (sp.fn_) {
                    .sum => if (x.n_num > 0) .{ .num = x.sum } else .none,
                    .avg => if (x.n_num > 0) .{ .num = x.sum / @as(f64, @floatFromInt(x.n_num)) } else .none,
                    .min => if (x.n_num > 0) .{ .num = x.min } else .none,
                    .max => if (x.n_num > 0) .{ .num = x.max } else .none,
                    .count => .{ .num = @floatFromInt(x.n) },
                    .first => x.first,
                    .last => x.last,
                };
            }
            rows[gi] = cells;
        }
        return .{ .cols = cols, .rows = rows };
    }

    fn sumStep(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const name = o.get("col").?.string;
        const ci = try r.need(t, name);
        var by_idx: std.ArrayList(usize) = .empty;
        if (o.get("by")) |b| if (b == .array) for (b.array.items) |x| if (x == .string) try by_idx.append(r.a, try r.need(t, x.string));
        const specs = [_]AggSpec{.{ .col = ci, .fn_ = .sum, .as = if (o.get("as")) |x| x.string else name }};
        return r.grouped(t, by_idx.items, &specs);
    }

    // ---- rate, compute

    fn rate(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const name = o.get("col").?.string;
        const ci = try r.need(t, name);
        const per = o.get("per").?.string;
        const secs: f64 = if (std.mem.eql(u8, per, "min")) 60 else 1;
        const span = r.env.range_seconds / secs;
        const as = if (o.get("as")) |x| x.string else try std.fmt.allocPrint(r.a, "{s}_per_{s}", .{ name, per });
        const vals = try r.a.alloc(Cell, t.rows.len);
        for (t.rows, 0..) |cells, i| vals[i] = if (cells[ci].asNum()) |v| .{ .num = v / span } else .none;
        return r.withColumn(t, .{ .name = as, .unit = try std.fmt.allocPrint(r.a, "/{s}", .{per}) }, vals);
    }

    fn compute(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const as = o.get("as").?.string;
        const expr = o.get("expr").?.string;
        const vals = try r.a.alloc(Cell, t.rows.len);
        for (t.rows, 0..) |cells, i| {
            var why: []const u8 = "";
            vals[i] = if (arith(r.a, expr, t, cells, r.env, &why)) |v| (if (v) |n| .{ .num = n } else .none) else |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Bad => return r.no("expression \"{s}\": {s}", .{ expr, why }),
            };
        }
        return r.withColumn(t, .{ .name = as }, vals);
    }

    // ---- sort, top

    fn sort(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const ci = try r.need(t, o.get("col").?.string);
        const desc = if (o.get("order")) |x| std.mem.eql(u8, x.string, "desc") else false;
        const rows = try r.a.dupe([]const Cell, t.rows);
        const Ctx = struct {
            ci: usize,
            desc: bool,
            fn less(c: @This(), x: []const Cell, y: []const Cell) bool {
                const ord = cmpCell(x[c.ci], y[c.ci]);
                // Missing values go last either way.
                if (x[c.ci] == .none or y[c.ci] == .none) return ord == .lt;
                return if (c.desc) ord == .gt else ord == .lt;
            }
        };
        std.mem.sort([]const Cell, rows, Ctx{ .ci = ci, .desc = desc }, Ctx.less);
        return .{ .cols = t.cols, .rows = rows };
    }

    fn top(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        _ = r;
        const n: usize = @intCast(o.get("n").?.integer);
        return .{ .cols = t.cols, .rows = t.rows[0..@min(n, t.rows.len)] };
    }

    // ---- unit, state

    fn unit(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const ci = try r.need(t, o.get("col").?.string);
        const to = o.get("to").?.string;
        const cols = try r.a.dupe(Column, t.cols);
        cols[ci].unit = to;
        const from = if (o.get("from")) |x| x.string else return .{ .cols = cols, .rows = t.rows };
        const f = factor(from, to) orelse return r.no("cannot convert \"{s}\" to \"{s}\". Time: ns, us, ms, s, min, h. Size: B, KB, MB, GB, KiB, MiB, GiB. Ratio: ratio to %", .{ from, to });
        const rows = try r.a.alloc([]const Cell, t.rows.len);
        for (t.rows, 0..) |src, k| {
            const cells = try r.a.dupe(Cell, src);
            if (src[ci].asNum()) |v| cells[ci] = .{ .num = v * f };
            rows[k] = cells;
        }
        return .{ .cols = cols, .rows = rows };
    }

    fn state(r: *Runner, t: Table, o: ObjectMap) RunError!Table {
        const ci = try r.need(t, o.get("col").?.string);
        const warn: ?f64 = if (o.get("warn")) |x| numOf(x) else null;
        const crit: ?f64 = if (o.get("crit")) |x| numOf(x) else null;
        const low = if (o.get("lower_is_worse")) |x| x == .bool and x.bool else false;
        const as = if (o.get("as")) |x| x.string else "state";
        const vals = try r.a.alloc(Cell, t.rows.len);
        for (t.rows, 0..) |cells, i| vals[i] = .{ .str = stateOf(cells[ci].asNum(), warn, crit, low) };
        return r.withColumn(t, .{ .name = as }, vals);
    }
};

pub fn stateOf(v: ?f64, warn: ?f64, crit: ?f64, lower_is_worse: bool) []const u8 {
    const x = v orelse return "ok";
    if (lower_is_worse) {
        if (crit) |c| if (x <= c) return "crit";
        if (warn) |w| if (x <= w) return "warn";
        return "ok";
    }
    if (crit) |c| if (x >= c) return "crit";
    if (warn) |w| if (x >= w) return "warn";
    return "ok";
}

fn numOf(v: Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn compareNum(a: f64, is: []const u8, b: f64) bool {
    if (std.mem.eql(u8, is, "==")) return a == b;
    if (std.mem.eql(u8, is, "!=")) return a != b;
    if (std.mem.eql(u8, is, ">")) return a > b;
    if (std.mem.eql(u8, is, ">=")) return a >= b;
    if (std.mem.eql(u8, is, "<")) return a < b;
    return a <= b;
}

fn compareOrd(o: std.math.Order, is: []const u8) bool {
    if (std.mem.eql(u8, is, "==")) return o == .eq;
    if (std.mem.eql(u8, is, "!=")) return o != .eq;
    if (std.mem.eql(u8, is, ">")) return o == .gt;
    if (std.mem.eql(u8, is, ">=")) return o != .lt;
    if (std.mem.eql(u8, is, "<")) return o == .lt;
    return o != .gt;
}

/// A cell equals the text `is`: a string as it is, a number as the number it spells.
fn isCell(c: Cell, is: []const u8) bool {
    return switch (c) {
        .str => |s| std.mem.eql(u8, s, is),
        .num => |n| if (std.fmt.parseFloat(f64, is)) |want| n == want else |_| false,
        .none => false,
    };
}

pub fn cmpCell(x: Cell, y: Cell) std.math.Order {
    // None sorts after everything, numbers before text.
    const rank = struct {
        fn of(c: Cell) u8 {
            return switch (c) {
                .num => 0,
                .str => 1,
                .none => 2,
            };
        }
    }.of;
    if (rank(x) != rank(y)) return std.math.order(rank(x), rank(y));
    return switch (x) {
        .num => |a| std.math.order(a, y.num),
        .str => |a| std.mem.order(u8, a, y.str),
        .none => .eq,
    };
}

/// The factor that turns a number in `from` into one in `to`, or null for units that do not
/// belong together.
pub fn factor(from: []const u8, to: []const u8) ?f64 {
    const Kind = enum { time, size, ratio };
    const U = struct { name: []const u8, kind: Kind, base: f64 };
    const units = [_]U{
        .{ .name = "ns", .kind = .time, .base = 1e-9 },
        .{ .name = "us", .kind = .time, .base = 1e-6 },
        .{ .name = "ms", .kind = .time, .base = 1e-3 },
        .{ .name = "s", .kind = .time, .base = 1 },
        .{ .name = "min", .kind = .time, .base = 60 },
        .{ .name = "h", .kind = .time, .base = 3600 },
        .{ .name = "B", .kind = .size, .base = 1 },
        .{ .name = "KB", .kind = .size, .base = 1e3 },
        .{ .name = "MB", .kind = .size, .base = 1e6 },
        .{ .name = "GB", .kind = .size, .base = 1e9 },
        .{ .name = "KiB", .kind = .size, .base = 1024 },
        .{ .name = "MiB", .kind = .size, .base = 1024 * 1024 },
        .{ .name = "GiB", .kind = .size, .base = 1024 * 1024 * 1024 },
        .{ .name = "ratio", .kind = .ratio, .base = 1 },
        .{ .name = "%", .kind = .ratio, .base = 0.01 },
    };
    var a: ?U = null;
    var b: ?U = null;
    for (units) |u| {
        if (std.mem.eql(u8, u.name, from)) a = u;
        if (std.mem.eql(u8, u.name, to)) b = u;
    }
    if (a == null or b == null or a.?.kind != b.?.kind) return null;
    return a.?.base / b.?.base;
}

// ---------------------------------------------------------------- paths and expressions

pub const PathError = error{ Missing, OutOfMemory };

/// The value at `path` in `v`: `a.b[0].c`, `[*]` for every item of a list (lists inside are
/// joined), and `["a.b"]` or `['a.b']` for a key with dots. On `Missing`, `why` says where it
/// stopped and what was there.
pub fn resolve(a: std.mem.Allocator, v: Value, path: []const u8, why: *[]const u8) PathError!Value {
    var cur = v;
    var i: usize = 0;
    while (i < path.len) {
        const ch = path[i];
        if (ch == '.') {
            i += 1;
            continue;
        }
        if (ch == '[') {
            const close = std.mem.indexOfScalarPos(u8, path, i, ']') orelse {
                why.* = try std.fmt.allocPrint(a, "unclosed [ at {d}", .{i});
                return error.Missing;
            };
            const inner = path[i + 1 .. close];
            i = close + 1;
            if (std.mem.eql(u8, inner, "*")) {
                // The rest of the path runs on every item.
                const rest = path[i..];
                if (cur != .array) {
                    why.* = try std.fmt.allocPrint(a, "[*] needs a list here, found {s}", .{kindOf(cur)});
                    return error.Missing;
                }
                var out = std.json.Array.init(a);
                for (cur.array.items) |item| {
                    const r = try resolve(a, item, rest, why);
                    if (r == .array) {
                        try out.appendSlice(r.array.items);
                    } else try out.append(r);
                }
                return .{ .array = out };
            }
            if (std.mem.indexOfScalar(u8, inner, '=')) |eq| {
                // [queryName=cache]: the item of a list whose field `queryName` is "cache".
                const k = inner[0..eq];
                const want = inner[eq + 1 ..];
                if (cur != .array) {
                    why.* = try std.fmt.allocPrint(a, "[{s}] needs a list, found {s}", .{ inner, kindOf(cur) });
                    return error.Missing;
                }
                var found: ?Value = null;
                for (cur.array.items) |item| {
                    if (item != .object) continue;
                    const f = item.object.get(k) orelse continue;
                    if (f == .string and std.mem.eql(u8, f.string, want)) {
                        found = item;
                        break;
                    }
                }
                cur = found orelse {
                    why.* = try std.fmt.allocPrint(a, "[{s}]: no item of the list has {s} \"{s}\"", .{ inner, k, want });
                    return error.Missing;
                };
                continue;
            }
            if (inner.len >= 2 and (inner[0] == '"' or inner[0] == '\'') and inner[inner.len - 1] == inner[0]) {
                cur = try key(a, cur, inner[1 .. inner.len - 1], why);
                continue;
            }
            const idx = std.fmt.parseInt(usize, inner, 10) catch {
                why.* = try std.fmt.allocPrint(a, "[{s}] is not an index", .{inner});
                return error.Missing;
            };
            if (cur != .array) {
                why.* = try std.fmt.allocPrint(a, "[{d}] needs a list, found {s}", .{ idx, kindOf(cur) });
                return error.Missing;
            }
            if (idx >= cur.array.items.len) {
                why.* = try std.fmt.allocPrint(a, "[{d}] is past the end: the list has {d} item{s}", .{ idx, cur.array.items.len, if (cur.array.items.len == 1) "" else "s" });
                return error.Missing;
            }
            cur = cur.array.items[idx];
            continue;
        }
        var j = i;
        while (j < path.len and path[j] != '.' and path[j] != '[') j += 1;
        cur = try key(a, cur, path[i..j], why);
        i = j;
    }
    return cur;
}

fn key(a: std.mem.Allocator, cur: Value, name: []const u8, why: *[]const u8) PathError!Value {
    if (cur != .object) {
        why.* = try std.fmt.allocPrint(a, "\"{s}\" needs an object, found {s}", .{ name, kindOf(cur) });
        return error.Missing;
    }
    return cur.object.get(name) orelse {
        var keys: std.Io.Writer.Allocating = .init(a);
        var it = cur.object.iterator();
        var n: usize = 0;
        while (it.next()) |e| : (n += 1) {
            if (n == 8) {
                keys.writer.writeAll(", …") catch return error.OutOfMemory;
                break;
            }
            keys.writer.print("{s}{s}", .{ if (n > 0) ", " else "", e.key_ptr.* }) catch return error.OutOfMemory;
        }
        why.* = try std.fmt.allocPrint(a, "\"{s}\" not found. It has: {s}", .{ name, keys.written() });
        return error.Missing;
    };
}

fn kindOf(v: Value) []const u8 {
    return switch (v) {
        .null => "null",
        .bool => "a boolean",
        .integer, .float, .number_string => "a number",
        .string => "text",
        .array => "a list",
        .object => "an object",
    };
}

const EvalCtx = struct { inner: Value, outer: Value };
const EvalError = error{ Bad, OutOfMemory };

/// One cell of a `map`: a path (`values[0].value`, `resources["k8s.pod.name"]`), `$path` for the
/// item the `each` list came from, or a function: `label('service.name')`, `sum(values[*].value)`,
/// avg, min, max, first, last, count.
pub fn evalField(a: std.mem.Allocator, expr_in: []const u8, cx: EvalCtx, why: *[]const u8) EvalError!Cell {
    var expr = std.mem.trim(u8, expr_in, " ");
    // 'text': a literal.
    if (expr.len >= 2 and expr[0] == '\'' and expr[expr.len - 1] == '\'') return .{ .str = expr[1 .. expr.len - 1] };
    // A trailing ? says the value may be missing (an empty answer): then it is empty, not an error.
    if (expr.len > 1 and expr[expr.len - 1] == '?') {
        expr = expr[0 .. expr.len - 1];
        return evalOne(a, expr, cx, why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Bad => return .none,
        };
    }
    return evalOne(a, expr, cx, why);
}

fn evalOne(a: std.mem.Allocator, expr: []const u8, cx: EvalCtx, why: *[]const u8) EvalError!Cell {
    if (std.mem.indexOfScalar(u8, expr, '(')) |open| if (expr.len > open + 1 and expr[expr.len - 1] == ')') {
        var name = expr[0..open];
        var base = cx.inner;
        if (name.len > 0 and name[0] == '$') {
            name = name[1..];
            base = cx.outer;
        }
        const arg = std.mem.trim(u8, expr[open + 1 .. expr.len - 1], " ");
        return function(a, name, arg, base, cx, why);
    };
    var base = cx.inner;
    var path = expr;
    if (path.len > 0 and path[0] == '$') {
        path = path[1..];
        base = cx.outer;
    }
    const v = resolve(a, base, path, why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Missing => return error.Bad,
    };
    return try cellOf(a, v, why);
}

fn cellOf(a: std.mem.Allocator, v: Value, why: *[]const u8) EvalError!Cell {
    return switch (v) {
        .null => .none,
        .bool => |b| .{ .str = if (b) "true" else "false" },
        .integer => |i| .{ .num = @floatFromInt(i) },
        .float => |f| .{ .num = f },
        .number_string => |s| .{ .num = std.fmt.parseFloat(f64, s) catch 0 },
        .string => |s| .{ .str = s },
        .array, .object => {
            why.* = try std.fmt.allocPrint(a, "the value is {s}, not a single value: pick a field inside it, or use sum(), last() or label()", .{kindOf(v)});
            return error.Bad;
        },
    };
}

fn function(a: std.mem.Allocator, name: []const u8, arg: []const u8, base: Value, cx: EvalCtx, why: *[]const u8) EvalError!Cell {
    if (std.mem.eql(u8, name, "label")) return label(a, arg, base, why);
    const Fn = enum { sum, avg, min, max, first, last, count };
    const f = std.meta.stringToEnum(Fn, name) orelse {
        why.* = try std.fmt.allocPrint(a, "\"{s}\" is not a function: use label, sum, avg, min, max, first, last or count", .{name});
        return error.Bad;
    };
    var p = arg;
    var b = base;
    if (p.len > 0 and p[0] == '$') {
        p = p[1..];
        b = cx.outer;
    }
    const list = resolve(a, b, p, why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Missing => return error.Bad,
    };
    if (list != .array) {
        why.* = try std.fmt.allocPrint(a, "{s}() needs a list, but \"{s}\" is {s}. Use [*] to take a field of every item", .{ name, p, kindOf(list) });
        return error.Bad;
    }
    const items = list.array.items;
    if (f == .count) return .{ .num = @floatFromInt(items.len) };
    if (items.len == 0) return if (f == .sum) .{ .num = 0 } else .none;
    if (f == .first) return cellOf(a, items[0], why);
    if (f == .last) return cellOf(a, items[items.len - 1], why);
    var total: f64 = 0;
    var n: usize = 0;
    var lo = std.math.inf(f64);
    var hi = -std.math.inf(f64);
    for (items) |it| {
        const c = try cellOf(a, it, why);
        const x = c.asNum() orelse continue;
        total += x;
        n += 1;
        lo = @min(lo, x);
        hi = @max(hi, x);
    }
    if (n == 0) return if (f == .sum) .{ .num = 0 } else .none;
    return .{ .num = switch (f) {
        .sum => total,
        .avg => total / @as(f64, @floatFromInt(n)),
        .min => lo,
        .max => hi,
        else => unreachable,
    } };
}

/// The value of a label on a series: SigNoz v5 lists them as `labels: [{key: {name}, value}]`.
fn label(a: std.mem.Allocator, arg: []const u8, base: Value, why: *[]const u8) EvalError!Cell {
    var name = std.mem.trim(u8, arg, " ");
    if (name.len >= 2 and (name[0] == '\'' or name[0] == '"') and name[name.len - 1] == name[0]) name = name[1 .. name.len - 1];
    if (base != .object) {
        why.* = try std.fmt.allocPrint(a, "label() needs a series (an object with \"labels\"), found {s}", .{kindOf(base)});
        return error.Bad;
    }
    const labels = base.object.get("labels") orelse {
        why.* = try std.fmt.allocPrint(a, "label('{s}'): this item has no \"labels\"", .{name});
        return error.Bad;
    };
    var have: std.Io.Writer.Allocating = .init(a);
    switch (labels) {
        .array => |arr| for (arr.items, 0..) |l, i| {
            if (l != .object) continue;
            const kv = l.object.get("key") orelse continue;
            if (kv != .object) continue;
            const nm = kv.object.get("name") orelse continue;
            if (nm != .string) continue;
            if (std.mem.eql(u8, nm.string, name)) {
                const val = l.object.get("value") orelse return .none;
                return cellOf(a, val, why);
            }
            have.writer.print("{s}{s}", .{ if (i > 0) ", " else "", nm.string }) catch return error.OutOfMemory;
        },
        .object => |o| {
            if (o.get(name)) |val| return cellOf(a, val, why);
            var it = o.iterator();
            var i: usize = 0;
            while (it.next()) |e| : (i += 1) have.writer.print("{s}{s}", .{ if (i > 0) ", " else "", e.key_ptr.* }) catch return error.OutOfMemory;
        },
        else => {},
    }
    why.* = try std.fmt.allocPrint(a, "label '{s}' not found. The labels are: {s}", .{ name, if (have.written().len == 0) "(none)" else have.written() });
    return error.Bad;
}

// ---- arithmetic for `compute`

const ArithError = error{ Bad, OutOfMemory };

/// `a / b * 100`, `max(a, 0)`, column names, numbers, `range_minutes`, `range_seconds`. A row with
/// a missing number, or a division by zero, gives null.
pub fn arith(a: std.mem.Allocator, expr: []const u8, t: Table, cells: []const Cell, env: Env, why: *[]const u8) ArithError!?f64 {
    var p: Parser = .{ .a = a, .s = expr, .t = t, .cells = cells, .env = env, .why = why };
    const v = try p.sum();
    p.skip();
    if (p.i != p.s.len) {
        why.* = try std.fmt.allocPrint(a, "unexpected \"{s}\" at {d}", .{ p.s[p.i..@min(p.s.len, p.i + 8)], p.i });
        return error.Bad;
    }
    return v;
}

const Parser = struct {
    a: std.mem.Allocator,
    s: []const u8,
    i: usize = 0,
    t: Table,
    cells: []const Cell,
    env: Env,
    why: *[]const u8,

    fn skip(p: *Parser) void {
        while (p.i < p.s.len and p.s[p.i] == ' ') p.i += 1;
    }

    fn sum(p: *Parser) ArithError!?f64 {
        var v = try p.product();
        while (true) {
            p.skip();
            if (p.i >= p.s.len or (p.s[p.i] != '+' and p.s[p.i] != '-')) return v;
            const op = p.s[p.i];
            p.i += 1;
            const r = try p.product();
            v = if (v != null and r != null) (if (op == '+') v.? + r.? else v.? - r.?) else null;
        }
    }

    fn product(p: *Parser) ArithError!?f64 {
        var v = try p.unary();
        while (true) {
            p.skip();
            if (p.i >= p.s.len or (p.s[p.i] != '*' and p.s[p.i] != '/')) return v;
            const op = p.s[p.i];
            p.i += 1;
            const r = try p.unary();
            if (v == null or r == null) {
                v = null;
            } else if (op == '*') {
                v = v.? * r.?;
            } else v = if (r.? == 0) null else v.? / r.?;
        }
    }

    fn unary(p: *Parser) ArithError!?f64 {
        p.skip();
        if (p.i < p.s.len and p.s[p.i] == '-') {
            p.i += 1;
            const v = try p.unary();
            return if (v) |x| -x else null;
        }
        return p.atom();
    }

    fn atom(p: *Parser) ArithError!?f64 {
        p.skip();
        if (p.i >= p.s.len) {
            p.why.* = "the expression ends too early";
            return error.Bad;
        }
        if (p.s[p.i] == '(') {
            p.i += 1;
            const v = try p.sum();
            p.skip();
            if (p.i >= p.s.len or p.s[p.i] != ')') {
                p.why.* = "a ( is not closed";
                return error.Bad;
            }
            p.i += 1;
            return v;
        }
        const start = p.i;
        if (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.') {
            while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.')) p.i += 1;
            return std.fmt.parseFloat(f64, p.s[start..p.i]) catch {
                p.why.* = try std.fmt.allocPrint(p.a, "\"{s}\" is not a number", .{p.s[start..p.i]});
                return error.Bad;
            };
        }
        while (p.i < p.s.len and (std.ascii.isAlphanumeric(p.s[p.i]) or p.s[p.i] == '_' or p.s[p.i] == '.')) p.i += 1;
        const name = p.s[start..p.i];
        if (name.len == 0) {
            p.why.* = try std.fmt.allocPrint(p.a, "unexpected \"{c}\" at {d}", .{ p.s[p.i], p.i });
            return error.Bad;
        }
        p.skip();
        if (p.i < p.s.len and p.s[p.i] == '(') return p.call(name);
        if (p.t.col(name)) |ci| return p.cells[ci].asNum();
        if (std.mem.eql(u8, name, "range_minutes")) return p.env.range_seconds / 60;
        if (std.mem.eql(u8, name, "range_seconds")) return p.env.range_seconds;
        var list: std.Io.Writer.Allocating = .init(p.a);
        for (p.t.cols, 0..) |c, i| list.writer.print("{s}{s}", .{ if (i > 0) ", " else "", c.name }) catch return error.OutOfMemory;
        p.why.* = try std.fmt.allocPrint(p.a, "\"{s}\" is not a column. The rows have: {s}. Also range_minutes and range_seconds", .{ name, list.written() });
        return error.Bad;
    }

    fn call(p: *Parser, name: []const u8) ArithError!?f64 {
        p.i += 1; // (
        const x = try p.sum();
        p.skip();
        var y: ?f64 = null;
        const two = std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max");
        if (two) {
            if (p.i >= p.s.len or p.s[p.i] != ',') {
                p.why.* = try std.fmt.allocPrint(p.a, "{s}() takes two values", .{name});
                return error.Bad;
            }
            p.i += 1;
            y = try p.sum();
            p.skip();
        } else if (!std.mem.eql(u8, name, "abs")) {
            p.why.* = try std.fmt.allocPrint(p.a, "\"{s}\" is not a function: use min, max or abs", .{name});
            return error.Bad;
        }
        if (p.i >= p.s.len or p.s[p.i] != ')') {
            p.why.* = "a ( is not closed";
            return error.Bad;
        }
        p.i += 1;
        if (x == null or (two and y == null)) return null;
        if (std.mem.eql(u8, name, "abs")) return @abs(x.?);
        return if (std.mem.eql(u8, name, "min")) @min(x.?, y.?) else @max(x.?, y.?);
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

const fx_logs_ts = @embedFile("fixtures/logs_timeseries.json");
const fx_logs_scalar = @embedFile("fixtures/logs_scalar.json");
const fx_traces = @embedFile("fixtures/traces_timeseries.json");
const fx_metrics = @embedFile("fixtures/metrics_timeseries.json");
const fx_raw = @embedFile("fixtures/logs_raw.json");

const T = struct {
    arena: std.heap.ArenaAllocator,

    fn init() T {
        return .{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    }
    fn deinit(t: *T) void {
        t.arena.deinit();
    }
    fn json(t: *T, text: []const u8) !Value {
        return std.json.parseFromSliceLeaky(Value, t.arena.allocator(), text, .{});
    }
    /// `steps_json` is a list of steps.
    fn run(t: *T, response: []const u8, steps_json: []const u8) !Table {
        const a = t.arena.allocator();
        const sv = try t.json(steps_json);
        const steps = try a.alloc(schema.Step, sv.array.items.len);
        for (sv.array.items, 0..) |x, i| steps[i] = .{ .op = std.meta.stringToEnum(schema.Op, x.object.get("op").?.string).?, .args = x };
        var traces: std.ArrayList(Trace) = .empty;
        var fail: Failure = .{};
        return try run_(a, try t.json(response), steps, .{ .range_seconds = 3600 }, &traces, &fail);
    }
    fn failure(t: *T, response: []const u8, steps_json: []const u8) !Failure {
        const a = t.arena.allocator();
        const sv = try t.json(steps_json);
        const steps = try a.alloc(schema.Step, sv.array.items.len);
        for (sv.array.items, 0..) |x, i| steps[i] = .{ .op = std.meta.stringToEnum(schema.Op, x.object.get("op").?.string).?, .args = x };
        var traces: std.ArrayList(Trace) = .empty;
        var fail: Failure = .{};
        if (run_(a, try t.json(response), steps, .{}, &traces, &fail)) |_| return error.TestExpectedError else |e| try testing.expectEqual(error.StepFailed, e);
        return fail;
    }
};
const run_ = run;

fn cellStr(a: std.mem.Allocator, c: Cell) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try writeCell(&w.writer, c);
    return w.written();
}

const sel_series = "{\"op\":\"select\",\"path\":\"data.data.results[0].aggregations[0].series\"}";

test "select follows a path through a logs time series answer" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"service\":\"label('service.name')\",\"n\":\"count(values)\"}}]");
    try testing.expectEqual(@as(usize, 3), tb.rows.len);
    try testing.expectEqualStrings("payments-api", tb.rows[0][0].str);
    try testing.expectEqual(@as(f64, 5), tb.rows[0][1].num);
    try testing.expectEqual(@as(f64, 2), tb.rows[1][1].num);
}

test "map sums a series and sort and top rank it" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"service\":\"label('service.name')\",\"errors\":\"sum(values[*].value)\"}}," ++
        "{\"op\":\"sort\",\"col\":\"errors\",\"order\":\"desc\"},{\"op\":\"top\",\"n\":2}]");
    try testing.expectEqual(@as(usize, 2), tb.rows.len);
    try testing.expectEqualStrings("payments-api", tb.rows[0][0].str);
    try testing.expectEqual(@as(f64, 68), tb.rows[0][1].num);
    try testing.expectEqualStrings("storefront", tb.rows[1][0].str);
    try testing.expectEqual(@as(f64, 41), tb.rows[1][1].num);
}

test "each makes one row per point, with the series label from the outside" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"each\":\"values\",\"fields\":{\"series\":\"$label('service.name')\",\"t\":\"timestamp\",\"v\":\"value\"}}]");
    try testing.expectEqual(@as(usize, 5 + 2 + 4), tb.rows.len);
    try testing.expectEqualStrings("checkout", tb.rows[5][0].str);
    try testing.expectEqual(@as(f64, 1797663600000), tb.rows[5][1].num);
}

test "a scalar answer maps by position" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_logs_scalar, "[{\"op\":\"select\",\"path\":\"data.data.results[0].data\"},{\"op\":\"map\",\"fields\":{\"service\":\"[0]\",\"errors\":\"[1]\"}}," ++
        "{\"op\":\"rate\",\"col\":\"errors\",\"per\":\"min\",\"as\":\"per_min\"},{\"op\":\"state\",\"col\":\"per_min\",\"warn\":0.5,\"crit\":1}]");
    try testing.expectEqual(@as(usize, 3), tb.rows.len);
    // 68 errors over 60 minutes.
    try testing.expectApproxEqAbs(@as(f64, 68.0 / 60.0), tb.rows[0][2].num, 1e-9);
    try testing.expectEqualStrings("crit", tb.rows[0][3].str);
    try testing.expectEqualStrings("warn", tb.rows[1][3].str); // 41 / 60 = 0.68
    try testing.expectEqualStrings("ok", tb.rows[2][3].str);
}

test "traces: two aggregations, unit, compute" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_traces, "[{\"op\":\"select\",\"path\":\"data.data.results[0].aggregations[0].series\"}," ++
        "{\"op\":\"map\",\"fields\":{\"service\":\"label('service.name')\",\"p99\":\"max(values[*].value)\"}}," ++
        "{\"op\":\"unit\",\"col\":\"p99\",\"from\":\"ns\",\"to\":\"ms\"},{\"op\":\"compute\",\"as\":\"p99_s\",\"expr\":\"p99 / 1000\"}]");
    try testing.expectApproxEqAbs(@as(f64, 2117.41466453), tb.rows[0][1].num, 1e-6);
    try testing.expectEqualStrings("ms", tb.cols[1].unit);
    try testing.expectApproxEqAbs(@as(f64, 2.11741466453), tb.rows[0][2].num, 1e-9);
}

test "metrics: group several rows by label" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_metrics, "[{\"op\":\"select\",\"path\":\"data.data.results[0].aggregations[0].series\"}," ++
        "{\"op\":\"map\",\"each\":\"values\",\"fields\":{\"ns\":\"$label('k8s.namespace.name')\",\"v\":\"value\"}}," ++
        "{\"op\":\"group\",\"by\":[\"ns\"],\"agg\":[{\"col\":\"v\",\"fn\":\"avg\",\"as\":\"cpu\"},{\"col\":\"v\",\"fn\":\"count\",\"as\":\"points\"},{\"col\":\"v\",\"fn\":\"last\",\"as\":\"now\"}]}]");
    try testing.expectEqual(@as(usize, 2), tb.rows.len);
    try testing.expectEqualStrings("payments", tb.rows[0][0].str);
    try testing.expectApproxEqAbs(@as(f64, (4.136 + 4.222 + 5.095 + 5.352) / 4.0), tb.rows[0][1].num, 1e-9);
    try testing.expectEqual(@as(f64, 4), tb.rows[0][2].num);
    try testing.expectEqual(@as(f64, 5.352), tb.rows[0][3].num);
}

test "raw logs: keys with dots, filter, sum by pod" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_raw, "[{\"op\":\"select\",\"path\":\"data.data.results[0].rows\"}," ++
        "{\"op\":\"map\",\"fields\":{\"pod\":\"data.resources_string[\\\"k8s.pod.name\\\"]\",\"msg\":\"data.body.message\",\"status\":\"data.attributes_number.status_code\",\"one\":\"data.severity_number\"}}," ++
        "{\"op\":\"filter\",\"col\":\"status\",\"is\":\">=\",\"value\":400},{\"op\":\"group\",\"by\":[\"pod\"],\"agg\":[{\"col\":\"status\",\"fn\":\"count\",\"as\":\"errors\"}]}," ++
        "{\"op\":\"sort\",\"col\":\"errors\",\"order\":\"desc\"}]");
    try testing.expectEqual(@as(usize, 2), tb.rows.len);
    try testing.expectEqualStrings("payments-api-58d5fc69c8-aaaaa", tb.rows[0][0].str);
    try testing.expectEqual(@as(f64, 2), tb.rows[0][1].num);
}

test "sum totals all rows, or per group" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(fx_logs_scalar, "[{\"op\":\"select\",\"path\":\"data.data.results[0].data\"},{\"op\":\"map\",\"fields\":{\"service\":\"[0]\",\"errors\":\"[1]\"}},{\"op\":\"sum\",\"col\":\"errors\",\"as\":\"total\"}]");
    try testing.expectEqual(@as(usize, 1), tb.rows.len);
    try testing.expectEqual(@as(f64, 111), tb.rows[0][0].num);
    try testing.expectEqualStrings("total", tb.cols[0].name);
}

test "filter tests: numbers, text, exists" {
    var t = T.init();
    defer t.deinit();
    const base = "[{\"op\":\"select\",\"path\":\"data.data.results[0].data\"},{\"op\":\"map\",\"fields\":{\"service\":\"[0]\",\"errors\":\"[1]\"}},";
    const cases = [_]struct { f: []const u8, n: usize }{
        .{ .f = "{\"op\":\"filter\",\"col\":\"errors\",\"is\":\">\",\"value\":40}", .n = 2 },
        .{ .f = "{\"op\":\"filter\",\"col\":\"errors\",\"is\":\"<=\",\"value\":2}", .n = 1 },
        .{ .f = "{\"op\":\"filter\",\"col\":\"service\",\"is\":\"contains\",\"value\":\"ment\"}", .n = 1 },
        .{ .f = "{\"op\":\"filter\",\"col\":\"service\",\"is\":\"startswith\",\"value\":\"s\"}", .n = 1 },
        .{ .f = "{\"op\":\"filter\",\"col\":\"service\",\"is\":\"!=\",\"value\":\"checkout\"}", .n = 2 },
        .{ .f = "{\"op\":\"filter\",\"col\":\"errors\",\"is\":\"exists\"}", .n = 3 },
    };
    for (cases) |cs| {
        const tb = try t.run(fx_logs_scalar, try std.fmt.allocPrint(t.arena.allocator(), "{s}{s}]", .{ base, cs.f }));
        try testing.expectEqual(cs.n, tb.rows.len);
    }
}

test "unit converts within a kind and refuses across kinds" {
    try testing.expectEqual(@as(f64, 1e-6), factor("ns", "ms").?);
    try testing.expectEqual(@as(f64, 100), factor("ratio", "%").?);
    try testing.expectEqual(@as(f64, 1.0 / 1024.0), factor("B", "KiB").?);
    try testing.expect(factor("ns", "MB") == null);
    try testing.expect(factor("ns", "furlong") == null);
}

test "compute: precedence, functions, missing numbers, zero division" {
    var t = T.init();
    defer t.deinit();
    const a = t.arena.allocator();
    const cols = [_]Column{ .{ .name = "a" }, .{ .name = "b" } };
    const row = [_]Cell{ .{ .num = 6 }, .{ .num = 4 } };
    const tb: Table = .{ .cols = &cols };
    var why: []const u8 = "";
    try testing.expectEqual(@as(?f64, 14), try arith(a, "a + b * 2", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, 20), try arith(a, "(a + b) * 2", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, 150), try arith(a, "a / b * 100", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, 4), try arith(a, "min(a, b)", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, 2), try arith(a, "abs(b - a)", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, -6), try arith(a, "-a", tb, &row, .{}, &why));
    try testing.expectEqual(@as(?f64, 60), try arith(a, "a * range_minutes", tb, &row, .{ .range_seconds = 600 }, &why));
    try testing.expect((try arith(a, "a / 0", tb, &row, .{}, &why)) == null);
    const gap = [_]Cell{ .none, .{ .num = 4 } };
    try testing.expect((try arith(a, "a + b", tb, &gap, .{}, &why)) == null);
    try testing.expectError(error.Bad, arith(a, "a +", tb, &row, .{}, &why));
    try testing.expectError(error.Bad, arith(a, "zzz", tb, &row, .{}, &why));
    try testing.expect(std.mem.indexOf(u8, why, "The rows have: a, b") != null);
    try testing.expectError(error.Bad, arith(a, "(a", tb, &row, .{}, &why));
    try testing.expectError(error.Bad, arith(a, "a b", tb, &row, .{}, &why));
    try testing.expectError(error.Bad, arith(a, "sqrt(a)", tb, &row, .{}, &why));
}

test "failures name the step and what was there" {
    var t = T.init();
    defer t.deinit();
    var f = try t.failure(fx_logs_ts, "[{\"op\":\"select\",\"path\":\"data.data.results[0].series\"}]");
    try testing.expectEqual(@as(usize, 1), f.step);
    try testing.expectEqualStrings("select", f.op);
    try testing.expect(std.mem.indexOf(u8, f.msg, "\"series\" not found. It has: queryName, aggregations") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"service\":\"label('service')\"}}]");
    try testing.expectEqual(@as(usize, 2), f.step);
    try testing.expect(std.mem.indexOf(u8, f.msg, "The labels are: service.name") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"service\":\"label('service.name')\"}},{\"op\":\"sort\",\"col\":\"nope\"}]");
    try testing.expectEqual(@as(usize, 3), f.step);
    try testing.expect(std.mem.indexOf(u8, f.msg, "The rows have: service") != null);

    f = try t.failure(fx_logs_ts, "[{\"op\":\"sort\",\"col\":\"a\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "add a \"map\" step") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ "]");
    try testing.expectEqual(@as(usize, 0), f.step);
    try testing.expect(std.mem.indexOf(u8, f.msg, "ends with JSON") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"v\":\"values\"}}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "not a single value") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"v\":\"label('service.name')\"}},{\"op\":\"select\",\"path\":\"x\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "select works on the answer's JSON") != null);

    f = try t.failure(fx_logs_ts, "[" ++ sel_series ++ ",{\"op\":\"map\",\"each\":\"nope\",\"fields\":{\"v\":\"value\"}}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "each \"nope\"") != null);

    f = try t.failure(fx_logs_ts, "[]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "no \"transform\"") != null);
}

test "bad input: wrong shapes never crash" {
    var t = T.init();
    defer t.deinit();
    // An error answer from SigNoz is JSON without the expected path.
    var f = try t.failure("{\"status\":\"error\",\"error\":{\"code\":\"invalid_input\",\"message\":\"bad\"}}", "[{\"op\":\"select\",\"path\":\"data.data.results\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "\"data\" not found. It has: status, error") != null);
    f = try t.failure("[1,2]", "[{\"op\":\"select\",\"path\":\"a.b\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "needs an object, found a list") != null);
    f = try t.failure("{\"a\":[1]}", "[{\"op\":\"select\",\"path\":\"a[3]\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "past the end") != null);
    f = try t.failure("{\"a\":5}", "[{\"op\":\"select\",\"path\":\"a\"},{\"op\":\"map\",\"fields\":{\"x\":\"y\"}}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "single value") != null);
    f = try t.failure("{\"a\":[]}", "[{\"op\":\"select\",\"path\":\"a[*]\"},{\"op\":\"map\",\"fields\":{\"x\":\"y\"}},{\"op\":\"unit\",\"col\":\"x\",\"from\":\"ns\",\"to\":\"MB\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "cannot convert") != null);
    // An empty list is fine: zero rows.
    const tb = try t.run("{\"a\":[]}", "[{\"op\":\"select\",\"path\":\"a\"},{\"op\":\"map\",\"fields\":{\"x\":\"y\"}}]");
    try testing.expectEqual(@as(usize, 0), tb.rows.len);
}

test "wildcard paths flatten lists and traces describe each step" {
    var t = T.init();
    defer t.deinit();
    const a = t.arena.allocator();
    const v = try t.json(fx_traces);
    var why: []const u8 = "";
    const both = try resolve(a, v, "data.data.results[0].aggregations[*].series", &why);
    try testing.expectEqual(@as(usize, 4), both.array.items.len);
    const steps_v = try t.json("[" ++ sel_series ++ ",{\"op\":\"map\",\"fields\":{\"service\":\"label('service.name')\"}}]");
    const steps = [_]schema.Step{ .{ .op = .select, .args = steps_v.array.items[0] }, .{ .op = .map, .args = steps_v.array.items[1] } };
    var traces: std.ArrayList(Trace) = .empty;
    var fail: Failure = .{};
    _ = try run(a, try t.json(fx_logs_ts), &steps, .{}, &traces, &fail);
    try testing.expectEqual(@as(usize, 2), traces.items.len);
    try testing.expectEqualStrings("3 items", traces.items[0].out);
    try testing.expect(std.mem.startsWith(u8, traces.items[1].out, "3 rows · {service: payments-api}"));
    try testing.expectEqualStrings("fields {\"service\":\"label('service.name')\"}", traces.items[1].arg);
}

test "sort puts missing values last and keeps equal rows in order" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run("{\"r\":[{\"k\":\"a\",\"v\":2},{\"k\":\"b\",\"v\":null},{\"k\":\"c\",\"v\":2},{\"k\":\"d\",\"v\":9}]}", "[{\"op\":\"select\",\"path\":\"r\"},{\"op\":\"map\",\"fields\":{\"k\":\"k\",\"v\":\"v\"}},{\"op\":\"sort\",\"col\":\"v\",\"order\":\"desc\"}]");
    try testing.expectEqualStrings("d", tb.rows[0][0].str);
    try testing.expectEqualStrings("a", tb.rows[1][0].str);
    try testing.expectEqualStrings("c", tb.rows[2][0].str);
    try testing.expectEqualStrings("b", tb.rows[3][0].str);
    _ = try cellStr(t.arena.allocator(), tb.rows[0][1]);
}

test "the row limit stops a runaway map" {
    var t = T.init();
    defer t.deinit();
    const a = t.arena.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll("{\"r\":[");
    for (0..schema.limits.rows + 1) |i| try w.writer.print("{s}{{\"v\":{d}}}", .{ if (i > 0) "," else "", i });
    try w.writer.writeAll("]}");
    const f = try t.failure(w.written(), "[{\"op\":\"select\",\"path\":\"r\"},{\"op\":\"map\",\"fields\":{\"v\":\"v\"}}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "more than 5000 rows") != null);
}

test "state respects lower_is_worse" {
    try testing.expectEqualStrings("crit", stateOf(0.5, 0.9, 0.7, true));
    try testing.expectEqualStrings("warn", stateOf(0.8, 0.9, 0.7, true));
    try testing.expectEqualStrings("ok", stateOf(0.95, 0.9, 0.7, true));
    try testing.expectEqualStrings("ok", stateOf(null, 1, 2, false));
}

const multi_answer =
    \\{"data":{"data":{"results":[
    \\ {"queryName":"lag","data":[["pg-1",0.5],["pg-2",31]]},
    \\ {"queryName":"conns","data":[["pg-2",196],["pg-1",7]]},
    \\ {"queryName":"cache","data":[[97.2]]}]}}}
;

test "a [queryName=x] path picks a result by name, whatever the order" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(multi_answer, "[{\"op\":\"select\",\"path\":\"data.data\"},{\"op\":\"map\",\"fields\":{\"cache\":\"results[queryName=cache].data[0][0]\"}}]");
    try testing.expectEqual(@as(f64, 97.2), tb.rows[0][0].num);
    const f = try t.failure(multi_answer, "[{\"op\":\"select\",\"path\":\"data.data.results[queryName=nope].data\"}]");
    try testing.expect(std.mem.indexOf(u8, f.msg, "no item of the list has queryName \"nope\"") != null);
}

test "join adds a column from a second result, matched by key" {
    var t = T.init();
    defer t.deinit();
    const tb = try t.run(multi_answer, "[{\"op\":\"select\",\"path\":\"data.data.results[queryName=lag].data\"},{\"op\":\"map\",\"fields\":{\"pod\":\"[0]\",\"lag\":\"[1]\"}}," ++
        "{\"op\":\"join\",\"path\":\"data.data.results[queryName=conns].data\",\"on\":\"pod\",\"as\":\"conns\"}]");
    try testing.expectEqual(@as(usize, 3), tb.cols.len);
    try testing.expectEqual(@as(f64, 7), tb.rows[0][2].num);
    try testing.expectEqual(@as(f64, 196), tb.rows[1][2].num);
}

test "literals, optional values, append and parent build a topology" {
    var t = T.init();
    defer t.deinit();
    const answer =
        \\{"data":{"data":{"results":[
        \\ {"queryName":"pods","data":[["pg-1","ha"],["pg-2","ha"],["solo-1","solo"]]},
        \\ {"queryName":"role","data":[["pg-1",1],["pg-2",0],["solo-1",0]]},
        \\ {"queryName":"users","data":[["app","pg-2",40]]},
        \\ {"queryName":"empty","data":[]}]}}}
    ;
    const tb = try t.run(answer, "[{\"op\":\"select\",\"path\":\"data.data.results[queryName=pods].data\"}," ++
        "{\"op\":\"map\",\"fields\":{\"pod\":\"[0]\",\"cluster\":\"[1]\",\"kind\":\"'pod'\",\"conns\":\"[2]?\"}}," ++
        "{\"op\":\"join\",\"path\":\"data.data.results[queryName=role].data\",\"on\":\"pod\",\"as\":\"recovery\"}," ++
        "{\"op\":\"compute\",\"as\":\"x\",\"expr\":\"recovery\"}," ++
        "{\"op\":\"parent\",\"by\":\"cluster\",\"name\":\"pod\",\"where\":\"kind\",\"is\":\"nothing\",\"as\":\"from\"}," ++
        "{\"op\":\"append\",\"path\":\"data.data.results[queryName=users].data\",\"fields\":{\"pod\":\"[0]\",\"from\":\"[1]\",\"kind\":\"'client'\",\"conns\":\"[2]\"}}]");
    try testing.expectEqual(@as(usize, 4), tb.rows.len);
    try testing.expectEqualStrings("client", tb.rows[3][2].str);
    try testing.expectEqualStrings("pg-2", tb.rows[3][tb.col("from").?].str);
    try testing.expectEqual(@as(f64, 40), tb.rows[3][3].num);
    try testing.expect(tb.rows[0][3] == .none);
}

test "parent links a replica to the primary of its group" {
    var t = T.init();
    defer t.deinit();
    const answer = "{\"r\":[[\"pg-1\",\"ha\",\"replica\"],[\"pg-2\",\"ha\",\"primary\"],[\"solo\",\"s\",\"primary\"]]}";
    const tb = try t.run(answer, "[{\"op\":\"select\",\"path\":\"r\"},{\"op\":\"map\",\"fields\":{\"pod\":\"[0]\",\"cluster\":\"[1]\",\"role\":\"[2]\"}}," ++
        "{\"op\":\"parent\",\"by\":\"cluster\",\"name\":\"pod\",\"where\":\"role\",\"is\":\"primary\",\"as\":\"from\"}]");
    try testing.expectEqualStrings("pg-2", tb.rows[0][3].str);
    try testing.expect(tb.rows[1][3] == .none);
    try testing.expect(tb.rows[2][3] == .none);
}
