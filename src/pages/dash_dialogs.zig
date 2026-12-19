//! The dashboards' dialogs: "Ask a coding agent" (the prompt to copy), the review of a file that
//! appeared or changed (Keep or Disable), and a panel's details (steps, widget, JSON).
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const plugin_jobs = @import("../plugin_jobs.zig");
const ds = @import("../dashboards/state.zig");
const schema = @import("../dashboards/schema.zig");
const store = @import("../dashboards/store.zig");
const prompt = @import("../dashboards/prompt.zig");
const widgets = @import("dash_widgets.zig");
const page = @import("dashboards.zig");
const detail = @import("dash_detail.zig");

const heap = std.heap.smp_allocator;

pub fn draw(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    if (d.dialog == .none) return;
    // The drawer is a sheet that closes itself on Escape or a press beside it.
    if (d.dialog != .detail and c.shortcut(.{ .key = ui.Shortcut.escape })) return close(d);
    switch (d.dialog) {
        .none => {},
        .ask => ask(s, c),
        .review => review(s, c),
        .panel => panel(s, c),
        .detail => detail.draw(s, c),
    }
}

fn close(d: *ds.State) void {
    d.dialog = .none;
    if (d.panel_json.len > 0) heap.free(d.panel_json);
    d.panel_json = &.{};
}

const Frame = struct {
    back: ui.Div,
    dlg: ui.Div,

    fn end(f: Frame) void {
        f.dlg.end();
        f.back.end();
    }
};

fn begin(s: *app.State, c: *ui.Context, w: f32, top: f32) Frame {
    var back = ui.div(c).absolute().wFull().hFull().column().itemsCenter().pt(top).bg(th.ink0.alpha(0.78));
    if (back.clicked()) close(&s.dash);
    var dlg = ui.div(c).column().w(w).bg(th.ink1).border(th.rule2).shadowLg();
    _ = dlg.interaction();
    return .{ .back = back, .dlg = dlg };
}

fn head(c: *ui.Context, title: []const u8, right: []const u8) void {
    var h = ui.div(c).row().wFull().px(18).py(11).itemsCenter().justifyBetween().border(th.rule);
    defer h.end();
    th.label(c, title, th.bone2);
    var k = ui.div(c).px(4).py(1).border(th.rule2);
    defer k.end();
    th.mono(c, if (right.len > 0) right else "esc", 10, th.bone4);
}

fn code(c: *ui.Context, text: []const u8, h: f32, w: f32) void {
    var box = ui.div(c).column().w(w).h(h).p(12).bg(th.ink0).border(th.rule2).scrollY();
    defer box.end();
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |l| : (n += 1) {
        if (n > 400) break;
        ui.text(c, if (l.len == 0) " " else l, .{ .size = 11, .mono = true, .color = th.bone2, .wrap = true });
    }
}

fn kv(c: *ui.Context, k: []const u8, v: []const u8, color: ui.Color) void {
    var row = ui.div(c).row().wFull().gap(14).py(2);
    defer row.end();
    var kd = ui.div(c).w(86);
    ui.text(c, k, .{ .size = 11, .mono = true, .color = th.bone4 });
    kd.end();
    ui.text(c, v, .{ .size = 11, .mono = true, .color = color, .wrap = true });
}

// ---------------------------------------------------------------- ask

fn ask(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    const f = begin(s, c, 820, 70);
    defer f.end();
    head(c, "Ask a coding agent for a dashboard", "");
    {
        var body = ui.div(c).column().wFull().px(18).py(16).gap(12);
        defer body.end();
        th.label(c, "1 · Say what you want", th.bone4);
        {
            var fld = ui.div(c).row().wFull().h(58).p(10).bg(th.ink0).border(th.sig);
            defer fld.end();
            _ = ui.textField(c, &d.ask_text, .{ .placeholder = "Error rate by service in payments over the selected range, as a bar chart, worst first, red above 20 a minute", .width = .fill, .bare = true, .size = 13 });
        }
        {
            var row = ui.div(c).row().gap(6).itemsCenter();
            defer row.end();
            th.label(c, "Widget", th.bone4);
            const picks = [_]struct { p: ds.Pick, t: []const u8 }{
                .{ .p = .any, .t = "Let the agent choose" }, .{ .p = .stat, .t = "Stat" },   .{ .p = .timeseries, .t = "Time series" },
                .{ .p = .bar, .t = "Bar" },                  .{ .p = .table, .t = "Table" }, .{ .p = .statusgrid, .t = "Status grid" },
            };
            for (picks) |pk| if (th.toggle(c, pk.t, d.ask_pick == pk.p)) {
                d.ask_pick = pk.p;
            };
        }
        th.label(c, "2 · Copy this prompt into Claude Code, or any coding agent that has the SigNoz MCP server", th.bone4);
        const text = prompt.ask(c.alloc(), d.folder(), d.ask_text.text(), if (d.ask_pick == .any) "" else @tagName(d.ask_pick)) catch "";
        code(c, text, 210, 784);
    }
    var foot = ui.div(c).row().wFull().px(18).py(12).gap(8).itemsCenter().border(th.rule);
    defer foot.end();
    {
        var t = ui.div(c).grow();
        defer t.end();
        ui.text(c, "The prompt carries the folder and where the rules are, never the API key. The agent writes the file; Kuberdev shows it.", .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true });
    }
    if (th.button(c, "Open folder", false)) page.openFolder(s);
    if (th.button(c, "Close", false)) close(d);
    if (th.button(c, "Copy prompt", true)) {
        const text = prompt.ask(c.alloc(), d.folder(), d.ask_text.text(), if (d.ask_pick == .any) "" else @tagName(d.ask_pick)) catch return;
        c.clipboard.write(c.clipboard.ctx, text);
        s.toast("Copied the prompt · paste it into your coding agent");
    }
}

// ---------------------------------------------------------------- review

fn panelResult(cur: page.Cur, idx: usize) ?*const ds.Result {
    if (idx >= cur.rt.runs.len) return null;
    return cur.rt.runs[idx].latest;
}

fn sevOfKind(k: ds.Kind) ui.Color {
    return switch (k) {
        .ok => th.sig,
        .empty => th.bone3,
        .slow, .net => th.warn,
        else => th.crit,
    };
}

fn review(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    const cur = page.current(s) orelse return close(d);
    if (cur.entry.parsed != .ok) return close(d);
    const dash = cur.entry.parsed.ok;
    const idx = @min(d.review_panel, dash.panels.len - 1);
    const p = dash.panels[idx];
    const res = panelResult(cur, idx);
    const f = begin(s, c, 1120, 36);
    defer f.end();
    {
        var h = ui.div(c).row().wFull().px(18).py(11).itemsCenter().justifyBetween().border(th.rule);
        defer h.end();
        var l = ui.div(c).row().gap(10).itemsCenter();
        th.label(c, if (d.review(cur.entry) == .changed) "Review a changed file" else "Review a new file", th.bone2);
        th.mono(c, c.print("{s}{s}", .{ cur.entry.name, schema.file_suffix }), 11, th.bone4);
        l.end();
        var k = ui.div(c).px(4).py(1).border(th.rule2);
        defer k.end();
        th.mono(c, "esc", 10, th.bone4);
    }
    var steps_n: usize = 0;
    for (dash.panels) |q| steps_n += q.steps.len;
    {
        var body = ui.div(c).row().wFull();
        defer body.end();
        {
            var left = ui.div(c).column().w(470).p(16).gap(10).border(th.rule);
            defer left.end();
            page.note(c, th.sig, "Valid", c.print("schema {s} · {d} panels · {d} transform steps", .{ schema.schema_id, dash.panels.len, steps_n }), 436);
            th.label(c, c.print("Panel · {s}", .{p.title}), th.bone4);
            if (p.problem) |why| page.note(c, th.crit, "Problem", why, 436) else if (res) |r| {
                const tag = if (r.http != 0) c.print("{d}", .{r.http}) else "…";
                const msg = switch (r.kind) {
                    .ok => c.print("SigNoz answered in {d} ms · {d} rows", .{ r.ms, r.table.rows.len }),
                    .empty => c.print("SigNoz answered in {d} ms · no rows", .{r.ms}),
                    else => r.msg,
                };
                page.note(c, sevOfKind(r.kind), tag, msg, 436);
            } else page.note(c, th.bone4, "…", "asking SigNoz", 436);
            th.label(c, "Transform · each step on that answer", th.bone4);
            if (res) |r| {
                for (r.traces, 0..) |t, i| step(c, i, t.op, t.arg, t.out, false, 436);
                if (r.kind == .step) step(c, r.traces.len, r.fail.op, "", c.print("✕ {s}", .{r.msg}), true, 436);
            }
            th.label(c, "Asks for", th.bone4);
            kv(c, "network", "SigNoz query_range only", th.bone2);
            kv(c, "refresh", if (dash.refresh == .off) "off" else c.print("{s} (minimum 15 s)", .{dash.refresh.label()}), th.bone2);
            kv(c, "runs code", "no", th.sig);
        }
        {
            var right = ui.div(c).column().grow().p(16).gap(10);
            defer right.end();
            {
                var row = ui.div(c).row().gap(6).itemsCenter();
                defer row.end();
                th.label(c, "Panel", th.bone4);
                for (dash.panels, 0..) |q, i| {
                    if (i >= 4) break;
                    if (th.toggle(c, th.fit(c, q.title, .{ .size = 9.5, .mono = true }, 90), i == idx)) d.review_panel = i;
                }
            }
            th.label(c, "Preview · real data", th.bone4);
            {
                var box = ui.div(c).column().wFull().h(250).p(12).border(th.rule2).bg(th.ink0).clip();
                defer box.end();
                th.label(c, p.title, th.bone2);
                var gap = ui.div(c).h(8);
                gap.end();
                if (res) |r| {
                    if (r.drawable() and r.kind == .ok) widgets.draw(c, p.widget, r.table, 440, 190) else if (p.widget.kind == .text) widgets.draw(c, p.widget, .{}, 440, 190) else th.mono(c, "nothing to draw yet", 11, th.bone4);
                }
            }
            th.label(c, "Raw file", th.bone4);
            code(c, rawPanel(c, p), 180, 560);
        }
    }
    var foot = ui.div(c).row().wFull().px(18).py(12).gap(8).justifyEnd().border(th.rule);
    defer foot.end();
    if (th.button(c, "Close", false)) close(d);
    if (th.button(c, "Disable", false)) {
        ds.decide(d, s.io, s.ephemeral, cur.entry.name, cur.entry.hash, .disabled);
        close(d);
    }
    if (th.button(c, "Keep", true)) {
        ds.decide(d, s.io, s.ephemeral, cur.entry.name, cur.entry.hash, .keep);
        close(d);
    }
}

fn rawPanel(c: *ui.Context, p: schema.Panel) []const u8 {
    return std.json.Stringify.valueAlloc(c.alloc(), p.json, .{ .whitespace = .indent_2 }) catch "";
}

fn step(c: *ui.Context, i: usize, op: []const u8, arg: []const u8, out: []const u8, failed: bool, w: f32) void {
    var row = ui.div(c).row().w(w).gap(10).py(6).border(if (failed) th.crit.alpha(0.5) else th.rule);
    defer row.end();
    th.mono(c, c.print("{d}", .{i + 1}), 10, th.bone4);
    var col = ui.div(c).column().grow().gap(2);
    defer col.end();
    {
        var l = ui.div(c).row().gap(8);
        defer l.end();
        th.mono(c, op, 11, th.sig);
        ui.text(c, th.fit(c, arg, .{ .size = 11, .mono = true }, w - 120), .{ .size = 11, .mono = true, .color = th.bone2 });
    }
    ui.text(c, th.fit(c, c.print("→ {s}", .{out}), .{ .size = 10.5, .mono = true }, w - 40), .{ .size = 10.5, .mono = true, .color = if (failed) th.crit else th.bone4 });
}

// ---------------------------------------------------------------- one panel

pub fn openPanel(s: *app.State, cur: page.Cur) void {
    const d = &s.dash;
    if (d.panel_json.len > 0) heap.free(d.panel_json);
    d.panel_json = &.{};
    if (cur.entry.parsed != .ok) return;
    const ps = cur.entry.parsed.ok.panels;
    if (d.panel_idx >= ps.len) return;
    d.panel_json = std.json.Stringify.valueAlloc(heap, ps[d.panel_idx].json, .{ .whitespace = .indent_2 }) catch &.{};
}

fn problemText(c: *ui.Context, p: schema.Panel, r: ?*const ds.Result) []const u8 {
    if (p.problem) |why| return why;
    const x = r orelse return "";
    if (x.drawable()) return "";
    return c.print("{s}{s}", .{ if (x.kind == .step) c.print("Step {d} · {s}: ", .{ x.fail.step, x.fail.op }) else "", x.msg });
}

pub fn copyFix(s: *app.State, c: *ui.Context, cur: page.Cur, idx: usize) void {
    if (cur.entry.parsed != .ok or idx >= cur.entry.parsed.ok.panels.len) return;
    const p = cur.entry.parsed.ok.panels[idx];
    const r = panelResult(cur, idx);
    const text = prompt.fix(c.alloc(), cur.entry.name, rawPanel(c, p), problemText(c, p, r), if (r) |x| x.sent else "", if (r) |x| x.sample else "") catch return;
    c.clipboard.write(c.clipboard.ctx, text);
    s.toast("Copied the panel and what Kuberdev saw · paste it into your agent");
}

fn panel(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    const cur = page.current(s) orelse return close(d);
    if (cur.entry.parsed != .ok or d.panel_idx >= cur.entry.parsed.ok.panels.len) return close(d);
    const dash = cur.entry.parsed.ok;
    const p = dash.panels[d.panel_idx];
    const res = panelResult(cur, d.panel_idx);
    const f = begin(s, c, 1120, 36);
    defer f.end();
    head(c, c.print("Panel · {s} · {s}", .{ dash.title, p.title }), "");
    {
        var body = ui.div(c).row().wFull();
        defer body.end();
        {
            var left = ui.div(c).column().w(560).p(16).gap(8).border(th.rule);
            defer left.end();
            {
                var tabs = ui.div(c).row().gap(6);
                defer tabs.end();
                if (th.toggle(c, "Transform", d.panel_tab == .transform)) d.panel_tab = .transform;
                if (th.toggle(c, "Widget", d.panel_tab == .widget)) d.panel_tab = .widget;
                if (th.toggle(c, "JSON", d.panel_tab == .json)) d.panel_tab = .json;
            }
            switch (d.panel_tab) {
                .transform => {
                    if (p.steps.len == 0) th.mono(c, "no transform: the answer is used as it is", 11, th.bone4);
                    const traces: []const @import("../dashboards/transform.zig").Trace = if (res) |r| r.traces else &.{};
                    for (p.steps, 0..) |st, i| {
                        const out = if (i < traces.len) traces[i].out else "not run";
                        const failed = res != null and res.?.kind == .step and res.?.fail.step == i + 1;
                        step(c, i, @tagName(st.op), if (i < traces.len) traces[i].arg else "", if (failed) c.print("✕ {s}", .{res.?.msg}) else out, failed, 528);
                    }
                    th.mono(c, "select · map · filter · group · sum · rate · compute · sort · top · unit · state", 10.5, th.bone4);
                },
                .widget => {
                    kv(c, "type", @tagName(p.widget.kind), th.sig);
                    var it = p.widget.obj.object.iterator();
                    while (it.next()) |e| {
                        if (std.mem.eql(u8, e.key_ptr.*, "type")) continue;
                        const val = std.json.Stringify.valueAlloc(c.alloc(), e.value_ptr.*, .{}) catch "";
                        kv(c, e.key_ptr.*, val, th.bone2);
                    }
                    kv(c, "grid", c.print("x {d} · y {d} · {d} × {d}", .{ p.grid.x, p.grid.y, p.grid.w, p.grid.h }), th.bone2);
                },
                .json => code(c, if (d.panel_json.len > 0) d.panel_json else "", 470, 528),
            }
        }
        {
            var right = ui.div(c).column().grow().p(16).gap(10);
            defer right.end();
            th.label(c, "Live preview", th.bone4);
            {
                var box = ui.div(c).column().wFull().h(300).p(12).border(th.rule2).bg(th.ink0).clip();
                defer box.end();
                th.label(c, p.title, th.bone2);
                var gap = ui.div(c).h(8);
                gap.end();
                if (p.problem) |why| page.note(c, th.crit, "Panel", why, 480) else if (res) |r| {
                    if (r.kind == .ok) widgets.draw(c, p.widget, r.table, 480, 240) else if (r.kind == .empty) page.note(c, th.bone4, "No data", "the query matched nothing", 480) else page.note(c, sevOfKind(r.kind), "Problem", r.msg, 480);
                } else if (p.widget.kind == .text) widgets.draw(c, p.widget, .{}, 480, 240);
            }
            if (res) |r| {
                kv(c, "last run", c.print("{d} ms · http {d}", .{ r.ms, r.http }), th.bone2);
                kv(c, "rows", c.print("{d}", .{r.table.rows.len}), th.bone2);
            }
            kv(c, "size", c.print("{d} × {d} on the grid", .{ p.grid.w, p.grid.h }), th.bone2);
            kv(c, "file", c.print("{s}{s}", .{ cur.entry.name, schema.file_suffix }), th.bone2);
        }
    }
    var foot = ui.div(c).row().wFull().px(18).py(12).gap(8).justifyEnd().border(th.rule);
    defer foot.end();
    if (th.button(c, "Open in editor", false)) {
        var buf: [1300]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}{s}", .{ d.folder(), cur.entry.name, schema.file_suffix }) catch return;
        plugin_jobs.openUrl(s, path);
    }
    if (th.button(c, "Copy for agent", false)) copyFix(s, c, cur, d.panel_idx);
    if (th.button(c, "Ask again", false)) d.refreshPanel(cur.entry.name, d.panel_idx);
    if (th.button(c, "Close", true)) close(d);
}
