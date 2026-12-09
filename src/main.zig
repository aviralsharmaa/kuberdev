//! Goldfish: native macOS Kubernetes and AWS workspace, written in Zig.
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const ui = myzig.ui;
const model = @import("model.zig");
const kube_model = @import("kube_model.zig");
const aws_model = @import("aws_model.zig");
const kubernetes = @import("kubernetes.zig");
const aws = @import("aws.zig");
const process = @import("process.zig");
const quantity = @import("quantity.zig");
const command_parser = @import("command.zig");
const terminal_workspace = @import("terminal_workspace.zig");

const brand_icon = @embedFile("goldfish-sidebar.png");
const goldfish_theme: ui.Theme = blk: {
    var theme = ui.Theme.dark_theme;
    theme.background = ui.Color.hex(0x020617);
    theme.surface = ui.Color.hex(0x0f172a);
    theme.surface_hover = ui.Color.hex(0x1e2a4a);
    theme.text = ui.Color.hex(0xf8fafc);
    theme.muted = ui.Color.hex(0x94a3b8);
    theme.border = ui.Color.hex(0x263a73);
    theme.accent = ui.Color.hex(0xf97316);
    theme.accent_hover = ui.Color.hex(0xfb923c);
    theme.accent_text = ui.Color.hex(0x020617);
    theme.track = ui.Color.hex(0x1e293b);
    theme.knob = ui.Color.hex(0xf97316);
    theme.warning = ui.Color.hex(0xfdba74);
    theme.danger = ui.Color.hex(0xef4444);
    theme.success = ui.Color.hex(0x22c55e);
    theme.ring = ui.Color.hex(0xfb923c);
    break :blk theme;
};

const resource_tabs = [_][]const u8{ "Pods", "Nodes", "Namespaces", "Network", "ConfigMaps", "Secrets", "Events", "Storage", "Autoscaling", "Workloads" };
const aws_tabs = [_][]const u8{ "Overview", "ALB / NLB", "Listeners", "Rules", "Target Groups", "Target Health", "ACM", "VPCs", "Subnets", "Security Groups", "WAF", "Route 53" };

const AppState = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    window: ?*myzig.Window = null,
    worker: ?std.Thread = null,
    load_done: std.atomic.Value(bool) = .init(true),
    closing: std.atomic.Value(bool) = .init(false),
    loading: bool = false,
    page: model.Page = .overview,
    kube: kubernetes.Snapshot,
    cloud: aws.Snapshot,
    resource_tab: usize = 0,
    aws_tab: usize = 0,
    terminal_open: bool = false,
    terminal_split: f32 = 70,
    terminals: terminal_workspace.Workspace,
    command: ui.TextBuffer = .{},
    terminal: [16 * 1024]u8 = undefined,
    terminal_len: usize = 0,
    confirm_dialog: ui.OverlayState = .{},
    resource_table: ui.TableState = .{},
    resource_search: ui.TextBuffer = .{},
    namespace_filter: usize = 0,
    namespace_select: ui.SelectState = .{},
    usage_table: ui.TableState = .{},
    usage_namespace_filter: usize = 0,
    usage_namespace_select: ui.SelectState = .{},
    cloud_table: ui.TableState = .{},
    aws_search: ui.TextBuffer = .{},
    connection_table: ui.TableState = .{},
    toolbar_context_index: usize = 0,
    toolbar_context_select: ui.SelectState = .{},
    aws_profile_index: usize = 0,
    aws_profile_select: ui.SelectState = .{},
    aws_region: ui.TextBuffer = .{},

    fn init(gpa: std.mem.Allocator, io: std.Io) AppState {
        var state: AppState = .{
            .gpa = gpa,
            .io = io,
            .kube = kubernetes.Snapshot.init(gpa),
            .cloud = aws.Snapshot.init(gpa),
            .terminals = terminal_workspace.Workspace.init(gpa, io),
        };
        state.command.set("kubectl get pods -A");
        state.setTerminal("Goldfish terminal ready. Commands run locally on this Mac.\n");
        return state;
    }

    const LoadMode = enum { all, cluster_only, cloud_only };

    const LoadJob = struct {
        state: *AppState,
        mode: LoadMode,
        profile: ?[]u8 = null,
        region: ?[]u8 = null,
        context: ?[]u8 = null,
        kube: ?kubernetes.Snapshot = null,
        cloud: ?aws.Snapshot = null,

        fn run(job: *LoadJob) void {
            const state = job.state;
            switch (job.mode) {
                .all => {
                    job.kube = kubernetes.loadCancelable(state.gpa, state.io, &state.closing);
                    if (!state.closing.load(.acquire)) job.cloud = aws.loadCancelable(state.gpa, state.io, &state.closing);
                },
                .cluster_only => job.kube = kubernetes.loadForCancelable(state.gpa, state.io, job.context.?, &state.closing),
                .cloud_only => job.cloud = aws.loadForCancelable(state.gpa, state.io, job.profile.?, job.region.?, &state.closing),
            }
            if (!mainthread.post(job, deliver)) {
                if (job.kube) |*snapshot| snapshot.deinit();
                if (job.cloud) |*snapshot| snapshot.deinit();
                job.freeInputs();
                state.gpa.destroy(job);
                state.load_done.store(true, .release);
            }
        }

        fn freeInputs(job: *LoadJob) void {
            if (job.profile) |value| job.state.gpa.free(value);
            if (job.region) |value| job.state.gpa.free(value);
            if (job.context) |value| job.state.gpa.free(value);
            job.profile = null;
            job.region = null;
            job.context = null;
        }

        fn deliver(raw: ?*anyopaque) callconv(.c) void {
            const job: *LoadJob = @ptrCast(@alignCast(raw));
            const state = job.state;
            if (state.worker) |thread| {
                thread.join();
                state.worker = null;
            }
            if (state.closing.load(.acquire)) {
                if (job.kube) |*snapshot| snapshot.deinit();
                if (job.cloud) |*snapshot| snapshot.deinit();
            } else {
                if (job.kube) |snapshot| {
                    state.kube.deinit();
                    state.kube = snapshot;
                    state.terminals.setContext(state.kube.context());
                    state.syncKubeControls();
                    state.resource_table.selected = null;
                    state.namespace_filter = 0;
                    state.usage_table.selected = null;
                    state.usage_namespace_filter = 0;
                }
                if (job.cloud) |snapshot| {
                    state.cloud.deinit();
                    state.cloud = snapshot;
                    state.syncAWSControls();
                    state.cloud_table.selected = null;
                }
                state.loading = false;
                if (state.window) |window| window.redraw();
            }
            job.freeInputs();
            state.gpa.destroy(job);
            state.load_done.store(true, .release);
        }
    };

    fn startLoad(s: *AppState) void {
        s.launchLoad(.{ .state = s, .mode = .all });
    }

    fn startCloudLoad(s: *AppState) void {
        if (s.aws_profile_index >= s.cloud.profile_items.len) return;
        const region = std.mem.trim(u8, s.aws_region.text(), " \t\r\n");
        if (region.len == 0) return;
        const profile = s.gpa.dupe(u8, s.cloud.profile_items[s.aws_profile_index].name) catch return;
        const region_copy = s.gpa.dupe(u8, region) catch {
            s.gpa.free(profile);
            return;
        };
        s.launchLoad(.{ .state = s, .mode = .cloud_only, .profile = profile, .region = region_copy });
    }

    fn startClusterLoad(s: *AppState, context: []const u8) void {
        if (context.len == 0) return;
        const context_copy = s.gpa.dupe(u8, context) catch return;
        s.launchLoad(.{ .state = s, .mode = .cluster_only, .context = context_copy });
    }

    fn launchLoad(s: *AppState, value: LoadJob) void {
        if (!s.load_done.load(.acquire)) {
            if (value.profile) |profile| s.gpa.free(profile);
            if (value.region) |region| s.gpa.free(region);
            if (value.context) |context| s.gpa.free(context);
            return;
        }
        if (s.worker) |thread| {
            thread.join();
            s.worker = null;
        }
        const job = s.gpa.create(LoadJob) catch {
            if (value.profile) |profile| s.gpa.free(profile);
            if (value.region) |region| s.gpa.free(region);
            if (value.context) |context| s.gpa.free(context);
            return;
        };
        job.* = value;
        s.load_done.store(false, .release);
        s.loading = true;
        s.worker = std.Thread.spawn(.{}, LoadJob.run, .{job}) catch {
            s.loading = false;
            s.load_done.store(true, .release);
            job.freeInputs();
            s.gpa.destroy(job);
            return;
        };
    }

    fn syncKubeControls(s: *AppState) void {
        s.toolbar_context_index = 0;
        for (s.kube.context_items, 0..) |item, index| if (std.mem.eql(u8, item.name, s.kube.context())) {
            s.toolbar_context_index = index;
            break;
        };
    }

    fn syncAWSControls(s: *AppState) void {
        s.aws_profile_index = 0;
        for (s.cloud.profile_items, 0..) |profile, index| if (std.mem.eql(u8, profile.name, s.cloud.selected_profile)) {
            s.aws_profile_index = index;
            break;
        };
        s.aws_region.set(s.cloud.region);
    }

    fn deinit(s: *AppState) void {
        s.closing.store(true, .release);
        if (s.worker) |thread| {
            thread.join();
            s.worker = null;
        }
        if (!s.load_done.load(.acquire)) mainthread.runUntil(&s.load_done);
        s.terminals.deinit();
        s.kube.deinit();
        s.cloud.deinit();
    }

    fn onWindowEvent(s: *AppState, _: *myzig.Window, event: myzig.WindowEvent) void {
        switch (event) {
            .focus => if (!s.loading and (!s.kube.kubectl_found or !s.cloud.aws_found)) s.startLoad(),
            else => {},
        }
    }

    fn view(s: *AppState, c: *ui.Context) void {
        ui.themes.apply(c, goldfish_theme);
        if (!s.loading and c.shortcut(.{ .key = 'r', .cmd = true, .shift = true })) s.startCloudLoad() else if (!s.loading and c.shortcut(.{ .key = 'r', .cmd = true }) and s.kube.context().len > 0) s.startClusterLoad(s.kube.context());
        ui.column(c, .{ .width = .fill, .height = .fill });
        defer ui.end(c);
        ui.row(c, .{ .width = .fill, .grow = 1 });
        defer ui.end(c);
        s.sidebar(c);
        ui.column(c, .{ .width = .fill, .height = .fill });
        defer ui.end(c);
        s.toolbar(c);
        if (s.terminal_open) {
            s.terminals.ensureTab();
            var split = ui.split(c, &s.terminal_split, .{ .vertical = true, .percent = true, .min = 140 });
            s.pageContent(c);
            split.second();
            s.terminalPanel(c);
            _ = split.end();
        } else {
            s.pageContent(c);
        }
    }

    fn pageContent(s: *AppState, c: *ui.Context) void {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .padding = .all(22), .gap = 16 });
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
    }

    fn sidebar(s: *AppState, c: *ui.Context) void {
        const th = c.theme;
        ui.column(c, .{
            .width = .{ .px = 236 },
            .height = .fill,
            .padding = .{ .top = 42, .left = 12, .right = 12, .bottom = 12 },
            .gap = 3,
            .background = th.surface.alpha(0.72),
        });
        defer ui.end(c);
        ui.row(c, .{ .gap = 10, .align_items = .center });
        _ = ui.image(c, .{ .key = "goldfish-brand-icon", .bytes = brand_icon, .size = .{ .w = 38, .h = 38 }, .radius = 10, .label = "Goldfish" });
        ui.column(c, .{ .gap = 0 });
        ui.text(c, "goldfish", .{ .size = 20, .weight = .bold, .color = th.text });
        ui.text(c, "Kubernetes · AWS", .{ .size = 10.5, .weight = .medium, .color = th.accent });
        ui.end(c);
        ui.end(c);
        ui.text(c, "3-second memory. same as your log retention.", .{ .size = 9.5, .color = th.muted, .wrap = true });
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
        if (s.kube.context_items.len > 0) {
            const contexts = s.contextOptions(c);
            if (s.toolbar_context_index >= contexts.len) s.toolbar_context_index = 0;
            if (ui.select(c, &s.toolbar_context_index, contexts, &s.toolbar_context_select, .{ .width = .{ .px = 220 }, .label = "Kubernetes context", .disabled = s.loading }).changed) {
                if (s.toolbar_context_index < s.kube.context_items.len) s.startClusterLoad(s.kube.context_items[s.toolbar_context_index].name);
            }
        }
        if (ui.button(c, if (s.terminal_open) "Close Terminal" else "Terminal", .{ .icon = "terminal", .disabled = s.kube.context().len == 0 }).clicked) s.terminal_open = !s.terminal_open;
        if (ui.button(c, if (s.loading) "Refreshing…" else "Refresh", .{ .icon = "arrow.clockwise", .disabled = s.loading or s.kube.context().len == 0 }).clicked) s.startLoad();
    }

    fn contextOptions(s: *AppState, c: *ui.Context) []const []const u8 {
        const options = c.alloc().alloc([]const u8, s.kube.context_items.len) catch return &.{};
        for (s.kube.context_items, 0..) |item, index| options[index] = item.name;
        return options;
    }

    fn heading(_: *AppState, c: *ui.Context, title: []const u8, subtitle: []const u8) void {
        ui.heading(c, title);
        ui.text(c, subtitle, .{ .color = c.theme.muted, .wrap = true });
    }

    fn overview(s: *AppState, c: *ui.Context) void {
        s.heading(c, if (s.kube.context().len > 0) s.kube.context() else "Goldfish Overview", c.print("Kubernetes {s} · live read-only inventory", .{s.kube.kubernetes_version}));
        if (s.loading) ui.text(c, "Refreshing cluster and cloud inventory… Existing data remains visible.", .{ .size = 11, .color = c.theme.accent });
        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 12, .gap_y = 12 });
            defer grid.end();
            metricTextCard(c, "Nodes", c.print("{d}/{d}", .{ countReadyNodes(s.kube.node_items), s.kube.node_items.len }), "ready", "server.rack");
            metricTextCard(c, "Pods", c.print("{d}/{d}", .{ countRunningPods(s.kube.pod_items), s.kube.pod_items.len }), "running", "cube");
            metricCard(c, "Workloads", s.kube.workloads, "controllers", "shippingbox");
            metricCard(c, "Namespaces", s.kube.namespaces, s.kube.kubernetes_version, "folder");
            metricCard(c, "Warnings", s.kube.warnings, "warning events", "exclamationmark.triangle");
        }
        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 12, .gap_y = 12 });
            defer grid.end();
            donutCard(c, "Pods running", ratioPercent(countRunningPods(s.kube.pod_items), s.kube.pod_items.len), "Across all namespaces");
            donutCard(c, "Nodes ready", ratioPercent(countReadyNodes(s.kube.node_items), s.kube.node_items.len), "Kubernetes Ready condition");
            donutCard(c, "Node CPU", averageNodeCPU(s.kube.node_metrics), "Average live usage");
            donutCard(c, "Node memory", averageNodeMemory(s.kube.node_metrics), "Average live usage");
        }
        if (s.kube.issueText().len > 0) {
            const notice = ui.alert(c, "Kubernetes connection", s.kube.issueText(), .{ .kind = .warning });
            notice.end();
        }
        for (s.kube.issues()) |issue| {
            const notice = ui.alert(c, "Partial Kubernetes inventory", issue, .{ .kind = .warning });
            notice.end();
        }
        s.dashboardAlerts(c);
        s.dashboardWorkloads(c);
        s.deploymentSurface(c);
    }

    fn dashboardAlerts(s: *AppState, c: *ui.Context) void {
        if (s.kube.alerts.len == 0) return;
        ui.text(c, "Immediate resource issues", .{ .size = 16, .weight = .semibold });
        const limit = @min(s.kube.alerts.len, 5);
        for (s.kube.alerts[0..limit]) |alert| {
            var row = ui.div(c).row().wFull().px(12).py(9).gap(10).itemsCenter().rounded(8).bg(c.theme.surface).hover(c.theme.surface_hover);
            defer row.end();
            if (row.clicked()) s.navigateToAlert(alert);
            ui.icon(c, if (alert.severity == .critical) "exclamationmark.octagon.fill" else "exclamationmark.triangle.fill", .{ .size = 14, .color = if (alert.severity == .critical) c.theme.danger else c.theme.warning });
            ui.text(c, c.print("{s}/{s}", .{ alert.namespace, alert.resource }), .{ .size = 12, .weight = .semibold });
            ui.text(c, alert.message, .{ .size = 11, .color = c.theme.muted, .wrap = true });
            ui.spacer(c);
            ui.icon(c, "arrow.right", .{ .size = 11, .color = c.theme.muted });
        }
    }

    fn dashboardWorkloads(s: *AppState, c: *ui.Context) void {
        var degraded: usize = 0;
        for (s.kube.workload_items) |item| if (!std.mem.eql(u8, item.status, "Healthy") and !std.mem.eql(u8, item.status, "Complete") and !std.mem.eql(u8, item.status, "Scheduled")) {
            degraded += 1;
        };
        ui.card(c, .{ .width = .fill, .gap = 7 });
        defer ui.end(c);
        ui.text(c, "Workload health", .{ .size = 16, .weight = .semibold });
        if (degraded == 0) {
            ui.text(c, "No degraded workloads are visible.", .{ .size = 12, .color = c.theme.muted });
            return;
        }
        var shown: usize = 0;
        for (s.kube.workload_items) |item| {
            if (std.mem.eql(u8, item.status, "Healthy") or std.mem.eql(u8, item.status, "Complete") or std.mem.eql(u8, item.status, "Scheduled")) continue;
            ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
            ui.text(c, item.name, .{ .weight = .semibold });
            ui.text(c, c.print("{s} · {s}", .{ item.namespace, item.kind }), .{ .size = 11, .color = c.theme.muted });
            ui.spacer(c);
            ui.text(c, c.print("{d}/{d} · {s}", .{ item.ready, item.desired, item.status }), .{ .mono = true, .size = 11, .color = c.theme.warning });
            ui.end(c);
            shown += 1;
            if (shown == 5) break;
        }
    }

    fn deploymentSurface(s: *AppState, c: *ui.Context) void {
        const selected_context = for (s.kube.context_items) |item| {
            if (std.mem.eql(u8, item.name, s.kube.context())) break item;
        } else null;
        var external_endpoints: usize = 0;
        for (s.kube.network_items) |item| if (item.endpoint.len > 0 and !std.mem.eql(u8, item.endpoint, "—") and !std.mem.eql(u8, item.endpoint, "None")) {
            external_endpoints += 1;
        };
        ui.card(c, .{ .width = .fill, .gap = 7 });
        defer ui.end(c);
        ui.text(c, "Deployment surface", .{ .size = 16, .weight = .semibold });
        detailLine(c, "Context", if (s.kube.context().len > 0) s.kube.context() else "—");
        if (selected_context) |item| {
            detailLine(c, "Cluster", item.cluster);
            detailLine(c, "API server", item.server);
            detailLine(c, "Identity", item.user);
        }
        detailLine(c, "External endpoints", c.print("{d}", .{external_endpoints}));
    }

    fn resources(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Resource Usage", "Live CPU and memory, requests, limits, OOMKills, restarts, HPA and VPA context");
        const options = s.namespaceOptions(c);
        if (s.usage_namespace_filter >= options.len) s.usage_namespace_filter = 0;
        ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
        ui.text(c, "Namespace", .{ .size = 12, .color = c.theme.muted });
        if (ui.select(c, &s.usage_namespace_filter, options, &s.usage_namespace_select, .{ .width = .{ .px = 220 }, .label = "Resource usage namespace" }).changed) s.usage_table.selected = null;
        ui.spacer(c);
        ui.text(c, "Alerts start at 75%; 90% is critical.", .{ .size = 11, .color = c.theme.muted });
        ui.end(c);

        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 12, .gap_y = 12 });
            defer grid.end();
            donutCard(c, "Node CPU", averageNodeCPU(s.kube.node_metrics), if (s.kube.node_metrics.len == 0) "Metrics Server required" else c.print("Average across {d} nodes", .{s.kube.node_metrics.len}));
            donutCard(c, "Node memory", averageNodeMemory(s.kube.node_metrics), if (s.kube.node_metrics.len == 0) "Metrics Server required" else c.print("Average across {d} nodes", .{s.kube.node_metrics.len}));
        }
        resourceExplanation(c);
        s.alertsPanel(c);
        s.podUsageTable(c);
        s.autoscalingGuidance(c);
        for (s.kube.issues()) |issue| if (std.ascii.findIgnoreCase(issue, "metrics") != null) {
            const notice = ui.alert(c, "Metrics unavailable or partial", issue, .{ .kind = .warning });
            notice.end();
        };
    }

    fn selectedUsageNamespace(s: *const AppState) ?[]const u8 {
        if (s.usage_namespace_filter == 0) return null;
        const index = s.usage_namespace_filter - 1;
        if (index >= s.kube.namespace_items.len) return null;
        return s.kube.namespace_items[index].name;
    }

    fn alertsPanel(s: *AppState, c: *ui.Context) void {
        const shown = filteredIndices(c, s.kube.alerts, s.selectedUsageNamespace());
        if (shown.len == 0) return;
        ui.text(c, "Resource alerts", .{ .size = 16, .weight = .semibold });
        ui.text(c, "Click an alert to open the affected Pod or Node.", .{ .size = 11, .color = c.theme.muted });
        for (shown) |index| {
            const alert = s.kube.alerts[index];
            var row = ui.div(c).row().wFull().px(12).py(10).gap(10).itemsCenter().rounded(8).bg(c.theme.surface).hover(c.theme.surface_hover);
            defer row.end();
            if (row.clicked()) s.navigateToAlert(alert);
            ui.icon(c, if (alert.severity == .critical) "exclamationmark.octagon.fill" else "exclamationmark.triangle.fill", .{ .size = 15, .color = c.theme.warning });
            ui.column(c, .{ .grow = 1, .gap = 3 });
            ui.text(c, c.print("{s}/{s}", .{ alert.namespace, alert.resource }), .{ .size = 12, .weight = .semibold });
            ui.text(c, alert.message, .{ .size = 11, .color = c.theme.muted, .wrap = true });
            ui.end(c);
            ui.textf(c, .{ .mono = true, .size = 12, .color = c.theme.warning }, "{d:.0}%", .{alert.utilization_percent orelse 75});
            ui.icon(c, "arrow.right", .{ .size = 12, .color = c.theme.muted });
        }
    }

    fn navigateToAlert(s: *AppState, alert: kube_model.Alert) void {
        s.page = .kubernetes;
        s.resource_table.selected = null;
        s.resource_search.clear();
        if (std.mem.eql(u8, alert.namespace, "cluster")) {
            s.resource_tab = 1;
            s.namespace_filter = 0;
            for (s.kube.node_items, 0..) |node, index| if (std.mem.eql(u8, node.name, alert.resource)) {
                s.resource_table.selected = index;
                s.resource_table.reveal = index;
                break;
            };
            return;
        }
        s.resource_tab = 0;
        s.namespace_filter = 0;
        for (s.kube.namespace_items, 0..) |namespace, index| if (std.mem.eql(u8, namespace.name, alert.namespace)) {
            s.namespace_filter = index + 1;
            break;
        };
        var filtered_row: usize = 0;
        for (s.kube.pod_items) |pod| {
            if (!std.mem.eql(u8, pod.namespace, alert.namespace)) continue;
            if (std.mem.eql(u8, pod.name, alert.resource)) {
                s.resource_table.selected = filtered_row;
                s.resource_table.reveal = filtered_row;
                break;
            }
            filtered_row += 1;
        }
    }

    fn podUsageTable(s: *AppState, c: *ui.Context) void {
        ui.text(c, "Pod CPU and memory", .{ .size = 16, .weight = .semibold });
        ui.text(c, "Usage compared with requests and limits. Select a row for owner, Service, restart and OOM context.", .{ .size = 11, .color = c.theme.muted, .wrap = true });
        const shown = filteredIndices(c, s.kube.pod_metrics, s.selectedUsageNamespace());
        if (shown.len == 0) {
            ui.card(c, .{ .gap = 5 });
            ui.text(c, "Pod metrics unavailable", .{ .weight = .semibold });
            ui.text(c, "Install Metrics Server or grant access to metrics.k8s.io. Pod requests, limits, OOMKills and restarts remain available in Kubernetes > Pods.", .{ .size = 11, .color = c.theme.muted, .wrap = true });
            ui.end(c);
            return;
        }
        const columns = [_]ui.TableColumn{
            .{ .title = "Namespace", .width = 125 },          .{ .title = "Pod", .min_width = 190 },
            .{ .title = "Owner", .min_width = 160 },          .{ .title = "Services", .min_width = 135 },
            .{ .title = "CPU used", .width = 85 },            .{ .title = "CPU req / limit", .width = 140 },
            .{ .title = "CPU %", .width = 70 },               .{ .title = "Memory used", .width = 100 },
            .{ .title = "Memory req / limit", .width = 155 }, .{ .title = "Memory %", .width = 80 },
        };
        var table = ui.table(c, &s.usage_table, &columns, shown.len, .{ .height = .{ .px = 300 }, .row_height = 34, .sideways = true, .frozen = 2 });
        while (table.next()) |row| {
            const item = s.kube.pod_metrics[shown[row]];
            const pod = findPod(s.kube.pod_items, item.namespace, item.name);
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                1 => ui.text(c, item.name, .{ .color = table.textColor() }),
                2 => if (pod) |value| ui.text(c, c.print("{s}/{s}", .{ value.owner_kind, value.owner_name }), .{}) else ui.text(c, "—", .{}),
                3 => if (pod) |value| ui.text(c, if (value.services.len == 0) "—" else value.services[0], .{}) else ui.text(c, "—", .{}),
                4 => ui.textf(c, .{ .mono = true }, "{d:.0}m", .{item.cpu_millicores}),
                5 => if (pod) |value| ui.text(c, c.print("{d:.0}m / {d:.0}m", .{ value.cpu_request_millicores, value.cpu_limit_millicores }), .{ .mono = true }) else ui.text(c, "—", .{}),
                6 => utilizationCell(c, item.cpu_percent_of_limit),
                7 => ui.text(c, c.print("{d:.0}Mi", .{item.memory_bytes / 1_048_576.0}), .{ .mono = true }),
                8 => if (pod) |value| ui.text(c, c.print("{d:.0}Mi / {d:.0}Mi", .{ value.memory_request_bytes / 1_048_576.0, value.memory_limit_bytes / 1_048_576.0 }), .{ .mono = true }) else ui.text(c, "—", .{}),
                else => utilizationCell(c, item.memory_percent_of_limit),
            };
        }
        _ = table.end();
        if (s.usage_table.selected) |row| if (row < shown.len) {
            const item = s.kube.pod_metrics[shown[row]];
            if (findPod(s.kube.pod_items, item.namespace, item.name)) |pod| s.podDetail(c, pod, &s.usage_table);
        };
    }

    fn autoscalingGuidance(s: *AppState, c: *ui.Context) void {
        ui.text(c, "Autoscaling context", .{ .size = 16, .weight = .semibold });
        ui.text(c, "HPA changes replica count. VPA recommends or changes Pod requests and limits.", .{ .size = 11, .color = c.theme.muted });
        const shown = filteredIndices(c, s.kube.autoscaler_items, s.selectedUsageNamespace());
        if (shown.len == 0) {
            ui.text(c, "No HPA or VPA resources are visible in this namespace and context.", .{ .size = 12, .color = c.theme.muted });
            return;
        }
        for (shown) |index| {
            const item = s.kube.autoscaler_items[index];
            ui.card(c, .{ .gap = 4 });
            ui.text(c, c.print("{s} · {s}/{s}", .{ item.kind, item.namespace, item.name }), .{ .size = 12, .weight = .semibold });
            ui.text(c, c.print("Target {s} · current {s} · desired {s}", .{ item.target, item.current, item.desired }), .{ .size = 11, .color = c.theme.muted });
            ui.end(c);
        }
    }

    fn kubernetesPage(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Kubernetes", "Live resources from the active context. Secret values are never requested or stored.");
        if (ui.tabs(c, &resource_tabs, &s.resource_tab, .{}).changed) {
            s.resource_table.selected = null;
            s.namespace_filter = 0;
            s.resource_search.clear();
        }
        ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
        if (isNamespacedTab(s.resource_tab)) {
            const options = s.namespaceOptions(c);
            if (s.namespace_filter >= options.len) s.namespace_filter = 0;
            ui.text(c, "Namespace", .{ .size = 12, .color = c.theme.muted });
            if (ui.select(c, &s.namespace_filter, options, &s.namespace_select, .{ .width = .{ .px = 210 }, .label = "Namespace" }).changed) s.resource_table.selected = null;
        }
        ui.spacer(c);
        if (ui.textField(c, &s.resource_search, .{ .placeholder = "Filter current tab", .width = .{ .px = 220 } }).changed) s.resource_table.selected = null;
        ui.textf(c, .{ .size = 11, .color = c.theme.muted }, "Context: {s}", .{s.kube.context()});
        ui.end(c);
        ui.card(c, .{ .gap = 10 });
        defer ui.end(c);
        switch (s.resource_tab) {
            0 => s.podsTable(c),
            1 => s.nodesTable(c),
            2 => s.namespacesTable(c),
            3 => s.networkTable(c),
            4 => s.configMapsTable(c),
            5 => s.secretsTable(c),
            6 => s.eventsTable(c),
            7 => s.storageTable(c),
            8 => s.autoscalingTable(c),
            else => s.workloadsTable(c),
        }
    }

    fn namespaceOptions(s: *AppState, c: *ui.Context) []const []const u8 {
        const options = c.alloc().alloc([]const u8, s.kube.namespace_items.len + 1) catch return &.{"All namespaces"};
        options[0] = "All namespaces";
        for (s.kube.namespace_items, 0..) |namespace, index| options[index + 1] = namespace.name;
        return options;
    }

    fn selectedNamespace(s: *const AppState) ?[]const u8 {
        if (s.namespace_filter == 0) return null;
        const index = s.namespace_filter - 1;
        if (index >= s.kube.namespace_items.len) return null;
        return s.kube.namespace_items[index].name;
    }

    fn podsTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.pod_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.pod_items.len, "pods");
        const columns = [_]ui.TableColumn{
            .{ .title = "Phase", .width = 90 },         .{ .title = "Namespace", .width = 130 },
            .{ .title = "Name", .min_width = 210 },     .{ .title = "Owner", .min_width = 160 },
            .{ .title = "Services", .min_width = 140 }, .{ .title = "Ready", .width = 70 },
            .{ .title = "Restarts", .width = 75 },      .{ .title = "CPU", .width = 80 },
            .{ .title = "Memory", .width = 90 },        .{ .title = "Issue", .width = 105 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true, .frozen = 3 });
        while (table.next()) |row| {
            const pod = s.kube.pod_items[shown[row]];
            const metric = findPodMetric(s.kube.pod_metrics, pod.namespace, pod.name);
            var ready: [32]u8 = undefined;
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, pod.phase, .{ .color = if (std.mem.eql(u8, pod.phase, "Running")) c.theme.success else c.theme.warning }),
                1 => ui.text(c, pod.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, pod.name, .{ .color = table.textColor() }),
                3 => ui.text(c, c.print("{s}/{s}", .{ pod.owner_kind, pod.owner_name }), .{}),
                4 => ui.text(c, if (pod.services.len == 0) "—" else if (pod.services.len == 1) pod.services[0] else c.print("{s} +{d}", .{ pod.services[0], pod.services.len - 1 }), .{}),
                5 => ui.text(c, pod.readiness(&ready), .{ .mono = true }),
                6 => ui.textf(c, .{ .mono = true, .color = if (pod.restarts >= 5) c.theme.warning else c.theme.text }, "{d}", .{pod.restarts}),
                7 => if (metric) |value| ui.textf(c, .{ .mono = true }, "{d:.0}m", .{value.cpu_millicores}) else ui.text(c, "—", .{}),
                8 => if (metric) |value| ui.textf(c, .{ .mono = true }, "{d:.0}Mi", .{value.memory_bytes / 1_048_576.0}) else ui.text(c, "—", .{}),
                else => ui.text(c, if (pod.oom_killed) "OOMKilled" else if (pod.restarts >= 5) c.print("{d} restarts", .{pod.restarts}) else "—", .{ .color = if (pod.oom_killed or pod.restarts >= 5) c.theme.warning else c.theme.muted }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Pod, s.resource_table.selected, shown, s.kube.pod_items)) |pod| s.podDetail(c, pod, &s.resource_table);
    }

    fn podDetail(_: *AppState, c: *ui.Context, pod: kube_model.Pod, state: *ui.TableState) void {
        detailHeaderClosable(c, "Pod context", pod.name, state);
        detailLine(c, "Namespace", pod.namespace);
        detailLine(c, "Owner", c.print("{s}/{s}", .{ pod.owner_kind, pod.owner_name }));
        detailLine(c, "Node / IP", c.print("{s} · {s}", .{ pod.node_name, pod.pod_ip }));
        detailLine(c, "Requests", c.print("CPU {d:.0}m · Memory {d:.0}Mi", .{ pod.cpu_request_millicores, pod.memory_request_bytes / 1_048_576.0 }));
        detailLine(c, "Limits", c.print("CPU {d:.0}m · Memory {d:.0}Mi", .{ pod.cpu_limit_millicores, pod.memory_limit_bytes / 1_048_576.0 }));
        detailLine(c, "Services", if (pod.services.len == 0) "None matched" else c.print("{d} matched: {s}", .{ pod.services.len, pod.services[0] }));
        if (pod.oom_killed) ui.text(c, "OOMKilled was detected in current or previous container state.", .{ .color = c.theme.warning, .wrap = true });
    }

    fn nodesTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.node_items, null, s.resource_search.text());
        tableCount(c, shown.len, s.kube.node_items.len, "nodes");
        const columns = [_]ui.TableColumn{
            .{ .title = "Node", .min_width = 220 },    .{ .title = "Ready", .width = 75 },
            .{ .title = "CPU", .width = 85 },          .{ .title = "Memory", .width = 90 },
            .{ .title = "Kubelet", .width = 120 },     .{ .title = "Architecture", .width = 105 },
            .{ .title = "Internal IP", .width = 130 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const node = s.kube.node_items[shown[row]];
            const metric = findNodeMetric(s.kube.node_metrics, node.name);
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, node.name, .{ .color = table.textColor() }),
                1 => ui.text(c, if (node.ready) "Ready" else "Not Ready", .{ .color = if (node.ready) c.theme.success else c.theme.warning }),
                2 => if (metric) |value| ui.textf(c, .{ .mono = true }, "{d:.0}%", .{value.cpu_percent}) else ui.text(c, "—", .{}),
                3 => if (metric) |value| ui.textf(c, .{ .mono = true }, "{d:.0}%", .{value.memory_percent}) else ui.text(c, "—", .{}),
                4 => ui.text(c, node.kubelet_version, .{ .mono = true }),
                5 => ui.text(c, node.architecture, .{}),
                else => ui.text(c, node.internal_ip, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Node, s.resource_table.selected, shown, s.kube.node_items)) |node| {
            detailHeaderClosable(c, "Node context", node.name, &s.resource_table);
            detailLine(c, "What it does", "Runs Pods and reports capacity, health and kubelet status.");
            detailLine(c, "Provider", node.provider_id);
            detailLine(c, "Platform", c.print("{s} · {s}", .{ node.os_image, node.architecture }));
            detailLine(c, "Created", node.created_at);
        }
    }

    fn namespacesTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.namespace_items, null, s.resource_search.text());
        tableCount(c, shown.len, s.kube.namespace_items.len, "namespaces");
        const columns = [_]ui.TableColumn{ .{ .title = "Namespace", .min_width = 260 }, .{ .title = "Phase", .width = 120 }, .{ .title = "Created", .min_width = 200 } };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 360 }, .row_height = 34 });
        while (table.next()) |row| {
            const namespace = s.kube.namespace_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, namespace.name, .{ .color = table.textColor() }),
                1 => ui.text(c, namespace.phase, .{ .color = if (std.mem.eql(u8, namespace.phase, "Active")) c.theme.success else c.theme.warning }),
                else => ui.text(c, namespace.created_at, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Namespace, s.resource_table.selected, shown, s.kube.namespace_items)) |namespace| {
            detailHeaderClosable(c, "Namespace context", namespace.name, &s.resource_table);
            detailLine(c, "Status", namespace.phase);
            detailLine(c, "Created", namespace.created_at);
        }
    }

    fn networkTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.network_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.network_items.len, "network resources");
        const columns = [_]ui.TableColumn{
            .{ .title = "Kind", .width = 90 },              .{ .title = "Namespace", .width = 130 },
            .{ .title = "Name", .min_width = 190 },         .{ .title = "Exposure", .width = 110 },
            .{ .title = "Endpoint", .min_width = 220 },     .{ .title = "Ports", .width = 95 },
            .{ .title = "Port-forward", .min_width = 360 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true, .frozen = 3 });
        while (table.next()) |row| {
            const resource = s.kube.network_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, resource.kind, .{ .color = table.textColor() }),
                1 => ui.text(c, resource.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, resource.name, .{ .color = table.textColor() }),
                3 => ui.text(c, resource.exposure, .{}),
                4 => ui.text(c, resource.endpoint, .{ .mono = true }),
                5 => if (resource.ports.len == 0) ui.text(c, "—", .{}) else ui.text(c, c.print("{d} ({d} total)", .{ resource.ports[0], resource.ports.len }), .{ .mono = true }),
                else => ui.text(c, portForwardText(c, s.kube.context(), resource), .{ .mono = true, .size = 10.5 }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Network, s.resource_table.selected, shown, s.kube.network_items)) |resource| s.networkDetail(c, resource);
    }

    fn networkDetail(s: *AppState, c: *ui.Context, resource: kube_model.Network) void {
        detailHeaderClosable(c, "Network context", c.print("{s}/{s}", .{ resource.kind, resource.name }), &s.resource_table);
        detailLine(c, "Endpoint", resource.endpoint);
        if (std.mem.eql(u8, resource.kind, "Service") and resource.ports.len > 0) {
            ui.text(c, "Copyable port-forward commands", .{ .size = 11, .weight = .semibold, .color = c.theme.muted });
            for (resource.ports) |port| {
                c.next_key_int = port;
                const command = c.print("kubectl --context \"{s}\" --namespace \"{s}\" port-forward service/{s} {d}:{d}", .{ s.kube.context(), resource.namespace, resource.name, port, port });
                ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
                ui.text(c, command, .{ .mono = true, .size = 11, .wrap = true });
                ui.spacer(c);
                if (ui.button(c, "Copy", .{ .variant = .ghost }).clicked) c.clipboard.write(c.clipboard.ctx, command);
                ui.end(c);
            }
        }
    }

    fn configMapsTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.config_map_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.config_map_items.len, "ConfigMaps");
        const columns = [_]ui.TableColumn{ .{ .title = "Namespace", .width = 160 }, .{ .title = "ConfigMap", .min_width = 280 }, .{ .title = "Created", .min_width = 220 } };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 360 }, .row_height = 34 });
        while (table.next()) |row| {
            const item = s.kube.config_map_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                1 => ui.text(c, item.name, .{ .color = table.textColor() }),
                else => ui.text(c, item.created_at, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.ConfigMap, s.resource_table.selected, shown, s.kube.config_map_items)) |item| {
            detailHeaderClosable(c, "ConfigMap context", item.name, &s.resource_table);
            detailLine(c, "Namespace", item.namespace);
            detailLine(c, "Created", item.created_at);
        }
    }

    fn secretsTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.secret_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.secret_items.len, "Secrets");
        ui.text(c, "Metadata only. Goldfish never requests Secret data or stringData.", .{ .size = 11, .color = c.theme.muted });
        const columns = [_]ui.TableColumn{
            .{ .title = "Namespace", .width = 155 }, .{ .title = "Secret", .min_width = 240 },
            .{ .title = "Type", .min_width = 180 },  .{ .title = "Created", .min_width = 210 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 340 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = s.kube.secret_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                1 => ui.text(c, item.name, .{ .color = table.textColor() }),
                2 => ui.text(c, item.secret_type, .{ .mono = true }),
                else => ui.text(c, item.created_at, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Secret, s.resource_table.selected, shown, s.kube.secret_items)) |item| {
            detailHeaderClosable(c, "Secret metadata", item.name, &s.resource_table);
            detailLine(c, "Namespace", item.namespace);
            detailLine(c, "Type", item.secret_type);
            detailLine(c, "Created", item.created_at);
            detailLine(c, "Values", "Never loaded by Goldfish");
        }
    }

    fn eventsTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.event_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.event_items.len, "events");
        const columns = [_]ui.TableColumn{
            .{ .title = "Type", .width = 85 },           .{ .title = "Namespace", .width = 130 },
            .{ .title = "Reason", .width = 140 },        .{ .title = "Object", .min_width = 190 },
            .{ .title = "Last seen", .min_width = 190 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const event = s.kube.event_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, event.event_type, .{ .color = if (std.mem.eql(u8, event.event_type, "Warning")) c.theme.warning else table.textColor() }),
                1 => ui.text(c, event.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, event.reason, .{}),
                3 => ui.text(c, c.print("{s}/{s}", .{ event.object_kind, event.object_name }), .{}),
                else => ui.text(c, event.last_seen, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Event, s.resource_table.selected, shown, s.kube.event_items)) |event| {
            detailHeaderClosable(c, "Event context", event.reason, &s.resource_table);
            detailLine(c, "Object", c.print("{s}/{s}", .{ event.object_kind, event.object_name }));
            detailLine(c, "Message", event.message);
        }
    }

    fn storageTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.storage_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.storage_items.len, "storage resources");
        const columns = [_]ui.TableColumn{
            .{ .title = "Kind", .width = 160 },     .{ .title = "Namespace", .width = 120 },
            .{ .title = "Name", .min_width = 190 }, .{ .title = "Status", .width = 100 },
            .{ .title = "Capacity", .width = 90 },  .{ .title = "StorageClass", .min_width = 150 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = s.kube.storage_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.kind, .{ .color = table.textColor() }),
                1 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, item.name, .{ .color = table.textColor() }),
                3 => ui.text(c, item.status, .{}),
                4 => ui.text(c, item.capacity, .{ .mono = true }),
                else => ui.text(c, item.storage_class, .{}),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Storage, s.resource_table.selected, shown, s.kube.storage_items)) |item| {
            detailHeaderClosable(c, "Storage context", item.name, &s.resource_table);
            detailLine(c, "Claim / volume", item.claim);
        }
    }

    fn autoscalingTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.autoscaler_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.autoscaler_items.len, "autoscalers");
        const columns = [_]ui.TableColumn{
            .{ .title = "Kind", .width = 180 },     .{ .title = "Namespace", .width = 130 },
            .{ .title = "Name", .min_width = 180 }, .{ .title = "Target", .min_width = 180 },
            .{ .title = "Current", .width = 80 },   .{ .title = "Desired", .width = 90 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 330 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = s.kube.autoscaler_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.kind, .{ .color = table.textColor() }),
                1 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, item.name, .{ .color = table.textColor() }),
                3 => ui.text(c, item.target, .{}),
                4 => ui.text(c, item.current, .{ .mono = true }),
                else => ui.text(c, item.desired, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Autoscaler, s.resource_table.selected, shown, s.kube.autoscaler_items)) |item| {
            detailHeaderClosable(c, "Autoscaler context", item.name, &s.resource_table);
            detailLine(c, "Namespace", item.namespace);
            detailLine(c, "Target", item.target);
            detailLine(c, "Current / desired", c.print("{s} / {s}", .{ item.current, item.desired }));
            detailLine(c, "Min / max replicas", c.print("{d} / {d}", .{ item.min_replicas, item.max_replicas }));
        }
        if (!s.kube.vpa_available) ui.text(c, "Vertical Pod Autoscaler API is not installed or not permitted for this context.", .{ .size = 11, .color = c.theme.muted });
    }

    fn workloadsTable(s: *AppState, c: *ui.Context) void {
        const shown = filteredResourceIndices(c, s.kube.workload_items, s.selectedNamespace(), s.resource_search.text());
        tableCount(c, shown.len, s.kube.workload_items.len, "workloads");
        const columns = [_]ui.TableColumn{
            .{ .title = "Kind", .width = 120 },     .{ .title = "Namespace", .width = 140 },
            .{ .title = "Name", .min_width = 230 }, .{ .title = "Ready", .width = 80 },
            .{ .title = "Status", .width = 110 },
        };
        var table = ui.table(c, &s.resource_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = s.kube.workload_items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.kind, .{ .color = table.textColor() }),
                1 => ui.text(c, item.namespace, .{ .color = table.textColor() }),
                2 => ui.text(c, item.name, .{ .color = table.textColor() }),
                3 => ui.text(c, c.print("{d}/{d}", .{ item.ready, item.desired }), .{ .mono = true }),
                else => ui.text(c, item.status, .{ .color = if (std.mem.eql(u8, item.status, "Healthy") or std.mem.eql(u8, item.status, "Complete") or std.mem.eql(u8, item.status, "Scheduled")) c.theme.success else c.theme.warning }),
            };
        }
        _ = table.end();
        if (selectedItem(kube_model.Workload, s.resource_table.selected, shown, s.kube.workload_items)) |item| {
            detailHeaderClosable(c, "Workload context", item.name, &s.resource_table);
            detailLine(c, "Namespace / kind", c.print("{s} · {s}", .{ item.namespace, item.kind }));
            detailLine(c, "Ready / desired", c.print("{d} / {d}", .{ item.ready, item.desired }));
            detailLine(c, "Status", item.status);
        }
    }

    fn awsPage(s: *AppState, c: *ui.Context) void {
        s.heading(c, "AWS Infrastructure", "Read-only ELBv2, ACM, VPC, WAF and Route 53 context through your existing AWS CLI profile");
        if (ui.tabs(c, &aws_tabs, &s.aws_tab, .{}).changed) {
            s.cloud_table.selected = null;
            s.aws_search.clear();
        }
        ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
        if (s.cloud.profile_items.len > 0) {
            const profiles = s.awsProfileOptions(c);
            if (ui.select(c, &s.aws_profile_index, profiles, &s.aws_profile_select, .{ .width = .{ .px = 180 }, .label = "AWS profile" }).changed) {
                if (s.aws_profile_index < s.cloud.profile_items.len) {
                    const profile = s.cloud.profile_items[s.aws_profile_index].name;
                    if (aws.defaultRegion(s.gpa, s.io, profile) catch null) |region| {
                        defer s.gpa.free(region);
                        s.aws_region.set(region);
                    } else s.aws_region.clear();
                }
                s.cloud_table.selected = null;
            }
            _ = ui.textField(c, &s.aws_region, .{ .placeholder = "Region", .width = .{ .px = 135 } });
            if (ui.button(c, if (s.loading) "Loading…" else "Load", .{ .icon = "arrow.clockwise", .disabled = s.loading }).clicked) s.startCloudLoad();
        } else {
            ui.text(c, c.print("{d} profiles detected", .{s.cloud.profiles}), .{ .size = 11, .color = c.theme.muted });
        }
        if (s.aws_tab != 0) {
            ui.spacer(c);
            if (ui.textField(c, &s.aws_search, .{ .placeholder = "Filter current tab", .width = .{ .px = 200 } }).changed) s.cloud_table.selected = null;
        }
        ui.spacer(c);
        if (s.cloud.selected_profile.len > 0 and s.cloud.region.len > 0) ui.text(c, c.print("Loaded: {s} · {s}", .{ s.cloud.selected_profile, s.cloud.region }), .{ .size = 11, .color = c.theme.muted });
        ui.end(c);
        if (s.cloud.issueText().len > 0) {
            const notice = ui.alert(c, "AWS connection", s.cloud.issueText(), .{ .kind = .warning });
            notice.end();
        }
        for (s.cloud.issues()) |issue| {
            const notice = ui.alert(c, "Partial AWS inventory", issue, .{ .kind = .warning });
            notice.end();
        }
        ui.card(c, .{ .gap = 10 });
        defer ui.end(c);
        switch (s.aws_tab) {
            0 => s.awsOverview(c),
            1 => s.loadBalancersTable(c),
            2 => s.listenersTable(c),
            3 => s.listenerRulesTable(c),
            4 => s.targetGroupsTable(c),
            5 => s.targetHealthTable(c),
            6 => s.certificatesTable(c),
            7 => s.vpcsTable(c),
            8 => s.subnetsTable(c),
            9 => s.securityGroupsTable(c),
            10 => s.webAclsTable(c),
            else => s.hostedZonesTable(c),
        }
    }

    fn awsProfileOptions(s: *AppState, c: *ui.Context) []const []const u8 {
        const options = c.alloc().alloc([]const u8, s.cloud.profile_items.len) catch return &.{};
        for (s.cloud.profile_items, 0..) |profile, index| options[index] = profile.name;
        return options;
    }

    fn awsOverview(s: *AppState, c: *ui.Context) void {
        const inventory = s.cloud.inventory;
        if (inventory.identity) |identity| {
            detailHeader(c, "Caller identity", identity.account_id);
            detailLine(c, "ARN", identity.arn);
        }
        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 10, .gap_y = 10 });
            defer grid.end();
            metricCard(c, "Load balancers", inventory.load_balancers.len, "ALB, NLB and GWLB", "arrow.triangle.branch");
            metricCard(c, "Target groups", inventory.target_groups.len, c.print("{d} targets", .{inventory.target_health.len}), "scope");
            metricCard(c, "Certificates", inventory.certificates.len, "ACM", "checkmark.seal");
            metricCard(c, "VPCs / Subnets", inventory.vpcs.len + inventory.subnets.len, c.print("{d} / {d}", .{ inventory.vpcs.len, inventory.subnets.len }), "network");
            metricCard(c, "Listeners", inventory.listeners.len, c.print("{d} rules", .{inventory.listener_rules.len}), "point.3.connected.trianglepath.dotted");
            metricCard(c, "Security groups", inventory.security_groups.len, "network boundaries", "lock.shield");
            metricCard(c, "WAF web ACLs", inventory.web_acls.len, "regional + CloudFront", "shield");
            metricCard(c, "Hosted zones", inventory.hosted_zones.len, "Route 53", "globe");
            metricCard(c, "Kubernetes links", s.infrastructureLinkCount(), "Ingress to AWS load balancer", "link");
        }
        s.infrastructureLinks(c);
    }

    fn infrastructureLinkCount(s: *const AppState) usize {
        var count: usize = 0;
        for (s.kube.network_items) |resource| {
            if (!std.mem.eql(u8, resource.kind, "Ingress")) continue;
            for (s.cloud.inventory.load_balancers) |load_balancer| if (hostnamesEqual(resource.endpoint, load_balancer.dns_name)) {
                count += 1;
                break;
            };
        }
        return count;
    }

    fn infrastructureLinks(s: *AppState, c: *ui.Context) void {
        if (s.infrastructureLinkCount() == 0) return;
        detailHeader(c, "Deployment locations", "Kubernetes Ingress → AWS load balancer");
        for (s.kube.network_items) |resource| {
            if (!std.mem.eql(u8, resource.kind, "Ingress")) continue;
            for (s.cloud.inventory.load_balancers) |load_balancer| {
                if (!hostnamesEqual(resource.endpoint, load_balancer.dns_name)) continue;
                ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center, .padding = .xy(8, 5) });
                ui.text(c, c.print("{s}/{s}", .{ resource.namespace, resource.name }), .{ .weight = .semibold });
                ui.icon(c, "arrow.right", .{ .size = 11, .color = c.theme.muted });
                ui.text(c, load_balancer.name, .{ .weight = .semibold });
                ui.spacer(c);
                ui.text(c, c.print("{s} · {s} · {d} AZs", .{ load_balancer.vpc_id, load_balancer.scheme, load_balancer.availability_zones.len }), .{ .size = 11, .mono = true, .color = c.theme.muted });
                ui.end(c);
            }
        }
    }

    fn loadBalancersTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.load_balancers;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "load balancers");
        const columns = [_]ui.TableColumn{
            .{ .title = "Name", .min_width = 190 }, .{ .title = "Type", .width = 90 },          .{ .title = "Scheme", .width = 115 },
            .{ .title = "State", .width = 90 },     .{ .title = "DNS name", .min_width = 250 }, .{ .title = "VPC", .width = 125 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.name, .{ .color = table.textColor() }),
                1 => ui.text(c, item.load_balancer_type, .{}),
                2 => ui.text(c, item.scheme, .{}),
                3 => ui.text(c, item.state, .{ .color = if (std.mem.eql(u8, item.state, "active")) c.theme.success else c.theme.warning }),
                4 => ui.text(c, item.dns_name, .{ .mono = true }),
                else => ui.text(c, item.vpc_id, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.LoadBalancer, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Load balancer context", item.name);
            detailLine(c, "DNS", item.dns_name);
            detailLine(c, "VPC / zones", c.print("{s} · {d} AZs", .{ item.vpc_id, item.availability_zones.len }));
            detailLine(c, "Security groups", c.print("{d}", .{item.security_group_ids.len}));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn listenersTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.listeners;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "listeners");
        const columns = [_]ui.TableColumn{
            .{ .title = "Protocol", .width = 90 },     .{ .title = "Port", .width = 65 },                .{ .title = "SSL policy", .min_width = 180 },
            .{ .title = "Certificates", .width = 95 }, .{ .title = "Default action", .min_width = 145 }, .{ .title = "Load balancer ARN", .min_width = 300 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.protocol, .{ .color = table.textColor() }),
                1 => ui.text(c, optionalPort(c, item.port), .{ .mono = true }),
                2 => ui.text(c, emptyDash(item.ssl_policy), .{}),
                3 => ui.textf(c, .{ .mono = true }, "{d}", .{item.certificates.len}),
                4 => ui.text(c, firstAction(item.default_actions), .{}),
                else => ui.text(c, item.load_balancer_arn, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.Listener, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Listener context", c.print("{s}:{s}", .{ item.protocol, optionalPort(c, item.port) }));
            detailLine(c, "Certificates", c.print("{d}", .{item.certificates.len}));
            detailLine(c, "Default action", firstAction(item.default_actions));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn listenerRulesTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.listener_rules;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "listener rules");
        const columns = [_]ui.TableColumn{
            .{ .title = "Priority", .width = 90 },    .{ .title = "Default", .width = 75 },       .{ .title = "Conditions", .width = 100 },
            .{ .title = "Action", .min_width = 160 }, .{ .title = "Rule ARN", .min_width = 330 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.priority, .{ .color = table.textColor(), .mono = true }),
                1 => ui.text(c, if (item.is_default) "Yes" else "No", .{}),
                2 => ui.textf(c, .{ .mono = true }, "{d}", .{item.conditions.len}),
                3 => ui.text(c, firstAction(item.actions), .{}),
                else => ui.text(c, item.arn, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.ListenerRule, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Listener rule context", c.print("Priority {s}", .{item.priority}));
            detailLine(c, "Conditions", c.print("{d}", .{item.conditions.len}));
            detailLine(c, "Actions", c.print("{d} · {s}", .{ item.actions.len, firstAction(item.actions) }));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn targetGroupsTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.target_groups;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "target groups");
        const columns = [_]ui.TableColumn{
            .{ .title = "Name", .min_width = 190 },    .{ .title = "Protocol", .width = 85 },          .{ .title = "Port", .width = 65 },
            .{ .title = "Target type", .width = 100 }, .{ .title = "Health check", .min_width = 180 }, .{ .title = "VPC", .width = 125 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.name, .{ .color = table.textColor() }),
                1 => ui.text(c, item.protocol, .{}),
                2 => ui.text(c, optionalPort(c, item.port), .{ .mono = true }),
                3 => ui.text(c, item.target_type, .{}),
                4 => ui.text(c, c.print("{s} {s}", .{ item.health_check_protocol, item.health_check_path }), .{}),
                else => ui.text(c, item.vpc_id, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.TargetGroup, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Target group context", item.name);
            detailLine(c, "Target", c.print("{s} · {s}:{s}", .{ item.target_type, item.protocol, optionalPort(c, item.port) }));
            detailLine(c, "Health check", c.print("{s} {s}", .{ item.health_check_protocol, item.health_check_path }));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn targetHealthTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.target_health;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "targets");
        const columns = [_]ui.TableColumn{
            .{ .title = "Target", .min_width = 170 }, .{ .title = "Port", .width = 65 },        .{ .title = "Zone", .width = 105 },
            .{ .title = "Health", .width = 100 },     .{ .title = "Reason", .min_width = 190 }, .{ .title = "Target group ARN", .min_width = 300 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.target_id, .{ .color = table.textColor(), .mono = true }),
                1 => ui.text(c, optionalPort(c, item.target_port), .{ .mono = true }),
                2 => ui.text(c, emptyDash(item.availability_zone), .{}),
                3 => ui.text(c, item.state, .{ .color = if (std.mem.eql(u8, item.state, "healthy")) c.theme.success else c.theme.warning }),
                4 => ui.text(c, emptyDash(item.reason), .{}),
                else => ui.text(c, item.target_group_arn, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.TargetHealth, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Target health context", item.target_id);
            detailLine(c, "State / reason", c.print("{s} · {s}", .{ item.state, emptyDash(item.reason) }));
            detailLine(c, "Description", emptyDash(item.description));
            detailLine(c, "Target group", item.target_group_arn);
        }
    }

    fn certificatesTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.certificates;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "certificates");
        const columns = [_]ui.TableColumn{
            .{ .title = "Domain", .min_width = 230 }, .{ .title = "Status", .width = 120 },      .{ .title = "In use", .width = 75 },
            .{ .title = "Type", .width = 100 },       .{ .title = "Expires", .min_width = 190 }, .{ .title = "ARN", .min_width = 300 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.domain_name, .{ .color = table.textColor() }),
                1 => ui.text(c, item.status, .{ .color = if (std.mem.eql(u8, item.status, "ISSUED")) c.theme.success else c.theme.warning }),
                2 => ui.text(c, if (item.in_use) "Yes" else "No", .{}),
                3 => ui.text(c, item.certificate_type, .{}),
                4 => ui.text(c, emptyDash(item.not_after), .{ .mono = true }),
                else => ui.text(c, item.arn, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.CertificateSummary, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "ACM certificate context", item.domain_name);
            detailLine(c, "Status / in use", c.print("{s} · {s}", .{ item.status, if (item.in_use) "Yes" else "No" }));
            detailLine(c, "Expires", emptyDash(item.not_after));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn vpcsTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.vpcs;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "VPCs");
        const columns = [_]ui.TableColumn{ .{ .title = "Name", .min_width = 190 }, .{ .title = "VPC ID", .width = 150 }, .{ .title = "CIDR", .width = 140 }, .{ .title = "State", .width = 90 }, .{ .title = "Default", .width = 75 } };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 360 }, .row_height = 34 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.displayName(), .{ .color = table.textColor() }),
                1 => ui.text(c, item.id, .{ .mono = true }),
                2 => ui.text(c, item.cidr_block, .{ .mono = true }),
                3 => ui.text(c, item.state, .{}),
                else => ui.text(c, if (item.is_default) "Yes" else "No", .{}),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.Vpc, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "VPC context", item.displayName());
            detailLine(c, "ID / CIDR", c.print("{s} · {s}", .{ item.id, item.cidr_block }));
            detailLine(c, "Owner", item.owner_id);
        }
    }

    fn subnetsTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.subnets;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "subnets");
        const columns = [_]ui.TableColumn{
            .{ .title = "Name", .min_width = 180 }, .{ .title = "Subnet ID", .width = 160 }, .{ .title = "VPC", .width = 145 },
            .{ .title = "CIDR", .width = 130 },     .{ .title = "AZ", .width = 105 },        .{ .title = "Free IPs", .width = 80 },
            .{ .title = "Public IP", .width = 85 },
        };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.displayName(), .{ .color = table.textColor() }),
                1 => ui.text(c, item.id, .{ .mono = true }),
                2 => ui.text(c, item.vpc_id, .{ .mono = true }),
                3 => ui.text(c, item.cidr_block, .{ .mono = true }),
                4 => ui.text(c, item.availability_zone, .{}),
                5 => ui.textf(c, .{ .mono = true }, "{d}", .{item.available_ip_address_count}),
                else => ui.text(c, if (item.map_public_ip_on_launch) "Mapped" else "Private", .{}),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.Subnet, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Subnet context", item.displayName());
            detailLine(c, "VPC / CIDR", c.print("{s} · {s}", .{ item.vpc_id, item.cidr_block }));
            detailLine(c, "Availability Zone", item.availability_zone);
            detailLine(c, "Available IPs", c.print("{d}", .{item.available_ip_address_count}));
        }
    }

    fn securityGroupsTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.security_groups;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "security groups");
        const columns = [_]ui.TableColumn{ .{ .title = "Name", .min_width = 190 }, .{ .title = "Group ID", .width = 150 }, .{ .title = "VPC", .width = 145 }, .{ .title = "Inbound", .width = 80 }, .{ .title = "Outbound", .width = 85 }, .{ .title = "Description", .min_width = 240 } };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.displayName(), .{ .color = table.textColor() }),
                1 => ui.text(c, item.id, .{ .mono = true }),
                2 => ui.text(c, item.vpc_id, .{ .mono = true }),
                3 => ui.textf(c, .{ .mono = true }, "{d}", .{item.inbound_rule_count}),
                4 => ui.textf(c, .{ .mono = true }, "{d}", .{item.outbound_rule_count}),
                else => ui.text(c, item.description, .{}),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.SecurityGroup, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Security group context", item.displayName());
            detailLine(c, "Group / VPC", c.print("{s} · {s}", .{ item.id, item.vpc_id }));
            detailLine(c, "Rules", c.print("{d} inbound · {d} outbound", .{ item.inbound_rule_count, item.outbound_rule_count }));
            detailLine(c, "Description", item.description);
        }
    }

    fn webAclsTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.web_acls;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "web ACLs");
        const columns = [_]ui.TableColumn{ .{ .title = "Name", .min_width = 190 }, .{ .title = "Scope", .width = 100 }, .{ .title = "Default", .width = 100 }, .{ .title = "Rules", .width = 75 }, .{ .title = "Capacity", .width = 85 }, .{ .title = "ARN", .min_width = 310 } };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 350 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.name, .{ .color = table.textColor() }),
                1 => ui.text(c, item.scope, .{}),
                2 => ui.text(c, emptyDash(item.default_action), .{}),
                3 => ui.textf(c, .{ .mono = true }, "{d}", .{item.rule_count}),
                4 => ui.textf(c, .{ .mono = true }, "{d}", .{item.capacity}),
                else => ui.text(c, item.arn, .{ .mono = true }),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.WebAcl, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "WAF context", item.name);
            detailLine(c, "Scope / default", c.print("{s} · {s}", .{ item.scope, emptyDash(item.default_action) }));
            detailLine(c, "Rules / capacity", c.print("{d} · {d}", .{ item.rule_count, item.capacity }));
            detailLine(c, "ARN", item.arn);
        }
    }

    fn hostedZonesTable(s: *AppState, c: *ui.Context) void {
        const items = s.cloud.inventory.hosted_zones;
        const shown = searchIndices(c, items, s.aws_search.text());
        tableCount(c, shown.len, items.len, "hosted zones");
        const columns = [_]ui.TableColumn{ .{ .title = "Zone", .min_width = 230 }, .{ .title = "ID", .min_width = 180 }, .{ .title = "Private", .width = 80 }, .{ .title = "Records", .width = 80 }, .{ .title = "Comment", .min_width = 260 } };
        var table = ui.table(c, &s.cloud_table, &columns, shown.len, .{ .height = .{ .px = 360 }, .row_height = 34, .sideways = true });
        while (table.next()) |row| {
            const item = items[shown[row]];
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.name, .{ .color = table.textColor() }),
                1 => ui.text(c, item.id, .{ .mono = true }),
                2 => ui.text(c, if (item.private_zone) "Yes" else "No", .{}),
                3 => ui.textf(c, .{ .mono = true }, "{d}", .{item.record_count}),
                else => ui.text(c, emptyDash(item.comment), .{}),
            };
        }
        _ = table.end();
        if (selectedItem(aws_model.HostedZone, s.cloud_table.selected, shown, items)) |item| {
            detailHeader(c, "Route 53 context", item.name);
            detailLine(c, "Hosted zone ID", item.id);
            detailLine(c, "Visibility", if (item.private_zone) "Private" else "Public");
            detailLine(c, "Record count", c.print("{d}", .{item.record_count}));
        }
    }

    fn terminalPage(s: *AppState, c: *ui.Context) void {
        s.terminal_open = true;
        s.page = .overview;
        ui.label(c, "Opening terminal…");
    }

    fn connections(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Clusters", "Switch kubeconfig contexts without changing your global kubectl configuration");
        {
            var grid = ui.grid(c, .{ .columns = &.{ .{ .fr = 1 }, .{ .fr = 1 } }, .gap_x = 12, .gap_y = 12 });
            defer grid.end();
            metricCard(c, "Kubernetes contexts", s.kube.contexts, "kubeconfig", "point.3.connected.trianglepath.dotted");
            metricCard(c, "AWS profiles", s.cloud.profiles, "AWS CLI", "cloud");
        }
        ui.card(c, .{ .gap = 10 });
        defer ui.end(c);
        const items = s.kube.context_items;
        const columns = [_]ui.TableColumn{
            .{ .title = "Context", .min_width = 210 },    .{ .title = "Active", .width = 75 },
            .{ .title = "Cluster", .min_width = 180 },    .{ .title = "Namespace", .width = 130 },
            .{ .title = "API server", .min_width = 260 },
        };
        var table = ui.table(c, &s.connection_table, &columns, items.len, .{ .height = .{ .px = 310 }, .row_height = 36, .sideways = true, .frozen = 1 });
        while (table.next()) |row| {
            const item = items[row];
            const active = std.mem.eql(u8, item.name, s.kube.context());
            while (table.cell()) |column| switch (column) {
                0 => ui.text(c, item.name, .{ .color = table.textColor() }),
                1 => ui.text(c, if (active) "Active" else "", .{ .color = c.theme.success }),
                2 => ui.text(c, item.cluster, .{}),
                3 => ui.text(c, item.namespace, .{}),
                else => ui.text(c, item.server, .{ .mono = true }),
            };
        }
        const result = table.end();
        if (result.submitted) if (s.connection_table.selected) |row| if (row < items.len) s.startClusterLoad(items[row].name);
        if (s.connection_table.selected) |row| if (row < items.len) {
            const item = items[row];
            detailHeader(c, "Context", item.name);
            detailLine(c, "Cluster / user", c.print("{s} · {s}", .{ item.cluster, item.user }));
            detailLine(c, "Namespace", item.namespace);
            detailLine(c, "API server", item.server);
            if (ui.button(c, if (std.mem.eql(u8, item.name, s.kube.context())) "Active context" else "Open context", .{ .variant = .primary, .disabled = s.loading or std.mem.eql(u8, item.name, s.kube.context()), .icon = "arrow.right" }).clicked) s.startClusterLoad(item.name);
        };
    }

    fn settings(s: *AppState, c: *ui.Context) void {
        s.heading(c, "Settings", "Tool resolution, credentials boundary and native runtime status");
        {
            ui.card(c, .{ .gap = 8 });
            defer ui.end(c);
            ui.text(c, "Tools", .{ .size = 16, .weight = .semibold });
            statusRow(c, "kubectl", s.kube.kubectl_found);
            detailLine(c, "Resolved path", if (s.kube.toolPath().len > 0) s.kube.toolPath() else "Unavailable");
            statusRow(c, "AWS CLI", s.cloud.aws_found);
            detailLine(c, "Resolved path", if (s.cloud.toolPath().len > 0) s.cloud.toolPath() else "Unavailable");
        }
        {
            ui.card(c, .{ .gap = 8 });
            defer ui.end(c);
            ui.text(c, "Architecture and security", .{ .size = 16, .weight = .semibold });
            statusRow(c, "Zig 0.17.1 · native AppKit and Metal", true);
            statusRow(c, "Native PTY · libghostty-vt", true);
            statusRow(c, "No SwiftUI, WebKit, Electron, React, HTML or JavaScript runtime", true);
            detailLine(c, "Kubernetes auth", "Existing kubeconfig, exec plugins and RBAC permissions");
            detailLine(c, "AWS auth", "Existing AWS CLI profile, IAM Identity Center session and IAM permissions");
            detailLine(c, "Inventory", "Read-only structured Kubernetes and AWS commands");
            detailLine(c, "Secret values", "Never requested or stored");
        }
        {
            ui.card(c, .{ .width = .fill, .gap = 7 });
            defer ui.end(c);
            ui.text(c, "About Goldfish", .{ .size = 16, .weight = .semibold });
            detailLine(c, "Version", "0.7.0");
            detailLine(c, "Platform", "arm64 macOS 14+");
            detailLine(c, "Bundle ID", "com.aviral.goldfish");
            detailLine(c, "Author", "Aviral");
        }
    }

    fn terminalPanel(s: *AppState, c: *ui.Context) void {
        ui.column(c, .{ .width = .fill, .height = .fill, .background = c.theme.background });
        ui.row(c, .{ .width = .fill, .align_items = .center, .gap = 8, .padding = .xy(10, 6), .background = c.theme.surface });
        ui.icon(c, "terminal.fill", .{ .size = 14, .color = c.theme.accent });
        ui.text(c, "Native PTY Terminal", .{ .weight = .semibold });
        ui.text(c, if (s.kube.context().len > 0) s.kube.context() else "No Kubernetes context", .{ .size = 10.5, .mono = true, .color = c.theme.muted });
        ui.spacer(c);
        if (ui.button(c, "Stop", .{ .variant = .ghost, .size = 11 }).clicked) s.terminals.interrupt();
        if (ui.button(c, "Clear", .{ .variant = .ghost, .size = 11 }).clicked) s.terminals.clear();
        if (ui.button(c, "Close", .{ .variant = .ghost, .size = 11, .icon = "xmark" }).clicked) s.terminal_open = false;
        ui.end(c);
        s.terminals.tabsView(c);
        ui.column(c, .{ .width = .fill, .grow = 1, .background = c.theme.background });
        s.terminals.terminalView(c);
        ui.end(c);
        ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center, .padding = .all(7), .background = c.theme.surface });
        ui.text(c, "Protected launcher", .{ .size = 10.5, .color = c.theme.muted });
        const edited = ui.textField(c, &s.command, .{ .placeholder = "Command · confirms mutations · sudo opens macOS prompt", .width = .fill });
        const run_clicked = ui.button(c, "Run", .{ .variant = .primary, .size = 11 }).clicked;
        ui.end(c);
        if (edited.submitted or run_clicked) s.runCommand();
        ui.end(c);
        switch (ui.alertDialog(c, &s.confirm_dialog, "Run a command that can change the cluster or this Mac?", s.command.text(), &.{ "Run command", "Cancel" })) {
            .chosen => |choice| if (choice == 0) s.executeCommand() else s.confirm_dialog.close(),
            .dismissed => s.confirm_dialog.close(),
            .none => {},
        }
    }

    fn runCommand(s: *AppState) void {
        const input = std.mem.trim(u8, s.command.text(), " \t\r\n");
        if (input.len == 0) return;
        const parsed = command_parser.parse(input) catch {
            s.setTerminal("Invalid command\n");
            return;
        };
        if (parsed.requires_confirmation) {
            s.confirm_dialog.show();
            return;
        }
        s.executeCommand();
    }

    fn executeCommand(s: *AppState) void {
        const input = std.mem.trim(u8, s.command.text(), " \t\r\n");
        const parsed = command_parser.parse(input) catch {
            s.setTerminal("Invalid command\n");
            return;
        };
        s.confirm_dialog.close();
        if (std.mem.eql(u8, input, "sudo") or std.mem.startsWith(u8, input, "sudo ")) {
            s.runAdministratorCommand(std.mem.trim(u8, input["sudo".len..], " \t\r\n"));
            return;
        }
        const context_quoted = shellQuote(s.gpa, s.kube.context()) catch {
            s.setTerminal("OutOfMemory\n");
            return;
        };
        defer s.gpa.free(context_quoted);
        const command_source = if (parsed.kind == .kubectl and !std.mem.startsWith(u8, input, "kubectl"))
            std.fmt.allocPrint(s.gpa, "kubectl {s}", .{input}) catch {
                s.setTerminal("OutOfMemory\n");
                return;
            }
        else
            s.gpa.dupe(u8, input) catch {
                s.setTerminal("OutOfMemory\n");
                return;
            };
        defer s.gpa.free(command_source);
        const body = if (process.locate(s.io, .kubectl)) |kubectl_location| blk: {
            const kubectl_path = kubectl_location.path();
            const path_quoted = shellQuote(s.gpa, kubectl_path) catch break :blk command_source;
            defer s.gpa.free(path_quoted);
            break :blk std.fmt.allocPrint(s.gpa, "export PATH=/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; function kubectl {{ command {s} --context {s} \"$@\"; }}; {s}", .{ path_quoted, context_quoted, command_source }) catch command_source;
        } else command_source;
        defer if (body.ptr != command_source.ptr) s.gpa.free(body);
        s.runShell(input, body);
    }

    fn runAdministratorCommand(s: *AppState, body: []const u8) void {
        if (body.len == 0) {
            s.setTerminal("Enter a command after sudo.\n");
            return;
        }
        const context_quoted = shellQuote(s.gpa, s.kube.context()) catch {
            s.setTerminal("OutOfMemory\n");
            return;
        };
        defer s.gpa.free(context_quoted);
        const shell = std.fmt.allocPrint(s.gpa, "export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; export GOLDFISH_CONTEXT={s}; export CLUSTER_CONTEXT={s}; {s}", .{ context_quoted, context_quoted, body }) catch {
            s.setTerminal("OutOfMemory\n");
            return;
        };
        defer s.gpa.free(shell);
        const escaped = appleScriptEscape(s.gpa, shell) catch {
            s.setTerminal("OutOfMemory\n");
            return;
        };
        defer s.gpa.free(escaped);
        const source = std.fmt.allocPrint(s.gpa, "do shell script \"{s}\" with administrator privileges", .{escaped}) catch {
            s.setTerminal("OutOfMemory\n");
            return;
        };
        defer s.gpa.free(source);
        var result = process.runWithTimeout(s.gpa, s.io, "/usr/bin/osascript", &.{ "-e", source }, 300) catch |err| {
            s.setTerminal(@errorName(err));
            return;
        };
        defer result.deinit(s.gpa);
        s.showCommandResult(body, result.stdout, result.stderr);
    }

    fn runShell(s: *AppState, display: []const u8, body: []const u8) void {
        var result = process.run(s.gpa, s.io, "/bin/zsh", &.{ "-lc", body }) catch |err| {
            s.setTerminal(@errorName(err));
            return;
        };
        defer result.deinit(s.gpa);
        s.showCommandResult(display, result.stdout, result.stderr);
    }

    fn showCommandResult(s: *AppState, display: []const u8, stdout: []const u8, stderr: []const u8) void {
        s.terminal_len = 0;
        s.appendTerminal("$ ");
        s.appendTerminal(display);
        s.appendTerminal("\n");
        s.appendTerminal(stdout);
        s.appendTerminal(stderr);
        s.terminals.feed("\r\n\x1b[36m[Protected launcher]\x1b[0m\r\n");
        s.terminals.feed(stdout);
        s.terminals.feed(stderr);
        s.terminals.feed("\r\n");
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

fn shellQuote(a: std.mem.Allocator, input: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    try output.append(a, '\'');
    for (input) |byte| {
        if (byte == '\'') try output.appendSlice(a, "'\\''") else try output.append(a, byte);
    }
    try output.append(a, '\'');
    return output.toOwnedSlice(a);
}

fn appleScriptEscape(a: std.mem.Allocator, input: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    for (input) |byte| switch (byte) {
        '\\', '"' => {
            try output.append(a, '\\');
            try output.append(a, byte);
        },
        '\n', '\r' => try output.appendSlice(a, "; "),
        else => try output.append(a, byte),
    };
    return output.toOwnedSlice(a);
}

fn isNamespacedTab(tab: usize) bool {
    return switch (tab) {
        1, 2 => false,
        else => true,
    };
}

fn filteredIndices(c: *ui.Context, items: anytype, namespace: ?[]const u8) []const usize {
    const result = c.alloc().alloc(usize, items.len) catch return &.{};
    var count: usize = 0;
    for (items, 0..) |item, index| {
        if (namespace) |selected| if (!std.mem.eql(u8, item.namespace, selected)) continue;
        result[count] = index;
        count += 1;
    }
    return result[0..count];
}

fn filteredResourceIndices(c: *ui.Context, items: anytype, namespace: ?[]const u8, raw_query: []const u8) []const usize {
    const query = std.mem.trim(u8, raw_query, " \t\r\n");
    const result = c.alloc().alloc(usize, items.len) catch return &.{};
    var count: usize = 0;
    for (items, 0..) |item, index| {
        if (namespace) |selected| {
            if (comptime @hasField(@TypeOf(item), "namespace")) {
                if (!std.mem.eql(u8, item.namespace, selected)) continue;
            }
        }
        if (query.len > 0 and !resourceMatches(item, query)) continue;
        result[count] = index;
        count += 1;
    }
    return result[0..count];
}

fn resourceMatches(item: anytype, query: []const u8) bool {
    const info = @typeInfo(@TypeOf(item)).@"struct";
    inline for (info.field_names, info.field_types) |field_name, FieldType| {
        if (FieldType == []const u8) {
            if (std.ascii.findIgnoreCase(@field(item, field_name), query) != null) return true;
        }
    }
    return false;
}

fn searchIndices(c: *ui.Context, items: anytype, raw_query: []const u8) []const usize {
    const query = std.mem.trim(u8, raw_query, " \t\r\n");
    const result = c.alloc().alloc(usize, items.len) catch return &.{};
    var count: usize = 0;
    for (items, 0..) |item, index| {
        if (query.len > 0 and !resourceMatches(item, query)) continue;
        result[count] = index;
        count += 1;
    }
    return result[0..count];
}

fn selectedItem(comptime T: type, selected: ?usize, shown: []const usize, items: []const T) ?T {
    const row = selected orelse return null;
    if (row >= shown.len or shown[row] >= items.len) return null;
    return items[shown[row]];
}

fn hostnamesEqual(left: []const u8, right: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, left, "."), std.mem.trim(u8, right, "."));
}

fn portForwardText(c: *ui.Context, context: []const u8, resource: kube_model.Network) []const u8 {
    if (!std.mem.eql(u8, resource.kind, "Service")) return "Port-forward the backing Service";
    if (resource.ports.len == 0) return "No Service port available";
    const port = resource.ports[0];
    return c.print("kubectl --context \"{s}\" -n \"{s}\" port-forward service/{s} {d}:{d}", .{ context, resource.namespace, resource.name, port, port });
}

fn optionalPort(c: *ui.Context, port: ?u16) []const u8 {
    return if (port) |value| c.print("{d}", .{value}) else "—";
}

fn firstAction(actions: []const aws_model.ListenerAction) []const u8 {
    return if (actions.len > 0 and actions[0].action_type.len > 0) actions[0].action_type else "—";
}

fn emptyDash(value: []const u8) []const u8 {
    return if (value.len > 0) value else "—";
}

fn findPodMetric(metrics: []const kube_model.PodMetric, namespace: []const u8, name: []const u8) ?kube_model.PodMetric {
    for (metrics) |metric| if (std.mem.eql(u8, metric.namespace, namespace) and std.mem.eql(u8, metric.name, name)) return metric;
    return null;
}

fn findNodeMetric(metrics: []const kube_model.NodeMetric, name: []const u8) ?kube_model.NodeMetric {
    for (metrics) |metric| if (std.mem.eql(u8, metric.name, name)) return metric;
    return null;
}

fn tableCount(c: *ui.Context, shown: usize, total: usize, label: []const u8) void {
    if (shown == total)
        ui.textf(c, .{ .size = 11, .color = c.theme.muted }, "{d} {s}", .{ shown, label })
    else
        ui.textf(c, .{ .size = 11, .color = c.theme.muted }, "{d} of {d} {s}", .{ shown, total, label });
}

fn detailHeader(c: *ui.Context, title: []const u8, resource: []const u8) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = c.theme.border }, .none, null);
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
    ui.text(c, resource, .{ .size = 13, .weight = .semibold });
    ui.end(c);
}

fn resourceExplanation(c: *ui.Context) void {
    ui.card(c, .{ .gap = 7 });
    defer ui.end(c);
    ui.text(c, "How to read this", .{ .size = 16, .weight = .semibold });
    detailLine(c, "Usage", "What containers consume now from Metrics Server.");
    detailLine(c, "Request", "What the scheduler reserves when placing a Pod.");
    detailLine(c, "Limit", "The configured maximum; memory above it can cause OOMKilled.");
    detailLine(c, "75% alert", "An early warning before a Pod or Node reaches its ceiling.");
    detailLine(c, "Service", "Services route traffic; their backing Pods consume CPU and memory.");
}

fn detailHeaderClosable(c: *ui.Context, title: []const u8, resource: []const u8, state: *ui.TableState) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = c.theme.border }, .none, null);
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
    ui.text(c, resource, .{ .size = 13, .weight = .semibold });
    ui.spacer(c);
    if (ui.button(c, "", .{ .variant = .ghost, .size = 10, .icon = "xmark" }).clicked) state.selected = null;
    ui.end(c);
}

fn detailLine(c: *ui.Context, label: []const u8, value: []const u8) void {
    ui.row(c, .{ .width = .fill, .gap = 10, .align_items = .start });
    _ = ui.div(c).w(115);
    ui.text(c, label, .{ .size = 11, .weight = .semibold, .color = c.theme.muted });
    ui.end(c);
    ui.text(c, value, .{ .size = 12, .mono = true, .wrap = true });
    ui.end(c);
}

fn donutCard(c: *ui.Context, title: []const u8, percent: ?f64, detail: []const u8) void {
    const value = std.math.clamp(percent orelse 0, 0, 100);
    const color = if (value >= 90) c.theme.danger else if (value >= 75) c.theme.warning else c.theme.accent;
    const slices = [_]ui.chart.PieSlice{
        .{ .label = "Used", .value = value, .color = color },
        .{ .label = "Available", .value = 100 - value, .color = c.theme.border },
    };
    ui.card(c, .{ .align_items = .center, .gap = 6 });
    defer ui.end(c);
    _ = ui.chart.pieChart(c, &slices, .{ .size = 108, .inner = 0.72, .pad = 0.015, .legend = false, .key = title });
    ui.text(c, title, .{ .size = 12, .weight = .semibold });
    ui.text(c, if (percent) |actual| c.print("{d:.0}%", .{actual}) else "—", .{ .size = 19, .weight = .bold, .color = color });
    ui.text(c, detail, .{ .size = 10.5, .color = c.theme.muted, .wrap = true });
}

fn averageNodeCPU(items: []const kube_model.NodeMetric) ?f64 {
    if (items.len == 0) return null;
    var total: f64 = 0;
    for (items) |item| total += item.cpu_percent;
    return total / @as(f64, @floatFromInt(items.len));
}

fn averageNodeMemory(items: []const kube_model.NodeMetric) ?f64 {
    if (items.len == 0) return null;
    var total: f64 = 0;
    for (items) |item| total += item.memory_percent;
    return total / @as(f64, @floatFromInt(items.len));
}

fn countReadyNodes(items: []const kube_model.Node) usize {
    var count: usize = 0;
    for (items) |item| if (item.ready) {
        count += 1;
    };
    return count;
}

fn countRunningPods(items: []const kube_model.Pod) usize {
    var count: usize = 0;
    for (items) |item| if (std.mem.eql(u8, item.phase, "Running")) {
        count += 1;
    };
    return count;
}

fn ratioPercent(value: usize, total: usize) ?f64 {
    if (total == 0) return null;
    return @as(f64, @floatFromInt(value)) / @as(f64, @floatFromInt(total)) * 100;
}

fn findPod(items: []const kube_model.Pod, namespace: []const u8, name: []const u8) ?kube_model.Pod {
    for (items) |item| if (std.mem.eql(u8, item.namespace, namespace) and std.mem.eql(u8, item.name, name)) return item;
    return null;
}

fn utilizationCell(c: *ui.Context, percent: ?f64) void {
    if (percent) |value|
        ui.textf(c, .{ .mono = true, .color = if (value >= 90) c.theme.danger else if (value >= 75) c.theme.warning else c.theme.text }, "{d:.0}%", .{value})
    else
        ui.text(c, "No limit", .{ .size = 11, .color = c.theme.muted });
}

fn metricTextCard(c: *ui.Context, title: []const u8, value: []const u8, detail: []const u8, icon: []const u8) void {
    ui.card(c, .{ .gap = 8 });
    defer ui.end(c);
    ui.row(c, .{ .width = .fill, .align_items = .center });
    ui.text(c, title, .{ .size = 11, .weight = .semibold, .color = c.theme.muted });
    ui.spacer(c);
    ui.icon(c, icon, .{ .size = 14, .color = c.theme.accent });
    ui.end(c);
    ui.text(c, value, .{ .size = 28, .weight = .bold, .mono = true });
    ui.text(c, detail, .{ .size = 11, .color = c.theme.muted });
}

fn metricCard(c: *ui.Context, title: []const u8, value: usize, detail: []const u8, icon: []const u8) void {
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

fn statusRow(c: *ui.Context, title: []const u8, ok: bool) void {
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    ui.icon(c, if (ok) "checkmark.circle.fill" else "xmark.circle", .{ .size = 13, .color = if (ok) c.theme.success else c.theme.warning });
    ui.text(c, title, .{});
    ui.end(c);
}

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    var open_terminal = false;
    var tool_diagnostics = false;
    while (args.next()) |argument| {
        if (std.mem.eql(u8, argument, "--goldfish-smoke-test") or std.mem.eql(u8, argument, "--cluster-smoke-test")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, "Goldfish native Zig macOS application 0.7.0\n");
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
    const app = try myzig.App.create(init, .{ .name = "Goldfish" });
    defer app.destroy();
    const state = try init.gpa.create(AppState);
    state.* = AppState.init(init.gpa, init.io);
    state.terminal_open = open_terminal;
    defer {
        state.deinit();
        init.gpa.destroy(state);
    }
    try mainthread.init();
    const window = try app.newWindow(.{
        .title = "Goldfish",
        .width = 1360,
        .height = 860,
        .min_width = 1080,
        .min_height = 700,
        .title_bar = .hidden,
        .on_event = .of(state, AppState.onWindowEvent),
        .content = .{ .view = .init(state, AppState.view) },
    });
    state.window = window;
    state.terminals.setWindow(window);
    state.startLoad();
    try app.run();
}

test {
    _ = quantity;
    _ = command_parser;
    _ = process;
    _ = kubernetes;
    _ = @import("kube_parser.zig");
    _ = terminal_workspace;
}

test "hostname links normalize case and trailing dots" {
    try std.testing.expect(hostnamesEqual("Internal-ALB.example.com.", ".internal-alb.EXAMPLE.com"));
    try std.testing.expect(!hostnamesEqual("a.example.com", "b.example.com"));
}

test "resource search is case insensitive across string fields" {
    const pod: kube_model.Pod = .{
        .namespace = "payments",
        .name = "API-Server",
        .phase = "Running",
        .node_name = "node-a",
        .pod_ip = "10.0.0.1",
        .owner_kind = "Deployment",
        .owner_name = "api",
        .containers = 1,
        .ready_containers = 1,
        .restarts = 0,
        .oom_killed = false,
        .cpu_request_millicores = 0,
        .cpu_limit_millicores = 0,
        .memory_request_bytes = 0,
        .memory_limit_bytes = 0,
        .labels = &.{},
        .created_at = "now",
    };
    try std.testing.expect(resourceMatches(pod, "api-server"));
    try std.testing.expect(resourceMatches(pod, "PAYMENTS"));
    try std.testing.expect(!resourceMatches(pod, "worker"));
}
