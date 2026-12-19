//! The logic of what a person does to a chart: where the pointer is among the points, which
//! legend entries are on, what a drag selects, where a tooltip may sit. Pure, so it is tested;
//! the widgets (pages/dash_widgets.zig) only call it.
const std = @import("std");

/// The index of the value of `xs` (ascending) nearest `x`; null for an empty list.
pub fn nearest(xs: []const f64, x: f64) ?usize {
    if (xs.len == 0) return null;
    var lo: usize = 0;
    var hi: usize = xs.len;
    while (lo < hi) {
        const m = (lo + hi) / 2;
        if (xs[m] < x) lo = m + 1 else hi = m;
    }
    if (lo == xs.len) return lo - 1;
    if (lo > 0 and x - xs[lo - 1] <= xs[lo] - x) return lo - 1;
    return lo;
}

/// One more point left or right of `i` (arrow keys), kept in 0 ..< n.
pub fn stepIndex(i: usize, n: usize, dir: i2) usize {
    if (n == 0) return 0;
    if (dir < 0) return if (i == 0) 0 else i - 1;
    return @min(n - 1, i + 1);
}

/// Which lines of a chart are drawn: a bit per series, up to 16. A set bit is a hidden series.
pub const Legend = struct {
    hidden: u16 = 0,
    /// The series the pointer is on in the legend (or on a line): the others are dimmed.
    hover: ?u8 = null,

    pub fn shown(l: Legend, i: usize) bool {
        return i >= 16 or l.hidden & (@as(u16, 1) << @intCast(i)) == 0;
    }

    /// Click on an entry. The last visible series cannot be hidden: the chart would be empty.
    pub fn toggle(l: *Legend, i: usize, count: usize) void {
        if (i >= 16 or i >= count) return;
        const bit = @as(u16, 1) << @intCast(i);
        if (l.hidden & bit != 0) {
            l.hidden &= ~bit;
            return;
        }
        var visible: usize = 0;
        for (0..@min(count, 16)) |k| {
            if (l.shown(k)) visible += 1;
        }
        if (visible > 1) l.hidden |= bit;
    }

    /// Dimmed while another series is hovered, or hidden.
    pub fn dimmed(l: Legend, i: usize) bool {
        if (l.hover) |h| return h != i;
        return false;
    }
};

/// What a drag from `x0` to `x1` (points inside the plot, `plot_w` wide, showing `t0` to `t1`)
/// selects, in the chart's own x. Null for a drag shorter than `min_px` (a click).
pub fn zoomSelection(x0: f32, x1: f32, plot_w: f32, t0: f64, t1: f64, min_px: f32) ?[2]f64 {
    if (!(plot_w > 0) or !(t1 > t0)) return null;
    const a = std.math.clamp(@min(x0, x1), 0, plot_w);
    const b = std.math.clamp(@max(x0, x1), 0, plot_w);
    if (b - a < min_px) return null;
    const span = t1 - t0;
    return .{ t0 + span * @as(f64, a / plot_w), t0 + span * @as(f64, b / plot_w) };
}

/// Where a box `w` by `h` goes beside the pointer (`px`, `py`), inside `bounds`: to the right and
/// above, flipped to the other side where it would leave.
pub fn tooltipAt(px: f32, py: f32, w: f32, h: f32, bounds: [4]f32, gap: f32) [2]f32 {
    var x = px + gap;
    if (x + w > bounds[0] + bounds[2]) x = px - gap - w;
    var y = py - gap - h;
    if (y < bounds[1]) y = py + gap;
    x = std.math.clamp(x, bounds[0], @max(bounds[0], bounds[0] + bounds[2] - w));
    y = std.math.clamp(y, bounds[1], @max(bounds[1], bounds[1] + bounds[3] - h));
    return .{ x, y };
}

/// Distance from the point (`px`, `py`) to the segment (`ax`, `ay`) to (`bx`, `by`).
pub fn segmentDistance(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const dx = bx - ax;
    const dy = by - ay;
    const len2 = dx * dx + dy * dy;
    const t = if (len2 == 0) 0 else std.math.clamp(((px - ax) * dx + (py - ay) * dy) / len2, 0, 1);
    const cx = ax + t * dx;
    const cy = ay + t * dy;
    return @sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
}

const testing = std.testing;

test "nearest finds the closest x, at the ends too" {
    const xs = [_]f64{ 10, 20, 30, 40 };
    try testing.expectEqual(@as(?usize, 0), nearest(&xs, -5));
    try testing.expectEqual(@as(?usize, 1), nearest(&xs, 24));
    try testing.expectEqual(@as(?usize, 2), nearest(&xs, 26));
    try testing.expectEqual(@as(?usize, 3), nearest(&xs, 99));
    try testing.expectEqual(@as(?usize, null), nearest(&.{}, 1));
}

test "arrow keys stop at the ends" {
    try testing.expectEqual(@as(usize, 0), stepIndex(0, 5, -1));
    try testing.expectEqual(@as(usize, 4), stepIndex(4, 5, 1));
    try testing.expectEqual(@as(usize, 3), stepIndex(2, 5, 1));
    try testing.expectEqual(@as(usize, 0), stepIndex(0, 0, 1));
}

test "the legend hides series but never the last one" {
    var l: Legend = .{};
    l.toggle(1, 3);
    try testing.expect(!l.shown(1) and l.shown(0) and l.shown(2));
    l.toggle(0, 3);
    l.toggle(2, 3);
    try testing.expect(l.shown(2));
    l.toggle(1, 3);
    try testing.expect(l.shown(1));
    l.hover = 2;
    try testing.expect(l.dimmed(0) and !l.dimmed(2));
}

test "a drag selects a time span, a click selects nothing" {
    const sel = zoomSelection(100, 300, 400, 1000, 2000, 6).?;
    try testing.expectEqual(@as(f64, 1250), sel[0]);
    try testing.expectEqual(@as(f64, 1750), sel[1]);
    const rev = zoomSelection(300, 100, 400, 1000, 2000, 6).?;
    try testing.expectEqual(sel[0], rev[0]);
    try testing.expect(zoomSelection(100, 103, 400, 1000, 2000, 6) == null);
    const clamped = zoomSelection(-50, 500, 400, 1000, 2000, 6).?;
    try testing.expectEqual(@as(f64, 1000), clamped[0]);
    try testing.expectEqual(@as(f64, 2000), clamped[1]);
}

test "a tooltip stays inside its panel" {
    const b = [4]f32{ 0, 0, 300, 200 };
    const near_right = tooltipAt(290, 100, 120, 60, b, 10);
    try testing.expect(near_right[0] + 120 <= 300);
    const near_top = tooltipAt(50, 5, 120, 60, b, 10);
    try testing.expect(near_top[1] >= 0);
    const tiny = tooltipAt(10, 10, 500, 500, b, 10);
    try testing.expectEqual(@as(f32, 0), tiny[0]);
}

test "distance to a segment" {
    try testing.expectApproxEqAbs(@as(f32, 5), segmentDistance(5, 5, 0, 0, 10, 0), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 5), segmentDistance(15, 0, 0, 0, 10, 0), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0), segmentDistance(3, 0, 0, 0, 10, 0), 0.001);
}
