//! 04 AWS: the cluster's AWS edge as the inventory returned it (`pAws` in
//! design-options/futuristic-ui/app.js): load balancers, target groups, certificates,
//! VPC · subnets with security groups, and Route 53. AWS objects are listed only here; rows that
//! exist in the chain trace into it.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const am = @import("../aws_model.zig");
const cm = @import("common.zig");

pub fn draw(s: *app.State, c: *ui.Context) void {
    const ti = @intFromEnum(s.aws_tab);
    const label = app.aws_labels[ti];
    const pg = cm.page(c);
    const inv = &s.cloud.inventory;
    const region = if (s.cloud.region.len > 0) s.cloud.region else (app.eksRegion(s.currentServer()) orelse "no region");
    const account = if (inv.identity) |id| id.account_id else "—";
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "04 / AWS / ", label, label, c.print("{s} · account {s} · read through your AWS CLI profile", .{ region, account }), pg.w - 400);
        var act = cm.actions(c);
        defer act.end();
        th.mono(c, if (s.cloud_loading) "LOADING AWS INVENTORY…" else c.print("PROFILE {s} · REGION {s}", .{ if (s.cloud.selected_profile.len > 0) s.cloud.selected_profile else "default", region }), 10.5, th.bone3);
        if (th.button(c, if (s.cloud_loading) "Loading…" else "Reload", false) and !s.cloud_loading) s.startCloud(s.cloud.selected_profile, if (s.cloud.region.len > 0) s.cloud.region else (app.eksRegion(s.currentServer()) orelse ""));
    }
    const eks = app.eksRegion(s.currentServer()) != null;
    if (!eks and inv.load_balancers.len == 0 and inv.vpcs.len == 0) {
        const ctx = if (s.kube.context().len > 0) s.kube.context() else "This context";
        cm.empty(c, if (s.cloud_loading) "Loading the AWS inventory…" else c.print("{s} is a {s} cluster. AWS context appears for EKS clusters only.", .{ ctx, cm.provider(s.currentServer(), ctx) }));
        return;
    }
    if (!s.cloud.aws_found or s.cloud.issueText().len > 0) {
        if (inv.load_balancers.len == 0 and inv.subnets.len == 0) {
            cm.empty(c, if (s.cloud_loading) "Loading the AWS inventory…" else if (s.cloud.issueText().len > 0) s.cloud.issueText() else "The AWS CLI was not found.");
            return;
        }
    }
    th.note(c, "Ownership", "AWS objects are listed here only. Trace opens the same object inside the Kubernetes chain, so nothing is shown twice.");
    var gap = ui.div(c).h(14);
    gap.end();
    const room = pg.h - 170;
    switch (s.aws_tab) {
        .lb => loadBalancers(s, c, room),
        .tg => targetGroups(s, c, room),
        .acm => certificates(s, c, room),
        .net => network(s, c, room),
        .dns => records(s, c, room),
    }
}

/// The id when the chain has the object, else "".
fn inChain(s: *app.State, id: []const u8) []const u8 {
    const g = s.fullGraph() orelse return "";
    return if (g.find(id) != null) id else "";
}

fn traceIf(s: *app.State, tb: *cm.Table, id: []const u8) void {
    if (id.len > 0 and tb.clicked()) s.trace(id);
}

fn loadBalancers(s: *app.State, c: *ui.Context, room: f32) void {
    const inv = &s.cloud.inventory;
    if (inv.load_balancers.len == 0) return cm.empty(c, "No load balancers in this region.");
    const cols = [_]cm.Col{ .{ .title = "Load balancer" }, .{ .title = "Scheme", .w = 120 }, .{ .title = "DNS name", .w = 260 }, .{ .title = "Listeners", .w = 150 }, .{ .title = "Certificate", .w = 170 }, .{ .title = "WAF", .w = 120 }, .{ .title = "Security group", .w = 170 }, .{ .title = "Ingress group", .w = 140 }, .{ .title = "", .w = 76, .right = true } };
    var tb = cm.table(c, &s.aws_table[0], &cols, inv.load_balancers.len, cm.tableHeight(inv.load_balancers.len, room));
    while (tb.next()) |r| {
        const lb = &inv.load_balancers[r];
        const id = inChain(s, c.print("alb:{s}", .{lb.name}));
        traceIf(s, &tb, id);
        var listeners: []const u8 = "";
        var cert: []const u8 = "";
        for (inv.listeners) |ls| if (std.mem.eql(u8, ls.load_balancer_arn, lb.arn)) {
            listeners = c.print("{s}{s}{s}:{d}", .{ listeners, if (listeners.len > 0) " · " else "", ls.protocol, ls.port orelse 0 });
            for (ls.certificates) |lc| for (inv.certificates) |ct| if (std.mem.eql(u8, ct.arn, lc.arn) and std.mem.indexOf(u8, cert, ct.domain_name) == null) {
                cert = if (cert.len == 0) ct.domain_name else c.print("{s}, {s}", .{ cert, ct.domain_name });
            };
        };
        var waf: []const u8 = "";
        for (inv.web_acls) |acl| for (acl.resource_arns) |ra| if (std.mem.eql(u8, ra, lb.arn)) {
            waf = acl.name;
        };
        var group: []const u8 = "";
        for (lb.tags) |t| if (std.mem.eql(u8, t.key, "ingress.k8s.aws/stack")) {
            group = t.value;
        };
        const sev: topology.Sev = if (std.mem.eql(u8, lb.state, "active") or lb.state.len == 0) .ok else .warn;
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, lb.name, sev),
            1 => cm.m(c, lb.scheme),
            2 => cm.m(c, lb.dns_name),
            3 => cm.m(c, listeners),
            4 => cm.m(c, cert),
            5 => cm.m(c, waf),
            6 => cm.m(c, if (lb.security_group_ids.len > 0) lb.security_group_ids[0] else ""),
            7 => cm.m(c, group),
            else => if (id.len > 0) cm.traceCell(c, &tb),
        };
    }
    tb.end();
}

fn health(inv: *const am.Inventory, arn: []const u8) [2]usize {
    var ok: usize = 0;
    var tot: usize = 0;
    for (inv.target_health) |h| if (std.mem.eql(u8, h.target_group_arn, arn)) {
        tot += 1;
        if (std.ascii.eqlIgnoreCase(h.state, "healthy")) ok += 1;
    };
    return .{ ok, tot };
}

fn targetGroups(s: *app.State, c: *ui.Context, room: f32) void {
    const inv = &s.cloud.inventory;
    if (inv.target_groups.len == 0) return cm.empty(c, "No target groups in this region.");
    const cols = [_]cm.Col{ .{ .title = "Target group" }, .{ .title = "Ingress", .w = 260 }, .{ .title = "Target type", .w = 110 }, .{ .title = "Port", .w = 70, .right = true }, .{ .title = "Health", .w = 150 }, .{ .title = "", .w = 76, .right = true } };
    var tb = cm.table(c, &s.aws_table[1], &cols, inv.target_groups.len, cm.tableHeight(inv.target_groups.len, room));
    while (tb.next()) |r| {
        const tg = &inv.target_groups[r];
        const id = inChain(s, c.print("tg:{s}", .{tg.name}));
        traceIf(s, &tb, id);
        const h = health(inv, tg.arn);
        const sev: topology.Sev = if (h[1] == 0) .warn else if (h[0] == h[1]) .ok else if (h[0] == 0) .crit else .warn;
        var ing: []const u8 = "";
        for (tg.tags) |t| if (std.mem.eql(u8, t.key, "ingress.k8s.aws/stack")) {
            ing = t.value;
        };
        if (ing.len == 0) for (s.kube.target_group_binding_items) |b| if (std.mem.eql(u8, b.target_group_arn, tg.arn)) {
            ing = c.print("{s}/{s}", .{ b.namespace, if (b.stack.len > 0) b.stack else b.service });
        };
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, tg.name, sev),
            1 => cm.m(c, ing),
            2 => cm.m(c, tg.target_type),
            3 => cm.m(c, if (tg.port) |p| c.print("{d}", .{p}) else ""),
            4 => th.status(c, sev, c.print("{d}/{d} healthy", .{ h[0], h[1] })),
            else => if (id.len > 0) cm.traceCell(c, &tb),
        };
    }
    tb.end();
}

fn certificates(s: *app.State, c: *ui.Context, room: f32) void {
    const inv = &s.cloud.inventory;
    if (inv.certificates.len == 0) return cm.empty(c, "No ACM certificates in this region.");
    const cols = [_]cm.Col{ .{ .title = "Domain" }, .{ .title = "Status", .w = 120 }, .{ .title = "Expires", .w = 150 }, .{ .title = "Renewal", .w = 130 }, .{ .title = "In use by", .w = 280 }, .{ .title = "", .w = 76, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.aws_table[2], &cols, inv.certificates.len, cm.tableHeight(inv.certificates.len, room));
    while (tb.next()) |r| {
        const ct = &inv.certificates[r];
        const id = inChain(s, c.print("cert:{s}", .{ct.domain_name}));
        traceIf(s, &tb, id);
        const days: ?i64 = if (cm.parseTime(ct.not_after)) |t| @divFloor(t - now, 86400) else null;
        const sev: topology.Sev = if (days) |d| (if (d < 7) .crit else if (d < 30) .warn else .ok) else .ok;
        var used: []const u8 = "";
        for (inv.listeners) |ls| for (ls.certificates) |lc| if (std.mem.eql(u8, lc.arn, ct.arn)) {
            for (inv.load_balancers) |lb| if (std.mem.eql(u8, lb.arn, ls.load_balancer_arn) and std.mem.indexOf(u8, used, lb.name) == null) {
                used = if (used.len == 0) lb.name else c.print("{s}, {s}", .{ used, lb.name });
            };
        };
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, ct.domain_name, sev),
            1 => cm.m(c, ct.status),
            2 => if (days) |d| th.status(c, sev, c.print("in {d} days", .{d})) else cm.m(c, ""),
            3 => cm.m(c, ct.renewal_eligibility),
            4 => cm.m(c, if (used.len > 0) used else if (ct.in_use) "in use" else "—"),
            else => if (id.len > 0) cm.traceCell(c, &tb),
        };
    }
    tb.end();
}

fn network(s: *app.State, c: *ui.Context, room: f32) void {
    const inv = &s.cloud.inventory;
    if (inv.vpcs.len == 1) {
        const v = inv.vpcs[0];
        th.note(c, "VPC", c.print("{s} · {s} · {d} subnets in {s}", .{ v.id, v.cidr_block, inv.subnets.len, s.cloud.region }));
    } else th.note(c, "VPC", c.print("{d} VPCs · {d} subnets in {s}", .{ inv.vpcs.len, inv.subnets.len, s.cloud.region }));
    var gap = ui.div(c).h(14);
    gap.end();
    if (inv.subnets.len == 0) {
        cm.empty(c, "No subnets in this region.");
    } else {
        const cols = [_]cm.Col{ .{ .title = "Subnet" }, .{ .title = "Name", .w = 220 }, .{ .title = "CIDR", .w = 150 }, .{ .title = "Zone", .w = 120 }, .{ .title = "IP use", .w = 230 }, .{ .title = "", .w = 76, .right = true } };
        var tb = cm.table(c, &s.aws_table[3], &cols, inv.subnets.len, cm.tableHeight(inv.subnets.len, @max(170, room * 0.55)));
        while (tb.next()) |r| {
            const sn = &inv.subnets[r];
            const id = inChain(s, c.print("subnet:{s}", .{sn.id}));
            traceIf(s, &tb, id);
            const free = sn.available_ip_address_count;
            var total: u64 = 0;
            if (std.mem.lastIndexOfScalar(u8, sn.cidr_block, '/')) |slash| {
                const bits = std.fmt.parseInt(u6, sn.cidr_block[slash + 1 ..], 10) catch 32;
                if (bits <= 30) total = (@as(u64, 1) << @intCast(32 - @as(u32, bits))) - 5;
            }
            const v: f64 = if (total > 0) (1 - @as(f64, @floatFromInt(free)) / @as(f64, @floatFromInt(total))) * 100 else 0;
            const sev: topology.Sev = if (free < 32) .warn else .ok;
            while (tb.cell()) |col| switch (col) {
                0 => cm.name(c, sn.id, sev),
                1 => cm.m(c, sn.name),
                2 => cm.m(c, sn.cidr_block),
                3 => cm.m(c, sn.availability_zone),
                4 => {
                    var row = ui.div(c).row().gap(8).itemsCenter();
                    defer row.end();
                    th.bar(c, v);
                    cm.m(c, c.print("{d:.0}% · {d} free", .{ v, free }));
                },
                else => if (id.len > 0) cm.traceCell(c, &tb),
            };
        }
        tb.end();
    }
    th.h2(c, "Security groups");
    if (inv.security_groups.len == 0) return cm.empty(c, "No security groups in this region.");
    const cols = [_]cm.Col{ .{ .title = "Group", .w = 220 }, .{ .title = "Name" }, .{ .title = "Rules", .w = 140 }, .{ .title = "Attached to", .w = 300 } };
    var tb = cm.table(c, &s.aws_table2, &cols, inv.security_groups.len, cm.tableHeight(inv.security_groups.len, @max(170, room * 0.45)));
    while (tb.next()) |r| {
        const g = &inv.security_groups[r];
        var used: []const u8 = "";
        for (inv.load_balancers) |lb| for (lb.security_group_ids) |sg| if (std.mem.eql(u8, sg, g.id)) {
            used = if (used.len == 0) lb.name else c.print("{s}, {s}", .{ used, lb.name });
        };
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, g.id, .ok),
            1 => cm.m(c, g.displayName()),
            2 => cm.m(c, c.print("{d} in · {d} out", .{ g.inbound_rule_count, g.outbound_rule_count })),
            else => cm.m(c, used),
        };
    }
    tb.end();
}

fn records(s: *app.State, c: *ui.Context, room: f32) void {
    const inv = &s.cloud.inventory;
    if (inv.records.len == 0) return cm.empty(c, "No alias or CNAME records in the hosted zones this profile can read.");
    const cols = [_]cm.Col{ .{ .title = "Record" }, .{ .title = "Type", .w = 80 }, .{ .title = "Zone", .w = 220 }, .{ .title = "Alias target", .w = 340 }, .{ .title = "", .w = 76, .right = true } };
    var tb = cm.table(c, &s.aws_table[4], &cols, inv.records.len, cm.tableHeight(inv.records.len, room));
    while (tb.next()) |r| {
        const rec = &inv.records[r];
        const nm = if (std.mem.endsWith(u8, rec.name, ".")) rec.name[0 .. rec.name.len - 1] else rec.name;
        const id = inChain(s, c.print("dns:{s}", .{nm}));
        traceIf(s, &tb, id);
        var target = rec.target;
        for (inv.load_balancers) |lb| {
            const t = if (std.mem.startsWith(u8, rec.target, "dualstack.")) rec.target["dualstack.".len..] else rec.target;
            if (std.ascii.eqlIgnoreCase(lb.dns_name, t)) target = lb.name;
        }
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, nm, .ok),
            1 => cm.m(c, rec.record_type),
            2 => cm.m(c, rec.zone_name),
            3 => cm.m(c, target),
            else => if (id.len > 0) cm.traceCell(c, &tb),
        };
    }
    tb.end();
}
