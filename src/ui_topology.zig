//! Topology freepad: the chain from namespace to the internet edge on a canvas you can pan,
//! zoom and rearrange. The chain is never drawn whole. It starts as the namespaces; a node's
//! next hop appears when the node is opened and goes when it is closed, and a traced route is
//! shown on its own (see `Shown`). Nodes are boxes scaled by the camera, links are thin
//! rotated boxes, and everything off screen is skipped.
//! Contract: design-options/futuristic-ui/topology.js and NOTES.md.
const std = @import("std");
const places = @import("places.zig");
const myzig = @import("myzig");
const ui = myzig.ui;
const th = @import("ui_theme.zig");
const topology = @import("topology.zig");
const chain = @import("chain_view.zig");
const plugins = @import("plugins.zig");
const plugin_jobs = @import("plugin_jobs.zig");
const copy_text = @import("copy_text.zig");
const app = @import("app_state.zig");
const log = @import("log.zig");

const W = topology.node_w;
const H = topology.node_h;
const min_k: f32 = 0.2;
const max_k: f32 = 2.4;
const far_k: f32 = 0.7;
const iss_w: f32 = 256;
const insp_w: f32 = 312;
const hop_step = chain.hop_step;
const more_h = chain.more_h;

pub const View = struct {
    // Camera: screen = (cx + x·k, cy + y·k) in the pad's own coordinates.
    cx: f32 = 0,
    cy: f32 = 0,
    k: f32 = 0.6,
    /// The graph the camera, selection and positions were set up for.
    graph_gen: u64 = 0,
    graph_nodes: usize = 0,
    /// The context and namespace that graph was built for (a hash).
    scope: u64 = 0,
    sel: ?u32 = null,
    edge: ?u32 = null,
    issue: ?u32 = null,
    /// The traced issue's id, hashed, to find it again when the chain reloads.
    issue_key: u64 = 0,
    layer_cfg: bool = true,
    layer_infra: bool = true,
    layer_aws: bool = true,
    mini: bool = true,
    /// The issue paths list opens from its panel's Show; it starts closed.
    hud_iss: bool = false,
    /// The stages panel: each hop's count and alerts, opened from the header.
    stages_open: bool = false,
    /// The filter panel: what it is searched for, the chosen namespaces (owned) and states.
    filter_open: bool = false,
    filter_q: ui.TextBuffer = .{},
    f_ns: std.ArrayList([]const u8) = .empty,
    health: chain.Health = .{},
    /// What is on screen.
    shown: chain.Shown = .{},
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
    huds: [6]ui.Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),

    pub fn deinit(v: *View, gpa: std.mem.Allocator) void {
        v.shown.deinit(gpa);
        var pit = v.pos.keyIterator();
        while (pit.next()) |key| gpa.free(key.*);
        v.pos.deinit(gpa);
        for (v.f_ns.items) |n| gpa.free(n);
        v.f_ns.deinit(gpa);
    }
};

/// The node's layer is switched on (the toolbar's K8s config, Placement and AWS edge).
fn layerOn(v: *const View, n: *const topology.Node) bool {
    return layers(v).has(n);
}

fn layers(v: *const View) chain.Layers {
    return .{ .cfg = v.layer_cfg, .infra = v.layer_infra, .aws = v.layer_aws };
}

fn filter(v: *const View) chain.Filter {
    return .{ .layers = layers(v), .ns = v.f_ns.items, .health = v.health };
}

/// The node is on screen: its layer is on, and it is a namespace, pinned, or the next (or
/// previous) hop of an opened node that is itself on screen.
fn vis(v: *const View, n: *const topology.Node) bool {
    const base = v.shown.base orelse return false;
    const i = (@intFromPtr(n) -% @intFromPtr(base)) / @sizeOf(topology.Node);
    return i < v.shown.on.len and v.shown.on[i];
}

const Box = struct { x: f32, y: f32, w: f32, h: f32 };

fn boxOf(n: *const topology.Node) Box {
    return .{ .x = n.x, .y = n.y, .w = W, .h = H };
}

/// Brings the screen up to date with what is open, pinned and filtered, then moves the camera
/// as the change asked.
fn derive(s: *app.State, g: *topology.Graph) void {
    const v = &s.topo;
    const sh = &v.shown;
    sh.stale = false;
    chain.derive(sh, s.gpa, g, filter(v)) catch |e| {
        log.err("topo", "could not lay out the chain: {s}", .{@errorName(e)});
        return;
    };
    var buf: [700]u8 = undefined;
    for (g.nodes, 0..) |*n, i| if (sh.on[i]) if (v.pos.get(posKey(&buf, s, n.id))) |p| {
        n.x = p[0];
        n.y = p[1];
    };
    if (v.sel) |i| if (!sh.isOn(i)) {
        v.sel = null;
    };
    if (v.edge) |ei| if (ei >= g.edges.len or !sh.isOn(g.edges[ei].a) or !sh.isOn(g.edges[ei].b)) {
        v.edge = null;
    };
    switch (sh.then) {
        .keep => {},
        .initial => initialView(v, g),
        .hold => |h| if (sh.isOn(h.i)) {
            v.cx += (h.x - g.nodes[h.i].x) * v.k;
            v.cy += (h.y - g.nodes[h.i].y) * v.k;
        },
        .center => |ce| if (sh.isOn(ce.i)) centerOn(v, &g.nodes[ce.i], ce.k),
        .path => |ii| if (ii < g.issues.len) tracePath(v, g, &g.issues[ii]),
    }
    sh.then = .keep;
    log.info("topo", "showing {d} of {d} objects · {d} links · {d} open · {d} pinned", .{ sh.count, g.nodes.len, sh.links, sh.open.count() + sh.open_up.count(), sh.pins.count() });
}

/// Opens a node and then the first node of each hop after it: one route to the edge.
fn openRoute(s: *app.State, g: *const topology.Graph, i: u32) void {
    chain.openRoute(&s.topo.shown, s.gpa, g, i, filter(&s.topo));
    s.topo.shown.then = .{ .hold = .{ .i = i, .x = g.nodes[i].x, .y = g.nodes[i].y } };
    log.info("topo", "opened the route from {s}", .{g.nodes[i].id});
}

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
    // The issue paths panel stays on the left when its list is closed.
    return .{ .l = iss_w + 28, .r = if (inspOpen(v)) insp_w + 28 else 24, .t = 28, .b = 70 };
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

/// Everything shown when it fits; otherwise full size from the top left, where the
/// namespaces are, with room to the right for what gets opened.
fn initialView(v: *View, g: *const topology.Graph) void {
    viewFor(v, g, null, min_k, 1.05);
    if (v.k >= 0.9) return;
    var x0: f32 = std.math.inf(f32);
    var y0: f32 = std.math.inf(f32);
    for (g.nodes) |*n| if (vis(v, n)) {
        x0 = @min(x0, n.x);
        y0 = @min(y0, n.y);
    };
    const in = insets(v);
    v.k = 1;
    v.cx = in.l + 16 - x0;
    v.cy = in.t + 16 - y0;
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

/// A new graph arrived (new snapshot or scope): what is open and pinned carries over by id.
fn adopt(s: *app.State, g: *topology.Graph) void {
    const v = &s.topo;
    v.sel = null;
    v.edge = null;
    // A refresh of what is already on screen (the AWS inventory arriving, a reload) keeps the
    // camera where the user put it; only a new context or namespace starts from the top.
    const scope = std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, s.kube.context()), s.namespace());
    const refresh = v.graph_nodes > 0 and v.scope == scope;
    v.graph_gen = s.gen;
    v.graph_nodes = g.nodes.len;
    v.scope = scope;
    const sh = &v.shown;
    sh.base = null;
    chain.buildHops(sh, s.gpa, g) catch |e| log.err("topo", "could not read the chain's hops: {s}", .{@errorName(e)});
    // The traced issue is found again by its id; its path is pinned afresh, as it may differ.
    const traced = v.issue != null;
    v.issue = null;
    if (!refresh) {
        clearNs(s);
        collapseAll(s, g);
    } else if (traced) {
        sh.unpinAll(s.gpa);
        for (g.issues, 0..) |*iss, i| if (std.hash.Wyhash.hash(0, iss.id) == v.issue_key) {
            v.issue = @intCast(i);
            for (iss.path) |idx| if (idx < g.nodes.len) sh.pin(s.gpa, g.nodes[idx].id);
        };
    }
    sh.stale = true;
    log.info("topo", "chain loaded · {d} objects · {d} links{s}", .{ g.nodes.len, g.edges.len, if (refresh) " · view kept" else "" });
}

/// Back to the namespaces alone.
fn collapseAll(s: *app.State, g: *const topology.Graph) void {
    const v = &s.topo;
    v.shown.closeAll(s.gpa);
    v.issue = null;
    // A chain scoped to one namespace opens it: one closed card says nothing.
    var roots: usize = 0;
    var root: usize = 0;
    for (g.nodes, 0..) |*n, i| if (n.stage == .ns) {
        roots += 1;
        root = i;
    };
    if (roots == 1) v.shown.toggle(s.gpa, g.nodes[root].id, false);
    v.shown.then = .initial;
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
    if (v.shown.stale) derive(s, g);
    header(s, c, g);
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
            if (v.issue == null or v.issue.? != i) setIssue(s, g, @intCast(i));
        };
    }
    if (s.pending.focus) |id| if (g.find(id) == null) log.warn("topo", "{s} is not in this chain", .{id});
    if (s.pending.focus) |id| if (g.find(id)) |i| {
        reveal(v, g, &.{i});
        if (s.pending.issue == null) {
            v.issue = null;
            v.shown.unpinAll(s.gpa);
        }
        chain.pinPath(&v.shown, s.gpa, g, i);
        v.sel = i;
        v.edge = null;
        v.shown.then = .{ .center = .{ .i = i, .k = 1 } };
    };
    if (s.pending.stage) |stage| _ = fitStage(v, g, stage);
    if (s.pending.issue) |p| s.gpa.free(p);
    if (s.pending.focus) |p| s.gpa.free(p);
    s.pending = .{};
}

/// Turns on the layers the given nodes are in.
fn reveal(v: *View, g: *const topology.Graph, ids: []const u32) void {
    for (ids) |i| if (i < g.nodes.len) {
        const n = &g.nodes[i];
        if (layerOn(v, n)) continue;
        v.shown.stale = true;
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

/// Fits what of the stage is on screen; false when none of it is.
fn fitStage(v: *View, g: *const topology.Graph, stage: topology.Stage) bool {
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(std.heap.page_allocator);
    for (g.nodes, 0..) |*n, i| if (n.stage == stage and vis(v, n)) ids.append(std.heap.page_allocator, @intCast(i)) catch {};
    if (ids.items.len > 0) viewFor(v, g, ids.items, 0.35, 1);
    return ids.items.len > 0;
}

fn keys(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    if (s.search_open or s.setup.open) return;
    if (v.filter_open or v.stages_open) {
        if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
            v.filter_open = false;
            v.stages_open = false;
        }
        return;
    }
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
        } else clearIssue(s);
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
    var row = ui.div(c).row().wFull().h(42).px(20).gap(18).itemsCenter().justifyBetween().clip();
    defer row.end();
    // The crumb always shows; the scope is cut to the room left, and the two notes show only
    // when there is room for them whole.
    const scope_style: ui.TextStyle = .{ .size = 11, .mono = true, .color = th.bone3 };
    const note_style: ui.TextStyle = .{ .size = 10.5, .mono = true };
    const scope = c.print("{s} / {s}", .{ s.kube.context(), if (s.ns_len == 0) "all namespaces" else c.print("ns/{s}", .{s.namespace()}) });
    const warning = "large scope · open a namespace, or pick one in the filter";
    const note = "links are drawn only from API evidence";
    const v = &s.topo;
    const f = filter(v);
    const summary = if (f.active()) filterSummary(c, v) else "";
    const summary_style: ui.TextStyle = .{ .size = 10.5, .mono = true, .color = th.sig };
    var room = (if (v.pad.w > 0) v.pad.w else c.size.w) - 40 - c.text.width("03 / TOPOLOGY / CHAIN", .{ .size = 10, .weight = .semibold, .mono = true }) - 18;
    // The filter button and Clear always show; the summary of what is chosen when it fits.
    room -= if (f.active()) 260 else 190;
    const summary_text = th.fit(c, summary, summary_style, @max(0, @min(260, room - 160)));
    room -= if (summary_text.len > 0) c.text.width(summary_text, summary_style) + 18 else 0;
    const scope_text = th.fit(c, scope, scope_style, @max(60, room));
    room -= c.text.width(scope_text, scope_style);
    const warn_w = c.text.width(warning, note_style) + 18;
    const show_warning = if (g) |graph| graph.nodes.len > 1500 and room >= warn_w else false;
    if (show_warning) room -= warn_w;
    const show_note = room >= c.text.width(note, note_style) + 18;
    {
        var left = ui.div(c).row().gap(18).itemsCenter();
        defer left.end();
        var crumb = ui.div(c).row();
        th.label(c, "03 / Topology / ", th.bone4);
        th.label(c, "Chain", th.sig);
        crumb.end();
        ui.text(c, scope_text, scope_style);
        if (show_warning) th.mono(c, warning, 10.5, th.warn);
    }
    var right = ui.div(c).row().gap(10).itemsCenter();
    defer right.end();
    if (show_note) th.mono(c, note, 10.5, th.bone4);
    if (summary_text.len > 0) ui.text(c, summary_text, summary_style);
    if (f.active() and tbtn(c, "Clear", false)) clearFilter(s);
    if (g) |graph| if (stagesButton(c, v, graph)) {
        v.stages_open = !v.stages_open;
        v.filter_open = false;
    };
    const label = if (f.active()) c.print("Filter · {d}", .{filterCount(v)}) else "Filter";
    if (th.toggle(c, label, v.filter_open or f.active())) {
        v.filter_open = !v.filter_open;
        v.stages_open = false;
    }
}

/// "Stages", with the number of alerts in the hops when there are any, in the worst state.
fn stagesButton(c: *ui.Context, v: *const View, g: *const topology.Graph) bool {
    const stats = stageStats(v, g);
    var bad: u32 = 0;
    var sev: topology.Sev = .ok;
    for (stats) |st| {
        bad += st.bad;
        sev = sev.worst(st.sev);
    }
    const on = v.stages_open;
    var b = ui.div(c).row().px(8).h(22).gap(7).itemsCenter().control().bg(if (on) th.sig.alpha(0.12) else th.ink1).border(if (on) th.sig.alpha(0.45) else th.rule2).hover(th.ink2);
    defer b.end();
    ui.text(c, "STAGES", .{ .size = 9.5, .weight = .semibold, .mono = true, .color = if (on) th.sig else th.bone2 });
    if (bad > 0) ui.text(c, c.print("{d} ALERT", .{bad}), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.sevColor(sev) });
    return b.clicked();
}

// ---------------------------------------------------------------- filter

/// How many namespaces and states are chosen.
fn filterCount(v: *const View) usize {
    return v.f_ns.items.len + @intFromBool(v.health.failing) + @intFromBool(v.health.degraded) + @intFromBool(v.health.healthy);
}

/// "ns/payments · failing", "3 namespaces · failing, degraded".
fn filterSummary(c: *ui.Context, v: *const View) []const u8 {
    const ns = switch (v.f_ns.items.len) {
        0 => "",
        1 => c.print("ns/{s}", .{v.f_ns.items[0]}),
        else => c.print("{d} namespaces", .{v.f_ns.items.len}),
    };
    var states: []const u8 = "";
    inline for (.{ .{ v.health.failing, "failing" }, .{ v.health.degraded, "degraded" }, .{ v.health.healthy, "healthy" } }) |st| {
        if (st[0]) states = if (states.len == 0) st[1] else c.print("{s}, {s}", .{ states, st[1] });
    }
    if (ns.len > 0 and states.len > 0) return c.print("{s} · {s}", .{ ns, states });
    return if (ns.len > 0) ns else states;
}

fn filterChanged(s: *app.State) void {
    const v = &s.topo;
    v.shown.stale = true;
    v.shown.then = .initial;
    log.info("topo", "filter · {d} namespaces · failing {} · degraded {} · healthy {}", .{ v.f_ns.items.len, v.health.failing, v.health.degraded, v.health.healthy });
}

fn clearNs(s: *app.State) void {
    for (s.topo.f_ns.items) |n| s.gpa.free(n);
    s.topo.f_ns.clearRetainingCapacity();
}

fn clearFilter(s: *app.State) void {
    clearNs(s);
    s.topo.health = .{};
    filterChanged(s);
}

/// One choice in the filter panel.
const Opt = union(enum) {
    failing,
    degraded,
    healthy,
    ns: []const u8,
    cfg,
    infra,
    aws,
};

fn optOn(v: *const View, o: Opt) bool {
    return switch (o) {
        .failing => v.health.failing,
        .degraded => v.health.degraded,
        .healthy => v.health.healthy,
        .ns => |name| filter(v).hasNamespace(name),
        .cfg => v.layer_cfg,
        .infra => v.layer_infra,
        .aws => v.layer_aws,
    };
}

fn optToggle(s: *app.State, o: Opt) void {
    const v = &s.topo;
    switch (o) {
        .failing => v.health.failing = !v.health.failing,
        .degraded => v.health.degraded = !v.health.degraded,
        .healthy => v.health.healthy = !v.health.healthy,
        .ns => |name| {
            for (v.f_ns.items, 0..) |x, i| if (std.mem.eql(u8, x, name)) {
                s.gpa.free(v.f_ns.orderedRemove(i));
                return filterChanged(s);
            };
            const own = s.gpa.dupe(u8, name) catch return;
            v.f_ns.append(s.gpa, own) catch return s.gpa.free(own);
        },
        // The lanes are the toolbar's: they change what is shown, not the camera.
        .cfg, .infra, .aws => {
            switch (o) {
                .cfg => v.layer_cfg = !v.layer_cfg,
                .infra => v.layer_infra = !v.layer_infra,
                else => v.layer_aws = !v.layer_aws,
            }
            v.shown.stale = true;
            return;
        },
    }
    filterChanged(s);
}

const filter_w: f32 = 340;

/// The filter panel: a search over every choice, then the states, the namespaces and the lanes,
/// each with how many objects it holds. Return picks the first choice the search finds.
fn filterPanel(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var panel = hud(c, v, 4, v.pad.w - filter_w - 14, 14, filter_w);
    defer panel.end();
    {
        var head = ui.div(c).row().wFull().px(14).pt(12).pb(10).itemsCenter().justifyBetween();
        defer head.end();
        th.label(c, "Filter the chain", th.bone3);
        var done = ui.div(c).px(6).py(3).control().hover(th.ink2);
        if (done.clicked()) v.filter_open = false;
        th.label(c, "Done", th.bone2);
        done.end();
    }
    var submitted = false;
    {
        var wrap = ui.div(c).wFull().px(14).pb(10);
        defer wrap.end();
        var field = ui.div(c).row().wFull().h(30).px(10).gap(8).itemsCenter().bg(th.ink0).border(th.rule2);
        defer field.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = th.bone4 });
        submitted = ui.textField(c, &v.filter_q, .{ .placeholder = "Search namespaces, states, lanes", .width = .fill, .bare = true, .size = 12, .label = "Search filters" }).submitted;
    }
    const q = std.mem.trim(u8, v.filter_q.text(), " \t");

    // Objects per state and per namespace, in the lanes that are on.
    var states: [3]usize = .{ 0, 0, 0 };
    var per_ns: std.StringHashMapUnmanaged(usize) = .empty;
    for (g.nodes) |*n| {
        if (!layerOn(v, n)) continue;
        states[switch (n.sev) {
            .crit => 0,
            .warn, .unk => 1,
            .ok => 2,
        }] += 1;
        if (n.namespace.len > 0) {
            const slot = per_ns.getOrPut(c.alloc(), n.namespace) catch continue;
            slot.value_ptr.* = if (slot.found_existing) slot.value_ptr.* + 1 else 1;
        }
    }

    var first: ?Opt = null;
    var hits: usize = 0;
    var body = ui.div(c).column().wFull().maxH(@max(120, v.pad.h - 190)).scrollY();
    {
        defer body.end();
        const state_opts = [_]struct { Opt, []const u8, topology.Sev }{
            .{ .failing, "Failing", .crit },
            .{ .degraded, "Degraded", .warn },
            .{ .healthy, "Healthy", .ok },
        };
        var shown_head = false;
        for (state_opts, 0..) |so, i| if (matches(so[1], q)) {
            if (!shown_head) groupHead(c, "Status", "");
            shown_head = true;
            if (first == null) first = so[0];
            hits += 1;
            if (optRow(c, optOn(v, so[0]), so[1], c.print("{d}", .{states[i]}), th.sevColor(so[2]))) optToggle(s, so[0]);
        };
        shown_head = false;
        var ns_total: usize = 0;
        for (g.nodes) |*n| if (n.stage == .ns) {
            ns_total += 1;
        };
        for (g.nodes, 0..) |*n, i| if (n.stage == .ns and matches(n.title, q)) {
            if (!shown_head) groupHead(c, "Namespace", c.print("{d}", .{ns_total}));
            shown_head = true;
            const o: Opt = .{ .ns = n.title };
            if (first == null) first = o;
            hits += 1;
            const worst = n.sev.worst(if (i < v.shown.below.len) v.shown.below[i] else .ok);
            const count = per_ns.get(n.title) orelse 0;
            if (optRow(c, optOn(v, o), n.title, c.print("{d}", .{count}), if (worst == .ok) th.ink4 else th.sevColor(worst))) optToggle(s, o);
        };
        const lane_opts = [_]struct { Opt, []const u8, []const u8 }{
            .{ .cfg, "K8s config", "ConfigMaps, Secrets, HPAs" },
            .{ .infra, "Placement", "nodes, subnets" },
            .{ .aws, "AWS edge", "target groups, ALBs, Route 53" },
        };
        shown_head = false;
        for (lane_opts) |lo| if (matches(lo[1], q) or matches(lo[2], q)) {
            if (!shown_head) groupHead(c, "Lanes", "");
            shown_head = true;
            if (first == null) first = lo[0];
            hits += 1;
            if (optRow(c, optOn(v, lo[0]), lo[1], lo[2], null)) optToggle(s, lo[0]);
        };
        if (hits == 0) {
            var none = ui.div(c).wFull().px(14).py(14);
            defer none.end();
            ui.text(c, c.print("No namespace, state or lane matches “{s}”.", .{q}), .{ .size = 11, .mono = true, .color = th.bone3, .wrap = true });
        }
    }
    if (submitted) if (first) |o| {
        optToggle(s, o);
        v.filter_q.set("");
    };
    {
        var foot = ui.div(c).row().wFull().px(14).py(10).gap(10).itemsCenter().justifyBetween().border(th.rule);
        defer foot.end();
        th.mono(c, c.print("{d} of {d} objects on screen", .{ v.shown.count, g.nodes.len }), 10.5, th.bone4);
        if (filter(v).active() and tbtn(c, "Clear all", false)) clearFilter(s);
    }
}

fn matches(text: []const u8, q: []const u8) bool {
    if (q.len > text.len) return false;
    for (0..text.len - q.len + 1) |i| if (std.ascii.eqlIgnoreCase(text[i..][0..q.len], q)) return true;
    return false;
}

fn groupHead(c: *ui.Context, title: []const u8, right: []const u8) void {
    var h = ui.div(c).row().wFull().px(14).pt(10).pb(6).itemsCenter().justifyBetween().border(th.rule);
    defer h.end();
    th.label(c, title, th.bone4);
    if (right.len > 0) th.mono(c, right, 10, th.bone4);
}

/// A choice: a box, its name and how many objects it holds (or what it covers), and a mark
/// in the worst state inside it.
fn optRow(c: *ui.Context, on: bool, name: []const u8, right: []const u8, mark: ?ui.Color) bool {
    var row = ui.div(c).row().wFull().h(30).px(14).gap(10).itemsCenter().control().bg(if (on) th.ink2 else th.ink1).hover(th.ink2);
    defer row.end();
    {
        var box = ui.div(c).size(12, 12).center().bg(if (on) th.sig else th.ink0).border(if (on) th.sig else th.rule3);
        defer box.end();
        if (on) ui.icon(c, "checkmark", .{ .size = 9, .color = th.ink0 });
    }
    if (mark) |m| {
        var dot = ui.div(c).size(3, 14).bg(m);
        dot.end();
    }
    const name_style: ui.TextStyle = .{ .size = 12, .mono = true, .color = if (on) th.bone else th.bone2 };
    const right_style: ui.TextStyle = .{ .size = 10.5, .mono = true, .color = th.bone4 };
    const right_w = c.text.width(right, right_style);
    var mid = ui.div(c).row().grow().clip();
    ui.text(c, th.fit(c, name, name_style, filter_w - 80 - right_w), name_style);
    mid.end();
    ui.text(c, right, right_style);
    return row.clicked();
}

const StageStat = struct { count: u32 = 0, bad: u32 = 0, sev: topology.Sev = .ok, hit: bool = false };

/// Every hop's objects and alerts in the lanes that are on, and whether the traced path
/// crosses it.
fn stageStats(v: *const View, g: *const topology.Graph) [topology.stage_count]StageStat {
    var stats: [topology.stage_count]StageStat = @splat(.{});
    const iss = curIssue(v, g);
    for (g.nodes, 0..) |*n, i| {
        if (n.stage == .none or !layerOn(v, n)) continue;
        const st = &stats[@intFromEnum(n.stage)];
        st.count += 1;
        const sev: topology.Sev = if (n.sev == .unk) .warn else n.sev;
        if (sev != .ok) st.bad += 1;
        st.sev = st.sev.worst(sev);
        if (onPath(iss, @intCast(i))) st.hit = true;
    }
    return stats;
}

const stages_w: f32 = 340;

/// The hops from namespace to subnet, each with its objects and alerts. A click fits what of
/// that hop is on screen.
fn stagesPanel(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    const stats = stageStats(v, g);
    const iss = curIssue(v, g);
    const root_stage: ?topology.Stage = if (iss) |x| (if (x.root < g.nodes.len) g.nodes[x.root].stage else null) else null;
    var panel = hud(c, v, 5, v.pad.w - stages_w - 14, 14, stages_w);
    defer panel.end();
    {
        var head = ui.div(c).row().wFull().px(14).pt(12).pb(10).itemsCenter().justifyBetween().border(th.rule);
        defer head.end();
        th.label(c, "Stages · click to go there", th.bone3);
        var done = ui.div(c).px(6).py(3).control().hover(th.ink2);
        if (done.clicked()) v.stages_open = false;
        th.label(c, "Done", th.bone2);
        done.end();
    }
    var body = ui.div(c).column().wFull().maxH(@max(120, v.pad.h - 120)).scrollY();
    defer body.end();
    for (stats, 0..) |st, i| {
        const stage: topology.Stage = @enumFromInt(i);
        var row = ui.div(c).row().wFull().h(34).px(14).gap(10).itemsCenter().bg(if (st.hit) th.ink2 else th.ink1).opacity(if (st.count == 0) 0.4 else 1);
        if (st.count > 0) row = row.control().hover(th.ink2);
        defer row.end();
        if (row.clicked()) {
            if (fitStage(v, g, stage)) {
                v.stages_open = false;
            } else s.toast(c.print("No {s} on screen yet: open the +N tab of a card before it.", .{std.ascii.lowerString(c.alloc().alloc(u8, topology.stage_labels[i].len) catch return, topology.stage_labels[i])}));
            log.info("topo", "stage {s}", .{topology.stage_labels[i]});
        }
        {
            var mark = ui.div(c).size(2, 18).bg(if (st.sev == .crit) th.crit else if (st.sev == .warn) th.warn else th.ink4);
            mark.end();
        }
        th.mono(c, c.print("{d:0>2}", .{i + 1}), 10, th.bone4);
        ui.icon(c, topology.stage_kinds[i].icon(), .{ .size = 12, .color = if (st.sev == .ok) th.bone3 else th.sevColor(st.sev) });
        {
            var name = ui.div(c).row().grow().gap(8).itemsCenter().clip();
            defer name.end();
            ui.text(c, th.upper(c, topology.stage_labels[i]), .{ .size = 10, .weight = .semibold, .mono = true, .color = th.bone2 });
            if (root_stage != null and root_stage.? == stage) th.label(c, "Root", th.sig) else if (st.hit) th.label(c, "Path", th.bone3);
        }
        th.num(c, c.print("{d}", .{st.count}), 16, th.bone);
        {
            var al = ui.div(c).w(62).row().justifyEnd();
            defer al.end();
            const alert = if (st.bad > 0) c.print("{d} ALERT", .{st.bad}) else if (st.count > 0) "OK" else "—";
            th.mono(c, alert, 10, if (st.bad > 0) th.sevColor(st.sev) else th.bone4);
        }
    }
}

// ---------------------------------------------------------------- pad

const Geo = struct { p: [4][2]f32, mx: f32, my: f32 };

/// The link's Bézier in world points: out of the side that faces the other node, as the
/// branches of a tree, or out of the top or bottom edge when one node is above the other.
fn geo(a: *const topology.Node, b: *const topology.Node) Geo {
    const ba = boxOf(a);
    const bb = boxOf(b);
    const ax = ba.x + ba.w / 2;
    const ay = ba.y + H / 2;
    const bx = bb.x + bb.w / 2;
    const by = bb.y + H / 2;
    const dx = bx - ax;
    const dy = by - ay;
    if (@abs(dx) < W * 0.75 and @abs(dy) > H + 10) {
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
    if (v.shown.count == 0 and filter(v).active()) {
        var none = ui.div(c).absolute().offset(v.pad.w / 2 - 190, v.pad.h / 2 - 40).w(380).column().gap(12).itemsCenter().p(18).bg(th.ink1).border(th.rule2);
        defer none.end();
        th.mono(c, "Nothing in this scope matches the filter.", 11.5, th.bone2);
        if (tbtn(c, "Clear the filter", false)) clearFilter(s);
    }
    v.huds[4] = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (v.filter_open) filterPanel(s, c, g);
    v.huds[5] = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (v.stages_open) stagesPanel(s, c, g);
}

/// A click on empty space selects the link under it, or clears the selection.
fn clickEmpty(v: *View, g: *const topology.Graph, px: f32, py: f32) void {
    var best: ?u32 = null;
    var best_d: f32 = 7;
    for (g.edges, 0..) |*e, ei| {
        if (!edgeVisible(v, g, e)) continue;
        const gm = geo(&g.nodes[e.a], &g.nodes[e.b]);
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

/// Draws a solid link with as few straight pieces as look smooth. The curve is halved until a
/// piece strays from its chord by under 0.4 px (about 1 px for pieces shorter than 18 px,
/// which is what even 18 px steps gave), and a half that is off screen is dropped whole. A
/// straight run costs one box however long it is, so thousands of links crossing the view stay
/// cheap; cutting evenly spent up to 96 boxes on each of them.
fn curve(c: *ui.Context, p: [4][2]f32, depth: u8, w: f32, color: ui.Color, vw: f32, vh: f32) void {
    const margin: f32 = 40;
    if (@max(@max(p[0][0], p[1][0]), @max(p[2][0], p[3][0])) < -margin or @max(@max(p[0][1], p[1][1]), @max(p[2][1], p[3][1])) < -margin) return;
    if (@min(@min(p[0][0], p[1][0]), @min(p[2][0], p[3][0])) > vw or @min(@min(p[0][1], p[1][1]), @min(p[2][1], p[3][1])) > vh) return;
    const len = dist(p[0], p[1]) + dist(p[1], p[2]) + dist(p[2], p[3]);
    if (depth >= 8 or len < 6 or bend(p) <= @as(f32, if (len < 18) 1.2 else 0.5)) return seg(c, p[0][0], p[0][1], p[3][0], p[3][1], w, color);
    const ab = half(p[0], p[1]);
    const bc = half(p[1], p[2]);
    const cd = half(p[2], p[3]);
    const abc = half(ab, bc);
    const bcd = half(bc, cd);
    const m = half(abc, bcd);
    curve(c, .{ p[0], ab, abc, m }, depth + 1, w, color, vw, vh);
    curve(c, .{ m, bcd, cd, p[3] }, depth + 1, w, color, vw, vh);
}

/// The arrowheads already drawn this frame: place, direction (to 3.6°), width and color.
var arrows: std.AutoHashMapUnmanaged(u64, void) = .empty;

fn half(a: [2]f32, b: [2]f32) [2]f32 {
    return .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2 };
}

/// How far a cubic's two inner control points lie from its chord: the curve stays within
/// three quarters of this.
fn bend(p: [4][2]f32) f32 {
    const dx = p[3][0] - p[0][0];
    const dy = p[3][1] - p[0][1];
    const l = @sqrt(dx * dx + dy * dy);
    if (l < 0.01) return @max(dist(p[0], p[1]), dist(p[0], p[2]));
    const d1 = @abs((p[1][0] - p[0][0]) * dy - (p[1][1] - p[0][1]) * dx) / l;
    const d2 = @abs((p[2][0] - p[0][0]) * dy - (p[2][1] - p[0][1]) * dx) / l;
    return @max(d1, d2);
}

fn wires(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    const margin: f32 = 40;
    const vw = v.pad.w + margin;
    const vh = v.pad.h + margin;
    arrows.clearRetainingCapacity();
    for (g.edges, 0..) |*e, ei| {
        if (!edgeVisible(v, g, e)) continue;
        const gm = geo(&g.nodes[e.a], &g.nodes[e.b]);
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
        // A solid link is cut where it bends, not evenly: see `curve`.
        if (e.sev == .ok or e.sev == .warn) {
            curve(c, sp, 0, w, color, vw, vh);
            i = n + 1;
        }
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
        // Arrowhead: two short strokes back from the end. Where many links arrive at one spot
        // from nearly one direction their arrowheads are the same picture, drawn once.
        const end = sp[3];
        if (end[0] >= -margin and end[1] >= -margin and end[0] <= vw and end[1] <= vh) {
            const back = bez(sp, 0.94);
            const a = std.math.atan2(end[1] - back[1], end[0] - back[0]);
            const same = std.hash.Wyhash.hash(0, std.mem.asBytes(&[_]i32{
                @intFromFloat(end[0] * 2),    @intFromFloat(end[1] * 2),    @intFromFloat(a * 16),        @intFromFloat(w * 8),
                @intFromFloat(color.r * 255), @intFromFloat(color.g * 255), @intFromFloat(color.b * 255), @intFromFloat(color.a * 255),
            }));
            const seen = if (arrows.getOrPut(std.heap.page_allocator, same)) |slot| slot.found_existing else |_| false;
            const l: f32 = 4 + w * 2;
            if (!seen) for ([_]f32{ 0.5, -0.5 }) |d| {
                const ax = end[0] - l * @cos(a + d);
                const ay = end[1] - l * @sin(a + d);
                seg(c, ax, ay, end[0], end[1], w, color);
            };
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
    const vx0 = -v.cx / v.k - W - 40;
    const vy0 = -v.cy / v.k - H - 20;
    const vx1 = (v.pad.w - v.cx) / v.k + 40;
    const vy1 = (v.pad.h - v.cy) / v.k + 20;
    for (g.nodes, 0..) |*n, i| {
        if (!vis(v, n)) continue;
        const dragging = v.drag_node != null and v.drag_node.? == i;
        if (!dragging and (n.x < vx0 or n.x > vx1 or n.y < vy0 or n.y > vy1)) continue;
        nodeBox(s, c, g, @intCast(i), iss);
        hopTab(s, c, g, @intCast(i), false, iss);
        hopTab(s, c, g, @intCast(i), true, iss);
    }
    for (v.shown.more.items) |m| if (m.x >= vx0 and m.x <= vx1 and m.y >= vy0 and m.y <= vy1) moreCard(s, c, g, m);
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
    const sel = v.sel != null and v.sel.? == i;
    const dim = iss != null and !onPath(iss, i);
    const far = v.k < far_k;
    const scol = th.sevColor(n.sev);
    const bg = if (n.unresolved) th.ink0 else if (n.scope) th.ink2 else if (n.lane != .main) th.ink0 else th.ink1;
    c.keyed(n.id);
    var nd = scaled(ui.div(c).absolute().offset(v.cx + n.x * v.k, v.cy + n.y * v.k).size(W, H).clip().bg(bg).border(if (sel) th.sig else if (n.unresolved) th.bone4 else th.rule2).hover(th.ink2).opacity(if (dim) 0.2 else 1), v.k);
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
    if (it.double_clicked and !v.drag_moved) openRoute(s, g, i);
    // State edge on the left.
    {
        var edge = ui.div(c).absolute().offset(-1, -1).size(2, H).bg(if (n.sev == .ok) th.bone4 else scol);
        edge.end();
    }
    if (sel) brackets(c, W);
    // Everything in the card is cut to the room it has: 12 pt on the left, 10 on the right.
    const room: f32 = W - 22;
    var col = ui.div(c).column().wFull().hFull().pl(12).pr(10).pt(8).gap(0);
    defer col.end();
    {
        var head = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer head.end();
        const hop_style: ui.TextStyle = .{ .size = if (far) 10 else 8.5, .weight = .semibold, .mono = true, .color = th.bone3 };
        const hop = th.fit(c, switch (n.lane) {
            .main => c.print("{d:0>2} · {s}", .{ n.col + 1, th.upper(c, n.kind.label()) }),
            .cfg => c.print("+ {s}", .{th.upper(c, n.kind.label())}),
            .infra => c.print("↓ {s}", .{th.upper(c, n.kind.label())}),
        }, hop_style, room);
        ui.text(c, hop, hop_style);
        var spacer = ui.div(c).grow();
        spacer.end();
        // The namespace (or tag) goes in what the hop leaves, and is left out when that is
        // too little to say anything.
        const left = room - c.text.width(hop, hop_style) - 8;
        if (!far and left >= 30) {
            const tag_style: ui.TextStyle = .{ .size = 8.5, .weight = .semibold, .mono = true, .color = th.bone4 };
            const tag = if (n.tag.len > 0) n.tag else if (n.aws) "aws" else n.namespace;
            ui.text(c, th.fit(c, th.upper(c, tag), tag_style, left), tag_style);
        }
    }
    var row = ui.div(c).row().wFull().gap(7).itemsCenter().pt(7);
    defer row.end();
    const av_size: f32 = if (far) 28 else 20;
    {
        var av = ui.div(c).size(av_size, av_size).center().bg(th.ink0).border(if (n.sev == .ok) th.rule2 else scol.alpha(0.5));
        defer av.end();
        ui.icon(c, n.kind.icon(), .{ .size = if (far) 19 else 14, .color = if (n.sev == .ok) th.bone2 else scol });
    }
    const text_w = room - av_size - 7;
    var tx = ui.div(c).column().w(text_w).gap(3);
    defer tx.end();
    if (far) {
        const style: ui.TextStyle = .{ .size = 17, .weight = .semibold, .color = if (n.sev == .ok) th.bone else scol };
        ui.text(c, th.fit(c, short(c, n), style, text_w), style);
    } else {
        const title: ui.TextStyle = .{ .size = 11.5, .weight = .semibold, .color = if (n.unresolved) th.bone3 else th.bone };
        const sub: ui.TextStyle = .{ .size = 10, .mono = true, .color = if (n.sev == .ok) th.bone3 else scol };
        ui.text(c, th.fit(c, n.title, title, text_w), title);
        ui.text(c, th.fit(c, n.sub, sub, text_w), sub);
    }
}

/// The tab on a card's edge that opens or closes a hop: the next hop on the right edge, the
/// hop before it (the other routes into the node) at the bottom left, where it meets no
/// other tab. "+N" says how many nodes it opens, in the color of the worst state behind it;
/// "−" closes it again.
fn hopTab(s: *app.State, c: *ui.Context, g: *topology.Graph, i: u32, up: bool, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    const sh = &v.shown;
    const n = &g.nodes[i];
    const is_open = (if (up) sh.open_up else sh.open).contains(n.id);
    const count = if (up) sh.info[i].prev_hidden else sh.info[i].next;
    if (!is_open and count == 0) {
        if (!up and n.lane == .main and n.end.len > 0) endTab(s, c, g, i, iss);
        return;
    }
    const far = v.k < far_k;
    const below = if (up or is_open) topology.Sev.ok else sh.below[i];
    const color = if (below == .warn or below == .crit) th.sevColor(below) else if (is_open) th.bone3 else th.bone;
    const style: ui.TextStyle = .{ .size = if (far) 13 else 9.5, .weight = .semibold, .mono = true, .color = color };
    const text = if (is_open) "−" else c.print("+{d}", .{count});
    const h: f32 = if (far) 22 else 18;
    const w = @max(h, @ceil(c.text.width(text, style)) + 10);
    const x = if (up) n.x + 10 else n.x + W - 8;
    const y = if (up) n.y + H - 6 else n.y + (H - h) / 2;
    c.keyed(c.print("{s}|{s}", .{ n.id, if (up) "up" else "next" }));
    var t = scaled(ui.div(c).absolute().offset(v.cx + x * v.k, v.cy + y * v.k).size(w, h).center().control().bg(th.ink2).border(if (below == .warn or below == .crit) color else th.rule3).hover(th.ink3).opacity(if (iss != null and !onPath(iss, i)) 0.2 else 1), v.k);
    defer t.end();
    if (t.clicked()) {
        sh.toggle(s.gpa, n.id, up);
        sh.then = .{ .hold = .{ .i = i, .x = n.x, .y = n.y } };
        log.info("topo", "{s} {s}{s}", .{ if (is_open) "closed" else "opened", n.id, if (up) " · routes into it" else "" });
    }
    ui.text(c, text, style);
}

/// Where the next-hop tab would be on a card the chain cannot continue from: a dim "END" that
/// selects the card, so the inspector says why.
fn endTab(s: *app.State, c: *ui.Context, g: *topology.Graph, i: u32, iss: ?*const topology.Issue) void {
    const v = &s.topo;
    const n = &g.nodes[i];
    const far = v.k < far_k;
    const style: ui.TextStyle = .{ .size = if (far) 11 else 8.5, .weight = .semibold, .mono = true, .color = th.bone4 };
    const h: f32 = if (far) 22 else 18;
    const w = @ceil(c.text.width("END", style)) + 10;
    c.keyed(c.print("{s}|end", .{n.id}));
    var t = scaled(ui.div(c).absolute().offset(v.cx + (n.x + W - 8) * v.k, v.cy + (n.y + (H - h) / 2) * v.k).size(w, h).center().control().bg(th.ink1).border(th.rule2).hover(th.ink2).opacity(if (iss != null and !onPath(iss, i)) 0.2 else 1), v.k);
    defer t.end();
    if (t.clicked()) select(v, i);
    ui.text(c, "END", style);
}

/// The rest of an opened hop: a click shows `hop_step` more of it.
fn moreCard(s: *app.State, c: *ui.Context, g: *topology.Graph, m: chain.More) void {
    const v = &s.topo;
    const owner = &g.nodes[m.owner];
    c.keyed(c.print("{s}|more{d}", .{ owner.id, @intFromBool(m.up) }));
    var d = scaled(ui.div(c).absolute().offset(v.cx + m.x * v.k, v.cy + m.y * v.k).size(W, more_h).row().itemsCenter().px(12).gap(8).control().bg(th.ink0).border(th.rule3).hover(th.ink2), v.k);
    defer d.end();
    if (d.clicked()) {
        if ((if (m.up) &v.shown.open_up else &v.shown.open).getPtr(owner.id)) |limit| limit.* += hop_step;
        v.shown.stale = true;
        v.shown.then = .{ .hold = .{ .i = m.owner, .x = owner.x, .y = owner.y } };
        log.info("topo", "more of {s} · {d} still hidden", .{ owner.id, m.hidden -| hop_step });
    }
    const far = v.k < far_k;
    ui.text(c, c.print("+ {d} more", .{m.hidden}), .{ .size = if (far) 15 else 10.5, .weight = .semibold, .mono = true, .color = th.bone });
    var spacer = ui.div(c).grow();
    spacer.end();
    if (!far) ui.text(c, c.print("SHOW {d}", .{@min(hop_step, m.hidden)}), .{ .size = 8.5, .weight = .semibold, .mono = true, .color = th.sig });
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

/// A floating panel, opaque so the chain never shows through its text. It takes presses
/// itself, so a press on it never pans the pad.
fn hud(c: *ui.Context, v: *View, slot: usize, x: f32, y: f32, w: f32) ui.Div {
    const d = ui.div(c).absolute().offset(x, y).w(w).column().bg(th.ink1).border(th.rule2);
    v.huds[slot] = d.interaction().rect orelse .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    return d;
}

fn issuesHud(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var panel = hud(c, v, 0, 14, 14, iss_w);
    defer panel.end();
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
        const scope_style: ui.TextStyle = .{ .size = 12, .weight = .semibold, .mono = true, .color = th.bone };
        ui.text(c, th.fit(c, s.kube.context(), scope_style, iss_w - 28), scope_style);
        ui.text(c, th.fit(c, scope, scope_style, iss_w - 28), .{ .size = 12, .mono = true, .color = th.bone2 });
        th.mono(c, c.print("{d} of {d} objects open · {d} links", .{ v.shown.count, g.nodes.len, v.shown.links }), 10.5, th.bone4);
    }
    if (!v.hud_iss) return;
    {
        // The panel ends above the minimap: the head, legend and hint take about 250 pt.
        var list = ui.div(c).column().wFull().maxH(@max(90, v.pad.h - 278 - @as(f32, if (v.mini) 134 else 0))).scrollY();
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
            if (row.clicked()) setIssue(s, g, @intCast(i));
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
        legendRow(c, &.{ .{ th.rule3, "nominal" }, .{ th.warn, "degraded" } });
        legendRow(c, &.{.{ th.crit, "failing · dashed" }});
        legendRow(c, &.{.{ th.bone3, "no evidence · dotted" }});
    }
    {
        var hint = ui.div(c).column().wFull().px(14).py(9);
        defer hint.end();
        ui.text(c, "+ opens the next hop, − closes it. Double-click opens the route to the edge. Drag to move, " ++ places.cmd_name ++ "-scroll or pinch to zoom, F fits, Esc clears.", .{ .size = 10, .mono = true, .color = th.bone4, .wrap = true });
    }
}

const LegendEntry = struct { ui.Color, []const u8 };

/// A line of the legend: one entry, or two short ones in half the panel each.
fn legendRow(c: *ui.Context, entries: []const LegendEntry) void {
    var row = ui.div(c).row().wFull();
    defer row.end();
    for (entries) |entry| {
        var cell = ui.div(c).row().w((iss_w - 28) / @as(f32, @floatFromInt(entries.len))).gap(7).itemsCenter();
        defer cell.end();
        var sw = ui.div(c).size(14, 2).bg(entry[0]);
        sw.end();
        th.mono(c, entry[1], 10, th.bone3);
    }
}

fn stageName(g: *const topology.Graph, iss: *const topology.Issue) []const u8 {
    if (iss.root >= g.nodes.len) return "—";
    const n = &g.nodes[iss.root];
    return if (n.lane == .main and n.stage != .none) topology.stage_labels[@intFromEnum(n.stage)] else n.kind.label();
}

/// Traces an issue: its path is shown as one route, whatever else is open. Tracing the
/// traced issue again clears it.
fn setIssue(s: *app.State, g: *const topology.Graph, i: u32) void {
    const v = &s.topo;
    if (v.issue != null and v.issue.? == i) return clearIssue(s);
    log.info("topo", "trace issue {s}", .{g.issues[i].id});
    v.issue = i;
    v.issue_key = std.hash.Wyhash.hash(0, g.issues[i].id);
    v.sel = null;
    v.edge = null;
    reveal(v, g, g.issues[i].path);
    v.shown.unpinAll(s.gpa);
    for (g.issues[i].path) |idx| if (idx < g.nodes.len) v.shown.pin(s.gpa, g.nodes[idx].id);
    v.shown.then = .{ .path = i };
}

fn clearIssue(s: *app.State) void {
    if (s.topo.issue == null) return;
    s.topo.issue = null;
    s.topo.shown.unpinAll(s.gpa);
    log.info("topo", "trace cleared", .{});
}

fn inspector(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    var panel = hud(c, v, 1, v.pad.w - insp_w - 14, 14, insp_w);
    defer panel.end();
    // It ends above the toolbar.
    var body = ui.div(c).column().wFull().maxH(v.pad.h - 82).scrollY();
    defer body.end();
    // Its text selects and copies (⌘C), as a page's does.
    ui.column(c, .{ .width = .fill, .selectable = true });
    defer ui.end(c);
    if (v.edge) |ei| {
        if (ei < g.edges.len) edgeView(s, c, g, &g.edges[ei]);
    } else if (v.sel) |i| {
        if (i < g.nodes.len) nodeView(s, c, g, i);
    } else if (curIssue(v, g)) |iss| issueView(s, c, g, iss);
}

/// The inspector's head. With `copyable`, a Copy button; true when it was clicked.
fn inspHead(s: *app.State, c: *ui.Context, kind: ?topology.Kind, label_text: []const u8, sev: ?topology.Sev, title: []const u8, sub: []const u8, copyable: bool) bool {
    var copy_clicked = false;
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
        if (copyable) {
            var cp = ui.div(c).row().gap(5).px(6).py(2).itemsCenter().control().hover(th.ink2);
            copy_clicked = cp.clicked();
            ui.icon(c, "doc.on.doc", .{ .size = 11, .color = th.sig });
            ui.text(c, "COPY", .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.sig });
            ui.tooltip(c, cp.interaction(), "Copy as text, to paste into a chat or a ticket");
            cp.end();
        }
        if (sev) |sv| th.pill(c, sv, sv.label());
        var x = ui.div(c).px(6).py(2).control().hover(th.ink2);
        if (x.clicked()) {
            if (s.topo.sel != null or s.topo.edge != null) {
                s.topo.sel = null;
                s.topo.edge = null;
            } else clearIssue(s);
        }
        ui.text(c, "✕", .{ .size = 11, .color = th.bone3 });
        x.end();
        right.end();
    }
    ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = th.bone, .wrap = true });
    ui.text(c, sub, .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true });
    return copy_clicked;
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
        s.topo.shown.pin(s.gpa, o.id);
        select(&s.topo, idx);
        s.topo.shown.then = .{ .center = .{ .i = idx, .k = @max(s.topo.k, 0.85) } };
    }
    th.mono(c, mark, 10, th.bone4);
    var col = ui.div(c).column().grow().gap(2);
    defer col.end();
    var top = ui.div(c).row().gap(5).itemsCenter();
    ui.icon(c, o.kind.icon(), .{ .size = 11, .color = if (o.sev == .ok) th.bone3 else th.sevColor(o.sev) });
    // The panel's width less its padding, the mark, the icon and the scroll bar.
    const style: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = if (o.sev == .ok) th.bone2 else th.sevColor(o.sev) };
    ui.text(c, th.fit(c, c.print("{s} · {s}", .{ o.kind.label(), o.title }), style, insp_w - 84), style);
    top.end();
    ui.text(c, sub, .{ .size = 10, .mono = true, .color = th.bone4, .wrap = true });
}

fn cmdRow(s: *app.State, c: *ui.Context, cmd: []const u8) void {
    var row = ui.div(c).row().wFull().gap(8).px(7).py(4).itemsCenter().bg(th.ink0).border(th.rule);
    defer row.end();
    {
        var code = ui.div(c).grow().clip();
        defer code.end();
        // What the row has left beside "Copy · Run".
        const style: ui.TextStyle = .{ .size = 11, .mono = true, .color = th.bone3 };
        ui.text(c, th.fit(c, cmd, style, insp_w - 136), style);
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
    if (inspHead(s, c, n.kind, n.kind.label(), n.sev, n.title, pos, true)) {
        var out: std.Io.Writer.Allocating = .init(c.alloc());
        if (copy_text.node(&out.writer, g, i, s.kube.context())) s.copyText(c, out.written(), n.kind.label()) else |_| {}
    }
    if (n.detail.len > 0) says(c, if (n.aws) "What AWS says" else "What Kubernetes says", n.sev, n.detail);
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
    if (n.end.len > 0 and !hasNextOnScreen(s, g, i)) {
        var sec = section(c, "Why the chain stops here");
        defer sec.end();
        ui.text(c, n.end, .{ .size = 12, .color = th.bone2, .wrap = true });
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
            if (row.clicked()) setIssue(s, g, @intCast(ii));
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
            if (!layerOn(&s.topo, &g.nodes[e.a])) continue;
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
            if (!layerOn(&s.topo, &g.nodes[e.b])) continue;
            hopRow(s, c, g, e.b, if (e.sev == .unk) "??" else if (e.sev == .ok) "—" else "▲", e.evidence);
        }
    }
    signozBlock(s, c, n);
    cmdBlock(s, c, n.cmds);
}

/// SigNoz (Settings · Plugins): the object's logs and traces, and its error logs counted.
fn signozBlock(s: *app.State, c: *ui.Context, n: *const topology.Node) void {
    if (!s.plugins.signozReady()) return;
    const base = plugins.baseUrl(s.plugins.signoz_url.slice()).?;
    const a = c.alloc();
    const logs = plugins.logFilter(a, n.id, n.kind.label()) catch null;
    const service = plugins.serviceName(n.id);
    if (logs == null and service == null) return;
    var sec = section(c, "SigNoz");
    defer sec.end();
    if (logs) |f| {
        th.mono(c, f, 10.5, th.bone4);
        if (s.plug.count_for.len > 0 and std.mem.eql(u8, s.plug.count_for.slice(), n.id)) {
            if (s.plug.busy == .signoz_count) th.mono(c, "Counting error logs…", 11, th.bone3) else if (s.plug.count) |k|
                th.mono(c, c.print("{d} error log{s} in the last 15 minutes", .{ k, if (k == 1) "" else "s" }), 11, if (k > 0) th.crit else th.bone2);
        }
    }
    if (service) |name| th.mono(c, c.print("traces: service.name = '{s}'", .{name}), 10.5, th.bone4);
    var row = ui.div(c).row().gap(6).pt(2);
    defer row.end();
    if (logs) |f| {
        if (th.button(c, "Logs →", true)) if (plugins.explorerUrl(a, base, .logs, f)) |url| plugin_jobs.openUrl(s, url) else |_| {};
        if (s.plugins.signozCanCount() and th.button(c, "Count errors", false)) plugin_jobs.countErrors(s, n.id, f);
    }
    if (service) |name| if (th.button(c, "Traces →", logs == null)) {
        const f = plugins.filterFor(a, &.{.{ "service.name", name }}) catch return;
        if (plugins.explorerUrl(a, base, .traces, f)) |url| plugin_jobs.openUrl(s, url) else |_| {}
    };
}

/// The exact findings, one per line, in the state's color: reasons, codes, messages, events.
fn says(c: *ui.Context, title: []const u8, sev: topology.Sev, detail: []const u8) void {
    var sec = section(c, title);
    defer sec.end();
    var box = ui.div(c).column().wFull().gap(6).px(10).py(8).bg(th.ink0).border(if (sev == .ok or sev == .unk) th.rule3 else th.sevColor(sev));
    defer box.end();
    var lines = std.mem.splitScalar(u8, detail, '\n');
    while (lines.next()) |text| ui.text(c, text, .{ .size = 11, .mono = true, .color = th.bone2, .wrap = true });
}

/// Whether any main-lane hop after card `i` exists in the graph, so "END" would be wrong.
fn hasNextOnScreen(s: *app.State, g: *topology.Graph, i: u32) bool {
    const outs = if (i < g.edges_out.len) g.edges_out[i] else return false;
    for (outs) |ei| {
        const b = &g.nodes[g.edges[ei].b];
        if (b.lane == .main and layerOn(&s.topo, b)) return true;
    }
    return false;
}

fn edgeView(s: *app.State, c: *ui.Context, g: *topology.Graph, e: *const topology.Edge) void {
    const a = &g.nodes[e.a];
    const b = &g.nodes[e.b];
    _ = inspHead(s, c, null, "Evidence link", e.sev, c.print("{s} → {s}", .{ a.title, b.title }), c.print("{s} → {s}", .{ a.kind.label(), b.kind.label() }), false);
    {
        var sec = section(c, "Why these are linked");
        defer sec.end();
        ui.text(c, e.evidence, .{ .size = 12, .color = th.bone2, .wrap = true });
        if (e.sev == .unk) ui.text(c, "This link is dotted because the evidence is missing. Kuberdev never infers a connection the API did not return.", .{ .size = 12, .color = th.bone3, .wrap = true });
    }
    var sec = section(c, "Ends");
    defer sec.end();
    hopRow(s, c, g, e.a, "A", a.sub);
    hopRow(s, c, g, e.b, "B", b.sub);
}

fn issueView(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: *const topology.Issue) void {
    if (inspHead(s, c, null, "Issue path", iss.sev, iss.title, c.print("Breaks at {s} · {d} hops traced", .{ stageName(g, iss), iss.path.len }), true)) {
        var out: std.Io.Writer.Allocating = .init(c.alloc());
        if (copy_text.issue(&out.writer, g, iss, s.kube.context())) s.copyText(c, out.written(), "the issue") else |_| {}
    }
    if (iss.detail.len > 0) says(c, if (iss.root < g.nodes.len and g.nodes[iss.root].aws) "What AWS says" else "What Kubernetes says", iss.sev, iss.detail);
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
    var end = ui.div(c).row().px(16).py(12).gap(8);
    defer end.end();
    if (th.button(c, "Clear trace", false)) clearIssue(s);
    if (s.plugins.slackReady()) {
        const sending = s.plug.busy == .slack;
        if (th.button(c, if (sending) "Sending…" else "Send to Slack", false) and !sending) {
            if (plugins.issueText(c.alloc(), .{ .context = s.kube.context(), .severity = iss.sev.label(), .title = iss.title, .stage = stageName(g, iss), .detail = iss.detail })) |text|
                plugin_jobs.sendSlack(s, text)
            else |_| {}
        }
    }
}

fn toolbar(s: *app.State, c: *ui.Context, g: *topology.Graph) void {
    const v = &s.topo;
    const w: f32 = 640;
    // Centered, but never under the minimap.
    var bar = hud(c, v, 2, @max(@as(f32, if (v.mini) 216 else 14), (v.pad.w - w) / 2), v.pad.h - 50, w);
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
    if (tbtn(c, "Collapse all", false)) {
        log.info("topo", "collapse all", .{});
        collapseAll(s, g);
    }
    sep(c);
    if (th.toggle(c, "K8s config", v.layer_cfg)) {
        v.layer_cfg = !v.layer_cfg;
        v.shown.stale = true;
        log.info("topo", "k8s config lane {s}", .{if (v.layer_cfg) "on" else "off"});
    }
    if (th.toggle(c, "Placement", v.layer_infra)) {
        v.layer_infra = !v.layer_infra;
        v.shown.stale = true;
        log.info("topo", "placement lane {s}", .{if (v.layer_infra) "on" else "off"});
    }
    if (th.toggle(c, "AWS edge", v.layer_aws)) {
        v.layer_aws = !v.layer_aws;
        v.shown.stale = true;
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
        const b = boxOf(n);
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
    var panel = ui.div(c).absolute().offset(14, v.pad.h - mh - 14).size(mw, mh).bg(th.ink1).border(th.rule2).clip();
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

/// ~/Library/Application Support/Kuberdev/layout.tsv: moved positions ("p", x, y, key), one
/// per line. Small, written when a drag ends. What is open is not kept: every launch starts
/// from the namespaces.
fn layoutPath(buf: []u8) ?[]const u8 {
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/layout.tsv", .{std.mem.span(home)}) catch null;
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
        if (std.mem.eql(u8, tag, "p")) {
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
    if (s.ephemeral) return;
    var pbuf: [1024]u8 = undefined;
    const path = layoutPath(&pbuf) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(s.gpa);
    var it = s.topo.pos.iterator();
    while (it.next()) |e| out.print(s.gpa, "p\t{d:.1}\t{d:.1}\t{s}\n", .{ e.value_ptr[0], e.value_ptr[1], e.key_ptr.* }) catch return;
    const dir = std.fs.path.dirname(path) orelse return;
    std.Io.Dir.cwd().createDirPath(s.io, dir) catch return;
    var file = std.Io.Dir.cwd().createFile(s.io, path, .{}) catch return;
    defer file.close(s.io);
    file.writeStreamingAll(s.io, out.items) catch {};
}
