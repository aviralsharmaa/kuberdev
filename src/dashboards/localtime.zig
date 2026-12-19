//! A time of a chart point in the person's own zone: "Sat 19 Dec 14:22:05". The zone comes from
//! the C library (`localtime_r`), the only place a zone lives; the days of the week and the months
//! are written out here so the text does not depend on a locale.
const std = @import("std");
const builtin = @import("builtin");

const Tm = extern struct {
    tm_sec: c_int,
    tm_min: c_int,
    tm_hour: c_int,
    tm_mday: c_int,
    tm_mon: c_int,
    tm_year: c_int,
    tm_wday: c_int,
    tm_yday: c_int,
    tm_isdst: c_int,
    tm_gmtoff: c_long,
    tm_zone: ?[*:0]const u8,
};

extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/// `unix_ms` as "Sat 19 Dec 14:22:05" in the local zone; falls back to UTC when the C library has
/// no answer (and says so with a trailing " UTC").
pub fn format(buf: []u8, unix_ms: f64) []const u8 {
    const secs: i64 = @intFromFloat(@floor(unix_ms / 1000));
    var tm: Tm = undefined;
    if (builtin.link_libc and localtime_r(&secs, &tm) != null) {
        return std.fmt.bufPrint(buf, "{s} {d} {s} {d:0>2}:{d:0>2}:{d:0>2}", .{
            days[@intCast(@mod(tm.tm_wday, 7))], @as(u32, @intCast(@max(0, tm.tm_mday))), months[@intCast(@mod(tm.tm_mon, 12))], @as(u32, @intCast(@max(0, tm.tm_hour))), @as(u32, @intCast(@max(0, tm.tm_min))), @as(u32, @intCast(@max(0, tm.tm_sec))),
        }) catch "";
    }
    return utc(buf, secs);
}

fn utc(buf: []u8, secs: i64) []const u8 {
    const es = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(0, secs)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    const wd: usize = @intCast(@mod(@divFloor(secs, 86400) + 4, 7));
    return std.fmt.bufPrint(buf, "{s} {d} {s} {d:0>2}:{d:0>2}:{d:0>2} UTC", .{
        days[wd], md.day_index + 1, months[@backingInt(md.month) - 1], ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    }) catch "";
}

test "a time formats with the day, date and clock" {
    var buf: [48]u8 = undefined;
    // 2026-12-19 08:53:15 UTC: a Saturday.
    const s = format(&buf, 1797670395000);
    // The zone is the machine's, so only the shape is fixed: "Sat 19 Dec 14:23:15", no signs.
    try std.testing.expect(s.len >= 18 and std.mem.indexOfScalar(u8, s, '+') == null);
    var b2: [48]u8 = undefined;
    try std.testing.expectEqualStrings("Sat 19 Dec 08:53:15 UTC", utc(&b2, 1797670395));
    try std.testing.expectEqualStrings("Thu 1 Jan 00:00:00 UTC", utc(&b2, 0));
}
