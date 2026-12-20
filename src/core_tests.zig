const std = @import("std");
const kube = @import("kube_parser.zig");
const kube_model = @import("kube_model.zig");
const aws_parser = @import("aws_parser.zig");

test {
    // at-a-glance modules go here
    _ = @import("quantity.zig");
    _ = @import("command.zig");
    _ = @import("process.zig");
    _ = @import("kube_parser.zig");
    _ = @import("kubernetes.zig");
    _ = @import("teleport.zig");
    _ = @import("aws_parser.zig");
    _ = @import("aws.zig");
    // dashboards modules go here
    _ = @import("dashboards/schema.zig");
    _ = @import("dashboards/fmt.zig");
    _ = @import("dashboards/transform.zig");
    _ = @import("dashboards/query.zig");
    _ = @import("dashboards/view.zig");
    _ = @import("dashboards/store.zig");
    _ = @import("dashboards/prompt.zig");
    _ = @import("dashboards/examples_test.zig");
    _ = @import("dashboards/view_ext.zig");
    _ = @import("dashboards/insight.zig");
    _ = @import("dashboards/localtime.zig");
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

fn testArena() std.heap.ArenaAllocator {
    return .init(std.testing.allocator);
}

fn expectNames(expected: []const []const u8, actual: []const []const u8) !void {
    try expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try expectEqualStrings(e, a);
}

test "pods: status reasons, terminations, image and config, secret and claim references" {
    var arena = testArena();
    defer arena.deinit();
    const pods = try kube.pods(arena.allocator(), @embedFile("testdata/pods.json"));
    try expectEqual(@as(usize, 3), pods.len);
    const api = pods[0];
    try expectEqualStrings("CrashLoopBackOff", api.status_reason);
    try expectEqualStrings("OOMKilled", api.last_termination_reason);
    try expectEqualStrings("registry.example/api:1.4.2", api.image);
    try expectEqual(@as(usize, 8), api.restarts);
    try expect(api.oom_killed);
    try expectEqualStrings("ReplicaSet", api.owner_kind);
    try expectEqualStrings("api-7d9f", api.owner_name);
    try std.testing.expectApproxEqAbs(@as(f64, 1500), api.cpu_limit_millicores, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 640 * 1024 * 1024), api.memory_limit_bytes, 1);
    // kube-root-ca.crt from the service-account volume is left out; names are deduplicated.
    try expectNames(&.{ "api-config", "bundle-config", "api-env" }, api.config_refs);
    try expectNames(&.{ "api-tls", "bundle-secret", "db-credentials", "api-env-secret" }, api.secret_refs);
    try expectNames(&.{ "api-data", "api-7d9f-qq4c-scratch" }, api.claim_refs);
    try expectEqualStrings("Evicted", pods[1].status_reason);
    try expectEqualStrings("Unschedulable", pods[2].status_reason);
}

test "pods: the exact reason, container, message and last exit are kept" {
    var arena = testArena();
    defer arena.deinit();
    const pods = try kube.pods(arena.allocator(), @embedFile("testdata/pods.json"));
    const api = pods[0];
    try expectEqualStrings("api", api.status_container);
    try expectEqualStrings("back-off", api.status_message);
    // The newest exit of any container: api's OOMKill at 05:00, not the sidecar's error at 04:00.
    try expectEqual(@as(?i64, 137), api.exit_code);
    try expectEqualStrings("OOMKilled", api.exit_reason);
    try expectEqualStrings("api", api.exit_container);
    // A pod-level reason carries the pod's message; Unschedulable carries the scheduler's.
    try expectEqualStrings("", pods[1].status_container);
    try expectEqualStrings("The node was low on resource: memory.", pods[1].status_message);
    try expectEqualStrings("0/3 nodes are available: 3 Insufficient cpu.", pods[2].status_message);
}

test "events: namespace of the object and how often it happened" {
    var arena = testArena();
    defer arena.deinit();
    const list =
        \\{"kind":"EventList","items":[
        \\{"metadata":{"name":"a.1","namespace":"web"},"type":"Warning","reason":"BackOff","message":"Back-off restarting failed container","count":12,
        \\ "involvedObject":{"kind":"Pod","namespace":"web","name":"api-1"},"lastTimestamp":"2026-01-02T05:00:00Z"},
        \\{"metadata":{"name":"n.1","namespace":"default"},"type":"Warning","reason":"NodeNotReady","message":"Node is not ready",
        \\ "involvedObject":{"kind":"Node","name":"ip-10-0-0-1"},"series":{"count":3,"lastObservedTime":"2026-01-02T04:00:00Z"}}]}
    ;
    const events = try kube.events(arena.allocator(), list);
    try expectEqual(@as(usize, 2), events.len);
    try expectEqualStrings("web", events[0].object_namespace);
    try expectEqual(@as(i64, 12), events[0].count);
    try expectEqualStrings("", events[1].object_namespace);
    try expectEqual(@as(i64, 3), events[1].count);
}

test "pods: plain env values are never kept" {
    var arena = testArena();
    defer arena.deinit();
    const pods = try kube.pods(arena.allocator(), @embedFile("testdata/pods.json"));
    for (pods) |pod| {
        for (pod.labels) |label| try expect(std.mem.indexOf(u8, label.value, "MUST-NOT-BE-KEPT") == null);
        for ([_][]const []const u8{ pod.config_refs, pod.secret_refs, pod.claim_refs }) |refs| for (refs) |name| {
            try expect(std.mem.indexOf(u8, name, "MUST-NOT-BE-KEPT") == null);
        };
    }
}

test "nodes: zone, instance type, allocatable and pressure" {
    var arena = testArena();
    defer arena.deinit();
    const nodes = try kube.nodes(arena.allocator(), @embedFile("testdata/nodes.json"));
    try expectEqualStrings("ap-south-1a", nodes[0].zone);
    try expectEqualStrings("c6a.xlarge", nodes[0].instance_type);
    try expectEqual(@as(i64, 58), nodes[0].pods_capacity);
    try expectEqual(@as(f64, 3920), nodes[0].cpu_allocatable_millicores);
    try expectEqual(@as(f64, 6902680 * 1024), nodes[0].memory_allocatable_bytes);
    try expectEqualStrings("MemoryPressure, DiskPressure", nodes[0].pressure);
    try expect(nodes[0].ready);
    try expectEqualStrings("ap-south-1b", nodes[1].zone);
    try expectEqualStrings("m5.large", nodes[1].instance_type);
    try expectEqual(@as(f64, 2000), nodes[1].cpu_allocatable_millicores);
    try expectEqualStrings("", nodes[1].pressure);
    try expect(!nodes[1].ready);
}

test "ingresses: class, ALB annotations, load balancer and every path" {
    var arena = testArena();
    defer arena.deinit();
    const list = try kube.ingresses(arena.allocator(), @embedFile("testdata/ingresses.json"));
    try expectEqual(@as(usize, 2), list.items.len);
    const shop = list.items[0];
    try expectEqualStrings("alb", shop.class);
    try expectEqualStrings("public", shop.group);
    try expectEqualStrings("internet-facing", shop.scheme);
    try expectEqualStrings("arn:aws:acm:ap-south-1:123:certificate/abc", shop.certificate_arn);
    try expectEqualStrings("k8s-public-abc-123.ap-south-1.elb.amazonaws.com", shop.load_balancer_hostname);
    try expectEqual(@as(usize, 4), shop.paths.len);
    try expectEqualStrings("shop.example.com", shop.paths[0].host);
    try expectEqualStrings("/api", shop.paths[0].path);
    try expectEqualStrings("api", shop.paths[0].service);
    try expectEqualStrings("8080", shop.paths[0].port);
    try expectEqualStrings("http", shop.paths[1].port);
    try expectEqualStrings("", shop.paths[2].service); // resource backend
    try expectEqualStrings("fallback", shop.paths[3].service); // default backend
    try expectEqualStrings("nginx", list.items[1].class);
    // The same response still feeds the Network rows.
    try expectEqualStrings("Ingress", list.network[0].kind);
    try expectEqualStrings("k8s-public-abc-123.ap-south-1.elb.amazonaws.com", list.network[0].endpoint);
    try expectEqualStrings("ops.example.com", list.network[1].endpoint);
}

test "endpoint slices: service, readiness, ports and pod targets" {
    var arena = testArena();
    defer arena.deinit();
    const slices = try kube.endpointSlices(arena.allocator(), @embedFile("testdata/endpointslices.json"));
    try expectEqualStrings("api", slices[0].service);
    try expectEqual(@as(usize, 3), slices[0].total);
    try expectEqual(@as(usize, 2), slices[0].ready); // a nil ready condition counts as ready
    try expectEqual(@as(usize, 2), slices[0].ports.len);
    try expectEqual(@as(u16, 8080), slices[0].ports[0]);
    try expectNames(&.{ "api-7d9f-qq4c", "api-7d9f-zz9y" }, slices[0].pods);
    try expectEqual(false, slices[0].pods_ready[0]);
    try expectEqual(true, slices[0].pods_ready[1]);
    try expectEqual(@as(usize, 0), slices[1].total);
    try expectEqual(@as(usize, 0), slices[1].ports.len);
}

test "target group bindings" {
    var arena = testArena();
    defer arena.deinit();
    const bindings = try kube.targetGroupBindings(arena.allocator(), @embedFile("testdata/targetgroupbindings.json"));
    try expectEqual(@as(usize, 2), bindings.len);
    try expectEqualStrings("api", bindings[0].service);
    try expectEqualStrings("8080", bindings[0].service_port);
    try expectEqualStrings("arn:aws:elasticloadbalancing:ap-south-1:123:targetgroup/k8s-shop-api/0123", bindings[0].target_group_arn);
    try expectEqualStrings("ip", bindings[0].target_type);
    try expectEqualStrings("public", bindings[0].stack);
    try expectEqualStrings("http", bindings[1].service_port);
    try expectEqualStrings("", bindings[1].stack);
}

test "workloads: image, strategy, owners, creation and selector from raw lists" {
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();
    const deployments = try kube.workloads(a, @embedFile("testdata/deployments.json"));
    try expectEqualStrings("Deployment", deployments[0].kind);
    try expectEqualStrings("registry.example/api:1.4.2", deployments[0].image);
    try expectEqualStrings("RollingUpdate", deployments[0].strategy);
    try expectEqualStrings("2025-12-01T00:00:00Z", deployments[0].created_at);
    try expectEqualStrings("app", deployments[0].selector[0].key);
    try expectEqualStrings("Healthy", deployments[0].status);
    const replica_sets = try kube.workloads(a, @embedFile("testdata/replicasets.json"));
    try expectEqualStrings("ReplicaSet", replica_sets[0].kind);
    try expectEqualStrings("Deployment", replica_sets[0].owner_kind);
    try expectEqualStrings("api", replica_sets[0].owner_name);
    try expectEqual(@as(usize, 2), replica_sets[0].selector.len);
    try expectEqualStrings("Degraded", replica_sets[0].status);
    const stateful_sets = try kube.workloads(a, @embedFile("testdata/statefulsets.json"));
    try expectEqualStrings("OnDelete", stateful_sets[0].strategy);
    const jobs = try kube.workloads(a, @embedFile("testdata/jobs.json"));
    try expectEqualStrings("CronJob", jobs[0].owner_kind);
    try expectEqualStrings("report", jobs[0].owner_name);
    try expectEqualStrings("Complete", jobs[0].status);
    const cron_jobs = try kube.workloads(a, @embedFile("testdata/cronjobs.json"));
    try expectEqualStrings("report:3", cron_jobs[0].image);
    try expectEqualStrings("Running", cron_jobs[0].status);
}

test "autoscalers: HPA utilization and VPA mode and recommendation" {
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();
    const hpas = try kube.autoscalers(a, @embedFile("testdata/hpas.json"));
    try expectEqualStrings("HorizontalPodAutoscaler", hpas[0].kind);
    try expectEqualStrings("cpu", hpas[0].metric);
    try expectEqual(@as(?f64, 70), hpas[0].target_percent);
    try expectEqual(@as(?f64, 91), hpas[0].current_percent);
    try expectEqual(@as(i64, 3), hpas[0].current_replicas);
    try expectEqualStrings("Deployment/api", hpas[0].target);
    const vpas = try kube.autoscalers(a, @embedFile("testdata/vpas.json"));
    try expectEqualStrings("Off", vpas[0].mode);
    try expectEqualStrings("cpu 250m, memory 1Gi", vpas[0].recommendation);
    try expectEqualStrings("Auto", vpas[1].mode);
    try expectEqualStrings("", vpas[1].recommendation);
}

test "config maps keep metadata and key counts, never values" {
    const buffer = try std.testing.allocator.alloc(u8, 256 * 1024);
    defer std.testing.allocator.free(buffer);
    @memset(buffer, 0);
    var fixed: std.heap.FixedBufferAllocator = .init(buffer);
    const items = try kube.configMaps(fixed.allocator(), @embedFile("testdata/configmaps.json"));
    try expectEqual(@as(usize, 3), items[0].key_count);
    try expectEqual(@as(usize, 0), items[1].key_count);
    try expectEqualStrings("2026-01-01T00:00:00Z", items[0].created_at);
    // The decoder skips values without copying them: no allocation ever held one.
    try expect(std.mem.indexOf(u8, buffer, "CONFIG-VALUE-MUST-NOT-BE-KEPT") == null);
    try expect(std.mem.indexOf(u8, buffer, "iVBORw0KGgo") == null);
}

test "the secret parser cannot hold values" {
    // The model has no field that could carry a value.
    const allowed = [_][]const u8{ "namespace", "name", "secret_type", "created_at", "key_count" };
    inline for (@typeInfo(kube_model.Secret).@"struct".field_names) |field_name| {
        const known = for (allowed) |name| {
            if (std.mem.eql(u8, name, field_name)) break true;
        } else false;
        try expect(known);
    }
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try kube.secrets(a, @embedFile("testdata/secrets.txt"));
    try expectEqual(@as(usize, 3), parsed.len);
    try expectEqualStrings("db-credentials", parsed[0].name);
    try expectEqual(@as(usize, 2), parsed[0].key_count);
    try expectEqualStrings("2026-01-01T00:00:00Z", parsed[0].created_at);
    try expectEqual(@as(usize, 0), parsed[2].key_count);
    // Extra columns (as if a template printed a value) are dropped.
    const leaked = try kube.secrets(a, "shop\tdb\tOpaque\t1\t2026-01-01T00:00:00Z\tc3VwZXJzZWNyZXQ=\n");
    inline for (.{ "namespace", "name", "secret_type", "created_at" }) |field| {
        try expect(std.mem.indexOf(u8, @field(leaked[0], field), "c3VwZXJzZWNyZXQ") == null);
    }
    // Raw Secret objects are refused outright.
    try std.testing.expectError(error.RawSecretPayloadRejected, kube.secrets(a,
        \\{"kind":"SecretList","items":[{"metadata":{"name":"db"},"data":{"password":"c3VwZXJzZWNyZXQ="}}]}
    ));
    try std.testing.expectError(error.RawSecretPayloadRejected, kube.secretTable(a, "{\"items\":[]}", 0));
}

test "helm release secrets come from the server table" {
    var arena = testArena();
    defer arena.deinit();
    const now: i64 = 1_796_906_246; // 2026-12-10T12:37:26Z
    const parsed = try kube.secretTable(arena.allocator(), @embedFile("testdata/secrets-helm.txt"), now);
    try expectEqual(@as(usize, 2), parsed.len);
    try expectEqualStrings("helm.sh/release.v1", parsed[0].secret_type);
    try expectEqual(@as(usize, 1), parsed[0].key_count);
    try expectEqualStrings("2026-02-07T12:37:26Z", parsed[0].created_at);
    try expectEqualStrings("2026-12-10T07:25:26Z", parsed[1].created_at);
}

test "metrics usage against limits and allocatable" {
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();
    const pods = try kube.pods(a, @embedFile("testdata/pods.json"));
    const usage = try kube.podUsage(a,
        \\{"kind":"PodMetricsList","items":[{"metadata":{"name":"api-7d9f-qq4c","namespace":"shop"},"containers":[{"name":"api","usage":{"cpu":"900000000n","memory":"256Mi"}},{"name":"sidecar","usage":{"cpu":"300m","memory":"64Mi"}}]}]}
    );
    try kube.applyPodLimits(std.testing.allocator, usage, pods);
    try std.testing.expectApproxEqAbs(@as(f64, 1200), usage[0].cpu_millicores, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 80), usage[0].cpu_percent_of_limit.?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 50), usage[0].memory_percent_of_limit.?, 0.001);
    const nodes = try kube.nodes(a, @embedFile("testdata/nodes.json"));
    const node_usage = try kube.nodeMetricsFromList(a,
        \\{"kind":"NodeMetricsList","items":[{"metadata":{"name":"legacy"},"usage":{"cpu":"1500m","memory":"4Gi"}}]}
    , nodes);
    try std.testing.expectApproxEqAbs(@as(f64, 75), node_usage[0].cpu_percent, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 50), node_usage[0].memory_percent, 0.001);
}

test "events keep the most recent first" {
    var arena = testArena();
    defer arena.deinit();
    const recent = try kube.recentEvents(arena.allocator(),
        \\{"kind":"EventList","items":[
        \\{"metadata":{"name":"old","namespace":"a"},"type":"Normal","lastTimestamp":"2026-01-01T00:00:00Z"},
        \\{"metadata":{"name":"new","namespace":"a","creationTimestamp":"2026-01-05T00:00:00Z"},"type":"Warning","lastTimestamp":null,"eventTime":"2026-01-04T00:00:00.000000Z"},
        \\{"metadata":{"name":"series","namespace":"a"},"type":"Warning","lastTimestamp":null,"series":{"lastObservedTime":"2026-01-03T00:00:00.000000Z"}}]}
    , 2);
    try expectEqual(@as(usize, 2), recent.len);
    try expectEqualStrings("new", recent[0].name);
    try expectEqualStrings("2026-01-04T00:00:00.000000Z", recent[0].last_seen);
    try expectEqualStrings("series", recent[1].name);
}

test "a synthetic 3000-pod list parses" {
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();
    var json: std.ArrayList(u8) = .empty;
    try json.appendSlice(a, "{\"kind\":\"PodList\",\"apiVersion\":\"v1\",\"items\":[");
    for (0..3000) |i| {
        if (i > 0) try json.append(a, ',');
        const text = try std.fmt.allocPrint(a,
            \\{{"metadata":{{"name":"pod-{d}","namespace":"ns-{d}","labels":{{"app":"app-{d}"}},"ownerReferences":[{{"kind":"ReplicaSet","name":"rs-{d}","controller":true}}],"managedFields":[{{"manager":"m","fieldsV1":{{"f:spec":{{}}}}}}]}},"spec":{{"nodeName":"node-{d}","volumes":[{{"name":"cfg","configMap":{{"name":"cfg-{d}"}}}}],"containers":[{{"name":"c","image":"img:{d}","resources":{{"limits":{{"cpu":"500m","memory":"256Mi"}}}},"env":[{{"name":"A","value":"x"}},{{"name":"S","valueFrom":{{"secretKeyRef":{{"name":"sec-{d}","key":"k"}}}}}}]}}]}},"status":{{"phase":"Running","podIP":"10.0.{d}.{d}","containerStatuses":[{{"ready":true,"restartCount":{d},"state":{{"running":{{}}}}}}]}}}}
        , .{ i, i % 70, i % 50, i, i % 97, i % 40, i % 9, i % 40, i / 256, i % 256, i % 3 });
        try json.appendSlice(a, text);
    }
    try json.appendSlice(a, "]}");
    const pods = try kube.pods(a, json.items);
    try expectEqual(@as(usize, 3000), pods.len);
    try expectEqualStrings("pod-2999", pods[2999].name);
    try expectEqualStrings("ns-59", pods[2999].namespace);
    try expectEqualStrings("img:2", pods[2999].image);
    try expectEqualStrings("cfg-39", pods[2999].config_refs[0]);
    try expectEqualStrings("sec-39", pods[2999].secret_refs[0]);
    try expectEqual(@as(usize, 2), pods[2999].restarts);
    try std.testing.expectApproxEqAbs(@as(f64, 500), pods[2999].cpu_limit_millicores, 0.001);
}

test "route 53: alias and CNAME records without trailing dots" {
    var arena = testArena();
    defer arena.deinit();
    const records = try aws_parser.resourceRecords(arena.allocator(), @embedFile("testdata/route53-records.json"), "/hostedzone/Z123", "example.com.");
    try expectEqual(@as(usize, 3), records.len);
    try expectEqualStrings("shop.example.com", records[0].name);
    try expectEqualStrings("A", records[0].record_type);
    try expectEqualStrings("dualstack.k8s-public-abc-123.ap-south-1.elb.amazonaws.com", records[0].target);
    try expect(records[0].alias);
    try expectEqualStrings("AAAA", records[1].record_type);
    try expectEqualStrings("*.dev.example.com", records[2].name);
    try expectEqualStrings("CNAME", records[2].record_type);
    try expectEqualStrings("k8s-dev-xyz.ap-south-1.elb.amazonaws.com", records[2].target);
    try expect(!records[2].alias);
    try expectEqualStrings("/hostedzone/Z123", records[2].zone_id);
    try expectEqualStrings("example.com", records[2].zone_name);
}

test "WAF web ACL resources" {
    var arena = testArena();
    defer arena.deinit();
    const arns = try aws_parser.webAclResourceArns(arena.allocator(), @embedFile("testdata/waf-resources.json"));
    try expectNames(&.{
        "arn:aws:elasticloadbalancing:ap-south-1:123:loadbalancer/app/k8s-public-abc/123",
        "arn:aws:elasticloadbalancing:ap-south-1:123:loadbalancer/app/k8s-admin-def/456",
    }, arns);
    try expectEqual(@as(usize, 0), (try aws_parser.webAclResourceArns(arena.allocator(), "{\"ResourceArns\":[]}")).len);
}
