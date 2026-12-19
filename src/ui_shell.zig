//! The Kuberdev shell: top bar (context, namespace filter, search, sync, clock, terminal),
//! the numbered rail, the page, the terminal drawer, and the overlays (context menu, ⌘K search,
//! Add Cluster, toast). Contract: design-options/futuristic-ui/index.html and app.js.
const std = @import("std");
const builtin = @import("builtin");
const places = @import("places.zig");
const myzig = @import("myzig");
const ui = myzig.ui;
const th = @import("ui_theme.zig");
const app = @import("app_state.zig");
const topology = @import("topology.zig");
const teleport = @import("teleport.zig");
const ui_topology = @import("ui_topology.zig");
// at-a-glance pages go here
const overview = @import("pages/overview.zig");
const resources = @import("pages/resources.zig");
const aws_page = @import("pages/aws_page.zig");
const settings_page = @import("pages/settings.zig");
const setup = @import("pages/setup.zig");
const compare = @import("pages/compare.zig");
// dashboards pages go here
const dash_page = @import("pages/dashboards.zig");

const logos = @import("logos.zig");

const rail_w: f32 = 216;
const rail_min_w: f32 = 56;
/// Room for the window's traffic lights in the hidden title bar.
const lights_w: f32 = 78;

pub fn view(s: *app.State, c: *ui.Context) void {
    ui.themes.apply(c, th.theme);
    c.title_bar_height = 44;
    shortcuts(s, c);
    ui.column(c, .{ .width = .fill, .height = .fill, .background = th.ink0 });
    defer ui.end(c);
    topBar(s, c);
    hline(c);
    {
        ui.row(c, .{ .width = .fill, .grow = 1 });
        defer ui.end(c);
        rail(s, c);
        vline(c);
        mainArea(s, c);
    }
    if (s.ctx_menu_open) contextMenu(s, c);
    if (s.search_open) searchOverlay(s, c);
    if (s.update_open) updateNotice(s, c);
    if (s.toastText()) |msg| toast(c, msg);
}

fn shortcuts(s: *app.State, c: *ui.Context) void {
    if (c.shortcut(.{ .key = 'k', .cmd = true })) {
        s.search_open = !s.search_open;
        s.search.set("");
        s.search_sel = 0;
    }
    if (c.shortcut(.{ .key = ',', .cmd = true })) s.openSettings(s.settings_tab);
    if (c.shortcut(.{ .key = 'j', .cmd = true }) or c.shortcut(.{ .key = '`', .ctrl = true })) s.term_open = !s.term_open;
    if (c.shortcut(.{ .key = 'r', .cmd = true }) and !s.kube_loading) s.startKube(if (s.kube.context().len > 0) s.kube.context() else null);
    if (c.shortcut(.{ .key = 'r', .cmd = true, .shift = true }) and !s.cloud_loading) s.startCloud(s.cloud.selected_profile, s.cloud.region);
    for (0..9) |i| if (c.shortcut(.{ .key = @intCast('1' + i), .cmd = true })) {
        if (i < s.kube.context_items.len) s.switchContext(s.kube.context_items[i].name);
    };
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        if (s.search_open) s.search_open = false else if (s.update_open) s.update_open = false else if (s.ctx_menu_open) s.ctx_menu_open = false else if (s.setup.open) s.closeSetup();
    }
}

// ---------------------------------------------------------------- top bar

fn topBar(s: *app.State, c: *ui.Context) void {
    var bar = ui.div(c).row().wFull().h(44).gap(10).pr(12).itemsCenter().bg(th.ink0);
    defer bar.end();
    {
        var brand = ui.div(c).row().w(if (s.rail_min) rail_min_w + lights_w else rail_w).hFull().gap(10).pl(lights_w).itemsCenter();
        defer brand.end();
        const mark = logos.active(s.icon);
        _ = ui.image(c, .{ .key = mark.slug, .bytes = mark.small, .size = .{ .w = 22, .h = 22 }, .radius = 5, .label = "Kuberdev" });
        if (!s.rail_min) ui.text(c, "KUBERDEV", .{ .size = 11, .weight = .bold, .mono = true, .color = th.bone });
    }
    // The bar never runs past the window. As it narrows the search box shrinks, down to
    // "Search", then the clock goes, then the context name is cut further.
    const name_style: ui.TextStyle = .{ .size = 12, .weight = .semibold, .mono = true, .color = th.bone };
    const small: ui.TextStyle = .{ .size = 10.5, .mono = true };
    const version = c.print("{s}{s}{s}", .{ shortVersion(s.kube.kubernetes_version), if (regionText(s).len > 0) " · " else "", regionText(s) });
    const live_age = if (s.synced_at_ms > 0) @divTrunc(s.nowMs() - s.synced_at_ms, 1000) else 0;
    const live_text = if (s.kube_loading) "SYNCING" else if (s.synced_at_ms == 0) "NOT LOADED" else c.print("LIVE · synced {d}s ago", .{live_age});
    const secs: u64 = @intCast(@divTrunc(@max(s.nowMs(), 0), 1000));
    const clock = c.print("UTC {d:0>2}:{d:0>2}:{d:0>2}", .{ (secs / 3600) % 24, (secs / 60) % 60, secs % 60 });
    var ctx_name = if (s.kube.context().len > 0) shorten(c, s.kube.context(), 30) else "no context";
    // Brand, seven gaps, the right padding; the context box around its name; the namespace
    // box; the live mark; the Terminal button.
    var left = c.size.w - (if (s.rail_min) rail_min_w + lights_w else rail_w) - 7 * 10 - 12;
    left -= 20 + 8 + 3 * 9 + c.text.width(version, small) + c.text.width("▾", small) + c.text.width(ctx_name, name_style);
    left -= 10 + c.text.width("NS", .{ .size = 10, .weight = .semibold, .mono = true }) + 8 + 190 + 2;
    left -= 6 + 7 + c.text.width(live_text, small);
    left -= 22 + c.text.width("TERMINAL", .{ .size = 10, .weight = .semibold, .mono = true }) + 8 + 30;
    const clock_w = c.text.width(clock, small) + 10;
    const search_w: f32 = std.math.clamp(left - clock_w, 110, 300);
    const show_clock = left - search_w >= clock_w;
    left -= search_w + if (show_clock) clock_w else 0;
    if (left < 0) ctx_name = th.fit(c, ctx_name, name_style, @max(60, c.text.width(ctx_name, name_style) + left));
    // Context: name, provider, version, region.
    {
        const sev = clusterSev(s);
        var ctx = ui.div(c).row().h(30).px(10).gap(9).itemsCenter().control().bg(th.ink1).border(th.rule2).hover(th.ink2);
        defer ctx.end();
        if (ctx.clicked()) s.ctx_menu_open = !s.ctx_menu_open;
        statusSquare(c, sev);
        ui.text(c, ctx_name, name_style);
        th.mono(c, version, 10.5, th.bone3);
        th.mono(c, "▾", 10, th.bone4);
    }
    nsSelect(s, c);
    {
        var search = ui.div(c).row().h(30).w(search_w).px(10).gap(10).itemsCenter().justifyBetween().clip().control().border(th.rule).hover(th.ink1);
        defer search.end();
        if (search.clicked()) {
            s.search_open = true;
            s.search.set("");
            s.search_sel = 0;
        }
        th.mono(c, if (search_w >= 250) "Search objects, AWS, pages" else if (search_w >= 170) "Search objects" else "Search", 12, th.bone4);
        kbd(c, places.cmd ++ "K");
    }
    var spacer = ui.div(c).grow();
    spacer.end();
    {
        var live = ui.div(c).row().gap(7).itemsCenter();
        defer live.end();
        var dot = ui.div(c).size(6, 6).bg(if (s.loading()) th.warn else th.sig);
        dot.end();
        th.mono(c, live_text, 10.5, th.bone3);
    }
    if (show_clock) th.mono(c, clock, 10.5, th.bone3);
    {
        var term = ui.div(c).row().h(28).px(11).gap(8).itemsCenter().control().bg(if (s.term_open) th.sig.alpha(0.12) else th.ink1).border(if (s.term_open) th.sig.alpha(0.45) else th.rule2).hover(th.ink2);
        defer term.end();
        if (term.clicked()) s.term_open = !s.term_open;
        th.label(c, "Terminal", if (s.term_open) th.sig else th.bone2);
        kbd(c, "⌃`");
    }
}

fn kbd(c: *ui.Context, text: []const u8) void {
    var k = ui.div(c).px(4).py(1).border(th.rule2);
    defer k.end();
    th.mono(c, text, 10, th.bone4);
}

fn statusSquare(c: *ui.Context, sev: topology.Sev) void {
    var sq = ui.div(c).size(8, 8).bg(if (sev == .ok) th.ink0 else th.sevColor(sev)).border(if (sev == .ok) th.bone3 else th.sevColor(sev));
    sq.end();
}

fn regionText(s: *const app.State) []const u8 {
    if (app.eksRegion(s.currentServer())) |r| return r;
    return s.cloud.region;
}

/// "v1.36.5-eks-91f89a9" → "v1.36.5".
fn shortVersion(v: []const u8) []const u8 {
    const dash = std.mem.indexOfScalar(u8, v, '-') orelse return v;
    return v[0..dash];
}

/// Middle-truncates long names ("teleport.onfi…helm-onfi").
pub fn shorten(c: *ui.Context, t: []const u8, max: usize) []const u8 {
    if (t.len <= max) return t;
    const tail = max / 2;
    return c.print("{s}…{s}", .{ t[0 .. max - tail - 1], t[t.len - tail ..] });
}

fn clusterSev(s: *app.State) topology.Sev {
    const g = s.fullGraph() orelse return .ok;
    var sev: topology.Sev = .ok;
    for (g.issues) |iss| sev = sev.worst(iss.sev);
    return sev;
}

fn nsSelect(s: *app.State, c: *ui.Context) void {
    const items = s.kube.namespace_items;
    const options = c.alloc().alloc([]const u8, items.len + 1) catch return;
    options[0] = "all namespaces";
    var index: usize = 0;
    for (items, 0..) |n, i| {
        options[i + 1] = n.name;
        if (s.ns_len > 0 and std.mem.eql(u8, n.name, s.namespace())) index = i + 1;
    }
    var row = ui.div(c).row().h(30).pl(10).gap(8).itemsCenter().bg(th.ink1).border(th.rule2);
    defer row.end();
    th.label(c, "NS", th.bone3);
    if (ui.select(c, &index, options, &s.ns_select, .{ .width = .{ .px = 190 }, .label = "Namespace filter" }).changed) {
        s.setNamespace(if (index == 0) "" else options[index]);
    }
}

// ---------------------------------------------------------------- rail

const Sub = struct { label: []const u8, count: ?usize = null, sev: topology.Sev = .ok, on: bool, hit: *bool };

fn rail(s: *app.State, c: *ui.Context) void {
    var r = ui.div(c).column().w(if (s.rail_min) rail_min_w else rail_w).hFull().pt(12).pb(10).bg(th.ink0);
    defer r.end();
    var body = ui.div(c).column().wFull().grow().scrollY();
    {
        defer body.end();
        // at-a-glance rail sections go here
        if (section(s, c, "gf.nav.overview", "Overview", s.route == .overview, null, false)) s.go(.overview);
        if (section(s, c, "gf.nav.resources", "Resources", s.route == .resources, .resources, resAlert(s))) s.go(.resources);
        if (open(s, .resources)) for (app.res_labels, 0..) |label, i| {
            const tab: app.ResTab = @fromBackingInt(@intCast(i));
            const cnt = resCount(s, tab);
            if (subItem(c, label, cnt.n, cnt.sev, s.route == .resources and s.res_tab == tab)) {
                s.go(.resources);
                s.res_tab = tab;
            }
        };
        gap(c);
        if (section(s, c, "gf.nav.topology", "Topology", s.route == .topology, .topology, topoAlert(s))) s.go(.topology);
        if (open(s, .topology)) {
            var n_issues: usize = 0;
            var isev: topology.Sev = .ok;
            if (s.fullGraph()) |g| {
                n_issues = g.issues.len;
                for (g.issues) |iss| isev = isev.worst(iss.sev);
            }
            if (subItem(c, "Chain", n_issues, isev, s.route == .topology and s.topo_tab == .chain)) {
                s.go(.topology);
                s.topo_tab = .chain;
            }
            if (subItem(c, "Compare clusters", s.kube.context_items.len, .ok, s.route == .topology and s.topo_tab == .compare)) {
                s.go(.topology);
                s.topo_tab = .compare;
            }
        }
        gap(c);
        if (section(s, c, "gf.nav.aws", "AWS", s.route == .aws, .aws, false)) s.go(.aws);
        if (open(s, .aws)) for (app.aws_labels, 0..) |label, i| {
            const tab: app.AwsTab = @fromBackingInt(@intCast(i));
            if (subItem(c, label, awsCount(s, tab), .ok, s.route == .aws and s.aws_tab == tab)) {
                s.go(.aws);
                s.aws_tab = tab;
            }
        };
        // dashboards rail sections go here
        dash_page.pump(s);
        gap(c);
        if (section(s, c, "gf.nav.dashboards", "Dashboards", s.route == .dashboards, .dashboards, dash_page.needsLook(s))) s.go(.dashboards);
        if (open(s, .dashboards)) for (dash_page.railItems(s, c)) |it| {
            if (subItem(c, it.label, it.count, it.sev, it.on)) dash_page.openItem(s, it.index);
        };
    }
    hline(c);
    var foot = ui.div(c).column().wFull().px(if (s.rail_min) 8 else 12).pt(10).gap(6);
    defer foot.end();
    if (s.update_latest) |*m| {
        var up = ui.div(c).row().gap(6).px(4).py(2).itemsCenter().control();
        defer up.end();
        if (up.clicked()) s.update_open = true;
        th.mono(c, if (s.rail_min) "↑" else if (s.update_ready) c.print("update · {s} ready to install", .{m.version()}) else c.print("update · {s} is out", .{m.version()}), 10.5, if (s.update_ready) th.sig else th.warn);
    }
    // Collapse and Settings share the last line (stacked when the rail is collapsed). Settings
    // lives here rather than in the top bar, which a long context name already fills.
    const line = ui.div(c).wFull().gap(4).itemsCenter().justifyBetween();
    var last = if (s.rail_min) line.column() else line.row();
    defer last.end();
    if (footButton(c, if (s.rail_min) "gf.sidebar.open" else "gf.sidebar", if (s.rail_min) "" else "Collapse", false)) s.rail_min = !s.rail_min;
    if (footButton(c, "gf.settings", if (s.rail_min) "" else "Settings", s.route == .settings and !s.setup.open)) s.openSettings(s.settings_tab);
}

/// A rail section is drawn open: the rail is wide and the section is not folded.
fn open(s: *const app.State, r: app.RailSection) bool {
    return !s.rail_min and !s.rail_closed.contains(r);
}

/// Collapse or Settings at the rail's foot: an 18 pt icon and a label.
fn footButton(c: *ui.Context, icon: []const u8, label: []const u8, on: bool) bool {
    var b = ui.div(c).row().gap(8).px(8).h(34).itemsCenter().control().bg(if (on) th.ink2 else th.ink0).hover(th.ink1);
    defer b.end();
    ui.icon(c, icon, .{ .size = 18, .color = if (on) th.sig else th.bone2 });
    if (label.len > 0) ui.text(c, th.upper(c, label), .{ .size = 11, .weight = .semibold, .mono = true, .color = if (on) th.sig else th.bone2 });
    return b.clicked();
}

fn gap(c: *ui.Context) void {
    var g = ui.div(c).h(10);
    g.end();
}

/// A section heading: a click opens its page. The chevron beside it folds its pages away or
/// brings them back (sections with pages only, and only in the wide rail).
fn section(s: *app.State, c: *ui.Context, icon: []const u8, label: []const u8, on: bool, fold: ?app.RailSection, alert: bool) bool {
    if (s.rail_min) {
        // Collapsed: the icon alone, a lime edge on the open section, a red dot where something
        // fails (the counts are hidden), and the name on hover.
        var b = ui.div(c).row().wFull().h(46).center().control().bg(if (on) th.ink2 else th.ink0).hover(th.ink1);
        defer b.end();
        const clicked = b.clicked();
        if (on) {
            var edge = ui.div(c).absolute().offset(0, 10).size(2, 26).bg(th.sig);
            edge.end();
        }
        ui.icon(c, icon, .{ .size = 20, .color = if (on) th.sig else th.bone3 });
        if (alert) {
            var badge = ui.div(c).absolute().offset(rail_min_w / 2 + 6, 10).size(7, 7).roundedFull().bg(th.crit).border(th.ink0);
            badge.end();
        }
        ui.tooltip(c, b.interaction(), label);
        return clicked;
    }
    var h = ui.div(c).row().wFull().itemsCenter().hover(th.ink1);
    defer h.end();
    var head = ui.div(c).row().grow().gap(11).pl(16).py(9).itemsCenter().control();
    const clicked = head.clicked();
    if (on) {
        // Absolute boxes start at the parent's content origin, inside its padding: step back out
        // over the 16 pt left padding to reach the rail's edge, and up over nothing (centred).
        var edge = ui.div(c).absolute().offset(-16, -1).size(2, 18).bg(th.sig);
        edge.end();
    }
    ui.icon(c, icon, .{ .size = 16, .color = if (on) th.sig else th.bone3 });
    th.label(c, label, if (on) th.bone else th.bone3);
    head.end();
    if (fold) |r| {
        const closed = s.rail_closed.contains(r);
        var chev = ui.div(c).w(36).h(32).center().control();
        defer chev.end();
        if (chev.clicked()) s.toggleRailSection(r);
        ui.icon(c, if (closed) "chevron.right" else "chevron.down", .{ .size = 12, .color = th.bone4 });
    }
    // A folded section opens again when its heading is clicked.
    if (clicked) if (fold) |r| if (s.rail_closed.contains(r)) s.toggleRailSection(r);
    return clicked;
}

/// Something in Resources is failing: a red dot on its icon in the collapsed rail.
fn resAlert(s: *app.State) bool {
    if (!s.rail_min) return false;
    for (std.meta.tags(app.ResTab)) |t| if (resCount(s, t).sev == .crit) return true;
    return false;
}

/// An issue path is failing: a red dot on Topology's icon in the collapsed rail.
fn topoAlert(s: *app.State) bool {
    if (!s.rail_min) return false;
    const g = s.fullGraph() orelse return false;
    for (g.issues) |iss| if (iss.sev == .crit) return true;
    return false;
}

fn subItem(c: *ui.Context, label: []const u8, count: ?usize, sev: topology.Sev, on: bool) bool {
    var row = ui.div(c).row().wFull().pl(42).pr(14).py(5).itemsCenter().justifyBetween().control().bg(if (on) th.ink2 else th.ink0).hover(th.ink1);
    defer row.end();
    const clicked = row.clicked();
    if (on) {
        // Inside the row's 42 pt left padding: 16 pt from the rail's edge, level with the text.
        var tick = ui.div(c).absolute().offset(-26, 8).size(16, 1).bg(th.sig);
        tick.end();
    }
    ui.text(c, label, .{ .size = 12.5, .color = if (on) th.bone else th.bone3 });
    if (count) |n| th.mono(c, c.print("{d}", .{n}), 10.5, if (sev == .ok) th.bone4 else th.sevColor(sev));
    return clicked;
}

const Count = struct { n: usize, sev: topology.Sev = .ok };

fn resCount(s: *app.State, tab: app.ResTab) Count {
    const k = &s.kube;
    var n: usize = 0;
    var sev: topology.Sev = .ok;
    switch (tab) {
        .pods => for (k.pod_items) |p| if (s.inNamespace(p.namespace)) {
            n += 1;
            if (p.oom_killed or p.status_reason.len > 0) sev = sev.worst(.crit) else if (p.ready_containers < p.containers) sev = sev.worst(.warn);
        },
        .nodes => {
            n = k.node_items.len;
            for (k.node_items) |node| if (!node.ready or node.pressure.len > 0) {
                sev = sev.worst(.warn);
            };
        },
        .namespaces => n = if (s.ns_len == 0) k.namespace_items.len else 1,
        .network => {
            for (k.network_items) |x| if (s.inNamespace(x.namespace) and std.mem.eql(u8, x.kind, "Service")) {
                n += 1;
            };
            for (k.ingress_items) |x| if (s.inNamespace(x.namespace)) {
                n += 1;
            };
        },
        .configmaps => for (k.config_map_items) |x| if (s.inNamespace(x.namespace)) {
            n += 1;
        },
        .secrets => for (k.secret_items) |x| if (s.inNamespace(x.namespace)) {
            n += 1;
        },
        .events => for (k.event_items) |x| if (s.inNamespace(x.namespace) and std.mem.eql(u8, x.event_type, "Warning")) {
            n += 1;
            sev = .warn;
        },
        .storage => for (k.storage_items) |x| if (std.mem.eql(u8, x.kind, "PersistentVolumeClaim") and s.inNamespace(x.namespace)) {
            n += 1;
        },
        .autoscaling => for (k.autoscaler_items) |x| if (s.inNamespace(x.namespace)) {
            n += 1;
        },
        .workloads => for (k.workload_items) |x| if (s.inNamespace(x.namespace) and !std.mem.eql(u8, x.kind, "ReplicaSet")) {
            n += 1;
            if (x.ready < x.desired) sev = sev.worst(.warn);
        },
    }
    return .{ .n = n, .sev = sev };
}

fn awsCount(s: *const app.State, tab: app.AwsTab) usize {
    const inv = &s.cloud.inventory;
    return switch (tab) {
        .lb => inv.load_balancers.len,
        .tg => inv.target_groups.len,
        .acm => inv.certificates.len,
        .net => inv.subnets.len,
        .dns => inv.records.len,
    };
}

// ---------------------------------------------------------------- main area

fn mainArea(s: *app.State, c: *ui.Context) void {
    ui.column(c, .{ .width = .fill, .height = .fill, .grow = 1 });
    defer ui.end(c);
    if (s.term_open) {
        s.terminals.ensureTab();
        var split = ui.split(c, &s.term_split, .{ .vertical = true, .percent = true, .min = 140 });
        page(s, c);
        split.second();
        drawer(s, c);
        _ = split.end();
    } else page(s, c);
}

fn page(s: *app.State, c: *ui.Context) void {
    ui.column(c, .{ .width = .fill, .height = .fill });
    defer ui.end(c);
    if (s.kube.teleport_proxy.len > 0 and !s.kube_loading) teleportBar(s, c);
    if (s.setup.open) {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .padding = .{ .top = 22, .left = 28, .right = 28, .bottom = 48 }, .gap = 0, .background = th.ink0, .selectable = true });
        defer ui.end(c);
        setup.draw(s, c);
        return;
    }
    if (s.route == .topology and s.topo_tab == .chain) {
        ui_topology.draw(s, c);
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .padding = .{ .top = 22, .left = 28, .right = 28, .bottom = 48 }, .gap = 0, .background = th.ink0, .selectable = true });
    defer ui.end(c);
    switch (s.route) {
        // at-a-glance pages go here
        .overview => overview.draw(s, c),
        .resources => resources.draw(s, c),
        .topology => compare.draw(s, c),
        .aws => aws_page.draw(s, c),
        // dashboards pages go here
        .dashboards => dash_page.draw(s, c),
        .settings => settings_page.draw(s, c),
    }
}

/// Over every page while the current context's Teleport session has expired.
fn teleportBar(s: *app.State, c: *ui.Context) void {
    const waiting = s.teleport_waiting.load(.acquire);
    var bar = ui.div(c).row().wFull().px(28).py(10).gap(16).itemsCenter().bg(th.warn.alpha(0.08)).border(th.warn.alpha(0.45));
    defer bar.end();
    th.label(c, "Teleport", th.warn);
    {
        var text = ui.div(c).grow();
        defer text.end();
        const host = teleport.host(s.kube.teleport_proxy);
        ui.text(c, if (waiting)
            c.print("Finish signing in to {s} in your browser. Kuberdev loads {s} as soon as the session is valid.", .{ host, s.kube.context() })
        else
            c.print("Your sign-in to {s} has expired, so {s} was not loaded. Sign in once and Kuberdev loads it.", .{ host, s.kube.context() }), .{ .size = 12, .color = th.bone2, .wrap = true });
    }
    if (th.button(c, if (waiting) "Sign in again" else "Sign in to Teleport", !waiting)) s.signInTeleport();
}

fn drawer(s: *app.State, c: *ui.Context) void {
    ui.column(c, .{ .width = .fill, .height = .fill, .background = th.ink0 });
    defer ui.end(c);
    {
        var head = ui.div(c).row().wFull().h(32).gap(8).px(10).itemsCenter().bg(th.ink0).border(th.rule);
        defer head.end();
        s.terminals.tabsView(c);
        var spacer = ui.div(c).grow();
        spacer.end();
        th.mono(c, "TABS · DRAG THE DIVIDER TO RESIZE · ⌃C STOPS", 10, th.bone4);
        var hide = ui.div(c).px(8).py(4).control().hover(th.ink2);
        if (hide.clicked()) s.term_open = false;
        th.mono(c, "▾", 12, th.bone3);
        hide.end();
    }
    ui.column(c, .{ .width = .fill, .grow = 1, .background = th.ink0 });
    s.terminals.terminalView(c);
    ui.end(c);
}

// ---------------------------------------------------------------- overlays

fn contextMenu(s: *app.State, c: *ui.Context) void {
    var menu = ui.div(c).absolute().offset((if (s.rail_min) rail_min_w + lights_w else rail_w) + 10, 42).w(380).column().py(6).bg(th.ink1).border(th.rule2);
    defer menu.end();
    _ = menu.interaction();
    for (s.kube.context_items, 0..) |ctx, i| {
        const on = std.mem.eql(u8, ctx.name, s.kube.context());
        var row = ui.div(c).row().wFull().gap(10).px(14).py(9).itemsCenter().control().hover(th.ink2);
        defer row.end();
        if (row.clicked()) s.switchContext(ctx.name);
        statusSquare(c, .ok);
        // The menu is 380 wide: what is left after the square and the ⌘ key, so a long name or
        // server ends in "…" inside it.
        const text_w = 290;
        var col = ui.div(c).column().grow().gap(3);
        const name_style: ui.TextStyle = .{ .size = 12, .mono = true, .color = if (on) th.sig else th.bone };
        ui.text(c, th.fit(c, ctx.name, name_style, text_w), name_style);
        const server_style: ui.TextStyle = .{ .size = 10, .mono = true, .color = th.bone4 };
        ui.text(c, th.fit(c, if (ctx.server.len > 0) ctx.server else ctx.cluster, server_style, text_w), server_style);
        col.end();
        if (i < 9) th.mono(c, c.print(places.cmd ++ "{d}", .{i + 1}), 10, th.bone4);
    }
    var line = ui.div(c).wFull().h(1).bg(th.rule);
    line.end();
    var add = ui.div(c).row().wFull().gap(10).px(14).py(9).itemsCenter().control().hover(th.ink2);
    if (add.clicked()) s.openSetup(.kubeconfig);
    th.mono(c, "+", 12, th.sig);
    menuItem(c, "Add cluster", "A kubeconfig file, Teleport, EKS, GKE or AKS");
    add.end();
    var manage = ui.div(c).row().wFull().gap(10).px(14).py(9).itemsCenter().control().hover(th.ink2);
    defer manage.end();
    if (manage.clicked()) s.openSettings(.clusters);
    th.mono(c, "≡", 12, th.bone3);
    menuItem(c, "Manage sources", "Paths and context names only");
}

/// A menu row's text: a title, and a faint line under it that wraps inside the menu.
fn menuItem(c: *ui.Context, title: []const u8, sub: []const u8) void {
    var col = ui.div(c).column().grow().gap(2);
    defer col.end();
    ui.text(c, title, .{ .size = 12, .mono = true, .color = th.bone2 });
    ui.text(c, sub, .{ .size = 10.5, .mono = true, .color = th.bone4, .wrap = true });
}

/// The notice for a newer release: its version, what changed, and one button that installs it
/// (or opens the release page when the app cannot replace itself). It opens by itself once for
/// each release; after that the rail's "update" line and Settings bring it back.
fn updateNotice(s: *app.State, c: *ui.Context) void {
    const m = &(s.update_latest orelse return);
    const busy = s.update_phase == .installing;
    const fetching = s.update_phase == .downloading;
    var back = ui.div(c).absolute().wFull().hFull().column().itemsCenter().pt(110).bg(th.ink0.alpha(0.74));
    defer back.end();
    if (back.clicked() and !busy) s.update_open = false;
    var dlg = ui.div(c).column().w(540).bg(th.ink1).border(th.rule2);
    defer dlg.end();
    _ = dlg.interaction();
    {
        var head = ui.div(c).row().wFull().px(18).py(11).itemsCenter().justifyBetween().border(th.rule);
        defer head.end();
        th.label(c, if (s.update_ready) "Update ready" else "Update available", if (s.update_ready) th.sig else th.warn);
        th.mono(c, if (m.date().len > 0) c.print("released {s}", .{m.date()}) else "", 10, th.bone4);
    }
    {
        var body = ui.div(c).column().wFull().px(18).pt(16).pb(6).gap(14);
        defer body.end();
        {
            var title = ui.div(c).row().gap(12).itemsEnd();
            defer title.end();
            th.num(c, c.print("KUBERDEV {s}", .{m.version()}), 32, th.bone);
            th.mono(c, c.print("you have {s}", .{s.version}), 11, th.bone3);
        }
        if (m.note_count > 0) {
            var notes = ui.div(c).column().wFull().gap(8);
            defer notes.end();
            th.label(c, "What changed", th.bone3);
            for (0..m.note_count) |i| {
                var line = ui.div(c).row().wFull().gap(10);
                defer line.end();
                th.mono(c, "–", 12, th.sig);
                var text = ui.div(c).grow();
                defer text.end();
                ui.text(c, m.note(i), .{ .size = 12.5, .color = th.bone2, .wrap = true });
            }
        }
        if (s.update_error.len > 0 and !busy) {
            var failed = ui.div(c).wFull().px(10).py(8).border(th.crit.alpha(0.5));
            defer failed.end();
            ui.text(c, s.update_error, .{ .size = 12, .color = th.crit, .wrap = true });
        }
    }
    const can_install = s.updateInstallable();
    var foot = ui.div(c).row().wFull().px(18).py(14).gap(10).itemsCenter().justifyBetween();
    defer foot.end();
    {
        var hint = ui.div(c).grow();
        defer hint.end();
        const text = if (busy) switch (s.update_stage.load(.acquire)) {
            .downloading => "Downloading…",
            .verifying => "Checking the download…",
            .installing => "Installing…",
        } else if (fetching)
            "Downloading in the background. Keep working: a notification says when it is ready."
        else if (s.update_ready)
            "Downloaded and checked. Installing takes a few seconds, then Kuberdev restarts."
        else if (can_install) "Kuberdev restarts when it is done." else if (builtin.os.tag == .macos) "Opens the release page. Drag the new app onto Applications." else "Opens the release page. Download the package for this computer and install it.";
        ui.text(c, text, .{ .size = 11.5, .color = if (busy or s.update_ready) th.sig else th.bone3, .wrap = true });
    }
    if (busy) return;
    if (th.button(c, "Later", false)) s.update_open = false;
    if (fetching) return;
    if (can_install) {
        if (th.button(c, if (s.update_error.len > 0) "Try again" else "Install and restart", true)) s.installUpdate();
    } else if (th.button(c, "Open release page", true)) {
        s.openReleasePage();
        s.update_open = false;
    }
}

fn toast(c: *ui.Context, msg: []const u8) void {
    var layer = ui.div(c).absolute().wFull().hFull().column().itemsCenter().justifyEnd().pb(26);
    defer layer.end();
    var t = ui.div(c).px(12).py(8).bg(th.bone);
    defer t.end();
    ui.text(c, msg, .{ .size = 11, .weight = .semibold, .mono = true, .color = th.ink0 });
}

const Hit = struct { kind: []const u8, icon: ?[]const u8, name: []const u8, sev: topology.Sev, action: union(enum) { route: app.Route, settings: app.SettingsTab, res: app.ResTab, aws: app.AwsTab, compare, add, setup, terminal, context: []const u8, issue: []const u8, node: []const u8 } };

fn searchOverlay(s: *app.State, c: *ui.Context) void {
    var back = ui.div(c).absolute().wFull().hFull().column().itemsCenter().pt(110).bg(th.ink0.alpha(0.74));
    defer back.end();
    if (back.clicked()) s.search_open = false;
    var dlg = ui.div(c).column().w(640).bg(th.ink1).border(th.rule2);
    defer dlg.end();
    _ = dlg.interaction();
    {
        var sq = ui.div(c).row().wFull().gap(10).px(14).h(48).itemsCenter().border(th.rule);
        defer sq.end();
        th.label(c, "Find", th.bone3);
        _ = ui.textField(c, &s.search, .{ .placeholder = "pod, service, ALB, certificate, page", .width = .fill });
        kbd(c, "esc");
    }
    const hits = searchHits(s, c);
    if (c.shortcut(.{ .key = ui.Shortcut.down })) s.search_sel = @min(s.search_sel + 1, if (hits.len > 0) hits.len - 1 else 0);
    if (c.shortcut(.{ .key = ui.Shortcut.up })) s.search_sel -|= 1;
    var picked: ?Hit = null;
    if (c.shortcut(.{ .key = ui.Shortcut.enter }) and s.search_sel < hits.len) picked = hits[s.search_sel];
    {
        var list = ui.div(c).column().wFull().maxH(460).scrollY().py(6);
        defer list.end();
        if (hits.len == 0) {
            var none = ui.div(c).px(14).py(14);
            th.mono(c, "No match. Try a pod, service, ALB, or certificate name.", 11, th.bone3);
            none.end();
        }
        for (hits, 0..) |h, i| {
            var row = ui.div(c).row().wFull().gap(12).px(14).py(8).itemsCenter().control().bg(if (i == s.search_sel) th.ink3 else th.ink1).hover(th.ink2);
            defer row.end();
            if (row.clicked()) picked = h;
            var kcol = ui.div(c).row().w(130).gap(6).itemsCenter();
            if (h.icon) |name| ui.icon(c, name, .{ .size = 12, .color = th.bone3 });
            th.label(c, h.kind, th.bone4);
            kcol.end();
            var ncol = ui.div(c).grow().clip();
            ui.text(c, h.name, .{ .size = 12, .mono = true, .color = if (h.sev == .ok) th.bone2 else th.sevColor(h.sev) });
            ncol.end();
            if (i == s.search_sel) th.label(c, switch (h.action) {
                .issue, .node => "Trace →",
                else => "Open →",
            }, th.sig);
        }
    }
    {
        var foot = ui.div(c).row().wFull().gap(16).px(14).py(9).border(th.rule);
        defer foot.end();
        th.mono(c, "↑↓ move", 10, th.bone4);
        th.mono(c, "⏎ open", 10, th.bone4);
        th.mono(c, "objects open in the chain", 10, th.bone4);
    }
    if (picked) |h| {
        s.search_open = false;
        switch (h.action) {
            .route => |r| s.go(r),
            .settings => |t| s.openSettings(t),
            .res => |t| {
                s.go(.resources);
                s.res_tab = t;
            },
            .aws => |t| {
                s.go(.aws);
                s.aws_tab = t;
            },
            .compare => {
                s.go(.topology);
                s.topo_tab = .compare;
            },
            .add => s.openSetup(.kubeconfig),
            .setup => s.openSetup(.welcome),
            .terminal => s.term_open = true,
            .context => |name| s.switchContext(name),
            .issue => |id| {
                if (s.setup.open) s.closeSetup();
                s.traceIssue(id);
            },
            .node => |id| {
                if (s.setup.open) s.closeSetup();
                s.trace(id);
            },
        }
    }
}

/// Pages, actions, contexts, issues, and every object in the chain; names that start with the
/// first word rank first.
fn searchHits(s: *app.State, c: *ui.Context) []const Hit {
    var out: std.ArrayList(Hit) = .empty;
    const a = c.alloc();
    const q = std.mem.trim(u8, s.search.text(), " \t");
    var lower_buf: [128]u8 = undefined;
    const ql = std.ascii.lowerString(lower_buf[0..@min(q.len, lower_buf.len)], q[0..@min(q.len, lower_buf.len)]);
    const pages = [_]struct { []const u8, Hit }{
        .{ "overview", .{ .kind = "Page", .icon = null, .name = "Overview", .sev = .ok, .action = .{ .route = .overview } } },
        .{ "topology chain", .{ .kind = "Page", .icon = null, .name = "Topology · Chain", .sev = .ok, .action = .{ .route = .topology } } },
        .{ "topology compare clusters", .{ .kind = "Page", .icon = null, .name = "Topology · Compare clusters", .sev = .ok, .action = .compare } },
        .{ "settings clusters sources kubeconfig", .{ .kind = "Page", .icon = null, .name = "Settings · Clusters", .sev = .ok, .action = .{ .settings = .clusters } } },
        .{ "settings general appearance icon updates", .{ .kind = "Page", .icon = null, .name = "Settings · General", .sev = .ok, .action = .{ .settings = .general } } },
        .{ "settings environment tools kubectl aws logs", .{ .kind = "Page", .icon = null, .name = "Settings · Environment", .sev = .ok, .action = .{ .settings = .environment } } },
        .{ "settings plugins slack signoz", .{ .kind = "Page", .icon = null, .name = "Settings · Plugins", .sev = .ok, .action = .{ .settings = .plugins } } },
        .{ "add cluster kubeconfig", .{ .kind = "Action", .icon = null, .name = "Add cluster", .sev = .ok, .action = .add } },
        .{ "setup guide teleport tour", .{ .kind = "Action", .icon = null, .name = "Setup guide", .sev = .ok, .action = .setup } },
        .{ "open terminal", .{ .kind = "Action", .icon = null, .name = "Open terminal", .sev = .ok, .action = .terminal } },
    };
    for (pages) |p| if (matches(p[0], ql)) out.append(a, p[1]) catch {};
    for (app.res_labels, 0..) |label, i| {
        const key = c.print("resources {s}", .{label});
        if (matches(key, ql)) out.append(a, .{ .kind = "Page", .icon = null, .name = c.print("Resources · {s}", .{label}), .sev = .ok, .action = .{ .res = @fromBackingInt(@intCast(i)) } }) catch {};
    }
    for (app.aws_labels, 0..) |label, i| {
        const key = c.print("aws {s}", .{label});
        if (matches(key, ql)) out.append(a, .{ .kind = "Page", .icon = null, .name = c.print("AWS · {s}", .{label}), .sev = .ok, .action = .{ .aws = @fromBackingInt(@intCast(i)) } }) catch {};
    }
    for (s.kube.context_items) |ctx| {
        if (matches(c.print("context {s}", .{ctx.name}), ql)) out.append(a, .{ .kind = "Context", .icon = null, .name = ctx.name, .sev = .ok, .action = .{ .context = ctx.name } }) catch {};
    }
    if (s.fullGraph()) |g| {
        for (g.issues) |iss| if (ql.len == 0 or matches(iss.title, ql)) out.append(a, .{ .kind = "Issue", .icon = null, .name = iss.title, .sev = iss.sev, .action = .{ .issue = iss.id } }) catch {};
        if (ql.len > 0) {
            var first: std.ArrayList(Hit) = .empty;
            var rest: std.ArrayList(Hit) = .empty;
            const lead = if (std.mem.indexOfScalar(u8, ql, ' ')) |sp| ql[0..sp] else ql;
            for (g.nodes) |*n| {
                const hay = c.print("{s} {s} {s}", .{ n.kind.label(), n.title, n.namespace });
                if (!matches(hay, ql)) continue;
                const hit: Hit = .{ .kind = n.kind.label(), .icon = n.kind.icon(), .name = if (n.namespace.len > 0) c.print("{s}  · ns/{s}", .{ n.title, n.namespace }) else n.title, .sev = n.sev, .action = .{ .node = n.id } };
                var tl: [128]u8 = undefined;
                const title_l = std.ascii.lowerString(tl[0..@min(n.title.len, tl.len)], n.title[0..@min(n.title.len, tl.len)]);
                if (std.mem.startsWith(u8, title_l, lead)) first.append(a, hit) catch {} else rest.append(a, hit) catch {};
                if (first.items.len + rest.items.len >= 60) break;
            }
            out.insertSlice(a, 0, first.items) catch {};
            out.appendSlice(a, rest.items) catch {};
        }
    }
    if (out.items.len > 60) out.items.len = 60;
    if (s.search_sel >= out.items.len) s.search_sel = if (out.items.len > 0) out.items.len - 1 else 0;
    return out.items;
}

/// Every word of `q` (lowercase) appears in `hay` (any case).
fn matches(hay: []const u8, q: []const u8) bool {
    if (q.len == 0) return true;
    var words = std.mem.tokenizeScalar(u8, q, ' ');
    while (words.next()) |w| if (!containsIgnoreCase(hay, w)) return false;
    return true;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

pub fn hline(c: *ui.Context) void {
    var d = ui.div(c).wFull().h(1).bg(th.rule);
    d.end();
}

pub fn vline(c: *ui.Context) void {
    var d = ui.div(c).w(1).hFull().bg(th.rule);
    d.end();
}
