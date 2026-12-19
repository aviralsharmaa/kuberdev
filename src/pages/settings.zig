//! Settings (the rail's foot, ⌘,): a page of four tabs. General: appearance, the app icon,
//! updates and the setup guide. Clusters: contexts and kubeconfig files (clusters.zig).
//! Environment: the tools Kuberdev found, the AWS profile, what it may change, and the logs.
//! Plugins: Slack and SigNoz (plugins_page.zig).
const std = @import("std");
const places = @import("../places.zig");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const process = @import("../process.zig");
const logos = @import("../logos.zig");
const log = @import("../log.zig");
const style = @import("../style.zig");
const cm = @import("common.zig");
const clusters = @import("clusters.zig");
const plugins_page = @import("plugins_page.zig");

/// The width of the setting cards: wide enough for a row of ten icons, narrow enough to read.
pub const card_w: f32 = 860;

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const tab = s.settings_tab;
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "Settings / ", app.settings_labels[@backingInt(tab)], "Settings", c.print("Kuberdev {s} · kept on " ++ places.this_machine, .{s.version}), pg.w);
    }
    {
        var tabs = ui.div(c).row().wFull().gap(6).pb(18).itemsCenter();
        defer tabs.end();
        for (app.settings_labels, 0..) |label, i| {
            const t: app.SettingsTab = @fromBackingInt(@intCast(i));
            if (tabButton(c, label, t == tab)) s.settings_tab = t;
        }
    }
    switch (tab) {
        .general => general(s, c),
        .clusters => clusters.draw(s, c),
        .environment => environment(s, c),
        .plugins => plugins_page.draw(s, c),
    }
}

fn tabButton(c: *ui.Context, label: []const u8, on: bool) bool {
    var b = ui.div(c).row().px(14).h(30).itemsCenter().control().bg(if (on) th.ink2 else th.ink0).border(if (on) th.sig.alpha(0.55) else th.rule2).hover(th.ink1);
    defer b.end();
    ui.text(c, th.upper(c, label), .{ .size = 10.5, .weight = .semibold, .mono = true, .color = if (on) th.sig else th.bone3 });
    return b.clicked();
}

/// A card of setting rows under a heading.
pub fn card(c: *ui.Context, title: []const u8) ui.Div {
    th.h2(c, title);
    return ui.div(c).column().w(card_w).bg(th.ink1).border(th.rule2);
}

/// Opens a setting row: its name and a line under it on the left. What follows goes on the
/// right; `end` the row after it.
pub fn row(c: *ui.Context, title: []const u8, sub: []const u8) ui.Div {
    const r = ui.div(c).row().wFull().px(18).py(14).gap(16).itemsCenter().justifyBetween().border(th.rule);
    var left = ui.div(c).column().gap(4).grow();
    ui.text(c, title, .{ .size = 13, .color = th.bone });
    if (sub.len > 0) ui.text(c, sub, .{ .size = 11, .mono = true, .color = th.bone4, .wrap = true });
    left.end();
    return r;
}

// ---------------------------------------------------------------- General

fn general(s: *app.State, c: *ui.Context) void {
    {
        var box = card(c, "Look");
        defer box.end();
        {
            var r = row(c, "Appearance", "Kept for the next launch.");
            defer r.end();
            var pick = ui.div(c).row().gap(4);
            defer pick.end();
            if (th.toggle(c, "Dark", th.mode == .dark)) s.setTheme(.dark);
            if (th.toggle(c, "Light", th.mode == .light)) s.setTheme(.light);
        }
        {
            // The default look, then every imported style; a file set by KUBERDEV_STYLE or chosen
            // before the library existed shows as one more entry.
            const env = std.c.getenv("KUBERDEV_STYLE") != null;
            const active = style.activeIndex(s);
            const outside = active == null and s.style_file_len > 0;
            const options = c.alloc().alloc([]const u8, style.library_len + 1 + @intFromBool(outside)) catch return;
            options[0] = "Kuberdev default";
            for (style.library[0..style.library_len], 0..) |*e, i| options[i + 1] = e.name.get();
            if (outside) options[options.len - 1] = c.print("{s} (outside the library)", .{std.fs.path.basename(s.style_file[0..s.style_file_len])});
            var index: usize = if (active) |i| i + 1 else if (outside) options.len - 1 else 0;
            const sub = if (env) c.print("Set for this launch by KUBERDEV_STYLE: {s}", .{style.status.note.get()}) else c.print("Colors, corners, borders, shadow, fonts and the icon. Import a file any coding agent writes from resources/styles/example.conf. {s}", .{style.status.note.get()});
            var r = row(c, "Style", sub);
            defer r.end();
            var pick = ui.div(c).row().gap(6).itemsCenter();
            defer pick.end();
            if (ui.select(c, &index, options, &style.select_state, .{ .width = .{ .px = 220 }, .label = "Style" }).changed) {
                if (index == 0) style.choose(s, null) else if (index <= style.library_len) style.choose(s, index - 1);
            }
            if (th.button(c, "Import…", false)) style.pick(s);
            if (th.button(c, "Reload", false)) {
                style.reload(s);
                s.redraw();
            }
            if (th.button(c, "Folder", false)) style.showFolder(s);
        }
        {
            var block = ui.div(c).column().wFull().px(18).py(14).gap(12);
            defer block.end();
            {
                var head = ui.div(c).row().wFull().itemsCenter().justifyBetween();
                defer head.end();
                var left = ui.div(c).column().gap(4);
                ui.text(c, "App icon", .{ .size = 13, .color = th.bone });
                ui.text(c, places.icon_shown ++ " Kept for the next launch.", .{ .size = 11, .mono = true, .color = th.bone4 });
                left.end();
                th.mono(c, logos.active(s.icon).name, 11, th.sig);
            }
            var icons = ui.div(c).row().wFull().gap(10);
            defer icons.end();
            for (logos.all, 0..) |l, i| {
                var cell = ui.div(c).p(4).border(if (i == s.icon) th.sig else th.rule2).control().hover(th.ink2);
                defer cell.end();
                if (cell.clicked()) s.setIcon(i);
                _ = ui.image(c, .{ .key = l.slug, .bytes = l.small, .size = .{ .w = 64, .h = 64 }, .radius = 13, .label = l.name });
            }
        }
    }
    {
        var box = card(c, "Updates");
        defer box.end();
        const status = if (s.update_phase == .checking) "Checking for a newer version…" else if (s.update_phase == .downloading) c.print("Downloading {s} in the background…", .{s.update_latest.?.version()}) else if (s.update_ready) c.print("{s} is downloaded and ready to install.", .{s.update_latest.?.version()}) else switch (s.update_status) {
            .unknown => if (s.update_auto) "Checks GitHub for a newer version when it starts." else "The automatic check is off.",
            .current => "This is the newest version.",
            .available => c.print("{s} is out.", .{s.update_latest.?.version()}),
            .not_reached => "Could not reach GitHub to check.",
        };
        {
            var r = row(c, c.print("Kuberdev {s}", .{s.version}), status);
            defer r.end();
            var pick = ui.div(c).row().gap(6).itemsCenter();
            defer pick.end();
            if (s.update_ready) {
                if (th.button(c, "Install and restart", true)) s.installUpdate();
            } else if (s.update_latest != null and th.button(c, "What's new", true)) s.update_open = true;
            if (th.button(c, "Check now", false) and s.update_phase == .idle) s.checkForUpdates(true);
        }
        {
            var r = row(c, "Update automatically", "Checks when Kuberdev starts and every six hours, downloads a newer version in the background, and asks before installing it.");
            defer r.end();
            if (th.toggle(c, if (s.update_auto) "On" else "Off", s.update_auto)) s.setUpdateAuto(!s.update_auto);
        }
    }
    {
        var box = card(c, "Getting started");
        defer box.end();
        {
            var r = row(c, "Setup guide", "Checks " ++ places.this_machine ++ ", then kubeconfig files, Teleport, EKS, GKE or AKS, and a tour.");
            defer r.end();
            if (th.button(c, "Open", false)) s.openSetup(.welcome);
        }
        {
            var r = row(c, "Add a cluster", "A kubeconfig file by path or with the file panel. Kuberdev keeps the path only.");
            defer r.end();
            if (th.button(c, "+ Add cluster", true)) s.openSetup(.kubeconfig);
        }
    }
}

// ---------------------------------------------------------------- Environment

const ToolInfo = struct { t: process.Tool, name: []const u8, why: []const u8, install: []const u8, required: bool = false };

const tools = [_]ToolInfo{
    .{ .t = .kubectl, .name = "kubectl", .why = "Reads every cluster.", .install = places.install.kubectl, .required = true },
    .{ .t = .aws, .name = "AWS CLI", .why = "Load balancers, target groups, certificates, subnets, Route 53, and EKS sign-in.", .install = places.install.aws },
    .{ .t = .tsh, .name = "Teleport tsh", .why = "Clusters reached through Teleport.", .install = places.install.tsh },
    .{ .t = .gcloud, .name = "gcloud", .why = "GKE clusters.", .install = places.install.gcloud },
    .{ .t = .az, .name = "Azure CLI", .why = "AKS clusters.", .install = places.install.az },
};

fn environment(s: *app.State, c: *ui.Context) void {
    if (s.setup.arena == null or s.setup.at_gen != s.gen) s.refreshSetup();
    {
        var box = card(c, "Tools on " ++ places.this_machine);
        defer box.end();
        for (tools) |x| {
            const where = s.tool(x.t);
            var r = row(c, x.name, if (where) |p| p else c.print("{s} Install: {s}", .{ x.why, x.install }));
            defer r.end();
            th.status(c, if (where != null) .ok else if (x.required) .crit else .unk, if (where != null) "Found" else if (x.required) "Missing" else "Not installed");
        }
        {
            var r = row(c, "Look again", "After installing a tool, or changing PATH.");
            defer r.end();
            if (th.button(c, "Refresh", false)) {
                s.refreshSetup();
                s.toast("Looked for the tools again");
            }
        }
    }
    {
        var box = card(c, "Current connection");
        defer box.end();
        {
            const kube_ok = s.kube.kubectl_found;
            var r = row(c, "Kubernetes", if (s.kube.context().len > 0) c.print("Context {s}", .{s.kube.context()}) else "No current context.");
            defer r.end();
            th.status(c, if (kube_ok) .ok else if (s.kube_loading) .unk else .crit, if (kube_ok) "kubectl · found" else if (s.kube_loading) "kubectl · checking" else "kubectl · not found");
        }
        {
            const profile = s.cloud.selected_profile;
            const region = s.cloud.region;
            var r = row(c, "AWS", if (s.cloud.aws_found) c.print("Profile {s} · region {s}", .{ if (profile.len > 0) profile else "default", if (region.len > 0) region else "not set" }) else "The AWS CLI was not found, so AWS pages stay empty.");
            defer r.end();
            th.status(c, if (s.cloud.aws_found) .ok else if (s.cloud_loading) .unk else .warn, if (s.cloud.aws_found) c.print("aws · {s}", .{if (region.len > 0) region else "found"}) else if (s.cloud_loading) "aws · loading" else "aws · not found");
        }
        {
            var r = row(c, "Read-only unless you confirm", "Kuberdev only reads, through kubectl and the AWS CLI signed in as you. A command that changes something runs only when you type it in the terminal and confirm it.");
            defer r.end();
            th.status(c, .ok, "Read-only");
        }
    }
    {
        var box = card(c, "Logs");
        defer box.end();
        {
            var r = row(c, "Session log", log.path());
            defer r.end();
            if (th.button(c, "Open in " ++ places.file_manager, false)) s.openLogs();
        }
        {
            var r = row(c, "What is written", "Pages opened, loads and their timings, errors, and commands sent from a Run or Type button. Never tokens, Secret values or credentials, and never what you type in the terminal yourself.");
            defer r.end();
        }
    }
}
