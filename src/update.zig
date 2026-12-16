//! Updates: finding out that a newer release exists, and installing it.
//!
//! Every release on GitHub carries a small text file, update.txt, beside its DMG (written by
//! scripts/build-release.sh from CHANGELOG.md). The app reads the latest one. When it names a
//! newer version the app shows what changed and offers to install it: download the DMG, compare
//! its SHA-256 with the manifest, check the app's signature, put the new app where the running
//! one is, start it.
//!
//! Only github.com is contacted, and only the app's version is sent (as the User-Agent): nothing
//! about clusters, accounts or the machine. A download is accepted only from this project's own
//! releases, so a manifest cannot send the app anywhere else. Every command runs without a shell.
const std = @import("std");
const builtin = @import("builtin");
const places = @import("places.zig");
const process = @import("process.zig");

/// GitHub redirects this to update.txt of the newest release.
pub const manifest_url = "https://github.com/aviralsharmaa/kuberdev/releases/latest/download/update.txt";
/// The only place a DMG may come from.
pub const download_prefix = "https://github.com/aviralsharmaa/kuberdev/releases/download/";
pub const release_page_prefix = "https://github.com/aviralsharmaa/kuberdev/releases/tag/v";

pub const max_notes = 8;
pub const max_note_len = 140;

fn Text(comptime n: usize) type {
    return struct {
        buf: [n]u8 = undefined,
        len: usize = 0,

        pub fn slice(t: *const @This()) []const u8 {
            return t.buf[0..t.len];
        }

        pub fn set(t: *@This(), value: []const u8) void {
            t.len = @min(value.len, n);
            @memcpy(t.buf[0..t.len], value[0..t.len]);
        }
    };
}

pub const Version = [3]u32;

/// "0.10.1" → {0, 10, 1}. Exactly three numbers.
pub fn parseVersion(text: []const u8) ?Version {
    var out: Version = undefined;
    var parts = std.mem.splitScalar(u8, text, '.');
    for (&out) |*n| n.* = std.fmt.parseInt(u32, parts.next() orelse return null, 10) catch return null;
    return if (parts.next() == null) out else null;
}

pub fn newer(a: Version, than: Version) bool {
    return std.mem.order(u32, &a, &than) == .gt;
}

/// What update.txt says: one "name<TAB>value" per line, the first being "kuberdev-update<TAB>1".
/// Names this version does not know are skipped, so later versions can add to the file.
pub const Manifest = struct {
    version_text: Text(16) = .{},
    date_text: Text(16) = .{},
    dmg_text: Text(256) = .{},
    sha256_text: Text(64) = .{},
    min_macos_text: Text(16) = .{},
    note_texts: [max_notes]Text(max_note_len) = @splat(.{}),
    note_count: usize = 0,

    pub fn version(m: *const Manifest) []const u8 {
        return m.version_text.slice();
    }
    pub fn date(m: *const Manifest) []const u8 {
        return m.date_text.slice();
    }
    pub fn dmg(m: *const Manifest) []const u8 {
        return m.dmg_text.slice();
    }
    pub fn sha256(m: *const Manifest) []const u8 {
        return m.sha256_text.slice();
    }
    /// The oldest macOS the release opens on, or "" when the manifest does not say.
    pub fn minMacos(m: *const Manifest) []const u8 {
        return m.min_macos_text.slice();
    }
    pub fn note(m: *const Manifest, i: usize) []const u8 {
        return m.note_texts[i].slice();
    }
};

pub const ParseError = error{ NotAManifest, BadVersion, BadDownload, BadChecksum };

pub fn parse(text: []const u8) ParseError!Manifest {
    var m: Manifest = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    if (!std.mem.eql(u8, std.mem.trim(u8, lines.next() orelse "", " \r"), "kuberdev-update\t1")) return error.NotAManifest;
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const name = fields.next() orelse continue;
        const value = std.mem.trim(u8, fields.rest(), " \r");
        if (std.mem.eql(u8, name, "version")) m.version_text.set(value);
        if (std.mem.eql(u8, name, "date")) m.date_text.set(value);
        if (std.mem.eql(u8, name, "dmg") and value.len <= m.dmg_text.buf.len) m.dmg_text.set(value);
        if (std.mem.eql(u8, name, "sha256") and value.len == 64) m.sha256_text.set(value);
        if (std.mem.eql(u8, name, "min_macos")) m.min_macos_text.set(value);
        if (std.mem.eql(u8, name, "note") and value.len > 0 and m.note_count < max_notes) {
            m.note_texts[m.note_count].set(value);
            m.note_count += 1;
        }
    }
    if (parseVersion(m.version()) == null) return error.BadVersion;
    if (!fromThisProject(m.dmg())) return error.BadDownload;
    if (m.sha256().len != 64) return error.BadChecksum;
    for (m.sha256()) |ch| if (!std.ascii.isHex(ch)) return error.BadChecksum;
    return m;
}

/// A DMG among this project's releases, written with nothing but plain URL characters.
fn fromThisProject(url: []const u8) bool {
    if (!std.mem.startsWith(u8, url, download_prefix) or !std.mem.endsWith(u8, url, ".dmg")) return false;
    if (std.mem.indexOf(u8, url, "..") != null) return false;
    for (url) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, ":/._-", ch) == null) return false;
    return true;
}

/// Reads the manifest at `url`. Anything but the built-in address is for tests, which may read a file.
pub fn fetch(gpa: std.mem.Allocator, io: std.Io, url: []const u8, current_version: []const u8, cancel: *const std.atomic.Value(bool)) !Manifest {
    var agent_buf: [48]u8 = undefined;
    const agent = std.fmt.bufPrint(&agent_buf, "Kuberdev/{s}", .{current_version}) catch "Kuberdev";
    var r = try process.runCancelable(gpa, io, "/usr/bin/curl", &.{
        "--fail",     "--silent",                                                          "--show-error",  "--location",
        "--proto",    if (std.mem.eql(u8, url, manifest_url)) "=https" else "=https,file", "--proto-redir", "=https",
        "--max-time", "20",                                                                "--user-agent",  agent,
        url,
    }, .{ .timeout_ms = 25_000, .cancel = cancel, .stdout_limit = 256 * 1024 });
    defer r.deinit(gpa);
    if (r.code != 0) return error.NotReachable;
    return parse(r.stdout);
}

/// The .app the running executable is in, or null when it was not started from an app bundle
/// (a development build).
pub fn bundleOf(executable: []const u8) ?[]const u8 {
    const tail = ".app/Contents/MacOS/Kuberdev";
    if (!std.mem.endsWith(u8, executable, tail)) return null;
    return executable[0 .. executable.len - tail.len + ".app".len];
}

/// Whether the app at `bundle` can be replaced where it is. Not when macOS runs it from a
/// read-only copy (an app opened straight from Downloads or from the disk image), and not when
/// its folder belongs to someone else.
pub fn replaceable(io: std.Io, bundle: []const u8) bool {
    if (std.mem.indexOf(u8, bundle, "/AppTranslocation/") != null) return false;
    const parent = std.fs.path.dirname(bundle) orelse return false;
    std.Io.Dir.accessAbsolute(io, parent, .{ .write = true }) catch return false;
    std.Io.Dir.accessAbsolute(io, bundle, .{ .write = true }) catch return false;
    return true;
}

/// The version of macOS this Mac runs, or null if it cannot be read (or this is not a Mac).
pub fn macosVersion() ?Version {
    if (builtin.os.tag != .macos) return null;
    var buf: [32]u8 = undefined;
    var len: usize = buf.len;
    if (std.c.sysctlbyname("kern.osproductversion", &buf, &len, null, 0) != 0) return null;
    return parseLoose(std.mem.sliceTo(buf[0..@min(len, buf.len)], 0));
}

/// "13.0", "26.5.2" or "15": missing numbers count as 0.
fn parseLoose(text: []const u8) ?Version {
    var out: Version = .{ 0, 0, 0 };
    var parts = std.mem.splitScalar(u8, text, '.');
    for (&out) |*n| n.* = std.fmt.parseInt(u32, parts.next() orelse break, 10) catch return null;
    return out;
}

/// Whether this Mac's macOS is new enough for the release. True when either side is unknown.
pub fn runsHere(m: *const Manifest) bool {
    const need = parseLoose(m.minMacos()) orelse return true;
    const have = macosVersion() orelse return true;
    return !newer(need, have);
}

pub const Stage = enum(u8) { downloading, verifying, installing };

pub const InstallError = error{ DownloadFailed, ChecksumMismatch, NotAKuberdevImage, BadSignature, CopyFailed, SwapFailed };

/// Where a release's disk image is kept once downloaded and checked:
/// ~/Library/Caches/Kuberdev/Kuberdev-<version>.dmg.
pub fn cachedImage(buf: []u8, version: []const u8) ?[]const u8 {
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.caches ++ "/Kuberdev-{s}.dmg", .{ std.mem.span(home), version }) catch null;
}

/// Downloads the release's disk image to `dest` and checks its SHA-256. An image already there
/// that passes the check is kept, so a download survives a restart. Other versions' images in the
/// folder are removed. On any error nothing is left at `dest`.
pub fn download(gpa: std.mem.Allocator, io: std.Io, m: *const Manifest, dest: []const u8, stage: *std.atomic.Value(Stage), cancel: *const std.atomic.Value(bool)) !void {
    const cwd = std.Io.Dir.cwd();
    stage.store(.verifying, .release);
    if (checkSha256(gpa, io, dest, m.sha256())) return else |_| {}
    cwd.deleteFile(io, dest) catch {};
    const dir = std.fs.path.dirname(dest) orelse return error.DownloadFailed;
    try cwd.createDirPath(io, dir);
    removeOtherImages(io, dir, std.fs.path.basename(dest));
    var part_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const part = try std.fmt.bufPrint(&part_buf, "{s}.part", .{dest});
    defer cwd.deleteFile(io, part) catch {};
    stage.store(.downloading, .release);
    {
        var r = try process.runCancelable(gpa, io, "/usr/bin/curl", &.{
            "--fail",     "--silent", "--show-error",  "--location",
            "--proto",    "=https",   "--proto-redir", "=https",
            "--max-time", "600",      "--output",      part,
            m.dmg(),
        }, .{ .timeout_ms = 610_000, .cancel = cancel });
        defer r.deinit(gpa);
        if (r.code != 0) return error.DownloadFailed;
    }
    stage.store(.verifying, .release);
    try checkSha256(gpa, io, part, m.sha256());
    std.Io.Dir.renameAbsolute(part, dest, io) catch return error.DownloadFailed;
}

fn removeOtherImages(io: std.Io, dir_path: []const u8, keep: []const u8) void {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.startsWith(u8, e.name, "Kuberdev-") or std.mem.eql(u8, e.name, keep)) continue;
        if (std.mem.endsWith(u8, e.name, ".dmg") or std.mem.endsWith(u8, e.name, ".dmg.part")) dir.deleteFile(io, e.name) catch {};
    }
}

/// Puts the release in place of the app at `bundle`: downloads and checks it first unless the
/// cached image is already there and good. The running app keeps working until it is restarted.
/// On any error the installed app is left as it was. The cached image is removed once installed.
pub fn install(gpa: std.mem.Allocator, io: std.Io, m: *const Manifest, bundle: []const u8, stage: *std.atomic.Value(Stage), cancel: *const std.atomic.Value(bool)) !void {
    var dmg_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dmg = cachedImage(&dmg_buf, m.version()) orelse return error.DownloadFailed;
    try download(gpa, io, m, dmg, stage, cancel);
    var work_buf: [512]u8 = undefined;
    const tmp = if (std.c.getenv("TMPDIR")) |t| std.mem.trimEnd(u8, std.mem.span(t), "/") else "/tmp";
    const work = try std.fmt.bufPrint(&work_buf, "{s}/kuberdev-update-{d}", .{ tmp, std.c.getpid() });
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, work) catch {};
    try cwd.createDirPath(io, work);
    defer cwd.deleteTree(io, work) catch {};
    stage.store(.installing, .release);
    try installImage(gpa, io, dmg, work, bundle, cancel);
    cwd.deleteFile(io, dmg) catch {};
}

fn checkSha256(gpa: std.mem.Allocator, io: std.Io, path: []const u8, want_hex: []const u8) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(256 << 20));
    defer gpa.free(bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    if (!std.ascii.eqlIgnoreCase(&std.fmt.bytesToHex(digest, .lower), want_hex)) return error.ChecksumMismatch;
}

/// Mounts the disk image at `dmg` (inside `work`, unseen by Finder), checks the app in it, copies
/// it beside `bundle` and swaps the two. The copy is made on the same disk as `bundle`, so the swap
/// is two renames: the app is never half written.
fn installImage(gpa: std.mem.Allocator, io: std.Io, dmg: []const u8, work: []const u8, bundle: []const u8, cancel: *const std.atomic.Value(bool)) !void {
    const cwd = std.Io.Dir.cwd();
    var b1: [600]u8 = undefined;
    var b2: [600]u8 = undefined;
    var b3: [1100]u8 = undefined;
    var b4: [1100]u8 = undefined;
    const mount = try std.fmt.bufPrint(&b1, "{s}/image", .{work});
    const source = try std.fmt.bufPrint(&b2, "{s}/Kuberdev.app", .{mount});
    const parent = std.fs.path.dirname(bundle) orelse return error.SwapFailed;
    const staged = try std.fmt.bufPrint(&b3, "{s}/.Kuberdev-update.app", .{parent});
    const previous = try std.fmt.bufPrint(&b4, "{s}/.Kuberdev-previous.app", .{parent});

    try cwd.createDirPath(io, mount);
    if (!try ok(gpa, io, "/usr/bin/hdiutil", &.{ "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, dmg }, cancel)) return error.NotAKuberdevImage;
    defer _ = ok(gpa, io, "/usr/bin/hdiutil", &.{ "detach", mount, "-force" }, null) catch false;

    var exe_buf: [700]u8 = undefined;
    cwd.access(io, try std.fmt.bufPrint(&exe_buf, "{s}/Contents/MacOS/Kuberdev", .{source}), .{ .execute = true }) catch return error.NotAKuberdevImage;
    if (!try ok(gpa, io, "/usr/bin/codesign", &.{ "--verify", "--deep", "--strict", source }, cancel)) return error.BadSignature;

    // Left behind only if an earlier update was interrupted.
    cwd.deleteTree(io, staged) catch {};
    cwd.deleteTree(io, previous) catch {};
    errdefer cwd.deleteTree(io, staged) catch {};
    if (!try ok(gpa, io, "/usr/bin/ditto", &.{ source, staged }, cancel)) return error.CopyFailed;

    std.Io.Dir.renameAbsolute(bundle, previous, io) catch return error.SwapFailed;
    std.Io.Dir.renameAbsolute(staged, bundle, io) catch {
        std.Io.Dir.renameAbsolute(previous, bundle, io) catch {};
        return error.SwapFailed;
    };
    cwd.deleteTree(io, previous) catch {};
}

fn ok(gpa: std.mem.Allocator, io: std.Io, tool: []const u8, args: []const []const u8, cancel: ?*const std.atomic.Value(bool)) !bool {
    var r = try process.runCancelable(gpa, io, tool, args, .{ .timeout_ms = 120_000, .cancel = cancel });
    defer r.deinit(gpa);
    return r.code == 0;
}

/// One sentence for the person, for an error from `install`.
pub fn explain(e: anyerror) []const u8 {
    return switch (e) {
        error.DownloadFailed => "The download did not finish. Check the connection and try again.",
        error.ChecksumMismatch => "The download did not match its checksum, so it was not installed.",
        error.BadSignature => "The downloaded app failed its signature check, so it was not installed.",
        error.NotAKuberdevImage => "The download was not a Kuberdev disk image, so it was not installed.",
        error.CopyFailed, error.SwapFailed => "The new version could not be put in place. The installed app is unchanged.",
        error.Canceled => "The update was stopped.",
        else => "The update could not be installed. The installed app is unchanged.",
    };
}

// ---------------------------------------------------------------- tests

const good =
    "kuberdev-update\t1\n" ++
    "version\t0.10.1\n" ++
    "date\t2026-12-20\n" ++
    "dmg\thttps://github.com/aviralsharmaa/kuberdev/releases/download/v0.10.1/Kuberdev-0.10.1-arm64.dmg\n" ++
    "sha256\td26c3c0237127661f814809e1bc5dadaa10c4192be9be458e56a5a8d96498ed0\n" ++
    "min_macos\t13.0\n" ++
    "something_new\tignored\n" ++
    "note\tFirst change\n" ++
    "note\tSecond change\n";

test "a manifest is read, and names it does not know are skipped" {
    const m = try parse(good);
    try std.testing.expectEqualStrings("0.10.1", m.version());
    try std.testing.expectEqualStrings("2026-12-20", m.date());
    try std.testing.expectEqualStrings("13.0", m.minMacos());
    try std.testing.expectEqual(@as(usize, 2), m.note_count);
    try std.testing.expectEqualStrings("Second change", m.note(1));
    try std.testing.expect(std.mem.endsWith(u8, m.dmg(), "/v0.10.1/Kuberdev-0.10.1-arm64.dmg"));
}

test "a manifest that points anywhere but this project's releases is refused" {
    const gpa = std.testing.allocator;
    const swaps = [_][2][]const u8{
        .{ "https://github.com/aviralsharmaa/kuberdev/releases/download/", "https://example.com/" },
        .{ "https://github.com/aviralsharmaa/kuberdev/releases/download/", "http://github.com/aviralsharmaa/kuberdev/releases/download/" },
        .{ "releases/download/v0.10.1/", "releases/download/../../../../evil/kuberdev/releases/download/v1/" },
        .{ "arm64.dmg", "arm64.dmg?x=$(id)" },
        .{ "arm64.dmg", "arm64.pkg" },
    };
    for (swaps) |swap| {
        const text = try std.mem.replaceOwned(u8, gpa, good, swap[0], swap[1]);
        defer gpa.free(text);
        try std.testing.expectError(error.BadDownload, parse(text));
    }
}

test "a manifest without a full checksum, a version or its first line is refused" {
    const gpa = std.testing.allocator;
    const short = try std.mem.replaceOwned(u8, gpa, good, "d26c3c02", "d26c");
    defer gpa.free(short);
    try std.testing.expectError(error.BadChecksum, parse(short));
    const not_hex = try std.mem.replaceOwned(u8, gpa, good, "d26c3c02", "zzzzzzzz");
    defer gpa.free(not_hex);
    try std.testing.expectError(error.BadChecksum, parse(not_hex));
    const no_version = try std.mem.replaceOwned(u8, gpa, good, "version\t0.10.1", "version\tnext");
    defer gpa.free(no_version);
    try std.testing.expectError(error.BadVersion, parse(no_version));
    try std.testing.expectError(error.NotAManifest, parse("<html>Not Found</html>"));
    try std.testing.expectError(error.NotAManifest, parse(""));
}

test "versions compare by number, not by text" {
    try std.testing.expect(newer(parseVersion("0.10.0").?, parseVersion("0.9.1").?));
    try std.testing.expect(newer(parseVersion("1.0.0").?, parseVersion("0.99.99").?));
    try std.testing.expect(!newer(parseVersion("0.9.1").?, parseVersion("0.9.1").?));
    try std.testing.expect(!newer(parseVersion("0.9.0").?, parseVersion("0.9.1").?));
    try std.testing.expect(parseVersion("0.9") == null);
    try std.testing.expect(parseVersion("0.9.1.2") == null);
    try std.testing.expect(parseVersion("v0.9.1") == null);
    try std.testing.expect(newer(parseLoose("14").?, parseLoose("13.6.1").?));
    // Read on a Mac; elsewhere there is no macOS version.
    try std.testing.expectEqual(builtin.os.tag == .macos, macosVersion() != null);
}

test "the app bundle is found from the executable, and a development build has none" {
    try std.testing.expectEqualStrings("/Applications/Kuberdev.app", bundleOf("/Applications/Kuberdev.app/Contents/MacOS/Kuberdev").?);
    try std.testing.expect(bundleOf("/Users/me/kuberdev/zig-out/bin/Kuberdev") == null);
    try std.testing.expect(!replaceable(std.testing.io, "/private/var/folders/x/AppTranslocation/1234/d/Kuberdev.app"));
}

test "a disk image is installed over the app, and a bad one leaves the app alone" {
    // hdiutil and codesign: macOS only, as is installing an update from inside the app.
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const p = struct {
        fn join(arena: std.mem.Allocator, parts: []const []const u8) []const u8 {
            return std.fs.path.join(arena, parts) catch unreachable;
        }
    }.join;

    // An "installed" app and a "new" one, told apart by a marker file. Each is a real signed bundle.
    const installed = p(a, &.{ root, "Applications", "Kuberdev.app" });
    const fresh = p(a, &.{ root, "new", "Kuberdev.app" });
    inline for (.{ .{ installed, "old" }, .{ fresh, "new" } }) |made| {
        try tmp.dir.createDirPath(io, p(a, &.{ made[0], "Contents", "MacOS" })[root.len + 1 ..]);
        try tmp.dir.createDirPath(io, p(a, &.{ made[0], "Contents", "Resources" })[root.len + 1 ..]);
        try std.testing.expect(try ok(gpa, io, "/bin/cp", &.{ "/usr/bin/true", p(a, &.{ made[0], "Contents", "MacOS", "Kuberdev" }) }, null));
        try tmp.dir.writeFile(io, .{ .sub_path = p(a, &.{ made[0], "Contents", "Resources", "marker" })[root.len + 1 ..], .data = made[1] });
        try std.testing.expect(try ok(gpa, io, "/usr/bin/codesign", &.{ "--force", "--deep", "--sign", "-", made[0] }, null));
    }
    const dmg = p(a, &.{ root, "new.dmg" });
    try std.testing.expect(try ok(gpa, io, "/usr/bin/hdiutil", &.{ "create", "-quiet", "-srcfolder", p(a, &.{ root, "new" }), "-volname", "Kuberdev", "-format", "UDZO", dmg }, null));
    const work = p(a, &.{ root, "work" });
    try tmp.dir.createDirPath(io, "work");
    const marker = "Applications/Kuberdev.app/Contents/Resources/marker";

    // Not a disk image at all: refused, nothing changes.
    const junk = p(a, &.{ root, "junk.dmg" });
    try tmp.dir.writeFile(io, .{ .sub_path = "junk.dmg", .data = "not a disk image" });
    try std.testing.expectError(error.NotAKuberdevImage, installImage(gpa, io, junk, work, installed, &never));
    try expectFile(io, tmp.dir, marker, "old");

    // The wrong checksum stops before anything is mounted.
    try std.testing.expectError(error.ChecksumMismatch, checkSha256(gpa, io, dmg, &@as([64]u8, @splat('0'))));

    // The real image replaces the app and leaves nothing beside it.
    const bytes = try tmp.dir.readFileAlloc(io, "new.dmg", gpa, .limited(64 << 20));
    defer gpa.free(bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try checkSha256(gpa, io, dmg, &std.fmt.bytesToHex(digest, .upper));
    try installImage(gpa, io, dmg, work, installed, &never);
    try expectFile(io, tmp.dir, marker, "new");
    try std.testing.expect(try ok(gpa, io, "/usr/bin/codesign", &.{ "--verify", "--deep", "--strict", installed }, null));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "Applications/.Kuberdev-update.app", .{}));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "Applications/.Kuberdev-previous.app", .{}));
    // The image is no longer mounted.
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "work/image/Kuberdev.app", .{}));
}

var never: std.atomic.Value(bool) = .init(false);

fn expectFile(io: std.Io, dir: std.Io.Dir, sub_path: []const u8, want: []const u8) !void {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(want, try dir.readFile(io, sub_path, &buf));
}

test "a downloaded image that passes its checksum is kept, with no network" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    const bytes = "not really a disk image";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const text = try std.mem.replaceOwned(u8, gpa, good, "d26c3c0237127661f814809e1bc5dadaa10c4192be9be458e56a5a8d96498ed0", &std.fmt.bytesToHex(digest, .lower));
    defer gpa.free(text);
    const m = try parse(text);
    const dest = try std.fs.path.join(gpa, &.{ root, "Kuberdev-0.10.1.dmg" });
    defer gpa.free(dest);
    try tmp.dir.writeFile(io, .{ .sub_path = "Kuberdev-0.10.1.dmg", .data = bytes });
    var stage: std.atomic.Value(Stage) = .init(.downloading);
    // The URL is never fetched: the image is there and good.
    try download(gpa, io, &m, dest, &stage, &never);
    const kept = try tmp.dir.readFileAlloc(io, "Kuberdev-0.10.1.dmg", gpa, .limited(1024));
    defer gpa.free(kept);
    try std.testing.expectEqualStrings(bytes, kept);

    // Older images in the folder go when a new one is downloaded.
    try tmp.dir.writeFile(io, .{ .sub_path = "Kuberdev-0.9.0.dmg", .data = "old" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "mine" });
    removeOtherImages(io, root, "Kuberdev-0.10.1.dmg");
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "Kuberdev-0.9.0.dmg", .{}));
    try tmp.dir.access(io, "notes.txt", .{});
    try tmp.dir.access(io, "Kuberdev-0.10.1.dmg", .{});
}
