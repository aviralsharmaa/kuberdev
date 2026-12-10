//! Goldfish: native macOS Kubernetes and AWS workspace, written in Zig.
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const app = @import("app_state.zig");
const shell = @import("ui_shell.zig");
const gf_icons = @import("gf_icons.zig");
const process = @import("process.zig");
const ui_topology = @import("ui_topology.zig");
const log = @import("log.zig");

const version = "0.8.1";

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
    add_open: bool = false,
    frames: u64 = 0,
    slow_logged_ms: i64 = 0,
    scale: f32 = 0,
};
var seen: Seen = .{};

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
    if (total > 150 and log.nowMs() - seen.slow_logged_ms > 5000) {
        seen.slow_logged_ms = log.nowMs();
        log.warn("ui", "slow frame {d:.0} ms (build {d:.0}, layout {d:.0}, paint {d:.0}) · {d} boxes · page {s}", .{ total, st.build_ms, st.layout_ms, st.paint_ms, st.nodes, pageName(s) });
    }
    logChanges(s);
    shell.view(s, c);
}

fn pageName(s: *const app.State) []const u8 {
    return switch (s.route) {
        .overview => "overview",
        .resources => switch (s.res_tab) {
            inline else => |t| "resources/" ++ @tagName(t),
        },
        .topology => if (s.topo_tab == .chain) "topology/chain" else "topology/compare",
        .aws => switch (s.aws_tab) {
            inline else => |t| "aws/" ++ @tagName(t),
        },
        .clusters => "clusters",
    };
}

fn logChanges(s: *app.State) void {
    const ns = s.namespace();
    const ns_changed = !std.mem.eql(u8, ns, seen.ns_buf[0..seen.ns_len]);
    if (s.route != seen.route or s.res_tab != seen.res_tab or s.aws_tab != seen.aws_tab or s.topo_tab != seen.topo_tab or ns_changed) {
        log.info("nav", "page {s} · ns {s}", .{ pageName(s), if (ns.len == 0) "all" else ns });
        seen.route = s.route;
        seen.res_tab = s.res_tab;
        seen.aws_tab = s.aws_tab;
        seen.topo_tab = s.topo_tab;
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
    if (s.add.open != seen.add_open) {
        log.info("nav", "add cluster dialog {s}", .{if (s.add.open) "opened" else "closed"});
        seen.add_open = s.add.open;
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
    while (args.next()) |argument| {
        if (std.mem.eql(u8, argument, "--goldfish-smoke-test") or std.mem.eql(u8, argument, "--cluster-smoke-test")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, "Goldfish native Zig macOS application " ++ version ++ "\n");
            return;
        }
        if (std.mem.eql(u8, argument, "--goldfish-log-path")) {
            const home = getenv("HOME") orelse "~";
            const out = try std.fmt.allocPrint(init.gpa, "{s}/Library/Logs/Goldfish/goldfish.log\n", .{home});
            defer init.gpa.free(out);
            try std.Io.File.stdout().writeStreamingAll(init.io, out);
            return;
        }
        if (std.mem.eql(u8, argument, "--goldfish-open-terminal") or std.mem.eql(u8, argument, "--cluster-open-terminal")) open_terminal = true;
        if (std.mem.eql(u8, argument, "--goldfish-tool-diagnostics") or std.mem.eql(u8, argument, "--cluster-tool-diagnostics")) tool_diagnostics = true;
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
    var end_reason: []const u8 = "quit";
    defer log.finish(end_reason);
    {
        const kubectl = process.locate(init.io, .kubectl);
        const aws_cli = process.locate(init.io, .aws);
        log.info("tools", "kubectl {s} · aws {s}", .{ if (kubectl) |*l| l.path() else "NOT FOUND", if (aws_cli) |*l| l.path() else "NOT FOUND" });
    }
    gf_icons.install();
    const application = myzig.App.create(init, .{ .name = "Goldfish" }) catch |e| {
        log.err("app", "could not start the application: {s}", .{@errorName(e)});
        end_reason = "failed to start";
        return e;
    };
    defer application.destroy();
    const state = try init.gpa.create(app.State);
    state.* = app.State.init(init.gpa, init.io);
    state.term_open = open_terminal;
    defer {
        state.deinit();
        init.gpa.destroy(state);
    }
    try mainthread.init();
    const window = application.newWindow(.{
        .title = "Goldfish",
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
    log.info("ui", "window opened 1480×920", .{});
    state.window = window;
    state.terminals.setWindow(window);
    applyStartRoute(state);
    ui_topology.loadLayout(state);
    if (getenv("GOLDFISH_CONTEXT")) |ctx| {
        state.startKube(ctx);
        state.startCloud("", "");
    } else state.startAll();
    state.startTicker();
    application.run() catch |e| {
        log.err("app", "event loop ended with {s}", .{@errorName(e)});
        end_reason = "event loop error";
    };
}

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    const out = std.mem.span(v);
    return if (out.len > 0) out else null;
}

/// For snapshots and reviews: GOLDFISH_ROUTE=overview | resources/<tab> | topology[/compare] |
/// aws/<tab> | clusters, GOLDFISH_NS=<namespace>, GOLDFISH_CONTEXT=<kube context>.
fn applyStartRoute(s: *app.State) void {
    if (getenv("GOLDFISH_NS")) |ns| s.setNamespace(ns);
    const route = getenv("GOLDFISH_ROUTE") orelse return;
    var parts = std.mem.splitScalar(u8, route, '/');
    const head = parts.next() orelse return;
    const sub = parts.next() orelse "";
    if (std.mem.eql(u8, head, "resources")) {
        s.route = .resources;
        for (app.res_labels, 0..) |label, i| if (std.ascii.eqlIgnoreCase(label, sub)) {
            s.res_tab = @enumFromInt(i);
        };
    } else if (std.mem.eql(u8, head, "topology")) {
        s.route = .topology;
        if (std.mem.eql(u8, sub, "compare")) s.topo_tab = .compare;
    } else if (std.mem.eql(u8, head, "aws")) {
        s.route = .aws;
        for (std.meta.tags(app.AwsTab)) |t| if (std.mem.eql(u8, @tagName(t), sub)) {
            s.aws_tab = t;
        };
    } else if (std.mem.eql(u8, head, "clusters")) {
        s.route = .clusters;
    }
}

test {
    _ = app;
    _ = gf_icons;
    _ = log;
}
