//! What "Copy" puts on the clipboard: a chain object or an issue as plain text, with Markdown
//! headings, ready to paste into a chat with an assistant or into a ticket. It holds what the
//! inspector shows and nothing more: names, states, what Kubernetes and AWS said, the links and
//! the read-only commands. Never Secret values: the graph has none.
const std = @import("std");
const topology = @import("topology.zig");

const W = *std.Io.Writer;

/// One object in the chain: its kind, name and state, what the API says, its facts, the issue
/// paths it is on, its links in and out, and the read-only commands for it.
pub fn node(w: W, g: *const topology.Graph, i: u32, context: []const u8) !void {
    const n = &g.nodes[i];
    try w.print("### {s} {s}{s}{s} · {s}\n", .{ n.kind.label(), n.namespace, if (n.namespace.len > 0) "/" else "", n.title, n.sev.label() });
    try w.print("Kubernetes context: {s}", .{context});
    if (n.lane == .main and n.stage != .none) try w.print(" · hop {d} of the chain ({s})", .{ n.col + 1, topology.stage_labels[@intFromEnum(n.stage)] });
    try w.writeAll("\n");
    if (n.sub.len > 0) try w.print("{s}\n", .{n.sub});
    if (n.detail.len > 0) {
        try w.print("\n{s}:\n", .{if (n.aws) "What AWS says" else "What Kubernetes says"});
        try indent(w, n.detail);
    }
    if (n.facts.len > 0) {
        try w.writeAll("\nFacts:\n");
        for (n.facts) |f| try w.print("- {s}: {s}\n", .{ f.k, f.v });
    }
    if (n.end.len > 0) try w.print("\nWhy the chain stops here: {s}\n", .{n.end});
    var on_issue = false;
    for (g.issues) |*iss| if (std.mem.indexOfScalar(u32, iss.path, i) != null) {
        if (!on_issue) try w.writeAll("\nOn issue paths:\n");
        on_issue = true;
        try w.print("- {s} ({s}){s}\n", .{ iss.title, iss.sev.label(), if (iss.root == i) ", starts here" else "" });
    };
    try links(w, g, if (i < g.edges_in.len) g.edges_in[i] else &.{}, "Links in", true);
    try links(w, g, if (i < g.edges_out.len) g.edges_out[i] else &.{}, "Links out", false);
    try commands(w, n.cmds);
}

/// One issue path: what breaks and where, what the API says, every hop, the impact, the next
/// step, and the read-only commands.
pub fn issue(w: W, g: *const topology.Graph, iss: *const topology.Issue, context: []const u8) !void {
    try w.print("### Issue · {s} · {s}\n", .{ iss.sev.label(), iss.title });
    try w.print("Kubernetes context: {s}", .{context});
    if (iss.root < g.nodes.len) {
        const r = &g.nodes[iss.root];
        try w.print(" · breaks at {s}", .{if (r.lane == .main and r.stage != .none) topology.stage_labels[@intFromEnum(r.stage)] else r.kind.label()});
    }
    try w.print(" · {d} hops traced\n", .{iss.path.len});
    if (iss.detail.len > 0) {
        const aws = iss.root < g.nodes.len and g.nodes[iss.root].aws;
        try w.print("\n{s}:\n", .{if (aws) "What AWS says" else "What Kubernetes says"});
        try indent(w, iss.detail);
    }
    try w.writeAll("\nPath:\n");
    for (iss.path, 1..) |idx, k| if (idx < g.nodes.len) {
        const n = &g.nodes[idx];
        try w.print("{d}. {s} {s}{s}{s}", .{ k, n.kind.label(), n.namespace, if (n.namespace.len > 0) "/" else "", n.title });
        if (idx == iss.root) try w.writeAll(" (where it breaks)");
        if (n.sub.len > 0) try w.print(": {s}", .{n.sub});
        try w.writeAll("\n");
    };
    if (iss.impact.len > 0) try w.print("\nImpact: {s}\n", .{iss.impact});
    if (iss.next.len > 0) try w.print("Next step: {s}\n", .{iss.next});
    try commands(w, iss.cmds);
}

/// A row's object: the chain's write-up when the chain has it, else its kind and name.
pub fn object(a: std.mem.Allocator, g: ?*const topology.Graph, id: []const u8, context: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    if (g) |graph| if (graph.find(id)) |i| {
        try node(&out.writer, graph, i, context);
        return out.toOwnedSlice();
    };
    try out.writer.print("{s} (Kubernetes context {s}; not on the chain)\n", .{ id, context });
    return out.toOwnedSlice();
}

fn indent(w: W, text: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| try w.print("    {s}\n", .{l});
}

fn links(w: W, g: *const topology.Graph, edges: []const u32, title: []const u8, incoming: bool) !void {
    if (edges.len == 0) return;
    try w.print("\n{s}:\n", .{title});
    for (edges) |ei| {
        const e = &g.edges[ei];
        const o = &g.nodes[if (incoming) e.a else e.b];
        try w.print("- {s} {s}: {s}{s}\n", .{ o.kind.label(), o.title, e.evidence, if (e.sev == .unk) " (no evidence)" else "" });
    }
}

fn commands(w: W, cmds: []const []const u8) !void {
    if (cmds.len == 0) return;
    try w.writeAll("\nRead-only commands:\n```\n");
    for (cmds) |cmd| try w.print("{s}\n", .{cmd});
    try w.writeAll("```\n");
}
