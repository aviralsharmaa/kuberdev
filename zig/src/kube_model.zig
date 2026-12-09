const std = @import("std");

pub const Label = struct {
    key: []const u8,
    value: []const u8,
};

pub const Context = struct {
    name: []const u8,
    cluster: []const u8,
    user: []const u8,
    namespace: []const u8,
    server: []const u8,
    current: bool,
};

pub const Node = struct {
    name: []const u8,
    ready: bool,
    kubelet_version: []const u8,
    os_image: []const u8,
    architecture: []const u8,
    provider_id: []const u8,
    internal_ip: []const u8,
    created_at: []const u8,
};

pub const Pod = struct {
    namespace: []const u8,
    name: []const u8,
    phase: []const u8,
    node_name: []const u8,
    pod_ip: []const u8,
    owner_kind: []const u8,
    owner_name: []const u8,
    containers: usize,
    ready_containers: usize,
    restarts: usize,
    oom_killed: bool,
    cpu_request_millicores: f64,
    cpu_limit_millicores: f64,
    memory_request_bytes: f64,
    memory_limit_bytes: f64,
    labels: []const Label,
    services: []const []const u8 = &.{},
    created_at: []const u8,

    pub fn readiness(p: Pod, buffer: []u8) []const u8 {
        return std.fmt.bufPrint(buffer, "{d}/{d}", .{ p.ready_containers, p.containers }) catch "—";
    }
};

pub const Namespace = struct {
    name: []const u8,
    phase: []const u8,
    created_at: []const u8,
};

pub const Network = struct {
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    exposure: []const u8,
    endpoint: []const u8,
    ports: []const u16,
    selectors: []const Label,
};

pub const ConfigMap = struct {
    namespace: []const u8,
    name: []const u8,
    created_at: []const u8,
};

/// Secret deliberately contains metadata only. Never add data or stringData fields.
pub const Secret = struct {
    namespace: []const u8,
    name: []const u8,
    secret_type: []const u8,
    created_at: []const u8,
};

pub const Event = struct {
    namespace: []const u8,
    name: []const u8,
    event_type: []const u8,
    reason: []const u8,
    object_kind: []const u8,
    object_name: []const u8,
    message: []const u8,
    last_seen: []const u8,
};

pub const Storage = struct {
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    status: []const u8,
    capacity: []const u8,
    storage_class: []const u8,
    claim: []const u8,
};

pub const Autoscaler = struct {
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    target: []const u8,
    current: []const u8,
    desired: []const u8,
    min_replicas: i64,
    max_replicas: i64,
};

pub const Workload = struct {
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    ready: i64,
    desired: i64,
    status: []const u8,
};

pub const PodMetric = struct {
    namespace: []const u8,
    name: []const u8,
    cpu_millicores: f64,
    memory_bytes: f64,
    cpu_percent_of_limit: ?f64,
    memory_percent_of_limit: ?f64,
};

pub const NodeMetric = struct {
    name: []const u8,
    cpu_millicores: f64,
    cpu_percent: f64,
    memory_bytes: f64,
    memory_percent: f64,
};

pub const Severity = enum { warning, critical };

pub const Alert = struct {
    severity: Severity,
    namespace: []const u8,
    resource: []const u8,
    message: []const u8,
    utilization_percent: ?f64,
};
