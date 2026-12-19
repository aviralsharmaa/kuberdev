//! 05 Dashboards: dashboards an agent wrote into the watched folder (dashboards/state.zig), drawn
//! from SigNoz data. The page, the rail entries, the empty state and the Settings card live here;
//! the widgets are in dash_widgets.zig and the dialogs in dash_dialogs.zig.
const std = @import("std");
const places = @import("../places.zig");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const plugin_jobs = @import("../plugin_jobs.zig");
const ds = @import("../dashboards/state.zig");
const schema = @import("../dashboards/schema.zig");
const store = @import("../dashboards/store.zig");
const prompt = @import("../dashboards/prompt.zig");
const cm = @import("common.zig");
const settings = @import("settings.zig");
const widgets = @import("dash_widgets.zig");
const dialogs = @import("dash_dialogs.zig");

const row_unit: f32 = 90;
const empty_run: ds.Run = .{};

/// The namespace the panels are asked about: the one picked at the top, or none.
fn scopeNamespace(s: *const app.State) []const u8 {
    return s.namespace();
}

pub fn env(s: *app.State, visible: bool) ds.Env {
    return .{
        .io = s.io,
        .cfg = &s.plugins,
        .namespace = scopeNamespace(s),
        .context = s.kube.context(),
        .now_ms = s.nowMs(),
        .ephemeral = s.ephemeral,
        .visible = visible,
    };
}

/// Once a frame, from the rail: reads what the watcher saw, takes answers, starts requests.
pub fn pump(s: *app.State) void {
    const visible = s.route == .dashboards and !s.setup.open;
    const e = env(s, visible);
    ds.pump(&s.dash, e);
    startupChoices(s);
    followSelection(s);
    ds.schedule(&s.dash, e);
}

/// KUBERDEV_DASH=<name> picks a dashboard and KUBERDEV_DASH_OPEN=ask|review|panel|widgets opens
/// a dialog or the widget page: for screenshots and reviews, read once the folder is read.
fn startupChoices(s: *app.State) void {
    const d = &s.dash;
    if (d.env_done or d.snapshot() == null) return;
    d.env_done = true;
    if (std.c.getenv("KUBERDEV_DASH")) |n| d.setSelected(std.mem.span(n));
    if (std.c.getenv("KUBERDEV_DASH_RANGE")) |r| if (schema.Range.parse(std.mem.span(r))) |v| {
        d.range = v;
        d.taken_len = 0;
        d.setSelected(d.selected());
        d.taken_from = d.sel;
        d.taken_len = d.sel_len;
    };
    if (std.c.getenv("KUBERDEV_DASH_OPEN")) |o| {
        const v = std.mem.span(o);
        if (std.mem.eql(u8, v, "ask")) d.dialog = .ask;
        if (std.mem.eql(u8, v, "review")) d.dialog = .review;
        if (std.mem.eql(u8, v, "widgets")) d.page = .widgets;
        if (std.mem.startsWith(u8, v, "panel")) {
            d.dialog = .panel;
            d.panel_idx = std.fmt.parseInt(usize, if (v.len > 6) v[6..] else "0", 10) catch 0;
        }
    }
}

pub const Cur = struct { entry: *const store.Entry, rt: *ds.Rt };

/// The dashboard shown: the picked one, else the first that is on.
pub fn current(s: *app.State) ?Cur {
    const d = &s.dash;
    const sn = d.snapshot() orelse return null;
    var pick: ?*const store.Entry = sn.find(d.selected());
    if (pick) |p| if (d.decisions.find(p.name)) |x| if (x.status == .disabled) {
        pick = null;
    };
    if (pick == null) for (sn.entries) |*e| {
        if (d.review(e) == .disabled) continue;
        pick = e;
        break;
    };
    const e = pick orelse return null;
    const rt = d.rtOf(e.name) orelse return null;
    return .{ .entry = e, .rt = rt };
}

/// A new selection starts from the dashboard's own range and refresh.
fn followSelection(s: *app.State) void {
    const d = &s.dash;
    const cur = current(s) orelse return;
    if (std.mem.eql(u8, d.taken_from[0..d.taken_len], cur.entry.name)) return;
    const n = @min(cur.entry.name.len, d.taken_from.len);
    @memcpy(d.taken_from[0..n], cur.entry.name[0..n]);
    d.taken_len = n;
    d.setZoom(0, 0);
    if (cur.entry.parsed == .ok) {
        d.range = cur.entry.parsed.ok.range;
        d.refresh = cur.entry.parsed.ok.refresh;
    }
}

// ---------------------------------------------------------------- the rail

pub const widgets_index: usize = 1000;

pub const RailItem = struct { label: []const u8, count: ?usize, sev: topology.Sev, on: bool, index: usize };

pub fn needsLook(s: *app.State) bool {
    const sn = s.dash.snapshot() orelse return false;
    for (sn.entries) |*e| switch (s.dash.review(e)) {
        .new, .changed => return true,
        else => {},
    };
    return false;
}

pub fn railItems(s: *app.State, c: *ui.Context) []const RailItem {
    const d = &s.dash;
    const sn = d.snapshot() orelse return &.{};
    var out: std.ArrayList(RailItem) = .empty;
    const cur = current(s);
    for (sn.entries, 0..) |*e, i| {
        if (d.review(e) == .disabled) continue;
        const title = if (e.parsed == .ok) e.parsed.ok.title else e.name;
        const bad = e.parsed == .err;
        out.append(c.alloc(), .{
            .label = title,
            .count = if (e.parsed == .ok) e.parsed.ok.panels.len else null,
            .sev = if (bad) .crit else .ok,
            .on = s.route == .dashboards and d.page == .dashboard and cur != null and cur.?.entry == e,
            .index = i,
        }) catch {};
    }
    out.append(c.alloc(), .{ .label = "Widgets", .count = null, .sev = .ok, .on = s.route == .dashboards and d.page == .widgets, .index = widgets_index }) catch {};
    return out.items;
}

pub fn openItem(s: *app.State, index: usize) void {
    const d = &s.dash;
    s.go(.dashboards);
    if (index == widgets_index) {
        d.page = .widgets;
        return;
    }
    d.page = .dashboard;
    if (d.snapshot()) |sn| if (index < sn.entries.len) d.setSelected(sn.entries[index].name);
}

// ---------------------------------------------------------------- the page

pub fn draw(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    // A tooltip left by an earlier build points into that build's memory: forget it.
    widgets.dropTip();
    const pg = cm.page(c);
    if (d.page == .widgets) {
        widgetPage(s, c, pg.w);
        dialogs.draw(s, c);
        return;
    }
    const sn = d.snapshot();
    const cur = current(s);
    const title = if (cur) |k| (if (k.entry.parsed == .ok) k.entry.parsed.ok.title else k.entry.name) else "Dashboards";
    const sub = subtitle(s, c, cur);
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "05 / ", if (cur != null) "Dashboards" else "Dashboards", title, sub, pg.w - 520);
        var act = cm.actions(c);
        defer act.end();
        if (cur != null and cur.?.entry.parsed == .ok) {
            if (d.zoomed()) zoomChip(s, c);
            pickers(s, c);
        }
        if (th.button(c, "Reload", false)) d.reload();
        if (th.button(c, "Ask Claude…", cur == null)) d.dialog = .ask;
    }
    if (sn == null) {
        cm.empty(c, "Reading the dashboards folder…");
        dialogs.draw(s, c);
        return;
    }
    if (cur == null) {
        emptyState(s, c, pg.w);
        brokenFiles(s, c, null);
        dialogs.draw(s, c);
        return;
    }
    reviewBanner(s, c, cur.?);
    switch (cur.?.entry.parsed) {
        .err => |er| fileError(c, cur.?.entry.name, er),
        .ok => |dash| grid(s, c, cur.?, dash, pg.w),
    }
    brokenFiles(s, c, cur.?.entry);
    dialogs.draw(s, c);
}

fn subtitle(s: *app.State, c: *ui.Context, cur: ?Cur) []const u8 {
    const k = cur orelse return c.print("the folder is watched · {s}", .{s.dash.folder()});
    if (k.entry.parsed == .err) return c.print("{s}{s} · cannot be read", .{ k.entry.name, schema.file_suffix });
    const dash = k.entry.parsed.ok;
    var bad: usize = 0;
    for (dash.panels) |p| {
        if (p.problem != null) bad += 1;
    }
    for (k.rt.runs, 0..) |r, i| {
        if (i < dash.panels.len and dash.panels[i].problem == null and r.latest != null and !r.latest.?.drawable()) bad += 1;
    }
    const where = if (s.namespace().len == 0) "all namespaces" else c.print("ns/{s}", .{s.namespace()});
    const flow = if (s.dash.inFlight() > 0) c.print(" · {d} loading", .{s.dash.inFlight()}) else "";
    if (bad > 0) return c.print("{s}.dashboard.json · {d} panels · {d} need attention · {s}{s}", .{ k.entry.name, dash.panels.len, bad, where, flow });
    return c.print("{s}.dashboard.json · {d} panels · {s}{s}", .{ k.entry.name, dash.panels.len, where, flow });
}

/// The zoomed span a drag on a chart picked, and the way back to the range.
fn zoomChip(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    var from: [48]u8 = undefined;
    var to: [48]u8 = undefined;
    const lt = @import("../dashboards/localtime.zig");
    var box = ui.div(c).row().h(30).px(10).gap(8).itemsCenter().bg(th.sig.alpha(0.1)).border(th.sig.alpha(0.5));
    defer box.end();
    th.label(c, "Zoomed", th.sig);
    th.mono(c, c.print("{s} → {s}", .{ lt.format(&from, @floatFromInt(d.zoom_from)), lt.format(&to, @floatFromInt(d.zoom_to)) }), 10.5, th.bone2);
    if (th.toggle(c, "Reset zoom", false)) d.setZoom(0, 0);
}

fn pickers(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    var ri: usize = @backingInt(d.range);
    var names: [schema.Range.all.len][]const u8 = undefined;
    for (schema.Range.all, 0..) |r, i| names[i] = r.label();
    {
        var box = ui.div(c).row().h(30).pl(10).gap(8).itemsCenter().bg(th.ink1).border(th.rule2);
        defer box.end();
        th.label(c, "Last", th.bone3);
        if (ui.select(c, &ri, &names, &d.range_select, .{ .width = .{ .px = 84 }, .label = "Time range" }).changed) {
            d.range = @fromBackingInt(@intCast(ri));
            d.setZoom(0, 0);
        }
    }
    var fi: usize = @backingInt(d.refresh);
    var rn: [schema.Refresh.all.len][]const u8 = undefined;
    for (schema.Refresh.all, 0..) |r, i| rn[i] = r.label();
    var box = ui.div(c).row().h(30).pl(10).gap(8).itemsCenter().bg(th.ink1).border(th.rule2);
    defer box.end();
    th.label(c, "↻", th.bone3);
    if (ui.select(c, &fi, &rn, &d.refresh_select, .{ .width = .{ .px = 78 }, .label = "Refresh" }).changed) d.refresh = @fromBackingInt(@intCast(fi));
}

/// "A new file": shown above a dashboard until Keep or Disable.
fn reviewBanner(s: *app.State, c: *ui.Context, cur: Cur) void {
    const r = s.dash.review(cur.entry);
    if (r != .new and r != .changed) return;
    var box = ui.div(c).row().wFull().gap(10).px(12).py(8).bg(th.ink1).border(th.rule2).itemsCenter();
    defer box.end();
    var edge = ui.div(c).size(2, 14).bg(th.sig);
    edge.end();
    th.label(c, if (r == .new) "New file" else "File changed", th.sig);
    var t = ui.div(c).grow();
    ui.text(c, if (r == .new) "An agent or you wrote this dashboard. It is shown as it is: look at it, then keep it or turn it off." else "This dashboard changed since you last looked at it.", .{ .size = 12, .color = th.bone2, .wrap = true });
    t.end();
    if (th.button(c, "Review", true)) {
        s.dash.dialog = .review;
        const n = @min(cur.entry.name.len, s.dash.review_name.len);
        @memcpy(s.dash.review_name[0..n], cur.entry.name[0..n]);
        s.dash.review_len = n;
        s.dash.review_panel = 0;
    }
}

fn fileError(c: *ui.Context, name: []const u8, er: schema.FileError) void {
    var box = ui.div(c).column().wFull().gap(10).p(18).border(th.crit.alpha(0.5)).bg(th.ink1);
    defer box.end();
    th.label(c, "This file cannot be read", th.crit);
    ui.text(c, c.print("{s}{s}", .{ name, schema.file_suffix }), .{ .size = 12, .mono = true, .color = th.bone2 });
    ui.text(c, if (er.line > 0) c.print("{s} (line {d}, column {d})", .{ er.msg, er.line, er.col }) else er.msg, .{ .size = 12.5, .color = th.crit, .wrap = true });
    ui.text(c, "Nothing is drawn from it. Fix the file (or ask the agent to) and save: Kuberdev reads it again by itself.", .{ .size = 11.5, .color = th.bone3, .wrap = true });
}

/// The other files that cannot be read, in a line each, under the page.
fn brokenFiles(s: *app.State, c: *ui.Context, shown: ?*const store.Entry) void {
    const sn = s.dash.snapshot() orelse return;
    var any = false;
    for (sn.entries) |*e| {
        if (e.parsed != .err or e == shown) continue;
        if (s.dash.review(e) == .disabled) continue;
        if (!any) th.h2(c, "Files that cannot be read");
        any = true;
        var row = ui.div(c).row().wFull().gap(12).py(6).itemsCenter();
        defer row.end();
        th.mono(c, c.print("{s}{s}", .{ e.name, schema.file_suffix }), 11.5, th.bone2);
        ui.text(c, c.print("{s}{s}", .{ e.parsed.err.msg, if (e.parsed.err.line > 0) c.print(" · line {d}", .{e.parsed.err.line}) else "" }), .{ .size = 11.5, .color = th.crit, .mono = true });
    }
}

// ---------------------------------------------------------------- the grid

fn grid(s: *app.State, c: *ui.Context, cur: Cur, dash: schema.Dashboard, page_w: f32) void {
    if (dash.description.len > 0) {
        var d = ui.div(c).pb(12);
        defer d.end();
        ui.text(c, dash.description, .{ .size = 12, .color = th.bone3, .wrap = true });
    }
    // Rows: panels that start on the same y, left to right.
    var done: usize = 0;
    var y: i32 = -1;
    var order: std.ArrayList(usize) = .empty;
    for (dash.panels, 0..) |_, i| order.append(c.alloc(), i) catch return;
    std.mem.sort(usize, order.items, dash.panels, struct {
        fn lt(ps: []const schema.Panel, a: usize, b: usize) bool {
            if (ps[a].grid.y != ps[b].grid.y) return ps[a].grid.y < ps[b].grid.y;
            return ps[a].grid.x < ps[b].grid.x;
        }
    }.lt);
    const total_w = page_w - 2;
    while (done < order.items.len) {
        const first = dash.panels[order.items[done]];
        y = first.grid.y;
        var end = done;
        while (end < order.items.len and dash.panels[order.items[end]].grid.y == y) end += 1;
        const h = @as(f32, @floatFromInt(first.grid.h)) * row_unit + @as(f32, @floatFromInt(first.grid.h - 1)) * 0;
        var row = ui.div(c).row().wFull().gap(1).px(1).pt(if (done == 0) 1 else 0).pb(1).bg(th.rule);
        defer row.end();
        var col: f32 = 0;
        for (order.items[done..end]) |pi| {
            const p = dash.panels[pi];
            const x: f32 = @floatFromInt(p.grid.x);
            if (x > col) {
                var gap = ui.div(c).w(cellW(total_w, x - col)).h(h).bg(th.ink0);
                gap.end();
            }
            panelCell(s, c, cur, pi, cellW(total_w, @floatFromInt(p.grid.w)), h);
            col = x + @as(f32, @floatFromInt(p.grid.w));
        }
        done = end;
    }
}

/// Whether the panel `cell` is within a screen's height of the window, by where it was last laid
/// out (a cell not laid out yet counts as near).
fn nearScreen(c: *ui.Context, cell: ui.Div) bool {
    const r = c.rects.get(c.node(cell.index).id) orelse return true;
    return r.y + r.h > -c.size.h * 0.25 and r.y < c.size.h * 1.25;
}

/// The tooltip a widget asked for, inside the panel `cell` (its box from the last layout).
fn drawTip(c: *ui.Context, cell: ui.Div) void {
    const id = c.node(cell.index).id;
    const r = c.rects.get(id) orelse {
        widgets.tip = null;
        return;
    };
    widgets.drawTip(c, r);
}

/// The width of `cols` of the 12 columns of `total` points, one hairline between cells.
fn cellW(total: f32, cols: f32) f32 {
    return @floor(total * cols / 12) - 1;
}

fn panelCell(s: *app.State, c: *ui.Context, cur: Cur, idx: usize, w: f32, h: f32) void {
    const dash = cur.entry.parsed.ok;
    const p = dash.panels[idx];
    const run: *const ds.Run = if (idx < cur.rt.runs.len) &cur.rt.runs[idx] else &empty_run;
    var cell = ui.div(c).column().w(w).h(h).px(14).py(12).bg(th.ink0).clip();
    defer cell.end();
    const inner_w = w - 28;
    {
        var head = ui.div(c).row().wFull().justifyBetween().itemsCenter().pb(8);
        defer head.end();
        const st: ui.TextStyle = .{ .size = 10, .weight = .semibold, .mono = true, .color = th.bone2 };
        ui.text(c, th.fit(c, th.upper(c, p.title), st, inner_w - 34), st);
        var more = ui.div(c).row().px(6).h(18).itemsCenter().control().hover(th.ink2);
        defer more.end();
        th.mono(c, "⋯", 13, th.bone4);
        if (more.clicked()) {
            s.dash.dialog = .panel;
            s.dash.panel_idx = idx;
            s.dash.panel_tab = .transform;
            dialogs.openPanel(s, cur);
        }
    }
    const body_h = h - 24 - 26;
    // A panel far off screen draws nothing: every chart is a picture in one shared atlas of
    // 2048 x 2048 pixels, and a page of twenty of them would overflow it (the pictures then
    // overwrite each other). The cell keeps its size, so scrolling is unchanged.
    if (!nearScreen(c, cell)) return;
    widgets.cur = .{ .st = &s.dash, .idx = idx, .title = p.title };
    defer widgets.cur = null;
    defer drawTip(c, cell);
    if (p.problem) |why| {
        note(c, th.crit, "Panel", why, inner_w);
        return;
    }
    if (p.widget.kind == .text) {
        widgets.draw(c, p.widget, .{}, inner_w, body_h);
        return;
    }
    const r = run.latest orelse {
        th.mono(c, if (run.status == .loading) "⟳ loading" else "waiting", 11, th.bone4);
        return;
    };
    const loading = run.status == .loading;
    if (r.drawable()) {
        if (r.kind == .empty) {
            note(c, th.bone4, "No data", c.print("the query matched nothing in the last {s}{s}", .{ s.dash.range.label(), if (s.namespace().len > 0) c.print(" in ns/{s}. Try all namespaces.", .{s.namespace()}) else "" }), inner_w);
            return;
        }
        var body = ui.div(c).column().wFull().h(body_h).clip().opacity(if (loading) 0.45 else 1);
        defer body.end();
        widgets.draw(c, p.widget, r.table, inner_w, body_h - (if (loading) @as(f32, 18) else @as(f32, 0)));
        if (loading) th.mono(c, "⟳ loading", 11, th.bone4);
        return;
    }
    failure(s, c, cur, idx, p, run, r, inner_w, body_h);
}

fn failure(s: *app.State, c: *ui.Context, cur: Cur, idx: usize, p: schema.Panel, run: *const ds.Run, r: *const ds.Result, w: f32, h: f32) void {
    const tag: []const u8 = switch (r.kind) {
        .step => c.print("Step {d} · {s}", .{ r.fail.step, r.fail.op }),
        .key => c.print("{d}", .{r.http}),
        .slow => "Slow",
        .net => "Offline",
        .said => "SigNoz",
        .widget => "Widget",
        .query => "Query",
        .setup => "Not set up",
        else => "Error",
    };
    const warn_only = (r.kind == .slow or r.kind == .net) and run.good != null;
    note(c, if (warn_only) th.warn else th.crit, tag, r.msg, w);
    var hint = ui.div(c).pt(8).wFull();
    switch (r.kind) {
        .step => ui.text(c, "Nothing is drawn until the step works. Fix the file or ask the agent to.", .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true }),
        .key => ui.text(c, "Every panel on this SigNoz stopped. Update the key in Settings · Plugins.", .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true }),
        .slow, .net => if (run.good) |g| ui.text(c, c.print("Showing the last good answer, from {d} s ago.", .{@max(0, @divTrunc(s.nowMs() - g.at_ms, 1000))}), .{ .size = 10.5, .mono = true, .color = th.bone4 }),
        else => {},
    }
    hint.end();
    if (warn_only) if (run.good) |g| if (g.kind == .ok) {
        var dim = ui.div(c).column().wFull().h(@max(40, h - 90)).clip().opacity(0.5).pt(6);
        defer dim.end();
        widgets.draw(c, p.widget, g.table, w, @max(40, h - 96));
    };
    var sp = ui.div(c).grow();
    sp.end();
    var acts = ui.div(c).row().gap(6).wFull();
    defer acts.end();
    switch (r.kind) {
        .key, .setup => if (th.toggle(c, "Open Settings · Plugins", false)) s.openSettings(.plugins),
        else => {
            if (th.toggle(c, "Details", false)) {
                s.dash.dialog = .panel;
                s.dash.panel_idx = idx;
                s.dash.panel_tab = .transform;
                dialogs.openPanel(s, cur);
            }
            if (th.toggle(c, "Copy for agent", false)) dialogs.copyFix(s, c, cur, idx);
            if (r.kind == .slow or r.kind == .net) if (th.toggle(c, "Retry", false)) s.dash.refreshPanel(cur.entry.name, idx);
        },
    }
}

/// A note with a colored edge: the panel's state in words.
pub fn note(c: *ui.Context, color: ui.Color, tag: []const u8, text: []const u8, w: f32) void {
    var box = ui.div(c).row().w(w).gap(10).px(10).py(8).bg(th.ink1).border(color.alpha(0.4));
    defer box.end();
    var edge = ui.div(c).size(2, 14).bg(color);
    edge.end();
    ui.text(c, th.upper(c, tag), .{ .size = 10, .weight = .semibold, .mono = true, .color = color });
    var t = ui.div(c).grow();
    defer t.end();
    ui.text(c, text, .{ .size = 11.5, .color = th.bone2, .wrap = true });
}

// ---------------------------------------------------------------- empty state

fn emptyState(s: *app.State, c: *ui.Context, w: f32) void {
    const d = &s.dash;
    const ready = s.plugins.signozReady();
    {
        var box = ui.div(c).column().wFull().gap(10).p(26).border(th.rule2).bg(th.ink1);
        defer box.end();
        ui.text(c, if (ready) "MAKE A DASHBOARD OF YOUR OWN" else "CONNECT SIGNOZ FIRST", .{ .size = 30, .weight = .bold, .family = th.num_family, .color = th.bone });
        ui.text(c, if (ready)
            "Ask a coding agent for a dashboard. It writes a file into the folder below, using the SigNoz MCP server to find the data, and Kuberdev draws it as soon as the file is saved. Nothing to import. Panels use the time range and namespace you pick here."
        else
            "Dashboards read their data from SigNoz. Turn SigNoz on in Settings · Plugins, with its address and an API key, and come back. Kuberdev only reads: it never changes SigNoz or a cluster.", .{ .size = 13, .color = th.bone3, .wrap = true });
        th.mono(c, d.folder(), 11, th.bone2);
        var row = ui.div(c).row().gap(8).pt(6);
        defer row.end();
        if (ready) {
            if (th.button(c, "Ask Claude for a dashboard…", true)) d.dialog = .ask;
            if (th.button(c, "Open folder", false)) openFolder(s);
        } else {
            if (th.button(c, "Open Settings · Plugins", true)) s.openSettings(.plugins);
            if (th.button(c, "Open folder", false)) openFolder(s);
        }
    }
    th.h2(c, "Examples you can start from");
    const per: usize = if (w >= 900) 3 else 1;
    const cw = (w - 2 - @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
    var at: usize = 0;
    while (at < store.examples.len) : (at += per) {
        var row = ui.div(c).row().wFull().gap(1).px(1).pt(if (at == 0) 1 else 0).pb(1).bg(th.rule).itemsStretch();
        defer row.end();
        for (store.examples[at..@min(at + per, store.examples.len)], at..) |x, i| {
            var card = ui.div(c).column().w(cw).gap(8).p(14).bg(th.ink0);
            defer card.end();
            {
                var head = ui.div(c).row().wFull().justifyBetween().itemsCenter();
                defer head.end();
                const name = schema.nameOf(x.name).?;
                th.label(c, name, th.bone2);
                th.pill(c, .ok, "Built in");
            }
            ui.text(c, x.blurb, .{ .size = 12, .color = th.bone3, .wrap = true });
            if (th.toggle(c, "Add", false)) addExample(s, i);
        }
    }
}

fn addExample(s: *app.State, i: usize) void {
    const sh = s.dash.folder();
    if (sh.len == 0) return;
    const path = std.fmt.allocPrint(std.heap.smp_allocator, "{s}/{s}", .{ sh, store.examples[i].name }) catch return;
    defer std.heap.smp_allocator.free(path);
    if (s.ephemeral and std.c.getenv("KUBERDEV_DASHBOARDS") == null) return;
    std.Io.Dir.cwd().writeFile(s.io, .{ .sub_path = path, .data = store.examples[i].text }) catch {
        s.toast("Could not write the example into the folder");
        return;
    };
    s.dash.reload();
    s.toast("Added: the dashboard appears in a moment");
}

pub fn openFolder(s: *app.State) void {
    const p = s.dash.folder();
    if (p.len > 0) plugin_jobs.openUrl(s, p);
}

// ---------------------------------------------------------------- the widget page

fn widgetPage(s: *app.State, c: *ui.Context, w: f32) void {
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "05 / Dashboards / ", "Widgets", "Widgets", "11 built in · a dashboard can only combine these", w - 300);
        var act = cm.actions(c);
        defer act.end();
        if (th.button(c, "Copy widget list for agents", false)) {
            const text = prompt.widgetList(c.alloc()) catch return;
            c.clipboard.write(c.clipboard.ctx, text);
            s.toast("Copied the widget list");
        }
    }
    const per: usize = if (w >= 1000) 3 else if (w >= 640) 2 else 1;
    const cw = (w - 2 - @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
    const samples = @import("dash_samples.zig").all();
    var at: usize = 0;
    while (at < samples.len) : (at += per) {
        var row = ui.div(c).row().wFull().gap(1).px(1).pt(if (at == 0) 1 else 0).pb(1).bg(th.rule).itemsStretch();
        defer row.end();
        for (samples[at..@min(at + per, samples.len)]) |sm| {
            var card = ui.div(c).column().w(cw).h(196).gap(8).p(12).bg(th.ink0).clip();
            defer card.end();
            {
                var head = ui.div(c).row().wFull().justifyBetween().itemsCenter();
                defer head.end();
                th.label(c, @tagName(sm.widget.kind), th.bone2);
                th.pill(c, .ok, "Built in");
            }
            var demo = ui.div(c).column().wFull().h(110).clip();
            widgets.draw(c, sm.widget, sm.table, cw - 24, 110);
            demo.end();
            ui.text(c, sm.about, .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true });
        }
    }
}

// ---------------------------------------------------------------- Settings · Plugins

pub fn settingsCard(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    var box = settings.card(c, "Dashboards");
    defer box.end();
    {
        var r = settings.row(c, "Folder", if (d.folder().len > 0) d.folder() else "Not read yet.");
        defer r.end();
        if (th.toggle(c, "Open folder", false)) openFolder(s);
        if (th.toggle(c, "Copy path", false)) s.copy(c, d.folder());
        if (th.toggle(c, "Reload", false)) d.reload();
    }
    var shown: usize = 0;
    var bad: usize = 0;
    if (d.snapshot()) |sn| for (sn.entries) |*e| {
        if (e.parsed == .err) bad += 1 else shown += 1;
    };
    {
        var r = settings.row(c, "What it holds", c.print("{d} dashboard{s}{s}. An agent writes <name>{s} here and Kuberdev draws it by itself; AGENTS.md and DATA.md in the folder tell an agent how.", .{
            shown, if (shown == 1) "" else "s", if (bad > 0) c.print(" and {d} file{s} that cannot be read", .{ bad, if (bad == 1) "" else "s" }) else "", schema.file_suffix,
        }));
        r.end();
    }
    {
        var r = settings.row(c, "Limits", c.print("{d} KB a file · {d} panels · {d} steps a panel · refresh 15 s or slower · {d} requests at once", .{
            schema.limits.file_bytes / 1024, schema.limits.panels, schema.limits.steps, ds.max_in_flight,
        }));
        r.end();
    }
    {
        var r = settings.row(c, "What a dashboard can do", "Read from SigNoz through its query_range call, with the key from above. It cannot run code, change SigNoz or a cluster, or see the key. Runs code: no.");
        r.end();
    }
    if (d.snapshot()) |sn| for (sn.entries) |*e| {
        if (d.review(e) != .disabled) continue;
        var r = settings.row(c, e.name, "Turned off: not shown and never asked.");
        defer r.end();
        if (th.toggle(c, "Turn on", false)) ds.decide(d, s.io, s.ephemeral, e.name, e.hash, .keep);
    };
}
