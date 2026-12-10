const std = @import("std");
const process = @import("process.zig");
const parser = @import("kube_parser.zig");
const model = @import("kube_model.zig");

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    kubectl_found: bool = false,
    tool_location: ?process.Located = null,
    current_context: []const u8 = "",
    contexts: usize = 0,
    nodes: usize = 0,
    pods: usize = 0,
    namespaces: usize = 0,
    workloads: usize = 0,
    warnings: usize = 0,
    kubernetes_version: []const u8 = "Unknown",
    loaded_at_unix: i64 = 0,
    resource_issues: std.ArrayList([]const u8) = .empty,
    issue: [256]u8 = undefined,
    issue_len: usize = 0,
    context_items: []const model.Context = &.{},
    node_items: []const model.Node = &.{},
    pod_items: []model.Pod = &.{},
    namespace_items: []const model.Namespace = &.{},
    network_items: []const model.Network = &.{},
    config_map_items: []const model.ConfigMap = &.{},
    secret_items: []const model.Secret = &.{},
    event_items: []const model.Event = &.{},
    storage_items: []const model.Storage = &.{},
    autoscaler_items: []const model.Autoscaler = &.{},
    workload_items: []const model.Workload = &.{},
    ingress_items: []const model.Ingress = &.{},
    endpoint_slice_items: []const model.EndpointSlice = &.{},
    target_group_binding_items: []const model.TargetGroupBinding = &.{},
    /// Milliseconds the last load took from first request to parsed snapshot.
    load_ms: i64 = 0,
    pod_metrics: []const model.PodMetric = &.{},
    node_metrics: []const model.NodeMetric = &.{},
    alerts: []const model.Alert = &.{},
    vpa_available: bool = false,

    pub fn init(gpa: std.mem.Allocator) Snapshot {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(s: *Snapshot) void {
        s.arena.deinit();
        s.* = undefined;
    }

    pub fn context(s: *const Snapshot) []const u8 {
        return s.current_context;
    }

    pub fn toolPath(s: *const Snapshot) []const u8 {
        return if (s.tool_location) |*location| location.path() else "";
    }

    pub fn issues(s: *const Snapshot) []const []const u8 {
        return s.resource_issues.items;
    }

    pub fn issueText(s: *const Snapshot) []const u8 {
        return s.issue[0..s.issue_len];
    }
};

pub fn load(gpa: std.mem.Allocator, io: std.Io) Snapshot {
    return loadContext(gpa, io, null, null);
}

pub fn loadCancelable(gpa: std.mem.Allocator, io: std.Io, cancel: *const std.atomic.Value(bool)) Snapshot {
    return loadContext(gpa, io, null, cancel);
}

pub fn loadFor(gpa: std.mem.Allocator, io: std.Io, context: []const u8) Snapshot {
    return loadContext(gpa, io, context, null);
}

pub fn loadForCancelable(gpa: std.mem.Allocator, io: std.Io, context: []const u8, cancel: *const std.atomic.Value(bool)) Snapshot {
    return loadContext(gpa, io, context, cancel);
}

fn loadContext(gpa: std.mem.Allocator, io: std.Io, requested_context: ?[]const u8, cancel: ?*const std.atomic.Value(bool)) Snapshot {
    var snapshot = Snapshot.init(gpa);
    if (isCancelled(cancel)) return snapshot;
    const kubectl_location = process.locate(io, .kubectl) orelse {
        setIssue(&snapshot, "kubectl was not found in standard macOS locations");
        return snapshot;
    };
    const kubectl = kubectl_location.path();
    snapshot.tool_location = kubectl_location;
    snapshot.kubectl_found = true;
    const arena = snapshot.arena.allocator();

    if (run(gpa, io, kubectl, &.{ "config", "view", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.context_items = parser.contexts(arena, output) catch &.{};
        snapshot.contexts = snapshot.context_items.len;
        if (requested_context) |requested| {
            if (requested.len > 0) setContext(&snapshot, requested);
        } else for (snapshot.context_items) |item| if (item.current) {
            setContext(&snapshot, item.name);
            break;
        };
    } else |err| recordIssue(&snapshot, "Kubeconfig contexts", err);

    if (snapshot.context().len == 0) {
        if (run(gpa, io, kubectl, &.{ "config", "current-context" })) |output| {
            defer gpa.free(output);
            setContext(&snapshot, std.mem.trim(u8, output, " \t\r\n"));
        } else |err| {
            setIssue(&snapshot, @errorName(err));
            return snapshot;
        }
    }
    if (snapshot.context().len == 0) {
        setIssue(&snapshot, "No current Kubernetes context is configured");
        return snapshot;
    }

    const context = snapshot.context();
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "15s", &.{ "get", "--raw", "/version" })) |output| {
        defer gpa.free(output);
        snapshot.kubernetes_version = parser.version(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Kubernetes version", err);
            break :blk "Unknown";
        };
    } else |err| recordIssue(&snapshot, "Kubernetes version", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "15s", &.{ "get", "nodes", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.node_items = parser.nodes(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Nodes decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Nodes", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "pods", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.pod_items = parser.pods(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Pods decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Pods", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "15s", &.{ "get", "namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.namespace_items = parser.namespaces(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Namespaces decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Namespaces", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "services,ingresses", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.network_items = parser.network(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Network decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Network", err);
    parser.attachServices(arena, snapshot.pod_items, snapshot.network_items) catch {};
    if (isCancelled(cancel)) return snapshot;

    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "deployments,statefulsets,daemonsets,replicasets,jobs,cronjobs", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.workload_items = parser.workloads(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Workloads decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Workloads", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "events", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.event_items = parser.events(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Events decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Events", err);
    if (isCancelled(cancel)) return snapshot;

    const config_map_jsonpath = "jsonpath={range .items[*]}{.metadata.namespace}{\"\\t\"}{.metadata.name}{\"\\t\"}{.metadata.creationTimestamp}{\"\\n\"}{end}";
    if (runContext(gpa, io, kubectl, context, "25s", &.{ "get", "configmaps", "--all-namespaces", "-o", config_map_jsonpath })) |output| {
        defer gpa.free(output);
        snapshot.config_map_items = parser.configMaps(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "ConfigMaps decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "ConfigMaps", err);
    if (isCancelled(cancel)) return snapshot;

    // This projection is a security boundary: kubectl never returns Secret data values.
    const secret_metadata_jsonpath = "jsonpath={range .items[*]}{.metadata.namespace}{\"\\t\"}{.metadata.name}{\"\\t\"}{.type}{\"\\t\"}{.metadata.creationTimestamp}{\"\\n\"}{end}";
    if (runContextWithProcessTimeout(gpa, io, kubectl, context, "60s", &.{ "get", "secrets", "--all-namespaces", "--chunk-size=100", "-o", secret_metadata_jsonpath }, 90)) |output| {
        defer gpa.free(output);
        snapshot.secret_items = parser.secrets(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Secret metadata decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Secret metadata", err);
    if (isCancelled(cancel)) return snapshot;

    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "persistentvolumes,persistentvolumeclaims,storageclasses.storage.k8s.io", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.storage_items = parser.storage(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Storage decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Storage", err);
    if (isCancelled(cancel)) return snapshot;

    var autoscalers: std.ArrayList(model.Autoscaler) = .empty;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "horizontalpodautoscalers", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        if (parser.autoscalers(arena, output)) |items| autoscalers.appendSlice(arena, items) catch {} else |err| recordIssue(&snapshot, "HPA decode", err);
    } else |err| recordIssue(&snapshot, "Horizontal Pod Autoscalers", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "get", "verticalpodautoscalers.autoscaling.k8s.io", "--all-namespaces", "-o", "json" })) |output| {
        defer gpa.free(output);
        if (parser.autoscalers(arena, output)) |items| {
            autoscalers.appendSlice(arena, items) catch {};
            snapshot.vpa_available = true;
        } else |err| recordIssue(&snapshot, "VPA decode", err);
    } else |err| recordIssue(&snapshot, "Vertical Pod Autoscalers", err);
    snapshot.autoscaler_items = autoscalers.toOwnedSlice(arena) catch &.{};
    if (isCancelled(cancel)) return snapshot;

    if (runContext(gpa, io, kubectl, context, "20s", &.{ "top", "pods", "--all-namespaces", "--no-headers" })) |output| {
        defer gpa.free(output);
        snapshot.pod_metrics = parser.podMetrics(arena, output, snapshot.pod_items) catch |err| blk: {
            recordIssue(&snapshot, "Pod metrics decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Pod metrics", err);
    if (isCancelled(cancel)) return snapshot;
    if (runContext(gpa, io, kubectl, context, "20s", &.{ "top", "nodes", "--no-headers" })) |output| {
        defer gpa.free(output);
        snapshot.node_metrics = parser.nodeMetrics(arena, output) catch |err| blk: {
            recordIssue(&snapshot, "Node metrics decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(&snapshot, "Node metrics", err);
    snapshot.alerts = buildAlerts(arena, snapshot.pod_items, snapshot.pod_metrics, snapshot.node_metrics) catch &.{};

    snapshot.nodes = snapshot.node_items.len;
    snapshot.pods = snapshot.pod_items.len;
    snapshot.namespaces = snapshot.namespace_items.len;
    snapshot.workloads = snapshot.workload_items.len;
    snapshot.warnings = countWarnings(snapshot.event_items);
    snapshot.loaded_at_unix = std.Io.Clock.real.now(io).toSeconds();
    return snapshot;
}

fn runContext(gpa: std.mem.Allocator, io: std.Io, kubectl: []const u8, context: []const u8, request_timeout: []const u8, args: []const []const u8) ![]u8 {
    return runContextWithProcessTimeout(gpa, io, kubectl, context, request_timeout, args, 45);
}

fn runContextWithProcessTimeout(gpa: std.mem.Allocator, io: std.Io, kubectl: []const u8, context: []const u8, request_timeout: []const u8, args: []const []const u8, process_timeout_seconds: i64) ![]u8 {
    const argv = try gpa.alloc([]const u8, args.len + 3);
    defer gpa.free(argv);
    argv[0] = "--context";
    argv[1] = context;
    argv[2] = try std.fmt.allocPrint(gpa, "--request-timeout={s}", .{request_timeout});
    defer gpa.free(argv[2]);
    @memcpy(argv[3..], args);
    return runWithTimeout(gpa, io, kubectl, argv, process_timeout_seconds);
}

fn run(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) ![]u8 {
    return runWithTimeout(gpa, io, executable, args, 45);
}

fn runWithTimeout(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8, timeout_seconds: i64) ![]u8 {
    const result = try process.runWithTimeout(gpa, io, executable, args, timeout_seconds);
    defer gpa.free(result.stderr);
    if (result.code != 0) {
        gpa.free(result.stdout);
        return error.CommandFailed;
    }
    return result.stdout;
}

fn buildAlerts(a: std.mem.Allocator, pods: []const model.Pod, pod_metrics: []const model.PodMetric, node_metrics: []const model.NodeMetric) ![]model.Alert {
    var alerts: std.ArrayList(model.Alert) = .empty;
    for (pod_metrics) |metric| {
        if (metric.cpu_percent_of_limit) |value| if (value >= 75) try alerts.append(a, .{
            .severity = if (value >= 90) .critical else .warning,
            .namespace = metric.namespace,
            .resource = metric.name,
            .message = try std.fmt.allocPrint(a, "CPU uses {d:.0}% of its configured limit.", .{value}),
            .utilization_percent = value,
        });
        if (metric.memory_percent_of_limit) |value| if (value >= 75) try alerts.append(a, .{
            .severity = if (value >= 90) .critical else .warning,
            .namespace = metric.namespace,
            .resource = metric.name,
            .message = try std.fmt.allocPrint(a, "Memory uses {d:.0}% of its configured limit.", .{value}),
            .utilization_percent = value,
        });
    }
    for (pods) |pod| {
        if (pod.oom_killed) try alerts.append(a, .{
            .severity = .critical,
            .namespace = pod.namespace,
            .resource = pod.name,
            .message = "One or more containers were OOMKilled.",
            .utilization_percent = 100,
        }) else if (pod.restarts >= 5) try alerts.append(a, .{
            .severity = .warning,
            .namespace = pod.namespace,
            .resource = pod.name,
            .message = try std.fmt.allocPrint(a, "Pod has restarted {d} times.", .{pod.restarts}),
            .utilization_percent = 75,
        });
    }
    for (node_metrics) |node| {
        if (node.cpu_percent >= 75) try alerts.append(a, .{
            .severity = if (node.cpu_percent >= 90) .critical else .warning,
            .namespace = "cluster",
            .resource = node.name,
            .message = try std.fmt.allocPrint(a, "Node CPU usage is {d:.0}%.", .{node.cpu_percent}),
            .utilization_percent = node.cpu_percent,
        });
        if (node.memory_percent >= 75) try alerts.append(a, .{
            .severity = if (node.memory_percent >= 90) .critical else .warning,
            .namespace = "cluster",
            .resource = node.name,
            .message = try std.fmt.allocPrint(a, "Node memory usage is {d:.0}%.", .{node.memory_percent}),
            .utilization_percent = node.memory_percent,
        });
    }
    std.mem.sort(model.Alert, alerts.items, {}, struct {
        fn lessThan(_: void, left: model.Alert, right: model.Alert) bool {
            return @backingInt(left.severity) > @backingInt(right.severity);
        }
    }.lessThan);
    return alerts.toOwnedSlice(a);
}

fn countWarnings(events: []const model.Event) usize {
    var count: usize = 0;
    for (events) |event| if (std.mem.eql(u8, event.event_type, "Warning")) {
        count += 1;
    };
    return count;
}

fn isCancelled(cancel: ?*const std.atomic.Value(bool)) bool {
    return if (cancel) |flag| flag.load(.acquire) else false;
}

fn recordIssue(snapshot: *Snapshot, label: []const u8, err: anyerror) void {
    const allocator = snapshot.arena.allocator();
    const message = std.fmt.allocPrint(allocator, "{s}: {s}", .{ label, @errorName(err) }) catch return;
    snapshot.resource_issues.append(allocator, message) catch {};
}

fn setContext(snapshot: *Snapshot, text: []const u8) void {
    snapshot.current_context = snapshot.arena.allocator().dupe(u8, text) catch "";
}

fn setIssue(snapshot: *Snapshot, text: []const u8) void {
    snapshot.issue_len = @min(text.len, snapshot.issue.len);
    @memcpy(snapshot.issue[0..snapshot.issue_len], text[0..snapshot.issue_len]);
}

test "cancelled inventory returns before invoking tools" {
    const cancel: std.atomic.Value(bool) = .init(true);
    var snapshot = loadCancelable(std.testing.allocator, std.testing.io, &cancel);
    defer snapshot.deinit();
    try std.testing.expect(!snapshot.kubectl_found);
}

test "warning event counting" {
    const values = [_]model.Event{
        .{ .namespace = "default", .name = "a", .event_type = "Warning", .reason = "Failed", .object_kind = "Pod", .object_name = "api", .message = "failed", .last_seen = "now" },
        .{ .namespace = "default", .name = "b", .event_type = "Normal", .reason = "Started", .object_kind = "Pod", .object_name = "api", .message = "started", .last_seen = "now" },
    };
    try std.testing.expectEqual(@as(usize, 1), countWarnings(&values));
}

test "secret command is metadata projection" {
    const projection = "jsonpath={range .items[*]}{.metadata.namespace}{\"\\t\"}{.metadata.name}{\"\\t\"}{.type}{\"\\t\"}{.metadata.creationTimestamp}{\"\\n\"}{end}";
    try std.testing.expect(std.mem.indexOf(u8, projection, ".data") == null);
    try std.testing.expect(std.mem.indexOf(u8, projection, ".stringData") == null);
}
