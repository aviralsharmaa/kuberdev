//! The three shipped examples, run end to end against answers SigNoz really gave (fixtures,
//! made anonymous): request body, transform, widget rows. If an example stops working, an agent
//! that copies it ships a broken dashboard.
const std = @import("std");
const schema = @import("schema.zig");
const query = @import("query.zig");
const tf = @import("transform.zig");
const view = @import("view.zig");
const store = @import("store.zig");
const Value = std.json.Value;

const Fx = struct { id: []const u8, file: []const u8, text: []const u8 };

fn fx(comptime id: []const u8, comptime file: []const u8) Fx {
    return .{ .id = id, .file = file, .text = @embedFile("fixtures/" ++ file) };
}

const service_health = [_]Fx{
    fx("requests", "scalar_one.json"),
    fx("error-rate", "scalar_two.json"),
    fx("p99", "scalar_one.json"),
    fx("fast", "scalar_two.json"),
    fx("latency", "traces_timeseries.json"),
    fx("errors-by-service", "logs_scalar.json"),
    fx("slowest", "scalar_ops.json"),
};
const pod_logs = [_]Fx{
    fx("errors", "scalar_one.json"),
    fx("per-minute", "scalar_one.json"),
    fx("over-time", "logs_timeseries.json"),
    fx("pods", "logs_scalar.json"),
    fx("services", "logs_scalar.json"),
    fx("latest", "logs_raw.json"),
};
const alb = [_]Fx{
    fx("requests", "scalar_one.json"),
    fx("share-5xx", "scalar_two.json"),
    fx("target-time", "scalar_one.json"),
    fx("by-status", "alb_status_timeseries.json"),
    fx("hosts-5xx", "logs_scalar.json"),
};

fn runExample(example: usize, fixtures: []const Fx) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ex = store.examples[example];
    const d = schema.parse(a, "x", ex.text).ok;
    try std.testing.expectEqual(fixtures.len, d.panels.len);
    for (d.panels, fixtures) |p, f| {
        errdefer std.debug.print("example {s}, panel {s}\n", .{ ex.name, p.id });
        try std.testing.expectEqualStrings(f.id, p.id);
        // The request body: every placeholder is filled, for one namespace and for none.
        for ([_][]const []const u8{ &.{"payments"}, &.{} }) |ns| {
            var why: []const u8 = "";
            const body = try query.body(a, p.query.?, .{ .now_ms = 1_800_000_000_000, .range = .h1, .namespaces = ns, .context = "prod-use1" }, &why);
            try std.testing.expect(std.mem.indexOf(u8, body, "{{") == null);
            try std.testing.expect(std.mem.indexOf(u8, body, "\"start\":1799996400000") != null);
        }
        // The transform on a real answer, then the widget on its rows.
        const resp = try std.json.parseFromSliceLeaky(Value, a, f.text, .{});
        var traces: std.ArrayList(tf.Trace) = .empty;
        var fail: tf.Failure = .{};
        const t = tf.run(a, resp, p.steps, .{ .range_seconds = 3600 }, &traces, &fail) catch |e| {
            std.debug.print("step {d} {s}: {s}\n", .{ fail.step, fail.op, fail.msg });
            return e;
        };
        if (view.checkColumns(a, p.widget, t)) |why| {
            std.debug.print("{s}\n", .{why});
            return error.TestUnexpectedResult;
        }
        switch (p.widget.kind) {
            .stat => {
                const s = try view.stat(a, p.widget, t);
                try std.testing.expect(s.value != null);
            },
            .gauge => {
                const g = try view.gauge(a, p.widget, t);
                try std.testing.expect(g.frac > 0);
            },
            .bar, .toplist => try std.testing.expect((try view.items(a, p.widget, t, 10)).len > 0),
            .statusgrid => try std.testing.expect((try view.items(a, p.widget, t, 48)).len > 0),
            .table => try std.testing.expect((try view.table(a, p.widget, t)).rows.len > 0),
            .timeseries => {
                const c = try view.chart(a, p.widget, t);
                try std.testing.expect(c.lines.len > 0 and c.lines[0].points.len > 1);
            },
            // The diagnosis widgets are tested in view_ext.zig; no shipped example uses them.
            .heatmap, .text, .verdict, .graph => {},
        }
    }
}

test "service health example works on real answers" {
    try runExample(0, &service_health);
}

test "pod error logs example works on real answers" {
    try runExample(1, &pod_logs);
}

test "ingress and ALB example works on real answers" {
    try runExample(2, &alb);
}

test "the error rate example reads 254 of 365097 as 0.07 %" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = schema.parse(a, "x", store.examples[0].text).ok;
    const p = d.panels[1];
    const resp = try std.json.parseFromSliceLeaky(Value, a, service_health[1].text, .{});
    var traces: std.ArrayList(tf.Trace) = .empty;
    var fail: tf.Failure = .{};
    const t = try tf.run(a, resp, p.steps, .{}, &traces, &fail);
    const s = try view.stat(a, p.widget, t);
    try std.testing.expectEqualStrings("0.07", s.text);
    try std.testing.expectEqualStrings("%", s.unit);
    try std.testing.expectEqual(view.Sev.ok, s.sev);
}
