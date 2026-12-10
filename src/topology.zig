//! Goldfish topology: the request chain from namespace to the internet edge, built only from
//! evidence the Kubernetes and AWS APIs returned. Pure data, no UI: `ui_topology.zig` draws it.
//!
//! Hops (columns): 01 Namespace → 02 Workload → 03 Pods → 04 Service → 05 EndpointSlice →
//! 06 Ingress → 07 Target group → 08 Listener rule → 09 ALB → 10 Route 53.
//! Attachment lane (above): HPA, ConfigMap, Secret metadata, PVC, ACM certificate, WAF.
//! Placement lane (below): Node → Subnet → VPC (stage bar hops 11 and 12).
//!
//! The design contract is design-options/futuristic-ui/topology.js and NOTES.md.
const std = @import("std");
const kubernetes = @import("kubernetes.zig");
const aws = @import("aws.zig");

/// State, ordered by rank: `worst` keeps the higher one.
pub const Sev = enum(u8) {
    ok,
    unk,
    warn,
    crit,

    pub fn worst(a: Sev, b: Sev) Sev {
        return if (@intFromEnum(a) >= @intFromEnum(b)) a else b;
    }

    pub fn label(s: Sev) []const u8 {
        return switch (s) {
            .ok => "Nominal",
            .unk => "Unresolved",
            .warn => "Degraded",
            .crit => "Failing",
        };
    }
};

pub const Lane = enum(u8) { main, cfg, infra };

/// The 12 segments of the stage bar; `none` for attachment-lane objects.
pub const Stage = enum(u8) { ns, wl, pod, svc, eps, ing, tg, rule, alb, dns, node, net, none };

pub const stage_count = 12;
pub const stage_labels = [stage_count][]const u8{ "Namespace", "Workload", "Pods", "Service", "Endpoints", "Ingress", "Target group", "Listener rule", "Load balancer", "Route 53", "Node", "Subnet · VPC" };
/// The icon of each stage, a `Kind`.
pub const stage_kinds = [stage_count]Kind{ .namespace, .deployment, .pod, .service, .endpointslice, .ingress, .target_group, .listener_rule, .alb, .route53, .node, .subnet };

pub const Kind = enum(u8) {
    namespace,
    deployment,
    statefulset,
    daemonset,
    pod,
    service,
    endpointslice,
    ingress,
    target_group,
    listener_rule,
    alb,
    route53,
    node,
    subnet,
    vpc,
    hpa,
    configmap,
    secret,
    pvc,
    acm,
    waf,

    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .namespace => "Namespace",
            .deployment => "Deployment",
            .statefulset => "StatefulSet",
            .daemonset => "DaemonSet",
            .pod => "Pod",
            .service => "Service",
            .endpointslice => "EndpointSlice",
            .ingress => "Ingress",
            .target_group => "Target group",
            .listener_rule => "Listener rule",
            .alb => "ALB",
            .route53 => "Route 53",
            .node => "Node",
            .subnet => "Subnet",
            .vpc => "VPC",
            .hpa => "HPA",
            .configmap => "ConfigMap",
            .secret => "Secret",
            .pvc => "PVC",
            .acm => "ACM cert",
            .waf => "WAF",
        };
    }

    /// The label on a shrunk icon tile.
    pub fn abbr(k: Kind) []const u8 {
        return switch (k) {
            .namespace => "NS",
            .deployment => "DEPLOY",
            .statefulset => "STS",
            .daemonset => "DS",
            .pod => "POD",
            .service => "SVC",
            .endpointslice => "EPS",
            .ingress => "ING",
            .target_group => "TG",
            .listener_rule => "RULE",
            .alb => "ALB",
            .route53 => "R53",
            .node => "NODE",
            .subnet => "SUBNET",
            .vpc => "VPC",
            .hpa => "HPA",
            .configmap => "CM",
            .secret => "SECRET",
            .pvc => "PVC",
            .acm => "CERT",
            .waf => "WAF",
        };
    }

    /// The app icon name `gf_icons.zig` registers for this kind.
    pub fn icon(k: Kind) []const u8 {
        return switch (k) {
            .namespace => "gf.namespace",
            .deployment => "gf.deployment",
            .statefulset => "gf.statefulset",
            .daemonset => "gf.deployment",
            .pod => "gf.pod",
            .service => "gf.service",
            .endpointslice => "gf.endpointslice",
            .ingress => "gf.ingress",
            .target_group => "gf.targetgroup",
            .listener_rule => "gf.listenerrule",
            .alb => "gf.alb",
            .route53 => "gf.route53",
            .node => "gf.node",
            .subnet => "gf.subnet",
            .vpc => "gf.vpc",
            .hpa => "gf.hpa",
            .configmap => "gf.configmap",
            .secret => "gf.secret",
            .pvc => "gf.pvc",
            .acm => "gf.acm",
            .waf => "gf.waf",
        };
    }
};

pub const Fact = struct { k: []const u8, v: []const u8 };

pub const Node = struct {
    /// Stable id, as the prototype's: "ns:payments", "wl:payments/payments-api",
    /// "pod:payments/payments-api-7d9f-qq4c", "svc:ns/name", "eps:ns/svc", "ing:ns/name",
    /// "tg:<name>", "rule:ns/ingress<path>", "alb:<name>", "dns:<record>", "node:<name>",
    /// "subnet:<id>", "vpc:<id>", "hpa:ns/name", "cm:ns/name", "secret:ns/name", "pvc:ns/name",
    /// "cert:<domain>", "waf:<name>".
    id: []const u8,
    kind: Kind,
    stage: Stage,
    lane: Lane,
    /// Column: 0..9 for the main hops; attachment and placement lanes use the column they hang under.
    col: u8,
    title: []const u8,
    /// One line of state, e.g. "Running · 212m · 604Mi" or "CrashLoopBackOff · OOMKilled".
    sub: []const u8,
    /// Right side of the card header: the namespace, a zone, or "aws".
    tag: []const u8 = "",
    namespace: []const u8 = "",
    sev: Sev = .ok,
    /// A placeholder for something an object references but the API did not return.
    unresolved: bool = false,
    aws: bool = false,
    /// Namespaces draw hatched.
    scope: bool = false,
    facts: []const Fact = &.{},
    /// Read-only commands for the inspector (copy or run in the terminal).
    cmds: []const []const u8 = &.{},
    /// Layout in world points (top left of a 192 × 58 card). The UI moves x/y when dragged;
    /// x0/y0 keep the chain layout for Re-chain.
    x: f32 = 0,
    y: f32 = 0,
    x0: f32 = 0,
    y0: f32 = 0,
};

pub const Edge = struct {
    a: u32,
    b: u32,
    /// Why the two are linked, as the API showed it ("selector app=web matches web-7d9f-x2kq").
    evidence: []const u8,
    /// `.unk` draws dashed with NO EVIDENCE.
    sev: Sev,
};

pub const Issue = struct {
    id: []const u8,
    sev: Sev,
    title: []const u8,
    namespace: []const u8 = "",
    /// Index of the node where it starts.
    root: u32,
    /// Node indices in chain order, root included.
    path: []const u32,
    impact: []const u8,
    next: []const u8,
    cmds: []const []const u8 = &.{},
};

/// World-space layout constants shared with the UI.
pub const col_w: f32 = 236;
pub const row_h: f32 = 74;
pub const node_w: f32 = 192;
pub const node_h: f32 = 58;
pub const tile_w: f32 = 64;
pub const lane_gap: f32 = 84;

pub const Graph = struct {
    arena: std.heap.ArenaAllocator,
    /// The namespace the chain is scoped to, "" for all namespaces.
    scope: []const u8 = "",
    nodes: []Node = &.{},
    edges: []const Edge = &.{},
    /// Issues whose root is in this graph, most severe first.
    issues: []const Issue = &.{},
    /// For every node, the indices into `edges` that end at it and that start at it.
    edges_in: []const []const u32 = &.{},
    edges_out: []const []const u32 = &.{},
    /// The main lane's vertical extent in world points (for lane labels).
    top: f32 = 0,
    bot: f32 = 0,
    index: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn find(g: *const Graph, id: []const u8) ?u32 {
        return g.index.get(id);
    }

    pub fn deinit(g: *Graph) void {
        g.arena.deinit();
        g.* = undefined;
    }
};

/// Builds the chain for one namespace (`scope`), or every namespace when `scope` is "".
/// Everything is allocated in the graph's arena; the snapshots may be freed afterwards only
/// if nothing borrowed from them (build copies the strings it keeps).
pub fn build(gpa: std.mem.Allocator, kube: *const kubernetes.Snapshot, cloud: *const aws.Snapshot, scope: []const u8) !Graph {
    _ = kube;
    _ = cloud;
    var g: Graph = .{ .arena = .init(gpa) };
    g.scope = try g.arena.allocator().dupe(u8, scope);
    return g;
}

test "an empty snapshot builds an empty graph" {
    var kube = kubernetes.Snapshot.init(std.testing.allocator);
    defer kube.deinit();
    var cloud = aws.Snapshot.init(std.testing.allocator);
    defer cloud.deinit();
    var g = try build(std.testing.allocator, &kube, &cloud, "");
    defer g.deinit();
    try std.testing.expectEqual(@as(usize, 0), g.nodes.len);
}
