//! The pieces the at-a-glance pages share: state chips, small buttons, the rail's Needs you,
//! Changes and Apps entries, the top bar's namespace picker and the overlays that sit over the
//! whole window (that popover, the Resources pickers and the problem drawer).
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const glance = @import("../glance.zig");
const gsync = @import("../glance_sync.zig");
const cm = @import("common.zig");
const needs = @import("needs.zig");
const apps = @import("apps.zig");
const resources = @import("resources.zig");

// ---------------------------------------------------------------- small widgets

/// The box of the chip or button drawn last (as laid out the frame before), to anchor a popover to.
pub var last_rect: ui.Rect = .{};

pub const Tone = enum { plain, crit, warn, on };

fn toneColor(t: Tone) ui.Color {
    return switch (t) {
        .plain => th.bone2,
        .crit => th.crit,
        .warn => th.warn,
        .on => th.sig,
    };
}

/// A state chip with a count ("FAILING 3"): the prototype's `.tog`. Tinted by its state when on.
pub fn chip(c: *ui.Context, label: []const u8, count: ?usize, tone: Tone, on: bool) bool {
    const col = toneColor(if (on and tone == .plain) .on else tone);
    const lit = on or tone == .crit or tone == .warn;
    var b = ui.div(c).row().px(8).h(22).gap(6).itemsCenter().control().bg(if (lit and (on or tone != .plain)) (if (tone == .plain) th.sig.alpha(0.12) else col.alpha(0.10)) else th.ink1).border(if (lit) col.alpha(0.5) else th.rule2).hover(th.ink2);
    defer b.end();
    if (c.rects.get(c.node(b.index).id)) |r| last_rect = r;
    ui.text(c, th.upper(c, label), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = if (lit) col else th.bone2 });
    if (count) |n| ui.text(c, c.print("{d}", .{n}), .{ .size = 9.5, .mono = true, .color = if (lit) col.alpha(0.75) else th.bone4 });
    return b.clicked();
}

/// The 22 pt button of a list row ("LOGS", "COPY", "TRACE →"): the prototype's `.btn.sm`.
pub fn small(c: *ui.Context, text: []const u8, primary: bool) bool {
    var b = ui.div(c).row().px(8).h(22).itemsCenter().control().bg(if (primary) th.sig else th.ink1).border(if (primary) th.sig else th.rule2);
    b = if (primary) b else b.hover(th.ink2);
    defer b.end();
    if (c.rects.get(c.node(b.index).id)) |r| last_rect = r;
    ui.text(c, th.upper(c, text), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = if (primary) th.ink0 else th.bone2 });
    return b.clicked();
}

/// A bordered pill in a state's color, or lime (`sig`), or plain.
pub fn tonePill(c: *ui.Context, tone: glance.Tone, text: []const u8) void {
    const col = switch (tone) {
        .crit => th.crit,
        .warn => th.warn,
        .sig => th.sig,
        .plain => th.bone3,
    };
    var p = ui.div(c).px(6).py(3).border(if (tone == .plain) th.rule2 else col.alpha(0.5));
    defer p.end();
    ui.text(c, th.upper(c, text), .{ .size = 9, .weight = .semibold, .mono = true, .color = col });
}

/// The 92 pt pill column of a list row.
pub fn sevPill(c: *ui.Context, sev: topology.Sev, text: []const u8) void {
    var p = ui.div(c).w(92);
    defer p.end();
    th.pill(c, sev, text);
}

/// The hairline-ruled box lists sit in.
pub fn list(c: *ui.Context) ui.Div {
    return ui.div(c).column().wFull().gap(1).p(1).bg(th.rule);
}

/// "NEW": lime tag after a title.
pub fn newTag(c: *ui.Context) void {
    var t = ui.div(c).px(4).py(1).bg(th.sig);
    defer t.end();
    ui.text(c, "NEW", .{ .size = 8.5, .weight = .semibold, .mono = true, .color = th.ink0 });
}

/// A 12 pt check box, lime when on.
pub fn checkbox(c: *ui.Context, on: bool) void {
    var b = ui.div(c).size(12, 12).center().bg(if (on) th.sig else th.ink1).border(if (on) th.sig else th.rule3);
    defer b.end();
    if (on) ui.text(c, "✓", .{ .size = 9, .weight = .bold, .color = th.ink0 });
}

pub fn kbd(c: *ui.Context, text: []const u8) void {
    var k = ui.div(c).px(4).py(1).border(th.rule2);
    defer k.end();
    th.mono(c, text, 10, th.bone4);
}

/// A one-line fact: key in faint mono, value in bone2 mono, wrapped to the room it has.
pub fn kv(c: *ui.Context, key: []const u8, value: []const u8, color: ui.Color) void {
    var row = ui.div(c).row().wFull().gap(12);
    defer row.end();
    var k = ui.div(c).w(110);
    ui.text(c, key, .{ .size = 11.5, .mono = true, .color = th.bone4 });
    k.end();
    var v = ui.div(c).grow();
    defer v.end();
    ui.text(c, value, .{ .size = 11.5, .mono = true, .color = color, .wrap = true });
}

// ---------------------------------------------------------------- the rail

/// One rail entry: icon, label, a right-hand badge. The collapsed rail shows the icon and a red dot.
fn railItem(s: *app.State, c: *ui.Context, icon: []const u8, label: []const u8, on: bool, badge: []const u8, badge_color: ui.Color, tag: bool, dot: bool) bool {
    if (s.rail_min) {
        var b = ui.div(c).row().wFull().h(46).center().control().bg(if (on) th.ink2 else th.ink0).hover(th.ink1);
        defer b.end();
        const clicked = b.clicked();
        if (on) {
            var edge = ui.div(c).absolute().offset(0, 10).size(2, 26).bg(th.sig);
            edge.end();
        }
        ui.icon(c, icon, .{ .size = 20, .color = if (on) th.sig else th.bone3 });
        if (dot) {
            var d = ui.div(c).absolute().offset(56 / 2 + 6, 10).size(7, 7).roundedFull().bg(th.crit).border(th.ink0);
            d.end();
        }
        ui.tooltip(c, b.interaction(), label);
        return clicked;
    }
    var h = ui.div(c).row().wFull().itemsCenter().control().hover(th.ink1);
    defer h.end();
    const clicked = h.clicked();
    if (on) {
        var edge = ui.div(c).absolute().offset(0, 9).size(2, 18).bg(th.sig);
        edge.end();
    }
    var head = ui.div(c).row().grow().gap(11).pl(16).py(9).itemsCenter();
    ui.icon(c, icon, .{ .size = 16, .color = if (on) th.sig else th.bone3 });
    th.label(c, label, if (on) th.bone else th.bone3);
    head.end();
    if (badge.len > 0) {
        var r = ui.div(c).pr(14);
        defer r.end();
        if (tag) {
            var t = ui.div(c).px(4).py(1).bg(th.sig);
            defer t.end();
            ui.text(c, badge, .{ .size = 8.5, .weight = .semibold, .mono = true, .color = th.ink0 });
        } else th.mono(c, badge, 10.5, badge_color);
    }
    return clicked;
}

/// Needs you, Changes and Apps, above the rest of the rail.
pub fn railSections(s: *app.State, c: *ui.Context) void {
    const n = needs.counts(s);
    const g = &s.glance;
    var nb: []const u8 = "";
    if (n.fail + n.warn > 0) nb = c.print("{d}", .{n.fail + n.warn});
    if (railItem(s, c, "gf.nav.needs", "Needs you", s.route == .needs, nb, if (n.fail > 0) th.crit else th.warn, false, n.fail > 0)) s.go(.needs);
    const cb: []const u8 = if (g.unseen_matters > 0) c.print("{d} NEW", .{g.unseen_matters}) else "";
    if (railItem(s, c, "gf.nav.changes", "Changes", s.route == .changes, cb, th.sig, true, false)) s.go(.changes);
    const app_n = apps.counts(s);
    if (railItem(s, c, "gf.nav.apps", "Apps", s.route == .apps, if (app_n.total > 0) c.print("{d}", .{app_n.total}) else "", th.bone4, false, app_n.fail > 0)) s.go(.apps);
    var gap = ui.div(c).h(10);
    gap.end();
}

// ---------------------------------------------------------------- the namespace picker

var ns_open = false;
var ns_anchor: ui.Rect = .{};
var ns_search: ui.TextBuffer = .{};

/// Per namespace: how many failing and degraded problems, cached per snapshot.
const NsStat = struct { name: []const u8, crit: u32 = 0, warn: u32 = 0 };
var ns_stats: std.ArrayList(NsStat) = .empty;
var ns_stats_key: cm.Key = .{};

fn refreshNsStats(s: *app.State) void {
    if (!ns_stats_key.changed(s.gen, &.{})) return;
    ns_stats.clearRetainingCapacity();
    for (s.kube.namespace_items) |n| ns_stats.append(cm.heap, .{ .name = n.name }) catch {};
    const gr = s.fullGraph() orelse return;
    for (gr.issues) |iss| for (ns_stats.items) |*st| if (std.mem.eql(u8, st.name, iss.namespace)) {
        if (iss.sev == .crit) st.crit += 1 else st.warn += 1;
    };
    // The namespaces in trouble first: the picker itself shows where to look.
    std.mem.sort(NsStat, ns_stats.items, {}, struct {
        fn lt(_: void, x: NsStat, y: NsStat) bool {
            if (x.crit != y.crit) return x.crit > y.crit;
            if (x.warn != y.warn) return x.warn > y.warn;
            return std.mem.order(u8, x.name, y.name) == .lt;
        }
    }.lt);
}

fn nsLabel(c: *ui.Context, s: *const app.State) []const u8 {
    if (s.glance.multi()) {
        var buf: [glance.max_ns * 64]u8 = undefined;
        return c.print("{s}", .{std.mem.replaceOwned(u8, c.alloc(), s.glance.scope.encode(&buf), ",", ", ") catch "several"});
    }
    return if (s.ns_len == 0) "all namespaces" else s.namespace();
}

pub fn nsPicker(s: *app.State, c: *ui.Context) void {
    var row = ui.div(c).row().h(30).pl(10).gap(8).itemsCenter().bg(th.ink1).border(th.rule2);
    defer row.end();
    th.label(c, "NS", th.bone3);
    var box = ui.div(c).row().w(190).h(28).px(10).gap(8).itemsCenter().justifyBetween().control().bg(th.ink0).border(if (ns_open) th.sig else th.rule2);
    defer box.end();
    if (box.clicked()) {
        ns_open = !ns_open;
        ns_search.set("");
    }
    if (c.rects.get(c.node(box.index).id)) |r| ns_anchor = r;
    const label_style: ui.TextStyle = .{ .size = 13, .color = th.bone };
    ui.text(c, th.fit(c, nsLabel(c, s), label_style, 140), label_style);
    ui.icon(c, "chevron.up.chevron.down", .{ .size = 10, .color = th.bone4 });
}

fn nsPopover(s: *app.State, c: *ui.Context) void {
    refreshNsStats(s);
    const w: f32 = 300;
    var pop = ui.div(c).absolute().offset(ns_anchor.x, ns_anchor.y + ns_anchor.h + 4).w(w).column().bg(th.ink1).border(th.rule2).shadowMd();
    defer pop.end();
    _ = pop.interaction();
    {
        var q = ui.div(c).row().wFull().px(12).py(8).border(th.rule);
        defer q.end();
        var f = ui.div(c).row().wFull().h(28).px(10).itemsCenter().bg(th.ink0).border(th.sig);
        defer f.end();
        _ = ui.textField(c, &ns_search, .{ .placeholder = "Find a namespace", .width = .fill, .bare = true, .size = 12 });
    }
    var cur: [glance.max_ns][64]u8 = undefined;
    var cur_len: [glance.max_ns]u8 = @splat(0);
    var n_cur: usize = 0;
    if (s.glance.multi()) {
        for (0..s.glance.scope.n) |i| {
            const nm = s.glance.scope.name(i);
            @memcpy(cur[i][0..nm.len], nm);
            cur_len[i] = @intCast(nm.len);
        }
        n_cur = s.glance.scope.n;
    } else if (s.ns_len > 0) {
        const nm = s.namespace();
        @memcpy(cur[0][0..nm.len], nm[0..@min(nm.len, 64)]);
        cur_len[0] = @intCast(@min(nm.len, 64));
        n_cur = 1;
    }
    var chosen: ?[]const u8 = null; // a name toggled this frame
    var all_clicked = false;
    {
        var body = ui.div(c).column().wFull().maxH(330).scrollY().py(4);
        defer body.end();
        const q = std.mem.trim(u8, ns_search.text(), " ");
        if (q.len == 0) {
            var o = ui.div(c).row().wFull().px(12).py(6).gap(9).itemsCenter().control().hover(th.ink2);
            defer o.end();
            if (o.clicked()) all_clicked = true;
            checkbox(c, n_cur == 0);
            ui.text(c, "all namespaces", .{ .size = 12.5, .color = th.bone2 });
            var sp = ui.div(c).grow();
            sp.end();
            th.mono(c, c.print("{d}", .{ns_stats.items.len}), 10.5, th.bone4);
        }
        var shown: usize = 0;
        for (ns_stats.items) |st| {
            if (q.len > 0 and !cm.matches(&.{st.name}, q)) continue;
            shown += 1;
            var on = false;
            for (0..n_cur) |i| if (std.mem.eql(u8, cur[i][0..cur_len[i]], st.name)) {
                on = true;
            };
            var o = ui.div(c).row().wFull().px(12).py(6).gap(9).itemsCenter().control().hover(th.ink2);
            defer o.end();
            if (o.clicked()) chosen = st.name;
            checkbox(c, on);
            const ns_style: ui.TextStyle = .{ .size = 12.5, .color = if (on) th.bone else th.bone2 };
            ui.text(c, th.fit(c, st.name, ns_style, 170), ns_style);
            var sp = ui.div(c).grow();
            sp.end();
            if (st.crit > 0) th.mono(c, c.print("crit {d}", .{st.crit}), 10.5, th.crit) else if (st.warn > 0) th.mono(c, c.print("warn {d}", .{st.warn}), 10.5, th.warn) else th.mono(c, "ok", 10.5, th.bone4);
        }
        if (shown == 0) {
            var none = ui.div(c).px(12).py(10);
            defer none.end();
            th.mono(c, "No namespace matches.", 11, th.bone3);
        }
    }
    {
        var foot = ui.div(c).row().wFull().px(12).py(10).itemsCenter().justifyBetween().border(th.rule);
        defer foot.end();
        th.mono(c, c.print("kept for {s}", .{th.fit(c, s.kube.context(), .{ .size = 10.5, .mono = true }, 150)}), 10.5, th.bone4);
        if (small(c, "Done", true)) ns_open = false;
    }
    if (all_clicked) gsync.setScope(s, &.{});
    if (chosen) |name| {
        var names: [glance.max_ns + 1][]const u8 = undefined;
        var n: usize = 0;
        var removed = false;
        for (0..n_cur) |i| {
            const have = cur[i][0..cur_len[i]];
            if (std.mem.eql(u8, have, name)) {
                removed = true;
                continue;
            }
            names[n] = have;
            n += 1;
        }
        if (!removed and n < glance.max_ns) {
            names[n] = name;
            n += 1;
        }
        gsync.setScope(s, names[0..n]);
    }
}

// ---------------------------------------------------------------- overlays

/// Over the whole window: the namespace popover, the Resources pickers and the problem drawer.
pub fn overlays(s: *app.State, c: *ui.Context) void {
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        ns_open = false;
        needs.closeDrawer();
        resources.closePicker();
    }
    if (ns_open) {
        // A click outside closes it: a full-window layer under the popover.
        var back = ui.div(c).absolute().wFull().hFull();
        if (back.clicked()) ns_open = false;
        back.end();
        nsPopover(s, c);
    }
    resources.overlay(s, c);
    needs.drawer(s, c);
}
