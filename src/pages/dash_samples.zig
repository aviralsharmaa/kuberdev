//! The sample data of the widget page: one small table per widget, made once.
const std = @import("std");
const schema = @import("../dashboards/schema.zig");
const tf = @import("../dashboards/transform.zig");

pub const Sample = struct { widget: schema.Widget, table: tf.Table, about: []const u8 };

var list: [11]Sample = undefined;
var built = false;

pub fn all() []const Sample {
    if (!built) build() catch return &.{};
    return &list;
}

fn s(x: []const u8) tf.Cell {
    return .{ .str = x };
}
fn n(x: f64) tf.Cell {
    return .{ .num = x };
}

fn table(a: std.mem.Allocator, cols: []const []const u8, rows: []const []const tf.Cell) !tf.Table {
    const cs = try a.alloc(tf.Column, cols.len);
    for (cols, 0..) |c, i| cs[i] = .{ .name = c };
    const rs = try a.alloc([]const tf.Cell, rows.len);
    for (rows, 0..) |r, i| rs[i] = try a.dupe(tf.Cell, r);
    return .{ .cols = cs, .rows = rs };
}

fn build() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    const a = arena.allocator();
    const W = struct {
        fn of(al: std.mem.Allocator, json: []const u8) !schema.Widget {
            const v = try std.json.parseFromSliceLeaky(std.json.Value, al, json, .{});
            return .{ .kind = std.meta.stringToEnum(schema.WidgetKind, v.object.get("type").?.string).?, .obj = v };
        }
    };
    // A series, newest point first, as SigNoz sometimes sends it.
    var pts: std.ArrayList([]const tf.Cell) = .empty;
    for (0..40) |i| {
        const x: f64 = @floatFromInt(i);
        const spike: f64 = if (i > 28 and i < 36) 26 else 0;
        try pts.append(a, try a.dupe(tf.Cell, &.{ s("p99"), n(1797660000000 + x * 90000), n(20 + 9 * @sin(x / 3) + 6 * @cos(x / 7) + spike + @as(f64, @floatFromInt((i * 37) % 11))) }));
        try pts.append(a, try a.dupe(tf.Cell, &.{ s("p50"), n(1797660000000 + x * 90000), n((14 + 4 * @sin(x / 3) + @as(f64, @floatFromInt((i * 17) % 5))) * 0.9) }));
    }
    var heat: std.ArrayList([]const tf.Cell) = .empty;
    for (0..24) |x| {
        for ([_][]const u8{ "<100ms", "<500ms", "<1s", ">1s" }, 0..) |b, y| {
            const xf: f64 = @floatFromInt(x);
            const yf: f64 = @floatFromInt(y);
            try heat.append(a, try a.dupe(tf.Cell, &.{ n(xf), s(b), n(@max(0, 40 - yf * 11 + 7 * @sin(xf / 2 + yf) + (if (x > 15 and y > 1) @as(f64, 20) else @as(f64, 0)))) }));
        }
    }
    list = .{
        .{ .widget = try W.of(a, "{\"type\":\"stat\",\"value\":\"p99\",\"unit\":\"ms\",\"sub\":\"above 300 ms target\",\"warn\":300,\"crit\":1000}"), .table = try table(a, &.{"p99"}, &.{&.{n(412)}}), .about = "value · unit · warn and crit · a line of text" },
        .{ .widget = try W.of(a, "{\"type\":\"timeseries\",\"x\":\"t\",\"y\":\"v\",\"series\":\"series\",\"threshold\":45}"), .table = try table(a, &.{ "series", "t", "v" }, pts.items), .about = "1 to 6 lines · a threshold line · the range from the header" },
        .{ .widget = try W.of(a, "{\"type\":\"bar\",\"label\":\"service\",\"value\":\"errors\",\"state\":\"state\"}"), .table = try table(a, &.{ "service", "errors", "state" }, &.{ &.{ s("payments-worker"), n(22), s("crit") }, &.{ s("payments-api"), n(9), s("warn") }, &.{ s("checkout"), n(4), s("ok") } }), .about = "a label and a value per bar · colored by a state column" },
        .{ .widget = try W.of(a, "{\"type\":\"table\",\"columns\":[\"route\",\"p99\",\"req\"],\"state\":\"state\"}"), .table = try table(a, &.{ "route", "p99", "req", "state" }, &.{ &.{ s("POST /v1/charge"), n(890), n(1200), s("crit") }, &.{ s("GET /v1/cart"), n(310), n(8400), s("warn") }, &.{ s("GET /v1/health"), n(4), n(3600), s("ok") } }), .about = "the columns you name · a state column colors the row" },
        .{ .widget = try W.of(a, "{\"type\":\"statusgrid\",\"label\":\"pod\",\"value\":\"errors\",\"state\":\"state\"}"), .table = try table(a, &.{ "pod", "errors", "state" }, &.{ &.{ s("x2kd"), n(188), s("crit") }, &.{ s("q8lm"), n(26), s("crit") }, &.{ s("api-1"), n(6), s("warn") }, &.{ s("m3nq"), n(0), s("ok") }, &.{ s("v7aa"), n(0), s("ok") }, &.{ s("api-2"), n(0), s("ok") } }), .about = "one cell per pod or service · worst first" },
        .{ .widget = try W.of(a, "{\"type\":\"gauge\",\"value\":\"cpu\",\"unit\":\"%\",\"warn\":75,\"crit\":90}"), .table = try table(a, &.{"cpu"}, &.{&.{n(78)}}), .about = "a value against a max · amber above the 75% line" },
        .{ .widget = try W.of(a, "{\"type\":\"heatmap\",\"x\":\"t\",\"y\":\"bucket\",\"value\":\"n\"}"), .table = try table(a, &.{ "t", "bucket", "n" }, heat.items), .about = "time by bucket · how latency spreads" },
        .{ .widget = try W.of(a, "{\"type\":\"toplist\",\"label\":\"service\",\"value\":\"errors\",\"unit\":\"errors\"}"), .table = try table(a, &.{ "service", "errors" }, &.{ &.{ s("payments-worker"), n(188) }, &.{ s("payments-api"), n(6) }, &.{ s("checkout"), n(2) } }), .about = "the top n items and their values" },
        .{ .widget = try W.of(a, "{\"type\":\"verdict\",\"checks\":[{\"label\":\"Replica lag\",\"col\":\"lag\",\"warn\":5,\"crit\":30,\"unit\":\"s\",\"why\":\"A replica far behind loses data if the primary fails.\",\"check\":\"Which replica, and its disk or network.\"},{\"label\":\"Deadlocks\",\"col\":\"dead\",\"warn\":1,\"crit\":5},{\"label\":\"Cache hit\",\"col\":\"cache\",\"warn\":97,\"crit\":90,\"lower_is_worse\":true,\"unit\":\"%\"}]}"), .table = try table(a, &.{ "lag", "dead", "cache" }, &.{&.{ n(41), n(0), n(98.2) }}), .about = "checks against one row of numbers · worst first, with why and what to check" },
        .{ .widget = try W.of(a, "{\"type\":\"graph\",\"node\":\"pod\",\"parent\":\"from\",\"sub\":\"role\",\"edge_value\":\"lag\",\"edge_unit\":\"s\",\"edge_warn\":5,\"edge_crit\":30,\"health\":[{\"col\":\"cpu\",\"warn\":75,\"crit\":90}]}"), .table = try table(a, &.{ "pod", "from", "role", "lag", "cpu" }, &.{ &.{ s("pg-2"), .none, s("primary"), .none, n(40) }, &.{ s("pg-1"), s("pg-2"), s("replica"), n(0.4), n(20) }, &.{ s("pg-10"), s("pg-2"), s("replica"), n(41), n(93) } }), .about = "nodes and arrows · colored by health · hover lights the neighbours" },
        .{ .widget = try W.of(a, "{\"type\":\"text\",\"text\":\"Runbook: restart the worker first,\\nthen check the queue depth.\"}"), .table = .{}, .about = "static text: needs no query" },
    };
    built = true;
}
