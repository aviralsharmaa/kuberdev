//! A style file: the colors, corners, borders, shadow, fonts and app icon of Kuberdev, set from
//! one plain text file instead of the source. Without one the app looks as it always did.
//!
//!     # ~/Library/Application Support/Kuberdev/style.conf  (see resources/styles/)
//!     radius = 8              # corner radius of cards, buttons and fields, in points
//!     border_width = 1
//!     shadow_opacity = 0.28   # 0 (the default) draws no shadow
//!     shadow_blur = 6
//!     shadow_y = 4
//!     icon = ./icon.png       # a PNG, or the name of a built-in icon (06-gada-prompt)
//!     [dark]
//!     ink0 = #0d1017          # every color of ui_theme.Palette; [light] is the other appearance
//!
//! Which file is used: KUBERDEV_STYLE=<path>, else the file chosen in Settings · General, else
//! `style.conf` in the settings folder. A line that is not understood is skipped and counted.
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const ui = myzig.ui;
const app = @import("app_state.zig");
const th = @import("ui_theme.zig");
const logos = @import("logos.zig");
const log = @import("log.zig");
const places = @import("places.zig");

const max_file = 64 << 10;
const max_icon = 8 << 20;

/// A short text kept in place, so nothing a style file names needs freeing.
pub const Str = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn get(s: *const Str) []const u8 {
        return s.buf[0..s.len];
    }

    pub fn set(s: *Str, v: []const u8) void {
        s.len = @min(v.len, s.buf.len);
        @memcpy(s.buf[0..s.len], v[0..s.len]);
    }
};

pub const Look = struct {
    /// Forces the dark or light appearance for this launch; null leaves the saved one.
    mode: ?th.Mode = null,
    dark: th.Palette = th.default_dark,
    light: th.Palette = th.default_light,
    /// Null keeps what each box draws now (square corners, a 1 pt border).
    radius: ?f32 = null,
    border_width: ?f32 = null,
    /// Corners curved as macOS curves its own, rather than as circles.
    continuous: bool = false,
    shadow_opacity: f32 = 0,
    shadow_blur: f32 = 12,
    shadow_y: f32 = 4,
    shadow_color: u24 = 0x000000,
    font: Str = .{},
    mono_font: Str = .{},
    title_font: Str = .{},
    icon: Str = .{},
    /// Lines that were neither a comment, a section nor a known setting.
    ignored: u32 = 0,
    /// The first of them, for the Settings page.
    first_ignored: Str = .{},
};

/// What the last load found, for the Settings page.
pub const Status = struct {
    path: Str = .{},
    /// A line on the outcome: "Applied", or why not.
    note: Str = .{},
    ok: bool = false,
};

pub var status: Status = .{};
/// The look in force; null when there is none and the app draws as it always did.
var current: ?Look = null;
var held: Look = .{};
var icon_serial: u32 = 0;
/// The last picture loaded, kept so reloading the same style reuses it.
var last_icon: ?logos.Logo = null;

// ---------------------------------------------------------------- parsing

fn parseColor(v: []const u8) ?u24 {
    var t = v;
    if (std.mem.startsWith(u8, t, "#")) t = t[1..] else if (std.mem.startsWith(u8, t, "0x")) t = t[2..];
    if (t.len != 6) return null;
    return std.fmt.parseInt(u24, t, 16) catch null;
}

fn parseNum(v: []const u8) ?f32 {
    const n = std.fmt.parseFloat(f32, v) catch return null;
    return if (std.math.isFinite(n) and n >= 0 and n <= 1000) n else null;
}

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and (v[0] == '"' or v[0] == '\'') and v[v.len - 1] == v[0]) return v[1 .. v.len - 1];
    return v;
}

const Section = enum { both, dark, light };

/// Sets palette color `key` in `p`; false when `key` names none.
fn setColor(p: *th.Palette, key: []const u8, value: u24) bool {
    const names = comptime std.meta.fieldNames(th.Palette);
    inline for (names) |name| {
        if (std.mem.eql(u8, key, name)) {
            @field(p, name) = value;
            return true;
        }
    }
    return false;
}

/// Six hex digits, then the end or a space: what follows the '#' of a color.
fn isColorAt(rest: []const u8) bool {
    if (rest.len < 6) return false;
    for (rest[0..6]) |h| if (!std.ascii.isHex(h)) return false;
    return rest.len == 6 or rest[6] == ' ' or rest[6] == '\t' or rest[6] == '\r';
}

/// `raw` without a trailing ` # note` or ` ; note` (a '#' that starts a color, or sits inside
/// quotes, is kept).
fn stripComment(raw: []const u8) []const u8 {
    var quote: u8 = 0;
    for (raw, 0..) |ch, i| {
        if (quote != 0) {
            if (ch == quote) quote = 0;
        } else if (ch == '"' or ch == '\'') {
            quote = ch;
        } else if ((ch == '#' or ch == ';') and (i == 0 or raw[i - 1] == ' ' or raw[i - 1] == '\t')) {
            // `# note` is a comment; `#0d1017` after `= ` is a color.
            if (!(ch == '#' and isColorAt(raw[i + 1 ..]))) return raw[0..i];
        }
    }
    return raw;
}

pub fn parse(text: []const u8) Look {
    var look: Look = .{};
    var section: Section = .both;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') {
            const name = std.mem.trim(u8, line, "[] \t");
            if (std.ascii.eqlIgnoreCase(name, "dark")) section = .dark else if (std.ascii.eqlIgnoreCase(name, "light")) section = .light else if (std.ascii.eqlIgnoreCase(name, "look") or std.ascii.eqlIgnoreCase(name, "style")) section = .both else skip(&look, line);
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse {
            skip(&look, line);
            continue;
        };
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = unquote(std.mem.trim(u8, line[eq + 1 ..], " \t"));
        if (!setOne(&look, section, key, value)) skip(&look, line);
    }
    return look;
}

fn skip(look: *Look, line: []const u8) void {
    if (look.ignored == 0) look.first_ignored.set(line);
    look.ignored += 1;
}

fn setOne(look: *Look, section: Section, key: []const u8, value: []const u8) bool {
    if (parseColor(value)) |c| {
        var ok = false;
        if (section != .light) ok = setColor(&look.dark, key, c) or ok;
        if (section != .dark) ok = setColor(&look.light, key, c) or ok;
        if (ok) return true;
    }
    const eql = std.mem.eql;
    if (eql(u8, key, "mode")) {
        look.mode = std.meta.stringToEnum(th.Mode, value) orelse return false;
    } else if (eql(u8, key, "radius")) {
        look.radius = parseNum(value) orelse return false;
    } else if (eql(u8, key, "border_width")) {
        look.border_width = parseNum(value) orelse return false;
    } else if (eql(u8, key, "corners")) {
        if (eql(u8, value, "continuous")) look.continuous = true else if (eql(u8, value, "circular")) look.continuous = false else return false;
    } else if (eql(u8, key, "shadow_opacity")) {
        look.shadow_opacity = std.math.clamp(parseNum(value) orelse return false, 0, 1);
    } else if (eql(u8, key, "shadow_blur")) {
        look.shadow_blur = parseNum(value) orelse return false;
    } else if (eql(u8, key, "shadow_y")) {
        look.shadow_y = parseNum(value) orelse return false;
    } else if (eql(u8, key, "shadow_color")) {
        look.shadow_color = parseColor(value) orelse return false;
    } else if (eql(u8, key, "font")) {
        look.font.set(value);
    } else if (eql(u8, key, "mono_font")) {
        look.mono_font.set(value);
    } else if (eql(u8, key, "title_font")) {
        look.title_font.set(value);
    } else if (eql(u8, key, "icon")) {
        look.icon.set(value);
    } else return false;
    return true;
}

// ---------------------------------------------------------------- applying

fn orNull(s: *const Str) ?[]const u8 {
    return if (s.len > 0) s.get() else null;
}

/// Makes `look` the look of the app: the palettes, fonts and shape. The icon is `loadIcon`'s.
pub fn apply(look: Look) void {
    held = look;
    th.dark_palette = held.dark;
    th.light_palette = held.light;
    th.font = orNull(&held.font);
    th.mono_font = orNull(&held.mono_font);
    th.num_family = orNull(&held.title_font) orelse "DIN Condensed";
    current = held;
    th.set(held.mode orelse th.chosen_mode);
}

/// Back to the look the app ships with.
pub fn reset() void {
    held = .{};
    current = null;
    th.dark_palette = th.default_dark;
    th.light_palette = th.default_light;
    th.font = null;
    th.mono_font = null;
    th.num_family = "DIN Condensed";
    logos.custom = null;
    th.set(th.chosen_mode);
}

/// Runs once per frame after the page is built and before it is laid out: gives every box the
/// style file's corners, border width and shadow. A bordered box with a fill, or a control, is a
/// card, a button or a field; bordered text rows and hairlines are left square, and so are the
/// grids drawn as one-point gaps over a colored ground.
pub fn restyle(c: *ui.Context) void {
    const look = &(current orelse return);
    if (look.radius == null and look.border_width == null and look.shadow_opacity == 0) return;
    const shadow: ui.Shadow = .{ .color = ui.Color.hex(look.shadow_color).alpha(look.shadow_opacity), .blur = look.shadow_blur, .y = look.shadow_y };
    for (c.nodes.items) |*n| {
        const st = &n.style;
        if (st.border == null) continue;
        if (look.border_width) |w| st.border_width = w;
        const box = st.background != null or st.control;
        // Status marks (8 pt squares) keep their shape: it backs the color for color-blind
        // readers, so a radius must not turn them into dots.
        const tiny = switch (st.width) {
            .px => |w| w < 16,
            else => false,
        };
        if (tiny) continue;
        if (look.radius) |r| if (box and st.radius == 0) {
            st.radius = r;
            if (look.continuous) st.corners = .continuous;
        };
        // Only cards and menus lift; buttons, pills and fields stay flat.
        if (look.shadow_opacity > 0 and st.background != null and !st.control and st.radius > 0 and st.radius < 1000) st.shadow = shadow;
    }
}

// ---------------------------------------------------------------- the file

fn homeDir() []const u8 {
    return if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
}

/// `p` with a leading `~/` expanded and a relative path taken from `base` (a folder), in `buf`.
fn resolvePath(buf: []u8, base: []const u8, p: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, p, "~/")) return std.fmt.bufPrint(buf, "{s}/{s}", .{ homeDir(), p[2..] }) catch null;
    if (std.fs.path.isAbsolute(p)) return std.fmt.bufPrint(buf, "{s}", .{p}) catch null;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ base, p }) catch null;
}

/// The file in force: KUBERDEV_STYLE, the one chosen in Settings, else `style.conf` if it exists.
pub fn pathInForce(s: *app.State, buf: []u8) ?[]const u8 {
    if (std.c.getenv("KUBERDEV_STYLE")) |e| {
        const v = std.mem.span(e);
        if (v.len > 0) return resolvePath(buf, ".", v);
    }
    if (s.style_file_len > 0) return std.fmt.bufPrint(buf, "{s}", .{s.style_file[0..s.style_file_len]}) catch null;
    const def = std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/style.conf", .{homeDir()}) catch return null;
    std.Io.Dir.cwd().access(s.io, def, .{}) catch return null;
    return def;
}

fn fail(msg: []const u8) void {
    status.ok = false;
    status.note.set(msg);
    log.warn("style", "{s}", .{msg});
}

/// Reads the style file in force and applies it, or restores the shipped look when there is
/// none. Main thread only.
pub fn reload(s: *app.State) void {
    scan(s);
    var pbuf: [1024]u8 = undefined;
    const path = pathInForce(s, &pbuf) orelse {
        reset();
        status = .{};
        status.note.set("No style file. Kuberdev uses its own look.");
        return;
    };
    status.path.set(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(max_file)) catch |e| {
        reset();
        var m: [160]u8 = undefined;
        fail(std.fmt.bufPrint(&m, "Could not read the style file: {s}", .{@errorName(e)}) catch "Could not read the style file.");
        return;
    };
    defer s.gpa.free(bytes);
    const look = parse(bytes);
    apply(look);
    logos.custom = null;
    var icon_note: []const u8 = "";
    if (look.icon.len > 0) icon_note = loadIcon(s, std.fs.path.dirname(path) orelse ".", look.icon.get());
    logos.showInDock(s.icon);
    status.ok = true;
    var m: [400]u8 = undefined;
    status.note.set(std.fmt.bufPrint(&m, "Applied.{s}{s}{s}", .{
        icon_note,
        if (look.ignored > 0) " Skipped a line that was not understood: " else "",
        if (look.ignored > 0) look.first_ignored.get() else "",
    }) catch "Applied.");
    log.info("style", "{s} · radius {?d} · border {?d} · shadow {d} · icon {s} · {d} lines skipped", .{ path, look.radius, look.border_width, look.shadow_opacity, if (look.icon.len > 0) look.icon.get() else "default", look.ignored });
}

/// Sets `logos.custom` from `spec`: a built-in icon's name or a PNG path. Returns a note for the
/// status line when the picture could not be used.
fn loadIcon(s: *app.State, dir: []const u8, spec: []const u8) []const u8 {
    if (logos.find(spec)) |i| {
        logos.custom = logos.all[i];
        return "";
    }
    var pbuf: [1024]u8 = undefined;
    const path = resolvePath(&pbuf, dir, spec) orelse return " The icon path is too long.";
    const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(max_icon)) catch return " The icon could not be read.";
    // Not freed: the picture cache and the Dock hold on to the bytes. One per reload.
    const png_magic = "\x89PNG\r\n\x1a\n";
    if (!std.mem.startsWith(u8, bytes, png_magic)) {
        s.gpa.free(bytes);
        return " The icon is not a PNG.";
    }
    // Width and height from the IHDR chunk: the rail draws 22 pt and the Dock 512 px, so a huge
    // picture would only cost memory in the picture atlas.
    if (bytes.len < 24 or std.mem.readInt(u32, bytes[16..20], .big) > 1024 or std.mem.readInt(u32, bytes[20..24], .big) > 1024) {
        s.gpa.free(bytes);
        return " The icon is larger than 1024 px; use a smaller PNG.";
    }
    // The same picture as last time keeps its atlas entry instead of adding one per reload.
    if (last_icon) |prev| if (std.mem.eql(u8, prev.small, bytes)) {
        s.gpa.free(bytes);
        logos.custom = prev;
        return "";
    };
    icon_serial += 1;
    const slug = std.fmt.allocPrint(s.gpa, "style-icon-{d}", .{icon_serial}) catch return " Out of memory.";
    logos.custom = .{ .slug = slug, .name = "Style file", .small = bytes, .dock = bytes };
    last_icon = logos.custom;
    return "";
}

// ---------------------------------------------------------------- the library

/// Imported styles live in `<settings folder>/styles/<name>/style.conf`, each beside its own
/// icon, so a style keeps working after the file it came from is moved or deleted. The list is
/// read when a style is imported or reloaded, never while drawing.
pub const max_styles = 32;

pub const Entry = struct { name: Str = .{}, path: Str = .{} };
pub var library: [max_styles]Entry = undefined;
pub var library_len: usize = 0;
pub var select_state: ui.SelectState = .{};

fn libraryDir(buf: []u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}/" ++ places.support ++ "/styles", .{homeDir()}) catch null;
}

/// Reads the list of imported styles, sorted by name.
pub fn scan(s: *app.State) void {
    library_len = 0;
    var dbuf: [1024]u8 = undefined;
    const dir_path = libraryDir(&dbuf) orelse return;
    var dir = std.Io.Dir.cwd().openDir(s.io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(s.io);
    var it = dir.iterate();
    while (it.next(s.io) catch null) |e| {
        if (library_len >= max_styles) break;
        if (e.kind != .directory or e.name.len == 0 or e.name[0] == '.') continue;
        var pbuf: [1024]u8 = undefined;
        const conf = std.fmt.bufPrint(&pbuf, "{s}/{s}/style.conf", .{ dir_path, e.name }) catch continue;
        std.Io.Dir.cwd().access(s.io, conf, .{}) catch continue;
        library[library_len] = .{};
        library[library_len].name.set(e.name);
        library[library_len].path.set(conf);
        library_len += 1;
    }
    std.mem.sort(Entry, library[0..library_len], {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return std.ascii.lessThanIgnoreCase(a.name.get(), b.name.get());
        }
    }.lt);
}

/// The library entry of the style in force, or null for the default (or a file outside it).
pub fn activeIndex(s: *const app.State) ?usize {
    const cur = s.style_file[0..s.style_file_len];
    for (library[0..library_len], 0..) |*e, i| if (std.mem.eql(u8, e.path.get(), cur)) return i;
    return null;
}

/// Switches to library entry `i`, or to the default look when null. Kept for the next launch.
pub fn choose(s: *app.State, i: ?usize) void {
    s.setStyleFile(if (i) |n| library[n].path.get() else "");
    reload(s);
    log.info("style", "switched to {s}", .{if (i) |n| library[n].name.get() else "default"});
    s.redraw();
}

/// A folder name from a file name: its stem, kept to letters, digits, '-' and '_'.
fn slugOf(buf: []u8, file: []const u8) []const u8 {
    var stem = std.mem.trimStart(u8, std.fs.path.basename(file), ".");
    if (std.mem.lastIndexOfScalar(u8, stem, '.')) |dot| if (dot > 0) {
        stem = stem[0..dot];
    };
    var n: usize = 0;
    for (stem) |ch| {
        if (n >= buf.len) break;
        buf[n] = if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_') ch else '-';
        n += 1;
    }
    return if (n == 0) "style" else buf[0..n];
}

/// The style text with its `icon =` line pointing at `icon.png` (the copy beside it), or as it
/// is when there is no icon line. In `gpa` memory.
fn withLocalIcon(gpa: std.mem.Allocator, text: []const u8, local: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try out.append(gpa, '\n');
        first = false;
        const t = std.mem.trim(u8, line, " \t\r");
        const is_icon = std.mem.startsWith(u8, t, "icon") and std.mem.indexOfScalar(u8, t, '=') != null and
            std.mem.eql(u8, std.mem.trim(u8, t[0..std.mem.indexOfScalar(u8, t, '=').?], " \t"), "icon");
        try out.appendSlice(gpa, if (is_icon and local) "icon = icon.png" else line);
    }
    return out.toOwnedSlice(gpa);
}

/// Copies style file `src` (and the PNG icon it names) into the library as a new style, and
/// switches to it. Returns the note shown in Settings.
pub fn importFile(s: *app.State, src: []const u8) []const u8 {
    const text = std.Io.Dir.cwd().readFileAlloc(s.io, src, s.gpa, .limited(max_file)) catch return "Could not read that file.";
    defer s.gpa.free(text);
    const look = parse(text);
    var dbuf: [1024]u8 = undefined;
    const lib = libraryDir(&dbuf) orelse return "No home folder.";
    var nbuf: [64]u8 = undefined;
    const base = slugOf(&nbuf, src);
    // A new folder: name, name-2, name-3...
    var fbuf: [1100]u8 = undefined;
    var folder: []const u8 = "";
    var n: u32 = 1;
    while (n < 100) : (n += 1) {
        folder = (if (n == 1) std.fmt.bufPrint(&fbuf, "{s}/{s}", .{ lib, base }) else std.fmt.bufPrint(&fbuf, "{s}/{s}-{d}", .{ lib, base, n })) catch return "The path is too long.";
        std.Io.Dir.cwd().access(s.io, folder, .{}) catch break;
    }
    std.Io.Dir.cwd().createDirPath(s.io, folder) catch return "Could not create the styles folder.";
    // The icon, when it is a picture file rather than a built-in icon's name.
    var local_icon = false;
    if (look.icon.len > 0 and logos.find(look.icon.get()) == null) {
        var ibuf: [1024]u8 = undefined;
        if (resolvePath(&ibuf, std.fs.path.dirname(src) orelse ".", look.icon.get())) |ip| {
            if (std.Io.Dir.cwd().readFileAlloc(s.io, ip, s.gpa, .limited(max_icon))) |png| {
                defer s.gpa.free(png);
                var obuf: [1200]u8 = undefined;
                if (std.fmt.bufPrint(&obuf, "{s}/icon.png", .{folder})) |op| {
                    if (std.Io.Dir.cwd().writeFile(s.io, .{ .sub_path = op, .data = png })) |_| {
                        local_icon = true;
                    } else |_| {}
                } else |_| {}
            } else |_| {}
        }
    }
    const out = withLocalIcon(s.gpa, text, local_icon) catch return "Out of memory.";
    defer s.gpa.free(out);
    var cbuf: [1200]u8 = undefined;
    const conf = std.fmt.bufPrint(&cbuf, "{s}/style.conf", .{folder}) catch return "The path is too long.";
    std.Io.Dir.cwd().writeFile(s.io, .{ .sub_path = conf, .data = out }) catch return "Could not write the style.";
    log.info("style", "imported {s} as {s}", .{ src, std.fs.path.basename(folder) });
    s.setStyleFile(conf);
    reload(s);
    return "";
}

/// Opens the file panel after this frame; the files chosen are imported and the last is used.
pub fn pick(s: *app.State) void {
    _ = mainthread.post(s, pickMain);
}

fn pickMain(ctx: ?*anyopaque) callconv(.c) void {
    const s: *app.State = @ptrCast(@alignCast(ctx.?));
    var dbuf: [1024]u8 = undefined;
    const dir = std.fmt.bufPrint(&dbuf, "{s}/Downloads", .{homeDir()}) catch "";
    const paths = (myzig.dialog.open(s.gpa, .{
        .title = "Import style files",
        .button = "Import",
        .message = "Each file is copied into Kuberdev's styles, with the icon it names. Ask any coding agent for one: resources/styles/example.conf lists every setting.",
        .directory = dir,
        .multiple = true,
        .show_hidden = true,
    }) catch null) orelse return;
    defer myzig.dialog.freePaths(s.gpa, paths);
    for (paths) |p| {
        const err = importFile(s, p);
        if (err.len > 0) fail(err);
    }
    s.redraw();
}

/// Opens the styles folder in the file manager.
pub fn showFolder(s: *app.State) void {
    var dbuf: [1024]u8 = undefined;
    const dir = libraryDir(&dbuf) orelse return;
    std.Io.Dir.cwd().createDirPath(s.io, dir) catch {};
    s.openFolder(dir);
}

test "a style file sets colors, shape, fonts and the icon, and counts what it skips" {
    const look = parse(
        \\# a comment
        \\radius = 8
        \\border_width = 1.5
        \\corners = continuous
        \\shadow_opacity = 0.28
        \\font = "Inter"
        \\icon = ./logo.png
        \\sig = #7aa2ff
        \\[dark]
        \\ink0 = #0d1017
        \\[light]
        \\ink0 = #f4f5f8
        \\[nonsense]
        \\ink9 = #123456
        \\radius = wide
    );
    try std.testing.expectEqual(@as(?f32, 8), look.radius);
    try std.testing.expectEqual(@as(?f32, 1.5), look.border_width);
    try std.testing.expect(look.continuous);
    try std.testing.expectEqualStrings("Inter", look.font.get());
    try std.testing.expectEqualStrings("./logo.png", look.icon.get());
    // A color outside a section sets both appearances; one inside sets only its own.
    try std.testing.expectEqual(@as(u24, 0x7aa2ff), look.dark.sig);
    try std.testing.expectEqual(@as(u24, 0x7aa2ff), look.light.sig);
    try std.testing.expectEqual(@as(u24, 0x0d1017), look.dark.ink0);
    try std.testing.expectEqual(@as(u24, 0xf4f5f8), look.light.ink0);
    // What was not set stays as shipped.
    try std.testing.expectEqual(th.default_dark.crit, look.dark.crit);
    try std.testing.expectEqual(@as(u32, 3), look.ignored);
    try std.testing.expectEqualStrings("[nonsense]", look.first_ignored.get());
}

test "bad values are skipped, not applied" {
    const look = parse("radius = -4\nshadow_color = red\nsig = #12345\nmode = blue\n");
    try std.testing.expectEqual(@as(?f32, null), look.radius);
    try std.testing.expectEqual(th.default_dark.sig, look.dark.sig);
    try std.testing.expectEqual(@as(?th.Mode, null), look.mode);
    try std.testing.expectEqual(@as(u32, 4), look.ignored);
}

test "applying a look changes the palette and resetting restores it" {
    apply(parse("[dark]\nink0 = #0d1017\n"));
    th.set(.dark);
    try std.testing.expectEqual(ui.Color.hex(0x0d1017), th.ink0);
    reset();
    try std.testing.expectEqual(ui.Color.hex(th.default_dark.ink0), th.ink0);
}

test "a relative icon path is read from the style file's folder" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/a/b/logo.png", resolvePath(&buf, "/a/b", "logo.png").?);
    try std.testing.expectEqualStrings("/x/logo.png", resolvePath(&buf, "/a/b", "/x/logo.png").?);
}

test "an imported style's folder name comes from its file name" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("meowterm", slugOf(&buf, "/x/y/meowterm.conf"));
    try std.testing.expectEqualStrings("my-style-v2", slugOf(&buf, "my style v2.txt"));
    try std.testing.expectEqualStrings("conf", slugOf(&buf, "/x/.conf"));
    try std.testing.expectEqualStrings("style", slugOf(&buf, ""));
}

test "importing points the icon line at the copy beside the style" {
    const a = std.testing.allocator;
    const out = try withLocalIcon(a, "radius = 8\n  icon = ../art/logo.png\niconic = 1\n", true);
    defer a.free(out);
    try std.testing.expectEqualStrings("radius = 8\nicon = icon.png\niconic = 1\n", out);
    const same = try withLocalIcon(a, "icon = 06-gada-prompt\n", false);
    defer a.free(same);
    try std.testing.expectEqualStrings("icon = 06-gada-prompt\n", same);
}

test "trailing comments are ignored, colors are not" {
    const look = parse("radius = 8   # corners\nfont = \"A # B\" ; quoted\nsig = #7aa2ff # accent\n[dark] # only dark\nink0 = #0d1017\n");
    try std.testing.expectEqual(@as(?f32, 8), look.radius);
    try std.testing.expectEqualStrings("A # B", look.font.get());
    try std.testing.expectEqual(@as(u24, 0x7aa2ff), look.light.sig);
    try std.testing.expectEqual(@as(u24, 0x0d1017), look.dark.ink0);
    try std.testing.expectEqual(th.default_light.ink0, look.light.ink0);
    try std.testing.expectEqual(@as(u32, 0), look.ignored);
}

test "a style that forces a mode does not change the saved one" {
    th.chosen_mode = .dark;
    apply(parse("mode = light\n"));
    try std.testing.expectEqual(th.Mode.light, th.mode);
    try std.testing.expectEqual(th.Mode.dark, th.chosen_mode);
    reset();
    try std.testing.expectEqual(th.Mode.dark, th.mode);
}
