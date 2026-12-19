//! Kuberdev: native macOS Kubernetes and AWS workspace, written in Zig.
const std = @import("std");
const builtin = @import("builtin");
const places = @import("places.zig");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const app = @import("app_state.zig");
const shell = @import("ui_shell.zig");
const gf_icons = @import("gf_icons.zig");
const logos = @import("logos.zig");
const plugin_jobs = @import("plugin_jobs.zig");
const process = @import("process.zig");
const ui_topology = @import("ui_topology.zig");
const log = @import("log.zig");
const ui_theme = @import("ui_theme.zig");
const style = @import("style.zig");
// at-a-glance pages go here

// dashboards pages go here

const version = @import("build_options").version;

/// Crashes write their stack traces into the session log: the segfault handler runs in release
/// builds too, and std.log and panics go to the log.
pub const std_options: std.Options = .{
    .enable_segfault_handler = true,
    .log_level = .info,
    .logFn = log.stdLog,
};
pub const panic = std.debug.FullPanic(log.panicked);

/// What the log last saw, so each change of page, scope or context is logged once.
const Seen = struct {
    route: app.Route = .overview,
    res_tab: app.ResTab = .pods,
    aws_tab: app.AwsTab = .lb,
    topo_tab: app.TopoTab = .chain,
    ns_buf: [253]u8 = undefined,
    ns_len: usize = 0,
    term_open: bool = false,
    search_open: bool = false,
    setup_open: bool = false,
    settings_tab: app.SettingsTab = .general,
    frames: u64 = 0,
    slow_logged_ms: i64 = 0,
    scale: f32 = 0,
};
var seen: Seen = .{};
/// KUBERDEV_FRAME_LOG=<ms>: every frame that costs at least this much is logged (speed work).
var frame_log_ms: f64 = 0;

fn view(s: *app.State, c: *myzig.ui.Context) void {
    seen.frames += 1;
    if (seen.frames == 1) log.info("ui", "first frame after {d} ms · window {d:.0}×{d:.0} pt at {d:.0}x", .{ log.uptimeMs(), c.size.w, c.size.h, c.scale });
    if (seen.scale != c.scale) {
        if (seen.scale != 0) log.info("ui", "display scale changed {d:.0}x → {d:.0}x", .{ seen.scale, c.scale });
        seen.scale = c.scale;
    }
    // The last frame's cost: slow frames are logged with what was on screen.
    const st = c.stats;
    const total = st.build_ms + st.layout_ms + st.paint_ms;
    pace.add(s, st, total);
    if (total > 150 and log.nowMs() - seen.slow_logged_ms > 5000) {
        seen.slow_logged_ms = log.nowMs();
        log.warn("ui", "slow frame {d:.0} ms (build {d:.0}, layout {d:.0}, paint {d:.0}) · {d} boxes · page {s}", .{ total, st.build_ms, st.layout_ms, st.paint_ms, st.nodes, pageName(s) });
    } else if (frame_log_ms > 0 and total >= frame_log_ms) {
        log.info("ui", "frame {d:.1} ms (build {d:.1}, layout {d:.1}, paint {d:.1}) · {d} boxes · page {s}", .{ total, st.build_ms, st.layout_ms, st.paint_ms, st.nodes, pageName(s) });
    }
    logChanges(s);
    dropStaleAtlasCopy(c);
    shell.view(s, c);
    style.restyle(c);
}

var atlas_side: u32 = 0;

/// Works around a crash in myzig 0.1.28 (the "closes by itself" on the chain view).
///
/// The first frame runs inside `setContentView:`, before the window's surface points the picture
/// atlas at the GPU, so the brand mark is packed into a 512 × 512 copy in memory. The surface then
/// sets the GPU sink without letting that copy go. From there every picture goes to the GPU only,
/// but `Renderer.syncImages` still uploads from the stale copy, at the atlas's current side: once
/// the atlas has doubled, it reads 4 MB or 16 MB out of a 1 MB buffer and the app dies in
/// `replaceRegion:` (EXC_BAD_ACCESS; 12 crash reports on 10 Dec 2026).
///
/// `useSink` is the framework's own way to hand the atlas to the GPU: it writes every packed
/// picture to the texture and frees the copy, after which `syncImages` has nothing to upload.
fn dropStaleAtlasCopy(c: *myzig.ui.Context) void {
    const im = &c.text.images;
    if (im.side != atlas_side) {
        if (atlas_side != 0 and im.side > atlas_side) log.info("ui", "picture atlas grew {d} → {d} px · {d} pictures", .{ atlas_side, im.side, im.entries.count() });
        atlas_side = im.side;
    }
    const sink = im.sink orelse return;
    if (im.pixels.len == 0) return;
    log.info("ui", "picture atlas handed to the GPU · freed a stale {d} KB copy", .{im.pixels.len / 1024});
    im.useSink(sink);
}

/// Frame cost per page, for speed work: one line when the page changes and every 300 frames,
/// "frames topology/chain · 300 · avg 3.1 ms · worst 9.4 ms · build 1.2 layout 1.4 paint 0.5 · 2140 boxes".
const Pace = struct {
    page: []const u8 = "",
    n: u32 = 0,
    sum: f64 = 0,
    worst: f64 = 0,
    build: f64 = 0,
    layout: f64 = 0,
    paint: f64 = 0,
    boxes: u64 = 0,

    fn add(p: *Pace, s: *const app.State, st: anytype, total: f64) void {
        const page = pageName(s);
        if (p.n >= 300 or (p.n > 0 and page.ptr != p.page.ptr)) p.flush();
        p.page = page;
        // The first frame of a session reports no earlier frame.
        if (st.nodes == 0) return;
        p.n += 1;
        p.sum += total;
        p.worst = @max(p.worst, total);
        p.build += st.build_ms;
        p.layout += st.layout_ms;
        p.paint += st.paint_ms;
        p.boxes += st.nodes;
    }

    fn flush(p: *Pace) void {
        if (p.n == 0) return;
        const n: f64 = @floatFromInt(p.n);
        log.info("ui", "frames {s} · {d} · avg {d:.1} ms · worst {d:.1} ms · build {d:.1} layout {d:.1} paint {d:.1} · {d} boxes", .{ p.page, p.n, p.sum / n, p.worst, p.build / n, p.layout / n, p.paint / n, p.boxes / p.n });
        p.* = .{};
    }
};
var pace: Pace = .{};

fn onNotification(s: *app.State, r: myzig.NotificationResponse) void {
    s.notificationClicked(r);
}

fn pageName(s: *const app.State) []const u8 {
    return switch (s.route) {
        .resources => switch (s.res_tab) {
            inline else => |t| "resources/" ++ @tagName(t),
        },
        .topology => if (s.topo_tab == .chain) "topology/chain" else "topology/compare",
        .aws => switch (s.aws_tab) {
            inline else => |t| "aws/" ++ @tagName(t),
        },
        .settings => switch (s.settings_tab) {
            inline else => |t| "settings/" ++ @tagName(t),
        },
        // Pages without tabs (overview, new ones) need no edit here.
        else => @tagName(s.route),
    };
}

fn logChanges(s: *app.State) void {
    const ns = s.namespace();
    const ns_changed = !std.mem.eql(u8, ns, seen.ns_buf[0..seen.ns_len]);
    if (s.route != seen.route or s.res_tab != seen.res_tab or s.aws_tab != seen.aws_tab or s.topo_tab != seen.topo_tab or s.settings_tab != seen.settings_tab or ns_changed) {
        log.info("nav", "page {s} · ns {s}", .{ pageName(s), if (ns.len == 0) "all" else ns });
        seen.route = s.route;
        seen.res_tab = s.res_tab;
        seen.aws_tab = s.aws_tab;
        seen.topo_tab = s.topo_tab;
        seen.settings_tab = s.settings_tab;
        const n = @min(ns.len, seen.ns_buf.len);
        @memcpy(seen.ns_buf[0..n], ns[0..n]);
        seen.ns_len = n;
    }
    if (s.term_open != seen.term_open) {
        log.info("nav", "terminal {s}", .{if (s.term_open) "opened" else "closed"});
        seen.term_open = s.term_open;
    }
    if (s.search_open != seen.search_open) {
        log.info("nav", "search {s}", .{if (s.search_open) "opened" else "closed"});
        seen.search_open = s.search_open;
    }
    if (s.setup.open != seen.setup_open) {
        log.info("nav", "setup {s}", .{if (s.setup.open) "opened" else "closed"});
        seen.setup_open = s.setup.open;
    }
}

fn onWindowEvent(s: *app.State, _: *myzig.Window, event: myzig.WindowEvent) void {
    log.info("ui", "window event {s}", .{@tagName(event)});
    switch (event) {
        .focus => if (!s.loading() and (!s.kube.kubectl_found or !s.cloud.aws_found) and s.synced_at_ms == 0) s.startAll(),
        else => {},
    }
}

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    var open_terminal = false;
    var tool_diagnostics = false;
    var scripted = false;
    while (args.next()) |argument| {
        if (std.mem.startsWith(u8, argument, "--myzig-snapshot=") or std.mem.eql(u8, argument, "--myzig-hidden")) scripted = true;
        if (std.mem.eql(u8, argument, "--kuberdev-smoke-test") or std.mem.eql(u8, argument, "--cluster-smoke-test")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, "Kuberdev native Zig " ++ places.system ++ " application " ++ version ++ "\n");
            return;
        }
        if (std.mem.eql(u8, argument, "--kuberdev-log-path")) {
            const home = getenv("HOME") orelse "~";
            const out = try std.fmt.allocPrint(init.gpa, "{s}/" ++ places.logs ++ "/kuberdev.log\n", .{home});
            defer init.gpa.free(out);
            try std.Io.File.stdout().writeStreamingAll(init.io, out);
            return;
        }
        if (std.mem.eql(u8, argument, "--kuberdev-open-terminal") or std.mem.eql(u8, argument, "--cluster-open-terminal")) open_terminal = true;
        if (std.mem.eql(u8, argument, "--kuberdev-tool-diagnostics") or std.mem.eql(u8, argument, "--cluster-tool-diagnostics")) tool_diagnostics = true;
    }
    if (tool_diagnostics) {
        const kubectl = process.locate(init.io, .kubectl);
        const aws_cli = process.locate(init.io, .aws);
        const output = try std.fmt.allocPrint(init.gpa, "kubectl={s}\naws={s}\n", .{
            if (kubectl) |*location| location.path() else "missing",
            if (aws_cli) |*location| location.path() else "missing",
        });
        defer init.gpa.free(output);
        try std.Io.File.stdout().writeStreamingAll(init.io, output);
        if (kubectl == null or aws_cli == null) std.process.exit(2);
        return;
    }
    log.start(init.io, version);
    if (getenv("KUBERDEV_FRAME_LOG")) |v| frame_log_ms = std.fmt.parseFloat(f64, v) catch 0;
    var end_reason: []const u8 = "quit";
    defer log.finish(end_reason);
    {
        const kubectl = process.locate(init.io, .kubectl);
        const aws_cli = process.locate(init.io, .aws);
        log.info("tools", "kubectl {s} · aws {s}", .{ if (kubectl) |*l| l.path() else "NOT FOUND", if (aws_cli) |*l| l.path() else "NOT FOUND" });
    }
    gf_icons.install();
    // The state first: the app hands it notification clicks (an update's Install button).
    const state = try init.gpa.create(app.State);
    state.* = app.State.init(init.gpa, init.io);
    state.term_open = open_terminal;
    state.version = version;
    defer init.gpa.destroy(state);
    const application = myzig.App.create(init, .{ .name = "Kuberdev", .on_notification = .of(state, onNotification) }) catch |e| {
        log.err("app", "could not start the application: {s}", .{@errorName(e)});
        end_reason = "failed to start";
        state.deinit();
        return e;
    };
    defer application.destroy();
    state.application = application;
    defer state.deinit();
    try mainthread.init();
    const window = application.newWindow(.{
        .title = "Kuberdev",
        .width = 1480,
        .height = 920,
        .min_width = 1180,
        .min_height = 720,
        .title_bar = .hidden,
        .on_event = .of(state, onWindowEvent),
        .content = .{ .view = .init(state, view) },
    }) catch |e| {
        log.err("ui", "could not open the window: {s}", .{@errorName(e)});
        end_reason = "failed to open the window";
        return e;
    };
    // myzig on Linux keeps the title given above before GTK's window exists and never shows it:
    // set it again now, or the taskbar reads the program's name, "kuberdev".
    if (builtin.os.tag == .linux) window.setTitle("Kuberdev");
    log.info("ui", "window opened 1480×920", .{});
    state.window = window;
    state.terminals.setWindow(window);
    // A screenshot or scripted run starts from the defaults and leaves the saved ones alone.
    state.ephemeral = scripted;
    if (!scripted) state.loadSettings();
    // Children get a PATH that finds exec plugins, and the kubeconfig files added in the setup.
    state.base_env = init.environ_map;
    state.loadKubeconfigs();
    state.applyEnvironment();
    if (!scripted and !state.setup_done) state.openSetup(.welcome);
    style.reload(state);
    applyStartRoute(state);
    logos.showInDock(state.icon);
    if (!scripted) ui_topology.loadLayout(state);
    if (getenv("KUBERDEV_CONTEXT")) |ctx| {
        state.startKube(ctx);
        state.startCloud("", "");
    } else state.startAll();
    if (state.update_auto) state.checkForUpdates(false);
    state.startTicker();
    application.run() catch |e| {
        log.err("app", "event loop ended with {s}", .{@errorName(e)});
        end_reason = "event loop error";
    };
    pace.flush();
}

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    const out = std.mem.span(v);
    return if (out.len > 0) out else null;
}

/// For snapshots and reviews: KUBERDEV_ROUTE=overview | resources/<tab> | topology[/compare] |
/// aws/<tab> | settings[/general|clusters|environment|plugins] (clusters = settings/clusters),
/// KUBERDEV_NS=<namespace>, KUBERDEV_CONTEXT=<kube context>,
/// KUBERDEV_THEME=dark | light, KUBERDEV_ICON=<icon name, as in resources/logos> (this launch
/// only; the saved settings are not changed), KUBERDEV_SETUP=welcome | kubeconfig | teleport |
/// create[/gke|aks|other] | tour (the setup at that step), KUBERDEV_PLUGINS=<a plugins.tsv to
/// show; never saved>.
fn applyStartRoute(s: *app.State) void {
    if (getenv("KUBERDEV_SETUP")) |v| {
        var parts = std.mem.splitScalar(u8, v, '/');
        if (std.meta.stringToEnum(app.SetupStep, parts.next() orelse "")) |step| s.openSetup(step);
        if (std.meta.stringToEnum(app.Provider, parts.next() orelse "")) |p| s.setup.provider = p;
    }
    if (getenv("KUBERDEV_THEME")) |name| if (std.meta.stringToEnum(ui_theme.Mode, name)) |m| ui_theme.set(m);
    if (getenv("KUBERDEV_ICON")) |name| if (logos.find(name)) |i| {
        s.icon = i;
    };
    if (getenv("KUBERDEV_NS")) |ns| s.setNamespace(ns);
    if (getenv("KUBERDEV_PLUGINS")) |p| plugin_jobs.loadFrom(s, p);
    const route = getenv("KUBERDEV_ROUTE") orelse return;
    var parts = std.mem.splitScalar(u8, route, '/');
    const head = parts.next() orelse return;
    const sub = parts.next() orelse "";
    if (std.mem.eql(u8, head, "resources")) {
        s.route = .resources;
        for (app.res_labels, 0..) |label, i| if (std.ascii.eqlIgnoreCase(label, sub)) {
            s.res_tab = @fromBackingInt(@intCast(i));
        };
    } else if (std.mem.eql(u8, head, "topology")) {
        s.route = .topology;
        if (std.mem.eql(u8, sub, "compare")) s.topo_tab = .compare;
    } else if (std.mem.eql(u8, head, "aws")) {
        s.route = .aws;
        for (std.meta.tags(app.AwsTab)) |t| if (std.mem.eql(u8, @tagName(t), sub)) {
            s.aws_tab = t;
        };
    } else if (std.mem.eql(u8, head, "settings")) {
        s.route = .settings;
        if (std.meta.stringToEnum(app.SettingsTab, sub)) |t| s.settings_tab = t;
    } else if (std.mem.eql(u8, head, "clusters")) {
        s.route = .settings;
        s.settings_tab = .clusters;
    } else if (std.meta.stringToEnum(app.Route, head)) |r| {
        s.route = r;
    }
}

test {
    _ = app;
    _ = gf_icons;
    _ = logos;
    _ = @import("update.zig");
    _ = @import("explain.zig");
    _ = @import("kubeconfigs.zig");
    _ = log;
    _ = ui_theme;
    _ = style;
}
