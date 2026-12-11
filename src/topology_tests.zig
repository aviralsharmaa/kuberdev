//! Tests for the topology chain builder (src/topology.zig).
//!
//! The `prod-use1` fixture below rebuilds the design prototype's scenario
//! (design-options/futuristic-ui/data.js) as a native Snapshot, so the assertions check the exact
//! ids, columns, lanes, edge evidence, issues and layout the UI agent codes against.

const std = @import("std");
const topo = @import("topology.zig");
const chain = @import("chain_view.zig");
const kubernetes = @import("kubernetes.zig");
const aws = @import("aws.zig");
const km = @import("kube_model.zig");
const am = @import("aws_model.zig");

test {
    _ = @import("topology.zig");
    _ = @import("chain_view.zig");
}

// 2026-01-01T00:00:00Z, so the ACM certificate below expires in exactly 12 days.
const now_unix: i64 = 1767225600;

// ---- ARNs / DNS shared across the AWS inventory ---------------------------
const lb_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:loadbalancer/app/k8s-prodpublic-9c1a4e/abc123";
const https_listener_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:listener/app/k8s-prodpublic-9c1a4e/abc123/def456";
const pay_rule_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:listener-rule/app/k8s-prodpublic-9c1a4e/abc123/def456/ghi1";
const shop_rule_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:listener-rule/app/k8s-prodpublic-9c1a4e/abc123/def456/ghi2";
const pay_tg_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:targetgroup/k8s-payments-paymenta-5e1f0c/3b1d";
const chk_tg_arn = "arn:aws:elasticloadbalancing:us-east-1:482100009017:targetgroup/k8s-checkout-checkout-a1b2c3/4c2e";
const cert_arn = "arn:aws:acm:us-east-1:482100009017:certificate/7f3e";
const lb_dns = "k8s-prodpublic-9c1a4e-1187.us-east-1.elb.amazonaws.com";

// ---- Kubernetes labels (referenced by pods) -------------------------------
const lbl_pay = [_]km.Label{.{ .key = "app", .value = "payments-api" }};
const lbl_led = [_]km.Label{.{ .key = "app", .value = "ledger-worker" }};
const lbl_chk = [_]km.Label{.{ .key = "app", .value = "checkout-web" }};
const lbl_cart = [_]km.Label{.{ .key = "app", .value = "cart-cache" }};
const lbl_alb = [_]km.Label{.{ .key = "app", .value = "aws-load-balancer-controller" }};
const lbl_dns = [_]km.Label{.{ .key = "app", .value = "external-dns" }};
const lbl_ms = [_]km.Label{.{ .key = "app", .value = "metrics-server" }};

const ref_pay_cm = [_][]const u8{"payments-config"};
const ref_pay_sec = [_][]const u8{"payments-db"};
const ref_led_cm = [_][]const u8{"ledger-config"};
const ref_led_sec = [_][]const u8{"ledger-queue"};
const ref_chk_cm = [_][]const u8{"checkout-flags"};
const ref_cart_sec = [_][]const u8{"cart-cache-auth"};
const ref_cart_pvc = [_][]const u8{"data-cart-cache-0"};

var prod_pods = [_]km.Pod{
    mkPod("payments", "payments-api-7d9f-x2kq", "ReplicaSet", "payments-api-7d9f", "ip-10-40-12-31", "10.40.12.5", &lbl_pay, &ref_pay_cm, &ref_pay_sec, &.{}, .ok),
    mkPod("payments", "payments-api-7d9f-m8zt", "ReplicaSet", "payments-api-7d9f", "ip-10-40-21-140", "10.40.21.9", &lbl_pay, &ref_pay_cm, &ref_pay_sec, &.{}, .ok),
    mkPodCrit("payments", "payments-api-7d9f-qq4c", "ReplicaSet", "payments-api-7d9f", "ip-10-40-17-88", "10.40.17.52", &lbl_pay, &ref_pay_cm, &ref_pay_sec),
    mkPod("payments", "ledger-worker-5c8b-ab12", "ReplicaSet", "ledger-worker-5c8b", "ip-10-40-12-31", "10.40.12.9", &lbl_led, &ref_led_cm, &ref_led_sec, &.{}, .ok),
    mkPod("payments", "ledger-worker-5c8b-cd34", "ReplicaSet", "ledger-worker-5c8b", "ip-10-40-17-88", "10.40.17.9", &lbl_led, &ref_led_cm, &ref_led_sec, &.{}, .ok),
    mkPod("checkout", "checkout-web-66f4-p1aa", "ReplicaSet", "checkout-web-66f4", "ip-10-40-21-140", "10.40.21.20", &lbl_chk, &ref_chk_cm, &.{}, &.{}, .ok),
    mkPod("checkout", "checkout-web-66f4-p2bb", "ReplicaSet", "checkout-web-66f4", "ip-10-40-13-9", "10.40.13.20", &lbl_chk, &ref_chk_cm, &.{}, &.{}, .ok),
    mkPod("checkout", "cart-cache-0", "StatefulSet", "cart-cache", "ip-10-40-13-9", "10.40.13.30", &lbl_cart, &.{}, &ref_cart_sec, &ref_cart_pvc, .ok),
    mkPod("platform", "aws-load-balancer-controller-58b9-k2l1", "ReplicaSet", "aws-load-balancer-controller-58b9", "ip-10-40-12-31", "10.40.12.40", &lbl_alb, &.{}, &.{}, &.{}, .ok),
    mkPod("platform", "aws-load-balancer-controller-58b9-p0z9", "ReplicaSet", "aws-load-balancer-controller-58b9", "ip-10-40-21-140", "10.40.21.40", &lbl_alb, &.{}, &.{}, &.{}, .ok),
    mkPod("platform", "external-dns-7c6d-q8r2", "ReplicaSet", "external-dns-7c6d", "ip-10-40-13-9", "10.40.13.50", &lbl_dns, &.{}, &.{}, &.{}, .ok),
    mkPod("platform", "metrics-server-6d4c-77tq", "ReplicaSet", "metrics-server-6d4c", "ip-10-40-17-88", "10.40.17.60", &lbl_ms, &.{}, &.{}, &.{}, .ok),
};

fn mkPod(ns: []const u8, name: []const u8, ok_kind: []const u8, ok_name: []const u8, node: []const u8, ip: []const u8, labels: []const km.Label, cm: []const []const u8, sec: []const []const u8, pvc: []const []const u8, _: enum { ok }) km.Pod {
    return .{
        .namespace = ns,
        .name = name,
        .phase = "Running",
        .node_name = node,
        .pod_ip = ip,
        .owner_kind = ok_kind,
        .owner_name = ok_name,
        .containers = 1,
        .ready_containers = 1,
        .restarts = 0,
        .oom_killed = false,
        .cpu_request_millicores = 0,
        .cpu_limit_millicores = 0,
        .memory_request_bytes = 0,
        .memory_limit_bytes = 0,
        .labels = labels,
        .created_at = "",
        .config_refs = cm,
        .secret_refs = sec,
        .claim_refs = pvc,
    };
}

fn mkPodCrit(ns: []const u8, name: []const u8, ok_kind: []const u8, ok_name: []const u8, node: []const u8, ip: []const u8, labels: []const km.Label, cm: []const []const u8, sec: []const []const u8) km.Pod {
    var p = mkPod(ns, name, ok_kind, ok_name, node, ip, labels, cm, sec, &.{}, .ok);
    p.ready_containers = 0;
    p.restarts = 7;
    p.oom_killed = true;
    p.status_reason = "CrashLoopBackOff";
    p.last_termination_reason = "OOMKilled";
    return p;
}

const prod_namespaces = [_]km.Namespace{
    .{ .name = "payments", .phase = "Active", .created_at = "" },
    .{ .name = "checkout", .phase = "Active", .created_at = "" },
    .{ .name = "platform", .phase = "Active", .created_at = "" },
};

const prod_nodes = [_]km.Node{
    mkNode("ip-10-40-12-31", "us-east-1a", "m6i.xlarge", "10.40.12.31"),
    mkNode("ip-10-40-17-88", "us-east-1b", "m6i.xlarge", "10.40.17.88"),
    mkNode("ip-10-40-21-140", "us-east-1c", "m6i.large", "10.40.21.140"),
    mkNode("ip-10-40-13-9", "us-east-1a", "c6i.large", "10.40.13.9"),
};

fn mkNode(name: []const u8, zone: []const u8, itype: []const u8, ip: []const u8) km.Node {
    return .{
        .name = name,
        .ready = true,
        .kubelet_version = "v1.30.0",
        .os_image = "AL2",
        .architecture = "arm64",
        .provider_id = "",
        .internal_ip = ip,
        .created_at = "",
        .zone = zone,
        .instance_type = itype,
        .pods_capacity = 58,
    };
}

const prod_node_metrics = [_]km.NodeMetric{
    .{ .name = "ip-10-40-12-31", .cpu_millicores = 0, .cpu_percent = 46, .memory_bytes = 0, .memory_percent = 58 },
    .{ .name = "ip-10-40-17-88", .cpu_millicores = 0, .cpu_percent = 71, .memory_bytes = 0, .memory_percent = 86 },
    .{ .name = "ip-10-40-21-140", .cpu_millicores = 0, .cpu_percent = 38, .memory_bytes = 0, .memory_percent = 52 },
    .{ .name = "ip-10-40-13-9", .cpu_millicores = 0, .cpu_percent = 22, .memory_bytes = 0, .memory_percent = 31 },
};

const prod_pod_metrics = [_]km.PodMetric{
    .{ .namespace = "payments", .name = "payments-api-7d9f-x2kq", .cpu_millicores = 212, .memory_bytes = 604 * 1048576, .cpu_percent_of_limit = null, .memory_percent_of_limit = null },
};

fn wl(kind: []const u8, ns: []const u8, name: []const u8, desired: i64, image: []const u8) km.Workload {
    return .{ .kind = kind, .namespace = ns, .name = name, .ready = desired, .desired = desired, .status = "", .image = image, .strategy = "RollingUpdate" };
}
fn rs(ns: []const u8, name: []const u8, owner: []const u8) km.Workload {
    return .{ .kind = "ReplicaSet", .namespace = ns, .name = name, .ready = 1, .desired = 1, .status = "", .owner_kind = "Deployment", .owner_name = owner };
}

const prod_workloads = [_]km.Workload{
    wl("Deployment", "payments", "payments-api", 3, "ghcr.io/kuberdev/payments-api:2.14.1"),
    wl("Deployment", "payments", "ledger-worker", 2, "ghcr.io/kuberdev/ledger-worker:1.9.0"),
    wl("Deployment", "checkout", "checkout-web", 2, "ghcr.io/kuberdev/checkout-web:5.2.0"),
    wl("StatefulSet", "checkout", "cart-cache", 1, "redis:7.2-alpine"),
    wl("Deployment", "platform", "aws-load-balancer-controller", 2, "public.ecr.aws/eks/aws-load-balancer-controller:v2.8.1"),
    wl("Deployment", "platform", "external-dns", 1, "registry.k8s.io/external-dns/external-dns:v0.14.2"),
    wl("Deployment", "platform", "metrics-server", 1, "registry.k8s.io/metrics-server/metrics-server:v0.7.1"),
    rs("payments", "payments-api-7d9f", "payments-api"),
    rs("payments", "ledger-worker-5c8b", "ledger-worker"),
    rs("checkout", "checkout-web-66f4", "checkout-web"),
    rs("platform", "aws-load-balancer-controller-58b9", "aws-load-balancer-controller"),
    rs("platform", "external-dns-7c6d", "external-dns"),
    rs("platform", "metrics-server-6d4c", "metrics-server"),
};

const sel_pay = [_]km.Label{.{ .key = "app", .value = "payments-api" }};
const sel_chk = [_]km.Label{.{ .key = "app", .value = "checkout-web" }};
const sel_cart = [_]km.Label{.{ .key = "app", .value = "cart-cache" }};
const sel_alb = [_]km.Label{.{ .key = "app", .value = "aws-load-balancer-controller" }};
const sel_ms = [_]km.Label{.{ .key = "app", .value = "metrics-server" }};
const port80 = [_]u16{80};
const port443 = [_]u16{443};
const port6379 = [_]u16{6379};

const prod_network = [_]km.Network{
    .{ .kind = "Service", .namespace = "payments", .name = "payments-api", .exposure = "ClusterIP", .endpoint = "172.20.41.7", .ports = &port80, .selectors = &sel_pay },
    .{ .kind = "Service", .namespace = "checkout", .name = "checkout-web", .exposure = "ClusterIP", .endpoint = "172.20.77.12", .ports = &port80, .selectors = &sel_chk },
    .{ .kind = "Service", .namespace = "checkout", .name = "cart-cache", .exposure = "ClusterIP", .endpoint = "None", .ports = &port6379, .selectors = &sel_cart },
    .{ .kind = "Service", .namespace = "platform", .name = "aws-load-balancer-webhook-service", .exposure = "ClusterIP", .endpoint = "172.20.0.91", .ports = &port443, .selectors = &sel_alb },
    .{ .kind = "Service", .namespace = "platform", .name = "metrics-server", .exposure = "ClusterIP", .endpoint = "172.20.12.4", .ports = &port443, .selectors = &sel_ms },
};

const eps_pay_pods = [_][]const u8{ "payments-api-7d9f-x2kq", "payments-api-7d9f-m8zt", "payments-api-7d9f-qq4c" };
const eps_pay_ready = [_]bool{ true, true, false };
const eps_chk_pods = [_][]const u8{ "checkout-web-66f4-p1aa", "checkout-web-66f4-p2bb" };
const eps_chk_ready = [_]bool{ true, true };
const eps_cart_pods = [_][]const u8{"cart-cache-0"};
const eps_cart_ready = [_]bool{true};
const eps_alb_pods = [_][]const u8{ "aws-load-balancer-controller-58b9-k2l1", "aws-load-balancer-controller-58b9-p0z9" };
const eps_alb_ready = [_]bool{ true, true };
const eps_ms_pods = [_][]const u8{"metrics-server-6d4c-77tq"};
const eps_ms_ready = [_]bool{true};

const prod_slices = [_]km.EndpointSlice{
    .{ .namespace = "payments", .name = "payments-api-aaaaa", .service = "payments-api", .ready = 2, .total = 3, .pods = &eps_pay_pods, .pods_ready = &eps_pay_ready },
    .{ .namespace = "checkout", .name = "checkout-web-bbbbb", .service = "checkout-web", .ready = 2, .total = 2, .pods = &eps_chk_pods, .pods_ready = &eps_chk_ready },
    .{ .namespace = "checkout", .name = "cart-cache-ccccc", .service = "cart-cache", .ready = 1, .total = 1, .pods = &eps_cart_pods, .pods_ready = &eps_cart_ready },
    .{ .namespace = "platform", .name = "albwh-ddddd", .service = "aws-load-balancer-webhook-service", .ready = 2, .total = 2, .pods = &eps_alb_pods, .pods_ready = &eps_alb_ready },
    .{ .namespace = "platform", .name = "metrics-server-eeeee", .service = "metrics-server", .ready = 1, .total = 1, .pods = &eps_ms_pods, .pods_ready = &eps_ms_ready },
};

const pay_paths = [_]km.IngressPath{.{ .host = "api.kuberdev.dev", .path = "/pay/*", .service = "payments-api", .port = "80" }};
const shop_paths = [_]km.IngressPath{
    .{ .host = "shop.kuberdev.dev", .path = "/*", .service = "checkout-web", .port = "80" },
    .{ .host = "shop.kuberdev.dev", .path = "/cart/*", .service = "cart-api", .port = "8080" },
};
const prod_ingresses = [_]km.Ingress{
    .{ .namespace = "payments", .name = "payments", .class = "alb", .load_balancer_hostname = lb_dns, .certificate_arn = cert_arn, .paths = &pay_paths },
    .{ .namespace = "checkout", .name = "shop", .class = "alb", .load_balancer_hostname = lb_dns, .paths = &shop_paths },
};

const prod_tgb = [_]km.TargetGroupBinding{
    .{ .namespace = "payments", .name = "k8s-payments-paymenta-5e1f0c", .service = "payments-api", .service_port = "80", .target_group_arn = pay_tg_arn, .target_type = "ip" },
    .{ .namespace = "checkout", .name = "k8s-checkout-checkout-a1b2c3", .service = "checkout-web", .service_port = "80", .target_group_arn = chk_tg_arn, .target_type = "ip" },
};

const prod_autoscalers = [_]km.Autoscaler{
    .{ .kind = "HorizontalPodAutoscaler", .namespace = "payments", .name = "payments-api", .target = "Deployment/payments-api", .current = "3", .desired = "3", .min_replicas = 2, .max_replicas = 3, .metric = "cpu", .current_percent = 88, .target_percent = 70, .current_replicas = 3 },
    .{ .kind = "HorizontalPodAutoscaler", .namespace = "checkout", .name = "checkout-web", .target = "Deployment/checkout-web", .current = "2", .desired = "2", .min_replicas = 2, .max_replicas = 6, .metric = "cpu", .current_percent = 41, .target_percent = 70, .current_replicas = 2 },
};

const prod_configmaps = [_]km.ConfigMap{
    .{ .namespace = "payments", .name = "payments-config", .created_at = "", .key_count = 6 },
    .{ .namespace = "payments", .name = "ledger-config", .created_at = "", .key_count = 4 },
    .{ .namespace = "checkout", .name = "checkout-flags", .created_at = "", .key_count = 12 },
};
const prod_secrets = [_]km.Secret{
    .{ .namespace = "payments", .name = "payments-db", .secret_type = "Opaque", .created_at = "", .key_count = 3 },
    .{ .namespace = "payments", .name = "ledger-queue", .secret_type = "Opaque", .created_at = "", .key_count = 2 },
    .{ .namespace = "checkout", .name = "cart-cache-auth", .secret_type = "Opaque", .created_at = "", .key_count = 1 },
};
const prod_storage = [_]km.Storage{
    .{ .kind = "PersistentVolumeClaim", .namespace = "checkout", .name = "data-cart-cache-0", .status = "Bound", .capacity = "10Gi", .storage_class = "gp3", .claim = "pvc-1f0e" },
};

// ---- AWS inventory --------------------------------------------------------
const lb_certs = [_]am.ListenerCertificate{.{ .arn = cert_arn }};
const prod_lbs = [_]am.LoadBalancer{.{ .arn = lb_arn, .name = "k8s-prodpublic-9c1a4e", .dns_name = lb_dns, .scheme = "internet-facing", .load_balancer_type = "application", .vpc_id = "vpc-0a71" }};
const prod_listeners = [_]am.Listener{.{ .arn = https_listener_arn, .load_balancer_arn = lb_arn, .port = 443, .protocol = "HTTPS", .certificates = &lb_certs }};

const pay_host_vals = [_][]const u8{"api.kuberdev.dev"};
const pay_path_vals = [_][]const u8{"/pay/*"};
const shop_host_vals = [_][]const u8{"shop.kuberdev.dev"};
const shop_path_vals = [_][]const u8{"/*"};
const pay_conditions = [_]am.ListenerCondition{
    .{ .field = "host-header", .host_header_values = &pay_host_vals },
    .{ .field = "path-pattern", .path_patterns = &pay_path_vals },
};
const shop_conditions = [_]am.ListenerCondition{
    .{ .field = "host-header", .host_header_values = &shop_host_vals },
    .{ .field = "path-pattern", .path_patterns = &shop_path_vals },
};
const pay_actions = [_]am.ListenerAction{.{ .action_type = "forward", .target_group_arn = pay_tg_arn }};
const shop_actions = [_]am.ListenerAction{.{ .action_type = "forward", .target_group_arn = chk_tg_arn }};
const prod_rules = [_]am.ListenerRule{
    .{ .arn = pay_rule_arn, .priority = "3", .conditions = &pay_conditions, .actions = &pay_actions },
    .{ .arn = shop_rule_arn, .priority = "5", .conditions = &shop_conditions, .actions = &shop_actions },
};

const pay_tg_lbs = [_][]const u8{lb_arn};
const prod_tgs = [_]am.TargetGroup{
    .{ .arn = pay_tg_arn, .name = "k8s-payments-paymenta-5e1f0c", .protocol = "HTTP", .port = 8080, .target_type = "ip", .load_balancer_arns = &pay_tg_lbs },
    .{ .arn = chk_tg_arn, .name = "k8s-checkout-checkout-a1b2c3", .protocol = "HTTP", .port = 3000, .target_type = "ip", .load_balancer_arns = &pay_tg_lbs },
};
const prod_health = [_]am.TargetHealth{
    .{ .target_group_arn = pay_tg_arn, .target_id = "10.40.12.5", .state = "healthy" },
    .{ .target_group_arn = pay_tg_arn, .target_id = "10.40.21.9", .state = "healthy" },
    .{ .target_group_arn = pay_tg_arn, .target_id = "10.40.17.52", .state = "unhealthy" },
    .{ .target_group_arn = chk_tg_arn, .target_id = "10.40.21.20", .state = "healthy" },
    .{ .target_group_arn = chk_tg_arn, .target_id = "10.40.13.20", .state = "healthy" },
};
const prod_certs = [_]am.CertificateSummary{
    .{ .arn = cert_arn, .domain_name = "*.kuberdev.dev", .status = "ISSUED", .renewal_eligibility = "PENDING_VALIDATION", .not_after = "2026-01-13T00:00:00Z" },
};
const prod_vpcs = [_]am.Vpc{.{ .id = "vpc-0a71", .name = "vpc-0a71", .cidr_block = "10.40.0.0/16" }};
const prod_subnets = [_]am.Subnet{
    .{ .id = "subnet-0c1a", .vpc_id = "vpc-0a71", .cidr_block = "10.40.12.0/22", .availability_zone = "us-east-1a", .available_ip_address_count = 212 },
    .{ .id = "subnet-0d2b", .vpc_id = "vpc-0a71", .cidr_block = "10.40.16.0/22", .availability_zone = "us-east-1b", .available_ip_address_count = 18 },
    .{ .id = "subnet-0e3c", .vpc_id = "vpc-0a71", .cidr_block = "10.40.20.0/22", .availability_zone = "us-east-1c", .available_ip_address_count = 640 },
};
const waf_resources = [_][]const u8{lb_arn};
const prod_wafs = [_]am.WebAcl{.{ .name = "prod-edge-acl", .scope = "REGIONAL", .rule_count = 14, .resource_arns = &waf_resources }};
const prod_records = [_]am.ResourceRecord{
    .{ .zone_id = "Z1", .zone_name = "kuberdev.dev", .name = "api.kuberdev.dev", .record_type = "A", .target = lb_dns, .alias = true },
    .{ .zone_id = "Z1", .zone_name = "kuberdev.dev", .name = "shop.kuberdev.dev", .record_type = "A", .target = lb_dns, .alias = true },
};

fn prodKube() kubernetes.Snapshot {
    var s = kubernetes.Snapshot.init(std.testing.allocator);
    s.current_context = "prod-use1";
    s.loaded_at_unix = now_unix;
    s.namespace_items = &prod_namespaces;
    s.node_items = &prod_nodes;
    s.pod_items = &prod_pods;
    s.network_items = &prod_network;
    s.workload_items = &prod_workloads;
    s.ingress_items = &prod_ingresses;
    s.endpoint_slice_items = &prod_slices;
    s.target_group_binding_items = &prod_tgb;
    s.autoscaler_items = &prod_autoscalers;
    s.config_map_items = &prod_configmaps;
    s.secret_items = &prod_secrets;
    s.storage_items = &prod_storage;
    s.node_metrics = &prod_node_metrics;
    s.pod_metrics = &prod_pod_metrics;
    return s;
}

fn prodCloud() aws.Snapshot {
    var s = aws.Snapshot.init(std.testing.allocator);
    s.region = "us-east-1";
    s.inventory = .{
        .region = "us-east-1",
        .load_balancers = &prod_lbs,
        .listeners = &prod_listeners,
        .listener_rules = &prod_rules,
        .target_groups = &prod_tgs,
        .target_health = &prod_health,
        .certificates = &prod_certs,
        .vpcs = &prod_vpcs,
        .subnets = &prod_subnets,
        .web_acls = &prod_wafs,
        .records = &prod_records,
    };
    return s;
}

// ---- Assertion helpers ----------------------------------------------------
fn nodeByIdxId(g: *const topo.Graph, id: []const u8) ?*const topo.Node {
    const i = g.find(id) orelse return null;
    return &g.nodes[i];
}

fn edgeBetween(g: *const topo.Graph, a_id: []const u8, b_id: []const u8) ?topo.Edge {
    const ai = g.find(a_id) orelse return null;
    const bi = g.find(b_id) orelse return null;
    for (g.edges) |e| if (e.a == ai and e.b == bi) return e;
    return null;
}

fn issueById(g: *const topo.Graph, id: []const u8) ?topo.Issue {
    for (g.issues) |i| if (std.mem.eql(u8, i.id, id)) return i;
    return null;
}

fn checkLayout(g: *const topo.Graph) !void {
    const a = std.testing.allocator;
    var groups = std.AutoHashMap(u16, std.ArrayList(f32)).init(a);
    defer {
        var it = groups.valueIterator();
        while (it.next()) |list| list.deinit(a);
        groups.deinit();
    }
    for (g.nodes) |n| {
        const key: u16 = (@as(u16, @intFromEnum(n.lane)) << 8) | n.col;
        const gop = try groups.getOrPut(key);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(a, n.y);
    }
    var it = groups.valueIterator();
    while (it.next()) |list| {
        std.mem.sort(f32, list.items, {}, std.sort.asc(f32));
        var i: usize = 1;
        while (i < list.items.len) : (i += 1) {
            const gap = list.items[i] - list.items[i - 1];
            try std.testing.expect(gap >= topo.row_h - 0.5);
        }
    }
}

test "prod-use1 builds the whole chain with the right ids, columns and lanes" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();

    // Column + lane of each hop on the main chain.
    const Expect = struct { id: []const u8, col: u8, lane: topo.Lane, stage: topo.Stage };
    const expects = [_]Expect{
        .{ .id = "ns:payments", .col = 0, .lane = .main, .stage = .ns },
        .{ .id = "wl:payments/payments-api", .col = 1, .lane = .main, .stage = .wl },
        .{ .id = "pod:payments/payments-api-7d9f-qq4c", .col = 2, .lane = .main, .stage = .pod },
        .{ .id = "svc:payments/payments-api", .col = 3, .lane = .main, .stage = .svc },
        .{ .id = "eps:payments/payments-api", .col = 4, .lane = .main, .stage = .eps },
        .{ .id = "ing:payments/payments", .col = 5, .lane = .main, .stage = .ing },
        .{ .id = "tg:k8s-payments-paymenta-5e1f0c", .col = 6, .lane = .main, .stage = .tg },
        .{ .id = "rule:payments/payments/pay/*", .col = 7, .lane = .main, .stage = .rule },
        .{ .id = "alb:k8s-prodpublic-9c1a4e", .col = 8, .lane = .main, .stage = .alb },
        .{ .id = "dns:api.kuberdev.dev", .col = 9, .lane = .main, .stage = .dns },
        .{ .id = "node:ip-10-40-17-88", .col = 2, .lane = .infra, .stage = .node },
        .{ .id = "subnet:subnet-0d2b", .col = 3, .lane = .infra, .stage = .net },
        .{ .id = "vpc:vpc-0a71", .col = 4, .lane = .infra, .stage = .net },
        .{ .id = "hpa:payments/payments-api", .col = 1, .lane = .cfg, .stage = .none },
        .{ .id = "cm:payments/payments-config", .col = 2, .lane = .cfg, .stage = .none },
        .{ .id = "secret:payments/payments-db", .col = 2, .lane = .cfg, .stage = .none },
        .{ .id = "pvc:checkout/data-cart-cache-0", .col = 3, .lane = .cfg, .stage = .none },
        .{ .id = "cert:*.kuberdev.dev", .col = 7, .lane = .cfg, .stage = .none },
        .{ .id = "waf:prod-edge-acl", .col = 8, .lane = .cfg, .stage = .none },
    };
    for (expects) |e| {
        const n = nodeByIdxId(&g, e.id) orelse {
            std.debug.print("missing node {s}\n", .{e.id});
            return error.MissingNode;
        };
        try std.testing.expectEqual(e.col, n.col);
        try std.testing.expectEqual(e.lane, n.lane);
        try std.testing.expectEqual(e.stage, n.stage);
    }

    // Workload kind label survives even though the icon kind is a Deployment.
    const cart = nodeByIdxId(&g, "wl:checkout/cart-cache").?;
    try std.testing.expectEqual(topo.Kind.statefulset, cart.kind);

    // Evidence on key edges.
    try std.testing.expect(edgeBetween(&g, "ns:payments", "wl:payments/payments-api") != null);
    const pod_svc = edgeBetween(&g, "pod:payments/payments-api-7d9f-qq4c", "svc:payments/payments-api").?;
    try std.testing.expect(std.mem.indexOf(u8, pod_svc.evidence, "endpoint NotReady") != null);
    try std.testing.expectEqual(topo.Sev.crit, pod_svc.sev); // 'from' takes the pod's state
    const ing_tg = edgeBetween(&g, "ing:payments/payments", "tg:k8s-payments-paymenta-5e1f0c").?;
    try std.testing.expect(std.mem.indexOf(u8, ing_tg.evidence, "TargetGroupBinding k8s-payments-paymenta-5e1f0c") != null);
    const rule_alb = edgeBetween(&g, "rule:payments/payments/pay/*", "alb:k8s-prodpublic-9c1a4e").?;
    try std.testing.expect(std.mem.indexOf(u8, rule_alb.evidence, "HTTPS:443") != null);
    try std.testing.expect(edgeBetween(&g, "cert:*.kuberdev.dev", "alb:k8s-prodpublic-9c1a4e") != null);
    try std.testing.expect(edgeBetween(&g, "waf:prod-edge-acl", "alb:k8s-prodpublic-9c1a4e") != null);
    try std.testing.expect(edgeBetween(&g, "alb:k8s-prodpublic-9c1a4e", "dns:api.kuberdev.dev") != null);
    try std.testing.expect(edgeBetween(&g, "alb:k8s-prodpublic-9c1a4e", "dns:shop.kuberdev.dev") != null);

    // Placement chain and HPA direction.
    try std.testing.expect(edgeBetween(&g, "pod:payments/payments-api-7d9f-qq4c", "node:ip-10-40-17-88") != null);
    try std.testing.expect(edgeBetween(&g, "node:ip-10-40-17-88", "subnet:subnet-0d2b") != null);
    try std.testing.expect(edgeBetween(&g, "subnet:subnet-0d2b", "vpc:vpc-0a71") != null);
    try std.testing.expect(edgeBetween(&g, "hpa:payments/payments-api", "wl:payments/payments-api") != null);

    try checkLayout(&g);
}

test "prod-use1 unresolved cart-api placeholder has an unk edge" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();

    const ph = nodeByIdxId(&g, "svc:checkout/cart-api").?;
    try std.testing.expect(ph.unresolved);
    try std.testing.expectEqual(topo.Sev.unk, ph.sev);
    try std.testing.expectEqual(@as(u8, 3), ph.col);
    const e = edgeBetween(&g, "svc:checkout/cart-api", "ing:checkout/shop").?;
    try std.testing.expectEqual(topo.Sev.unk, e.sev);
    try std.testing.expect(std.mem.indexOf(u8, e.evidence, "does not exist") != null);
}

test "prod-use1 node and endpoint states" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();

    try std.testing.expectEqual(topo.Sev.crit, nodeByIdxId(&g, "pod:payments/payments-api-7d9f-qq4c").?.sev);
    try std.testing.expectEqual(topo.Sev.ok, nodeByIdxId(&g, "pod:payments/payments-api-7d9f-x2kq").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "wl:payments/payments-api").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "svc:payments/payments-api").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "eps:payments/payments-api").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "node:ip-10-40-17-88").?.sev);
    try std.testing.expectEqual(topo.Sev.ok, nodeByIdxId(&g, "node:ip-10-40-12-31").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "subnet:subnet-0d2b").?.sev);
    try std.testing.expectEqual(topo.Sev.ok, nodeByIdxId(&g, "subnet:subnet-0e3c").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "cert:*.kuberdev.dev").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "ing:checkout/shop").?.sev);
    try std.testing.expectEqual(topo.Sev.warn, nodeByIdxId(&g, "tg:k8s-payments-paymenta-5e1f0c").?.sev);
    // Namespace = worst of its pods.
    try std.testing.expectEqual(topo.Sev.crit, nodeByIdxId(&g, "ns:payments").?.sev);
    try std.testing.expectEqual(topo.Sev.ok, nodeByIdxId(&g, "ns:platform").?.sev);
    // The crit pod reports its reason instead of metrics.
    try std.testing.expect(std.mem.indexOf(u8, nodeByIdxId(&g, "pod:payments/payments-api-7d9f-qq4c").?.sub, "OOMKilled") != null);
    // Secret never exposes values.
    try std.testing.expect(std.mem.indexOf(u8, nodeByIdxId(&g, "secret:payments/payments-db").?.sub, "values not read") != null);
}

test "prod-use1 issues: OOM root/path plus hpa, node, subnet, cert, ingress" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();

    // Six issues, most severe first, and no separate eps/tg issue (explained by the OOM pod).
    try std.testing.expectEqual(@as(usize, 6), g.issues.len);
    try std.testing.expectEqual(topo.Sev.crit, g.issues[0].sev);

    const oom = issueById(&g, "crash:payments/payments-api").?;
    try std.testing.expectEqual(topo.Sev.crit, oom.sev);
    try std.testing.expectEqual(g.find("pod:payments/payments-api-7d9f-qq4c").?, oom.root);
    const want_path = [_][]const u8{
        "ns:payments",
        "wl:payments/payments-api",
        "pod:payments/payments-api-7d9f-qq4c",
        "svc:payments/payments-api",
        "eps:payments/payments-api",
        "ing:payments/payments",
        "tg:k8s-payments-paymenta-5e1f0c",
        "rule:payments/payments/pay/*",
        "alb:k8s-prodpublic-9c1a4e",
        "dns:api.kuberdev.dev",
        "node:ip-10-40-17-88",
    };
    try std.testing.expectEqual(want_path.len, oom.path.len);
    for (want_path, 0..) |id, i| try std.testing.expectEqualStrings(id, g.nodes[oom.path[i]].id);

    const hpa = issueById(&g, "hpa:payments/payments-api").?;
    try std.testing.expectEqual(g.find("hpa:payments/payments-api").?, hpa.root);

    const node = issueById(&g, "node:ip-10-40-17-88").?;
    try std.testing.expectEqual(g.find("node:ip-10-40-17-88").?, node.root);
    // The node issue path ends at its subnet.
    try std.testing.expectEqualStrings("subnet:subnet-0d2b", g.nodes[node.path[node.path.len - 1]].id);

    const ips = issueById(&g, "ips:subnet-0d2b").?;
    try std.testing.expectEqual(g.find("subnet:subnet-0d2b").?, ips.root);
    try std.testing.expectEqualStrings("vpc:vpc-0a71", g.nodes[ips.path[ips.path.len - 1]].id);

    const cert = issueById(&g, "cert:*.kuberdev.dev").?;
    try std.testing.expectEqual(g.find("cert:*.kuberdev.dev").?, cert.root);

    const ing = issueById(&g, "ingress:checkout/shop").?;
    try std.testing.expectEqual(g.find("ing:checkout/shop").?, ing.root);
    try std.testing.expectEqualStrings("svc:checkout/cart-api", g.nodes[ing.path[0]].id);
}

test "scope filtering keeps payments and the AWS edge it reaches, drops other namespaces" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "payments", now_unix);
    defer g.deinit();

    try std.testing.expect(g.find("ns:payments") != null);
    try std.testing.expect(g.find("ns:checkout") == null);
    try std.testing.expect(g.find("ns:platform") == null);
    try std.testing.expect(g.find("svc:checkout/cart-api") == null);
    // AWS edge reached from payments is present.
    try std.testing.expect(g.find("tg:k8s-payments-paymenta-5e1f0c") != null);
    try std.testing.expect(g.find("alb:k8s-prodpublic-9c1a4e") != null);
    try std.testing.expect(g.find("vpc:vpc-0a71") != null);
    // Checkout's target group is not.
    try std.testing.expect(g.find("tg:k8s-checkout-checkout-a1b2c3") == null);
    // Only payments-scoped issues survive (OOM, HPA, node, subnet, cert). No shop ingress issue.
    try std.testing.expect(issueById(&g, "ingress:checkout/shop") == null);
    try std.testing.expect(issueById(&g, "crash:payments/payments-api") != null);

    try checkLayout(&g);
}

test "an empty snapshot builds an empty graph" {
    const a = std.testing.allocator;
    var kube = kubernetes.Snapshot.init(a);
    defer kube.deinit();
    var cloud = aws.Snapshot.init(a);
    defer cloud.deinit();
    var g = try topo.build(a, &kube, &cloud, "");
    defer g.deinit();
    try std.testing.expectEqual(@as(usize, 0), g.nodes.len);
    try std.testing.expectEqual(@as(usize, 0), g.edges.len);
    try std.testing.expectEqual(@as(usize, 0), g.issues.len);
}

test "synthetic 3000-pod / 100-namespace snapshot builds fast and keeps invariants" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const sa = arena.allocator();

    const ns_count = 100;
    const deploys_per_ns = 3;
    const pods_per_deploy = 10;
    const node_count = 100;

    var namespaces: std.ArrayList(km.Namespace) = .empty;
    var nodes: std.ArrayList(km.Node) = .empty;
    var node_metrics: std.ArrayList(km.NodeMetric) = .empty;
    var workloads: std.ArrayList(km.Workload) = .empty;
    var pods: std.ArrayList(km.Pod) = .empty;
    var network: std.ArrayList(km.Network) = .empty;
    var slices: std.ArrayList(km.EndpointSlice) = .empty;

    for (0..node_count) |i| {
        const name = try std.fmt.allocPrint(sa, "ip-10-0-{d}-{d}", .{ i / 256, i % 256 });
        const ip = try std.fmt.allocPrint(sa, "10.0.{d}.{d}", .{ i / 256, i % 256 });
        try nodes.append(sa, .{ .name = name, .ready = true, .kubelet_version = "v1.30", .os_image = "AL2", .architecture = "arm64", .provider_id = "", .internal_ip = ip, .created_at = "", .zone = "us-east-1a", .instance_type = "m6i.large", .pods_capacity = 110 });
        try node_metrics.append(sa, .{ .name = name, .cpu_millicores = 0, .cpu_percent = 40, .memory_bytes = 0, .memory_percent = 50 });
    }

    var pod_i: usize = 0;
    for (0..ns_count) |n| {
        const ns = try std.fmt.allocPrint(sa, "ns-{d:0>3}", .{n});
        try namespaces.append(sa, .{ .name = ns, .phase = "Active", .created_at = "" });
        for (0..deploys_per_ns) |d| {
            const dname = try std.fmt.allocPrint(sa, "app-{d}", .{d});
            const rsname = try std.fmt.allocPrint(sa, "app-{d}-5c8b", .{d});
            try workloads.append(sa, wl("Deployment", ns, dname, pods_per_deploy, "img:1"));
            try workloads.append(sa, rs(ns, rsname, dname));
            const sel = try sa.dupe(km.Label, &.{.{ .key = "app", .value = dname }});
            try network.append(sa, .{ .kind = "Service", .namespace = ns, .name = dname, .exposure = "ClusterIP", .endpoint = "172.20.0.1", .ports = &port80, .selectors = sel });

            var slice_pods: std.ArrayList([]const u8) = .empty;
            var slice_ready: std.ArrayList(bool) = .empty;
            for (0..pods_per_deploy) |p| {
                const pname = try std.fmt.allocPrint(sa, "{s}-{d}-{d}", .{ dname, n, p });
                const node_name = nodes.items[pod_i % node_count].name;
                var pod = mkPod(ns, pname, "ReplicaSet", rsname, node_name, "10.1.0.1", sel, &.{}, &.{}, &.{}, .ok);
                pod.labels = sel;
                try pods.append(sa, pod);
                try slice_pods.append(sa, pname);
                try slice_ready.append(sa, true);
                pod_i += 1;
            }
            try slices.append(sa, .{ .namespace = ns, .name = try std.fmt.allocPrint(sa, "{s}-slice", .{dname}), .service = dname, .ready = pods_per_deploy, .total = pods_per_deploy, .pods = slice_pods.items, .pods_ready = slice_ready.items });
        }
    }

    var kube = kubernetes.Snapshot.init(a);
    defer kube.deinit();
    kube.current_context = "synthetic";
    kube.loaded_at_unix = now_unix;
    kube.namespace_items = namespaces.items;
    kube.node_items = nodes.items;
    kube.node_metrics = node_metrics.items;
    kube.pod_items = pods.items;
    kube.workload_items = workloads.items;
    kube.network_items = network.items;
    kube.endpoint_slice_items = slices.items;

    var cloud = aws.Snapshot.init(a);
    defer cloud.deinit();

    const io = std.testing.io;
    const t0 = std.Io.Timestamp.now(io, .awake);
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();
    const t1 = std.Io.Timestamp.now(io, .awake);
    const us = t0.durationTo(t1).toMicroseconds();

    std.debug.print(
        "\n[topology] synthetic {d} pods / {d} namespaces -> {d} nodes, {d} edges in {d} us ({d} ms)\n",
        .{ pods.items.len, ns_count, g.nodes.len, g.edges.len, us, @divTrunc(us, 1000) },
    );

    try std.testing.expect(pods.items.len == 3000);
    try std.testing.expect(g.nodes.len > 3000);
    // Sanity: a known namespace and one of its services resolved.
    try std.testing.expect(g.find("ns:ns-042") != null);
    try std.testing.expect(g.find("svc:ns-042/app-1") != null);
    try checkLayout(&g);

    // The chain view never shows this whole: it starts as the 100 namespaces.
    var sh: chain.Shown = .{};
    defer sh.deinit(a);
    try chain.buildHops(&sh, a, &g);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(@as(usize, ns_count), sh.count);
    try std.testing.expectEqual(@as(usize, 0), sh.links);

    // Opening a namespace shows its own next hop, and nothing of any other namespace.
    const ns = g.find("ns:ns-042").?;
    sh.toggle(a, "ns:ns-042", false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(ns_count + @as(usize, sh.info[ns].next), sh.count);
    try std.testing.expect(sh.info[ns].next >= deploys_per_ns);
    try std.testing.expect(sh.isOn(g.find("wl:ns-042/app-1").?));
    try std.testing.expect(!sh.isOn(g.find("pod:ns-042/app-1-42-0").?));
    for (g.nodes, 0..) |*n, i| if (sh.isOn(@intCast(i)) and n.stage != .ns) try std.testing.expectEqualStrings("ns-042", n.namespace);
    try checkShown(&g, &sh);

    // One hop further: the workload's 10 pods. Closing the namespace hides them with it, and
    // opening it again brings the workload back as it was left.
    sh.toggle(a, "wl:ns-042/app-1", false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(g.find("pod:ns-042/app-1-42-0").?));
    try std.testing.expect(sh.isOn(g.find("pod:ns-042/app-1-42-9").?));
    try checkShown(&g, &sh);
    sh.toggle(a, "ns:ns-042", false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(@as(usize, ns_count), sh.count);
    sh.toggle(a, "ns:ns-042", false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(g.find("pod:ns-042/app-1-42-0").?));

    // A node shared by two open routes is shown once, and stays while either is open.
    sh.closeAll(a);
    const node = g.find("node:ip-10-0-0-7").?;
    const on_node = sh.prev.of(node);
    try std.testing.expectEqual(@as(usize, 30), on_node.len);
    const p0 = g.nodes[on_node[0]].id;
    const p1 = g.nodes[on_node[1]].id;
    sh.pin(a, p0);
    sh.pin(a, p1);
    sh.toggle(a, p0, false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(node));
    const with_one = sh.count;
    sh.toggle(a, p1, false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(node));
    try std.testing.expect(sh.count >= with_one);
    try checkShown(&g, &sh);
    sh.toggle(a, p0, false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(node));
    sh.toggle(a, p1, false);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(!sh.isOn(node));

    // A hop of 30 shows 24 and a "+ 6 more" card; taking the card shows the rest.
    sh.closeAll(a);
    sh.pin(a, "node:ip-10-0-0-7");
    sh.toggle(a, "node:ip-10-0-0-7", true);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(@as(usize, ns_count + 1 + chain.hop_step), sh.count);
    try std.testing.expectEqual(@as(usize, 1), sh.more.items.len);
    try std.testing.expectEqual(@as(u32, 6), sh.more.items[0].hidden);
    try std.testing.expectEqual(@as(u32, 6), sh.info[node].prev_hidden);
    try checkShown(&g, &sh);
    sh.open_up.getPtr("node:ip-10-0-0-7").?.* += chain.hop_step;
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(@as(usize, ns_count + 1 + 30), sh.count);
    try std.testing.expectEqual(@as(usize, 0), sh.more.items.len);

    // With the placement layer off the node is not shown, pinned or not.
    try chain.derive(&sh, a, &g, .{ .layers = .{ .infra = false } });
    try std.testing.expect(!sh.isOn(node));
}

/// What the chain view shows is laid out without overlaps, and every link between two shown
/// nodes in different columns runs left to right.
fn checkShown(g: *const topo.Graph, sh: *const chain.Shown) !void {
    var seen: std.AutoHashMapUnmanaged([2]i32, void) = .empty;
    defer seen.deinit(std.testing.allocator);
    var count: usize = 0;
    for (g.nodes, 0..) |*n, i| if (sh.isOn(@intCast(i))) {
        count += 1;
        const slot = try seen.getOrPut(std.testing.allocator, .{ @intFromFloat(n.x), @intFromFloat(n.y) });
        try std.testing.expect(!slot.found_existing);
        try std.testing.expectEqual(@as(f32, @floatFromInt(sh.col[i])) * topo.col_w, n.x);
        try std.testing.expectEqual(@mod(n.y, topo.row_h), 0);
    };
    try std.testing.expectEqual(sh.count, count);
    for (0..g.nodes.len) |i| for (sh.next.of(@intCast(i))) |m| try std.testing.expect(sh.col[m] > sh.col[i]);
}

test "prod-use1: a traced issue is shown as its own route, and a searched object with its way in" {
    const a = std.testing.allocator;
    const kube = prodKube();
    const cloud = prodCloud();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();
    var sh: chain.Shown = .{};
    defer sh.deinit(a);
    try chain.buildHops(&sh, a, &g);
    try chain.derive(&sh, a, &g, .{});
    var roots: usize = 0;
    for (g.nodes) |*n| if (n.stage == .ns) {
        roots += 1;
    };
    try std.testing.expectEqual(roots, sh.count);

    // The issue's path is pinned: exactly its nodes join the namespaces, in one row.
    const oom = issueById(&g, "crash:payments/payments-api").?;
    var extra: usize = 0;
    for (oom.path) |i| {
        sh.pin(a, g.nodes[i].id);
        if (g.nodes[i].stage != .ns) extra += 1;
    }
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(roots + extra, sh.count);
    for (oom.path) |i| try std.testing.expect(sh.isOn(i));
    const y = g.nodes[oom.path[0]].y;
    for (oom.path) |i| if (g.nodes[i].lane == .main) try std.testing.expectEqual(y, g.nodes[i].y);
    try checkShown(&g, &sh);

    // Clearing the trace hides it again; nothing was opened.
    sh.unpinAll(a);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expectEqual(roots, sh.count);

    // A search hit deep in the chain comes with the way to it from its namespace.
    const alb = g.find("alb:k8s-prodpublic-9c1a4e").?;
    chain.pinPath(&sh, a, &g, alb);
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(alb));
    try std.testing.expect(sh.count > roots + 4);
    try std.testing.expect(sh.links >= sh.count - roots - 1);
    try checkShown(&g, &sh);

    // The attachments of the load balancer (certificate, WAF) open from it, to its right.
    sh.toggle(a, "alb:k8s-prodpublic-9c1a4e", false);
    try chain.derive(&sh, a, &g, .{});
    const cert = g.find("cert:*.kuberdev.dev").?;
    try std.testing.expect(sh.isOn(cert));
    try std.testing.expect(g.nodes[cert].x > g.nodes[alb].x);

    // Double-click on a namespace: one route opened hop by hop to the edge.
    sh.closeAll(a);
    chain.openRoute(&sh, a, &g, g.find("ns:payments").?, .{});
    try chain.derive(&sh, a, &g, .{});
    try std.testing.expect(sh.isOn(g.find("wl:payments/payments-api").?));
    try std.testing.expect(sh.isOn(alb));
    try std.testing.expect(sh.count < g.nodes.len);
    try checkShown(&g, &sh);
}

test "issues carry what Kubernetes says; pending pods, empty workloads and NotReady nodes are issues" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();

    var pods: [prod_pods.len + 1]km.Pod = undefined;
    @memcpy(pods[0..prod_pods.len], &prod_pods);
    for (&pods) |*p| if (std.mem.eql(u8, p.name, "payments-api-7d9f-qq4c")) {
        p.status_container = "api";
        p.status_message = "back-off 5m0s restarting failed container=api";
        p.exit_code = 137;
        p.exit_reason = "OOMKilled";
        p.exit_container = "api";
    };
    var pending = mkPod("checkout", "checkout-web-66f4-p3cc", "ReplicaSet", "checkout-web-66f4", "", "", &lbl_chk, &ref_chk_cm, &.{}, &.{}, .ok);
    pending.phase = "Pending";
    pending.ready_containers = 0;
    pending.status_reason = "Unschedulable";
    pending.status_message = "0/4 nodes are available: 4 Insufficient cpu.";
    pods[prod_pods.len] = pending;
    kube.pod_items = &pods;

    var nodes = prod_nodes;
    nodes[3].ready = false;
    nodes[3].ready_reason = "NodeStatusUnknown";
    nodes[3].ready_message = "Kubelet stopped posting node status.";
    kube.node_items = &nodes;

    var workloads: [prod_workloads.len + 1]km.Workload = undefined;
    @memcpy(workloads[0..prod_workloads.len], &prod_workloads);
    workloads[prod_workloads.len] = wl("Deployment", "checkout", "search", 2, "ghcr.io/kuberdev/search:1.0.0");
    kube.workload_items = &workloads;

    const events = [_]km.Event{
        .{ .namespace = "payments", .name = "e1", .event_type = "Warning", .reason = "BackOff", .object_kind = "Pod", .object_namespace = "payments", .object_name = "payments-api-7d9f-qq4c", .message = "Back-off restarting failed container api", .last_seen = "2026-01-01T00:00:00Z", .count = 12 },
        .{ .namespace = "checkout", .name = "e2", .event_type = "Warning", .reason = "FailedCreate", .object_kind = "ReplicaSet", .object_namespace = "checkout", .object_name = "search-5f5f", .message = "pods \"search-5f5f-\" is forbidden: exceeded quota: compute", .last_seen = "2026-01-01T00:00:00Z" },
    };
    kube.event_items = &events;

    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();
    const has = struct {
        fn f(text: []const u8, part: []const u8) bool {
            return std.mem.indexOf(u8, text, part) != null;
        }
    }.f;

    const crash = issueById(&g, "crash:payments/payments-api").?;
    try std.testing.expect(has(crash.detail, "CrashLoopBackOff in container api"));
    try std.testing.expect(has(crash.detail, "Message: back-off 5m0s"));
    try std.testing.expect(has(crash.detail, "Last exit: code 137, killed by SIGKILL"));
    try std.testing.expect(has(crash.detail, "Event BackOff ×12: Back-off restarting"));
    try std.testing.expect(has(nodeByIdxId(&g, "pod:payments/payments-api-7d9f-qq4c").?.sub, "exit 137"));

    const pend = issueById(&g, "pending:checkout/checkout-web").?;
    try std.testing.expectEqual(topo.Sev.warn, pend.sev);
    try std.testing.expect(has(pend.title, "Pending · Unschedulable"));
    try std.testing.expect(has(pend.detail, "4 Insufficient cpu"));

    const down = issueById(&g, "down:checkout/search").?;
    try std.testing.expectEqual(topo.Sev.crit, down.sev);
    try std.testing.expect(has(down.detail, "No pods exist"));
    try std.testing.expect(has(down.detail, "exceeded quota: compute"));
    try std.testing.expect(has(nodeByIdxId(&g, "wl:checkout/search").?.end, "none exist"));

    const node = issueById(&g, "node:ip-10-40-13-9").?;
    try std.testing.expect(has(node.title, "NotReady · NodeStatusUnknown"));
    try std.testing.expect(has(node.detail, "Kubelet stopped posting node status."));
}

test "the chain says why it stops" {
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();

    // Without AWS data an Ingress cannot reach its target group.
    var no_aws = aws.Snapshot.init(a);
    defer no_aws.deinit();
    var g = try topo.buildAt(a, &kube, &no_aws, "", now_unix);
    defer g.deinit();
    try std.testing.expect(std.mem.indexOf(u8, nodeByIdxId(&g, "ing:payments/payments").?.end, "AWS data is not loaded") != null);

    // With it, a Service no Ingress uses ends inside the cluster, and linked hops have no reason.
    var cloud = prodCloud();
    defer cloud.deinit();
    var g2 = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g2.deinit();
    try std.testing.expectEqualStrings("", nodeByIdxId(&g2, "svc:checkout/cart-cache").?.end);
    try std.testing.expect(std.mem.indexOf(u8, nodeByIdxId(&g2, "eps:checkout/cart-cache").?.end, "No Ingress") != null);
    try std.testing.expectEqualStrings("", nodeByIdxId(&g2, "ing:payments/payments").?.end);
    try std.testing.expectEqualStrings("", nodeByIdxId(&g2, "tg:k8s-payments-paymenta-5e1f0c").?.end);
}

test "prod-use1: the chain filter keeps chosen namespaces and states, and the way to them" {
    const a = std.testing.allocator;
    const kube = prodKube();
    const cloud = prodCloud();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();
    var sh: chain.Shown = .{};
    defer sh.deinit(a);
    try chain.buildHops(&sh, a, &g);

    // One namespace chosen: its card alone.
    const only_payments = [_][]const u8{"payments"};
    var f: chain.Filter = .{ .ns = &only_payments };
    try chain.derive(&sh, a, &g, f);
    try std.testing.expectEqual(@as(usize, 1), sh.count);
    try std.testing.expect(sh.isOn(g.find("ns:payments").?));

    // Failing: the workload with a failing pod shows, and inside it only that pod; the healthy
    // workload beside it does not, and the hop counts leave out what the filter hides.
    f.health = .{ .failing = true };
    sh.toggle(a, "ns:payments", false);
    sh.toggle(a, "wl:payments/payments-api", false);
    try chain.derive(&sh, a, &g, f);
    try std.testing.expect(sh.isOn(g.find("wl:payments/payments-api").?));
    try std.testing.expect(!sh.isOn(g.find("wl:payments/ledger-worker").?));
    try std.testing.expect(sh.isOn(g.find("pod:payments/payments-api-7d9f-qq4c").?));
    try std.testing.expect(!sh.isOn(g.find("pod:payments/payments-api-7d9f-x2kq").?));
    try std.testing.expectEqual(@as(u32, 1), sh.info[g.find("ns:payments").?].next);
    try checkShown(&g, &sh);

    // Healthy: the healthy workload too, and the healthy pods through the degraded one.
    f.health = .{ .healthy = true };
    try chain.derive(&sh, a, &g, f);
    try std.testing.expect(sh.isOn(g.find("wl:payments/ledger-worker").?));
    try std.testing.expect(sh.isOn(g.find("pod:payments/payments-api-7d9f-x2kq").?));

    // A traced route shows whatever the filter says.
    sh.pin(a, "svc:checkout/checkout-web");
    try chain.derive(&sh, a, &g, f);
    try std.testing.expect(sh.isOn(g.find("svc:checkout/checkout-web").?));
    try std.testing.expect(!sh.isOn(g.find("ns:checkout").?));

    // Nothing chosen: every namespace again.
    sh.closeAll(a);
    try chain.derive(&sh, a, &g, .{});
    var roots: usize = 0;
    for (g.nodes) |*n| if (n.stage == .ns) {
        roots += 1;
    };
    try std.testing.expectEqual(roots, sh.count);
}

test "prod-use1: Copy writes the failing pod and its issue as text" {
    const copy_text = @import("copy_text.zig");
    const a = std.testing.allocator;
    var kube = prodKube();
    defer kube.deinit();
    var cloud = prodCloud();
    defer cloud.deinit();
    var g = try topo.buildAt(a, &kube, &cloud, "", now_unix);
    defer g.deinit();

    const pod = try copy_text.object(a, &g, "pod:payments/payments-api-7d9f-qq4c", "prod-use1");
    defer a.free(pod);
    try std.testing.expect(std.mem.startsWith(u8, pod, "### Pod payments/payments-api-7d9f-qq4c · Failing\nKubernetes context: prod-use1 · hop 3 of the chain"));
    try std.testing.expect(std.mem.indexOf(u8, pod, "OOMKilled") != null);
    try std.testing.expect(std.mem.indexOf(u8, pod, "On issue paths:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, pod, "Links out:\n") != null);

    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try copy_text.issue(&out.writer, &g, &issueById(&g, "crash:payments/payments-api").?, "prod-use1");
    const text = out.written();
    try std.testing.expect(std.mem.startsWith(u8, text, "### Issue · Failing · "));
    try std.testing.expect(std.mem.indexOf(u8, text, "3. Pod payments/payments-api-7d9f-qq4c (where it breaks)") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\nImpact: ") != null);

    const off = try copy_text.object(a, &g, "cm:payments/not-there", "prod-use1");
    defer a.free(off);
    try std.testing.expectEqualStrings("cm:payments/not-there (Kubernetes context prod-use1; not on the chain)\n", off);
}
