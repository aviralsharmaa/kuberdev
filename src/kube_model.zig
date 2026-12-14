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
    /// For a user that signs in with `tsh kube credentials`: the tsh it runs and its --proxy.
    tsh: []const u8 = "",
    teleport_proxy: []const u8 = "",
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
    /// topology.kubernetes.io/zone (or the legacy failure-domain label).
    zone: []const u8 = "",
    /// node.kubernetes.io/instance-type (or beta.kubernetes.io/instance-type).
    instance_type: []const u8 = "",
    /// status.allocatable: pods, cpu, memory.
    pods_capacity: i64 = 0,
    cpu_allocatable_millicores: f64 = 0,
    memory_allocatable_bytes: f64 = 0,
    /// Names of pressure conditions that are True ("MemoryPressure, DiskPressure"), else "".
    pressure: []const u8 = "",
    /// When Ready is not True: the condition's reason and message ("KubeletNotReady", "…").
    ready_reason: []const u8 = "",
    ready_message: []const u8 = "",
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
    /// The first not-ready container's waiting reason (CrashLoopBackOff, ImagePullBackOff, ...) or "".
    status_reason: []const u8 = "",
    /// The container that reason belongs to ("" for a pod-level reason such as Evicted).
    status_container: []const u8 = "",
    /// Kubernetes' message with that reason ("secret \"db\" not found", "0/3 nodes are available: …").
    status_message: []const u8 = "",
    /// The most recent lastState.terminated.reason of any container (OOMKilled, Error, ...) or "".
    last_termination_reason: []const u8 = "",
    /// The newest exit of any container, current or previous: code, signal, reason, message, container.
    exit_code: ?i64 = null,
    exit_signal: ?i64 = null,
    exit_reason: []const u8 = "",
    exit_message: []const u8 = "",
    exit_container: []const u8 = "",
    /// The first container's image.
    image: []const u8 = "",
    /// Names of ConfigMaps, Secrets and PersistentVolumeClaims the pod spec references
    /// (volumes, envFrom, env valueFrom). Names only.
    config_refs: []const []const u8 = &.{},
    secret_refs: []const []const u8 = &.{},
    claim_refs: []const []const u8 = &.{},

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
    key_count: usize = 0,
};

/// Secret deliberately contains metadata only. Never add data or stringData fields.
pub const Secret = struct {
    namespace: []const u8,
    name: []const u8,
    secret_type: []const u8,
    created_at: []const u8,
    /// How many keys .data has. Counted by kubectl's template: key names and values never reach Kuberdev.
    key_count: usize = 0,
};

pub const Event = struct {
    namespace: []const u8,
    name: []const u8,
    event_type: []const u8,
    reason: []const u8,
    object_kind: []const u8,
    /// involvedObject.namespace ("" for cluster objects such as Nodes).
    object_namespace: []const u8 = "",
    object_name: []const u8,
    message: []const u8,
    last_seen: []const u8,
    /// How many times it happened (count, or series.count).
    count: i64 = 1,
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
    /// HPA: the first resource metric ("cpu" or "memory"), its current and target utilization.
    metric: []const u8 = "",
    current_percent: ?f64 = null,
    target_percent: ?f64 = null,
    current_replicas: i64 = 0,
    /// VPA: updatePolicy.updateMode and the first container's target recommendation as text.
    mode: []const u8 = "",
    recommendation: []const u8 = "",
};

pub const Workload = struct {
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    ready: i64,
    desired: i64,
    status: []const u8,
    /// The first container image of the pod template.
    image: []const u8 = "",
    /// spec.strategy.type (Deployment) or spec.updateStrategy.type (StatefulSet, DaemonSet).
    strategy: []const u8 = "",
    /// For a ReplicaSet (or Job): the name of the controller that owns it (its Deployment or CronJob).
    owner_name: []const u8 = "",
    owner_kind: []const u8 = "",
    created_at: []const u8 = "",
    /// spec.selector.matchLabels.
    selector: []const Label = &.{},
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

pub const IngressPath = struct {
    host: []const u8,
    path: []const u8,
    /// Backend service name, "" for a resource backend.
    service: []const u8,
    /// Backend port, a number or a name, as text.
    port: []const u8,
};

pub const Ingress = struct {
    namespace: []const u8,
    name: []const u8,
    /// spec.ingressClassName, else the kubernetes.io/ingress.class annotation.
    class: []const u8,
    /// alb.ingress.kubernetes.io/group.name and scheme annotations ("" when absent).
    group: []const u8 = "",
    scheme: []const u8 = "",
    /// status.loadBalancer.ingress[0].hostname, the ALB DNS name once provisioned.
    load_balancer_hostname: []const u8 = "",
    /// alb.ingress.kubernetes.io/certificate-arn ("" when absent).
    certificate_arn: []const u8 = "",
    paths: []const IngressPath = &.{},
    created_at: []const u8 = "",
};

pub const EndpointSlice = struct {
    namespace: []const u8,
    name: []const u8,
    /// The kubernetes.io/service-name label.
    service: []const u8,
    ready: usize,
    total: usize,
    ports: []const u16 = &.{},
    /// targetRef names of endpoints whose targetRef kind is Pod.
    pods: []const []const u8 = &.{},
    /// Ready flag per entry of `pods`, same order.
    pods_ready: []const bool = &.{},
};

/// elbv2.k8s.aws/v1beta1 TargetGroupBinding: the AWS Load Balancer Controller's evidence that a
/// service's endpoints are registered in a target group.
pub const TargetGroupBinding = struct {
    namespace: []const u8,
    name: []const u8,
    service: []const u8,
    service_port: []const u8,
    target_group_arn: []const u8,
    target_type: []const u8,
    /// ingress.k8s.aws/stack label (the IngressGroup or "namespace/ingress"), "" when absent.
    stack: []const u8 = "",
};
