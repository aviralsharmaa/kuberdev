//! 00 Setup: the first-launch guide, also opened from Settings. Five steps: what this Mac has,
//! the kubeconfig files kubectl reads (and adding others by path or with the file panel),
//! Teleport sign-in, the commands that write a kubeconfig for EKS, GKE and AKS (or a template),
//! and a tour of the sections. Commands are typed into the terminal below, never run: the
//! person presses Return.
const std = @import("std");
const places = @import("../places.zig");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const kubeconfigs = @import("../kubeconfigs.zig");
const cm = @import("common.zig");

const steps = [_]struct { step: app.SetupStep, name: []const u8, sub: []const u8 }{
    .{ .step = .welcome, .name = "Check " ++ places.this_machine, .sub = "kubectl, kubeconfig, tools" },
    .{ .step = .kubeconfig, .name = "Kubeconfig files", .sub = "which files kubectl reads" },
    .{ .step = .teleport, .name = "Teleport", .sub = "sign in with tsh" },
    .{ .step = .create, .name = "Create a kubeconfig", .sub = "EKS, GKE, AKS or by hand" },
    .{ .step = .tour, .name = "Tour", .sub = "what each section does" },
};

const nav_w: f32 = 230;
/// The width beside the step list, set each frame by `draw`.
var content_w: f32 = 800;

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const at = @backingInt(s.setup.step);
    content_w = pg.w - nav_w - 28;
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "00 / Setup / ", steps[at].name, "Set up Kuberdev", c.print("Step {d} of {d} · {s}", .{ at + 1, steps.len, steps[at].sub }), pg.w - 180);
        var act = cm.actions(c);
        defer act.end();
        if (th.toggle(c, if (s.setup_done) "Close" else "Skip setup", false)) s.closeSetup();
    }
    var body = ui.div(c).row().wFull().gap(28).itemsStart();
    defer body.end();
    nav(s, c);
    var main = ui.div(c).column().grow().gap(0).minW(0);
    defer main.end();
    switch (s.setup.step) {
        .welcome => welcome(s, c),
        .kubeconfig => kubeconfig(s, c),
        .teleport => teleport(s, c),
        .create => create(s, c),
        .tour => tour(s, c),
    }
    footer(s, c, at);
}

fn nav(s: *app.State, c: *ui.Context) void {
    var col = ui.div(c).column().w(nav_w).gap(2);
    defer col.end();
    for (steps, 0..) |st, i| {
        const on = st.step == s.setup.step;
        var row = ui.div(c).row().wFull().gap(12).px(12).py(10).itemsCenter().control().bg(if (on) th.sig.alpha(0.10) else th.ink0).border(if (on) th.sig.alpha(0.45) else th.ink0).hover(th.ink2);
        defer row.end();
        if (row.clicked()) s.setup.step = st.step;
        th.mono(c, c.print("{d:0>2}", .{i + 1}), 11, if (on) th.sig else th.bone4);
        var t = ui.div(c).column().gap(3);
        defer t.end();
        ui.text(c, st.name, .{ .size = 12.5, .weight = if (on) .semibold else .regular, .color = if (on) th.bone else th.bone2 });
        th.mono(c, st.sub, 10, th.bone4);
    }
}

fn footer(s: *app.State, c: *ui.Context, at: usize) void {
    var gap = ui.div(c).h(18);
    gap.end();
    var rule = ui.div(c).wFull().h(1).bg(th.rule);
    rule.end();
    var row = ui.div(c).row().wFull().gap(8).pt(14).itemsCenter().justifyEnd();
    defer row.end();
    if (at > 0 and th.button(c, "Back", false)) s.setup.step = @enumFromInt(at - 1);
    if (at + 1 < steps.len) {
        if (th.button(c, c.print("Next · {s}", .{steps[at + 1].name}), true)) s.setup.step = @enumFromInt(at + 1);
    } else if (th.button(c, "Start using Kuberdev", true)) {
        s.closeSetup();
        s.go(.overview);
    }
}

// ---------------------------------------------------------------- 01 Check this Mac

fn welcome(s: *app.State, c: *ui.Context) void {
    th.note(c, "Read-only", "Kuberdev reads your clusters with kubectl and the AWS CLI on " ++ places.this_machine ++ ", signed in as you. It changes nothing unless you type a command and confirm it, and it never copies tokens, keys or certificates.");
    th.h2(c, "What " ++ places.this_machine ++ " has");
    const kubectl = s.tool(.kubectl);
    _ = check(c, if (kubectl != null) .ok else .crit, "kubectl", kubectl orelse "Not found. Kuberdev reads clusters through it.", null);
    if (kubectl == null) installHint(s, c, places.install.kubectl);

    var files: usize = 0;
    var contexts: usize = 0;
    for (s.kubeSources()) |x| switch (x.check) {
        .contexts => |n| {
            files += 1;
            contexts += n;
        },
        else => {},
    };
    if (contexts > 0) {
        if (check(c, .ok, "Kubeconfig", c.print("{d} context{s} in {d} file{s}", .{ contexts, if (contexts == 1) "" else "s", files, if (files == 1) "" else "s" }), "Files")) s.setup.step = .kubeconfig;
    } else if (check(c, .warn, "Kubeconfig", "No contexts yet. Add a kubeconfig file, sign in with Teleport, or create one.", "Add one")) s.setup.step = .kubeconfig;

    const ctx = s.kube.context();
    if (contexts == 0 and !s.kube_loading) {
        _ = check(c, .unk, "Cluster", "Nothing to connect to until a kubeconfig has a context.", null);
    } else if (s.kube_loading) {
        _ = check(c, .unk, "Cluster", c.print("Connecting{s}{s}…", .{ if (ctx.len > 0) " to " else "", ctx }), null);
    } else if (s.kube.issueText().len > 0) {
        _ = check(c, .crit, "Cluster", s.kube.issueText(), null);
    } else if (ctx.len > 0) {
        _ = check(c, .ok, "Cluster", c.print("Connected to {s} · {d} nodes · {d} pods", .{ ctx, s.kube.node_items.len, s.kube.pod_items.len }), null);
    } else _ = check(c, .unk, "Cluster", "No current context. Pick one in Settings · Clusters once a kubeconfig is added.", null);

    th.h2(c, "Optional");
    if (s.tool(.aws)) |p| {
        _ = check(c, .ok, "AWS CLI", c.print("{s} · load balancers, target groups, certificates, Route 53", .{p}), null);
    } else {
        _ = check(c, .unk, "AWS CLI", "Not found. Needed for the AWS pages and for EKS sign-in.", null);
        installHint(s, c, places.install.aws);
    }
    if (check(c, if (s.tool(.tsh) != null) .ok else .unk, "Teleport tsh", s.tool(.tsh) orelse "Not found. Only needed if you reach clusters through Teleport.", "Steps")) s.setup.step = .teleport;
    _ = check(c, if (s.tool(.gcloud) != null) .ok else .unk, "gcloud", s.tool(.gcloud) orelse "Not found. Only needed for GKE clusters.", null);
    _ = check(c, if (s.tool(.az) != null) .ok else .unk, "Azure CLI", s.tool(.az) orelse "Not found. Only needed for AKS clusters.", null);
    var gap = ui.div(c).h(10);
    gap.end();
    if (th.toggle(c, "Check again", false)) {
        s.refreshSetup();
        s.startKube(if (ctx.len > 0) ctx else null);
    }
}

/// A status line: glyph, name, detail, and an optional action on the right (returns its click).
fn check(c: *ui.Context, sev: topology.Sev, name: []const u8, detail: []const u8, action: ?[]const u8) bool {
    var row = ui.div(c).row().wFull().gap(14).py(10).itemsCenter().border(th.ink0);
    defer row.end();
    var g = ui.div(c).w(14);
    ui.text(c, switch (sev) {
        .ok => "□",
        .unk => "⬚",
        .warn => "▲",
        .crit => "■",
    }, .{ .size = 10, .color = th.sevColor(sev) });
    g.end();
    var n = ui.div(c).w(130);
    ui.text(c, name, .{ .size = 12.5, .color = th.bone });
    n.end();
    var d = ui.div(c).grow().minW(0);
    ui.text(c, detail, .{ .size = 11.5, .mono = true, .color = if (sev == .ok or sev == .unk) th.bone3 else th.sevColor(sev), .wrap = true });
    d.end();
    return if (action) |a| th.toggle(c, c.print("{s} →", .{a}), false) else false;
}

fn installHint(s: *app.State, c: *ui.Context, cmd: []const u8) void {
    var row = ui.div(c).row().wFull().gap(8).pl(28).pb(8).itemsCenter();
    defer row.end();
    th.mono(c, "Install:", 10.5, th.bone4);
    command(s, c, cmd);
}

/// A command: copy it, or type it into the terminal below (not run).
fn command(s: *app.State, c: *ui.Context, cmd: []const u8) void {
    var row = ui.div(c).row().gap(6).itemsCenter();
    defer row.end();
    cm.copyCmd(s, c, cmd);
    if (th.toggle(c, "Type in terminal", false)) {
        // "<cluster>" would be a shell redirect: ask for the value first.
        if (std.mem.indexOfScalar(u8, cmd, '<')) |i| {
            const end = std.mem.indexOfScalarPos(u8, cmd, i, '>') orelse cmd.len - 1;
            s.toast(c.print("Fill in {s} above first", .{cmd[i .. end + 1]}));
        } else s.typeInTerminal(cmd);
    }
}

// ---------------------------------------------------------------- 02 Kubeconfig files

fn kubeconfig(s: *app.State, c: *ui.Context) void {
    para(c, "kubectl reads ~/.kube/config, or the files listed in $KUBECONFIG. Add other files here. Kuberdev gives them to every kubectl and aws call it makes, and to new terminal tabs, after kubectl's own files. It keeps their paths only, and never copies or changes them.");
    const home = std.mem.span(std.c.getenv("HOME") orelse "");
    var cbuf: [32]u8 = undefined;
    th.h2(c, "In use");
    for (s.kubeSources()) |x| {
        var row = ui.div(c).row().wFull().gap(14).py(9).itemsCenter().border(th.ink0);
        defer row.end();
        const sev: topology.Sev = switch (x.check) {
            .contexts => .ok,
            .missing => if (x.origin == .added) .crit else .unk,
            else => .crit,
        };
        var p = ui.div(c).grow().minW(0).clip();
        th.mono(c, shown(c, home, x.path), 12, th.bone);
        p.end();
        var o = ui.div(c).w(110);
        th.label(c, switch (x.origin) {
            .default => "kubectl default",
            .env => "$KUBECONFIG",
            .added => "added here",
        }, if (x.origin == .added) th.sig else th.bone4);
        o.end();
        var st = ui.div(c).w(150);
        th.status(c, sev, x.check.text(&cbuf));
        st.end();
        var act = ui.div(c).w(80).row().justifyEnd();
        defer act.end();
        if (x.origin == .added and th.toggle(c, "Remove", false)) {
            s.removeKubeconfig(x.path);
            return; // the list just changed
        }
    }

    th.h2(c, "Add a file");
    {
        var row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer row.end();
        var f = ui.div(c).row().grow().h(30).px(10).itemsCenter().bg(th.ink1).border(th.rule2);
        const r = ui.textField(c, &s.setup.path, .{ .placeholder = "~/Downloads/staging-kubeconfig.yaml", .width = .fill, .bare = true, .size = 12 });
        f.end();
        if ((th.button(c, "Add", true) or r.submitted) and s.addKubeconfig(s.setup.path.text())) s.setup.path.set("");
        if (th.button(c, "Choose files…", false)) s.pickKubeconfig();
    }
    if (s.setup.found.len > 0) {
        th.h2(c, "Other kubeconfigs in ~/.kube");
        for (s.setup.found) |x| {
            var row = ui.div(c).row().wFull().gap(14).py(8).itemsCenter();
            defer row.end();
            var p = ui.div(c).grow().minW(0).clip();
            th.mono(c, shown(c, home, x.path), 12, th.bone2);
            p.end();
            th.mono(c, c.print("{d} context{s}", .{ x.contexts, if (x.contexts == 1) "" else "s" }), 11, th.bone4);
            if (th.toggle(c, "Add", false)) {
                _ = s.addKubeconfig(x.path);
                return;
            }
        }
    }
    var gap = ui.div(c).h(14);
    gap.end();
    th.note(c, "Same name", "When two files have a context, cluster or user with the same name, the first file wins: kubectl's rule. Rename one with kubectl config rename-context OLD NEW.");
}

/// `path` with the home folder as "~", in the frame's memory.
fn shown(c: *ui.Context, home: []const u8, path: []const u8) []const u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    return c.print("{s}", .{kubeconfigs.tilde(&buf, home, path)});
}

// ---------------------------------------------------------------- 03 Teleport

fn teleport(s: *app.State, c: *ui.Context) void {
    para(c, "If your clusters sit behind Teleport, tsh signs you in and writes a kubeconfig context for each cluster you pick. Kuberdev then reads it like any other context; kubectl asks tsh for a fresh certificate on each call.");
    if (s.tool(.tsh)) |p| {
        _ = check(c, .ok, "tsh", p, null);
    } else {
        _ = check(c, .warn, "tsh", "Not found. Install it from goteleport.com/download, at the version your Teleport cluster runs.", null);
    }
    th.h2(c, "Your Teleport");
    {
        var row = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer row.end();
        field(c, "Proxy", &s.setup.proxy, "teleport.example.com:443");
        field(c, "Kubernetes cluster", &s.setup.kube_cluster, "a name from tsh kube ls");
    }
    const proxy = orHint(s.setup.proxy.text(), "<proxy>");
    const cluster = orHint(s.setup.kube_cluster.text(), "<cluster>");
    th.h2(c, "Steps");
    stepRow(s, c, 1, "Sign in. tsh opens your browser for single sign-on and keeps a short-lived certificate.", c.print("tsh login --proxy={s}", .{proxy}));
    stepRow(s, c, 2, "List the Kubernetes clusters your role may use.", "tsh kube ls");
    stepRow(s, c, 3, "Pick one. tsh adds its context to ~/.kube/config (or the first file in $KUBECONFIG) and makes it current.", c.print("tsh kube login {s}", .{cluster}));
    {
        var row = ui.div(c).row().wFull().gap(14).py(10).itemsStart();
        defer row.end();
        th.num(c, "4", 22, th.sig);
        var t = ui.div(c).column().grow().gap(8);
        defer t.end();
        ui.text(c, "Load it here. Kuberdev reads the new context and connects.", .{ .size = 12.5, .color = th.bone2, .wrap = true });
        if (th.button(c, "Reload contexts", false)) {
            s.startKube(null);
            s.refreshSetup();
        }
    }
    var gap = ui.div(c).h(8);
    gap.end();
    th.note(c, "Expiry", "The certificate lasts as long as your Teleport role allows, often 8 to 12 hours. When it ends, kubectl calls fail with a credentials error until you sign in again (step 1).");
}

fn stepRow(s: *app.State, c: *ui.Context, n: usize, what: []const u8, cmd: []const u8) void {
    var row = ui.div(c).row().wFull().gap(14).py(10).itemsStart().border(th.ink0);
    defer row.end();
    th.num(c, c.print("{d}", .{n}), 22, th.sig);
    var t = ui.div(c).column().grow().gap(8).minW(0);
    defer t.end();
    ui.text(c, what, .{ .size = 12.5, .color = th.bone2, .wrap = true });
    command(s, c, cmd);
}

fn field(c: *ui.Context, name: []const u8, buf: *ui.TextBuffer, hint: []const u8) void {
    var col = ui.div(c).column().grow().gap(6).minW(0);
    defer col.end();
    th.label(c, name, th.bone4);
    var f = ui.div(c).row().wFull().h(30).px(10).itemsCenter().bg(th.ink1).border(th.rule2);
    defer f.end();
    _ = ui.textField(c, buf, .{ .placeholder = hint, .width = .fill, .bare = true, .size = 12 });
}

fn orHint(v: []const u8, hint: []const u8) []const u8 {
    const t = std.mem.trim(u8, v, " ");
    return if (t.len > 0) t else hint;
}

// ---------------------------------------------------------------- 04 Create a kubeconfig

fn create(s: *app.State, c: *ui.Context) void {
    para(c, "A kubeconfig tells kubectl where a cluster is and how you sign in to it. Your cloud's CLI writes one for you; for anything else, start from the template.");
    {
        var row = ui.div(c).row().gap(4).pt(6);
        defer row.end();
        const names = [_][]const u8{ "Amazon EKS", "Google GKE", "Azure AKS", "Write one" };
        for (names, 0..) |n, i| if (th.toggle(c, n, @backingInt(s.setup.provider) == i)) {
            s.setup.provider = @enumFromInt(i);
        };
    }
    const name = orHint(s.setup.name.text(), "<cluster>");
    const region = s.setup.region.text();
    const extra = std.mem.trim(u8, s.setup.extra.text(), " ");
    switch (s.setup.provider) {
        .eks => {
            fields(s, c, "Region", "ap-south-1", "AWS profile (optional)", "default");
            needs(c, "The AWS CLI, signed in (aws sts get-caller-identity shows who), and access to the cluster: an EKS access entry or an aws-auth mapping for your role.");
            stepRow(s, c, 1, "Find the cluster's name.", c.print("aws eks list-clusters --region {s}{s}{s}", .{ orHint(region, "<region>"), if (extra.len > 0) " --profile " else "", extra }));
            stepRow(s, c, 2, "Write its context to ~/.kube/config. kubectl then signs in through aws eks get-token on each call.", c.print("aws eks update-kubeconfig --name {s} --region {s}{s}{s}", .{ name, orHint(region, "<region>"), if (extra.len > 0) " --profile " else "", extra }));
        },
        .gke => {
            fields(s, c, "Location (region or zone)", "asia-south1", "Project", "my-project");
            needs(c, "gcloud, signed in (gcloud auth login), and the plugin kubectl signs in with: gke-gcloud-auth-plugin.");
            stepRow(s, c, 1, "Install the sign-in plugin once.", "gcloud components install gke-gcloud-auth-plugin");
            stepRow(s, c, 2, "Write the cluster's context to ~/.kube/config.", c.print("gcloud container clusters get-credentials {s} --location {s} --project {s}", .{ name, orHint(region, "<location>"), orHint(extra, "<project>") }));
        },
        .aks => {
            fields(s, c, "Resource group", "rg-platform", "Subscription (optional)", "");
            needs(c, "The Azure CLI, signed in (az login). Clusters that use Microsoft Entra ID also need kubelogin.");
            stepRow(s, c, 1, "Write the cluster's context to ~/.kube/config.", c.print("az aks get-credentials --resource-group {s} --name {s}{s}{s}", .{ orHint(region, "<resource-group>"), name, if (extra.len > 0) " --subscription " else "", extra }));
            stepRow(s, c, 2, "Entra ID clusters only: sign kubectl in with your Azure CLI login.", "kubelogin convert-kubeconfig -l azurecli");
        },
        .other => {
            {
                var row = ui.div(c).row().wFull().gap(12).pt(14);
                defer row.end();
                field(c, "Cluster name", &s.setup.name, "my-cluster");
            }
            th.h2(c, "What a kubeconfig holds");
            kv(c, "clusters", "Each API server: its URL (server) and the certificate authority that signed it.");
            kv(c, "users", "How you sign in: an exec plugin (aws, tsh, gke-gcloud-auth-plugin, kubelogin), a bearer token, or a client certificate and key.");
            kv(c, "contexts", "A cluster and a user under one name, with an optional default namespace.");
            kv(c, "current-context", "The context kubectl uses when none is given.");
            const yaml = template(c, orHint(s.setup.name.text(), "my-cluster"));
            th.h2(c, "Template");
            {
                var box = ui.div(c).column().wFull().px(14).py(12).bg(th.ink1).border(th.rule2);
                defer box.end();
                ui.text(c, yaml, .{ .size = 11.5, .mono = true, .color = th.bone2, .wrap = true });
            }
            var row = ui.div(c).row().wFull().gap(8).pt(10).itemsCenter();
            defer row.end();
            if (th.button(c, "Copy template", false)) {
                c.clipboard.write(c.clipboard.ctx, yaml);
                s.toast("Copied the template · fill in the server, the CA and how you sign in");
            }
            th.mono(c, "Save it as ~/.kube/<name>.yaml, then add it on step 02.", 11, th.bone4);
            return;
        },
    }
    var gap = ui.div(c).h(8);
    gap.end();
    {
        var row = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer row.end();
        th.mono(c, "Then load it here:", 11, th.bone4);
        if (th.button(c, "Reload contexts", false)) {
            s.startKube(null);
            s.refreshSetup();
        }
    }
}

/// The cluster name and two provider-specific fields (kept in `region` and `extra`).
fn fields(s: *app.State, c: *ui.Context, second: []const u8, second_hint: []const u8, third: []const u8, third_hint: []const u8) void {
    var row = ui.div(c).row().wFull().gap(12).pt(14);
    defer row.end();
    field(c, "Cluster name", &s.setup.name, "payments-prod");
    field(c, second, &s.setup.region, second_hint);
    field(c, third, &s.setup.extra, third_hint);
}

fn needs(c: *ui.Context, text: []const u8) void {
    var gap = ui.div(c).h(12);
    gap.end();
    th.note(c, "Needs", text);
    var gap2 = ui.div(c).h(4);
    gap2.end();
}

fn kv(c: *ui.Context, k: []const u8, v: []const u8) void {
    var row = ui.div(c).row().wFull().gap(12).py(4);
    defer row.end();
    var kk = ui.div(c).w(130);
    th.mono(c, k, 11.5, th.sig);
    kk.end();
    ui.text(c, v, .{ .size = 12, .color = th.bone2, .wrap = true });
}

fn template(c: *ui.Context, name: []const u8) []const u8 {
    return c.print(
        \\apiVersion: v1
        \\kind: Config
        \\clusters:
        \\- name: {0s}
        \\  cluster:
        \\    server: https://<api-server-host>:6443      # the API server
        \\    certificate-authority-data: <base64 CA>     # or certificate-authority: /path/to/ca.crt
        \\users:
        \\- name: {0s}-user
        \\  user:
        \\    token: <bearer token>                       # or client-certificate-data + client-key-data, or exec
        \\contexts:
        \\- name: {0s}
        \\  context:
        \\    cluster: {0s}
        \\    user: {0s}-user
        \\    namespace: default                          # optional
        \\current-context: {0s}
    , .{name});
}

// ---------------------------------------------------------------- 05 Tour

const Section = struct { key: []const u8, name: []const u8, what: []const u8, open: ?app.Route = null, compare: bool = false };

const sections = [_]Section{
    .{ .key = "01", .name = "Overview", .what = "The current context at a glance: nodes, pods, issues. Each signal names its cause and opens its path in the chain.", .open = .overview },
    .{ .key = "02", .name = "Resources", .what = "Pods, nodes, workloads, network, config, storage and events, each with a filter. A row opens where it sits in the chain.", .open = .resources },
    .{ .key = "03", .name = "Chain", .what = "Namespace → workload → pod → Service → Ingress → target group → load balancer → Route 53. Failing hops are red; each card says what Kubernetes says, and where the chain stops, why.", .open = .topology },
    .{ .key = "03", .name = "Compare clusters", .what = "What differs between two contexts: versions, workloads and their images.", .open = .topology, .compare = true },
    .{ .key = "04", .name = "AWS", .what = "Load balancers, target groups, certificates, subnets and Route 53 for your AWS profile and region.", .open = .aws },
    .{ .key = places.cmd ++ ",", .name = "Settings", .what = "Clusters and their kubeconfig files, the tools Kuberdev found, updates and logs, and plugins for Slack and SigNoz. " ++ places.cmd ++ "1 to " ++ places.cmd ++ "9 switch context.", .open = .settings },
    .{ .key = places.cmd ++ "J", .name = "Terminal", .what = "A shell whose kubectl is tied to the current context. Commands that change something ask first." },
    .{ .key = places.cmd ++ "K", .name = "Search", .what = "Find any object, AWS resource or page. " ++ places.cmd ++ "R reloads the cluster, " ++ places.shift_cmd ++ "R AWS, " ++ places.cmd ++ ", opens Settings." },
};

fn tour(s: *app.State, c: *ui.Context) void {
    para(c, "Kuberdev has four sections in the rail on the left, and Settings at its foot. Everything links into the chain, so you can go from a signal to the hop that fails.");
    var gap = ui.div(c).h(10);
    gap.end();
    const w = @max(260, (content_w - 12) / 2);
    var at: usize = 0;
    while (at < sections.len) : (at += 2) {
        var row = ui.div(c).row().wFull().gap(12).pb(12).itemsStretch();
        defer row.end();
        for (sections[at..@min(at + 2, sections.len)]) |x| card(s, c, x, w);
    }
}

fn card(s: *app.State, c: *ui.Context, x: Section, w: f32) void {
    var box = ui.div(c).column().w(w).gap(8).px(16).py(14).bg(th.ink1).border(th.rule2);
    defer box.end();
    {
        var head = ui.div(c).row().wFull().gap(10).itemsCenter().justifyBetween();
        defer head.end();
        var l = ui.div(c).row().gap(10).itemsCenter();
        th.mono(c, x.key, 11, th.sig);
        th.num(c, x.name, 20, th.bone);
        l.end();
        if (x.open) |route| {
            if (th.toggle(c, "Open →", false)) {
                s.closeSetup();
                s.go(route);
                if (route == .topology) s.topo_tab = if (x.compare) .compare else .chain;
            }
        } else if (th.toggle(c, "Open →", false)) {
            s.closeSetup();
            if (std.mem.eql(u8, x.name, "Terminal")) s.term_open = true else s.search_open = true;
        }
    }
    ui.text(c, x.what, .{ .size = 12, .color = th.bone2, .wrap = true });
}

fn para(c: *ui.Context, text: []const u8) void {
    var p = ui.div(c).wFull().pb(6);
    defer p.end();
    ui.text(c, text, .{ .size = 13, .color = th.bone2, .wrap = true });
}
