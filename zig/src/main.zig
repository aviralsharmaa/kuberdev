//! Cluster: native macOS Kubernetes and AWS workspace, written in Zig.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const model = @import("model.zig");
const kubernetes = @import("kubernetes.zig");
const aws = @import("aws.zig");
const process = @import("process.zig");
const quantity = @import("quantity.zig");
const command_parser = @import("command.zig");

const resource_tabs = [_][]const u8{ "Pods", "Nodes", "Namespaces", "Network", "ConfigMaps", "Secrets", "Events", "Storage", "Autoscaling", "Workloads" };
const aws_tabs = [_][]const u8{ "Overview", "ALB / NLB", "Listeners", "Rules", "Target Groups", "Target Health", "ACM", "VPCs", "Subnets", "Security Groups", "WAF", "Route 53" };

const AppState = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    page: model.Page = .overview,
    kube: kubernetes.Snapshot,
    cloud: aws.Snapshot,
    resource_tab: usize = 0,
    aws_tab: usize = 0,
    terminal_open: bool = false,
    command: ui.TextBuffer = .{},
    terminal: [16 * 1024]u8 = undefined,
    terminal_len: usize = 0,
    pod_table: ui.TableState = .{},
    alert_threshold: f32 = 75,

    fn init(gpa: std.mem.Allocator, io: std.Io) AppState {
        var state: AppState = .{
            .gpa = gpa,
            .io = io,
            .kube = kubernetes.load(gpa, io),
            .cloud = aws.load(gpa, io),
        };
        state.command.set("kubectl get pods -A");
        state.setTerminal("Cluster Zig terminal ready. Commands run locally on this Mac.\n");
        return state;
    }

    fn view(s: *AppState, c: *ui.Context) void {
        ui.themes.apply(c, ui.Theme.dark_theme);
        ui.column(c, .{ .width = .fill, .height = .fill });
        defer ui.end(c);
        ui.row(c, .{ .width = .fill, .grow = 1 });
        defer ui.end(c);
        s.sidebar(c);
        ui.column(c, .{ .width = .fill, .height = .fill });
        defer ui.end(c);
        s.toolbar(c);
        ui.scroll(c, .{ .width = .fill, .grow = 1, .padding = .all(22), .gap = 16 });
        defer ui.end(c);
        switch (s.page) {
            .overview => s.overview(c),
            .resources => s.resources(c),
            .kubernetes => s.kubernetesPage(c),
            .aws_cloud => s.awsPage(c),
            .terminal => s.terminalPage(c),
            .connections => s.connections(c),
            .settings => s.settings(c),
        }
        if (s.terminal_open) s.terminalPanel(c);
    }

    fn sidebar(s: *AppState, c: *ui.Context) void {
        const th = c.theme;
        ui.column(c, .{
            .width = .{ .px = 218 },
            .height = .fill,
            .padding = .{ .top = 42, .left = 12, .right = 12, .bottom = 12 },
            .gap = 3,
            .background = th.surface.alpha(0.72),
        });
        defer ui.end(c);
        ui.row(c, .{ .gap = 9, .align_items = .center });
        ui.icon(c, "point.3.connected.trianglepath.dotted", .{ .size = 18, .color = th.accent });
        ui.text(c, "Cluster", .{ .size = 18, .weight = .bold });
        ui.end(c);
        ui.label(c, "Full Zig rewrite · native Metal UI");
        _ = c.leaf(.{ .height = .{ .px = 12 } }, .none, null);
        const pages = [_]model.Page{ .overview, .resources, .kubernetes, .aws_cloud, .connections, .settings };
        for (pages) |page| {
            const selected = s.page == page;
            var item = ui.div(c).row().wFull().px(10).py(7).gap(9).itemsCenter().rounded(7);
            item = if (selected) item.bg(th.surface_hover) else item.hover(th.surface_hover);
            defer item.end();
            if (item.clicked()) s.page = page;
            ui.icon(c, page.icon(), .{ .size = 14, .frame = 18, .color = if (selected) th.accent else th.text });
            ui.text(c, page.title(), .{ .weight = .medium });
        }
        ui.spacer(c);
        ui.text(c, "ACTIVE CONTEXT", .{ .size = 10, .weight = .semibold, .color = th.muted });
        ui.text(c, if (s.kube.context().len > 0) s.kube.context() else "No context", .{ .size = 12, .mono = true, .wrap = true });
    }

    fn toolbar(s: *AppState, c: *ui.Context) void {
        ui.row(c, .{ .width = .fill, .padding = .{ .top = 8, .bottom = 8, .left = 16, .right = 16 }, .gap = 10, .align_items = .center, .background = c.theme.surface });
        defer ui.end(c);
        ui.text(c, s.page.title(), .{ .size = 14, .weight = .semibold });
        ui.spacer(c);
        if (ui.button(c, if (s.terminal_open) "Close Terminal" else "Terminal", .{ .icon = "terminal" }).clicked) s.terminal_open = !s.terminal_open;
        if (ui.button(c, "Refresh", .{ .icon = "arrow.clockwise" }).clicked) {
            s.kube = kubernetes.load(s.gpa, s.io);
            s.cloud = aws.load(s.gpa, s.io);
        }
    }

    fn heading(_: *AppState, c: *ui.Context, title: []const u8, subtitle: []const u8) void {
        ui.heading(c, title);
        ui.text(c, subtitle, .{ .color = c.theme.muted, .wrap = true });
    }

    fn overview(s: *AppState, c: *ui.Context) void {
        s.heading(c, if (s.kube.context().len > 0) s.kube.context() else "Cluster Overview", "Live read-only inventory through kubectl and AWS CLI");
        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 12, .gap_y = 12 });
            defer grid.end();
            metric(c, "Nodes", s.kube.nodes, "worker machines", "server.rack");
            metric(c, "Pods", s.kube.pods, "all namespaces", "cube");
            metric(c, "Workloads", s.kube.workloads, "controllers", "shippingbox");
            metric(c, "Warnings", s.kube.warnings, "current events", "exclamationmark.triangle");
        }
        if (s.kube.issueText().len > 0) {
            const notice = ui.alert(c, "Kubernetes connection", s.kube.issueText(), .{ .kind = .warning });
            notice.end();
        }
        ui.card(c, .{ .gap = 10 });
        defer ui.end(c);
        ui.text(c, "Migration status", .{ .size = 16, .weight = .semibold });
        progressRow(c, "Native Zig window and navigation", 1.0);
        progressRow(c, "Tool discovery and process runner", 1.0);
        progressRow(c, "Kubernetes summary adapter", 0.75);
        progressRow(c, "Kubernetes resource tables", 0.35);
        progressRow(c, "AWS infrastructure inventory", 0.2);
        progressRow(c, "Embedded PTY terminal", 0.15);
    }

    fn resources(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Resource Usage", "CPU, memory, requests, limits, OOMKills and autoscaling will move into the Zig core");
        ui.row(c, .{ .width = .fill, .gap = 12 });
        defer ui.end(c);
        usageCard(c, "Node CPU", 63, s.alert_threshold);
        usageCard(c, "Node memory", 78, s.alert_threshold);
        usageCard(c, "Pod memory", 54, s.alert_threshold);
        usageCard(c, "Pod CPU", 41, s.alert_threshold);
    }

    fn kubernetesPage(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Kubernetes", "Pods, Nodes, Namespaces, Network, ConfigMaps, Secrets, Events, Storage, Autoscaling and Workloads");
        _ = ui.tabs(c, &resource_tabs, &s.resource_tab, .{});
        ui.card(c, .{ .gap = 10 });
        defer ui.end(c);
        if (s.resource_tab == 0) {
            const columns = [_]ui.TableColumn{
                .{ .title = "Namespace", .width = 150 },
                .{ .title = "Pod", .min_width = 220 },
                .{ .title = "Status", .width = 100 },
                .{ .title = "CPU", .width = 75 },
                .{ .title = "Memory", .width = 85 },
            };
            var table = ui.table(c, &s.pod_table, &columns, model.pods.len, .{ .height = .{ .px = 250 }, .row_height = 36 });
            while (table.next()) |row| {
                const pod = model.pods[row];
                while (table.cell()) |column| switch (column) {
                    0 => ui.text(c, pod.namespace, .{ .color = table.textColor() }),
                    1 => ui.text(c, pod.name, .{ .color = table.textColor() }),
                    2 => ui.text(c, pod.status, .{ .color = if (std.mem.eql(u8, pod.status, "Running")) c.theme.success else c.theme.warning }),
                    3 => ui.text(c, pod.cpu, .{ .mono = true }),
                    else => ui.text(c, pod.memory, .{ .mono = true }),
                };
            }
            _ = table.end();
        } else {
            ui.text(c, c.print("{s} adapter", .{resource_tabs[s.resource_tab]}), .{ .size = 16, .weight = .semibold });
            ui.text(c, "This tab is wired into the Zig state model; the resource parser ports next.", .{ .color = c.theme.muted });
        }
    }

    fn awsPage(s: *AppState, c: *ui.Context) void {
        s.heading(c, "AWS Infrastructure", "ALB, listeners, rules, target groups, ACM, VPC, subnets, security groups, WAF and Route 53");
        _ = ui.tabs(c, &aws_tabs, &s.aws_tab, .{});
        ui.card(c, .{ .gap = 8 });
        defer ui.end(c);
        ui.textf(c, .{ .size = 18, .weight = .semibold }, "{d} AWS profiles detected", .{s.cloud.profiles});
        if (!s.cloud.aws_found) ui.text(c, s.cloud.issueText(), .{ .color = c.theme.warning });
        ui.text(c, c.print("Selected tab: {s}", .{aws_tabs[s.aws_tab]}), .{ .color = c.theme.muted });
    }

    fn terminalPage(s: *AppState, c: *ui.Context) void {
        s.terminal_open = true;
        s.page = .overview;
        ui.label(c, "Opening terminal…");
    }

    fn connections(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Connections", "Kubeconfig contexts and AWS profiles");
        metric(c, "Kubernetes contexts", s.kube.contexts, "kubeconfig", "point.3.connected.trianglepath.dotted");
        metric(c, "AWS profiles", s.cloud.profiles, "AWS CLI", "cloud");
    }

    fn settings(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Settings", "Full Zig rewrite toolchain and runtime status");
        ui.card(c, .{ .gap = 8 });
        defer ui.end(c);
        statusRow(c, "Zig 0.17.1", true);
        statusRow(c, "myzig native AppKit / Metal UI", true);
        statusRow(c, "kubectl", s.kube.kubectl_found);
        statusRow(c, "AWS CLI", s.cloud.aws_found);
        ui.text(c, "No Swift, SwiftUI, Electron, React, HTML or webview in this Zig application.", .{ .color = c.theme.muted, .wrap = true });
    }

    fn terminalPanel(s: *AppState, c: *ui.Context) void {
        ui.column(c, .{ .width = .fill, .height = .{ .px = 230 }, .padding = .all(12), .gap = 8, .background = c.theme.surface });
        defer ui.end(c);
        ui.row(c, .{ .width = .fill, .align_items = .center, .gap = 8 });
        ui.icon(c, "terminal", .{ .size = 14, .color = c.theme.accent });
        ui.text(c, "Embedded Terminal", .{ .weight = .semibold });
        ui.spacer(c);
        if (ui.button(c, "Clear", .{ .variant = .ghost }).clicked) s.setTerminal("");
        if (ui.button(c, "Close", .{ .variant = .ghost }).clicked) s.terminal_open = false;
        ui.end(c);
        ui.scroll(c, .{ .width = .fill, .grow = 1, .padding = .all(8), .background = c.theme.background });
        ui.text(c, s.terminal[0..s.terminal_len], .{ .mono = true, .size = 12, .wrap = true });
        ui.end(c);
        ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
        const edited = ui.textField(c, &s.command, .{ .placeholder = "Any shell or kubectl command", .width = .fill });
        const run_clicked = ui.button(c, "Run", .{ .variant = .primary }).clicked;
        ui.end(c);
        if (edited.submitted or run_clicked) s.runCommand();
    }

    fn runCommand(s: *AppState) void {
        const input = std.mem.trim(u8, s.command.text(), " \t\r\n");
        if (input.len == 0) return;
        const parsed = command_parser.parse(input) catch {
            s.setTerminal("Invalid command\n");
            return;
        };
        var script: [2048]u8 = undefined;
        const context = s.kube.context();
        const body = if (parsed.kind == .kubectl and !std.mem.startsWith(u8, input, "kubectl"))
            std.fmt.bufPrint(&script, "kubectl --context '{s}' {s}", .{ context, input }) catch input
        else
            input;
        var result = process.run(s.gpa, s.io, "/bin/zsh", &.{ "-lc", body }) catch |err| {
            s.setTerminal(@errorName(err));
            return;
        };
        defer result.deinit(s.gpa);
        s.terminal_len = 0;
        s.appendTerminal("$ ");
        s.appendTerminal(input);
        s.appendTerminal("\n");
        s.appendTerminal(result.stdout);
        s.appendTerminal(result.stderr);
        s.command.clear();
    }

    fn setTerminal(s: *AppState, text: []const u8) void {
        s.terminal_len = 0;
        s.appendTerminal(text);
    }

    fn appendTerminal(s: *AppState, text: []const u8) void {
        const amount = @min(text.len, s.terminal.len - s.terminal_len);
        @memcpy(s.terminal[s.terminal_len .. s.terminal_len + amount], text[0..amount]);
        s.terminal_len += amount;
    }
};

fn metric(c: *ui.Context, title: []const u8, value: usize, detail: []const u8, icon: []const u8) void {
    ui.card(c, .{ .gap = 8 });
    defer ui.end(c);
    ui.row(c, .{ .width = .fill, .align_items = .center });
    ui.text(c, title, .{ .size = 11, .weight = .semibold, .color = c.theme.muted });
    ui.spacer(c);
    ui.icon(c, icon, .{ .size = 14, .color = c.theme.accent });
    ui.end(c);
    ui.textf(c, .{ .size = 28, .weight = .bold }, "{d}", .{value});
    ui.text(c, detail, .{ .size = 11, .color = c.theme.muted });
}

fn usageCard(c: *ui.Context, title: []const u8, value: f32, threshold: f32) void {
    ui.card(c, .{ .width = .fill, .gap = 10 });
    defer ui.end(c);
    ui.text(c, title, .{ .weight = .semibold });
    ui.textf(c, .{ .size = 24, .weight = .bold, .color = if (value >= threshold) c.theme.warning else c.theme.accent }, "{d:.0}%", .{value});
    ui.progress(c, value / 100, .fill);
    ui.text(c, if (value >= threshold) "Above 75% threshold" else "Within threshold", .{ .size = 11, .color = c.theme.muted });
}

fn progressRow(c: *ui.Context, title: []const u8, value: f32) void {
    ui.row(c, .{ .width = .fill, .gap = 12, .align_items = .center });
    _ = ui.div(c).w(260);
    ui.text(c, title, .{ .size = 12 });
    ui.end(c);
    ui.progress(c, value, .fill);
    _ = ui.div(c).w(44);
    ui.textf(c, .{ .mono = true, .size = 11 }, "{d:.0}%", .{value * 100});
    ui.end(c);
    ui.end(c);
}

fn statusRow(c: *ui.Context, title: []const u8, ok: bool) void {
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    ui.icon(c, if (ok) "checkmark.circle.fill" else "xmark.circle", .{ .size = 13, .color = if (ok) c.theme.success else c.theme.warning });
    ui.text(c, title, .{});
    ui.end(c);
}

pub fn main(init: std.process.Init) !void {
    const app = try myzig.App.create(init, .{ .name = "Cluster" });
    defer app.destroy();
    const state = try init.gpa.create(AppState);
    defer init.gpa.destroy(state);
    state.* = AppState.init(init.gpa, init.io);
    _ = try app.newWindow(.{
        .title = "Cluster",
        .width = 1360,
        .height = 860,
        .min_width = 980,
        .min_height = 640,
        .title_bar = .hidden,
        .content = .{ .view = .init(state, AppState.view) },
    });
    try app.run();
}

test {
    _ = quantity;
    _ = command_parser;
    _ = process;
    _ = kubernetes;
}
