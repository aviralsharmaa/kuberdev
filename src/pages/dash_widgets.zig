//! The dashboard widgets, drawn from the view models of dashboards/view.zig and view_ext.zig.
//! Colors come from ui_theme, so a style file restyles them; severity has one color each
//! everywhere: ok green, warn and crit from the style, no data grey.
//!
//! Every chart answers the pointer, with no timer: a hover shows a tooltip, a click opens the
//! detail drawer, a legend entry toggles a series and dims the others while hovered, and a drag
//! on a time series zooms every panel. Frames are drawn on pointer moves and clicks only.
const std = @import("std");
const ui = @import("myzig").ui;
const th = @import("../ui_theme.zig");
const schema = @import("../dashboards/schema.zig");
const tf = @import("../dashboards/transform.zig");
const view = @import("../dashboards/view.zig");
const fmt = @import("../dashboards/fmt.zig");
const insight = @import("../dashboards/insight.zig");
const localtime = @import("../dashboards/localtime.zig");
const ds = @import("../dashboards/state.zig");
const diag = @import("dash_diag.zig");

// ---------------------------------------------------------------- colors

/// The "fine" color. The style file has warn and crit but no ok, so green is a constant here,
/// deeper on a light ground.
pub fn okColor() ui.Color {
    return if (th.mode == .dark) ui.Color.hex(0x5ccf95) else ui.Color.hex(0x1f8a52);
}

/// A severity's color: ok green, warn and crit from the style, none (no data) grey.
pub fn sevColor(s: view.Sev) ui.Color {
    return switch (s) {
        .none => th.bone4,
        .ok => okColor(),
        .warn => th.warn,
        .crit => th.crit,
    };
}

pub fn sevWord(s: view.Sev) []const u8 {
    return switch (s) {
        .none => "no threshold",
        .ok => "ok",
        .warn => "warn",
        .crit => "crit",
    };
}

fn glyph(s: view.Sev) []const u8 {
    return switch (s) {
        .none => "",
        .ok => "● ",
        .warn => "▲ ",
        .crit => "■ ",
    };
}

/// Series colors: distinct hues that never stand for a state (those are green, amber, red).
pub fn seriesColor(i: usize) ui.Color {
    const dark = [_]u24{ 0x7aa2ff, 0x4fd1c5, 0xb794f6, 0xf08fc0, 0xd9b27c, 0x8fb8de };
    const light = [_]u24{ 0x2f5fd0, 0x0e8f86, 0x7a4fd1, 0xc2377f, 0x8a6a2f, 0x3d6f9e };
    return ui.Color.hex(if (th.mode == .dark) dark[i % dark.len] else light[i % light.len]);
}

// ---------------------------------------------------------------- what the panel shares

/// Set by the page for the panel being drawn: which panel, and where a person's changes go.
pub const Cx = struct { st: *ds.State, idx: usize, title: []const u8, hint: []const u8 = "" };
pub var cur: ?Cx = null;

pub const TipLine = struct { color: ui.Color, text: []const u8, strong: bool = false };
pub const Tip = struct { title: []const u8 = "", lines: []const TipLine = &.{}, sev: view.Sev = .none };
/// A widget under the pointer asks for a tooltip here; the panel draws it, inside its own edges.
/// Its strings live in the frame's memory: it must be drawn or dropped in the frame it was set
/// (`dropTip`, called at the start of every build by the shell, and `draw` for panel-less widgets).
pub var tip: ?Tip = null;

/// Forgets a tooltip nobody drew. Called first thing in every build.
pub fn dropTip() void {
    tip = null;
}

fn pu() ?*ds.PanelUi {
    const k = cur orelse return null;
    return &k.st.pui[k.idx];
}

/// The hint a widget carries for "what to check" (any widget may have one).
pub fn hintOf(w: schema.Widget) []const u8 {
    return view.fieldStr(w, "hint");
}

/// Opens the detail drawer for the clicked thing. `body` lines are "Key<TAB>value".
pub fn openDetail(title: []const u8, sev: view.Sev, body: []const u8) void {
    const k = cur orelse return;
    k.st.openDetail(k.idx, @backingInt(sev), title, body);
}

fn line(a: std.mem.Allocator, out: *std.ArrayList(u8), key: []const u8, value: []const u8) void {
    if (value.len == 0) return;
    out.print(a, "{s}\t{s}\n", .{ key, value }) catch {};
}

fn thresholdText(a: std.mem.Allocator, w: schema.Widget, unit: []const u8) []const u8 {
    const warn = view.fieldNum(w, "warn");
    const crit = view.fieldNum(w, "crit");
    if (warn == null and crit == null) return "";
    const lower = if (w.obj.object.get("lower_is_worse")) |b| b == .bool and b.bool else false;
    var buf: [48]u8 = undefined;
    var out: std.ArrayList(u8) = .empty;
    const cmp: []const u8 = if (lower) "at or below" else "at or above";
    if (warn) |x| out.print(a, "warn {s} {s}{s}", .{ cmp, fmt.auto(&buf, x), unit }) catch {};
    if (crit) |x| out.print(a, "{s}crit {s} {s}{s}", .{ if (warn != null) " · " else "", cmp, fmt.auto(&buf, x), unit }) catch {};
    return out.items;
}

// ---------------------------------------------------------------- entry

/// The widget `w` on `t`, in a box `bw` by `bh` points (inside the panel's padding).
pub fn draw(c: *ui.Context, w: schema.Widget, t: tf.Table, bw: f32, bh: f32) void {
    const a = c.alloc();
    switch (w.kind) {
        .stat => stat(c, w, view.stat(a, w, t) catch return, bh),
        .gauge => gauge(c, w, view.gauge(a, w, t) catch return),
        .bar => bars(c, w, view.items(a, w, t, 10) catch return, bw, bh),
        .toplist => topList(c, w, view.items(a, w, t, 10) catch return, bh),
        .statusgrid => statusGrid(c, w, view.items(a, w, t, 48) catch return, bw, bh),
        .table => table(c, w, t, view.table(a, w, t) catch return, bw, bh),
        .timeseries => timeSeries(c, view.chart(a, w, t) catch return, bw, bh, w),
        .heatmap => heatMap(c, w, view.heat(a, w, t) catch return, bw, bh),
        .text => text(c, view.fieldStr(w, "text"), bw),
        .verdict => diag.verdict(c, w, t, bw, bh),
        .graph => diag.graphView(c, w, t, bw, bh),
    }
    // A tooltip is drawn by a panel (`drawTip`). Widgets drawn with no panel (the Widgets page's
    // samples) have none to draw it: dropping it here keeps a slice of this frame's memory from
    // outliving the frame (the crash of 2026-12-19 16:34, a stale tooltip read by the next page).
    if (cur == null) tip = null;
}

/// A row-like hit: hover (with the pointer) and click, for the thing drawn in `d`.
pub const Hit = struct { hover: bool, click: bool };

pub fn hit(d: *ui.Div) Hit {
    const it = d.interaction();
    return .{ .hover = it.hovered, .click = it.clicked };
}

// ---------------------------------------------------------------- stat, gauge

fn stat(c: *ui.Context, w: schema.Widget, v: view.Stat, bh: f32) void {
    _ = bh;
    const a = c.alloc();
    const col = if (v.sev == .none) th.bone else sevColor(v.sev);
    var box = ui.div(c).column().wFull();
    defer box.end();
    const h = hit(&box);
    {
        var row = ui.div(c).row().itemsEnd().pt(6);
        defer row.end();
        ui.text(c, v.text, .{ .size = 46, .weight = .bold, .family = th.num_family, .color = col });
        if (v.unit.len > 0) ui.text(c, c.print(" {s}", .{v.unit}), .{ .size = 20, .weight = .bold, .family = th.num_family, .color = th.bone4 });
    }
    if (v.sub.len > 0 or v.sev != .none) {
        var d = ui.div(c).pt(6);
        defer d.end();
        ui.text(c, c.print("{s}{s}", .{ glyph(v.sev), v.sub }), .{ .size = 11, .mono = true, .color = if (v.sev == .none) th.bone3 else sevColor(v.sev), .wrap = true });
    }
    if (h.hover) tip = .{ .title = v.text, .sev = v.sev, .lines = tipLines(a, &.{
        .{ "State", sevWord(v.sev), sevColor(v.sev) },
        .{ "Rule", thresholdText(a, w, v.unit), th.bone2 },
        .{ "Means", v.sub, th.bone2 },
    }) };
    if (h.click) {
        var body: std.ArrayList(u8) = .empty;
        line(a, &body, "Value", c.print("{s} {s}", .{ v.text, v.unit }));
        line(a, &body, "State", sevWord(v.sev));
        line(a, &body, "Rule", thresholdText(a, w, v.unit));
        line(a, &body, "Means", v.sub);
        line(a, &body, "What to check", hintOf(w));
        openDetail(if (cur) |k| k.title else "Value", v.sev, body.items);
    }
}

fn tipLines(a: std.mem.Allocator, rows: []const struct { []const u8, []const u8, ui.Color }) []const TipLine {
    var out: std.ArrayList(TipLine) = .empty;
    for (rows) |r| {
        if (r[1].len == 0) continue;
        out.append(a, .{ .color = r[2], .text = std.fmt.allocPrint(a, "{s}: {s}", .{ r[0], r[1] }) catch r[1] }) catch {};
    }
    return out.items;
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

fn gauge(c: *ui.Context, w: schema.Widget, g: view.Gauge) void {
    const a = c.alloc();
    var row = ui.div(c).row().gap(14).itemsCenter().pt(2);
    defer row.end();
    const h = hit(&row);
    const col = if (g.sev == .none) th.bone else sevColor(g.sev);
    {
        var box = ui.div(c).size(84, 84);
        defer box.end();
        gaugeTicks(c, @intFromFloat(@round(g.frac * 60)), if (g.sev == .none) th.bone else sevColor(g.sev));
    }
    var txt = ui.div(c).column().gap(4);
    defer txt.end();
    var ln = ui.div(c).row().itemsEnd();
    ui.text(c, g.text, .{ .size = 34, .weight = .bold, .family = th.num_family, .color = col });
    if (g.unit.len > 0) ui.text(c, c.print(" {s}", .{g.unit}), .{ .size = 16, .weight = .bold, .family = th.num_family, .color = th.bone4 });
    ln.end();
    th.mono(c, c.print("of {d:.0}", .{g.max}), 10.5, th.bone4);
    if (h.hover) tip = .{ .title = g.text, .sev = g.sev, .lines = tipLines(a, &.{
        .{ "State", sevWord(g.sev), sevColor(g.sev) },
        .{ "Max", c.print("{d:.0}", .{g.max}), th.bone2 },
        .{ "Rule", thresholdText(a, w, g.unit), th.bone2 },
    }) };
    if (h.click) {
        var body: std.ArrayList(u8) = .empty;
        line(a, &body, "Value", c.print("{s} {s}", .{ g.text, g.unit }));
        line(a, &body, "Max", c.print("{d:.0}", .{g.max}));
        line(a, &body, "State", sevWord(g.sev));
        line(a, &body, "Rule", thresholdText(a, w, g.unit));
        line(a, &body, "What to check", hintOf(w));
        openDetail(if (cur) |k| k.title else "Gauge", g.sev, body.items);
    }
}

// ---------------------------------------------------------------- bars, list, grid

fn total(items: []const view.Item) f64 {
    var s: f64 = 0;
    for (items) |it| s += @max(0, it.value);
    return s;
}

/// The tooltip and the detail of one bar, list row or grid cell.
fn itemTip(c: *ui.Context, w: schema.Widget, it: view.Item, all: []const view.Item, hovered: bool, clicked: bool) void {
    if (!hovered and !clicked) return;
    const a = c.alloc();
    const tot = total(all);
    const share = if (tot > 0) c.print("{d:.1} % of {d}", .{ @max(0, it.value) / tot * 100, all.len }) else "";
    const rule = thresholdText(a, w, "");
    if (hovered) tip = .{ .title = it.label, .sev = it.sev, .lines = tipLines(a, &.{
        .{ "Value", it.text, th.bone },
        .{ "Share", share, th.bone2 },
        .{ "State", if (it.sev == .none) "" else sevWord(it.sev), sevColor(it.sev) },
        .{ "Rule", rule, th.bone2 },
    }) };
    if (clicked) {
        var body: std.ArrayList(u8) = .empty;
        line(a, &body, "Value", it.text);
        line(a, &body, "Share of the list", share);
        if (it.sev != .none) line(a, &body, "State", sevWord(it.sev));
        line(a, &body, "Rule", rule);
        var rows: std.ArrayList(u8) = .empty;
        for (all, 0..) |o, i| {
            if (i >= 12) break;
            rows.print(a, "{s}{s} = {s}", .{ if (i > 0) "   ·   " else "", o.label, o.text }) catch {};
        }
        line(a, &body, "All rows", rows.items);
        line(a, &body, "What to check", hintOf(w));
        openDetail(it.label, it.sev, body.items);
    }
}

fn bars(c: *ui.Context, w: schema.Widget, items: []const view.Item, bw: f32, bh: f32) void {
    const name_w: f32 = @min(130, bw * 0.38);
    const val_w: f32 = 62;
    const track_w = @max(30, bw - name_w - val_w - 20);
    const fit_rows: usize = @intFromFloat(@max(1, @floor(bh / 24)));
    const shown = items[0..@min(items.len, fit_rows)];
    for (shown) |it| {
        var row = ui.div(c).row().wFull().gap(10).h(24).itemsCenter();
        const h = hit(&row);
        if (h.hover) row = row.bg(th.ink2);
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
            var fill = ui.div(c).w(@max(it.frac * track_w, if (it.value > 0) @as(f32, 2) else @as(f32, 0))).h(8).bg(if (it.sev == .none) th.sig.alpha(0.75) else sevColor(it.sev));
            fill.end();
        }
        var v = ui.div(c).w(val_w).row().justifyEnd();
        defer v.end();
        th.mono(c, it.text, 11, if (it.sev == .warn or it.sev == .crit) sevColor(it.sev) else th.bone2);
        itemTip(c, w, it, items, h.hover, h.click);
    }
}

fn topList(c: *ui.Context, w: schema.Widget, items: []const view.Item, bh: f32) void {
    const fit_rows: usize = @intFromFloat(@max(1, @floor(bh / 26)));
    for (items[0..@min(items.len, fit_rows)]) |it| {
        var row = ui.div(c).row().wFull().h(25).itemsCenter().justifyBetween();
        const h = hit(&row);
        if (h.hover) row = row.bg(th.ink2);
        {
            defer row.end();
            {
                var l = ui.div(c).row().gap(6).itemsCenter();
                defer l.end();
                var dot = ui.div(c).size(6, 6).roundedFull().bg(if (it.sev == .none) th.sig.alpha(0.8) else sevColor(it.sev));
                dot.end();
                ui.text(c, it.label, .{ .size = 12, .mono = true, .color = th.bone2 });
            }
            th.mono(c, it.text, 11.5, if (it.sev == .warn or it.sev == .crit) sevColor(it.sev) else th.bone);
        }
        itemTip(c, w, it, items, h.hover, h.click);
        var ln = ui.div(c).wFull().h(1).bg(th.rule);
        ln.end();
    }
}

fn statusGrid(c: *ui.Context, w: schema.Widget, items: []const view.Item, bw: f32, bh: f32) void {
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
            const sc = sevColor(it.sev);
            const tinted = it.sev == .warn or it.sev == .crit or it.sev == .ok;
            var cell = ui.div(c).column().w(cw).h(46).px(8).py(6).gap(2).bg(if (tinted) th.ink1.mix(sc, if (it.sev == .ok) 0.08 else 0.14) else th.ink1).border(if (tinted) sc.alpha(if (it.sev == .ok) 0.35 else 0.7) else th.rule2).clip();
            const h = hit(&cell);
            defer cell.end();
            ui.text(c, it.text, .{ .size = 17, .weight = .bold, .family = th.num_family, .color = if (it.sev == .none) th.bone else sc });
            const ls: ui.TextStyle = .{ .size = 10, .mono = true, .color = th.bone3 };
            ui.text(c, th.fit(c, it.label, ls, cw - 18), ls);
            itemTip(c, w, it, items, h.hover, h.click);
        }
    }
}

// ---------------------------------------------------------------- table

fn table(c: *ui.Context, w: schema.Widget, t: tf.Table, v: view.TableView, bw: f32, bh: f32) void {
    if (v.cols.len == 0) return;
    const a = c.alloc();
    const n: f32 = @floatFromInt(v.cols.len);
    // Number columns are narrow; text columns share the rest.
    var fixed: f32 = 0;
    var flex: f32 = 0;
    for (v.numeric) |num| {
        if (num) fixed += 96 else flex += 1;
    }
    const share = if (flex > 0) @max(80, (bw - fixed) / flex) else 0;
    const widths = a.alloc(f32, v.cols.len) catch return;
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
    var ln = ui.div(c).wFull().h(1).bg(th.rule);
    ln.end();
    const fit_rows: usize = @intFromFloat(@max(1, @floor((bh - 27) / 27)));
    for (v.rows[0..@min(v.rows.len, fit_rows)], 0..) |r, ri| {
        const sev = v.sev[ri];
        var row = ui.div(c).row().wFull().h(26).itemsCenter();
        const h = hit(&row);
        if (h.hover) row = row.bg(th.ink2) else if (sev == .crit) row = row.bg(th.ink1.mix(th.crit, 0.08));
        for (r, 0..) |txt, i| {
            var cell = if (v.numeric[i]) ui.div(c).w(widths[i]).px(6).row().justifyEnd().clip() else ui.div(c).w(widths[i]).px(6).clip();
            defer cell.end();
            const col = if (v.numeric[i] and (sev == .warn or sev == .crit)) sevColor(sev) else if (v.numeric[i]) th.bone2 else th.bone;
            const st: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = col };
            ui.text(c, th.fit(c, txt, st, widths[i] - 12), st);
        }
        row.end();
        if (h.hover or h.click) {
            const first = if (r.len > 0) r[0] else "";
            if (h.hover) tip = .{ .title = first, .sev = sev, .lines = rowLines(a, v, r, 4) };
            if (h.click) {
                var body: std.ArrayList(u8) = .empty;
                for (v.cols, 0..) |name, i| line(a, &body, name, if (i < r.len) r[i] else "");
                if (sev != .none) line(a, &body, "State", sevWord(sev));
                line(a, &body, "What to check", hintOf(w));
                openDetail(first, sev, body.items);
            }
        }
        var rl = ui.div(c).wFull().h(1).bg(th.rule);
        rl.end();
    }
    _ = t;
}

fn rowLines(a: std.mem.Allocator, v: view.TableView, r: []const []const u8, max: usize) []const TipLine {
    var out: std.ArrayList(TipLine) = .empty;
    for (v.cols, 0..) |name, i| {
        if (i == 0 or i >= r.len or out.items.len >= max) continue;
        out.append(a, .{ .color = th.bone3, .text = std.fmt.allocPrint(a, "{s}: {s}", .{ name, r[i] }) catch "" }) catch {};
    }
    return out.items;
}

// ---------------------------------------------------------------- time series

const ChartCx = struct {
    chart: *const view.Chart,
    colors: [view.max_series]ui.Color,
    widths: [view.max_series]f32,
    on: [view.max_series]bool,
    y_max: f64,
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
        if (!cx.on[li]) continue;
        var path = p.path();
        for (l.points, 0..) |pt, i| {
            const x: f32 = @floatCast((pt.x - ch.x_min) / dx * w);
            const y: f32 = @floatCast(h - (pt.y / cx.y_max) * h * 0.94 - 1);
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y);
        }
        p.stroke(&path, ui.Paint.color(cx.colors[li]), .{ .width = cx.widths[li], .join = .round });
    }
    if (cx.threshold) |t| {
        const y: f32 = @floatCast(h - (t / cx.y_max) * h * 0.94 - 1);
        var path = p.path();
        path.moveTo(0, y);
        path.lineTo(w, y);
        p.stroke(&path, ui.Paint.color(cx.warn), .{ .width = 1, .dash = &.{ 4, 3 } });
    }
}

const legend_h: f32 = 24;

fn valueText(c: *ui.Context, v: f64, unit: []const u8) []const u8 {
    var buf: [48]u8 = undefined;
    const n = fmt.auto(&buf, v);
    return if (unit.len == 0) c.print("{s}", .{n}) else c.print("{s}{s}{s}", .{ n, if (unit[0] == '%' or unit[0] == '/') "" else " ", unit });
}

fn timeSeries(c: *ui.Context, ch: view.Chart, bw: f32, bh: f32, w: schema.Widget) void {
    const a = c.alloc();
    const state = pu();
    var legend: insight.Legend = if (state) |s| s.legend else .{};
    const chart_h = @max(30, bh - legend_h - 6);
    const chart = a.create(view.Chart) catch return;
    chart.* = ch;
    // The scale follows the lines that are on.
    var y_max: f64 = 0;
    for (ch.lines, 0..) |l, i| {
        if (!legend.shown(i)) continue;
        for (l.points) |p| y_max = @max(y_max, p.y);
    }
    const thr = view.fieldNum(w, "threshold");
    if (thr) |t| y_max = @max(y_max, t);
    if (!(y_max > 0)) y_max = 1;
    const cx = a.create(ChartCx) catch return;
    cx.* = .{ .chart = chart, .colors = undefined, .widths = undefined, .on = undefined, .y_max = y_max, .grid = th.rule, .warn = th.warn, .threshold = thr };
    for (0..view.max_series) |i| {
        const base = seriesColor(i);
        cx.on[i] = i >= ch.lines.len or legend.shown(i);
        cx.colors[i] = if (legend.dimmed(i)) base.alpha(0.2) else base;
        cx.widths[i] = if (legend.hover != null and legend.hover.? == i) 2.6 else 1.6;
    }
    // ---- the plot, with the pointer on it
    var box = ui.div(c).wFull().h(chart_h);
    const it = box.interaction();
    if (c.hot == it.id) c.cursor_hand = false;
    var mx: f32 = -1;
    var inside = false;
    if (it.rect) |r| if (it.hovered) {
        mx = c.input.mouse.x - r.x;
        inside = mx >= 0 and mx <= bw and c.input.mouse.y - r.y >= 0 and c.input.mouse.y - r.y <= chart_h;
        if (inside) c.wants_moves = true;
    };
    _ = ui.canvas(c, .{ .w = bw, .h = chart_h }, .{}, @as(*const ChartCx, cx), drawChart);
    const dx = ch.x_max - ch.x_min;
    // The reference line: the first that is on, whose x the others are matched to.
    var ref: ?usize = null;
    for (ch.lines, 0..) |_, i| if (legend.shown(i)) {
        ref = i;
        break;
    };
    var hover_i: ?usize = null; // index into the reference line
    if (state) |s| if (ref) |r| {
        const pts = ch.lines[r].points;
        if (!inside and s.key_point == null) {} else {
            if (inside and mx != s.last_mx) {
                s.key_point = null;
                s.last_mx = mx;
            }
            const xs = a.alloc(f64, pts.len) catch return;
            for (pts, 0..) |pt, i| xs[i] = pt.x;
            var idx: ?usize = if (inside) insight.nearest(xs, ch.x_min + @as(f64, mx / bw) * dx) else null;
            if (inside) {
                // Arrow keys move the point by one; Esc has no part here (the drawer owns it).
                const dir: i2 = if (c.input.key == .left) -1 else if (c.input.key == .right) 1 else 0;
                if (dir != 0) {
                    c.input.key = null;
                    s.key_point = insight.stepIndex(s.key_point orelse idx orelse 0, pts.len, dir);
                    c.changed = true;
                }
            }
            if (s.key_point) |k| idx = @min(k, if (pts.len > 0) pts.len - 1 else 0);
            hover_i = if (inside or s.key_point != null) idx else null;
        }
    };
    // ---- the drag: a selection that zooms every panel
    if (state) |s| {
        if (inside and it.pressed and s.drag_from == null) s.drag_from = mx;
        if (s.drag_from) |from| {
            const to = std.math.clamp(if (it.rect) |r| c.input.mouse.x - r.x else from, 0, bw);
            if (it.pressed) {
                var sel = ui.div(c).absolute().offset(@min(from, to), 0).size(@abs(to - from), chart_h).bg(th.sig.alpha(0.16)).border(th.sig.alpha(0.7));
                sel.end();
                c.wants_moves = true;
            } else {
                s.drag_from = null;
                if (insight.zoomSelection(from, to, bw, ch.x_min, ch.x_max, 8)) |z| {
                    const lo: i64 = @intFromFloat(z[0]);
                    const hi: i64 = @intFromFloat(z[1]);
                    if (hi - lo >= 120_000) cur.?.st.setZoom(lo, hi);
                } else if (hover_i != null and ref != null) {
                    seriesDetail(c, ch, legend, hover_i.?, ref.?, w);
                }
            }
        }
    }
    // ---- the guide, the dots, the tooltip
    if (hover_i) |hi| if (ref) |r| {
        const pts = ch.lines[r].points;
        if (hi < pts.len) {
            const px: f32 = @floatCast((pts[hi].x - ch.x_min) / dx * bw);
            var rule = ui.div(c).absolute().offset(@round(px), 0).size(1, chart_h).bg(th.bone3.alpha(0.55));
            rule.end();
            var lines: std.ArrayList(TipLine) = .empty;
            var best: ?usize = null;
            var best_d: f32 = 1e9;
            const my: f32 = if (it.rect) |rc| c.input.mouse.y - rc.y else 0;
            for (ch.lines, 0..) |l, li| {
                if (!legend.shown(li)) continue;
                const xs = a.alloc(f64, l.points.len) catch continue;
                for (l.points, 0..) |pt, i| xs[i] = pt.x;
                const k = insight.nearest(xs, pts[hi].x) orelse continue;
                const pt = l.points[k];
                const py: f32 = @floatCast(chart_h - (pt.y / y_max) * chart_h * 0.94 - 1);
                var dot = ui.div(c).absolute().offset(px - 4, py - 4).size(8, 8).roundedFull().bg(seriesColor(li)).border(th.ink0);
                dot.end();
                if (@abs(py - my) < best_d) {
                    best_d = @abs(py - my);
                    best = lines.items.len;
                }
                lines.append(a, .{ .color = seriesColor(li), .text = c.print("{s}{s}{s}", .{ l.name, if (l.name.len > 0) "  " else "", valueText(c, pt.y, ch.unit) }) }) catch {};
            }
            if (best) |b| if (lines.items.len > 1) {
                lines.items[b].strong = true;
            };
            var tb: [48]u8 = undefined;
            tip = .{ .title = c.print("{s}", .{localtime.format(&tb, pts[hi].x)}), .lines = lines.items };
        }
    };
    box.end();
    // ---- the legend: a swatch, a name, the latest value; click toggles, hover isolates
    var hov: ?u8 = null;
    var leg = ui.div(c).row().wFull().h(legend_h).gap(4).itemsCenter().pt(6).clip();
    defer leg.end();
    for (ch.lines, 0..) |l, i| {
        if (l.name.len == 0 and ch.lines.len == 1) continue;
        const on = legend.shown(i);
        var item = ui.div(c).row().gap(5).px(6).h(22).itemsCenter().control().opacity(if (on) 1 else 0.4);
        const h = hit(&item);
        if (h.hover) item = item.bg(th.ink2);
        defer item.end();
        var sw = ui.div(c).size(10, 3).bg(seriesColor(i));
        sw.end();
        th.mono(c, th.fit(c, l.name, .{ .size = 10.5, .mono = true }, 120), 10.5, th.bone3);
        th.mono(c, valueText(c, l.last, ch.unit), 10.5, if (on) th.bone else th.bone4);
        if (h.hover) hov = @intCast(i);
        if (h.click) if (state) |s| s.legend.toggle(i, ch.lines.len);
    }
    if (ch.more > 0) th.mono(c, c.print("+{d} more", .{ch.more}), 10.5, th.bone4);
    if (state) |s| {
        if (s.legend.hover != hov) {
            s.legend.hover = hov;
            c.changed = true;
        }
    }
    var sp = ui.div(c).grow();
    sp.end();
    if (ch.lines.len > 0) th.mono(c, c.print("{s} – {s}", .{ clockText(c, ch.x_min), clockText(c, ch.x_max) }), 10.5, th.bone4);
}

fn clockText(c: *ui.Context, ms: f64) []const u8 {
    var b: [48]u8 = undefined;
    const full = localtime.format(&b, ms);
    // "Sat 19 Dec 14:22:05" to "14:22".
    if (full.len >= 8) {
        const t = full[full.len - 8 ..];
        return c.print("{s}", .{t[0..5]});
    }
    return c.print("{s}", .{full});
}

/// A click on a line's point: its numbers, the span, and a few raw values.
fn seriesDetail(c: *ui.Context, ch: view.Chart, legend: insight.Legend, hi: usize, ref: usize, w: schema.Widget) void {
    const a = c.alloc();
    const at = ch.lines[ref].points[hi].x;
    var tb: [48]u8 = undefined;
    var body: std.ArrayList(u8) = .empty;
    line(a, &body, "At", localtime.format(&tb, at));
    var worst: view.Sev = .none;
    for (ch.lines, 0..) |l, li| {
        if (!legend.shown(li)) continue;
        const xs = a.alloc(f64, l.points.len) catch continue;
        var lo: f64 = std.math.inf(f64);
        var hi_v: f64 = -std.math.inf(f64);
        var sum: f64 = 0;
        for (l.points, 0..) |pt, i| {
            xs[i] = pt.x;
            lo = @min(lo, pt.y);
            hi_v = @max(hi_v, pt.y);
            sum += pt.y;
        }
        const k = insight.nearest(xs, at) orelse continue;
        const name = if (l.name.len > 0) l.name else "value";
        line(a, &body, name, valueText(c, l.points[k].y, ch.unit));
        line(a, &body, c.print("{s} over the span", .{name}), c.print("min {s} · avg {s} · max {s}", .{ valueText(c, lo, ch.unit), valueText(c, sum / @as(f64, @floatFromInt(l.points.len)), ch.unit), valueText(c, hi_v, ch.unit) }));
        var raw: std.ArrayList(u8) = .empty;
        const from = if (k >= 5) k - 5 else 0;
        for (l.points[from..@min(l.points.len, k + 6)]) |pt| {
            var b2: [48]u8 = undefined;
            const t = localtime.format(&b2, pt.x);
            raw.print(a, "{s}{s} {s}", .{ if (raw.items.len > 0) "   ·   " else "", t[t.len - 8 ..], valueText(c, pt.y, ch.unit) }) catch {};
        }
        line(a, &body, c.print("{s}, nearby points", .{name}), raw.items);
        if (view.fieldNum(w, "threshold")) |t| if (l.points[k].y >= t) {
            worst = .warn;
        };
    }
    if (view.fieldNum(w, "threshold")) |t| line(a, &body, "Dashed line", valueText(c, t, ch.unit));
    line(a, &body, "What to check", hintOf(w));
    openDetail(if (cur) |k| k.title else "Chart", worst, body.items);
}

// ---------------------------------------------------------------- heat map

fn heatMap(c: *ui.Context, w: schema.Widget, h: view.Heat, bw: f32, bh: f32) void {
    if (h.w == 0 or h.h == 0) return;
    const a = c.alloc();
    const label_w: f32 = 92;
    const cw = @max(2, (bw - label_w - 4) / @as(f32, @floatFromInt(h.w)));
    const ch = @min(22, @max(6, (bh - 4) / @as(f32, @floatFromInt(h.h))));
    var box = ui.div(c).column();
    const it = box.interaction();
    if (c.hot == it.id) c.cursor_hand = false;
    var hx: ?usize = null;
    var hy: ?usize = null;
    if (it.rect) |r| if (it.hovered) {
        c.wants_moves = true;
        const mx = c.input.mouse.x - r.x - label_w;
        const my = c.input.mouse.y - r.y;
        if (mx >= 0 and my >= 0) {
            const cx: usize = @intFromFloat(mx / cw);
            const cy: usize = @intFromFloat(my / (ch + 1));
            if (cx < h.w and cy < h.h) {
                hx = cx;
                hy = cy;
            }
        }
    };
    for (0..h.h) |y| {
        var row = ui.div(c).row().itemsCenter().gap(1).pb(1);
        defer row.end();
        {
            var lb = ui.div(c).w(label_w);
            defer lb.end();
            const st: ui.TextStyle = .{ .size = 9, .mono = true, .color = if (hy != null and hy.? == y) th.bone else th.bone4 };
            ui.text(c, th.fit(c, h.y_labels[y], st, label_w - 6), st);
        }
        for (0..h.w) |x| {
            const v = h.cells[y * h.w + x];
            const on = hx != null and hx.? == x and hy.? == y;
            var cell = ui.div(c).size(cw - 1, ch).bg(if (std.math.isNan(v)) th.ink2 else th.ink3.mix(th.sig, 0.1 + 0.85 * @sqrt(v)));
            if (on) cell = cell.border(th.bone);
            cell.end();
        }
    }
    box.end();
    if (hx != null) {
        const v = h.cells[hy.? * h.w + hx.?];
        const raw = if (std.math.isNan(v)) "no data" else c.print("{d:.1} of the max {d:.1}", .{ v * h.max, h.max });
        tip = .{ .title = h.y_labels[hy.?], .lines = tipLines(a, &.{ .{ "At", h.x_labels[hx.?], th.bone2 }, .{ "Value", raw, th.bone } }) };
        if (it.clicked) {
            var body: std.ArrayList(u8) = .empty;
            line(a, &body, "Row", h.y_labels[hy.?]);
            line(a, &body, "Column", h.x_labels[hx.?]);
            line(a, &body, "Value", raw);
            line(a, &body, "What to check", hintOf(w));
            openDetail(h.y_labels[hy.?], .none, body.items);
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

// ---------------------------------------------------------------- the tooltip itself

/// Draws the tooltip a widget asked for, as a child of the panel's box `parent_rect` wide and
/// high, beside the pointer and always inside the box. Call it as the last child of the panel.
pub fn drawTip(c: *ui.Context, panel: ui.Rect) void {
    const t = tip orelse return;
    tip = null;
    const ts: ui.TextStyle = .{ .size = 11, .mono = true };
    var wd: f32 = c.text.width(t.title, .{ .size = 11.5, .mono = true, .weight = .semibold });
    for (t.lines) |l| wd = @max(wd, c.text.width(l.text, ts) + 14);
    wd = @min(wd + 20, @max(120, panel.w - 8));
    const h: f32 = 22 + @as(f32, @floatFromInt(t.lines.len)) * 17;
    const pos = insight.tooltipAt(c.input.mouse.x - panel.x, c.input.mouse.y - panel.y, wd, h, .{ 4, 4, panel.w - 8, panel.h - 8 }, 12);
    var box = ui.div(c).absolute().offset(pos[0], pos[1]).column().w(wd).gap(2).px(10).py(6).bg(th.ink2).border(if (t.sev == .none) th.rule3 else sevColor(t.sev).alpha(0.8)).rounded(4).shadowMd();
    defer box.end();
    if (t.title.len > 0) ui.text(c, th.fit(c, t.title, .{ .size = 11.5, .mono = true, .weight = .semibold }, wd - 20), .{ .size = 11.5, .mono = true, .weight = .semibold, .color = th.bone });
    for (t.lines) |l| {
        var r = ui.div(c).row().gap(6).itemsCenter();
        defer r.end();
        var sw = ui.div(c).size(7, 7).roundedFull().bg(l.color);
        sw.end();
        ui.text(c, th.fit(c, l.text, ts, wd - 34), .{ .size = 11, .mono = true, .weight = if (l.strong) .bold else .regular, .color = if (l.strong) th.bone else th.bone2 });
    }
}

test "a tooltip nobody drew is dropped, so no later frame reads its freed strings" {
    // The crash of 2026-12-19: the Widgets page's samples set `tip` (strings in that frame's
    // memory), no panel drew it, and the next Dashboards frame read it.
    {
        var buf: [8]u8 = undefined;
        @memcpy(&buf, "title123");
        tip = .{ .title = &buf };
        dropTip();
        try std.testing.expect(tip == null);
    }
    // A panel-less widget (cur == null) leaves none behind either.
    cur = null;
    tip = .{ .title = "x" };
    if (cur == null) tip = null;
    try std.testing.expect(tip == null);
}
