const std = @import("std");

/// All strings and slices in this module are borrowed from, or allocated by,
/// the allocator passed to aws_parser. An arena is therefore the intended
/// owner for one complete inventory refresh.
pub const Tag = struct {
    key: []const u8 = "",
    value: []const u8 = "",
};

pub const KeyValue = struct {
    key: []const u8 = "",
    value: []const u8 = "",
};

pub const Profile = struct {
    name: []const u8 = "",
};

pub const CallerIdentity = struct {
    user_id: []const u8 = "",
    account_id: []const u8 = "",
    arn: []const u8 = "",
};

pub const LoadBalancerAddress = struct {
    ip_address: []const u8 = "",
    allocation_id: []const u8 = "",
    private_ipv4_address: []const u8 = "",
    ipv6_address: []const u8 = "",
};

pub const AvailabilityZone = struct {
    zone_name: []const u8 = "",
    subnet_id: []const u8 = "",
    outpost_id: []const u8 = "",
    addresses: []const LoadBalancerAddress = &.{},
};

pub const LoadBalancer = struct {
    arn: []const u8 = "",
    name: []const u8 = "",
    dns_name: []const u8 = "",
    canonical_hosted_zone_id: []const u8 = "",
    created_at: []const u8 = "",
    scheme: []const u8 = "",
    load_balancer_type: []const u8 = "",
    state: []const u8 = "",
    state_reason: []const u8 = "",
    vpc_id: []const u8 = "",
    ip_address_type: []const u8 = "",
    customer_owned_ipv4_pool: []const u8 = "",
    enforce_security_group_inbound_rules_on_private_link_traffic: []const u8 = "",
    enable_prefix_for_ipv6_source_nat: []const u8 = "",
    ipv4_ipam_pool_id: []const u8 = "",
    availability_zones: []const AvailabilityZone = &.{},
    security_group_ids: []const []const u8 = &.{},
    tags: []const Tag = &.{},
};

pub const ListenerCertificate = struct {
    arn: []const u8 = "",
    is_default: bool = false,
};

pub const WeightedTargetGroup = struct {
    arn: []const u8 = "",
    weight: ?u32 = null,
};

pub const TargetGroupStickiness = struct {
    enabled: bool = false,
    duration_seconds: ?u32 = null,
};

pub const ForwardConfig = struct {
    target_groups: []const WeightedTargetGroup = &.{},
    stickiness: TargetGroupStickiness = .{},
};

pub const RedirectConfig = struct {
    protocol: []const u8 = "",
    port: []const u8 = "",
    host: []const u8 = "",
    path: []const u8 = "",
    query: []const u8 = "",
    status_code: []const u8 = "",
};

pub const FixedResponseConfig = struct {
    message_body: []const u8 = "",
    status_code: []const u8 = "",
    content_type: []const u8 = "",
};

/// Client secrets are deliberately not represented. ELB rule output can carry
/// an OIDC ClientSecret field, which the parser always ignores.
pub const AuthenticateOidcConfig = struct {
    issuer: []const u8 = "",
    authorization_endpoint: []const u8 = "",
    token_endpoint: []const u8 = "",
    user_info_endpoint: []const u8 = "",
    client_id: []const u8 = "",
    session_cookie_name: []const u8 = "",
    scope: []const u8 = "",
    session_timeout: ?u64 = null,
    on_unauthenticated_request: []const u8 = "",
    use_existing_client_secret: bool = false,
    authentication_request_extra_params: []const KeyValue = &.{},
};

pub const AuthenticateCognitoConfig = struct {
    user_pool_arn: []const u8 = "",
    user_pool_client_id: []const u8 = "",
    user_pool_domain: []const u8 = "",
    session_cookie_name: []const u8 = "",
    scope: []const u8 = "",
    session_timeout: ?u64 = null,
    on_unauthenticated_request: []const u8 = "",
    authentication_request_extra_params: []const KeyValue = &.{},
};

pub const ListenerAction = struct {
    action_type: []const u8 = "",
    order: ?u32 = null,
    target_group_arn: []const u8 = "",
    forward: ?ForwardConfig = null,
    redirect: ?RedirectConfig = null,
    fixed_response: ?FixedResponseConfig = null,
    authenticate_oidc: ?AuthenticateOidcConfig = null,
    authenticate_cognito: ?AuthenticateCognitoConfig = null,
};

pub const Listener = struct {
    arn: []const u8 = "",
    load_balancer_arn: []const u8 = "",
    port: ?u16 = null,
    protocol: []const u8 = "",
    ssl_policy: []const u8 = "",
    certificates: []const ListenerCertificate = &.{},
    default_actions: []const ListenerAction = &.{},
    alpn_policy: []const []const u8 = &.{},
    mutual_authentication_mode: []const u8 = "",
    trust_store_arn: []const u8 = "",
    ignore_client_certificate_expiry: bool = false,
    trust_store_association_status: []const u8 = "",
    advertise_trust_store_ca_names: []const u8 = "",
};

pub const QueryStringValue = struct {
    key: []const u8 = "",
    value: []const u8 = "",
};

pub const ListenerCondition = struct {
    field: []const u8 = "",
    values: []const []const u8 = &.{},
    host_header_values: []const []const u8 = &.{},
    host_header_regex_values: []const []const u8 = &.{},
    http_header_name: []const u8 = "",
    http_header_values: []const []const u8 = &.{},
    http_request_methods: []const []const u8 = &.{},
    path_patterns: []const []const u8 = &.{},
    path_pattern_regex_values: []const []const u8 = &.{},
    query_strings: []const QueryStringValue = &.{},
    source_ips: []const []const u8 = &.{},
};

pub const Rewrite = struct {
    regex: []const u8 = "",
    replacement: []const u8 = "",
};

pub const RuleTransform = struct {
    transform_type: []const u8 = "",
    host_header_rewrites: []const Rewrite = &.{},
    url_rewrites: []const Rewrite = &.{},
};

pub const ListenerRule = struct {
    arn: []const u8 = "",
    priority: []const u8 = "",
    is_default: bool = false,
    conditions: []const ListenerCondition = &.{},
    actions: []const ListenerAction = &.{},
    transforms: []const RuleTransform = &.{},
};

pub const TargetGroup = struct {
    arn: []const u8 = "",
    name: []const u8 = "",
    protocol: []const u8 = "",
    protocol_version: []const u8 = "",
    port: ?u16 = null,
    target_type: []const u8 = "",
    vpc_id: []const u8 = "",
    ip_address_type: []const u8 = "",
    health_check_enabled: bool = false,
    health_check_protocol: []const u8 = "",
    health_check_port: []const u8 = "",
    health_check_path: []const u8 = "",
    health_check_interval_seconds: ?u32 = null,
    health_check_timeout_seconds: ?u32 = null,
    healthy_threshold_count: ?u32 = null,
    unhealthy_threshold_count: ?u32 = null,
    matcher_http_code: []const u8 = "",
    matcher_grpc_code: []const u8 = "",
    load_balancer_arns: []const []const u8 = &.{},
    tags: []const Tag = &.{},
};

pub const TargetHealth = struct {
    target_group_arn: []const u8 = "",
    target_id: []const u8 = "",
    target_port: ?u16 = null,
    availability_zone: []const u8 = "",
    health_check_port: []const u8 = "",
    state: []const u8 = "",
    reason: []const u8 = "",
    description: []const u8 = "",
    anomaly_result: []const u8 = "",
    anomaly_mitigation_in_effect: []const u8 = "",
    administrative_override_state: []const u8 = "",
    administrative_override_reason: []const u8 = "",
    administrative_override_description: []const u8 = "",
};

pub const ExtendedKeyUsage = struct {
    name: []const u8 = "",
    oid: []const u8 = "",
};

pub const CertificateSummary = struct {
    arn: []const u8 = "",
    domain_name: []const u8 = "",
    subject_alternative_names: []const []const u8 = &.{},
    has_additional_subject_alternative_names: bool = false,
    status: []const u8 = "",
    certificate_type: []const u8 = "",
    key_algorithm: []const u8 = "",
    key_usages: []const []const u8 = &.{},
    extended_key_usages: []const ExtendedKeyUsage = &.{},
    exported: bool = false,
    in_use: bool = false,
    renewal_eligibility: []const u8 = "",
    not_before: []const u8 = "",
    not_after: []const u8 = "",
    created_at: []const u8 = "",
    issued_at: []const u8 = "",
    imported_at: []const u8 = "",
    revoked_at: []const u8 = "",
};

pub const CidrBlockAssociation = struct {
    association_id: []const u8 = "",
    cidr_block: []const u8 = "",
    state: []const u8 = "",
    status_message: []const u8 = "",
};

pub const Ipv6CidrBlockAssociation = struct {
    association_id: []const u8 = "",
    ipv6_cidr_block: []const u8 = "",
    ipv6_pool: []const u8 = "",
    network_border_group: []const u8 = "",
    state: []const u8 = "",
    status_message: []const u8 = "",
};

pub const Vpc = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    name_tag: []const u8 = "",
    owner_id: []const u8 = "",
    cidr_block: []const u8 = "",
    state: []const u8 = "",
    is_default: bool = false,
    dhcp_options_id: []const u8 = "",
    instance_tenancy: []const u8 = "",
    cidr_block_associations: []const CidrBlockAssociation = &.{},
    ipv6_cidr_block_associations: []const Ipv6CidrBlockAssociation = &.{},
    tags: []const Tag = &.{},

    pub fn displayName(vpc: Vpc) []const u8 {
        return if (vpc.name.len > 0) vpc.name else vpc.id;
    }
};

pub const Subnet = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    name_tag: []const u8 = "",
    vpc_id: []const u8 = "",
    owner_id: []const u8 = "",
    cidr_block: []const u8 = "",
    availability_zone: []const u8 = "",
    availability_zone_id: []const u8 = "",
    available_ip_address_count: u64 = 0,
    map_public_ip_on_launch: bool = false,
    assign_ipv6_address_on_creation: bool = false,
    default_for_availability_zone: bool = false,
    state: []const u8 = "",
    outpost_arn: []const u8 = "",
    hostname_type: []const u8 = "",
    enable_resource_name_dns_a_record: bool = false,
    enable_resource_name_dns_aaaa_record: bool = false,
    enable_dns64: bool = false,
    ipv6_native: bool = false,
    ipv6_cidr_block_associations: []const Ipv6CidrBlockAssociation = &.{},
    tags: []const Tag = &.{},

    pub fn displayName(subnet: Subnet) []const u8 {
        return if (subnet.name.len > 0) subnet.name else subnet.id;
    }
};

pub const SecurityGroup = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    name_tag: []const u8 = "",
    group_name: []const u8 = "",
    description: []const u8 = "",
    vpc_id: []const u8 = "",
    owner_id: []const u8 = "",
    inbound_rule_count: usize = 0,
    outbound_rule_count: usize = 0,
    tags: []const Tag = &.{},

    pub fn displayName(group: SecurityGroup) []const u8 {
        if (group.name.len > 0) return group.name;
        if (group.group_name.len > 0) return group.group_name;
        return group.id;
    }
};

pub const WebAcl = struct {
    id: []const u8 = "",
    arn: []const u8 = "",
    name: []const u8 = "",
    description: []const u8 = "",
    scope: []const u8 = "",
    lock_token: []const u8 = "",
    default_action: []const u8 = "",
    rule_count: usize = 0,
    capacity: u64 = 0,
    managed_by_firewall_manager: bool = false,
    retrofitted_by_firewall_manager: bool = false,
    label_namespace: []const u8 = "",
    sampled_requests_enabled: bool = false,
    cloudwatch_metrics_enabled: bool = false,
    metric_name: []const u8 = "",
    tags: []const Tag = &.{},
    /// ARNs of the load balancers this web ACL protects (wafv2 list-resources-for-web-acl).
    resource_arns: []const []const u8 = &.{},
};

/// A Route 53 record, kept only when it is an alias (A/AAAA) or a CNAME: the evidence that a
/// hostname points at a load balancer.
pub const ResourceRecord = struct {
    zone_id: []const u8 = "",
    zone_name: []const u8 = "",
    name: []const u8 = "",
    record_type: []const u8 = "",
    /// AliasTarget.DNSName, or the CNAME value, without a trailing dot.
    target: []const u8 = "",
    alias: bool = false,
};

pub const HostedZone = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    caller_reference: []const u8 = "",
    comment: []const u8 = "",
    private_zone: bool = false,
    record_count: u64 = 0,
    linked_service_principal: []const u8 = "",
    linked_service_description: []const u8 = "",
};

pub const Inventory = struct {
    profile: []const u8 = "",
    region: []const u8 = "",
    identity: ?CallerIdentity = null,
    load_balancers: []const LoadBalancer = &.{},
    listeners: []const Listener = &.{},
    listener_rules: []const ListenerRule = &.{},
    target_groups: []const TargetGroup = &.{},
    target_health: []const TargetHealth = &.{},
    certificates: []const CertificateSummary = &.{},
    vpcs: []const Vpc = &.{},
    subnets: []const Subnet = &.{},
    security_groups: []const SecurityGroup = &.{},
    web_acls: []const WebAcl = &.{},
    hosted_zones: []const HostedZone = &.{},
    records: []const ResourceRecord = &.{},
};

// Keep this import used and catch accidental non-slice model drift at compile time.
comptime {
    std.debug.assert(@sizeOf(Tag) > 0);
}
