//! Settings · Clusters: contexts and the kubeconfig files they come from (`pClusters` in
//! design-options/futuristic-ui/app.js). Files are added in the setup (pages/setup.zig).
//! Kuberdev keeps kubeconfig paths and context names only; it never edits a kubeconfig file.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const kubeconfigs = @import("../kubeconfigs.zig");
const cm = @import("common.zig");

/// The tab's body, under the Settings header.
pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const ctxs = s.kube.context_items;
    const n_sources = s.kubeSources().len;
    {
        var hr = ui.div(c).row().wFull().pb(14).gap(10).itemsCenter().justifyBetween();
        defer hr.end();
        th.mono(c, c.print("{d} contexts from {d} kubeconfig source{s}", .{ ctxs.len, n_sources, if (n_sources == 1) "" else "s" }), 11, th.bone3);
        var act = ui.div(c).row().gap(8);
        defer act.end();
        if (th.button(c, "Setup guide", false)) s.openSetup(.welcome);
        if (th.button(c, "+ Add cluster", true)) s.openSetup(.kubeconfig);
    }
    th.note(c, "References", "Kuberdev stores kubeconfig file paths and context names only. It never copies tokens, certificates, or keys, and it never edits your kubeconfig files.");
    var gap = ui.div(c).h(14);
    gap.end();
    if (ctxs.len == 0) {
        cm.empty(c, if (s.kube_loading) "Reading kubeconfig…" else if (s.kube.issueText().len > 0) s.kube.issueText() else "No contexts. Add a cluster to start.");
    } else {
        const cols = [_]cm.Col{ .{ .title = "Context" }, .{ .title = "Provider", .w = 100 }, .{ .title = "Region", .w = 110 }, .{ .title = "Cluster", .w = 220 }, .{ .title = "Server", .w = 280 }, .{ .title = "Namespace", .w = 110 }, .{ .title = "State", .w = 110 }, .{ .title = "", .w = 100, .right = true } };
        var tb = cm.table(c, &s.cluster_table, &cols, ctxs.len, cm.tableHeight(ctxs.len, @max(170, (pg.h - 200) * 0.6)));
        while (tb.next()) |r| {
            const x = ctxs[r];
            const on = std.mem.eql(u8, x.name, s.kube.context());
            while (tb.cell()) |col| switch (col) {
                0 => cm.name(c, x.name, .ok),
                1 => cm.m(c, cm.provider(x.server, x.name)),
                2 => cm.m(c, app.eksRegion(x.server) orelse "—"),
                3 => cm.m(c, x.cluster),
                4 => cm.m(c, x.server),
                5 => cm.m(c, x.namespace),
                6 => if (on) {
                    var p = ui.div(c).px(6).py(3).border(th.sig.alpha(0.45));
                    defer p.end();
                    ui.text(c, "ACTIVE", .{ .size = 9, .weight = .semibold, .mono = true, .color = th.sig });
                } else th.status(c, .ok, "Reachable"),
                else => if (!on) {
                    if (th.toggle(c, "Set active", false)) s.switchContext(x.name);
                },
            };
        }
        tb.end();
    }
    th.h2(c, "Kubeconfig sources");
    sources(s, c);
}

fn sources(s: *app.State, c: *ui.Context) void {
    const list = s.kubeSources();
    const home = std.mem.span(std.c.getenv("HOME") orelse "");
    const cols = [_]cm.Col{ .{ .title = "Path" }, .{ .title = "Origin", .w = 160 }, .{ .title = "Contexts", .w = 180 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.source_table, &cols, list.len, cm.tableHeight(list.len, 300));
    // Removing re-reads the list, so it waits until the table is drawn.
    var remove: ?[]const u8 = null;
    while (tb.next()) |r| {
        const x = list[r];
        var buf: [32]u8 = undefined;
        var pbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, c.print("{s}", .{kubeconfigs.tilde(&pbuf, home, x.path)}), .ok),
            1 => cm.m(c, switch (x.origin) {
                .default => "kubectl default",
                .env => "$KUBECONFIG",
                .added => "added in Kuberdev",
            }),
            2 => th.status(c, if (x.check == .contexts) .ok else if (x.origin == .added) .crit else .unk, c.print("{s}", .{x.check.text(&buf)})),
            else => if (x.origin == .added and th.toggle(c, "Remove", false)) {
                remove = c.print("{s}", .{x.path});
            },
        };
    }
    tb.end();
    if (remove) |p| s.removeKubeconfig(p);
}
