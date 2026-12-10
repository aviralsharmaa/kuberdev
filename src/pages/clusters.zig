//! Placeholder: implemented by the pages work (see design-options/futuristic-ui/app.js).
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");

pub fn draw(s: *app.State, c: *ui.Context) void {
    _ = s;
    th.pageHeader(c, "", "clusters", "clusters", "coming next");
}

pub fn addDialog(s: *app.State, c: *ui.Context) void {
    _ = c;
    s.add.open = false;
}
