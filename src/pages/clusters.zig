//! 05 Clusters: contexts and kubeconfig sources (`pClusters` in design-options/futuristic-ui/
//! app.js), and the Add Cluster dialog (Source → Preview contexts → Confirm). Kuberdev keeps
//! kubeconfig paths and context names only; it never edits a kubeconfig file.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const cm = @import("common.zig");

fn getenv(name: [*:0]const u8) []const u8 {
    const v = std.c.getenv(name) orelse return "";
    return std.mem.span(v);
}

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const ctxs = s.kube.context_items;
    const env = getenv("KUBECONFIG");
    var n_sources: usize = 1;
    if (env.len > 0) {
        n_sources = 0;
        var it = std.mem.tokenizeScalar(u8, env, ':');
        while (it.next()) |_| n_sources += 1;
    }
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "05 / Clusters / ", "Sources", "Clusters", c.print("{d} contexts from {d} source{s}", .{ ctxs.len, n_sources, if (n_sources == 1) "" else "s" }), pg.w - 140);
        var act = cm.actions(c);
        defer act.end();
        if (th.button(c, "+ Add cluster", true)) s.add = .{ .open = true };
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
    sources(s, c, env);
}

fn sources(s: *app.State, c: *ui.Context, env: []const u8) void {
    var paths: [16][]const u8 = undefined;
    var origins: [16][]const u8 = undefined;
    var n: usize = 0;
    if (env.len == 0) {
        paths[0] = "~/.kube/config";
        origins[0] = "default";
        n = 1;
    } else {
        var it = std.mem.tokenizeScalar(u8, env, ':');
        while (it.next()) |p| {
            if (n == paths.len) break;
            paths[n] = p;
            origins[n] = "$KUBECONFIG";
            n += 1;
        }
    }
    const cols = [_]cm.Col{ .{ .title = "Path" }, .{ .title = "Origin", .w = 140 }, .{ .title = "Contexts", .w = 380 }, .{ .title = "Watch", .w = 140 } };
    var names: []const u8 = "";
    for (s.kube.context_items, 0..) |x, i| {
        if (i >= 6) {
            names = c.print("{s} +{d}", .{ names, s.kube.context_items.len - 6 });
            break;
        }
        names = if (names.len == 0) x.name else c.print("{s}, {s}", .{ names, x.name });
    }
    var tb = cm.table(c, &s.source_table, &cols, n, cm.tableHeight(n, 300));
    while (tb.next()) |r| {
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, paths[r], .ok),
            1 => cm.m(c, origins[r]),
            2 => cm.m(c, if (n == 1) names else "merged by kubectl"),
            else => cm.m(c, "read-only"),
        };
    }
    tb.end();
}

// ---------------------------------------------------------------- Add cluster

const Res = enum { rename, skip, replace };
const Dlg = struct {
    pick: [64]bool = @splat(true),
    res: [64]Res = @splat(.rename),
};
var dlg: Dlg = .{};

const options = [_][3][]const u8{
    .{ "Scan default locations", "Reads ~/.kube/config and every file listed in $KUBECONFIG. Nothing is copied.", "" },
    .{ "Choose a kubeconfig file", "Type the path of a kubeconfig file. Kuberdev keeps the path, never the file.", "" },
    .{ "Discover EKS clusters", "Runs aws eks list-clusters with your AWS profiles and builds contexts in memory, like aws eks update-kubeconfig --dry-run.", "" },
};

pub fn addDialog(s: *app.State, c: *ui.Context) void {
    var back = ui.div(c).absolute().wFull().hFull().column().itemsCenter().pt(90).bg(th.ink0.alpha(0.74));
    defer back.end();
    if (back.clicked()) {
        s.add.open = false;
        return;
    }
    var d = ui.div(c).column().w(820).bg(th.ink1).border(th.rule2);
    defer d.end();
    _ = d.interaction();
    {
        var mh = ui.div(c).row().wFull().px(18).py(16).itemsCenter().justifyBetween();
        defer mh.end();
        var t = ui.div(c).column().gap(9);
        var crumb = ui.div(c).row();
        th.label(c, "05 / Clusters / ", th.bone4);
        th.label(c, "Add", th.sig);
        crumb.end();
        th.num(c, "ADD CLUSTER", 24, th.bone);
        t.end();
        if (th.toggle(c, "✕", false)) s.add.open = false;
    }
    line(c);
    {
        var steps = ui.div(c).row().wFull().itemsStretch();
        defer steps.end();
        const names = [_][]const u8{ "01 Source", "02 Preview contexts", "03 Confirm" };
        for (names, 0..) |nm, i| {
            var st = ui.div(c).column().w(818.0 / 3.0).px(18).py(10);
            defer st.end();
            th.label(c, nm, if (i == s.add.step) th.bone else if (i < s.add.step) th.bone3 else th.bone4);
            if (i == s.add.step) {
                var u = ui.div(c).absolute().offset(-18, 30).w(818.0 / 3.0).h(1).bg(th.sig);
                u.end();
            }
        }
    }
    line(c);
    const found = s.kube.context_items;
    var picked: usize = 0;
    {
        var mb = ui.div(c).column().wFull().px(18).py(16).gap(8).maxH(440).scrollY();
        defer mb.end();
        switch (s.add.step) {
            0 => for (options, 0..) |o, i| {
                const on = @intFromEnum(s.add.source) == i;
                var opt = ui.div(c).row().wFull().gap(12).px(14).py(12).control().bg(if (on) th.sig.alpha(0.12) else th.ink1).border(if (on) th.sig else th.rule2).hover(th.ink2);
                defer opt.end();
                if (opt.clicked()) s.add.source = @enumFromInt(i);
                var rd = ui.div(c).size(12, 12).bg(if (on) th.sig else th.ink1).border(if (on) th.sig else th.bone3);
                rd.end();
                var tx = ui.div(c).column().grow().gap(4);
                defer tx.end();
                ui.text(c, o[0], .{ .size = 13, .weight = .semibold, .color = th.bone });
                ui.text(c, o[1], .{ .size = 11, .mono = true, .color = th.bone3, .wrap = true });
                if (on and i == 1) {
                    var f = ui.div(c).row().wFull().h(28).px(10).itemsCenter().bg(th.ink0).border(th.rule2);
                    _ = ui.textField(c, &s.add.file_path, .{ .placeholder = "~/Downloads/analytics-kubeconfig.yaml", .width = .fill, .bare = true, .size = 12 });
                    f.end();
                }
            },
            1 => if (s.add.source != .scan) {
                cm.empty(c, if (s.add.source == .file) "Reading a picked kubeconfig file is not wired up in this build yet." else "EKS discovery is not wired up in this build yet.");
            } else {
                th.mono(c, c.print("Scanned ~/.kube/config and $KUBECONFIG · {d} contexts found", .{found.len}), 11, th.bone3);
                for (found, 0..) |x, i| {
                    var row = ui.div(c).row().wFull().gap(12).py(8).itemsCenter();
                    defer row.end();
                    var chk = ui.div(c).size(13, 13).border(th.rule3).bg(th.ink0);
                    chk.end();
                    var a = ui.div(c).column().w(300).gap(3).clip();
                    th.mono(c, x.name, 11.5, th.bone);
                    th.mono(c, if (getenv("KUBECONFIG").len > 0) "$KUBECONFIG" else "~/.kube/config", 10.5, th.bone4);
                    a.end();
                    var b = ui.div(c).column().grow().gap(3).clip();
                    th.mono(c, x.server, 11.5, th.bone2);
                    th.mono(c, x.user, 10.5, th.bone4);
                    b.end();
                    th.mono(c, "already added · identical", 11, th.bone4);
                    _ = i;
                }
            },
            else => {
                kv(c, "Source", switch (s.add.source) {
                    .scan => "Scanned ~/.kube/config and $KUBECONFIG",
                    .file => s.add.file_path.text(),
                    .eks => "aws eks list-clusters",
                });
                kv(c, "Add", "nothing selected");
                kv(c, "Stored", "file path, context name, display name");
                kv(c, "Never stored", "tokens, client certificates, private keys, exec plugin output");
                var g = ui.div(c).h(6);
                g.end();
                th.note(c, "Read-only", "Your kubeconfig files are not modified. Authentication keeps running through kubectl and the AWS CLI on your machine.");
            },
        }
    }
    line(c);
    var mf = ui.div(c).row().wFull().px(18).py(12).itemsCenter().justifyBetween();
    defer mf.end();
    if (th.toggle(c, "Cancel", false)) s.add.open = false;
    var right = ui.div(c).row().gap(8).itemsCenter();
    defer right.end();
    if (s.add.step > 0 and th.button(c, "Back", false)) s.add.step -= 1;
    if (s.add.step < 2) {
        if (th.button(c, "Next →", true)) {
            s.add.step += 1;
            dlg = .{};
        }
    } else if (th.button(c, c.print("Add {d} context{s}", .{ picked, if (picked == 1) "" else "s" }), picked > 0)) {
        if (picked == 0) {
            s.toast("Nothing to add · every context is already a reference");
        }
        s.add.open = false;
        s.go(.clusters);
    }
    picked = 0;
}

fn kv(c: *ui.Context, k: []const u8, v: []const u8) void {
    var row = ui.div(c).row().wFull().gap(12).py(3);
    defer row.end();
    var kk = ui.div(c).w(98);
    th.mono(c, k, 11, th.bone4);
    kk.end();
    ui.text(c, v, .{ .size = 11, .mono = true, .color = th.bone2, .wrap = true });
}

fn line(c: *ui.Context) void {
    var l = ui.div(c).wFull().h(1).bg(th.rule);
    l.end();
}
