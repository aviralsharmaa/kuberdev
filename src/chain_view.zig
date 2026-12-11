//! What the chain view shows, apart from how it is drawn. The whole chain (`topology.Graph`)
//! stays the model; this keeps the set of opened and pinned nodes, works out from it which
//! nodes are on screen, and lays only those out. Nothing here touches the UI, so the rules
//! are tested against built graphs (see topology_tests.zig).
const std = @import("std");
const topology = @import("topology.zig");

/// How many nodes of a hop one click shows; a "+ N more" card adds as many again.
pub const hop_step: u32 = 24;
/// The height of a "+ N more" card.
pub const more_h: f32 = 30;
const no_node: u32 = std.math.maxInt(u32);

/// Which of the optional layers are switched on (the toolbar's K8s config, Placement and
/// AWS edge).
pub const Layers = struct {
    cfg: bool = true,
    infra: bool = true,
    aws: bool = true,

    pub fn has(l: Layers, n: *const topology.Node) bool {
        return switch (n.lane) {
            .infra => l.infra,
            .cfg => if (n.aws) l.aws else l.cfg,
            .main => if (n.aws) l.aws else true,
        };
    }
};

/// Which states to show, by a node's own state or the worst of what can be opened from it.
/// Nothing chosen shows every state.
pub const Health = struct {
    failing: bool = false,
    degraded: bool = false,
    healthy: bool = false,

    pub fn any(h: Health) bool {
        return h.failing or h.degraded or h.healthy;
    }

    fn mask(h: Health) u8 {
        return @as(u8, @intFromBool(h.failing)) | @as(u8, @intFromBool(h.degraded)) << 1 | @as(u8, @intFromBool(h.healthy)) << 2;
    }
};

/// One bit per state, as `Health.mask`: failing, degraded (or unknown), healthy.
fn stateBit(sev: topology.Sev) u8 {
    return switch (sev) {
        .crit => 1,
        .warn, .unk => 2,
        .ok => 4,
    };
}

/// What the filter panel lets through: the layers, the chosen namespaces (none chosen shows
/// them all) and the chosen states. A pinned node (a traced issue or a search hit) shows
/// whatever the filter says.
pub const Filter = struct {
    layers: Layers = .{},
    ns: []const []const u8 = &.{},
    health: Health = .{},

    pub fn active(f: Filter) bool {
        return f.ns.len > 0 or f.health.any();
    }

    pub fn hasNamespace(f: Filter, ns: []const u8) bool {
        for (f.ns) |x| if (std.mem.eql(u8, x, ns)) return true;
        return false;
    }

    /// A node shows when it, or anything that can be opened from it, is in a chosen state, so
    /// the way to a failing pod stays on screen.
    pub fn allows(f: Filter, sh: *const Shown, g: *const topology.Graph, i: u32) bool {
        const n = &g.nodes[i];
        if (!f.layers.has(n)) return false;
        if (f.ns.len > 0 and n.namespace.len > 0 and !f.hasNamespace(n.namespace)) return false;
        if (!f.health.any()) return true;
        const reach = stateBit(n.sev) | (if (i < sh.reach.len) sh.reach[i] else 0);
        return reach & f.health.mask() != 0;
    }
};

/// What the chain shows. It starts as the namespaces. Opening a node shows its next hop (the
/// tab on its right edge) or the hop before it (the tab on its left); closing it hides what
/// was only reachable through it. A traced issue path or search hit is pinned: shown as that
/// one route, without the neighbours of its nodes.
pub const Shown = struct {
    /// Opened nodes: id → how many nodes of the next hop to show (owned keys).
    open: std.StringHashMapUnmanaged(u32) = .empty,
    /// Nodes whose previous hop is opened, the same way.
    open_up: std.StringHashMapUnmanaged(u32) = .empty,
    /// Nodes shown whatever is open (owned keys).
    pins: std.StringHashMapUnmanaged(void) = .empty,

    // Derived for the graph on screen, by `derive`.
    /// The graph's nodes, so that `vis` can tell a node's index from its address.
    base: ?[*]const topology.Node = null,
    on: []bool = &.{},
    info: []Info = &.{},
    more: std.ArrayList(More) = .empty,
    /// Every node's next and previous hop, worst state first.
    next: Hops = .{},
    prev: Hops = .{},
    /// The column every node is drawn in: its hop, with an attachment one to the right of
    /// what it hangs on, so that a next hop is always to the right.
    col: []u8 = &.{},
    /// The worst state of anything that can be opened from the node, placement aside.
    below: []topology.Sev = &.{},
    /// Every state (`stateBit`) among what can be opened from the node, placement aside.
    reach: []u8 = &.{},
    count: usize = 0,
    links: usize = 0,
    /// Something was opened, closed, pinned or filtered since the last `derive`.
    stale: bool = true,
    /// What the camera does once the new layout is known.
    then: Then = .keep,

    pub fn deinit(sh: *Shown, gpa: std.mem.Allocator) void {
        inline for (.{ &sh.open, &sh.open_up }) |set| {
            var it = set.keyIterator();
            while (it.next()) |key| gpa.free(key.*);
            set.deinit(gpa);
        }
        sh.unpinAll(gpa);
        sh.pins.deinit(gpa);
        gpa.free(sh.on);
        gpa.free(sh.info);
        gpa.free(sh.col);
        gpa.free(sh.below);
        gpa.free(sh.reach);
        sh.more.deinit(gpa);
        sh.next.deinit(gpa);
        sh.prev.deinit(gpa);
    }

    pub fn isOn(sh: *const Shown, i: u32) bool {
        return i < sh.on.len and sh.on[i];
    }

    pub fn pin(sh: *Shown, gpa: std.mem.Allocator, id: []const u8) void {
        sh.stale = true;
        if (sh.pins.contains(id)) return;
        const key = gpa.dupe(u8, id) catch return;
        sh.pins.put(gpa, key, {}) catch gpa.free(key);
    }

    pub fn unpinAll(sh: *Shown, gpa: std.mem.Allocator) void {
        var it = sh.pins.keyIterator();
        while (it.next()) |key| gpa.free(key.*);
        sh.pins.clearRetainingCapacity();
        sh.stale = true;
    }

    /// Opens a closed node, or closes an open one.
    pub fn toggle(sh: *Shown, gpa: std.mem.Allocator, id: []const u8, up: bool) void {
        const set = if (up) &sh.open_up else &sh.open;
        sh.stale = true;
        if (set.fetchRemove(id)) |kv| return gpa.free(kv.key);
        const key = gpa.dupe(u8, id) catch return;
        set.put(gpa, key, hop_step) catch gpa.free(key);
    }

    pub fn closeAll(sh: *Shown, gpa: std.mem.Allocator) void {
        inline for (.{ &sh.open, &sh.open_up }) |set| {
            var it = set.keyIterator();
            while (it.next()) |key| gpa.free(key.*);
            set.clearRetainingCapacity();
        }
        sh.unpinAll(gpa);
    }
};

pub const Then = union(enum) {
    keep,
    /// The first view of a chain.
    initial,
    /// Keep this node where it is on screen while the layout changes around it.
    hold: struct { i: u32, x: f32, y: f32 },
    center: struct { i: u32, k: f32 },
    /// Fit the traced issue's path.
    path: u32,
};

/// Per shown node: how many nodes its next hop has, and how many of the next and of the
/// previous hop are not on screen.
pub const Info = struct { next: u32 = 0, next_hidden: u32 = 0, prev_hidden: u32 = 0 };

/// A "+ N more" card: the rest of an opened hop.
pub const More = struct { owner: u32, up: bool, hidden: u32, col: u8, x: f32 = 0, y: f32 = 0 };

/// One hop for every node, as offsets into one list.
pub const Hops = struct {
    off: []u32 = &.{},
    items: []u32 = &.{},

    pub fn of(h: *const Hops, i: u32) []const u32 {
        return if (i + 1 < h.off.len) h.items[h.off[i]..h.off[i + 1]] else &.{};
    }

    fn deinit(h: *Hops, gpa: std.mem.Allocator) void {
        gpa.free(h.off);
        gpa.free(h.items);
        h.* = .{};
    }

    /// `pairs` are (from, to); `side` 0 lists every node's "to"s, 1 its "from"s.
    fn fill(h: *Hops, gpa: std.mem.Allocator, g: *const topology.Graph, pairs: []const [2]u32, side: u1) !void {
        h.deinit(gpa);
        const n = g.nodes.len;
        h.off = try gpa.alloc(u32, n + 1);
        @memset(h.off, 0);
        for (pairs) |p| h.off[p[side] + 1] += 1;
        for (1..n + 1) |i| h.off[i] += h.off[i - 1];
        h.items = try gpa.alloc(u32, pairs.len);
        const at = try gpa.dupe(u32, h.off[0..n]);
        defer gpa.free(at);
        for (pairs) |p| {
            h.items[at[p[side]]] = p[1 - side];
            at[p[side]] += 1;
        }
        // Worst state first, so what is failing is inside the first `hop_step`; then by
        // column and name, so the order is the same on every load.
        for (0..n) |i| std.mem.sort(u32, h.items[h.off[i]..h.off[i + 1]], g, struct {
            fn before(gr: *const topology.Graph, a: u32, b: u32) bool {
                const x = &gr.nodes[a];
                const y = &gr.nodes[b];
                if (x.sev != y.sev) return @intFromEnum(x.sev) > @intFromEnum(y.sev);
                if (x.col != y.col) return x.col < y.col;
                return std.mem.order(u8, x.title, y.title) == .lt;
            }
        }.before);
    }
};

/// Works out every node's next and previous hop for a new graph.
pub fn buildHops(sh: *Shown, gpa: std.mem.Allocator, g: *const topology.Graph) !void {
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    const led_to = try gpa.alloc(bool, g.nodes.len);
    defer gpa.free(led_to);
    @memset(led_to, false);
    gpa.free(sh.col);
    sh.col = &.{};
    sh.col = try gpa.alloc(u8, g.nodes.len);
    for (g.nodes, sh.col) |*n, *col| col.* = @min(15, n.col + @intFromBool(n.lane == .infra));
    for (g.edges) |*e| if (g.nodes[e.a].lane == .cfg and g.nodes[e.b].lane != .cfg) {
        sh.col[e.a] = @min(15, sh.col[e.b] + 1);
    };
    for (g.edges) |*e| {
        // An attachment (an HPA, a certificate, a WAF) points at what it hangs on: it is
        // shown as that node's next hop, not the other way round.
        const hangs = g.nodes[e.a].lane == .cfg and g.nodes[e.b].lane != .cfg;
        const p: [2]u32 = if (hangs) .{ e.b, e.a } else .{ e.a, e.b };
        try pairs.append(gpa, p);
        led_to[p[1]] = true;
    }
    // What nothing leads to (a Service that selects no pods) is reached from its namespace.
    var buf: [300]u8 = undefined;
    for (g.nodes, 0..) |*n, i| {
        if (led_to[i] or n.stage == .ns or n.namespace.len == 0) continue;
        const id = std.fmt.bufPrint(&buf, "ns:{s}", .{n.namespace}) catch continue;
        if (g.find(id)) |root| try pairs.append(gpa, .{ root, @intCast(i) });
    }
    try sh.next.fill(gpa, g, pairs.items, 0);
    try sh.prev.fill(gpa, g, pairs.items, 1);
    // A next hop is in a later column, so one pass from the last column back is exact.
    gpa.free(sh.below);
    sh.below = &.{};
    sh.below = try gpa.alloc(topology.Sev, g.nodes.len);
    @memset(sh.below, .ok);
    gpa.free(sh.reach);
    sh.reach = &.{};
    sh.reach = try gpa.alloc(u8, g.nodes.len);
    @memset(sh.reach, 0);
    var c: u8 = 16;
    while (c > 0) {
        c -= 1;
        for (sh.col, 0..) |col, i| if (col == c) for (sh.next.of(@intCast(i))) |m| if (g.nodes[m].lane != .infra and sh.col[m] > c) {
            sh.below[i] = sh.below[i].worst(g.nodes[m].sev).worst(sh.below[m]);
            sh.reach[i] |= stateBit(g.nodes[m].sev) | sh.reach[m];
        };
    }
}

/// Places what is shown as a tree read left to right: a node, then each column of its next
/// hop starting level with it, the nodes of a column stacked, each above its own next hop.
const Lay = struct {
    g: *topology.Graph,
    sh: *Shown,
    kid_off: []const u32,
    kids: []const u32,
    placed: []bool,
    /// The first free y of every column.
    free: [16]f32 = @splat(0),

    fn place(l: *Lay, i: u32, top: f32) f32 {
        const n = &l.g.nodes[i];
        l.placed[i] = true;
        const col: usize = l.sh.col[i];
        const y = @max(top, l.free[col]);
        l.free[col] = y + topology.row_h;
        n.x = @as(f32, @floatFromInt(col)) * topology.col_w;
        n.x0 = n.x;
        n.y = y;
        n.y0 = y;
        var bottom = y + topology.row_h;
        var cur: [16]f32 = @splat(y);
        for (l.kids[l.kid_off[i]..l.kid_off[i + 1]]) |k| {
            if (l.placed[k]) continue;
            const kc: usize = l.sh.col[k];
            cur[kc] = l.place(k, cur[kc]);
            bottom = @max(bottom, cur[kc]);
        }
        for (l.sh.more.items) |*m| if (m.owner == i) {
            const mc: usize = m.col;
            m.x = @as(f32, @floatFromInt(mc)) * topology.col_w;
            m.y = @max(cur[mc], l.free[mc]);
            l.free[mc] = m.y + more_h + 14;
            bottom = @max(bottom, l.free[mc]);
        };
        return bottom;
    }
};

/// Whether following `parent` up from `from` reaches `i` (so `i` may not hang under `from`).
fn hangsUnder(parent: []const u32, from: u32, i: u32) bool {
    var at = from;
    var steps: usize = 0;
    while (at != no_node and steps < 64) : (steps += 1) {
        if (at == i) return true;
        at = parent[at];
    }
    return false;
}

/// Works out what is on screen and where, from what is open and pinned.
pub fn derive(sh: *Shown, gpa: std.mem.Allocator, g: *topology.Graph, f: Filter) !void {
    const n = g.nodes.len;
    if (sh.on.len != n) {
        gpa.free(sh.on);
        sh.on = &.{};
        gpa.free(sh.info);
        sh.info = &.{};
        sh.on = try gpa.alloc(bool, n);
        sh.info = try gpa.alloc(Info, n);
    }
    @memset(sh.on, false);
    @memset(sh.info, .{});
    sh.more.clearRetainingCapacity();
    sh.base = g.nodes.ptr;
    sh.count = 0;
    sh.links = 0;

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const parent = try a.alloc(u32, n);
    @memset(parent, no_node);
    var queue: std.ArrayList(u32) = .empty;
    for (g.nodes, 0..) |*node, i| if (node.stage == .ns and f.allows(sh, g, @intCast(i))) {
        sh.on[i] = true;
        try queue.append(a, @intCast(i));
    };
    var pins = sh.pins.keyIterator();
    while (pins.next()) |id| if (g.find(id.*)) |i| if (!sh.on[i] and f.layers.has(&g.nodes[i])) {
        sh.on[i] = true;
        try queue.append(a, i);
    };
    var qi: usize = 0;
    while (qi < queue.items.len) : (qi += 1) {
        const i = queue.items[qi];
        inline for (.{ false, true }) |up| {
            if ((if (up) sh.open_up else sh.open).get(g.nodes[i].id)) |limit| {
                var added: u32 = 0;
                var hidden: u32 = 0;
                var hidden_col: u8 = 0;
                for ((if (up) sh.prev else sh.next).of(i)) |m| {
                    if (sh.on[m] or !f.allows(sh, g, m)) continue;
                    if (added == limit) {
                        if (hidden == 0) hidden_col = sh.col[m];
                        hidden += 1;
                        continue;
                    }
                    sh.on[m] = true;
                    parent[m] = i;
                    try queue.append(a, m);
                    added += 1;
                }
                if (hidden > 0) try sh.more.append(gpa, .{ .owner = i, .up = up, .hidden = hidden, .col = hidden_col });
            }
        }
    }
    for (queue.items) |i| {
        var info: Info = .{};
        for (sh.next.of(i)) |m| if (f.allows(sh, g, m)) {
            info.next += 1;
            if (!sh.on[m]) info.next_hidden += 1;
        };
        for (sh.prev.of(i)) |m| if (f.allows(sh, g, m) and !sh.on[m]) {
            info.prev_hidden += 1;
        };
        sh.info[i] = info;
    }
    sh.count = queue.items.len;
    for (g.edges) |*e| if (sh.on[e.a] and sh.on[e.b]) {
        sh.links += 1;
    };

    // A pinned node hangs under a neighbour that is on screen (the node before it, else the
    // one after), so a traced route reads as one row.
    for (queue.items) |i| {
        if (parent[i] != no_node or g.nodes[i].stage == .ns) continue;
        inline for (.{ sh.prev, sh.next }) |hop| {
            if (parent[i] == no_node) for (hop.of(i)) |p| if (sh.on[p] and !hangsUnder(parent, p, i)) {
                parent[i] = p;
                break;
            };
        }
    }
    const kid_off = try a.alloc(u32, n + 1);
    @memset(kid_off, 0);
    for (queue.items) |i| if (parent[i] != no_node) {
        kid_off[parent[i] + 1] += 1;
    };
    for (1..n + 1) |i| kid_off[i] += kid_off[i - 1];
    const kids = try a.alloc(u32, queue.items.len);
    const at = try a.dupe(u32, kid_off[0..n]);
    for (queue.items) |i| if (parent[i] != no_node) {
        kids[at[parent[i]]] = i;
        at[parent[i]] += 1;
    };
    const placed = try a.alloc(bool, n);
    @memset(placed, false);
    var lay: Lay = .{ .g = g, .sh = sh, .kid_off = kid_off, .kids = kids, .placed = placed };
    var cursor: f32 = 0;
    for (queue.items) |i| if (g.nodes[i].stage == .ns) {
        cursor = lay.place(i, cursor);
    };
    for (queue.items) |i| if (!placed[i]) {
        cursor = lay.place(i, cursor);
    };
}


/// Pins a node that may be hidden, and the way to it from its namespace, as one route.
pub fn pinPath(sh: *Shown, gpa: std.mem.Allocator, g: *const topology.Graph, i: u32) void {
    var at = i;
    var steps: usize = 0;
    while (steps < 16) : (steps += 1) {
        sh.pin(gpa, g.nodes[at].id);
        const before = sh.prev.of(at);
        if (before.len == 0) break;
        at = before[0];
    }
}

/// Opens a node and then the first node of each hop after it, down the request chain: one
/// route to the edge, with the other nodes of every hop beside it.
pub fn openRoute(sh: *Shown, gpa: std.mem.Allocator, g: *const topology.Graph, i: u32, f: Filter) void {
    var at = i;
    var steps: usize = 0;
    while (steps < 12) : (steps += 1) {
        var first: ?u32 = null;
        for (sh.next.of(at)) |m| if (g.nodes[m].lane == .main and f.allows(sh, g, m)) {
            first = m;
            break;
        };
        const to = first orelse break;
        if (!sh.open.contains(g.nodes[at].id)) sh.toggle(gpa, g.nodes[at].id, false);
        at = to;
    }
    sh.stale = true;
}
