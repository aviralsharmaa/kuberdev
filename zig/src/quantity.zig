const std = @import("std");

pub fn cpuMillicores(raw: []const u8) !f64 {
    if (raw.len == 0) return 0;
    if (std.mem.endsWith(u8, raw, "n")) return try std.fmt.parseFloat(f64, raw[0 .. raw.len - 1]) / 1_000_000.0;
    if (std.mem.endsWith(u8, raw, "u")) return try std.fmt.parseFloat(f64, raw[0 .. raw.len - 1]) / 1_000.0;
    if (std.mem.endsWith(u8, raw, "m")) return try std.fmt.parseFloat(f64, raw[0 .. raw.len - 1]);
    return try std.fmt.parseFloat(f64, raw) * 1_000.0;
}

pub fn memoryBytes(raw: []const u8) !f64 {
    if (raw.len == 0) return 0;
    const units = [_]struct { suffix: []const u8, multiplier: f64 }{
        .{ .suffix = "Ei", .multiplier = 1_152_921_504_606_846_976.0 },
        .{ .suffix = "Pi", .multiplier = 1_125_899_906_842_624.0 },
        .{ .suffix = "Ti", .multiplier = 1_099_511_627_776.0 },
        .{ .suffix = "Gi", .multiplier = 1_073_741_824.0 },
        .{ .suffix = "Mi", .multiplier = 1_048_576.0 },
        .{ .suffix = "Ki", .multiplier = 1_024.0 },
        .{ .suffix = "G", .multiplier = 1_000_000_000.0 },
        .{ .suffix = "M", .multiplier = 1_000_000.0 },
        .{ .suffix = "K", .multiplier = 1_000.0 },
    };
    for (units) |unit| {
        if (std.mem.endsWith(u8, raw, unit.suffix)) {
            const number = raw[0 .. raw.len - unit.suffix.len];
            return try std.fmt.parseFloat(f64, number) * unit.multiplier;
        }
    }
    return try std.fmt.parseFloat(f64, raw);
}

pub fn percent(used: f64, limit: f64) ?f64 {
    if (limit <= 0) return null;
    return used / limit * 100.0;
}

test "Kubernetes CPU quantities" {
    try std.testing.expectApproxEqAbs(@as(f64, 250), try cpuMillicores("250m"), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 1_500), try cpuMillicores("1.5"), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.001), try cpuMillicores("1000n"), 0.000001);
}

test "Kubernetes memory quantities" {
    try std.testing.expectApproxEqAbs(@as(f64, 256 * 1_048_576), try memoryBytes("256Mi"), 1);
    try std.testing.expectApproxEqAbs(@as(f64, 2 * 1_073_741_824), try memoryBytes("2Gi"), 1);
}

test "resource alert threshold" {
    try std.testing.expect((percent(750, 1000) orelse 0) >= 75);
    try std.testing.expect(percent(20, 0) == null);
}
