//! Parsers for kubectl output. List responses (`kubectl get --raw <path>` or `-o json`) are
//! decoded with a lenient typed decoder: only the fields a model needs are read, everything else
//! is skipped token by token, and null or mistyped values fall back to defaults instead of failing
//! the whole list. Every string a model keeps is copied into the caller's allocator, so the
//! kubectl output buffer can be freed as soon as a parser returns.
const std = @import("std");
const model = @import("kube_model.zig");
const quantity = @import("quantity.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;
const Scanner = std.json.Scanner;

// ---------------------------------------------------------------------------------------------
// Lenient typed JSON decoder
// ---------------------------------------------------------------------------------------------

pub const DecodeError = Scanner.NextError || Scanner.AllocError || Scanner.SkipError || error{UnexpectedToken};

const Decoder = struct {
    a: Allocator,
    scanner: Scanner,
    max: usize,

    fn peek(d: *Decoder) DecodeError!std.json.TokenType {
        return d.scanner.peekNextTokenType();
    }

    fn skip(d: *Decoder) DecodeError!void {
        return d.scanner.skipValue();
    }

    fn token(d: *Decoder) DecodeError!std.json.Token {
        return d.scanner.next();
    }

    /// Consumes `{` when the next value is an object; otherwise skips the value and returns false.
    fn beginObject(d: *Decoder) DecodeError!bool {
        if (try d.peek() != .object_begin) {
            try d.skip();
            return false;
        }
        _ = try d.token();
        return true;
    }

    /// The next object key, or null at the end of the object. Only valid until the next call.
    fn key(d: *Decoder) DecodeError!?[]const u8 {
        return switch (try d.scanner.nextAllocMax(d.a, .alloc_if_needed, d.max)) {
            inline .string, .allocated_string => |name| name,
            .object_end => null,
            else => error.UnexpectedToken,
        };
    }

    /// A string value copied into the allocator; any other value is skipped.
    fn string(d: *Decoder) DecodeError!?[]const u8 {
        if (try d.peek() != .string) {
            try d.skip();
            return null;
        }
        return switch (try d.scanner.nextAllocMax(d.a, .alloc_always, d.max)) {
            .allocated_string => |text| text,
            else => error.UnexpectedToken,
        };
    }

    /// The source text of a number value (borrowed); any other value is skipped.
    fn numberText(d: *Decoder) DecodeError!?[]const u8 {
        if (try d.peek() != .number) {
            try d.skip();
            return null;
        }
        return switch (try d.scanner.nextAllocMax(d.a, .alloc_if_needed, d.max)) {
            inline .number, .allocated_number => |text| text,
            else => error.UnexpectedToken,
        };
    }

    fn int(d: *Decoder) DecodeError!?i64 {
        return parseIntText(try d.numberText() orelse return null);
    }

    fn boolean(d: *Decoder) DecodeError!?bool {
        switch (try d.peek()) {
            .true => {
                _ = try d.token();
                return true;
            },
            .false => {
                _ = try d.token();
                return false;
            },
            else => {
                try d.skip();
                return null;
            },
        }
    }
};

/// Decodes one value of wire type `T`. Structs read the keys named like their fields and skip
/// the rest; a type with `decodeJson` decodes itself.
fn decode(comptime T: type, d: *Decoder) DecodeError!T {
    if (T == []const u8) return try d.string() orelse "";
    if (T == ?[]const u8) return d.string();
    if (T == i64) return try d.int() orelse 0;
    if (T == ?i64) return d.int();
    if (T == bool) return try d.boolean() orelse false;
    if (T == ?bool) return d.boolean();
    switch (@typeInfo(T)) {
        .@"struct" => return if (@hasDecl(T, "decodeJson")) T.decodeJson(d) else decodeStruct(T, d),
        .optional => |info| {
            if (try d.peek() == .null) {
                _ = try d.token();
                return null;
            }
            return try decode(info.child, d);
        },
        .pointer => |info| {
            if (info.size != .slice) @compileError("unsupported wire pointer " ++ @typeName(T));
            return decodeSlice(info.child, d);
        },
        else => @compileError("unsupported wire type " ++ @typeName(T)),
    }
}

fn decodeStruct(comptime T: type, d: *Decoder) DecodeError!T {
    var result: T = .{};
    if (!try d.beginObject()) return result;
    const info = @typeInfo(T).@"struct";
    while (try d.key()) |name| {
        const matched = matched: {
            inline for (info.field_names, info.field_types) |field_name, FieldType| {
                if (std.mem.eql(u8, name, field_name)) {
                    @field(result, field_name) = try decode(FieldType, d);
                    break :matched true;
                }
            }
            break :matched false;
        };
        if (!matched) try d.skip();
    }
    return result;
}

fn decodeSlice(comptime Child: type, d: *Decoder) DecodeError![]const Child {
    if (try d.peek() != .array_begin) {
        try d.skip();
        return &.{};
    }
    _ = try d.token();
    var list: std.ArrayList(Child) = .empty;
    while (try d.peek() != .array_end) try list.append(d.a, try decode(Child, d));
    _ = try d.token();
    return list.items;
}

fn decodeDocument(comptime T: type, a: Allocator, input: []const u8) DecodeError!T {
    var d: Decoder = .{ .a = a, .scanner = Scanner.initCompleteInput(a, input), .max = @max(input.len, 1) };
    defer d.scanner.deinit();
    return decode(T, &d);
}

/// A JSON object of string values (labels, selectors), in document order.
const Labels = struct {
    items: []const model.Label = &.{},

    pub fn decodeJson(d: *Decoder) DecodeError!Labels {
        if (!try d.beginObject()) return .{};
        var list: std.ArrayList(model.Label) = .empty;
        while (true) {
            const name = switch (try d.scanner.nextAllocMax(d.a, .alloc_always, d.max)) {
                .allocated_string => |text| text,
                .object_end => break,
                else => return error.UnexpectedToken,
            };
            const value = try d.string() orelse continue;
            try list.append(d.a, .{ .key = name, .value = value });
        }
        return .{ .items = list.items };
    }
};

/// Counts the keys of a JSON object. Values are skipped token by token and never copied, which
/// is how ConfigMap data stays out of Kuberdev's memory.
const KeyCount = struct {
    count: usize = 0,

    pub fn decodeJson(d: *Decoder) DecodeError!KeyCount {
        if (!try d.beginObject()) return .{};
        var count: usize = 0;
        while (try d.key()) |_| {
            try d.skip();
            count += 1;
        }
        return .{ .count = count };
    }
};

/// Keeps only the named string entries of a JSON object (annotations, well-known labels).
fn Pick(comptime keys: []const []const u8) type {
    return struct {
        values: [keys.len][]const u8 = @splat(""),

        const Self = @This();

        fn get(self: Self, comptime wanted: []const u8) []const u8 {
            return self.values[comptime indexOf(wanted)];
        }

        fn indexOf(comptime wanted: []const u8) usize {
            for (keys, 0..) |candidate, index| if (std.mem.eql(u8, candidate, wanted)) return index;
            @compileError("key is not picked: " ++ wanted);
        }

        pub fn decodeJson(d: *Decoder) DecodeError!Self {
            var result: Self = .{};
            if (!try d.beginObject()) return result;
            while (try d.key()) |name| {
                const index: ?usize = for (keys, 0..) |candidate, i| {
                    if (std.mem.eql(u8, candidate, name)) break i;
                } else null;
                if (index) |i| result.values[i] = try d.string() orelse "" else try d.skip();
            }
            return result;
        }
    };
}

/// An int-or-string (a port number or a port name) as text.
const IntOrString = struct {
    text: []const u8 = "",

    pub fn decodeJson(d: *Decoder) DecodeError!IntOrString {
        return switch (try d.peek()) {
            .number => .{ .text = try d.a.dupe(u8, try d.numberText() orelse "") },
            else => .{ .text = try d.string() orelse "" },
        };
    }
};

/// A number, or the length of an array: Job `status.active` is a count, CronJob `status.active`
/// is a list of references.
const Count = struct {
    value: ?i64 = null,

    pub fn decodeJson(d: *Decoder) DecodeError!Count {
        switch (try d.peek()) {
            .number => return .{ .value = try d.int() },
            .array_begin => {
                _ = try d.token();
                var count: i64 = 0;
                while (try d.peek() != .array_end) {
                    try d.skip();
                    count += 1;
                }
                _ = try d.token();
                return .{ .value = count };
            },
            else => {
                try d.skip();
                return .{};
            },
        }
    }
};

fn List(comptime Item: type) type {
    return struct {
        kind: []const u8 = "",
        items: []const Item = &.{},
    };
}

// ---------------------------------------------------------------------------------------------
// Wire types: only the fields Kuberdev reads
// ---------------------------------------------------------------------------------------------

const OwnerReference = struct {
    kind: []const u8 = "",
    name: []const u8 = "",
    controller: bool = false,
};

const ObjectMeta = struct {
    name: []const u8 = "",
    namespace: []const u8 = "",
    creationTimestamp: []const u8 = "",
    labels: Labels = .{},
    ownerReferences: []const OwnerReference = &.{},
};

const Condition = struct {
    type: []const u8 = "",
    status: []const u8 = "",
    reason: []const u8 = "",
    message: []const u8 = "",
};

const NameRef = struct { name: []const u8 = "" };

const KindName = struct {
    kind: []const u8 = "",
    name: []const u8 = "",
};

const ResourceList = Pick(&.{ "cpu", "memory" });

const ContainerWire = struct {
    image: []const u8 = "",
    resources: struct {
        requests: ResourceList = .{},
        limits: ResourceList = .{},
    } = .{},
    envFrom: []const struct {
        configMapRef: ?NameRef = null,
        secretRef: ?NameRef = null,
    } = &.{},
    /// Only `valueFrom` is read: plain `value` strings are skipped and never copied.
    env: []const struct {
        valueFrom: ?struct {
            configMapKeyRef: ?NameRef = null,
            secretKeyRef: ?NameRef = null,
        } = null,
    } = &.{},
};

const VolumeWire = struct {
    name: []const u8 = "",
    configMap: ?NameRef = null,
    secret: ?struct { secretName: []const u8 = "" } = null,
    persistentVolumeClaim: ?struct { claimName: []const u8 = "" } = null,
    /// A generic ephemeral volume: its PVC is named "<pod>-<volume>".
    ephemeral: ?struct {} = null,
    projected: ?struct {
        sources: []const struct {
            configMap: ?NameRef = null,
            secret: ?NameRef = null,
        } = &.{},
    } = null,
};

const Terminated = struct {
    reason: []const u8 = "",
    message: []const u8 = "",
    exitCode: ?i64 = null,
    signal: ?i64 = null,
    finishedAt: []const u8 = "",
};

const ContainerState = struct {
    waiting: ?struct { reason: []const u8 = "", message: []const u8 = "" } = null,
    terminated: ?Terminated = null,
};

const ContainerStatusWire = struct {
    name: []const u8 = "",
    ready: bool = false,
    restartCount: i64 = 0,
    state: ContainerState = .{},
    lastState: ContainerState = .{},
};

const PodWire = struct {
    metadata: ObjectMeta = .{},
    spec: struct {
        nodeName: []const u8 = "",
        containers: []const ContainerWire = &.{},
        initContainers: []const ContainerWire = &.{},
        volumes: []const VolumeWire = &.{},
    } = .{},
    status: struct {
        phase: []const u8 = "",
        reason: []const u8 = "",
        message: []const u8 = "",
        podIP: []const u8 = "",
        conditions: []const Condition = &.{},
        containerStatuses: []const ContainerStatusWire = &.{},
        initContainerStatuses: []const ContainerStatusWire = &.{},
    } = .{},
};

const NodeLabels = Pick(&.{
    "topology.kubernetes.io/zone",
    "failure-domain.beta.kubernetes.io/zone",
    "node.kubernetes.io/instance-type",
    "beta.kubernetes.io/instance-type",
});

const NodeWire = struct {
    metadata: struct {
        name: []const u8 = "",
        creationTimestamp: []const u8 = "",
        labels: NodeLabels = .{},
    } = .{},
    spec: struct { providerID: []const u8 = "" } = .{},
    status: struct {
        conditions: []const Condition = &.{},
        addresses: []const struct {
            type: []const u8 = "",
            address: []const u8 = "",
        } = &.{},
        nodeInfo: struct {
            kubeletVersion: []const u8 = "",
            osImage: []const u8 = "",
            architecture: []const u8 = "",
        } = .{},
        allocatable: Pick(&.{ "cpu", "memory", "pods" }) = .{},
    } = .{},
};

const NamespaceWire = struct {
    metadata: ObjectMeta = .{},
    status: struct { phase: []const u8 = "" } = .{},
};

const LoadBalancerStatus = struct {
    ingress: []const struct {
        hostname: []const u8 = "",
        ip: []const u8 = "",
    } = &.{},
};

const BackendWire = struct {
    service: ?struct {
        name: []const u8 = "",
        port: struct {
            number: ?i64 = null,
            name: []const u8 = "",
        } = .{},
    } = null,
};

const IngressAnnotations = Pick(&.{
    "kubernetes.io/ingress.class",
    "alb.ingress.kubernetes.io/group.name",
    "alb.ingress.kubernetes.io/scheme",
    "alb.ingress.kubernetes.io/certificate-arn",
});

/// Services and Ingresses: `kubectl get services,ingresses -o json` mixes both in one list.
const NetworkWire = struct {
    kind: []const u8 = "",
    metadata: struct {
        name: []const u8 = "",
        namespace: []const u8 = "",
        creationTimestamp: []const u8 = "",
        annotations: IngressAnnotations = .{},
    } = .{},
    spec: struct {
        type: []const u8 = "",
        clusterIP: []const u8 = "",
        selector: Labels = .{},
        ports: []const struct { port: ?i64 = null } = &.{},
        ingressClassName: []const u8 = "",
        defaultBackend: ?BackendWire = null,
        rules: []const struct {
            host: []const u8 = "",
            http: ?struct {
                paths: []const struct {
                    path: []const u8 = "",
                    backend: BackendWire = .{},
                } = &.{},
            } = null,
        } = &.{},
    } = .{},
    status: struct { loadBalancer: LoadBalancerStatus = .{} } = .{},
};

const EndpointSliceWire = struct {
    metadata: struct {
        name: []const u8 = "",
        namespace: []const u8 = "",
        labels: Pick(&.{"kubernetes.io/service-name"}) = .{},
    } = .{},
    endpoints: []const struct {
        conditions: struct { ready: ?bool = null } = .{},
        targetRef: ?struct {
            kind: []const u8 = "",
            name: []const u8 = "",
        } = null,
    } = &.{},
    ports: []const struct { port: ?i64 = null } = &.{},
};

const TargetGroupBindingWire = struct {
    metadata: struct {
        name: []const u8 = "",
        namespace: []const u8 = "",
        labels: Pick(&.{"ingress.k8s.aws/stack"}) = .{},
    } = .{},
    spec: struct {
        serviceRef: struct {
            name: []const u8 = "",
            port: IntOrString = .{},
        } = .{},
        targetGroupARN: []const u8 = "",
        targetType: []const u8 = "",
    } = .{},
};

const PodTemplateWire = struct {
    spec: struct {
        containers: []const struct { image: []const u8 = "" } = &.{},
    } = .{},
};

const WorkloadWire = struct {
    kind: []const u8 = "",
    metadata: ObjectMeta = .{},
    spec: struct {
        replicas: ?i64 = null,
        completions: ?i64 = null,
        @"suspend": ?bool = null,
        selector: struct { matchLabels: Labels = .{} } = .{},
        strategy: struct { type: []const u8 = "" } = .{},
        updateStrategy: struct { type: []const u8 = "" } = .{},
        template: PodTemplateWire = .{},
        jobTemplate: struct {
            spec: struct { template: PodTemplateWire = .{} } = .{},
        } = .{},
    } = .{},
    status: struct {
        replicas: ?i64 = null,
        readyReplicas: ?i64 = null,
        availableReplicas: ?i64 = null,
        numberReady: ?i64 = null,
        desiredNumberScheduled: ?i64 = null,
        succeeded: ?i64 = null,
        failed: ?i64 = null,
        active: Count = .{},
    } = .{},
};

const EventWire = struct {
    metadata: ObjectMeta = .{},
    type: []const u8 = "",
    reason: []const u8 = "",
    message: []const u8 = "",
    involvedObject: struct {
        kind: []const u8 = "",
        namespace: []const u8 = "",
        name: []const u8 = "",
    } = .{},
    count: ?i64 = null,
    lastTimestamp: []const u8 = "",
    eventTime: []const u8 = "",
    series: ?struct { lastObservedTime: []const u8 = "", count: ?i64 = null } = null,
};

/// PersistentVolumes, PersistentVolumeClaims and StorageClasses.
const StorageWire = struct {
    kind: []const u8 = "",
    metadata: ObjectMeta = .{},
    provisioner: []const u8 = "",
    spec: struct {
        capacity: Pick(&.{"storage"}) = .{},
        storageClassName: []const u8 = "",
        volumeName: []const u8 = "",
        claimRef: ?struct {
            namespace: []const u8 = "",
            name: []const u8 = "",
        } = null,
    } = .{},
    status: struct {
        phase: []const u8 = "",
        capacity: Pick(&.{"storage"}) = .{},
    } = .{},
};

const MetricTarget = struct {
    type: []const u8 = "",
    averageUtilization: ?i64 = null,
};

const MetricSource = struct {
    name: []const u8 = "",
    target: MetricTarget = .{},
    current: MetricTarget = .{},
};

const MetricWire = struct {
    type: []const u8 = "",
    resource: ?MetricSource = null,
    containerResource: ?MetricSource = null,

    fn source(m: MetricWire) ?MetricSource {
        if (std.mem.eql(u8, m.type, "Resource")) return m.resource;
        if (std.mem.eql(u8, m.type, "ContainerResource")) return m.containerResource;
        return null;
    }
};

/// HorizontalPodAutoscalers (autoscaling/v2, with the v1 CPU fields) and VerticalPodAutoscalers.
const AutoscalerWire = struct {
    kind: []const u8 = "",
    metadata: ObjectMeta = .{},
    spec: struct {
        scaleTargetRef: ?KindName = null,
        targetRef: ?KindName = null,
        minReplicas: ?i64 = null,
        maxReplicas: ?i64 = null,
        metrics: []const MetricWire = &.{},
        targetCPUUtilizationPercentage: ?i64 = null,
        updatePolicy: ?struct { updateMode: []const u8 = "" } = null,
    } = .{},
    status: struct {
        currentReplicas: ?i64 = null,
        desiredReplicas: ?i64 = null,
        currentMetrics: []const MetricWire = &.{},
        currentCPUUtilizationPercentage: ?i64 = null,
        recommendation: ?struct {
            containerRecommendations: []const struct {
                containerName: []const u8 = "",
                target: ResourceList = .{},
            } = &.{},
        } = null,
    } = .{},
};

const ConfigMapWire = struct {
    metadata: ObjectMeta = .{},
    data: KeyCount = .{},
    binaryData: KeyCount = .{},
};

const NodeMetricsWire = struct {
    metadata: ObjectMeta = .{},
    usage: ResourceList = .{},
};

const PodMetricsWire = struct {
    metadata: ObjectMeta = .{},
    containers: []const struct { usage: ResourceList = .{} } = &.{},
};

// ---------------------------------------------------------------------------------------------
// Public parsers
// ---------------------------------------------------------------------------------------------

pub fn version(a: Allocator, input: []const u8) ![]const u8 {
    const root = try decodeDocument(struct { gitVersion: ?[]const u8 = null }, a, input);
    return root.gitVersion orelse error.MissingGitVersion;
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
        var tsh: []const u8 = "";
        var proxy: []const u8 = "";
        if (arrayAt(root, &.{"users"})) |users| for (users) |candidate| {
            const candidate_name = stringAt(candidate, &.{"name"}) orelse continue;
            if (!std.mem.eql(u8, candidate_name, user)) continue;
            const command = stringAt(candidate, &.{ "user", "exec", "command" }) orelse break;
            if (!std.mem.eql(u8, std.fs.path.basename(command), "tsh")) break;
            const args = arrayAt(candidate, &.{ "user", "exec", "args" }) orelse break;
            for (args, 0..) |arg, i| {
                if (arg != .string) continue;
                if (std.mem.startsWith(u8, arg.string, "--proxy=")) proxy = arg.string["--proxy=".len..];
                if (std.mem.eql(u8, arg.string, "--proxy") and i + 1 < args.len and args[i + 1] == .string) proxy = args[i + 1].string;
            }
            if (proxy.len > 0) tsh = command;
            break;
        };
        try result.append(a, .{
            .name = name,
            .cluster = cluster,
            .user = user,
            .namespace = namespace,
            .server = server,
            .current = std.mem.eql(u8, name, current),
            .tsh = tsh,
            .teleport_proxy = proxy,
        });
    }
    return result.toOwnedSlice(a);
}

pub fn nodes(a: Allocator, input: []const u8) ![]model.Node {
    const list = try decodeDocument(List(NodeWire), a, input);
    var result: std.ArrayList(model.Node) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        var ready = false;
        var ready_reason: []const u8 = "";
        var ready_message: []const u8 = "";
        var pressure: std.ArrayList(u8) = .empty;
        for (item.status.conditions) |condition| {
            const is_true = std.mem.eql(u8, condition.status, "True");
            if (std.mem.eql(u8, condition.type, "Ready")) {
                ready = is_true;
                if (!is_true) {
                    ready_reason = condition.reason;
                    ready_message = condition.message;
                }
            }
            if (is_true and std.mem.endsWith(u8, condition.type, "Pressure")) {
                if (pressure.items.len > 0) try pressure.appendSlice(a, ", ");
                try pressure.appendSlice(a, condition.type);
            }
        }
        var internal_ip: []const u8 = "—";
        for (item.status.addresses) |address| if (std.mem.eql(u8, address.type, "InternalIP")) {
            internal_ip = nonEmpty(address.address, "—");
            break;
        };
        const labels = item.metadata.labels;
        const allocatable = item.status.allocatable;
        result.appendAssumeCapacity(.{
            .name = item.metadata.name,
            .ready = ready,
            .kubelet_version = nonEmpty(item.status.nodeInfo.kubeletVersion, "—"),
            .os_image = nonEmpty(item.status.nodeInfo.osImage, "—"),
            .architecture = nonEmpty(item.status.nodeInfo.architecture, "—"),
            .provider_id = nonEmpty(item.spec.providerID, "—"),
            .internal_ip = internal_ip,
            .created_at = nonEmpty(item.metadata.creationTimestamp, "—"),
            .zone = nonEmpty(labels.get("topology.kubernetes.io/zone"), labels.get("failure-domain.beta.kubernetes.io/zone")),
            .instance_type = nonEmpty(labels.get("node.kubernetes.io/instance-type"), labels.get("beta.kubernetes.io/instance-type")),
            .pods_capacity = @intFromFloat(@max(0, @min(1e15, scaledQuantity(allocatable.get("pods"), 0) orelse 0))),
            .cpu_allocatable_millicores = cpuMillicores(allocatable.get("cpu")),
            .memory_allocatable_bytes = memoryBytes(allocatable.get("memory")),
            .pressure = pressure.items,
            .ready_reason = ready_reason,
            .ready_message = ready_message,
        });
    }
    return result.items;
}

pub fn pods(a: Allocator, input: []const u8) ![]model.Pod {
    const list = try decodeDocument(List(PodWire), a, input);
    var result: std.ArrayList(model.Pod) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(try podFromWire(a, item));
    }
    return result.items;
}

fn podFromWire(a: Allocator, item: PodWire) !model.Pod {
    const meta = item.metadata;
    var owner_kind: []const u8 = "Unmanaged";
    var owner_name: []const u8 = "—";
    if (controllerOwner(meta.ownerReferences)) |owner| {
        owner_kind = nonEmpty(owner.kind, owner_kind);
        owner_name = nonEmpty(owner.name, owner_name);
    }

    var cpu_request: f64 = 0;
    var cpu_limit: f64 = 0;
    var memory_request: f64 = 0;
    var memory_limit: f64 = 0;
    for (item.spec.containers) |container| {
        cpu_request += cpuMillicores(container.resources.requests.get("cpu"));
        cpu_limit += cpuMillicores(container.resources.limits.get("cpu"));
        memory_request += memoryBytes(container.resources.requests.get("memory"));
        memory_limit += memoryBytes(container.resources.limits.get("memory"));
    }

    const statuses = item.status.containerStatuses;
    var ready_count: usize = 0;
    var restarts: usize = 0;
    var oom_killed = false;
    var last_termination_reason: []const u8 = "";
    var last_termination_at: []const u8 = "";
    // The newest exit of any container, running or not: its code, signal, message and container.
    var exit: ?Terminated = null;
    var exit_container: []const u8 = "";
    for ([_][]const ContainerStatusWire{ item.status.initContainerStatuses, statuses }) |group| for (group) |status| {
        for ([_]?Terminated{ status.state.terminated, status.lastState.terminated }) |maybe| if (maybe) |terminated| {
            if (terminated.exitCode == null and terminated.reason.len == 0) continue;
            if (exit == null or std.mem.order(u8, terminated.finishedAt, exit.?.finishedAt) == .gt) {
                exit = terminated;
                exit_container = status.name;
            }
        };
    };
    for (statuses) |status| {
        if (status.ready) ready_count += 1;
        restarts += nonNegativeUsize(status.restartCount);
        if (status.lastState.terminated) |terminated| {
            if (std.mem.eql(u8, terminated.reason, "OOMKilled")) oom_killed = true;
            if (terminated.reason.len > 0 and (last_termination_reason.len == 0 or std.mem.order(u8, terminated.finishedAt, last_termination_at) == .gt)) {
                last_termination_reason = terminated.reason;
                last_termination_at = terminated.finishedAt;
            }
        }
        if (status.state.terminated) |terminated| if (std.mem.eql(u8, terminated.reason, "OOMKilled")) {
            oom_killed = true;
        };
    }
    const why = podStatus(item);

    var config_refs: std.ArrayList([]const u8) = .empty;
    var secret_refs: std.ArrayList([]const u8) = .empty;
    var claim_refs: std.ArrayList([]const u8) = .empty;
    for (item.spec.volumes) |volume| {
        if (volume.configMap) |ref| try addRef(a, &config_refs, ref.name);
        if (volume.secret) |ref| try addRef(a, &secret_refs, ref.secretName);
        if (volume.persistentVolumeClaim) |ref| try addRef(a, &claim_refs, ref.claimName);
        if (volume.ephemeral != null and volume.name.len > 0)
            try addRef(a, &claim_refs, try std.fmt.allocPrint(a, "{s}-{s}", .{ meta.name, volume.name }));
        if (volume.projected) |projected| for (projected.sources) |source| {
            // Every Pod mounts kube-root-ca.crt through its service-account token volume.
            if (source.configMap) |ref| if (!(std.mem.startsWith(u8, volume.name, "kube-api-access-") and std.mem.eql(u8, ref.name, "kube-root-ca.crt")))
                try addRef(a, &config_refs, ref.name);
            if (source.secret) |ref| try addRef(a, &secret_refs, ref.name);
        };
    }
    for ([_][]const ContainerWire{ item.spec.initContainers, item.spec.containers }) |group| for (group) |container| {
        for (container.envFrom) |source| {
            if (source.configMapRef) |ref| try addRef(a, &config_refs, ref.name);
            if (source.secretRef) |ref| try addRef(a, &secret_refs, ref.name);
        }
        for (container.env) |variable| if (variable.valueFrom) |from| {
            if (from.configMapKeyRef) |ref| try addRef(a, &config_refs, ref.name);
            if (from.secretKeyRef) |ref| try addRef(a, &secret_refs, ref.name);
        };
    };

    const containers = item.spec.containers;
    return .{
        .namespace = nonEmpty(meta.namespace, "default"),
        .name = meta.name,
        .phase = nonEmpty(item.status.phase, "Unknown"),
        .node_name = nonEmpty(item.spec.nodeName, "—"),
        .pod_ip = nonEmpty(item.status.podIP, "—"),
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
        .labels = meta.labels.items,
        .created_at = nonEmpty(meta.creationTimestamp, "—"),
        .status_reason = why.reason,
        .status_container = why.container,
        .status_message = clip(why.message),
        .last_termination_reason = last_termination_reason,
        .exit_code = if (exit) |e| e.exitCode else null,
        .exit_signal = if (exit) |e| e.signal else null,
        .exit_reason = if (exit) |e| e.reason else "",
        .exit_message = if (exit) |e| clip(std.mem.trim(u8, e.message, " \n\r\t")) else "",
        .exit_container = exit_container,
        .image = if (containers.len > 0) containers[0].image else "",
        .config_refs = config_refs.items,
        .secret_refs = secret_refs.items,
        .claim_refs = claim_refs.items,
    };
}

const PodWhy = struct { reason: []const u8 = "", container: []const u8 = "", message: []const u8 = "" };

/// Why a pod is not running, with the container and Kubernetes' own message: a not-ready
/// container's waiting reason (init containers first, since they block the others), else the
/// pod's own reason (Evicted), else Unschedulable.
fn podStatus(item: PodWire) PodWhy {
    for ([_][]const ContainerStatusWire{ item.status.initContainerStatuses, item.status.containerStatuses }) |group| for (group) |status| {
        if (status.ready) continue;
        if (status.state.waiting) |waiting| if (waiting.reason.len > 0 and !std.mem.eql(u8, waiting.reason, "PodInitializing"))
            return .{ .reason = waiting.reason, .container = status.name, .message = waiting.message };
    };
    for (item.status.containerStatuses) |status| {
        if (status.ready) continue;
        if (status.state.waiting) |waiting| if (waiting.reason.len > 0)
            return .{ .reason = waiting.reason, .container = status.name, .message = waiting.message };
    }
    if (item.status.reason.len > 0) return .{ .reason = item.status.reason, .message = item.status.message };
    for (item.status.conditions) |condition| {
        if (std.mem.eql(u8, condition.type, "PodScheduled") and std.mem.eql(u8, condition.status, "False") and condition.reason.len > 0)
            return .{ .reason = condition.reason, .message = condition.message };
    }
    return .{};
}

/// Kubernetes messages can carry the end of a program's output; the UI shows the first 400 bytes.
fn clip(s: []const u8) []const u8 {
    if (s.len <= 400) return s;
    var end: usize = 400;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

pub fn namespaces(a: Allocator, input: []const u8) ![]model.Namespace {
    const list = try decodeDocument(List(NamespaceWire), a, input);
    var result: std.ArrayList(model.Namespace) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(.{
            .name = item.metadata.name,
            .phase = nonEmpty(item.status.phase, "Active"),
            .created_at = nonEmpty(item.metadata.creationTimestamp, "—"),
        });
    }
    return result.items;
}

/// Services and Ingresses as `Network` rows. Accepts raw ServiceList/IngressList responses and
/// mixed `kubectl get services,ingresses -o json` lists.
pub fn network(a: Allocator, input: []const u8) ![]model.Network {
    const list = try decodeDocument(List(NetworkWire), a, input);
    var result: std.ArrayList(model.Network) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(try networkRow(a, item, itemKind(item.kind, list.kind, "Network")));
    }
    return result.items;
}

pub const services = network;

pub const IngressList = struct {
    network: []model.Network = &.{},
    items: []model.Ingress = &.{},
};

/// One IngressList response as both the `Network` rows and the full `Ingress` models.
pub fn ingresses(a: Allocator, input: []const u8) !IngressList {
    const list = try decodeDocument(List(NetworkWire), a, input);
    var rows: std.ArrayList(model.Network) = try .initCapacity(a, list.items.len);
    var items: std.ArrayList(model.Ingress) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        rows.appendAssumeCapacity(try networkRow(a, item, "Ingress"));
        items.appendAssumeCapacity(try ingressFromWire(a, item));
    }
    return .{ .network = rows.items, .items = items.items };
}

fn networkRow(a: Allocator, item: NetworkWire, kind: []const u8) !model.Network {
    var endpoint: []const u8 = "—";
    const lb = item.status.loadBalancer.ingress;
    if (lb.len > 0) endpoint = nonEmpty(lb[0].hostname, nonEmpty(lb[0].ip, endpoint));
    if (std.mem.eql(u8, endpoint, "—") and item.spec.rules.len > 0) endpoint = nonEmpty(item.spec.rules[0].host, endpoint);
    if (std.mem.eql(u8, endpoint, "—")) endpoint = nonEmpty(item.spec.clusterIP, endpoint);
    var ports: std.ArrayList(u16) = try .initCapacity(a, item.spec.ports.len);
    for (item.spec.ports) |port| if (port16(port.port)) |number| ports.appendAssumeCapacity(number);
    const is_ingress = std.mem.eql(u8, kind, "Ingress");
    return .{
        .kind = kind,
        .namespace = nonEmpty(item.metadata.namespace, "default"),
        .name = item.metadata.name,
        .exposure = if (is_ingress) "Ingress" else nonEmpty(item.spec.type, "Service"),
        .endpoint = endpoint,
        .ports = ports.items,
        .selectors = item.spec.selector.items,
    };
}

fn ingressFromWire(a: Allocator, item: NetworkWire) !model.Ingress {
    const annotations = item.metadata.annotations;
    var paths: std.ArrayList(model.IngressPath) = .empty;
    for (item.spec.rules) |rule| if (rule.http) |http| for (http.paths) |entry| {
        try paths.append(a, try ingressPath(a, rule.host, entry.path, entry.backend));
    };
    // The default backend takes every request no rule matched: an entry with no host or path.
    if (item.spec.defaultBackend) |backend| try paths.append(a, try ingressPath(a, "", "", backend));
    const lb = item.status.loadBalancer.ingress;
    return .{
        .namespace = nonEmpty(item.metadata.namespace, "default"),
        .name = item.metadata.name,
        .class = nonEmpty(item.spec.ingressClassName, annotations.get("kubernetes.io/ingress.class")),
        .group = annotations.get("alb.ingress.kubernetes.io/group.name"),
        .scheme = annotations.get("alb.ingress.kubernetes.io/scheme"),
        .load_balancer_hostname = if (lb.len > 0) lb[0].hostname else "",
        .certificate_arn = annotations.get("alb.ingress.kubernetes.io/certificate-arn"),
        .paths = paths.items,
        .created_at = item.metadata.creationTimestamp,
    };
}

fn ingressPath(a: Allocator, host: []const u8, path_text: []const u8, backend: BackendWire) !model.IngressPath {
    const service = backend.service orelse return .{ .host = host, .path = path_text, .service = "", .port = "" };
    const port = if (service.port.number) |number|
        try std.fmt.allocPrint(a, "{d}", .{number})
    else
        service.port.name;
    return .{ .host = host, .path = path_text, .service = service.name, .port = port };
}

pub fn endpointSlices(a: Allocator, input: []const u8) ![]model.EndpointSlice {
    const list = try decodeDocument(List(EndpointSliceWire), a, input);
    var result: std.ArrayList(model.EndpointSlice) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        var ready: usize = 0;
        var pod_names: std.ArrayList([]const u8) = .empty;
        var pod_ready: std.ArrayList(bool) = .empty;
        for (item.endpoints) |endpoint| {
            // A nil ready condition means "ready" (discovery.k8s.io/v1).
            const is_ready = endpoint.conditions.ready orelse true;
            if (is_ready) ready += 1;
            if (endpoint.targetRef) |target| if (std.mem.eql(u8, target.kind, "Pod") and target.name.len > 0) {
                try pod_names.append(a, target.name);
                try pod_ready.append(a, is_ready);
            };
        }
        var ports: std.ArrayList(u16) = try .initCapacity(a, item.ports.len);
        for (item.ports) |port| if (port16(port.port)) |number| ports.appendAssumeCapacity(number);
        result.appendAssumeCapacity(.{
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .service = item.metadata.labels.get("kubernetes.io/service-name"),
            .ready = ready,
            .total = item.endpoints.len,
            .ports = ports.items,
            .pods = pod_names.items,
            .pods_ready = pod_ready.items,
        });
    }
    return result.items;
}

pub fn targetGroupBindings(a: Allocator, input: []const u8) ![]model.TargetGroupBinding {
    const list = try decodeDocument(List(TargetGroupBindingWire), a, input);
    var result: std.ArrayList(model.TargetGroupBinding) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(.{
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .service = item.spec.serviceRef.name,
            .service_port = item.spec.serviceRef.port.text,
            .target_group_arn = item.spec.targetGroupARN,
            .target_type = item.spec.targetType,
            .stack = item.metadata.labels.get("ingress.k8s.aws/stack"),
        });
    }
    return result.items;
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

/// Deployments, StatefulSets, DaemonSets, ReplicaSets, Jobs and CronJobs. Raw list items carry
/// no `kind`, so the list's kind ("DeploymentList") names them.
pub fn workloads(a: Allocator, input: []const u8) ![]model.Workload {
    const list = try decodeDocument(List(WorkloadWire), a, input);
    var result: std.ArrayList(model.Workload) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(workloadFromWire(item, itemKind(item.kind, list.kind, "Workload")));
    }
    return result.items;
}

fn workloadFromWire(item: WorkloadWire, kind: []const u8) model.Workload {
    const spec = item.spec;
    const status = item.status;
    var desired = spec.replicas orelse status.desiredNumberScheduled orelse status.replicas orelse 0;
    var ready = status.numberReady orelse status.readyReplicas orelse status.availableReplicas orelse 0;
    var state: []const u8 = undefined;
    var template = spec.template;
    var strategy: []const u8 = "";
    if (std.mem.eql(u8, kind, "Job")) {
        desired = spec.completions orelse 1;
        ready = status.succeeded orelse 0;
        state = if ((status.failed orelse 0) > 0) "Failed" else if (ready >= desired) "Complete" else "Running";
    } else if (std.mem.eql(u8, kind, "CronJob")) {
        desired = 1;
        ready = status.active.value orelse 0;
        state = if (spec.@"suspend" orelse false) "Suspended" else if (ready > 0) "Running" else "Scheduled";
        template = spec.jobTemplate.spec.template;
    } else state = if (desired == 0) "Idle" else if (ready >= desired) "Healthy" else "Degraded";
    if (std.mem.eql(u8, kind, "Deployment")) strategy = spec.strategy.type;
    if (std.mem.eql(u8, kind, "StatefulSet") or std.mem.eql(u8, kind, "DaemonSet")) strategy = spec.updateStrategy.type;
    const owner = controllerOwner(item.metadata.ownerReferences);
    const containers = template.spec.containers;
    return .{
        .kind = kind,
        .namespace = nonEmpty(item.metadata.namespace, "default"),
        .name = item.metadata.name,
        .ready = ready,
        .desired = desired,
        .status = state,
        .image = if (containers.len > 0) containers[0].image else "",
        .strategy = strategy,
        .owner_name = if (owner) |o| o.name else "",
        .owner_kind = if (owner) |o| o.kind else "",
        .created_at = item.metadata.creationTimestamp,
        .selector = spec.selector.matchLabels.items,
    };
}

/// Every event, in API order.
pub fn events(a: Allocator, input: []const u8) ![]model.Event {
    const list = try decodeDocument(List(EventWire), a, input);
    var result: std.ArrayList(model.Event) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        const last_observed = if (item.series) |series| series.lastObservedTime else "";
        result.appendAssumeCapacity(.{
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .event_type = nonEmpty(item.type, "Normal"),
            .reason = nonEmpty(item.reason, "—"),
            .object_kind = nonEmpty(item.involvedObject.kind, "—"),
            .object_namespace = item.involvedObject.namespace,
            .object_name = nonEmpty(item.involvedObject.name, "—"),
            .count = @max(1, item.count orelse if (item.series) |series| series.count orelse 1 else 1),
            .message = nonEmpty(item.message, "—"),
            .last_seen = nonEmpty(item.lastTimestamp, nonEmpty(last_observed, nonEmpty(item.eventTime, nonEmpty(item.metadata.creationTimestamp, "—")))),
        });
    }
    return result.items;
}

/// At most `limit` events, most recently seen first. RFC 3339 UTC timestamps order as text.
pub fn recentEvents(a: Allocator, input: []const u8, limit: usize) ![]model.Event {
    const all = try events(a, input);
    std.mem.sort(model.Event, all, {}, struct {
        fn newerFirst(_: void, left: model.Event, right: model.Event) bool {
            return std.mem.order(u8, left.last_seen, right.last_seen) == .gt;
        }
    }.newerFirst);
    return all[0..@min(all.len, limit)];
}

/// PersistentVolumes, PersistentVolumeClaims and StorageClasses.
pub fn storage(a: Allocator, input: []const u8) ![]model.Storage {
    const list = try decodeDocument(List(StorageWire), a, input);
    var result: std.ArrayList(model.Storage) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        const name = item.metadata.name;
        if (name.len == 0) continue;
        const kind = itemKind(item.kind, list.kind, "Storage");
        const is_pv = std.mem.eql(u8, kind, "PersistentVolume");
        const is_storage_class = std.mem.eql(u8, kind, "StorageClass");
        const claim = if (is_storage_class)
            nonEmpty(item.provisioner, "—")
        else if (item.spec.claimRef) |ref|
            try std.fmt.allocPrint(a, "{s}/{s}", .{ nonEmpty(ref.namespace, "default"), ref.name })
        else
            nonEmpty(item.spec.volumeName, "—");
        const capacity = if (is_pv) item.spec.capacity.get("storage") else item.status.capacity.get("storage");
        result.appendAssumeCapacity(.{
            .kind = kind,
            .namespace = if (is_pv or is_storage_class) "cluster" else nonEmpty(item.metadata.namespace, "default"),
            .name = name,
            .status = if (is_storage_class) "Available" else nonEmpty(item.status.phase, "Unknown"),
            .capacity = if (is_storage_class) "—" else nonEmpty(capacity, "—"),
            .storage_class = if (is_storage_class) name else nonEmpty(item.spec.storageClassName, "—"),
            .claim = claim,
        });
    }
    return result.items;
}

/// HorizontalPodAutoscalers and VerticalPodAutoscalers.
pub fn autoscalers(a: Allocator, input: []const u8) ![]model.Autoscaler {
    const list = try decodeDocument(List(AutoscalerWire), a, input);
    var result: std.ArrayList(model.Autoscaler) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        const kind = itemKind(item.kind, list.kind, "Autoscaler");
        const is_vpa = std.mem.eql(u8, kind, "VerticalPodAutoscaler");
        const spec = item.spec;
        const status = item.status;
        const target_ref = spec.scaleTargetRef orelse spec.targetRef;
        var scaler: model.Autoscaler = .{
            .kind = kind,
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .target = try std.fmt.allocPrint(a, "{s}/{s}", .{
                nonEmpty(if (target_ref) |ref| ref.kind else "", "Workload"),
                nonEmpty(if (target_ref) |ref| ref.name else "", "—"),
            }),
            .current = if (status.currentReplicas) |value| try std.fmt.allocPrint(a, "{d}", .{value}) else "—",
            .desired = if (status.desiredReplicas) |value| try std.fmt.allocPrint(a, "{d}", .{value}) else if (is_vpa) "Recommendation" else "—",
            .min_replicas = spec.minReplicas orelse 0,
            .max_replicas = spec.maxReplicas orelse 0,
            .current_replicas = status.currentReplicas orelse 0,
        };
        if (is_vpa) {
            // updatePolicy.updateMode defaults to Auto in the VPA API.
            scaler.mode = if (spec.updatePolicy) |policy| nonEmpty(policy.updateMode, "Auto") else "Auto";
            if (status.recommendation) |recommendation| if (recommendation.containerRecommendations.len > 0) {
                scaler.recommendation = try recommendationText(a, recommendation.containerRecommendations[0].target);
            };
        } else {
            for (spec.metrics) |metric| if (metric.source()) |source| {
                scaler.metric = source.name;
                scaler.target_percent = percentValue(source.target.averageUtilization);
                for (status.currentMetrics) |current| if (current.source()) |current_source| {
                    if (std.mem.eql(u8, current.type, metric.type) and std.mem.eql(u8, current_source.name, source.name)) {
                        scaler.current_percent = percentValue(current_source.current.averageUtilization);
                        break;
                    }
                };
                break;
            };
            if (scaler.metric.len == 0) if (spec.targetCPUUtilizationPercentage) |target| {
                scaler.metric = "cpu";
                scaler.target_percent = percentValue(target);
                scaler.current_percent = percentValue(status.currentCPUUtilizationPercentage);
            };
        }
        result.appendAssumeCapacity(scaler);
    }
    return result.items;
}

fn recommendationText(a: Allocator, target: ResourceList) ![]const u8 {
    const cpu = target.get("cpu");
    const memory = target.get("memory");
    if (cpu.len > 0 and memory.len > 0) return std.fmt.allocPrint(a, "cpu {s}, memory {s}", .{ cpu, memory });
    if (cpu.len > 0) return std.fmt.allocPrint(a, "cpu {s}", .{cpu});
    if (memory.len > 0) return std.fmt.allocPrint(a, "memory {s}", .{memory});
    return "";
}

/// ConfigMap metadata and key counts from a raw ConfigMapList. `data` and `binaryData` values
/// are skipped by the decoder and never copied. Also accepts the older tab-separated projection.
pub fn configMaps(a: Allocator, input: []const u8) ![]model.ConfigMap {
    if (!looksLikeJson(input)) return configMapLines(a, input);
    const list = try decodeDocument(List(ConfigMapWire), a, input);
    var result: std.ArrayList(model.ConfigMap) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(.{
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .created_at = nonEmpty(item.metadata.creationTimestamp, "—"),
            .key_count = item.data.count + item.binaryData.count,
        });
    }
    return result.items;
}

fn configMapLines(a: Allocator, input: []const u8) ![]model.ConfigMap {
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

/// `kubectl get configmaps --all-namespaces --no-headers`: namespace, name, number of keys, age.
/// The API server renders this table itself, so ConfigMap keys and values never leave the
/// cluster, and the reply is a few KB where the raw objects are many MB.
pub fn configMapTable(a: Allocator, input: []const u8, now_unix: i64) ![]model.ConfigMap {
    var result: std.ArrayList(model.ConfigMap) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        const count = std.fmt.parseInt(usize, fields.next() orelse "", 10) catch continue;
        const created_at = if (ageSeconds(fields.next() orelse "")) |seconds| try rfc3339(a, now_unix - seconds) else "—";
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .created_at = created_at,
            .key_count = count,
        });
    }
    return result.toOwnedSlice(a);
}

/// The go-template kubectl applies to Secrets. kubectl reads the objects and prints only these
/// columns: namespace, name, type, number of data keys, creation time. `.data` appears only as
/// the argument of `if` and `len`, so no key name or value is ever printed.
pub const secret_template = "{{range .items}}{{.metadata.namespace}}{{\"\\t\"}}{{.metadata.name}}{{\"\\t\"}}{{.type}}{{\"\\t\"}}{{if .data}}{{len .data}}{{else}}0{{end}}{{\"\\t\"}}{{.metadata.creationTimestamp}}{{\"\\n\"}}{{end}}";

/// Secret metadata from `secret_template` output (tab-separated: namespace, name, type,
/// key count, creation time; the older 4-column form without the count is accepted). Columns
/// after the fifth are ignored, and JSON input is rejected outright: this parser can never be
/// handed raw Secret objects.
pub fn secrets(a: Allocator, input: []const u8) ![]model.Secret {
    if (looksLikeJson(input)) return error.RawSecretPayloadRejected;
    var result: std.ArrayList(model.Secret) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, "\t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        const secret_type = fields.next() orelse continue;
        const fourth = fields.next() orelse "—";
        const count = std.fmt.parseInt(usize, fourth, 10) catch null;
        const created_at = if (count != null) fields.next() orelse "—" else fourth;
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .secret_type = try a.dupe(u8, secret_type),
            .created_at = try a.dupe(u8, created_at),
            .key_count = count orelse 0,
        });
    }
    return result.toOwnedSlice(a);
}

/// Secret metadata from the API server's own table (`kubectl get secrets --no-headers`:
/// NAMESPACE NAME TYPE DATA AGE). The server renders these cells itself, so Secret contents
/// never leave the API server. AGE is relative, so `created_at` is reconstructed from
/// `now_unix` with the table's precision (whole days beyond two days).
pub fn secretTable(a: Allocator, input: []const u8, now_unix: i64) ![]model.Secret {
    if (looksLikeJson(input)) return error.RawSecretPayloadRejected;
    var result: std.ArrayList(model.Secret) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const namespace = fields.next() orelse continue;
        const name = fields.next() orelse continue;
        const secret_type = fields.next() orelse continue;
        const count = std.fmt.parseInt(usize, fields.next() orelse "", 10) catch continue;
        const age = fields.next() orelse "";
        const created_at = if (ageSeconds(age)) |seconds| try rfc3339(a, now_unix - seconds) else "—";
        try result.append(a, .{
            .namespace = try a.dupe(u8, namespace),
            .name = try a.dupe(u8, name),
            .secret_type = try a.dupe(u8, secret_type),
            .created_at = created_at,
            .key_count = count,
        });
    }
    return result.toOwnedSlice(a);
}

/// Seconds in a kubectl AGE cell ("45s", "5m12s", "3h", "306d", "2y30d").
pub fn ageSeconds(text: []const u8) ?i64 {
    if (text.len == 0) return null;
    var total: i64 = 0;
    var number: i64 = 0;
    var digits: usize = 0;
    for (text) |c| switch (c) {
        '0'...'9' => {
            number = std.math.mul(i64, number, 10) catch return null;
            number += c - '0';
            digits += 1;
        },
        's', 'm', 'h', 'd', 'y' => {
            if (digits == 0) return null;
            const unit: i64 = switch (c) {
                's' => 1,
                'm' => 60,
                'h' => 3_600,
                'd' => 86_400,
                else => 365 * 86_400,
            };
            total += number * unit;
            number = 0;
            digits = 0;
        },
        else => return null,
    };
    return if (digits == 0) total else null;
}

/// "2026-01-02T03:04:05Z" for a Unix time.
pub fn rfc3339(a: Allocator, unix_seconds: i64) ![]const u8 {
    const seconds: u64 = @intCast(@max(0, unix_seconds));
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch.getDaySeconds();
    return std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
    });
}

/// Pod CPU and memory usage summed over containers, from a raw metrics.k8s.io PodMetricsList.
/// Percentages stay null until `applyPodLimits` runs.
pub fn podUsage(a: Allocator, input: []const u8) ![]model.PodMetric {
    const list = try decodeDocument(List(PodMetricsWire), a, input);
    var result: std.ArrayList(model.PodMetric) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        var cpu: f64 = 0;
        var memory: f64 = 0;
        for (item.containers) |container| {
            cpu += cpuMillicores(container.usage.get("cpu"));
            memory += memoryBytes(container.usage.get("memory"));
        }
        result.appendAssumeCapacity(.{
            .namespace = nonEmpty(item.metadata.namespace, "default"),
            .name = item.metadata.name,
            .cpu_millicores = cpu,
            .memory_bytes = memory,
            .cpu_percent_of_limit = null,
            .memory_percent_of_limit = null,
        });
    }
    return result.items;
}

/// Fills each metric's percent of its pod's summed CPU and memory limits.
pub fn applyPodLimits(gpa: Allocator, metrics: []model.PodMetric, pod_list: []const model.Pod) !void {
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    defer index.deinit(gpa);
    var keys: std.heap.ArenaAllocator = .init(gpa);
    defer keys.deinit();
    try index.ensureTotalCapacity(gpa, @intCast(pod_list.len));
    for (pod_list, 0..) |pod, i| index.putAssumeCapacity(try podKey(keys.allocator(), pod.namespace, pod.name), i);
    var buffer: [512]u8 = undefined;
    for (metrics) |*metric| {
        const lookup = std.fmt.bufPrint(&buffer, "{s}\x00{s}", .{ metric.namespace, metric.name }) catch continue;
        const pod = pod_list[index.get(lookup) orelse continue];
        metric.cpu_percent_of_limit = quantity.percent(metric.cpu_millicores, pod.cpu_limit_millicores);
        metric.memory_percent_of_limit = quantity.percent(metric.memory_bytes, pod.memory_limit_bytes);
    }
}

fn podKey(a: Allocator, namespace: []const u8, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\x00{s}", .{ namespace, name });
}

/// Node usage from a raw metrics.k8s.io NodeMetricsList. Percentages stay 0 until
/// `applyNodeAllocatable` runs.
pub fn nodeUsage(a: Allocator, input: []const u8) ![]model.NodeMetric {
    const list = try decodeDocument(List(NodeMetricsWire), a, input);
    var result: std.ArrayList(model.NodeMetric) = try .initCapacity(a, list.items.len);
    for (list.items) |item| {
        if (item.metadata.name.len == 0) continue;
        result.appendAssumeCapacity(.{
            .name = item.metadata.name,
            .cpu_millicores = cpuMillicores(item.usage.get("cpu")),
            .cpu_percent = 0,
            .memory_bytes = memoryBytes(item.usage.get("memory")),
            .memory_percent = 0,
        });
    }
    return result.items;
}

/// Fills each node metric's percent of the node's allocatable CPU and memory, the figure
/// `kubectl top nodes` shows.
pub fn applyNodeAllocatable(metrics: []model.NodeMetric, node_list: []const model.Node) void {
    for (metrics) |*metric| for (node_list) |node| if (std.mem.eql(u8, node.name, metric.name)) {
        metric.cpu_percent = quantity.percent(metric.cpu_millicores, node.cpu_allocatable_millicores) orelse 0;
        metric.memory_percent = quantity.percent(metric.memory_bytes, node.memory_allocatable_bytes) orelse 0;
        break;
    };
}

/// Node metrics from a raw NodeMetricsList, with percentages of allocatable.
pub fn nodeMetricsFromList(a: Allocator, input: []const u8, node_list: []const model.Node) ![]model.NodeMetric {
    const metrics = try nodeUsage(a, input);
    applyNodeAllocatable(metrics, node_list);
    return metrics;
}

/// Pod metrics from a raw PodMetricsList, or from `kubectl top pods --no-headers` text.
pub fn podMetrics(a: Allocator, input: []const u8, pod_list: []const model.Pod) ![]model.PodMetric {
    if (looksLikeJson(input)) {
        const metrics = try podUsage(a, input);
        try applyPodLimits(a, metrics, pod_list);
        return metrics;
    }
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

/// Node metrics from `kubectl top nodes --no-headers` text.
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

// ---------------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------------

/// The item's own kind, else the list's kind without "List" ("DeploymentList" → "Deployment").
fn itemKind(item: []const u8, list: []const u8, fallback: []const u8) []const u8 {
    if (item.len > 0) return item;
    if (list.len > "List".len and std.mem.endsWith(u8, list, "List")) return list[0 .. list.len - "List".len];
    return fallback;
}

fn controllerOwner(owners: []const OwnerReference) ?OwnerReference {
    for (owners) |owner| if (owner.controller) return owner;
    return if (owners.len > 0) owners[0] else null;
}

fn addRef(a: Allocator, list: *std.ArrayList([]const u8), name: []const u8) !void {
    if (name.len == 0) return;
    for (list.items) |existing| if (std.mem.eql(u8, existing, name)) return;
    try list.append(a, name);
}

fn nonEmpty(text: []const u8, fallback: []const u8) []const u8 {
    return if (text.len > 0) text else fallback;
}

fn port16(value: ?i64) ?u16 {
    const number = value orelse return null;
    return if (number > 0 and number <= std.math.maxInt(u16)) @intCast(number) else null;
}

fn percentValue(value: ?i64) ?f64 {
    return if (value) |number| @floatFromInt(number) else null;
}

fn looksLikeJson(input: []const u8) bool {
    const text = std.mem.trimStart(u8, input, " \t\r\n");
    return text.len > 0 and (text[0] == '{' or text[0] == '[');
}

fn parseIntText(text: []const u8) ?i64 {
    return std.fmt.parseInt(i64, text, 10) catch {
        const float = std.fmt.parseFloat(f64, text) catch return null;
        if (!std.math.isFinite(float) or @abs(float) > 9.0e18) return null;
        return @intFromFloat(float);
    };
}

fn cpuMillicores(raw: []const u8) f64 {
    return scaledQuantity(raw, -3) orelse 0;
}

fn memoryBytes(raw: []const u8) f64 {
    return scaledQuantity(raw, 0) orelse 0;
}

/// A Kubernetes quantity ("250m", "1.5", "64Mi", "4523480Ki", "1e3", "2G") in units of
/// 10^`unit_exponent` (-3 for millicores, 0 for bytes). Decimal suffixes scale by exact powers
/// of ten so "250m" is exactly 250 millicores.
fn scaledQuantity(raw: []const u8, comptime unit_exponent: i32) ?f64 {
    const text = std.mem.trim(u8, raw, " ");
    if (text.len == 0) return null;
    var end: usize = 0;
    while (end < text.len and (std.ascii.isDigit(text[end]) or text[end] == '.' or text[end] == '-' or text[end] == '+')) end += 1;
    const number = std.fmt.parseFloat(f64, text[0..end]) catch return null;
    const suffix = text[end..];
    const binary = [_]struct { []const u8, f64 }{
        .{ "Ki", 0x1p10 }, .{ "Mi", 0x1p20 }, .{ "Gi", 0x1p30 },
        .{ "Ti", 0x1p40 }, .{ "Pi", 0x1p50 }, .{ "Ei", 0x1p60 },
    };
    for (binary) |entry| if (std.mem.eql(u8, suffix, entry[0])) return scaleByTen(number * entry[1], -unit_exponent);
    const decimal = [_]struct { []const u8, i32 }{
        .{ "", 0 },  .{ "n", -9 }, .{ "u", -6 }, .{ "m", -3 }, .{ "k", 3 },
        .{ "M", 6 }, .{ "G", 9 },  .{ "T", 12 }, .{ "P", 15 }, .{ "E", 18 },
    };
    for (decimal) |entry| if (std.mem.eql(u8, suffix, entry[0])) return scaleByTen(number, entry[1] - unit_exponent);
    if (suffix.len > 1 and (suffix[0] == 'e' or suffix[0] == 'E')) {
        const exponent = std.fmt.parseInt(i32, suffix[1..], 10) catch return null;
        return scaleByTen(number, exponent - unit_exponent);
    }
    return null;
}

fn scaleByTen(value: f64, exponent: i32) f64 {
    // Powers of ten up to 1e22 are exact doubles, so build them by multiplication.
    var magnitude: f64 = 1;
    for (0..@abs(exponent)) |_| magnitude *= 10;
    return if (exponent >= 0) value * magnitude else value / magnitude;
}

fn parse(a: Allocator, input: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, input, .{ .allocate = .alloc_always });
}

fn path(root: Value, keys: []const []const u8) ?Value {
    var current = root;
    for (keys) |name| current = switch (current) {
        .object => |object| object.get(name) orelse return null,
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
    try std.testing.expectEqualStrings("", parsed[0].teleport_proxy);
    try std.testing.expectEqualStrings("v1.32.2", try version(arena.allocator(), "{\"gitVersion\":\"v1.32.2\"}"));
}

test "a context whose user signs in with tsh keeps its proxy" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try contexts(arena.allocator(),
        \\{"contexts":[{"name":"tp","context":{"cluster":"c","user":"tp-user"}},{"name":"eks","context":{"cluster":"c","user":"eks-user"}}],
        \\ "users":[{"name":"tp-user","user":{"exec":{"command":"/opt/homebrew/bin/tsh","args":["kube","credentials","--kube-cluster=prod","--proxy=teleport.example.com:443"]}}},
        \\          {"name":"eks-user","user":{"exec":{"command":"aws","args":["eks","get-token","--cluster-name","prod"]}}}]}
    );
    try std.testing.expectEqualStrings("teleport.example.com:443", parsed[0].teleport_proxy);
    try std.testing.expectEqualStrings("/opt/homebrew/bin/tsh", parsed[0].tsh);
    try std.testing.expectEqualStrings("", parsed[1].teleport_proxy);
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
    try std.testing.expectEqualStrings("2025-01-01T00:00:00Z", parsed[0].created_at);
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

test "quantities scale exactly" {
    try std.testing.expectEqual(@as(f64, 250), cpuMillicores("250m"));
    try std.testing.expectEqual(@as(f64, 1500), cpuMillicores("1.5"));
    try std.testing.expectApproxEqAbs(@as(f64, 107.5347), cpuMillicores("107534700n"), 0.0001);
    try std.testing.expectEqual(@as(f64, 3920), cpuMillicores("3920m"));
    try std.testing.expectEqual(@as(f64, 64 * 1024 * 1024), memoryBytes("64Mi"));
    try std.testing.expectEqual(@as(f64, 6902680 * 1024), memoryBytes("6902680Ki"));
    try std.testing.expectEqual(@as(f64, 2_000_000_000), memoryBytes("2G"));
    try std.testing.expectEqual(@as(f64, 1000), memoryBytes("1e3"));
    try std.testing.expectEqual(@as(f64, 129), memoryBytes("129k") / 1000);
    try std.testing.expectEqual(@as(f64, 0), memoryBytes("bogus"));
}

test "lenient decoder survives nulls and mistyped fields" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try pods(arena.allocator(),
        \\{"items":[{"metadata":{"name":"p","namespace":null,"labels":null,"ownerReferences":"bad"},"spec":{"containers":[{"image":7,"env":null}],"volumes":{}},"status":{"phase":null,"containerStatuses":[{"ready":"yes","restartCount":"6"}]}},null,{"metadata":{"name":"q"}}]}
    );
    try std.testing.expectEqual(@as(usize, 2), parsed.len);
    try std.testing.expectEqualStrings("default", parsed[0].namespace);
    try std.testing.expectEqualStrings("Unknown", parsed[0].phase);
    try std.testing.expectEqualStrings("", parsed[0].image);
    try std.testing.expectEqual(@as(usize, 0), parsed[0].restarts);
    try std.testing.expectEqualStrings("q", parsed[1].name);
}

test "kubectl ages convert to seconds" {
    try std.testing.expectEqual(@as(?i64, 45), ageSeconds("45s"));
    try std.testing.expectEqual(@as(?i64, 5 * 60 + 12), ageSeconds("5m12s"));
    try std.testing.expectEqual(@as(?i64, 306 * 86_400), ageSeconds("306d"));
    try std.testing.expectEqual(@as(?i64, 2 * 365 * 86_400 + 30 * 86_400), ageSeconds("2y30d"));
    try std.testing.expect(ageSeconds("<invalid>") == null);
    try std.testing.expect(ageSeconds("12") == null);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("2026-12-10T12:37:26Z", try rfc3339(arena.allocator(), 1_796_906_246));
}

test "the ConfigMap table gives names, key counts and ages, never contents" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const now: i64 = 1_800_000_000;
    const parsed = try configMapTable(arena.allocator(), "apps   api-config        3     12d\nkube-system   kube-root-ca.crt   1   2y30d\nNAMESPACE NAME DATA AGE\n", now);
    try std.testing.expectEqual(@as(usize, 2), parsed.len);
    try std.testing.expectEqualStrings("apps", parsed[0].namespace);
    try std.testing.expectEqualStrings("api-config", parsed[0].name);
    try std.testing.expectEqual(@as(usize, 3), parsed[0].key_count);
    try std.testing.expectEqualStrings(try rfc3339(arena.allocator(), now - 12 * 86_400), parsed[0].created_at);
    try std.testing.expectEqual(@as(usize, 1), parsed[1].key_count);
}
