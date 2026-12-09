const std = @import("std");
const process = @import("process.zig");
const parser = @import("aws_parser.zig");
const model = @import("aws_model.zig");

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
        setIssue(&snapshot, "AWS CLI was not found in standard macOS locations");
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
        setIssue(&snapshot, "AWS CLI was not found in standard macOS locations");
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
    if (snapshot.selected_profile.len == 0 or snapshot.region.len == 0) {
        setIssue(&snapshot, "AWS profile and region are required");
        return snapshot;
    }
    loadInventory(&snapshot, gpa, io, aws, snapshot.selected_profile, snapshot.region, cancel);
    return snapshot;
}

fn loadInventory(snapshot: *Snapshot, gpa: std.mem.Allocator, io: std.Io, aws: []const u8, profile: []const u8, region: []const u8, cancel: ?*const std.atomic.Value(bool)) void {
    const arena = snapshot.arena.allocator();
    var inventory: model.Inventory = .{ .profile = profile, .region = region };
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }

    if (runAws(gpa, io, aws, profile, region, &.{ "sts", "get-caller-identity", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.identity = parser.callerIdentity(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Caller identity decode", err);
            break :blk null;
        };
    } else |err| {
        setIssue(snapshot, @errorName(err));
        snapshot.inventory = inventory;
        return;
    }
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }

    if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-load-balancers", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.load_balancers = parser.loadBalancers(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Load balancers decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "Load balancers", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-target-groups", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.target_groups = parser.targetGroups(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Target groups decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "Target groups", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "acm", "list-certificates", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.certificates = parser.certificates(arena, output) catch |err| blk: {
            recordIssue(snapshot, "ACM certificates decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "ACM certificates", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "ec2", "describe-vpcs", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.vpcs = parser.vpcs(arena, output) catch |err| blk: {
            recordIssue(snapshot, "VPCs decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "VPCs", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "ec2", "describe-subnets", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.subnets = parser.subnets(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Subnets decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "Subnets", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "ec2", "describe-security-groups", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.security_groups = parser.securityGroups(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Security groups decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "Security groups", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    var web_acls: std.ArrayList(model.WebAcl) = .empty;
    if (runAws(gpa, io, aws, profile, region, &.{ "wafv2", "list-web-acls", "--scope", "REGIONAL", "--output", "json" })) |output| {
        defer gpa.free(output);
        if (parser.webAclsForScope(arena, output, "REGIONAL")) |items| web_acls.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Regional WAF decode", err);
    } else |err| recordIssue(snapshot, "Regional WAF", err);
    if (isCancelled(cancel)) {
        inventory.web_acls = web_acls.toOwnedSlice(arena) catch &.{};
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, "us-east-1", &.{ "wafv2", "list-web-acls", "--scope", "CLOUDFRONT", "--output", "json" })) |output| {
        defer gpa.free(output);
        if (parser.webAclsForScope(arena, output, "CLOUDFRONT")) |items| web_acls.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "CloudFront WAF decode", err);
    } else |err| recordIssue(snapshot, "CloudFront WAF", err);
    inventory.web_acls = web_acls.toOwnedSlice(arena) catch &.{};
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }
    if (runAws(gpa, io, aws, profile, region, &.{ "route53", "list-hosted-zones", "--output", "json" })) |output| {
        defer gpa.free(output);
        inventory.hosted_zones = parser.hostedZones(arena, output) catch |err| blk: {
            recordIssue(snapshot, "Route 53 decode", err);
            break :blk &.{};
        };
    } else |err| recordIssue(snapshot, "Route 53", err);
    if (isCancelled(cancel)) {
        snapshot.inventory = inventory;
        return;
    }

    var listeners: std.ArrayList(model.Listener) = .empty;
    for (inventory.load_balancers) |load_balancer| {
        if (isCancelled(cancel)) break;
        if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-listeners", "--load-balancer-arn", load_balancer.arn, "--output", "json" })) |output| {
            defer gpa.free(output);
            if (parser.listeners(arena, output)) |items| listeners.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Listeners decode", err);
        } else |err| recordIssue(snapshot, "Listeners", err);
    }
    inventory.listeners = listeners.toOwnedSlice(arena) catch &.{};

    var rules: std.ArrayList(model.ListenerRule) = .empty;
    for (inventory.listeners) |listener| {
        if (isCancelled(cancel)) break;
        if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-rules", "--listener-arn", listener.arn, "--output", "json" })) |output| {
            defer gpa.free(output);
            if (parser.listenerRules(arena, output)) |items| rules.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Listener rules decode", err);
        } else |err| recordIssue(snapshot, "Listener rules", err);
    }
    inventory.listener_rules = rules.toOwnedSlice(arena) catch &.{};

    var target_health: std.ArrayList(model.TargetHealth) = .empty;
    for (inventory.target_groups) |target_group| {
        if (isCancelled(cancel)) break;
        if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-target-health", "--target-group-arn", target_group.arn, "--include", "AnomalyDetection", "--output", "json" })) |output| {
            defer gpa.free(output);
            if (parser.targetHealthForTargetGroup(arena, output, target_group.arn)) |items| target_health.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Target health decode", err);
        } else |_| {
            // Older AWS CLI/API versions do not accept --include.
            if (runAws(gpa, io, aws, profile, region, &.{ "elbv2", "describe-target-health", "--target-group-arn", target_group.arn, "--output", "json" })) |fallback| {
                defer gpa.free(fallback);
                if (parser.targetHealthForTargetGroup(arena, fallback, target_group.arn)) |items| target_health.appendSlice(arena, items) catch {} else |err| recordIssue(snapshot, "Target health decode", err);
            } else |err| recordIssue(snapshot, "Target health", err);
        }
    }
    inventory.target_health = target_health.toOwnedSlice(arena) catch &.{};
    snapshot.inventory = inventory;
}

fn runAws(gpa: std.mem.Allocator, io: std.Io, aws: []const u8, profile: []const u8, region: []const u8, args: []const []const u8) ![]u8 {
    const argv = try gpa.alloc([]const u8, args.len + 5);
    defer gpa.free(argv);
    argv[0] = "--profile";
    argv[1] = profile;
    argv[2] = "--region";
    argv[3] = region;
    argv[4] = "--no-cli-pager";
    @memcpy(argv[5..], args);
    return run(gpa, io, aws, argv);
}

fn run(gpa: std.mem.Allocator, io: std.Io, executable: []const u8, args: []const []const u8) ![]u8 {
    const result = try process.run(gpa, io, executable, args);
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
    const allocator = snapshot.arena.allocator();
    const message = std.fmt.allocPrint(allocator, "{s}: {s}", .{ label, @errorName(err) }) catch return;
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
