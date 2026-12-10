//! Signal Graphite: warm graphite where color only ever means state.
//! Lime = live, selected, primary action. Amber = degraded or above the 75% line.
//! Red = failing. The Goldfish orange appears only in the logo.
//! Contract: design-options/futuristic-ui/NOTES.md and styles.css.
const std = @import("std");
const ui = @import("myzig").ui;
const topology = @import("topology.zig");

pub const ink0 = ui.Color.hex(0x0b0b0a);
pub const ink1 = ui.Color.hex(0x111110);
pub const ink2 = ui.Color.hex(0x181816);
pub const ink3 = ui.Color.hex(0x201f1c);
pub const ink4 = ui.Color.hex(0x2c2b27);
pub const rule = ui.Color.hex(0x242320);
pub const rule2 = ui.Color.hex(0x34332e);
pub const rule3 = ui.Color.hex(0x4b4a43);
pub const bone = ui.Color.hex(0xeceae1);
pub const bone2 = ui.Color.hex(0xb8b5aa);
pub const bone3 = ui.Color.hex(0x858277);
pub const bone4 = ui.Color.hex(0x5a5850);
pub const sig = ui.Color.hex(0xd6f53d);
pub const warn = ui.Color.hex(0xf4b740);
pub const crit = ui.Color.hex(0xff4b3a);
pub const brand = ui.Color.hex(0xf59a45);

/// Numerals and page titles: ships with macOS.
pub const num_family = "DIN Condensed";

pub const theme: ui.Theme = blk: {
    var t = ui.Theme.dark_theme;
    t.background = ink0;
    t.surface = ink1;
    t.surface_hover = ink2;
    t.text = bone;
    t.muted = bone3;
    t.border = rule2;
    t.accent = sig;
    t.accent_hover = ui.Color.hex(0xe2fb6a);
    t.accent_text = ink0;
    t.track = ink4;
    t.knob = sig;
    t.warning = warn;
    t.danger = crit;
    t.success = bone2;
    t.ring = sig;
    break :blk t;
};

pub fn sevColor(s: topology.Sev) ui.Color {
    return switch (s) {
        .ok => bone2,
        .unk => bone4,
        .warn => warn,
        .crit => crit,
    };
}

/// The color of a percentage against the 75% alert line.
pub fn pctColor(v: f64) ui.Color {
    return if (v >= 90) crit else if (v >= 75) warn else bone2;
}

pub fn pctSev(v: f64) topology.Sev {
    return if (v >= 90) .crit else if (v >= 75) .warn else .ok;
}

/// Uppercase copy in frame memory, for mono labels.
pub fn upper(c: *ui.Context, s: []const u8) []const u8 {
    const out = c.alloc().alloc(u8, s.len) catch return s;
    for (s, 0..) |ch, i| out[i] = std.ascii.toUpper(ch);
    return out;
}

/// A mono, uppercase, tracked label (the prototype's `.lbl`).
pub fn label(c: *ui.Context, s: []const u8, color: ui.Color) void {
    ui.text(c, upper(c, s), .{ .size = 10, .weight = .semibold, .mono = true, .color = color });
}

/// Mono body text.
pub fn mono(c: *ui.Context, s: []const u8, size: f32, color: ui.Color) void {
    ui.text(c, s, .{ .size = size, .mono = true, .color = color });
}

/// DIN Condensed numerals or titles.
pub fn num(c: *ui.Context, s: []const u8, size: f32, color: ui.Color) void {
    ui.text(c, s, .{ .size = size, .weight = .bold, .family = num_family, .color = color });
}

/// A state glyph and text: hollow square nominal, triangle degraded, filled square failing,
/// dashed square unresolved (shape backs color for color-blind users).
pub fn status(c: *ui.Context, s: topology.Sev, text: []const u8) void {
    var row = ui.div(c).row().gap(7).itemsCenter();
    defer row.end();
    const glyph: []const u8 = switch (s) {
        .ok => "□",
        .unk => "⬚",
        .warn => "▲",
        .crit => "■",
    };
    ui.text(c, glyph, .{ .size = 9, .color = sevColor(s) });
    ui.text(c, text, .{ .size = 11, .mono = true, .color = if (s == .ok) bone2 else sevColor(s) });
}

/// A small bordered pill: FAILING / DEGRADED / NOMINAL.
pub fn pill(c: *ui.Context, s: topology.Sev, text: []const u8) void {
    const col = sevColor(s);
    var p = ui.div(c).px(6).py(3).border(if (s == .ok) rule2 else col.alpha(0.5));
    defer p.end();
    ui.text(c, upper(c, text), .{ .size = 9, .weight = .semibold, .mono = true, .color = if (s == .ok) bone3 else col });
}

/// A 10-segment bar of a percentage, colored against the 75% line.
pub fn bar(c: *ui.Context, v: f64) void {
    var row = ui.div(c).row().gap(2).itemsCenter();
    defer row.end();
    const on: usize = @intFromFloat(@round(std.math.clamp(v, 0, 100) / 10));
    for (0..10) |i| {
        var seg = ui.div(c).size(4, 10).bg(if (i < on) pctColor(v) else ink4);
        seg.end();
    }
}

/// A hairline section heading with a rule to the right (the prototype's `.h2`).
pub fn h2(c: *ui.Context, s: []const u8) void {
    var row = ui.div(c).row().wFull().gap(10).itemsCenter().pt(22).pb(10);
    defer row.end();
    ui.text(c, upper(c, s), .{ .size = 10.5, .weight = .semibold, .mono = true, .color = bone2 });
    var line = ui.div(c).grow().h(1).bg(rule);
    line.end();
}

/// A note strip with a lime left edge (the prototype's `.note`).
pub fn note(c: *ui.Context, tag: []const u8, text: []const u8) void {
    var box = ui.div(c).row().wFull().gap(10).px(12).py(10).bg(ink1).border(rule2);
    defer box.end();
    var edge = ui.div(c).size(2, 14).bg(sig);
    edge.end();
    ui.text(c, upper(c, tag), .{ .size = 10, .weight = .semibold, .mono = true, .color = sig });
    ui.text(c, text, .{ .size = 12, .color = bone2, .wrap = true });
}

/// Page header: crumb ("02 / Resources / Pods", the last part lime), a DIN title, a subtitle.
pub fn pageHeader(c: *ui.Context, crumb_head: []const u8, crumb_last: []const u8, title: []const u8, sub: []const u8) void {
    var col = ui.div(c).column().gap(8).pb(16);
    defer col.end();
    {
        var crumb = ui.div(c).row().gap(0);
        defer crumb.end();
        ui.text(c, upper(c, crumb_head), .{ .size = 10, .weight = .semibold, .mono = true, .color = bone4 });
        ui.text(c, upper(c, crumb_last), .{ .size = 10, .weight = .semibold, .mono = true, .color = sig });
    }
    var row = ui.div(c).row().gap(12).itemsEnd();
    defer row.end();
    num(c, upper(c, title), 32, bone);
    ui.text(c, sub, .{ .size = 12, .color = bone3 });
}

/// A flat mono button. Primary is lime with ink text.
pub fn button(c: *ui.Context, text: []const u8, primary: bool) bool {
    var b = ui.div(c).row().px(11).h(28).itemsCenter().control().bg(if (primary) sig else ink1).border(if (primary) sig else rule2);
    b = if (primary) b else b.hover(ink2);
    defer b.end();
    ui.text(c, upper(c, text), .{ .size = 10.5, .weight = .semibold, .mono = true, .color = if (primary) ink0 else bone2 });
    return b.clicked();
}

/// A small toggle button whose "on" state is lime-tinted.
pub fn toggle(c: *ui.Context, text: []const u8, on: bool) bool {
    var b = ui.div(c).row().px(8).h(22).itemsCenter().control().bg(if (on) sig.alpha(0.12) else ink1).border(if (on) sig.alpha(0.45) else rule2).hover(ink2);
    defer b.end();
    ui.text(c, upper(c, text), .{ .size = 9.5, .weight = .semibold, .mono = true, .color = if (on) sig else bone2 });
    return b.clicked();
}
