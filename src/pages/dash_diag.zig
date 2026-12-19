//! The two diagnosis widgets: `verdict` (a banner and the problems, worst first) and `graph`
//! (nodes and edges coloured by health). Both answer the pointer like the charts: hover for a
//! tooltip, click for the detail drawer, and the graph dims what is not next to the node or edge
//! under the pointer.
const std = @import("std");
const ui = @import("myzig").ui;
const th = @import("../ui_theme.zig");
const schema = @import("../dashboards/schema.zig");
const tf = @import("../dashboards/transform.zig");
const view = @import("../dashboards/view.zig");
const vx = @import("../dashboards/view_ext.zig");
const ds = @import("../dashboards/state.zig");
const widgets = @import("dash_widgets.zig");

fn cur() ?widgets.Cx {
    return widgets.cur;
}

// ---------------------------------------------------------------- verdict

fn headlineWord(s: view.Sev) []const u8 {
    return switch (s) {
        .crit => "Something is broken",
        .warn => "Needs a look",
        .ok => "All checks pass",
        .none => "Nothing to judge",
    };
}

pub fn verdict(c: *ui.Context, w: schema.Widget, t: tf.Table, bw: f32, bh: f32) void {
    const a = c.alloc();
    const v = vx.verdict(a, w, t) catch return;
    const col = widgets.sevColor(v.sev);
    var root = ui.div(c).row().wFull().h(bh).gap(14);
    defer root.end();
    // ---- the banner
    {
        const banner_w: f32 = @min(230, bw * 0.3);
        var b = ui.div(c).column().w(banner_w).h(bh).gap(6).px(14).py(12).bg(th.ink1.mix(col, 0.10)).border(col.alpha(0.55));
        defer b.end();
        var edge = ui.div(c).size(banner_w - 30, 3).bg(col);
        edge.end();
        ui.text(c, v.headline, .{ .size = 30, .weight = .bold, .family = th.num_family, .color = col });
        ui.text(c, headlineWord(v.sev), .{ .size = 12, .color = th.bone2, .wrap = true });
        var sp = ui.div(c).h(4);
        sp.end();
        counter(c, "critical", v.crit, .crit);
        counter(c, "warning", v.warn, .warn);
        counter(c, "no data", v.unknown, .none);
        counter(c, "passing", v.ok, .ok);
        // The reasons in a line: the worst names, so the banner says why without a click.
        var names: std.ArrayList(u8) = .empty;
        var n_named: usize = 0;
        for (v.issues) |it| {
            if (it.sev != .crit) continue;
            if (n_named == 3) break;
            names.print(a, "{s}{s}", .{ if (n_named > 0) " · " else "", it.label }) catch {};
            n_named += 1;
        }
        if (names.items.len > 0) {
            var sp2 = ui.div(c).h(4);
            sp2.end();
            ui.text(c, names.items, .{ .size = 11, .color = col, .wrap = true });
        }
    }
    // ---- the problems
    var list = ui.div(c).column().grow().h(bh).gap(1).clip();
    defer list.end();
    const row_h: f32 = 60;
    const room: usize = @intFromFloat(@max(1, @floor((bh - 40) / row_h)));
    var shown: usize = 0;
    var passing: std.ArrayList([]const u8) = .empty;
    for (v.issues, 0..) |it, i| {
        if (it.sev == .ok) {
            passing.append(a, c.print("{s} {s}", .{ it.label, it.value_text })) catch {};
            continue;
        }
        if (shown >= room) continue;
        shown += 1;
        issueRow(c, w, it, i, row_h);
    }
    if (v.crit + v.warn + v.unknown > shown) {
        var more = ui.div(c).row().h(22).itemsCenter().px(6).control().hover(th.ink2);
        defer more.end();
        th.mono(c, c.print("+{d} more not shown here · click to list them all", .{v.crit + v.warn + v.unknown - shown}), 10.5, th.bone3);
        if (more.clicked()) {
            var all: std.ArrayList(u8) = .empty;
            for (v.issues) |it| {
                if (it.sev == .ok) continue;
                all.print(a, "{s} {s}\t{s} ({s})\n", .{ switch (it.sev) {
                    .crit => "CRIT",
                    .warn => "WARN",
                    else => "NO DATA",
                }, it.label, it.value_text, it.threshold }) catch {};
            }
            widgets.openDetail("All checks that need a look", v.sev, all.items);
        }
    }
    if (v.crit + v.warn + v.unknown == 0) {
        var ok = ui.div(c).row().gap(8).py(10).itemsCenter();
        defer ok.end();
        ui.text(c, "● Every check is inside its limits.", .{ .size = 13, .color = widgets.okColor() });
    }
    var sp = ui.div(c).grow();
    sp.end();
    if (passing.items.len > 0) {
        var pr = ui.div(c).row().wFull().gap(6).itemsCenter().clip().pt(6);
        defer pr.end();
        th.mono(c, "PASSING", 9.5, th.bone4);
        for (v.issues) |it| {
            if (it.sev != .ok) continue;
            var chip = ui.div(c).row().gap(5).px(6).h(20).itemsCenter().bg(th.ink1.mix(widgets.okColor(), 0.08)).border(widgets.okColor().alpha(0.3));
            const h = widgets.hit(&chip);
            defer chip.end();
            th.mono(c, c.print("{s} {s}", .{ it.label, it.value_text }), 10, th.bone2);
            issueTip(c, w, it, h);
        }
    }
}

fn counter(c: *ui.Context, label: []const u8, n: usize, sev: view.Sev) void {
    var r = ui.div(c).row().gap(8).itemsCenter();
    defer r.end();
    var dot = ui.div(c).size(8, 8).roundedFull().bg(if (n == 0) th.bone4.alpha(0.5) else widgets.sevColor(sev));
    dot.end();
    ui.text(c, c.print("{d}", .{n}), .{ .size = 15, .weight = .bold, .family = th.num_family, .color = if (n == 0) th.bone4 else th.bone });
    ui.text(c, label, .{ .size = 11.5, .color = th.bone3 });
}

fn issueRow(c: *ui.Context, w: schema.Widget, it: vx.Issue, index: usize, row_h: f32) void {
    const col = widgets.sevColor(it.sev);
    const sel = if (cur()) |k| k.st.pui[k.idx].selected else null;
    var row = ui.div(c).row().wFull().h(row_h).gap(10).px(10).py(6).bg(th.ink1.mix(col, if (sel != null and sel.? == index) 0.16 else 0.07)).border(col.alpha(0.25));
    const h = widgets.hit(&row);
    if (h.hover) row = row.bg(th.ink1.mix(col, 0.18));
    defer row.end();
    var edge = ui.div(c).size(3, row_h - 14).bg(col);
    edge.end();
    var body = ui.div(c).column().grow().gap(2);
    {
        defer body.end();
        var top = ui.div(c).row().wFull().justifyBetween().itemsCenter();
        {
            defer top.end();
            ui.text(c, c.print("{s}  {s}", .{ switch (it.sev) {
                .crit => "CRIT",
                .warn => "WARN",
                else => "NO DATA",
            }, it.label }), .{ .size = 12.5, .weight = .semibold, .color = th.bone });
            ui.text(c, it.value_text, .{ .size = 15, .weight = .bold, .family = th.num_family, .color = col });
        }
        if (it.why.len > 0) ui.text(c, th.fit(c, it.why, .{ .size = 11 }, 700), .{ .size = 11, .color = th.bone3 });
        if (it.check.len > 0) ui.text(c, th.fit(c, c.print("Check: {s}", .{it.check}), .{ .size = 11 }, 700), .{ .size = 11, .color = th.bone2 });
    }
    issueTip(c, w, it, h);
    if (h.click) if (cur()) |k| {
        k.st.pui[k.idx].selected = index;
    };
}

fn issueTip(c: *ui.Context, w: schema.Widget, it: vx.Issue, h: widgets.Hit) void {
    _ = w;
    const a = c.alloc();
    if (h.hover) widgets.tip = .{ .title = it.label, .sev = it.sev, .lines = blk: {
        var out: std.ArrayList(widgets.TipLine) = .empty;
        out.append(a, .{ .color = widgets.sevColor(it.sev), .text = c.print("Now: {s} ({s})", .{ it.value_text, widgets.sevWord(it.sev) }) }) catch {};
        if (it.threshold.len > 0) out.append(a, .{ .color = th.bone3, .text = c.print("Rule: {s}", .{it.threshold}) }) catch {};
        if (it.why.len > 0) out.append(a, .{ .color = th.bone3, .text = it.why }) catch {};
        break :blk out.items;
    } };
    if (h.click) {
        var body: std.ArrayList(u8) = .empty;
        body.print(a, "Now\t{s}\nState\t{s}\n", .{ it.value_text, widgets.sevWord(it.sev) }) catch {};
        if (it.threshold.len > 0) body.print(a, "Rule\t{s}\n", .{it.threshold}) catch {};
        if (it.why.len > 0) body.print(a, "Why it matters\t{s}\n", .{it.why}) catch {};
        if (it.check.len > 0) body.print(a, "What to check\t{s}\n", .{it.check}) catch {};
        widgets.openDetail(it.label, it.sev, body.items);
    }
}

// ---------------------------------------------------------------- graph

const Edges = struct {
    g: *const vx.Graph,
    w: f32,
    h: f32,
    nw: f32,
    /// A node or edge the pointer is on; what is not next to it is dimmed.
    focus_node: ?usize,
    focus_edge: ?usize,
    colors: [3]ui.Color,
};

fn related(g: *const vx.Graph, fn_: ?usize, fe: ?usize, edge: usize) bool {
    if (fn_ == null and fe == null) return true;
    const e = g.edges[edge];
    if (fe) |x| return x == edge;
    return e.from == fn_.? or e.to == fn_.?;
}

fn sevIndex(s: view.Sev) usize {
    return switch (s) {
        .crit => 2,
        .warn => 1,
        else => 0,
    };
}

fn drawEdges(cx: *const Edges, p: *ui.Painter) void {
    const g = cx.g;
    for (g.edges, 0..) |e, i| {
        const a = g.nodes[e.from];
        const b = g.nodes[e.to];
        const x0 = a.x * cx.w + cx.nw / 2;
        const y0 = a.y * cx.h;
        const x1 = b.x * cx.w - cx.nw / 2;
        const y1 = b.y * cx.h;
        const rel = related(g, cx.focus_node, cx.focus_edge, i);
        const col = widgets.sevColor(e.sev);
        const alpha: f32 = if (rel) (if (e.sev == .crit or e.sev == .warn) 0.95 else 0.6) else 0.14;
        const width: f32 = if (e.sev == .crit) 3 else if (e.sev == .warn) 2.2 else 1.5;
        var path = p.path();
        const mid = (x0 + x1) / 2;
        path.moveTo(x0, y0);
        path.cubicTo(mid, y0, mid, y1, x1 - 7, y1);
        p.stroke(&path, ui.Paint.color(col.alpha(alpha)), .{ .width = width, .join = .round });
        // The arrowhead.
        var head = p.path();
        head.moveTo(x1, y1);
        head.lineTo(x1 - 9, y1 - 5);
        head.lineTo(x1 - 9, y1 + 5);
        head.close();
        p.fill(&head, ui.Paint.color(col.alpha(alpha)));
    }
}

fn dimmedNode(g: *const vx.Graph, fn_: ?usize, fe: ?usize, i: usize) bool {
    if (fn_ == null and fe == null) return false;
    if (fe) |e| return g.edges[e].from != i and g.edges[e].to != i;
    if (fn_.? == i) return false;
    for (g.edges) |e| {
        if ((e.from == fn_.? and e.to == i) or (e.to == fn_.? and e.from == i)) return false;
    }
    return true;
}

pub fn graphView(c: *ui.Context, w: schema.Widget, t: tf.Table, bw: f32, bh: f32) void {
    const a = c.alloc();
    const g = a.create(vx.Graph) catch return;
    g.* = vx.graph(a, w, t) catch return;
    if (g.nodes.len == 0) return;
    var per_depth: [12]usize = @splat(0);
    for (g.nodes) |n| per_depth[@min(n.depth, 11)] += 1;
    var most: usize = 1;
    for (per_depth) |n| most = @max(most, n);
    const nw: f32 = @min(176, bw / @as(f32, @floatFromInt(g.depths)) - 46);
    const nh: f32 = @min(54, bh / @as(f32, @floatFromInt(most)) - 8);
    var box = ui.div(c).wFull().h(bh);
    defer box.end();
    const it = box.interaction();
    if (c.hot == it.id) c.cursor_hand = false;
    var fnode: ?usize = null;
    var fedge: ?usize = null;
    var mx: f32 = 0;
    var my: f32 = 0;
    if (it.rect) |r| if (it.hovered) {
        mx = c.input.mouse.x - r.x;
        my = c.input.mouse.y - r.y;
        c.wants_moves = true;
        fnode = vx.nodeAt(g.*, bw, bh, nw, nh, mx, my);
        if (fnode == null) fedge = vx.edgeAt(g.*, bw, bh, nw, mx, my, 9);
        if (fnode != null or fedge != null) c.cursor_hand = true;
    };
    // A selected node keeps its neighbours lit when the pointer is elsewhere.
    const state = if (cur()) |k| &k.st.pui[k.idx] else null;
    if (fnode == null and fedge == null) if (state) |s| if (s.selected) |sl| if (sl < g.nodes.len) {
        fnode = sl;
    };
    const ec = a.create(Edges) catch return;
    ec.* = .{ .g = g, .w = bw, .h = bh, .nw = nw, .focus_node = fnode, .focus_edge = fedge, .colors = .{ th.bone4, th.warn, th.crit } };
    _ = ui.canvas(c, .{ .w = bw, .h = bh }, .{}, @as(*const Edges, ec), drawEdges);
    // Edge labels sit on the middle of their edge.
    for (g.edges, 0..) |e, i| {
        if (e.label.len == 0) continue;
        const na = g.nodes[e.from];
        const nb = g.nodes[e.to];
        const lx = ((na.x * bw + nw / 2) + (nb.x * bw - nw / 2)) / 2;
        const ly = (na.y * bh + nb.y * bh) / 2;
        const rel = related(g, fnode, fedge, i);
        const col = widgets.sevColor(e.sev);
        const lw = c.text.width(e.label, .{ .size = 10.5, .mono = true }) + 12;
        var lab = ui.div(c).absolute().offset(lx - lw / 2, ly - 10).row().px(6).h(20).itemsCenter().bg(th.ink1).border(col.alpha(if (rel) 0.8 else 0.2)).rounded(3).opacity(if (rel) 1 else 0.35);
        defer lab.end();
        th.mono(c, e.label, 10.5, if (e.sev == .none or e.sev == .ok) th.bone2 else col);
    }
    for (g.nodes, 0..) |n, i| {
        const col = widgets.sevColor(n.sev);
        const dim = dimmedNode(g, fnode, fedge, i);
        const on = fnode != null and fnode.? == i;
        var nd = ui.div(c).absolute().offset(n.x * bw - nw / 2, n.y * bh - nh / 2).column().w(nw).h(nh).gap(1).px(10).py(5).bg(th.ink1.mix(col, if (on) 0.22 else 0.10)).border(col.alpha(if (on) 1 else 0.6)).rounded(4).opacity(if (dim) 0.3 else 1).clip();
        defer nd.end();
        {
            var top = ui.div(c).row().gap(6).itemsCenter();
            defer top.end();
            var dot = ui.div(c).size(7, 7).roundedFull().bg(col);
            dot.end();
            ui.text(c, th.fit(c, n.label, .{ .size = 12, .mono = true, .weight = .semibold }, nw - 34), .{ .size = 12, .mono = true, .weight = .semibold, .color = th.bone });
        }
        if (n.sub.len > 0) ui.text(c, th.fit(c, n.sub, .{ .size = 10.5 }, nw - 20), .{ .size = 10.5, .color = th.bone3 });
        if (n.value_text.len > 0 and nh > 46) ui.text(c, th.fit(c, n.value_text, .{ .size = 10.5, .mono = true }, nw - 20), .{ .size = 10.5, .mono = true, .color = if (n.sev == .warn or n.sev == .crit) col else th.bone2 });
    }
    // ---- tooltip and detail
    const hov_node = if (it.rect != null and it.hovered) vx.nodeAt(g.*, bw, bh, nw, nh, mx, my) else null;
    const hov_edge = if (hov_node == null and it.rect != null and it.hovered) vx.edgeAt(g.*, bw, bh, nw, mx, my, 9) else null;
    if (hov_node) |ni| {
        const n = g.nodes[ni];
        var out: std.ArrayList(widgets.TipLine) = .empty;
        out.append(a, .{ .color = widgets.sevColor(n.sev), .text = c.print("State: {s}", .{widgets.sevWord(n.sev)}) }) catch {};
        if (n.sub.len > 0) out.append(a, .{ .color = th.bone3, .text = n.sub }) catch {};
        if (n.value_text.len > 0) out.append(a, .{ .color = th.bone3, .text = n.value_text }) catch {};
        var links: usize = 0;
        for (g.edges) |e| {
            if (e.from == ni or e.to == ni) links += 1;
        }
        out.append(a, .{ .color = th.bone3, .text = c.print("{d} link{s}", .{ links, if (links == 1) "" else "s" }) }) catch {};
        widgets.tip = .{ .title = n.label, .sev = n.sev, .lines = out.items };
        if (it.clicked) {
            var body: std.ArrayList(u8) = .empty;
            body.print(a, "State\t{s}\nDetail\t{s}\nValue\t{s}\n", .{ widgets.sevWord(n.sev), n.sub, n.value_text }) catch {};
            for (g.edges) |e| {
                if (e.from == ni) body.print(a, "To {s}\t{s} ({s})\n", .{ g.nodes[e.to].label, if (e.label.len > 0) e.label else "linked", widgets.sevWord(e.sev) }) catch {};
                if (e.to == ni) body.print(a, "From {s}\t{s} ({s})\n", .{ g.nodes[e.from].label, if (e.label.len > 0) e.label else "linked", widgets.sevWord(e.sev) }) catch {};
            }
            if (widgets.hintOf(w).len > 0) body.print(a, "What to check\t{s}\n", .{widgets.hintOf(w)}) catch {};
            if (state) |s| s.selected = ni;
            widgets.openDetail(n.label, n.sev, body.items);
        }
    } else if (hov_edge) |ei| {
        const e = g.edges[ei];
        const from = g.nodes[e.from].label;
        const to = g.nodes[e.to].label;
        // The lines must live until the panel draws the tip: `&.{ ... }` with run-time values is
        // a temporary on this function's stack (the crash of 16:43), so copy it to the frame.
        const edge_lines = a.dupe(widgets.TipLine, &.{
            .{ .color = widgets.sevColor(e.sev), .text = c.print("{s}: {s}", .{ if (e.label.len > 0) "Link" else "State", if (e.label.len > 0) e.label else widgets.sevWord(e.sev) }) },
        }) catch &.{};
        widgets.tip = .{ .title = c.print("{s} → {s}", .{ from, to }), .sev = e.sev, .lines = edge_lines };
        if (it.clicked) {
            var body: std.ArrayList(u8) = .empty;
            body.print(a, "From\t{s}\nTo\t{s}\nValue\t{s}\nState\t{s}\n", .{ from, to, e.label, widgets.sevWord(e.sev) }) catch {};
            if (widgets.hintOf(w).len > 0) body.print(a, "What to check\t{s}\n", .{widgets.hintOf(w)}) catch {};
            widgets.openDetail(c.print("{s} → {s}", .{ from, to }), e.sev, body.items);
        }
    } else if (it.clicked) if (state) |s| {
        s.selected = null;
    };
}
