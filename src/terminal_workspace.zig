const std = @import("std");
const builtin = @import("builtin");
const myzig = @import("myzig");
const ui = myzig.ui;
const terminal = @import("terminal");
const process = @import("process.zig");
const th = @import("ui_theme.zig");

pub const max_tabs = 8;

/// The terminal in the app's own colors (ui_theme.zig's palettes), dark and light: the drawer's
/// ink as background, bone text, a lime cursor, and the state colors for red and yellow, so a
/// shell reads as part of the page. The terminal follows the appearance as it changes.
const dark_terminal: terminal.Theme = .{
    .background = 0x0b0b0a, // ink0
    .foreground = 0xeceae1, // bone
    .cursor = 0xd6f53d, // sig
    .cursor_text = 0x0b0b0a,
    .selection = 0x3a4219, // sig over ink0
    .selection_text = 0xeceae1,
    .palette = .{
        0x34332e, 0xff4b3a, 0xa6d93b, 0xf4b740, 0x6ea8fe, 0xc792ea, 0x5fd3c4, 0xb8b5aa,
        0x858277, 0xff7a6b, 0xd6f53d, 0xffd27a, 0x9cc3ff, 0xdeb3f5, 0x8ee6da, 0xeceae1,
    },
};

const light_terminal: terminal.Theme = .{
    .background = 0xf4f3ee, // ink0
    .foreground = 0x1a1916, // bone
    .cursor = 0x4a7a0a, // sig
    .cursor_text = 0xfbfaf6,
    .selection = 0xd8e4b4, // sig over ink0
    .selection_text = 0x1a1916,
    // "White" stays readable on the light ink: programs print it as plain text.
    .palette = .{
        0x1a1916, 0xcf2a1b, 0x3f6b08, 0xb45309, 0x1f5fbf, 0x8e3fb0, 0x0f7d74, 0x6e6b61,
        0x7d7a70, 0xe0442f, 0x4a7a0a, 0xc26a00, 0x2b6fd6, 0xa24fc4, 0x13958b, 0x45433c,
    },
};

/// `base` with the ground, text, cursor and selection of a palette: a style file that changes
/// the page colors changes the terminal's with them. The 16 ANSI colors stay as they are.
fn withPalette(base: terminal.Theme, p: th.Palette) terminal.Theme {
    if (std.meta.eql(p, if (base.background == dark_terminal.background) th.default_dark else th.default_light)) return base;
    var t = base;
    t.background = p.ink0;
    t.foreground = p.bone;
    t.cursor = p.sig;
    t.cursor_text = p.ink0;
    t.selection = mixRgb(p.ink0, p.sig, 0.22);
    t.selection_text = p.bone;
    return t;
}

fn mixRgb(a: u24, b: u24, f: f32) u24 {
    var out: u24 = 0;
    inline for ([_]u5{ 16, 8, 0 }) |shift| {
        const x: f32 = @floatFromInt((a >> shift) & 0xff);
        const y: f32 = @floatFromInt((b >> shift) & 0xff);
        out |= @as(u24, @intFromFloat(@round(x + (y - x) * f))) << shift;
    }
    return out;
}

pub const Workspace = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    window: ?*myzig.Window = null,
    tabs: [max_tabs]?*Tab = undefined,
    count: usize = 0,
    selected: usize = 0,
    next_id: u64 = 1,
    context: []u8 = &.{},
    /// "KUBECONFIG=..." for new tabs when the setup added kubeconfig files, else empty.
    kubeconfig_env: []u8 = &.{},
    issue: [192]u8 = undefined,
    issue_len: usize = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) Workspace {
        var workspace: Workspace = .{ .gpa = gpa, .io = io };
        @memset(&workspace.tabs, null);
        return workspace;
    }

    pub fn deinit(w: *Workspace) void {
        while (w.count > 0) w.close(w.count - 1);
        if (w.context.len > 0) w.gpa.free(w.context);
        if (w.kubeconfig_env.len > 0) w.gpa.free(w.kubeconfig_env);
        w.* = undefined;
    }

    pub fn setWindow(w: *Workspace, window: *myzig.Window) void {
        w.window = window;
    }

    pub fn setContext(w: *Workspace, value: []const u8) void {
        if (std.mem.eql(u8, w.context, value)) return;
        const initial_context = w.context.len == 0;
        const next = w.gpa.dupe(u8, value) catch return;
        if (w.context.len > 0) w.gpa.free(w.context);
        w.context = next;
        // Installing functions writes to the PTY. It is safe for tabs opened
        // before the first inventory arrives, but a later context switch must
        // not inject text into an interactive program already running.
        if (initial_context) {
            for (w.tabs[0..w.count]) |maybe_tab| if (maybe_tab) |tab| w.installContext(tab);
        } else if (w.count > 0) {
            // Preserve interactive programs in existing tabs and select a new
            // shell whose kubectl wrapper uses the newly selected context.
            w.add() catch |err| w.setIssue(@errorName(err));
        }
    }

    /// The KUBECONFIG new tabs start with (null: the inherited one). Open tabs keep theirs.
    pub fn setKubeconfig(w: *Workspace, value: ?[]const u8) void {
        if (w.kubeconfig_env.len > 0) w.gpa.free(w.kubeconfig_env);
        w.kubeconfig_env = &.{};
        if (value) |v| w.kubeconfig_env = std.fmt.allocPrint(w.gpa, "KUBECONFIG={s}", .{v}) catch &.{};
    }

    /// Types `bytes` into the selected tab's shell, as if from the keyboard.
    pub fn send(w: *Workspace, bytes: []const u8) void {
        if (w.selectedTab()) |tab| tab.term.send(bytes);
    }

    pub fn ensureTab(w: *Workspace) void {
        if (w.count == 0) w.add() catch |err| w.setIssue(@errorName(err));
    }

    pub fn add(w: *Workspace) !void {
        if (w.count >= max_tabs) return error.TooManyTerminalTabs;
        const tab = try w.gpa.create(Tab);
        errdefer w.gpa.destroy(tab);
        tab.* = .{ .workspace = w, .id = w.next_id };
        tab.path_env = try terminalPath(w.gpa);
        errdefer w.gpa.free(tab.path_env);
        tab.kube_env = try w.gpa.dupe(u8, w.kubeconfig_env);
        errdefer w.gpa.free(tab.kube_env);
        tab.env = .{ tab.path_env, tab.kube_env };
        w.next_id += 1;
        const initial_title = std.fmt.bufPrint(&tab.title, "Shell {d}", .{tab.id}) catch "";
        tab.title_len = initial_title.len;
        if (tab.title_len == 0) tab.setTitle("Shell");
        tab.term = try terminal.Terminal.create(w.gpa, w.io, .{
            .theme = withPalette(light_terminal, th.light_palette),
            .dark_theme = withPalette(dark_terminal, th.dark_palette),
            .on_event = .{ .ctx = tab, .func = Tab.onEvent },
            .scrollback = 16 * 1024 * 1024,
            .font_size = 12.5,
            .env = if (tab.kube_env.len > 0) &tab.env else tab.env[0..1],
        });
        w.tabs[w.count] = tab;
        w.selected = w.count;
        w.count += 1;
        tab.term.start();
        w.installContext(tab);
        w.issue_len = 0;
    }

    pub fn close(w: *Workspace, index: usize) void {
        if (index >= w.count) return;
        const tab = w.tabs[index] orelse return;
        tab.term.destroy();
        w.gpa.free(tab.path_env);
        w.gpa.free(tab.kube_env);
        w.gpa.destroy(tab);
        var cursor = index;
        while (cursor + 1 < w.count) : (cursor += 1) w.tabs[cursor] = w.tabs[cursor + 1];
        w.count -= 1;
        w.tabs[w.count] = null;
        if (w.count == 0) {
            w.selected = 0;
        } else if (w.selected >= w.count) {
            w.selected = w.count - 1;
        } else if (index < w.selected) {
            w.selected -= 1;
        }
    }

    pub fn interrupt(w: *Workspace) void {
        if (w.selectedTab()) |tab| tab.term.send("\x03");
    }

    pub fn clear(w: *Workspace) void {
        if (w.selectedTab()) |tab| tab.term.send("\x0c");
    }

    pub fn feed(w: *Workspace, bytes: []const u8) void {
        if (w.selectedTab()) |tab| {
            tab.term.feed(bytes);
            if (w.window) |window| window.redraw();
        }
    }

    pub fn tabsView(w: *Workspace, c: *ui.Context) void {
        var close_index: ?usize = null;
        ui.row(c, .{ .width = .fill, .gap = 4, .align_items = .center, .padding = .{ .left = 8, .right = 8, .top = 4, .bottom = 4 }, .background = c.theme.surface });
        for (w.tabs[0..w.count], 0..) |maybe_tab, index| {
            const tab = maybe_tab.?;
            c.next_key_int = tab.id;
            ui.row(c, .{ .gap = 4, .align_items = .center, .padding = .xy(7, 4), .radius = 6, .background = if (index == w.selected) c.theme.surface_hover else null });
            if (ui.button(c, tab.titleText(), .{ .variant = .ghost, .size = 11 }).clicked) w.selected = index;
            if (ui.button(c, "", .{ .variant = .ghost, .size = 10, .icon = "xmark" }).clicked) close_index = index;
            ui.end(c);
        }
        if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = "plus", .disabled = w.count >= max_tabs }).clicked) w.add() catch |err| w.setIssue(@errorName(err));
        ui.spacer(c);
        if (w.selectedTab()) |tab| if (tab.exited) ui.text(c, "Exited", .{ .size = 10, .color = c.theme.muted });
        ui.end(c);
        if (close_index) |index| {
            w.close(index);
            if (w.count == 0) w.ensureTab();
        }
    }

    pub fn terminalView(w: *Workspace, c: *ui.Context) void {
        if (w.selectedTab()) |tab| {
            terminal.view(c, tab.term, .{ .autofocus = true, .padding = 6 });
        } else {
            ui.column(c, .{ .width = .fill, .height = .fill, .align_items = .center, .justify = .center, .gap = 8 });
            ui.text(c, "Terminal unavailable", .{ .weight = .semibold });
            ui.text(c, if (w.issue_len > 0) w.issue[0..w.issue_len] else "Could not create a terminal session.", .{ .size = 11, .color = c.theme.muted });
            if (ui.button(c, "Try again", .{}).clicked) w.ensureTab();
            ui.end(c);
        }
    }

    fn selectedTab(w: *Workspace) ?*Tab {
        if (w.count == 0 or w.selected >= w.count) return null;
        return w.tabs[w.selected];
    }

    fn installContext(w: *Workspace, tab: *Tab) void {
        if (w.context.len == 0) return;
        const kubectl_location = process.locate(w.io, .kubectl) orelse return;
        const kubectl = kubectl_location.path();
        const path = shellQuote(w.gpa, kubectl) catch return;
        defer w.gpa.free(path);
        const context = shellQuote(w.gpa, w.context) catch return;
        defer w.gpa.free(context);
        const source = std.fmt.allocPrint(
            w.gpa,
            "function kubectl {{\n" ++
                "  local verb=\"\" skip=0 arg\n" ++
                "  for arg in \"$@\"; do\n" ++
                "    if (( skip )); then skip=0; continue; fi\n" ++
                "    case \"$arg\" in\n" ++
                "      -n|--namespace|--context|--kubeconfig|--cluster|--user|--server|--token|--request-timeout|--as|--as-group) skip=1 ;;\n" ++
                "      --*=*|-*) ;;\n" ++
                "      *) verb=\"$arg\"; break ;;\n" ++
                "    esac\n" ++
                "  done\n" ++
                "  case \"$verb\" in\n" ++
                "    get|describe|logs|top|api-resources|api-versions|explain|auth|cluster-info|version|diff|completion|\"\") ;;\n" ++
                "    *) {s} ;;\n" ++
                "  esac\n" ++
                "  command {s} --context {s} \"$@\"\n" ++
                "}}\n" ++
                "function sudo {{ printf '%s\\n' 'sudo does not run in the Kuberdev terminal. Use a terminal of your own for it.'; return 126; }}\n" ++
                "export KUBERDEV_CONTEXT={s}\nexport CLUSTER_CONTEXT={s}\nclear\n",
            .{ confirmLine(), path, context, context, context },
        ) catch return;
        defer w.gpa.free(source);
        tab.term.send(source);
    }

    fn setIssue(w: *Workspace, text: []const u8) void {
        w.issue_len = @min(text.len, w.issue.len);
        @memcpy(w.issue[0..w.issue_len], text[0..w.issue_len]);
    }
};

const Tab = struct {
    workspace: *Workspace,
    term: *terminal.Terminal = undefined,
    id: u64,
    title: [128]u8 = undefined,
    title_len: usize = 0,
    exited: bool = false,
    path_env: []u8 = undefined,
    kube_env: []u8 = undefined,
    env: [2][]const u8 = undefined,

    fn titleText(tab: *const Tab) []const u8 {
        return tab.title[0..tab.title_len];
    }

    fn setTitle(tab: *Tab, value: []const u8) void {
        tab.title_len = @min(value.len, tab.title.len);
        @memcpy(tab.title[0..tab.title_len], value[0..tab.title_len]);
    }

    fn onEvent(raw: ?*anyopaque, term: *terminal.Terminal, event: terminal.Event) void {
        const tab: *Tab = @ptrCast(@alignCast(raw.?));
        switch (event) {
            .title => {
                const title = term.title(tab.workspace.gpa) catch return;
                defer tab.workspace.gpa.free(title);
                if (title.len > 0) tab.setTitle(title);
            },
            .exit => tab.exited = true,
            .output, .bell, .notify => {},
        }
        if (tab.workspace.window) |window| window.redraw();
    }
};

fn terminalPath(a: std.mem.Allocator) ![]u8 {
    const home = if (std.c.getenv("HOME")) |value| std.mem.span(value) else "";
    const inherited = if (std.c.getenv("PATH")) |value| std.mem.span(value) else "";
    const path = try process.searchPath(a, home, inherited);
    defer a.free(path);
    return std.fmt.allocPrint(a, "PATH={s}", .{path});
}

/// The question before a kubectl command that changes something. The terminal runs $SHELL
/// (zsh when unset on a Mac): zsh takes one key, bash (Ubuntu's shell) a line.
fn confirmLine() []const u8 {
    const shell = if (std.c.getenv("SHELL")) |v| std.mem.span(v) else if (builtin.os.tag == .macos) "/bin/zsh" else "/bin/sh";
    if (std.mem.eql(u8, std.fs.path.basename(shell), "zsh"))
        return "read -q \"REPLY?Kuberdev: run mutating kubectl command '$verb'? [y/N] \" || { print; return 130; }; print";
    return "read -r -p \"Kuberdev: run mutating kubectl command '$verb'? [y/N] \" REPLY; case \"$REPLY\" in [yY]*) ;; *) return 130 ;; esac";
}

fn shellQuote(a: std.mem.Allocator, input: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    try output.append(a, '\'');
    for (input) |byte| {
        if (byte == '\'') try output.appendSlice(a, "'\\''") else try output.append(a, byte);
    }
    try output.append(a, '\'');
    return output.toOwnedSlice(a);
}

test "workspace starts without tabs" {
    const workspace = Workspace.init(std.testing.allocator, std.testing.io);
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
}

test "workspace creates switches and closes multiple PTY tabs" {
    var workspace = Workspace.init(std.testing.allocator, std.testing.io);
    defer workspace.deinit();
    try workspace.add();
    try workspace.add();
    try std.testing.expectEqual(@as(usize, 2), workspace.count);
    try std.testing.expectEqual(@as(usize, 1), workspace.selected);
    workspace.close(1);
    try std.testing.expectEqual(@as(usize, 1), workspace.count);
    try std.testing.expectEqual(@as(usize, 0), workspace.selected);
}

test "shell quoting protects context names" {
    const quoted = try shellQuote(std.testing.allocator, "team's context");
    defer std.testing.allocator.free(quoted);
    try std.testing.expectEqualStrings("'team'\\''s context'", quoted);
}
