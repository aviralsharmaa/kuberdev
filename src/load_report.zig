//! `zig build load-report -- <context>`: loads one Kubernetes context with Kuberdev's loader
//! (read-only) and prints every slice count, the issues, per-request timings, and load_ms.
const std = @import("std");
const builtin = @import("builtin");
const kubernetes = @import("kubernetes.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
    defer args.deinit();
    _ = args.next();
    const context = args.next() orelse {
        std.debug.print("usage: zig build load-report -- <kube-context>\n", .{});
        std.process.exit(2);
    };

    var snapshot = kubernetes.loadFor(gpa, io, context);
    defer snapshot.deinit();

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const w = struct {
        fn line(list: *std.ArrayList(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, values: anytype) void {
            const text = std.fmt.allocPrint(allocator, fmt ++ "\n", values) catch return;
            defer allocator.free(text);
            list.appendSlice(allocator, text) catch {};
        }
    }.line;

    w(&out, gpa, "Kuberdev load report ({s} build)", .{@tagName(builtin.mode)});
    w(&out, gpa, "context      {s}", .{snapshot.context()});
    w(&out, gpa, "kubectl      {s}", .{snapshot.toolPath()});
    w(&out, gpa, "version      {s}", .{snapshot.kubernetes_version});
    w(&out, gpa, "load_ms      {d}", .{snapshot.load_ms});
    w(&out, gpa, "fatal issue  {s}", .{if (snapshot.issueText().len > 0) snapshot.issueText() else "none"});
    w(&out, gpa, "", .{});
    w(&out, gpa, "counts", .{});
    const counts = [_]struct { []const u8, usize }{
        .{ "contexts", snapshot.context_items.len },
        .{ "nodes", snapshot.node_items.len },
        .{ "pods", snapshot.pod_items.len },
        .{ "namespaces", snapshot.namespace_items.len },
        .{ "network (services + ingresses)", snapshot.network_items.len },
        .{ "ingresses", snapshot.ingress_items.len },
        .{ "endpoint slices", snapshot.endpoint_slice_items.len },
        .{ "target group bindings", snapshot.target_group_binding_items.len },
        .{ "workloads", snapshot.workload_items.len },
        .{ "events (most recent)", snapshot.event_items.len },
        .{ "warning events", snapshot.warnings },
        .{ "config maps", snapshot.config_map_items.len },
        .{ "secrets (metadata)", snapshot.secret_items.len },
        .{ "storage", snapshot.storage_items.len },
        .{ "autoscalers", snapshot.autoscaler_items.len },
        .{ "pod metrics", snapshot.pod_metrics.len },
        .{ "node metrics", snapshot.node_metrics.len },
        .{ "alerts", snapshot.alerts.len },
    };
    for (counts) |entry| w(&out, gpa, "  {s:<32} {d}", .{ entry[0], entry[1] });
    w(&out, gpa, "  {s:<32} {}", .{ "vpa available", snapshot.vpa_available });
    w(&out, gpa, "", .{});
    w(&out, gpa, "issues ({d})", .{snapshot.issues().len});
    for (snapshot.issues()) |issue| w(&out, gpa, "  - {s}", .{issue});
    w(&out, gpa, "", .{});
    w(&out, gpa, "requests (all concurrent)", .{});
    for (snapshot.timings) |timing| w(&out, gpa, "  {s:<32} {d:>6} ms {d:>10} bytes {s}", .{ timing.label, timing.ms, timing.bytes, if (timing.ok) "ok" else "failed" });
    try std.Io.File.stdout().writeStreamingAll(io, out.items);
}
