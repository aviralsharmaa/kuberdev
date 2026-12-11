//! Plugins, turned on in Settings · Plugins.
//!
//! Slack: an incoming webhook. A test message, "Send to Slack" on an issue, and, when asked
//! for, a message when a new failing issue appears.
//! SigNoz: links from an object into SigNoz's Logs and Traces explorers, and a count of the
//! pod's error logs over the last 15 minutes (with an API key).
//!
//! The webhook and the API key are secrets, so they live apart from settings.tsv, in
//! plugins.tsv that only this user may read (0600), are never logged, and reach curl through a
//! 0600 config file rather than its arguments, which other users could see. Everything here
//! but the file paths is pure and tested.
const std = @import("std");

/// A fixed buffer for one setting.
pub fn Text(comptime n: usize) type {
    return struct {
        buf: [n]u8 = undefined,
        len: usize = 0,

        pub fn slice(t: *const @This()) []const u8 {
            return t.buf[0..t.len];
        }

        pub fn set(t: *@This(), v: []const u8) void {
            const k = @min(v.len, n);
            @memcpy(t.buf[0..k], v[0..k]);
            t.len = k;
        }
    };
}

pub const Config = struct {
    slack_on: bool = false,
    /// Post a message when a new failing issue appears.
    slack_alerts: bool = false,
    slack_webhook: Text(300) = .{},
    signoz_on: bool = false,
    signoz_url: Text(256) = .{},
    signoz_key: Text(256) = .{},

    pub fn slackReady(c: *const Config) bool {
        return c.slack_on and validWebhook(c.slack_webhook.slice());
    }

    pub fn signozReady(c: *const Config) bool {
        return c.signoz_on and baseUrl(c.signoz_url.slice()) != null;
    }

    pub fn signozCanCount(c: *const Config) bool {
        return c.signozReady() and c.signoz_key.len > 0;
    }
};

/// Reads plugins.tsv: "name<TAB>value" per line. Unknown names are ignored.
pub fn parse(cfg: *Config, bytes: []const u8) void {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        const name = f.next() orelse continue;
        const value = std.mem.trim(u8, f.rest(), " \r");
        const on = std.mem.eql(u8, value, "on");
        if (std.mem.eql(u8, name, "slack")) cfg.slack_on = on;
        if (std.mem.eql(u8, name, "slack_alerts")) cfg.slack_alerts = on;
        if (std.mem.eql(u8, name, "slack_webhook")) cfg.slack_webhook.set(value);
        if (std.mem.eql(u8, name, "signoz")) cfg.signoz_on = on;
        if (std.mem.eql(u8, name, "signoz_url")) cfg.signoz_url.set(value);
        if (std.mem.eql(u8, name, "signoz_key")) cfg.signoz_key.set(value);
    }
}

pub fn format(cfg: *const Config, buf: []u8) ![]const u8 {
    const onoff = struct {
        fn f(b: bool) []const u8 {
            return if (b) "on" else "off";
        }
    }.f;
    return std.fmt.bufPrint(buf, "slack\t{s}\nslack_alerts\t{s}\nslack_webhook\t{s}\nsignoz\t{s}\nsignoz_url\t{s}\nsignoz_key\t{s}\n", .{
        onoff(cfg.slack_on),   onoff(cfg.slack_alerts),  cfg.slack_webhook.slice(),
        onoff(cfg.signoz_on),  cfg.signoz_url.slice(), cfg.signoz_key.slice(),
    });
}

/// Characters a setting may not hold: they would break the file, curl's config or a header.
fn clean(v: []const u8) bool {
    for (v) |ch| if (ch <= ' ' or ch == '"' or ch == '\\' or ch == 0x7f) return false;
    return true;
}

pub fn validWebhook(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "https://hooks.slack.com/services/") and url.len > 40 and clean(url);
}

/// The SigNoz address without a trailing slash, or null when it is not an http(s) address.
pub fn baseUrl(url: []const u8) ?[]const u8 {
    const u = std.mem.trimEnd(u8, url, "/");
    if (!(std.mem.startsWith(u8, u, "https://") or std.mem.startsWith(u8, u, "http://"))) return null;
    if (u.len < 10 or !clean(u)) return null;
    return u;
}

pub fn validKey(key: []const u8) bool {
    return key.len == 0 or (key.len >= 8 and clean(key));
}

// ---------------------------------------------------------------- JSON and Slack

/// Writes `s` as a JSON string, quotes included.
pub fn jsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...8, 11, 12, 14...0x1f => try w.print("\\u{x:0>4}", .{ch}),
        else => try w.writeByte(ch),
    };
    try w.writeByte('"');
}

/// Slack's mrkdwn needs &, < and > escaped; anything else is shown as written.
pub fn slackEscape(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        else => try w.writeByte(ch),
    };
}

/// The webhook's body: {"text": "..."}.
pub fn slackBody(a: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    try out.writer.writeAll("{\"text\":");
    try jsonString(&out.writer, text);
    try out.writer.writeAll("}");
    return out.toOwnedSlice();
}

pub const IssueNote = struct {
    context: []const u8,
    severity: []const u8,
    title: []const u8,
    stage: []const u8,
    detail: []const u8 = "",
};

/// One issue as a Slack message: state and title, where it breaks, what Kubernetes or AWS
/// says (cut to 1,500 characters), and where it came from.
pub fn issueText(a: std.mem.Allocator, n: IssueNote) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    const w = &out.writer;
    try w.print("{s} *{s}* · ", .{ if (std.ascii.eqlIgnoreCase(n.severity, "failing")) ":red_circle:" else ":large_orange_circle:", n.severity });
    try slackEscape(w, n.title);
    try w.writeAll("\nContext `");
    try slackEscape(w, n.context);
    try w.writeAll("` · breaks at ");
    try slackEscape(w, n.stage);
    if (n.detail.len > 0) {
        try w.writeAll("\n```");
        try slackEscape(w, n.detail[0..@min(n.detail.len, 1500)]);
        if (n.detail.len > 1500) try w.writeAll("…");
        try w.writeAll("```");
    }
    try w.writeAll("\n_Sent from Kuberdev_");
    return out.toOwnedSlice();
}

/// What a webhook's answer means, in a sentence: "" when Slack took the message. `code` is
/// curl's exit code, `status` the HTTP status.
pub fn slackReply(code: u8, status: u16, body: []const u8) []const u8 {
    const b = std.mem.trim(u8, body, " \r\n");
    if (code == 0 and status == 200 and std.mem.eql(u8, b, "ok")) return "";
    if (code == 6 or code == 7 or code == 28 or code == 35) return "Could not reach Slack.";
    if (status == 429) return "Slack asked to slow down; try again in a minute.";
    if (std.mem.indexOf(u8, b, "invalid_token") != null or std.mem.indexOf(u8, b, "no_service") != null or std.mem.indexOf(u8, b, "no_active_hooks") != null)
        return "Slack does not know this webhook: it was removed or the address is wrong.";
    if (std.mem.indexOf(u8, b, "channel_not_found") != null or std.mem.indexOf(u8, b, "channel_is_archived") != null)
        return "The webhook's channel is gone or archived.";
    if (std.mem.indexOf(u8, b, "action_prohibited") != null or std.mem.indexOf(u8, b, "team_disabled") != null)
        return "The Slack workspace does not allow this webhook.";
    return "Slack did not accept the message.";
}

// ---------------------------------------------------------------- curl

/// A curl config (`curl --config FILE`) for one POST or GET: the address and headers stay out of
/// curl's arguments. `body_path` is a file holding the body, or null for a GET.
pub fn curlConfig(a: std.mem.Allocator, url: []const u8, headers: []const []const u8, body_path: ?[]const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("silent\nshow-error\nmax-time = 20\nproto = \"=https,http\"\n");
    try curlLine(w, "url", url);
    for (headers) |h| try curlLine(w, "header", h);
    if (body_path) |p| {
        try w.writeAll("request = \"POST\"\n");
        var at: [std.Io.Dir.max_path_bytes + 1]u8 = undefined;
        try curlLine(w, "data-binary", try std.fmt.bufPrint(&at, "@{s}", .{p}));
    }
    // The answer, then the status code on a line of its own.
    try w.writeAll("write-out = \"\\n%{http_code}\"\n");
    return out.toOwnedSlice();
}

fn curlLine(w: *std.Io.Writer, name: []const u8, value: []const u8) !void {
    try w.print("{s} = \"", .{name});
    for (value) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n', '\r' => {},
        else => try w.writeByte(ch),
    };
    try w.writeAll("\"\n");
}

/// Splits curl's output (with the write-out above) into the body and the HTTP status.
pub fn splitStatus(out: []const u8) struct { body: []const u8, status: u16 } {
    const nl = std.mem.lastIndexOfScalar(u8, out, '\n') orelse return .{ .body = out, .status = 0 };
    const status = std.fmt.parseInt(u16, std.mem.trim(u8, out[nl + 1 ..], " \r"), 10) catch 0;
    return .{ .body = out[0..nl], .status = status };
}

// ---------------------------------------------------------------- SigNoz

pub const Explorer = enum { logs, traces };

/// A SigNoz filter for one object: `k8s.pod.name = 'x'` and so on. Names are quoted; a quote or
/// backslash in one is escaped (Kubernetes names hold neither).
pub fn filterFor(a: std.mem.Allocator, field_values: []const [2][]const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    const w = &out.writer;
    for (field_values, 0..) |fv, i| {
        if (i > 0) try w.writeAll(" AND ");
        try w.print("{s} = '", .{fv[0]});
        for (fv[1]) |ch| {
            if (ch == '\'' or ch == '\\') try w.writeByte('\\');
            try w.writeByte(ch);
        }
        try w.writeByte('\'');
    }
    return out.toOwnedSlice();
}

/// The log filter for a chain object, from its id ("pod:payments/api-7d9f", "wl:ns/name",
/// "ns:payments", "node:ip-10-0-1-2"), in the OpenTelemetry Kubernetes attributes SigNoz's
/// k8s collectors write. `workload` is the workload's kind ("Deployment", "StatefulSet",
/// "DaemonSet"). Null for objects logs are not about (Services, AWS).
pub fn logFilter(a: std.mem.Allocator, id: []const u8, workload: []const u8) !?[]u8 {
    const colon = std.mem.indexOfScalar(u8, id, ':') orelse return null;
    const kind = id[0..colon];
    const rest = id[colon + 1 ..];
    if (std.mem.eql(u8, kind, "ns")) return try filterFor(a, &.{.{ "k8s.namespace.name", rest }});
    if (std.mem.eql(u8, kind, "node")) return try filterFor(a, &.{.{ "k8s.node.name", rest }});
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    const ns = rest[0..slash];
    const name = rest[slash + 1 ..];
    if (std.mem.eql(u8, kind, "pod")) return try filterFor(a, &.{ .{ "k8s.namespace.name", ns }, .{ "k8s.pod.name", name } });
    if (std.mem.eql(u8, kind, "wl")) {
        const field = if (std.ascii.eqlIgnoreCase(workload, "StatefulSet")) "k8s.statefulset.name" else if (std.ascii.eqlIgnoreCase(workload, "DaemonSet")) "k8s.daemonset.name" else "k8s.deployment.name";
        return try filterFor(a, &.{ .{ "k8s.namespace.name", ns }, .{ field, name } });
    }
    return null;
}

/// The trace service a workload or Service most likely reports as: its own name. A guess, so
/// the inspector shows it.
pub fn serviceName(id: []const u8) ?[]const u8 {
    if (!(std.mem.startsWith(u8, id, "wl:") or std.mem.startsWith(u8, id, "svc:"))) return null;
    const slash = std.mem.indexOfScalar(u8, id, '/') orelse return null;
    const name = id[slash + 1 ..];
    return if (name.len > 0) name else null;
}

/// A link that opens SigNoz's Logs or Traces explorer on `filter` for the last 15 minutes. The
/// query is URL-encoded twice, as SigNoz's own links are (it decodes twice).
pub fn explorerUrl(a: std.mem.Allocator, base: []const u8, explorer: Explorer, filter: []const u8) ![]u8 {
    var q: std.Io.Writer.Allocating = .init(a);
    defer q.deinit();
    try q.writer.print("{{\"queryType\":\"builder\",\"builder\":{{\"queryData\":[{{\"queryName\":\"A\",\"dataSource\":\"{s}\",\"aggregateOperator\":\"noop\",\"expression\":\"A\",\"filter\":{{\"expression\":", .{@tagName(explorer)});
    try jsonString(&q.writer, filter);
    try q.writer.writeAll("}}],\"queryFormulas\":[]}}");
    var once: std.Io.Writer.Allocating = .init(a);
    defer once.deinit();
    try percentEncode(&once.writer, q.written());
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    try out.writer.print("{s}/{s}?relativeTime=15m{s}&compositeQuery=", .{ base, if (explorer == .logs) "logs/logs-explorer" else "traces-explorer", if (explorer == .logs) "&panelTypes=list" else "" });
    try percentEncode(&out.writer, once.written());
    return out.toOwnedSlice();
}

/// SigNoz's service page (APM) for a service name.
pub fn serviceUrl(a: std.mem.Allocator, base: []const u8, service: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    try out.writer.print("{s}/services/", .{base});
    try percentEncode(&out.writer, service);
    try out.writer.writeAll("?relativeTime=15m");
    return out.toOwnedSlice();
}

fn percentEncode(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~' => try w.writeByte(ch),
        else => try w.print("%{X:0>2}", .{ch}),
    };
}

/// The body of `POST /api/v5/query_range` counting the logs that match `filter` with an error
/// severity, between two times in Unix milliseconds.
pub fn errorCountBody(a: std.mem.Allocator, start_ms: i64, end_ms: i64, filter: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    const w = &out.writer;
    try w.print("{{\"schemaVersion\":\"v1\",\"start\":{d},\"end\":{d},\"requestType\":\"scalar\",\"compositeQuery\":{{\"queries\":[{{\"type\":\"builder_query\",\"spec\":{{\"name\":\"A\",\"signal\":\"logs\",\"aggregations\":[{{\"expression\":\"count()\",\"alias\":\"errors\"}}],\"filter\":{{\"expression\":", .{ start_ms, end_ms });
    var f: std.Io.Writer.Allocating = .init(a);
    defer f.deinit();
    try f.writer.print("{s} AND severity_text IN ('ERROR', 'error', 'FATAL', 'fatal')", .{filter});
    try jsonString(w, f.written());
    try w.writeAll("}}}]}}");
    return out.toOwnedSlice();
}

/// The count in a query_range answer: `data.data.results[0].data[0][0]`. An answer with no rows
/// is 0; anything that is not an answer is null.
pub fn parseCount(a: std.mem.Allocator, body: []const u8) ?u64 {
    var parsed = std.json.parseFromSlice(std.json.Value, a, body, .{}) catch return null;
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return null;
    const status = root.object.get("status") orelse return null;
    if (status != .string or !std.mem.eql(u8, status.string, "success")) return null;
    const outer = root.object.get("data") orelse return null;
    if (outer != .object) return null;
    const inner = outer.object.get("data") orelse return 0;
    if (inner != .object) return 0;
    const results = inner.object.get("results") orelse return 0;
    if (results != .array or results.array.items.len == 0) return 0;
    const first = results.array.items[0];
    if (first != .object) return 0;
    const rows = first.object.get("data") orelse return 0;
    if (rows != .array or rows.array.items.len == 0) return 0;
    const row = rows.array.items[0];
    if (row != .array or row.array.items.len == 0) return 0;
    return switch (row.array.items[0]) {
        .integer => |n| @intCast(@max(n, 0)),
        .float => |x| @intFromFloat(@max(x, 0)),
        .number_string => |t| std.fmt.parseInt(u64, t, 10) catch null,
        else => null,
    };
}

// ---------------------------------------------------------------- tests

test "plugins.tsv round trip" {
    var cfg: Config = .{};
    cfg.slack_on = true;
    cfg.slack_webhook.set("https://hooks.slack.com/services/T000/B000/XXXXXXXXXXXXXXXXXXXXXXXX");
    cfg.signoz_on = true;
    cfg.signoz_url.set("https://signoz.example.com/");
    cfg.signoz_key.set("abc123456789");
    var buf: [1024]u8 = undefined;
    var back: Config = .{};
    parse(&back, try format(&cfg, &buf));
    try std.testing.expect(back.slackReady());
    try std.testing.expect(!back.slack_alerts);
    try std.testing.expect(back.signozCanCount());
    try std.testing.expectEqualStrings("https://signoz.example.com", baseUrl(back.signoz_url.slice()).?);
}

test "addresses and keys that would break a header or curl's config are refused" {
    try std.testing.expect(!validWebhook("https://example.com/services/T000/B000/XXXXXXXXXXXXXXXXXXXX"));
    try std.testing.expect(!validWebhook("https://hooks.slack.com/services/T0\"00/B000/XXXXXXXXXXXXXXX"));
    try std.testing.expect(baseUrl("signoz.example.com") == null);
    try std.testing.expect(baseUrl("https://signoz.example.com/a b") == null);
    try std.testing.expect(baseUrl("http://localhost:8080") != null);
    try std.testing.expect(!validKey("short"));
    try std.testing.expect(validKey(""));
}

test "slack: the body is JSON and the message escapes what Slack would read as markup" {
    const a = std.testing.allocator;
    const text = try issueText(a, .{ .context = "prod-use1", .severity = "failing", .title = "2 pods of <api> failing", .stage = "Pods", .detail = "Back-off \"restarting\"\nexit 137" });
    defer a.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "&lt;api&gt;") != null);
    const body = try slackBody(a, text);
    defer a.free(body);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(text, parsed.value.object.get("text").?.string);
    try std.testing.expectEqualStrings("", slackReply(0, 200, "ok\n"));
    try std.testing.expectEqualStrings("Slack does not know this webhook: it was removed or the address is wrong.", slackReply(0, 403, "invalid_token"));
    try std.testing.expectEqualStrings("Could not reach Slack.", slackReply(6, 0, ""));
}

test "curl config keeps the secret out of the arguments and escapes quotes" {
    const a = std.testing.allocator;
    const cfg = try curlConfig(a, "https://hooks.slack.com/services/a\"b", &.{"Content-Type: application/json"}, "/tmp/body.json");
    defer a.free(cfg);
    try std.testing.expect(std.mem.indexOf(u8, cfg, "url = \"https://hooks.slack.com/services/a\\\"b\"\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, cfg, "data-binary = \"@/tmp/body.json\"\n") != null);
    const sp = splitStatus("ok\n200");
    try std.testing.expectEqualStrings("ok", sp.body);
    try std.testing.expectEqual(@as(u16, 200), sp.status);
}

test "signoz: explorer links carry the filter, encoded twice" {
    const a = std.testing.allocator;
    const f = try filterFor(a, &.{ .{ "k8s.namespace.name", "payments" }, .{ "k8s.pod.name", "api-7d9f" } });
    defer a.free(f);
    try std.testing.expectEqualStrings("k8s.namespace.name = 'payments' AND k8s.pod.name = 'api-7d9f'", f);
    const url = try explorerUrl(a, "https://signoz.example.com", .logs, f);
    defer a.free(url);
    try std.testing.expect(std.mem.startsWith(u8, url, "https://signoz.example.com/logs/logs-explorer?relativeTime=15m&panelTypes=list&compositeQuery=%257B%2522queryType%2522"));
    try std.testing.expect(std.mem.indexOf(u8, url, "payments") != null);
    try std.testing.expect(std.mem.indexOf(u8, url, " ") == null and std.mem.indexOf(u8, url, "'") == null);
    const svc = try serviceUrl(a, "https://s.example", "checkout web");
    defer a.free(svc);
    try std.testing.expectEqualStrings("https://s.example/services/checkout%20web?relativeTime=15m", svc);
}

test "signoz: chain objects map to their Kubernetes attributes" {
    const a = std.testing.allocator;
    const pod = (try logFilter(a, "pod:payments/api-7d9f", "")).?;
    defer a.free(pod);
    try std.testing.expectEqualStrings("k8s.namespace.name = 'payments' AND k8s.pod.name = 'api-7d9f'", pod);
    const sts = (try logFilter(a, "wl:data/redis", "StatefulSet")).?;
    defer a.free(sts);
    try std.testing.expectEqualStrings("k8s.namespace.name = 'data' AND k8s.statefulset.name = 'redis'", sts);
    try std.testing.expect(try logFilter(a, "alb:k8s-prod", "") == null);
    try std.testing.expectEqualStrings("checkout", serviceName("svc:shop/checkout").?);
    try std.testing.expect(serviceName("pod:shop/checkout-1") == null);
}

test "signoz: the error count body and answer" {
    const a = std.testing.allocator;
    const body = try errorCountBody(a, 1000, 2000, "k8s.pod.name = 'x'");
    defer a.free(body);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    parsed.deinit();
    try std.testing.expectEqual(@as(?u64, 42), parseCount(a, "{\"status\":\"success\",\"data\":{\"type\":\"scalar\",\"data\":{\"results\":[{\"queryName\":\"A\",\"columns\":[],\"data\":[[42]]}]}}}"));
    try std.testing.expectEqual(@as(?u64, 0), parseCount(a, "{\"status\":\"success\",\"data\":{\"type\":\"scalar\",\"data\":{\"results\":[{\"queryName\":\"A\",\"data\":[]}]}}}"));
    try std.testing.expectEqual(@as(?u64, null), parseCount(a, "{\"status\":\"error\",\"error\":{\"code\":\"unauthenticated\"}}"));
    try std.testing.expectEqual(@as(?u64, null), parseCount(a, "<html>"));
}
