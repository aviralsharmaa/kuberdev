//! What Kubernetes' reasons and exit codes mean, in one line each, for the inspector and the
//! issue list. The exact reason, code and message always come first; these only explain them.
const std = @import("std");

/// The meaning of a container or pod reason, or "" when there is nothing useful to add.
pub fn reason(r: []const u8) []const u8 {
    const table = [_]struct { []const u8, []const u8 }{
        .{ "CrashLoopBackOff", "the container keeps exiting, and Kubernetes waits longer before each restart" },
        .{ "ImagePullBackOff", "the image cannot be pulled: check its name and tag, and that the node may read the registry" },
        .{ "ErrImagePull", "the image cannot be pulled: check its name and tag, and that the node may read the registry" },
        .{ "InvalidImageName", "the image reference is not a valid image name" },
        .{ "CreateContainerConfigError", "a ConfigMap, Secret or key the container needs is missing" },
        .{ "CreateContainerError", "the container could not be created; the message says why" },
        .{ "RunContainerError", "the container could not be started; often its command is wrong or missing" },
        .{ "OOMKilled", "the container used more memory than its limit and was killed" },
        .{ "Error", "the container exited with a non-zero code" },
        .{ "Completed", "the container finished and exited with code 0" },
        .{ "ContainerCannotRun", "the runtime could not run the container's command" },
        .{ "DeadlineExceeded", "the job ran longer than its activeDeadlineSeconds" },
        .{ "Evicted", "the node removed the pod, usually because it ran short of memory or disk" },
        .{ "Unschedulable", "no node can take the pod; the message says what is short" },
        .{ "NodeLost", "the node running the pod stopped reporting" },
        .{ "ContainerCreating", "the container is still being created: pulling the image or mounting volumes" },
        .{ "PodInitializing", "init containers are still running" },
        .{ "NodeStatusUnknown", "the kubelet stopped reporting the node's status" },
        .{ "KubeletNotReady", "the kubelet on the node reports it is not ready" },
    };
    for (table) |row| if (std.mem.eql(u8, row[0], r)) return row[1];
    return "";
}

/// The meaning of a container exit code.
pub fn exitCode(code: i64) []const u8 {
    return switch (code) {
        0 => "exited normally",
        1 => "the program exited with an error",
        2 => "the program was called with wrong arguments",
        126 => "the command was found but could not be run",
        127 => "the command was not found in the image",
        128 => "the exit code itself was invalid",
        130 => "stopped by SIGINT",
        134 => "aborted (SIGABRT)",
        137 => "killed by SIGKILL: out of memory, or a failed liveness probe",
        139 => "crashed with a segmentation fault (SIGSEGV)",
        143 => "stopped by SIGTERM, as during a normal shutdown",
        else => if (code > 128 and code < 160) "killed by a signal (exit code 128 + the signal number)" else "the program exited with this code",
    };
}

/// "137 · killed by SIGKILL: …".
pub fn exitLine(buf: []u8, code: i64) []const u8 {
    return std.fmt.bufPrint(buf, "{d} · {s}", .{ code, exitCode(code) }) catch "";
}

test "known reasons and exit codes are explained" {
    try std.testing.expect(std.mem.indexOf(u8, reason("CrashLoopBackOff"), "keeps exiting") != null);
    try std.testing.expect(std.mem.indexOf(u8, reason("CreateContainerConfigError"), "Secret") != null);
    try std.testing.expectEqualStrings("", reason("SomethingNew"));
    try std.testing.expect(std.mem.indexOf(u8, exitCode(137), "SIGKILL") != null);
    try std.testing.expect(std.mem.indexOf(u8, exitCode(127), "not found") != null);
    try std.testing.expect(std.mem.indexOf(u8, exitCode(135), "signal") != null);
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("1 · the program exited with an error", exitLine(&buf, 1));
}
