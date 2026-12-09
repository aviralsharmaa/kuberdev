const std = @import("std");

pub const Kind = enum { kubectl, shell };

pub const Parsed = struct {
    kind: Kind,
    source: []const u8,
    requires_confirmation: bool,
};

const kubectl_shorthand = [_][]const u8{
    "get",          "describe", "logs",         "top",    "api-resources", "api-versions", "explain", "auth",
    "cluster-info", "version",  "apply",        "create", "delete",        "edit",         "label",   "annotate",
    "patch",        "replace",  "scale",        "taint",  "cordon",        "uncordon",     "drain",   "rollout",
    "autoscale",    "expose",   "port-forward", "debug",  "certificate",
};

const read_only_kubectl = [_][]const u8{
    "get",          "describe", "logs", "top",        "api-resources", "api-versions", "explain", "auth",
    "cluster-info", "version",  "diff", "completion",
};

const mutating_kubectl = [_][]const u8{
    "apply", "create", "delete", "edit",         "label", "annotate", "patch",       "replace", "scale",
    "set",   "taint",  "cordon", "uncordon",     "drain", "rollout",  "autoscale",   "expose",  "run",
    "exec",  "cp",     "attach", "port-forward", "debug", "config",   "certificate",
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
        !contains(&read_only_kubectl, verb)
    else
        shellRequiresConfirmation(trimmed);

    return .{ .kind = kind, .source = trimmed, .requires_confirmation = confirm };
}

fn firstWord(s: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, s, " \t\r\n") orelse s.len;
    return s[0..end];
}

fn kubectlVerb(remainder: []const u8) []const u8 {
    const flags_with_value = [_][]const u8{
        "-n",           "--namespace",       "--context", "--kubeconfig", "--cluster",   "--user",                  "--server",
        "--token",      "--request-timeout", "--as",      "--as-group",   "--cache-dir", "--certificate-authority", "--client-certificate",
        "--client-key", "--tls-server-name",
    };
    var words = std.mem.tokenizeAny(u8, remainder, " \t\r\n");
    while (words.next()) |word| {
        if (word.len == 0) continue;
        if (std.mem.eql(u8, word, "--")) return words.next() orelse "";
        if (word[0] != '-') return word;
        if (std.mem.indexOfScalar(u8, word, '=') == null and contains(&flags_with_value, word)) _ = words.next();
    }
    return "";
}

fn shellRequiresConfirmation(source: []const u8) bool {
    const dangerous = [_][]const u8{
        "rm",       "sudo",  "shutdown", "reboot",    "kill", "pkill", "killall", "dd", "mkfs",
        "diskutil", "chmod", "chown",    "launchctl",
    };
    var saw_kubectl = false;
    var words = std.mem.tokenizeAny(u8, source, " \t\r\n|;&(){}");
    while (words.next()) |raw| {
        const unquoted = std.mem.trim(u8, raw, "'\"");
        const slash = std.mem.lastIndexOfScalar(u8, unquoted, '/');
        const word = if (slash) |index| unquoted[index + 1 ..] else unquoted;
        if (contains(&dangerous, word)) return true;
        if (std.mem.eql(u8, word, "kubectl")) {
            saw_kubectl = true;
            continue;
        }
        if (saw_kubectl and contains(&mutating_kubectl, word)) return true;
        if (contains(&mutating_kubectl, word) and std.mem.startsWith(u8, std.mem.trimStart(u8, source, " \t"), word)) return true;
    }
    return false;
}

fn contains(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (std.mem.eql(u8, item, needle)) return true;
    return false;
}

test "kubectl commands and pipelines" {
    const get = try parse("kubectl get pods -A");
    try std.testing.expectEqual(Kind.kubectl, get.kind);
    try std.testing.expect(!get.requires_confirmation);
    const flagged_get = try parse("kubectl --kubeconfig /tmp/config --context prod get pods");
    try std.testing.expect(!flagged_get.requires_confirmation);
    const delete = try parse("kubectl -n default delete pod api");
    try std.testing.expect(delete.requires_confirmation);
    const unknown = try parse("kubectl plugin-that-may-write");
    try std.testing.expect(unknown.requires_confirmation);
    const pipe = try parse("kubectl get pods | grep api");
    try std.testing.expectEqual(Kind.shell, pipe.kind);
    try std.testing.expect(!pipe.requires_confirmation);
    try std.testing.expect((try parse("kubectl delete pod api | cat")).requires_confirmation);
}

test "shell commands" {
    try std.testing.expectEqual(Kind.shell, (try parse("cp a b")).kind);
    try std.testing.expect((try parse("sudo whoami")).requires_confirmation);
    try std.testing.expect((try parse("/bin/rm -f stale")).requires_confirmation);
}
