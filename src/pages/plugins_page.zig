//! Settings · Plugins: Slack (an incoming webhook) and SigNoz (links and an error count).
//! The fields apply on Save, or when a plugin is turned on.
const std = @import("std");
const places = @import("../places.zig");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const plugins = @import("../plugins.zig");
const plugin_jobs = @import("../plugin_jobs.zig");
const settings = @import("settings.zig");
const dashboards = @import("dashboards.zig");

pub fn draw(s: *app.State, c: *ui.Context) void {
    slack(s, c);
    signoz(s, c);
    dashboards.settingsCard(s, c);
    {
        var box = settings.card(c, "Where these are kept");
        defer box.end();
        var r = settings.row(c, "On " ++ places.this_machine ++ " only", "~/" ++ places.support ++ "/plugins.tsv, readable by you alone and never written to the log. curl gets the webhook and the key from a private file it deletes after each request, never on its command line.");
        r.end();
    }
}

fn slack(s: *app.State, c: *ui.Context) void {
    const cfg = &s.plugins;
    const u = &s.plug;
    var box = settings.card(c, "Slack");
    defer box.end();
    {
        var r = settings.row(c, "Slack", "Posts to one channel through an incoming webhook. Issues get a Send to Slack button in the chain.");
        defer r.end();
        if (th.toggle(c, if (cfg.slack_on) "On" else "Off", cfg.slack_on)) {
            if (cfg.slack_on) {
                cfg.slack_on = false;
                plugin_jobs.save(s);
            } else if (applySlack(s)) {
                if (cfg.slack_webhook.len == 0) s.toast("Paste the webhook URL first") else {
                    cfg.slack_on = true;
                    plugin_jobs.save(s);
                }
            }
        }
    }
    {
        var block = ui.div(c).column().wFull().px(18).py(14).gap(8).border(th.rule);
        defer block.end();
        ui.text(c, "Webhook URL", .{ .size = 13, .color = th.bone });
        var line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        const r = field(c, &u.webhook, "https://hooks.slack.com/services/T…/B…/…", true);
        const dirty = !std.mem.eql(u8, u.webhook.text(), cfg.slack_webhook.slice());
        if ((th.button(c, "Save", dirty) or r.submitted) and applySlack(s)) {
            plugin_jobs.save(s);
            s.toast("Saved");
        }
    }
    {
        var r = settings.row(c, "Alert on new failing issues", c.print("While on, Kuberdev reloads the cluster every {d} minutes and posts failing issues that were not there before, at most one message a minute. The first load of a context only records what is failing.", .{plugin_jobs.alert_reload_s / 60}));
        defer r.end();
        if (th.toggle(c, if (cfg.slack_alerts) "On" else "Off", cfg.slack_alerts)) {
            cfg.slack_alerts = !cfg.slack_alerts;
            plugin_jobs.save(s);
        }
    }
    {
        var r = settings.row(c, "Test", if (u.slack_ok == null) "Sends one line to the webhook's channel." else u.slack_note.slice());
        defer r.end();
        const sending = u.busy == .slack;
        if (th.button(c, if (sending) "Sending…" else "Send test message", false) and !sending)
            plugin_jobs.sendSlack(s, "Kuberdev is connected to this channel. Failing issues you send, or that appear while alerts are on, land here.");
    }
    howto(c, "To get a webhook: in Slack, open the app directory, add Incoming WebHooks (or create an app at api.slack.com/apps and turn on Incoming Webhooks), pick the channel, and copy the URL.");
}

fn signoz(s: *app.State, c: *ui.Context) void {
    const cfg = &s.plugins;
    const u = &s.plug;
    var box = settings.card(c, "SigNoz");
    defer box.end();
    {
        var r = settings.row(c, "SigNoz", "Pods, workloads, namespaces and nodes in the chain open their logs in SigNoz; workloads and Services open their traces.");
        defer r.end();
        if (th.toggle(c, if (cfg.signoz_on) "On" else "Off", cfg.signoz_on)) {
            if (cfg.signoz_on) {
                cfg.signoz_on = false;
                plugin_jobs.save(s);
            } else if (applySignoz(s)) {
                cfg.signoz_on = true;
                plugin_jobs.save(s);
            }
        }
    }
    {
        var block = ui.div(c).column().wFull().px(18).py(14).gap(8).border(th.rule);
        defer block.end();
        ui.text(c, "Address", .{ .size = 13, .color = th.bone });
        var line1 = ui.div(c).row().wFull();
        const r1 = field(c, &u.url, "https://signoz.example.com", false);
        line1.end();
        ui.text(c, "API key (optional, to count error logs)", .{ .size = 13, .color = th.bone });
        var line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        const r2 = field(c, &u.key, "SigNoz · Settings · API Keys · a Viewer key is enough", true);
        const dirty = !std.mem.eql(u8, u.url.text(), cfg.signoz_url.slice()) or !std.mem.eql(u8, u.key.text(), cfg.signoz_key.slice());
        if ((th.button(c, "Save", dirty) or r1.submitted or r2.submitted) and applySignoz(s)) {
            plugin_jobs.save(s);
            s.toast("Saved");
        }
    }
    {
        var r = settings.row(c, "Test", if (u.signoz_ok == null) "Checks SigNoz's health, and the API key with a one-minute query." else u.signoz_note.slice());
        defer r.end();
        const testing = u.busy == .signoz_test;
        if (th.button(c, if (testing) "Testing…" else "Test connection", false) and !testing) {
            if (applySignoz(s)) plugin_jobs.testSignoz(s);
        }
    }
    howto(c, "Logs are matched on k8s.namespace.name, k8s.pod.name, k8s.deployment.name and k8s.node.name, which SigNoz's Kubernetes collector adds. Traces are matched on service.name, guessed from the workload or Service name.");
}

fn field(c: *ui.Context, buf: *ui.TextBuffer, hint: []const u8, secret: bool) ui.TextFieldResult {
    var f = ui.div(c).row().grow().h(32).px(10).itemsCenter().bg(th.ink0).border(th.rule2);
    defer f.end();
    // Secrets: shown as bullets and kept off the clipboard.
    return ui.textField(c, buf, .{ .placeholder = hint, .width = .fill, .bare = true, .size = 12, .password = secret });
}

fn howto(c: *ui.Context, text: []const u8) void {
    var p = ui.div(c).wFull().px(18).py(12);
    defer p.end();
    ui.text(c, text, .{ .size = 11, .color = th.bone4, .wrap = true });
}

/// Copies the webhook field into the config when it is empty or a Slack webhook.
fn applySlack(s: *app.State) bool {
    const v = std.mem.trim(u8, s.plug.webhook.text(), " \t");
    if (v.len > 0 and !plugins.validWebhook(v)) {
        s.toast("That is not a Slack webhook: it starts with https://hooks.slack.com/services/");
        return false;
    }
    s.plugins.slack_webhook.set(v);
    if (v.len == 0) s.plugins.slack_on = false;
    s.plug.slack_ok = null;
    return true;
}

fn applySignoz(s: *app.State) bool {
    const url = std.mem.trim(u8, s.plug.url.text(), " \t");
    const key = std.mem.trim(u8, s.plug.key.text(), " \t");
    if (plugins.baseUrl(url) == null) {
        s.toast("Type SigNoz's address, starting with https:// or http://");
        return false;
    }
    if (!plugins.validKey(key)) {
        s.toast("That API key looks cut short or has spaces in it");
        return false;
    }
    s.plugins.signoz_url.set(url);
    s.plugins.signoz_key.set(key);
    s.plug.signoz_ok = null;
    return true;
}
