//! The app icons. Gada prompt is the default; Settings lets the user pick any of the ten.
//! The pictures are drawn by resources/logos/make.py: `small` (128 px) is shown in the rail
//! and in Settings, `dock` (512 px, with the Dock's margin) becomes the running app's icon.
const std = @import("std");
const builtin = @import("builtin");
const objc = @import("myzig").objc;

pub const Logo = struct { slug: []const u8, name: []const u8, small: []const u8, dock: []const u8 };

fn logo(comptime slug: []const u8, comptime name: []const u8) Logo {
    return .{ .slug = slug, .name = name, .small = @embedFile("logos/" ++ slug ++ ".png"), .dock = @embedFile("logos/" ++ slug ++ "-dock.png") };
}

pub const all = [_]Logo{
    logo("01-crowned-helm", "Crowned helm"),
    logo("02-nidhi-pot", "Nidhi pot"),
    logo("03-yantra-cluster", "Yantra cluster"),
    logo("04-crowned-k", "Crowned K"),
    logo("05-helm-coin", "Helm coin"),
    logo("06-gada-prompt", "Gada prompt"),
    logo("07-topology-crown", "Topology crown"),
    logo("08-padma-seven", "Seven-petal padma"),
    logo("09-kuber-mascot", "Kuber mascot"),
    logo("10-hex-hoard", "Hex hoard"),
};

/// Gada prompt. It is also resources/icon.png, the icon built into the app bundle.
pub const default: usize = 5;

/// A picture a style file asks for (style.zig): shown in the rail and the Dock in place of the
/// icon chosen in Settings, until that is chosen again.
pub var custom: ?Logo = null;

/// The icon being shown: the style file's picture, else `all[i]`.
pub fn active(i: usize) Logo {
    return custom orelse all[i];
}

/// The index of the icon saved as `slug`.
pub fn find(slug: []const u8) ?usize {
    for (all, 0..) |l, i| if (std.mem.eql(u8, l.slug, slug)) return i;
    return null;
}

/// Makes `all[i]` the Dock icon of the running app. Main thread only. macOS shows this
/// while the app runs; Finder, and the Dock once the app has quit, show the bundle's icon.
/// On Linux the launcher shows the icon of the desktop entry, so nothing changes there.
pub fn showInDock(i: usize) void {
    if (builtin.os.tag != .macos) return;
    const bytes = active(i).dock;
    const data = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ bytes.ptr, @as(objc.NSUInteger, bytes.len) });
    const image = objc.msg(?objc.Object, objc.alloc("NSImage"), "initWithData:", .{data}) orelse return;
    defer objc.release(image);
    const nsapp = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    objc.msg(void, nsapp, "setApplicationIconImage:", .{image});
}

test "the default icon is the Gada prompt, and every icon is found by its saved name" {
    try std.testing.expectEqualStrings("06-gada-prompt", all[default].slug);
    for (all, 0..) |l, i| try std.testing.expectEqual(@as(?usize, i), find(l.slug));
    try std.testing.expectEqual(@as(?usize, null), find("goldfish"));
}
