const std = @import("std");
const places = @import("places.zig");
const process = @import("process.zig");
const parser = @import("kube_parser.zig");
const model = @import("kube_model.zig");
const teleport = @import("teleport.zig");

/// How long one kubectl request took, for diagnostics (`zig build load-report`).
pub const Timing = struct {
    label: []const u8,
    ms: i64,
    bytes: usize,
    ok: bool,
};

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
    // Room for a whole error from kubectl and its credential plugin (tsh, aws, gcloud).
    issue: [640]u8 = undefined,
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
    /// The Teleport proxy (from the kubeconfig) when the load stopped because its tsh session
    /// has expired; "" otherwise. The window offers to sign in again.
    teleport_proxy: []const u8 = "",
    /// The tsh that context's kubeconfig runs, to sign in with the same one.
    teleport_tsh: []const u8 = "",
    /// One entry per kubectl request of the last load, in request order.
    timings: []const Timing = &.{},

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

/// The most recent events a snapshot keeps.
pub const max_events = 2000;

const list_request_timeout = "30s";
const list_process_timeout_ms: i64 = 35_000;
/// `/version` decides whether the API server answers at all. When it fails, every other
/// request is stopped, so an unreachable context fails in about ten seconds.
const probe_request_timeout = "8s";
const probe_process_timeout_ms: i64 = 10_000;

const Resource = enum {
    version,
    pods,
    replica_sets,
    config_maps,
    deployments,
    events,
    nodes,
    jobs,
    cron_jobs,
    endpoint_slices,
    services,
    ingresses,
    pod_metrics,
    target_group_bindings,
    stateful_sets,
    daemon_sets,
    persistent_volumes,
    persistent_volume_claims,
    storage_classes,
    hpas,
    vpas,
    node_metrics,
    namespaces,
    secrets,
    helm_secrets,
};

const Request = struct {
    resource: Resource,
    label: []const u8,
    /// kubectl arguments after `--context` and `--request-timeout`. Read-only `get` only.
    args: []const []const u8,
    request_timeout: []const u8 = list_request_timeout,
    process_timeout_ms: i64 = list_process_timeout_ms,
    /// A 404 means the API is not installed: an empty list, not an issue (unless `missing_note`).
    optional: bool = false,
    missing_note: []const u8 = "",
    /// kubectl can echo the objects it formats on stderr (template errors): only an
    /// "Error from server" line is ever surfaced, and the buffers are zeroed before freeing.
    sensitive: bool = false,
};

fn raw(comptime api_path: []const u8) []const []const u8 {
    return &.{ "get", "--raw", api_path };
}

const metrics_note = "metrics.k8s.io is not served; install Metrics Server for live CPU and memory usage";

/// Every request of one load. They all run at once, one thread each; Secrets are never fetched
/// raw. Secrets and ConfigMaps come as the API server's own table (name, type, key count,
/// age), so their contents are never downloaded, not even into kubectl's memory.
const requests = [_]Request{
    .{ .resource = .version, .label = "Kubernetes version", .args = raw("/version"), .request_timeout = probe_request_timeout, .process_timeout_ms = probe_process_timeout_ms },
    .{ .resource = .pods, .label = "Pods", .args = raw("/api/v1/pods") },
    .{ .resource = .replica_sets, .label = "ReplicaSets", .args = raw("/apis/apps/v1/replicasets") },
    .{ .resource = .config_maps, .label = "ConfigMap metadata", .args = &.{ "get", "configmaps", "--all-namespaces", "--no-headers" } },
    .{ .resource = .deployments, .label = "Deployments", .args = raw("/apis/apps/v1/deployments") },
    .{ .resource = .events, .label = "Events", .args = raw("/api/v1/events") },
    .{ .resource = .nodes, .label = "Nodes", .args = raw("/api/v1/nodes") },
    .{ .resource = .jobs, .label = "Jobs", .args = raw("/apis/batch/v1/jobs") },
    .{ .resource = .cron_jobs, .label = "CronJobs", .args = raw("/apis/batch/v1/cronjobs") },
    .{ .resource = .endpoint_slices, .label = "EndpointSlices", .args = raw("/apis/discovery.k8s.io/v1/endpointslices") },
    .{ .resource = .services, .label = "Services", .args = raw("/api/v1/services") },
    .{ .resource = .ingresses, .label = "Ingresses", .args = raw("/apis/networking.k8s.io/v1/ingresses") },
    .{ .resource = .pod_metrics, .label = "Pod metrics", .args = raw("/apis/metrics.k8s.io/v1beta1/pods"), .optional = true, .missing_note = metrics_note },
    .{ .resource = .target_group_bindings, .label = "TargetGroupBindings", .args = raw("/apis/elbv2.k8s.aws/v1beta1/targetgroupbindings"), .optional = true },
    .{ .resource = .stateful_sets, .label = "StatefulSets", .args = raw("/apis/apps/v1/statefulsets") },
    .{ .resource = .daemon_sets, .label = "DaemonSets", .args = raw("/apis/apps/v1/daemonsets") },
    .{ .resource = .persistent_volumes, .label = "PersistentVolumes", .args = raw("/api/v1/persistentvolumes") },
    .{ .resource = .persistent_volume_claims, .label = "PersistentVolumeClaims", .args = raw("/api/v1/persistentvolumeclaims") },
    .{ .resource = .storage_classes, .label = "StorageClasses", .args = raw("/apis/storage.k8s.io/v1/storageclasses") },
    .{ .resource = .hpas, .label = "Horizontal Pod Autoscalers", .args = raw("/apis/autoscaling/v2/horizontalpodautoscalers") },
    .{ .resource = .vpas, .label = "Vertical Pod Autoscalers", .args = raw("/apis/autoscaling.k8s.io/v1/verticalpodautoscalers"), .optional = true },
    .{ .resource = .node_metrics, .label = "Node metrics", .args = raw("/apis/metrics.k8s.io/v1beta1/nodes"), .optional = true },
    .{ .resource = .namespaces, .label = "Namespaces", .args = raw("/api/v1/namespaces") },
    // Helm keeps every release revision in a large Secret. kubectl's template would download them
    // all (about 10 s on a 600-Secret cluster), so those come from the server-rendered table,
    // which never carries Secret contents, and the template handles the rest.
    .{ .resource = .secrets, .label = "Secret metadata", .args = &.{ "get", "secrets", "--all-namespaces", "--field-selector=type!=helm.sh/release.v1", "--no-headers" }, .sensitive = true },
    .{ .resource = .helm_secrets, .label = "Helm release Secret metadata", .args = &.{ "get", "secrets", "--all-namespaces", "--field-selector=type=helm.sh/release.v1", "--no-headers" }, .sensitive = true },
};

fn requestIndex(comptime resource: Resource) usize {
    return comptime for (requests, 0..) |request, index| {
        if (request.resource == resource) break index;
    } else @compileError("no request for " ++ @tagName(resource));
}

const Failure = struct {
    err: anyerror,
    /// kubectl's own explanation, "" when unavailable.
    message: []const u8 = "",
    not_found: bool = false,
};

const Output = union(enum) {
    none,
    version: []const u8,
    nodes: []const model.Node,
    pods: []model.Pod,
    namespaces: []const model.Namespace,
    network: []const model.Network,
    ingresses: parser.IngressList,
    endpoint_slices: []const model.EndpointSlice,
    workloads: []const model.Workload,
    events: []const model.Event,
    config_maps: []const model.ConfigMap,
    secrets: []const model.Secret,
    storage: []const model.Storage,
    autoscalers: []const model.Autoscaler,
    target_group_bindings: []const model.TargetGroupBinding,
    pod_metrics: []model.PodMetric,
    node_metrics: []model.NodeMetric,
};

const Job = struct {
    request: *const Request,
    output: Output = .none,
    failure: ?Failure = null,
    elapsed_ms: i64 = 0,
    bytes: usize = 0,
};

const Shared = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// The snapshot arena: thread-safe, and every job parses straight into it.
    arena: std.mem.Allocator,
    kubectl: []const u8,
    context: []const u8,
    now_unix: i64,
    cancel: ?*const std.atomic.Value(bool),
    /// Set when `/version` fails: the API server is unreachable, so the other jobs stop.
    abort: std.atomic.Value(bool) = .init(false),
};

fn loadContext(gpa: std.mem.Allocator, io: std.Io, requested_context: ?[]const u8, cancel: ?*const std.atomic.Value(bool)) Snapshot {
    var snapshot = Snapshot.init(gpa);
    if (isCancelled(cancel)) return snapshot;
    const kubectl_location = process.locate(io, .kubectl) orelse {
        setIssue(&snapshot, "kubectl was not found in standard " ++ places.system ++ " locations");
        return snapshot;
    };
    snapshot.tool_location = kubectl_location;
    snapshot.kubectl_found = true;
    loadWith(&snapshot, gpa, io, snapshot.toolPath(), requested_context, cancel);
    return snapshot;
}

fn loadWith(snapshot: *Snapshot, gpa: std.mem.Allocator, io: std.Io, kubectl: []const u8, requested_context: ?[]const u8, cancel: ?*const std.atomic.Value(bool)) void {
    const arena = snapshot.arena.allocator();
    const started = std.Io.Clock.awake.now(io);
    defer snapshot.load_ms = started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds();
    snapshot.loaded_at_unix = std.Io.Clock.real.now(io).toSeconds();

    if (runLocal(gpa, io, kubectl, &.{ "config", "view", "-o", "json" })) |output| {
        defer gpa.free(output);
        snapshot.context_items = parser.contexts(arena, output) catch &.{};
        snapshot.contexts = snapshot.context_items.len;
        if (requested_context) |requested| {
            if (requested.len > 0) setContext(snapshot, requested);
        } else for (snapshot.context_items) |item| if (item.current) {
            setContext(snapshot, item.name);
            break;
        };
    } else |err| recordIssue(snapshot, "Kubeconfig contexts", err);

    if (snapshot.context().len == 0) {
        if (runLocal(gpa, io, kubectl, &.{ "config", "current-context" })) |output| {
            defer gpa.free(output);
            setContext(snapshot, std.mem.trim(u8, output, " \t\r\n"));
        } else |err| {
            setIssue(snapshot, @errorName(err));
            return;
        }
    }
    if (snapshot.context().len == 0) {
        setIssue(snapshot, "No current Kubernetes context is configured");
        return;
    }
    if (isCancelled(cancel)) return;
    if (teleportSignedOut(snapshot, gpa, io)) return;

    var shared: Shared = .{
        .gpa = gpa,
        .io = io,
        .arena = arena,
        .kubectl = kubectl,
        .context = snapshot.context(),
        .now_unix = snapshot.loaded_at_unix,
        .cancel = cancel,
    };
    var jobs: [requests.len]Job = undefined;
    for (&jobs, &requests) |*job, *request| job.* = .{ .request = request };
    runAll(&jobs, &shared);

    var timings: std.ArrayList(Timing) = .empty;
    for (jobs) |job| timings.append(arena, .{ .label = job.request.label, .ms = job.elapsed_ms, .bytes = job.bytes, .ok = job.failure == null }) catch {};
    snapshot.timings = timings.items;
    if (isCancelled(cancel)) return;

    const probe = jobs[requestIndex(.version)];
    if (probe.failure) |failure| {
        var buffer: [1024]u8 = undefined;
        const text = if (failure.err == error.Timeout)
            std.fmt.bufPrint(&buffer, "The Kubernetes API for {s} did not answer within {d} s", .{ snapshot.context(), @divTrunc(probe_process_timeout_ms, 1000) })
        else if (failure.message.len > 0)
            std.fmt.bufPrint(&buffer, "Cannot reach the Kubernetes API for {s}: {s}", .{ snapshot.context(), failure.message })
        else
            std.fmt.bufPrint(&buffer, "Cannot reach the Kubernetes API for {s}: {s}", .{ snapshot.context(), @errorName(failure.err) });
        setIssue(snapshot, text catch buffer[0..]);
        return;
    }
    assemble(snapshot, gpa, &jobs);
}

/// For a context that signs in through Teleport: whether its tsh session has expired, in which
/// case the load stops before kubectl runs (each call would make tsh open the browser; see
/// teleport.zig). When tsh cannot say, the load goes on as before.
fn teleportSignedOut(snapshot: *Snapshot, gpa: std.mem.Allocator, io: std.Io) bool {
    const item = for (snapshot.context_items) |item| {
        if (std.mem.eql(u8, item.name, snapshot.context())) break item;
    } else return false;
    if (item.teleport_proxy.len == 0) return false;
    if (teleportSession(gpa, io, item.tsh, item.teleport_proxy, snapshot.loaded_at_unix, null) != .expired) return false;
    snapshot.teleport_proxy = item.teleport_proxy;
    snapshot.teleport_tsh = item.tsh;
    var buffer: [512]u8 = undefined;
    setIssue(snapshot, std.fmt.bufPrint(&buffer, "Your Teleport sign-in to {s} has expired, so {s} was not loaded. Sign in to Teleport again and Kuberdev loads it when you are back.", .{ teleport.host(item.teleport_proxy), snapshot.context() }) catch "Your Teleport sign-in has expired.");
    return true;
}

/// The tsh session for `proxy`, from `tsh status`: local, quick, and never opens a browser.
/// `tsh_command` is the kubeconfig's exec command; a bare "tsh" is looked up on the PATH.
pub fn teleportSession(gpa: std.mem.Allocator, io: std.Io, tsh_command: []const u8, proxy: []const u8, now_unix: i64, cancel: ?*const std.atomic.Value(bool)) teleport.Session {
    const located = process.locate(io, .tsh);
    const tsh = if (std.fs.path.isAbsolute(tsh_command)) tsh_command else if (located) |*l| l.path() else return .unknown;
    var result = process.runCancelable(gpa, io, tsh, &.{ "status", "--format=json" }, .{ .timeout_ms = 8_000, .cancel = cancel }) catch return .unknown;
    defer result.deinit(gpa);
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const state = teleport.session(scratch.allocator(), result.stdout, proxy, now_unix);
    if (state == .unknown and std.mem.indexOf(u8, result.stderr, "Not logged in") != null) return .expired;
    return state;
}

/// Starts one thread per request and joins them all: the load takes as long as the slowest
/// request. A thread that cannot be spawned runs its job inline instead.
fn runAll(jobs: []Job, shared: *Shared) void {
    var threads: [requests.len]?std.Thread = @splat(null);
    for (jobs, 0..) |*job, index| {
        threads[index] = std.Thread.spawn(.{ .stack_size = 4 * 1024 * 1024 }, runJob, .{ job, shared }) catch null;
        if (threads[index] == null) runJob(job, shared);
    }
    for (threads) |thread| if (thread) |t| t.join();
}

fn runJob(job: *Job, shared: *Shared) void {
    const started = std.Io.Clock.awake.now(shared.io);
    job.output = execute(job, shared) catch |err| blk: {
        if (job.failure == null) job.failure = .{ .err = err };
        break :blk .none;
    };
    job.elapsed_ms = started.durationTo(std.Io.Clock.awake.now(shared.io)).toMilliseconds();
    if (job.failure != null and job.request.resource == .version) shared.abort.store(true, .release);
}

fn execute(job: *Job, shared: *Shared) !Output {
    const request = job.request;
    var timeout_buffer: [48]u8 = undefined;
    var argv: [16][]const u8 = undefined;
    argv[0] = "--context";
    argv[1] = shared.context;
    argv[2] = try std.fmt.bufPrint(&timeout_buffer, "--request-timeout={s}", .{request.request_timeout});
    @memcpy(argv[3 .. 3 + request.args.len], request.args);
    var result = try process.runCancelable(shared.gpa, shared.io, shared.kubectl, argv[0 .. 3 + request.args.len], .{
        .timeout_ms = request.process_timeout_ms,
        .cancel = shared.cancel,
        .abort = &shared.abort,
    });
    defer {
        if (request.sensitive) {
            std.crypto.secureZero(u8, result.stdout);
            std.crypto.secureZero(u8, result.stderr);
        }
        result.deinit(shared.gpa);
    }
    job.bytes = result.stdout.len;
    if (result.code != 0) {
        job.failure = .{
            .err = error.CommandFailed,
            .message = try summarizeStderr(shared.arena, result.stderr, request.sensitive),
            .not_found = isNotFound(result.stderr),
        };
        return .none;
    }
    // A child arena per job keeps allocation uncontended; its memory belongs to the snapshot.
    var job_arena: std.heap.ArenaAllocator = .init(shared.arena);
    return parseOutput(request.resource, job_arena.allocator(), result.stdout, shared.now_unix);
}

fn parseOutput(resource: Resource, a: std.mem.Allocator, stdout: []const u8, now_unix: i64) !Output {
    return switch (resource) {
        .version => .{ .version = try parser.version(a, stdout) },
        .nodes => .{ .nodes = try parser.nodes(a, stdout) },
        .pods => .{ .pods = try parser.pods(a, stdout) },
        .namespaces => .{ .namespaces = try parser.namespaces(a, stdout) },
        .services => .{ .network = try parser.services(a, stdout) },
        .ingresses => .{ .ingresses = try parser.ingresses(a, stdout) },
        .endpoint_slices => .{ .endpoint_slices = try parser.endpointSlices(a, stdout) },
        .deployments, .stateful_sets, .daemon_sets, .replica_sets, .jobs, .cron_jobs => .{ .workloads = try parser.workloads(a, stdout) },
        .events => .{ .events = try parser.recentEvents(a, stdout, max_events) },
        .config_maps => .{ .config_maps = try parser.configMapTable(a, stdout, now_unix) },
        .secrets => .{ .secrets = try parser.secretTable(a, stdout, now_unix) },
        .helm_secrets => .{ .secrets = try parser.secretTable(a, stdout, now_unix) },
        .persistent_volumes, .persistent_volume_claims, .storage_classes => .{ .storage = try parser.storage(a, stdout) },
        .hpas, .vpas => .{ .autoscalers = try parser.autoscalers(a, stdout) },
        .target_group_bindings => .{ .target_group_bindings = try parser.targetGroupBindings(a, stdout) },
        .pod_metrics => .{ .pod_metrics = try parser.podUsage(a, stdout) },
        .node_metrics => .{ .node_metrics = try parser.nodeUsage(a, stdout) },
    };
}

fn assemble(snapshot: *Snapshot, gpa: std.mem.Allocator, jobs: []Job) void {
    const arena = snapshot.arena.allocator();
    for (jobs) |job| if (job.failure) |failure| {
        if (job.request.optional and failure.not_found) {
            if (job.request.missing_note.len > 0) recordText(snapshot, job.request.label, job.request.missing_note);
        } else if (failure.message.len > 0) recordText(snapshot, job.request.label, failure.message) else recordIssue(snapshot, job.request.label, failure.err);
    };

    var workloads: std.ArrayList(model.Workload) = .empty;
    var storage_items: std.ArrayList(model.Storage) = .empty;
    var autoscalers: std.ArrayList(model.Autoscaler) = .empty;
    var network_items: std.ArrayList(model.Network) = .empty;
    var secrets: std.ArrayList(model.Secret) = .empty;
    var ingress_network: []const model.Network = &.{};
    for (jobs) |job| switch (job.output) {
        .none => {},
        .version => |value| snapshot.kubernetes_version = value,
        .nodes => |items| snapshot.node_items = items,
        .pods => |items| snapshot.pod_items = items,
        .namespaces => |items| snapshot.namespace_items = items,
        .network => |items| network_items.appendSlice(arena, items) catch {},
        .ingresses => |list| {
            snapshot.ingress_items = list.items;
            ingress_network = list.network;
        },
        .endpoint_slices => |items| snapshot.endpoint_slice_items = items,
        .workloads => {},
        .events => |items| snapshot.event_items = items,
        .config_maps => |items| snapshot.config_map_items = items,
        .secrets => |items| secrets.appendSlice(arena, items) catch {},
        .storage => {},
        .autoscalers => {},
        .target_group_bindings => |items| snapshot.target_group_binding_items = items,
        .pod_metrics => |items| snapshot.pod_metrics = items,
        .node_metrics => |items| snapshot.node_metrics = items,
    };
    // Concatenate in the order the old combined `kubectl get a,b,c` calls returned.
    inline for (.{ .deployments, .stateful_sets, .daemon_sets, .replica_sets, .jobs, .cron_jobs }) |resource| {
        if (jobs[requestIndex(resource)].output == .workloads) workloads.appendSlice(arena, jobs[requestIndex(resource)].output.workloads) catch {};
    }
    inline for (.{ .persistent_volumes, .persistent_volume_claims, .storage_classes }) |resource| {
        if (jobs[requestIndex(resource)].output == .storage) storage_items.appendSlice(arena, jobs[requestIndex(resource)].output.storage) catch {};
    }
    inline for (.{ .hpas, .vpas }) |resource| {
        if (jobs[requestIndex(resource)].output == .autoscalers) autoscalers.appendSlice(arena, jobs[requestIndex(resource)].output.autoscalers) catch {};
    }
    snapshot.vpa_available = jobs[requestIndex(.vpas)].failure == null;
    network_items.appendSlice(arena, ingress_network) catch {};
    std.mem.sort(model.Secret, secrets.items, {}, struct {
        fn lessThan(_: void, left: model.Secret, right: model.Secret) bool {
            return switch (std.mem.order(u8, left.namespace, right.namespace)) {
                .lt => true,
                .gt => false,
                .eq => std.mem.order(u8, left.name, right.name) == .lt,
            };
        }
    }.lessThan);

    snapshot.workload_items = workloads.items;
    snapshot.storage_items = storage_items.items;
    snapshot.autoscaler_items = autoscalers.items;
    snapshot.network_items = network_items.items;
    snapshot.secret_items = secrets.items;

    parser.attachServices(arena, snapshot.pod_items, snapshot.network_items) catch {};
    if (jobs[requestIndex(.pod_metrics)].output == .pod_metrics) parser.applyPodLimits(gpa, jobs[requestIndex(.pod_metrics)].output.pod_metrics, snapshot.pod_items) catch {};
    if (jobs[requestIndex(.node_metrics)].output == .node_metrics) parser.applyNodeAllocatable(jobs[requestIndex(.node_metrics)].output.node_metrics, snapshot.node_items);
    snapshot.alerts = buildAlerts(arena, snapshot.pod_items, snapshot.pod_metrics, snapshot.node_metrics) catch &.{};

    snapshot.nodes = snapshot.node_items.len;
    snapshot.pods = snapshot.pod_items.len;
    snapshot.namespaces = snapshot.namespace_items.len;
    snapshot.workloads = snapshot.workload_items.len;
    snapshot.warnings = countWarnings(snapshot.event_items);
}

fn isNotFound(stderr: []const u8) bool {
    return std.mem.indexOf(u8, stderr, "(NotFound)") != null or
        std.mem.indexOf(u8, stderr, "could not find the requested resource") != null or
        std.mem.indexOf(u8, stderr, "the server doesn't have a resource type") != null;
}

/// One line explaining a kubectl failure. For sensitive requests only an API server error line
/// is used: kubectl can print the objects a template was given, and those must not be kept.
fn summarizeStderr(a: std.mem.Allocator, stderr: []const u8, sensitive: bool) ![]const u8 {
    var chosen: []const u8 = "";
    var plugin: []const u8 = "";
    var done = false;
    var lines = std.mem.tokenizeAny(u8, stderr, "\r\n");
    while (lines.next()) |raw_line| {
        var line = std.mem.trim(u8, raw_line, " \t");
        if (line.len == 0) continue;
        if (sensitive) {
            if (std.mem.indexOf(u8, line, "template") != null) return "";
            if (std.mem.startsWith(u8, line, "Error from server (") and chosen.len == 0) chosen = line;
            continue;
        }
        // klog lines: "E1210 18:07:26.255313   21113 memcache.go:265] message"
        if (line.len > 1 and (line[0] == 'E' or line[0] == 'W' or line[0] == 'I') and std.ascii.isDigit(line[1])) {
            if (std.mem.indexOf(u8, line, "] ")) |end| line = line[end + 2 ..];
        }
        const preferred = std.mem.startsWith(u8, line, "Error from server") or std.mem.startsWith(u8, line, "error:") or std.mem.startsWith(u8, line, "Unable to connect");
        // A credential plugin (tsh, aws, gcloud) writes its own reason before kubectl gives up.
        if (plugin.len == 0 and (std.mem.startsWith(u8, line, "ERROR:") or std.mem.startsWith(u8, line, "An error occurred"))) plugin = line;
        if (preferred and !done) {
            chosen = line;
            done = true;
        } else if (chosen.len == 0) chosen = line;
    }
    // kubectl says only "exec: executable /opt/homebrew/bin/tsh failed with exit code 1": add
    // what the plugin said ("tsh: Having problems with relogin, please use 'tsh login' …").
    const marker = "getting credentials: exec: executable ";
    if (plugin.len > 0 and std.mem.indexOf(u8, chosen, marker) != null) {
        const after = chosen[std.mem.indexOf(u8, chosen, marker).? + marker.len ..];
        const path = after[0 .. std.mem.indexOfScalar(u8, after, ' ') orelse after.len];
        const reason = std.mem.trim(u8, if (std.mem.startsWith(u8, plugin, "ERROR:")) plugin["ERROR:".len..] else plugin, " ");
        return std.fmt.allocPrint(a, "{s} · {s}: {s}", .{ chosen, std.fs.path.basename(path), utf8Prefix(reason, 300) });
    }
    return a.dupe(u8, utf8Prefix(chosen, 300));
}

fn utf8Prefix(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[0..end];
}

/// Runs a local kubectl command (kubeconfig only, no API server).
fn runLocal(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) ![]u8 {
    const result = try process.runCancelable(gpa, io, executable, args, .{ .timeout_ms = 15_000 });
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
    recordText(snapshot, label, @errorName(err));
}

fn recordText(snapshot: *Snapshot, label: []const u8, text: []const u8) void {
    const allocator = snapshot.arena.allocator();
    const message = std.fmt.allocPrint(allocator, "{s}: {s}", .{ label, text }) catch return;
    snapshot.resource_issues.append(allocator, message) catch {};
}

fn setContext(snapshot: *Snapshot, text: []const u8) void {
    snapshot.current_context = snapshot.arena.allocator().dupe(u8, text) catch "";
}

/// Keeps `text` as the snapshot's issue; one too long for it ends in "…".
fn setIssue(snapshot: *Snapshot, text: []const u8) void {
    const ellipsis = "…";
    const cut = text.len > snapshot.issue.len;
    const clipped = utf8Prefix(text, if (cut) snapshot.issue.len - ellipsis.len else text.len);
    @memcpy(snapshot.issue[0..clipped.len], clipped);
    snapshot.issue_len = clipped.len;
    if (cut) {
        @memcpy(snapshot.issue[clipped.len..][0..ellipsis.len], ellipsis);
        snapshot.issue_len += ellipsis.len;
    }
}

test "an issue too long for the snapshot ends in an ellipsis" {
    var snapshot = Snapshot.init(std.testing.allocator);
    defer snapshot.deinit();
    setIssue(&snapshot, "short");
    try std.testing.expectEqualStrings("short", snapshot.issueText());
    const long: [700]u8 = @splat('x');
    setIssue(&snapshot, &long);
    try std.testing.expectEqual(snapshot.issue.len, snapshot.issueText().len);
    try std.testing.expect(std.mem.endsWith(u8, snapshot.issueText(), "x…"));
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

test "ConfigMap contents are never requested" {
    for (requests) |request| {
        for (request.args) |arg| try std.testing.expect(std.mem.indexOf(u8, arg, "/configmaps") == null);
        if (request.resource != .config_maps) continue;
        for (request.args) |arg| try std.testing.expect(!std.mem.eql(u8, arg, "--raw") and !std.mem.eql(u8, arg, "-o"));
    }
}

test "secret requests never fetch Secret objects raw" {
    for (requests) |request| {
        for (request.args) |arg| try std.testing.expect(std.mem.indexOf(u8, arg, "/secrets") == null);
        if (std.mem.eql(u8, request.args[1], "secrets")) {
            try std.testing.expect(request.sensitive);
            for (request.args) |arg| {
                try std.testing.expect(!std.mem.eql(u8, arg, "--raw"));
                try std.testing.expect(!std.mem.eql(u8, arg, "json") and !std.mem.eql(u8, arg, "yaml"));
            }
        }
    }
    const template = parser.secret_template;
    try std.testing.expect(std.mem.indexOf(u8, template, ".stringData") == null);
    // `.data` appears only as the argument of `if` and `len`: never printed.
    var count: usize = 0;
    var rest: []const u8 = template;
    while (std.mem.indexOf(u8, rest, ".data")) |at| : (count += 1) {
        const before = rest[0..at];
        try std.testing.expect(std.mem.endsWith(u8, before, "{{if ") or std.mem.endsWith(u8, before, "{{len "));
        rest = rest[at + ".data".len ..];
    }
    try std.testing.expectEqual(@as(usize, 2), count);
}

test "every request is a read-only get" {
    for (requests) |request| try std.testing.expectEqualStrings("get", request.args[0]);
}

test "a failed credential plugin's own reason is kept" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        "Unable to connect to the server: getting credentials: exec: executable /opt/homebrew/bin/tsh failed with exit code 1 · tsh: Having problems with relogin, please use 'tsh login/tsh kube login' manually",
        try summarizeStderr(a, "ERROR: Having problems with relogin, please use 'tsh login/tsh kube login' manually\n\nUnable to connect to the server: getting credentials: exec: executable /opt/homebrew/bin/tsh failed with exit code 1\n", false),
    );
    try std.testing.expectEqualStrings(
        "Unable to connect to the server: getting credentials: exec: executable aws failed with exit code 255 · aws: An error occurred (ExpiredTokenException) when calling the GetCallerIdentity operation",
        try summarizeStderr(a, "\nAn error occurred (ExpiredTokenException) when calling the GetCallerIdentity operation\nUnable to connect to the server: getting credentials: exec: executable aws failed with exit code 255\n", false),
    );
    // Without a plugin failure the line is as before.
    try std.testing.expectEqualStrings(
        "Unable to connect to the server: context deadline exceeded",
        try summarizeStderr(a, "Unable to connect to the server: context deadline exceeded\n", false),
    );
}

test "stderr summaries prefer the server's error and hide template dumps" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        "Unable to connect to the server: net/http: request canceled (Client.Timeout exceeded while awaiting headers)",
        try summarizeStderr(a, "E1210 18:07:26.255313   21113 memcache.go:265] couldn't get current server API group list\nUnable to connect to the server: net/http: request canceled (Client.Timeout exceeded while awaiting headers)\n", false),
    );
    try std.testing.expectEqualStrings("", try summarizeStderr(a, "Error executing template: boom. Printing more information for debugging the template:\n\tobject given to template engine was:\n\t\tmap[data:map[password:c2VjcmV0]]\n", true));
    try std.testing.expectEqualStrings(
        "Error from server (Forbidden): secrets is forbidden",
        try summarizeStderr(a, "Error from server (Forbidden): secrets is forbidden\n", true),
    );
}

fn writeFakeKubectl(io: std.Io, dir: std.Io.Dir, script: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = "kubectl", .data = script, .flags = .{ .permissions = .executable_file } });
}

test "requests run concurrently and fill the snapshot" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFakeKubectl(io, tmp.dir,
        \\#!/bin/sh
        \\case "$*" in
        \\  *"config view"*) echo '{"current-context":"fake","contexts":[{"name":"fake","context":{"cluster":"c","user":"u"}}],"clusters":[{"name":"c","cluster":{"server":"https://x"}}]}' ;;
        \\  *"/version"*) sleep 0.4; echo '{"gitVersion":"v1.35.0"}' ;;
        \\  *"/api/v1/pods"*) sleep 0.4; echo '{"kind":"PodList","items":[{"metadata":{"name":"web-1","namespace":"shop","labels":{"app":"web"}},"spec":{"containers":[{"image":"web:1"}]},"status":{"phase":"Running"}}]}' ;;
        \\  *"/api/v1/services"*) sleep 0.4; echo '{"kind":"ServiceList","items":[{"metadata":{"name":"web","namespace":"shop"},"spec":{"selector":{"app":"web"},"ports":[{"port":80}]}}]}' ;;
        \\  *"/apis/apps/v1/deployments"*) sleep 0.4; echo '{"kind":"DeploymentList","items":[{"metadata":{"name":"web","namespace":"shop"},"spec":{"replicas":1},"status":{"readyReplicas":1}}]}' ;;
        \\  *"type=helm.sh/release.v1"*) sleep 0.4; echo 'shop   sh.helm.release.v1.web.v1   helm.sh/release.v1   1   3d' ;;
        \\  *"get secrets"*) sleep 0.4; echo 'shop   db   Opaque   2   306d' ;;
        \\  *"get configmaps"*) sleep 0.4; echo 'shop   web-config   3   12d' ;;
        \\  *"verticalpodautoscalers"*|*"metrics.k8s.io"*) echo 'Error from server (NotFound): the server could not find the requested resource' >&2; exit 1 ;;
        \\  *) sleep 0.4; echo '{"kind":"List","items":[]}' ;;
        \\esac
        \\
    );
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPathFile(io, "kubectl", &path_buffer);
    var snapshot = Snapshot.init(std.testing.allocator);
    defer snapshot.deinit();
    const started = std.Io.Clock.awake.now(io);
    loadWith(&snapshot, std.testing.allocator, io, path_buffer[0..length], null, null);
    const elapsed = started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds();

    // 23 requests sleep 0.4 s each: in sequence that is over 9 s.
    try std.testing.expect(elapsed < 4_000);
    try std.testing.expectEqualStrings("fake", snapshot.context());
    try std.testing.expectEqualStrings("v1.35.0", snapshot.kubernetes_version);
    try std.testing.expectEqual(@as(usize, 1), snapshot.pods);
    try std.testing.expectEqualStrings("web", snapshot.pod_items[0].services[0]);
    try std.testing.expectEqualStrings("Deployment", snapshot.workload_items[0].kind);
    try std.testing.expectEqual(@as(usize, 2), snapshot.secret_items.len);
    try std.testing.expectEqual(@as(usize, 2), snapshot.secret_items[0].key_count);
    try std.testing.expectEqual(@as(usize, 1), snapshot.config_map_items.len);
    try std.testing.expectEqual(@as(usize, 3), snapshot.config_map_items[0].key_count);
    try std.testing.expect(!snapshot.vpa_available);
    try std.testing.expectEqual(@as(usize, 0), snapshot.issueText().len);
    // Missing metrics leave one note each for pods and nodes; a missing VPA CRD is silent.
    try std.testing.expectEqual(@as(usize, 1), snapshot.issues().len);
    try std.testing.expectEqual(@as(usize, requests.len), snapshot.timings.len);
    try std.testing.expect(snapshot.load_ms >= 400);
}

test "an unreachable API server fails fast with a clear issue" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFakeKubectl(io, tmp.dir,
        \\#!/bin/sh
        \\case "$*" in
        \\  *"config view"*) echo '{"current-context":"down","contexts":[{"name":"down","context":{"cluster":"c","user":"u"}}],"clusters":[]}' ;;
        \\  *"/version"*) sleep 0.2; echo 'Unable to connect to the server: dial tcp 10.0.0.1:443: i/o timeout' >&2; exit 1 ;;
        \\  *) sleep 30 ;;
        \\esac
        \\
    );
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPathFile(io, "kubectl", &path_buffer);
    var snapshot = Snapshot.init(std.testing.allocator);
    defer snapshot.deinit();
    const started = std.Io.Clock.awake.now(io);
    loadWith(&snapshot, std.testing.allocator, io, path_buffer[0..length], null, null);
    const elapsed = started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds();
    try std.testing.expect(elapsed < 5_000);
    try std.testing.expect(std.mem.indexOf(u8, snapshot.issueText(), "Cannot reach the Kubernetes API for down: Unable to connect to the server") != null);
    try std.testing.expectEqual(@as(usize, 0), snapshot.pods);
}

test "a Teleport context with an expired tsh session stops before kubectl reaches the API" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = dir_buffer[0..try tmp.dir.realPath(io, &dir_buffer)];
    var script_buffer: [4096]u8 = undefined;
    for ([_][]const u8{ "2020-01-01T00:00:00+05:30", "2999-01-01T00:00:00+05:30" }) |until| {
        try tmp.dir.writeFile(io, .{ .sub_path = "tsh", .data = try std.fmt.bufPrint(&script_buffer,
            \\#!/bin/sh
            \\echo '{{"active":{{"profile_url":"https://teleport.example.com:443","valid_until":"{s}"}},"profiles":[]}}'
            \\exit 1
            \\
        , .{until}), .flags = .{ .permissions = .executable_file } });
        tmp.dir.deleteFile(io, "api-called") catch {};
        try writeFakeKubectl(io, tmp.dir, try std.fmt.bufPrint(&script_buffer,
            \\#!/bin/sh
            \\case "$*" in
            \\  *"config view"*) echo '{{"current-context":"tp","contexts":[{{"name":"tp","context":{{"cluster":"c","user":"u"}}}}],"clusters":[],"users":[{{"name":"u","user":{{"exec":{{"command":"{s}/tsh","args":["kube","credentials","--proxy=teleport.example.com:443"]}}}}}}]}}' ;;
            \\  *"/version"*) touch {s}/api-called; echo '{{"gitVersion":"v1.35.0"}}' ;;
            \\  *) touch {s}/api-called; echo '{{"kind":"List","items":[]}}' ;;
            \\esac
            \\
        , .{ dir, dir, dir }));
        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try tmp.dir.realPathFile(io, "kubectl", &path_buffer);
        var snapshot = Snapshot.init(std.testing.allocator);
        defer snapshot.deinit();
        loadWith(&snapshot, std.testing.allocator, io, path_buffer[0..length], null, null);
        const called = if (tmp.dir.access(io, "api-called", .{})) true else |_| false;
        if (until[0] == '2' and until[1] == '0') {
            try std.testing.expectEqualStrings("teleport.example.com:443", snapshot.teleport_proxy);
            try std.testing.expect(std.mem.indexOf(u8, snapshot.issueText(), "Teleport sign-in to teleport.example.com has expired") != null);
            try std.testing.expect(!called);
        } else {
            try std.testing.expectEqualStrings("", snapshot.teleport_proxy);
            try std.testing.expectEqualStrings("v1.35.0", snapshot.kubernetes_version);
            try std.testing.expect(called);
        }
    }
}
