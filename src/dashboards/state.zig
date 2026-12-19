//! The dashboards at run time: the folder, its watcher, the snapshot of files, what each panel
//! last got from SigNoz, and the requests (off the main thread, at most 4 at once, one per panel).
//!
//! `State` is the one field of the app's State. It owns nothing the threads read: everything a
//! thread touches lives in `Shared` or in a `Held` snapshot, both on the heap, so a request
//! still running at quit never reads freed memory. Nothing here polls: the watcher sets a flag,
//! and `pump` (once a frame, from the rail) acts on it. While the Dashboards page is open `pump`
//! also looks at the folder every few seconds, because inotify cannot name a file that does not
//! exist yet (Linux), and kqueue sees an edit in place only in a file it already watches.
const std = @import("std");
const builtin = @import("builtin");
const myzig = @import("myzig");
const ui = myzig.ui;
const places = @import("../places.zig");
const plugins = @import("../plugins.zig");
const plugin_jobs = @import("../plugin_jobs.zig");
const log = @import("../log.zig");
const schema = @import("schema.zig");
const store = @import("store.zig");
const query = @import("query.zig");
const tf = @import("transform.zig");
const view = @import("view.zig");
const insight = @import("insight.zig");

const heap = std.heap.smp_allocator;

pub const max_in_flight = 4;
const max_file_watches = 16;
/// While the page is open and the watcher is silent: how often the folder is looked at.
const poll_ms = 3000;
const request_timeout_s = 20;

// ---------------------------------------------------------------- results

pub const Kind = enum {
    /// Rows and a widget that can draw them.
    ok,
    /// The query matched nothing.
    empty,
    /// SigNoz refused the API key (401, 403).
    key,
    /// Could not reach SigNoz.
    net,
    /// No answer in time.
    slow,
    /// SigNoz answered with an error.
    said,
    /// A transform step failed.
    step,
    /// The widget names a column the rows lack.
    widget,
    /// The query could not be built, or the answer is not JSON.
    query,
    /// SigNoz is not set up in Settings, Plugins.
    setup,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind = .ok,
    msg: []const u8 = "",
    http: u16 = 0,
    ms: u32 = 0,
    at_ms: i64 = 0,
    table: tf.Table = .{},
    traces: []const tf.Trace = &.{},
    fail: tf.Failure = .{},
    /// Start of the answer, for "Copy for agent".
    sample: []const u8 = "",
    /// What was sent, with the placeholders filled, for the same.
    sent: []const u8 = "",

    pub fn destroy(r: *Result) void {
        var a = r.arena;
        a.deinit();
        heap.destroy(r);
    }

    pub fn drawable(r: *const Result) bool {
        return r.kind == .ok or r.kind == .empty;
    }
};

/// A request that failed or answered nothing keeps the last good answer on screen, dimmed.
pub const Run = struct {
    status: enum { idle, loading } = .idle,
    latest: ?*Result = null,
    good: ?*Result = null,
    /// What the last request was asked with (range, namespace, context): another key asks again.
    key: u64 = 0,
    started_ms: i64 = 0,
    force: bool = false,

    fn put(r: *Run, new: *Result) void {
        const old_latest = r.latest;
        const old_good = r.good;
        r.latest = new;
        if (new.kind == .ok or new.kind == .empty) r.good = new;
        if (old_latest) |o| if (o != r.latest and o != r.good) o.destroy();
        if (old_good) |o| if (o != r.good and o != r.latest and o != old_latest) o.destroy();
    }

    fn free(r: *Run) void {
        if (r.latest) |o| o.destroy();
        if (r.good) |g| if (g != r.latest) g.destroy();
        r.* = .{};
    }
};

/// One dashboard's panels' runs.
pub const Rt = struct {
    name: []u8,
    runs: []Run,
};

// ---------------------------------------------------------------- shared with threads

/// A snapshot that threads may still be reading. Freed with the last reference.
const Held = struct {
    snap: *store.Snapshot,
    refs: std.atomic.Value(u32) = .init(1),

    fn retain(h: *Held) void {
        _ = h.refs.fetchAdd(1, .monotonic);
    }

    fn release(h: *Held) void {
        if (h.refs.fetchSub(1, .acq_rel) == 1) {
            h.snap.deinit(heap);
            heap.destroy(h);
        }
    }
};

const Done = struct { name: []u8, panel: usize, sig: u64, result: *Result };

const Lock = struct {
    m: std.atomic.Mutex = .unlocked,
    fn lock(l: *Lock) void {
        while (!l.m.tryLock()) std.atomic.spinLoopHint();
    }
    fn unlock(l: *Lock) void {
        l.m.unlock();
    }
};

const Shared = struct {
    io: std.Io,
    dir: []u8,
    /// The watcher's flag: something in the folder may have changed.
    dirty: std.atomic.Value(bool) = .init(true),
    scanning: std.atomic.Value(bool) = .init(false),
    in_flight: std.atomic.Value(u32) = .init(0),
    lock: Lock = .{},
    /// Under `lock`: a scan not yet taken, and answers not yet attached.
    scanned: ?*store.Snapshot = null,
    done: std.ArrayList(Done) = .empty,
};

fn onChange(ctx: ?*anyopaque) callconv(.c) void {
    const sh: *Shared = @ptrCast(@alignCast(ctx));
    sh.dirty.store(true, .release);
}

// ---------------------------------------------------------------- State

pub const Dialog = enum { none, ask, review, panel, detail };
pub const Page = enum { dashboard, widgets };
pub const PanelTab = enum { transform, widget, json };
pub const Pick = enum { any, stat, timeseries, bar, table, statusgrid };

/// Per panel, what a person did to its widget. Plain data: nothing here runs on a timer.
pub const PanelUi = struct {
    legend: insight.Legend = .{},
    /// The point a chart's keyboard cursor is on (arrow keys), or none.
    key_point: ?usize = null,
    /// A drag in progress on a chart: where it began, in points inside the plot.
    drag_from: ?f32 = null,
    /// Where the pointer was in the last frame: a new place drops the keyboard's point.
    last_mx: f32 = -1,
    /// A node or row the person clicked, or the one the keys are on.
    selected: ?usize = null,
};

pub const State = struct {
    sh: ?*Shared = null,
    held: ?*Held = null,
    rts: std.ArrayList(Rt) = .empty,
    watches: std.ArrayList(*myzig.file_watch.Watch) = .empty,
    watch_names: std.ArrayList(u64) = .empty,
    decisions: store.Decisions = .{},
    decisions_loaded: bool = false,
    /// A file name, the dashboard shown.
    sel: [96]u8 = undefined,
    sel_len: usize = 0,
    page: Page = .dashboard,
    range: schema.Range = .h1,
    refresh: schema.Refresh = .off,
    /// A span picked by dragging on a chart (Unix ms): every panel asks for it. Both 0: none.
    zoom_from: i64 = 0,
    zoom_to: i64 = 0,
    /// What each panel's chart or list is showing a person right now: legend, selection.
    pui: [schema.limits.panels]PanelUi = @splat(.{}),
    /// The open detail (a clicked series, bar, row, node or edge): text composed when clicked.
    detail_title: []u8 = &.{},
    detail_body: []u8 = &.{},
    detail_sev: u8 = 0,
    /// The drawer's open state (a framework side sheet: drawn over the window, whatever the scroll).
    detail_sheet: ui.OverlayState = .{},
    /// The panel the detail came from, for its query.
    detail_panel: usize = 0,
    /// The dashboard `range` and `refresh` were taken from; another one resets them.
    taken_from: [96]u8 = undefined,
    taken_len: usize = 0,
    range_select: ui.SelectState = .{},
    refresh_select: ui.SelectState = .{},
    last_poll_ms: i64 = 0,
    /// Snapshot generation, for redrawing lists.
    gen: u64 = 0,
    dialog: Dialog = .none,
    panel_idx: usize = 0,
    panel_tab: PanelTab = .transform,
    panel_json: []u8 = &.{},
    step_pick: usize = 0,
    ask_text: ui.TextBuffer = .{},
    ask_pick: Pick = .any,
    review_name: [96]u8 = undefined,
    review_len: usize = 0,
    review_panel: usize = 0,
    started: bool = false,
    env_done: bool = false,

    pub fn selected(d: *const State) []const u8 {
        return d.sel[0..d.sel_len];
    }

    pub fn setSelected(d: *State, name: []const u8) void {
        const n = @min(name.len, d.sel.len);
        @memcpy(d.sel[0..n], name[0..n]);
        d.sel_len = n;
    }

    pub fn folder(d: *const State) []const u8 {
        return if (d.sh) |sh| sh.dir else "";
    }

    pub fn snapshot(d: *const State) ?*const store.Snapshot {
        return if (d.held) |h| h.snap else null;
    }

    pub fn rtOf(d: *State, name: []const u8) ?*Rt {
        for (d.rts.items) |*r| if (std.mem.eql(u8, r.name, name)) return r;
        return null;
    }

    pub fn review(d: *const State, e: *const store.Entry) store.Review {
        return store.review(&d.decisions, e);
    }

    pub fn inFlight(d: *const State) u32 {
        return if (d.sh) |sh| sh.in_flight.load(.acquire) else 0;
    }

    pub fn zoomed(d: *const State) bool {
        return d.zoom_to > d.zoom_from;
    }

    /// Asks every panel again for `from` to `to` (Unix ms), or for the range again (0, 0).
    pub fn setZoom(d: *State, from: i64, to: i64) void {
        d.zoom_from = from;
        d.zoom_to = to;
    }

    /// Opens the detail drawer with `title` and `body` (copied).
    pub fn openDetail(d: *State, panel: usize, sev: u8, title: []const u8, body: []const u8) void {
        if (d.detail_title.len > 0) heap.free(d.detail_title);
        if (d.detail_body.len > 0) heap.free(d.detail_body);
        d.detail_title = heap.dupe(u8, title) catch &.{};
        d.detail_body = heap.dupe(u8, body) catch &.{};
        d.detail_sev = sev;
        d.detail_panel = panel;
        d.dialog = .detail;
        d.detail_sheet.show();
    }

    pub fn reload(d: *State) void {
        if (d.sh) |sh| sh.dirty.store(true, .release);
        d.last_poll_ms = 0;
        for (d.rts.items) |*r| for (r.runs) |*run| {
            run.force = true;
        };
    }

    /// Asks one panel again.
    pub fn refreshPanel(d: *State, name: []const u8, idx: usize) void {
        if (d.rtOf(name)) |r| if (idx < r.runs.len) {
            r.runs[idx].force = true;
        };
    }
};

// ---------------------------------------------------------------- start

pub const Env = struct {
    io: std.Io,
    cfg: *const plugins.Config,
    namespace: []const u8,
    context: []const u8,
    now_ms: i64,
    /// A screenshot or scripted run: nothing is written to the person's folder or files.
    ephemeral: bool,
    /// The page is on screen.
    visible: bool,
};

fn folderPath(buf: []u8) ?[]const u8 {
    if (std.c.getenv("KUBERDEV_DASHBOARDS")) |p| return std.fmt.bufPrint(buf, "{s}", .{std.mem.span(p)}) catch null;
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/dashboards", .{std.mem.span(home)}) catch null;
}

fn decisionsPath(buf: []u8) ?[]const u8 {
    const home = std.c.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/dashboards-state.tsv", .{std.mem.span(home)}) catch null;
}

/// Makes the folder, leaves the agent documents in it and starts watching. Once.
fn start(d: *State, env: Env) void {
    d.started = true;
    var pbuf: [1024]u8 = undefined;
    const path = folderPath(&pbuf) orelse return;
    const sh = heap.create(Shared) catch return;
    sh.* = .{ .io = env.io, .dir = heap.dupe(u8, path) catch return };
    d.sh = sh;
    // A screenshot run reads a folder it was pointed at, and never writes into the real one.
    const pointed = std.c.getenv("KUBERDEV_DASHBOARDS") != null;
    if (!env.ephemeral or pointed) {
        std.Io.Dir.cwd().createDirPath(env.io, path) catch {};
        installDocs(sh);
    }
    var sbuf: [1024]u8 = undefined;
    if (decisionsPath(&sbuf)) |p| {
        if (std.Io.Dir.cwd().readFileAlloc(env.io, p, heap, .limited(64 * 1024))) |bytes| {
            defer heap.free(bytes);
            d.decisions.parse(heap, bytes) catch {};
        } else |_| {}
    }
    d.decisions_loaded = true;
    // The folder itself: a file that appears or goes. `.watch` is a name that cannot be a
    // dashboard, so the watcher has a path inside the folder to take the folder from.
    addWatch(d, ".kuberdev-watch");
    log.info("dashboards", "folder {s}", .{path});
}

fn installDocs(sh: *Shared) void {
    // Off the main thread: it writes a few files.
    const t = std.Thread.spawn(.{}, struct {
        fn run(s: *Shared) void {
            store.installDocs(s.io, s.dir);
            s.dirty.store(true, .release);
        }
    }.run, .{sh}) catch return;
    t.detach();
}

fn addWatch(d: *State, file: []const u8) void {
    const sh = d.sh orelse return;
    var buf: [1200]u8 = undefined;
    const p = std.fmt.bufPrint(&buf, "{s}/{s}", .{ sh.dir, file }) catch return;
    const w = myzig.file_watch.watch(p, sh, onChange) catch |e| {
        log.warn("dashboards", "cannot watch {s}: {s}", .{ file, @errorName(e) });
        return;
    };
    d.watches.append(heap, w) catch {
        w.cancel();
        return;
    };
}

// ---------------------------------------------------------------- once a frame

/// Called every frame. Cheap when nothing happened: a few atomic reads.
pub fn pump(d: *State, env: Env) void {
    if (!d.started) start(d, env);
    const sh = d.sh orelse return;
    if (env.visible and env.now_ms - d.last_poll_ms >= poll_ms) {
        d.last_poll_ms = env.now_ms;
        sh.dirty.store(true, .release);
    }
    if (sh.dirty.load(.acquire) and !sh.scanning.swap(true, .acq_rel)) {
        sh.dirty.store(false, .release);
        const t = std.Thread.spawn(.{}, scanThread, .{sh}) catch {
            sh.scanning.store(false, .release);
            return;
        };
        t.detach();
    }
    sh.lock.lock();
    const scanned = sh.scanned;
    sh.scanned = null;
    sh.lock.unlock();
    if (scanned) |sn| install(d, sn);
    drain(d);
}

fn scanThread(sh: *Shared) void {
    defer sh.scanning.store(false, .release);
    const sn = store.scan(heap, sh.io, sh.dir) catch return;
    sh.lock.lock();
    const old = sh.scanned;
    sh.scanned = sn;
    sh.lock.unlock();
    if (old) |o| o.deinit(heap);
}

fn sameFiles(a: *const store.Snapshot, b: *const store.Snapshot) bool {
    if (a.entries.len != b.entries.len) return false;
    for (a.entries, b.entries) |x, y| if (x.hash != y.hash or !std.mem.eql(u8, x.name, y.name)) return false;
    return true;
}

/// Takes a new scan: when the files are the same it is dropped, else the runs of panels that did
/// not change are carried over.
fn install(d: *State, sn: *store.Snapshot) void {
    if (d.held) |h| if (sameFiles(h.snap, sn)) {
        sn.deinit(heap);
        return;
    };
    const held = heap.create(Held) catch {
        sn.deinit(heap);
        return;
    };
    held.* = .{ .snap = sn };
    var new_rts: std.ArrayList(Rt) = .empty;
    for (sn.entries) |e| {
        const panels: []const schema.Panel = switch (e.parsed) {
            .ok => |dash| dash.panels,
            .err => &.{},
        };
        const runs = heap.alloc(Run, panels.len) catch continue;
        @memset(runs, .{});
        // The same panel in the same file keeps what it had.
        if (d.rtOf(e.name)) |old| if (d.held) |oh| {
            if (oh.snap.find(e.name)) |oe| if (oe.parsed == .ok) {
                const op = oe.parsed.ok.panels;
                for (panels, 0..) |p, i| for (op, 0..) |q, j| {
                    if (p.sig == q.sig and p.sig != 0 and j < old.runs.len) {
                        runs[i] = old.runs[j];
                        old.runs[j] = .{};
                        break;
                    }
                };
            };
        };
        new_rts.append(heap, .{ .name = heap.dupe(u8, e.name) catch continue, .runs = runs }) catch {};
    }
    for (d.rts.items) |*r| {
        for (r.runs) |*run| run.free();
        heap.free(r.runs);
        heap.free(r.name);
    }
    d.rts.deinit(heap);
    d.rts = new_rts;
    if (d.held) |h| h.release();
    d.held = held;
    d.gen += 1;
    rewatch(d);
    log.info("dashboards", "{d} file(s) in the folder", .{sn.entries.len});
}

/// One watch on the folder and one on each file, so an edit in place is seen as well.
fn rewatch(d: *State) void {
    const sn = d.snapshot() orelse return;
    var h = std.hash.Wyhash.init(0);
    for (sn.entries[0..@min(sn.entries.len, max_file_watches)]) |e| h.update(e.name);
    const want = h.final();
    if (d.watch_names.items.len == 1 and d.watch_names.items[0] == want) return;
    // Keep the folder watch (the first), replace the file watches.
    while (d.watches.items.len > 1) d.watches.pop().?.cancel();
    d.watch_names.clearRetainingCapacity();
    d.watch_names.append(heap, want) catch return;
    for (sn.entries[0..@min(sn.entries.len, max_file_watches)]) |e| {
        var nb: [128]u8 = undefined;
        const f = std.fmt.bufPrint(&nb, "{s}" ++ schema.file_suffix, .{e.name}) catch continue;
        addWatch(d, f);
    }
}

fn drain(d: *State) void {
    const sh = d.sh orelse return;
    while (true) {
        sh.lock.lock();
        const item = sh.done.pop();
        sh.lock.unlock();
        const it = item orelse return;
        defer heap.free(it.name);
        var placed = false;
        if (d.rtOf(it.name)) |rt| if (d.snapshot()) |sn| if (sn.find(it.name)) |e| if (e.parsed == .ok) {
            const ps = e.parsed.ok.panels;
            if (it.panel < ps.len and it.panel < rt.runs.len and ps[it.panel].sig == it.sig) {
                rt.runs[it.panel].put(it.result);
                rt.runs[it.panel].status = .idle;
                placed = true;
            }
        };
        if (!placed) it.result.destroy();
    }
}

// ---------------------------------------------------------------- requests

pub fn keyOf(range: schema.Range, env: Env) u64 {
    return keyOfZoom(range, 0, 0, env);
}

pub fn keyOfZoom(range: schema.Range, zoom_from: i64, zoom_to: i64, env: Env) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(range.label());
    h.update(std.mem.asBytes(&zoom_from));
    h.update(std.mem.asBytes(&zoom_to));
    h.update("\x00");
    h.update(env.namespace);
    h.update("\x00");
    h.update(env.context);
    h.update("\x00");
    h.update(env.cfg.signoz_url.slice());
    h.update(if (env.cfg.signoz_on) "1" else "0");
    return h.final();
}

/// Starts the requests the shown dashboard needs: panels never asked, asked with another range,
/// namespace or context, due for a refresh, or asked for by a click. Only while the page is shown.
pub fn schedule(d: *State, env: Env) void {
    if (!env.visible or d.page != .dashboard) return;
    const sh = d.sh orelse return;
    const held = d.held orelse return;
    const e = held.snap.find(d.selected()) orelse return;
    if (e.parsed != .ok) return;
    const dash = e.parsed.ok;
    const rt = d.rtOf(e.name) orelse return;
    const key = keyOfZoom(d.range, d.zoom_from, d.zoom_to, env);
    const due_ms: i64 = @as(i64, d.refresh.seconds()) * 1000;
    for (dash.panels, 0..) |p, i| {
        if (i >= rt.runs.len or p.problem != null or p.widget.kind == .text) continue;
        const run = &rt.runs[i];
        if (run.status == .loading) continue;
        const stale = run.latest == null or run.key != key or run.force or (due_ms > 0 and env.now_ms - run.started_ms >= due_ms);
        if (!stale) continue;
        // A panel that cannot be asked yet says so, and is not asked again until something changes.
        if (!env.cfg.signozReady() or env.cfg.signoz_key.len == 0 or !query.addressAllowed(plugins.baseUrl(env.cfg.signoz_url.slice()) orelse "")) {
            if (run.key == key and !run.force and run.latest != null) continue;
            run.put(simple(.setup, setupText(env.cfg)));
            run.key = key;
            run.force = false;
            continue;
        }
        if (sh.in_flight.load(.acquire) >= max_in_flight) return;
        launch(d, sh, held, e, i, env, key);
    }
}

fn setupText(cfg: *const plugins.Config) []const u8 {
    if (!cfg.signoz_on) return "SigNoz is off. Turn it on in Settings · Plugins.";
    if (plugins.baseUrl(cfg.signoz_url.slice()) == null) return "The SigNoz address is missing or wrong. Set it in Settings · Plugins.";
    if (!query.addressAllowed(plugins.baseUrl(cfg.signoz_url.slice()).?)) return "SigNoz must be reached over https (plain http only for localhost). Change the address in Settings · Plugins.";
    return "Add the SigNoz API key in Settings · Plugins: panels read data with it.";
}

fn simple(kind: Kind, msg: []const u8) *Result {
    const r = heap.create(Result) catch @panic("out of memory");
    r.* = .{ .arena = std.heap.ArenaAllocator.init(heap), .kind = kind };
    r.msg = r.arena.allocator().dupe(u8, msg) catch "";
    return r;
}

const Job = struct {
    sh: *Shared,
    held: *Held,
    entry: usize,
    panel: usize,
    cfg: plugins.Config,
    namespace: [253]u8,
    ns_len: usize,
    context: [300]u8,
    ctx_len: usize,
    range: schema.Range,
    now_ms: i64,
    zoom_from: i64,
    zoom_to: i64,
};

fn launch(d: *State, sh: *Shared, held: *Held, e: *const store.Entry, idx: usize, env: Env, key: u64) void {
    const rt = d.rtOf(e.name).?;
    var entry_i: usize = 0;
    for (held.snap.entries, 0..) |x, i| if (x.name.ptr == e.name.ptr) {
        entry_i = i;
    };
    const job = heap.create(Job) catch return;
    job.* = .{
        .sh = sh,
        .held = held,
        .entry = entry_i,
        .panel = idx,
        .cfg = env.cfg.*,
        .namespace = undefined,
        .ns_len = @min(env.namespace.len, 253),
        .context = undefined,
        .ctx_len = @min(env.context.len, 300),
        .range = d.range,
        .now_ms = env.now_ms,
        .zoom_from = d.zoom_from,
        .zoom_to = d.zoom_to,
    };
    @memcpy(job.namespace[0..job.ns_len], env.namespace[0..job.ns_len]);
    @memcpy(job.context[0..job.ctx_len], env.context[0..job.ctx_len]);
    held.retain();
    _ = sh.in_flight.fetchAdd(1, .acq_rel);
    const t = std.Thread.spawn(.{}, work, .{job}) catch {
        held.release();
        _ = sh.in_flight.fetchSub(1, .acq_rel);
        heap.destroy(job);
        return;
    };
    t.detach();
    const run = &rt.runs[idx];
    run.status = .loading;
    run.started_ms = env.now_ms;
    run.key = key;
    run.force = false;
}

fn work(job: *Job) void {
    const sh = job.sh;
    defer {
        job.held.release();
        _ = sh.in_flight.fetchSub(1, .acq_rel);
        heap.destroy(job);
    }
    const e = &job.held.snap.entries[job.entry];
    const panel = e.parsed.ok.panels[job.panel];
    const res = heap.create(Result) catch return;
    res.* = .{ .arena = std.heap.ArenaAllocator.init(heap) };
    const a = res.arena.allocator();
    fetch(job, a, res, panel);
    res.at_ms = std.Io.Clock.real.now(sh.io).toMilliseconds();
    const name = heap.dupe(u8, e.name) catch {
        res.destroy();
        return;
    };
    sh.lock.lock();
    sh.done.append(heap, .{ .name = name, .panel = job.panel, .sig = panel.sig, .result = res }) catch {
        sh.lock.unlock();
        heap.free(name);
        res.destroy();
        return;
    };
    sh.lock.unlock();
}

fn say(res: *Result, a: std.mem.Allocator, kind: Kind, comptime f: []const u8, args: anytype) void {
    res.kind = kind;
    res.msg = std.fmt.allocPrint(a, f, args) catch "out of memory";
}

fn fetch(job: *Job, a: std.mem.Allocator, res: *Result, panel: schema.Panel) void {
    const sh = job.sh;
    var why: []const u8 = "";
    const body = query.body(a, panel.query.?, .{
        .now_ms = job.now_ms,
        .range = job.range,
        .namespaces = if (job.ns_len > 0) &.{job.namespace[0..job.ns_len]} else &.{},
        .context = job.context[0..job.ctx_len],
        .from_ms = job.zoom_from,
        .to_ms = job.zoom_to,
    }, &why) catch |er| return say(res, a, .query, "{s}", .{if (why.len > 0) why else @errorName(er)});
    res.sent = body;
    const base = plugins.baseUrl(job.cfg.signoz_url.slice()) orelse return say(res, a, .setup, "The SigNoz address is wrong.", .{});
    const t0 = std.Io.Clock.awake.now(sh.io).toMilliseconds();
    const reply = plugin_jobs.queryRangeFor(sh.io, heap, a, &job.cfg, base, body) catch |er| return say(res, a, .net, "Could not run curl ({s}).", .{@errorName(er)});
    res.ms = @intCast(@max(0, std.Io.Clock.awake.now(sh.io).toMilliseconds() - t0));
    res.http = reply.status;
    res.sample = reply.body[0..@min(reply.body.len, 1800)];
    if (reply.code != 0 or reply.status == 0) {
        if (reply.code == 28) return say(res, a, .slow, "No answer in {d} s.", .{request_timeout_s});
        return say(res, a, .net, "Could not reach SigNoz at this address (curl {d}).", .{reply.code});
    }
    if (reply.status == 401 or reply.status == 403) return say(res, a, .key, "SigNoz refused the API key ({d}).", .{reply.status});
    if (reply.body.len > schema.limits.response_bytes) return say(res, a, .query, "The answer is {d} MB: more than the {d} MB limit. Narrow the filter or add a limit.", .{ reply.body.len >> 20, schema.limits.response_bytes >> 20 });
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, reply.body, .{}) catch return say(res, a, if (reply.status == 200) .query else .said, "SigNoz answered {d}, and the answer is not JSON.", .{reply.status});
    if (reply.status != 200 or !isSuccess(parsed)) return say(res, a, .said, "{s}", .{saidText(a, parsed, reply.status)});
    var traces: std.ArrayList(tf.Trace) = .empty;
    const table = tf.run(a, parsed, panel.steps, .{ .range_seconds = if (job.zoom_to > job.zoom_from) @floatFromInt(@divTrunc(job.zoom_to - job.zoom_from, 1000)) else @floatFromInt(job.range.seconds()) }, &traces, &res.fail) catch |er| {
        res.traces = traces.items;
        if (er == error.OutOfMemory) return say(res, a, .query, "Out of memory.", .{});
        res.kind = .step;
        res.msg = res.fail.msg;
        return;
    };
    res.traces = traces.items;
    res.table = table;
    if (view.checkColumns(a, panel.widget, table)) |m| {
        res.kind = .widget;
        res.msg = m;
        return;
    }
    res.kind = if (table.rows.len == 0) .empty else .ok;
}

fn isSuccess(v: std.json.Value) bool {
    if (v != .object) return false;
    const s = v.object.get("status") orelse return true;
    return s == .string and std.mem.eql(u8, s.string, "success");
}

fn saidText(a: std.mem.Allocator, v: std.json.Value, http: u16) []const u8 {
    if (v == .object) if (v.object.get("error")) |er| if (er == .object) if (er.object.get("message")) |m| if (m == .string) {
        return std.fmt.allocPrint(a, "SigNoz said ({d}): {s}", .{ http, m.string }) catch "SigNoz refused the query.";
    };
    return std.fmt.allocPrint(a, "SigNoz answered {d} and no result.", .{http}) catch "SigNoz refused the query.";
}

// ---------------------------------------------------------------- Keep and Disable

pub fn decide(d: *State, io: std.Io, ephemeral: bool, name: []const u8, hash: u64, status: store.Status) void {
    d.decisions.set(heap, name, hash, status) catch return;
    d.gen += 1;
    if (ephemeral) return;
    var pbuf: [1024]u8 = undefined;
    const p = decisionsPath(&pbuf) orelse return;
    var w: std.Io.Writer.Allocating = .init(heap);
    defer w.deinit();
    d.decisions.format(&w.writer) catch return;
    if (std.fs.path.dirname(p)) |dir| std.Io.Dir.cwd().createDirPath(io, dir) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = w.written() }) catch {};
}
