//! Where Kuberdev keeps its files, relative to the home folder, and how it opens a link or a
//! folder: the macOS places on a Mac, the usual XDG places on Linux.
const builtin = @import("builtin");

const mac = builtin.os.tag == .macos;

/// Settings, the topology layout, plugins and the added kubeconfig files.
pub const support = if (mac) "Library/Application Support/Kuberdev" else ".config/kuberdev";
/// This launch's log and the nine before it.
pub const logs = if (mac) "Library/Logs/Kuberdev" else ".local/state/kuberdev";
/// A downloaded update.
pub const caches = if (mac) "Library/Caches/Kuberdev" else ".cache/kuberdev";
/// Opens a link in the browser, or a folder in the file manager.
pub const opener = if (mac) "/usr/bin/open" else "/usr/bin/xdg-open";
/// "macOS" or "Linux", for the log and the smoke test.
pub const system = if (mac) "macOS" else "Linux";

/// The key that goes with letters in shortcuts: "⌘K" on a Mac, "Ctrl+K" on Linux.
pub const cmd_name = if (mac) "⌘" else "Ctrl";
pub const cmd = if (mac) "⌘" else "Ctrl+";
pub const shift_cmd = if (mac) "⇧⌘" else "Ctrl+Shift+";
pub const this_machine = if (mac) "this Mac" else "this computer";
pub const This_machine = if (mac) "This Mac" else "This computer";
pub const file_manager = if (mac) "Finder" else "Files";
/// Where the chosen app icon shows while Kuberdev runs.
pub const icon_shown = if (mac) "In the rail and the Dock." else "In the rail.";

/// How to install a tool Kuberdev uses. snap asks for the password in a window of its own.
pub const install = if (mac) .{
    .kubectl = "brew install kubectl",
    .aws = "brew install awscli",
    .tsh = "brew install teleport",
    .gcloud = "brew install --cask google-cloud-sdk",
    .az = "brew install azure-cli",
} else .{
    .kubectl = "snap install kubectl --classic",
    .aws = "snap install aws-cli --classic",
    .tsh = "the Linux package from goteleport.com/download",
    .gcloud = "snap install google-cloud-cli --classic",
    .az = "the steps at learn.microsoft.com/cli/azure/install-azure-cli-linux",
};
