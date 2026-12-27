//! AppKit overlay, status menu, desktop input, and hardware audio for macOS.
const std = @import("std");
const app = @import("app.zig");
const prefs = @import("panel.zig");
const yarn = @import("yarn.zig");
const audio = @import("audio.zig");

const Id = ?*anyopaque;
const Point = extern struct { x: f64, y: f64 };
const Rect = extern struct { origin: Point, size: extern struct { width: f64, height: f64 } };

// Darwin's objc.h uses signed char for BOOL on Intel, C bool on arm64.
// Keep both the C call signatures and the runtime type encodings in sync.
const intel = @import("builtin").cpu.arch == .x86_64;
const ObjCBool = if (intel) i8 else bool;
const yes: ObjCBool = if (intel) 1 else true;
const no: ObjCBool = if (intel) 0 else false;
const bool_encoding = if (intel) "c" else "B";

extern fn objc_getClass(name: [*:0]const u8) Id;
extern fn sel_registerName(name: [*:0]const u8) Id;
extern fn objc_msgSend() void;
extern fn objc_msgSend_stret(*Rect, Id, Id) void;
extern fn objc_allocateClassPair(parent: Id, name: [*:0]const u8, extra: usize) Id;
extern fn objc_registerClassPair(cls: Id) void;
extern fn class_addMethod(cls: Id, selector: Id, implementation: *const anyopaque, types: [*:0]const u8) ObjCBool;
extern fn objc_disposeClassPair(cls: Id) void;
extern fn objc_autoreleasePoolPush() Id;
extern fn objc_autoreleasePoolPop(pool: Id) void;
extern fn clock_gettime_nsec_np(clock: u32) u64;
extern var NSApp: Id;
extern const NSRunLoopCommonModes: Id;
extern const kCFRunLoopCommonModes: Id;
extern fn CFRunLoopGetCurrent() Id;
extern fn CFRunLoopAddSource(loop: Id, source: Id, mode: Id) void;
extern fn CFMachPortCreateRunLoopSource(allocator: Id, port: Id, order: isize) Id;
extern fn CFMachPortInvalidate(port: Id) void;
extern fn CFRelease(value: Id) void;
extern fn CGMainDisplayID() u32;
extern fn CGGetActiveDisplayList(max_count: u32, displays: [*]u32, count: *u32) i32;
extern fn CGDisplayBounds(display: u32) Rect;
extern fn CGEventGetLocation(event: Id) Point;
extern fn CGEventGetIntegerValueField(event: Id, field: u32) i64;
extern fn CGEventSourceKeyState(state: i32, code: u16) bool;
extern fn CGEventTapCreate(tap: u32, place: u32, options: u32, events: u64, callback: *const @TypeOf(inputEvent), info: Id) Id;
extern fn CGEventTapEnable(tap: Id, enable: bool) void;
extern fn CGContextClearRect(context: Id, rect: Rect) void;
extern fn CGContextDrawImage(context: Id, rect: Rect, image: Id) void;
extern fn CGColorSpaceCreateDeviceRGB() Id;
extern fn CGDataProviderCreateWithData(info: Id, data: *const anyopaque, size: usize, release: Id) Id;
extern fn CGImageCreate(width: usize, height: usize, component_bits: usize, pixel_bits: usize, stride: usize, space: Id, bitmap_info: u32, provider: Id, decode: Id, interpolate: bool, intent: u32) Id;

// objc_msgSend uses the concrete C signature of each selector, including arguments
// passed in floating-point registers on Apple silicon.
fn send(comptime Return: type, target: Id, comptime name: [:0]const u8, args: anytype) Return {
    if (comptime std.mem.countScalar(u8, name, ':') != args.len) @compileError("wrong argument count for " ++ name);
    const Signature = switch (args.len) {
        0 => fn (Id, Id) callconv(.c) Return,
        1 => fn (Id, Id, @TypeOf(args[0])) callconv(.c) Return,
        2 => fn (Id, Id, @TypeOf(args[0]), @TypeOf(args[1])) callconv(.c) Return,
        3 => fn (Id, Id, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2])) callconv(.c) Return,
        4 => fn (Id, Id, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2]), @TypeOf(args[3])) callconv(.c) Return,
        5 => fn (Id, Id, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2]), @TypeOf(args[3]), @TypeOf(args[4])) callconv(.c) Return,
        else => @compileError("unsupported AppKit selector"),
    };
    const invoke: *const Signature = @ptrCast(&objc_msgSend);
    return @call(.auto, invoke, .{ target, sel_registerName(name.ptr) } ++ args);
}

fn string(value: [:0]const u8) Id {
    return send(Id, objc_getClass("NSString"), "stringWithUTF8String:", .{value.ptr});
}

fn nowMs() u64 {
    return clock_gettime_nsec_np(4) / std.time.ns_per_ms; // CLOCK_MONOTONIC_RAW
}

fn point(p: Point) app.Point {
    return .{ .x = @intFromFloat(@floor(p.x)), .y = @intFromFloat(@floor(p.y)) };
}

var application: Id = null;
var cat: Overlay = .{};
var yarn_layer: YarnLayer = .{};
var presentation: app.Presentation = .{};
var color_space: Id = null;
var status_menu: Id = null;
var menu_items: [app.menu.len]Id = @splat(null);
var desktop: app.Bounds = undefined;
var primary_height: f64 = 0;
var next_layout_ms: u64 = 0;
var next_volume_ms: u64 = 0;
var output_volume: @import("volume.zig") = .{};
var tap: Id = null;
var previous_buttons: usize = 0;
var settings_window: Id = null;
var settings_view: Id = null;
var settings_kind: prefs.Kind = .closed;
var audio_output: AudioOutput = .{};

const Overlay = struct {
    window: Id = null,
    view: Id = null,
    frame: ?app.Frame = null,
    displayed: ?Rect = null,

    fn create(view_class: Id) !Overlay {
        const initial = Rect{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = 1, .height = 1 } };
        const allocated = send(Id, objc_getClass("NSPanel"), "alloc", .{});
        const nonactivating_panel: usize = 1 << 7;
        const window = send(Id, allocated, "initWithContentRect:styleMask:backing:defer:", .{ initial, nonactivating_panel, @as(usize, 2), no }) orelse return error.CannotOpenPanel;
        errdefer send(void, window, "release", .{});
        send(void, window, "setOpaque:", .{no});
        send(void, window, "setBackgroundColor:", .{send(Id, objc_getClass("NSColor"), "clearColor", .{})});
        send(void, window, "setLevel:", .{@as(isize, 26)}); // immediately above the status bar
        send(void, window, "setIgnoresMouseEvents:", .{yes});
        send(void, window, "setHasShadow:", .{no});
        send(void, window, "setHidesOnDeactivate:", .{no});
        // All Spaces, stationary during Mission Control, excluded from window
        // cycling and allowed alongside fullscreen apps.
        send(void, window, "setCollectionBehavior:", .{@as(usize, 1 | (1 << 4) | (1 << 6) | (1 << 8))});
        const view = send(Id, send(Id, view_class, "alloc", .{}), "initWithFrame:", .{initial}) orelse return error.CannotCreateView;
        send(void, window, "setContentView:", .{view});
        return .{ .window = window, .view = view };
    }

    fn deinit(self: *Overlay) void {
        if (self.window == null) return;
        self.hide();
        send(void, self.view, "release", .{});
        send(void, self.window, "release", .{});
        self.* = .{};
    }

    fn hide(self: *Overlay) void {
        self.frame = null;
        if (self.displayed != null) send(void, self.window, "orderOut:", .{@as(Id, null)});
        self.displayed = null;
    }

    fn present(self: *Overlay, frame: app.Frame) void {
        if (frame.pixels.len == 0) return self.hide();
        self.frame = frame;
        // Core Graphics measures from the primary display's top left.
        // AppKit places a window by its bottom left in points.
        const rect = Rect{
            .origin = .{ .x = @floatFromInt(frame.x), .y = primary_height - @as(f64, @floatFromInt(frame.y + frame.height)) },
            .size = .{ .width = @floatFromInt(frame.width), .height = @floatFromInt(frame.height) },
        };
        if (self.displayed == null or !std.meta.eql(self.displayed.?.size, rect.size)) {
            send(void, self.window, "setFrame:display:", .{ rect, no });
        } else if (!std.meta.eql(self.displayed.?.origin, rect.origin)) {
            send(void, self.window, "setFrameOrigin:", .{rect.origin});
        }
        send(void, self.view, "setNeedsDisplay:", .{yes});
        if (self.displayed == null) send(void, self.window, "orderFrontRegardless", .{});
        self.displayed = rect;
    }
};

// A distant ball can occupy a different display from the cat. Only create
// a second click-through panel when the shared compositor splits the layers.
const YarnLayer = struct {
    overlay: Overlay = .{},
    pixels: []u32 = &.{},
    used: bool = false,
    area: app.Bounds = undefined,
    last: yarn.Ball = undefined,
    primary: f64 = 0,

    fn unchanged(self: *const YarnLayer, ball: *const yarn.Ball) bool {
        const prev = &self.last;
        if (prev.x != ball.x or prev.y != ball.y or prev.z != ball.z or prev.r != ball.r or
            !std.meta.eql(prev.m, ball.m) or prev.tail_len != ball.tail_len) return false;
        for (prev.tail[0..prev.tail_len], ball.tail[0..ball.tail_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }

    pub fn draw(self: *YarnLayer, thread: *const yarn.Yarn, area: app.Bounds, bounds: app.Bounds, _: u64) bool {
        if (self.overlay.window == null) self.overlay = Overlay.create(objc_getClass("SchuhCursorView")) catch return false;
        var screen = area;
        screen.x += bounds.x;
        screen.y += bounds.y;
        if (self.overlay.frame == null or self.primary != primary_height or !std.meta.eql(screen, self.area) or !self.unchanged(&thread.ball)) {
            const width: usize = @intCast(area.width);
            const height: usize = @intCast(area.height);
            const count = width * height;
            if (self.pixels.len < count or self.pixels.len / 4 > @max(count, 128 * 128)) {
                const next = std.heap.page_allocator.alloc(u32, std.mem.alignForward(usize, count, 4096)) catch return false;
                self.overlay.frame = null;
                std.heap.page_allocator.free(self.pixels);
                self.pixels = next;
            }
            const pixels = self.pixels[0..count];
            @memset(pixels, 0);
            thread.draw(pixels, width, height, @floatFromInt(area.x), @floatFromInt(area.y));
            self.overlay.present(.{ .x = screen.x, .y = screen.y, .width = screen.width, .height = screen.height, .pixels = pixels });
            self.area = screen;
            self.last = thread.ball;
            self.primary = primary_height;
        }
        self.used = true;
        return true;
    }

    fn endFrame(self: *YarnLayer) void {
        if (!self.used) self.deinit();
        self.used = false;
    }

    fn deinit(self: *YarnLayer) void {
        if (self.overlay.window == null) return;
        self.overlay.deinit();
        std.heap.page_allocator.free(self.pixels);
        self.pixels = &.{};
    }
};

fn updateDisplays() void {
    const main = CGDisplayBounds(CGMainDisplayID());
    primary_height = main.size.height;
    var min_x: f64 = 0;
    var min_y: f64 = 0;
    var max_x = main.size.width;
    var max_y = main.size.height;
    var displays: [64]u32 = undefined;
    var count: u32 = 0;
    if (CGGetActiveDisplayList(displays.len, &displays, &count) == 0) {
        for (displays[0..count]) |display| {
            const rect = CGDisplayBounds(display);
            min_x = @min(min_x, rect.origin.x);
            min_y = @min(min_y, rect.origin.y);
            max_x = @max(max_x, rect.origin.x + rect.size.width);
            max_y = @max(max_y, rect.origin.y + rect.size.height);
        }
    }
    desktop = .{
        .x = @intFromFloat(min_x),
        .y = @intFromFloat(min_y),
        .width = @intFromFloat(max_x - min_x),
        .height = @intFromFloat(max_y - min_y),
    };
}

fn viewBounds(sender: Id) Rect {
    // On Intel, NSRect is returned indirectly; Apple silicon uses the
    // regular message-send entry point for every return type.
    if (intel) {
        var bounds: Rect = undefined;
        objc_msgSend_stret(&bounds, sender, sel_registerName("bounds"));
        return bounds;
    }
    return send(Rect, sender, "bounds", .{});
}

fn drawRect(sender: Id, _: Id, dirty: Rect) callconv(.c) void {
    const graphics = send(Id, objc_getClass("NSGraphicsContext"), "currentContext", .{});
    const context = send(Id, graphics, "CGContext", .{}) orelse return;
    CGContextClearRect(context, dirty);
    if (sender == settings_view) {
        if (prefs.kind == .closed) return;
        if (prefs.kind == .settings) {
            const bounds = viewBounds(sender).size;
            prefs.resize(@intFromFloat(@round(bounds.width)), @intFromFloat(@round(bounds.height)));
        }
        const size = prefs.dimensions();
        drawPixels(context, prefs.draw(nowMs()), @intCast(size.width), @intCast(size.height));
    } else {
        const overlay = if (sender == yarn_layer.overlay.view) &yarn_layer.overlay else &cat;
        if (overlay.frame) |frame| drawPixels(context, frame.pixels, @intCast(frame.width), @intCast(frame.height));
    }
}

fn drawPixels(context: Id, pixels: []const u32, width: usize, height: usize) void {
    // Quartz displays the first image row at the top in a normal AppKit view.
    const provider = CGDataProviderCreateWithData(null, pixels.ptr, width * height * 4, null) orelse return;
    defer CFRelease(provider);
    const little_endian_premultiplied_first = 0x2000 | 2;
    const image = CGImageCreate(width, height, 8, 32, width * 4, color_space, little_endian_premultiplied_first, provider, null, true, 0) orelse return;
    defer CFRelease(image);
    CGContextDrawImage(context, .{
        .origin = .{ .x = 0, .y = 0 },
        .size = .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
    }, image);
}

fn panelPointer(action: prefs.Event, event: Id, delta: i32) void {
    if (prefs.kind == .closed) return;
    const in_window = send(Point, event, "locationInWindow", .{});
    const local = send(Point, settings_view, "convertPoint:fromView:", .{ in_window, @as(Id, null) });
    const height: f64 = @floatFromInt(prefs.dimensions().height);
    const client = point(.{ .x = local.x, .y = height - local.y });
    prefs.handle(action, client.x, client.y, delta);
    if (prefs.restart_requested) send(void, application, "stop:", .{event});
}

fn panelMouseDown(_: Id, _: Id, event: Id) callconv(.c) void {
    panelPointer(.down, event, 0);
}

fn panelMouseUp(_: Id, _: Id, event: Id) callconv(.c) void {
    panelPointer(.up, event, 0);
}

fn panelMouseMoved(_: Id, _: Id, event: Id) callconv(.c) void {
    panelPointer(.move, event, 0);
}

fn panelScroll(_: Id, _: Id, event: Id) callconv(.c) void {
    const precise = send(ObjCBool, event, "hasPreciseScrollingDeltas", .{}) != no;
    // Touchpads report movement in points, mouse wheels report lines.
    const scale: f64 = if (precise) 4 else 120;
    const dy = send(f64, event, "scrollingDeltaY", .{});
    panelPointer(.scroll, event, @intFromFloat(@round(dy * scale)));
}

fn panelKey(_: Id, _: Id, event: Id) callconv(.c) void {
    const key = send(u16, event, "keyCode", .{});
    if (send(Id, event, "characters", .{})) |chars| {
        if (send(usize, chars, "length", .{}) == 1 and prefs.input(send(u16, chars, "characterAtIndex:", .{@as(usize, 0)}))) return;
    }
    const mapped: prefs.Event = switch (key) {
        0x35 => .escape,
        0x24, 0x31, 0x4c => .enter,
        0x30 => .tab,
        0x7b => .left,
        0x7c => .right,
        0x7e => .up_key,
        0x7d => .down_key,
        else => return,
    };
    prefs.handle(mapped, 0, 0, 0);
    if (prefs.restart_requested) send(void, application, "stop:", .{event});
}

fn panelWindowShouldClose(_: Id, _: Id, _: Id) callconv(.c) ObjCBool {
    prefs.handle(.close, 0, 0, 0);
    return no; // Release the window on the next tick, outside its delegate call.
}

fn panelAcceptsFirstResponder(_: Id, _: Id) callconv(.c) ObjCBool {
    return yes;
}

fn updateMenu() void {
    for (menu_items, 0..) |item, index| {
        if (app.checked(index)) |enabled| {
            send(void, item, "setState:", .{@as(isize, @intFromBool(enabled))});
        }
    }
}

fn onCommand(_: Id, _: Id, sender: Id) callconv(.c) void {
    const tag = send(isize, sender, "tag", .{});
    if (tag < 0 or tag >= menu_items.len) return;
    const index: usize = @intCast(tag);
    if (std.mem.startsWith(u8, app.menu[index].label, "Settings")) {
        prefs.show(.settings);
        if (settings_kind == .settings) {
            send(void, application, "activateIgnoringOtherApps:", .{yes});
            send(void, settings_window, "makeKeyAndOrderFront:", .{@as(Id, null)});
        }
        syncSettingsWindow();
        return;
    }
    app.command(index);
    updateMenu();
    if (app.quitting) send(void, application, "stop:", .{sender});
}

fn onStatusClick(_: Id, _: Id, button: Id) callconv(.c) void {
    const event = send(Id, application, "currentEvent", .{});
    const event_type = send(usize, event, "type", .{});
    const control = send(usize, event, "modifierFlags", .{}) & (1 << 18) != 0;
    if (event_type == 4 or control) {
        updateMenu();
        send(void, objc_getClass("NSMenu"), "popUpContextMenu:withEvent:forView:", .{ status_menu, event, button });
    } else {
        app.command(0);
        updateMenu();
    }
}

fn makeMenu(target: Id) !Id {
    const status_bar = send(Id, objc_getClass("NSStatusBar"), "systemStatusBar", .{});
    const status = send(Id, status_bar, "statusItemWithLength:", .{@as(f64, -1)}) orelse return error.StatusItemUnavailable;
    _ = send(Id, status, "retain", .{});
    errdefer send(void, status, "release", .{});
    const button = send(Id, status, "button", .{}) orelse return error.StatusItemUnavailable;
    const png = @embedFile("assets/tray.png");
    const data = send(Id, objc_getClass("NSData"), "dataWithBytes:length:", .{ png.ptr, @as(usize, png.len) });
    const icon = send(Id, send(Id, objc_getClass("NSImage"), "alloc", .{}), "initWithData:", .{data}) orelse return error.InvalidAppIcon;
    defer send(void, icon, "release", .{});
    send(void, application, "setApplicationIconImage:", .{icon});
    const tray_icon = send(Id, icon, "copy", .{});
    defer send(void, tray_icon, "release", .{});
    send(void, tray_icon, "setSize:", .{Point{ .x = 18, .y = 18 }});
    send(void, button, "setImage:", .{tray_icon});
    send(void, button, "setToolTip:", .{string("Schuh Cursor")});
    // A menu installed directly on NSStatusItem consumes left clicks too.
    send(void, button, "setTarget:", .{target});
    send(void, button, "setAction:", .{sel_registerName("schuhStatusClick:")});
    _ = send(isize, button, "sendActionOn:", .{@as(usize, (1 << 2) | (1 << 4))});
    const root = send(Id, objc_getClass("NSMenu"), "new", .{});
    status_menu = root;
    const empty = string("");
    const action = sel_registerName("schuhCommand:");
    var group: []const u8 = "";
    var menu = root;
    for (app.menu, 0..) |entry, index| {
        if (!std.mem.eql(u8, group, entry.group)) {
            group = entry.group;
            menu = root;
            if (group.len != 0) {
                const heading = send(Id, root, "addItemWithTitle:action:keyEquivalent:", .{ string(entry.group), @as(Id, null), empty });
                menu = send(Id, objc_getClass("NSMenu"), "new", .{});
                send(void, heading, "setSubmenu:", .{menu});
                send(void, menu, "release", .{});
            }
        }
        const item = send(Id, menu, "addItemWithTitle:action:keyEquivalent:", .{ string(entry.label), action, empty });
        send(void, item, "setTag:", .{@as(isize, @intCast(index))});
        send(void, item, "setTarget:", .{target});
        menu_items[index] = item;
    }
    updateMenu();
    return status;
}

const titled_closable_miniaturizable: usize = 1 | 2 | 4;
const resizable: usize = 1 << 3;

fn createSettingsWindow() !void {
    const view_class = objc_getClass("SchuhCursorView");
    const initial = Rect{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = 1, .height = 1 } };
    const allocated = send(Id, objc_getClass("NSWindow"), "alloc", .{});
    settings_window = send(Id, allocated, "initWithContentRect:styleMask:backing:defer:", .{
        initial, titled_closable_miniaturizable, @as(usize, 2), yes,
    }) orelse return error.CannotOpenSettings;
    errdefer {
        send(void, settings_window, "release", .{});
        settings_window = null;
    }
    settings_view = send(Id, send(Id, view_class, "alloc", .{}), "initWithFrame:", .{initial}) orelse return error.CannotCreateSettingsView;
    send(void, settings_window, "setReleasedWhenClosed:", .{no});
    send(void, settings_window, "setContentView:", .{settings_view});
    send(void, settings_view, "setAutoresizingMask:", .{@as(usize, 2 | 16)});
    send(void, settings_window, "setDelegate:", .{settings_view});
    send(void, settings_window, "setAcceptsMouseMovedEvents:", .{yes});
}

// A Retina backing store can outlive orderOut:. Create the preferences
// window only on demand and release its view and backing when dismissed.
fn destroySettingsWindow() void {
    if (settings_window == null) return;
    send(void, settings_window, "setDelegate:", .{@as(Id, null)});
    send(void, settings_window, "close", .{});
    send(void, settings_view, "release", .{});
    send(void, settings_window, "release", .{});
    settings_window = null;
    settings_view = null;
}

fn syncSettingsWindow() void {
    if (settings_kind != prefs.kind) {
        settings_kind = prefs.kind;
        if (prefs.kind == .closed) {
            destroySettingsWindow();
            updateMenu();
            return;
        }
        if (settings_window == null) createSettingsWindow() catch {
            prefs.show(.closed);
            settings_kind = .closed;
            return;
        };
        const size = prefs.dimensions();
        const flexible = prefs.kind == .settings;
        // Extend the settings sidebar under the native traffic lights.
        const full_size_content: usize = 1 << 15;
        const style = if (flexible) titled_closable_miniaturizable | resizable | full_size_content else titled_closable_miniaturizable;
        send(void, settings_window, "setStyleMask:", .{style});
        send(void, settings_window, "setTitlebarAppearsTransparent:", .{if (flexible) yes else no});
        send(void, settings_window, "setTitleVisibility:", .{@as(isize, @intFromBool(flexible))});
        send(void, settings_window, "setContentMinSize:", .{Point{
            .x = @floatFromInt(if (flexible) prefs.min_width else size.width),
            .y = @floatFromInt(if (flexible) prefs.min_height else size.height),
        }});
        send(void, settings_window, "setContentSize:", .{Point{ .x = @floatFromInt(size.width), .y = @floatFromInt(size.height) }});
        send(void, settings_window, "setTitle:", .{string(if (prefs.kind == .intro) "Welcome to Schuh Cursor" else "Schuh Cursor Settings")});
        send(void, settings_window, "center", .{});
        send(void, application, "activateIgnoringOtherApps:", .{yes});
        send(void, settings_window, "makeKeyAndOrderFront:", .{@as(Id, null)});
        _ = send(ObjCBool, settings_window, "makeFirstResponder:", .{settings_view});
    }
    // A minimized or fully covered settings window has no visible previews.
    const window_visible = 1 << 1; // NSWindowOcclusionStateVisible
    if (settings_kind == .closed or !prefs.needsDraw(nowMs()) or
        send(usize, settings_window, "occlusionState", .{}) & window_visible == 0) return;
    if (prefs.previewArea()) |box| {
        const dirty = Rect{
            .origin = .{ .x = @floatFromInt(box.x), .y = @floatFromInt(prefs.dimensions().height - box.y - box.h) },
            .size = .{ .width = @floatFromInt(box.w), .height = @floatFromInt(box.h) },
        };
        send(void, settings_view, "setNeedsDisplayInRect:", .{dirty});
    } else send(void, settings_view, "setNeedsDisplay:", .{yes});
}

fn panelOwnsMouse(mouse: app.Point) bool {
    if (settings_kind == .closed or send(ObjCBool, settings_window, "isVisible", .{}) == no) return false;
    const pos = Point{ .x = @floatFromInt(mouse.x), .y = primary_height - @as(f64, @floatFromInt(mouse.y)) };
    const window = objc_getClass("NSWindow");
    const selector = "windowNumberAtPoint:belowWindowWithWindowNumber:";
    var number = send(isize, window, selector, .{ pos, @as(isize, 0) });
    // Ignore the floating click-through cat when hit-testing the settings window.
    if (number != 0 and (number == send(isize, cat.window, "windowNumber", .{}) or (yarn_layer.overlay.window != null and number == send(isize, yarn_layer.overlay.window, "windowNumber", .{})))) {
        number = send(isize, window, selector, .{ pos, number });
    }
    return number != 0 and number == send(isize, settings_window, "windowNumber", .{});
}

fn inputEvent(_: Id, event_type: u32, event: Id, _: Id) callconv(.c) Id {
    if (event_type == 0xfffffffe or event_type == 0xffffffff) {
        if (tap != null) CGEventTapEnable(tap, true);
        return event;
    }
    if (event == null) return event;
    const location = point(CGEventGetLocation(event));
    if (event_type == 10 or event_type == 12) {
        if (settings_kind != .closed and send(ObjCBool, settings_window, "isKeyWindow", .{}) != no) return event;
    } else if (event_type != 2 and panelOwnsMouse(location)) return event;
    const now = nowMs();
    switch (event_type) {
        1 => app.input(.left_down, location, 0, now),
        2 => app.input(.left_up, location, 0, now),
        3 => app.input(.right_down, location, 0, now),
        25 => if (CGEventGetIntegerValueField(event, 3) == 2) {
            app.input(.middle_down, location, 0, now);
        },
        10, 12 => {
            // Ignore hardware volume keys. Other media controls arrive as
            // system-defined events, outside this listen-only event mask.
            const code = CGEventGetIntegerValueField(event, 9);
            // Modifier changes include key releases. Test the physical key,
            // since the opposite modifier can still be held down.
            if (event_type == 12 and (code < 54 or code > 62 or !CGEventSourceKeyState(0, @intCast(code)))) return event;
            switch (code) {
                0x48...0x4a => {},
                else => app.key(@import("keyboard.zig").mac(code), location, now),
            }
        },
        22 => {
            const vertical = CGEventGetIntegerValueField(event, 11);
            const horizontal = CGEventGetIntegerValueField(event, 12);
            if (vertical != 0) app.input(.scroll, location, @intCast(vertical * 120), now);
            if (horizontal != 0) app.input(.horizontal_scroll, location, @intCast(-horizontal * 120), now);
        },
        else => {},
    }
    return event;
}

fn installInput() Id {
    const mouse_mask = (1 << 1) | (1 << 2) | (1 << 3) | (1 << 22) | (1 << 25);
    const key_down_mask = (1 << 10) | (1 << 12);
    // Input Monitoring can be denied. Prefer a mouse-only tap if so, and
    // fall back to AppKit button state polling if no tap is available.
    const port = CGEventTapCreate(1, 0, 1, mouse_mask | key_down_mask, &inputEvent, null) orelse
        CGEventTapCreate(1, 0, 1, mouse_mask, &inputEvent, null) orelse return null;
    const source = CFMachPortCreateRunLoopSource(null, port, 0) orelse {
        CFRelease(port);
        return null;
    };
    defer CFRelease(source);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
    CGEventTapEnable(port, true);
    return port;
}

fn pollButtons(mouse: app.Point, now: u64) void {
    const buttons = send(usize, objc_getClass("NSEvent"), "pressedMouseButtons", .{});
    const pressed = buttons & ~previous_buttons;
    defer previous_buttons = buttons;
    if (buttons == previous_buttons) return;
    // A drag started on the desktop can end over the settings window.
    if (previous_buttons & ~buttons & 1 != 0) app.input(.left_up, mouse, 0, now);
    if (panelOwnsMouse(mouse)) return;
    if (pressed & 1 != 0) app.input(.left_down, mouse, 0, now);
    if (pressed & 2 != 0) app.input(.right_down, mouse, 0, now);
    if (pressed & 4 != 0) app.input(.middle_down, mouse, 0, now);
}

const AudioFormat = extern struct {
    sample_rate: f64 = 44100,
    format: u32 = 0x6c70636d, // kAudioFormatLinearPCM
    flags: u32 = 4 | 8, // signed packed integer
    bytes_per_packet: u32 = 2,
    frames_per_packet: u32 = 1,
    bytes_per_frame: u32 = 2,
    channels: u32 = 1,
    bits: u32 = 16,
    reserved: u32 = 0,
};

// Only the public prefix of AudioQueueBuffer is accessed. The queue owns it.
const AudioBuffer = extern struct { capacity: u32, data: [*]i16, size: u32 };
extern fn AudioQueueNewOutput(format: *const AudioFormat, callback: *const @TypeOf(fillAudio), user: Id, run_loop: Id, mode: Id, flags: u32, queue: *Id) i32;
extern fn AudioQueueAllocateBuffer(queue: Id, size: u32, buffer: **AudioBuffer) i32;
extern fn AudioQueueEnqueueBuffer(queue: Id, buffer: *AudioBuffer, packet_count: u32, packets: Id) i32;
extern fn AudioQueueStart(queue: Id, start: Id) i32;
extern fn AudioQueueDispose(queue: Id, immediate: u8) i32;

fn fillAudio(_: Id, queue: Id, buffer: *AudioBuffer) callconv(.c) void {
    buffer.size = buffer.capacity;
    audio.OnDemand.fill(buffer.data[0 .. buffer.size / 2]);
    _ = AudioQueueEnqueueBuffer(queue, buffer, 0, null);
}

fn startAudio() !Id {
    var queue: Id = null;
    if (AudioQueueNewOutput(&.{}, &fillAudio, null, null, null, 0, &queue) != 0) return error.AudioQueueUnavailable;
    errdefer _ = AudioQueueDispose(queue, 1);
    for (0..3) |_| {
        var buffer: *AudioBuffer = undefined;
        if (AudioQueueAllocateBuffer(queue, 1024, &buffer) != 0) return error.AudioBufferUnavailable;
        fillAudio(null, queue, buffer);
    }
    if (AudioQueueStart(queue, null) != 0) return error.AudioStartFailed;
    return queue;
}

const AudioOutput = struct {
    queue: Id = null,
    clock: u64 = 0,
    retry_at: u64 = 0,

    fn close(self: *AudioOutput) void {
        // A synchronous dispose returns mixer ownership to the UI thread.
        if (self.queue != null and AudioQueueDispose(self.queue, 1) == 0) self.queue = null;
    }

    fn update(self: *AudioOutput, now: u64) void {
        if (self.queue != null) {
            if (!audio.OnDemand.canClose()) return;
            self.close();
            if (self.queue != null) return;
            self.clock = now;
        }
        // Keep the sleep cutoff advancing even with the device closed.
        if (self.clock == 0) self.clock = now;
        const blocks = (now -| self.clock) / 10;
        if (blocks != 0) {
            audio.advanceMuted(blocks);
            self.clock += blocks * 10;
        }
        if (now < self.retry_at or !audio.OnDemand.shouldStart()) return;
        self.queue = startAudio() catch {
            self.retry_at = now + 1000;
            return;
        };
    }
};

const Property = extern struct { selector: u32, scope: u32, element: u32 };
extern fn AudioObjectGetPropertyData(object: u32, property: *const Property, qualifier_size: u32, qualifier: Id, size: *u32, data: *anyopaque) i32;

fn property(comptime T: type, object: u32, selector: *const [4]u8, scope: *const [4]u8, element: u32) ?T {
    const address = Property{
        .selector = std.mem.readInt(u32, selector, .big),
        .scope = std.mem.readInt(u32, scope, .big),
        .element = element,
    };
    var size: u32 = @sizeOf(T);
    var value: T = undefined;
    if (AudioObjectGetPropertyData(object, &address, 0, null, &size, &value) != 0 or size != @sizeOf(T)) return null;
    return value;
}

const Volume = struct {
    level: f32,
    muted: bool,

    fn current() ?Volume {
        const device = property(u32, 1, "dOut", "glob", 0) orelse return null;
        const muted = property(u32, device, "mute", "outp", 0) orelse 0;
        const scalar = property(f32, device, "volm", "outp", 0) orelse
            property(f32, device, "vmvc", "outp", 0) orelse
            property(f32, device, "volm", "outp", 1) orelse return null;
        return .{ .level = scalar, .muted = muted != 0 };
    }
};

fn tick(_: Id, _: Id, _: Id) callconv(.c) void {
    // Timers continue while AppKit is waiting for the next input event.
    const pool = objc_autoreleasePoolPush();
    defer objc_autoreleasePoolPop(pool);
    const now = nowMs();
    if (@import("preferences.zig").pollLaunch(now)) |request| switch (request) {
        .show => app.command(0),
        .settings => {
            if (settings_kind == .settings) {
                send(void, application, "activateIgnoringOtherApps:", .{yes});
                send(void, settings_window, "makeKeyAndOrderFront:", .{@as(Id, null)});
            } else prefs.show(.settings);
        },
    };
    syncSettingsWindow();
    if (now >= next_layout_ms) {
        updateDisplays();
        const workspace = send(Id, objc_getClass("NSWorkspace"), "sharedWorkspace", .{});
        app.setReducedMotion(send(ObjCBool, workspace, "accessibilityDisplayShouldReduceMotion", .{}) != no);
        next_layout_ms = now + 1000;
    }
    const cursor = send(Point, objc_getClass("NSEvent"), "mouseLocation", .{});
    const mouse = point(.{ .x = cursor.x, .y = primary_height - cursor.y });
    if (tap == null) pollButtons(mouse, now);
    if (now >= next_volume_ms) {
        if (Volume.current()) |volume| {
            if (output_volume.observe(volume.level, volume.muted)) |loud| app.input(.volume, mouse, loud, now);
        } else output_volume = .{};
        next_volume_ms = now + 100;
    }
    if (presentation.next(now, desktop, mouse, &yarn_layer)) |frame| {
        cat.present(frame);
        yarn_layer.endFrame();
    }
    audio_output.update(now);
}

fn addMethod(cls: Id, comptime name: [:0]const u8, comptime method: anytype) !void {
    const T = @TypeOf(method);
    if (comptime std.mem.countScalar(u8, name, ':') + 2 != @typeInfo(T).@"fn".params.len)
        @compileError("wrong callback argument count for " ++ name);
    const encoding = switch (T) {
        fn (Id, Id, Rect) callconv(.c) void => "v@:{CGRect={CGPoint=dd}{CGSize=dd}}",
        fn (Id, Id, Id) callconv(.c) void => "v@:@",
        fn (Id, Id) callconv(.c) ObjCBool => bool_encoding ++ "@:",
        fn (Id, Id, Id) callconv(.c) ObjCBool => bool_encoding ++ "@:@",
        else => @compileError("unsupported callback signature for " ++ name),
    };
    if (class_addMethod(cls, sel_registerName(name.ptr), @ptrCast(&method), encoding) == no)
        return error.CannotInstallCallbacks;
}

fn registerView() !Id {
    const cls = objc_allocateClassPair(objc_getClass("NSView"), "SchuhCursorView", 0) orelse return error.NoViewClass;
    errdefer objc_disposeClassPair(cls);
    try addMethod(cls, "drawRect:", drawRect);
    try addMethod(cls, "schuhCommand:", onCommand);
    try addMethod(cls, "schuhStatusClick:", onStatusClick);
    try addMethod(cls, "schuhTick:", tick);
    try addMethod(cls, "mouseDown:", panelMouseDown);
    try addMethod(cls, "mouseUp:", panelMouseUp);
    try addMethod(cls, "mouseMoved:", panelMouseMoved);
    try addMethod(cls, "mouseDragged:", panelMouseMoved);
    try addMethod(cls, "scrollWheel:", panelScroll);
    try addMethod(cls, "keyDown:", panelKey);
    try addMethod(cls, "acceptsFirstResponder", panelAcceptsFirstResponder);
    try addMethod(cls, "windowShouldClose:", panelWindowShouldClose);
    objc_registerClassPair(cls);
    return cls;
}

pub fn run() !void {
    const pool = objc_autoreleasePoolPush();
    defer objc_autoreleasePoolPop(pool);
    // The direct AppKit symbol keeps the framework linked even when all
    // classes are resolved by name and unused libraries are stripped.
    application = NSApp orelse send(Id, objc_getClass("NSApplication"), "sharedApplication", .{}) orelse return error.CocoaUnavailable;
    _ = send(ObjCBool, application, "setActivationPolicy:", .{@as(isize, 1)}); // accessory
    color_space = CGColorSpaceCreateDeviceRGB() orelse return error.NoColorSpace;
    defer CFRelease(color_space);

    const view_class = try registerView();

    cat = try Overlay.create(view_class);
    defer cat.deinit();
    defer yarn_layer.deinit();

    defer destroySettingsWindow();

    const status = try makeMenu(cat.view);
    defer send(void, status, "release", .{});
    defer send(void, status_menu, "release", .{});
    defer audio_output.close();
    tap = installInput();
    defer if (tap != null) {
        CFMachPortInvalidate(tap);
        CFRelease(tap);
    };
    const timer = send(Id, objc_getClass("NSTimer"), "timerWithTimeInterval:target:selector:userInfo:repeats:", .{
        @as(f64, 1.0 / 60.0), cat.view, sel_registerName("schuhTick:"), @as(Id, null), yes,
    }) orelse return error.CannotCreateTimer;
    defer send(void, timer, "invalidate", .{});
    send(void, send(Id, objc_getClass("NSRunLoop"), "mainRunLoop", .{}), "addTimer:forMode:", .{ timer, NSRunLoopCommonModes });
    send(void, application, "run", .{});
}
