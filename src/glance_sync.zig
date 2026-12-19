//! At a glance, the part that touches the app: once a frame (`tick`, from the rail) it notices a
//! new snapshot and updates first-seen times, the counts in the rail and the Changes feed, keeps
//! the namespace choice per context, and loads and saves glance.tsv. All of it is cheap when
//! nothing changed: the snapshot's generation is compared, nothing is recomputed per frame.
const std = @import("std");
const places = @import("places.zig");
const app = @import("app_state.zig");
const glance = @import("glance.zig");
const log = @import("log.zig");
const process = @import("process.zig");
const cm = @import("pages/common.zig");

var started = false;
var feed_saved_ms: i64 = 0;
const feed_cap = 400;
/// The fingerprint file is rewritten at most this often (and when the person marks all seen).
const baseline_every_ms: i64 = 5 * 60 * 1000;

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    const out = std.mem.span(v);
    return if (out.len > 0) out else null;
}

fn supportFile(buf: []u8, name: []const u8) ?[]const u8 {
    const home = process.environmentValue("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/{s}", .{ home, name }) catch null;
}

fn prefsPath(buf: []u8) ?[]const u8 {
    return getenv("KUBERDEV_GLANCE") orelse supportFile(buf, "glance.tsv");
}

/// glance-seen-<context>.tsv: the fingerprint of the last snapshot, per context.
fn seenPath(buf: []u8, ctx: []const u8) ?[]const u8 {
    var name: [200]u8 = undefined;
    var w: std.Io.Writer = .fixed(&name);
    w.writeAll("glance-seen-") catch return null;
    for (ctx[0..@min(ctx.len, 60)]) |ch| w.writeByte(if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '.') ch else '_') catch return null;
    w.print("-{x}.tsv", .{std.hash.Wyhash.hash(0, ctx) & 0xffffff}) catch return null;
    return supportFile(buf, w.buffered());
}

fn readFile(s: *app.State, path: []const u8) ?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(8 << 20)) catch null;
}

fn writeFile(s: *app.State, path: []const u8, bytes: []const u8) void {
    if (s.ephemeral) return;
    const dir = std.fs.path.dirname(path) orelse return;
    std.Io.Dir.cwd().createDirPath(s.io, dir) catch return;
    var file = std.Io.Dir.cwd().createFile(s.io, path, .{}) catch |e| {
        log.warn("glance", "could not save {s}: {s}", .{ std.fs.path.basename(path), @errorName(e) });
        return;
    };
    defer file.close(s.io);
    file.writeStreamingAll(s.io, bytes) catch {};
}

fn savePrefs(s: *app.State) void {
    const g = &s.glance;
    g.dirty = false;
    var pbuf: [1024]u8 = undefined;
    const path = prefsPath(&pbuf) orelse return;
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    glance.write(g, &out.writer) catch return;
    writeFile(s, path, out.written());
}

/// Called every frame from the rail. Does work only on the first frame, when the context changed,
/// when a new snapshot arrived, and when something in glance.tsv changed.
pub fn tick(s: *app.State) void {
    const g = &s.glance;
    if (!started) {
        started = true;
        g.started_ms = s.nowMs();
        var pbuf: [1024]u8 = undefined;
        if (prefsPath(&pbuf)) |path| if (readFile(s, path)) |bytes| {
            defer s.gpa.free(bytes);
            glance.parse(g, bytes);
        };
        // The home page is Needs you, unless a screenshot or review asked for a page.
        if (s.route == .overview and getenv("KUBERDEV_ROUTE") == null and !s.setup.open) s.route = .needs;
        // KUBERDEV_GLANCE_NS=a,b chooses two or more namespaces for this launch (screenshots).
        if (getenv("KUBERDEV_GLANCE_NS")) |names| {
            g.scope.decode(names);
            if (g.scope.n == 1) s.setNamespace(g.scope.name(0));
            if (g.scope.n < 2) g.scope.clear();
        }
    }
    syncScope(s);
    const ctx = s.kube.context();
    if (ctx.len > 0 and !std.mem.eql(u8, ctx, g.context())) switchedTo(s, ctx);
    if (g.ctx_len > 0 and s.gen != g.seen_gen and loaded(s)) {
        g.seen_gen = s.gen;
        onSnapshot(s);
    }
    if (g.dirty) savePrefs(s);
}

fn loaded(s: *const app.State) bool {
    return s.synced_at_ms > 0 or s.kube.node_items.len > 0 or s.kube.namespace_items.len > 0;
}

/// Keeps `ns_buf` and the list consistent: two or more namespaces live in the list with `ns_len`
/// 0; one lives in `ns_buf`. Whoever set a single namespace last wins.
fn syncScope(s: *app.State) void {
    const g = &s.glance;
    if (s.ns_len > 0 and g.scope.n > 0) g.scope.clear();
    if (g.scope.n == 1) {
        s.setNamespace(g.scope.name(0));
        g.scope.clear();
    }
    if (g.scope.n >= 2 and s.ns_len != 0) g.scope.clear();
    if (g.scope.n >= 2 and loaded(s) and s.kube.namespace_items.len > 0) g.scope.prune(s.kube.namespace_items);
}

fn switchedTo(s: *app.State, ctx: []const u8) void {
    const g = &s.glance;
    const first = g.ctx_len == 0;
    if (!first) g.resetFeed();
    g.setContext(ctx);
    g.seen_gen = 0;
    g.default_look = 0;
    var buf: [1024]u8 = undefined;
    if (getenv("KUBERDEV_GLANCE_SEEN") orelse seenPath(&buf, ctx)) |path| if (readFile(s, path)) |bytes| {
        defer s.gpa.free(bytes);
        g.baseline = glance.parseFps(bytes);
        g.baseline_saved_ms = g.baseline.?.at_ms;
        g.default_look = g.baseline.?.at_ms;
    };
    // The namespaces chosen for this context last time (the environment wins on the first one).
    if (!(first and (s.ns_len > 0 or g.scope.n > 0))) {
        g.scope.decode(g.savedNs());
        if (g.scope.n == 1) {
            s.setNamespace(g.scope.name(0));
            g.scope.clear();
        } else if (g.scope.n >= 2) s.setNamespace("");
    }
}

/// Sets the namespaces in scope from the picker: none (all), one, or several.
pub fn setScope(s: *app.State, names: []const []const u8) void {
    const g = &s.glance;
    g.scope.clear();
    for (names) |n| _ = g.scope.toggle(n);
    if (g.scope.n == 1) {
        s.setNamespace(g.scope.name(0));
        g.scope.clear();
    } else s.setNamespace("");
    var buf: [glance.max_ns * 64]u8 = undefined;
    g.saveNs(if (g.scope.n >= 2) g.scope.encode(&buf) else s.namespace());
}

// ---------------------------------------------------------------- one snapshot

fn onSnapshot(s: *app.State) void {
    const g = &s.glance;
    const now = s.nowMs();
    observeProblems(s, now);
    const cur = fingerprint(s, now);
    const al = g.feedAlloc();
    if (g.baseline) |*b| {
        // Changes found against a file written before this launch happened while Kuberdev was
        // closed: they carry the time that file was written.
        const stamp = if (b.at_ms > 0 and b.at_ms < g.started_ms) b.at_ms + 1 else now;
        const before = g.feed.items.len;
        glance.diff(al, b.items.items, cur.items.items, stamp, &g.feed) catch {};
        if (g.feed.items.len > before) log.info("glance", "{d} change(s) since the last snapshot", .{g.feed.items.len - before});
        b.deinit();
    }
    g.baseline = cur;
    // Newest first in the page, so keep the list in time order and let the page walk it backwards.
    g.trimFeed(feed_cap);
    var unseen: u32 = 0;
    const look = g.lastLook();
    for (g.feed.items) |c| if (c.matters and c.at_ms > look) {
        unseen += 1;
    };
    g.unseen_matters = unseen;
    if (now - g.baseline_saved_ms > baseline_every_ms) saveBaseline(s, now);
}

fn saveBaseline(s: *app.State, now: i64) void {
    const g = &s.glance;
    const b = &(g.baseline orelse return);
    b.at_ms = now;
    g.baseline_saved_ms = now;
    var buf: [1024]u8 = undefined;
    const path = seenPath(&buf, g.context()) orelse return;
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    glance.writeFps(&out.writer, b) catch return;
    writeFile(s, path, out.written());
}

/// Saves the fingerprint now: after "Mark all seen", so the next launch diffs against it.
pub fn markSeen(s: *app.State) void {
    const now = s.nowMs();
    s.glance.markSeen(now);
    saveBaseline(s, now);
}

fn observeProblems(s: *app.State, now: i64) void {
    const g = &s.glance;
    const gr = s.fullGraph() orelse return;
    var seen: std.ArrayList(glance.Seen) = .empty;
    defer seen.deinit(glance.heap);
    var fail: u32 = 0;
    var warn: u32 = 0;
    for (gr.issues) |iss| {
        seen.append(glance.heap, .{ .id = iss.id, .title = iss.title }) catch {};
        if (iss.sev == .crit) fail += 1 else warn += 1;
    }
    g.tracker.observe(seen.items, now);
    g.n_fail = fail;
    g.n_warn = warn;
    var fresh: u32 = 0;
    const look = g.lastLook();
    for (gr.issues) |iss| if (g.tracker.get(iss.id)) |e| if (!e.early and e.first_ms > look) {
        fresh += 1;
    };
    g.n_new = fresh;
}

fn imageTag(w: anytype) []const u8 {
    return cm.imageTag(w.image);
}

fn fingerprint(s: *app.State, now: i64) glance.FpSet {
    var set = glance.FpSet.init();
    set.at_ms = now;
    const k = &s.kube;
    var buf: [400]u8 = undefined;
    for (k.workload_items) |*w| {
        if (std.mem.eql(u8, w.kind, "ReplicaSet") or std.mem.eql(u8, w.kind, "Job")) continue;
        const key = std.fmt.bufPrint(&buf, "wl:{s}/{s}", .{ w.namespace, w.name }) catch continue;
        set.add(.{ .kind = .workload, .key = key, .ns = w.namespace, .name = w.name, .sev = cm.wlSev(w), .ready = @intCast(@min(w.ready, 1 << 30)), .desired = @intCast(@min(w.desired, 1 << 30)), .image = imageTag(w), .say = if (w.status.len > 0 and !std.mem.eql(u8, w.status, "Running")) w.status else "" });
    }
    for (k.pod_items) |*p| {
        const key = std.fmt.bufPrint(&buf, "pod:{s}/{s}", .{ p.namespace, p.name }) catch continue;
        set.add(.{ .kind = .pod, .key = key, .ns = p.namespace, .name = p.name, .sev = cm.podSev(p), .restarts = @intCast(@min(p.restarts, 1 << 30)), .say = if (p.status_reason.len > 0) p.status_reason else p.last_termination_reason });
    }
    for (k.node_items) |*n| {
        const key = std.fmt.bufPrint(&buf, "node:{s}", .{n.name}) catch continue;
        var say: [160]u8 = undefined;
        const text = if (!n.ready) std.fmt.bufPrint(&say, "{s}{s}{s}", .{ n.ready_reason, if (n.ready_message.len > 0) " · " else "", n.ready_message }) catch "" else std.fmt.bufPrint(&say, "{s}{s}{s}", .{ n.instance_type, if (n.zone.len > 0) " · " else "", n.zone }) catch "";
        set.add(.{ .kind = .node, .key = key, .name = n.name, .sev = if (n.ready) .ok else .crit, .healthy = n.ready, .say = text });
    }
    for (k.config_map_items) |*m| {
        const key = std.fmt.bufPrint(&buf, "cm:{s}/{s}", .{ m.namespace, m.name }) catch continue;
        set.add(.{ .kind = .config, .key = key, .ns = m.namespace, .name = m.name, .keys = @intCast(@min(m.key_count, 1 << 30)) });
    }
    // Secrets: names and key counts only, as the rest of the app reads them.
    for (k.secret_items) |*m| {
        const key = std.fmt.bufPrint(&buf, "secret:{s}/{s}", .{ m.namespace, m.name }) catch continue;
        set.add(.{ .kind = .secret, .key = key, .ns = m.namespace, .name = m.name, .keys = @intCast(@min(m.key_count, 1 << 30)) });
    }
    for (s.cloud.inventory.target_health) |*h| {
        const key = std.fmt.bufPrint(&buf, "tg:{s}|{s}|{d}", .{ h.target_group_arn, h.target_id, h.target_port orelse 0 }) catch continue;
        var say: [200]u8 = undefined;
        const text = std.fmt.bufPrint(&say, "{s}{s}{s}", .{ h.reason, if (h.description.len > 0 and h.reason.len > 0) " · " else "", h.description }) catch h.reason;
        set.add(.{ .kind = .target, .key = key, .name = h.target_id, .healthy = !std.ascii.eqlIgnoreCase(h.state, "unhealthy"), .say = text });
    }
    return set;
}

/// "since 14 min", "since 1 h 12 min".
pub fn ago(buf: []u8, ms: i64) []const u8 {
    const secs: i64 = @max(0, @divTrunc(ms, 1000));
    if (secs < 60) return std.fmt.bufPrint(buf, "{d} s", .{secs}) catch "";
    const mins = @divTrunc(secs, 60);
    if (mins < 60) return std.fmt.bufPrint(buf, "{d} min", .{mins}) catch "";
    const h = @divTrunc(mins, 60);
    if (h < 48) return std.fmt.bufPrint(buf, "{d} h {d} min", .{ h, @mod(mins, 60) }) catch "";
    return std.fmt.bufPrint(buf, "{d} days", .{@divTrunc(h, 24)}) catch "";
}

/// "09:40" (UTC, as the top bar's clock is) for a time in Unix milliseconds.
pub fn clock(buf: []u8, ms: i64) []const u8 {
    const secs: u64 = @intCast(@divTrunc(@max(ms, 0), 1000));
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ (secs / 3600) % 24, (secs / 60) % 60 }) catch "";
}

test "ago and clock read naturally" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("14 min", ago(&b, 14 * 60_000));
    try std.testing.expectEqualStrings("1 h 12 min", ago(&b, 72 * 60_000));
    try std.testing.expectEqualStrings("9 s", ago(&b, 9_000));
    try std.testing.expectEqualStrings("09:40", clock(&b, (9 * 3600 + 40 * 60) * 1000));
}
