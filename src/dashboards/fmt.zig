//! Numbers as text for panels and for the transform's step output.
const std = @import("std");

/// `v` the way a person reads it: whole numbers whole, others with up to `max_dec` decimals and
/// no trailing zeros. 18200 stays 18200; `compact` turns it into 18.2k.
pub fn number(buf: []u8, v: f64, max_dec: u8, compact: bool) []const u8 {
    if (std.math.isNan(v)) return "–";
    if (std.math.isInf(v)) return if (v > 0) "∞" else "-∞";
    var x = v;
    var suffix: []const u8 = "";
    if (compact) {
        const ax = @abs(v);
        if (ax >= 1e9) {
            x = v / 1e9;
            suffix = "G";
        } else if (ax >= 1e6) {
            x = v / 1e6;
            suffix = "M";
        } else if (ax >= 1e4) {
            x = v / 1e3;
            suffix = "k";
        }
    }
    var tmp: [48]u8 = undefined;
    const dec: u8 = if (suffix.len > 0) (if (@abs(x) >= 100) 0 else 1) else max_dec;
    const raw = std.fmt.bufPrint(&tmp, "{d:.[1]}", .{ x, @as(usize, dec) }) catch return "?";
    var end = raw.len;
    if (std.mem.indexOfScalar(u8, raw, '.') != null) {
        while (end > 0 and raw[end - 1] == '0') end -= 1;
        if (end > 0 and raw[end - 1] == '.') end -= 1;
    }
    if (end == 0) end = 1;
    // "-0" reads badly.
    const body = if (std.mem.eql(u8, raw[0..end], "-0")) "0" else raw[0..end];
    return std.fmt.bufPrint(buf, "{s}{s}", .{ body, suffix }) catch body;
}

/// Decimals that keep about three significant digits: 412, 41.2, 4.12, 0.412.
pub fn decimalsFor(v: f64) u8 {
    const a = @abs(v);
    if (a >= 100 or a == 0) return 0;
    if (a >= 10) return 1;
    if (a >= 1) return 2;
    return 3;
}

pub fn auto(buf: []u8, v: f64) []const u8 {
    return number(buf, v, decimalsFor(v), true);
}

test "numbers read the way a person writes them" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("412", number(&b, 412, 0, false));
    try std.testing.expectEqualStrings("2.4", number(&b, 2.4, 2, false));
    try std.testing.expectEqualStrings("18.2k", number(&b, 18200, 1, true));
    try std.testing.expectEqualStrings("18200", number(&b, 18200, 1, false));
    try std.testing.expectEqualStrings("0.93", auto(&b, 0.93));
    try std.testing.expectEqualStrings("0.322", auto(&b, 0.322));
    try std.testing.expectEqualStrings("4.14", auto(&b, 4.136));
    try std.testing.expectEqualStrings("2.1G", auto(&b, 2117414664.53));
    try std.testing.expectEqualStrings("0", number(&b, -0.0001, 2, false));
    try std.testing.expectEqualStrings("–", number(&b, std.math.nan(f64), 2, false));
    try std.testing.expectEqualStrings("-5", number(&b, -5, 0, false));
}
