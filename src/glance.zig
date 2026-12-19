//! At a glance, the logic without a window: which namespaces are in scope, when each problem was
//! first seen, how problems rank, how two snapshots differ (the Changes feed), how a table's
//! rows are counted, filtered and ordered, and the file the person's views and pins live in
//! (glance.tsv). Nothing here draws or reads a cluster; the pages and `glance_sync.zig` do.
//! Secret and ConfigMap data never reach this file: only key counts do.
const std = @import("std");
const topology = @import("topology.zig");
const km = @import("kube_model.zig");

const Sev = topology.Sev;
/// Memory kept until the process exits (the pages have no deinit hook, as in pages/common.zig).
pub const heap = std.heap.smp_allocator;

// ---------------------------------------------------------------- namespaces

pub const max_ns = 12;
pub const ns_max_len = 63;

/// The namespaces the top bar's picker has chosen. One namespace stays in `State.ns_buf`, so
/// everything written for a single namespace is unchanged; two or more live here.
pub const Scope = struct {
    bufs: [max_ns][ns_max_len + 1]u8 = undefined,
    lens: [max_ns]u8 = @splat(0),
    n: usize = 0,

    pub fn name(sc: *const Scope, i: usize) []const u8 {
        return sc.bufs[i][0..sc.lens[i]];
    }

    pub fn has(sc: *const Scope, ns: []const u8) bool {
        for (0..sc.n) |i| if (std.mem.eql(u8, sc.name(i), ns)) return true;
        return false;
    }

    /// Adds or removes `ns`. False when the list is full.
    pub fn toggle(sc: *Scope, ns: []const u8) bool {
        for (0..sc.n) |i| if (std.mem.eql(u8, sc.name(i), ns)) {
            for (i + 1..sc.n) |j| {
                sc.bufs[j - 1] = sc.bufs[j];
                sc.lens[j - 1] = sc.lens[j];
            }
            sc.n -= 1;
            return true;
        };
        if (sc.n >= max_ns or ns.len == 0 or ns.len > ns_max_len) return false;
        @memcpy(sc.bufs[sc.n][0..ns.len], ns);
        sc.lens[sc.n] = @intCast(ns.len);
        sc.n += 1;
        return true;
    }

    pub fn clear(sc: *Scope) void {
        sc.n = 0;
    }

    /// "payments,search".
    pub fn encode(sc: *const Scope, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        for (0..sc.n) |i| w.print("{s}{s}", .{ if (i > 0) "," else "", sc.name(i) }) catch break;
        return w.buffered();
    }

    pub fn decode(sc: *Scope, text: []const u8) void {
        sc.clear();
        var it = std.mem.tokenizeScalar(u8, text, ',');
        while (it.next()) |ns| _ = sc.toggle(ns);
    }

    /// Drops names `exists` does not know (a namespace deleted since it was saved).
    pub fn prune(sc: *Scope, known: []const km.Namespace) void {
        var i: usize = 0;
        while (i < sc.n) {
            var found = false;
            for (known) |k| if (std.mem.eql(u8, k.name, sc.name(i))) {
                found = true;
            };
            if (found) i += 1 else _ = sc.toggle(sc.name(i));
        }
    }

    pub fn hash(sc: *const Scope) u64 {
        var h = std.hash.Wyhash.init(7);
        for (0..sc.n) |i| {
            h.update(sc.name(i));
            h.update(",");
        }
        return h.final();
    }
};

// ---------------------------------------------------------------- when a problem was first seen

pub const Seen = struct { id: []const u8, title: []const u8 };

pub const Entry = struct {
    title: []u8,
    first_ms: i64,
    /// Already there when the first snapshot of this context arrived: its real start is earlier.
    early: bool,
    round: u32,
};

/// First-seen times of the problems on screen, kept in memory for this session.
pub const Tracker = struct {
    map: std.StringHashMapUnmanaged(Entry) = .empty,
    round: u32 = 0,
    primed: bool = false,
    cleared_title: [160]u8 = undefined,
    cleared_len: usize = 0,
    cleared_ms: i64 = 0,

    pub fn get(t: *const Tracker, id: []const u8) ?Entry {
        return t.map.get(id);
    }

    pub fn cleared(t: *const Tracker) ?struct { title: []const u8, at_ms: i64 } {
        return if (t.cleared_len == 0) null else .{ .title = t.cleared_title[0..t.cleared_len], .at_ms = t.cleared_ms };
    }

    /// Records the problems of one snapshot: a new id gets `now`, a known one keeps its time, an
    /// id that is gone is forgotten (and remembered as the last one that cleared).
    pub fn observe(t: *Tracker, seen: []const Seen, now: i64) void {
        t.round +%= 1;
        for (seen) |x| {
            const g = t.map.getOrPut(heap, x.id) catch continue;
            if (!g.found_existing) {
                g.key_ptr.* = heap.dupe(u8, x.id) catch {
                    _ = t.map.remove(x.id);
                    continue;
                };
                g.value_ptr.* = .{ .title = heap.dupe(u8, x.title) catch &.{}, .first_ms = now, .early = !t.primed, .round = t.round };
            }
            g.value_ptr.round = t.round;
        }
        var gone: std.ArrayList([]const u8) = .empty;
        defer gone.deinit(heap);
        var it = t.map.iterator();
        while (it.next()) |e| if (e.value_ptr.round != t.round) gone.append(heap, e.key_ptr.*) catch {};
        for (gone.items) |id| {
            const e = t.map.get(id).?;
            const n = @min(e.title.len, t.cleared_title.len);
            @memcpy(t.cleared_title[0..n], e.title[0..n]);
            t.cleared_len = n;
            t.cleared_ms = now;
            heap.free(e.title);
            const key = t.map.getKey(id).?;
            _ = t.map.remove(id);
            heap.free(key);
        }
        t.primed = true;
    }

    pub fn reset(t: *Tracker) void {
        var it = t.map.iterator();
        while (it.next()) |e| {
            heap.free(e.value_ptr.title);
            heap.free(e.key_ptr.*);
        }
        t.map.clearAndFree(heap);
        t.primed = false;
        t.cleared_len = 0;
    }
};

// ---------------------------------------------------------------- ranking

pub const SortMode = enum { worst, newest, oldest };
pub const GroupMode = enum { state, app, namespace };

pub const Item = struct {
    sev: Sev,
    first_ms: i64,
    title: []const u8,
    /// The app or namespace it belongs to ("" when grouping by state).
    group: []const u8 = "",
    /// How many hops its path crosses: the more, the more it reaches.
    reach: u32 = 0,
    /// The caller's own index (into the graph's issues).
    idx: u32,
    /// Filled by `order`: the worst state in the item's group.
    group_worst: Sev = .ok,
};

fn sevRank(s: Sev) u8 {
    return switch (s) {
        .crit => 3,
        .warn => 2,
        .unk => 1,
        .ok => 0,
    };
}

fn itemLess(sort: SortMode, group: GroupMode, a: Item, b: Item) bool {
    if (group != .state) {
        if (a.group_worst != b.group_worst) return sevRank(a.group_worst) > sevRank(b.group_worst);
        const o = std.mem.order(u8, a.group, b.group);
        if (o != .eq) return o == .lt;
    }
    switch (sort) {
        .worst => {
            if (a.sev != b.sev) return sevRank(a.sev) > sevRank(b.sev);
            // Broken for longer first, then the one that reaches further.
            if (a.first_ms != b.first_ms) return a.first_ms < b.first_ms;
            if (a.reach != b.reach) return a.reach > b.reach;
        },
        .newest => if (a.first_ms != b.first_ms) return a.first_ms > b.first_ms,
        .oldest => if (a.first_ms != b.first_ms) return a.first_ms < b.first_ms,
    }
    if (a.sev != b.sev) return sevRank(a.sev) > sevRank(b.sev);
    return std.mem.order(u8, a.title, b.title) == .lt;
}

/// Sorts problems: by state first when grouping by state, else by group (the group with the
/// worst problem first), then by `sort` inside it.
pub fn order(items: []Item, sort: SortMode, group: GroupMode) void {
    if (group != .state) for (items) |*it| {
        it.group_worst = .ok;
        for (items) |o| if (std.mem.eql(u8, o.group, it.group)) {
            it.group_worst = it.group_worst.worst(o.sev);
        };
    };
    // Grouping by state: the state is the section, so it also leads the sort.
    const Ctx = struct {
        sort: SortMode,
        group: GroupMode,
        fn less(c: @This(), a: Item, b: Item) bool {
            if (c.group == .state and a.sev != b.sev) return sevRank(a.sev) > sevRank(b.sev);
            return itemLess(c.sort, c.group, a, b);
        }
    };
    std.mem.sort(Item, items, Ctx{ .sort = sort, .group = group }, Ctx.less);
}

/// The app an issue belongs to: the first workload hop of its path ("wl:payments/api" gives
/// "api"), else the name of the object where it starts.
pub fn appOf(path_ids: []const []const u8, root_id: []const u8) []const u8 {
    for (path_ids) |id| if (std.mem.startsWith(u8, id, "wl:")) return objectName(id);
    return objectName(root_id);
}

/// "payments-api" out of "wl:payments/payments-api"; "ip-10-0-1-2" out of "node:ip-10-0-1-2".
pub fn objectName(id: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, id, ':') orelse return id;
    const rest = id[colon + 1 ..];
    return if (std.mem.indexOfScalar(u8, rest, '/')) |sl| rest[sl + 1 ..] else rest;
}

// ---------------------------------------------------------------- the Changes feed

pub const FpKind = enum { workload, pod, node, config, secret, target };

/// What is kept of one object to tell, next sync, whether it changed. Strings are in the arena
/// of the `FpSet` that holds it.
pub const Fp = struct {
    kind: FpKind,
    /// "wl:ns/name", "pod:ns/name", "node:name", "cm:ns/name", "secret:ns/name", "tg:arn|id|port".
    key: []const u8,
    ns: []const u8 = "",
    name: []const u8,
    sev: Sev = .ok,
    ready: i32 = 0,
    desired: i32 = 0,
    restarts: u32 = 0,
    /// The image tag of a workload. "" for the rest.
    image: []const u8 = "",
    /// Keys in a ConfigMap or Secret (never their data).
    keys: u32 = 0,
    /// A target group's target is healthy.
    healthy: bool = true,
    /// What it says: a pod's reason, a target's state and reason.
    say: []const u8 = "",
};

pub const FpSet = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(Fp) = .empty,
    at_ms: i64 = 0,

    pub fn init() FpSet {
        return .{ .arena = .init(heap) };
    }

    pub fn deinit(f: *FpSet) void {
        f.arena.deinit();
    }

    pub fn a(f: *FpSet) std.mem.Allocator {
        return f.arena.allocator();
    }

    /// Adds one entry, copying its strings into the set.
    pub fn add(f: *FpSet, x: Fp) void {
        var y = x;
        const al = f.a();
        y.key = al.dupe(u8, x.key) catch return;
        y.ns = al.dupe(u8, x.ns) catch return;
        y.name = al.dupe(u8, x.name) catch return;
        y.image = al.dupe(u8, x.image) catch return;
        y.say = al.dupe(u8, x.say) catch return;
        f.items.append(al, y) catch {};
    }
};

pub const Tone = enum { crit, warn, sig, plain };

pub const Change = struct {
    at_ms: i64,
    tone: Tone,
    /// The id the Trace button opens ("wl:ns/name"), "" when the chain has no such hop.
    id: []const u8,
    ns: []const u8,
    title: []const u8,
    evidence: []const u8,
    /// "+2 failing", "−1 healthy": the number that moved, "" for none.
    delta: []const u8,
    /// A delta that is bad news (red), else good (lime).
    delta_up: bool = false,
    matters: bool,
};

/// Restarts a pod must gain between two syncs to be worth a line of its own.
pub const restart_matters = 3;

fn put(m: *std.StringHashMapUnmanaged(u32), al: std.mem.Allocator, key: []const u8, i: usize) void {
    m.put(al, key, @intCast(i)) catch {};
}

/// What changed from `prev` to `cur`, appended to `out`; strings are allocated from `al`.
/// Pods that appear or vanish are not changes (scaling and rollouts churn them); a workload,
/// node, ConfigMap, Secret or target that appears or vanishes is.
pub fn diff(al: std.mem.Allocator, prev: []const Fp, cur: []const Fp, now: i64, out: *std.ArrayList(Change)) !void {
    const start = out.items.len;
    var tmp: std.heap.ArenaAllocator = .init(heap);
    defer tmp.deinit();
    const ta = tmp.allocator();
    var before: std.StringHashMapUnmanaged(u32) = .empty;
    var after: std.StringHashMapUnmanaged(u32) = .empty;
    for (prev, 0..) |p, i| put(&before, ta, p.key, i);
    for (cur, 0..) |c, i| put(&after, ta, c.key, i);
    for (cur) |c| {
        if (before.get(c.key)) |pi| try changed(al, prev[pi], c, now, out) else try appeared(al, c, now, out);
    }
    for (prev) |p| if (!after.contains(p.key)) try vanished(al, p, now, out);
    // The page lists newest last-in first, so put the least important of this batch first.
    std.mem.sort(Change, out.items[start..], {}, struct {
        fn rank(c: Change) u8 {
            return @as(u8, @intFromBool(c.matters)) * 8 + switch (c.tone) {
                .plain => @as(u8, 0),
                .sig => 1,
                .warn => 2,
                .crit => 3,
            };
        }
        fn lt(_: void, x: Change, y: Change) bool {
            return rank(x) < rank(y);
        }
    }.lt);
}

fn add(al: std.mem.Allocator, out: *std.ArrayList(Change), c: Change) !void {
    var x = c;
    x.id = try al.dupe(u8, c.id);
    x.ns = try al.dupe(u8, c.ns);
    x.title = try al.dupe(u8, c.title);
    x.evidence = try al.dupe(u8, c.evidence);
    x.delta = try al.dupe(u8, c.delta);
    try out.append(al, x);
}

fn fmt(al: std.mem.Allocator, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(al, f, args) catch "";
}

fn signed(al: std.mem.Allocator, d: i64, what: []const u8) []const u8 {
    return fmt(al, "{s}{d} {s}", .{ if (d < 0) "−" else "+", @abs(d), what });
}

fn changed(al: std.mem.Allocator, p: Fp, c: Fp, now: i64, out: *std.ArrayList(Change)) !void {
    var scratch: std.heap.ArenaAllocator = .init(heap);
    defer scratch.deinit();
    const t = scratch.allocator();
    switch (c.kind) {
        .workload => {
            const worse = sevRank(c.sev) > sevRank(p.sev);
            const better = sevRank(c.sev) < sevRank(p.sev);
            if (worse and c.sev != .ok) {
                try add(al, out, .{ .at_ms = now, .tone = if (c.sev == .crit) .crit else .warn, .id = c.key, .ns = c.ns, .matters = true, .delta_up = true, .title = fmt(t, "{s} {s}", .{ c.name, if (c.sev == .crit) "started failing" else "is degraded" }), .evidence = fmt(t, "{d} of {d} ready, was {d} of {d}{s}{s}", .{ c.ready, c.desired, p.ready, p.desired, if (c.say.len > 0) " · " else "", c.say }), .delta = signed(t, @as(i64, c.ready) - p.ready, "ready") });
            } else if (better and c.sev == .ok) {
                try add(al, out, .{ .at_ms = now, .tone = .sig, .id = c.key, .ns = c.ns, .matters = true, .title = fmt(t, "{s} recovered", .{c.name}), .evidence = fmt(t, "{d} of {d} ready, was {d} of {d}", .{ c.ready, c.desired, p.ready, p.desired }), .delta = signed(t, @as(i64, c.ready) - p.ready, "ready") });
            }
            if (!std.mem.eql(u8, c.image, p.image) and c.image.len > 0 and p.image.len > 0) {
                try add(al, out, .{ .at_ms = now, .tone = .sig, .id = c.key, .ns = c.ns, .matters = true, .title = fmt(t, "{s} rolled out {s} → {s}", .{ c.name, p.image, c.image }), .evidence = fmt(t, "{d} of {d} pods ready", .{ c.ready, c.desired }), .delta = "" });
            } else if (c.desired != p.desired) {
                // Scaling is small unless it is the whole workload going or coming back.
                const big = c.desired == 0 or p.desired == 0;
                try add(al, out, .{ .at_ms = now, .tone = .plain, .id = c.key, .ns = c.ns, .matters = big, .title = fmt(t, "{s} scaled {d} → {d}", .{ c.name, p.desired, c.desired }), .evidence = fmt(t, "{d} of {d} ready", .{ c.ready, c.desired }), .delta = signed(t, @as(i64, c.desired) - p.desired, "replicas") });
            }
        },
        .pod => {
            if (c.restarts > p.restarts) {
                const d: i64 = @as(i64, c.restarts) - p.restarts;
                try add(al, out, .{ .at_ms = now, .tone = if (d >= restart_matters) .crit else .plain, .id = c.key, .ns = c.ns, .matters = d >= restart_matters, .delta_up = true, .title = fmt(t, "{s} restarted {d} time{s}", .{ c.name, d, if (d == 1) "" else "s" }), .evidence = fmt(t, "{d} restarts in all{s}{s}", .{ c.restarts, if (c.say.len > 0) " · " else "", c.say }), .delta = signed(t, d, "restarts") });
            }
        },
        .node => {
            if (p.healthy and !c.healthy) {
                try add(al, out, .{ .at_ms = now, .tone = .crit, .id = c.key, .ns = "", .matters = true, .delta_up = true, .title = fmt(t, "node {s} is not ready", .{c.name}), .evidence = if (c.say.len > 0) fmt(t, "{s}", .{c.say}) else "NotReady", .delta = "" });
            } else if (!p.healthy and c.healthy) {
                try add(al, out, .{ .at_ms = now, .tone = .sig, .id = c.key, .ns = "", .matters = true, .title = fmt(t, "node {s} is ready again", .{c.name}), .evidence = "Ready", .delta = "" });
            }
        },
        .config, .secret => {
            if (c.keys != p.keys) {
                const what = if (c.kind == .config) "configmap" else "secret";
                try add(al, out, .{ .at_ms = now, .tone = .plain, .id = c.key, .ns = c.ns, .matters = true, .title = fmt(t, "{s} {s}/{s} changed", .{ what, c.ns, c.name }), .evidence = fmt(t, "{d} key{s} → {d} key{s} · data not read (metadata only)", .{ p.keys, if (p.keys == 1) "" else "s", c.keys, if (c.keys == 1) "" else "s" }), .delta = "" });
            }
        },
        .target => {
            if (p.healthy != c.healthy) {
                try add(al, out, .{ .at_ms = now, .tone = if (c.healthy) .sig else .warn, .id = "", .ns = "", .matters = true, .delta_up = !c.healthy, .title = fmt(t, "ALB target {s} became {s}", .{ c.name, if (c.healthy) "healthy" else "unhealthy" }), .evidence = if (c.say.len > 0) fmt(t, "{s}", .{c.say}) else "", .delta = if (c.healthy) "+1 healthy" else "−1 healthy" });
            }
        },
    }
}

fn appeared(al: std.mem.Allocator, c: Fp, now: i64, out: *std.ArrayList(Change)) !void {
    var scratch: std.heap.ArenaAllocator = .init(heap);
    defer scratch.deinit();
    const t = scratch.allocator();
    switch (c.kind) {
        .workload => try add(al, out, .{ .at_ms = now, .tone = if (c.sev == .crit) .crit else if (c.sev == .warn) .warn else .plain, .id = c.key, .ns = c.ns, .matters = c.sev != .ok, .title = fmt(t, "{s} created", .{c.name}), .evidence = fmt(t, "{d} of {d} ready{s}{s}", .{ c.ready, c.desired, if (c.image.len > 0) " · image tag " else "", c.image }), .delta = "" }),
        .node => try add(al, out, .{ .at_ms = now, .tone = .plain, .id = c.key, .ns = "", .matters = true, .title = fmt(t, "node {s} joined", .{c.name}), .evidence = c.say, .delta = "+1 node" }),
        .config, .secret => try add(al, out, .{ .at_ms = now, .tone = .plain, .id = c.key, .ns = c.ns, .matters = false, .title = fmt(t, "{s} {s}/{s} created", .{ if (c.kind == .config) "configmap" else "secret", c.ns, c.name }), .evidence = fmt(t, "{d} key{s} · data not read (metadata only)", .{ c.keys, if (c.keys == 1) "" else "s" }), .delta = "" }),
        .target => if (!c.healthy) try add(al, out, .{ .at_ms = now, .tone = .warn, .id = "", .ns = "", .matters = true, .delta_up = true, .title = fmt(t, "ALB target {s} registered unhealthy", .{c.name}), .evidence = c.say, .delta = "−1 healthy" }),
        .pod => {},
    }
}

fn vanished(al: std.mem.Allocator, p: Fp, now: i64, out: *std.ArrayList(Change)) !void {
    var scratch: std.heap.ArenaAllocator = .init(heap);
    defer scratch.deinit();
    const t = scratch.allocator();
    switch (p.kind) {
        .workload => try add(al, out, .{ .at_ms = now, .tone = .plain, .id = "", .ns = p.ns, .matters = true, .title = fmt(t, "{s} was removed", .{p.name}), .evidence = fmt(t, "it had {d} of {d} pods ready", .{ p.ready, p.desired }), .delta = "" }),
        .node => try add(al, out, .{ .at_ms = now, .tone = .plain, .id = "", .ns = "", .matters = true, .title = fmt(t, "node {s} left", .{p.name}), .evidence = p.say, .delta = "−1 node" }),
        .config, .secret => try add(al, out, .{ .at_ms = now, .tone = .plain, .id = "", .ns = p.ns, .matters = false, .title = fmt(t, "{s} {s}/{s} was deleted", .{ if (p.kind == .config) "configmap" else "secret", p.ns, p.name }), .evidence = "", .delta = "" }),
        .target, .pod => {},
    }
}

/// How many of `changes` count when only what matters is shown, and how many are newer than `since`.
pub fn tally(changes: []const Change, since_ms: i64, only_matters: bool) struct { shown: usize, total: usize } {
    var shown: usize = 0;
    var total: usize = 0;
    for (changes) |c| {
        if (c.at_ms <= since_ms) continue;
        total += 1;
        if (!only_matters or c.matters) shown += 1;
    }
    return .{ .shown = shown, .total = total };
}

/// The fingerprint file: one tab-separated line per object, after a line with the time.
pub fn writeFps(w: *std.Io.Writer, set: *const FpSet) !void {
    try w.print("at\t{d}\n", .{set.at_ms});
    for (set.items.items) |f| {
        try w.print("{s}\t", .{@tagName(f.kind)});
        inline for (.{ f.key, f.ns, f.name }) |s| {
            try clean(w, s);
            try w.writeByte('\t');
        }
        try w.print("{s}\t{d}\t{d}\t{d}\t{d}\t{d}\t", .{ @tagName(f.sev), f.ready, f.desired, f.restarts, f.keys, @intFromBool(f.healthy) });
        try clean(w, f.image);
        try w.writeByte('\t');
        try clean(w, f.say);
        try w.writeByte('\n');
    }
}

fn clean(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| try w.writeByte(if (ch == '\t' or ch == '\n' or ch == '\r') ' ' else ch);
}

pub fn parseFps(text: []const u8) FpSet {
    var set = FpSet.init();
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        const head = f.next() orelse continue;
        if (std.mem.eql(u8, head, "at")) {
            set.at_ms = std.fmt.parseInt(i64, f.rest(), 10) catch 0;
            continue;
        }
        const kind = std.meta.stringToEnum(FpKind, head) orelse continue;
        const key = f.next() orelse continue;
        const ns = f.next() orelse continue;
        const nm = f.next() orelse continue;
        const sev = std.meta.stringToEnum(Sev, f.next() orelse continue) orelse continue;
        const ready = std.fmt.parseInt(i32, f.next() orelse continue, 10) catch continue;
        const desired = std.fmt.parseInt(i32, f.next() orelse continue, 10) catch continue;
        const restarts = std.fmt.parseInt(u32, f.next() orelse continue, 10) catch continue;
        const keys = std.fmt.parseInt(u32, f.next() orelse continue, 10) catch continue;
        const healthy = (f.next() orelse continue)[0] == '1';
        const image = f.next() orelse "";
        const say = f.next() orelse "";
        set.add(.{ .kind = kind, .key = key, .ns = ns, .name = nm, .sev = sev, .ready = ready, .desired = desired, .restarts = restarts, .keys = keys, .healthy = healthy, .image = image, .say = say });
    }
    return set;
}

// ---------------------------------------------------------------- table filters

/// The three state chips above a table, as bits of `Filter.mask`.
pub const bit_fail: u8 = 1;
pub const bit_degr: u8 = 2;
pub const bit_ok: u8 = 4;

pub fn bucket(s: Sev) usize {
    return switch (s) {
        .crit => 0,
        .warn => 1,
        .unk, .ok => 2,
    };
}

pub const Picks = struct {
    bufs: [8][96]u8 = undefined,
    lens: [8]u8 = @splat(0),
    n: usize = 0,

    pub fn name(p: *const Picks, i: usize) []const u8 {
        return p.bufs[i][0..p.lens[i]];
    }

    pub fn has(p: *const Picks, v: []const u8) bool {
        for (0..p.n) |i| if (std.mem.eql(u8, p.name(i), v)) return true;
        return false;
    }

    pub fn toggle(p: *Picks, v: []const u8) void {
        for (0..p.n) |i| if (std.mem.eql(u8, p.name(i), v)) {
            for (i + 1..p.n) |j| {
                p.bufs[j - 1] = p.bufs[j];
                p.lens[j - 1] = p.lens[j];
            }
            p.n -= 1;
            return;
        };
        if (p.n >= p.bufs.len or v.len == 0 or v.len > 96) return;
        @memcpy(p.bufs[p.n][0..v.len], v);
        p.lens[p.n] = @intCast(v.len);
        p.n += 1;
    }

    /// "a;b".
    pub fn encode(p: *const Picks, w: *std.Io.Writer) !void {
        for (0..p.n) |i| try w.print("{s}{s}", .{ if (i > 0) ";" else "", p.name(i) });
    }

    pub fn decode(p: *Picks, text: []const u8) void {
        p.n = 0;
        var it = std.mem.tokenizeScalar(u8, text, ';');
        while (it.next()) |v| p.toggle(v);
    }
};

pub const Filter = struct {
    /// Which state chips are on; 0 means all rows.
    mask: u8 = 0,
    owner: Picks = .{},
    label: Picks = .{},
    node: Picks = .{},

    pub fn any(f: *const Filter) bool {
        return f.mask != 0 or f.owner.n > 0 or f.label.n > 0 or f.node.n > 0;
    }

    pub fn hash(f: *const Filter) u64 {
        var h = std.hash.Wyhash.init(11);
        h.update(&.{f.mask});
        inline for (.{ &f.owner, &f.label, &f.node }) |p| {
            for (0..p.n) |i| {
                h.update(p.name(i));
                h.update("\x00");
            }
            h.update("\x01");
        }
        return h.final();
    }
};

/// What a table row offers the facets: its state, and the things the pickers choose by.
pub const RowFact = struct {
    sev: Sev,
    owner: []const u8 = "",
    node: []const u8 = "",
    labels: []const km.Label = &.{},
};

pub const Opt = struct { name: []const u8, n: u32 };

/// The choices each picker lists, with how many rows each one covers.
pub const Opts = struct {
    owner: []const Opt = &.{},
    label: []const Opt = &.{},
    node: []const Opt = &.{},
};

fn labelMatches(f: *const Filter, labels: []const km.Label) bool {
    if (f.label.n == 0) return true;
    for (labels) |l| {
        var buf: [96]u8 = undefined;
        const kv = std.fmt.bufPrint(&buf, "{s}={s}", .{ l.key, l.value }) catch continue;
        if (f.label.has(kv)) return true;
    }
    return false;
}

/// True when the row passes the pickers (not the state chips).
pub fn passesPickers(f: *const Filter, x: RowFact) bool {
    if (f.owner.n > 0 and !f.owner.has(x.owner)) return false;
    if (f.node.n > 0 and !f.node.has(x.node)) return false;
    return labelMatches(f, x.labels);
}

const max_label_opts = 300;

fn tally3(al: std.mem.Allocator, m: *std.StringHashMapUnmanaged(u32), name: []const u8, cap: usize) void {
    if (name.len == 0) return;
    if (m.count() >= cap and !m.contains(name)) return;
    const g = m.getOrPut(al, name) catch return;
    if (!g.found_existing) g.value_ptr.* = 0;
    g.value_ptr.* += 1;
}

fn optsOf(al: std.mem.Allocator, m: *std.StringHashMapUnmanaged(u32)) []const Opt {
    const out = al.alloc(Opt, m.count()) catch return &.{};
    var i: usize = 0;
    var it = m.iterator();
    while (it.next()) |e| : (i += 1) out[i] = .{ .name = e.key_ptr.*, .n = e.value_ptr.* };
    std.mem.sort(Opt, out, {}, struct {
        fn lt(_: void, a: Opt, b: Opt) bool {
            if (a.n != b.n) return a.n > b.n;
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);
    return out;
}

/// Counts, filters and orders a table's rows. `rows` holds the rows that passed the namespace and
/// the text filter, and `facts` has the fact of each, in the same order. Afterwards `rows` has only
/// those that pass the pickers and the state chips, failing first (the order inside a state is
/// kept), `counts` holds how many rows of each state passed the pickers, so a chip shows its
/// count before it is clicked, and `opts` lists what the pickers can choose.
pub fn facet(al: std.mem.Allocator, rows: *std.ArrayList(u32), facts: []const RowFact, f: *const Filter, counts: *[3]u32, opts: *Opts) void {
    counts.* = .{ 0, 0, 0 };
    var owners: std.StringHashMapUnmanaged(u32) = .empty;
    var nodes: std.StringHashMapUnmanaged(u32) = .empty;
    var labels: std.StringHashMapUnmanaged(u32) = .empty;
    for (facts) |x| {
        tally3(al, &owners, x.owner, 10_000);
        tally3(al, &nodes, x.node, 10_000);
        for (x.labels) |l| {
            const kv = std.fmt.allocPrint(al, "{s}={s}", .{ l.key, l.value }) catch continue;
            if (kv.len > 96) continue;
            tally3(al, &labels, kv, max_label_opts);
        }
    }
    opts.* = .{ .owner = optsOf(al, &owners), .label = optsOf(al, &labels), .node = optsOf(al, &nodes) };
    const all = rows.items.len;
    var keep: std.ArrayList(u32) = .empty;
    defer keep.deinit(heap);
    var pos: [3]std.ArrayList(u32) = .{ .empty, .empty, .empty };
    defer for (&pos) |*p| p.deinit(heap);
    for (0..@min(all, facts.len)) |i| {
        const x = facts[i];
        if (!passesPickers(f, x)) continue;
        const b = bucket(x.sev);
        counts[b] += 1;
        const on: u8 = switch (b) {
            0 => bit_fail,
            1 => bit_degr,
            else => bit_ok,
        };
        if (f.mask != 0 and f.mask & on == 0) continue;
        pos[b].append(heap, rows.items[i]) catch {};
    }
    keep.clearRetainingCapacity();
    for (pos) |p| keep.appendSlice(heap, p.items) catch {};
    rows.clearRetainingCapacity();
    rows.appendSlice(heap, keep.items) catch {};
}

// ---------------------------------------------------------------- saved views

pub const max_views = 16;
pub const view_name_max = 40;

/// A named set of filters for one Resources tab.
pub const View = struct {
    name: [view_name_max]u8 = undefined,
    name_len: u8 = 0,
    tab: u8 = 0,
    filter: Filter = .{},
    text: [64]u8 = undefined,
    text_len: u8 = 0,

    pub fn nameText(v: *const View) []const u8 {
        return v.name[0..v.name_len];
    }

    pub fn textValue(v: *const View) []const u8 {
        return v.text[0..v.text_len];
    }
};

pub const Pin = struct { ctx: []u8, id: []u8 };

const NsSaved = struct { ctx: []u8, names: []u8 };

/// Everything at-a-glance remembers, in memory and in glance.tsv.
pub const State = struct {
    scope: Scope = .{},
    tracker: Tracker = .{},
    views: [max_views]View = undefined,
    n_views: usize = 0,
    pins: std.ArrayList(Pin) = .empty,
    /// The context `scope`, the tracker and the feed belong to.
    ctx: [256]u8 = undefined,
    ctx_len: usize = 0,
    loaded: bool = false,
    /// The snapshot generation last observed.
    seen_gen: u64 = 0,
    saved_ns: std.ArrayList(NsSaved) = .empty,
    look: std.ArrayList(struct { ctx: []u8, ms: i64 }) = .empty,
    /// The first time this process looked at the context: "new" means newer than the last look,
    /// or newer than this when there was none.
    started_ms: i64 = 0,
    /// With no saved last look: when the fingerprint of the last session was written, so what
    /// changed while Kuberdev was closed counts as new.
    default_look: i64 = 0,
    /// The problems of the last snapshot, for the rail and the counters strip.
    n_fail: u32 = 0,
    n_warn: u32 = 0,
    n_new: u32 = 0,
    // The feed.
    feed_arena: ?std.heap.ArenaAllocator = null,
    feed: std.ArrayList(Change) = .empty,
    baseline: ?FpSet = null,
    baseline_saved_ms: i64 = 0,
    /// Changes the person has not looked at yet, for the rail.
    unseen_matters: u32 = 0,
    dirty: bool = false,

    pub fn context(g: *const State) []const u8 {
        return g.ctx[0..g.ctx_len];
    }

    pub fn setContext(g: *State, name: []const u8) void {
        const n = @min(name.len, g.ctx.len);
        @memcpy(g.ctx[0..n], name[0..n]);
        g.ctx_len = n;
    }

    /// True for a namespace in scope when two or more are chosen. With one or none the caller's
    /// own single-namespace test applies.
    pub fn multi(g: *const State) bool {
        return g.scope.n >= 2;
    }

    pub fn pinned(g: *const State, id: []const u8) bool {
        for (g.pins.items) |p| if (std.mem.eql(u8, p.ctx, g.context()) and std.mem.eql(u8, p.id, id)) return true;
        return false;
    }

    pub fn togglePin(g: *State, id: []const u8) void {
        for (g.pins.items, 0..) |p, i| if (std.mem.eql(u8, p.ctx, g.context()) and std.mem.eql(u8, p.id, id)) {
            heap.free(p.ctx);
            heap.free(p.id);
            _ = g.pins.orderedRemove(i);
            g.dirty = true;
            return;
        };
        const c = heap.dupe(u8, g.context()) catch return;
        const d = heap.dupe(u8, id) catch {
            heap.free(c);
            return;
        };
        g.pins.append(heap, .{ .ctx = c, .id = d }) catch {
            heap.free(c);
            heap.free(d);
            return;
        };
        g.dirty = true;
    }

    pub fn lastLook(g: *const State) i64 {
        for (g.look.items) |l| if (std.mem.eql(u8, l.ctx, g.context())) return l.ms;
        return if (g.default_look > 0) g.default_look else g.started_ms;
    }

    pub fn markSeen(g: *State, now: i64) void {
        g.unseen_matters = 0;
        g.n_new = 0;
        g.dirty = true;
        for (g.look.items) |*l| if (std.mem.eql(u8, l.ctx, g.context())) {
            l.ms = now;
            return;
        };
        const c = heap.dupe(u8, g.context()) catch return;
        g.look.append(heap, .{ .ctx = c, .ms = now }) catch heap.free(c);
    }

    /// Remembers the chosen namespaces ("a,b", or "" for all) for the current context.
    pub fn saveNs(g: *State, names: []const u8) void {
        g.dirty = true;
        for (g.saved_ns.items) |*e| if (std.mem.eql(u8, e.ctx, g.context())) {
            heap.free(e.names);
            e.names = heap.dupe(u8, names) catch &.{};
            return;
        };
        const c = heap.dupe(u8, g.context()) catch return;
        const n = heap.dupe(u8, names) catch {
            heap.free(c);
            return;
        };
        g.saved_ns.append(heap, .{ .ctx = c, .names = n }) catch {
            heap.free(c);
            heap.free(n);
        };
    }

    pub fn savedNs(g: *const State) []const u8 {
        for (g.saved_ns.items) |e| if (std.mem.eql(u8, e.ctx, g.context())) return e.names;
        return "";
    }

    pub fn addView(g: *State, v: View) bool {
        for (g.views[0..g.n_views]) |*o| if (o.tab == v.tab and std.mem.eql(u8, o.nameText(), v.nameText())) {
            o.* = v;
            g.dirty = true;
            return true;
        };
        if (g.n_views >= max_views) return false;
        g.views[g.n_views] = v;
        g.n_views += 1;
        g.dirty = true;
        return true;
    }

    pub fn removeView(g: *State, i: usize) void {
        if (i >= g.n_views) return;
        for (i + 1..g.n_views) |j| g.views[j - 1] = g.views[j];
        g.n_views -= 1;
        g.dirty = true;
    }

    /// Starts the feed over for a context that was just switched to.
    pub fn resetFeed(g: *State) void {
        // The list's own memory is in the arena: forget it before the arena is reset.
        g.feed = .empty;
        if (g.feed_arena) |*a| _ = a.reset(.retain_capacity);
        if (g.baseline) |*b| b.deinit();
        g.baseline = null;
        g.tracker.reset();
        g.unseen_matters = 0;
        g.n_fail = 0;
        g.n_warn = 0;
        g.n_new = 0;
    }

    pub fn feedAlloc(g: *State) std.mem.Allocator {
        if (g.feed_arena == null) g.feed_arena = .init(heap);
        return g.feed_arena.?.allocator();
    }

    /// Keeps the newest `cap` changes, copying them into a fresh arena so the old strings go.
    pub fn trimFeed(g: *State, cap: usize) void {
        if (g.feed.items.len <= cap) return;
        const keep = g.feed.items[g.feed.items.len - cap ..];
        var fresh: std.heap.ArenaAllocator = .init(heap);
        var list: std.ArrayList(Change) = .empty;
        for (keep) |c| {
            var x = c;
            const al = fresh.allocator();
            x.id = al.dupe(u8, c.id) catch "";
            x.ns = al.dupe(u8, c.ns) catch "";
            x.title = al.dupe(u8, c.title) catch "";
            x.evidence = al.dupe(u8, c.evidence) catch "";
            x.delta = al.dupe(u8, c.delta) catch "";
            list.append(al, x) catch {};
        }
        if (g.feed_arena) |*a| a.deinit();
        g.feed_arena = fresh;
        g.feed = list;
    }
};

pub const Writer = std.Io.Writer;

/// glance.tsv: `ns`, `look`, `pin` and `view` lines.
pub fn write(g: *const State, w: *Writer) !void {
    for (g.saved_ns.items) |e| if (e.names.len > 0) try w.print("ns\t{s}\t{s}\n", .{ e.ctx, e.names });
    for (g.look.items) |l| try w.print("look\t{s}\t{d}\n", .{ l.ctx, l.ms });
    for (g.pins.items) |p| try w.print("pin\t{s}\t{s}\n", .{ p.ctx, p.id });
    for (g.views[0..g.n_views]) |*v| {
        try w.print("view\t{s}\t{d}\t{d}\t", .{ v.nameText(), v.tab, v.filter.mask });
        inline for (.{ &v.filter.owner, &v.filter.label, &v.filter.node }) |p| {
            try p.encode(w);
            try w.writeByte('\t');
        }
        try w.print("{s}\n", .{v.textValue()});
    }
}

pub fn parse(g: *State, text: []const u8) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), '\t');
        const kind = f.next() orelse continue;
        if (std.mem.eql(u8, kind, "ns")) {
            const c = f.next() orelse continue;
            const names = f.rest();
            const cd = heap.dupe(u8, c) catch continue;
            const nd = heap.dupe(u8, names) catch continue;
            g.saved_ns.append(heap, .{ .ctx = cd, .names = nd }) catch {};
        } else if (std.mem.eql(u8, kind, "look")) {
            const c = f.next() orelse continue;
            const ms = std.fmt.parseInt(i64, f.rest(), 10) catch continue;
            const cd = heap.dupe(u8, c) catch continue;
            g.look.append(heap, .{ .ctx = cd, .ms = ms }) catch {};
        } else if (std.mem.eql(u8, kind, "pin")) {
            const c = f.next() orelse continue;
            const id = f.rest();
            const cd = heap.dupe(u8, c) catch continue;
            const idd = heap.dupe(u8, id) catch continue;
            g.pins.append(heap, .{ .ctx = cd, .id = idd }) catch {};
        } else if (std.mem.eql(u8, kind, "view")) {
            if (g.n_views >= max_views) continue;
            var v: View = .{};
            const name = f.next() orelse continue;
            if (name.len == 0 or name.len > view_name_max) continue;
            @memcpy(v.name[0..name.len], name);
            v.name_len = @intCast(name.len);
            v.tab = std.fmt.parseInt(u8, f.next() orelse continue, 10) catch continue;
            v.filter.mask = std.fmt.parseInt(u8, f.next() orelse continue, 10) catch continue;
            v.filter.owner.decode(f.next() orelse continue);
            v.filter.label.decode(f.next() orelse continue);
            v.filter.node.decode(f.next() orelse continue);
            const t = f.rest();
            const tn = @min(t.len, v.text.len);
            @memcpy(v.text[0..tn], t[0..tn]);
            v.text_len = @intCast(tn);
            g.views[g.n_views] = v;
            g.n_views += 1;
        }
    }
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "ranking: failing before degraded, older before newer, then the longer reach" {
    var items = [_]Item{
        .{ .sev = .warn, .first_ms = 10, .title = "w-old", .idx = 0 },
        .{ .sev = .crit, .first_ms = 500, .title = "c-new", .idx = 1 },
        .{ .sev = .crit, .first_ms = 100, .title = "c-old", .idx = 2 },
        .{ .sev = .crit, .first_ms = 100, .title = "c-old-long", .reach = 7, .idx = 3 },
        .{ .sev = .warn, .first_ms = 5, .title = "w-oldest", .idx = 4 },
    };
    order(&items, .worst, .state);
    const want = [_]u32{ 3, 2, 1, 4, 0 };
    for (items, want) |it, w| try expectEqual(w, it.idx);
    order(&items, .newest, .state);
    try expectEqual(@as(u32, 1), items[0].idx); // newest failing first
    try expectEqual(@as(u32, 0), items[3].idx); // then the newest degraded
}

test "ranking by group puts the group with the worst problem first" {
    var items = [_]Item{
        .{ .sev = .warn, .first_ms = 1, .title = "a", .group = "alpha", .idx = 0 },
        .{ .sev = .warn, .first_ms = 2, .title = "b", .group = "beta", .idx = 1 },
        .{ .sev = .crit, .first_ms = 3, .title = "c", .group = "beta", .idx = 2 },
    };
    order(&items, .worst, .app);
    try expectEqual(@as(u32, 2), items[0].idx);
    try expectEqual(@as(u32, 1), items[1].idx);
    try expectEqual(@as(u32, 0), items[2].idx);
}

test "the app of an issue is its first workload hop" {
    const path = [_][]const u8{ "ns:payments", "wl:payments/payments-worker", "pod:payments/payments-worker-1" };
    try expectEqualStrings("payments-worker", appOf(&path, "pod:payments/payments-worker-1"));
    try expectEqualStrings("ip-10-0-1-2", appOf(&.{"node:ip-10-0-1-2"}, "node:ip-10-0-1-2"));
}

test "first-seen: a problem keeps its time, a gone one is forgotten and remembered" {
    var t: Tracker = .{};
    defer t.reset();
    t.observe(&.{.{ .id = "a", .title = "A" }}, 100);
    try expect(t.get("a").?.early);
    t.observe(&.{ .{ .id = "a", .title = "A" }, .{ .id = "b", .title = "B" } }, 200);
    try expectEqual(@as(i64, 100), t.get("a").?.first_ms);
    try expect(!t.get("b").?.early);
    try expectEqual(@as(i64, 200), t.get("b").?.first_ms);
    t.observe(&.{.{ .id = "b", .title = "B" }}, 300);
    try expect(t.get("a") == null);
    try expectEqualStrings("A", t.cleared().?.title);
    try expectEqual(@as(i64, 300), t.cleared().?.at_ms);
}

fn fp(kind: FpKind, key: []const u8, name: []const u8) Fp {
    return .{ .kind = kind, .key = key, .name = name, .ns = "shop" };
}

test "fingerprint diff: rollout, failure, restarts, scaling, ConfigMap keys, targets, nodes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    var a = fp(.workload, "wl:shop/checkout", "checkout");
    a.ready = 6;
    a.desired = 6;
    a.image = "4.1.9";
    var a2 = a;
    a2.image = "4.2.0";
    var s = fp(.workload, "wl:shop/search", "search");
    s.ready = 2;
    s.desired = 2;
    var s2 = s;
    s2.ready = 0;
    s2.sev = .crit;
    s2.say = "ImagePullBackOff";
    var pod = fp(.pod, "pod:shop/w-1", "w-1");
    pod.restarts = 2;
    var pod2 = pod;
    pod2.restarts = 4;
    const pod3 = fp(.pod, "pod:shop/w-2", "w-2");
    var pod4 = pod3;
    pod4.restarts = 1;
    var cmap = fp(.config, "cm:shop/cfg", "cfg");
    cmap.keys = 3;
    var cmap2 = cmap;
    cmap2.keys = 4;
    const tg = fp(.target, "tg:x|10.0.0.1|80", "10.0.0.1");
    var tg2 = tg;
    tg2.healthy = false;
    tg2.say = "Target.ResponseCodeMismatch";
    const node = fp(.node, "node:n1", "n1");
    var scaled = fp(.workload, "wl:shop/web", "web");
    scaled.desired = 3;
    scaled.ready = 3;
    var scaled2 = scaled;
    scaled2.desired = 5;
    scaled2.ready = 5;
    const prev = [_]Fp{ a, s, pod, pod3, cmap, tg, node, scaled };
    const cur = [_]Fp{ a2, s2, pod2, pod4, cmap2, tg2, scaled2, fp(.pod, "pod:shop/new", "new"), fp(.node, "node:n2", "n2") };
    var out: std.ArrayList(Change) = .empty;
    try diff(al, &prev, &cur, 1000, &out);
    var found: [8]bool = @splat(false);
    for (out.items) |c| {
        if (std.mem.indexOf(u8, c.title, "checkout rolled out 4.1.9 → 4.2.0") != null) found[0] = c.matters and c.tone == .sig;
        if (std.mem.indexOf(u8, c.title, "search started failing") != null) found[1] = c.matters and c.tone == .crit and std.mem.eql(u8, c.delta, "−2 ready");
        if (std.mem.indexOf(u8, c.title, "w-1 restarted 2 times") != null) found[2] = !c.matters;
        if (std.mem.indexOf(u8, c.title, "w-2 restarted 1 time") != null) found[3] = !c.matters;
        if (std.mem.indexOf(u8, c.title, "configmap shop/cfg changed") != null) found[4] = std.mem.indexOf(u8, c.evidence, "3 keys → 4 keys") != null;
        if (std.mem.indexOf(u8, c.title, "became unhealthy") != null) found[5] = c.matters;
        if (std.mem.indexOf(u8, c.title, "node n1 left") != null) found[6] = c.matters;
        if (std.mem.indexOf(u8, c.title, "web scaled 3 → 5") != null) found[7] = !c.matters;
    }
    for (found) |f| try expect(f);
    // A new pod is not a change; a new node is.
    var new_pod = false;
    var new_node = false;
    for (out.items) |c| {
        if (std.mem.indexOf(u8, c.title, "new") != null and std.mem.indexOf(u8, c.title, "node") == null) new_pod = true;
        if (std.mem.indexOf(u8, c.title, "node n2 joined") != null) new_node = true;
    }
    try expect(!new_pod);
    try expect(new_node);
}

test "restarts at the threshold matter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(Change) = .empty;
    var p = fp(.pod, "pod:shop/p", "p");
    var q = p;
    q.restarts = restart_matters;
    try diff(arena.allocator(), &.{p}, &.{q}, 5, &out);
    try expectEqual(@as(usize, 1), out.items.len);
    try expect(out.items[0].matters);
    p.restarts = 10;
    q.restarts = 10 + restart_matters - 1;
    out.clearRetainingCapacity();
    try diff(arena.allocator(), &.{p}, &.{q}, 5, &out);
    try expect(!out.items[0].matters);
}

test "fingerprints survive the file" {
    var set = FpSet.init();
    defer set.deinit();
    set.at_ms = 42;
    set.add(.{ .kind = .workload, .key = "wl:a/b", .ns = "a", .name = "b", .sev = .warn, .ready = 1, .desired = 2, .image = "1.0", .say = "tab\there" });
    set.add(.{ .kind = .target, .key = "tg:x|1|2", .name = "1", .healthy = false });
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeFps(&w, &set);
    var back = parseFps(w.buffered());
    defer back.deinit();
    try expectEqual(@as(i64, 42), back.at_ms);
    try expectEqual(@as(usize, 2), back.items.items.len);
    try expectEqual(Sev.warn, back.items.items[0].sev);
    try expectEqualStrings("tab here", back.items.items[0].say);
    try expect(!back.items.items[1].healthy);
}

fn pods3() [4]RowFact {
    const app1 = [_]km.Label{.{ .key = "app", .value = "worker" }};
    const app2 = [_]km.Label{.{ .key = "app", .value = "api" }};
    return .{
        .{ .sev = .ok, .owner = "api", .node = "n1", .labels = &app2 },
        .{ .sev = .crit, .owner = "worker", .node = "n1", .labels = &app1 },
        .{ .sev = .warn, .owner = "worker", .node = "n2", .labels = &app1 },
        .{ .sev = .crit, .owner = "api", .node = "n2", .labels = &app2 },
    };
}

test "facets: counts come from the rows, failing rows sort first, pickers and chips filter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const facts = pods3();
    var rows: std.ArrayList(u32) = .empty;
    defer rows.deinit(heap);
    for (0..4) |i| try rows.append(heap, @intCast(i * 10));
    var counts: [3]u32 = undefined;
    var opts: Opts = .{};
    var f: Filter = .{};
    facet(arena.allocator(), &rows, &facts, &f, &counts, &opts);
    try expectEqual([3]u32{ 2, 1, 1 }, counts);
    try expectEqualSlices(&.{ 10, 30, 20, 0 }, rows.items);
    try expectEqual(@as(usize, 2), opts.owner.len);
    try expectEqual(@as(usize, 2), opts.node.len);
    try expectEqualStrings("app=api", opts.label[0].name);
    // The Failing chip alone.
    rows.clearRetainingCapacity();
    for (0..4) |i| try rows.append(heap, @intCast(i * 10));
    f.mask = bit_fail;
    facet(arena.allocator(), &rows, &facts, &f, &counts, &opts);
    try expectEqualSlices(&.{ 10, 30 }, rows.items);
    // An owner pick narrows the counts too, not only the rows.
    rows.clearRetainingCapacity();
    for (0..4) |i| try rows.append(heap, @intCast(i * 10));
    f.mask = 0;
    f.owner.toggle("worker");
    f.label.toggle("app=worker");
    facet(arena.allocator(), &rows, &facts, &f, &counts, &opts);
    try expectEqual([3]u32{ 1, 1, 0 }, counts);
    try expectEqualSlices(&.{ 10, 20 }, rows.items);
    f.node.toggle("n2");
    rows.clearRetainingCapacity();
    for (0..4) |i| try rows.append(heap, @intCast(i * 10));
    facet(arena.allocator(), &rows, &facts, &f, &counts, &opts);
    try expectEqualSlices(&.{20}, rows.items);
}

fn expectEqualSlices(want: []const u32, got: []const u32) !void {
    try std.testing.expectEqualSlices(u32, want, got);
}

test "namespace scope: toggle, encode, decode, prune" {
    var sc: Scope = .{};
    try expect(sc.toggle("payments"));
    try expect(sc.toggle("search"));
    try expect(sc.has("search"));
    var buf: [64]u8 = undefined;
    try expectEqualStrings("payments,search", sc.encode(&buf));
    try expect(sc.toggle("payments"));
    try expectEqualStrings("search", sc.encode(&buf));
    sc.decode("a,b,c");
    try expectEqual(@as(usize, 3), sc.n);
    const known = [_]km.Namespace{ .{ .name = "a", .phase = "Active", .created_at = "" }, .{ .name = "c", .phase = "Active", .created_at = "" } };
    sc.prune(&known);
    try expectEqualStrings("a,c", sc.encode(&buf));
}

test "glance.tsv keeps namespaces, last look, pins and views" {
    var g: State = .{};
    g.setContext("prod");
    g.scope.decode("a,b");
    g.saveNs("a,b");
    g.markSeen(77);
    g.togglePin("wl:a/x");
    var v: View = .{};
    @memcpy(v.name[0..10], "My workers");
    v.name_len = 10;
    v.tab = 0;
    v.filter.mask = bit_fail | bit_degr;
    v.filter.owner.toggle("worker");
    v.filter.label.toggle("app=worker");
    try expect(g.addView(v));
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try write(&g, &w);
    var h: State = .{};
    parse(&h, w.buffered());
    h.setContext("prod");
    try expectEqualStrings("a,b", h.savedNs());
    try expectEqual(@as(i64, 77), h.lastLook());
    try expect(h.pinned("wl:a/x"));
    try expectEqual(@as(usize, 1), h.n_views);
    try expectEqualStrings("My workers", h.views[0].nameText());
    try expectEqual(bit_fail | bit_degr, h.views[0].filter.mask);
    try expect(h.views[0].filter.owner.has("worker"));
    try expect(h.views[0].filter.label.has("app=worker"));
    h.setContext("other");
    try expect(!h.pinned("wl:a/x"));
}
