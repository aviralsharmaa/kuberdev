//! Signal Graphite: warm graphite (dark) or warm paper (light) where color only ever means state.
//! Lime = live, selected, primary action. Amber = degraded or above the 75% line.
//! Red = failing. The brand orange appears only in the app icon, as the shade of its gold.
//! Contract: design-options/futuristic-ui/NOTES.md and styles.css.
const std = @import("std");
const ui = @import("myzig").ui;
const topology = @import("topology.zig");

/// Dark is the original Signal Graphite. Light is the same instrument panel on warm paper: the
/// signal, amber and red are deepened so they still read as text on a light ground.
pub const Mode = enum { dark, light };

pub const Palette = struct {
    ink0: u24,
    ink1: u24,
    ink2: u24,
    ink3: u24,
    ink4: u24,
    rule: u24,
    rule2: u24,
    rule3: u24,
    bone: u24,
    bone2: u24,
    bone3: u24,
    bone4: u24,
    sig: u24,
    sig_hover: u24,
    warn: u24,
    crit: u24,
};

pub const default_dark: Palette = .{
    .ink0 = 0x0b0b0a,
    .ink1 = 0x111110,
    .ink2 = 0x181816,
    .ink3 = 0x201f1c,
    .ink4 = 0x2c2b27,
    .rule = 0x242320,
    .rule2 = 0x34332e,
    .rule3 = 0x4b4a43,
    .bone = 0xeceae1,
    .bone2 = 0xb8b5aa,
    .bone3 = 0x858277,
    .bone4 = 0x5a5850,
    .sig = 0xd6f53d,
    .sig_hover = 0xe2fb6a,
    .warn = 0xf4b740,
    .crit = 0xff4b3a,
};

pub const default_light: Palette = .{
    .ink0 = 0xf4f3ee,
    .ink1 = 0xfbfaf6,
    .ink2 = 0xecebe4,
    .ink3 = 0xe3e1d9,
    .ink4 = 0xd6d4ca,
    .rule = 0xe2e0d7,
    .rule2 = 0xcfcdc3,
    .rule3 = 0xa9a79c,
    .bone = 0x1a1916,
    .bone2 = 0x45433c,
    .bone3 = 0x6e6b61,
    .bone4 = 0x98958a,
    .sig = 0x4a7a0a,
    .sig_hover = 0x3d6608,
    .warn = 0xb45309,
    .crit = 0xcf2a1b,
};

/// The palettes in use: the two above, or those a style file changed (style.zig).
pub var dark_palette: Palette = default_dark;
pub var light_palette: Palette = default_light;
/// Font families a style file may set (null: the system's), and the numerals font.
pub var font: ?[]const u8 = null;
pub var mono_font: ?[]const u8 = null;

// The colors every page draws with. They are variables so the appearance can change while the
// app runs: `set` is the only writer, and it runs on the main thread between frames.
pub var mode: Mode = .dark;
/// The appearance the person chose (Settings), which is what is saved. `mode` can differ for
/// one launch, when a style file forces one.
pub var chosen_mode: Mode = .dark;
pub var ink0 = ui.Color.hex(default_dark.ink0);
pub var ink1 = ui.Color.hex(default_dark.ink1);
pub var ink2 = ui.Color.hex(default_dark.ink2);
pub var ink3 = ui.Color.hex(default_dark.ink3);
pub var ink4 = ui.Color.hex(default_dark.ink4);
pub var rule = ui.Color.hex(default_dark.rule);
pub var rule2 = ui.Color.hex(default_dark.rule2);
pub var rule3 = ui.Color.hex(default_dark.rule3);
pub var bone = ui.Color.hex(default_dark.bone);
pub var bone2 = ui.Color.hex(default_dark.bone2);
pub var bone3 = ui.Color.hex(default_dark.bone3);
pub var bone4 = ui.Color.hex(default_dark.bone4);
pub var sig = ui.Color.hex(default_dark.sig);
pub var warn = ui.Color.hex(default_dark.warn);
pub var crit = ui.Color.hex(default_dark.crit);
pub const brand = ui.Color.hex(0xf59a45);
pub var theme: ui.Theme = themeOf(.dark, default_dark);

/// Numerals and page titles: ships with macOS.
pub var num_family: []const u8 = "DIN Condensed";

fn themeOf(m: Mode, p: Palette) ui.Theme {
    var t = if (m == .dark) ui.Theme.dark_theme else ui.Theme.light;
    t.background = .hex(p.ink0);
    t.surface = .hex(p.ink1);
    t.surface_hover = .hex(p.ink2);
    t.text = .hex(p.bone);
    t.muted = .hex(p.bone3);
    t.border = .hex(p.rule2);
    t.accent = .hex(p.sig);
    t.accent_hover = .hex(p.sig_hover);
    t.accent_text = .hex(p.ink0);
    t.track = .hex(p.ink4);
    t.knob = .hex(p.sig);
    t.warning = .hex(p.warn);
    t.danger = .hex(p.crit);
    t.success = .hex(p.bone2);
    t.ring = .hex(p.sig);
    if (!@inComptime()) {
        t.font = font;
        t.mono_font = mono_font;
    }
    return t;
}

/// Switches every color to the dark or the light appearance.
pub fn set(m: Mode) void {
    const p = if (m == .dark) dark_palette else light_palette;
    mode = m;
    ink0 = .hex(p.ink0);
    ink1 = .hex(p.ink1);
    ink2 = .hex(p.ink2);
    ink3 = .hex(p.ink3);
    ink4 = .hex(p.ink4);
    rule = .hex(p.rule);
    rule2 = .hex(p.rule2);
    rule3 = .hex(p.rule3);
    bone = .hex(p.bone);
    bone2 = .hex(p.bone2);
    bone3 = .hex(p.bone3);
    bone4 = .hex(p.bone4);
    sig = .hex(p.sig);
    warn = .hex(p.warn);
    crit = .hex(p.crit);
    theme = themeOf(m, p);
}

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

/// `s` as it fits on one line `max_w` wide: whole, or with its middle replaced by "…". The
/// layout never shrinks text, so anything that must stay inside a box of a known width goes
/// through this.
pub fn fit(c: *ui.Context, s: []const u8, style: ui.TextStyle, max_w: f32) []const u8 {
    if (s.len == 0 or c.text.width(s, style) <= max_w) return s;
    var lo: usize = 0;
    var hi: usize = s.len;
    while (lo + 1 < hi) {
        const m = (lo + hi) / 2;
        if (c.text.width(elide(c, s, m), style) <= max_w) lo = m else hi = m;
    }
    return elide(c, s, lo);
}

/// `keep` bytes of `s`, two thirds from its start and the rest from its end, around "…".
fn elide(c: *ui.Context, s: []const u8, keep: usize) []const u8 {
    var head = keep - keep / 3;
    var tail = s.len - keep / 3;
    // Never cut inside a UTF-8 sequence.
    while (head > 0 and s[head] & 0xc0 == 0x80) head -= 1;
    while (tail < s.len and s[tail] & 0xc0 == 0x80) tail += 1;
    return c.print("{s}…{s}", .{ s[0..head], s[tail..] });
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
    statusIn(c, s, text, std.math.inf(f32));
}

/// `status` in `room` points of width.
pub fn statusIn(c: *ui.Context, s: topology.Sev, text: []const u8, room: f32) void {
    var row = ui.div(c).row().gap(7).itemsCenter();
    defer row.end();
    const glyph: []const u8 = switch (s) {
        .ok => "□",
        .unk => "⬚",
        .warn => "▲",
        .crit => "■",
    };
    ui.text(c, glyph, .{ .size = 9, .color = sevColor(s) });
    const style: ui.TextStyle = .{ .size = 11, .mono = true, .color = if (s == .ok) bone2 else sevColor(s) };
    ui.text(c, fit(c, text, style, room - 16), style);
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
/// The page's crumb, title and subtitle in `room` points of width: the subtitle beside the
/// title when both fit, under it when they do not, each cut to the room if it must be.
pub fn pageHeader(c: *ui.Context, crumb_head: []const u8, crumb_last: []const u8, title: []const u8, sub: []const u8, room: f32) void {
    var col = ui.div(c).column().gap(8).pb(16);
    defer col.end();
    {
        var crumb = ui.div(c).row().gap(0);
        defer crumb.end();
        ui.text(c, upper(c, crumb_head), .{ .size = 10, .weight = .semibold, .mono = true, .color = bone4 });
        ui.text(c, upper(c, crumb_last), .{ .size = 10, .weight = .semibold, .mono = true, .color = sig });
    }
    const title_style: ui.TextStyle = .{ .size = 32, .weight = .bold, .family = num_family, .color = bone };
    const sub_style: ui.TextStyle = .{ .size = 12, .color = bone3 };
    const head = fit(c, upper(c, title), title_style, room);
    const beside = c.text.width(head, title_style) + 12 + c.text.width(sub, sub_style) <= room;
    var row = if (beside) ui.div(c).row().gap(12).itemsEnd() else ui.div(c).column().gap(6);
    defer row.end();
    ui.text(c, head, title_style);
    ui.text(c, fit(c, sub, sub_style, room), sub_style);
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

test "the light appearance keeps text readable on every ground" {
    // WCAG contrast of body text, secondary text and each state color against the canvas.
    const lum = struct {
        fn ch(v: f32) f32 {
            return if (v <= 0.03928) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        }
        fn of(c: ui.Color) f32 {
            return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
        }
        fn ratio(a: ui.Color, b: ui.Color) f32 {
            const la = of(a);
            const lb = of(b);
            return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
        }
    };
    for ([_]Mode{ .dark, .light }) |m| {
        set(m);
        try std.testing.expect(lum.ratio(bone, ink0) >= 12);
        try std.testing.expect(lum.ratio(bone2, ink0) >= 7);
        try std.testing.expect(lum.ratio(bone3, ink0) >= 4.5);
        for ([_]ui.Color{ sig, warn, crit }) |state| try std.testing.expect(lum.ratio(state, ink0) >= 4.5);
        try std.testing.expectEqual(m == .dark, theme.dark);
    }
    set(.dark);
}
