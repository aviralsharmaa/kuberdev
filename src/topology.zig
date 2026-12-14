//! Kuberdev topology: the request chain from namespace to the internet edge, built only from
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
const km = @import("kube_model.zig");
const explain = @import("explain.zig");
const am = @import("aws_model.zig");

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
    /// The Kubernetes kind when `kind` cannot name it exactly: a CronJob, Job, bare ReplicaSet or
    /// custom controller (Rollout, ...) is drawn as a `.deployment`. "" means `kind.label()`.
    kind_name: []const u8 = "",
    /// What Kubernetes or AWS says about its state, one finding per line: the reason with the
    /// container, the message, the exit code, the latest warning events, unhealthy targets.
    detail: []const u8 = "",
    /// Why the chain has no next hop after this card, when one could be expected.
    end: []const u8 = "",

    /// The kind to print in a card header or inspector ("CronJob", "Pod", "Target group", ...).
    pub fn kindLabel(n: *const Node) []const u8 {
        return if (n.kind_name.len > 0) n.kind_name else n.kind.label();
    }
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
    /// What Kubernetes or AWS says, as the root card's `detail`: exact reasons, codes and messages.
    detail: []const u8 = "",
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
    return buildAt(gpa, kube, cloud, scope, kube.loaded_at_unix);
}

/// `build` with an explicit "now" (unix seconds) for certificate-expiry maths, so tests are
/// deterministic. `now_unix <= 0` disables day-to-expiry reporting.
pub fn buildAt(gpa: std.mem.Allocator, kube: *const kubernetes.Snapshot, cloud: *const aws.Snapshot, scope: []const u8, now_unix: i64) !Graph {
    var g: Graph = .{ .arena = .init(gpa) };
    errdefer g.arena.deinit();
    const a = g.arena.allocator();
    g.scope = try a.dupe(u8, scope);

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();

    var bld: Builder = .{
        .a = a,
        .s = scratch.allocator(),
        .kube = kube,
        .inv = &cloud.inventory,
        .scope = scope,
        .now_unix = now_unix,
    };
    try bld.run();

    g.nodes = bld.nodes.items;
    g.index = bld.index;
    g.top = bld.top;
    g.bot = bld.bot;

    // Freeze edges with their resolved state.
    const edges = try a.alloc(Edge, bld.edges.items.len);
    for (bld.edges.items, 0..) |e, i| {
        const sa = bld.nodes.items[e.a].sev;
        const sb = bld.nodes.items[e.b].sev;
        const sev: Sev = switch (e.mode) {
            .unk => .unk,
            .to => sb,
            .from => sa,
            .worst => sa.worst(sb),
        };
        edges[i] = .{ .a = e.a, .b = e.b, .evidence = e.ev, .sev = sev };
    }
    g.edges = edges;

    // edges_in / edges_out per node.
    const n = bld.nodes.items.len;
    var ins = try a.alloc(std.ArrayList(u32), n);
    var outs = try a.alloc(std.ArrayList(u32), n);
    for (0..n) |i| {
        ins[i] = .empty;
        outs[i] = .empty;
    }
    for (edges, 0..) |e, i| {
        try outs[e.a].append(a, @intCast(i));
        try ins[e.b].append(a, @intCast(i));
    }
    const edges_in = try a.alloc([]const u32, n);
    const edges_out = try a.alloc([]const u32, n);
    for (0..n) |i| {
        edges_in[i] = ins[i].items;
        edges_out[i] = outs[i].items;
    }
    g.edges_in = edges_in;
    g.edges_out = edges_out;

    try explainEnds(&bld);
    g.issues = try buildIssues(&bld);
    return g;
}

const W: f32 = node_w;
const H: f32 = node_h;
const COL: f32 = col_w;
const ROW: f32 = row_h;

const Mode = enum { to, from, worst, unk };
const EdgeTmp = struct { a: u32, b: u32, ev: []const u8, mode: Mode };
const Meta = struct { grp: []const u8 = "", y: f64 = 0, has_y: bool = false };
const U32List = std.ArrayList(u32);

fn pctSev(v: f64) Sev {
    if (v >= 90) return .crit;
    if (v >= 75) return .warn;
    return .ok;
}

fn roundHalfUp(v: f64) f32 {
    return @floatCast(@floor(v + 0.5));
}

fn tail(s: []const u8, sep: u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, s, sep)) |i| return s[i + 1 ..];
    return s;
}

/// A record of one failing pod, kept so repeated failures of a workload collapse into one issue.
const PodFail = struct {
    wl_idx: u32,
    pod_idx: u32,
    pod_name: []const u8,
    ns: []const u8,
    wl_name: []const u8,
    reason: []const u8,
    oom: bool,
    node_name: []const u8,
    node_hot: ?f64,
    /// Pending rather than failing: reported as a warning of its own.
    pending: bool = false,
};

/// A workload with no ready pod and no failing or pending pod to blame.
const WlDown = struct {
    wl_idx: u32,
    ns: []const u8,
    kind: []const u8,
    name: []const u8,
    desired: i64,
    pods: usize,
};

const Builder = struct {
    a: std.mem.Allocator,
    s: std.mem.Allocator,
    kube: *const kubernetes.Snapshot,
    inv: *const am.Inventory,
    scope: []const u8,
    now_unix: i64,

    nodes: std.ArrayList(Node) = .empty,
    metas: std.ArrayList(Meta) = .empty,
    edges: std.ArrayList(EdgeTmp) = .empty,
    index: std.StringHashMapUnmanaged(u32) = .empty,
    seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    pod_fail: std.ArrayList(PodFail) = .empty,
    wl_down: std.ArrayList(WlDown) = .empty,
    /// Warning events by "Kind\x00namespace\x00name", newest first.
    warn_events: MapU32 = .empty,
    top: f32 = 0,
    bot: f32 = 0,
    out_adj: [][]u32 = &.{},
    in_adj: [][]u32 = &.{},

    fn inScope(b: *Builder, ns: []const u8) bool {
        return b.scope.len == 0 or std.mem.eql(u8, ns, b.scope);
    }

    fn add(b: *Builder, node: Node, grp: []const u8) !u32 {
        if (b.index.get(node.id)) |i| return i;
        const idx: u32 = @intCast(b.nodes.items.len);
        try b.nodes.append(b.a, node);
        try b.metas.append(b.a, .{ .grp = grp });
        try b.index.put(b.a, node.id, idx);
        return idx;
    }

    fn link(b: *Builder, a_idx: u32, b_idx: u32, ev: []const u8, mode: Mode) !void {
        const k = (@as(u64, a_idx) << 32) | @as(u64, b_idx);
        if (b.seen.contains(k)) return;
        try b.seen.put(b.a, k, {});
        try b.edges.append(b.a, .{ .a = a_idx, .b = b_idx, .ev = ev, .mode = mode });
    }

    fn mkFacts(b: *Builder, items: []const Fact) ![]const Fact {
        return b.a.dupe(Fact, items);
    }
    fn mkCmds(b: *Builder, items: []const []const u8) ![]const []const u8 {
        return b.a.dupe([]const u8, items);
    }
    fn fmt(b: *Builder, comptime f: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(b.a, f, args);
    }
    fn skey(b: *Builder, comptime f: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(b.s, f, args);
    }

    fn run(b: *Builder) !void {
        try buildChain(b);
        try layoutGraph(b);
    }
};

// ===========================================================================
// Chain construction
// ===========================================================================

const MapU32 = std.StringHashMapUnmanaged(U32List);

fn pushMap(b: *Builder, map: *MapU32, key: []const u8, idx: u32) !void {
    const gop = try map.getOrPut(b.s, key);
    if (!gop.found_existing) gop.value_ptr.* = .empty;
    try gop.value_ptr.append(b.s, idx);
}

fn getList(map: *MapU32, key: []const u8) []const u32 {
    if (map.get(key)) |l| return l.items;
    return &.{};
}

fn podSev(p: *const km.Pod) Sev {
    if (std.mem.eql(u8, p.phase, "Failed")) return .crit;
    if (std.mem.eql(u8, p.phase, "Succeeded") or std.mem.eql(u8, p.phase, "Completed")) return .ok;
    const r = p.status_reason;
    if (r.len > 0) {
        const crit_reasons = [_][]const u8{ "CrashLoopBackOff", "ImagePullBackOff", "ErrImagePull", "CreateContainerConfigError", "CreateContainerError", "RunContainerError", "Error", "OOMKilled", "Evicted" };
        for (crit_reasons) |cr| if (std.mem.eql(u8, r, cr)) return .crit;
    }
    if (p.oom_killed and !(p.containers > 0 and p.ready_containers >= p.containers)) return .crit;
    if (std.mem.eql(u8, p.phase, "Pending")) return .warn;
    if (std.mem.eql(u8, p.phase, "Running")) {
        if (p.containers > 0 and p.ready_containers >= p.containers) return .ok;
        return .warn;
    }
    return .warn;
}

/// Up to `max` warning events about one object, newest first, as "Event BackOff ×12: message" lines.
fn eventLines(b: *Builder, out: *std.ArrayList(u8), kind: []const u8, ns: []const u8, name: []const u8, max: usize) !usize {
    const list = getList(&b.warn_events, try b.skey("{s}\x00{s}\x00{s}", .{ kind, ns, name }));
    for (list[0..@min(list.len, max)]) |ei| try eventLine(b, out, &b.kube.event_items[ei]);
    return @min(list.len, max);
}

fn eventLine(b: *Builder, out: *std.ArrayList(u8), ev: *const km.Event) !void {
    if (out.items.len > 0) try out.append(b.a, '\n');
    if (ev.count > 1)
        try out.print(b.a, "Event {s} ×{d}: ", .{ ev.reason, ev.count })
    else
        try out.print(b.a, "Event {s}: ", .{ev.reason});
    try appendOneLine(b, out, ev.message);
}

/// Kubernetes messages may span lines; the detail keeps one finding per line.
fn appendOneLine(b: *Builder, out: *std.ArrayList(u8), text: []const u8) !void {
    const t = std.mem.trim(u8, text, " \t\r\n");
    for (t) |c| try out.append(b.a, if (c == '\n' or c == '\r' or c == '\t') ' ' else c);
}

fn line(b: *Builder, out: *std.ArrayList(u8), comptime f: []const u8, args: anytype) !void {
    if (out.items.len > 0) try out.append(b.a, '\n');
    try out.print(b.a, f, args);
}

/// What Kubernetes says about a pod that is not running well: its reason with the container and
/// meaning, the message, the last exit, and the latest warning events.
fn podDetail(b: *Builder, p: *const km.Pod) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (p.status_reason.len > 0) {
        const meaning = explain.reason(p.status_reason);
        if (p.status_container.len > 0)
            try line(b, &out, "{s} in container {s}", .{ p.status_reason, p.status_container })
        else
            try line(b, &out, "{s}", .{p.status_reason});
        if (meaning.len > 0) try out.print(b.a, ": {s}.", .{meaning});
    }
    if (p.status_message.len > 0) {
        try line(b, &out, "Message: ", .{});
        try appendOneLine(b, &out, p.status_message);
    }
    if (p.exit_code) |code| if (code != 0 or p.exit_reason.len > 0) {
        try line(b, &out, "Last exit: code {d}, {s}", .{ code, explain.exitCode(code) });
        if (p.exit_reason.len > 0 and !std.mem.eql(u8, p.exit_reason, "Error")) try out.print(b.a, " · {s}", .{p.exit_reason});
        if (p.exit_container.len > 0) try out.print(b.a, " · container {s}", .{p.exit_container});
    };
    if (p.exit_message.len > 0) {
        try line(b, &out, "Its last output: ", .{});
        try appendOneLine(b, &out, p.exit_message);
    }
    _ = try eventLines(b, &out, "Pod", p.namespace, p.name, 3);
    return out.items;
}

fn podOk(p: *const km.Pod) bool {
    return podSev(p) == .ok;
}

/// Maps a workload kind string to an icon `Kind` and the exact kind name to print.
fn wlKindOf(kind: []const u8) struct { k: Kind, name: []const u8 } {
    if (std.mem.eql(u8, kind, "Deployment")) return .{ .k = .deployment, .name = "" };
    if (std.mem.eql(u8, kind, "StatefulSet")) return .{ .k = .statefulset, .name = "" };
    if (std.mem.eql(u8, kind, "DaemonSet")) return .{ .k = .daemonset, .name = "" };
    return .{ .k = .deployment, .name = kind };
}

fn renderable(wl: *const km.Workload) bool {
    if (std.mem.eql(u8, wl.kind, "ReplicaSet") and wl.owner_name.len > 0) return false;
    if (std.mem.eql(u8, wl.kind, "Job") and wl.owner_name.len > 0) return false;
    return true;
}

const WlRender = struct { ns: []const u8, kind: []const u8, name: []const u8, wl: ?usize };

fn ns3key(b: *Builder, ns: []const u8, kind: []const u8, name: []const u8) ![]const u8 {
    return b.skey("{s}\x00{s}\x00{s}", .{ ns, kind, name });
}

fn imageTag(image: []const u8) []const u8 {
    if (image.len == 0) return "";
    return tail(image, ':');
}

fn normDns(b: *Builder, s: []const u8) ![]const u8 {
    var t = s;
    if (std.mem.endsWith(u8, t, ".")) t = t[0 .. t.len - 1];
    const lower = try std.ascii.allocLowerString(b.s, t);
    if (std.mem.startsWith(u8, lower, "dualstack.")) return lower["dualstack.".len..];
    return lower;
}

fn buildChain(b: *Builder) !void {
    const kube = b.kube;
    const inv = b.inv;

    // ---- Kubernetes indices -------------------------------------------------
    var pod_by_name: std.StringHashMapUnmanaged(u32) = .empty; // ns\0name -> pod index
    var label_index: MapU32 = .empty; // ns\0k\0v -> pod indices
    var pods_by_wl: MapU32 = .empty; // ns\0kind\0name -> pod indices
    var unmanaged_by_ns: MapU32 = .empty; // ns -> pod indices
    var wl_by_key: std.StringHashMapUnmanaged(u32) = .empty; // ns\0kind\0name -> workload index

    for (kube.workload_items, 0..) |*wl, wi| {
        const k = try ns3key(b, wl.namespace, wl.kind, wl.name);
        try wl_by_key.put(b.s, k, @intCast(wi));
    }

    for (kube.pod_items, 0..) |*p, pi_usize| {
        const pi: u32 = @intCast(pi_usize);
        if (!b.inScope(p.namespace)) continue;
        try pod_by_name.put(b.s, try b.skey("{s}\x00{s}", .{ p.namespace, p.name }), pi);
        for (p.labels) |lab| {
            try pushMap(b, &label_index, try b.skey("{s}\x00{s}\x00{s}", .{ p.namespace, lab.key, lab.value }), pi);
        }
        // Resolve the display workload.
        const ok = p.owner_kind;
        const on = p.owner_name;
        if (on.len == 0 or ok.len == 0 or std.mem.eql(u8, ok, "Unmanaged") or std.mem.eql(u8, ok, "Node")) {
            try pushMap(b, &unmanaged_by_ns, try b.skey("{s}", .{p.namespace}), pi);
            continue;
        }
        var rk: []const u8 = ok;
        var rn: []const u8 = on;
        if (std.mem.eql(u8, ok, "ReplicaSet")) {
            if (wl_by_key.get(try ns3key(b, p.namespace, "ReplicaSet", on))) |rsi| {
                const rs = &kube.workload_items[rsi];
                if (std.mem.eql(u8, rs.owner_kind, "Deployment") and rs.owner_name.len > 0) {
                    rk = "Deployment";
                    rn = rs.owner_name;
                }
            }
        } else if (std.mem.eql(u8, ok, "Job")) {
            if (wl_by_key.get(try ns3key(b, p.namespace, "Job", on))) |ji| {
                const jb = &kube.workload_items[ji];
                if (std.mem.eql(u8, jb.owner_kind, "CronJob") and jb.owner_name.len > 0) {
                    rk = "CronJob";
                    rn = jb.owner_name;
                }
            }
        }
        try pushMap(b, &pods_by_wl, try ns3key(b, p.namespace, rk, rn), pi);
    }

    // Workloads to render: top-level workload_items plus any pod group not covered.
    var render_seen: std.StringHashMapUnmanaged(void) = .empty;
    var render_list: std.ArrayList(WlRender) = .empty;
    for (kube.workload_items, 0..) |*wl, wi| {
        if (!b.inScope(wl.namespace)) continue;
        if (!renderable(wl)) continue;
        const k = try ns3key(b, wl.namespace, wl.kind, wl.name);
        if (render_seen.contains(k)) continue;
        try render_seen.put(b.s, k, {});
        try render_list.append(b.s, .{ .ns = wl.namespace, .kind = wl.kind, .name = wl.name, .wl = wi });
    }
    {
        var it = pods_by_wl.iterator();
        while (it.next()) |entry| {
            const k = entry.key_ptr.*;
            if (render_seen.contains(k)) continue;
            try render_seen.put(b.s, k, {});
            // The key lives in the scratch arena, which is freed when build returns: the graph
            // keeps copies.
            var parts = std.mem.splitScalar(u8, k, 0);
            const ns = try b.a.dupe(u8, parts.next() orelse "");
            const kind = try b.a.dupe(u8, parts.next() orelse "");
            const name = try b.a.dupe(u8, parts.next() orelse "");
            try render_list.append(b.s, .{ .ns = ns, .kind = kind, .name = name, .wl = null });
        }
    }

    // Service existence / selectors and endpoint slices.
    var svc_exists: std.StringHashMapUnmanaged(u32) = .empty; // ns\0name -> network index
    for (kube.network_items, 0..) |*nw, ni| {
        if (!std.mem.eql(u8, nw.kind, "Service")) continue;
        if (!b.inScope(nw.namespace)) continue;
        try svc_exists.put(b.s, try b.skey("{s}\x00{s}", .{ nw.namespace, nw.name }), @intCast(ni));
    }
    var slices_by_svc: MapU32 = .empty; // ns\0svc -> slice indices
    for (kube.endpoint_slice_items, 0..) |*es, si| {
        if (!b.inScope(es.namespace)) continue;
        try pushMap(b, &slices_by_svc, try b.skey("{s}\x00{s}", .{ es.namespace, es.service }), @intCast(si));
    }

    // Referenced services (from in-scope ingresses) make an otherwise-empty service relevant.
    var referenced: std.StringHashMapUnmanaged(void) = .empty;
    for (kube.ingress_items) |*ing| {
        if (!b.inScope(ing.namespace)) continue;
        for (ing.paths) |pth| if (pth.service.len > 0)
            try referenced.put(b.s, try b.skey("{s}\x00{s}", .{ ing.namespace, pth.service }), {});
    }

    // Attachment lookups.
    var cm_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.config_map_items, 0..) |*cm, i| try cm_by.put(b.s, try b.skey("{s}\x00{s}", .{ cm.namespace, cm.name }), @intCast(i));
    var sec_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.secret_items, 0..) |*se, i| try sec_by.put(b.s, try b.skey("{s}\x00{s}", .{ se.namespace, se.name }), @intCast(i));
    var pvc_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.storage_items, 0..) |*st, i| if (std.mem.eql(u8, st.kind, "PersistentVolumeClaim"))
        try pvc_by.put(b.s, try b.skey("{s}\x00{s}", .{ st.namespace, st.name }), @intCast(i));
    var hpa_by: std.StringHashMapUnmanaged(u32) = .empty; // ns\0Kind/name -> autoscaler idx
    for (kube.autoscaler_items, 0..) |*as, i| if (std.mem.eql(u8, as.kind, "HorizontalPodAutoscaler"))
        try hpa_by.put(b.s, try b.skey("{s}\x00{s}", .{ as.namespace, as.target }), @intCast(i));

    // Node metrics / nodes.
    var node_by_name: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.node_items, 0..) |*nd, i| try node_by_name.put(b.s, nd.name, @intCast(i));
    var node_metric_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.node_metrics, 0..) |*nm, i| try node_metric_by.put(b.s, nm.name, @intCast(i));
    var pod_metric_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (kube.pod_metrics, 0..) |*pm, i| try pod_metric_by.put(b.s, try b.skey("{s}\x00{s}", .{ pm.namespace, pm.name }), @intCast(i));
    for (kube.event_items, 0..) |*ev, i| if (std.mem.eql(u8, ev.event_type, "Warning"))
        try pushMap(b, &b.warn_events, try b.skey("{s}\x00{s}\x00{s}", .{ ev.object_kind, ev.object_namespace, ev.object_name }), @intCast(i));

    // ---- AWS indices --------------------------------------------------------
    var lb_by_arn: std.StringHashMapUnmanaged(u32) = .empty;
    for (inv.load_balancers, 0..) |*lb, i| try lb_by_arn.put(b.s, lb.arn, @intCast(i));
    var listener_by_arn: std.StringHashMapUnmanaged(u32) = .empty;
    for (inv.listeners, 0..) |*ls, i| try listener_by_arn.put(b.s, ls.arn, @intCast(i));
    var tg_by_arn: std.StringHashMapUnmanaged(u32) = .empty;
    for (inv.target_groups, 0..) |*tg, i| try tg_by_arn.put(b.s, tg.arn, @intCast(i));
    var cert_by_arn: std.StringHashMapUnmanaged(u32) = .empty;
    for (inv.certificates, 0..) |*ct, i| try cert_by_arn.put(b.s, ct.arn, @intCast(i));
    var health_by_tg: MapU32 = .empty;
    for (inv.target_health, 0..) |*th, i| try pushMap(b, &health_by_tg, th.target_group_arn, @intCast(i));
    var tgb_by_svc: MapU32 = .empty; // ns\0service -> binding indices
    for (kube.target_group_binding_items, 0..) |*tb, i| {
        if (!b.inScope(tb.namespace)) continue;
        try pushMap(b, &tgb_by_svc, try b.skey("{s}\x00{s}", .{ tb.namespace, tb.service }), @intCast(i));
    }
    var rules_by_tg: MapU32 = .empty; // tg arn -> rule indices
    for (inv.listener_rules, 0..) |*rl, i| {
        for (rl.actions) |act| {
            if (act.target_group_arn.len > 0) try pushMap(b, &rules_by_tg, act.target_group_arn, @intCast(i));
            if (act.forward) |fwd| for (fwd.target_groups) |wtg| if (wtg.arn.len > 0)
                try pushMap(b, &rules_by_tg, wtg.arn, @intCast(i));
        }
    }

    const ctx = Ctx{
        .pod_by_name = &pod_by_name,
        .label_index = &label_index,
        .pods_by_wl = &pods_by_wl,
        .unmanaged_by_ns = &unmanaged_by_ns,
        .svc_exists = &svc_exists,
        .slices_by_svc = &slices_by_svc,
        .referenced = &referenced,
        .cm_by = &cm_by,
        .sec_by = &sec_by,
        .pvc_by = &pvc_by,
        .hpa_by = &hpa_by,
        .node_by_name = &node_by_name,
        .node_metric_by = &node_metric_by,
        .pod_metric_by = &pod_metric_by,
        .lb_by_arn = &lb_by_arn,
        .listener_by_arn = &listener_by_arn,
        .tg_by_arn = &tg_by_arn,
        .cert_by_arn = &cert_by_arn,
        .health_by_tg = &health_by_tg,
        .tgb_by_svc = &tgb_by_svc,
        .rules_by_tg = &rules_by_tg,
    };

    // ---- Namespaces, sorted -------------------------------------------------
    var ns_order: std.ArrayList([]const u8) = .empty;
    for (kube.namespace_items) |*nsrc| if (b.inScope(nsrc.name)) try ns_order.append(b.s, nsrc.name);
    std.mem.sort([]const u8, ns_order.items, {}, lessStr);

    for (ns_order.items) |ns| try processNamespace(b, &ctx, ns, render_list.items);

    // ---- Ingress and the AWS edge ------------------------------------------
    for (kube.ingress_items) |*ing| {
        if (!b.inScope(ing.namespace)) continue;
        try processIngress(b, &ctx, ing);
    }
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Shared read-only lookups for one build.
const Ctx = struct {
    pod_by_name: *std.StringHashMapUnmanaged(u32),
    label_index: *MapU32,
    pods_by_wl: *MapU32,
    unmanaged_by_ns: *MapU32,
    svc_exists: *std.StringHashMapUnmanaged(u32),
    slices_by_svc: *MapU32,
    referenced: *std.StringHashMapUnmanaged(void),
    cm_by: *std.StringHashMapUnmanaged(u32),
    sec_by: *std.StringHashMapUnmanaged(u32),
    pvc_by: *std.StringHashMapUnmanaged(u32),
    hpa_by: *std.StringHashMapUnmanaged(u32),
    node_by_name: *std.StringHashMapUnmanaged(u32),
    node_metric_by: *std.StringHashMapUnmanaged(u32),
    pod_metric_by: *std.StringHashMapUnmanaged(u32),
    lb_by_arn: *std.StringHashMapUnmanaged(u32),
    listener_by_arn: *std.StringHashMapUnmanaged(u32),
    tg_by_arn: *std.StringHashMapUnmanaged(u32),
    cert_by_arn: *std.StringHashMapUnmanaged(u32),
    health_by_tg: *MapU32,
    tgb_by_svc: *MapU32,
    rules_by_tg: *MapU32,
};

const WlSortCtx = struct {
    list: []const WlRender,
    fn lt(c: WlSortCtx, x: u32, y: u32) bool {
        return std.mem.lessThan(u8, c.list[x].name, c.list[y].name);
    }
};
const PodSortCtx = struct {
    pods: []const km.Pod,
    fn lt(c: PodSortCtx, x: u32, y: u32) bool {
        return std.mem.lessThan(u8, c.pods[x].name, c.pods[y].name);
    }
};

fn processNamespace(b: *Builder, ctx: *const Ctx, ns: []const u8, render_list: []const WlRender) !void {
    const kube = b.kube;
    const ctxt = kube.current_context;

    const ns_id = try b.fmt("ns:{s}", .{ns});
    const ns_idx = try b.add(.{
        .id = ns_id,
        .kind = .namespace,
        .stage = .ns,
        .lane = .main,
        .col = 0,
        .title = ns,
        .sub = "",
        .tag = ctxt,
        .namespace = ns,
        .scope = true,
    }, "");

    // Collect render entries for this namespace, sorted by name.
    var wl_ids: std.ArrayList(u32) = .empty;
    for (render_list, 0..) |wr, i| if (std.mem.eql(u8, wr.ns, ns)) try wl_ids.append(b.s, @intCast(i));
    std.mem.sort(u32, wl_ids.items, WlSortCtx{ .list = render_list }, WlSortCtx.lt);

    var ns_sev: Sev = .ok;
    var pod_count: usize = 0;
    var bad_count: usize = 0;
    var wl_count: usize = 0;

    for (wl_ids.items) |ri| {
        const wr = render_list[ri];
        wl_count += 1;
        const kinfo = wlKindOf(wr.kind);
        const wl_id = try b.fmt("wl:{s}/{s}", .{ ns, wr.name });
        const image: []const u8 = if (wr.wl) |wi| kube.workload_items[wi].image else "";
        const strategy: []const u8 = if (wr.wl) |wi| kube.workload_items[wi].strategy else "";
        const desired: i64 = if (wr.wl) |wi| kube.workload_items[wi].desired else 0;

        const wl_idx = try b.add(.{
            .id = wl_id,
            .kind = kinfo.k,
            .stage = .wl,
            .lane = .main,
            .col = 1,
            .title = wr.name,
            .sub = "",
            .tag = ns,
            .namespace = ns,
            .kind_name = kinfo.name,
        }, "");
        try b.link(ns_idx, wl_idx, try b.fmt("namespace {s} contains {s}/{s}", .{ ns, wr.kind, wr.name }), .to);

        // Pods of this workload.
        const pod_key = try ns3key(b, ns, wr.kind, wr.name);
        const pods = try b.s.dupe(u32, getList(ctx.pods_by_wl, pod_key));
        std.mem.sort(u32, pods, PodSortCtx{ .pods = kube.pod_items }, PodSortCtx.lt);
        var ready_pods: i64 = 0;
        var first_pod_idx: ?u32 = null;
        const fails_before = b.pod_fail.items.len;
        for (pods) |pi| {
            const p = &kube.pod_items[pi];
            const pidx = try renderPod(b, ctx, p, wl_id);
            if (first_pod_idx == null) first_pod_idx = pidx;
            try b.link(wl_idx, pidx, try b.fmt("ownerReference {s}/{s}", .{ wr.kind, wr.name }), .to);
            const ps = podSev(p);
            if (ps == .ok) ready_pods += 1 else bad_count += 1;
            ns_sev = ns_sev.worst(ps);
            pod_count += 1;
            try maybeFail(b, ctx, p, wl_idx, pidx);
        }

        // Workload state.
        const wl_sev: Sev = if (desired <= 0) .ok else if (ready_pods >= desired) .ok else if (ready_pods == 0) .crit else .warn;
        b.nodes.items[wl_idx].sev = wl_sev;
        if (wl_sev == .crit and b.pod_fail.items.len == fails_before)
            try b.wl_down.append(b.a, .{ .wl_idx = wl_idx, .ns = ns, .kind = wr.kind, .name = wr.name, .desired = desired, .pods = pods.len });
        if (pods.len == 0 and desired > 0)
            b.nodes.items[wl_idx].end = try b.fmt("It wants {d} pods but none exist. The warning events of the {s} and its ReplicaSets say why they were not created.", .{ desired, wr.kind });
        b.nodes.items[wl_idx].sub = try b.fmt("{d}/{d} ready · {s}", .{ ready_pods, desired, imageTag(image) });
        b.nodes.items[wl_idx].facts = try b.mkFacts(&.{
            .{ .k = "Image", .v = if (image.len > 0) image else "—" },
            .{ .k = "Replicas", .v = try b.fmt("{d}/{d} ready", .{ ready_pods, desired }) },
            .{ .k = "Strategy", .v = if (strategy.len > 0) strategy else "—" },
        });
        b.nodes.items[wl_idx].cmds = try b.mkCmds(&.{
            try b.fmt("kubectl -n {s} rollout status {s}/{s}", .{ ns, asciiLower(b, wr.kind), wr.name }),
            try b.fmt("kubectl -n {s} get {s} {s} -o yaml", .{ ns, asciiLower(b, wr.kind), wr.name }),
        });

        // HPA attachment.
        const hpa_target = try b.skey("{s}\x00{s}/{s}", .{ ns, wr.kind, wr.name });
        if (ctx.hpa_by.get(hpa_target)) |hi| try renderHpa(b, &kube.autoscaler_items[hi], ns, wr.name, wl_idx);

        // ConfigMap / Secret / PVC attachments (union over pods).
        try renderAttachments(b, ctx, ns, wr, wl_idx, first_pod_idx, pods);
    }

    // Unmanaged pods link straight from the namespace.
    const um = try b.s.dupe(u32, getList(ctx.unmanaged_by_ns, try b.skey("{s}", .{ns})));
    std.mem.sort(u32, um, PodSortCtx{ .pods = kube.pod_items }, PodSortCtx.lt);
    for (um) |pi| {
        const p = &kube.pod_items[pi];
        const pidx = try renderPod(b, ctx, p, try b.fmt("ns:{s}#pods", .{ns}));
        try b.link(ns_idx, pidx, try b.fmt("namespace {s} contains pod {s} (no controller)", .{ ns, p.name }), .to);
        const ps = podSev(p);
        if (ps != .ok) bad_count += 1;
        ns_sev = ns_sev.worst(ps);
        pod_count += 1;
        try maybeFail(b, ctx, p, ns_idx, pidx);
    }

    // Services of this namespace.
    try renderServices(b, ctx, ns);

    // Patch namespace summary.
    b.nodes.items[ns_idx].sev = ns_sev;
    b.nodes.items[ns_idx].sub = if (bad_count > 0)
        try b.fmt("{d} workloads · {d} pods · {d} down", .{ wl_count, pod_count, bad_count })
    else
        try b.fmt("{d} workloads · {d} pods", .{ wl_count, pod_count });
    b.nodes.items[ns_idx].facts = try b.mkFacts(&.{
        .{ .k = "Cluster", .v = ctxt },
        .{ .k = "Workloads", .v = try b.fmt("{d}", .{wl_count}) },
        .{ .k = "Pods", .v = try b.fmt("{d}", .{pod_count}) },
    });
    b.nodes.items[ns_idx].cmds = try b.mkCmds(&.{
        try b.fmt("kubectl get all -n {s}", .{ns}),
        try b.fmt("kubectl get events -n {s} --sort-by=.lastTimestamp", .{ns}),
    });
}

fn asciiLower(b: *Builder, s: []const u8) []const u8 {
    return std.ascii.allocLowerString(b.a, s) catch s;
}

fn renderPod(b: *Builder, ctx: *const Ctx, p: *const km.Pod, grp: []const u8) !u32 {
    const id = try b.fmt("pod:{s}/{s}", .{ p.namespace, p.name });
    if (b.index.get(id)) |i| return i;
    const sev = podSev(p);
    var sub: []const u8 = undefined;
    const mk = ctx.pod_metric_by.get(try b.skey("{s}\x00{s}", .{ p.namespace, p.name }));
    if (sev == .ok) {
        if (mk) |mi| {
            const m = &b.kube.pod_metrics[mi];
            sub = try b.fmt("{s} · {d:.0}m · {d:.0}Mi", .{ p.phase, m.cpu_millicores, m.memory_bytes / 1048576.0 });
        } else sub = try b.fmt("{s}", .{p.phase});
    } else {
        const reason = if (p.status_reason.len > 0) p.status_reason else p.phase;
        if (p.exit_code) |code| if (code != 0) {
            sub = if (p.oom_killed and !std.mem.eql(u8, reason, "OOMKilled"))
                try b.fmt("{s} · OOMKilled · exit {d}", .{ reason, code })
            else
                try b.fmt("{s} · exit {d}", .{ reason, code });
        } else {
            sub = try b.fmt("{s}", .{reason});
        } else if (p.last_termination_reason.len > 0 and !std.mem.eql(u8, p.last_termination_reason, reason))
            sub = try b.fmt("{s} · {s}", .{ reason, p.last_termination_reason })
        else
            sub = try b.fmt("{s}", .{reason});
    }
    var facts: std.ArrayList(Fact) = .empty;
    try facts.appendSlice(b.a, &.{
        .{ .k = "Phase", .v = p.phase },
        .{ .k = "Restarts", .v = try b.fmt("{d}", .{p.restarts}) },
    });
    if (p.status_reason.len > 0) try facts.append(b.a, .{ .k = "Reason", .v = p.status_reason });
    if (p.status_container.len > 0) try facts.append(b.a, .{ .k = "Container", .v = p.status_container });
    if (p.exit_code) |code| if (code != 0) try facts.append(b.a, .{ .k = "Exit code", .v = try b.fmt("{d} · {s}", .{ code, explain.exitCode(code) }) });
    try facts.appendSlice(b.a, &.{
        .{ .k = "Node", .v = p.node_name },
        .{ .k = "Owner", .v = try b.fmt("{s}/{s}", .{ p.owner_kind, p.owner_name }) },
    });
    const idx = try b.add(.{
        .id = id,
        .kind = .pod,
        .stage = .pod,
        .lane = .main,
        .col = 2,
        .title = p.name,
        .sub = sub,
        .tag = p.namespace,
        .namespace = p.namespace,
        .sev = sev,
        .facts = facts.items,
        .detail = if (sev == .ok) "" else try podDetail(b, p),
        .cmds = try b.mkCmds(&.{
            try b.fmt("kubectl -n {s} logs {s}{s} --tail=200", .{ p.namespace, p.name, if (p.restarts > 0) " --previous" else "" }),
            try b.fmt("kubectl -n {s} describe pod {s}", .{ p.namespace, p.name }),
        }),
    }, grp);

    // pod -> node (placement lane).
    if (p.node_name.len > 0) {
        if (try nodeOf(b, ctx, p.node_name)) |nidx|
            try b.link(idx, nidx, try b.fmt("spec.nodeName = {s}", .{p.node_name}), .to);
    }
    return idx;
}

fn maybeFail(b: *Builder, ctx: *const Ctx, p: *const km.Pod, wl_idx: u32, pod_idx: u32) !void {
    const sev = podSev(p);
    if (sev == .warn and std.mem.eql(u8, p.phase, "Pending")) {
        // Starting up is normal; waiting with a reason or a warning event is not.
        const starting = p.status_reason.len == 0 or std.mem.eql(u8, p.status_reason, "ContainerCreating") or std.mem.eql(u8, p.status_reason, "PodInitializing");
        const warned = getList(&b.warn_events, try b.skey("Pod\x00{s}\x00{s}", .{ p.namespace, p.name })).len > 0;
        if (starting and !warned) return;
        try b.pod_fail.append(b.a, .{
            .wl_idx = wl_idx,
            .pod_idx = pod_idx,
            .pod_name = p.name,
            .ns = p.namespace,
            .wl_name = b.nodes.items[wl_idx].title,
            .reason = if (p.status_reason.len > 0) p.status_reason else "Pending",
            .oom = false,
            .node_name = p.node_name,
            .node_hot = null,
            .pending = true,
        });
        return;
    }
    if (sev != .crit) return;
    const reason = if (p.status_reason.len > 0) p.status_reason else if (std.mem.eql(u8, p.phase, "Failed")) "Failed" else if (p.oom_killed) "OOMKilled" else "Failing";
    var node_hot: ?f64 = null;
    if (p.node_name.len > 0) if (ctx.node_metric_by.get(p.node_name)) |mi| {
        const nm = &b.kube.node_metrics[mi];
        if (nm.memory_percent >= 75) node_hot = nm.memory_percent;
    };
    try b.pod_fail.append(b.a, .{
        .wl_idx = wl_idx,
        .pod_idx = pod_idx,
        .pod_name = p.name,
        .ns = p.namespace,
        .wl_name = b.nodes.items[wl_idx].title,
        .reason = reason,
        .oom = p.oom_killed,
        .node_name = p.node_name,
        .node_hot = node_hot,
    });
}

fn renderHpa(b: *Builder, as: *const km.Autoscaler, ns: []const u8, wl_name: []const u8, wl_idx: u32) !void {
    const cur: i64 = if (as.current_replicas > 0) as.current_replicas else std.fmt.parseInt(i64, as.current, 10) catch 0;
    const cur_pct = as.current_percent orelse 0;
    const tgt_pct = as.target_percent orelse 0;
    const pinned = cur >= as.max_replicas and as.max_replicas > 0 and cur_pct > tgt_pct;
    const sev: Sev = if (pinned) .warn else .ok;
    const id = try b.fmt("hpa:{s}/{s}", .{ ns, as.name });
    const idx = try b.add(.{
        .id = id,
        .kind = .hpa,
        .stage = .none,
        .lane = .cfg,
        .col = 1,
        .title = wl_name,
        .sub = try b.fmt("{d}/{d} replicas · {s} {d:.0}%", .{ cur, as.max_replicas, as.metric, cur_pct }),
        .tag = ns,
        .namespace = ns,
        .sev = sev,
        .facts = try b.mkFacts(&.{
            .{ .k = "Target", .v = as.target },
            .{ .k = "Replicas", .v = try b.fmt("{d} (min {d}, max {d})", .{ cur, as.min_replicas, as.max_replicas }) },
            .{ .k = "Metric", .v = try b.fmt("{s} {d:.0}% / target {d:.0}%", .{ as.metric, cur_pct, tgt_pct }) },
            .{ .k = "State", .v = if (pinned) "Pinned at max replicas" else "Scaling normally" },
        }),
        .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe hpa {s}", .{ ns, as.name })}),
    }, "");
    try b.link(idx, wl_idx, try b.fmt("scaleTargetRef {s}", .{as.target}), .from);
}

fn renderAttachments(b: *Builder, ctx: *const Ctx, ns: []const u8, wr: WlRender, wl_idx: u32, first_pod: ?u32, pods: []const u32) !void {
    var cm_seen: std.StringHashMapUnmanaged(void) = .empty;
    var sec_seen: std.StringHashMapUnmanaged(void) = .empty;
    var pvc_seen: std.StringHashMapUnmanaged(void) = .empty;
    const kube = b.kube;
    for (pods) |pi| {
        const p = &kube.pod_items[pi];
        for (p.config_refs) |name| {
            if (cm_seen.contains(name)) continue;
            try cm_seen.put(b.s, name, {});
            const keys: usize = if (ctx.cm_by.get(try b.skey("{s}\x00{s}", .{ ns, name }))) |ci| kube.config_map_items[ci].key_count else 0;
            const idx = try b.add(.{
                .id = try b.fmt("cm:{s}/{s}", .{ ns, name }),
                .kind = .configmap,
                .stage = .none,
                .lane = .cfg,
                .col = 2,
                .title = name,
                .sub = try b.fmt("{d} keys", .{keys}),
                .tag = ns,
                .namespace = ns,
                .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} get configmap {s} -o yaml", .{ ns, name })}),
            }, "");
            try b.link(wl_idx, idx, try b.fmt("pod template references configMap/{s}", .{name}), .to);
        }
        for (p.secret_refs) |name| {
            if (sec_seen.contains(name)) continue;
            try sec_seen.put(b.s, name, {});
            var stype: []const u8 = "Opaque";
            var keys: usize = 0;
            if (ctx.sec_by.get(try b.skey("{s}\x00{s}", .{ ns, name }))) |si| {
                stype = kube.secret_items[si].secret_type;
                keys = kube.secret_items[si].key_count;
            }
            const idx = try b.add(.{
                .id = try b.fmt("secret:{s}/{s}", .{ ns, name }),
                .kind = .secret,
                .stage = .none,
                .lane = .cfg,
                .col = 2,
                .title = name,
                .sub = try b.fmt("{s} · {d} keys · values not read", .{ stype, keys }),
                .tag = ns,
                .namespace = ns,
                .facts = try b.mkFacts(&.{
                    .{ .k = "Type", .v = stype },
                    .{ .k = "Keys", .v = try b.fmt("{d} (names only)", .{keys}) },
                    .{ .k = "Values", .v = "never read or shown" },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} get secret {s} -o jsonpath='{{.metadata}}'", .{ ns, name })}),
            }, "");
            try b.link(wl_idx, idx, try b.fmt("pod template references secret/{s} · metadata only", .{name}), .to);
        }
        for (p.claim_refs) |name| {
            if (pvc_seen.contains(name)) continue;
            try pvc_seen.put(b.s, name, {});
            var size: []const u8 = "—";
            var cls: []const u8 = "—";
            var status: []const u8 = "Bound";
            if (ctx.pvc_by.get(try b.skey("{s}\x00{s}", .{ ns, name }))) |xi| {
                size = kube.storage_items[xi].capacity;
                cls = kube.storage_items[xi].storage_class;
                status = kube.storage_items[xi].status;
            }
            const sev: Sev = if (std.mem.eql(u8, status, "Bound")) .ok else .warn;
            const idx = try b.add(.{
                .id = try b.fmt("pvc:{s}/{s}", .{ ns, name }),
                .kind = .pvc,
                .stage = .none,
                .lane = .cfg,
                .col = 3,
                .title = name,
                .sub = try b.fmt("{s} · {s} · {s}", .{ size, cls, status }),
                .tag = ns,
                .namespace = ns,
                .sev = sev,
                .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe pvc {s}", .{ ns, name })}),
            }, "");
            const from = first_pod orelse wl_idx;
            try b.link(from, idx, try b.fmt("volumes[].persistentVolumeClaim {s}", .{name}), .to);
        }
    }
    _ = wr;
}

fn renderServices(b: *Builder, ctx: *const Ctx, ns: []const u8) !void {
    const kube = b.kube;
    for (kube.network_items) |*nw| {
        if (!std.mem.eql(u8, nw.kind, "Service")) continue;
        if (!std.mem.eql(u8, nw.namespace, ns)) continue;

        const slice_key = try b.skey("{s}\x00{s}", .{ ns, nw.name });
        const slices = getList(ctx.slices_by_svc, slice_key);
        const has_slices = slices.len > 0;
        const is_referenced = ctx.referenced.contains(slice_key);

        // Members: endpoint slices first, else indexed selector match.
        const Member = struct { pod: u32, ready: bool };
        var members: std.ArrayList(Member) = .empty;
        var eps_ready: usize = 0;
        var eps_total: usize = 0;
        var member_seen: std.StringHashMapUnmanaged(void) = .empty;
        if (has_slices) {
            for (slices) |si| {
                const es = &kube.endpoint_slice_items[si];
                eps_ready += es.ready;
                eps_total += es.total;
                for (es.pods, 0..) |pname, k| {
                    const ready = if (k < es.pods_ready.len) es.pods_ready[k] else true;
                    if (member_seen.contains(pname)) continue;
                    try member_seen.put(b.s, pname, {});
                    if (ctx.pod_by_name.get(try b.skey("{s}\x00{s}", .{ ns, pname }))) |pi|
                        try members.append(b.s, .{ .pod = pi, .ready = ready });
                }
            }
        } else if (nw.selectors.len > 0) {
            const first = nw.selectors[0];
            const cands = getList(ctx.label_index, try b.skey("{s}\x00{s}\x00{s}", .{ ns, first.key, first.value }));
            cand: for (cands) |pi| {
                const p = &kube.pod_items[pi];
                for (nw.selectors) |sel| {
                    var found = false;
                    for (p.labels) |lab| if (std.mem.eql(u8, lab.key, sel.key) and std.mem.eql(u8, lab.value, sel.value)) {
                        found = true;
                        break;
                    };
                    if (!found) continue :cand;
                }
                try members.append(b.s, .{ .pod = pi, .ready = podOk(p) });
            }
        }

        if (!(members.items.len > 0 or has_slices or is_referenced)) continue;

        const ready: usize = if (has_slices) eps_ready else blk: {
            var r: usize = 0;
            for (members.items) |m| if (m.ready) {
                r += 1;
            };
            break :blk r;
        };
        const total: usize = if (has_slices) eps_total else members.items.len;
        const svc_sev: Sev = if (total == 0) .ok else if (ready >= total) .ok else if (ready == 0) .crit else .warn;

        const svc_id = try b.fmt("svc:{s}/{s}", .{ ns, nw.name });
        const svc_idx = try b.add(.{
            .id = svc_id,
            .kind = .service,
            .stage = .svc,
            .lane = .main,
            .col = 3,
            .title = nw.name,
            .sub = try b.fmt("{s} · {d}/{d} ready", .{ nw.exposure, ready, total }),
            .tag = ns,
            .namespace = ns,
            .sev = svc_sev,
            .facts = try b.mkFacts(&.{
                .{ .k = "Type", .v = nw.exposure },
                .{ .k = "Cluster IP", .v = nw.endpoint },
                .{ .k = "Endpoints", .v = try b.fmt("{d}/{d} ready", .{ ready, total }) },
            }),
            .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe svc {s}", .{ ns, nw.name })}),
        }, "");

        for (members.items) |m| {
            const p = &kube.pod_items[m.pod];
            const pid = try b.fmt("pod:{s}/{s}", .{ ns, p.name });
            if (b.index.get(pid)) |pidx| {
                const ev = if (has_slices)
                    try b.fmt("EndpointSlice for {s} lists {s}{s}", .{ nw.name, p.name, if (m.ready) "" else " · endpoint NotReady" })
                else
                    try b.fmt("selector {s}={s} matches {s}{s}", .{ nw.selectors[0].key, nw.selectors[0].value, p.name, if (m.ready) "" else " · endpoint NotReady" });
                try b.link(pidx, svc_idx, ev, .from);
            }
        }

        if (has_slices) {
            const eps_idx = try b.add(.{
                .id = try b.fmt("eps:{s}/{s}", .{ ns, nw.name }),
                .kind = .endpointslice,
                .stage = .eps,
                .lane = .main,
                .col = 4,
                .title = nw.name,
                .sub = try b.fmt("{d}/{d} ready", .{ eps_ready, eps_total }),
                .tag = ns,
                .namespace = ns,
                .sev = svc_sev,
                .facts = try b.mkFacts(&.{
                    .{ .k = "Service", .v = nw.name },
                    .{ .k = "Ready", .v = try b.fmt("{d}/{d}", .{ eps_ready, eps_total }) },
                    .{ .k = "Address type", .v = "IPv4" },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} get endpointslices -l kubernetes.io/service-name={s} -o wide", .{ ns, nw.name })}),
            }, "");
            try b.link(svc_idx, eps_idx, try b.fmt("label kubernetes.io/service-name={s}", .{nw.name}), .worst);
        }
    }
}

fn processIngress(b: *Builder, ctx: *const Ctx, ing: *const km.Ingress) !void {
    const ns = ing.namespace;
    var missing = false;
    for (ing.paths) |pth| {
        if (pth.service.len == 0) continue;
        if (!ctx.svc_exists.contains(try b.skey("{s}\x00{s}", .{ ns, pth.service }))) missing = true;
    }
    const host = if (ing.paths.len > 0) ing.paths[0].host else "";
    const ing_idx = try b.add(.{
        .id = try b.fmt("ing:{s}/{s}", .{ ns, ing.name }),
        .kind = .ingress,
        .stage = .ing,
        .lane = .main,
        .col = 5,
        .title = ing.name,
        .sub = try b.fmt("{s} · {d} path{s}", .{ host, ing.paths.len, if (ing.paths.len == 1) "" else "s" }),
        .tag = ns,
        .namespace = ns,
        .sev = if (missing) .warn else .ok,
        .facts = try b.mkFacts(&.{
            .{ .k = "Class", .v = if (ing.class.len > 0) ing.class else "—" },
            .{ .k = "Host", .v = if (host.len > 0) host else "—" },
            .{ .k = "Load balancer", .v = if (ing.load_balancer_hostname.len > 0) ing.load_balancer_hostname else "—" },
        }),
        .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe ingress {s}", .{ ns, ing.name })}),
    }, "");

    var linked = false;
    var why_not: []const u8 = "";
    for (ing.paths) |pth| {
        if (pth.service.len == 0) continue;
        const exists = ctx.svc_exists.contains(try b.skey("{s}\x00{s}", .{ ns, pth.service }));
        if (exists) {
            const eps_id = try b.fmt("eps:{s}/{s}", .{ ns, pth.service });
            const svc_id = try b.fmt("svc:{s}/{s}", .{ ns, pth.service });
            const src = b.index.get(eps_id) orelse b.index.get(svc_id);
            if (src) |s|
                try b.link(s, ing_idx, try b.fmt("backend {s}:{s} serves {s}", .{ pth.service, pth.port, pth.path }), .from);
        } else {
            const ph_idx = try b.add(.{
                .id = try b.fmt("svc:{s}/{s}", .{ ns, pth.service }),
                .kind = .service,
                .stage = .svc,
                .lane = .main,
                .col = 3,
                .title = pth.service,
                .sub = "not found · no endpoints",
                .tag = ns,
                .namespace = ns,
                .sev = .unk,
                .unresolved = true,
                .facts = try b.mkFacts(&.{
                    .{ .k = "Lookup", .v = try b.fmt("svc/{s} in {s}", .{ pth.service, ns }) },
                    .{ .k = "Result", .v = "NotFound" },
                    .{ .k = "Referenced by", .v = try b.fmt("ingress {s} {s}", .{ ing.name, pth.path }) },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} get svc {s}", .{ ns, pth.service })}),
            }, "");
            try b.link(ph_idx, ing_idx, try b.fmt("backend {s}:{s} for {s}. The service does not exist, so there is no endpoint evidence.", .{ pth.service, pth.port, pth.path }), .unk);
        }

        if (try processTargetGroup(b, ctx, ing, pth, ing_idx)) |why| {
            if (why_not.len == 0) why_not = why;
        } else linked = true;
    }
    if (!linked) b.nodes.items[ing_idx].end = if (why_not.len > 0) why_not else "This Ingress has no path with a backend Service, so there is nothing to follow to AWS.";
}

/// Links the target group behind one Ingress path, or says why it cannot.
fn processTargetGroup(b: *Builder, ctx: *const Ctx, ing: *const km.Ingress, pth: km.IngressPath, ing_idx: u32) !?[]const u8 {
    const ns = ing.namespace;
    const lb_note: []const u8 = if (ing.load_balancer_hostname.len > 0) try b.fmt(" The Ingress reports load balancer {s}.", .{ing.load_balancer_hostname}) else "";
    if (b.inv.load_balancers.len == 0 and b.inv.target_groups.len == 0)
        return try b.fmt("AWS data is not loaded (no AWS profile, or the AWS load failed), so the chain cannot follow this Ingress to its target group and load balancer.{s}", .{lb_note});
    const bindings = getList(ctx.tgb_by_svc, try b.skey("{s}\x00{s}", .{ ns, pth.service }));
    if (bindings.len == 0) {
        if (b.kube.target_group_binding_items.len == 0)
            return try b.fmt("The cluster has no TargetGroupBindings. Kuberdev follows an Ingress to AWS through the ones the AWS Load Balancer Controller creates; with another ingress controller there is no such evidence.{s}", .{lb_note});
        return try b.fmt("No TargetGroupBinding names Service {s} in {s}, so its AWS target group is unknown.{s}", .{ pth.service, ns, lb_note });
    }
    var why: ?[]const u8 = null;
    var linked = false;
    for (bindings) |bi| {
        const tb = &b.kube.target_group_binding_items[bi];
        const port_ok = pth.port.len == 0 or tb.service_port.len == 0 or std.mem.eql(u8, tb.service_port, pth.port);
        if (!port_ok) {
            if (why == null) why = try b.fmt("TargetGroupBinding {s} is for port {s} of Service {s}; this path uses port {s}.", .{ tb.name, tb.service_port, pth.service, pth.port });
            continue;
        }
        const tgi = ctx.tg_by_arn.get(tb.target_group_arn) orelse {
            if (why == null) why = try b.fmt("Target group {s} (from TargetGroupBinding {s}) is not in the AWS data: it may be in another account or region than the loaded profile.", .{ tail(tb.target_group_arn, ':'), tb.name });
            continue;
        };
        linked = true;
        const tg = &b.inv.target_groups[tgi];
        const tg_name = if (tg.name.len > 0) tg.name else tail(tg.arn, '/');

        // Target health.
        const hlist = getList(ctx.health_by_tg, tg.arn);
        var healthy: usize = 0;
        var total: usize = 0;
        var detail: std.ArrayList(u8) = .empty;
        var listed: usize = 0;
        for (hlist) |hi| {
            const th = &b.inv.target_health[hi];
            total += 1;
            if (std.ascii.eqlIgnoreCase(th.state, "healthy")) {
                healthy += 1;
                continue;
            }
            if (listed == 6) continue;
            listed += 1;
            if (th.target_port) |port|
                try line(b, &detail, "Target {s}:{d} {s}", .{ th.target_id, port, th.state })
            else
                try line(b, &detail, "Target {s} {s}", .{ th.target_id, th.state });
            if (th.reason.len > 0) try detail.print(b.a, " · {s}", .{th.reason});
            if (th.description.len > 0) {
                try detail.appendSlice(b.a, ": ");
                try appendOneLine(b, &detail, th.description);
            }
        }
        if (total == 0) try line(b, &detail, "No targets are registered. The AWS Load Balancer Controller registers the Service's ready pods; check that it runs and that the Service has ready endpoints.", .{});
        if (total - healthy > listed) try line(b, &detail, "…and {d} more unhealthy targets.", .{total - healthy - listed});
        const tg_sev: Sev = if (total == 0) .warn else if (healthy == total) .ok else if (healthy == 0) .crit else .warn;

        const port_num: u16 = tg.port orelse 0;
        const tg_idx = try b.add(.{
            .id = try b.fmt("tg:{s}", .{tg_name}),
            .kind = .target_group,
            .stage = .tg,
            .lane = .main,
            .col = 6,
            .title = tg_name,
            .sub = try b.fmt("{d}/{d} healthy · {s}:{d}", .{ healthy, total, tg.target_type, port_num }),
            .detail = detail.items,
            .tag = "aws",
            .aws = true,
            .sev = tg_sev,
            .facts = try b.mkFacts(&.{
                .{ .k = "Target type", .v = tg.target_type },
                .{ .k = "Port", .v = try b.fmt("{d}", .{port_num}) },
                .{ .k = "Healthy", .v = try b.fmt("{d}/{d}", .{ healthy, total }) },
                .{ .k = "Binding", .v = try b.fmt("TargetGroupBinding {s}", .{tb.name}) },
            }),
            .cmds = try b.mkCmds(&.{
                try b.fmt("aws elbv2 describe-target-health --target-group-arn {s}", .{tg.arn}),
                try b.fmt("kubectl -n {s} get targetgroupbinding {s} -o yaml", .{ ns, tb.name }),
            }),
        }, "");
        try b.link(ing_idx, tg_idx, try b.fmt("TargetGroupBinding {s} registers endpoint IPs (target-type {s})", .{ tb.name, tg.target_type }), .worst);

        // Listener rule forwarding to this TG.
        const rules = getList(ctx.rules_by_tg, tg.arn);
        const best = chooseRule(b, ctx, rules, ing.paths.len > 0, pth);
        if (best) |ri| {
            const rl = &b.inv.listener_rules[ri];
            const listener_arn = listenerArnOfRule(b, rl.arn) catch null;
            var proto: []const u8 = "HTTPS";
            var lport: u16 = 443;
            var lb_arn: []const u8 = "";
            if (listener_arn) |la| if (ctx.listener_by_arn.get(la)) |li| {
                const ls = &b.inv.listeners[li];
                if (ls.protocol.len > 0) proto = ls.protocol;
                lport = ls.port orelse lport;
                lb_arn = ls.load_balancer_arn;
            };
            const path_cond = firstPathPattern(rl);
            const title = if (path_cond.len > 0)
                try b.fmt("{s}:{d} {s}", .{ proto, lport, path_cond })
            else
                try b.fmt("{s}:{d}", .{ proto, lport });
            const rule_idx = try b.add(.{
                .id = try b.fmt("rule:{s}/{s}{s}", .{ ns, ing.name, pth.path }),
                .kind = .listener_rule,
                .stage = .rule,
                .lane = .main,
                .col = 7,
                .title = title,
                .sub = try b.fmt("priority {s} · {s}", .{ rl.priority, firstHost(rl) }),
                .tag = "aws",
                .aws = true,
                .facts = try b.mkFacts(&.{
                    .{ .k = "Listener", .v = try b.fmt("{s}:{d}", .{ proto, lport }) },
                    .{ .k = "Action", .v = try b.fmt("forward → {s}", .{tg_name}) },
                    .{ .k = "Priority", .v = rl.priority },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("aws elbv2 describe-rules --rule-arns {s}", .{rl.arn})}),
            }, "");
            try b.link(tg_idx, rule_idx, try b.fmt("rule priority {s} forwards to {s}", .{ rl.priority, tg_name }), .from);
            if (lb_arn.len > 0) if (ctx.lb_by_arn.get(lb_arn)) |lbi| {
                const alb_idx = try albOf(b, ctx, &b.inv.load_balancers[lbi]);
                try b.link(rule_idx, alb_idx, try b.fmt("rule belongs to the {s}:{d} listener of {s}", .{ proto, lport, b.inv.load_balancers[lbi].name }), .from);
            };
        } else if (tg.load_balancer_arns.len > 0) {
            if (ctx.lb_by_arn.get(tg.load_balancer_arns[0])) |lbi| {
                const alb_idx = try albOf(b, ctx, &b.inv.load_balancers[lbi]);
                try b.link(tg_idx, alb_idx, try b.fmt("target group attached to {s}", .{b.inv.load_balancers[lbi].name}), .worst);
            }
        }
    }
    return if (linked) null else why;
}

fn chooseRule(b: *Builder, ctx: *const Ctx, rules: []const u32, have_path: bool, pth: km.IngressPath) ?u32 {
    _ = ctx;
    if (rules.len == 0) return null;
    var best: ?u32 = null;
    var best_score: i32 = -1;
    for (rules) |ri| {
        const rl = &b.inv.listener_rules[ri];
        var score: i32 = 0;
        if (have_path) for (rl.conditions) |c| {
            for (c.path_patterns) |pp| if (std.mem.eql(u8, pp, pth.path)) {
                score += 2;
            };
            for (c.host_header_values) |hh| if (std.mem.eql(u8, hh, pth.host)) {
                score += 1;
            };
        };
        if (score > best_score) {
            best_score = score;
            best = ri;
        }
    }
    return best;
}

fn firstPathPattern(rl: *const am.ListenerRule) []const u8 {
    for (rl.conditions) |c| {
        if (c.path_patterns.len > 0) return c.path_patterns[0];
        for (c.values) |v| if (std.mem.startsWith(u8, c.field, "path")) return v;
    }
    return "";
}

fn firstHost(rl: *const am.ListenerRule) []const u8 {
    for (rl.conditions) |c| {
        if (c.host_header_values.len > 0) return c.host_header_values[0];
    }
    return "";
}

fn listenerArnOfRule(b: *Builder, rule_arn: []const u8) !?[]const u8 {
    const marker = ":listener-rule/";
    const pos = std.mem.indexOf(u8, rule_arn, marker) orelse return null;
    const rest = rule_arn[pos + marker.len ..];
    const last = std.mem.lastIndexOfScalar(u8, rest, '/') orelse return null;
    return try b.skey("{s}:listener/{s}", .{ rule_arn[0..pos], rest[0..last] });
}

fn albOf(b: *Builder, ctx: *const Ctx, lb: *const am.LoadBalancer) !u32 {
    const id = try b.fmt("alb:{s}", .{lb.name});
    if (b.index.get(id)) |i| return i;
    const idx = try b.add(.{
        .id = id,
        .kind = .alb,
        .stage = .alb,
        .lane = .main,
        .col = 8,
        .title = lb.name,
        .sub = try b.fmt("{s} · {s}", .{ lb.scheme, lb.load_balancer_type }),
        .tag = "aws",
        .aws = true,
        .facts = try b.mkFacts(&.{
            .{ .k = "Scheme", .v = lb.scheme },
            .{ .k = "DNS", .v = lb.dns_name },
            .{ .k = "VPC", .v = lb.vpc_id },
        }),
        .cmds = try b.mkCmds(&.{try b.fmt("aws elbv2 describe-load-balancers --names {s}", .{lb.name})}),
    }, "");

    // Certificates on the ALB's listeners.
    var cert_seen: std.StringHashMapUnmanaged(void) = .empty;
    for (b.inv.listeners) |*ls| {
        if (!std.mem.eql(u8, ls.load_balancer_arn, lb.arn)) continue;
        for (ls.certificates) |lc| {
            if (lc.arn.len == 0 or cert_seen.contains(lc.arn)) continue;
            try cert_seen.put(b.s, lc.arn, {});
            const ci = ctx.cert_by_arn.get(lc.arn) orelse continue;
            try renderCert(b, &b.inv.certificates[ci], ls, idx, lb.name);
        }
    }

    // WAF web ACLs protecting the ALB.
    for (b.inv.web_acls) |*acl| {
        for (acl.resource_arns) |ra| if (std.mem.eql(u8, ra, lb.arn)) {
            const widx = try b.add(.{
                .id = try b.fmt("waf:{s}", .{acl.name}),
                .kind = .waf,
                .stage = .none,
                .lane = .cfg,
                .col = 8,
                .title = acl.name,
                .sub = try b.fmt("{d} rules", .{acl.rule_count}),
                .tag = "aws",
                .aws = true,
                .facts = try b.mkFacts(&.{
                    .{ .k = "Rules", .v = try b.fmt("{d}", .{acl.rule_count}) },
                    .{ .k = "Associated", .v = lb.name },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("aws wafv2 get-web-acl-for-resource --resource-arn {s}", .{lb.arn})}),
            }, "");
            try b.link(widx, idx, try b.fmt("WebACL {s} associated with {s}", .{ acl.name, lb.name }), .from);
            break;
        };
    }

    // Route 53 records whose target is this ALB's DNS name.
    const lb_dns = try normDns(b, lb.dns_name);
    for (b.inv.records) |*rec| {
        const t = try normDns(b, rec.target);
        if (!std.mem.eql(u8, t, lb_dns)) continue;
        const rec_name = recName(rec.name);
        const didx = try b.add(.{
            .id = try b.fmt("dns:{s}", .{rec_name}),
            .kind = .route53,
            .stage = .dns,
            .lane = .main,
            .col = 9,
            .title = rec_name,
            .sub = try b.fmt("{s} · {s}", .{ rec.record_type, rec.zone_name }),
            .tag = "aws",
            .aws = true,
            .facts = try b.mkFacts(&.{
                .{ .k = "Record", .v = rec_name },
                .{ .k = "Type", .v = rec.record_type },
                .{ .k = "Zone", .v = rec.zone_name },
                .{ .k = "Target", .v = lb.name },
            }),
            .cmds = try b.mkCmds(&.{try b.fmt("aws route53 list-resource-record-sets --hosted-zone-id {s}", .{rec.zone_id})}),
        }, "");
        try b.link(idx, didx, try b.fmt("{s} alias points at the {s} DNS name", .{ rec_name, lb.name }), .from);
    }
    return idx;
}

fn recName(name: []const u8) []const u8 {
    if (std.mem.endsWith(u8, name, ".")) return name[0 .. name.len - 1];
    return name;
}

fn renderCert(b: *Builder, ct: *const am.CertificateSummary, ls: *const am.Listener, alb_idx: u32, lb_name: []const u8) !void {
    const days = daysUntil(b.now_unix, ct.not_after);
    var sev: Sev = .ok;
    var sub: []const u8 = undefined;
    if (days) |d| {
        sev = if (d < 7) .crit else if (d < 30) .warn else .ok;
        sub = try b.fmt("expires in {d}d", .{d});
    } else sub = try b.fmt("status {s}", .{ct.status});
    const lport = ls.port orelse 443;
    const idx = try b.add(.{
        .id = try b.fmt("cert:{s}", .{ct.domain_name}),
        .kind = .acm,
        .stage = .none,
        .lane = .cfg,
        .col = 7,
        .title = ct.domain_name,
        .sub = sub,
        .tag = "aws",
        .aws = true,
        .sev = sev,
        .facts = try b.mkFacts(&.{
            .{ .k = "Status", .v = ct.status },
            .{ .k = "Expires in", .v = if (days) |d| try b.fmt("{d} days", .{d}) else "—" },
            .{ .k = "Renewal", .v = ct.renewal_eligibility },
            .{ .k = "ARN", .v = ct.arn },
        }),
        .cmds = try b.mkCmds(&.{try b.fmt("aws acm describe-certificate --certificate-arn {s}", .{ct.arn})}),
    }, "");
    try b.link(idx, alb_idx, try b.fmt("certificate on the {s}:{d} listener of {s}", .{ ls.protocol, lport, lb_name }), .from);
}

// ===========================================================================
// Placement lane: node -> subnet -> vpc
// ===========================================================================

fn nodeOf(b: *Builder, ctx: *const Ctx, name: []const u8) !?u32 {
    const id = try b.fmt("node:{s}", .{name});
    if (b.index.get(id)) |i| return i;
    const ni = ctx.node_by_name.get(name) orelse return null;
    const nd = &b.kube.node_items[ni];

    var sev: Sev = .ok;
    var cpu_pct: f64 = 0;
    var mem_pct: f64 = 0;
    if (ctx.node_metric_by.get(name)) |mi| {
        const nm = &b.kube.node_metrics[mi];
        cpu_pct = nm.cpu_percent;
        mem_pct = nm.memory_percent;
        sev = pctSev(cpu_pct).worst(pctSev(mem_pct));
    }
    if (nd.pressure.len > 0) sev = sev.worst(.crit);
    if (!nd.ready) sev = .crit;
    var detail: std.ArrayList(u8) = .empty;
    if (!nd.ready) {
        const reason = if (nd.ready_reason.len > 0) nd.ready_reason else "no Ready condition";
        try line(b, &detail, "NotReady · {s}", .{reason});
        const meaning = explain.reason(nd.ready_reason);
        if (meaning.len > 0) try detail.print(b.a, ": {s}.", .{meaning});
        if (nd.ready_message.len > 0) {
            try line(b, &detail, "Message: ", .{});
            try appendOneLine(b, &detail, nd.ready_message);
        }
    }
    if (nd.pressure.len > 0) try line(b, &detail, "Under pressure: {s}", .{nd.pressure});
    if (sev != .ok) _ = try eventLines(b, &detail, "Node", "", name, 3);

    const idx = try b.add(.{
        .id = id,
        .kind = .node,
        .stage = .node,
        .lane = .infra,
        .col = 2,
        .title = name,
        .sub = if (!nd.ready)
            try b.fmt("NotReady · {s}", .{if (nd.ready_reason.len > 0) nd.ready_reason else "Unknown"})
        else
            try b.fmt("cpu {d:.0}% · mem {d:.0}%", .{ cpu_pct, mem_pct }),
        .detail = detail.items,
        .tag = nd.zone,
        .sev = sev,
        .facts = try b.mkFacts(&.{
            .{ .k = "Instance", .v = nd.instance_type },
            .{ .k = "Zone", .v = nd.zone },
            .{ .k = "CPU", .v = try b.fmt("{d:.0}%", .{cpu_pct}) },
            .{ .k = "Memory", .v = try b.fmt("{d:.0}%", .{mem_pct}) },
            .{ .k = "Condition", .v = if (!nd.ready) "NotReady" else if (nd.pressure.len > 0) nd.pressure else "Ready" },
        }),
        .cmds = try b.mkCmds(&.{
            try b.fmt("kubectl top node {s}", .{name}),
            try b.fmt("kubectl describe node {s}", .{name}),
        }),
    }, "");

    // node -> subnet by CIDR containment (AZ-preferred).
    if (parseIpv4(nd.internal_ip)) |ip| {
        var chosen: ?usize = null;
        for (b.inv.subnets, 0..) |*sn, si| {
            if (parseCidr(sn.cidr_block)) |cidr| if (cidrContains(cidr, ip)) {
                if (chosen == null) chosen = si;
                if (std.mem.eql(u8, sn.availability_zone, nd.zone)) {
                    chosen = si;
                    break;
                }
            };
        }
        if (chosen) |si| {
            const sn = &b.inv.subnets[si];
            const sn_sev: Sev = if (sn.available_ip_address_count < 32) .warn else .ok;
            const sn_idx = try b.add(.{
                .id = try b.fmt("subnet:{s}", .{sn.id}),
                .kind = .subnet,
                .stage = .net,
                .lane = .infra,
                .col = 3,
                .title = sn.id,
                .sub = try b.fmt("{s} · {d} free IPs", .{ sn.cidr_block, sn.available_ip_address_count }),
                .tag = sn.availability_zone,
                .aws = true,
                .sev = sn_sev,
                .facts = try b.mkFacts(&.{
                    .{ .k = "CIDR", .v = sn.cidr_block },
                    .{ .k = "Zone", .v = sn.availability_zone },
                    .{ .k = "Free IPs", .v = try b.fmt("{d}", .{sn.available_ip_address_count}) },
                    .{ .k = "VPC", .v = sn.vpc_id },
                }),
                .cmds = try b.mkCmds(&.{try b.fmt("aws ec2 describe-subnets --subnet-ids {s}", .{sn.id})}),
            }, "");
            try b.link(idx, sn_idx, try b.fmt("node ENI attached in {s} ({s})", .{ sn.id, sn.availability_zone }), .to);

            // subnet -> vpc.
            for (b.inv.vpcs) |*vp| if (std.mem.eql(u8, vp.id, sn.vpc_id)) {
                const vp_idx = try b.add(.{
                    .id = try b.fmt("vpc:{s}", .{vp.id}),
                    .kind = .vpc,
                    .stage = .net,
                    .lane = .infra,
                    .col = 4,
                    .title = vp.id,
                    .sub = vp.cidr_block,
                    .tag = b.inv.region,
                    .aws = true,
                    .facts = try b.mkFacts(&.{
                        .{ .k = "CIDR", .v = vp.cidr_block },
                        .{ .k = "Region", .v = b.inv.region },
                    }),
                    .cmds = try b.mkCmds(&.{try b.fmt("aws ec2 describe-vpcs --vpc-ids {s}", .{vp.id})}),
                }, "");
                try b.link(sn_idx, vp_idx, try b.fmt("{s} belongs to {s}", .{ sn.id, vp.id }), .to);
                break;
            };
        }
    }
    return idx;
}

const Cidr = struct { base: u32, mask: u32 };

fn parseIpv4(s: []const u8) ?u32 {
    var parts = std.mem.splitScalar(u8, s, '.');
    var out: u32 = 0;
    var count: usize = 0;
    while (parts.next()) |seg| {
        if (count >= 4) return null;
        const n = std.fmt.parseInt(u8, seg, 10) catch return null;
        out = (out << 8) | n;
        count += 1;
    }
    if (count != 4) return null;
    return out;
}

fn parseCidr(s: []const u8) ?Cidr {
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
    const base = parseIpv4(s[0..slash]) orelse return null;
    const prefix = std.fmt.parseInt(u6, s[slash + 1 ..], 10) catch return null;
    if (prefix > 32) return null;
    const mask: u32 = if (prefix == 0) 0 else @truncate(@as(u64, 0xFFFFFFFF) << @as(u6, @intCast(32 - prefix)));
    return .{ .base = base & mask, .mask = mask };
}

fn cidrContains(c: Cidr, ip: u32) bool {
    return (ip & c.mask) == c.base;
}

/// Whole days from `now_unix` to the ISO-8601 instant in `iso` (date portion only). Null when the
/// string cannot be parsed or `now_unix <= 0`.
fn daysUntil(now_unix: i64, iso: []const u8) ?i64 {
    if (now_unix <= 0 or iso.len < 10) return null;
    const epoch = isoToUnix(iso) orelse return null;
    return @divFloor(epoch - now_unix, 86400);
}

pub fn isoToUnix(iso: []const u8) ?i64 {
    if (iso.len < 10) return null;
    const year = std.fmt.parseInt(i64, iso[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, iso[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, iso[8..10], 10) catch return null;
    var hour: i64 = 0;
    var minute: i64 = 0;
    var second: i64 = 0;
    if (iso.len >= 19 and iso[10] == 'T') {
        hour = std.fmt.parseInt(i64, iso[11..13], 10) catch 0;
        minute = std.fmt.parseInt(i64, iso[14..16], 10) catch 0;
        second = std.fmt.parseInt(i64, iso[17..19], 10) catch 0;
    }
    return daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second;
}

fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

// ===========================================================================
// Layout (ported from topology.js layout())
// ===========================================================================

fn colMain(b: *Builder, col: u8, buf: *std.ArrayList(u32)) !void {
    buf.clearRetainingCapacity();
    for (b.nodes.items, 0..) |*n, i| if (n.lane == .main and n.col == col) try buf.append(b.s, @intCast(i));
}

fn meanY(b: *Builder, list: []const u32) f64 {
    var sum: f64 = 0;
    for (list) |i| sum += b.metas.items[i].y;
    return sum / @as(f64, @floatFromInt(list.len));
}

const YSortCtx = struct {
    metas: []const Meta,
    fn lt(c: YSortCtx, x: u32, y: u32) bool {
        return c.metas[x].y < c.metas[y].y;
    }
};

fn settle(b: *Builder, list: []u32) void {
    std.mem.sort(u32, list, YSortCtx{ .metas = b.metas.items }, YSortCtx.lt);
    var i: usize = 1;
    while (i < list.len) : (i += 1) {
        const prev = b.metas.items[list[i - 1]].y;
        if (b.metas.items[list[i]].y < prev + ROW) b.metas.items[list[i]].y = prev + ROW;
    }
}

fn layoutGraph(b: *Builder) !void {
    const n = b.nodes.items.len;

    // Adjacency (also reused by issue path following).
    var out_counts = try b.s.alloc(usize, n);
    var in_counts = try b.s.alloc(usize, n);
    @memset(out_counts, 0);
    @memset(in_counts, 0);
    for (b.edges.items) |e| {
        out_counts[e.a] += 1;
        in_counts[e.b] += 1;
    }
    const out_adj = try b.s.alloc([]u32, n);
    const in_adj = try b.s.alloc([]u32, n);
    for (0..n) |i| {
        out_adj[i] = try b.s.alloc(u32, out_counts[i]);
        in_adj[i] = try b.s.alloc(u32, in_counts[i]);
    }
    @memset(out_counts, 0);
    @memset(in_counts, 0);
    for (b.edges.items) |e| {
        out_adj[e.a][out_counts[e.a]] = e.b;
        out_counts[e.a] += 1;
        in_adj[e.b][in_counts[e.b]] = e.a;
        in_counts[e.b] += 1;
    }
    b.out_adj = out_adj;
    b.in_adj = in_adj;

    if (n == 0) {
        b.top = 0;
        b.bot = H;
        return;
    }

    var y: f64 = 0;

    // Column 2 (pods) stacked by namespace then workload.
    {
        var have_last = false;
        var last_ns: []const u8 = "";
        var last_grp: []const u8 = "";
        for (b.nodes.items, 0..) |*node, i| {
            if (node.lane != .main or node.col != 2) continue;
            const grp = b.metas.items[i].grp;
            if (have_last) {
                if (!std.mem.eql(u8, node.namespace, last_ns)) {
                    y += 34;
                } else if (!std.mem.eql(u8, grp, last_grp)) {
                    y += 12;
                }
            }
            b.metas.items[i].y = y;
            b.metas.items[i].has_y = true;
            y += ROW;
            have_last = true;
            last_ns = node.namespace;
            last_grp = grp;
        }
    }

    var list: std.ArrayList(u32) = .empty;

    // Columns 1 then 0: mean of successors, else stacked.
    for ([_]u8{ 1, 0 }) |col| {
        try colMain(b, col, &list);
        for (list.items) |i| {
            var sum: f64 = 0;
            var cnt: usize = 0;
            for (b.out_adj[i]) |j| {
                const m = &b.nodes.items[j];
                if (m.lane == .main and m.col == col + 1 and b.metas.items[j].has_y) {
                    sum += b.metas.items[j].y;
                    cnt += 1;
                }
            }
            if (cnt > 0) {
                b.metas.items[i].y = sum / @as(f64, @floatFromInt(cnt));
                b.metas.items[i].has_y = true;
            } else b.metas.items[i].has_y = false;
        }
        for (list.items) |i| if (!b.metas.items[i].has_y) {
            b.metas.items[i].y = y;
            b.metas.items[i].has_y = true;
            y += ROW;
        };
        settle(b, list.items);
    }

    // Columns 3..9: mean of predecessors, else fall back to the last col-2 node of the namespace.
    var col: u8 = 3;
    while (col <= 9) : (col += 1) {
        try colMain(b, col, &list);
        for (list.items) |i| {
            var sum: f64 = 0;
            var cnt: usize = 0;
            for (b.in_adj[i]) |j| {
                const m = &b.nodes.items[j];
                if (m.lane == .main and m.col < col and b.metas.items[j].has_y) {
                    sum += b.metas.items[j].y;
                    cnt += 1;
                }
            }
            if (cnt > 0) {
                b.metas.items[i].y = sum / @as(f64, @floatFromInt(cnt));
            } else {
                // Fallback: last col-2 main node in the same namespace.
                var fy: f64 = 0;
                const want_ns = b.nodes.items[i].namespace;
                for (b.nodes.items, 0..) |*m, j| {
                    if (m.lane == .main and m.col == 2 and b.metas.items[j].has_y and std.mem.eql(u8, m.namespace, want_ns)) fy = b.metas.items[j].y;
                }
                b.metas.items[i].y = fy;
            }
            b.metas.items[i].has_y = true;
        }
        settle(b, list.items);
    }

    // Main lane extent.
    var top: f64 = std.math.floatMax(f64);
    var bot: f64 = -std.math.floatMax(f64);
    for (b.nodes.items, 0..) |*node, i| if (node.lane == .main) {
        const yy = b.metas.items[i].y;
        if (yy < top) top = yy;
        if (yy > bot) bot = yy;
    };
    if (top == std.math.floatMax(f64)) {
        top = 0;
        bot = 0;
    }
    bot += H;

    // Attachment lane above, placement lane below.
    try placeLane(b, .cfg, top - lane_gap - H, -1);
    try placeLane(b, .infra, bot + lane_gap, 1);

    // Finalize coordinates.
    for (b.nodes.items, 0..) |*node, i| {
        const x = @as(f32, @floatFromInt(node.col)) * COL;
        node.x = x;
        node.x0 = x;
        const yy = roundHalfUp(b.metas.items[i].y);
        node.y = yy;
        node.y0 = yy;
    }
    b.top = @floatCast(top);
    b.bot = @floatCast(bot);
}

fn placeLane(b: *Builder, lane: Lane, base: f64, dir: i2) !void {
    var c: u8 = 0;
    while (c <= 9) : (c += 1) {
        var items: std.ArrayList(u32) = .empty;
        for (b.nodes.items, 0..) |*node, i| if (node.lane == lane and node.col == c) try items.append(b.s, @intCast(i));
        const len = items.items.len;
        if (len == 0) continue;
        for (items.items, 0..) |i, j| {
            const jf: f64 = @floatFromInt(j);
            b.metas.items[i].y = if (dir < 0)
                base - @as(f64, @floatFromInt(len - 1 - j)) * ROW
            else
                base + jf * ROW;
        }
    }
}

// ===========================================================================
// Issues
// ===========================================================================

fn firstSuccStage(b: *Builder, i: u32, stage: Stage) ?u32 {
    for (b.out_adj[i]) |j| if (b.nodes.items[j].stage == stage) return j;
    return null;
}

fn firstSuccColLane(b: *Builder, i: u32, col: u8, lane: Lane) ?u32 {
    for (b.out_adj[i]) |j| {
        const m = &b.nodes.items[j];
        if (m.lane == lane and m.col == col) return j;
    }
    return null;
}

fn firstPredStage(b: *Builder, i: u32, stage: Stage) ?u32 {
    for (b.in_adj[i]) |j| if (b.nodes.items[j].stage == stage) return j;
    return null;
}

/// The next step for a failing or pending pod, from its reason.
fn nextStep(b: *Builder, head: PodFail) ![]const u8 {
    const r = head.reason;
    const eql = std.mem.eql;
    if (eql(u8, r, "ImagePullBackOff") or eql(u8, r, "ErrImagePull") or eql(u8, r, "InvalidImageName"))
        return "Check the image name and tag in the message, and that the node's role may pull from that registry.";
    if (eql(u8, r, "CreateContainerConfigError"))
        return "Create the ConfigMap, Secret or key the message names, or fix the reference in the pod spec.";
    if (eql(u8, r, "Unschedulable"))
        return "The message says what no node has: free that capacity, add nodes, or relax the pod's requests, node selector, affinity or tolerations.";
    if (eql(u8, r, "Evicted"))
        return "The node ran short; the message says of what. Set requests that match real use so the scheduler places it well.";
    if (head.oom or eql(u8, r, "OOMKilled"))
        return try b.fmt("Raise {s}'s memory limit, or find what grows: the last exit shows when it was killed.", .{head.wl_name});
    if (head.pending) return "The events above say what the pod is waiting for.";
    return try b.fmt("Read the previous container's logs for {s}; the exit code above says how it ended.", .{head.pod_name});
}

/// Says why the chain stops at a main-lane card with nothing after it, where something could be
/// expected. Cards that already know (an Ingress, an empty workload) keep their own reason.
fn explainEnds(b: *Builder) !void {
    const aws_loaded = b.inv.load_balancers.len > 0 or b.inv.target_groups.len > 0;
    for (b.nodes.items, 0..) |*n, i| {
        if (n.lane != .main or n.end.len > 0) continue;
        var has_next = false;
        for (b.out_adj[i]) |j| if (b.nodes.items[j].lane == .main) {
            has_next = true;
            break;
        };
        if (has_next) continue;
        n.end = switch (n.stage) {
            .ns => "Nothing runs in this namespace: no workloads and no pods.",
            .wl => "It has no pods right now.",
            .pod => "No Service selects this pod, so no Service sends it traffic. Placement shows its node.",
            .svc => if (n.unresolved)
                "This Service does not exist: an Ingress names it, but the API has no Service by that name."
            else
                "No Ingress sends traffic to this Service, so the chain ends inside the cluster. Kuberdev follows Ingress → target group → load balancer; a Service of type LoadBalancer or NodePort is not followed.",
            .eps => "No Ingress sends traffic to this Service, so the chain ends inside the cluster.",
            .tg => "No listener rule forwards to this target group, and it is attached to no load balancer in the AWS data.",
            .rule => "This rule's listener or load balancer is not in the AWS data, so the chain stops at the rule.",
            .alb => if (aws_loaded) "No Route 53 record in the hosted zones this profile can read points at this load balancer. The domain may be hosted elsewhere." else "",
            else => "",
        };
    }
}

fn buildIssues(b: *Builder) ![]const Issue {
    var issues: std.ArrayList(Issue) = .empty;

    // --- failing pods, grouped per workload --------------------------------
    // Keyed by workload and by failing/pending: a workload can have both.
    var wl_order: std.ArrayList(u64) = .empty;
    var wl_groups: std.AutoHashMapUnmanaged(u64, U32List) = .empty;
    for (b.pod_fail.items, 0..) |pf, k| {
        const key = (@as(u64, pf.wl_idx) << 1) | @intFromBool(pf.pending);
        const gop = try wl_groups.getOrPut(b.s, key);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
            try wl_order.append(b.s, key);
        }
        try gop.value_ptr.append(b.s, @intCast(k));
    }
    for (wl_order.items) |key| {
        const group = wl_groups.get(key).?.items;
        const head = b.pod_fail.items[group[0]];
        const count = group.len;
        const verb: []const u8 = if (head.pending) "pending" else "failing";
        const title = if (count == 1)
            (if (head.oom and !std.mem.eql(u8, head.reason, "OOMKilled"))
                try b.fmt("{s} {s} · OOMKilled", .{ head.pod_name, head.reason })
            else if (head.pending and !std.mem.eql(u8, head.reason, "Pending"))
                try b.fmt("{s} Pending · {s}", .{ head.pod_name, head.reason })
            else
                try b.fmt("{s} {s}", .{ head.pod_name, head.reason }))
        else
            try b.fmt("{d} pods of {s} {s} · {s}", .{ count, head.wl_name, verb, head.reason });

        // Ordered path ns -> wl -> pod -> svc -> eps -> ing -> tg -> rule -> alb -> dns, plus node.
        var path: std.ArrayList(u32) = .empty;
        const pod_idx = head.pod_idx;
        const wl = firstPredStage(b, pod_idx, .wl);
        if (wl) |w| {
            if (firstPredStage(b, w, .ns)) |nsx| try path.append(b.a, nsx);
            try path.append(b.a, w);
        }
        try path.append(b.a, pod_idx);
        const cur = firstSuccStage(b, pod_idx, .svc);
        const stages = [_]Stage{ .eps, .ing, .tg, .rule, .alb, .dns };
        if (cur) |c0| {
            try path.append(b.a, c0);
            var node = c0;
            for (stages) |st| {
                if (firstSuccStage(b, node, st)) |nx| {
                    try path.append(b.a, nx);
                    node = nx;
                } else break;
            }
        }
        if (firstSuccColLane(b, pod_idx, 2, .infra)) |nd| try path.append(b.a, nd);

        var cmds: std.ArrayList([]const u8) = .empty;
        try cmds.append(b.a, try b.fmt("kubectl -n {s} logs {s} --previous --tail=200", .{ head.ns, head.pod_name }));
        try cmds.append(b.a, try b.fmt("kubectl -n {s} describe pod {s}", .{ head.ns, head.pod_name }));

        const next = if (head.node_hot) |hot|
            try b.fmt("The pod runs on {s}, at {d:.0}% memory. Raise the memory limit or reschedule it.", .{ head.node_name, hot })
        else
            try nextStep(b, head);

        var detail: []const u8 = b.nodes.items[pod_idx].detail;
        if (count > 1) detail = try b.fmt("{s}\nShown for {s}, one of {d}.", .{ detail, head.pod_name, count });

        try issues.append(b.a, .{
            .id = try b.fmt("{s}:{s}/{s}", .{ if (head.pending) "pending" else "crash", head.ns, head.wl_name }),
            .sev = if (head.pending) .warn else .crit,
            .detail = detail,
            .title = title,
            .namespace = head.ns,
            .root = pod_idx,
            .path = path.items,
            .impact = if (head.pending)
                (if (count == 1)
                    try b.fmt("{s} has not started, so it serves no traffic.", .{head.pod_name})
                else
                    try b.fmt("{d} replicas of {s} have not started, so they serve no traffic.", .{ count, head.wl_name }))
            else if (count == 1)
                try b.fmt("{s} is on the request path for {s}; its endpoint and target are affected.", .{ head.pod_name, head.ns })
            else
                try b.fmt("{d} replicas of {s} are down, reducing healthy endpoints and targets.", .{ count, head.wl_name }),
            .next = next,
            .cmds = cmds.items,
        });
    }

    // --- workloads with nothing ready and no failing or pending pod to blame ---------------
    for (b.wl_down.items) |wd| {
        var path: std.ArrayList(u32) = .empty;
        if (firstPredStage(b, wd.wl_idx, .ns)) |nsx| try path.append(b.a, nsx);
        try path.append(b.a, wd.wl_idx);
        var detail: std.ArrayList(u8) = .empty;
        if (wd.pods == 0) try line(b, &detail, "No pods exist for it.", .{}) else try line(b, &detail, "{d} pods exist and none is ready.", .{wd.pods});
        // What its first pod says: usually a failing readiness probe.
        for (b.out_adj[wd.wl_idx]) |j| if (b.nodes.items[j].stage == .pod and b.nodes.items[j].detail.len > 0) {
            try line(b, &detail, "{s}", .{b.nodes.items[j].detail});
            if (wd.pods > 1) try detail.print(b.a, "\nShown for {s}, one of {d}.", .{ b.nodes.items[j].title, wd.pods });
            try path.append(b.a, j);
            break;
        };
        var found = try eventLines(b, &detail, wd.kind, wd.ns, wd.name, 3);
        // A Deployment's pods are created by its ReplicaSets, whose events say why they could not be.
        const prefix = try b.skey("{s}-", .{wd.name});
        for (b.kube.event_items) |*ev| {
            if (found >= 4) break;
            if (!std.mem.eql(u8, ev.event_type, "Warning") or !std.mem.eql(u8, ev.object_kind, "ReplicaSet")) continue;
            if (!std.mem.eql(u8, ev.object_namespace, wd.ns) or !std.mem.startsWith(u8, ev.object_name, prefix)) continue;
            try eventLine(b, &detail, ev);
            found += 1;
        }
        if (found == 0) try line(b, &detail, "No warning events were found for it or its ReplicaSets in the last {d} events.", .{kubernetes.max_events});
        const kind_lower = asciiLower(b, wd.kind);
        try issues.append(b.a, .{
            .id = try b.fmt("down:{s}/{s}", .{ wd.ns, wd.name }),
            .sev = .crit,
            .title = if (wd.pods == 0)
                try b.fmt("{s} {s} has no pods · 0/{d} ready", .{ wd.kind, wd.name, wd.desired })
            else
                try b.fmt("{s} {s} has 0 of {d} ready", .{ wd.kind, wd.name, wd.desired }),
            .namespace = wd.ns,
            .root = wd.wl_idx,
            .path = path.items,
            .detail = detail.items,
            .impact = try b.fmt("Nothing serves {s}'s traffic.", .{wd.name}),
            .next = if (wd.pods == 0)
                "Read the events above: a quota, an admission webhook or a missing ServiceAccount stops pods from being created."
            else
                "Its pods run but fail their readiness probes; check the probe and the app's health endpoint.",
            .cmds = try b.mkCmds(&.{
                try b.fmt("kubectl -n {s} describe {s} {s}", .{ wd.ns, kind_lower, wd.name }),
                try b.fmt("kubectl -n {s} get events --field-selector type=Warning --sort-by=.lastTimestamp", .{wd.ns}),
            }),
        });
    }

    // --- endpoint slices with not-ready endpoints (unless fully explained by failing pods) --
    for (b.nodes.items, 0..) |*node, i| {
        if (node.stage != .eps or node.sev == .ok) continue;
        if (allPredsCrit(b, @intCast(i))) continue; // every not-ready endpoint is an already-reported pod
        const ing = firstSuccStage(b, @intCast(i), .ing);
        var path: std.ArrayList(u32) = .empty;
        if (firstPredStage(b, @intCast(i), .svc)) |s| try path.append(b.a, s);
        try path.append(b.a, @intCast(i));
        if (ing) |g| try path.append(b.a, g);
        try issues.append(b.a, .{
            .id = try b.fmt("eps:{s}", .{node.id}),
            .sev = node.sev,
            .title = try b.fmt("EndpointSlice {s} has not-ready endpoints", .{node.title}),
            .namespace = node.namespace,
            .root = @intCast(i),
            .path = path.items,
            .impact = try b.fmt("Service {s} is serving traffic with fewer ready endpoints than registered.", .{node.title}),
            .next = "Check the backing pods' readiness probes and recent restarts.",
            .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} get endpointslices -l kubernetes.io/service-name={s} -o wide", .{ node.namespace, node.title })}),
        });
    }

    // --- unhealthy target groups (unless all unhealthy targets are failing pods) ----------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.stage != .tg or node.sev == .ok) continue;
        if (predPodsAllCrit(b, @intCast(i))) continue;
        var path: std.ArrayList(u32) = .empty;
        try path.append(b.a, @intCast(i));
        if (firstSuccStage(b, @intCast(i), .rule)) |r| {
            try path.append(b.a, r);
            if (firstSuccStage(b, r, .alb)) |al| try path.append(b.a, al);
        }
        try issues.append(b.a, .{
            .id = try b.fmt("tgh:{s}", .{node.id}),
            .sev = node.sev,
            .title = if (std.mem.startsWith(u8, node.sub, "0/0 "))
                try b.fmt("Target group {s} has no registered targets", .{node.title})
            else
                try b.fmt("Target group {s} has unhealthy targets", .{node.title}),
            .root = @intCast(i),
            .path = path.items,
            .detail = node.detail,
            .impact = try b.fmt("{s} is not forwarding to a full set of healthy targets.", .{node.title}),
            .next = "The reasons above come from the load balancer's health checks: compare the health check path and port with what the pods serve.",
            .cmds = node.cmds,
        });
    }

    // --- HPA pinned at max --------------------------------------------------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.kind != .hpa or node.sev != .warn) continue;
        var path: std.ArrayList(u32) = .empty;
        try path.append(b.a, @intCast(i));
        if (firstSuccStage(b, @intCast(i), .wl)) |w| try path.append(b.a, w);
        try issues.append(b.a, .{
            .id = try b.fmt("hpa:{s}/{s}", .{ node.namespace, node.title }),
            .sev = .warn,
            .title = try b.fmt("HPA {s} pinned at max · {s}", .{ node.title, node.sub }),
            .namespace = node.namespace,
            .root = @intCast(i),
            .path = path.items,
            .impact = try b.fmt("{s} cannot scale out further at the current metric.", .{node.title}),
            .next = "Raise maxReplicas or the resource request, after resolving any failing replicas.",
            .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe hpa {s}", .{ node.namespace, node.title })}),
        });
    }

    // --- nodes hot or under pressure ---------------------------------------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.kind != .node or node.sev == .ok) continue;
        var path: std.ArrayList(u32) = .empty;
        // pods on this node (by their infra edge back to the node)
        for (b.in_adj[@intCast(i)]) |j| if (b.nodes.items[j].stage == .pod) try path.append(b.a, j);
        try path.append(b.a, @intCast(i));
        if (firstSuccColLane(b, @intCast(i), 3, .infra)) |sn| try path.append(b.a, sn);
        const not_ready = std.mem.startsWith(u8, node.sub, "NotReady");
        try issues.append(b.a, .{
            .id = try b.fmt("node:{s}", .{node.title}),
            .sev = node.sev,
            .title = try b.fmt("Node {s} {s}", .{ node.title, node.sub }),
            .root = @intCast(i),
            .path = path.items,
            .detail = node.detail,
            .impact = if (not_ready)
                try b.fmt("Pods on {s} get no new traffic, and Kubernetes moves them away after about five minutes.", .{node.title})
            else
                try b.fmt("{s} is above its resource threshold and hosts traced pods.", .{node.title}),
            .next = if (not_ready)
                "Check the instance in EC2 and the kubelet on it; the message above is the kubelet's last word."
            else
                "Cordon and drain to rebalance, or add capacity in this zone.",
            .cmds = try b.mkCmds(&.{
                try b.fmt("kubectl top node {s}", .{node.title}),
                try b.fmt("kubectl describe node {s}", .{node.title}),
            }),
        });
    }

    // --- certificates expiring soon ----------------------------------------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.kind != .acm or node.sev == .ok) continue;
        var path: std.ArrayList(u32) = .empty;
        try path.append(b.a, @intCast(i));
        if (firstSuccStage(b, @intCast(i), .alb)) |al| {
            try path.append(b.a, al);
            for (b.out_adj[al]) |j| if (b.nodes.items[j].stage == .dns) try path.append(b.a, j);
        }
        try issues.append(b.a, .{
            .id = try b.fmt("cert:{s}", .{node.title}),
            .sev = node.sev,
            .title = try b.fmt("ACM {s} {s}", .{ node.title, node.sub }),
            .root = @intCast(i),
            .path = path.items,
            .impact = try b.fmt("The HTTPS listener serving {s} depends on this certificate.", .{node.title}),
            .next = "Restore the DNS validation record so ACM can renew before expiry.",
            .cmds = node.cmds,
        });
    }

    // --- subnets low on IPs -------------------------------------------------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.kind != .subnet or node.sev != .warn) continue;
        var path: std.ArrayList(u32) = .empty;
        if (firstPredStage(b, @intCast(i), .node)) |nd| try path.append(b.a, nd);
        try path.append(b.a, @intCast(i));
        if (firstSuccColLane(b, @intCast(i), 4, .infra)) |vp| try path.append(b.a, vp);
        try issues.append(b.a, .{
            .id = try b.fmt("ips:{s}", .{node.title}),
            .sev = .warn,
            .title = try b.fmt("{s} low on free IPs · {s}", .{ node.title, node.sub }),
            .root = @intCast(i),
            .path = path.items,
            .impact = "The VPC CNI cannot place new pods in this subnet once the addresses run out.",
            .next = "Enable prefix delegation or add a secondary CIDR to the VPC.",
            .cmds = try b.mkCmds(&.{try b.fmt("aws ec2 describe-subnets --subnet-ids {s} --query \"Subnets[].AvailableIpAddressCount\"", .{node.title})}),
        });
    }

    // --- ingresses referencing missing services ----------------------------
    for (b.nodes.items, 0..) |*node, i| {
        if (node.stage != .ing or node.sev != .warn) continue;
        // find an unresolved service predecessor
        var ph: ?u32 = null;
        for (b.in_adj[@intCast(i)]) |j| if (b.nodes.items[j].unresolved) {
            ph = j;
            break;
        };
        if (ph == null) continue;
        var path: std.ArrayList(u32) = .empty;
        try path.append(b.a, ph.?);
        try path.append(b.a, @intCast(i));
        if (firstSuccStage(b, @intCast(i), .tg)) |tg| {
            if (firstSuccStage(b, tg, .rule)) |r| {
                if (firstSuccStage(b, r, .alb)) |al| try path.append(b.a, al);
            } else if (firstSuccStage(b, tg, .alb)) |al| try path.append(b.a, al);
        }
        try issues.append(b.a, .{
            .id = try b.fmt("ingress:{s}/{s}", .{ node.namespace, node.title }),
            .sev = .warn,
            .title = try b.fmt("Ingress {s} references a missing service", .{node.title}),
            .namespace = node.namespace,
            .root = @intCast(i),
            .path = path.items,
            .impact = "The load balancer controller cannot build the model for this ingress group, blocking rule and target changes.",
            .next = try b.fmt("Create the missing service in {s} or remove the path that references it.", .{node.namespace}),
            .cmds = try b.mkCmds(&.{try b.fmt("kubectl -n {s} describe ingress {s}", .{ node.namespace, node.title })}),
        });
    }

    // Most severe first, stable so generation order (oom, ingress, hpa, node, cert, ips) is kept.
    std.mem.sort(Issue, issues.items, {}, issueLessThan);
    return issues.items;
}

fn issueLessThan(_: void, a: Issue, b: Issue) bool {
    return @intFromEnum(a.sev) > @intFromEnum(b.sev);
}

/// True when every pod that is an endpoint predecessor of this EndpointSlice node is itself
/// crit (already reported as a failing pod), so the slice needs no separate issue.
fn allPredsCrit(b: *Builder, eps_idx: u32) bool {
    // The eps' service predecessor's pod predecessors carry the readiness.
    const svc = firstPredStage(b, eps_idx, .svc) orelse return false;
    var any_notready = false;
    var all_crit = true;
    for (b.in_adj[svc]) |j| {
        const p = &b.nodes.items[j];
        if (p.stage != .pod) continue;
        if (p.sev != .ok) {
            any_notready = true;
            if (p.sev != .crit) all_crit = false;
        }
    }
    return any_notready and all_crit;
}

fn predPodsAllCrit(b: *Builder, tg_idx: u32) bool {
    // tg <- ing <- eps/svc <- pods. Walk back one ingress, then its service's pods.
    const ing = firstPredStage(b, tg_idx, .ing) orelse return false;
    var any = false;
    var all_crit = true;
    for (b.in_adj[ing]) |j| {
        const m = &b.nodes.items[j];
        const svc = if (m.stage == .eps) (firstPredStage(b, j, .svc) orelse j) else if (m.stage == .svc) j else continue;
        for (b.in_adj[svc]) |k| {
            const p = &b.nodes.items[k];
            if (p.stage != .pod) continue;
            if (p.sev != .ok) {
                any = true;
                if (p.sev != .crit) all_crit = false;
            }
        }
    }
    return any and all_crit;
}
