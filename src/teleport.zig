//! Teleport sessions for contexts whose kubeconfig user runs `tsh kube credentials`.
//!
//! When the tsh session has expired, each kubectl call makes tsh open the browser to sign in
//! again and wait on a 127.0.0.1 callback. A load runs many kubectl calls at once and stops
//! them after seconds, so the browser gets several tabs that land on a closed port. Kuberdev
//! checks the session first with `tsh status`, which reads only the local profile, and signs
//! in with `tsh login` in its terminal, which nothing stops.
const std = @import("std");
const topology = @import("topology.zig");

pub const Session = enum { valid, expired, unknown };

/// The host of a proxy address: "teleport.example.com:443" or "https://teleport.example.com:443/"
/// gives "teleport.example.com".
pub fn host(address: []const u8) []const u8 {
    var rest = address;
    if (std.mem.indexOf(u8, rest, "://")) |i| rest = rest[i + 3 ..];
    if (std.mem.indexOfScalar(u8, rest, '/')) |i| rest = rest[0..i];
    if (std.mem.lastIndexOfScalar(u8, rest, ':')) |i| rest = rest[0..i];
    return rest;
}

/// Whether the session for `proxy` in `tsh status --format=json` output is still valid at
/// `now_unix`. No profile for the proxy means nobody is signed in to it. Output that is not
/// tsh's JSON is `unknown`, and the caller loads as before.
pub fn session(a: std.mem.Allocator, json: []const u8, proxy: []const u8, now_unix: i64) Session {
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch return .unknown;
    if (root != .object) return .unknown;
    const want = host(proxy);
    if (root.object.get("active")) |active| if (matches(active, want)) |until| return validAt(until, now_unix);
    if (root.object.get("profiles")) |profiles| if (profiles == .array) for (profiles.array.items) |profile| {
        if (matches(profile, want)) |until| return validAt(until, now_unix);
    };
    return .expired;
}

/// The profile's valid_until when its proxy is `want`.
fn matches(profile: std.json.Value, want: []const u8) ?[]const u8 {
    if (profile != .object) return null;
    const url = profile.object.get("profile_url") orelse return null;
    if (url != .string or !std.mem.eql(u8, host(url.string), want)) return null;
    const until = profile.object.get("valid_until") orelse return "";
    return if (until == .string) until.string else "";
}

fn validAt(until: []const u8, now_unix: i64) Session {
    const at = unixTime(until) orelse return .unknown;
    // A minute of margin: a certificate that runs out during the load fails the same way.
    return if (at > now_unix + 60) .valid else .expired;
}

/// An RFC 3339 time with an optional fraction and a Z or ±hh:mm offset, as Unix seconds.
pub fn unixTime(text: []const u8) ?i64 {
    if (text.len < 19 or text[10] != 'T') return null;
    const local = topology.isoToUnix(text) orelse return null;
    var offset: i64 = 0;
    const zone = text[19..];
    if (std.mem.indexOfAny(u8, zone, "+-")) |i| {
        const sign: i64 = if (zone[i] == '-') -1 else 1;
        const z = zone[i + 1 ..];
        if (z.len < 5 or z[2] != ':') return null;
        const hours = std.fmt.parseInt(i64, z[0..2], 10) catch return null;
        const minutes = std.fmt.parseInt(i64, z[3..5], 10) catch return null;
        offset = sign * (hours * 3600 + minutes * 60);
    }
    return local - offset;
}

test "a proxy address gives its host" {
    try std.testing.expectEqualStrings("teleport.example.com", host("teleport.example.com:443"));
    try std.testing.expectEqualStrings("teleport.example.com", host("https://teleport.example.com:443"));
    try std.testing.expectEqualStrings("teleport.example.com", host("teleport.example.com"));
    try std.testing.expectEqualStrings("teleport.example.com", host("https://teleport.example.com/"));
}

test "RFC 3339 times with an offset are read as Unix seconds" {
    try std.testing.expectEqual(@as(?i64, 1_765_696_207), unixTime("2025-12-14T07:10:07Z"));
    try std.testing.expectEqual(@as(?i64, 1_765_696_207), unixTime("2025-12-14T12:40:07.476995+05:30"));
    try std.testing.expectEqual(@as(?i64, 1_765_696_207), unixTime("2025-12-14T02:10:07-05:00"));
    try std.testing.expectEqual(@as(?i64, null), unixTime("not a time"));
}

test "tsh status says whether the session for a proxy is still valid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const now = unixTime("2025-12-14T12:00:00+05:30").?;
    const status =
        \\{"active":{"profile_url":"https://teleport.example.com:443","username":"me","valid_until":"2025-12-14T13:00:07.476995+05:30"},
        \\ "profiles":[{"profile_url":"https://old.example.com:443","valid_until":"2025-12-13T09:00:00+05:30"}]}
    ;
    try std.testing.expectEqual(Session.valid, session(a, status, "teleport.example.com:443", now));
    try std.testing.expectEqual(Session.expired, session(a, status, "teleport.example.com:443", now + 3600));
    try std.testing.expectEqual(Session.expired, session(a, status, "old.example.com:443", now));
    try std.testing.expectEqual(Session.expired, session(a, status, "never.example.com", now));
    try std.testing.expectEqual(Session.unknown, session(a, "Not logged in.", "teleport.example.com", now));
}
