const std = @import("std");
const model = @import("kube_model.zig");
const quantity = @import("quantity.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

pub fn version(a: Allocator, input: []const u8) ![]const u8 {
    const root = try parse(a, input);
    return stringAt(root, &.{"gitVersion"}) orelse error.MissingGitVersion;
}

pub fn contexts(a: Allocator, input: []const u8) ![]model.Context {
    const root = try parse(a, input);
    const current = stringAt(root, &.{"current-context"}) orelse "";
    const source = arrayAt(root, &.{"contexts"}) orelse &.{};
    var result: std.ArrayList(model.Context) = .empty;
    for (source) |item| {
        const name = stringAt(item, &.{"name"}) orelse continue;
        const cluster = stringAt(item, &.{ "context", "cluster" }) orelse "—";
        const user = stringAt(item, &.{ "context", "user" }) orelse "—";
        const namespace = stringAt(item, &.{ "context", "namespace" }) orelse "default";
        var server: []const u8 = "—";
        if (arrayAt(root, &.{"clusters"})) |clusters| for (clusters) |candidate| {
            const candidate_name = stringAt(candidate, &.{"name"}) orelse continue;
            if (std.mem.eql(u8, candidate_name, cluster)) {
                server = stringAt(candidate, &.{ "cluster", "server" }) orelse "—";
                break;
            }
        };
        try result.append(a, .{
            .name = name,
            .cluster = cluster,
            .user = user,
            .namespace = namespace,
            .server = server,
            .current = std.mem.eql(u8, name, current),
        });
    }
    return result.toOwnedSlice(a);
}

pub fn nodes(a: Allocator, input: []const u8) ![]model.Node {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Node) = .empty;
    for (source) |item| {
        const name = stringAt(item, &.{ "metadata", "name" }) orelse continue;
        var ready = false;
        if (arrayAt(item, &.{ "status", "conditions" })) |conditions| for (conditions) |condition| {
            if (equalAt(condition, &.{"type"}, "Ready") and equalAt(condition, &.{"status"}, "True")) {
                ready = true;
                break;
            }
        };
        var internal_ip: []const u8 = "—";
        if (arrayAt(item, &.{ "status", "addresses" })) |addresses| for (addresses) |address| {
            if (equalAt(address, &.{"type"}, "InternalIP")) {
                internal_ip = stringAt(address, &.{"address"}) orelse "—";
                break;
            }
        };
        try result.append(a, .{
            .name = name,
            .ready = ready,
            .kubelet_version = stringAt(item, &.{ "status", "nodeInfo", "kubeletVersion" }) orelse "—",
            .os_image = stringAt(item, &.{ "status", "nodeInfo", "osImage" }) orelse "—",
            .architecture = stringAt(item, &.{ "status", "nodeInfo", "architecture" }) orelse "—",
            .provider_id = stringAt(item, &.{ "spec", "providerID" }) orelse "—",
            .internal_ip = internal_ip,
            .created_at = stringAt(item, &.{ "metadata", "creationTimestamp" }) orelse "—",
        });
    }
    return result.toOwnedSlice(a);
}

pub fn pods(a: Allocator, input: []const u8) ![]model.Pod {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Pod) = .empty;
    for (source) |item| {
        const name = stringAt(item, &.{ "metadata", "name" }) orelse continue;
        const namespace = stringAt(item, &.{ "metadata", "namespace" }) orelse "default";
        var owner_kind: []const u8 = "Unmanaged";
        var owner_name: []const u8 = "—";
        if (arrayAt(item, &.{ "metadata", "ownerReferences" })) |owners| if (owners.len > 0) {
            owner_kind = stringAt(owners[0], &.{"kind"}) orelse owner_kind;
            owner_name = stringAt(owners[0], &.{"name"}) orelse owner_name;
        };

        const containers = arrayAt(item, &.{ "spec", "containers" }) orelse &.{};
        var cpu_request: f64 = 0;
        var cpu_limit: f64 = 0;
        var memory_request: f64 = 0;
        var memory_limit: f64 = 0;
        for (containers) |container| {
            cpu_request += quantity.cpuMillicores(stringAt(container, &.{ "resources", "requests", "cpu" }) orelse "") catch 0;
            cpu_limit += quantity.cpuMillicores(stringAt(container, &.{ "resources", "limits", "cpu" }) orelse "") catch 0;
            memory_request += quantity.memoryBytes(stringAt(container, &.{ "resources", "requests", "memory" }) orelse "") catch 0;
            memory_limit += quantity.memoryBytes(stringAt(container, &.{ "resources", "limits", "memory" }) orelse "") catch 0;
        }

        const statuses = arrayAt(item, &.{ "status", "containerStatuses" }) orelse &.{};
        var ready_count: usize = 0;
        var restarts: usize = 0;
        var oom_killed = false;
        for (statuses) |status| {
            if (boolAt(status, &.{"ready"}) orelse false) ready_count += 1;
            restarts += nonNegativeUsize(intAt(status, &.{"restartCount"}) orelse 0);
            if (equalAt(status, &.{ "lastState", "terminated", "reason" }, "OOMKilled") or
                equalAt(status, &.{ "state", "terminated", "reason" }, "OOMKilled")) oom_killed = true;
        }

        try result.append(a, .{
            .namespace = namespace,
            .name = name,
            .phase = stringAt(item, &.{ "status", "phase" }) orelse "Unknown",
            .node_name = stringAt(item, &.{ "spec", "nodeName" }) orelse "—",
            .pod_ip = stringAt(item, &.{ "status", "podIP" }) orelse "—",
            .owner_kind = owner_kind,
            .owner_name = owner_name,
            .containers = if (containers.len > 0) containers.len else statuses.len,
            .ready_containers = ready_count,
            .restarts = restarts,
            .oom_killed = oom_killed,
            .cpu_request_millicores = cpu_request,
            .cpu_limit_millicores = cpu_limit,
            .memory_request_bytes = memory_request,
            .memory_limit_bytes = memory_limit,
            .labels = try labelsAt(a, item, &.{ "metadata", "labels" }),
            .created_at = stringAt(item, &.{ "metadata", "creationTimestamp" }) orelse "—",
        });
    }
    return result.toOwnedSlice(a);
}

pub fn namespaces(a: Allocator, input: []const u8) ![]model.Namespace {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Namespace) = .empty;
    for (source) |item| try result.append(a, .{
        .name = stringAt(item, &.{ "metadata", "name" }) orelse continue,
        .phase = stringAt(item, &.{ "status", "phase" }) orelse "Active",
        .created_at = stringAt(item, &.{ "metadata", "creationTimestamp" }) orelse "—",
    });
    return result.toOwnedSlice(a);
}

pub fn network(a: Allocator, input: []const u8) ![]model.Network {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Network) = .empty;
    for (source) |item| {
        const name = stringAt(item, &.{ "metadata", "name" }) orelse continue;
        const kind = stringAt(item, &.{"kind"}) orelse "Network";
        const namespace = stringAt(item, &.{ "metadata", "namespace" }) orelse "default";
        var endpoint: []const u8 = "—";
        if (arrayAt(item, &.{ "status", "loadBalancer", "ingress" })) |ingress| if (ingress.len > 0) {
            endpoint = stringAt(ingress[0], &.{"hostname"}) orelse stringAt(ingress[0], &.{"ip"}) orelse endpoint;
        };
        if (std.mem.eql(u8, endpoint, "—")) if (arrayAt(item, &.{ "spec", "rules" })) |rules| if (rules.len > 0) {
            endpoint = stringAt(rules[0], &.{"host"}) orelse endpoint;
        };
        if (std.mem.eql(u8, endpoint, "—")) endpoint = stringAt(item, &.{ "spec", "clusterIP" }) orelse endpoint;

        var ports: std.ArrayList(u16) = .empty;
        if (arrayAt(item, &.{ "spec", "ports" })) |source_ports| for (source_ports) |port| {
            const number = intAt(port, &.{"port"}) orelse continue;
            if (number > 0 and number <= std.math.maxInt(u16)) try ports.append(a, @intCast(number));
        };
        try result.append(a, .{
            .kind = kind,
            .namespace = namespace,
            .name = name,
            .exposure = if (std.mem.eql(u8, kind, "Ingress")) "Ingress" else stringAt(item, &.{ "spec", "type" }) orelse "Service",
            .endpoint = endpoint,
            .ports = try ports.toOwnedSlice(a),
            .selectors = try labelsAt(a, item, &.{ "spec", "selector" }),
        });
    }
    return result.toOwnedSlice(a);
}

pub fn attachServices(a: Allocator, pod_list: []model.Pod, network_list: []const model.Network) !void {
    for (pod_list) |*pod| {
        var names: std.ArrayList([]const u8) = .empty;
        for (network_list) |resource| {
            if (!std.mem.eql(u8, resource.kind, "Service") or
                !std.mem.eql(u8, resource.namespace, pod.namespace) or
                resource.selectors.len == 0) continue;
            var matches = true;
            for (resource.selectors) |selector| {
                const found = for (pod.labels) |label| {
                    if (std.mem.eql(u8, label.key, selector.key) and std.mem.eql(u8, label.value, selector.value)) break true;
                } else false;
                if (!found) {
                    matches = false;
                    break;
                }
            }
            if (matches) try names.append(a, resource.name);
        }
        pod.services = try names.toOwnedSlice(a);
    }
}

pub fn workloads(a: Allocator, input: []const u8) ![]model.Workload {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Workload) = .empty;
    for (source) |item| {
        const name = stringAt(item, &.{ "metadata", "name" }) orelse continue;
        const kind = stringAt(item, &.{"kind"}) orelse "Workload";
        var desired = intAt(item, &.{ "spec", "replicas" }) orelse intAt(item, &.{ "status", "desiredNumberScheduled" }) orelse intAt(item, &.{ "status", "replicas" }) orelse 0;
        var ready = intAt(item, &.{ "status", "numberReady" }) orelse intAt(item, &.{ "status", "readyReplicas" }) orelse intAt(item, &.{ "status", "availableReplicas" }) orelse 0;
        var status: []const u8 = undefined;
        if (std.mem.eql(u8, kind, "Job")) {
            desired = intAt(item, &.{ "spec", "completions" }) orelse 1;
            ready = intAt(item, &.{ "status", "succeeded" }) orelse 0;
            status = if ((intAt(item, &.{ "status", "failed" }) orelse 0) > 0) "Failed" else if (ready >= desired) "Complete" else "Running";
        } else if (std.mem.eql(u8, kind, "CronJob")) {
            desired = 1;
            ready = if (arrayAt(item, &.{ "status", "active" })) |active| @intCast(active.len) else 0;
            status = if (boolAt(item, &.{ "spec", "suspend" }) orelse false) "Suspended" else if (ready > 0) "Running" else "Scheduled";
        } else status = if (desired == 0) "Idle" else if (ready >= desired) "Healthy" else "Degraded";
        try result.append(a, .{
            .kind = kind,
            .namespace = stringAt(item, &.{ "metadata", "namespace" }) orelse "default",
            .name = name,
            .ready = ready,
            .desired = desired,
            .status = status,
        });
    }
    return result.toOwnedSlice(a);
}

pub fn events(a: Allocator, input: []const u8) ![]model.Event {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Event) = .empty;
    for (source) |item| try result.append(a, .{
        .namespace = stringAt(item, &.{ "metadata", "namespace" }) orelse "default",
        .name = stringAt(item, &.{ "metadata", "name" }) orelse continue,
        .event_type = stringAt(item, &.{"type"}) orelse "Normal",
        .reason = stringAt(item, &.{"reason"}) orelse "—",
        .object_kind = stringAt(item, &.{ "involvedObject", "kind" }) orelse "—",
        .object_name = stringAt(item, &.{ "involvedObject", "name" }) orelse "—",
        .message = stringAt(item, &.{"message"}) orelse "—",
        .last_seen = stringAt(item, &.{"lastTimestamp"}) orelse stringAt(item, &.{"eventTime"}) orelse stringAt(item, &.{ "metadata", "creationTimestamp" }) orelse "—",
    });
    return result.toOwnedSlice(a);
}

pub fn storage(a: Allocator, input: []const u8) ![]model.Storage {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Storage) = .empty;
    for (source) |item| {
        const kind = stringAt(item, &.{"kind"}) orelse "Storage";
        const is_pv = std.mem.eql(u8, kind, "PersistentVolume");
        const is_storage_class = std.mem.eql(u8, kind, "StorageClass");
        const name = stringAt(item, &.{ "metadata", "name" }) orelse continue;
        const claim_namespace = stringAt(item, &.{ "spec", "claimRef", "namespace" });
        const claim_name = stringAt(item, &.{ "spec", "claimRef", "name" });
        const claim = if (is_storage_class)
            stringAt(item, &.{"provisioner"}) orelse "—"
        else if (claim_name) |n|
            try std.fmt.allocPrint(a, "{s}/{s}", .{ claim_namespace orelse "default", n })
        else
            stringAt(item, &.{ "spec", "volumeName" }) orelse "—";
        try result.append(a, .{
            .kind = kind,
            .namespace = if (is_pv or is_storage_class) "cluster" else stringAt(item, &.{ "metadata", "namespace" }) orelse "default",
            .name = name,
            .status = if (is_storage_class) "Available" else stringAt(item, &.{ "status", "phase" }) orelse "Unknown",
            .capacity = if (is_storage_class) "—" else stringAt(item, if (is_pv) &.{ "spec", "capacity", "storage" } else &.{ "status", "capacity", "storage" }) orelse "—",
            .storage_class = if (is_storage_class) name else stringAt(item, &.{ "spec", "storageClassName" }) orelse "—",
            .claim = claim,
        });
    }
    return result.toOwnedSlice(a);
}

pub fn autoscalers(a: Allocator, input: []const u8) ![]model.Autoscaler {
    const root = try parse(a, input);
    const source = arrayAt(root, &.{"items"}) orelse &.{};
    var result: std.ArrayList(model.Autoscaler) = .empty;
    for (source) |item| {
        const kind = stringAt(item, &.{"kind"}) orelse "Autoscaler";
        const target_kind = stringAt(item, &.{ "spec", "scaleTargetRef", "kind" }) orelse stringAt(item, &.{ "spec", "targetRef", "kind" }) orelse "Workload";
        const target_name = stringAt(item, &.{ "spec", "scaleTargetRef", "name" }) orelse stringAt(item, &.{ "spec", "targetRef", "name" }) orelse "—";
        try result.append(a, .{
            .kind = kind,
            .namespace = stringAt(item, &.{ "metadata", "namespace" }) orelse "default",
            .name = stringAt(item, &.{ "metadata", "name" }) orelse continue,
            .target = try std.fmt.allocPrint(a, "{s}/{s}", .{ target_kind, target_name }),
            .current = if (intAt(item, &.{ "status", "currentReplicas" })) |value| try std.fmt.allocPrint(a, "{d}", .{value}) else "—",
            .desired = if (intAt(item, &.{ "status", "desiredReplicas" })) |value| try std.fmt.allocPrint(a, "{d}", .{value}) else if (std.mem.eql(u8, kind, "VerticalPodAutoscaler")) "Recommendation" else "—",
            .min_replicas = intAt(item, &.{ "spec", "minReplicas" }) orelse 0,
            .max_replicas = intAt(item, &.{ "spec", "maxReplicas" }) orelse 0,
        });
    }
    return result.toOwnedSlice(a);
}

pub fn configMaps(a: Allocator, input: []const u8) ![]model.ConfigMap {
    var result: std.ArrayList(model.ConfigMap) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, "\t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .created_at = try a.dupe(u8, fields.next() orelse "—"),
        });
    }
    return result.toOwnedSlice(a);
}

pub fn secrets(a: Allocator, input: []const u8) ![]model.Secret {
    var result: std.ArrayList(model.Secret) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, "\t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        const secret_type = fields.next() orelse continue;
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .secret_type = try a.dupe(u8, secret_type),
            .created_at = try a.dupe(u8, fields.next() orelse "—"),
        });
    }
    return result.toOwnedSlice(a);
}

pub fn podMetrics(a: Allocator, input: []const u8, pod_list: []const model.Pod) ![]model.PodMetric {
    var result: std.ArrayList(model.PodMetric) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        const cpu = quantity.cpuMillicores(fields.next() orelse continue) catch continue;
        const memory = quantity.memoryBytes(fields.next() orelse continue) catch continue;
        const pod = findPod(pod_list, namespace, name);
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .cpu_millicores = cpu,
            .memory_bytes = memory,
            .cpu_percent_of_limit = quantity.percent(cpu, if (pod) |p| p.cpu_limit_millicores else 0),
            .memory_percent_of_limit = quantity.percent(memory, if (pod) |p| p.memory_limit_bytes else 0),
        });
    }
    return result.toOwnedSlice(a);
}

pub fn nodeMetrics(a: Allocator, input: []const u8) ![]model.NodeMetric {
    var result: std.ArrayList(model.NodeMetric) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const name = fields.next() orelse continue;
        const cpu = quantity.cpuMillicores(fields.next() orelse continue) catch continue;
        const cpu_percent = parsePercent(fields.next() orelse continue) catch continue;
        const memory = quantity.memoryBytes(fields.next() orelse continue) catch continue;
        const memory_percent = parsePercent(fields.next() orelse continue) catch continue;
        try result.append(a, .{
            .name = try a.dupe(u8, name),
            .cpu_millicores = cpu,
            .cpu_percent = cpu_percent,
            .memory_bytes = memory,
            .memory_percent = memory_percent,
        });
    }
    return result.toOwnedSlice(a);
}

fn parse(a: Allocator, input: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, input, .{ .allocate = .alloc_always });
}

fn path(root: Value, keys: []const []const u8) ?Value {
    var current = root;
    for (keys) |key| current = switch (current) {
        .object => |object| object.get(key) orelse return null,
        else => return null,
    };
    return current;
}

fn stringAt(root: Value, keys: []const []const u8) ?[]const u8 {
    const value = path(root, keys) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

fn arrayAt(root: Value, keys: []const []const u8) ?[]const Value {
    const value = path(root, keys) orelse return null;
    return switch (value) {
        .array => |array| array.items,
        else => null,
    };
}

fn intAt(root: Value, keys: []const []const u8) ?i64 {
    const value = path(root, keys) orelse return null;
    return switch (value) {
        .integer => |number| number,
        .float => |number| @intFromFloat(number),
        .number_string => |number| std.fmt.parseInt(i64, number, 10) catch null,
        else => null,
    };
}

fn boolAt(root: Value, keys: []const []const u8) ?bool {
    const value = path(root, keys) orelse return null;
    return switch (value) {
        .bool => |flag| flag,
        else => null,
    };
}

fn equalAt(root: Value, keys: []const []const u8, expected: []const u8) bool {
    return std.mem.eql(u8, stringAt(root, keys) orelse return false, expected);
}

fn labelsAt(a: Allocator, root: Value, keys: []const []const u8) ![]model.Label {
    const value = path(root, keys) orelse return &.{};
    var result: std.ArrayList(model.Label) = .empty;
    switch (value) {
        .object => |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| switch (entry.value_ptr.*) {
                .string => |text| try result.append(a, .{ .key = entry.key_ptr.*, .value = text }),
                else => {},
            };
        },
        else => {},
    }
    return result.toOwnedSlice(a);
}

fn nonNegativeUsize(value: i64) usize {
    return if (value <= 0) 0 else @intCast(value);
}

fn findPod(pods_list: []const model.Pod, namespace: []const u8, name: []const u8) ?model.Pod {
    for (pods_list) |pod| if (std.mem.eql(u8, pod.namespace, namespace) and std.mem.eql(u8, pod.name, name)) return pod;
    return null;
}

fn parsePercent(raw: []const u8) !f64 {
    const value = if (std.mem.endsWith(u8, raw, "%")) raw[0 .. raw.len - 1] else raw;
    return std.fmt.parseFloat(f64, value);
}

test "parses kubeconfig contexts and API servers" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try contexts(arena.allocator(),
        \\{"current-context":"prod","contexts":[{"name":"prod","context":{"cluster":"prod-cluster","user":"operator","namespace":"apps"}}],"clusters":[{"name":"prod-cluster","cluster":{"server":"https://api.example"}}]}
    );
    try std.testing.expectEqual(@as(usize, 1), parsed.len);
    try std.testing.expect(parsed[0].current);
    try std.testing.expectEqualStrings("https://api.example", parsed[0].server);
    try std.testing.expectEqualStrings("v1.32.2", try version(arena.allocator(), "{\"gitVersion\":\"v1.32.2\"}"));
}

test "parses nodes namespaces events workloads storage and autoscaling" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed_nodes = try nodes(a,
        \\{"items":[{"metadata":{"name":"node-a"},"spec":{"providerID":"aws:///zone/i-1"},"status":{"conditions":[{"type":"Ready","status":"True"}],"nodeInfo":{"kubeletVersion":"v1.32.2","osImage":"Linux","architecture":"arm64"},"addresses":[{"type":"InternalIP","address":"10.0.0.5"}]}}]}
    );
    try std.testing.expect(parsed_nodes[0].ready);
    try std.testing.expectEqualStrings("10.0.0.5", parsed_nodes[0].internal_ip);

    const parsed_namespaces = try namespaces(a,
        \\{"items":[{"metadata":{"name":"apps"},"status":{"phase":"Active"}}]}
    );
    try std.testing.expectEqualStrings("apps", parsed_namespaces[0].name);

    const parsed_events = try events(a,
        \\{"items":[{"metadata":{"name":"failed","namespace":"apps"},"type":"Warning","reason":"FailedScheduling","message":"No nodes","involvedObject":{"kind":"Pod","name":"api"},"lastTimestamp":"2026-01-01T00:00:00Z"}]}
    );
    try std.testing.expectEqualStrings("Warning", parsed_events[0].event_type);
    try std.testing.expectEqualStrings("api", parsed_events[0].object_name);

    const parsed_workloads = try workloads(a,
        \\{"items":[{"kind":"Deployment","metadata":{"name":"api","namespace":"apps"},"spec":{"replicas":3},"status":{"readyReplicas":2}}]}
    );
    try std.testing.expectEqualStrings("Degraded", parsed_workloads[0].status);

    const parsed_storage = try storage(a,
        \\{"items":[{"kind":"PersistentVolume","metadata":{"name":"pv-a"},"spec":{"capacity":{"storage":"20Gi"},"storageClassName":"gp3","claimRef":{"namespace":"apps","name":"data"}},"status":{"phase":"Bound"}},{"kind":"PersistentVolumeClaim","metadata":{"name":"data","namespace":"apps"},"spec":{"storageClassName":"gp3","volumeName":"pv-a"},"status":{"phase":"Bound","capacity":{"storage":"20Gi"}}},{"kind":"StorageClass","metadata":{"name":"gp3"},"provisioner":"ebs.csi.aws.com"}]}
    );
    try std.testing.expectEqual(@as(usize, 3), parsed_storage.len);
    try std.testing.expectEqualStrings("apps/data", parsed_storage[0].claim);
    try std.testing.expectEqualStrings("ebs.csi.aws.com", parsed_storage[2].claim);

    const parsed_scalers = try autoscalers(a,
        \\{"items":[{"kind":"HorizontalPodAutoscaler","metadata":{"name":"api","namespace":"apps"},"spec":{"scaleTargetRef":{"kind":"Deployment","name":"api"},"minReplicas":2,"maxReplicas":10},"status":{"currentReplicas":3,"desiredReplicas":4}}]}
    );
    try std.testing.expectEqualStrings("Deployment/api", parsed_scalers[0].target);
    try std.testing.expectEqual(@as(i64, 10), parsed_scalers[0].max_replicas);
}

test "parses ConfigMap metadata projection" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try configMaps(arena.allocator(), "apps\tapi-config\t2026-01-01T00:00:00Z\n");
    try std.testing.expectEqual(@as(usize, 1), parsed.len);
    try std.testing.expectEqualStrings("api-config", parsed[0].name);
}

test "parses pod ownership resources OOM and service mapping" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed_pods = try pods(a,
        \\{"items":[{"metadata":{"name":"api-1","namespace":"prod","labels":{"app":"api"},"ownerReferences":[{"kind":"ReplicaSet","name":"api-abc"}]},"spec":{"nodeName":"node-a","containers":[{"resources":{"requests":{"cpu":"250m","memory":"64Mi"},"limits":{"cpu":"500m","memory":"128Mi"}}}]},"status":{"phase":"Running","podIP":"10.0.0.8","containerStatuses":[{"ready":true,"restartCount":6,"lastState":{"terminated":{"reason":"OOMKilled"}}}]}}]}
    );
    const parsed_network = try network(a,
        \\{"items":[{"kind":"Service","metadata":{"name":"api","namespace":"prod"},"spec":{"type":"ClusterIP","clusterIP":"10.3.0.1","selector":{"app":"api"},"ports":[{"port":8080}]}}]}
    );
    try attachServices(a, parsed_pods, parsed_network);
    try std.testing.expectEqual(@as(usize, 1), parsed_pods.len);
    try std.testing.expect(parsed_pods[0].oom_killed);
    try std.testing.expectEqual(@as(usize, 6), parsed_pods[0].restarts);
    try std.testing.expectApproxEqAbs(@as(f64, 250), parsed_pods[0].cpu_request_millicores, 0.001);
    try std.testing.expectEqualStrings("api", parsed_pods[0].services[0]);
}

test "secret parser accepts metadata columns only" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try secrets(arena.allocator(), "prod\tdb-auth\tOpaque\t2025-01-01T00:00:00Z\n");
    try std.testing.expectEqual(@as(usize, 1), parsed.len);
    try std.testing.expectEqualStrings("Opaque", parsed[0].secret_type);
}

test "parses metrics against configured limits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed_pods = try pods(a,
        \\{"items":[{"metadata":{"name":"api","namespace":"prod"},"spec":{"containers":[{"resources":{"limits":{"cpu":"500m","memory":"100Mi"}}}]}}]}
    );
    const metrics = try podMetrics(a, "prod api 400m 80Mi\n", parsed_pods);
    try std.testing.expectApproxEqAbs(@as(f64, 80), metrics[0].cpu_percent_of_limit.?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 80), metrics[0].memory_percent_of_limit.?, 0.001);
}
