const std = @import("std");

pub const Kind = enum { kubectl, shell };

pub const Parsed = struct {
    kind: Kind,
    source: []const u8,
    requires_confirmation: bool,
};

const kubectl_shorthand = [_][]const u8{
    "get", "describe", "logs", "top", "api-resources", "api-versions", "explain", "auth",
    "cluster-info", "version", "apply", "create", "delete", "edit", "label", "annotate",
    "patch", "replace", "scale", "taint", "cordon", "uncordon", "drain", "rollout",
    "autoscale", "expose", "port-forward", "debug", "certificate",
};

const mutating = [_][]const u8{
    "apply", "create", "delete", "edit", "label", "annotate", "patch", "replace", "scale",
    "set", "taint", "cordon", "uncordon", "drain", "rollout", "autoscale", "expose", "run",
    "exec", "cp", "attach", "port-forward", "debug", "config", "certificate",
};

pub fn parse(input: []const u8) !Parsed {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (trimmed.len == 0) return error.EmptyCommand;
    const first = firstWord(trimmed);
    const shell_syntax = std.mem.indexOfAny(u8, trimmed, "|;&<>$`") != null;
    const explicit_kubectl = std.mem.eql(u8, first, "kubectl");
    const shorthand = !shell_syntax and contains(&kubectl_shorthand, first);
    const kind: Kind = if ((explicit_kubectl and !shell_syntax) or shorthand) .kubectl else .shell;

    const verb = if (kind == .kubectl)
        if (explicit_kubectl) kubectlVerb(trimmed[first.len..]) else first
    else
        first;
    const confirm = if (kind == .kubectl)
        contains(&mutating, verb)
    else
        contains(&.{ "rm", "sudo", "shutdown", "reboot", "kill", "pkill" }, verb);

    return .{ .kind = kind, .source = trimmed, .requires_confirmation = confirm };
}

fn firstWord(s: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, s, " \t\r\n") orelse s.len;
    return s[0..end];
}

fn kubectlVerb(remainder: []const u8) []const u8 {
    var words = std.mem.tokenizeAny(u8, remainder, " \t\r\n");
    while (words.next()) |word| {
        if (word.len == 0) continue;
        if (word[0] != '-') return word;
        if (std.mem.eql(u8, word, "-n") or std.mem.eql(u8, word, "--namespace") or std.mem.eql(u8, word, "--context")) _ = words.next();
    }
    return "";
}

fn contains(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (std.mem.eql(u8, item, needle)) return true;
    return false;
}

test "kubectl commands and pipelines" {
    const get = try parse("kubectl get pods -A");
    try std.testing.expectEqual(Kind.kubectl, get.kind);
    try std.testing.expect(!get.requires_confirmation);
    const delete = try parse("kubectl -n default delete pod api");
    try std.testing.expect(delete.requires_confirmation);
    const pipe = try parse("kubectl get pods | grep api");
    try std.testing.expectEqual(Kind.shell, pipe.kind);
}

test "shell commands" {
    try std.testing.expectEqual(Kind.shell, (try parse("cp a b")).kind);
    try std.testing.expect((try parse("sudo whoami")).requires_confirmation);
}
