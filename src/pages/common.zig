//! Shared pieces of the content pages: page metrics, the hairline table (a mono header in the
//! prototype's style over a virtualized `ui.table`), status helpers, filters, ages, and the cache
//! key every page uses to rebuild derived lists only when (s.gen, filter, namespace) change.
const std = @import("std");
const places = @import("../places.zig");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const copy_text = @import("../copy_text.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const km = @import("../kube_model.zig");

/// Long-lived page memory (caches). Pages have no deinit hook, so they never use the app's
/// leak-checked gpa for memory they keep until the process exits.
pub const heap = std.heap.smp_allocator;

pub const row_h: f32 = 34;
pub const head_h: f32 = 30;

/// The page's scroll box: content width and visible content height (the shell pads 22/28/48).
pub const Page = struct { w: f32, h: f32 };

pub fn page(c: *ui.Context) Page {
    const idx = c.stack.items[c.stack.items.len - 1];
    if (c.rects.get(c.node(idx).id)) |r| return .{ .w = @max(320, r.w - 56), .h = @max(240, r.h - 70) };
    return .{ .w = @max(320, c.size.w - 273), .h = @max(240, c.size.h - 115) };
}

/// A table's height: its rows, up to `cap`, never less than three rows.
pub fn tableHeight(count: usize, cap: f32) f32 {
    const natural = @as(f32, @floatFromInt(@max(count, 1))) * row_h + 1;
    return @min(natural, @max(cap, 3 * row_h + 1));
}

/// Rebuild key: the snapshot generation and a hash of the inputs a list depends on.
pub const Key = struct {
    gen: u64 = 0,
    hash: u64 = 0,

    /// True (and remembered) when the inputs changed since the last call.
    pub fn changed(k: *Key, gen: u64, parts: []const []const u8) bool {
        var h = std.hash.Wyhash.init(0);
        for (parts) |p| {
            h.update(p);
            h.update("\x00");
        }
        const v = h.final();
        if (k.gen == gen and k.hash == v) return false;
        k.gen = gen;
        k.hash = v;
        return true;
    }
};

pub const Col = struct { title: []const u8, w: f32 = 0, right: bool = false };

/// A virtualized table whose header is drawn in the prototype's mono style and whose rows
/// carry a hairline. Row clicks and hovers come from the row box itself.
pub const Table = struct {
    c: *ui.Context,
    t: ui.Table,
    row_box: u32 = 0,
    /// The room every column's cell has for text.
    rooms: []const f32 = &.{},

    pub fn next(tb: *Table) ?usize {
        const i = tb.t.next() orelse return null;
        tb.row_box = tb.c.stack.items[tb.c.stack.items.len - 1];
        _ = tb.c.leaf(.{ .absolute = true, .offset = .{ .x = 0, .y = row_h - 1 }, .width = .fill, .height = .{ .px = 1 }, .background = th.rule }, .none, null);
        return i;
    }

    pub fn cell(tb: *Table) ?usize {
        const col = tb.t.cell();
        room = if (col) |i| (if (i < tb.rooms.len) tb.rooms[i] else 0) else 0;
        return col;
    }

    pub fn hovered(tb: *Table) bool {
        return tb.c.interact(tb.row_box, .{}).hovered;
    }

    pub fn clicked(tb: *Table) bool {
        const it = tb.c.interact(tb.row_box, .{});
        if (it.clicked) tb.c.changed = true;
        return it.clicked;
    }

    pub fn end(tb: *Table) void {
        room = 0;
        _ = tb.t.end();
    }
};

/// The room for text in the table cell being filled, 0 outside a table. The cell helpers
/// below cut their text to it (`th.fit`), so a long value ends in "…" short of the next
/// column instead of running up against it.
var room: f32 = 0;

fn fitted(c: *ui.Context, text: []const u8, style: ui.TextStyle) []const u8 {
    return if (room > 0) th.fit(c, text, style, room) else text;
}

/// The least a column without a width keeps (the name), and the most the others shrink to give
/// it that: in a narrow window they narrow together rather than squeeze the name to a letter or
/// push the last columns past the table's edge.
const shared_min = 160;
const shrink_floor = 0.45;
const column_min = 48;

pub fn table(c: *ui.Context, state: *ui.TableState, cols: []const Col, count: usize, height: f32) Table {
    const rooms = c.alloc().alloc(f32, cols.len) catch @panic("OOM");
    const widths = c.alloc().alloc(f32, cols.len) catch @panic("OOM");
    {
        var hr = ui.div(c).row().wFull().h(head_h).itemsCenter();
        defer hr.end();
        // The columns without a width share what the others leave of the table's width (the
        // header row's, as it was laid out last frame). Cells pad 8 pt on each side.
        const total = if (c.rects.get(c.node(hr.index).id)) |r| r.w else c.size.w - 273;
        var fixed: f32 = 0;
        var flexible: f32 = 0; // fixed columns that may narrow: titled ones, not the action column
        var shared: f32 = 0;
        for (cols) |col| {
            fixed += col.w;
            if (col.w > 0 and col.title.len > 0) flexible += col.w;
            if (col.w == 0) shared += 1;
        }
        const short = fixed + shared * shared_min - total;
        const scale: f32 = if (short > 0 and flexible > 0) @max(shrink_floor, 1 - short / flexible) else 1;
        fixed = 0;
        for (cols, widths) |col, *w| {
            w.* = if (col.title.len > 0 and scale < 1) @max(@min(col.w, column_min), @round(col.w * scale)) else col.w;
            fixed += w.*;
        }
        for (cols, widths, rooms) |col, w, *r| r.* = @max(24, (if (col.w > 0) w else (total - fixed) / @max(1, shared)) - 18);
        for (cols, widths, rooms) |col, w, col_room| {
            var cell = if (col.w > 0) ui.div(c).w(w) else ui.div(c).wFull();
            cell = cell.row().px(8).hFull().itemsCenter().clip();
            if (col.right) cell = cell.justifyEnd();
            const style: ui.TextStyle = .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.bone4 };
            ui.text(c, th.fit(c, th.upper(c, col.title), style, col_room), style);
            cell.end();
        }
    }
    const ucols = c.alloc().alloc(ui.TableColumn, cols.len) catch @panic("OOM");
    for (cols, widths, ucols) |col, w, *u| u.* = .{ .title = "", .width = w, .alignment = if (col.right) .end else .start };
    // Keyboard selection must not leave a lit row behind: rows open on click.
    state.selected = null;
    return .{ .c = c, .rooms = rooms, .t = ui.table(c, state, ucols, count, .{ .height = .{ .px = height }, .row_height = row_h, .header_height = 0, .striped = false }) };
}

// ---------------------------------------------------------------- cells

/// The name cell: bone, or the row's state color when it is degraded or failing.
pub fn name(c: *ui.Context, text: []const u8, sev: topology.Sev) void {
    const style: ui.TextStyle = .{ .size = 12.5, .weight = .medium, .color = if (sev == .warn or sev == .crit) th.sevColor(sev) else th.bone };
    ui.text(c, fitted(c, text, style), style);
}

/// A mono data cell.
pub fn m(c: *ui.Context, text: []const u8) void {
    const style: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = if (text.len == 0) th.bone4 else th.bone2 };
    ui.text(c, if (text.len == 0) "—" else fitted(c, text, style), style);
}

/// The width `th.bar` and the gap after it take in a cell.
pub const bar_w = 10 * 4 + 9 * 2 + 8;

/// `m` beside something `used` wide in the same cell (a bar): fitted to what is left.
pub fn mAfter(c: *ui.Context, used: f32, text: []const u8) void {
    const saved = room;
    defer room = saved;
    if (room > 0) room = @max(24, room - used);
    m(c, text);
}

pub fn faint(c: *ui.Context, text: []const u8) void {
    const style: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = th.bone4 };
    ui.text(c, fitted(c, text, style), style);
}

pub fn body(c: *ui.Context, text: []const u8) void {
    const style: ui.TextStyle = .{ .size = 12.5, .color = th.bone2 };
    ui.text(c, fitted(c, text, style), style);
}

/// The "Trace →" affordance, shown while the row is hovered.
/// The last cell of a row that opens in the chain: "TRACE →" on hover, or a dim "NOT LINKED"
/// when the chain has no such hop (a click then says why).
pub fn traceCell(s: *app.State, c: *ui.Context, tb: *Table, id: []const u8) void {
    const hover = tb.hovered();
    // A full-width row with a spacer: the cell's own right alignment undercounts the icon.
    var r = ui.div(c).row().wFull().gap(4).itemsCenter();
    defer r.end();
    var spacer = ui.div(c).grow();
    spacer.end();
    if (hover) {
        pinIcon(s, c, id);
        copyIcon(s, c, id);
    }
    if (!onChain(s, id)) {
        ui.text(c, "NOT LINKED", .{ .size = 9, .weight = .semibold, .mono = true, .color = if (hover) th.bone2 else th.bone4 });
        return;
    }
    if (hover) ui.text(c, "TRACE →", .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.sig });
}

/// Copies the row's object as text (its chain write-up when it is on the chain). Shown while the
/// row is hovered, before "TRACE →".
fn copyIcon(s: *app.State, c: *ui.Context, id: []const u8) void {
    var b = ui.div(c).px(3).py(2).control().hover(th.ink3);
    defer b.end();
    ui.icon(c, "doc.on.doc", .{ .size = 11, .color = th.bone2 });
    ui.tooltip(c, b.interaction(), "Copy as text");
    if (b.clicked()) if (copy_text.object(c.alloc(), s.fullGraph(), id, s.kube.context())) |text| s.copyText(c, text, "the row") else |_| {};
}

/// Pins the row's object to the Needs you page (a star), or unpins it. Shown while the row is hovered.
fn pinIcon(s: *app.State, c: *ui.Context, id: []const u8) void {
    const on = s.glance.pinned(id);
    var b = ui.div(c).px(3).py(2).control().hover(th.ink3);
    defer b.end();
    ui.icon(c, if (on) "star.fill" else "star", .{ .size = 11, .color = if (on) th.sig else th.bone2 });
    ui.tooltip(c, b.interaction(), if (on) "Unpin from Needs you" else "Pin to Needs you");
    if (b.clicked()) s.glance.togglePin(id);
}

fn onChain(s: *app.State, id: []const u8) bool {
    const g = s.fullGraph() orelse return true;
    return g.nodes.len == 0 or g.find(id) != null;
}

/// Why the chain has no hop for `id` ("cm:ns/name", "tg:name", ...), in one sentence.
pub fn whyNotLinked(buf: []u8, id: []const u8) []const u8 {
    const at = std.mem.indexOfScalar(u8, id, ':') orelse 0;
    const kind = id[0..at];
    const full = id[@min(at + 1, id.len)..];
    const obj = if (std.mem.lastIndexOfScalar(u8, full, '/')) |i| full[i + 1 ..] else full;
    const eql = std.mem.eql;
    const r = if (eql(u8, kind, "cm"))
        say(buf, "No pod in this scope uses ConfigMap {s}, so it is on no chain.", obj)
    else if (eql(u8, kind, "secret"))
        say(buf, "No pod in this scope uses Secret {s}, so it is on no chain.", obj)
    else if (eql(u8, kind, "pvc"))
        say(buf, "No pod in this scope mounts claim {s}, so it is on no chain.", obj)
    else if (eql(u8, kind, "svc"))
        say(buf, "Service {s} selects no pod, has no EndpointSlice and no Ingress points at it, so it is on no chain.", obj)
    else if (eql(u8, kind, "wl"))
        say(buf, "{s} has no pods in this scope, or is drawn under the Deployment or CronJob that owns it.", obj)
    else if (eql(u8, kind, "node"))
        say(buf, "No pod in this scope runs on node {s}.", obj)
    else if (eql(u8, kind, "hpa"))
        say(buf, "The workload HPA {s} scales is not drawn in this scope.", obj)
    else if (eql(u8, kind, "alb") or eql(u8, kind, "tg") or eql(u8, kind, "cert") or eql(u8, kind, "dns") or eql(u8, kind, "subnet"))
        say(buf, "Nothing in Kubernetes leads to {s}: no Ingress's TargetGroupBinding, rule or load balancer reaches it.", obj)
    else
        say(buf, "{s} is not in the loaded data. It may be new or just deleted: reload with " ++ places.cmd ++ "R.", obj);
    return r;
}

fn say(buf: []u8, comptime f: []const u8, obj: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Not linked · " ++ f, .{obj}) catch "Not linked";
}

/// A copyable command (`.copy` in the prototype).
pub fn copyCmd(s: *app.State, c: *ui.Context, cmd: []const u8) void {
    var b = ui.div(c).row().gap(8).px(7).py(3).itemsCenter().control().bg(th.ink1).border(th.rule).hover(th.ink2);
    defer b.end();
    if (b.clicked()) s.copy(c, cmd);
    ui.text(c, cmd, .{ .size = 11, .mono = true, .color = th.bone3 });
    ui.text(c, "COPY", .{ .size = 9.5, .weight = .semibold, .mono = true, .color = th.sig });
}

/// The prototype's `.empty`: a centered note in a ruled box.
pub fn empty(c: *ui.Context, msg: []const u8) void {
    var box = ui.div(c).wFull().px(20).py(40).border(th.rule2).center();
    defer box.end();
    // Wraps: the message may be a whole error from kubectl or the AWS CLI.
    ui.text(c, msg, .{ .size = 12, .mono = true, .color = th.bone3, .wrap = true });
}

/// Opens the header row: put `th.pageHeader` in it, then the actions, then `end`.
pub fn headerRow(c: *ui.Context) ui.Div {
    return ui.div(c).row().wFull().itemsEnd().justifyBetween();
}

pub fn actions(c: *ui.Context) ui.Div {
    return ui.div(c).row().gap(8).pb(16).itemsCenter();
}

/// Opens the object in the chain, or says it is not part of it.
pub fn traceTo(s: *app.State, id: []const u8) void {
    if (s.fullGraph()) |g| if (g.nodes.len > 0 and g.find(id) == null) {
        var buf: [512]u8 = undefined;
        s.toast(whyNotLinked(&buf, id));
        return;
    };
    s.trace(id);
}

pub fn scopeText(c: *ui.Context, s: *const app.State) []const u8 {
    if (s.glance.multi()) {
        var buf: [253]u8 = undefined;
        return c.print("ns/{s}", .{c.alloc().dupe(u8, s.glance.scope.encode(&buf)) catch ""});
    }
    return if (s.ns_len == 0) "all namespaces" else c.print("ns/{s}", .{s.namespace()});
}

// ---------------------------------------------------------------- data helpers

/// Every whitespace-separated word of `q` appears (any case) in one of `fields`.
pub fn matches(fields: []const []const u8, q: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, q, " \t");
    while (words.next()) |w| {
        var hit = false;
        for (fields) |f| {
            if (containsIgnoreCase(f, w)) {
                hit = true;
                break;
            }
        }
        if (!hit) return false;
    }
    return true;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// The same pod state the chain uses.
pub fn podSev(p: *const km.Pod) topology.Sev {
    if (std.mem.eql(u8, p.phase, "Failed")) return .crit;
    if (std.mem.eql(u8, p.phase, "Succeeded") or std.mem.eql(u8, p.phase, "Completed")) return .ok;
    const crit_reasons = [_][]const u8{ "CrashLoopBackOff", "ImagePullBackOff", "ErrImagePull", "CreateContainerConfigError", "CreateContainerError", "RunContainerError", "Error", "OOMKilled", "Evicted" };
    for (crit_reasons) |r| if (std.mem.eql(u8, p.status_reason, r)) return .crit;
    if (p.oom_killed and !(p.containers > 0 and p.ready_containers >= p.containers)) return .crit;
    if (std.mem.eql(u8, p.phase, "Running") and p.containers > 0 and p.ready_containers >= p.containers) return .ok;
    return .warn;
}

pub fn podStatus(c: *ui.Context, p: *const km.Pod) []const u8 {
    const st = if (p.status_reason.len > 0) p.status_reason else p.phase;
    const why = if (p.last_termination_reason.len > 0 and !std.mem.eql(u8, p.last_termination_reason, st)) p.last_termination_reason else if (p.oom_killed and !std.mem.eql(u8, st, "OOMKilled")) "OOMKilled" else "";
    const base = if (why.len > 0) c.print("{s} · {s}", .{ st, why }) else st;
    // The exit code of a pod that is not running well: "CrashLoopBackOff · OOMKilled · exit 137".
    if (p.exit_code) |code| if (code != 0 and podSev(p) != .ok) return c.print("{s} · exit {d}", .{ base, code });
    return base;
}

pub fn wlSev(w: *const km.Workload) topology.Sev {
    if (std.mem.eql(u8, w.status, "Failed")) return .crit;
    if (w.desired > 0 and w.ready == 0 and !std.mem.eql(u8, w.kind, "CronJob") and !std.mem.eql(u8, w.kind, "Job")) return .crit;
    if (w.ready < w.desired and !std.mem.eql(u8, w.kind, "CronJob")) return .warn;
    return .ok;
}

/// The tag of an image reference ("2.14.1"), "latest" when it has none.
pub fn imageTag(image: []const u8) []const u8 {
    if (image.len == 0) return "";
    const colon = std.mem.lastIndexOfScalar(u8, image, ':') orelse return "latest";
    const t = image[colon + 1 ..];
    if (std.mem.indexOfScalar(u8, t, '/') != null) return "latest";
    return t[0..@min(t.len, 28)];
}

/// Unix seconds of an RFC 3339 / ISO 8601 time ("2025-01-02T03:04:05Z"), UTC.
pub fn parseTime(t: []const u8) ?i64 {
    if (t.len < 19) return null;
    const y = std.fmt.parseInt(i64, t[0..4], 10) catch return null;
    const mo = std.fmt.parseInt(i64, t[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, t[8..10], 10) catch return null;
    const h = std.fmt.parseInt(i64, t[11..13], 10) catch return null;
    const mi = std.fmt.parseInt(i64, t[14..16], 10) catch return null;
    const se = std.fmt.parseInt(i64, t[17..19], 10) catch return null;
    const yy = if (mo <= 2) y - 1 else y;
    const era = @divFloor(yy, 400);
    const yoe = yy - era * 400;
    const mp = @mod(mo + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    return days * 86400 + h * 3600 + mi * 60 + se;
}

pub fn nowUnix(s: *const app.State) i64 {
    return @divTrunc(s.nowMs(), 1000);
}

/// kubectl-style age: 45s, 12m, 5h, 3d.
pub fn age(c: *ui.Context, t: []const u8, now: i64) []const u8 {
    const at = parseTime(t) orelse return "—";
    const dt = @max(0, now - at);
    if (dt < 60) return c.print("{d}s", .{dt});
    if (dt < 3600) return c.print("{d}m", .{@divTrunc(dt, 60)});
    if (dt < 86400) return c.print("{d}h", .{@divTrunc(dt, 3600)});
    return c.print("{d}d", .{@divTrunc(dt, 86400)});
}

/// Bytes as Mi or Gi ("768Mi", "1.5Gi").
pub fn bytes(c: *ui.Context, b: f64) []const u8 {
    const mi = b / 1_048_576.0;
    if (mi >= 1024) return c.print("{d:.1}Gi", .{mi / 1024});
    return c.print("{d:.0}Mi", .{mi});
}

/// "EKS", "kind" or "Kubernetes", from the API server URL and the context name.
pub fn provider(server: []const u8, context: []const u8) []const u8 {
    if (app.eksRegion(server) != null) return "EKS";
    if (std.mem.startsWith(u8, context, "kind-")) return "kind";
    if (std.mem.indexOf(u8, server, "127.0.0.1") != null or std.mem.indexOf(u8, server, "localhost") != null) return "local";
    return "Kubernetes";
}

test "time parsing and filters" {
    try std.testing.expectEqual(@as(?i64, 0), parseTime("1970-01-01T00:00:00Z"));
    try std.testing.expectEqual(@as(?i64, 1735787045), parseTime("2025-01-02T03:04:05Z"));
    try std.testing.expect(matches(&.{ "payments-api", "payments" }, "PAY api"));
    try std.testing.expect(!matches(&.{"web"}, "api"));
    try std.testing.expectEqualStrings("2.14.1", imageTag("ghcr.io/x/payments:2.14.1"));
    try std.testing.expectEqualStrings("latest", imageTag("registry:5000/app"));
}
