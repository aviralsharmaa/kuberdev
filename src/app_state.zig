//! Kuberdev app state: snapshots, the background loader, graph caches, navigation, and the
//! small services every page uses (trace into the chain, toast, copy, run in the terminal).
//! Pages read and write `State`; they never block the main thread.
const std = @import("std");
const builtin = @import("builtin");
const places = @import("places.zig");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const ui = myzig.ui;
const kubernetes = @import("kubernetes.zig");
const aws = @import("aws.zig");
const topology = @import("topology.zig");
const terminal_workspace = @import("terminal_workspace.zig");
const command_parser = @import("command.zig");
const ui_topology = @import("ui_topology.zig");
const log = @import("log.zig");
const process = @import("process.zig");
const th = @import("ui_theme.zig");
const logos = @import("logos.zig");
const update = @import("update.zig");
const kubeconfigs = @import("kubeconfigs.zig");
const plugins = @import("plugins.zig");
const plugin_jobs = @import("plugin_jobs.zig");
const glance = @import("glance.zig");

pub const Route = enum {
    // at-a-glance pages go here
    needs,
    changes,
    apps,
    overview,
    resources,
    topology,
    aws,
    // dashboards pages go here
    settings,
};
pub const SettingsTab = enum {
    // at-a-glance settings tabs go here
    general,
    clusters,
    environment,
    plugins,
    // dashboards settings tabs go here
};
pub const settings_labels = [_][]const u8{ "General", "Clusters", "Environment", "Plugins" };
/// The rail's sections that fold: Resources, Topology, AWS.
pub const RailSection = enum {
    // at-a-glance rail sections go here
    resources,
    topology,
    aws,
    // dashboards rail sections go here
};
pub const ResTab = enum { pods, nodes, namespaces, network, configmaps, secrets, events, storage, autoscaling, workloads };
pub const res_labels = [_][]const u8{ "Pods", "Nodes", "Namespaces", "Network", "ConfigMaps", "Secrets", "Events", "Storage", "Autoscaling", "Workloads" };
pub const AwsTab = enum { lb, tg, acm, net, dns };
pub const aws_labels = [_][]const u8{ "Load balancers", "Target groups", "Certificates", "VPC · subnets", "Route 53" };
pub const TopoTab = enum { chain, compare };

/// What the chain should show when it next draws: set by `trace*`, consumed by the topology view.
pub const Pending = struct {
    focus: ?[]u8 = null,
    issue: ?[]u8 = null,
    stage: ?topology.Stage = null,
};

pub const SetupStep = enum { welcome, kubeconfig, teleport, create, tour };
pub const Provider = enum { eks, gke, aks, other };

/// The setup guide (pages/setup.zig): shown on the first launch, and from Clusters.
pub const SetupState = struct {
    open: bool = false,
    step: SetupStep = .welcome,
    path: ui.TextBuffer = .{},
    proxy: ui.TextBuffer = .{},
    kube_cluster: ui.TextBuffer = .{},
    provider: Provider = .eks,
    name: ui.TextBuffer = .{},
    region: ui.TextBuffer = .{},
    extra: ui.TextBuffer = .{},
    /// What `refreshSetup` found, in `arena`: the kubeconfig files in use, other kubeconfigs in
    /// ~/.kube, and where each tool is.
    arena: ?std.heap.ArenaAllocator = null,
    at_gen: u64 = 0,
    sources: []const Source = &.{},
    found: []const kubeconfigs.Found = &.{},
    tools: [std.meta.tags(process.Tool).len]?[]const u8 = @splat(null),
};

/// A kubeconfig file kubectl reads: by itself (`default`, `env`), or because it was added here.
pub const Source = struct {
    path: []const u8,
    origin: enum { default, env, added },
    check: kubeconfigs.Check,
};

pub const State = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    window: ?*myzig.Window = null,

    // Data. `gen` bumps whenever a snapshot is replaced; caches compare against it.
    kube: kubernetes.Snapshot,
    cloud: aws.Snapshot,
    gen: u64 = 1,
    kube_loading: bool = false,
    cloud_loading: bool = false,
    kube_done: std.atomic.Value(bool) = .init(true),
    cloud_done: std.atomic.Value(bool) = .init(true),
    closing: std.atomic.Value(bool) = .init(false),
    kube_worker: ?std.Thread = null,
    cloud_worker: ?std.Thread = null,
    ticker: ?std.Thread = null,
    /// Watches `tsh status` after Sign in to Teleport, until the session is valid.
    teleport_worker: ?std.Thread = null,
    teleport_waiting: std.atomic.Value(bool) = .init(false),
    synced_at_ms: i64 = 0,
    ticks: u64 = 0,

    // Navigation.
    route: Route = .overview,
    res_tab: ResTab = .pods,
    aws_tab: AwsTab = .lb,
    topo_tab: TopoTab = .chain,
    rail_min: bool = false,
    ns_buf: [253]u8 = undefined,
    ns_len: usize = 0,
    pending: Pending = .{},

    // Graph caches (rebuilt only when the snapshot or the scope changes).
    full: ?topology.Graph = null,
    full_gen: u64 = 0,
    chain: ?topology.Graph = null,
    chain_gen: u64 = 0,
    chain_scope_buf: [253]u8 = undefined,
    chain_scope_len: usize = 0,

    // Page states.
    topo: ui_topology.View = .{},
    res_filter: [res_labels.len]ui.TextBuffer = @splat(.{}),
    res_table: [res_labels.len]ui.TableState = @splat(.{}),
    res_table2: [res_labels.len]ui.TableState = @splat(.{}),
    aws_filter: ui.TextBuffer = .{},
    aws_table: [aws_labels.len]ui.TableState = @splat(.{}),
    aws_table2: ui.TableState = .{},
    cluster_table: ui.TableState = .{},
    source_table: ui.TableState = .{},
    compare_table: ui.TableState = .{},
    drift_table: ui.TableState = .{},
    ns_select: ui.SelectState = .{},
    /// At a glance (glance.zig): namespaces beyond one, first-seen times, the changes feed, pins, views.
    glance: glance.State = .{},
    ctx_menu_open: bool = false,
    settings_tab: SettingsTab = .general,
    /// Rail sections folded to their heading, kept for the next launch.
    rail_closed: std.EnumSet(RailSection) = .empty,
    /// Slack and SigNoz (plugins.zig), and their requests and alerts (plugin_jobs.zig).
    plugins: plugins.Config = .{},
    plug: plugin_jobs.Ui = .{},
    /// The app icon, an index into `logos.all`.
    icon: usize = logos.default,
    /// The style file chosen in Settings (style.zig); empty when none.
    style_file: [1024]u8 = undefined,
    style_file_len: usize = 0,
    /// A screenshot or scripted run: nothing it does is written to the saved settings or layout.
    ephemeral: bool = false,

    // Updates (update.zig). `update_latest` is set once a newer release is known.
    version: []const u8 = "0.0.0",
    application: ?*myzig.App = null,
    update_auto: bool = true,
    update_latest: ?update.Manifest = null,
    update_phase: enum { idle, checking, downloading, installing } = .idle,
    /// The newer release is downloaded and checked: installing only swaps the app and restarts.
    update_ready: bool = false,
    update_stage: std.atomic.Value(update.Stage) = .init(.downloading),
    /// The last check's outcome, for Settings: "" before the first one.
    update_status: enum { unknown, current, available, not_reached } = .unknown,
    /// Why the last install stopped, in a sentence. "" when none has failed.
    update_error: []const u8 = "",
    update_open: bool = false,
    /// The version the notice has already been shown for, so it opens by itself once a release.
    update_seen_buf: [16]u8 = undefined,
    update_seen_len: usize = 0,
    update_done: std.atomic.Value(bool) = .init(true),
    update_worker: ?std.Thread = null,
    setup: SetupState = .{},
    /// The setup has been seen once (it opens by itself until then).
    setup_done: bool = false,
    /// Kubeconfig files added in the setup (absolute paths), kept in kubeconfigs.txt.
    kubeconfigs: std.ArrayList([]u8) = .empty,
    /// This process's environment at launch, and every environment children were given since
    /// (kept until exit: a child may still be starting with an older one).
    base_env: ?*const std.process.Environ.Map = null,
    child_envs: std.ArrayList(*std.process.Environ.Map) = .empty,

    // Search (⌘K).
    search_open: bool = false,
    search: ui.TextBuffer = .{},
    search_sel: usize = 0,

    // Terminal drawer.
    terminals: terminal_workspace.Workspace,
    term_open: bool = false,
    term_split: f32 = 68,

    // Toast.
    toast_buf: [256]u8 = undefined,
    toast_len: usize = 0,
    toast_until_ms: i64 = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) State {
        return .{
            .gpa = gpa,
            .io = io,
            .kube = kubernetes.Snapshot.init(gpa),
            .cloud = aws.Snapshot.init(gpa),
            .terminals = terminal_workspace.Workspace.init(gpa, io),
        };
    }

    pub fn deinit(s: *State) void {
        log.info("app", "shutting down", .{});
        s.closing.store(true, .release);
        if (s.ticker) |t| t.join();
        s.ticker = null;
        if (s.teleport_worker) |t| t.join();
        s.teleport_worker = null;
        if (s.kube_worker) |t| t.join();
        s.kube_worker = null;
        if (s.cloud_worker) |t| t.join();
        s.cloud_worker = null;
        if (s.update_worker) |t| t.join();
        s.update_worker = null;
        if (!s.update_done.load(.acquire)) mainthread.runUntil(&s.update_done);
        if (!s.kube_done.load(.acquire)) mainthread.runUntil(&s.kube_done);
        if (!s.cloud_done.load(.acquire)) mainthread.runUntil(&s.cloud_done);
        s.plug.deinit(s.gpa);
        s.dropGraphs();
        s.topo.deinit(s.gpa);
        s.freePending();
        s.terminals.deinit();
        s.kube.deinit();
        s.cloud.deinit();
        process.setChildEnvironment(null);
        for (s.child_envs.items) |m| {
            m.deinit();
            s.gpa.destroy(m);
        }
        s.child_envs.deinit(s.gpa);
        for (s.kubeconfigs.items) |p| s.gpa.free(p);
        s.kubeconfigs.deinit(s.gpa);
        if (s.setup.arena) |*a| a.deinit();
    }

    pub fn nowMs(s: *const State) i64 {
        return std.Io.Clock.real.now(s.io).toMilliseconds();
    }

    pub fn redraw(s: *State) void {
        if (s.window) |w| w.redraw();
    }

    // ---- namespace filter ("" = all namespaces) ----

    pub fn namespace(s: *const State) []const u8 {
        return s.ns_buf[0..s.ns_len];
    }

    pub fn setNamespace(s: *State, ns: []const u8) void {
        const n = @min(ns.len, s.ns_buf.len);
        @memcpy(s.ns_buf[0..n], ns[0..n]);
        s.ns_len = n;
    }

    pub fn inNamespace(s: *const State, ns: []const u8) bool {
        if (s.glance.multi()) return s.glance.scope.has(ns);
        return s.ns_len == 0 or std.mem.eql(u8, ns, s.namespace());
    }

    // ---- graphs ----

    fn dropGraphs(s: *State) void {
        if (s.full) |*g| g.deinit();
        s.full = null;
        if (s.chain) |*g| g.deinit();
        s.chain = null;
    }

    /// The chain of every namespace: Overview signals, search, compare.
    pub fn fullGraph(s: *State) ?*topology.Graph {
        if (s.full == null or s.full_gen != s.gen) {
            if (s.full) |*g| g.deinit();
            const t0 = log.nowMs();
            s.full = topology.build(s.gpa, &s.kube, &s.cloud, "") catch |e| blk: {
                log.err("topo", "building the all-namespaces chain failed: {s}", .{@errorName(e)});
                break :blk null;
            };
            if (s.full) |*g| log.info("topo", "chain built · all namespaces · {d} objects · {d} links · {d} issues · {d} ms", .{ g.nodes.len, g.edges.len, g.issues.len, log.nowMs() - t0 });
            s.full_gen = s.gen;
        }
        return if (s.full) |*g| g else null;
    }

    /// The chain the Topology page shows: scoped to the namespace filter.
    pub fn chainGraph(s: *State) ?*topology.Graph {
        if (s.ns_len == 0) return s.fullGraph();
        const same_scope = std.mem.eql(u8, s.chain_scope_buf[0..s.chain_scope_len], s.namespace());
        if (s.chain == null or s.chain_gen != s.gen or !same_scope) {
            if (s.chain) |*g| g.deinit();
            const t0 = log.nowMs();
            s.chain = topology.build(s.gpa, &s.kube, &s.cloud, s.namespace()) catch |e| blk: {
                log.err("topo", "building the chain for ns/{s} failed: {s}", .{ s.namespace(), @errorName(e) });
                break :blk null;
            };
            if (s.chain) |*g| log.info("topo", "chain built · ns/{s} · {d} objects · {d} links · {d} issues · {d} ms", .{ s.namespace(), g.nodes.len, g.edges.len, g.issues.len, log.nowMs() - t0 });
            s.chain_gen = s.gen;
            @memcpy(s.chain_scope_buf[0..s.ns_len], s.namespace());
            s.chain_scope_len = s.ns_len;
        }
        return if (s.chain) |*g| g else null;
    }

    // ---- navigation ----

    fn freePending(s: *State) void {
        if (s.pending.focus) |p| s.gpa.free(p);
        if (s.pending.issue) |p| s.gpa.free(p);
        s.pending = .{};
    }

    pub fn go(s: *State, route: Route) void {
        s.route = route;
        s.ctx_menu_open = false;
        if (s.setup.open) s.closeSetup();
    }

    /// Opens an object in the chain. Widens the scope to all namespaces when the object is
    /// outside the current one.
    pub fn trace(s: *State, id: []const u8) void {
        log.info("nav", "trace {s} in the chain", .{id});
        s.freePending();
        s.pending.focus = s.gpa.dupe(u8, id) catch null;
        if (s.ns_len != 0) if (s.chainGraph()) |g| if (g.find(id) == null) {
            s.setNamespace("");
            s.toast("Scope widened to all namespaces to reach the object");
        };
        s.route = .topology;
        s.topo_tab = .chain;
    }

    /// Traces an issue path in the chain.
    pub fn traceIssue(s: *State, issue_id: []const u8) void {
        log.info("nav", "trace issue {s}", .{issue_id});
        s.freePending();
        s.pending.issue = s.gpa.dupe(u8, issue_id) catch null;
        if (s.ns_len != 0) if (s.chainGraph()) |g| {
            var found = false;
            for (g.issues) |i| if (std.mem.eql(u8, i.id, issue_id)) {
                found = true;
            };
            if (!found) {
                s.setNamespace("");
                s.toast("Scope widened to all namespaces to trace the issue");
            }
        };
        s.route = .topology;
        s.topo_tab = .chain;
    }

    pub fn traceStage(s: *State, stage: topology.Stage) void {
        log.info("nav", "open the chain at hop {s}", .{@tagName(stage)});
        s.freePending();
        s.pending.stage = stage;
        s.route = .topology;
        s.topo_tab = .chain;
    }

    // ---- services ----

    pub fn toast(s: *State, msg: []const u8) void {
        const n = @min(msg.len, s.toast_buf.len);
        @memcpy(s.toast_buf[0..n], msg[0..n]);
        s.toast_len = n;
        // Long enough to read: 2.4 s, and more for a sentence that explains something.
        s.toast_until_ms = s.nowMs() + 2400 + @as(i64, @intCast(@min(n, 200))) * 25;
    }

    pub fn toastText(s: *const State) ?[]const u8 {
        if (s.toast_len == 0 or s.nowMs() > s.toast_until_ms) return null;
        return s.toast_buf[0..s.toast_len];
    }

    /// Copies a block of text (an object or an issue written out), naming it in the toast.
    pub fn copyText(s: *State, c: *ui.Context, text: []const u8, what: []const u8) void {
        c.clipboard.write(c.clipboard.ctx, text);
        var buf: [160]u8 = undefined;
        s.toast(std.fmt.bufPrint(&buf, "Copied {s} as text · paste it into a chat or a ticket", .{what}) catch "Copied");
    }

    pub fn copy(s: *State, c: *ui.Context, text: []const u8) void {
        c.clipboard.write(c.clipboard.ctx, text);
        var buf: [256]u8 = undefined;
        s.toast(std.fmt.bufPrint(&buf, "Copied · {s}", .{text}) catch "Copied");
    }

    /// Runs a read-only command in the terminal drawer, opening it. Mutations need confirmation
    /// in the terminal itself; Kuberdev only ever offers read-only commands here.
    pub fn runInTerminal(s: *State, cmd: []const u8) void {
        if (command_parser.parse(cmd)) |parsed| {
            if (parsed.requires_confirmation) {
                log.warn("term", "refused to run a mutating command from a button: {s}", .{cmd});
                s.toast("This command changes something. Type it in the terminal yourself.");
                return;
            }
        } else |_| {}
        log.info("term", "run {s}", .{cmd});
        s.term_open = true;
        s.terminals.ensureTab();
        s.terminals.send(cmd);
        s.terminals.send("\r");
    }

    /// Signs in to the Teleport proxy of a context that stopped loading because its session
    /// expired. `tsh login` runs in the terminal, which keeps it alive while the browser signs
    /// in and lets it ask for a password or code; meanwhile `tsh status` is watched, and the
    /// context loads again once the session is valid.
    pub fn signInTeleport(s: *State) void {
        const proxy = s.kube.teleport_proxy;
        if (proxy.len == 0) return;
        const tsh = if (s.kube.teleport_tsh.len > 0 and std.mem.indexOfAny(u8, s.kube.teleport_tsh, " '\"") == null) s.kube.teleport_tsh else "tsh";
        var buf: [600]u8 = undefined;
        const cmd = std.fmt.bufPrint(&buf, "{s} login --proxy={s}", .{ tsh, proxy }) catch return;
        log.info("kube", "signing in to Teleport {s}", .{proxy});
        s.term_open = true;
        s.terminals.ensureTab();
        s.terminals.send(cmd);
        s.terminals.send("\r");
        s.toast("Signing in to Teleport in the terminal · finish in your browser");
        if (s.teleport_waiting.load(.acquire)) return;
        if (s.teleport_worker) |t| t.join();
        s.teleport_worker = null;
        const w = s.gpa.create(TeleportWait) catch return;
        w.* = .{ .state = s };
        w.proxy_len = @min(proxy.len, w.proxy.len);
        @memcpy(w.proxy[0..w.proxy_len], proxy[0..w.proxy_len]);
        w.tsh_len = @min(s.kube.teleport_tsh.len, w.tsh.len);
        @memcpy(w.tsh[0..w.tsh_len], s.kube.teleport_tsh[0..w.tsh_len]);
        s.teleport_waiting.store(true, .release);
        s.teleport_worker = std.Thread.spawn(.{}, TeleportWait.run, .{w}) catch {
            s.teleport_waiting.store(false, .release);
            s.gpa.destroy(w);
            return;
        };
    }

    const TeleportWait = struct {
        state: *State,
        proxy: [256]u8 = undefined,
        proxy_len: usize = 0,
        tsh: [1024]u8 = undefined,
        tsh_len: usize = 0,

        /// Every two seconds for up to ten minutes; stops when the app closes.
        fn run(w: *TeleportWait) void {
            const s = w.state;
            defer {
                s.teleport_waiting.store(false, .release);
                s.gpa.destroy(w);
            }
            var waited: u32 = 0;
            while (waited < 600) : (waited += 2) {
                for (0..2) |_| {
                    if (s.closing.load(.acquire)) return;
                    s.io.sleep(.fromMilliseconds(1000), .awake) catch return;
                }
                const now = std.Io.Clock.real.now(s.io).toSeconds();
                if (kubernetes.teleportSession(s.gpa, s.io, w.tsh[0..w.tsh_len], w.proxy[0..w.proxy_len], now, &s.closing) == .valid) {
                    log.info("kube", "Teleport session is valid again", .{});
                    _ = mainthread.post(s, signedIn);
                    return;
                }
            }
            log.info("kube", "stopped waiting for the Teleport sign-in", .{});
        }

        fn signedIn(raw: ?*anyopaque) callconv(.c) void {
            const s: *State = @ptrCast(@alignCast(raw));
            if (s.closing.load(.acquire) or s.kube.teleport_proxy.len == 0 or s.kube_loading) return;
            s.toast("Signed in to Teleport · loading the cluster");
            s.startKube(if (s.kube.context().len > 0) s.kube.context() else null);
        }
    };

    /// Types a command into the terminal drawer without running it: the person reads it and
    /// presses Return. For the setup's commands, which sign in or write a kubeconfig.
    pub fn typeInTerminal(s: *State, cmd: []const u8) void {
        log.info("term", "typed {s}", .{cmd});
        s.term_open = true;
        s.terminals.ensureTab();
        s.terminals.send(cmd);
        s.toast("Typed in the terminal below · press Return to run it");
    }

    // ---- setup and kubeconfig files ----

    fn homeDir() []const u8 {
        return process.environmentValue("HOME") orelse "";
    }

    pub fn openSetup(s: *State, step: SetupStep) void {
        s.setup.open = true;
        s.setup.step = step;
        s.ctx_menu_open = false;
        s.refreshSetup();
    }

    /// Closes the setup; it no longer opens by itself.
    pub fn closeSetup(s: *State) void {
        s.setup.open = false;
        if (!s.setup_done) {
            s.setup_done = true;
            s.saveSettings();
        }
    }

    /// The kubeconfig files kubectl reads now, checked again after each cluster load.
    pub fn kubeSources(s: *State) []const Source {
        if (s.setup.arena == null or s.setup.at_gen != s.gen) s.refreshSetup();
        return s.setup.sources;
    }

    pub fn tool(s: *const State, t: process.Tool) ?[]const u8 {
        return s.setup.tools[@backingInt(t)];
    }

    /// Checks the kubeconfig files in use and in ~/.kube, and finds the tools, again.
    pub fn refreshSetup(s: *State) void {
        if (s.setup.arena) |*a| a.deinit();
        s.setup.arena = std.heap.ArenaAllocator.init(s.gpa);
        s.setup.at_gen = s.gen;
        const a = s.setup.arena.?.allocator();
        const env = if (s.base_env) |m| m.get("KUBECONFIG") orelse "" else process.environmentValue("KUBECONFIG") orelse "";
        var list: std.ArrayList(Source) = .empty;
        const defaults = kubeconfigs.defaults(a, homeDir(), env) catch &.{};
        for (defaults) |p| list.append(a, .{ .path = p, .origin = if (env.len > 0) .env else .default, .check = kubeconfigs.check(a, s.io, p) }) catch {};
        for (s.kubeconfigs.items) |p| {
            if (kubeconfigs.contains(defaults, p)) continue;
            list.append(a, .{ .path = p, .origin = .added, .check = kubeconfigs.check(a, s.io, p) }) catch {};
        }
        s.setup.sources = list.items;
        var used: std.ArrayList([]const u8) = .empty;
        for (list.items) |x| used.append(a, x.path) catch {};
        s.setup.found = kubeconfigs.found(a, s.io, homeDir(), used.items) catch &.{};
        for (std.meta.tags(process.Tool), 0..) |t, i| {
            s.setup.tools[i] = if (process.locate(s.io, t)) |*l| a.dupe(u8, l.path()) catch null else null;
        }
    }

    /// Adds a kubeconfig file by path ("~/" allowed) after checking it is one; reloads.
    pub fn addKubeconfig(s: *State, raw: []const u8) bool {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var tbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var msg: [std.Io.Dir.max_path_bytes + 96]u8 = undefined;
        const path = kubeconfigs.expand(&buf, homeDir(), raw) orelse return false;
        if (path.len == 0) {
            s.toast("Type the path of a kubeconfig file, or choose one");
            return false;
        }
        if (!std.fs.path.isAbsolute(path)) {
            s.toast("Use the full path, like ~/.kube/staging.yaml");
            return false;
        }
        const shown = kubeconfigs.tilde(&tbuf, homeDir(), path);
        for (s.kubeSources()) |x| if (std.mem.eql(u8, x.path, path)) {
            s.toast(std.fmt.bufPrint(&msg, "Already in use · {s}", .{shown}) catch "Already in use");
            return false;
        };
        if (s.kubeconfigs.items.len >= kubeconfigs.max_added) {
            s.toast("Up to 32 files can be added. Remove one first.");
            return false;
        }
        var cbuf: [32]u8 = undefined;
        const ch = kubeconfigs.check(s.gpa, s.io, path);
        if (ch != .contexts) {
            s.toast(std.fmt.bufPrint(&msg, "Not added · {s}: {s}", .{ shown, ch.text(&cbuf) }) catch "Not added");
            return false;
        }
        const owned = s.gpa.dupe(u8, path) catch return false;
        s.kubeconfigs.append(s.gpa, owned) catch {
            s.gpa.free(owned);
            return false;
        };
        log.info("setup", "added a kubeconfig with {d} contexts", .{ch.contexts});
        s.kubeconfigsChanged(s.kube.context());
        s.toast(std.fmt.bufPrint(&msg, "Added {s} · {s} · reloading", .{ shown, ch.text(&cbuf) }) catch "Added");
        return true;
    }

    pub fn removeKubeconfig(s: *State, path: []const u8) void {
        for (s.kubeconfigs.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) {
            s.gpa.free(s.kubeconfigs.orderedRemove(i));
            log.info("setup", "removed an added kubeconfig", .{});
            // Its contexts are gone: load kubectl's current context.
            s.kubeconfigsChanged(null);
            s.toast("Removed · Kuberdev no longer reads that file");
            return;
        };
    }

    /// Saves the list, gives children the new KUBECONFIG, and loads the cluster again.
    fn kubeconfigsChanged(s: *State, context: ?[]const u8) void {
        s.saveKubeconfigs();
        s.applyEnvironment();
        s.refreshSetup();
        const ctx = if (context) |c| if (c.len > 0) s.gpa.dupe(u8, c) catch null else null else null;
        defer if (ctx) |c| s.gpa.free(c);
        s.startKube(ctx);
    }

    /// Opens the file panel after this frame, and adds what is chosen.
    pub fn pickKubeconfig(s: *State) void {
        _ = mainthread.post(s, pickMain);
    }

    fn pickMain(ctx: ?*anyopaque) callconv(.c) void {
        const s: *State = @ptrCast(@alignCast(ctx.?));
        var dbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const dir = std.fmt.bufPrint(&dbuf, "{s}/.kube", .{homeDir()}) catch "";
        const paths = (myzig.dialog.open(s.gpa, .{
            .title = "Choose kubeconfig files",
            .button = "Add",
            .message = "Kuberdev keeps the path of each file. It never copies or changes them.",
            .directory = dir,
            .multiple = true,
            .show_hidden = true,
        }) catch null) orelse return;
        defer myzig.dialog.freePaths(s.gpa, paths);
        for (paths) |p| _ = s.addKubeconfig(p);
        s.redraw();
    }

    pub fn loadKubeconfigs(s: *State) void {
        var pbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = kubeconfigs.listPath(&pbuf, homeDir()) orelse return;
        const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(64 << 10)) catch return;
        defer s.gpa.free(bytes);
        const list = kubeconfigs.parseList(s.gpa, bytes) catch return;
        defer s.gpa.free(list);
        for (list) |p| s.kubeconfigs.append(s.gpa, p) catch s.gpa.free(p);
        if (list.len > 0) log.info("setup", "{d} added kubeconfig files", .{list.len});
    }

    fn saveKubeconfigs(s: *State) void {
        if (s.ephemeral) return;
        var pbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = kubeconfigs.listPath(&pbuf, homeDir()) orelse return;
        std.Io.Dir.cwd().createDirPath(s.io, std.fs.path.dirname(path) orelse return) catch return;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(s.gpa);
        out.appendSlice(s.gpa, "# Kubeconfig files Kuberdev reads besides ~/.kube/config or $KUBECONFIG. Paths only.\n") catch return;
        for (s.kubeconfigs.items) |p| out.print(s.gpa, "{s}\n", .{p}) catch return;
        std.Io.Dir.cwd().writeFile(s.io, .{ .sub_path = path, .data = out.items }) catch |e| log.warn("setup", "could not save the kubeconfig list: {s}", .{@errorName(e)});
    }

    /// The environment kubectl, aws and new terminal tabs get: the launch environment, a PATH
    /// that finds exec plugins (aws, tsh, gke-gcloud-auth-plugin, kubelogin) when Finder
    /// started the app, and KUBECONFIG with the added files.
    pub fn applyEnvironment(s: *State) void {
        const base = s.base_env orelse return;
        const map = s.gpa.create(std.process.Environ.Map) catch return;
        map.* = base.clone(s.gpa) catch {
            s.gpa.destroy(map);
            return;
        };
        s.child_envs.append(s.gpa, map) catch {
            map.deinit();
            s.gpa.destroy(map);
            return;
        };
        if (process.searchPath(s.gpa, homeDir(), base.get("PATH") orelse "")) |path| {
            defer s.gpa.free(path);
            map.put("PATH", path) catch {};
        } else |_| {}
        const kc = kubeconfigs.value(s.gpa, homeDir(), base.get("KUBECONFIG") orelse "", s.kubeconfigs.items) catch null;
        defer if (kc) |v| s.gpa.free(v);
        if (kc) |v| map.put("KUBECONFIG", v) catch {};
        process.setChildEnvironment(map);
        s.terminals.setKubeconfig(kc);
    }

    // ---- loading ----

    const Job = struct {
        state: *State,
        kind: enum { kube, cloud },
        context: ?[]u8 = null,
        profile: ?[]u8 = null,
        region: ?[]u8 = null,
        kube: ?kubernetes.Snapshot = null,
        cloud: ?aws.Snapshot = null,

        fn run(job: *Job) void {
            const s = job.state;
            switch (job.kind) {
                .kube => job.kube = if (job.context) |ctx| kubernetes.loadForCancelable(s.gpa, s.io, ctx, &s.closing) else kubernetes.loadCancelable(s.gpa, s.io, &s.closing),
                .cloud => job.cloud = if (job.profile != null and job.region != null) aws.loadForCancelable(s.gpa, s.io, job.profile.?, job.region.?, &s.closing) else aws.loadCancelable(s.gpa, s.io, &s.closing),
            }
            if (!mainthread.post(job, deliver)) job.discard();
        }

        fn discard(job: *Job) void {
            const s = job.state;
            if (job.kube) |*k| k.deinit();
            if (job.cloud) |*a| a.deinit();
            job.freeInputs();
            const done = if (job.kind == .kube) &s.kube_done else &s.cloud_done;
            s.gpa.destroy(job);
            done.store(true, .release);
        }

        fn freeInputs(job: *Job) void {
            const gpa = job.state.gpa;
            if (job.context) |v| gpa.free(v);
            if (job.profile) |v| gpa.free(v);
            if (job.region) |v| gpa.free(v);
            job.context = null;
            job.profile = null;
            job.region = null;
        }

        fn deliver(raw: ?*anyopaque) callconv(.c) void {
            const job: *Job = @ptrCast(@alignCast(raw));
            const s = job.state;
            const kind = job.kind;
            if (kind == .kube) {
                if (s.kube_worker) |t| t.join();
                s.kube_worker = null;
            } else {
                if (s.cloud_worker) |t| t.join();
                s.cloud_worker = null;
            }
            if (s.closing.load(.acquire)) return job.discard();
            if (job.kube) |*k| logKube(k);
            if (job.cloud) |*a| logCloud(a);
            if (job.kube) |snapshot| {
                s.dropGraphs();
                s.kube.deinit();
                s.kube = snapshot;
                job.kube = null;
                s.kube_loading = false;
                s.gen +%= 1;
                s.synced_at_ms = s.nowMs();
                s.terminals.setContext(s.kube.context());
                if (s.ns_len != 0) {
                    var found = false;
                    for (s.kube.namespace_items) |n| if (std.mem.eql(u8, n.name, s.namespace())) {
                        found = true;
                    };
                    if (!found) s.setNamespace("");
                }
                // EKS: load the AWS edge in the cluster's own region.
                if (eksRegion(s.currentServer())) |region| {
                    if (!std.mem.eql(u8, region, s.cloud.region) and s.cloud_done.load(.acquire)) s.startCloud(s.cloud.selected_profile, region);
                }
            }
            if (job.cloud) |snapshot| {
                s.dropGraphs();
                s.cloud.deinit();
                s.cloud = snapshot;
                job.cloud = null;
                s.cloud_loading = false;
                s.gen +%= 1;
            }
            s.redraw();
            job.discard();
        }
    };

    /// The API server URL of the current context, from the kubeconfig.
    pub fn currentServer(s: *const State) []const u8 {
        for (s.kube.context_items) |ctx| if (ctx.current or std.mem.eql(u8, ctx.name, s.kube.context())) return ctx.server;
        return "";
    }

    /// Loads the current (or the given) Kubernetes context in the background.
    pub fn startKube(s: *State, context: ?[]const u8) void {
        if (!s.kube_done.load(.acquire)) {
            log.info("kube", "a cluster load is already running", .{});
            return;
        }
        log.info("kube", "loading {s}", .{context orelse "the current context"});
        if (s.kube_worker) |t| t.join();
        s.kube_worker = null;
        const job = s.gpa.create(Job) catch return;
        job.* = .{ .state = s, .kind = .kube };
        if (context) |ctx| job.context = s.gpa.dupe(u8, ctx) catch null;
        s.kube_done.store(false, .release);
        s.kube_loading = true;
        s.kube_worker = std.Thread.spawn(.{}, Job.run, .{job}) catch {
            s.kube_loading = false;
            job.discard();
            return;
        };
    }

    /// Loads the AWS inventory in the background (profile and region "" = defaults).
    pub fn startCloud(s: *State, profile: []const u8, region: []const u8) void {
        if (!s.cloud_done.load(.acquire)) {
            log.info("aws", "an AWS load is already running", .{});
            return;
        }
        log.info("aws", "loading profile {s} · region {s}", .{ if (profile.len > 0) profile else "default", if (region.len > 0) region else "default" });
        if (s.cloud_worker) |t| t.join();
        s.cloud_worker = null;
        const job = s.gpa.create(Job) catch return;
        job.* = .{ .state = s, .kind = .cloud };
        if (profile.len > 0 and region.len > 0) {
            job.profile = s.gpa.dupe(u8, profile) catch null;
            job.region = s.gpa.dupe(u8, region) catch null;
        }
        s.cloud_done.store(false, .release);
        s.cloud_loading = true;
        s.cloud_worker = std.Thread.spawn(.{}, Job.run, .{job}) catch {
            s.cloud_loading = false;
            job.discard();
            return;
        };
    }

    /// Kubernetes and AWS load at the same time: the slower one never holds the other back.
    pub fn startAll(s: *State) void {
        s.startKube(null);
        s.startCloud("", "");
    }

    pub fn switchContext(s: *State, context: []const u8) void {
        log.info("kube", "switch context to {s}", .{context});
        s.ctx_menu_open = false;
        s.setNamespace("");
        s.startKube(context);
        var buf: [256]u8 = undefined;
        s.toast(std.fmt.bufPrint(&buf, "Context → {s}", .{context}) catch "Switching context");
    }

    // ---- settings ----

    /// ~/Library/Application Support/Kuberdev/settings.tsv: one "name<TAB>value" per line.
    /// Appearance, app icon, the update check, whether the setup was seen and the folded rail
    /// sections; never anything about clusters or credentials (plugins keep theirs apart).
    fn settingsPath(buf: []u8) ?[]const u8 {
        const home = std.c.getenv("HOME") orelse return null;
        return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/settings.tsv", .{std.mem.span(home)}) catch null;
    }

    pub fn loadSettings(s: *State) void {
        plugin_jobs.load(s);
        var pbuf: [1024]u8 = undefined;
        const path = settingsPath(&pbuf) orelse return;
        const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(64 << 10)) catch return;
        defer s.gpa.free(bytes);
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            var f = std.mem.splitScalar(u8, line, '\t');
            const name = f.next() orelse continue;
            const value = std.mem.trim(u8, f.rest(), " \r");
            if (std.mem.eql(u8, name, "theme")) if (std.meta.stringToEnum(th.Mode, value)) |m| {
                th.chosen_mode = m;
                th.chosen_mode = m;
                th.set(m);
            };
            if (std.mem.eql(u8, name, "icon")) if (logos.find(value)) |i| {
                s.icon = i;
            };
            if (std.mem.eql(u8, name, "style") and value.len <= s.style_file.len) {
                @memcpy(s.style_file[0..value.len], value);
                s.style_file_len = value.len;
            }
            if (std.mem.eql(u8, name, "updates")) s.update_auto = !std.mem.eql(u8, value, "off");
            if (std.mem.eql(u8, name, "setup")) s.setup_done = std.mem.eql(u8, value, "done");
            if (std.mem.eql(u8, name, "rail_closed")) {
                var it = std.mem.splitScalar(u8, value, ',');
                while (it.next()) |sec| if (std.meta.stringToEnum(RailSection, sec)) |r| s.rail_closed.insert(r);
            }
            if (std.mem.eql(u8, name, "update_seen") and value.len <= s.update_seen_buf.len) {
                @memcpy(s.update_seen_buf[0..value.len], value);
                s.update_seen_len = value.len;
            }
        }
        log.info("app", "settings loaded · {s} appearance · icon {s}", .{ @tagName(th.mode), logos.all[s.icon].slug });
    }

    /// Switches the appearance now and remembers it for the next launch.
    pub fn setTheme(s: *State, m: th.Mode) void {
        if (th.mode == m) return;
        th.set(m);
        log.info("app", "appearance → {s}", .{@tagName(m)});
        s.saveSettings();
    }

    /// Switches the app icon now (the rail and the Dock) and remembers it for the next launch.
    pub fn setIcon(s: *State, i: usize) void {
        if (s.icon == i and logos.custom == null) return;
        s.icon = i;
        logos.custom = null;
        logos.showInDock(i);
        log.info("app", "app icon → {s}", .{logos.all[i].slug});
        s.saveSettings();
    }

    /// Makes `path` (empty: none) the style file and remembers it for the next launch.
    pub fn setStyleFile(s: *State, path: []const u8) void {
        const n = @min(path.len, s.style_file.len);
        @memcpy(s.style_file[0..n], path[0..n]);
        s.style_file_len = n;
        s.saveSettings();
    }

    // Features keep their own settings file; do not add keys here.
    fn saveSettings(s: *State) void {
        if (s.ephemeral) return;
        var pbuf: [1024]u8 = undefined;
        const path = settingsPath(&pbuf) orelse return;
        const dir = std.fs.path.dirname(path) orelse return;
        std.Io.Dir.cwd().createDirPath(s.io, dir) catch return;
        var file = std.Io.Dir.cwd().createFile(s.io, path, .{}) catch |e| {
            log.warn("app", "could not save settings: {s}", .{@errorName(e)});
            return;
        };
        defer file.close(s.io);
        var closed_buf: [64]u8 = undefined;
        var closed: std.ArrayList(u8) = .initBuffer(&closed_buf);
        var it = s.rail_closed.iterator();
        while (it.next()) |r| {
            if (closed.items.len > 0) closed.appendBounded(',') catch {};
            closed.appendSliceBounded(@tagName(r)) catch {};
        }
        var buf: [2048]u8 = undefined;
        file.writeStreamingAll(s.io, std.fmt.bufPrint(&buf, "theme\t{s}\nicon\t{s}\nupdates\t{s}\nupdate_seen\t{s}\nsetup\t{s}\nrail_closed\t{s}\nstyle\t{s}\n", .{
            @tagName(th.chosen_mode),                logos.all[s.icon].slug,              if (s.update_auto) "on" else "off",
            s.update_seen_buf[0..s.update_seen_len], if (s.setup_done) "done" else "new", closed.items,
            s.style_file[0..s.style_file_len],
        }) catch return) catch {};
    }

    /// Folds a rail section to its heading, or opens it, and remembers it for the next launch.
    pub fn toggleRailSection(s: *State, r: RailSection) void {
        s.rail_closed.toggle(r);
        log.info("nav", "rail {s} {s}", .{ @tagName(r), if (s.rail_closed.contains(r)) "folded" else "opened" });
        s.saveSettings();
    }

    /// Opens Settings at a tab.
    pub fn openSettings(s: *State, tab: SettingsTab) void {
        s.go(.settings);
        s.settings_tab = tab;
    }

    // ---- updates ----

    const UpdateJob = struct {
        state: *State,
        kind: enum { check, download, install } = .check,
        /// Asked for by the person (Settings), so the answer is said out loud either way.
        manual: bool = false,
        url: []const u8 = update.manifest_url,
        manifest: update.Manifest = .{},
        bundle_buf: [std.Io.Dir.max_path_bytes]u8 = undefined,
        bundle_len: usize = 0,
        failed: ?anyerror = null,

        fn run(job: *UpdateJob) void {
            const s = job.state;
            switch (job.kind) {
                .install => update.install(s.gpa, s.io, &job.manifest, job.bundle_buf[0..job.bundle_len], &s.update_stage, &s.closing) catch |e| {
                    job.failed = e;
                },
                .download => {
                    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
                    if (update.cachedImage(&buf, job.manifest.version())) |dest| {
                        update.download(s.gpa, s.io, &job.manifest, dest, &s.update_stage, &s.closing) catch |e| {
                            job.failed = e;
                        };
                    } else job.failed = error.DownloadFailed;
                },
                .check => if (update.fetch(s.gpa, s.io, job.url, s.version, &s.closing)) |m| {
                    job.manifest = m;
                } else |e| {
                    job.failed = e;
                },
            }
            if (!mainthread.post(job, deliver)) job.finish();
        }

        fn finish(job: *UpdateJob) void {
            const s = job.state;
            s.gpa.destroy(job);
            s.update_done.store(true, .release);
        }

        fn deliver(raw: ?*anyopaque) callconv(.c) void {
            const job: *UpdateJob = @ptrCast(@alignCast(raw));
            const s = job.state;
            if (s.update_worker) |t| t.join();
            s.update_worker = null;
            s.update_phase = .idle;
            if (s.closing.load(.acquire)) return job.finish();
            const kind = job.kind;
            const failed = job.failed;
            const manual = job.manual;
            const manifest = job.manifest;
            // Done before what follows, which may start the next job (a check starts the download).
            job.finish();
            switch (kind) {
                .install => s.installed(failed),
                .download => s.downloaded(failed),
                .check => s.checked(&manifest, failed, manual),
            }
            s.redraw();
        }
    };

    fn startUpdateJob(s: *State, job_value: UpdateJob) void {
        if (!s.update_done.load(.acquire)) return;
        if (s.update_worker) |t| t.join();
        s.update_worker = null;
        const job = s.gpa.create(UpdateJob) catch return;
        job.* = job_value;
        s.update_done.store(false, .release);
        s.update_phase = switch (job.kind) {
            .check => .checking,
            .download => .downloading,
            .install => .installing,
        };
        s.update_worker = std.Thread.spawn(.{}, UpdateJob.run, .{job}) catch {
            s.update_phase = .idle;
            job.finish();
            return;
        };
    }

    /// Asks GitHub for the newest release, in the background. A scripted run asks only when
    /// KUBERDEV_UPDATE_URL names a manifest to read instead (tests).
    pub fn checkForUpdates(s: *State, manual: bool) void {
        const override = process.environmentValue("KUBERDEV_UPDATE_URL");
        if (s.ephemeral and override == null) return;
        log.info("update", "checking for a newer version than {s}", .{s.version});
        s.startUpdateJob(.{ .state = s, .manual = manual, .url = override orelse update.manifest_url });
    }

    fn checked(s: *State, m: *const update.Manifest, failed: ?anyerror, manual: bool) void {
        if (failed) |e| {
            log.warn("update", "could not check: {s}", .{@errorName(e)});
            s.update_status = .not_reached;
            if (manual) s.toast("Could not check for updates");
            return;
        }
        const mine = update.parseVersion(s.version) orelse return;
        if (!update.newer(update.parseVersion(m.version()).?, mine)) {
            log.info("update", "{s} is the newest version", .{s.version});
            s.update_latest = null;
            s.update_status = .current;
            if (manual) s.toast("Kuberdev is up to date");
            return;
        }
        log.info("update", "{s} is out · released {s} · needs macOS {s}", .{ m.version(), m.date(), m.minMacos() });
        const same = if (s.update_latest) |*old| std.mem.eql(u8, old.version(), m.version()) else false;
        if (!same) s.update_ready = false;
        s.update_latest = m.*;
        s.update_status = .available;
        const seen = std.mem.eql(u8, s.update_seen_buf[0..s.update_seen_len], m.version());
        // With automatic updates, it downloads first and speaks up once it is ready to install.
        if (s.update_auto and s.updateInstallable() and !s.update_ready) {
            s.downloadUpdate();
            var tb: [96]u8 = undefined;
            if (manual) s.toast(std.fmt.bufPrint(&tb, "{s} is out · downloading it in the background", .{m.version()}) catch "Downloading the update");
        } else if (manual or !seen) s.update_open = true;
        if (!seen) {
            s.update_seen_len = m.version().len;
            @memcpy(s.update_seen_buf[0..s.update_seen_len], m.version());
            s.saveSettings();
        }
    }

    /// Whether the newer release can be installed from inside the app. When it cannot (a
    /// development build, an app run from the disk image, a folder that is not ours to write, a
    /// macOS that is too old) the notice offers the release page instead.
    pub fn updateInstallable(s: *State) bool {
        // A release carries a macOS disk image only: on Linux the notice offers the release page.
        if (builtin.os.tag != .macos) return false;
        if (s.update_latest) |*m| {
            if (!update.runsHere(m)) return false;
        } else return false;
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.process.executablePath(s.io, &buf) catch return false;
        return update.replaceable(s.io, update.bundleOf(buf[0..n]) orelse return false);
    }

    /// Downloads the newer release and checks it, in the background; `downloaded` says when.
    fn downloadUpdate(s: *State) void {
        const m = s.update_latest orelse return;
        log.info("update", "downloading {s} in the background", .{m.version()});
        s.update_stage.store(.downloading, .release);
        s.startUpdateJob(.{ .state = s, .kind = .download, .manifest = m });
    }

    fn downloaded(s: *State, failed: ?anyerror) void {
        const m = &(s.update_latest orelse return);
        if (failed) |e| {
            // Not said out loud: the notice still offers to install, which downloads again.
            log.warn("update", "background download of {s} failed: {s}", .{ m.version(), @errorName(e) });
            return;
        }
        log.info("update", "{s} downloaded and checked · ready to install", .{m.version()});
        s.update_ready = true;
        s.update_open = true;
        s.notifyUpdateReady();
    }

    /// A macOS notification with an Install button: the app may be in the background when the
    /// download finishes. Its click comes back through `notificationClicked`.
    fn notifyUpdateReady(s: *State) void {
        // A scripted run never posts to Notification Center (the first post asks for permission).
        if (s.ephemeral) return;
        const a = s.application orelse return;
        const m = &(s.update_latest orelse return);
        var title: [64]u8 = undefined;
        a.notify(.{
            .id = "update",
            .title = std.fmt.bufPrint(&title, "Kuberdev {s} is ready", .{m.version()}) catch "Kuberdev update ready",
            .body = "Downloaded and checked. Install now and Kuberdev restarts in a few seconds.",
            .actions = &.{ .{ .id = "install", .title = "Install and restart" }, .{ .id = "later", .title = "Later" } },
        }) catch |e| log.info("update", "no notification: {s}", .{@errorName(e)});
    }

    /// A click on a notification: Install installs; the notification itself shows the notice.
    pub fn notificationClicked(s: *State, r: myzig.NotificationResponse) void {
        if (!std.mem.eql(u8, r.id, "update") or s.update_latest == null) return;
        if (std.mem.eql(u8, r.action, "install")) {
            log.info("update", "install chosen from the notification", .{});
            s.installUpdate();
        } else if (!std.mem.eql(u8, r.action, "later")) s.update_open = true;
        s.redraw();
    }

    /// Downloads, checks and installs the newer release, then restarts the app.
    pub fn installUpdate(s: *State) void {
        const m = s.update_latest orelse return;
        if (!s.update_done.load(.acquire)) return s.toast("Still checking for updates. Try again in a moment.");
        if (s.update_phase == .downloading) return s.toast("Still downloading the update. It installs from the notice once it is ready.");
        var job: UpdateJob = .{ .state = s, .kind = .install, .manifest = m };
        const n = std.process.executablePath(s.io, &job.bundle_buf) catch return;
        const bundle = update.bundleOf(job.bundle_buf[0..n]) orelse return;
        job.bundle_len = bundle.len;
        s.update_error = "";
        s.update_stage.store(.downloading, .release);
        log.info("update", "installing {s} over {s}", .{ m.version(), bundle });
        s.startUpdateJob(job);
    }

    fn installed(s: *State, failed: ?anyerror) void {
        if (failed) |e| {
            log.err("update", "install failed: {s}", .{@errorName(e)});
            s.update_error = update.explain(e);
            s.update_open = true;
            return;
        }
        log.info("update", "installed {s} · restarting", .{if (s.update_latest) |*m| m.version() else "?"});
        s.update_open = false;
        // A scripted run only installs: the test looks at what is on disk.
        if (s.ephemeral) return;
        if (s.application) |a| a.relaunch();
    }

    pub fn setUpdateAuto(s: *State, on: bool) void {
        if (s.update_auto == on) return;
        s.update_auto = on;
        log.info("update", "automatic check {s}", .{if (on) "on" else "off"});
        s.saveSettings();
        if (on) s.checkForUpdates(false);
    }

    /// Opens the release's page in the browser: where the download is when the app cannot
    /// install it itself.
    pub fn openReleasePage(s: *State) void {
        log.info("update", "user opened the release page", .{});
        const t = std.Thread.spawn(.{}, openReleasePageThread, .{s}) catch return;
        t.detach();
    }

    fn openReleasePageThread(s: *State) void {
        const m = s.update_latest orelse return;
        var buf: [128]u8 = undefined;
        const url = std.fmt.bufPrint(&buf, "{s}{s}", .{ update.release_page_prefix, m.version() }) catch return;
        var r = process.runWithTimeout(s.gpa, s.io, places.opener, &.{url}, 10) catch |e| {
            log.warn("update", "could not open the release page: {s}", .{@errorName(e)});
            return;
        };
        r.deinit(s.gpa);
    }

    /// Shows the log folder in Finder (on a thread: `open` must never hold up a frame).
    pub fn openLogs(s: *State) void {
        log.info("app", "user opened the log folder", .{});
        const t = std.Thread.spawn(.{}, openLogsThread, .{s}) catch return;
        t.detach();
    }

    fn openLogsThread(s: *State) void {
        // Finder selects the file; xdg-open has no such option, so Linux opens the folder.
        const args: []const []const u8 = if (builtin.os.tag == .macos) &.{ "-R", log.path() } else &.{log.dir()};
        var r = process.runWithTimeout(s.gpa, s.io, places.opener, args, 10) catch |e| {
            log.warn("app", "could not open the log folder: {s}", .{@errorName(e)});
            return;
        };
        r.deinit(s.gpa);
    }

    /// Opens `path` (a folder) in the file manager, on a thread. The path is copied first: the
    /// caller's buffer is gone by the time the thread runs.
    pub fn openFolder(s: *State, path: []const u8) void {
        const owned = s.gpa.dupe(u8, path) catch return;
        const t = std.Thread.spawn(.{}, openFolderThread, .{ s, owned }) catch {
            s.gpa.free(owned);
            return;
        };
        t.detach();
    }

    fn openFolderThread(s: *State, path: []u8) void {
        defer s.gpa.free(path);
        var r = process.runWithTimeout(s.gpa, s.io, places.opener, &.{path}, 10) catch |e| {
            log.warn("app", "could not open {s}: {s}", .{ path, @errorName(e) });
            return;
        };
        r.deinit(s.gpa);
    }

    pub fn loading(s: *const State) bool {
        return s.kube_loading or s.cloud_loading;
    }

    /// Redraws once a second for the clock, the sync age and toasts. Nothing else animates.
    pub fn startTicker(s: *State) void {
        s.ticker = std.Thread.spawn(.{}, tick, .{s}) catch null;
    }

    fn tick(s: *State) void {
        while (!s.closing.load(.acquire)) {
            s.io.sleep(.fromMilliseconds(1000), .awake) catch return;
            if (s.closing.load(.acquire)) return;
            _ = mainthread.post(s, tickMain);
        }
    }

    fn tickMain(raw: ?*anyopaque) callconv(.c) void {
        const s: *State = @ptrCast(@alignCast(raw));
        if (s.closing.load(.acquire)) return;
        s.ticks += 1;
        // Once at launch (main), then every six hours for a window that stays open for days.
        if (s.update_auto and s.ticks % (6 * 60 * 60) == 0) s.checkForUpdates(false);
        plugin_jobs.tick(s);
        if (s.ticks % 60 == 0) log.info("app", "alive · {d} min · context {s} · page {s} · peak memory {d} MB", .{ s.ticks / 60, s.kube.context(), @tagName(s.route), log.peakMemoryMb() });
        s.redraw();
    }
};

/// The AWS region of an EKS API server URL (https://<id>.gr7.<region>.eks.amazonaws.com).
pub fn eksRegion(server: []const u8) ?[]const u8 {
    const marker = ".eks.amazonaws.com";
    const end = std.mem.indexOf(u8, server, marker) orelse return null;
    const before = server[0..end];
    const dot = std.mem.lastIndexOfScalar(u8, before, '.') orelse return null;
    const region = before[dot + 1 ..];
    return if (region.len > 0) region else null;
}

test "eks region from the API server URL" {
    try std.testing.expectEqualStrings("ap-south-1", eksRegion("https://A295EB.gr7.ap-south-1.eks.amazonaws.com").?);
    try std.testing.expect(eksRegion("https://127.0.0.1:6443") == null);
}

test "the app icon survives a save and a load" {
    const c = struct {
        extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
    };
    const home = std.c.getenv("HOME");
    defer if (home) |h| {
        _ = c.setenv("HOME", h, 1);
    };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    _ = c.setenv("HOME", try std.fmt.bufPrintSentinel(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path}, 0), 1);

    var s = State.init(std.testing.allocator, std.testing.io);
    defer s.deinit();
    s.loadSettings(); // nothing saved yet
    try std.testing.expectEqual(logos.default, s.icon);
    s.icon = 3;
    s.saveSettings();
    s.icon = logos.default;
    s.loadSettings();
    try std.testing.expectEqual(@as(usize, 3), s.icon);
}

fn logKube(k: *const kubernetes.Snapshot) void {
    if (k.issueText().len > 0) log.err("kube", "{s}", .{k.issueText()});
    log.info("kube", "loaded {s} in {d} ms · {d} nodes · {d} pods · {d} namespaces · {d} services+ingresses · {d} workloads · {d} events · kubectl {s}", .{
        if (k.context().len > 0) k.context() else "(no context)", k.load_ms, k.node_items.len, k.pod_items.len, k.namespace_items.len, k.network_items.len, k.workload_items.len, k.event_items.len, k.toolPath(),
    });
    // The three slowest requests, for speed work.
    var top: [3]?kubernetes.Timing = .{ null, null, null };
    for (k.timings) |t| {
        var i: usize = 0;
        while (i < top.len) : (i += 1) if (top[i] == null or t.ms > top[i].?.ms) {
            var j: usize = top.len - 1;
            while (j > i) : (j -= 1) top[j] = top[j - 1];
            top[i] = t;
            break;
        };
    }
    for (top) |t| if (t) |x| log.info("kube", "  slow request {s}: {d} ms, {d} KB{s}", .{ x.label, x.ms, x.bytes / 1024, if (x.ok) "" else " · FAILED" });
    for (k.issues()) |i| log.warn("kube", "{s}", .{i});
}

fn logCloud(a: *const aws.Snapshot) void {
    if (a.issueText().len > 0) log.err("aws", "{s}", .{a.issueText()});
    const inv = &a.inventory;
    log.info("aws", "loaded profile {s} · region {s} in {d} ms · {d} CLI calls · {d} load balancers · {d} target groups · {d} certificates · {d} subnets · {d} records · aws {s}", .{
        if (a.selected_profile.len > 0) a.selected_profile else "default", if (a.region.len > 0) a.region else "?", a.load_ms, a.calls, inv.load_balancers.len, inv.target_groups.len, inv.certificates.len, inv.subnets.len, inv.records.len, if (a.aws_found) a.toolPath() else "NOT FOUND",
    });
    for (a.issues()) |i| log.warn("aws", "{s}", .{i});
}
