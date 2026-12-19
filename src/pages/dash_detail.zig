//! The detail drawer: what a person gets by clicking a series, a bar, a table row, a node, an
//! edge or an issue. It lists the numbers behind the thing (composed when it was clicked), what
//! to check, and the panel's query, so nothing on a dashboard is a dead end. It is a framework
//! side sheet, so it covers the window whatever the page's scroll; Esc or a press beside it
//! closes it.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const ds = @import("../dashboards/state.zig");
const view = @import("../dashboards/view.zig");
const widgets = @import("dash_widgets.zig");
const page = @import("dashboards.zig");

pub fn draw(s: *app.State, c: *ui.Context) void {
    const d = &s.dash;
    const sheet = ui.sheet(c, &d.detail_sheet, .{ .side = .right, .size = 470, .label = "Details" }) orelse {
        // Closed by Escape or a press beside it.
        d.dialog = .none;
        return;
    };
    defer sheet.end();
    const sev: view.Sev = @fromBackingInt(@intCast(d.detail_sev));
    const col = widgets.sevColor(sev);
    var root = ui.div(c).column().wFull().bg(th.ink1);
    defer root.end();
    {
        var h = ui.div(c).row().wFull().px(18).py(12).itemsCenter().justifyBetween().border(th.rule);
        defer h.end();
        var t = ui.div(c).row().gap(8).itemsCenter();
        {
            defer t.end();
            var dot = ui.div(c).size(9, 9).roundedFull().bg(col);
            dot.end();
            ui.text(c, th.fit(c, d.detail_title, .{ .size = 14, .weight = .semibold }, 340), .{ .size = 14, .weight = .semibold, .color = th.bone });
        }
        var k = ui.div(c).px(4).py(1).border(th.rule2);
        defer k.end();
        th.mono(c, "esc", 10, th.bone4);
    }
    var body = ui.div(c).column().wFull().px(18).py(14).gap(10);
    defer body.end();
    const cur = page.current(s);
    if (cur) |k| if (k.entry.parsed == .ok and d.detail_panel < k.entry.parsed.ok.panels.len) {
        th.label(c, k.entry.parsed.ok.panels[d.detail_panel].title, th.bone4);
    };
    var lines = std.mem.splitScalar(u8, d.detail_body, '\n');
    while (lines.next()) |l| {
        const tab = std.mem.indexOfScalar(u8, l, '\t') orelse continue;
        const key = l[0..tab];
        const val = l[tab + 1 ..];
        const strong = std.mem.eql(u8, key, "What to check") or std.mem.eql(u8, key, "Why it matters");
        var row = ui.div(c).column().wFull().gap(2).py(if (strong) 6 else 0).px(if (strong) 10 else 0).bg(if (strong) th.sig.alpha(0.07) else th.ink1);
        defer row.end();
        ui.text(c, th.upper(c, key), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.bone4 });
        ui.text(c, val, .{ .size = 12, .mono = true, .color = if (strong) th.bone else th.bone2, .wrap = true });
    }
    // The query behind the panel.
    if (cur) |k| if (k.entry.parsed == .ok and d.detail_panel < k.entry.parsed.ok.panels.len) {
        if (k.entry.parsed.ok.panels[d.detail_panel].query) |q| {
            th.label(c, "Query behind this panel", th.bone4);
            const text = std.json.Stringify.valueAlloc(c.alloc(), q, .{ .whitespace = .indent_2 }) catch "";
            var box = ui.div(c).column().wFull().p(10).bg(th.ink0).border(th.rule2).clip();
            defer box.end();
            var n: usize = 0;
            var ls = std.mem.splitScalar(u8, text, '\n');
            while (ls.next()) |l| : (n += 1) {
                if (n > 60) break;
                ui.text(c, if (l.len == 0) " " else l, .{ .size = 10.5, .mono = true, .color = th.bone3 });
            }
        }
    };
    var foot = ui.div(c).row().wFull().py(6).gap(8);
    defer foot.end();
    if (th.button(c, "Copy details", false)) {
        const txt = c.print("{s}\n{s}", .{ d.detail_title, d.detail_body });
        c.clipboard.write(c.clipboard.ctx, txt);
        s.toast("Copied the details");
    }
    if (th.button(c, "Close", true)) d.detail_sheet.close();
}
