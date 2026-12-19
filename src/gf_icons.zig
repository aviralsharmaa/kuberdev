//! Kuberdev object icons: 16 × 16 line glyphs drawn in currentColor, so state colors apply.
//! Same glyphs as design-options/futuristic-ui/icons.js. Registered through `ui.app_icons`,
//! then drawn with `ui.icon(c, topology.Kind.icon(kind), .{ .size = 14, .color = ... })`.
const std = @import("std");
const ui = @import("myzig").ui;

const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.35\" stroke-linecap=\"round\" stroke-linejoin=\"round\">";
const tail = "</svg>";

fn dot(comptime x: []const u8, comptime y: []const u8) []const u8 {
    return "<circle cx=\"" ++ x ++ "\" cy=\"" ++ y ++ "\" r=\"1.05\" fill=\"currentColor\" stroke=\"none\"/>";
}

const icons = [_]struct { []const u8, []const u8 }{
    .{ "gf.namespace", head ++ "<rect x=\"2\" y=\"3\" width=\"12\" height=\"10\" rx=\"1.5\" stroke-dasharray=\"2.2 1.6\"/><path d=\"M4.6 6h3.2\"/>" ++ tail },
    .{ "gf.deployment", head ++ "<path d=\"M13.2 8.4A5.2 5.2 0 1 1 11.6 4.3\"/><path d=\"M13.4 2.5v2.6h-2.6\"/><rect x=\"6.1\" y=\"6.1\" width=\"3.8\" height=\"3.8\" rx=\".5\"/>" ++ tail },
    .{ "gf.statefulset", head ++ "<rect x=\"2.5\" y=\"2.4\" width=\"11\" height=\"3\" rx=\".8\"/><rect x=\"2.5\" y=\"6.5\" width=\"11\" height=\"3\" rx=\".8\"/><rect x=\"2.5\" y=\"10.6\" width=\"11\" height=\"3\" rx=\".8\"/>" ++ dot("4.6", "3.9") ++ dot("4.6", "8") ++ dot("4.6", "12.1") ++ tail },
    .{ "gf.pod", head ++ "<path d=\"M8 1.8l5.2 3v6.4L8 14.2l-5.2-3V4.8z\"/><path d=\"M2.8 4.8L8 7.8l5.2-3M8 7.8v6.4\"/>" ++ tail },
    .{ "gf.service", head ++ "<circle cx=\"3.4\" cy=\"8\" r=\"1.6\"/><circle cx=\"12.6\" cy=\"3.4\" r=\"1.4\"/><circle cx=\"12.6\" cy=\"8\" r=\"1.4\"/><circle cx=\"12.6\" cy=\"12.6\" r=\"1.4\"/><path d=\"M5 8h6.2M4.8 7.2l6.5-3.3M4.8 8.8l6.5 3.3\"/>" ++ tail },
    .{ "gf.endpointslice", head ++ dot("3.6", "4") ++ "<path d=\"M6 4h7.6\"/>" ++ dot("3.6", "8") ++ "<path d=\"M6 8h7.6\"/><circle cx=\"3.6\" cy=\"12\" r=\"1.05\"/><path d=\"M6 12h4.4\"/>" ++ tail },
    .{ "gf.ingress", head ++ "<path d=\"M9.4 2.5h3.1a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H9.4\"/><path d=\"M2 8h8.6M7.6 5l3 3-3 3\"/>" ++ tail },
    .{ "gf.targetgroup", head ++ "<circle cx=\"8\" cy=\"8\" r=\"5.4\"/><circle cx=\"8\" cy=\"8\" r=\"2.1\"/><path d=\"M8 1v2.4M8 12.6V15M1 8h2.4M12.6 8H15\"/>" ++ tail },
    .{ "gf.listenerrule", head ++ "<path d=\"M2.4 3h11.2L9.3 8.3v4.3l-2.6 1.3V8.3z\"/>" ++ tail },
    .{ "gf.alb", head ++ "<path d=\"M8 2.4v11.2M4.6 13.6h6.8M2.8 5h10.4\"/><path d=\"M2.8 5L1.1 9h3.4zM13.2 5l-1.7 4h3.4z\"/><circle cx=\"8\" cy=\"2.6\" r=\".9\"/>" ++ tail },
    .{ "gf.route53", head ++ "<circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M2 8h12M8 2c1.8 1.7 2.7 3.7 2.7 6S9.8 12.3 8 14M8 2C6.2 3.7 5.3 5.7 5.3 8s.9 4.3 2.7 6\"/>" ++ tail },
    .{ "gf.node", head ++ "<rect x=\"4\" y=\"4\" width=\"8\" height=\"8\" rx=\"1\"/><rect x=\"6.4\" y=\"6.4\" width=\"3.2\" height=\"3.2\"/><path d=\"M6 1.8V4M10 1.8V4M6 12v2.2M10 12v2.2M1.8 6H4M1.8 10H4M12 6h2.2M12 10h2.2\"/>" ++ tail },
    .{ "gf.subnet", head ++ "<rect x=\"2\" y=\"3\" width=\"12\" height=\"10\" rx=\"1\"/><path d=\"M2 8h12M8 3v10\"/>" ++ dot("5", "5.5") ++ tail },
    .{ "gf.vpc", head ++ "<path d=\"M4.6 12.6h7a3 3 0 0 0 .5-6 4 4 0 0 0-7.6-1A3.4 3.4 0 0 0 4.6 12.6z\"/><path d=\"M6.4 10h3.2\"/>" ++ tail },
    .{ "gf.hpa", head ++ "<rect x=\"6.4\" y=\"4.4\" width=\"3.2\" height=\"7.2\" rx=\".6\"/><path d=\"M1.4 8h3.4M14.6 8h-3.4M3.3 6.1L1.4 8l1.9 1.9M12.7 6.1l1.9 1.9-1.9 1.9\"/>" ++ tail },
    .{ "gf.configmap", head ++ "<path d=\"M2.5 4h11M2.5 8h11M2.5 12h11\"/><circle cx=\"6\" cy=\"4\" r=\"1.4\" fill=\"#111110\"/><circle cx=\"10.6\" cy=\"8\" r=\"1.4\" fill=\"#111110\"/><circle cx=\"5\" cy=\"12\" r=\"1.4\" fill=\"#111110\"/>" ++ tail },
    .{ "gf.secret", head ++ "<circle cx=\"5\" cy=\"8\" r=\"2.8\"/><path d=\"M7.8 8H14.2M11.6 8v2.5M13.8 8v1.8\"/>" ++ tail },
    .{ "gf.pvc", head ++ "<ellipse cx=\"8\" cy=\"4\" rx=\"5\" ry=\"1.8\"/><path d=\"M3 4v8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V4\"/><path d=\"M3 8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8\"/>" ++ tail },
    .{ "gf.acm", head ++ "<circle cx=\"8\" cy=\"6.4\" r=\"4.1\"/><path d=\"M5.8 9.8l-1 4.7L8 13l3.2 1.5-1-4.7\"/><path d=\"M6.3 6.5l1.2 1.2 2.2-2.3\"/>" ++ tail },
    .{ "gf.waf", head ++ "<path d=\"M8 1.8l5 1.9v4.1c0 3.2-2.1 5.6-5 6.4-2.9-.8-5-3.2-5-6.4V3.7z\"/><path d=\"M5.2 6.6h5.6M5.2 9.2h5.6M8 6.6v2.6M6.4 9.2v2M9.6 9.2v2\"/>" ++ tail },
    // The rail's sections: a gauge (Overview), a list in the Gada's seven-sided head (Resources),
    // a hop forking in two (Topology), a cloud over a load balancer's fork (AWS).
    // at-a-glance icons go here
    .{ "gf.nav.needs", head ++ "<path d=\"M8 2l6 11H2z\"/><path d=\"M8 6.8v3\"/><path d=\"M8 11.5v.4\"/>" ++ tail },
    .{ "gf.nav.changes", head ++ "<circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M8 4.6V8l2.6 1.6\"/>" ++ tail },
    .{ "gf.nav.apps", head ++ "<rect x=\"2\" y=\"2\" width=\"5\" height=\"5\"/><rect x=\"9\" y=\"2\" width=\"5\" height=\"5\"/><rect x=\"2\" y=\"9\" width=\"5\" height=\"5\"/><rect x=\"9\" y=\"9\" width=\"5\" height=\"5\"/>" ++ tail },
    .{ "gf.nav.overview", head ++ "<path d=\"M2.6 11.4a5.4 5.4 0 0 1 10.8 0\"/><path d=\"M8 11.4l2.9-4\"/><path d=\"M2.4 13.6h11.2\"/><path d=\"M4.1 7.4l.7.6M8 5.4v.9\"/>" ++ dot("8", "11.4") ++ tail },
    .{ "gf.nav.resources", head ++ "<path d=\"M8 2.2l4.85 2.33 1.19 5.25-3.35 4.21H5.31L1.96 9.78l1.19-5.25z\"/><path d=\"M5.6 7.3h4.8M5.6 9.4h4.8M5.6 11.5h2.8\"/>" ++ tail },
    .{ "gf.nav.topology", head ++ "<rect x=\"1.8\" y=\"6.6\" width=\"2.8\" height=\"2.8\" rx=\".6\"/><rect x=\"11.4\" y=\"2.4\" width=\"2.8\" height=\"2.8\" rx=\".6\"/><rect x=\"11.4\" y=\"10.8\" width=\"2.8\" height=\"2.8\" rx=\".6\"/><path d=\"M4.6 8h3.2M7.8 8V3.8h3.6M7.8 8v4.2h3.6\"/>" ++ tail },
    .{ "gf.nav.aws", head ++ "<path d=\"M4.5 10.6h7.1a2.6 2.6 0 0 0 .2-5.2 3.8 3.8 0 0 0-7.3-.9A3 3 0 0 0 4.5 10.6z\"/><path d=\"M8 10.6v2.2M8 12.8l-2.2 1.2M8 12.8l2.2 1.2\"/>" ++ tail },
    // dashboards icons go here
    // The shell: Settings and the rail's collapse.
    .{ "gf.settings", head ++ "<circle cx=\"8\" cy=\"8\" r=\"2.2\"/><path d=\"M8 1.6v1.8M8 12.6v1.8M1.6 8h1.8M12.6 8h1.8M3.5 3.5l1.3 1.3M11.2 11.2l1.3 1.3M3.5 12.5l1.3-1.3M11.2 4.8l1.3-1.3\"/><circle cx=\"8\" cy=\"8\" r=\"4.6\"/>" ++ tail },
    .{ "gf.sidebar", head ++ "<rect x=\"1.8\" y=\"2.6\" width=\"12.4\" height=\"10.8\" rx=\"1.4\"/><path d=\"M6 2.6v10.8M10.4 6.2L8.6 8l1.8 1.8\"/>" ++ tail },
    .{ "gf.sidebar.open", head ++ "<rect x=\"1.8\" y=\"2.6\" width=\"12.4\" height=\"10.8\" rx=\"1.4\"/><path d=\"M6 2.6v10.8M8.8 6.2L10.6 8l-1.8 1.8\"/>" ++ tail },
};

const map = std.StaticStringMap([]const u8).initComptime(icons);

fn lookup(name: []const u8) ?[]const u8 {
    return map.get(name);
}

/// Registers the icons. Call before the first frame.
pub fn install() void {
    ui.app_icons.* = &lookup;
}

test "every topology kind has a registered icon" {
    const topology = @import("topology.zig");
    for (std.meta.tags(topology.Kind)) |k| try std.testing.expect(lookup(k.icon()) != null);
}
