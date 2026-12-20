//! The texts handed to a coding agent: the prompt of "Ask Claude", the widget list, and "Copy for
//! agent" for a panel that does not work. Pure.
const std = @import("std");
const schema = @import("schema.zig");
const tf = @import("transform.zig");

/// "Ask a coding agent for a dashboard": the folder, where the rules are, and what to do.
/// `want` is what the person typed (may be empty); `widget` is the widget they asked for, or "".
pub fn ask(a: std.mem.Allocator, folder: []const u8, want: []const u8, widget: []const u8) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const out = &w.writer;
    try out.writeAll("# Kuberdev dashboard request\n\n");
    try out.print("Write one Kuberdev dashboard file for: {s}\n\n", .{if (want.len > 0) want else "(describe what you want to see here)"});
    try out.print("- Write it to `{s}/<name>.dashboard.json`. Kuberdev watches that folder and shows the file by itself: do not import or open anything.\n", .{folder});
    try out.print("- Read `{s}/AGENTS.md` first (the file format, the 11 widgets, the transform steps, the limits), then `{s}/DATA.md` (how to get the data and what SigNoz answers). `{s}/examples/` has three working dashboards.\n", .{ folder, folder, folder });
    try out.writeAll("- Use the SigNoz MCP server to find service, attribute and field names, and run each panel's query once. Write the transform against the real answer.\n");
    try out.writeAll("- The schema is `kuberdev-dashboard/1`. Use the placeholders `{{from}}`, `{{to}}`, `{{step}}`, `{{namespaces}}` and `{{context}}` in queries; never write an API key or a host name.\n");
    if (widget.len > 0) try out.print("- Prefer the `{s}` widget where it fits.\n", .{widget});
    try out.writeAll("- Do not change other files in that folder. When you are done, say the file name; Kuberdev shows a review of the new file.\n");
    return w.written();
}

/// The widgets and the rows each needs, for an agent that writes a panel.
pub fn widgetList(a: std.mem.Allocator) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const out = &w.writer;
    try out.writeAll("Kuberdev widgets (field values are column names of the rows the transform ends with):\n");
    for (schema.WidgetKind.all) |k| {
        try out.print("- {s}: needs", .{@tagName(k)});
        const req = k.required();
        if (req.len == 0) try out.writeAll(" nothing") else for (req, 0..) |r, i| try out.print("{s} {s}", .{ if (i > 0) "," else "", r });
        const opt = k.optional();
        if (opt.len > 0) {
            try out.writeAll("; optional");
            for (opt, 0..) |r, i| try out.print("{s} {s}", .{ if (i > 0) "," else "", r });
        }
        try out.writeAll("\n");
    }
    try out.writeAll("Steps: select, map, filter, group, sum, rate, compute, sort, top, unit, state, join, append, parent. Full rules: AGENTS.md in the dashboards folder.\n");
    return w.written();
}

/// A panel that does not work, with what Kuberdev saw, so an agent can fix it in one go.
pub fn fix(a: std.mem.Allocator, dashboard: []const u8, panel_json: []const u8, problem: []const u8, sent: []const u8, sample: []const u8) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const out = &w.writer;
    try out.print("A panel in the Kuberdev dashboard file `{s}.dashboard.json` does not work. Fix that panel in the file and keep the rest.\n\n", .{dashboard});
    try out.print("What Kuberdev says:\n{s}\n\nThe panel:\n```json\n{s}\n```\n", .{ problem, panel_json });
    if (sent.len > 0) try out.print("\nThe request it sent (placeholders filled):\n```json\n{s}\n```\n", .{sent});
    if (sample.len > 0) try out.print("\nThe start of SigNoz's answer:\n```json\n{s}\n```\n", .{sample});
    try out.writeAll("\nThe format is in AGENTS.md next to the file. The answer has no secrets.\n");
    return w.written();
}

test "the ask prompt names the folder, the documents and the MCP server" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p = try ask(arena.allocator(), "/Users/x/Library/Application Support/Kuberdev/dashboards", "errors by service", "bar");
    try std.testing.expect(std.mem.indexOf(u8, p, "/dashboards/<name>.dashboard.json") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "/dashboards/AGENTS.md") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "/dashboards/DATA.md") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "SigNoz MCP") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "errors by service") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "`bar` widget") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "never write an API key") != null);
}

test "the widget list names every widget" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const l = try widgetList(arena.allocator());
    for (schema.WidgetKind.all) |k| try std.testing.expect(std.mem.indexOf(u8, l, @tagName(k)) != null);
}

test "the fix text carries the panel and the problem" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try fix(arena.allocator(), "pay", "{\"title\":\"A\"}", "Step 2 · map: label 'x' not found", "{}", "{\"status\":\"success\"}");
    try std.testing.expect(std.mem.indexOf(u8, t, "pay.dashboard.json") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "Step 2 · map") != null);
    _ = tf;
}
