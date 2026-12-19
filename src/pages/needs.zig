//! 01 Needs you: one row per problem, worst first, each with what broke, the evidence Kubernetes
//! or AWS gave, the hops it crosses, since when, and the next step (Logs, Copy, Trace). A click
//! on a row opens the problem drawer. When nothing is wrong the page says so and lists what is
//! pinned. Everything is built from `topology.issues` and cached per snapshot, namespace scope,
//! chip and sort; a frame only draws the cached rows.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const glance = @import("../glance.zig");
const gsync = @import("../glance_sync.zig");
const plugins = @import("../plugins.zig");
const plugin_jobs = @import("../plugin_jobs.zig");
const copy_text = @import("../copy_text.zig");
const cm = @import("common.zig");
const gui = @import("glance_ui.zig");

const Row = struct {
    issue: u32,
    sev: topology.Sev,
    first_ms: i64,
    early: bool,
    fresh: bool,
    pre: []const u8,
    root: []const u8,
    post: []const u8,
    evidence: []const u8,
    group: []const u8,
    /// The path node SigNoz logs can be searched for, or none.
    logs_node: ?u32,
};

const Strip = struct {
    nodes: usize = 0,
    hot: usize = 0,
    pods: usize = 0,
    ready: usize = 0,
    tg_ok: usize = 0,
    tg_tot: usize = 0,
    cpu: ?f64 = null,
    mem: ?f64 = null,
};

var arena: ?std.heap.ArenaAllocator = null;
var key: cm.Key = .{};
var rows: std.ArrayList(Row) = .empty;
var items: std.ArrayList(glance.Item) = .empty;
var strip: Strip = .{};
var n_fail: u32 = 0;
var n_warn: u32 = 0;
var n_fresh: u32 = 0;
var n_shown: usize = 0;

// The page's own state.
var f_fail = false;
var f_warn = false;
var f_new = false;
var group: glance.GroupMode = .state;
var sort: glance.SortMode = .worst;
var show_all = false;
var drawer_buf: [160]u8 = undefined;
var drawer_len: usize = 0;

const row_cap = 40;

pub const Counts = struct { fail: u32, warn: u32 };

/// The problems in scope, for the rail.
pub fn counts(s: *app.State) Counts {
    ensure(s);
    return .{ .fail = n_fail, .warn = n_warn };
}

pub fn closeDrawer() void {
    drawer_len = 0;
}

fn ensure(s: *app.State) void {
    var b: [96]u8 = undefined;
    const ui_state = std.fmt.bufPrint(&b, "{d}{d}{d}{s}{s}{x}{d}{d}", .{ @intFromBool(f_fail), @intFromBool(f_warn), @intFromBool(f_new), @tagName(group), @tagName(sort), s.glance.scope.hash(), s.glance.lastLook(), s.glance.tracker.map.count() }) catch "";
    if (key.changed(s.gen, &.{ s.namespace(), ui_state })) rebuild(s);
}

fn kindWord(k: topology.Kind) []const u8 {
    return switch (k) {
        .namespace => "ns",
        .deployment => "deploy",
        .statefulset => "sts",
        .daemonset => "ds",
        .pod => "pod",
        .service => "svc",
        .endpointslice => "eps",
        .ingress => "ing",
        .target_group => "tg",
        .listener_rule => "rule",
        .alb => "alb",
        .route53 => "r53",
        .node => "node",
        .subnet => "subnet",
        .vpc => "vpc",
        .hpa => "hpa",
        .configmap => "cm",
        .secret => "secret",
        .pvc => "pvc",
        .acm => "cert",
        .waf => "waf",
    };
}

fn hop(a: std.mem.Allocator, n: *const topology.Node, named: bool) []const u8 {
    return if (named) std.fmt.allocPrint(a, "{s} {s}", .{ kindWord(n.kind), n.title }) catch "" else kindWord(n.kind);
}

fn firstLine(t: []const u8) []const u8 {
    return t[0 .. std.mem.indexOfScalar(u8, t, '\n') orelse t.len];
}

fn rebuild(s: *app.State) void {
    if (arena) |*ar| _ = ar.reset(.retain_capacity) else arena = .init(cm.heap);
    const a = arena.?.allocator();
    rows.clearRetainingCapacity();
    items.clearRetainingCapacity();
    n_fail = 0;
    n_warn = 0;
    n_fresh = 0;
    strip = .{};
    const g = s.fullGraph() orelse return;
    const look = s.glance.lastLook();
    var scratch: std.heap.ArenaAllocator = .init(cm.heap);
    defer scratch.deinit();
    for (g.issues, 0..) |iss, i| {
        if (iss.namespace.len > 0 and !s.inNamespace(iss.namespace)) continue;
        if (iss.sev == .crit) n_fail += 1 else n_warn += 1;
        const entry = s.glance.tracker.get(iss.id);
        const first = if (entry) |e| e.first_ms else s.nowMs();
        const early = if (entry) |e| e.early else true;
        const fresh = !early and first > look;
        if (fresh) n_fresh += 1;
        if (f_fail and !f_warn and iss.sev != .crit) continue;
        if (f_warn and !f_fail and iss.sev == .crit) continue;
        if (f_new and !fresh) continue;
        // The hops: names for the namespace, node and the object it breaks at, kinds for the rest.
        var pre: std.ArrayList(u8) = .empty;
        var post: std.ArrayList(u8) = .empty;
        var root: []const u8 = "";
        var after = false;
        var logs_node: ?u32 = null;
        var ids: std.ArrayList([]const u8) = .empty;
        // Equal hops in a row ("pod", "pod", "pod") become "pod ×3".
        var prev: []const u8 = "";
        var run: u32 = 0;
        for (iss.path) |ni| {
            if (ni >= g.nodes.len) continue;
            ids.append(scratch.allocator(), g.nodes[ni].id) catch {};
            const n = &g.nodes[ni];
            const is_root = ni == iss.root;
            if (logs_node == null or is_root) if (logsFilterOk(scratch.allocator(), n)) {
                logs_node = ni;
            };
            const text = hop(a, n, is_root or n.kind == .namespace or n.kind == .node);
            if (!is_root and run > 0 and std.mem.eql(u8, text, prev)) {
                run += 1;
                continue;
            }
            flushHop(a, if (after) &post else &pre, prev, run);
            if (is_root) {
                root = text;
                after = true;
                run = 0;
            } else {
                prev = text;
                run = 1;
            }
        }
        flushHop(a, if (after) &post else &pre, prev, run);
        const pre_text = if (pre.items.len > 0) std.fmt.allocPrint(a, "{s} › ", .{pre.items}) catch "" else "";
        const post_text = if (post.items.len > 0) std.fmt.allocPrint(a, " › {s}", .{post.items}) catch "" else "";
        const app_name = glance.appOf(ids.items, if (iss.root < g.nodes.len) g.nodes[iss.root].id else "");
        const evidence = if (iss.detail.len > 0) firstLine(iss.detail) else iss.impact;
        rows.append(cm.heap, .{ .issue = @intCast(i), .sev = iss.sev, .first_ms = first, .early = early, .fresh = fresh, .pre = pre_text, .root = root, .post = post_text, .evidence = evidence, .group = switch (group) {
            .app => app_name,
            .namespace => if (iss.namespace.len > 0) iss.namespace else "cluster",
            .state => "",
        }, .logs_node = logs_node }) catch {};
        items.append(cm.heap, .{ .sev = iss.sev, .first_ms = first, .title = iss.title, .group = rows.items[rows.items.len - 1].group, .reach = @intCast(iss.path.len), .idx = @intCast(rows.items.len - 1) }) catch {};
    }
    glance.order(items.items, sort, group);
    // `rows` follows the order of `items`.
    const sorted = a.alloc(Row, rows.items.len) catch return;
    for (items.items, 0..) |it, k| sorted[k] = rows.items[it.idx];
    @memcpy(rows.items, sorted);
    strip = stripOf(s);
    n_shown = rows.items.len;
}

fn logsFilterOk(a: std.mem.Allocator, n: *const topology.Node) bool {
    const f = plugins.logFilter(a, n.id, n.kind.label()) catch return false;
    return f != null;
}

fn stripOf(s: *app.State) Strip {
    var st: Strip = .{};
    const k = &s.kube;
    st.nodes = k.node_items.len;
    var cpu_alloc: f64 = 0;
    var mem_alloc: f64 = 0;
    for (k.node_items) |n| {
        cpu_alloc += n.cpu_allocatable_millicores;
        mem_alloc += n.memory_allocatable_bytes;
        var hot = !n.ready or n.pressure.len > 0;
        for (k.node_metrics) |nm| if (std.mem.eql(u8, nm.name, n.name) and (nm.cpu_percent >= 75 or nm.memory_percent >= 75)) {
            hot = true;
        };
        if (hot) st.hot += 1;
    }
    for (k.pod_items) |*p| {
        if (!s.inNamespace(p.namespace)) continue;
        st.pods += 1;
        if (cm.podSev(p) == .ok) st.ready += 1;
    }
    if (k.node_metrics.len > 0) {
        var cu: f64 = 0;
        var mu: f64 = 0;
        for (k.node_metrics) |nm| {
            cu += nm.cpu_millicores;
            mu += nm.memory_bytes;
        }
        if (cpu_alloc > 0) st.cpu = @min(100, cu / cpu_alloc * 100);
        if (mem_alloc > 0) st.mem = @min(100, mu / mem_alloc * 100);
    }
    for (s.cloud.inventory.target_health) |h| {
        st.tg_tot += 1;
        if (!std.ascii.eqlIgnoreCase(h.state, "unhealthy")) st.tg_ok += 1;
    }
    return st;
}

// ---------------------------------------------------------------- page

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    ensure(s);
    const ctx = if (s.kube.context().len > 0) s.kube.context() else "no context";
    const total = n_fail + n_warn;
    const loaded = s.synced_at_ms > 0 or s.kube.node_items.len > 0;
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        const sub = if (!loaded) "loading" else if (total == 0) c.print("nothing needs you · {d} pods · {d} nodes · {s}", .{ strip.pods, strip.nodes, cm.scopeText(c, s) }) else c.print("{d} problem{s} · {d} failing · {d} degraded · {s}", .{ total, if (total == 1) "" else "s", n_fail, n_warn, cm.scopeText(c, s) });
        th.pageHeader(c, "01 / ", "Needs you", ctx, sub, pg.w - 340);
        var act = cm.actions(c);
        defer act.end();
        if (total > 0 and th.button(c, "Copy all as ticket", false)) copyAll(s, c);
        if (th.button(c, "Open chain →", false)) {
            s.go(.topology);
            s.topo_tab = .chain;
        }
    }
    if (!loaded and s.kube.issueText().len > 0 and !s.kube_loading) {
        cm.empty(c, s.kube.issueText());
        return;
    }
    if (!loaded) {
        cm.empty(c, c.print("Loading {s}…", .{ctx}));
        return;
    }
    stripRow(c, pg);
    if (total > 0) {
        controls(c);
        problems(s, c);
    } else allClear(s, c);
    watching(s, c);
}

fn stripRow(c: *ui.Context, pg: cm.Page) void {
    const Cell = struct { v: []const u8, small: []const u8, label: []const u8, extra: []const u8, color: ui.Color };
    var cells: [5]Cell = undefined;
    cells[0] = .{ .v = c.print("{d}", .{strip.nodes}), .small = "", .label = "nodes", .extra = if (strip.hot > 0) c.print("{d} above 75%", .{strip.hot}) else "", .color = th.bone };
    cells[1] = .{ .v = c.print("{d}", .{strip.ready}), .small = c.print("/{d}", .{strip.pods}), .label = "pods ready", .extra = "", .color = if (strip.ready < strip.pods) th.crit else th.bone };
    cells[2] = .{ .v = if (strip.tg_tot > 0) c.print("{d}", .{strip.tg_ok}) else "—", .small = if (strip.tg_tot > 0) c.print("/{d}", .{strip.tg_tot}) else "", .label = "targets healthy", .extra = "", .color = if (strip.tg_ok < strip.tg_tot) th.warn else th.bone };
    cells[3] = .{ .v = if (strip.cpu) |v| c.print("{d:.0}%", .{v}) else "—", .small = "", .label = "cpu", .extra = "", .color = if (strip.cpu) |v| (if (v >= 75) th.warn else th.bone) else th.bone };
    cells[4] = .{ .v = if (strip.mem) |v| c.print("{d:.0}%", .{v}) else "—", .small = "", .label = "memory", .extra = "", .color = if (strip.mem) |v| (if (v >= 75) th.warn else th.bone) else th.bone };
    const per: usize = if (pg.w >= 760) 5 else 3;
    const w = (pg.w - 2 - @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
    var at: usize = 0;
    var outer = ui.div(c).column().wFull().gap(1).p(1).bg(th.rule);
    defer outer.end();
    while (at < cells.len) : (at += per) {
        var r = ui.div(c).row().wFull().gap(1).itemsStretch();
        defer r.end();
        for (cells[at..@min(at + per, cells.len)]) |cell| {
            var b = ui.div(c).row().w(w).px(14).py(10).gap(10).itemsEnd().bg(th.ink0).clip();
            defer b.end();
            ui.text(c, cell.v, .{ .size = 26, .weight = .bold, .family = th.num_family, .color = cell.color });
            if (cell.small.len > 0) ui.text(c, cell.small, .{ .size = 14, .weight = .bold, .family = th.num_family, .color = th.bone4 });
            th.label(c, cell.label, th.bone3);
            if (cell.extra.len > 0) th.mono(c, cell.extra, 11, th.warn);
        }
        if (at + per > cells.len) {
            var fill = ui.div(c).grow().bg(th.ink0);
            fill.end();
        }
    }
}

fn controls(c: *ui.Context) void {
    var r = ui.div(c).row().wFull().gap(6).pt(18).itemsCenter();
    defer r.end();
    if (gui.chip(c, "Failing", n_fail, .crit, f_fail)) f_fail = !f_fail;
    if (gui.chip(c, "Degraded", n_warn, .warn, f_warn)) f_warn = !f_warn;
    if (gui.chip(c, "New since last look", n_fresh, .plain, f_new)) f_new = !f_new;
    var gap = ui.div(c).w(12);
    gap.end();
    if (gui.chip(c, c.print("Group: {s} ▾", .{@tagName(group)}), null, .plain, false)) group = switch (group) {
        .state => .app,
        .app => .namespace,
        .namespace => .state,
    };
    if (gui.chip(c, c.print("Sort: {s} ▾", .{@tagName(sort)}), null, .plain, false)) sort = switch (sort) {
        .worst => .newest,
        .newest => .oldest,
        .oldest => .worst,
    };
    var sp = ui.div(c).grow();
    sp.end();
    th.mono(c, c.print("{d} of {d} · {s}", .{ n_shown, n_fail + n_warn, switch (sort) {
        .worst => "the worst first",
        .newest => "the newest first",
        .oldest => "the oldest first",
    } }), 10.5, th.bone4);
}

fn problems(s: *app.State, c: *ui.Context) void {
    const g = s.fullGraph() orelse return;
    if (rows.items.len == 0) {
        var gap = ui.div(c).h(14);
        gap.end();
        cm.empty(c, "No problem matches these chips.");
        return;
    }
    // What the middle column has: the page less the pill, the since column, three buttons and the gaps.
    const room = @max(160, cm.page(c).w - 2 - 32 - 92 - 92 - 200 - 48);
    var shown: usize = 0;
    var i: usize = 0;
    while (i < rows.items.len) {
        const head = rows.items[i];
        // A section runs while the heading stays the same: the state, or the group.
        var j = i;
        while (j < rows.items.len and sameSection(head, rows.items[j])) j += 1;
        if (shown >= row_cap and !show_all) break;
        const label = if (group == .state) head.sev.label() else (if (head.group.len > 0) head.group else "—");
        th.h2(c, c.print("{s} · {d}", .{ label, j - i }));
        var l = gui.list(c);
        defer l.end();
        for (rows.items[i..j]) |r| {
            if (shown >= row_cap and !show_all) break;
            shown += 1;
            problemRow(s, c, g, r, room);
        }
        i = j;
    }
    if (rows.items.len > shown) {
        var gap = ui.div(c).h(8);
        gap.end();
        var more = ui.div(c).row().wFull().px(16).py(10).control().bg(th.ink0).border(th.rule).hover(th.ink1);
        defer more.end();
        if (more.clicked()) show_all = true;
        th.mono(c, c.print("{d} more · show all →", .{rows.items.len - shown}), 11, th.bone3);
    }
}

fn sameSection(a: Row, b: Row) bool {
    if (group == .state) return a.sev == b.sev;
    return std.mem.eql(u8, a.group, b.group);
}

fn problemRow(s: *app.State, c: *ui.Context, g: *topology.Graph, r: Row, room: f32) void {
    const iss = &g.issues[r.issue];
    var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().control().bg(th.ink0).hover(th.ink1);
    defer row.end();
    if (row.clicked()) openDrawer(iss.id);
    gui.sevPill(c, iss.sev, iss.sev.label());
    {
        var mid = ui.div(c).column().grow().gap(4).clip();
        defer mid.end();
        {
            var t = ui.div(c).row().gap(8).itemsCenter();
            defer t.end();
            const ts: ui.TextStyle = .{ .size = 13, .color = th.bone };
            ui.text(c, th.fit(c, iss.title, ts, room - (if (r.fresh) @as(f32, 40) else 0)), ts);
            if (r.fresh) gui.newTag(c);
        }
        if (r.evidence.len > 0) {
            const es: ui.TextStyle = .{ .size = 11, .mono = true, .color = th.sevColor(iss.sev) };
            ui.text(c, th.fit(c, r.evidence, es, room), es);
        }
        var path = ui.div(c).row().clip();
        defer path.end();
        if (r.pre.len > 0) th.mono(c, r.pre, 10.5, th.bone4);
        ui.text(c, r.root, .{ .size = 10.5, .mono = true, .weight = .semibold, .color = th.bone2 });
        if (r.post.len > 0) th.mono(c, r.post, 10.5, th.bone4);
    }
    {
        var sc = ui.div(c).row().w(92).justifyEnd();
        defer sc.end();
        th.mono(c, sinceText(s, c, r), 10.5, th.bone4);
    }
    var acts = ui.div(c).row().gap(6).itemsCenter();
    defer acts.end();
    if (r.logs_node != null and s.plugins.signozReady()) if (gui.small(c, "Logs", false)) openLogs(s, c, g, r.logs_node.?);
    if (gui.small(c, "Copy", false)) copyIssue(s, c, g, iss);
    if (gui.small(c, "Trace →", true)) s.traceIssue(iss.id);
}

fn sinceText(s: *app.State, c: *ui.Context, r: Row) []const u8 {
    var buf: [32]u8 = undefined;
    const age = gsync.ago(&buf, s.nowMs() - r.first_ms);
    // Present when the first snapshot arrived: it began earlier than we know.
    if (r.early) return if (s.nowMs() - r.first_ms < 60_000) "at launch" else c.print("for {s}+", .{age});
    return c.print("since {s}", .{age});
}

fn openDrawer(id: []const u8) void {
    const n = @min(id.len, drawer_buf.len);
    @memcpy(drawer_buf[0..n], id[0..n]);
    drawer_len = n;
}

fn openLogs(s: *app.State, c: *ui.Context, g: *topology.Graph, ni: u32) void {
    const base = plugins.baseUrl(s.plugins.signoz_url.slice()) orelse return;
    const n = &g.nodes[ni];
    const f = (plugins.logFilter(c.alloc(), n.id, n.kind.label()) catch null) orelse return;
    if (plugins.explorerUrl(c.alloc(), base, .logs, f)) |url| plugin_jobs.openUrl(s, url) else |_| {}
}

fn copyIssue(s: *app.State, c: *ui.Context, g: *topology.Graph, iss: *const topology.Issue) void {
    var out: std.Io.Writer.Allocating = .init(c.alloc());
    copy_text.issue(&out.writer, g, iss, s.kube.context()) catch return;
    s.copyText(c, out.written(), "the problem");
}

fn copyAll(s: *app.State, c: *ui.Context) void {
    const g = s.fullGraph() orelse return;
    var out: std.Io.Writer.Allocating = .init(c.alloc());
    out.writer.print("## {s}: {d} problems ({d} failing, {d} degraded)\n\n", .{ s.kube.context(), n_fail + n_warn, n_fail, n_warn }) catch return;
    for (rows.items) |r| {
        copy_text.issue(&out.writer, g, &g.issues[r.issue], s.kube.context()) catch return;
        out.writer.writeAll("\n") catch return;
    }
    s.copyText(c, out.written(), "all problems");
}

fn allClear(s: *app.State, c: *ui.Context) void {
    th.h2(c, "Nothing needs you");
    var l = gui.list(c);
    defer l.end();
    var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().bg(th.ink0);
    defer row.end();
    gui.sevPill(c, .ok, "Nominal");
    var t = ui.div(c).column().grow().gap(4);
    defer t.end();
    ui.text(c, c.print("Every evidence-backed link in {s} is nominal.", .{s.kube.context()}), .{ .size = 13, .color = th.bone });
    if (s.glance.tracker.cleared()) |cl| {
        var buf: [32]u8 = undefined;
        th.mono(c, c.print("Last problem: {s} · cleared {s} ago", .{ th.fit(c, cl.title, .{ .size = 11, .mono = true }, 520), gsync.ago(&buf, s.nowMs() - cl.at_ms) }), 11, th.bone3);
    }
}

/// Pinned objects of this context: shown under the problems, or under the all-clear.
fn watching(s: *app.State, c: *ui.Context) void {
    const g = s.glance;
    var any = false;
    for (g.pins.items) |p| if (std.mem.eql(u8, p.ctx, g.context())) {
        any = true;
    };
    if (!any) return;
    th.h2(c, "Watching · pinned objects");
    var l = gui.list(c);
    defer l.end();
    const graph = s.fullGraph();
    var unpin: ?[]const u8 = null;
    for (g.pins.items) |p| {
        if (!std.mem.eql(u8, p.ctx, g.context())) continue;
        var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().bg(th.ink0);
        defer row.end();
        const node = if (graph) |gr| (if (gr.find(p.id)) |ni| &gr.nodes[ni] else null) else null;
        if (node) |n| {
            gui.sevPill(c, n.sev, if (n.sev == .ok) (if (isRollout(n)) "Rolling out" else "Nominal") else n.sev.label());
            var t = ui.div(c).column().grow().gap(4).clip();
            ui.text(c, c.print("{s} {s}", .{ n.kindLabel(), n.title }), .{ .size = 13, .color = th.bone });
            if (n.sub.len > 0) th.mono(c, n.sub, 11, th.bone3);
            t.end();
        } else {
            gui.sevPill(c, .unk, "Not found");
            var t = ui.div(c).column().grow().gap(4);
            ui.text(c, glance.objectName(p.id), .{ .size = 13, .color = th.bone });
            th.mono(c, "Not on the chain now: it may be gone, or outside the namespaces in scope.", 11, th.bone3);
            t.end();
        }
        var acts = ui.div(c).row().gap(6).itemsCenter();
        defer acts.end();
        if (gui.small(c, "Unpin", false)) unpin = p.id;
        if (node != null and gui.small(c, "Trace →", true)) cm.traceTo(s, p.id);
    }
    if (unpin) |id| {
        var copy: [200]u8 = undefined;
        const n = @min(id.len, copy.len);
        @memcpy(copy[0..n], id[0..n]);
        s.glance.togglePin(copy[0..n]);
    }
}

fn isRollout(n: *const topology.Node) bool {
    return std.mem.indexOf(u8, n.sub, "rolling") != null or std.mem.indexOf(u8, n.sub, "Rolling") != null;
}

// ---------------------------------------------------------------- the drawer

pub fn drawer(s: *app.State, c: *ui.Context) void {
    if (drawer_len == 0) return;
    const g = s.fullGraph() orelse return closeDrawer();
    const id = drawer_buf[0..drawer_len];
    var iss: ?*const topology.Issue = null;
    for (g.issues) |*x| if (std.mem.eql(u8, x.id, id)) {
        iss = x;
    };
    const is = iss orelse return closeDrawer();
    const w: f32 = 440;
    const top: f32 = 45;
    var d = ui.div(c).absolute().offset(c.size.w - w, top).size(w, @max(200, c.size.h - top)).column().bg(th.ink1).border(th.rule2).shadowLg();
    defer d.end();
    _ = d.interaction();
    {
        var head = ui.div(c).row().wFull().px(18).py(14).itemsCenter().justifyBetween().border(th.rule);
        defer head.end();
        var buf: [32]u8 = undefined;
        const entry = s.glance.tracker.get(is.id);
        const age = if (entry) |e| gsync.ago(&buf, s.nowMs() - e.first_ms) else "";
        const early = if (entry) |e| e.early else false;
        const since_text = if (age.len == 0) "" else if (early) (if (s.nowMs() - entry.?.first_ms < 60_000) " · seen at launch" else c.print(" · for {s}+", .{age})) else c.print(" · since {s}", .{age});
        th.label(c, c.print("{s} {s}{s}", .{ if (is.sev == .crit) "■" else "▲", is.sev.label(), since_text }), th.sevColor(is.sev));
        var close = ui.div(c).row().gap(6).itemsCenter().control();
        defer close.end();
        if (close.clicked()) closeDrawer();
        gui.kbd(c, "esc");
    }
    {
        var body = ui.div(c).column().wFull().grow().gap(14).p(18).scrollY();
        defer body.end();
        ui.text(c, th.upper(c, is.title), .{ .size = 22, .weight = .bold, .family = th.num_family, .color = th.bone, .wrap = true });
        if (is.impact.len > 0) ui.text(c, is.impact, .{ .size = 13, .color = th.bone2, .wrap = true });
        if (is.next.len > 0) ui.text(c, is.next, .{ .size = 12, .color = th.bone3, .wrap = true });
        if (is.root < g.nodes.len) {
            const n = &g.nodes[is.root];
            if (n.facts.len > 0) {
                var facts = ui.div(c).column().wFull().gap(6);
                defer facts.end();
                for (n.facts[0..@min(n.facts.len, 10)]) |f| gui.kv(c, f.k, f.v, th.bone2);
            }
        }
        if (is.detail.len > 0) {
            th.label(c, "What Kubernetes or AWS says", th.bone4);
            var box = ui.div(c).column().wFull().gap(4).px(10).py(8).bg(th.ink0).border(th.rule);
            defer box.end();
            var lines = std.mem.splitScalar(u8, is.detail, '\n');
            while (lines.next()) |l| ui.text(c, l, .{ .size = 11, .mono = true, .color = th.bone2, .wrap = true });
        }
        signoz(s, c, g, is);
        if (is.cmds.len > 0) {
            th.label(c, "Commands", th.bone4);
            for (is.cmds[0..@min(is.cmds.len, 4)]) |cmd| {
                var clip = ui.div(c).wFull().clip();
                defer clip.end();
                cm.copyCmd(s, c, cmd);
            }
        }
    }
    var foot = ui.div(c).row().wFull().gap(8).px(18).py(12).itemsCenter().border(th.rule);
    defer foot.end();
    if (gui.small(c, "Copy", false)) copyIssue(s, c, g, is);
    if (s.plugins.slackReady() and gui.small(c, "Slack", false)) {
        var out: std.Io.Writer.Allocating = .init(c.alloc());
        if (copy_text.issue(&out.writer, g, is, s.kube.context())) |_| plugin_jobs.sendSlack(s, out.written()) else |_| {}
    }
    const root_id = if (is.root < g.nodes.len) g.nodes[is.root].id else "";
    if (gui.small(c, if (s.glance.pinned(root_id)) "Unpin" else "Pin", false)) s.glance.togglePin(root_id);
    var sp = ui.div(c).grow();
    sp.end();
    if (gui.small(c, "Trace →", true)) {
        s.traceIssue(is.id);
        closeDrawer();
    }
}

fn signoz(s: *app.State, c: *ui.Context, g: *topology.Graph, is: *const topology.Issue) void {
    if (!s.plugins.signozReady()) return;
    var node: ?u32 = null;
    for (is.path) |ni| if (ni < g.nodes.len and logsFilterOk(c.alloc(), &g.nodes[ni])) {
        if (node == null or ni == is.root) node = ni;
    };
    const ni = node orelse return;
    const n = &g.nodes[ni];
    const f = (plugins.logFilter(c.alloc(), n.id, n.kind.label()) catch null) orelse return;
    th.label(c, "Error logs · SigNoz · last 15 min", th.bone4);
    if (s.plug.count_for.len > 0 and std.mem.eql(u8, s.plug.count_for.slice(), n.id)) {
        if (s.plug.busy == .signoz_count) th.mono(c, "Counting error logs…", 11, th.bone3) else if (s.plug.count) |k| {
            var r = ui.div(c).row().gap(10).itemsEnd();
            defer r.end();
            ui.text(c, c.print("{d}", .{k}), .{ .size = 30, .weight = .bold, .family = th.num_family, .color = if (k > 0) th.crit else th.bone2 });
            th.mono(c, "error logs", 11, th.bone3);
        }
    }
    var r = ui.div(c).row().gap(6);
    defer r.end();
    if (gui.small(c, "Logs →", false)) openLogs(s, c, g, ni);
    if (s.plugins.signozCanCount() and gui.small(c, "Count errors", false)) plugin_jobs.countErrors(s, n.id, f);
}

/// Appends a hop (with its repeat count) to a path text.
fn flushHop(a: std.mem.Allocator, dst: *std.ArrayList(u8), text: []const u8, run: u32) void {
    if (run == 0) return;
    if (dst.items.len > 0) dst.appendSlice(a, " › ") catch {};
    if (run > 1) dst.print(a, "{s} ×{d}", .{ text, run }) catch {} else dst.appendSlice(a, text) catch {};
}
