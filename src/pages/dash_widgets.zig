//! The nine dashboard widgets, drawn from the view models of dashboards/view.zig. Colors only
//! ever come from ui_theme, so a style file restyles them. Time series are a myzig canvas: a
//! path per line, rasterized only when the numbers change.
const std = @import("std");
const ui = @import("myzig").ui;
const th = @import("../ui_theme.zig");
const schema = @import("../dashboards/schema.zig");
const tf = @import("../dashboards/transform.zig");
const view = @import("../dashboards/view.zig");

pub fn sevColor(s: view.Sev) ui.Color {
    return switch (s) {
        .none, .ok => th.bone2,
        .warn => th.warn,
        .crit => th.crit,
    };
}

fn glyph(s: view.Sev) []const u8 {
    return switch (s) {
        .none => "",
        .ok => "□ ",
        .warn => "▲ ",
        .crit => "■ ",
    };
}

/// The widget `w` on `t`, in a box `bw` by `bh` points (inside the panel's padding).
pub fn draw(c: *ui.Context, w: schema.Widget, t: tf.Table, bw: f32, bh: f32) void {
    const a = c.alloc();
    switch (w.kind) {
        .stat => stat(c, view.stat(a, w, t) catch return),
        .gauge => gauge(c, view.gauge(a, w, t) catch return),
        .bar => bars(c, view.items(a, w, t, 10) catch return, bw, bh),
        .toplist => topList(c, view.items(a, w, t, 10) catch return, bh),
        .statusgrid => statusGrid(c, view.items(a, w, t, 48) catch return, bw, bh),
        .table => table(c, view.table(a, w, t) catch return, bw, bh),
        .timeseries => timeSeries(c, view.chart(a, w, t) catch return, bw, bh, w),
        .heatmap => heatMap(c, view.heat(a, w, t) catch return, bw, bh),
        .text => text(c, view.fieldStr(w, "text"), bw),
    }
}

// ---------------------------------------------------------------- stat, gauge

fn stat(c: *ui.Context, v: view.Stat) void {
    const col = if (v.sev == .warn or v.sev == .crit) sevColor(v.sev) else th.bone;
    {
        var row = ui.div(c).row().itemsEnd().pt(6);
        defer row.end();
        ui.text(c, v.text, .{ .size = 46, .weight = .bold, .family = th.num_family, .color = col });
        if (v.unit.len > 0) ui.text(c, c.print(" {s}", .{v.unit}), .{ .size = 20, .weight = .bold, .family = th.num_family, .color = th.bone4 });
    }
    if (v.sub.len > 0 or v.sev == .warn or v.sev == .crit) {
        var d = ui.div(c).pt(6);
        defer d.end();
        ui.text(c, c.print("{s}{s}", .{ glyph(v.sev), v.sub }), .{ .size = 11, .mono = true, .color = if (v.sev == .warn or v.sev == .crit) sevColor(v.sev) else th.bone3, .wrap = true });
    }
}

fn gaugeTicks(c: *ui.Context, on: usize, color: ui.Color) void {
    for (0..60) |i| {
        const a = @as(f32, @floatFromInt(i)) / 60 * std.math.tau - std.math.pi / 2.0;
        const r0: f32 = if (i == 45) 25 else 31;
        const wd: f32 = if (i == 45) 1.4 else 2.2;
        const col = if (i == 45) th.sig else if (i < on) color else th.ink4;
        ui.column(c, .{
            .absolute = true,
            .offset = .{ .x = 42 + @cos(a) * r0, .y = 42 + @sin(a) * r0 - wd / 2 },
            .width = .{ .px = 40 - r0 },
            .height = .{ .px = wd },
            .background = col,
            .transform = ui.Affine.rotation(a * 180 / std.math.pi),
            .transform_origin = .{ .x = 0, .y = 0.5 },
        });
        ui.end(c);
    }
}

fn gauge(c: *ui.Context, g: view.Gauge) void {
    var row = ui.div(c).row().gap(14).itemsCenter().pt(2);
    defer row.end();
    {
        var box = ui.div(c).size(84, 84);
        defer box.end();
        const col = if (g.sev == .warn or g.sev == .crit) sevColor(g.sev) else th.bone;
        gaugeTicks(c, @intFromFloat(@round(g.frac * 60)), col);
    }
    var txt = ui.div(c).column().gap(4);
    defer txt.end();
    var line = ui.div(c).row().itemsEnd();
    ui.text(c, g.text, .{ .size = 34, .weight = .bold, .family = th.num_family, .color = if (g.sev == .warn or g.sev == .crit) sevColor(g.sev) else th.bone });
    if (g.unit.len > 0) ui.text(c, c.print(" {s}", .{g.unit}), .{ .size = 16, .weight = .bold, .family = th.num_family, .color = th.bone4 });
    line.end();
    th.mono(c, c.print("of {d:.0}", .{g.max}), 10.5, th.bone4);
}

// ---------------------------------------------------------------- bars, list, grid

fn bars(c: *ui.Context, items: []const view.Item, bw: f32, bh: f32) void {
    const name_w: f32 = @min(130, bw * 0.38);
    const val_w: f32 = 62;
    const track_w = @max(30, bw - name_w - val_w - 20);
    const fit_rows: usize = @intFromFloat(@max(1, @floor(bh / 24)));
    for (items[0..@min(items.len, fit_rows)]) |it| {
        var row = ui.div(c).row().wFull().gap(10).h(24).itemsCenter();
        defer row.end();
        const ns: ui.TextStyle = .{ .size = 12, .color = th.bone2 };
        {
            var nm = ui.div(c).w(name_w);
            defer nm.end();
            ui.text(c, th.fit(c, it.label, ns, name_w), ns);
        }
        {
            var track = ui.div(c).w(track_w).h(8).bg(th.ink3);
            defer track.end();
            var fill = ui.div(c).w(@max(it.frac * track_w, if (it.value > 0) @as(f32, 2) else @as(f32, 0))).h(8).bg(if (it.sev == .none or it.sev == .ok) th.bone3 else sevColor(it.sev));
            fill.end();
        }
        var v = ui.div(c).w(val_w).row().justifyEnd();
        defer v.end();
        th.mono(c, it.text, 11, if (it.sev == .warn or it.sev == .crit) sevColor(it.sev) else th.bone2);
    }
}

fn topList(c: *ui.Context, items: []const view.Item, bh: f32) void {
    const fit_rows: usize = @intFromFloat(@max(1, @floor(bh / 26)));
    for (items[0..@min(items.len, fit_rows)]) |it| {
        var row = ui.div(c).row().wFull().h(25).itemsCenter().justifyBetween();
        {
            defer row.end();
            ui.text(c, it.label, .{ .size = 12, .mono = true, .color = th.bone2 });
            th.mono(c, it.text, 11.5, if (it.sev == .warn or it.sev == .crit) sevColor(it.sev) else th.bone);
        }
        var line = ui.div(c).wFull().h(1).bg(th.rule);
        line.end();
    }
}

fn statusGrid(c: *ui.Context, items: []const view.Item, bw: f32, bh: f32) void {
    const gap: f32 = 6;
    const per: usize = @intFromFloat(@max(1, @floor((bw + gap) / (92 + gap))));
    const cw = (bw - gap * @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
    const rows_fit: usize = @intFromFloat(@max(1, @floor((bh + gap) / (46 + gap))));
    const shown = @min(items.len, per * rows_fit);
    var at: usize = 0;
    while (at < shown) : (at += per) {
        var row = ui.div(c).row().gap(gap).pb(gap);
        defer row.end();
        for (items[at..@min(at + per, shown)]) |it| {
            const edge = if (it.sev == .warn or it.sev == .crit) sevColor(it.sev).alpha(0.55) else th.rule2;
            var cell = ui.div(c).column().w(cw).h(46).px(8).py(6).gap(2).bg(if (it.sev == .crit) th.crit.alpha(0.08) else th.ink1).border(edge).clip();
            defer cell.end();
            ui.text(c, it.text, .{ .size = 17, .weight = .bold, .family = th.num_family, .color = if (it.sev == .warn or it.sev == .crit) sevColor(it.sev) else th.bone });
            const ls: ui.TextStyle = .{ .size = 10, .mono = true, .color = th.bone3 };
            ui.text(c, th.fit(c, it.label, ls, cw - 18), ls);
        }
    }
}

// ---------------------------------------------------------------- table

fn table(c: *ui.Context, v: view.TableView, bw: f32, bh: f32) void {
    if (v.cols.len == 0) return;
    const n: f32 = @floatFromInt(v.cols.len);
    // Number columns are narrow; text columns share the rest.
    var fixed: f32 = 0;
    var flex: f32 = 0;
    for (v.numeric) |num| {
        if (num) fixed += 96 else flex += 1;
    }
    const share = if (flex > 0) @max(80, (bw - fixed) / flex) else 0;
    const widths = c.alloc().alloc(f32, v.cols.len) catch return;
    for (widths, 0..) |*wd, i| wd.* = if (v.numeric[i]) 96 else if (flex > 0) share else bw / n;
    {
        var hd = ui.div(c).row().wFull().h(26).itemsCenter();
        defer hd.end();
        for (v.cols, 0..) |name, i| {
            var cell = if (v.numeric[i]) ui.div(c).w(widths[i]).px(6).row().justifyEnd() else ui.div(c).w(widths[i]).px(6);
            defer cell.end();
            const st: ui.TextStyle = .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.bone4 };
            ui.text(c, th.fit(c, th.upper(c, name), st, widths[i] - 12), st);
        }
    }
    var line = ui.div(c).wFull().h(1).bg(th.rule);
    line.end();
    const fit_rows: usize = @intFromFloat(@max(1, @floor((bh - 27) / 27)));
    for (v.rows[0..@min(v.rows.len, fit_rows)], 0..) |r, ri| {
        var row = ui.div(c).row().wFull().h(26).itemsCenter();
        for (r, 0..) |txt, i| {
            var cell = if (v.numeric[i]) ui.div(c).w(widths[i]).px(6).row().justifyEnd().clip() else ui.div(c).w(widths[i]).px(6).clip();
            defer cell.end();
            const sev = v.sev[ri];
            const col = if (v.numeric[i] and (sev == .warn or sev == .crit)) sevColor(sev) else if (v.numeric[i]) th.bone2 else th.bone;
            const st: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = col };
            ui.text(c, th.fit(c, txt, st, widths[i] - 12), st);
        }
        row.end();
        var rl = ui.div(c).wFull().h(1).bg(th.rule);
        rl.end();
    }
}

// ---------------------------------------------------------------- time series

const line_colors = [_]*const ui.Color{ &th.sig, &th.bone2, &th.bone3, &th.warn, &th.bone4, &th.bone };

const ChartCx = struct {
    chart: *const view.Chart,
    colors: [view.max_series]ui.Color,
    grid: ui.Color,
    warn: ui.Color,
    threshold: ?f64,
};

fn drawChart(cx: *const ChartCx, p: *ui.Painter) void {
    const w = p.size.w;
    const h = p.size.h;
    for (0..4) |i| {
        const y = h * @as(f32, @floatFromInt(i)) / 3;
        p.line(0, y, w, y, 1, cx.grid);
    }
    const ch = cx.chart;
    const dx = ch.x_max - ch.x_min;
    for (ch.lines, 0..) |l, li| {
        var path = p.path();
        for (l.points, 0..) |pt, i| {
            const x: f32 = @floatCast((pt.x - ch.x_min) / dx * w);
            const y: f32 = @floatCast(h - (pt.y / ch.y_max) * h * 0.94 - 1);
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y);
        }
        p.stroke(&path, ui.Paint.color(cx.colors[li]), .{ .width = 1.5, .join = .round });
    }
    if (cx.threshold) |t| {
        const y: f32 = @floatCast(h - (t / ch.y_max) * h * 0.94 - 1);
        var path = p.path();
        path.moveTo(0, y);
        path.lineTo(w, y);
        p.stroke(&path, ui.Paint.color(cx.warn), .{ .width = 1, .dash = &.{ 4, 3 } });
    }
}

fn timeSeries(c: *ui.Context, ch: view.Chart, bw: f32, bh: f32, w: schema.Widget) void {
    const legend_h: f32 = 20;
    const chart_h = @max(30, bh - legend_h - 6);
    const cx = c.alloc().create(ChartCx) catch return;
    const chart = c.alloc().create(view.Chart) catch return;
    chart.* = ch;
    cx.* = .{ .chart = chart, .colors = undefined, .grid = th.rule, .warn = th.warn, .threshold = view.fieldNum(w, "threshold") };
    for (&cx.colors, 0..) |*col, i| col.* = line_colors[i].*;
    {
        var box = ui.div(c).wFull().h(chart_h);
        defer box.end();
        _ = ui.canvas(c, .{ .w = bw, .h = chart_h }, .{}, @as(*const ChartCx, cx), drawChart);
    }
    var leg = ui.div(c).row().wFull().h(legend_h).gap(14).itemsCenter().pt(6).clip();
    defer leg.end();
    for (ch.lines, 0..) |l, i| {
        if (l.name.len == 0) continue;
        var item = ui.div(c).row().gap(5).itemsCenter();
        defer item.end();
        var sw = ui.div(c).size(10, 2).bg(cx.colors[i]);
        sw.end();
        th.mono(c, th.fit(c, l.name, .{ .size = 10.5, .mono = true }, 150), 10.5, th.bone3);
    }
    if (ch.more > 0) th.mono(c, c.print("+{d} more", .{ch.more}), 10.5, th.bone4);
    var sp = ui.div(c).grow();
    sp.end();
    var buf: [48]u8 = undefined;
    const peak = @import("../dashboards/fmt.zig").auto(&buf, ch.y_max);
    th.mono(c, c.print("max {s}{s}{s}", .{ peak, if (ch.unit.len > 0) " " else "", ch.unit }), 10.5, th.bone4);
    if (ch.lines.len > 0) th.mono(c, clock(c, ch.x_min, ch.x_max), 10.5, th.bone4);
}

fn clock(c: *ui.Context, x0: f64, x1: f64) []const u8 {
    const f = struct {
        fn hm(ms: f64) [2]u8 {
            const secs: i64 = @intFromFloat(@divTrunc(ms, 1000));
            const day = @mod(secs, 86400);
            return .{ @intCast(@divTrunc(day, 3600)), @intCast(@mod(@divTrunc(day, 60), 60)) };
        }
    }.hm;
    const a = f(x0);
    const b = f(x1);
    return c.print("{d:0>2}:{d:0>2} – {d:0>2}:{d:0>2} UTC", .{ a[0], a[1], b[0], b[1] });
}

// ---------------------------------------------------------------- heat map

fn heatMap(c: *ui.Context, h: view.Heat, bw: f32, bh: f32) void {
    if (h.w == 0 or h.h == 0) return;
    const label_w: f32 = 46;
    const cw = @max(2, (bw - label_w - 4) / @as(f32, @floatFromInt(h.w)));
    const ch = @min(22, @max(6, (bh - 4) / @as(f32, @floatFromInt(h.h))));
    for (0..h.h) |y| {
        var row = ui.div(c).row().itemsCenter().gap(1).pb(1);
        defer row.end();
        {
            var lb = ui.div(c).w(label_w);
            defer lb.end();
            const st: ui.TextStyle = .{ .size = 9, .mono = true, .color = th.bone4 };
            ui.text(c, th.fit(c, h.y_labels[y], st, label_w - 6), st);
        }
        for (0..h.w) |x| {
            const v = h.cells[y * h.w + x];
            var cell = ui.div(c).size(cw - 1, ch).bg(if (std.math.isNan(v)) th.ink2 else th.ink3.mix(th.sig, 0.1 + 0.8 * v));
            cell.end();
        }
    }
}

// ---------------------------------------------------------------- text

fn text(c: *ui.Context, s: []const u8, bw: f32) void {
    _ = bw;
    var lines = std.mem.splitScalar(u8, s, '\n');
    var d = ui.div(c).column().gap(4).wFull();
    defer d.end();
    while (lines.next()) |l| ui.text(c, l, .{ .size = 12.5, .color = th.bone2, .wrap = true });
}
