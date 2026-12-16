const std = @import("std");
const places = @import("places.zig");
const process = @import("process.zig");
const parser = @import("aws_parser.zig");
const model = @import("aws_model.zig");
const kube_parser = @import("kube_parser.zig");
const kube_model = @import("kube_model.zig");

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    aws_found: bool = false,
    tool_location: ?process.Located = null,
    profiles: usize = 0,
    issue: [256]u8 = undefined,
    issue_len: usize = 0,
    profile_items: []const model.Profile = &.{},
    selected_profile: []const u8 = "",
    region: []const u8 = "",
    inventory: model.Inventory = .{},
    resource_issues: std.ArrayList([]const u8) = .empty,
    /// Milliseconds the last inventory took, and how many `aws` processes it ran.
    load_ms: i64 = 0,
    calls: usize = 0,

    pub fn init(gpa: std.mem.Allocator) Snapshot {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(s: *Snapshot) void {
        s.arena.deinit();
        s.* = undefined;
    }

    pub fn toolPath(s: *const Snapshot) []const u8 {
        return if (s.tool_location) |*location| location.path() else "";
    }

    pub fn issues(s: *const Snapshot) []const []const u8 {
        return s.resource_issues.items;
    }

    pub fn issueText(s: *const Snapshot) []const u8 {
        return s.issue[0..s.issue_len];
    }
};

pub fn defaultRegion(gpa: std.mem.Allocator, io: std.Io, profile: []const u8) !?[]u8 {
    const aws_location = process.locate(io, .aws) orelse return null;
    const output = try run(gpa, io, aws_location.path(), &.{ "configure", "get", "region", "--profile", profile, "--no-cli-pager" });
    defer gpa.free(output);
    const region = std.mem.trim(u8, output, " \t\r\n");
    if (region.len == 0) return null;
    return try gpa.dupe(u8, region);
}

pub fn load(gpa: std.mem.Allocator, io: std.Io) Snapshot {
    return loadInternal(gpa, io, null);
}

pub fn loadCancelable(gpa: std.mem.Allocator, io: std.Io, cancel: *const std.atomic.Value(bool)) Snapshot {
    return loadInternal(gpa, io, cancel);
}

fn loadInternal(gpa: std.mem.Allocator, io: std.Io, cancel: ?*const std.atomic.Value(bool)) Snapshot {
    var snapshot = Snapshot.init(gpa);
    if (isCancelled(cancel)) return snapshot;
    const aws_location = process.locate(io, .aws) orelse {
        setIssue(&snapshot, "AWS CLI was not found in standard " ++ places.system ++ " locations");
        return snapshot;
    };
    const aws = aws_location.path();
    snapshot.tool_location = aws_location;
    snapshot.aws_found = true;
    const arena = snapshot.arena.allocator();

    if (run(gpa, io, aws, &.{ "configure", "list-profiles", "--no-cli-pager" })) |output| {
        defer gpa.free(output);
        snapshot.profile_items = parser.profiles(arena, output) catch &.{};
        snapshot.profiles = snapshot.profile_items.len;
    } else |err| {
        setIssue(&snapshot, @errorName(err));
        return snapshot;
    }
    if (snapshot.profile_items.len == 0) {
        setIssue(&snapshot, "No AWS CLI profiles are configured");
        return snapshot;
    }

    snapshot.selected_profile = chooseProfile(snapshot.profile_items);
    if (run(gpa, io, aws, &.{ "configure", "get", "region", "--profile", snapshot.selected_profile, "--no-cli-pager" })) |output| {
        defer gpa.free(output);
        snapshot.region = parser.regionText(arena, output) catch null orelse "";
    } else |_| {}
    if (snapshot.region.len == 0) snapshot.region = fallbackRegion(&snapshot, gpa, io);
    if (snapshot.region.len == 0) {
        setIssue(&snapshot, "The selected AWS profile has no default region");
        return snapshot;
    }
    loadInventory(&snapshot, gpa, io, aws, snapshot.selected_profile, snapshot.region, cancel);
    return snapshot;
}

pub fn loadFor(gpa: std.mem.Allocator, io: std.Io, profile: []const u8, region: []const u8) Snapshot {
    return loadForInternal(gpa, io, profile, region, null);
}

pub fn loadForCancelable(gpa: std.mem.Allocator, io: std.Io, profile: []const u8, region: []const u8, cancel: *const std.atomic.Value(bool)) Snapshot {
    return loadForInternal(gpa, io, profile, region, cancel);
}

fn loadForInternal(gpa: std.mem.Allocator, io: std.Io, profile: []const u8, region: []const u8, cancel: ?*const std.atomic.Value(bool)) Snapshot {
    var snapshot = Snapshot.init(gpa);
    if (isCancelled(cancel)) return snapshot;
    const aws_location = process.locate(io, .aws) orelse {
        setIssue(&snapshot, "AWS CLI was not found in standard " ++ places.system ++ " locations");
        return snapshot;
    };
    const aws = aws_location.path();
    snapshot.tool_location = aws_location;
    snapshot.aws_found = true;
    const arena = snapshot.arena.allocator();
    if (run(gpa, io, aws, &.{ "configure", "list-profiles", "--no-cli-pager" })) |output| {
        defer gpa.free(output);
        snapshot.profile_items = parser.profiles(arena, output) catch &.{};
        snapshot.profiles = snapshot.profile_items.len;
    } else |_| {}
    for (snapshot.profile_items) |item| if (std.mem.eql(u8, item.name, profile)) {
        snapshot.selected_profile = item.name;
        break;
    };
    if (snapshot.selected_profile.len == 0) snapshot.selected_profile = arena.dupe(u8, profile) catch "";
    snapshot.region = arena.dupe(u8, region) catch "";
    if (snapshot.region.len == 0) if (run(gpa, io, aws, &.{ "configure", "get", "region", "--profile", snapshot.selected_profile, "--no-cli-pager" })) |output| {
        defer gpa.free(output);
        snapshot.region = parser.regionText(arena, output) catch null orelse "";
    } else |_| {};
    if (snapshot.region.len == 0) snapshot.region = fallbackRegion(&snapshot, gpa, io);
    if (snapshot.selected_profile.len == 0 or snapshot.region.len == 0) {
        setIssue(&snapshot, "AWS profile and region are required");
        return snapshot;
    }
    loadInventory(&snapshot, gpa, io, aws, snapshot.selected_profile, snapshot.region, cancel);
    return snapshot;
}

/// Upper bound on concurrently running `aws` processes. Each one costs about half a CPU-second
/// of Python start-up, so more workers than this only queue on the CPU.
const max_workers = 12;
const aws_process_timeout_ms: i64 = 60_000;

const Call = struct {
    label: []const u8,
    args: []const []const u8,
    region: []const u8,
    output: ?[]u8 = null,
    failure: ?anyerror = null,
    message: []const u8 = "",
};

const Batch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    arena: std.mem.Allocator,
    aws: []const u8,
    profile: []const u8,
    calls: []Call,
    next: std.atomic.Value(usize) = .init(0),
    cancel: ?*const std.atomic.Value(bool),
};

/// Runs every call of a batch on at most `max_workers` threads and joins them.
fn runBatch(batch: *Batch) void {
    const count = @min(batch.calls.len, max_workers);
    var threads: [max_workers]?std.Thread = @splat(null);
    for (threads[0..count]) |*thread| thread.* = std.Thread.spawn(.{}, batchWorker, .{batch}) catch null;
    // A thread that could not start leaves its share to the others and to this thread.
    batchWorker(batch);
    for (threads[0..count]) |thread| if (thread) |t| t.join();
}

fn batchWorker(batch: *Batch) void {
    while (true) {
        const index = batch.next.fetchAdd(1, .monotonic);
        if (index >= batch.calls.len) return;
        const call = &batch.calls[index];
        if (isCancelled(batch.cancel)) {
            call.failure = error.Canceled;
            continue;
        }
        call.output = runAws(batch, call) catch |err| blk: {
            if (call.failure == null) call.failure = err;
            break :blk null;
        };
    }
}

fn runAws(batch: *Batch, call: *Call) ![]u8 {
    var argv: [24][]const u8 = undefined;
    const globals = [_][]const u8{ "--profile", batch.profile, "--region", call.region, "--no-cli-pager", "--cli-connect-timeout", "10", "--output", "json" };
    @memcpy(argv[0..globals.len], &globals);
    @memcpy(argv[globals.len .. globals.len + call.args.len], call.args);
    const result = try process.runCancelable(batch.gpa, batch.io, batch.aws, argv[0 .. globals.len + call.args.len], .{
        .timeout_ms = aws_process_timeout_ms,
        .cancel = batch.cancel,
    });
    defer batch.gpa.free(result.stderr);
    if (result.code != 0) {
        batch.gpa.free(result.stdout);
        call.failure = error.CommandFailed;
        call.message = awsError(batch.arena, result.stderr) catch "";
        return error.CommandFailed;
    }
    return result.stdout;
}

/// The AWS CLI's error line without its "aws: [ERROR]: " prefix.
fn awsError(a: std.mem.Allocator, stderr: []const u8) ![]const u8 {
    var chosen: []const u8 = "";
    var lines = std.mem.tokenizeAny(u8, stderr, "\r\n");
    while (lines.next()) |raw_line| {
        var line = std.mem.trim(u8, raw_line, " \t");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "aws: [ERROR]: ")) line = line["aws: [ERROR]: ".len..];
        chosen = line;
        if (std.mem.indexOf(u8, line, "error") != null or std.mem.indexOf(u8, line, "Error") != null) break;
    }
    return a.dupe(u8, chosen[0..@min(chosen.len, 200)]);
}

fn takeOutput(gpa: std.mem.Allocator, call: *Call) ?[]u8 {
    const output = call.output orelse return null;
    call.output = null;
    _ = gpa;
    return output;
}

fn recordCall(snapshot: *Snapshot, call: Call) void {
    const failure = call.failure orelse return;
    if (failure == error.Canceled) return;
    if (call.message.len > 0) recordText(snapshot, call.label, call.message) else recordIssue(snapshot, call.label, failure);
}

fn loadInventory(snapshot: *Snapshot, gpa: std.mem.Allocator, io: std.Io, aws: []const u8, profile: []const u8, region: []const u8, cancel: ?*const std.atomic.Value(bool)) void {
    const arena = snapshot.arena.allocator();
    const started = std.Io.Clock.awake.now(io);
    defer snapshot.load_ms = started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds();
    var inventory: model.Inventory = .{ .profile = profile, .region = region };
    defer snapshot.inventory = inventory;
    if (isCancelled(cancel)) return;

    // Independent describe calls, all at once.
    var first = [_]Call{
        .{ .label = "Caller identity", .args = &.{ "sts", "get-caller-identity" }, .region = region },
        .{ .label = "Load balancers", .args = &.{ "elbv2", "describe-load-balancers" }, .region = region },
        .{ .label = "Target groups", .args = &.{ "elbv2", "describe-target-groups" }, .region = region },
        .{ .label = "ACM certificates", .args = &.{ "acm", "list-certificates" }, .region = region },
        .{ .label = "VPCs", .args = &.{ "ec2", "describe-vpcs" }, .region = region },
        .{ .label = "Subnets", .args = &.{ "ec2", "describe-subnets" }, .region = region },
        .{ .label = "Security groups", .args = &.{ "ec2", "describe-security-groups" }, .region = region },
        .{ .label = "Regional WAF", .args = &.{ "wafv2", "list-web-acls", "--scope", "REGIONAL" }, .region = region },
        .{ .label = "CloudFront WAF", .args = &.{ "wafv2", "list-web-acls", "--scope", "CLOUDFRONT" }, .region = "us-east-1" },
        .{ .label = "Route 53", .args = &.{ "route53", "list-hosted-zones" }, .region = region },
    };
    var batch: Batch = .{ .gpa = gpa, .io = io, .arena = arena, .aws = aws, .profile = profile, .calls = &first, .cancel = cancel };
    runBatch(&batch);
    defer for (&first) |*call| if (call.output) |output| gpa.free(output);
    snapshot.calls += first.len;
    if (isCancelled(cancel)) return;

    if (first[0].output) |output| {
        inventory.identity = parser.callerIdentity(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Caller identity decode", err);
            break :blk null;
        };
    } else {
        setIssue(snapshot, if (first[0].message.len > 0) first[0].message else @errorName(first[0].failure orelse error.CommandFailed));
        return;
    }
    for (first[1..]) |call| recordCall(snapshot, call);
    if (first[1].output) |output| inventory.load_balancers = parser.loadBalancers(arena, output) catch |err| blk: {
        recordIssue(snapshot, "Load balancers decode", err);
        break :blk &.{};
    };
    if (first[2].output) |output| inventory.target_groups = parser.targetGroups(arena, output) catch |err| blk: {
        recordIssue(snapshot, "Target groups decode", err);
        break :blk &.{};
    };
    if (first[3].output) |output| inventory.certificates = parser.certificates(arena, output) catch |err| blk: {
        recordIssue(snapshot, "ACM certificates decode", err);
        break :blk &.{};
    };
    if (first[4].output) |output| inventory.vpcs = parser.vpcs(arena, output) catch |err| blk: {
        recordIssue(snapshot, "VPCs decode", err);
        break :blk &.{};
    };
    if (first[5].output) |output| inventory.subnets = parser.subnets(arena, output) catch |err| blk: {
        recordIssue(snapshot, "Subnets decode", err);
        break :blk &.{};
    };
    if (first[6].output) |output| inventory.security_groups = parser.securityGroups(arena, output) catch |err| blk: {
        recordIssue(snapshot, "Security groups decode", err);
        break :blk &.{};
    };
    var web_acls: std.ArrayList(model.WebAcl) = .empty;
    if (first[7].output) |output| {
        if (parser.webAclsForScope(arena, output, "REGIONAL")) |items| web_acls.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Regional WAF decode", err);
    }
    const regional_acls = web_acls.items.len;
    if (first[8].output) |output| {
        if (parser.webAclsForScope(arena, output, "CLOUDFRONT")) |items| web_acls.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "CloudFront WAF decode", err);
    }
    if (first[9].output) |output| inventory.hosted_zones = parser.hostedZones(arena, output) catch |err| blk: {
        recordIssue(snapshot, "Route 53 decode", err);
        break :blk &.{};
    };
    if (isCancelled(cancel)) {
        inventory.web_acls = web_acls.items;
        return;
    }

    // Follow-ups per load balancer, regional web ACL and hosted zone.
    var second: std.ArrayList(Call) = .empty;
    for (inventory.load_balancers) |item| second.append(arena, .{ .label = "Listeners", .args = argList(arena, &.{ "elbv2", "describe-listeners", "--load-balancer-arn", item.arn }), .region = region }) catch {};
    for (web_acls.items[0..regional_acls]) |item| second.append(arena, .{ .label = "WAF resources", .args = argList(arena, &.{ "wafv2", "list-resources-for-web-acl", "--web-acl-arn", item.arn, "--resource-type", "APPLICATION_LOAD_BALANCER" }), .region = region }) catch {};
    for (inventory.hosted_zones) |item| second.append(arena, .{ .label = "Route 53 records", .args = argList(arena, &.{ "route53", "list-resource-record-sets", "--hosted-zone-id", item.id, "--max-items", "500" }), .region = region }) catch {};
    batch = .{ .gpa = gpa, .io = io, .arena = arena, .aws = aws, .profile = profile, .calls = second.items, .cancel = cancel };
    runBatch(&batch);
    defer for (second.items) |*call| if (call.output) |output| gpa.free(output);
    snapshot.calls += second.items.len;

    var listeners: std.ArrayList(model.Listener) = .empty;
    var records: std.ArrayList(model.ResourceRecord) = .empty;
    var cursor: usize = 0;
    for (inventory.load_balancers) |_| {
        const call = second.items[cursor];
        cursor += 1;
        recordCall(snapshot, call);
        if (call.output) |output| if (parser.listeners(arena, output)) |items| listeners.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Listeners decode", err);
    }
    for (web_acls.items[0..regional_acls]) |*acl| {
        const call = second.items[cursor];
        cursor += 1;
        recordCall(snapshot, call);
        if (call.output) |output| acl.resource_arns = parser.webAclResourceArns(arena, output) catch &.{};
    }
    for (inventory.hosted_zones) |zone| {
        const call = second.items[cursor];
        cursor += 1;
        recordCall(snapshot, call);
        if (call.output) |output| if (parser.resourceRecords(arena, output, zone.id, zone.name)) |items| records.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Route 53 records decode", err);
    }
    inventory.listeners = listeners.items;
    inventory.web_acls = web_acls.items;
    inventory.records = records.items;
    if (isCancelled(cancel)) return;

    // Rules of HTTP(S) listeners and the health of every target group. Only ALB (HTTP/HTTPS)
    // target groups support anomaly detection.
    var third: std.ArrayList(Call) = .empty;
    var rule_listeners: usize = 0;
    for (inventory.listeners) |listener| if (isHttp(listener.protocol)) {
        third.append(arena, .{ .label = "Listener rules", .args = argList(arena, &.{ "elbv2", "describe-rules", "--listener-arn", listener.arn }), .region = region }) catch {};
        rule_listeners += 1;
    };
    for (inventory.target_groups) |group| {
        const args = if (isHttp(group.protocol) and !std.mem.eql(u8, group.target_type, "lambda"))
            argList(arena, &.{ "elbv2", "describe-target-health", "--target-group-arn", group.arn, "--include", "AnomalyDetection" })
        else
            argList(arena, &.{ "elbv2", "describe-target-health", "--target-group-arn", group.arn });
        third.append(arena, .{ .label = "Target health", .args = args, .region = region }) catch {};
    }
    batch = .{ .gpa = gpa, .io = io, .arena = arena, .aws = aws, .profile = profile, .calls = third.items, .cancel = cancel };
    runBatch(&batch);
    defer for (third.items) |*call| if (call.output) |output| gpa.free(output);
    snapshot.calls += third.items.len;

    var rules: std.ArrayList(model.ListenerRule) = .empty;
    for (third.items[0..rule_listeners]) |call| {
        recordCall(snapshot, call);
        if (call.output) |output| if (parser.listenerRules(arena, output)) |items| rules.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Listener rules decode", err);
    }
    var target_health: std.ArrayList(model.TargetHealth) = .empty;
    for (third.items[rule_listeners..], inventory.target_groups) |call, group| {
        recordCall(snapshot, call);
        if (call.output) |output| if (parser.targetHealthForTargetGroup(arena, output, group.arn)) |items| target_health.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Target health decode", err);
    }
    inventory.listener_rules = rules.items;
    inventory.target_health = target_health.items;
}

fn isHttp(protocol: []const u8) bool {
    return std.mem.eql(u8, protocol, "HTTP") or std.mem.eql(u8, protocol, "HTTPS");
}

fn argList(arena: std.mem.Allocator, args: []const []const u8) []const []const u8 {
    return arena.dupe([]const u8, args) catch &.{};
}

/// The region of an EKS API endpoint ("https://<id>.gr7.<region>.eks.amazonaws.com") or an EKS
/// cluster ARN ("arn:aws:eks:<region>:<account>:cluster/<name>"), else null.
pub fn eksRegion(server_or_arn: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, server_or_arn, "arn:aws")) {
        var fields = std.mem.splitScalar(u8, server_or_arn, ':');
        _ = fields.next();
        _ = fields.next();
        const service = fields.next() orelse return null;
        const region = fields.next() orelse return null;
        return if (std.mem.eql(u8, service, "eks") and region.len > 0) region else null;
    }
    var host = server_or_arn;
    if (std.mem.indexOf(u8, host, "://")) |at| host = host[at + 3 ..];
    if (std.mem.indexOfAny(u8, host, ":/")) |at| host = host[0..at];
    const marker = ".eks.amazonaws.com";
    const at = std.mem.indexOf(u8, host, marker) orelse return null;
    const rest = host[at + marker.len ..];
    if (rest.len != 0 and !std.mem.eql(u8, rest, ".cn")) return null;
    const before = host[0..at];
    const dot = std.mem.lastIndexOfScalar(u8, before, '.') orelse return null;
    const region = before[dot + 1 ..];
    return if (region.len > 0) region else null;
}

/// The region of a kubeconfig context when it is an EKS cluster, else null.
pub fn regionForContext(context: kube_model.Context) ?[]const u8 {
    return eksRegion(context.server) orelse eksRegion(context.cluster);
}

/// When no region is configured: AWS_REGION / AWS_DEFAULT_REGION, else the region of the current
/// Kubernetes context if it is EKS.
fn fallbackRegion(snapshot: *Snapshot, gpa: std.mem.Allocator, io: std.Io) []const u8 {
    const arena = snapshot.arena.allocator();
    if (process.environmentValue("AWS_REGION") orelse process.environmentValue("AWS_DEFAULT_REGION")) |value| return arena.dupe(u8, value) catch "";
    const kubectl = process.locate(io, .kubectl) orelse return "";
    var result = process.runCancelable(gpa, io, kubectl.path(), &.{ "config", "view", "-o", "json" }, .{ .timeout_ms = 15_000 }) catch return "";
    defer result.deinit(gpa);
    if (result.code != 0) return "";
    const contexts = kube_parser.contexts(arena, result.stdout) catch return "";
    for (contexts) |context| if (context.current) return regionForContext(context) orelse "";
    return "";
}

fn run(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) ![]u8 {
    const result = try process.runCancelable(gpa, io, executable, args, .{ .timeout_ms = 30_000 });
    defer gpa.free(result.stderr);
    if (result.code != 0) {
        gpa.free(result.stdout);
        return error.CommandFailed;
    }
    return result.stdout;
}

fn chooseProfile(profiles: []const model.Profile) []const u8 {
    for (profiles) |profile| if (std.mem.eql(u8, profile.name, "default")) return profile.name;
    return profiles[0].name;
}

fn isCancelled(cancel: ?*const std.atomic.Value(bool)) bool {
    return if (cancel) |flag| flag.load(.acquire) else false;
}

fn recordIssue(snapshot: *Snapshot, label: []const u8, err: anyerror) void {
    recordText(snapshot, label, @errorName(err));
}

fn recordText(snapshot: *Snapshot, label: []const u8, text: []const u8) void {
    const allocator = snapshot.arena.allocator();
    const message = std.fmt.allocPrint(allocator, "{s}: {s}", .{ label, text }) catch return;
    snapshot.resource_issues.append(allocator, message) catch {};
}

fn setIssue(snapshot: *Snapshot, text: []const u8) void {
    snapshot.issue_len = @min(text.len, snapshot.issue.len);
    @memcpy(snapshot.issue[0..snapshot.issue_len], text[0..snapshot.issue_len]);
}

test "cancelled inventory returns before invoking tools" {
    const cancel: std.atomic.Value(bool) = .init(true);
    var snapshot = loadCancelable(std.testing.allocator, std.testing.io, &cancel);
    defer snapshot.deinit();
    try std.testing.expect(!snapshot.aws_found);
}

test "default profile is preferred" {
    const profiles = [_]model.Profile{ .{ .name = "production" }, .{ .name = "default" } };
    try std.testing.expectEqualStrings("default", chooseProfile(&profiles));
}

test "EKS regions come from endpoints and cluster ARNs" {
    try std.testing.expectEqualStrings("ap-south-1", eksRegion("https://70F3B407783EA5153AFCBDBBC25E062B.gr7.ap-south-1.eks.amazonaws.com").?);
    try std.testing.expectEqualStrings("us-east-1", eksRegion("https://ABC.sk1.us-east-1.eks.amazonaws.com:443/").?);
    try std.testing.expectEqualStrings("cn-north-1", eksRegion("https://ABC.yl4.cn-north-1.eks.amazonaws.com.cn").?);
    try std.testing.expectEqualStrings("eu-west-1", eksRegion("arn:aws:eks:eu-west-1:123456789012:cluster/prod").?);
    try std.testing.expect(eksRegion("https://teleport.example.com:3026") == null);
    try std.testing.expect(eksRegion("arn:aws:iam::123456789012:role/x") == null);
    try std.testing.expectEqualStrings("ap-south-1", regionForContext(.{ .name = "bse", .cluster = "arn:aws:eks:ap-south-1:1:cluster/a", .user = "u", .namespace = "default", .server = "https://teleport.example.com:3026", .current = true }).?);
}

test "AWS error lines drop the CLI prefix" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(
        "An error occurred (InvalidClientTokenId) when calling the GetCallerIdentity operation: The security token included in the request is invalid.",
        try awsError(arena.allocator(), "\naws: [ERROR]: An error occurred (InvalidClientTokenId) when calling the GetCallerIdentity operation: The security token included in the request is invalid.\n"),
    );
}
