//! X11 overlay. GTK owns the window and menu, and PulseAudio uses its GLib event loop.
const std = @import("std");
const app = @import("app.zig");
const panel = @import("panel.zig");

const Handle = *anyopaque;
const Document = [*:0]const u8;
const Data = ?*anyopaque;
const GdkRectangle = extern struct {
    x: c_int,
    y: c_int,
    width: c_int,
    height: c_int,

    fn contains(self: GdkRectangle, point: app.Point) bool {
        return point.x >= self.x and point.y >= self.y and point.x < self.x + self.width and point.y < self.y + self.height;
    }
};
extern fn gdk_set_allowed_backends(Document) void;
extern fn gtk_init_check(Data, Data) c_int;
extern fn gtk_settings_get_default() ?Handle;
extern fn g_object_get(Handle, Document, ...) void;
extern fn gtk_main() void;
extern fn gtk_main_quit() void;
extern fn gtk_get_current_event_time() u32;
extern fn g_get_monotonic_time() i64;
extern fn g_timeout_add(c_uint, *const fn (Data) callconv(.c) c_int, Data) c_uint;
extern fn g_timeout_add_full(c_int, c_uint, *const fn (Data) callconv(.c) c_int, Data, Data) c_uint;
extern fn g_signal_connect_data(Handle, Document, *const anyopaque, Data, Data, c_uint) c_ulong;
extern fn g_object_ref_sink(Handle) Handle;
extern fn g_object_unref(Handle) void;
extern fn gdk_screen_get_default() ?Handle;
extern fn gdk_screen_is_composited(Handle) c_int;
extern fn gdk_screen_get_rgba_visual(Handle) ?Handle;
extern fn gdk_screen_get_root_window(Handle) Handle;
extern fn gdk_window_get_width(Handle) c_int;
extern fn gdk_window_get_height(Handle) c_int;
extern fn gdk_window_get_scale_factor(Handle) c_int;
extern fn gdk_window_get_frame_extents(Handle, *GdkRectangle) void;
extern fn gtk_widget_input_shape_combine_region(Handle, Handle) void;
extern fn gdk_window_raise(Handle) void;
extern fn gtk_window_new(c_int) Handle;
extern fn gtk_window_set_accept_focus(Handle, c_int) void;
extern fn gtk_window_set_keep_above(Handle, c_int) void;
extern fn gtk_window_set_skip_taskbar_hint(Handle, c_int) void;
extern fn gtk_window_set_skip_pager_hint(Handle, c_int) void;
extern fn gtk_window_set_title(Handle, Document) void;
extern fn gtk_window_set_default_icon(Handle) void;
extern fn gtk_window_is_active(Handle) c_int;
extern fn gtk_window_move(Handle, c_int, c_int) void;
extern fn gtk_window_resize(Handle, c_int, c_int) void;
extern fn gtk_widget_set_app_paintable(Handle, c_int) void;
extern fn gtk_widget_set_visual(Handle, Handle) void;
extern fn gtk_widget_realize(Handle) void;
extern fn gtk_widget_get_window(Handle) Handle;
extern fn gtk_widget_get_mapped(Handle) c_int;
extern fn gtk_widget_show(Handle) void;
extern fn gtk_widget_show_all(Handle) void;
extern fn gtk_widget_hide(Handle) void;
extern fn gtk_widget_destroy(Handle) void;
extern fn gtk_widget_queue_draw(Handle) void;
extern fn gtk_widget_add_events(Handle, c_int) void;
extern fn gtk_drawing_area_new() Handle;
extern fn gtk_widget_set_size_request(Handle, c_int, c_int) void;
extern fn gtk_widget_get_allocated_width(Handle) c_int;
extern fn gtk_widget_get_allocated_height(Handle) c_int;
extern fn gtk_widget_set_can_focus(Handle, c_int) void;
extern fn gtk_widget_grab_focus(Handle) void;
extern fn gtk_window_set_resizable(Handle, c_int) void;
extern fn gtk_window_set_position(Handle, c_int) void;
extern fn gtk_window_present(Handle) void;
extern fn gdk_event_get_coords(Handle, *f64, *f64) c_int;
extern fn gdk_event_get_button(Handle, *c_uint) c_int;
extern fn gdk_event_get_keyval(Handle, *c_uint) c_int;
extern fn gdk_event_get_scroll_direction(Handle, *c_int) c_int;
extern fn gdk_event_get_scroll_deltas(Handle, *f64, *f64) c_int;
extern fn cairo_image_surface_create_for_data([*]u8, c_int, c_int, c_int, c_int) Handle;
extern fn cairo_region_create() Handle;
extern fn cairo_region_destroy(Handle) void;
extern fn cairo_set_operator(Handle, c_int) void;
extern fn cairo_set_source_surface(Handle, Handle, f64, f64) void;
extern fn cairo_paint(Handle) void;
extern fn cairo_surface_destroy(Handle) void;
extern fn gdk_pixbuf_loader_new_with_type(Document, Data) ?Handle;
extern fn gdk_pixbuf_loader_write(Handle, [*]const u8, usize, Data) c_int;
extern fn gdk_pixbuf_loader_close(Handle, Data) c_int;
extern fn gdk_pixbuf_loader_get_pixbuf(Handle) ?Handle;
extern fn gtk_status_icon_new_from_pixbuf(Handle) Handle;
extern fn gtk_status_icon_set_tooltip_text(Handle, Document) void;
extern fn gtk_status_icon_is_embedded(Handle) c_int;
extern fn gtk_status_icon_get_geometry(Handle, ?*Handle, *GdkRectangle, ?*c_int) c_int;
extern fn gtk_status_icon_position_menu(Handle, *c_int, *c_int, *c_int, Data) void;
extern fn gtk_menu_new() Handle;
extern fn gtk_menu_item_new_with_label(Document) Handle;
extern fn gtk_check_menu_item_new_with_label(Document) Handle;
extern fn gtk_check_menu_item_set_active(Handle, c_int) void;
extern fn gtk_menu_item_set_submenu(Handle, Handle) void;
extern fn gtk_menu_shell_append(Handle, Handle) void;
extern fn gtk_menu_popup(Handle, Data, Data, *const anyopaque, Data, c_uint, u32) void;
extern fn gtk_menu_button_new() Handle;
extern fn gtk_menu_button_set_popup(Handle, Handle) void;
extern fn gtk_button_set_label(Handle, Document) void;
extern fn gtk_container_add(Handle, Handle) void;

fn now() u64 {
    return @intCast(@divTrunc(g_get_monotonic_time(), 1000));
}

fn connect(widget: Handle, signal: Document, callback: *const anyopaque, data: Data) void {
    _ = g_signal_connect_data(widget, signal, callback, data, null, 0);
}

fn windowContains(window: Handle, point: app.Point) bool {
    if (gtk_widget_get_mapped(window) == 0) return false;
    var rect: GdkRectangle = undefined;
    gdk_window_get_frame_extents(gtk_widget_get_window(window), &rect);
    return rect.contains(point);
}

fn updateMotion(settings: Handle, _: Data, _: Data) callconv(.c) void {
    var enabled: c_int = 1;
    g_object_get(settings, "gtk-enable-animations", &enabled, @as(Data, null));
    app.setReducedMotion(enabled == 0);
}

// A separate X connection keeps the XI2 raw event selection independent of GDK's.
const EventMask = extern struct { device: c_int, len: c_int, mask: [*]u8 };
const EventCookie = extern struct {
    type: c_int,
    serial: c_ulong,
    send_event: c_int,
    display: Handle,
    extension: c_int,
    event_type: c_int,
    cookie: c_uint,
    data: Data,
};
const XEvent = extern union { cookie: EventCookie, padding: [24]c_long };
// Only the portion through detail is needed to dispatch a raw press.
const RawEvent = extern struct {
    type: c_int,
    serial: c_ulong,
    send_event: c_int,
    display: Handle,
    extension: c_int,
    event_type: c_int,
    time: c_ulong,
    device: c_int,
    source: c_int,
    detail: c_int,
};
extern fn XOpenDisplay(?Document) ?Handle;
extern fn XCloseDisplay(Handle) c_int;
extern fn XDefaultRootWindow(Handle) c_ulong;
extern fn XQueryExtension(Handle, Document, *c_int, *c_int, *c_int) c_int;
extern fn XIQueryVersion(Handle, *c_int, *c_int) c_int;
extern fn XISelectEvents(Handle, c_ulong, *EventMask, c_int) c_int;
extern fn XPending(Handle) c_int;
extern fn XNextEvent(Handle, *XEvent) c_int;
extern fn XGetEventData(Handle, *EventCookie) c_int;
extern fn XFreeEventData(Handle, *EventCookie) void;
extern fn XQueryPointer(Handle, c_ulong, *c_ulong, *c_ulong, *c_int, *c_int, *c_int, *c_int, *c_uint) c_int;
extern fn XkbKeycodeToKeysym(Handle, u8, c_int, c_int) c_ulong;

const Input = struct {
    display: Handle,
    root: c_ulong,
    opcode: c_int,
    point: app.Point = .{ .x = 0, .y = 0 },

    const raw_key = 13;
    const raw_press = 15;
    const raw_release = 16;

    fn open() !Input {
        const display = XOpenDisplay(null) orelse return error.NoX11Display;
        errdefer _ = XCloseDisplay(display);
        const root = XDefaultRootWindow(display);
        var opcode: c_int = 0;
        var first_event: c_int = 0;
        var first_error: c_int = 0;
        var major: c_int = 2;
        // XI 2.1 keeps delivering raw button releases during another client's grab.
        var minor: c_int = 1;
        if (XQueryExtension(display, "XInputExtension", &opcode, &first_event, &first_error) == 0 or
            XIQueryVersion(display, &major, &minor) != 0) return error.XInput2Unavailable;
        var mask = [_]u8{0} ** 3;
        inline for (.{ raw_key, raw_press, raw_release }) |bit| mask[bit / 8] |= 1 << (bit % 8);
        // XIAllMasterDevices reports a single pulse per physical press.
        var selection = EventMask{ .device = 1, .len = mask.len, .mask = &mask };
        if (XISelectEvents(display, root, &selection, 1) != 0) return error.XInput2Unavailable;
        return .{ .display = display, .root = root, .opcode = opcode };
    }

    fn update(self: *Input, scale: i32, time: u64) void {
        var root: c_ulong = 0;
        var child: c_ulong = 0;
        var x: c_int = 0;
        var y: c_int = 0;
        var win_x: c_int = 0;
        var win_y: c_int = 0;
        var buttons: c_uint = 0;
        if (XQueryPointer(self.display, self.root, &root, &child, &x, &y, &win_x, &win_y, &buttons) != 0) {
            self.point = .{ .x = @divTrunc(x, scale), .y = @divTrunc(y, scale) };
        }

        defer active_tray.dismissed_at = null;
        while (XPending(self.display) > 0) {
            var event: XEvent = undefined;
            _ = XNextEvent(self.display, &event);
            const cookie = &event.cookie;
            if (cookie.type != 35 or cookie.extension != self.opcode) continue;
            if (XGetEventData(self.display, cookie) == 0) continue;
            defer XFreeEventData(self.display, cookie);
            const raw: *const RawEvent = @ptrCast(@alignCast(cookie.data orelse continue));
            // A yarn drag can end over Settings, the tray, or an open popup.
            if (raw.event_type == raw_release) {
                if (raw.detail == 1) app.input(.left_up, self.point, 0, time);
                continue;
            }
            if (gtk_widget_get_mapped(active_tray.menu) != 0) continue;
            // GDK may have dismissed the menu before the separate XI2
            // connection reports the click or key that selected an item.
            if (active_tray.dismissed_at) |dismissed| {
                const stamp: u32 = @truncate(raw.time);
                if (@as(i32, @bitCast(stamp -% dismissed)) <= 0) continue;
            }
            if (raw.event_type == raw_key) {
                if (panel_host.ownsKeyboard()) continue;
            } else if (panel_host.ownsMouse(self.point) or active_tray.ownsMouse(self.point)) continue;
            switch (raw.event_type) {
                raw_key => {
                    if (raw.detail < 8 or raw.detail > 255) continue;
                    // XF86 keys include volume, playback controls and display brightness.
                    // Resolve only for the filter. The app gets a physical side.
                    const symbol = XkbKeycodeToKeysym(self.display, @intCast(raw.detail), 0, 0);
                    if (symbol < 0x10080000 or symbol > 0x1008ffff)
                        app.key(@import("keyboard.zig").linux(@intCast(raw.detail)), self.point, time);
                },
                raw_press => switch (raw.detail) {
                    1 => app.input(.left_down, self.point, 0, time),
                    2 => app.input(.middle_down, self.point, 0, time),
                    3 => app.input(.right_down, self.point, 0, time),
                    4, 5 => app.input(.scroll, self.point, if (raw.detail == 4) 120 else -120, time),
                    6, 7 => app.input(.horizontal_scroll, self.point, if (raw.detail == 6) -120 else 120, time),
                    else => {},
                },
                else => {},
            }
        }
    }
};

const Tray = struct {
    icon: Handle,
    menu: Handle,
    checks: [app.menu.len]?Handle = @splat(null),
    refreshing: bool = false,
    fallback: ?Handle = null,
    dismissed_at: ?u32 = null,

    fn ownsMouse(self: *const Tray, point: app.Point) bool {
        if (self.fallback) |window| {
            if (windowContains(window, point)) return true;
        }
        var icon_rect: GdkRectangle = undefined;
        return gtk_status_icon_is_embedded(self.icon) != 0 and
            gtk_status_icon_get_geometry(self.icon, null, &icon_rect, null) != 0 and icon_rect.contains(point);
    }

    fn init(self: *Tray) !void {
        const png = @embedFile("assets/tray.png");
        const loader = gdk_pixbuf_loader_new_with_type("png", null) orelse return error.NoIconLoader;
        defer g_object_unref(loader);
        const written = gdk_pixbuf_loader_write(loader, png, png.len, null);
        if (gdk_pixbuf_loader_close(loader, null) == 0 or written == 0) return error.InvalidAppIcon;
        const pixbuf = gdk_pixbuf_loader_get_pixbuf(loader) orelse return error.InvalidAppIcon;
        gtk_window_set_default_icon(pixbuf);
        self.* = .{ .icon = gtk_status_icon_new_from_pixbuf(pixbuf), .menu = g_object_ref_sink(gtk_menu_new()) };
        gtk_status_icon_set_tooltip_text(self.icon, "Schuh Cursor");
        var last_group: []const u8 = "";
        var parent = self.menu;
        for (app.menu, 0..) |item, index| {
            if (!std.mem.eql(u8, last_group, item.group)) {
                last_group = item.group;
                if (last_group.len == 0) {
                    parent = self.menu;
                } else {
                    const branch = gtk_menu_item_new_with_label(item.group.ptr);
                    parent = gtk_menu_new();
                    gtk_menu_item_set_submenu(branch, parent);
                    gtk_menu_shell_append(self.menu, branch);
                }
            }
            const widget = if (app.checked(index) != null) block: {
                const check = gtk_check_menu_item_new_with_label(item.label.ptr);
                self.checks[index] = check;
                break :block check;
            } else gtk_menu_item_new_with_label(item.label.ptr);
            connect(widget, "activate", @ptrCast(&onCommand), @ptrFromInt(index + 1));
            gtk_menu_shell_append(parent, widget);
        }
        connect(self.menu, "show", @ptrCast(&onShow), self);
        connect(self.menu, "hide", @ptrCast(&onHide), self);
        connect(self.icon, "activate", @ptrCast(&onClick), self);
        connect(self.icon, "popup-menu", @ptrCast(&onPopup), self);
        gtk_widget_show_all(self.menu);
        // Some desktops no longer provide an XEmbed tray. Keep a menu reachable there.
        _ = g_timeout_add(1500, checkHost, self);
    }

    fn deinit(self: *Tray) void {
        if (self.fallback) |window| gtk_widget_destroy(window);
        gtk_widget_destroy(self.menu);
        g_object_unref(self.menu);
        g_object_unref(self.icon);
    }

    fn onCommand(_: Handle, data: Data) callconv(.c) void {
        if (active_tray.refreshing) return;
        const index = @intFromPtr(data) - 1;
        if (std.mem.startsWith(u8, app.menu[index].label, "Settings")) {
            panel.show(.settings);
            if (panel_host.showing == .settings) gtk_window_present(panel_host.window.?);
            panel_host.sync();
            return;
        }
        app.command(index);
    }

    fn onShow(_: Handle, data: Data) callconv(.c) void {
        const self: *Tray = @ptrCast(@alignCast(data.?));
        self.refreshing = true;
        defer self.refreshing = false;
        for (self.checks, 0..) |optional, index| {
            if (optional) |check| gtk_check_menu_item_set_active(check, @intFromBool(app.checked(index) orelse false));
        }
    }

    fn onClick(_: Handle, _: Data) callconv(.c) void {
        app.command(0);
    }

    fn onHide(_: Handle, data: Data) callconv(.c) void {
        const self: *Tray = @ptrCast(@alignCast(data.?));
        const stamp = gtk_get_current_event_time();
        if (stamp != 0) self.dismissed_at = stamp;
    }

    fn onPopup(icon: Handle, button: c_uint, time: u32, data: Data) callconv(.c) void {
        const self: *Tray = @ptrCast(@alignCast(data.?));
        gtk_menu_popup(self.menu, null, null, @ptrCast(&gtk_status_icon_position_menu), icon, button, time);
    }

    fn onClose(_: Handle, _: Handle, _: Data) callconv(.c) c_int {
        app.quitting = true;
        return 1;
    }

    fn checkHost(data: Data) callconv(.c) c_int {
        const self: *Tray = @ptrCast(@alignCast(data.?));
        if (gtk_status_icon_is_embedded(self.icon) == 0) {
            if (self.fallback == null) {
                const window = gtk_window_new(0);
                gtk_window_set_title(window, "Schuh Cursor");
                const button = gtk_menu_button_new();
                gtk_button_set_label(button, "Schuh Cursor");
                gtk_menu_button_set_popup(button, self.menu);
                gtk_container_add(window, button);
                connect(window, "delete-event", @ptrCast(&onClose), null);
                self.fallback = window;
            }
            gtk_widget_show_all(self.fallback.?);
        } else if (self.fallback) |window| {
            gtk_widget_hide(window);
        }
        return 1;
    }
};

var active_tray: Tray = undefined;

const PanelHost = struct {
    window: ?Handle = null,
    view: Handle = undefined,
    showing: panel.Kind = .closed,

    fn ownsKeyboard(self: *const PanelHost) bool {
        return self.showing != .closed and gtk_window_is_active(self.window.?) != 0;
    }

    fn ownsMouse(self: *const PanelHost, point: app.Point) bool {
        return self.showing != .closed and windowContains(self.window.?, point);
    }

    fn create(self: *PanelHost) void {
        const window = gtk_window_new(0);
        self.window = window;
        gtk_window_set_position(window, 1); // GTK_WIN_POS_CENTER
        self.view = gtk_drawing_area_new();
        gtk_widget_set_can_focus(self.view, 1);
        // Pointer motion, left button presses/releases, key presses, wheel and touchpad.
        gtk_widget_add_events(self.view, (1 << 2) | (1 << 8) | (1 << 9) | (1 << 10) | (1 << 21) | (1 << 23));
        gtk_container_add(window, self.view);
        connect(self.view, "draw", @ptrCast(&draw), self);
        connect(self.view, "button-press-event", @ptrCast(&buttonDown), self);
        connect(self.view, "button-release-event", @ptrCast(&buttonUp), self);
        connect(self.view, "motion-notify-event", @ptrCast(&motion), self);
        connect(self.view, "scroll-event", @ptrCast(&scroll), self);
        connect(self.view, "key-press-event", @ptrCast(&key), self);
        connect(window, "delete-event", @ptrCast(&close), self);
    }

    fn sync(self: *PanelHost) void {
        if (panel.kind != self.showing) {
            self.showing = panel.kind;
            if (panel.kind == .closed) {
                gtk_widget_hide(self.window.?);
                return;
            }
            if (self.window == null) self.create();
            const window = self.window.?;
            const size = panel.dimensions();
            const flexible = panel.kind == .settings;
            gtk_window_set_resizable(window, @intFromBool(flexible));
            gtk_widget_set_size_request(self.view, if (flexible) panel.min_width else size.width, if (flexible) panel.min_height else size.height);
            gtk_window_resize(window, size.width, size.height);
            gtk_window_set_title(window, if (panel.kind == .intro) "Welcome to Schuh Cursor" else "Schuh Cursor Settings");
            gtk_widget_show_all(window);
            gtk_window_present(window);
            gtk_widget_grab_focus(self.view);
        }
        if (self.showing != .closed and panel.needsDraw(now())) gtk_widget_queue_draw(self.view);
    }

    fn deinit(self: *PanelHost) void {
        if (self.window) |window| gtk_widget_destroy(window);
    }

    fn draw(widget: Handle, cairo: Handle, _: Data) callconv(.c) c_int {
        if (panel.kind == .closed) return 0;
        panel.resize(gtk_widget_get_allocated_width(widget), gtk_widget_get_allocated_height(widget));
        const size = panel.dimensions();
        const pixels = panel.draw(now());
        const surface = cairo_image_surface_create_for_data(@ptrCast(@constCast(pixels.ptr)), 0, size.width, size.height, size.width * 4);
        defer cairo_surface_destroy(surface);
        cairo_set_operator(cairo, 1);
        cairo_set_source_surface(cairo, surface, 0, 0);
        cairo_paint(cairo);
        return 1;
    }

    fn location(event: Handle, action: panel.Event, delta: i32) c_int {
        var x: f64 = 0;
        var y: f64 = 0;
        if (gdk_event_get_coords(event, &x, &y) == 0) return 0;
        panel.handle(action, @intFromFloat(@floor(x)), @intFromFloat(@floor(y)), delta);
        return 1;
    }

    fn buttonDown(_: Handle, event: Handle, _: Data) callconv(.c) c_int {
        var button: c_uint = 0;
        if (gdk_event_get_button(event, &button) == 0 or button != 1) return 0;
        return location(event, .down, 0);
    }

    fn buttonUp(_: Handle, event: Handle, _: Data) callconv(.c) c_int {
        var button: c_uint = 0;
        if (gdk_event_get_button(event, &button) == 0 or button != 1) return 0;
        return location(event, .up, 0);
    }

    fn motion(_: Handle, event: Handle, _: Data) callconv(.c) c_int {
        return location(event, .move, 0);
    }

    fn scroll(_: Handle, event: Handle, _: Data) callconv(.c) c_int {
        var dx: f64 = 0;
        var dy: f64 = 0;
        if (gdk_event_get_scroll_deltas(event, &dx, &dy) != 0) {
            return location(event, .scroll, @intFromFloat(@round(-dy * 120)));
        }
        var direction: c_int = 0;
        if (gdk_event_get_scroll_direction(event, &direction) == 0) return 0;
        return switch (direction) {
            0 => location(event, .scroll, 120),
            1 => location(event, .scroll, -120),
            else => 0,
        };
    }

    fn key(_: Handle, event: Handle, _: Data) callconv(.c) c_int {
        var keyval: c_uint = 0;
        if (gdk_event_get_keyval(event, &keyval) == 0) return 0;
        if (panel.input(if (keyval == 0xff08) 8 else keyval)) return 1;
        const mapped: panel.Event = switch (keyval) {
            0xff1b => .escape,
            0xff09 => .tab,
            0xff0d, 0xff8d, 0x20 => .enter,
            0xff51 => .left,
            0xff53 => .right,
            0xff52 => .up_key,
            0xff54 => .down_key,
            else => return 0,
        };
        panel.handle(mapped, 0, 0, 0);
        return 1;
    }

    fn close(_: Handle, _: Data, _: Data) callconv(.c) c_int {
        panel.handle(.close, 0, 0, 0);
        return 1;
    }
};

var panel_host: PanelHost = .{};

const Overlay = struct {
    window: Handle,
    screen: Handle,
    root: Handle,
    inputs: Input,
    frame: ?app.Frame = null,
    last_raise: u64 = 0,

    fn init(self: *Overlay, screen: Handle, visual: Handle, inputs: Input) void {
        // A popup is positioned directly in root coordinates, including across monitors.
        self.* = .{ .window = gtk_window_new(1), .screen = screen, .root = gdk_screen_get_root_window(screen), .inputs = inputs };
        gtk_widget_set_visual(self.window, visual);
        gtk_widget_set_app_paintable(self.window, 1);
        gtk_window_set_accept_focus(self.window, 0);
        gtk_window_set_keep_above(self.window, 1);
        gtk_window_set_skip_taskbar_hint(self.window, 1);
        gtk_window_set_skip_pager_hint(self.window, 1);
        connect(self.window, "draw", @ptrCast(&draw), self);
        // Tell the X server the entire top-level is click-through. GDK's
        // pass-through flag alone only affects event routing within GTK.
        const empty_input = cairo_region_create();
        defer cairo_region_destroy(empty_input);
        gtk_widget_input_shape_combine_region(self.window, empty_input);
        gtk_widget_realize(self.window);
    }

    fn draw(_: Handle, cairo: Handle, data: Data) callconv(.c) c_int {
        const self: *Overlay = @ptrCast(@alignCast(data.?));
        const frame = self.frame orelse return 1;
        // Cairo's native-endian ARGB32 format is premultiplied, just like the shared
        // renderer. It borrows the app's pixels only during this synchronous draw.
        const bytes: [*]u8 = @ptrCast(@constCast(frame.pixels.ptr));
        const surface = cairo_image_surface_create_for_data(bytes, 0, frame.width, frame.height, frame.width * 4);
        defer cairo_surface_destroy(surface);
        cairo_set_operator(cairo, 1); // CAIRO_OPERATOR_SOURCE also clears transparent pixels.
        cairo_set_source_surface(cairo, surface, 0, 0);
        cairo_paint(cairo);
        return 1;
    }

    fn tick(data: Data) callconv(.c) c_int {
        const self: *Overlay = @ptrCast(@alignCast(data.?));
        if (app.quitting or panel.restart_requested) {
            gtk_main_quit();
            return 0;
        }
        const time = now();
        if (@import("preferences.zig").pollLaunch(time)) |request| switch (request) {
            .show => app.command(0),
            .settings => {
                if (panel_host.showing == .settings) gtk_window_present(panel_host.window.?) else panel.show(.settings);
            },
        };
        self.inputs.update(@max(1, gdk_window_get_scale_factor(self.root)), time);
        // Drain XI2 before hiding a panel dismissed by that same click or key.
        panel_host.sync();
        const bounds = app.Bounds{
            .x = 0,
            .y = 0,
            .width = gdk_window_get_width(self.root),
            .height = gdk_window_get_height(self.root),
        };
        const next = app.frame(time, bounds, self.inputs.point);
        if (next.width <= 0 or next.height <= 0 or gdk_screen_is_composited(self.screen) == 0) {
            if (self.frame != null) gtk_widget_hide(self.window);
            self.frame = null;
            return 1;
        }
        const previous = self.frame;
        self.frame = next;
        if (previous == null or previous.?.width != next.width or previous.?.height != next.height)
            gtk_window_resize(self.window, next.width, next.height);
        if (previous == null or previous.?.x != next.x or previous.?.y != next.y)
            gtk_window_move(self.window, next.x, next.y);
        if (previous == null) gtk_widget_show(self.window);
        if (time -| self.last_raise > 1000) {
            gdk_window_raise(gtk_widget_get_window(self.window));
            self.last_raise = time;
        }
        gtk_widget_queue_draw(self.window);
        return 1;
    }
};

// PulseAudio (including PipeWire's Pulse server) invokes these callbacks on GTK's
// main loop. No second thread races the command handlers or the shared mixer.
const SampleSpec = extern struct { format: c_int, rate: u32, channels: u8 };
const ChannelMap = extern struct { channels: u8, map: [32]c_int };
const Volume = extern struct { channels: u8, values: [32]u32 };
// Prefix of pa_sink_info through the mute flag.
const SinkInfo = extern struct {
    name: Document,
    index: u32,
    description: ?Document,
    sample_spec: SampleSpec,
    channel_map: ChannelMap,
    owner_module: u32,
    volume: Volume,
    mute: c_int,
};
const BufferAttr = extern struct {
    maxlength: u32 = 0xffffffff,
    tlength: u32 = 4410,
    prebuf: u32 = 0xffffffff,
    minreq: u32 = 882,
    fragsize: u32 = 0xffffffff,
};
extern fn pa_glib_mainloop_new(Data) ?Handle;
extern fn pa_glib_mainloop_get_api(Handle) Handle;
extern fn pa_glib_mainloop_free(Handle) void;
extern fn pa_context_new(Handle, Document) ?Handle;
extern fn pa_context_connect(Handle, ?Document, c_int, Data) c_int;
extern fn pa_context_get_state(Handle) c_int;
extern fn pa_context_set_state_callback(Handle, ?*const fn (Handle, Data) callconv(.c) void, Data) void;
extern fn pa_context_set_subscribe_callback(Handle, ?*const fn (Handle, c_int, u32, Data) callconv(.c) void, Data) void;
extern fn pa_context_subscribe(Handle, c_int, Data, Data) ?Handle;
extern fn pa_context_get_sink_info_by_name(Handle, Document, *const fn (Handle, ?*const SinkInfo, c_int, Data) callconv(.c) void, Data) ?Handle;
extern fn pa_context_disconnect(Handle) void;
extern fn pa_context_unref(Handle) void;
extern fn pa_operation_unref(Handle) void;
extern fn pa_cvolume_avg(*const Volume) u32;
extern fn pa_stream_new(Handle, Document, *const SampleSpec, Data) ?Handle;
extern fn pa_stream_set_write_callback(Handle, ?*const fn (Handle, usize, Data) callconv(.c) void, Data) void;
extern fn pa_stream_connect_playback(Handle, ?Document, *const BufferAttr, c_int, Data, Data) c_int;
extern fn pa_stream_write(Handle, *const anyopaque, usize, Data, i64, c_int) c_int;
extern fn pa_stream_disconnect(Handle) c_int;
extern fn pa_stream_unref(Handle) void;

const Audio = struct {
    loop: ?Handle = null,
    context: ?Handle = null,
    stream: ?Handle = null,
    volume: @import("volume.zig") = .{},
    overlay: *Overlay,

    fn start(self: *Audio) void {
        const loop = pa_glib_mainloop_new(null) orelse return;
        self.loop = loop;
        const context = pa_context_new(pa_glib_mainloop_get_api(loop), "Schuh Cursor") orelse return;
        self.context = context;
        pa_context_set_state_callback(context, onState, self);
        _ = pa_context_connect(context, null, 0, null);
    }

    fn stop(self: *Audio) void {
        if (self.stream) |stream| {
            pa_stream_set_write_callback(stream, null, null);
            _ = pa_stream_disconnect(stream);
            pa_stream_unref(stream);
        }
        if (self.context) |context| {
            pa_context_set_state_callback(context, null, null);
            pa_context_set_subscribe_callback(context, null, null);
            pa_context_disconnect(context);
            pa_context_unref(context);
        }
        if (self.loop) |loop| pa_glib_mainloop_free(loop);
    }

    fn onState(context: Handle, data: Data) callconv(.c) void {
        if (pa_context_get_state(context) != 4) return; // PA_CONTEXT_READY
        const self: *Audio = @ptrCast(@alignCast(data.?));
        pa_context_set_subscribe_callback(context, onChange, self);
        // Subscribe to output changes and switches of the default output device.
        if (pa_context_subscribe(context, 1 | 128, null, null)) |operation| pa_operation_unref(operation);
        queryVolume(context, self);

        const spec = SampleSpec{ .format = 3, .rate = 44100, .channels = 1 };
        const stream = pa_stream_new(context, "Sound effects", &spec, null) orelse return;
        self.stream = stream;
        pa_stream_set_write_callback(stream, onWrite, null);
        // PA_STREAM_ADJUST_LATENCY requests a short buffer including device latency.
        _ = pa_stream_connect_playback(stream, null, &.{}, 0x2000, null, null);
    }

    fn onChange(context: Handle, _: c_int, _: u32, data: Data) callconv(.c) void {
        queryVolume(context, data);
    }

    fn queryVolume(context: Handle, data: Data) void {
        if (pa_context_get_sink_info_by_name(context, "@DEFAULT_SINK@", onSink, data)) |operation|
            pa_operation_unref(operation);
    }

    fn onSink(_: Handle, value: ?*const SinkInfo, end: c_int, data: Data) callconv(.c) void {
        const self: *Audio = @ptrCast(@alignCast(data.?));
        if (end < 0) self.volume = .{};
        if (end != 0) return;
        const sink = value orelse return;
        const level = @as(f32, @floatFromInt(pa_cvolume_avg(&sink.volume))) / 65536;
        if (self.volume.observe(level, sink.mute != 0)) |loud| app.input(.volume, self.overlay.inputs.point, loud, now());
    }

    fn onWrite(stream: Handle, bytes: usize, _: Data) callconv(.c) void {
        var samples: [1024]i16 = undefined;
        var remaining = bytes / @sizeOf(i16);
        while (remaining != 0) {
            const count = @min(samples.len, remaining);
            app.mix(samples[0..count]);
            if (pa_stream_write(stream, &samples, count * @sizeOf(i16), null, 0, 0) < 0) return;
            remaining -= count;
        }
    }
};

pub fn run() !void {
    gdk_set_allowed_backends("x11");
    if (gtk_init_check(null, null) == 0) {
        std.log.err("Schuh Cursor requires an X11 display for desktop-wide pointer tracking.", .{});
        return error.NoX11Display;
    }
    const screen = gdk_screen_get_default() orelse return error.NoX11Display;
    if (gtk_settings_get_default()) |settings| {
        updateMotion(settings, null, null);
        connect(settings, "notify::gtk-enable-animations", @ptrCast(&updateMotion), null);
    }
    if (gdk_screen_is_composited(screen) == 0) {
        std.log.err("Enable desktop compositing to display the transparent cat overlay.", .{});
        return error.CompositingRequired;
    }
    const visual = gdk_screen_get_rgba_visual(screen) orelse return error.NoAlphaVisual;
    const input = try Input.open();
    defer _ = XCloseDisplay(input.display);
    var overlay: Overlay = undefined;
    overlay.init(screen, visual, input);
    defer gtk_widget_destroy(overlay.window);
    try active_tray.init();
    defer active_tray.deinit();
    defer panel_host.deinit();
    var audio = Audio{ .overlay = &overlay };
    audio.start();
    defer audio.stop();
    // Share GTK's redraw priority. A default-priority timer that takes longer
    // than its 16 ms budget can otherwise starve every pending paint.
    const gdk_priority_redraw = 120;
    _ = g_timeout_add_full(gdk_priority_redraw, 16, Overlay.tick, &overlay, null);
    gtk_main();
}
