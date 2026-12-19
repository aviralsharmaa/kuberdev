//! 01 Changes: what differs between this sync and the one before (glance_sync.zig diffs a small
//! fingerprint of each snapshot: state, ready counts, restarts, image tag, target health, key
//! counts). Newest first, the small ones hidden by "Only what matters", and "Mark all seen" moves
//! the last-look time forward. Secret and ConfigMap data is never read: only how many keys.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const glance = @import("../glance.zig");
const gsync = @import("../glance_sync.zig");
const cm = @import("common.zig");
const gui = @import("glance_ui.zig");

var only_matters = true;
const Since = enum { look, hour, session };
var since: Since = .look;
var show_hidden = false;

const row_cap = 80;

fn lowerBound(s: *const app.State) i64 {
    return switch (since) {
        .look => s.glance.lastLook(),
        .hour => s.nowMs() - 3600_000,
        .session => 0,
    };
}

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const g = &s.glance;
    const from = lowerBound(s);
    const look = g.lastLook();
    const tl = glance.tally(g.feed.items, from, only_matters);
    const all = glance.tally(g.feed.items, from, false);
    var buf: [16]u8 = undefined;
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        const sub = switch (since) {
            .look => c.print("since {s} UTC · your last look · {d} change{s}, {d} that matter", .{ gsync.clock(&buf, look), all.total, if (all.total == 1) "" else "s", matters(g.feed.items, from) }),
            .hour => c.print("the last hour · {d} change{s}, {d} that matter", .{ all.total, if (all.total == 1) "" else "s", matters(g.feed.items, from) }),
            .session => c.print("since Kuberdev started · {d} change{s}, {d} that matter", .{ all.total, if (all.total == 1) "" else "s", matters(g.feed.items, from) }),
        };
        th.pageHeader(c, "01 / ", "Changes", "Changes", sub, pg.w - 420);
        var act = cm.actions(c);
        defer act.end();
        if (gui.chip(c, "Only what matters", null, .on, only_matters)) only_matters = !only_matters;
        if (gui.chip(c, switch (since) {
            .look => "Since: last look ▾",
            .hour => "Since: 1 hour ▾",
            .session => "Since: start ▾",
        }, null, .plain, false)) since = switch (since) {
            .look => .hour,
            .hour => .session,
            .session => .look,
        };
        if (th.button(c, "Mark all seen", false)) {
            gsync.markSeen(s);
            s.toast("Marked as seen");
        }
    }
    if (g.baseline == null and g.feed.items.len == 0) {
        cm.empty(c, "Kuberdev compares each sync with the one before it. Changes appear here as soon as something differs.");
        return;
    }
    if (g.feed.items.len == 0) {
        cm.empty(c, "Nothing has changed since the last sync.");
        return;
    }
    const hour_ago = s.nowMs() - 3600_000;
    var shown: usize = 0;
    var hidden: usize = 0;
    // Two groups, newest first: the last hour, then what is older (down to the lower bound).
    inline for (.{ true, false }) |recent| {
        var any = false;
        var first_ms: i64 = 0;
        var last_ms: i64 = 0;
        for (g.feed.items) |ch| {
            if (ch.at_ms <= from or (ch.at_ms > hour_ago) != recent) continue;
            if (only_matters and !ch.matters) continue;
            any = true;
            if (first_ms == 0 or ch.at_ms < first_ms) first_ms = ch.at_ms;
            last_ms = @max(last_ms, ch.at_ms);
        }
        if (any) {
            var b1: [16]u8 = undefined;
            var b2: [16]u8 = undefined;
            ui.text(c, c.print("{s} · {s} – {s} UTC", .{ if (recent) "LAST HOUR" else "EARLIER", gsync.clock(&b1, first_ms), gsync.clock(&b2, last_ms) }), .{ .size = 10, .weight = .semibold, .mono = true, .color = th.bone4 });
            var gap = ui.div(c).h(6);
            gap.end();
            var l = gui.list(c);
            defer l.end();
            var i = g.feed.items.len;
            while (i > 0) {
                i -= 1;
                const ch = g.feed.items[i];
                if (ch.at_ms <= from or (ch.at_ms > hour_ago) != recent) continue;
                if (only_matters and !ch.matters) continue;
                if (shown >= row_cap) continue;
                shown += 1;
                changeRow(s, c, ch);
            }
            var gap2 = ui.div(c).h(8);
            gap2.end();
        }
    }
    if (only_matters) hidden = all.total - tl.shown;
    if (hidden > 0) {
        var more = ui.div(c).row().wFull().px(16).py(10).control().bg(th.ink0).border(th.rule).hover(th.ink1);
        defer more.end();
        if (more.clicked()) only_matters = false;
        th.mono(c, c.print("{d} small change{s} hidden (restarts below {d}, scaling) · show →", .{ hidden, if (hidden == 1) "" else "s", glance.restart_matters }), 11, th.bone3);
    } else if (shown == 0) {
        cm.empty(c, "No change in this range.");
    }
    if (tl.shown > row_cap) {
        th.mono(c, c.print("{d} older changes are not listed.", .{tl.shown - row_cap}), 11, th.bone4);
    }
}

fn matters(items: []const glance.Change, from: i64) usize {
    var n: usize = 0;
    for (items) |ch| if (ch.at_ms > from and ch.matters) {
        n += 1;
    };
    return n;
}

fn changeRow(s: *app.State, c: *ui.Context, ch: glance.Change) void {
    var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().bg(th.ink0);
    defer row.end();
    {
        var t = ui.div(c).w(56);
        defer t.end();
        var b: [16]u8 = undefined;
        th.mono(c, gsync.clock(&b, ch.at_ms), 10.5, th.bone4);
    }
    {
        var p = ui.div(c).w(92);
        defer p.end();
        gui.tonePill(c, ch.tone, switch (ch.tone) {
            .crit => "Failing",
            .warn => "Degraded",
            .sig => "Rollout",
            .plain => "Changed",
        });
    }
    {
        var t = ui.div(c).column().grow().gap(4).clip();
        defer t.end();
        ui.text(c, ch.title, .{ .size = 13, .color = th.bone });
        if (ch.evidence.len > 0) th.mono(c, ch.evidence, 11, switch (ch.tone) {
            .crit => th.crit,
            .warn => th.warn,
            else => th.bone3,
        });
    }
    var acts = ui.div(c).row().gap(10).itemsCenter();
    defer acts.end();
    if (ch.delta.len > 0) ui.text(c, ch.delta, .{ .size = 11, .weight = .semibold, .mono = true, .color = if (ch.delta_up) th.crit else th.sig });
    if (ch.id.len > 0 and gui.small(c, "Trace →", true)) cm.traceTo(s, ch.id);
}
