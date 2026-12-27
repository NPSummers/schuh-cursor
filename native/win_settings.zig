const std = @import("std");
const panel = @import("panel.zig");

const Handle = ?*anyopaque;
const Wparam = usize;
const Lparam = isize;
const Lresult = isize;
const Point = extern struct { x: i32, y: i32 };
const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const Paint = extern struct { hdc: Handle, erase: i32, rect: Rect, restore: i32, update: i32, reserved: [32]u8 };
const BitmapInfoHeader = extern struct {
    size: u32,
    width: i32,
    height: i32,
    planes: u16,
    bit_count: u16,
    compression: u32,
    size_image: u32,
    x_pels_per_meter: i32,
    y_pels_per_meter: i32,
    clr_used: u32,
    clr_important: u32,
};
const BitmapInfo = extern struct { header: BitmapInfoHeader, colors: [1]u32 };
const WndClass = extern struct {
    style: u32,
    wnd_proc: *const fn (Handle, u32, Wparam, Lparam) callconv(.winapi) Lresult,
    cls_extra: i32,
    wnd_extra: i32,
    instance: Handle,
    icon: Handle,
    cursor: Handle,
    background: Handle,
    menu_name: ?[*:0]const u16,
    class_name: [*:0]const u16,
};

extern "user32" fn RegisterClassW(*const WndClass) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, Handle, Handle, Handle, ?*anyopaque) callconv(.winapi) Handle;
extern "user32" fn DefWindowProcW(Handle, u32, Wparam, Lparam) callconv(.winapi) Lresult;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "user32" fn ShowWindow(Handle, i32) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(Handle, Handle, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn GetClientRect(Handle, *Rect) callconv(.winapi) i32;
extern "user32" fn GetWindowLongW(Handle, i32) callconv(.winapi) u32;
extern "user32" fn SetWindowLongW(Handle, i32, u32) callconv(.winapi) u32;
extern "user32" fn BeginPaint(Handle, *Paint) callconv(.winapi) Handle;
extern "user32" fn EndPaint(Handle, *const Paint) callconv(.winapi) i32;
extern "user32" fn InvalidateRect(Handle, ?*const Rect, i32) callconv(.winapi) i32;
extern "user32" fn SetFocus(Handle) callconv(.winapi) Handle;
extern "user32" fn SetForegroundWindow(Handle) callconv(.winapi) i32;
extern "user32" fn GetForegroundWindow() callconv(.winapi) Handle;
extern "user32" fn GetCapture() callconv(.winapi) Handle;
extern "user32" fn SetCapture(Handle) callconv(.winapi) Handle;
extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
extern "user32" fn WindowFromPoint(Point) callconv(.winapi) Handle;
extern "user32" fn ScreenToClient(Handle, *Point) callconv(.winapi) i32;
extern "user32" fn GetDpiForWindow(Handle) callconv(.winapi) u32;
extern "user32" fn GetCursorPos(*Point) callconv(.winapi) i32;
extern "user32" fn MonitorFromPoint(Point, u32) callconv(.winapi) Handle;
extern "user32" fn GetMonitorInfoW(Handle, *MonitorInfo) callconv(.winapi) i32;
extern "user32" fn AdjustWindowRectExForDpi(*Rect, u32, i32, u32, u32) callconv(.winapi) i32;
extern "user32" fn SetWindowTextW(Handle, [*:0]const u16) callconv(.winapi) i32;
extern "user32" fn IsIconic(Handle) callconv(.winapi) i32;
extern "user32" fn LoadCursorW(Handle, usize) callconv(.winapi) Handle;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) Handle;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "gdi32" fn StretchDIBits(Handle, i32, i32, i32, i32, i32, i32, i32, i32, ?*const anyopaque, *const BitmapInfo, u32, u32) callconv(.winapi) i32;
extern "gdi32" fn SetStretchBltMode(Handle, i32) callconv(.winapi) i32;
extern "gdi32" fn SetBrushOrgEx(Handle, i32, i32, ?*Point) callconv(.winapi) i32;

const MonitorInfo = extern struct { size: u32, rect: Rect, work: Rect, flags: u32 };
const MinMaxInfo = extern struct {
    reserved: Point,
    max_size: Point,
    max_position: Point,
    min_track_size: Point,
    max_track_size: Point,
};
const caption = 0x00C00000;
const sys_menu = 0x00080000;
const minimize_box = 0x00020000;
const style = caption | sys_menu | minimize_box;
const resize_flags: u32 = 0x00040000 | 0x00010000; // WS_THICKFRAME | WS_MAXIMIZEBOX
const gwl_style = -16;
const app_window = 0x00040000;
const sw_hide = 0;
const sw_restore = 9;
const swp_no_activate = 0x10;
const swp_no_zorder = 4;
const swp_frame_changed = 0x20;
const WM_SIZE = 0x05;
const WM_GETMINMAXINFO = 0x24;
const WM_CLOSE = 0x10;
const WM_PAINT = 0x0f;
const WM_DPICHANGED = 0x02e0;
const WM_LBUTTONDOWN = 0x201;
const WM_LBUTTONUP = 0x202;
const WM_MOUSEMOVE = 0x200;
const WM_MOUSEWHEEL = 0x20a;
const WM_KEYDOWN = 0x100;
const WM_CHAR = 0x102;
const WM_CAPTURECHANGED = 0x215;
const srccopy = 0x00cc0020;
const wide = std.unicode.utf8ToUtf16LeStringLiteral;
const class_name = wide("SchuhCursorNativeSettings");

// One reusable, interactive top-level window, separate from the click-through overlay.
var window: Handle = null;
var shown: panel.Kind = .closed;
var dragging = false;

pub fn ownsMouse(x: i32, y: i32) bool {
    return shown != .closed and (GetCapture() == window or WindowFromPoint(.{ .x = x, .y = y }) == window);
}

pub fn ownsKeyboard() bool {
    return shown != .closed and GetForegroundWindow() == window;
}

fn signedWord(value: usize) i32 {
    return @as(i16, @bitCast(@as(u16, @truncate(value))));
}

fn frameSize(hwnd: Handle, width: i32, height: i32) Point {
    const dpi: i32 = @intCast(@max(1, GetDpiForWindow(hwnd)));
    var rect = Rect{
        .left = 0,
        .top = 0,
        .right = @divTrunc(width * dpi + 48, 96),
        .bottom = @divTrunc(height * dpi + 48, 96),
    };
    const flags = if (shown == .settings) style | resize_flags else style;
    _ = AdjustWindowRectExForDpi(&rect, flags, 0, app_window, @intCast(dpi));
    return .{ .x = rect.right - rect.left, .y = rect.bottom - rect.top };
}

fn resizeClient(hwnd: Handle) void {
    if (shown != .settings or panel.kind != shown) return;
    var client: Rect = undefined;
    if (GetClientRect(hwnd, &client) == 0 or client.right <= 0 or client.bottom <= 0) return;
    const dpi: i32 = @intCast(@max(1, GetDpiForWindow(hwnd)));
    panel.resize(@divTrunc(client.right * 96 + @divTrunc(dpi, 2), dpi), @divTrunc(client.bottom * 96 + @divTrunc(dpi, 2), dpi));
}

fn paintWindow(hwnd: Handle) void {
    var paint: Paint = undefined;
    const dc = BeginPaint(hwnd, &paint);
    defer _ = EndPaint(hwnd, &paint);
    if (dc == null or panel.kind == .closed) return;
    var client: Rect = undefined;
    if (GetClientRect(hwnd, &client) == 0 or client.right <= 0 or client.bottom <= 0) return;

    const size = panel.dimensions();
    const now = GetTickCount64();
    const pixels = panel.draw(now);
    if (pixels.len < @as(usize, @intCast(size.width * size.height))) return;
    var info = std.mem.zeroes(BitmapInfo);
    info.header.size = @sizeOf(BitmapInfoHeader);
    info.header.width = size.width;
    info.header.height = -size.height;
    info.header.planes = 1;
    info.header.bit_count = 32;
    if (client.right != size.width or client.bottom != size.height) {
        _ = SetStretchBltMode(dc, 4); // HALFTONE
        _ = SetBrushOrgEx(dc, 0, 0, null);
    }
    _ = StretchDIBits(dc, 0, 0, client.right, client.bottom, 0, 0, size.width, size.height, pixels.ptr, &info, 0, srccopy);
}

fn positionWindow(hwnd: Handle) void {
    // The settings and welcome panels reuse the same HWND. Do not let the
    // intermediate relocation resize affect the requested starting size.
    const logical = panel.dimensions();
    const flags = GetWindowLongW(hwnd, gwl_style) & ~resize_flags;
    _ = SetWindowLongW(hwnd, gwl_style, if (shown == .settings) flags | resize_flags else flags);
    var point: Point = .{ .x = 0, .y = 0 };
    _ = GetCursorPos(&point);
    var info: MonitorInfo = undefined;
    info.size = @sizeOf(MonitorInfo);
    if (GetMonitorInfoW(MonitorFromPoint(point, 2), &info) == 0) return;
    const area = info.work;
    const width = area.right - area.left;
    const height = area.bottom - area.top;
    // Move first so GetDpiForWindow observes the destination monitor.
    _ = SetWindowPos(hwnd, null, area.left, area.top, 1, 1, swp_no_zorder | swp_no_activate | swp_frame_changed);
    const frame = frameSize(hwnd, logical.width, logical.height);
    const w = @min(width, frame.x);
    const h = @min(height, frame.y);
    _ = SetWindowPos(hwnd, null, area.left + @divTrunc(width - w, 2), area.top + @divTrunc(height - h, 2), w, h, swp_no_zorder | swp_no_activate);
}

fn sendPointer(hwnd: Handle, message: u32, wparam: Wparam, lparam: Lparam) void {
    const bits: usize = @bitCast(lparam);
    var point: Point = .{ .x = signedWord(bits), .y = signedWord(bits >> 16) };
    if (message == WM_MOUSEWHEEL and ScreenToClient(hwnd, &point) == 0) return;
    var rect: Rect = undefined;
    if (GetClientRect(hwnd, &rect) == 0 or rect.right <= 0 or rect.bottom <= 0) return;
    const size = panel.dimensions();
    const x = @divFloor(point.x * size.width, rect.right);
    const y = @divFloor(point.y * size.height, rect.bottom);
    switch (message) {
        WM_LBUTTONDOWN => {
            _ = SetFocus(hwnd);
            _ = SetCapture(hwnd);
            dragging = true;
            panel.handle(.down, x, y, 0);
        },
        WM_LBUTTONUP => {
            dragging = false;
            if (GetCapture() == hwnd) _ = ReleaseCapture();
            panel.handle(.up, x, y, 0);
        },
        WM_MOUSEMOVE => panel.handle(.move, x, y, 0),
        WM_MOUSEWHEEL => panel.handle(.scroll, x, y, signedWord(wparam >> 16)),
        else => unreachable,
    }
}

fn windowProc(hwnd: Handle, message: u32, wparam: Wparam, lparam: Lparam) callconv(.winapi) Lresult {
    switch (message) {
        WM_GETMINMAXINFO => {
            if (shown != .settings) return DefWindowProcW(hwnd, message, wparam, lparam);
            const limits: *MinMaxInfo = @ptrFromInt(@as(usize, @bitCast(lparam)));
            limits.min_track_size = frameSize(hwnd, panel.min_width, panel.min_height);
            return 0;
        },
        WM_SIZE => {
            if (wparam != 1) resizeClient(hwnd); // SIZE_MINIMIZED
        },
        WM_PAINT => {
            paintWindow(hwnd);
            return 0;
        },
        WM_DPICHANGED => {
            const rect: *const Rect = @ptrFromInt(@as(usize, @bitCast(lparam)));
            _ = SetWindowPos(hwnd, null, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, swp_no_activate | swp_no_zorder);
            return 0;
        },
        WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEWHEEL => {
            if (panel.kind != .closed) sendPointer(hwnd, message, wparam, lparam);
            if (message == WM_MOUSEMOVE and !dragging) return 0;
        },
        WM_CAPTURECHANGED => {
            if (dragging and panel.kind != .closed) panel.handle(.up, -1, -1, 0);
            dragging = false;
        },
        WM_CHAR => {
            if (wparam == ' ') {
                if (!panel.input(' ')) panel.handle(.enter, 0, 0, 0);
            } else if (!panel.input(@truncate(wparam))) return 0;
        },
        WM_KEYDOWN => {
            const event: panel.Event = switch (wparam) {
                0x1b => .escape,
                0x09 => .tab,
                0x0d => .enter,
                0x25 => .left,
                0x27 => .right,
                0x26 => .up_key,
                0x28 => .down_key,
                else => return DefWindowProcW(hwnd, message, wparam, lparam),
            };
            if (panel.kind != .closed) panel.handle(event, 0, 0, 0);
        },
        WM_CLOSE => panel.handle(.close, 0, 0, 0),
        else => return DefWindowProcW(hwnd, message, wparam, lparam),
    }
    _ = InvalidateRect(hwnd, null, 0);
    return 0;
}

pub fn create(icon: Handle) !void {
    const instance = GetModuleHandleW(null);
    if (RegisterClassW(&.{
        .style = 0,
        .wnd_proc = windowProc,
        .cls_extra = 0,
        .wnd_extra = 0,
        .instance = instance,
        .icon = icon,
        .cursor = LoadCursorW(null, 32512),
        .background = null,
        .menu_name = null,
        .class_name = class_name.ptr,
    }) == 0) return error.SettingsClass;
    window = CreateWindowExW(app_window, class_name.ptr, wide("Schuh Cursor Settings"), style, 0, 0, 1, 1, null, null, instance, null) orelse return error.SettingsWindow;
}

pub fn requestSettings() void {
    panel.show(.settings);
    if (shown == .settings) focus();
}

fn focus() void {
    _ = ShowWindow(window, sw_restore);
    _ = SetForegroundWindow(window);
    _ = SetFocus(window);
}

pub fn tick(now_ms: u64) void {
    if (panel.kind != shown) {
        shown = panel.kind;
        if (shown == .closed) {
            if (GetCapture() == window) _ = ReleaseCapture();
            _ = ShowWindow(window, sw_hide);
            return;
        }
        const name: [*:0]const u16 = if (shown == .settings) wide("Schuh Cursor Settings") else wide("Welcome to Schuh Cursor");
        _ = SetWindowTextW(window, name);
        positionWindow(window);
        focus();
    }
    if (shown != .closed and IsIconic(window) == 0 and panel.needsDraw(now_ms)) _ = InvalidateRect(window, null, 0);
}

pub fn close() void {
    if (window != null) _ = DestroyWindow(window);
    window = null;
}
