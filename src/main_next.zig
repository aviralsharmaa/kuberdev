//! Goldfish: native macOS Kubernetes and AWS workspace, written in Zig (Signal Graphite UI).
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const app = @import("app_state.zig");
const shell = @import("ui_shell.zig");
const gf_icons = @import("gf_icons.zig");
const process = @import("process.zig");
const ui_topology = @import("ui_topology.zig");

const version = "0.8.0";

fn view(s: *app.State, c: *myzig.ui.Context) void {
    shell.view(s, c);
}

fn onWindowEvent(s: *app.State, _: *myzig.Window, event: myzig.WindowEvent) void {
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
    gf_icons.install();
    const application = try myzig.App.create(init, .{ .name = "Goldfish" });
    defer application.destroy();
    const state = try init.gpa.create(app.State);
    state.* = app.State.init(init.gpa, init.io);
    state.term_open = open_terminal;
    defer {
        state.deinit();
        init.gpa.destroy(state);
    }
    try mainthread.init();
    const window = try application.newWindow(.{
        .title = "Goldfish",
        .width = 1480,
        .height = 920,
        .min_width = 1180,
        .min_height = 720,
        .title_bar = .hidden,
        .on_event = .of(state, onWindowEvent),
        .content = .{ .view = .init(state, view) },
    });
    state.window = window;
    state.terminals.setWindow(window);
    applyStartRoute(state);
    ui_topology.loadLayout(state);
    if (getenv("GOLDFISH_CONTEXT")) |ctx| {
        state.startKube(ctx);
        state.startCloud("", "");
    } else state.startAll();
    state.startTicker();
    try application.run();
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
}
