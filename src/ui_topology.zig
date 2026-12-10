//! Topology freepad: the chain from namespace to the internet edge on a canvas you can pan,
//! zoom and rearrange. Nodes are boxes under one world transform (the GPU scales them, so
//! panning and zooming never re-lay text). Links are small canvases in screen space, one per
//! visible link: panning only moves them, so nothing is rasterized again until a link's shape
//! changes (a zoom, or a dragged end). Everything off screen is skipped.
//! Contract: design-options/futuristic-ui/topology.js and NOTES.md.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const th = @import("ui_theme.zig");
const topology = @import("topology.zig");
const app = @import("app_state.zig");
const log = @import("log.zig");

const W = topology.node_w;
const H = topology.node_h;
const SW = topology.tile_w;
const min_k: f32 = 0.2;
const max_k: f32 = 2.4;
const far_k: f32 = 0.7;
const iss_w: f32 = 256;
const insp_w: f32 = 312;

pub const View = struct {
    // Camera: screen = (cx + x·k, cy + y·k) in the pad's own coordinates.
    cx: f32 = 0,
    cy: f32 = 0,
    k: f32 = 0.6,
    /// The graph the camera, selection and positions were set up for.
    graph_gen: u64 = 0,
    graph_nodes: usize = 0,
    sel: ?u32 = null,
    edge: ?u32 = null,
    issue: ?u32 = null,
    layer_cfg: bool = true,
    layer_infra: bool = true,
    layer_aws: bool = true,
    mini: bool = true,
    hud_iss: bool = true,
    /// Shrunk nodes, by node id (owned keys).
    small: std.StringHashMapUnmanaged(void) = .empty,
    /// Moved nodes: "context|scope|id" → world position (owned keys).
    pos: std.StringHashMapUnmanaged([2]f32) = .empty,
    drag_node: ?u32 = null,
    drag_moved: bool = false,
    drag_mouse: ui.Point = .{},
    drag_from: [2]f32 = .{ 0, 0 },
    panning: bool = false,
    pan_moved: bool = false,
    pan_mouse: ui.Point = .{},
    pan_from: [2]f32 = .{ 0, 0 },
    mini_drag: bool = false,
    /// The pad's rectangle in the window last frame.
    pad: ui.Rect = .{ .x = 0, .y = 0, .w = 1200, .h = 800 },
    /// The floating panels' rectangles last frame: the wheel over them scrolls them, not the pad.
    huds: [4]ui.Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),

    pub fn deinit(v: *View, gpa: std.mem.Allocator) void {
        var it = v.small.keyIterator();
        while (it.next()) |key| gpa.free(key.*);
        v.small.deinit(gpa);
        var pit = v.pos.keyIterator();
        while (pit.next()) |key| gpa.free(key.*);
        v.pos.deinit(gpa);
    }

    fn isSmall(v: *const View, n: *const topology.Node) bool {
        return v.small.contains(n.id);
    }

    fn setSmall(v: *View, gpa: std.mem.Allocator, id: []const u8, on: bool) void {
        if (on) {
            if (v.small.contains(id)) return;
            const key = gpa.dupe(u8, id) catch return;
            v.small.put(gpa, key, {}) catch gpa.free(key);
        } else if (v.small.fetchRemove(id)) |kv| gpa.free(kv.key);
    }
};

fn vis(v: *const View, n: *const topology.Node) bool {
    return switch (n.lane) {
        .infra => v.layer_infra,
        .cfg => if (n.aws) v.layer_aws else v.layer_cfg,
        .main => if (n.aws) v.layer_aws else true,
    };
}

const Box = struct { x: f32, y: f32, w: f32, h: f32 };

fn boxOf(v: *const View, n: *const topology.Node) Box {
    return if (v.isSmall(n)) .{ .x = n.x + (W - SW) / 2, .y = n.y, .w = SW, .h = H } else .{ .x = n.x, .y = n.y, .w = W, .h = H };
}

/// The issue being traced, if any.
fn curIssue(v: *const View, g: *const topology.Graph) ?*const topology.Issue {
    const i = v.issue orelse return null;
    return if (i < g.issues.len) &g.issues[i] else null;
}

fn onPath(iss: ?*const topology.Issue, idx: u32) bool {
    const i = iss orelse return false;
    return std.mem.indexOfScalar(u32, i.path, idx) != null;
}

fn inspOpen(v: *const View) bool {
    return v.sel != null or v.edge != null or v.issue != null;
}

const Insets = struct { l: f32, r: f32, t: f32, b: f32 };

fn insets(v: *const View) Insets {
    return .{ .l = if (v.hud_iss) iss_w + 28 else 24, .r = if (inspOpen(v)) insp_w + 28 else 24, .t = 28, .b = 70 };
}

/// A camera that shows these nodes, between `lo` and `hi` zoom.
fn viewFor(v: *View, g: *const topology.Graph, ids: ?[]const u32, lo: f32, hi: f32) void {
    var x0: f32 = std.math.inf(f32);
    var y0: f32 = std.math.inf(f32);
    var x1: f32 = -std.math.inf(f32);
    var y1: f32 = -std.math.inf(f32);
    var any = false;
    if (ids) |list| {
        for (list) |i| if (i < g.nodes.len and vis(v, &g.nodes[i])) {
            const n = &g.nodes[i];
            x0 = @min(x0, n.x);
            y0 = @min(y0, n.y);
            x1 = @max(x1, n.x + W);
            y1 = @max(y1, n.y + H);
            any = true;
        };
    } else for (g.nodes) |*n| if (vis(v, n)) {
        x0 = @min(x0, n.x);
        y0 = @min(y0, n.y);
        x1 = @max(x1, n.x + W);
        y1 = @max(y1, n.y + H);
        any = true;
    };
    if (!any) return;
    const in = insets(v);
    const aw = @max(200, v.pad.w - in.l - in.r);
    const ah = @max(160, v.pad.h - in.t - in.b);
    const k = std.math.clamp(@min(aw / (x1 - x0 + 40), ah / (y1 - y0 + 40)), lo, hi);
    v.k = k;
    v.cx = in.l + aw / 2 - ((x0 + x1) / 2) * k;
    v.cy = in.t + ah / 2 - ((y0 + y1) / 2) * k;
}

fn centerOn(v: *View, n: *const topology.Node, k: f32) void {
    const in = insets(v);
    v.k = std.math.clamp(k, min_k, max_k);
    v.cx = in.l + (v.pad.w - in.l - in.r) / 2 - (n.x + W / 2) * v.k;
    v.cy = in.t + (v.pad.h - in.t - in.b) / 2 - (n.y + H / 2) * v.k;
}

/// The request chain (main lane) first, never below 50%: when it is wider, the namespace column
/// starts at the left. Attachments sit above it and placement below, a scroll away.
fn initialView(v: *View, g: *const topology.Graph) void {
    var main: std.ArrayList(u32) = .empty;
    defer main.deinit(std.heap.page_allocator);
    for (g.nodes, 0..) |*n, i| if (n.lane == .main) main.append(std.heap.page_allocator, @intCast(i)) catch {};
    viewFor(v, g, if (main.items.len > 0) main.items else null, min_k, 1.05);
    if (v.k < 0.5) {
        var x0: f32 = std.math.inf(f32);
        var y0: f32 = std.math.inf(f32);
        var y1: f32 = -std.math.inf(f32);
        for (g.nodes) |*n| if (vis(v, n) and n.lane == .main) {
            x0 = @min(x0, n.x);
            y0 = @min(y0, n.y);
            y1 = @max(y1, n.y + H);
        };
        const in = insets(v);
        v.k = 0.5;
        v.cx = in.l + 16 - x0 * 0.5;
        v.cy = in.t + (v.pad.h - in.t - in.b) / 2 - ((y0 + y1) / 2) * 0.5;
        // A tall chain starts at its top rather than its middle.
        if ((y1 - y0) * 0.5 > v.pad.h) v.cy = in.t + 40 - y0 * 0.5;
    }
}

/// Fits an issue path when it is readable, else centers its root at 60%.
fn tracePath(v: *View, g: *const topology.Graph, iss: *const topology.Issue) void {
    viewFor(v, g, iss.path, min_k, 1);
    if (v.k < 0.45 and iss.root < g.nodes.len) centerOn(v, &g.nodes[iss.root], 0.6);
}

fn zoomAt(v: *View, px: f32, py: f32, f: f32) void {
    const k = std.math.clamp(v.k * f, min_k, max_k);
    v.cx = px - ((px - v.cx) / v.k) * k;
    v.cy = py - ((py - v.cy) / v.k) * k;
    v.k = k;
}

/// Scroll pans; ⌘/Ctrl-scroll and pinch zoom about the pointer.
fn onInput(v: *View, e: ui.InputEvent) bool {
    const at: ui.Point = .{ .x = v.pad.x + e.x, .y = v.pad.y + e.y };
    for (v.huds) |r| if (r.w > 0 and r.contains(at)) return false;
    switch (e.kind) {
        .zoom => zoomAt(v, e.x, e.y, e.scale),
        .scroll => if (e.cmd or e.ctrl) {
            zoomAt(v, e.x, e.y, @exp(-std.math.clamp(e.dy, -60, 60) * 0.006));
        } else {
            v.cx -= e.dx;
            v.cy -= e.dy;
        },
    }
    return true;
}

fn posKey(buf: []u8, s: *const app.State, id: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}|{s}|{s}", .{ s.kube.context(), s.namespace(), id }) catch id;
}

/// A new graph arrived (new snapshot or scope): reapply moved positions, reset selection.
fn adopt(s: *app.State, g: *topology.Graph) void {
    const v = &s.topo;
    var buf: [700]u8 = undefined;
    for (g.nodes) |*n| if (v.pos.get(posKey(&buf, s, n.id))) |p| {
        n.x = p[0];
        n.y = p[1];
    };
    v.sel = null;
    v.edge = null;
    v.issue = null;
    v.graph_gen = s.gen;
    v.graph_nodes = g.nodes.len;
    initialView(v, g);
    log.info("topo", "chain on screen · {d} objects · {d} links · zoom {d:.0}%", .{ g.nodes.len, g.edges.len, v.k * 100 });
}

fn savePos(s: *app.State, n: *const topology.Node) void {
    var buf: [700]u8 = undefined;
    const key = posKey(&buf, s, n.id);
    if (s.topo.pos.getPtr(key)) |p| {
        p.* = .{ n.x, n.y };
        return;
    }
    const owned = s.gpa.dupe(u8, key) catch return;
    s.topo.pos.put(s.gpa, owned, .{ n.x, n.y }) catch s.gpa.free(owned);
}

fn clearPositions(s: *app.State, g: *topology.Graph) void {
    var buf: [700]u8 = undefined;
    for (g.nodes) |*n| {
        if (s.topo.pos.fetchRemove(posKey(&buf, s, n.id))) |kv| s.gpa.free(kv.key);
        n.x = n.x0;
        n.y = n.y0;
    }
}

/// Middle ellipsis that keeps the unique tail (pod hash, "-service") visible.
fn mid(c: *ui.Context, t: []const u8, max: usize) []const u8 {
    if (t.len <= max) return t;
    var tail_len: usize = 8;
    if (std.mem.lastIndexOfScalar(u8, t, '-')) |last| {
        if (std.mem.lastIndexOfScalar(u8, t[0..last], '-')) |prev| {
            if (t.len - prev - 1 <= 9) tail_len = t.len - prev - 1;
        } else if (t.len - last - 1 <= 9) tail_len = t.len - last - 1;
    }
    const head_len = if (max > tail_len + 1) max - tail_len - 1 else 4;
    return c.print("{s}…{s}", .{ t[0..@min(head_len, t.len)], t[t.len - tail_len ..] });
}

/// The pod's unique suffix ("…7d9f-qq4c") for far zoom and tiles.
fn short(c: *ui.Context, n: *const topology.Node) []const u8 {
    if (n.kind != .pod) return n.title;
    var it = std.mem.splitBackwardsScalar(u8, n.title, '-');
    const a = it.next() orelse return n.title;
    const b = it.next() orelse return n.title;
    if (it.next() == null) return n.title;
    return c.print("…{s}-{s}", .{ b, a });
}

// ---------------------------------------------------------------- page

pub fn draw(s: *app.State, c: *ui.Context) void {
    const v = &s.topo;
    ui.column(c, .{ .width = .fill, .height = .fill, .background = th.ink0 });
    defer ui.end(c);
    const g = s.chainGraph() orelse {
        header(s, c, null);
        empty(c, "The chain appears once the cluster has loaded.");
        return;
    };
    if (v.graph_gen != s.gen or v.graph_nodes != g.nodes.len) adopt(s, g);
    consumePending(s, g);
    keys(s, c, g);
    header(s, c, g);
    stageBar(s, c, g);
    if (g.nodes.len == 0) {
        empty(c, if (s.kube_loading) "Loading the cluster…" else "No objects in this scope.");
        return;
    }
    pad(s, c, g);
}

fn empty(c: *ui.Context, msg: []const u8) void {
    var box = ui.div(c).grow().wFull().center();
    defer box.end();
    th.mono(c, msg, 12, th.bone3);
}

fn consumePending(s: *app.State, g: *topology.Graph) void {
    const v = &s.topo;
    if (s.pending.issue) |id| {
        for (g.issues, 0..) |*iss, i| if (std.mem.eql(u8, iss.id, id)) {
            v.issue = @intCast(i);
            v.sel = null;
            v.edge = null;
            reveal(v, g, iss.path);
            tracePath(v, g, iss);
        };
    }
    if (s.pending.focus) |id| if (g.find(id) == null) log.warn("topo", "{s} is not in this chain", .{id});
    if (s.pending.focus) |id| if (g.find(id)) |i| {
        v.sel = i;
        v.edge = null;
        reveal(v, g, &.{i});
        centerOn(v, &g.nodes[i], 1);
    };
    if (s.pending.stage) |stage| fitStage(v, g, stage);
    if (s.pending.issue) |p| s.gpa.free(p);
    if (s.pending.focus) |p| s.gpa.free(p);
    s.pending = .{};
}

/// Turns on the lanes the given nodes are in.
fn reveal(v: *View, g: *const topology.Graph, ids: []const u32) void {
    for (ids) |i| if (i < g.nodes.len) {
        const n = &g.nodes[i];
        if (vis(v, n)) continue;
        switch (n.lane) {
            .infra => v.layer_infra = true,
            else => if (n.aws) {
                v.layer_aws = true;
            } else {
                v.layer_cfg = true;
            },
        }
    };
}

fn fitStage(v: *View, g: *const topology.Graph, stage: topology.Stage) void {
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(std.heap.page_allocator);
    for (g.nodes, 0..) |*n, i| if (n.stage == stage and vis(v, n)) ids.append(std.heap.page_allocator, @intCast(i)) catch {};
    if (ids.items.len > 0) viewFor(v, g, ids.items, 0.35, 1);
}

fn keys(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    if (s.search_open or s.add.open) return;
    const midx = v.pad.w / 2;
    const midy = v.pad.h / 2;
    if (c.shortcut(.{ .key = 'f' })) viewFor(v, g, null, min_k, 1.05);
    if (c.shortcut(.{ .key = '0' })) zoomAt(v, midx, midy, 1 / v.k);
    if (c.shortcut(.{ .key = '=' }) or c.shortcut(.{ .key = '+' })) zoomAt(v, midx, midy, 1.2);
    if (c.shortcut(.{ .key = '-' })) zoomAt(v, midx, midy, 1.0 / 1.2);
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        if (v.sel != null or v.edge != null) {
            v.sel = null;
            v.edge = null;
        } else v.issue = null;
    }
    if (v.sel) |i| {
        const n = &g.nodes[i];
        const step: f32 = 8;
        var moved = false;
        if (c.shortcut(.{ .key = ui.Shortcut.left })) {
            n.x -= step;
            moved = true;
        }
        if (c.shortcut(.{ .key = ui.Shortcut.right })) {
            n.x += step;
            moved = true;
        }
        if (c.shortcut(.{ .key = ui.Shortcut.up })) {
            n.y -= step;
            moved = true;
        }
        if (c.shortcut(.{ .key = ui.Shortcut.down })) {
            n.y += step;
            moved = true;
        }
        if (moved) {
            savePos(s, n);
            saveLayout(s);
        }
    }
}

fn header(s: *app.State, c: *ui.Context, g: ?*topology.Graph) void {
    var row = ui.div(c).row().wFull().h(42).px(20).gap(18).itemsCenter().justifyBetween();
    defer row.end();
    {
        var left = ui.div(c).row().gap(18).itemsCenter();
        defer left.end();
        var crumb = ui.div(c).row();
        th.label(c, "03 / Topology / ", th.bone4);
        th.label(c, "Chain", th.sig);
        crumb.end();
        const scope = if (s.ns_len == 0) "all namespaces" else c.print("ns/{s}", .{s.namespace()});
        th.mono(c, c.print("{s} / {s}", .{ s.kube.context(), scope }), 11, th.bone3);
        if (g) |graph| if (graph.nodes.len > 1500) th.mono(c, "large scope · pick a namespace for a closer chain", 10.5, th.warn);
    }
    th.mono(c, "Scope follows the namespace filter · links are drawn only from API evidence", 10.5, th.bone4);
}

const StageStat = struct { count: u32 = 0, bad: u32 = 0, sev: topology.Sev = .ok, hit: bool = false };

fn stageBar(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var stats: [topology.stage_count]StageStat = @splat(.{});
    const iss = curIssue(v, g);
    for (g.nodes, 0..) |*n, i| {
        if (n.stage == .none or !vis(v, n)) continue;
        const st = &stats[@intFromEnum(n.stage)];
        st.count += 1;
        const sev: topology.Sev = if (n.sev == .unk) .warn else n.sev;
        if (sev != .ok) st.bad += 1;
        st.sev = st.sev.worst(sev);
        if (onPath(iss, @intCast(i))) st.hit = true;
    }
    const root_stage: ?topology.Stage = if (iss) |x| (if (x.root < g.nodes.len) g.nodes[x.root].stage else null) else null;
    var bar = ui.div(c).row().wFull().border(th.rule);
    defer bar.end();
    for (stats, 0..) |st, i| {
        const stage: topology.Stage = @enumFromInt(i);
        const is_root = root_stage != null and root_stage.? == stage;
        var cell = ui.div(c).column().grow().minW(90).px(10).pt(8).pb(9).gap(6).bg(if (st.hit) th.ink2 else th.ink0).hover(th.ink1).opacity(if (st.count == 0) 0.35 else 1);
        defer cell.end();
        if (cell.clicked()) fitStage(v, g, stage);
        {
            var top = ui.div(c).absolute().offset(0, -8).h(2).wFull().bg(if (st.sev == .crit) th.crit else if (st.sev == .warn) th.warn else th.ink4);
            top.end();
        }
        {
            var ix = ui.div(c).row().wFull().gap(7).itemsCenter().justifyBetween();
            defer ix.end();
            var left = ui.div(c).row().gap(7).itemsCenter();
            th.mono(c, c.print("{d:0>2}", .{i + 1}), 10, th.bone4);
            ui.icon(c, topology.stage_kinds[i].icon(), .{ .size = 12, .color = if (st.sev == .ok) th.bone3 else th.sevColor(st.sev) });
            left.end();
            if (is_root) th.label(c, "Root", th.sig) else if (st.hit) th.label(c, "Path", th.bone3);
        }
        th.label(c, topology.stage_labels[i], th.bone2);
        var ct = ui.div(c).row().gap(6).itemsEnd();
        defer ct.end();
        th.num(c, c.print("{d}", .{st.count}), 20, th.bone);
        th.mono(c, if (st.bad > 0) c.print("{d} ALERT", .{st.bad}) else if (st.count > 0) "OK" else "—", 10, if (st.bad > 0) th.sevColor(st.sev) else th.bone4);
        if (is_root) {
            var under = ui.div(c).absolute().offset(-10, 52).h(2).w(200).bg(th.sig);
            under.end();
        }
    }
}

// ---------------------------------------------------------------- pad

const Geo = struct { p: [4][2]f32, mx: f32, my: f32 };

/// The link's Bézier in world points: out of the right edge, or the top or bottom edge when the
/// vertical distance dominates (as the prototype's `geo`).
fn geo(v: *const View, a: *const topology.Node, b: *const topology.Node) Geo {
    const ba = boxOf(v, a);
    const bb = boxOf(v, b);
    const ax = ba.x + ba.w / 2;
    const ay = ba.y + H / 2;
    const bx = bb.x + bb.w / 2;
    const by = bb.y + H / 2;
    const dx = bx - ax;
    const dy = by - ay;
    if (@abs(dy) > @abs(dx) * 0.8 and @abs(dy) > H + 10) {
        const sg: f32 = if (dy > 0) 1 else -1;
        const sy = if (sg > 0) ba.y + H else ba.y;
        const ty = if (sg > 0) bb.y else bb.y + H;
        const cc = @max(28, @abs(ty - sy) / 2) * sg;
        return .{ .p = .{ .{ ax, sy }, .{ ax, sy + cc }, .{ bx, ty - cc }, .{ bx, ty } }, .mx = (ax + bx) / 2, .my = (sy + ty) / 2 };
    }
    const sg: f32 = if (dx >= 0) 1 else -1;
    const sx = if (sg > 0) ba.x + ba.w else ba.x;
    const tx = if (sg > 0) bb.x else bb.x + bb.w;
    const cc = @max(30, @abs(tx - sx) / 2) * sg;
    return .{ .p = .{ .{ sx, ay }, .{ sx + cc, ay }, .{ tx - cc, by }, .{ tx, by } }, .mx = (sx + tx) / 2, .my = (ay + by) / 2 };
}

fn bez(p: [4][2]f32, t: f32) [2]f32 {
    const u = 1 - t;
    const a = u * u * u;
    const b = 3 * u * u * t;
    const cc = 3 * u * t * t;
    const d = t * t * t;
    return .{ a * p[0][0] + b * p[1][0] + cc * p[2][0] + d * p[3][0], a * p[0][1] + b * p[1][1] + cc * p[2][1] + d * p[3][1] };
}

fn edgeVisible(v: *const View, g: *const topology.Graph, e: *const topology.Edge) bool {
    return vis(v, &g.nodes[e.a]) and vis(v, &g.nodes[e.b]);
}

fn pad(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    // Drags and pans follow the pointer from the second frame on.
    if (v.drag_node) |i| {
        if (c.input.down and i < g.nodes.len) {
            const n = &g.nodes[i];
            const dx = c.input.mouse.x - v.drag_mouse.x;
            const dy = c.input.mouse.y - v.drag_mouse.y;
            if (!v.drag_moved and @abs(dx) + @abs(dy) >= 4) v.drag_moved = true;
            if (v.drag_moved) {
                n.x = @round(v.drag_from[0] + dx / v.k);
                n.y = @round(v.drag_from[1] + dy / v.k);
            }
            c.wants_moves = true;
        } else {
            if (v.drag_moved and i < g.nodes.len) {
                savePos(s, &g.nodes[i]);
                saveLayout(s);
                log.info("topo", "moved {s} to {d:.0},{d:.0}", .{ g.nodes[i].id, g.nodes[i].x, g.nodes[i].y });
            }
            v.drag_node = null;
        }
    }
    if (v.panning) {
        if (c.input.down) {
            const dx = c.input.mouse.x - v.pan_mouse.x;
            const dy = c.input.mouse.y - v.pan_mouse.y;
            if (!v.pan_moved and @abs(dx) + @abs(dy) >= 4) v.pan_moved = true;
            if (v.pan_moved) {
                v.cx = v.pan_from[0] + dx;
                v.cy = v.pan_from[1] + dy;
            }
            c.wants_moves = true;
        } else {
            v.panning = false;
            if (!v.pan_moved) clickEmpty(v, g, c.input.mouse.x - v.pad.x, c.input.mouse.y - v.pad.y);
        }
    }

    var area = ui.div(c).grow().wFull().clip().bg(th.ink0).handleInput(v, onInput);
    defer area.end();
    const it = area.interaction();
    if (it.rect) |r| v.pad = r;
    if (it.pressed and !v.panning and v.drag_node == null and !v.mini_drag) {
        v.panning = true;
        v.pan_moved = false;
        v.pan_mouse = c.input.mouse;
        v.pan_from = .{ v.cx, v.cy };
        c.wants_moves = true;
    }
    grid(v, c);
    const iss = curIssue(v, g);
    wires(s, c, g, iss);
    world(s, c, g, iss);
    issuesHud(s, c, g);
    v.huds[1] = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (inspOpen(v)) inspector(s, c, g);
    toolbar(s, c, g);
    v.huds[3] = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (v.mini) minimap(s, c, g);
}

/// A click on empty space selects the link under it, or clears the selection.
fn clickEmpty(v: *View, g: *const topology.Graph, px: f32, py: f32) void {
    var best: ?u32 = null;
    var best_d: f32 = 7;
    for (g.edges, 0..) |*e, ei| {
        if (!edgeVisible(v, g, e)) continue;
        const gm = geo(v, &g.nodes[e.a], &g.nodes[e.b]);
        var t: f32 = 0;
        while (t <= 1.0001) : (t += 0.05) {
            const q = bez(gm.p, t);
            const sx = v.cx + q[0] * v.k;
            const sy = v.cy + q[1] * v.k;
            const d = @sqrt((sx - px) * (sx - px) + (sy - py) * (sy - py));
            if (d < best_d) {
                best_d = d;
                best = @intCast(ei);
            }
        }
    }
    if (best) |ei| {
        v.edge = ei;
        v.sel = null;
    } else {
        v.sel = null;
        v.edge = null;
    }
}

fn grid(v: *const View, c: *ui.Context) void {
    const step = 120 * v.k;
    if (step < 18) return;
    const line = th.bone.alpha(0.035);
    var x = @mod(v.cx, step);
    while (x < v.pad.w) : (x += step) {
        var d = ui.div(c).absolute().offset(x, 0).w(1).h(v.pad.h).bg(line);
        d.end();
    }
    var y = @mod(v.cy, step);
    while (y < v.pad.h) : (y += step) {
        var d = ui.div(c).absolute().offset(0, y).h(1).w(v.pad.w).bg(line);
        d.end();
    }
}

/// One straight piece of a link: a thin GPU box turned to the segment's angle. Links are built
/// from these instead of pictures, so no link ever needs a texture, however long it is.
fn seg(c: *ui.Context, x0: f32, y0: f32, x1: f32, y1: f32, w: f32, color: ui.Color) void {
    const dx = x1 - x0;
    const dy = y1 - y0;
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.3) return;
    const ang = std.math.atan2(dy, dx) * 180 / std.math.pi;
    ui.column(c, .{
        .absolute = true,
        .offset = .{ .x = x0, .y = y0 - w / 2 },
        .width = .{ .px = len + 0.4 },
        .height = .{ .px = w },
        .background = color,
        .transform = ui.Affine.rotation(ang),
        .transform_origin = .{ .x = 0, .y = 0.5 },
    });
    ui.end(c);
}

fn dist(a: [2]f32, b: [2]f32) f32 {
    return @sqrt((b[0] - a[0]) * (b[0] - a[0]) + (b[1] - a[1]) * (b[1] - a[1]));
}

fn wires(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    const margin: f32 = 40;
    const vw = v.pad.w + margin;
    const vh = v.pad.h + margin;
    for (g.edges, 0..) |*e, ei| {
        if (!edgeVisible(v, g, e)) continue;
        const gm = geo(v, &g.nodes[e.a], &g.nodes[e.b]);
        var sp: [4][2]f32 = undefined;
        var x0: f32 = std.math.inf(f32);
        var y0: f32 = std.math.inf(f32);
        var x1: f32 = -std.math.inf(f32);
        var y1: f32 = -std.math.inf(f32);
        for (gm.p, 0..) |q, j| {
            sp[j] = .{ v.cx + q[0] * v.k, v.cy + q[1] * v.k };
            x0 = @min(x0, sp[j][0]);
            y0 = @min(y0, sp[j][1]);
            x1 = @max(x1, sp[j][0]);
            y1 = @max(y1, sp[j][1]);
        }
        // Off screen: nothing to draw.
        if (x1 < -margin or y1 < -margin or x0 > vw or y0 > vh) continue;
        const on = if (iss) |x| onPath(x, e.a) and onPath(x, e.b) else if (v.sel) |sel| sel == e.a or sel == e.b else false;
        const chosen = v.edge != null and v.edge.? == ei;
        const dim = iss != null and !on;
        var color: ui.Color = switch (e.sev) {
            .ok => if (on) th.sig else th.rule3,
            .unk => th.bone3,
            .warn => th.warn,
            .crit => th.crit,
        };
        if (dim) color = color.alpha(0.14);
        const w = (if (chosen) @as(f32, 3) else if (on) @as(f32, 2) else @as(f32, 1.2)) * @max(0.6, @min(v.k, 1.4));
        // Enough pieces for a smooth curve on screen; dashes and dots need short ones.
        const poly = dist(sp[0], sp[1]) + dist(sp[1], sp[2]) + dist(sp[2], sp[3]);
        const step: f32 = switch (e.sev) {
            .crit => 7,
            .unk => 7,
            else => 18,
        };
        const n: usize = @intFromFloat(std.math.clamp(poly / step, 3, 96));
        var prev = sp[0];
        var i: usize = 1;
        while (i <= n) : (i += 1) {
            const q = bez(sp, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)));
            defer prev = q;
            const inside = !(@max(prev[0], q[0]) < -margin or @max(prev[1], q[1]) < -margin or @min(prev[0], q[0]) > vw or @min(prev[1], q[1]) > vh);
            if (!inside) continue;
            switch (e.sev) {
                .crit => if (i % 2 == 1) seg(c, prev[0], prev[1], q[0], q[1], w, color),
                .unk => {
                    var dotb = ui.div(c).absolute().offset(q[0] - w, q[1] - w).size(w * 2, w * 2).bg(color);
                    dotb.end();
                },
                else => seg(c, prev[0], prev[1], q[0], q[1], w, color),
            }
        }
        // Arrowhead: two short strokes back from the end.
        const end = sp[3];
        if (end[0] >= -margin and end[1] >= -margin and end[0] <= vw and end[1] <= vh) {
            const back = bez(sp, 0.94);
            const a = std.math.atan2(end[1] - back[1], end[0] - back[0]);
            const l: f32 = 4 + w * 2;
            for ([_]f32{ 0.5, -0.5 }) |d| {
                const ax = end[0] - l * @cos(a + d);
                const ay = end[1] - l * @sin(a + d);
                seg(c, ax, ay, end[0], end[1], w, color);
            }
        }
        if (e.sev == .unk and v.k >= 0.5) {
            const m = bez(gm.p, 0.5);
            var lbl = ui.div(c).absolute().offset(v.cx + m[0] * v.k - 34, v.cy + m[1] * v.k - 16);
            th.mono(c, "NO EVIDENCE", 9, th.bone3);
            lbl.end();
        }
    }
}

fn world(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    laneLabels(v, c, g);
    const vx0 = -v.cx / v.k - W;
    const vy0 = -v.cy / v.k - H - 20;
    const vx1 = (v.pad.w - v.cx) / v.k + 20;
    const vy1 = (v.pad.h - v.cy) / v.k + 20;
    for (g.nodes, 0..) |*n, i| {
        if (!vis(v, n)) continue;
        const dragging = v.drag_node != null and v.drag_node.? == i;
        if (!dragging and (n.x < vx0 or n.x > vx1 or n.y < vy0 or n.y > vy1)) continue;
        nodeBox(s, c, g, @intCast(i), iss);
    }
}

fn laneLabels(v: *const View, c: *ui.Context, g: *const topology.Graph) void {
    if (v.k < 0.35) return;
    var cfg_x: f32 = std.math.inf(f32);
    var cfg_y: f32 = std.math.inf(f32);
    var inf_x: f32 = std.math.inf(f32);
    var inf_y: f32 = std.math.inf(f32);
    for (g.nodes) |*n| {
        if (!vis(v, n)) continue;
        switch (n.lane) {
            .cfg => {
                cfg_x = @min(cfg_x, n.x0);
                cfg_y = @min(cfg_y, n.y0);
            },
            .infra => {
                inf_x = @min(inf_x, n.x0);
                inf_y = @min(inf_y, n.y0);
            },
            .main => {},
        }
    }
    laneLabel(c, v, 0, g.top - 30, "// REQUEST CHAIN · NAMESPACE → INTERNET EDGE");
    if (cfg_x != std.math.inf(f32)) laneLabel(c, v, cfg_x, cfg_y - 30, "// ATTACHMENTS · CONFIG · SCALING · CERTIFICATES");
    if (inf_x != std.math.inf(f32)) laneLabel(c, v, inf_x, inf_y - 30, "// PLACEMENT · NODE · SUBNET · VPC");
}

fn laneLabel(c: *ui.Context, v: *const View, x: f32, y: f32, text: []const u8) void {
    var d = scaled(ui.div(c).absolute().offset(v.cx + x * v.k, v.cy + y * v.k), v.k);
    defer d.end();
    ui.text(c, text, .{ .size = 9, .weight = .semibold, .mono = true, .color = th.bone4 });
}

/// Scales a box (and its children) by `k` about its top left corner, after layout.
fn scaled(d: ui.Div, k: f32) ui.Div {
    const st = &d.c.node(d.index).style;
    st.transform = ui.Affine.scaling(k, k);
    st.transform_origin = .{ .x = 0, .y = 0 };
    return d;
}

fn select(v: *View, i: ?u32) void {
    v.sel = i;
    v.edge = null;
}

fn nodeBox(s: *app.State, c: *ui.Context, g: *topology.Graph, i: u32, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    const n = &g.nodes[i];
    const small = v.isSmall(n);
    const b = boxOf(v, n);
    const sel = v.sel != null and v.sel.? == i;
    const dim = iss != null and !onPath(iss, i);
    const far = v.k < far_k;
    const scol = th.sevColor(n.sev);
    const bg = if (n.unresolved) th.ink0 else if (n.scope) th.ink2 else if (n.lane != .main) th.ink0 else th.ink1;
    c.keyed(n.id);
    var nd = scaled(ui.div(c).absolute().offset(v.cx + b.x * v.k, v.cy + b.y * v.k).size(b.w, H).bg(bg).border(if (sel) th.sig else if (n.unresolved) th.bone4 else th.rule2).hover(th.ink2).opacity(if (dim) 0.2 else 1), v.k);
    defer nd.end();
    const it = nd.interaction();
    if (it.pressed and v.drag_node == null) {
        v.drag_node = i;
        v.drag_moved = false;
        v.drag_mouse = c.input.mouse;
        v.drag_from = .{ n.x, n.y };
        if (v.sel == null or v.sel.? != i or v.edge != null) select(v, i);
        c.wants_moves = true;
    }
    if (it.double_clicked and !v.drag_moved) {
        v.setSmall(s.gpa, n.id, !small);
        saveLayout(s);
    }
    // State edge on the left.
    {
        var edge = ui.div(c).absolute().offset(-1, -1).size(2, H).bg(if (n.sev == .ok) th.bone4 else scol);
        edge.end();
    }
    if (sel) brackets(c, b.w);
    if (small) {
        tile(s, c, n, small);
        return;
    }
    var col = ui.div(c).column().wFull().hFull().pl(12).pr(8).pt(8).gap(0);
    defer col.end();
    {
        var head = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer head.end();
        const hop = switch (n.lane) {
            .main => c.print("{d:0>2} · {s}", .{ n.col + 1, th.upper(c, n.kind.label()) }),
            .cfg => c.print("+ {s}", .{th.upper(c, n.kind.label())}),
            .infra => c.print("↓ {s}", .{th.upper(c, n.kind.label())}),
        };
        ui.text(c, hop, .{ .size = if (far) 10 else 8.5, .weight = .semibold, .mono = true, .color = th.bone3 });
        var spacer = ui.div(c).grow();
        spacer.end();
        if (!far) {
            const tag = if (n.tag.len > 0) n.tag else if (n.aws) "aws" else n.namespace;
            ui.text(c, mid(c, th.upper(c, tag), 12), .{ .size = 8.5, .weight = .semibold, .mono = true, .color = th.bone4 });
        }
        toggleButton(s, c, n, false);
    }
    var row = ui.div(c).row().wFull().gap(7).itemsCenter().pt(7);
    defer row.end();
    {
        const av_size: f32 = if (far) 28 else 20;
        var av = ui.div(c).size(av_size, av_size).center().bg(th.ink0).border(if (n.sev == .ok) th.rule2 else scol.alpha(0.5));
        defer av.end();
        ui.icon(c, n.kind.icon(), .{ .size = if (far) 19 else 14, .color = if (n.sev == .ok) th.bone2 else scol });
    }
    var tx = ui.div(c).column().grow().gap(3);
    defer tx.end();
    if (far) {
        ui.text(c, mid(c, short(c, n), 12), .{ .size = 17, .weight = .semibold, .color = if (n.sev == .ok) th.bone else scol });
    } else {
        ui.text(c, mid(c, n.title, 20), .{ .size = 11.5, .weight = .semibold, .color = if (n.unresolved) th.bone3 else th.bone });
        ui.text(c, mid(c, n.sub, 26), .{ .size = 10, .mono = true, .color = if (n.sev == .ok) th.bone3 else scol });
    }
}

/// A shrunk node: its icon, hop and kind, with its short name underneath.
fn tile(s: *app.State, c: *ui.Context, n: *const topology.Node, small: bool) void {
    const scol = if (n.sev == .ok) th.bone2 else th.sevColor(n.sev);
    {
        var hop = ui.div(c).absolute().offset(6, 5);
        defer hop.end();
        const t = switch (n.lane) {
            .main => c.print("{d:0>2}", .{n.col + 1}),
            .cfg => "+",
            .infra => "↓",
        };
        ui.text(c, t, .{ .size = 8, .weight = .semibold, .mono = true, .color = th.bone4 });
    }
    {
        var tg = ui.div(c).absolute().offset(SW - 19, 2);
        defer tg.end();
        toggleButton(s, c, n, small);
    }
    {
        var body = ui.div(c).column().wFull().hFull().center().gap(5).pt(6);
        defer body.end();
        ui.icon(c, n.kind.icon(), .{ .size = if (s.topo.k < far_k) 28 else 22, .color = scol });
        if (s.topo.k >= far_k) ui.text(c, n.kind.abbr(), .{ .size = 7.5, .weight = .semibold, .mono = true, .color = th.bone3 });
    }
    var cap = ui.div(c).absolute().offset(-46, H + 3).w(156).column().itemsCenter();
    defer cap.end();
    ui.text(c, mid(c, short(c, n), 24), .{ .size = if (s.topo.k < far_k) 13 else 10, .mono = true, .color = if (n.sev == .ok) th.bone2 else th.sevColor(n.sev) });
}

fn toggleButton(s: *app.State, c: *ui.Context, n: *const topology.Node, small: bool) void {
    var t = ui.div(c).size(16, 16).center().control().hover(th.ink0);
    defer t.end();
    if (t.clicked()) {
        s.topo.setSmall(s.gpa, n.id, !small);
        saveLayout(s);
    }
    ui.text(c, if (small) "+" else "−", .{ .size = 12, .weight = .semibold, .mono = true, .color = th.bone4 });
}

/// HUD corner brackets around the selected node.
fn brackets(c: *ui.Context, w: f32) void {
    const l: f32 = 10;
    const o: f32 = -6;
    const parts = [_][4]f32{
        .{ o, o, l, 1 },                   .{ o, o, 1, l },
        .{ w - o - l, o, l, 1 },           .{ w - o - 1, o, 1, l },
        .{ o, H - o - 1, l, 1 },           .{ o, H - o - l, 1, l },
        .{ w - o - l, H - o - 1, l, 1 },   .{ w - o - 1, H - o - l, 1, l },
    };
    for (parts) |p| {
        var d = ui.div(c).absolute().offset(p[0], p[1]).size(p[2], p[3]).bg(th.sig);
        d.end();
    }
}

// ---------------------------------------------------------------- HUDs

/// A floating panel. It takes presses itself, so a press on it never pans the pad.
fn hud(c: *ui.Context, v: *View, slot: usize, x: f32, y: f32, w: f32) ui.Div {
    const d = ui.div(c).absolute().offset(x, y).w(w).column().bg(th.ink1.alpha(0.97)).border(th.rule2);
    v.huds[slot] = d.interaction().rect orelse .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    return d;
}

fn issuesHud(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var panel = hud(c, v, 0, 14, 14, iss_w);
    defer panel.end();
    var visible: usize = 0;
    var links: usize = 0;
    for (g.nodes) |*n| if (vis(v, n)) {
        visible += 1;
    };
    for (g.edges) |*e| if (edgeVisible(v, g, e)) {
        links += 1;
    };
    {
        var hh = ui.div(c).column().wFull().px(14).py(12).gap(7);
        defer hh.end();
        var top = ui.div(c).row().wFull().itemsCenter().justifyBetween();
        th.label(c, c.print("Issue paths · {d}", .{g.issues.len}), th.bone3);
        {
            var hide = ui.div(c).px(6).py(3).control().hover(th.ink2);
            if (hide.clicked()) v.hud_iss = !v.hud_iss;
            th.label(c, if (v.hud_iss) "Hide" else "Show", th.bone2);
            hide.end();
        }
        top.end();
        const scope = if (s.ns_len == 0) "all namespaces" else c.print("ns/{s}", .{s.namespace()});
        ui.text(c, c.print("{s} / {s}", .{ s.kube.context(), scope }), .{ .size = 12, .weight = .semibold, .mono = true, .color = th.bone });
        th.mono(c, c.print("{d} objects · {d} evidence links", .{ visible, links }), 10.5, th.bone4);
    }
    if (!v.hud_iss) return;
    {
        var list = ui.div(c).column().wFull().maxH(@max(120, v.pad.h - 330)).scrollY();
        defer list.end();
        if (g.issues.len == 0) {
            var none = ui.div(c).px(14).py(14);
            th.mono(c, "No issue paths in this scope. Every resolved link is nominal.", 11, th.bone3);
            none.end();
        }
        for (g.issues, 0..) |*iss, i| {
            const on = v.issue != null and v.issue.? == i;
            var row = ui.div(c).column().wFull().px(14).py(10).gap(6).border(th.rule).bg(if (on) th.ink3 else th.ink1).hover(th.ink2);
            defer row.end();
            if (row.clicked()) setIssue(v, g, @intCast(i));
            var pills = ui.div(c).row().gap(8).itemsCenter();
            th.pill(c, iss.sev, iss.sev.label());
            th.label(c, c.print("breaks at {s}", .{stageName(g, iss)}), th.bone3);
            pills.end();
            ui.text(c, iss.title, .{ .size = 12.5, .color = th.bone, .wrap = true });
            th.mono(c, c.print("{d} hops · {s}", .{ iss.path.len, if (on) "tracing · click to clear" else "click to trace" }), 10, th.bone4);
        }
    }
    {
        var legend = ui.div(c).column().wFull().px(14).py(10).gap(6).border(th.rule);
        defer legend.end();
        legendRow(c, th.rule3, "nominal", th.warn, "degraded");
        legendRow(c, th.crit, "failing · dashed", th.bone3, "no evidence · dotted");
    }
    {
        var hint = ui.div(c).column().wFull().px(14).py(9);
        defer hint.end();
        th.mono(c, "drag nodes or space · ⌘-scroll/pinch zoom · F fit · Esc clear · double-click shrinks", 10, th.bone4);
    }
}

fn legendRow(c: *ui.Context, a: ui.Color, al: []const u8, b: ui.Color, bl: []const u8) void {
    var row = ui.div(c).row().wFull().gap(10).itemsCenter();
    defer row.end();
    var sw1 = ui.div(c).size(22, 2).bg(a);
    sw1.end();
    th.mono(c, al, 10.5, th.bone3);
    var sw2 = ui.div(c).size(22, 2).bg(b);
    sw2.end();
    th.mono(c, bl, 10.5, th.bone3);
}

fn stageName(g: *const topology.Graph, iss: *const topology.Issue) []const u8 {
    if (iss.root >= g.nodes.len) return "—";
    const n = &g.nodes[iss.root];
    return if (n.lane == .main and n.stage != .none) topology.stage_labels[@intFromEnum(n.stage)] else n.kind.label();
}

fn setIssue(v: *View, g: *const topology.Graph, i: u32) void {
    if (v.issue != null and v.issue.? == i) {
        v.issue = null;
        log.info("topo", "trace cleared", .{});
        return;
    }
    log.info("topo", "trace issue {s}", .{g.issues[i].id});
    v.issue = i;
    v.sel = null;
    v.edge = null;
    reveal(v, g, g.issues[i].path);
    tracePath(v, g, &g.issues[i]);
}

fn inspector(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var panel = hud(c, v, 1, v.pad.w - insp_w - 14, 14, insp_w);
    defer panel.end();
    var body = ui.div(c).column().wFull().maxH(v.pad.h - 28).scrollY();
    defer body.end();
    if (v.edge) |ei| {
        if (ei < g.edges.len) edgeView(s, c, g, &g.edges[ei]);
    } else if (v.sel) |i| {
        if (i < g.nodes.len) nodeView(s, c, g, i);
    } else if (curIssue(v, g)) |iss| issueView(s, c, g, iss);
}

fn inspHead(s: *app.State, c: *ui.Context, kind: ?topology.Kind, label_text: []const u8, sev: ?topology.Sev, title: []const u8, sub: []const u8) void {
    var h = ui.div(c).column().wFull().px(16).py(14).gap(9).border(th.rule);
    defer h.end();
    {
        var top = ui.div(c).row().wFull().itemsCenter().justifyBetween();
        defer top.end();
        var left = ui.div(c).row().gap(8).itemsCenter();
        if (kind) |k| ui.icon(c, k.icon(), .{ .size = 14, .color = th.bone2 });
        th.label(c, label_text, th.bone3);
        left.end();
        var right = ui.div(c).row().gap(6).itemsCenter();
        if (sev) |sv| th.pill(c, sv, sv.label());
        var x = ui.div(c).px(6).py(2).control().hover(th.ink2);
        if (x.clicked()) {
            if (s.topo.sel != null or s.topo.edge != null) {
                s.topo.sel = null;
                s.topo.edge = null;
            } else s.topo.issue = null;
        }
        ui.text(c, "✕", .{ .size = 11, .color = th.bone3 });
        x.end();
        right.end();
    }
    ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = th.bone, .wrap = true });
    th.mono(c, sub, 10.5, th.bone4);
}

fn section(c: *ui.Context, title: []const u8) ui.Div {
    const d = ui.div(c).column().wFull().px(16).py(12).gap(8).border(th.rule);
    th.label(c, title, th.bone3);
    return d;
}

fn hopRow(s: *app.State, c: *ui.Context, g: *topology.Graph, idx: u32, mark: []const u8, sub: []const u8) void {
    const o = &g.nodes[idx];
    var row = ui.div(c).row().wFull().gap(8).py(5).control().hover(th.ink2);
    defer row.end();
    if (row.clicked()) {
        reveal(&s.topo, g, &.{idx});
        select(&s.topo, idx);
        centerOn(&s.topo, o, @max(s.topo.k, 0.85));
    }
    th.mono(c, mark, 10, th.bone4);
    var col = ui.div(c).column().grow().gap(2);
    defer col.end();
    var top = ui.div(c).row().gap(5).itemsCenter();
    ui.icon(c, o.kind.icon(), .{ .size = 11, .color = if (o.sev == .ok) th.bone3 else th.sevColor(o.sev) });
    ui.text(c, c.print("{s} · {s}", .{ o.kind.label(), mid(c, o.title, 30) }), .{ .size = 11.5, .mono = true, .color = if (o.sev == .ok) th.bone2 else th.sevColor(o.sev) });
    top.end();
    ui.text(c, sub, .{ .size = 10, .mono = true, .color = th.bone4, .wrap = true });
}

fn cmdRow(s: *app.State, c: *ui.Context, cmd: []const u8) void {
    var row = ui.div(c).row().wFull().gap(8).px(7).py(4).itemsCenter().bg(th.ink0).border(th.rule);
    defer row.end();
    {
        var code = ui.div(c).grow().clip();
        defer code.end();
        ui.text(c, mid(c, cmd, 34), .{ .size = 11, .mono = true, .color = th.bone3 });
    }
    var cp = ui.div(c).control();
    if (cp.clicked()) s.copy(c, cmd);
    th.label(c, "Copy", th.sig);
    cp.end();
    th.mono(c, "·", 10, th.bone4);
    var run = ui.div(c).control();
    if (run.clicked()) s.runInTerminal(cmd);
    th.label(c, "Run", th.sig);
    run.end();
}

fn cmdBlock(s: *app.State, c: *ui.Context, cmds: []const []const u8) void {
    if (cmds.len == 0) return;
    var sec = section(c, "Commands · read-only");
    defer sec.end();
    for (cmds) |cmd| cmdRow(s, c, cmd);
}

fn nodeView(s: *app.State, c: *ui.Context, g: *topology.Graph, i: u32) void {
    const n = &g.nodes[i];
    const pos = switch (n.lane) {
        .main => c.print("Hop {d:0>2} of 10 · {s}{s}{s}", .{ n.col + 1, if (n.stage != .none) topology.stage_labels[@intFromEnum(n.stage)] else n.kind.label(), if (n.namespace.len > 0) " · ns/" else "", n.namespace }),
        .cfg => c.print("Attachment lane{s}{s}", .{ if (n.namespace.len > 0) " · ns/" else "", n.namespace }),
        .infra => "Placement lane",
    };
    inspHead(s, c, n.kind, n.kind.label(), n.sev, n.title, pos);
    if (n.facts.len > 0) {
        var kv = ui.div(c).column().wFull().px(16).py(12).gap(7).border(th.rule);
        defer kv.end();
        for (n.facts) |f| {
            var row = ui.div(c).row().wFull().gap(12);
            defer row.end();
            var k = ui.div(c).w(98);
            th.mono(c, f.k, 11, th.bone4);
            k.end();
            var val = ui.div(c).grow();
            ui.text(c, f.v, .{ .size = 11, .mono = true, .color = th.bone2, .wrap = true });
            val.end();
        }
    }
    var any_issue = false;
    for (g.issues) |*iss| if (std.mem.indexOfScalar(u32, iss.path, i) != null) {
        any_issue = true;
    };
    if (any_issue) {
        var sec = section(c, "On issue path");
        defer sec.end();
        for (g.issues, 0..) |*iss, ii| if (std.mem.indexOfScalar(u32, iss.path, i) != null) {
            var row = ui.div(c).row().wFull().gap(8).py(4).control().hover(th.ink2);
            defer row.end();
            if (row.clicked()) setIssue(&s.topo, g, @intCast(ii));
            th.mono(c, if (iss.root == i) "RT" else "··", 10, th.bone4);
            ui.text(c, iss.title, .{ .size = 11.5, .mono = true, .color = th.sevColor(iss.sev), .wrap = true });
        };
    }
    {
        const ins = if (i < g.edges_in.len) g.edges_in[i] else &[_]u32{};
        var sec = section(c, c.print("Links in · {d}", .{ins.len}));
        defer sec.end();
        if (ins.len == 0) th.mono(c, "Start of the chain.", 11, th.bone3);
        for (ins) |ei| {
            const e = &g.edges[ei];
            if (!vis(&s.topo, &g.nodes[e.a])) continue;
            hopRow(s, c, g, e.a, if (e.sev == .unk) "??" else if (e.sev == .ok) "—" else "▲", e.evidence);
        }
    }
    {
        const outs = if (i < g.edges_out.len) g.edges_out[i] else &[_]u32{};
        var sec = section(c, c.print("Links out · {d}", .{outs.len}));
        defer sec.end();
        if (outs.len == 0) th.mono(c, "No further evidence-backed links.", 11, th.bone3);
        for (outs) |ei| {
            const e = &g.edges[ei];
            if (!vis(&s.topo, &g.nodes[e.b])) continue;
            hopRow(s, c, g, e.b, if (e.sev == .unk) "??" else if (e.sev == .ok) "—" else "▲", e.evidence);
        }
    }
    cmdBlock(s, c, n.cmds);
}

fn edgeView(s: *app.State, c: *ui.Context, g: *topology.Graph, e: *const topology.Edge) void {
    const a = &g.nodes[e.a];
    const b = &g.nodes[e.b];
    inspHead(s, c, null, "Evidence link", e.sev, c.print("{s} → {s}", .{ a.title, b.title }), c.print("{s} → {s}", .{ a.kind.label(), b.kind.label() }));
    {
        var sec = section(c, "Why these are linked");
        defer sec.end();
        ui.text(c, e.evidence, .{ .size = 12, .color = th.bone2, .wrap = true });
        if (e.sev == .unk) ui.text(c, "This link is dotted because the evidence is missing. Goldfish never infers a connection the API did not return.", .{ .size = 12, .color = th.bone3, .wrap = true });
    }
    var sec = section(c, "Ends");
    defer sec.end();
    hopRow(s, c, g, e.a, "A", a.sub);
    hopRow(s, c, g, e.b, "B", b.sub);
}

fn issueView(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: *const topology.Issue) void {
    inspHead(s, c, null, "Issue path", iss.sev, iss.title, c.print("Breaks at {s} · {d} hops traced", .{ stageName(g, iss), iss.path.len }));
    {
        var sec = section(c, "Sequence");
        defer sec.end();
        for (iss.path, 0..) |idx, ix| if (idx < g.nodes.len) hopRow(s, c, g, idx, if (idx == iss.root) "RT" else c.print("{d:0>2}", .{ix + 1}), g.nodes[idx].sub);
    }
    {
        var sec = section(c, "Impact");
        defer sec.end();
        ui.text(c, iss.impact, .{ .size = 12, .color = th.bone2, .wrap = true });
    }
    {
        var sec = section(c, "Next step");
        defer sec.end();
        ui.text(c, iss.next, .{ .size = 12, .color = th.bone2, .wrap = true });
    }
    cmdBlock(s, c, iss.cmds);
    var end = ui.div(c).px(16).py(12);
    defer end.end();
    if (th.button(c, "Clear trace", false)) s.topo.issue = null;
}

fn toolbar(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    const w: f32 = 640;
    var bar = hud(c, v, 2, @max(14, (v.pad.w - w) / 2), v.pad.h - 50, w);
    defer bar.end();
    var row = ui.div(c).row().wFull().gap(4).p(4).itemsCenter().justifyCenter();
    defer row.end();
    if (tbtn(c, "−", false)) zoomAt(v, v.pad.w / 2, v.pad.h / 2, 1.0 / 1.2);
    {
        var z = ui.div(c).w(46).center();
        th.mono(c, c.print("{d:.0}%", .{v.k * 100}), 11, th.bone2);
        z.end();
    }
    if (tbtn(c, "+", false)) zoomAt(v, v.pad.w / 2, v.pad.h / 2, 1.2);
    if (tbtn(c, "Fit", false)) {
        viewFor(v, g, null, min_k, 1.05);
        log.info("topo", "fit · zoom {d:.0}%", .{v.k * 100});
    }
    if (tbtn(c, "Re-chain", false)) {
        log.info("topo", "re-chain", .{});
        clearPositions(s, g);
        saveLayout(s);
        initialView(v, g);
    }
    var all_small = true;
    var any = false;
    for (g.nodes) |*n| if (vis(v, n)) {
        any = true;
        if (!v.isSmall(n)) all_small = false;
    };
    all_small = all_small and any;
    if (tbtn(c, if (all_small) "Expand all" else "Shrink all", false)) {
        for (g.nodes) |*n| if (vis(v, n)) v.setSmall(s.gpa, n.id, !all_small);
        saveLayout(s);
        log.info("topo", "{s} all", .{if (all_small) "expand" else "shrink"});
    }
    sep(c);
    if (th.toggle(c, "K8s config", v.layer_cfg)) {
        v.layer_cfg = !v.layer_cfg;
        log.info("topo", "k8s config lane {s}", .{if (v.layer_cfg) "on" else "off"});
    }
    if (th.toggle(c, "Placement", v.layer_infra)) {
        v.layer_infra = !v.layer_infra;
        log.info("topo", "placement lane {s}", .{if (v.layer_infra) "on" else "off"});
    }
    if (th.toggle(c, "AWS edge", v.layer_aws)) {
        v.layer_aws = !v.layer_aws;
        log.info("topo", "aws edge lane {s}", .{if (v.layer_aws) "on" else "off"});
    }
    sep(c);
    if (th.toggle(c, "Map", v.mini)) v.mini = !v.mini;
}

fn tbtn(c: *ui.Context, text: []const u8, on: bool) bool {
    var b = ui.div(c).row().px(8).h(22).itemsCenter().control().bg(th.ink1).border(if (on) th.sig else th.rule2).hover(th.ink2);
    defer b.end();
    ui.text(c, th.upper(c, text), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.bone2 });
    return b.clicked();
}

fn sep(c: *ui.Context) void {
    var d = ui.div(c).size(1, 18).bg(th.rule2);
    d.end();
}

/// The minimap as a grid of 4 pt cells, each in the worst state of the nodes under it: at most
/// 48 × 30 boxes whatever the size of the chain, and no picture to upload.
fn minimap(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    const mw: f32 = 192;
    const mh: f32 = 120;
    const cell: f32 = 4;
    const cols = 48;
    const rows = 30;
    var x0: f32 = std.math.inf(f32);
    var y0: f32 = std.math.inf(f32);
    var x1: f32 = -std.math.inf(f32);
    var y1: f32 = -std.math.inf(f32);
    var count: usize = 0;
    for (g.nodes) |*n| if (vis(v, n)) {
        x0 = @min(x0, n.x);
        y0 = @min(y0, n.y);
        x1 = @max(x1, n.x + W);
        y1 = @max(y1, n.y + H);
        count += 1;
    };
    if (count == 0) return;
    x0 -= 40;
    y0 -= 40;
    x1 += 40;
    y1 += 40;
    const sc = @min(mw / (x1 - x0), mh / (y1 - y0));
    const ox = (mw - (x1 - x0) * sc) / 2;
    const oy = (mh - (y1 - y0) * sc) / 2;
    const iss = curIssue(v, g);
    // 0 empty · 1 nominal · 2 on the traced path · 3 degraded · 4 failing · 5 selected
    var cells: [rows * cols]u8 = @splat(0);
    for (g.nodes, 0..) |*n, i| if (vis(v, n)) {
        const b = boxOf(v, n);
        const cx: i32 = @intFromFloat(@floor((ox + (b.x + b.w / 2 - x0) * sc) / cell));
        const cy: i32 = @intFromFloat(@floor((oy + (b.y + H / 2 - y0) * sc) / cell));
        if (cx < 0 or cy < 0 or cx >= cols or cy >= rows) continue;
        const code: u8 = if (v.sel != null and v.sel.? == i) 5 else switch (n.sev) {
            .crit => 4,
            .warn => 3,
            else => if (onPath(iss, @intCast(i))) 2 else 1,
        };
        const at: usize = @as(usize, @intCast(cy)) * cols + @as(usize, @intCast(cx));
        cells[at] = @max(cells[at], code);
    };
    var panel = ui.div(c).absolute().offset(14, v.pad.h - mh - 14).size(mw, mh).bg(th.ink1.alpha(0.97)).border(th.rule2).clip();
    defer panel.end();
    const it = panel.interaction();
    v.huds[3] = it.rect orelse .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    for (cells, 0..) |code, at| {
        if (code == 0) continue;
        const color = switch (code) {
            5 => th.sig,
            4 => th.crit,
            3 => th.warn,
            2 => th.bone2,
            else => th.rule3,
        };
        const gx: f32 = @floatFromInt(at % cols);
        const gy: f32 = @floatFromInt(at / cols);
        var d = ui.div(c).absolute().offset(gx * cell, gy * cell).size(cell - 1, cell - 1).bg(color);
        d.end();
    }
    // The viewport.
    const vx = ox + (-v.cx / v.k - x0) * sc;
    const vy = oy + (-v.cy / v.k - y0) * sc;
    const vw = v.pad.w / v.k * sc;
    const vh = v.pad.h / v.k * sc;
    var vp = ui.div(c).absolute().offset(std.math.clamp(vx, -mw, mw), std.math.clamp(vy, -mh, mh)).size(@min(vw, mw * 2), @min(vh, mh * 2)).border(th.bone);
    vp.end();
    if (it.pressed) {
        v.mini_drag = true;
        if (it.rect) |r| {
            const wx = (c.input.mouse.x - r.x - ox) / sc + x0;
            const wy = (c.input.mouse.y - r.y - oy) / sc + y0;
            v.cx = v.pad.w / 2 - wx * v.k;
            v.cy = v.pad.h / 2 - wy * v.k;
        }
        c.wants_moves = true;
    } else v.mini_drag = false;
}

// ---------------------------------------------------------------- layout file

/// ~/Library/Application Support/Goldfish/layout.tsv: moved positions ("p", x, y, key) and
/// shrunk nodes ("s", id), one per line. Small, written when a drag or toggle ends.
fn layoutPath(buf: []u8) ?[]const u8 {
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/Library/Application Support/Goldfish/layout.tsv", .{std.mem.span(home)}) catch null;
}

pub fn loadLayout(s: *app.State) void {
    var pbuf: [1024]u8 = undefined;
    const path = layoutPath(&pbuf) orelse return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(8 << 20)) catch return;
    defer s.gpa.free(bytes);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        const tag = f.next() orelse continue;
        if (std.mem.eql(u8, tag, "s")) {
            const id = f.next() orelse continue;
            if (id.len > 0) s.topo.setSmall(s.gpa, id, true);
        } else if (std.mem.eql(u8, tag, "p")) {
            const x = std.fmt.parseFloat(f32, f.next() orelse continue) catch continue;
            const y = std.fmt.parseFloat(f32, f.next() orelse continue) catch continue;
            const key = f.rest();
            if (key.len == 0 or s.topo.pos.contains(key)) continue;
            const owned = s.gpa.dupe(u8, key) catch continue;
            s.topo.pos.put(s.gpa, owned, .{ x, y }) catch s.gpa.free(owned);
        }
    }
}

pub fn saveLayout(s: *app.State) void {
    var pbuf: [1024]u8 = undefined;
    const path = layoutPath(&pbuf) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(s.gpa);
    var it = s.topo.pos.iterator();
    while (it.next()) |e| out.print(s.gpa, "p\t{d:.1}\t{d:.1}\t{s}\n", .{ e.value_ptr[0], e.value_ptr[1], e.key_ptr.* }) catch return;
    var sit = s.topo.small.keyIterator();
    while (sit.next()) |k| out.print(s.gpa, "s\t{s}\n", .{k.*}) catch return;
    const dir = std.fs.path.dirname(path) orelse return;
    std.Io.Dir.cwd().createDirPath(s.io, dir) catch return;
    var file = std.Io.Dir.cwd().createFile(s.io, path, .{}) catch return;
    defer file.close(s.io);
    file.writeStreamingAll(s.io, out.items) catch {};
}
