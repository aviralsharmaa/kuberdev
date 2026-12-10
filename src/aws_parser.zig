const std = @import("std");
pub const model = @import("aws_model.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// Parse AWS CLI profile output. Blank lines are ignored and every returned
/// name is owned by `allocator`.
pub fn profiles(allocator: Allocator, input: []const u8) ![]model.Profile {
    var result: std.ArrayList(model.Profile) = .empty;
    var lines = std.mem.tokenizeScalar(u8, input, '\n');
    while (lines.next()) |line| {
        const name = std.mem.trim(u8, line, " \t\r");
        if (name.len == 0) continue;
        try result.append(allocator, .{ .name = try allocator.dupe(u8, name) });
    }
    std.mem.sort(model.Profile, result.items, {}, struct {
        fn lessThan(_: void, left: model.Profile, right: model.Profile) bool {
            if (std.mem.eql(u8, left.name, "default")) return !std.mem.eql(u8, right.name, "default");
            if (std.mem.eql(u8, right.name, "default")) return false;
            return std.ascii.orderIgnoreCase(left.name, right.name) == .lt;
        }
    }.lessThan);
    return result.toOwnedSlice(allocator);
}

/// Parse `aws configure get region` output without retaining the command's
/// output buffer. Empty output has no configured region.
pub fn regionText(allocator: Allocator, input: []const u8) !?[]const u8 {
    const text = std.mem.trim(u8, input, " \t\r\n");
    if (text.len == 0) return null;
    return try allocator.dupe(u8, text);
}

pub fn callerIdentity(allocator: Allocator, input: []const u8) !model.CallerIdentity {
    const root = try parse(allocator, input);
    return .{
        .user_id = stringAt(root, &.{"UserId"}) orelse return error.MissingUserId,
        .account_id = stringAt(root, &.{"Account"}) orelse return error.MissingAccountId,
        .arn = stringAt(root, &.{"Arn"}) orelse return error.MissingArn,
    };
}

pub fn loadBalancers(allocator: Allocator, input: []const u8) ![]model.LoadBalancer {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"LoadBalancers"}) orelse &.{};
    var result: std.ArrayList(model.LoadBalancer) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"LoadBalancerArn"}) orelse continue;
        try result.append(allocator, .{
            .arn = arn,
            .name = stringAt(item, &.{"LoadBalancerName"}) orelse "",
            .dns_name = stringAt(item, &.{"DNSName"}) orelse "",
            .canonical_hosted_zone_id = stringAt(item, &.{"CanonicalHostedZoneId"}) orelse "",
            .created_at = stringAt(item, &.{"CreatedTime"}) orelse "",
            .scheme = stringAt(item, &.{"Scheme"}) orelse "",
            .load_balancer_type = stringAt(item, &.{"Type"}) orelse "",
            .state = stringAt(item, &.{ "State", "Code" }) orelse "",
            .state_reason = stringAt(item, &.{ "State", "Reason" }) orelse "",
            .vpc_id = stringAt(item, &.{"VpcId"}) orelse "",
            .ip_address_type = stringAt(item, &.{"IpAddressType"}) orelse "",
            .customer_owned_ipv4_pool = stringAt(item, &.{"CustomerOwnedIpv4Pool"}) orelse "",
            .enforce_security_group_inbound_rules_on_private_link_traffic = stringAt(item, &.{"EnforceSecurityGroupInboundRulesOnPrivateLinkTraffic"}) orelse "",
            .enable_prefix_for_ipv6_source_nat = stringAt(item, &.{"EnablePrefixForIpv6SourceNat"}) orelse "",
            .ipv4_ipam_pool_id = stringAt(item, &.{ "IpamPools", "Ipv4IpamPoolId" }) orelse "",
            .availability_zones = try availabilityZonesAt(allocator, item),
            .security_group_ids = try stringArrayAt(allocator, item, &.{"SecurityGroups"}),
            .tags = try tagsAt(allocator, item, &.{"Tags"}),
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn listeners(allocator: Allocator, input: []const u8) ![]model.Listener {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"Listeners"}) orelse &.{};
    var result: std.ArrayList(model.Listener) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"ListenerArn"}) orelse continue;
        try result.append(allocator, .{
            .arn = arn,
            .load_balancer_arn = stringAt(item, &.{"LoadBalancerArn"}) orelse "",
            .port = u16At(item, &.{"Port"}),
            .protocol = stringAt(item, &.{"Protocol"}) orelse "",
            .ssl_policy = stringAt(item, &.{"SslPolicy"}) orelse "",
            .certificates = try listenerCertificatesAt(allocator, item),
            .default_actions = try actionsAt(allocator, item, &.{"DefaultActions"}),
            .alpn_policy = try stringArrayAt(allocator, item, &.{"AlpnPolicy"}),
            .mutual_authentication_mode = stringAt(item, &.{ "MutualAuthentication", "Mode" }) orelse "",
            .trust_store_arn = stringAt(item, &.{ "MutualAuthentication", "TrustStoreArn" }) orelse "",
            .ignore_client_certificate_expiry = boolAt(item, &.{ "MutualAuthentication", "IgnoreClientCertificateExpiry" }) orelse false,
            .trust_store_association_status = stringAt(item, &.{ "MutualAuthentication", "TrustStoreAssociationStatus" }) orelse "",
            .advertise_trust_store_ca_names = stringAt(item, &.{ "MutualAuthentication", "AdvertiseTrustStoreCaNames" }) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn listenerRules(allocator: Allocator, input: []const u8) ![]model.ListenerRule {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"Rules"}) orelse &.{};
    var result: std.ArrayList(model.ListenerRule) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"RuleArn"}) orelse continue;
        try result.append(allocator, .{
            .arn = arn,
            .priority = stringAt(item, &.{"Priority"}) orelse "",
            .is_default = boolAt(item, &.{"IsDefault"}) orelse false,
            .conditions = try conditionsAt(allocator, item),
            .actions = try actionsAt(allocator, item, &.{"Actions"}),
            .transforms = try transformsAt(allocator, item),
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn targetGroups(allocator: Allocator, input: []const u8) ![]model.TargetGroup {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"TargetGroups"}) orelse &.{};
    var result: std.ArrayList(model.TargetGroup) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"TargetGroupArn"}) orelse continue;
        try result.append(allocator, .{
            .arn = arn,
            .name = stringAt(item, &.{"TargetGroupName"}) orelse "",
            .protocol = stringAt(item, &.{"Protocol"}) orelse "",
            .protocol_version = stringAt(item, &.{"ProtocolVersion"}) orelse "",
            .port = u16At(item, &.{"Port"}),
            .target_type = stringAt(item, &.{"TargetType"}) orelse "",
            .vpc_id = stringAt(item, &.{"VpcId"}) orelse "",
            .ip_address_type = stringAt(item, &.{"IpAddressType"}) orelse "",
            .health_check_enabled = boolAt(item, &.{"HealthCheckEnabled"}) orelse false,
            .health_check_protocol = stringAt(item, &.{"HealthCheckProtocol"}) orelse "",
            .health_check_port = stringAt(item, &.{"HealthCheckPort"}) orelse "",
            .health_check_path = stringAt(item, &.{"HealthCheckPath"}) orelse "",
            .health_check_interval_seconds = u32At(item, &.{"HealthCheckIntervalSeconds"}),
            .health_check_timeout_seconds = u32At(item, &.{"HealthCheckTimeoutSeconds"}),
            .healthy_threshold_count = u32At(item, &.{"HealthyThresholdCount"}),
            .unhealthy_threshold_count = u32At(item, &.{"UnhealthyThresholdCount"}),
            .matcher_http_code = stringAt(item, &.{ "Matcher", "HttpCode" }) orelse "",
            .matcher_grpc_code = stringAt(item, &.{ "Matcher", "GrpcCode" }) orelse "",
            .load_balancer_arns = try stringArrayAt(allocator, item, &.{"LoadBalancerArns"}),
            .tags = try tagsAt(allocator, item, &.{"Tags"}),
        });
    }
    return result.toOwnedSlice(allocator);
}

/// Parse target health when no target-group context is available in the
/// payload. AWS normally omits that context; use targetHealthForTargetGroup
/// when parsing a describe-target-health response for a known group.
pub fn targetHealth(allocator: Allocator, input: []const u8) ![]model.TargetHealth {
    return targetHealthForTargetGroup(allocator, input, "");
}

pub fn targetHealthForTargetGroup(allocator: Allocator, input: []const u8, target_group_arn: []const u8) ![]model.TargetHealth {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"TargetHealthDescriptions"}) orelse &.{};
    const payload_arn = stringAt(root, &.{"TargetGroupArn"}) orelse target_group_arn;
    var result: std.ArrayList(model.TargetHealth) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const target_id = stringAt(item, &.{ "Target", "Id" }) orelse continue;
        try result.append(allocator, .{
            .target_group_arn = payload_arn,
            .target_id = target_id,
            .target_port = u16At(item, &.{ "Target", "Port" }),
            .availability_zone = stringAt(item, &.{ "Target", "AvailabilityZone" }) orelse "",
            .health_check_port = stringAt(item, &.{"HealthCheckPort"}) orelse "",
            .state = stringAt(item, &.{ "TargetHealth", "State" }) orelse "",
            .reason = stringAt(item, &.{ "TargetHealth", "Reason" }) orelse "",
            .description = stringAt(item, &.{ "TargetHealth", "Description" }) orelse "",
            .anomaly_result = stringAt(item, &.{ "AnomalyDetection", "Result" }) orelse "",
            .anomaly_mitigation_in_effect = stringAt(item, &.{ "AnomalyDetection", "MitigationInEffect" }) orelse "",
            .administrative_override_state = stringAt(item, &.{ "AdministrativeOverride", "State" }) orelse "",
            .administrative_override_reason = stringAt(item, &.{ "AdministrativeOverride", "Reason" }) orelse "",
            .administrative_override_description = stringAt(item, &.{ "AdministrativeOverride", "Description" }) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn certificates(allocator: Allocator, input: []const u8) ![]model.CertificateSummary {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"CertificateSummaryList"}) orelse &.{};
    var result: std.ArrayList(model.CertificateSummary) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"CertificateArn"}) orelse continue;
        try result.append(allocator, .{
            .arn = arn,
            .domain_name = stringAt(item, &.{"DomainName"}) orelse "",
            .subject_alternative_names = try stringArrayAt(allocator, item, &.{"SubjectAlternativeNameSummaries"}),
            .has_additional_subject_alternative_names = boolAt(item, &.{"HasAdditionalSubjectAlternativeNames"}) orelse false,
            .status = stringAt(item, &.{"Status"}) orelse "",
            .certificate_type = stringAt(item, &.{"Type"}) orelse "",
            .key_algorithm = stringAt(item, &.{"KeyAlgorithm"}) orelse "",
            .key_usages = try keyUsagesAt(allocator, item),
            .extended_key_usages = try extendedKeyUsagesAt(allocator, item),
            .exported = boolAt(item, &.{"Exported"}) orelse false,
            .in_use = boolAt(item, &.{"InUse"}) orelse false,
            .renewal_eligibility = stringAt(item, &.{"RenewalEligibility"}) orelse "",
            .not_before = stringAt(item, &.{"NotBefore"}) orelse "",
            .not_after = stringAt(item, &.{"NotAfter"}) orelse "",
            .created_at = stringAt(item, &.{"CreatedAt"}) orelse "",
            .issued_at = stringAt(item, &.{"IssuedAt"}) orelse "",
            .imported_at = stringAt(item, &.{"ImportedAt"}) orelse "",
            .revoked_at = stringAt(item, &.{"RevokedAt"}) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn vpcs(allocator: Allocator, input: []const u8) ![]model.Vpc {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"Vpcs"}) orelse &.{};
    var result: std.ArrayList(model.Vpc) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const id = stringAt(item, &.{"VpcId"}) orelse continue;
        const tags = try tagsAt(allocator, item, &.{"Tags"});
        const name_tag = tagValue(tags, "Name") orelse "";
        try result.append(allocator, .{
            .id = id,
            .name = if (name_tag.len > 0) name_tag else id,
            .name_tag = name_tag,
            .owner_id = stringAt(item, &.{"OwnerId"}) orelse "",
            .cidr_block = stringAt(item, &.{"CidrBlock"}) orelse "",
            .state = stringAt(item, &.{"State"}) orelse "",
            .is_default = boolAt(item, &.{"IsDefault"}) orelse false,
            .dhcp_options_id = stringAt(item, &.{"DhcpOptionsId"}) orelse "",
            .instance_tenancy = stringAt(item, &.{ "InstanceTenancy", "Default" }) orelse "",
            .cidr_block_associations = try cidrAssociationsAt(allocator, item, &.{"CidrBlockAssociationSet"}),
            .ipv6_cidr_block_associations = try ipv6AssociationsAt(allocator, item, &.{"Ipv6CidrBlockAssociationSet"}),
            .tags = tags,
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn subnets(allocator: Allocator, input: []const u8) ![]model.Subnet {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"Subnets"}) orelse &.{};
    var result: std.ArrayList(model.Subnet) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const id = stringAt(item, &.{"SubnetId"}) orelse continue;
        const tags = try tagsAt(allocator, item, &.{"Tags"});
        const name_tag = tagValue(tags, "Name") orelse "";
        try result.append(allocator, .{
            .id = id,
            .name = if (name_tag.len > 0) name_tag else id,
            .name_tag = name_tag,
            .vpc_id = stringAt(item, &.{"VpcId"}) orelse "",
            .owner_id = stringAt(item, &.{"OwnerId"}) orelse "",
            .cidr_block = stringAt(item, &.{"CidrBlock"}) orelse "",
            .availability_zone = stringAt(item, &.{"AvailabilityZone"}) orelse "",
            .availability_zone_id = stringAt(item, &.{"AvailabilityZoneId"}) orelse "",
            .available_ip_address_count = u64At(item, &.{"AvailableIpAddressCount"}) orelse 0,
            .map_public_ip_on_launch = boolAt(item, &.{"MapPublicIpOnLaunch"}) orelse false,
            .assign_ipv6_address_on_creation = boolAt(item, &.{"AssignIpv6AddressOnCreation"}) orelse false,
            .default_for_availability_zone = boolAt(item, &.{"DefaultForAz"}) orelse false,
            .state = stringAt(item, &.{"State"}) orelse "",
            .outpost_arn = stringAt(item, &.{"OutpostArn"}) orelse "",
            .hostname_type = stringAt(item, &.{ "PrivateDnsNameOptionsOnLaunch", "HostnameType" }) orelse "",
            .enable_resource_name_dns_a_record = boolAt(item, &.{ "PrivateDnsNameOptionsOnLaunch", "EnableResourceNameDnsARecord" }) orelse false,
            .enable_resource_name_dns_aaaa_record = boolAt(item, &.{ "PrivateDnsNameOptionsOnLaunch", "EnableResourceNameDnsAAAARecord" }) orelse false,
            .enable_dns64 = boolAt(item, &.{"EnableDns64"}) orelse false,
            .ipv6_native = boolAt(item, &.{"Ipv6Native"}) orelse false,
            .ipv6_cidr_block_associations = try ipv6AssociationsAt(allocator, item, &.{"Ipv6CidrBlockAssociationSet"}),
            .tags = tags,
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn securityGroups(allocator: Allocator, input: []const u8) ![]model.SecurityGroup {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"SecurityGroups"}) orelse &.{};
    var result: std.ArrayList(model.SecurityGroup) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const id = stringAt(item, &.{"GroupId"}) orelse continue;
        const group_name = stringAt(item, &.{"GroupName"}) orelse "";
        const tags = try tagsAt(allocator, item, &.{"Tags"});
        const name_tag = tagValue(tags, "Name") orelse "";
        try result.append(allocator, .{
            .id = id,
            .name = if (name_tag.len > 0) name_tag else group_name,
            .name_tag = name_tag,
            .group_name = group_name,
            .description = stringAt(item, &.{"Description"}) orelse "",
            .vpc_id = stringAt(item, &.{"VpcId"}) orelse "",
            .owner_id = stringAt(item, &.{"OwnerId"}) orelse "",
            .inbound_rule_count = if (arrayAt(item, &.{"IpPermissions"})) |rules| rules.len else 0,
            .outbound_rule_count = if (arrayAt(item, &.{"IpPermissionsEgress"})) |rules| rules.len else 0,
            .tags = tags,
        });
    }
    return result.toOwnedSlice(allocator);
}

pub fn webAcls(allocator: Allocator, input: []const u8) ![]model.WebAcl {
    return webAclsForScope(allocator, input, "");
}

/// `scope` should be the same REGIONAL or CLOUDFRONT value used for the WAFv2
/// command because list-web-acls does not echo it in its response.
pub fn webAclsForScope(allocator: Allocator, input: []const u8, scope: []const u8) ![]model.WebAcl {
    const root = try parse(allocator, input);
    const payload_scope = stringAt(root, &.{"Scope"}) orelse scope;
    var result: std.ArrayList(model.WebAcl) = .empty;
    if (arrayAt(root, &.{"WebACLs"})) |source| {
        for (source) |item| if (isObject(item)) {
            if (stringAt(item, &.{"Id"}) == null and stringAt(item, &.{"ARN"}) == null) continue;
            try result.append(allocator, try webAclFromValue(allocator, item, payload_scope));
        };
    } else if (valueAt(root, &.{"WebACL"})) |item| {
        if (isObject(item)) try result.append(allocator, try webAclFromValue(allocator, item, payload_scope));
    }
    return result.toOwnedSlice(allocator);
}

pub fn hostedZones(allocator: Allocator, input: []const u8) ![]model.HostedZone {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"HostedZones"}) orelse &.{};
    var result: std.ArrayList(model.HostedZone) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const id = stringAt(item, &.{"Id"}) orelse continue;
        try result.append(allocator, .{
            .id = id,
            .name = stringAt(item, &.{"Name"}) orelse "",
            .caller_reference = stringAt(item, &.{"CallerReference"}) orelse "",
            .comment = stringAt(item, &.{ "Config", "Comment" }) orelse "",
            .private_zone = boolAt(item, &.{ "Config", "PrivateZone" }) orelse false,
            .record_count = u64At(item, &.{"ResourceRecordSetCount"}) orelse 0,
            .linked_service_principal = stringAt(item, &.{ "LinkedService", "ServicePrincipal" }) orelse "",
            .linked_service_description = stringAt(item, &.{ "LinkedService", "Description" }) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

/// Alias A/AAAA and CNAME records of one hosted zone (`route53 list-resource-record-sets`):
/// the evidence that a hostname points at a load balancer. Names and targets lose their
/// trailing dot and Route 53's octal escapes ("\\052" is "*").
pub fn resourceRecords(allocator: Allocator, input: []const u8, zone_id: []const u8, zone_name: []const u8) ![]model.ResourceRecord {
    const root = try parse(allocator, input);
    const source = arrayAt(root, &.{"ResourceRecordSets"}) orelse &.{};
    const clean_zone = try dnsName(allocator, zone_name);
    var result: std.ArrayList(model.ResourceRecord) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const name = stringAt(item, &.{"Name"}) orelse continue;
        const record_type = stringAt(item, &.{"Type"}) orelse continue;
        const is_address = std.mem.eql(u8, record_type, "A") or std.mem.eql(u8, record_type, "AAAA");
        if (is_address) {
            const target = stringAt(item, &.{ "AliasTarget", "DNSName" }) orelse continue;
            try result.append(allocator, .{ .zone_id = zone_id, .zone_name = clean_zone, .name = try dnsName(allocator, name), .record_type = record_type, .target = try dnsName(allocator, target), .alias = true });
        } else if (std.mem.eql(u8, record_type, "CNAME")) {
            const alias_target = stringAt(item, &.{ "AliasTarget", "DNSName" });
            const values = arrayAt(item, &.{"ResourceRecords"}) orelse &.{};
            const target = alias_target orelse (if (values.len > 0) stringAt(values[0], &.{"Value"}) else null) orelse continue;
            try result.append(allocator, .{ .zone_id = zone_id, .zone_name = clean_zone, .name = try dnsName(allocator, name), .record_type = record_type, .target = try dnsName(allocator, target), .alias = alias_target != null });
        }
    }
    return result.toOwnedSlice(allocator);
}

/// A DNS name without its trailing dot, with Route 53 "\\ddd" octal escapes decoded.
pub fn dnsName(allocator: Allocator, raw: []const u8) ![]const u8 {
    const trimmed = if (std.mem.endsWith(u8, raw, ".")) raw[0 .. raw.len - 1] else raw;
    if (std.mem.indexOfScalar(u8, trimmed, '\\') == null) return trimmed;
    var out: std.ArrayList(u8) = try .initCapacity(allocator, trimmed.len);
    var i: usize = 0;
    while (i < trimmed.len) : (i += 1) {
        if (trimmed[i] == '\\' and i + 4 <= trimmed.len) {
            if (std.fmt.parseInt(u8, trimmed[i + 1 .. i + 4], 8)) |byte| {
                out.appendAssumeCapacity(byte);
                i += 3;
                continue;
            } else |_| {}
        }
        out.appendAssumeCapacity(trimmed[i]);
    }
    return out.items;
}

/// Load balancer ARNs a regional web ACL protects (`wafv2 list-resources-for-web-acl`).
pub fn webAclResourceArns(allocator: Allocator, input: []const u8) ![]const []const u8 {
    const root = try parse(allocator, input);
    return stringArrayAt(allocator, root, &.{"ResourceArns"});
}

pub const parseProfiles = profiles;
pub const parseRegionText = regionText;
pub const acmCertificates = certificates;
pub const wafWebAcls = webAcls;
pub const route53HostedZones = hostedZones;

fn parse(allocator: Allocator, input: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, allocator, input, .{ .allocate = .alloc_always });
}

fn valueAt(root: Value, keys: []const []const u8) ?Value {
    var current = root;
    for (keys) |key| current = switch (current) {
        .object => |object| object.get(key) orelse return null,
        else => return null,
    };
    return current;
}

fn stringAt(root: Value, keys: []const []const u8) ?[]const u8 {
    const value = valueAt(root, keys) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

fn arrayAt(root: Value, keys: []const []const u8) ?[]const Value {
    const value = valueAt(root, keys) orelse return null;
    return switch (value) {
        .array => |array| array.items,
        else => null,
    };
}

fn boolAt(root: Value, keys: []const []const u8) ?bool {
    const value = valueAt(root, keys) orelse return null;
    return switch (value) {
        .bool => |flag| flag,
        else => null,
    };
}

fn i64At(root: Value, keys: []const []const u8) ?i64 {
    const value = valueAt(root, keys) orelse return null;
    return switch (value) {
        .integer => |number| number,
        .number_string => |number| std.fmt.parseInt(i64, number, 10) catch null,
        else => null,
    };
}

fn u64At(root: Value, keys: []const []const u8) ?u64 {
    const number = i64At(root, keys) orelse return null;
    if (number < 0) return null;
    return @intCast(number);
}

fn u32At(root: Value, keys: []const []const u8) ?u32 {
    const number = u64At(root, keys) orelse return null;
    if (number > std.math.maxInt(u32)) return null;
    return @intCast(number);
}

fn u16At(root: Value, keys: []const []const u8) ?u16 {
    const number = u64At(root, keys) orelse return null;
    if (number > std.math.maxInt(u16)) return null;
    return @intCast(number);
}

fn isObject(value: Value) bool {
    return switch (value) {
        .object => true,
        else => false,
    };
}

fn objectAt(root: Value, keys: []const []const u8) bool {
    const value = valueAt(root, keys) orelse return false;
    return isObject(value);
}

fn stringArrayAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const []const u8 {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList([]const u8) = .empty;
    for (source) |item| switch (item) {
        .string => |text| try result.append(allocator, text),
        else => {},
    };
    return result.toOwnedSlice(allocator);
}

fn keyValuesAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.KeyValue {
    const value = valueAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.KeyValue) = .empty;
    switch (value) {
        .object => |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| switch (entry.value_ptr.*) {
                .string => |text| try result.append(allocator, .{ .key = entry.key_ptr.*, .value = text }),
                else => {},
            };
        },
        else => {},
    }
    return result.toOwnedSlice(allocator);
}

fn tagsAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.Tag {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.Tag) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const key = stringAt(item, &.{"Key"}) orelse continue;
        try result.append(allocator, .{ .key = key, .value = stringAt(item, &.{"Value"}) orelse "" });
    }
    return result.toOwnedSlice(allocator);
}

fn tagValue(tags: []const model.Tag, key: []const u8) ?[]const u8 {
    for (tags) |tag| if (std.mem.eql(u8, tag.key, key)) return tag.value;
    return null;
}

fn availabilityZonesAt(allocator: Allocator, root: Value) ![]const model.AvailabilityZone {
    const source = arrayAt(root, &.{"AvailabilityZones"}) orelse return &.{};
    var result: std.ArrayList(model.AvailabilityZone) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        var addresses: std.ArrayList(model.LoadBalancerAddress) = .empty;
        if (arrayAt(item, &.{"LoadBalancerAddresses"})) |source_addresses| for (source_addresses) |address| {
            if (!isObject(address)) continue;
            try addresses.append(allocator, .{
                .ip_address = stringAt(address, &.{"IpAddress"}) orelse "",
                .allocation_id = stringAt(address, &.{"AllocationId"}) orelse "",
                .private_ipv4_address = stringAt(address, &.{"PrivateIPv4Address"}) orelse "",
                .ipv6_address = stringAt(address, &.{"IPv6Address"}) orelse "",
            });
        };
        try result.append(allocator, .{
            .zone_name = stringAt(item, &.{"ZoneName"}) orelse "",
            .subnet_id = stringAt(item, &.{"SubnetId"}) orelse "",
            .outpost_id = stringAt(item, &.{"OutpostId"}) orelse "",
            .addresses = try addresses.toOwnedSlice(allocator),
        });
    }
    return result.toOwnedSlice(allocator);
}

fn listenerCertificatesAt(allocator: Allocator, root: Value) ![]const model.ListenerCertificate {
    const source = arrayAt(root, &.{"Certificates"}) orelse return &.{};
    var result: std.ArrayList(model.ListenerCertificate) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const arn = stringAt(item, &.{"CertificateArn"}) orelse continue;
        try result.append(allocator, .{ .arn = arn, .is_default = boolAt(item, &.{"IsDefault"}) orelse false });
    }
    return result.toOwnedSlice(allocator);
}

fn actionsAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.ListenerAction {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.ListenerAction) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, try actionFromValue(allocator, item));
    }
    return result.toOwnedSlice(allocator);
}

fn actionFromValue(allocator: Allocator, item: Value) !model.ListenerAction {
    var action: model.ListenerAction = .{
        .action_type = stringAt(item, &.{"Type"}) orelse "",
        .order = u32At(item, &.{"Order"}),
        .target_group_arn = stringAt(item, &.{"TargetGroupArn"}) orelse "",
    };

    if (objectAt(item, &.{"ForwardConfig"})) {
        var targets: std.ArrayList(model.WeightedTargetGroup) = .empty;
        if (arrayAt(item, &.{ "ForwardConfig", "TargetGroups" })) |source| for (source) |target| {
            if (!isObject(target)) continue;
            const arn = stringAt(target, &.{"TargetGroupArn"}) orelse continue;
            try targets.append(allocator, .{ .arn = arn, .weight = u32At(target, &.{"Weight"}) });
        };
        action.forward = .{
            .target_groups = try targets.toOwnedSlice(allocator),
            .stickiness = .{
                .enabled = boolAt(item, &.{ "ForwardConfig", "TargetGroupStickinessConfig", "Enabled" }) orelse false,
                .duration_seconds = u32At(item, &.{ "ForwardConfig", "TargetGroupStickinessConfig", "DurationSeconds" }),
            },
        };
    }
    if (objectAt(item, &.{"RedirectConfig"})) action.redirect = .{
        .protocol = stringAt(item, &.{ "RedirectConfig", "Protocol" }) orelse "",
        .port = stringAt(item, &.{ "RedirectConfig", "Port" }) orelse "",
        .host = stringAt(item, &.{ "RedirectConfig", "Host" }) orelse "",
        .path = stringAt(item, &.{ "RedirectConfig", "Path" }) orelse "",
        .query = stringAt(item, &.{ "RedirectConfig", "Query" }) orelse "",
        .status_code = stringAt(item, &.{ "RedirectConfig", "StatusCode" }) orelse "",
    };
    if (objectAt(item, &.{"FixedResponseConfig"})) action.fixed_response = .{
        .message_body = stringAt(item, &.{ "FixedResponseConfig", "MessageBody" }) orelse "",
        .status_code = stringAt(item, &.{ "FixedResponseConfig", "StatusCode" }) orelse "",
        .content_type = stringAt(item, &.{ "FixedResponseConfig", "ContentType" }) orelse "",
    };
    if (objectAt(item, &.{"AuthenticateOidcConfig"})) action.authenticate_oidc = .{
        .issuer = stringAt(item, &.{ "AuthenticateOidcConfig", "Issuer" }) orelse "",
        .authorization_endpoint = stringAt(item, &.{ "AuthenticateOidcConfig", "AuthorizationEndpoint" }) orelse "",
        .token_endpoint = stringAt(item, &.{ "AuthenticateOidcConfig", "TokenEndpoint" }) orelse "",
        .user_info_endpoint = stringAt(item, &.{ "AuthenticateOidcConfig", "UserInfoEndpoint" }) orelse "",
        .client_id = stringAt(item, &.{ "AuthenticateOidcConfig", "ClientId" }) orelse "",
        .session_cookie_name = stringAt(item, &.{ "AuthenticateOidcConfig", "SessionCookieName" }) orelse "",
        .scope = stringAt(item, &.{ "AuthenticateOidcConfig", "Scope" }) orelse "",
        .session_timeout = u64At(item, &.{ "AuthenticateOidcConfig", "SessionTimeout" }),
        .on_unauthenticated_request = stringAt(item, &.{ "AuthenticateOidcConfig", "OnUnauthenticatedRequest" }) orelse "",
        .use_existing_client_secret = boolAt(item, &.{ "AuthenticateOidcConfig", "UseExistingClientSecret" }) orelse false,
        .authentication_request_extra_params = try keyValuesAt(allocator, item, &.{ "AuthenticateOidcConfig", "AuthenticationRequestExtraParams" }),
    };
    if (objectAt(item, &.{"AuthenticateCognitoConfig"})) action.authenticate_cognito = .{
        .user_pool_arn = stringAt(item, &.{ "AuthenticateCognitoConfig", "UserPoolArn" }) orelse "",
        .user_pool_client_id = stringAt(item, &.{ "AuthenticateCognitoConfig", "UserPoolClientId" }) orelse "",
        .user_pool_domain = stringAt(item, &.{ "AuthenticateCognitoConfig", "UserPoolDomain" }) orelse "",
        .session_cookie_name = stringAt(item, &.{ "AuthenticateCognitoConfig", "SessionCookieName" }) orelse "",
        .scope = stringAt(item, &.{ "AuthenticateCognitoConfig", "Scope" }) orelse "",
        .session_timeout = u64At(item, &.{ "AuthenticateCognitoConfig", "SessionTimeout" }),
        .on_unauthenticated_request = stringAt(item, &.{ "AuthenticateCognitoConfig", "OnUnauthenticatedRequest" }) orelse "",
        .authentication_request_extra_params = try keyValuesAt(allocator, item, &.{ "AuthenticateCognitoConfig", "AuthenticationRequestExtraParams" }),
    };
    return action;
}

fn conditionsAt(allocator: Allocator, root: Value) ![]const model.ListenerCondition {
    const source = arrayAt(root, &.{"Conditions"}) orelse return &.{};
    var result: std.ArrayList(model.ListenerCondition) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .field = stringAt(item, &.{"Field"}) orelse "",
            .values = try stringArrayAt(allocator, item, &.{"Values"}),
            .host_header_values = try stringArrayAt(allocator, item, &.{ "HostHeaderConfig", "Values" }),
            .host_header_regex_values = try stringArrayAt(allocator, item, &.{ "HostHeaderConfig", "RegexValues" }),
            .http_header_name = stringAt(item, &.{ "HttpHeaderConfig", "HttpHeaderName" }) orelse "",
            .http_header_values = try stringArrayAt(allocator, item, &.{ "HttpHeaderConfig", "Values" }),
            .http_request_methods = try stringArrayAt(allocator, item, &.{ "HttpRequestMethodConfig", "Values" }),
            .path_patterns = try stringArrayAt(allocator, item, &.{ "PathPatternConfig", "Values" }),
            .path_pattern_regex_values = try stringArrayAt(allocator, item, &.{ "PathPatternConfig", "RegexValues" }),
            .query_strings = try queryStringsAt(allocator, item),
            .source_ips = try stringArrayAt(allocator, item, &.{ "SourceIpConfig", "Values" }),
        });
    }
    return result.toOwnedSlice(allocator);
}

fn queryStringsAt(allocator: Allocator, root: Value) ![]const model.QueryStringValue {
    const source = arrayAt(root, &.{ "QueryStringConfig", "Values" }) orelse return &.{};
    var result: std.ArrayList(model.QueryStringValue) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        const value = stringAt(item, &.{"Value"}) orelse continue;
        try result.append(allocator, .{ .key = stringAt(item, &.{"Key"}) orelse "", .value = value });
    }
    return result.toOwnedSlice(allocator);
}

fn transformsAt(allocator: Allocator, root: Value) ![]const model.RuleTransform {
    const source = arrayAt(root, &.{"Transforms"}) orelse return &.{};
    var result: std.ArrayList(model.RuleTransform) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .transform_type = stringAt(item, &.{"Type"}) orelse "",
            .host_header_rewrites = try rewritesAt(allocator, item, &.{ "HostHeaderRewriteConfig", "Rewrites" }),
            .url_rewrites = try rewritesAt(allocator, item, &.{ "UrlRewriteConfig", "Rewrites" }),
        });
    }
    return result.toOwnedSlice(allocator);
}

fn rewritesAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.Rewrite {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.Rewrite) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .regex = stringAt(item, &.{"Regex"}) orelse "",
            .replacement = stringAt(item, &.{"Replace"}) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

fn keyUsagesAt(allocator: Allocator, root: Value) ![]const []const u8 {
    const source = arrayAt(root, &.{"KeyUsages"}) orelse return &.{};
    var result: std.ArrayList([]const u8) = .empty;
    for (source) |item| switch (item) {
        .string => |text| try result.append(allocator, text),
        .object => if (stringAt(item, &.{"Name"})) |name| try result.append(allocator, name),
        else => {},
    };
    return result.toOwnedSlice(allocator);
}

fn extendedKeyUsagesAt(allocator: Allocator, root: Value) ![]const model.ExtendedKeyUsage {
    const source = arrayAt(root, &.{"ExtendedKeyUsages"}) orelse return &.{};
    var result: std.ArrayList(model.ExtendedKeyUsage) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .name = stringAt(item, &.{"Name"}) orelse "",
            .oid = stringAt(item, &.{"OID"}) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

fn cidrAssociationsAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.CidrBlockAssociation {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.CidrBlockAssociation) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .association_id = stringAt(item, &.{"AssociationId"}) orelse "",
            .cidr_block = stringAt(item, &.{"CidrBlock"}) orelse "",
            .state = stringAt(item, &.{ "CidrBlockState", "State" }) orelse "",
            .status_message = stringAt(item, &.{ "CidrBlockState", "StatusMessage" }) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

fn ipv6AssociationsAt(allocator: Allocator, root: Value, keys: []const []const u8) ![]const model.Ipv6CidrBlockAssociation {
    const source = arrayAt(root, keys) orelse return &.{};
    var result: std.ArrayList(model.Ipv6CidrBlockAssociation) = .empty;
    for (source) |item| {
        if (!isObject(item)) continue;
        try result.append(allocator, .{
            .association_id = stringAt(item, &.{"AssociationId"}) orelse "",
            .ipv6_cidr_block = stringAt(item, &.{"Ipv6CidrBlock"}) orelse "",
            .ipv6_pool = stringAt(item, &.{"Ipv6Pool"}) orelse "",
            .network_border_group = stringAt(item, &.{"NetworkBorderGroup"}) orelse "",
            .state = stringAt(item, &.{ "Ipv6CidrBlockState", "State" }) orelse "",
            .status_message = stringAt(item, &.{ "Ipv6CidrBlockState", "StatusMessage" }) orelse "",
        });
    }
    return result.toOwnedSlice(allocator);
}

fn webAclFromValue(allocator: Allocator, item: Value, scope: []const u8) !model.WebAcl {
    const tags = try tagsAt(allocator, item, &.{"Tags"});
    return .{
        .id = stringAt(item, &.{"Id"}) orelse "",
        .arn = stringAt(item, &.{"ARN"}) orelse "",
        .name = stringAt(item, &.{"Name"}) orelse "",
        .description = stringAt(item, &.{"Description"}) orelse "",
        .scope = scope,
        .lock_token = stringAt(item, &.{"LockToken"}) orelse "",
        .default_action = defaultActionAt(item),
        .rule_count = if (arrayAt(item, &.{"Rules"})) |rules| rules.len else 0,
        .capacity = u64At(item, &.{"Capacity"}) orelse 0,
        .managed_by_firewall_manager = boolAt(item, &.{"ManagedByFirewallManager"}) orelse false,
        .retrofitted_by_firewall_manager = boolAt(item, &.{"RetrofittedByFirewallManager"}) orelse false,
        .label_namespace = stringAt(item, &.{"LabelNamespace"}) orelse "",
        .sampled_requests_enabled = boolAt(item, &.{ "VisibilityConfig", "SampledRequestsEnabled" }) orelse false,
        .cloudwatch_metrics_enabled = boolAt(item, &.{ "VisibilityConfig", "CloudWatchMetricsEnabled" }) orelse false,
        .metric_name = stringAt(item, &.{ "VisibilityConfig", "MetricName" }) orelse "",
        .tags = tags,
    };
}

fn defaultActionAt(root: Value) []const u8 {
    if (objectAt(root, &.{ "DefaultAction", "Allow" })) return "allow";
    if (objectAt(root, &.{ "DefaultAction", "Block" })) return "block";
    if (objectAt(root, &.{ "DefaultAction", "Captcha" })) return "captcha";
    if (objectAt(root, &.{ "DefaultAction", "Challenge" })) return "challenge";
    return "";
}

fn testArena() std.heap.ArenaAllocator {
    return .init(std.testing.allocator);
}

test "parses profiles and region text" {
    var arena = testArena();
    defer arena.deinit();
    const allocator = arena.allocator();
    const parsed_profiles = try profiles(allocator, " default \n\nprod\r\n staging \n");
    try std.testing.expectEqual(@as(usize, 3), parsed_profiles.len);
    try std.testing.expectEqualStrings("default", parsed_profiles[0].name);
    try std.testing.expectEqualStrings("staging", parsed_profiles[2].name);
    try std.testing.expectEqualStrings("us-east-1", (try regionText(allocator, " us-east-1\r\n")).?);
    try std.testing.expect((try regionText(allocator, " \n\t")) == null);
}

test "parses STS caller identity without credential fields" {
    var arena = testArena();
    defer arena.deinit();
    const identity = try callerIdentity(arena.allocator(),
        \\{"UserId":"AROAX:alice","Account":"123456789012","Arn":"arn:aws:sts::123456789012:assumed-role/Admin/alice"}
    );
    try std.testing.expectEqualStrings("AROAX:alice", identity.user_id);
    try std.testing.expectEqualStrings("123456789012", identity.account_id);
    try std.testing.expectEqualStrings("arn:aws:sts::123456789012:assumed-role/Admin/alice", identity.arn);
}

test "parses ELBv2 load balancers and network placement" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try loadBalancers(arena.allocator(),
        \\{"LoadBalancers":[{"LoadBalancerArn":"arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/api/abc","LoadBalancerName":"api","DNSName":"api.example.elb.amazonaws.com","CanonicalHostedZoneId":"Z35SXDOTRQ7X7K","CreatedTime":"2025-02-03T04:05:06+00:00","Scheme":"internet-facing","Type":"application","State":{"Code":"active","Reason":"ready"},"VpcId":"vpc-123","IpAddressType":"dualstack","SecurityGroups":["sg-1","sg-2"],"IpamPools":{"Ipv4IpamPoolId":"ipam-pool-1"},"AvailabilityZones":[{"ZoneName":"us-east-1a","SubnetId":"subnet-1","LoadBalancerAddresses":[{"IpAddress":"203.0.113.10","AllocationId":"eipalloc-1","PrivateIPv4Address":"10.0.1.10","IPv6Address":"2001:db8::10"}]}]}]}
    );
    try std.testing.expectEqual(@as(usize, 1), parsed.len);
    try std.testing.expectEqualStrings("active", parsed[0].state);
    try std.testing.expectEqualStrings("subnet-1", parsed[0].availability_zones[0].subnet_id);
    try std.testing.expectEqualStrings("203.0.113.10", parsed[0].availability_zones[0].addresses[0].ip_address);
    try std.testing.expectEqual(@as(usize, 2), parsed[0].security_group_ids.len);
}

test "parses listeners and every ELBv2 action configuration" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try listeners(arena.allocator(),
        \\{"Listeners":[{"ListenerArn":"arn:listener/https","LoadBalancerArn":"arn:lb/api","Port":443,"Protocol":"HTTPS","SslPolicy":"ELBSecurityPolicy-TLS13-1-2-2021-06","Certificates":[{"CertificateArn":"arn:acm/cert","IsDefault":true}],"AlpnPolicy":["HTTP2Preferred"],"MutualAuthentication":{"Mode":"verify","TrustStoreArn":"arn:trust/store","IgnoreClientCertificateExpiry":true,"TrustStoreAssociationStatus":"active","AdvertiseTrustStoreCaNames":"on"},"DefaultActions":[{"Type":"forward","Order":1,"TargetGroupArn":"arn:tg/api","ForwardConfig":{"TargetGroups":[{"TargetGroupArn":"arn:tg/api","Weight":90},{"TargetGroupArn":"arn:tg/canary","Weight":10}],"TargetGroupStickinessConfig":{"Enabled":true,"DurationSeconds":300}}},{"Type":"redirect","RedirectConfig":{"Protocol":"HTTPS","Port":"443","Host":"#{host}","Path":"/#{path}","Query":"#{query}","StatusCode":"HTTP_301"}},{"Type":"fixed-response","FixedResponseConfig":{"MessageBody":"unavailable","StatusCode":"503","ContentType":"text/plain"}},{"Type":"authenticate-oidc","AuthenticateOidcConfig":{"Issuer":"https://id.example.com","AuthorizationEndpoint":"https://id.example.com/auth","TokenEndpoint":"https://id.example.com/token","UserInfoEndpoint":"https://id.example.com/userinfo","ClientId":"public-client","SessionCookieName":"AWSELBAuthSessionCookie","Scope":"openid","SessionTimeout":604800,"OnUnauthenticatedRequest":"authenticate","UseExistingClientSecret":true,"AuthenticationRequestExtraParams":{"prompt":"login"}}},{"Type":"authenticate-cognito","AuthenticateCognitoConfig":{"UserPoolArn":"arn:user-pool","UserPoolClientId":"client-id","UserPoolDomain":"login.example.com"}}]}]}
    );
    try std.testing.expectEqual(@as(usize, 1), parsed.len);
    try std.testing.expectEqual(@as(?u16, 443), parsed[0].port);
    try std.testing.expect(parsed[0].certificates[0].is_default);
    try std.testing.expectEqual(@as(usize, 5), parsed[0].default_actions.len);
    try std.testing.expectEqual(@as(?u32, 10), parsed[0].default_actions[0].forward.?.target_groups[1].weight);
    try std.testing.expectEqualStrings("HTTP_301", parsed[0].default_actions[1].redirect.?.status_code);
    try std.testing.expectEqualStrings("503", parsed[0].default_actions[2].fixed_response.?.status_code);
    try std.testing.expectEqualStrings("prompt", parsed[0].default_actions[3].authenticate_oidc.?.authentication_request_extra_params[0].key);
    try std.testing.expectEqualStrings("arn:user-pool", parsed[0].default_actions[4].authenticate_cognito.?.user_pool_arn);
}

test "parses listener rule conditions actions and rewrites" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try listenerRules(arena.allocator(),
        \\{"Rules":[{"RuleArn":"arn:rule/api","Priority":"10","IsDefault":false,"Conditions":[{"Field":"host-header","Values":["legacy.example.com"],"HostHeaderConfig":{"Values":["api.example.com"],"RegexValues":["^api\\..+$"]}},{"Field":"http-header","HttpHeaderConfig":{"HttpHeaderName":"X-Tenant","Values":["blue"]}},{"Field":"http-request-method","HttpRequestMethodConfig":{"Values":["GET","HEAD"]}},{"Field":"path-pattern","PathPatternConfig":{"Values":["/v1/*"],"RegexValues":["^/v2/.+$"]}},{"Field":"query-string","QueryStringConfig":{"Values":[{"Key":"version","Value":"2"},{"Value":"preview"}]}},{"Field":"source-ip","SourceIpConfig":{"Values":["10.0.0.0/8"]}}],"Actions":[{"Type":"forward","TargetGroupArn":"arn:tg/api"}],"Transforms":[{"Type":"host-header-rewrite","HostHeaderRewriteConfig":{"Rewrites":[{"Regex":"^api\\.(.+)$","Replace":"service.$1"}]}},{"Type":"url-rewrite","UrlRewriteConfig":{"Rewrites":[{"Regex":"^/v1/(.+)$","Replace":"/v2/$1"}]}}]}]}
    );
    try std.testing.expectEqual(@as(usize, 6), parsed[0].conditions.len);
    try std.testing.expectEqualStrings("X-Tenant", parsed[0].conditions[1].http_header_name);
    try std.testing.expectEqualStrings("preview", parsed[0].conditions[4].query_strings[1].value);
    try std.testing.expectEqualStrings("10.0.0.0/8", parsed[0].conditions[5].source_ips[0]);
    try std.testing.expectEqualStrings("service.$1", parsed[0].transforms[0].host_header_rewrites[0].replacement);
    try std.testing.expectEqualStrings("/v2/$1", parsed[0].transforms[1].url_rewrites[0].replacement);
}

test "parses target groups and health check routing" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try targetGroups(arena.allocator(),
        \\{"TargetGroups":[{"TargetGroupArn":"arn:tg/api","TargetGroupName":"api","Protocol":"HTTP","ProtocolVersion":"HTTP2","Port":8080,"TargetType":"ip","VpcId":"vpc-123","IpAddressType":"ipv4","HealthCheckEnabled":true,"HealthCheckProtocol":"HTTP","HealthCheckPort":"traffic-port","HealthCheckPath":"/health","HealthCheckIntervalSeconds":30,"HealthCheckTimeoutSeconds":5,"HealthyThresholdCount":3,"UnhealthyThresholdCount":2,"Matcher":{"HttpCode":"200-299","GrpcCode":"0"},"LoadBalancerArns":["arn:lb/api"],"Tags":[{"Key":"Environment","Value":"prod"}]}]}
    );
    try std.testing.expectEqualStrings("HTTP2", parsed[0].protocol_version);
    try std.testing.expectEqual(@as(?u16, 8080), parsed[0].port);
    try std.testing.expectEqualStrings("200-299", parsed[0].matcher_http_code);
    try std.testing.expectEqualStrings("arn:lb/api", parsed[0].load_balancer_arns[0]);
}

test "parses target health state anomaly and override details" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try targetHealthForTargetGroup(arena.allocator(),
        \\{"TargetHealthDescriptions":[{"Target":{"Id":"10.0.1.42","Port":8080,"AvailabilityZone":"us-east-1a"},"HealthCheckPort":"8080","TargetHealth":{"State":"unhealthy","Reason":"Target.ResponseCodeMismatch","Description":"Health checks returned 503"},"AnomalyDetection":{"Result":"anomalous","MitigationInEffect":"yes"},"AdministrativeOverride":{"State":"no_override","Reason":"AdministrativeOverride.NoOverride","Description":"No override"}}]}
    , "arn:tg/api");
    try std.testing.expectEqualStrings("arn:tg/api", parsed[0].target_group_arn);
    try std.testing.expectEqualStrings("unhealthy", parsed[0].state);
    try std.testing.expectEqualStrings("Target.ResponseCodeMismatch", parsed[0].reason);
    try std.testing.expectEqualStrings("anomalous", parsed[0].anomaly_result);
    try std.testing.expectEqualStrings("no_override", parsed[0].administrative_override_state);
}

test "parses ACM certificate summaries and keeps dates as text" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try certificates(arena.allocator(),
        \\{"CertificateSummaryList":[{"CertificateArn":"arn:aws:acm:us-east-1:123:certificate/abc","DomainName":"api.example.com","SubjectAlternativeNameSummaries":["api.example.com","www.example.com"],"HasAdditionalSubjectAlternativeNames":true,"Status":"ISSUED","Type":"AMAZON_ISSUED","KeyAlgorithm":"RSA_2048","KeyUsages":[{"Name":"DIGITAL_SIGNATURE"}],"ExtendedKeyUsages":[{"Name":"TLS_WEB_SERVER_AUTHENTICATION","OID":"1.3.6.1.5.5.7.3.1"}],"Exported":false,"InUse":true,"RenewalEligibility":"ELIGIBLE","NotBefore":"2025-01-02T03:04:05+00:00","NotAfter":"2026-01-02T03:04:05+00:00","CreatedAt":"2025-01-01T00:00:00+00:00","IssuedAt":"2025-01-02T03:04:05+00:00"}]}
    );
    try std.testing.expectEqualStrings("ISSUED", parsed[0].status);
    try std.testing.expect(parsed[0].in_use);
    try std.testing.expectEqualStrings("DIGITAL_SIGNATURE", parsed[0].key_usages[0]);
    try std.testing.expectEqualStrings("2026-01-02T03:04:05+00:00", parsed[0].not_after);
}

test "parses VPC tags and CIDR associations" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try vpcs(arena.allocator(),
        \\{"Vpcs":[{"VpcId":"vpc-123","OwnerId":"123456789012","CidrBlock":"10.0.0.0/16","State":"available","IsDefault":false,"DhcpOptionsId":"dopt-1","InstanceTenancy":{"Default":"default"},"CidrBlockAssociationSet":[{"AssociationId":"vpc-cidr-assoc-1","CidrBlock":"10.0.0.0/16","CidrBlockState":{"State":"associated","StatusMessage":"ready"}}],"Ipv6CidrBlockAssociationSet":[{"AssociationId":"vpc-cidr-assoc-6","Ipv6CidrBlock":"2001:db8::/56","Ipv6Pool":"Amazon","NetworkBorderGroup":"us-east-1","Ipv6CidrBlockState":{"State":"associated"}}],"Tags":[{"Key":"Name","Value":"production"},{"Key":"Owner","Value":"platform"}]}]}
    );
    try std.testing.expectEqualStrings("production", parsed[0].name);
    try std.testing.expectEqualStrings("production", parsed[0].name_tag);
    try std.testing.expectEqualStrings("associated", parsed[0].cidr_block_associations[0].state);
    try std.testing.expectEqualStrings("2001:db8::/56", parsed[0].ipv6_cidr_block_associations[0].ipv6_cidr_block);
    try std.testing.expectEqual(@as(usize, 2), parsed[0].tags.len);
}

test "parses subnet placement capacity DNS flags and tags" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try subnets(arena.allocator(),
        \\{"Subnets":[{"SubnetId":"subnet-123","VpcId":"vpc-123","OwnerId":"123456789012","CidrBlock":"10.0.1.0/24","AvailabilityZone":"us-east-1a","AvailabilityZoneId":"use1-az1","AvailableIpAddressCount":245,"MapPublicIpOnLaunch":true,"AssignIpv6AddressOnCreation":true,"DefaultForAz":false,"State":"available","OutpostArn":"arn:outpost/1","EnableDns64":true,"Ipv6Native":false,"PrivateDnsNameOptionsOnLaunch":{"HostnameType":"resource-name","EnableResourceNameDnsARecord":true,"EnableResourceNameDnsAAAARecord":true},"Ipv6CidrBlockAssociationSet":[{"AssociationId":"subnet-cidr-6","Ipv6CidrBlock":"2001:db8:1::/64","Ipv6CidrBlockState":{"State":"associated"}}],"Tags":[{"Key":"Name","Value":"public-a"}]}]}
    );
    try std.testing.expectEqualStrings("public-a", parsed[0].name);
    try std.testing.expectEqual(@as(u64, 245), parsed[0].available_ip_address_count);
    try std.testing.expect(parsed[0].map_public_ip_on_launch);
    try std.testing.expect(parsed[0].enable_resource_name_dns_aaaa_record);
    try std.testing.expectEqualStrings("associated", parsed[0].ipv6_cidr_block_associations[0].state);
}

test "parses security group identity tags and rule counts" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try securityGroups(arena.allocator(),
        \\{"SecurityGroups":[{"GroupId":"sg-123","GroupName":"api-sg","Description":"API access","VpcId":"vpc-123","OwnerId":"123456789012","IpPermissions":[{},{}],"IpPermissionsEgress":[{}],"Tags":[{"Key":"Name","Value":"api-firewall"}]}]}
    );
    try std.testing.expectEqualStrings("api-firewall", parsed[0].name);
    try std.testing.expectEqualStrings("api-sg", parsed[0].group_name);
    try std.testing.expectEqual(@as(usize, 2), parsed[0].inbound_rule_count);
    try std.testing.expectEqual(@as(usize, 1), parsed[0].outbound_rule_count);
}

test "parses WAFv2 list summaries and detailed web ACLs" {
    var arena = testArena();
    defer arena.deinit();
    const allocator = arena.allocator();
    const summaries = try webAclsForScope(allocator,
        \\{"WebACLs":[{"Name":"edge","Id":"acl-1","Description":"Edge policy","LockToken":"lock-1","ARN":"arn:aws:wafv2:us-east-1:123:regional/webacl/edge/acl-1"}]}
    , "REGIONAL");
    try std.testing.expectEqualStrings("REGIONAL", summaries[0].scope);
    try std.testing.expectEqualStrings("lock-1", summaries[0].lock_token);

    const detailed = try webAclsForScope(allocator,
        \\{"WebACL":{"Name":"edge","Id":"acl-1","ARN":"arn:wafv2:acl","DefaultAction":{"Allow":{}},"Rules":[{},{}],"Capacity":125,"ManagedByFirewallManager":true,"RetrofittedByFirewallManager":false,"LabelNamespace":"awswaf:123:webacl:edge:","VisibilityConfig":{"SampledRequestsEnabled":true,"CloudWatchMetricsEnabled":true,"MetricName":"edge"},"Tags":[{"Key":"Environment","Value":"prod"}]}}
    , "REGIONAL");
    try std.testing.expectEqualStrings("allow", detailed[0].default_action);
    try std.testing.expectEqual(@as(usize, 2), detailed[0].rule_count);
    try std.testing.expectEqual(@as(u64, 125), detailed[0].capacity);
    try std.testing.expect(detailed[0].cloudwatch_metrics_enabled);
}

test "parses Route53 hosted zones and record counts" {
    var arena = testArena();
    defer arena.deinit();
    const parsed = try hostedZones(arena.allocator(),
        \\{"HostedZones":[{"Id":"/hostedzone/Z123","Name":"example.com.","CallerReference":"cluster-1","Config":{"Comment":"Production DNS","PrivateZone":false},"ResourceRecordSetCount":42,"LinkedService":{"ServicePrincipal":"servicediscovery.amazonaws.com","Description":"Cloud Map"}}]}
    );
    try std.testing.expectEqualStrings("/hostedzone/Z123", parsed[0].id);
    try std.testing.expectEqualStrings("example.com.", parsed[0].name);
    try std.testing.expectEqual(@as(u64, 42), parsed[0].record_count);
    try std.testing.expectEqualStrings("Cloud Map", parsed[0].linked_service_description);
}

test "malformed and empty optional fields fall back safely" {
    var arena = testArena();
    defer arena.deinit();
    const allocator = arena.allocator();

    const lbs = try loadBalancers(allocator,
        \\{"LoadBalancers":[{"LoadBalancerArn":"arn:lb/minimal","LoadBalancerName":null,"State":[],"AvailabilityZones":"bad","SecurityGroups":[7,null]}]}
    );
    try std.testing.expectEqualStrings("", lbs[0].name);
    try std.testing.expectEqual(@as(usize, 0), lbs[0].availability_zones.len);
    try std.testing.expectEqual(@as(usize, 0), lbs[0].security_group_ids.len);

    const listener_list = try listeners(allocator,
        \\{"Listeners":[{"ListenerArn":"arn:listener/minimal","Port":"443","Certificates":null,"DefaultActions":[null,{"Type":"forward","ForwardConfig":{"TargetGroups":"bad"}}]}]}
    );
    try std.testing.expect(listener_list[0].port == null);
    try std.testing.expectEqual(@as(usize, 0), listener_list[0].certificates.len);
    try std.testing.expectEqual(@as(usize, 1), listener_list[0].default_actions.len);

    const groups = try targetGroups(allocator,
        \\{"TargetGroups":[{"TargetGroupArn":"arn:tg/minimal","Port":70000,"HealthCheckEnabled":"yes","LoadBalancerArns":null}]}
    );
    try std.testing.expect(groups[0].port == null);
    try std.testing.expect(!groups[0].health_check_enabled);

    const certs = try certificates(allocator,
        \\{"CertificateSummaryList":[{"CertificateArn":"arn:cert/minimal","InUse":null,"NotAfter":7,"KeyUsages":[null,{}]}]}
    );
    try std.testing.expect(!certs[0].in_use);
    try std.testing.expectEqualStrings("", certs[0].not_after);
    try std.testing.expectEqual(@as(usize, 0), certs[0].key_usages.len);

    const empty_vpcs = try vpcs(allocator, "{}");
    const empty_subnets = try subnets(allocator, "{\"Subnets\":null}");
    const empty_groups = try securityGroups(allocator, "{\"SecurityGroups\":\"bad\"}");
    const empty_health = try targetHealth(allocator, "{\"TargetHealthDescriptions\":[]}");
    const empty_acls = try webAcls(allocator, "{}");
    const empty_zones = try hostedZones(allocator, "{\"HostedZones\":[]}");
    try std.testing.expectEqual(@as(usize, 0), empty_vpcs.len);
    try std.testing.expectEqual(@as(usize, 0), empty_subnets.len);
    try std.testing.expectEqual(@as(usize, 0), empty_groups.len);
    try std.testing.expectEqual(@as(usize, 0), empty_health.len);
    try std.testing.expectEqual(@as(usize, 0), empty_acls.len);
    try std.testing.expectEqual(@as(usize, 0), empty_zones.len);
}
