//! Plugins at run time: plugins.tsv, the requests to Slack and SigNoz (one at a time, on a
//! thread, answered on the main thread), and Slack alerts for new failing issues.
//!
//! Requests go through /usr/bin/curl with `--disable --config FILE`: the webhook, the address
//! and the API key are in a 0600 file under $TMPDIR (private to this user on macOS), never in
//! curl's arguments, and the files are removed once curl is done.
const std = @import("std");
const places = @import("places.zig");
const ui = @import("myzig").ui;
const mainthread = @import("mainthread");
const plugins = @import("plugins.zig");
const process = @import("process.zig");
const log = @import("log.zig");
const topology = @import("topology.zig");
const app = @import("app_state.zig");

const Note = plugins.Text(200);

/// What Settings · Plugins and the inspector show, and the alert bookkeeping.
pub const Ui = struct {
    /// The fields as typed; Save copies them into `State.plugins`.
    webhook: ui.TextBuffer = .{},
    url: ui.TextBuffer = .{},
    key: ui.TextBuffer = .{},
    /// The outcome of the last request: null before one, then whether it worked and why not.
    slack_ok: ?bool = null,
    slack_note: Note = .{},
    signoz_ok: ?bool = null,
    signoz_note: Note = .{},
    /// A request is running (main thread only); `done` is cleared while its job exists.
    busy: ?Kind = null,
    done: std.atomic.Value(bool) = .init(true),
    worker: ?std.Thread = null,
    /// SigNoz's error count for `count_for` (a node id) over the last 15 minutes.
    count: ?u64 = null,
    count_for: plugins.Text(300) = .{},
    /// Alerts: the failing issues already known for `alert_ctx`, as hashes of their ids.
    alert_ctx: plugins.Text(253) = .{},
    alert_gen: u64 = 0,
    alert_seeded: bool = false,
    alert_seen: std.ArrayList(u64) = .empty,
    alert_at_ms: i64 = 0,

    pub fn deinit(u: *Ui, gpa: std.mem.Allocator) void {
        if (u.worker) |t| t.join();
        u.worker = null;
        if (!u.done.load(.acquire)) mainthread.runUntil(&u.done);
        u.alert_seen.deinit(gpa);
    }
};

pub const Kind = enum { slack, signoz_test, signoz_count };

/// How often Kuberdev reloads the cluster while Slack alerts are on, and the least time
/// between two alert messages.
pub const alert_reload_s = 120;
const alert_gap_ms = 60 * 1000;

// ---------------------------------------------------------------- the file

fn path(buf: []u8) ?[]const u8 {
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/plugins.tsv", .{std.mem.span(home)}) catch null;
}

pub fn load(s: *app.State) void {
    var pbuf: [1024]u8 = undefined;
    loadFrom(s, path(&pbuf) orelse return);
}

/// Reads a plugins file: plugins.tsv, or a stand-in for a screenshot (KUBERDEV_PLUGINS).
pub fn loadFrom(s: *app.State, p: []const u8) void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, p, s.gpa, .limited(16 << 10)) catch return;
    defer s.gpa.free(bytes);
    plugins.parse(&s.plugins, bytes);
    s.plug.webhook.set(s.plugins.slack_webhook.slice());
    s.plug.url.set(s.plugins.signoz_url.slice());
    s.plug.key.set(s.plugins.signoz_key.slice());
    // On or off only: the file holds secrets.
    log.info("plugins", "loaded · slack {s}{s} · signoz {s}", .{ if (s.plugins.slackReady()) "on" else "off", if (s.plugins.slack_alerts) " (alerts)" else "", if (s.plugins.signozReady()) "on" else "off" });
}

/// Writes plugins.tsv, readable by this user only. Not in a screenshot or scripted run.
pub fn save(s: *app.State) void {
    if (s.ephemeral) return;
    var pbuf: [1024]u8 = undefined;
    const p = path(&pbuf) orelse return;
    const dir = std.fs.path.dirname(p) orelse return;
    std.Io.Dir.cwd().createDirPath(s.io, dir) catch return;
    const private: std.Io.File.Permissions = .fromMode(0o600);
    var file = std.Io.Dir.cwd().createFile(s.io, p, .{ .permissions = private }) catch |e| {
        log.warn("plugins", "could not save: {s}", .{@errorName(e)});
        return;
    };
    defer file.close(s.io);
    // A file made before (or by hand) keeps its mode on create: make it private again.
    file.setPermissions(s.io, private) catch {};
    var buf: [1200]u8 = undefined;
    file.writeStreamingAll(s.io, plugins.format(&s.plugins, &buf) catch return) catch {};
}

// ---------------------------------------------------------------- requests

const Job = struct {
    state: *app.State,
    kind: Kind,
    /// A copy, so the thread never reads State.
    cfg: plugins.Config,
    /// The Slack message, or the SigNoz filter to count.
    input: []u8,
    for_id: plugins.Text(300) = .{},
    ok: bool = false,
    note: Note = .{},
    count: ?u64 = null,

    fn run(job: *Job) void {
        const s = job.state;
        var arena = std.heap.ArenaAllocator.init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        switch (job.kind) {
            .slack => job.slack(a),
            .signoz_test => job.signozTest(a),
            .signoz_count => job.signozCount(a),
        }
        if (!mainthread.post(job, deliver)) job.finish();
    }

    fn slack(job: *Job, a: std.mem.Allocator) void {
        const body = plugins.slackBody(a, job.input) catch return job.note.set("Could not build the message.");
        const r = curl(job.state, a, job.cfg.slack_webhook.slice(), &.{"Content-Type: application/json"}, body) catch |e| {
            job.note.set("Could not run curl.");
            log.warn("plugins", "slack: curl did not run: {s}", .{@errorName(e)});
            return;
        };
        const why = plugins.slackReply(r.code, r.status, r.body);
        job.ok = why.len == 0;
        job.note.set(if (job.ok) "Sent." else why);
        log.info("plugins", "slack post · http {d} · curl {d}", .{ r.status, r.code });
    }

    fn signozTest(job: *Job, a: std.mem.Allocator) void {
        const base = plugins.baseUrl(job.cfg.signoz_url.slice()) orelse return job.note.set("The address must start with https:// or http://.");
        const health = curl(job.state, a, std.fmt.allocPrint(a, "{s}/api/v1/health", .{base}) catch return, &.{}, null) catch return job.note.set("Could not run curl.");
        log.info("plugins", "signoz health · http {d} · curl {d}", .{ health.status, health.code });
        if (health.code != 0 or health.status == 0) return job.note.set("Could not reach SigNoz at this address.");
        if (health.status != 200) {
            var nb: [64]u8 = undefined;
            return job.note.set(std.fmt.bufPrint(&nb, "SigNoz answered {d} to its health check.", .{health.status}) catch "SigNoz's health check failed.");
        }
        if (job.cfg.signoz_key.len == 0) {
            job.ok = true;
            return job.note.set("Reached SigNoz. Links work; add an API key to count error logs.");
        }
        // The health check ignores the key: a one-minute query proves it.
        const now = std.Io.Clock.real.now(job.state.io).toMilliseconds();
        const body = plugins.errorCountBody(a, now - 60_000, now, "k8s.namespace.name EXISTS") catch return;
        const q = queryRange(job, a, base, body) catch return job.note.set("Could not run curl.");
        log.info("plugins", "signoz key check · http {d}", .{q.status});
        switch (q.status) {
            200 => {
                job.ok = true;
                job.note.set("Reached SigNoz, and the API key works.");
            },
            401, 403 => job.note.set("Reached SigNoz, but it refused the API key."),
            else => job.note.set("Reached SigNoz; it did not answer the test query. Links still work."),
        }
    }

    fn signozCount(job: *Job, a: std.mem.Allocator) void {
        const base = plugins.baseUrl(job.cfg.signoz_url.slice()) orelse return;
        const now = std.Io.Clock.real.now(job.state.io).toMilliseconds();
        const body = plugins.errorCountBody(a, now - 15 * 60_000, now, job.input) catch return;
        const q = queryRange(job, a, base, body) catch return job.note.set("Could not run curl.");
        log.info("plugins", "signoz error count · http {d}", .{q.status});
        if (q.status == 401 or q.status == 403) return job.note.set("SigNoz refused the API key.");
        job.count = plugins.parseCount(a, q.body);
        job.ok = job.count != null;
        if (!job.ok) job.note.set("SigNoz did not return a count.");
    }

    fn queryRange(job: *Job, a: std.mem.Allocator, base: []const u8, body: []const u8) !Reply {
        const key = std.fmt.allocPrint(a, "SIGNOZ-API-KEY: {s}", .{job.cfg.signoz_key.slice()}) catch return error.OutOfMemory;
        return curl(job.state, a, try std.fmt.allocPrint(a, "{s}/api/v5/query_range", .{base}), &.{ "Content-Type: application/json", key }, body);
    }

    fn finish(job: *Job) void {
        const s = job.state;
        s.gpa.free(job.input);
        s.gpa.destroy(job);
        s.plug.done.store(true, .release);
    }

    fn deliver(raw: ?*anyopaque) callconv(.c) void {
        const job: *Job = @ptrCast(@alignCast(raw));
        const s = job.state;
        defer job.finish();
        if (s.plug.worker) |t| t.join();
        s.plug.worker = null;
        s.plug.busy = null;
        if (s.closing.load(.acquire)) return;
        switch (job.kind) {
            .slack => {
                s.plug.slack_ok = job.ok;
                s.plug.slack_note = job.note;
                s.toast(if (job.ok) "Sent to Slack" else job.note.slice());
            },
            .signoz_test => {
                s.plug.signoz_ok = job.ok;
                s.plug.signoz_note = job.note;
                s.toast(job.note.slice());
            },
            .signoz_count => {
                s.plug.count = job.count;
                s.plug.count_for = job.for_id;
                if (!job.ok) s.toast(job.note.slice());
            },
        }
        s.redraw();
    }
};

/// Starts a request unless one is running. `input` is copied.
fn start(s: *app.State, kind: Kind, input: []const u8, for_id: []const u8) bool {
    if (s.plug.busy != null) {
        s.toast("Still waiting for the last plugin request");
        return false;
    }
    const job = s.gpa.create(Job) catch return false;
    job.* = .{ .state = s, .kind = kind, .cfg = s.plugins, .input = s.gpa.dupe(u8, input) catch {
        s.gpa.destroy(job);
        return false;
    } };
    job.for_id.set(for_id);
    s.plug.done.store(false, .release);
    s.plug.worker = std.Thread.spawn(.{}, Job.run, .{job}) catch {
        s.gpa.free(job.input);
        s.gpa.destroy(job);
        s.plug.done.store(true, .release);
        return false;
    };
    s.plug.busy = kind;
    return true;
}

pub fn sendSlack(s: *app.State, text: []const u8) void {
    if (!s.plugins.slackReady()) return s.toast("Turn on Slack in Settings · Plugins first");
    _ = start(s, .slack, text, "");
}

pub fn testSignoz(s: *app.State) void {
    _ = start(s, .signoz_test, "", "");
}

/// Counts error logs for a node (`id`) matching `filter` over the last 15 minutes.
pub fn countErrors(s: *app.State, id: []const u8, filter: []const u8) void {
    if (start(s, .signoz_count, filter, id)) {
        s.plug.count = null;
        s.plug.count_for.set(id);
    }
}

/// Opens a link in the browser, on a thread (`open` must never hold up a frame).
pub fn openUrl(s: *app.State, url: []const u8) void {
    const copy = s.gpa.dupe(u8, url) catch return;
    const t = std.Thread.spawn(.{}, openThread, .{ s, copy }) catch {
        s.gpa.free(copy);
        return;
    };
    t.detach();
}

fn openThread(s: *app.State, url: []u8) void {
    defer s.gpa.free(url);
    var r = process.runWithTimeout(s.gpa, s.io, places.opener, &.{url}, 10) catch |e| {
        log.warn("plugins", "could not open a SigNoz link: {s}", .{@errorName(e)});
        return;
    };
    r.deinit(s.gpa);
}

pub const Reply = struct { code: u8, status: u16, body: []const u8 };

/// One query_range call for the dashboards (src/dashboards): any thread, and nothing of `State`
/// is read, so it can outlive it. The reply's body is in `a`.
pub fn queryRangeFor(io: std.Io, gpa: std.mem.Allocator, a: std.mem.Allocator, cfg: *const plugins.Config, base: []const u8, body: []const u8) !Reply {
    const key = try std.fmt.allocPrint(a, "SIGNOZ-API-KEY: {s}", .{cfg.signoz_key.slice()});
    return curl(.{ .io = io, .gpa = gpa }, a, try std.fmt.allocPrint(a, "{s}/api/v5/query_range", .{base}), &.{ "Content-Type: application/json", key }, body);
}

/// One request through curl, with everything secret in a private config file. `s` is the State
/// or anything with `io` and `gpa`.
fn curl(s: anytype, a: std.mem.Allocator, url: []const u8, headers: []const []const u8, body: ?[]const u8) !Reply {
    const tmp = std.mem.trimEnd(u8, if (std.c.getenv("TMPDIR")) |t| std.mem.span(t) else "/tmp", "/");
    var rnd: [8]u8 = undefined;
    std.Io.random(s.io, &rnd);
    const stem = try std.fmt.allocPrint(a, "{s}/kuberdev-{x}", .{ tmp, rnd });
    const cfg_path = try std.fmt.allocPrint(a, "{s}.cfg", .{stem});
    const body_path = try std.fmt.allocPrint(a, "{s}.json", .{stem});
    const cwd = std.Io.Dir.cwd();
    const private: std.Io.File.Permissions = .fromMode(0o600);
    if (body) |b| try writePrivate(s, body_path, b, private);
    defer if (body != null) cwd.deleteFile(s.io, body_path) catch {};
    const cfg = try plugins.curlConfig(a, url, headers, if (body != null) body_path else null);
    try writePrivate(s, cfg_path, cfg, private);
    defer cwd.deleteFile(s.io, cfg_path) catch {};
    var r = try process.runWithTimeout(s.gpa, s.io, "/usr/bin/curl", &.{ "--disable", "--config", cfg_path }, 25);
    defer r.deinit(s.gpa);
    const sp = plugins.splitStatus(r.stdout);
    return .{ .code = r.code, .status = sp.status, .body = try a.dupe(u8, sp.body) };
}

fn writePrivate(s: anytype, p: []const u8, bytes: []const u8, perms: std.Io.File.Permissions) !void {
    var f = try std.Io.Dir.cwd().createFile(s.io, p, .{ .exclusive = true, .permissions = perms });
    defer f.close(s.io);
    try f.writeStreamingAll(s.io, bytes);
}

// ---------------------------------------------------------------- alerts

/// Once a second: while Slack alerts are on, reloads the cluster every two minutes and posts
/// failing issues that were not there before. The first load of a context only records them.
pub fn tick(s: *app.State) void {
    const u = &s.plug;
    if (!(s.plugins.slackReady() and s.plugins.slack_alerts)) {
        u.alert_seeded = false;
        return;
    }
    if (s.ticks % alert_reload_s == 0 and !s.kube_loading and s.kube_done.load(.acquire))
        s.startKube(if (s.kube.context().len > 0) s.kube.context() else null);
    if (s.kube_loading or s.kube.context().len == 0) return;
    if (u.alert_gen == s.gen and u.alert_seeded) return;
    if (u.busy != null) return; // try again next second
    const g = s.fullGraph() orelse return;
    const ctx = s.kube.context();
    const fresh = !u.alert_seeded or !std.mem.eql(u8, ctx, u.alert_ctx.slice());
    if (!fresh and s.nowMs() - u.alert_at_ms < alert_gap_ms) return;
    var new: std.ArrayList(*const topology.Issue) = .empty;
    defer new.deinit(s.gpa);
    var now_seen: std.ArrayList(u64) = .empty;
    for (g.issues) |*iss| if (iss.sev == .crit) {
        const h = std.hash.Wyhash.hash(0, iss.id);
        now_seen.append(s.gpa, h) catch {};
        if (!fresh and std.mem.indexOfScalar(u64, u.alert_seen.items, h) == null) new.append(s.gpa, iss) catch {};
    };
    u.alert_seen.deinit(s.gpa);
    u.alert_seen = now_seen;
    u.alert_gen = s.gen;
    u.alert_ctx.set(ctx);
    if (fresh) {
        u.alert_seeded = true;
        log.info("plugins", "slack alerts watching {d} failing issue(s)", .{now_seen.items.len});
        return;
    }
    if (new.items.len == 0) return;
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    const w = &out.writer;
    w.print(":rotating_light: *{d} new failing issue{s}* in `", .{ new.items.len, if (new.items.len == 1) "" else "s" }) catch return;
    plugins.slackEscape(w, ctx) catch return;
    w.writeAll("`") catch return;
    for (new.items[0..@min(new.items.len, 5)]) |iss| {
        w.writeAll("\n• ") catch return;
        plugins.slackEscape(w, iss.title) catch return;
    }
    if (new.items.len > 5) w.print("\n…and {d} more", .{new.items.len - 5}) catch return;
    w.writeAll("\n_Sent from Kuberdev_") catch return;
    u.alert_at_ms = s.nowMs();
    log.info("plugins", "slack alert · {d} new failing issue(s)", .{new.items.len});
    _ = start(s, .slack, out.written(), "");
}
