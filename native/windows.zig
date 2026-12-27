const std = @import("std");
const app = @import("app.zig");
const panel = @import("panel.zig");
const settings = @import("win_settings.zig");
const audio = @import("audio.zig");
const Yarn = @import("yarn.zig").Yarn;
const Ball = @import("yarn.zig").Ball;

const Handle = ?*anyopaque;
const Hdc = Handle;
const Hbitmap = Handle;
const Hmenu = Handle;
const Hinstance = Handle;
const Hicon = Handle;
const Wparam = usize;
const Lparam = isize;
const Lresult = isize;

const Point = extern struct { x: i32, y: i32 };
const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const Message = extern struct {
    hwnd: Handle,
    message: u32,
    wparam: Wparam,
    lparam: Lparam,
    time: u32,
    point: Point,
    private: u32,
};
const WndClass = extern struct {
    style: u32,
    wnd_proc: *const fn (Handle, u32, Wparam, Lparam) callconv(.winapi) Lresult,
    cls_extra: i32,
    wnd_extra: i32,
    instance: Hinstance,
    icon: Hicon,
    cursor: Handle,
    background: Handle,
    menu_name: ?[*:0]const u16,
    class_name: [*:0]const u16,
};
const Blend = extern struct { op: u8, flags: u8, alpha: u8, format: u8 };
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
const RawInputDevice = extern struct { usage_page: u16, usage: u16, flags: u32, target: Handle };
const RawHeader = extern struct { kind: u32, size: u32, device: Handle, wparam: usize };
const RawMouse = extern struct {
    flags: u16,
    padding: u16,
    button_flags: u16,
    button_data: i16,
    raw_buttons: u32,
    last_x: i32,
    last_y: i32,
    extra: u32,
};
const RawKeyboard = extern struct { make_code: u16, flags: u16, reserved: u16, virtual_key: u16, message: u32, extra: u32 };
const RawInput = extern struct { header: RawHeader, data: extern union { mouse: RawMouse, keyboard: RawKeyboard } };
const WaveFormat = extern struct {
    format_tag: u16,
    channels: u16,
    samples_per_sec: u32,
    avg_bytes_per_sec: u32,
    block_align: u16,
    bits_per_sample: u16,
    size: u16,
};
const WaveHeader = extern struct {
    data: [*]u8,
    buffer_length: u32,
    bytes_recorded: u32,
    user: usize,
    flags: u32,
    loops: u32,
    next: ?*WaveHeader,
    reserved: usize,
};
const WaveOut = ?*anyopaque;

const NotifyIconData = extern struct {
    size: u32,
    window: Handle,
    id: u32,
    flags: u32,
    callback: u32,
    icon: Hicon,
    tip: [128]u16,
    state: u32,
    state_mask: u32,
    info: [256]u16,
    timeout_or_version: extern union { timeout: u32, version: u32 },
    info_title: [64]u16,
    info_flags: u32,
    guid: [16]u8,
    balloon_icon: Hicon,
};

extern "user32" fn RegisterClassW(*const WndClass) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, Handle, Handle, Hinstance, ?*anyopaque) callconv(.winapi) Handle;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(Handle, u32, Wparam, Lparam) callconv(.winapi) Lresult;
extern "user32" fn PeekMessageW(*Message, Handle, u32, u32, u32) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) Lresult;
extern "user32" fn TranslateMessage(*const Message) callconv(.winapi) i32;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn GetCursorPos(*Point) callconv(.winapi) i32;
extern "user32" fn GetForegroundWindow() callconv(.winapi) Handle;
extern "user32" fn GetKeyboardLayout(u32) callconv(.winapi) Handle;
extern "user32" fn MapVirtualKeyExW(u32, u32, Handle) callconv(.winapi) u32;
extern "user32" fn SetThreadDpiAwarenessContext(isize) callconv(.winapi) Handle;
extern "user32" fn GetSystemMetrics(i32) callconv(.winapi) i32;
extern "user32" fn SystemParametersInfoW(u32, u32, *i32, u32) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(Handle, Handle, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn ShowWindow(Handle, i32) callconv(.winapi) i32;
extern "user32" fn UpdateLayeredWindow(Handle, Hdc, *const Point, *const Point, Hdc, *const Point, u32, *const Blend, u32) callconv(.winapi) i32;
extern "user32" fn RegisterRawInputDevices([*]const RawInputDevice, u32, u32) callconv(.winapi) i32;
extern "user32" fn GetRawInputData(Handle, u32, ?*anyopaque, *u32, u32) callconv(.winapi) u32;
extern "gdi32" fn CreateCompatibleDC(Hdc) callconv(.winapi) Hdc;
extern "gdi32" fn DeleteDC(Hdc) callconv(.winapi) i32;
extern "gdi32" fn CreateDIBSection(Hdc, *const BitmapInfo, u32, *?*anyopaque, Handle, u32) callconv(.winapi) Hbitmap;
extern "gdi32" fn SelectObject(Hdc, Handle) callconv(.winapi) Handle;
extern "gdi32" fn DeleteObject(Handle) callconv(.winapi) i32;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) Hinstance;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn CreateMutexW(?*anyopaque, i32, [*:0]const u16) callconv(.winapi) Handle;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn CloseHandle(Handle) callconv(.winapi) i32;
extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
extern "shell32" fn Shell_NotifyIconW(u32, *NotifyIconData) callconv(.winapi) i32;
extern "user32" fn LoadIconW(Handle, usize) callconv(.winapi) Hicon;
extern "winmm" fn waveOutOpen(*WaveOut, u32, *const WaveFormat, usize, usize, u32) callconv(.winapi) u32;
extern "winmm" fn waveOutPrepareHeader(WaveOut, *WaveHeader, u32) callconv(.winapi) u32;
extern "winmm" fn waveOutUnprepareHeader(WaveOut, *WaveHeader, u32) callconv(.winapi) u32;
extern "winmm" fn waveOutWrite(WaveOut, *WaveHeader, u32) callconv(.winapi) u32;
extern "winmm" fn waveOutPause(WaveOut) callconv(.winapi) u32;
extern "winmm" fn waveOutRestart(WaveOut) callconv(.winapi) u32;
extern "winmm" fn waveOutClose(WaveOut) callconv(.winapi) u32;
extern "winmm" fn waveOutReset(WaveOut) callconv(.winapi) u32;
extern "avrt" fn AvSetMmThreadCharacteristicsW([*:0]const u16, *u32) callconv(.winapi) Handle;
extern "avrt" fn AvRevertMmThreadCharacteristics(Handle) callconv(.winapi) i32;
extern "ole32" fn CoInitializeEx(Handle, u32) callconv(.winapi) i32;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoCreateInstance(*const Guid, Handle, u32, *const Guid, *?*Enumerator) callconv(.winapi) i32;
extern "user32" fn CreatePopupMenu() callconv(.winapi) Hmenu;
extern "user32" fn AppendMenuW(Hmenu, u32, usize, [*:0]const u16) callconv(.winapi) i32;
extern "user32" fn TrackPopupMenu(Hmenu, u32, i32, i32, i32, Handle, ?*const Rect) callconv(.winapi) i32;
extern "user32" fn DestroyMenu(Hmenu) callconv(.winapi) i32;
extern "user32" fn SetForegroundWindow(Handle) callconv(.winapi) i32;

const WS_EX_LAYERED = 0x00080000;
const WS_EX_TRANSPARENT = 0x00000020;
const WS_EX_TOOLWINDOW = 0x00000080;
const WS_EX_NOACTIVATE = 0x08000000;
const WS_EX_TOPMOST = 0x00000008;
const WS_POPUP = 0x80000000;
const SW_SHOWNOACTIVATE = 4;
const SW_HIDE = 0;
const HWND_TOPMOST: Handle = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
const ULW_ALPHA = 0x2;
const AC_SRC_OVER = 0;
const AC_SRC_ALPHA = 1;
const RIDEV_INPUTSINK = 0x100;
const RID_INPUT = 0x10000003;
const WM_INPUT = 0xff;
const WM_SETTINGS = 0x8002;
const WM_SETTINGCHANGE = 0x001a;
const SPI_GETCLIENTAREAANIMATION = 0x1042;
const WM_DESTROY = 0x2;
const WM_TRAY = 0x8001;
const NIM_ADD = 0;
const NIM_DELETE = 2;
const NIF_MESSAGE = 1;
const NIF_ICON = 2;
const NIF_TIP = 4;
const ID_TRAY = 1;
const ID_FIRST_COMMAND = 0x5000;
const SM_XVIRTUALSCREEN = 76;
const SM_YVIRTUALSCREEN = 77;
const SM_CXVIRTUALSCREEN = 78;
const SM_CYVIRTUALSCREEN = 79;
const WM_RBUTTONUP = 0x205;
const WM_LBUTTONUP = 0x202;
const WHDR_DONE = 0x1;
const WAVE_MAPPER: u32 = 0xffffffff;
const WAVE_FORMAT_PCM: u16 = 1;
const MF_POPUP = 0x10;
const MF_CHECKED = 0x8;
const IDI_APPLICATION = 32512;
const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: isize = -4;
const ERROR_ALREADY_EXISTS = 183;

const Guid = std.os.windows.GUID;
const clsid_enumerator = Guid.parse("{bcde0395-e52f-467c-8e3d-c4579291692e}");
const iid_enumerator = Guid.parse("{a95664d2-9614-4f35-a746-de8db63617e6}");
const iid_endpoint_volume = Guid.parse("{5cdf2c82-841e-4546-9722-0cf74078229a}");

// Only the interface prefixes through the last method we use are needed.
const Unknown = extern struct {
    query_and_add_ref: [2]*const anyopaque,
    release: *const fn (*anyopaque) callconv(.winapi) u32,
};
const Enumerator = extern struct {
    vtable: *const extern struct {
        unknown: Unknown,
        enum_endpoints: *const anyopaque,
        get_default: *const fn (*Enumerator, i32, i32, *?*Device) callconv(.winapi) i32,
    },
};
const Device = extern struct {
    vtable: *const extern struct {
        unknown: Unknown,
        activate: *const fn (*Device, *const Guid, u32, Handle, *?*Endpoint) callconv(.winapi) i32,
    },
};
const Endpoint = extern struct {
    vtable: *const extern struct {
        unknown: Unknown,
        before_scalar: [6]*const anyopaque,
        get_scalar: *const fn (*Endpoint, *f32) callconv(.winapi) i32,
        before_mute: [5]*const anyopaque,
        get_mute: *const fn (*Endpoint, *i32) callconv(.winapi) i32,
    },
};

const VolumeMonitor = struct {
    enumerator: ?*Enumerator = null,
    endpoint: ?*Endpoint = null,
    next_device: u64 = 0,
    next_check: u64 = 0,
    volume: @import("volume.zig") = .{},

    fn init() VolumeMonitor {
        var self: VolumeMonitor = .{};
        // Audio endpoint APIs require an initialized apartment on this thread.
        if (CoInitializeEx(null, 2) < 0) return self;
        if (CoCreateInstance(&clsid_enumerator, null, 1, &iid_enumerator, &self.enumerator) < 0) CoUninitialize();
        return self;
    }

    fn deinit(self: *VolumeMonitor) void {
        if (self.endpoint) |endpoint| _ = endpoint.vtable.unknown.release(endpoint);
        if (self.enumerator) |enumerator| {
            _ = enumerator.vtable.unknown.release(enumerator);
            CoUninitialize();
        }
    }

    fn getDefault(enumerator: *Enumerator) ?*Endpoint {
        var device: ?*Device = null;
        // eRender, eMultimedia
        if (enumerator.vtable.get_default(enumerator, 0, 1, &device) < 0) return null;
        const output = device orelse return null;
        defer _ = output.vtable.unknown.release(output);
        var endpoint: ?*Endpoint = null;
        if (output.vtable.activate(output, &iid_endpoint_volume, 23, null, &endpoint) < 0) return null;
        return endpoint;
    }

    fn update(self: *VolumeMonitor, mouse: app.Point, now: u64) void {
        const enumerator = self.enumerator orelse return;
        if (now < self.next_check) return;
        self.next_check = now + 100;
        if (now >= self.next_device) {
            self.next_device = now + 1000;
            if (self.endpoint) |previous| _ = previous.vtable.unknown.release(previous);
            self.endpoint = getDefault(enumerator);
            if (self.endpoint == null) self.volume = .{};
        }
        const endpoint = self.endpoint orelse return;
        var level: f32 = 0;
        var muted: i32 = 0;
        if (endpoint.vtable.get_scalar(endpoint, &level) < 0 or endpoint.vtable.get_mute(endpoint, &muted) < 0) {
            self.volume = .{};
            return;
        }
        if (self.volume.observe(level, muted != 0)) |loud| app.input(.volume, mouse, loud, now);
    }
};

extern "kernel32" fn CreateEventW(Handle, i32, i32, ?[*:0]const u16) callconv(.winapi) Handle;
extern "kernel32" fn WaitForSingleObject(Handle, u32) callconv(.winapi) u32;
extern "user32" fn PostMessageW(Handle, u32, Wparam, Lparam) callconv(.winapi) i32;
extern "user32" fn FindWindowW([*:0]const u16, ?[*:0]const u16) callconv(.winapi) Handle;
extern "user32" fn GetWindowThreadProcessId(Handle, *u32) callconv(.winapi) u32;
extern "user32" fn AllowSetForegroundWindow(u32) callconv(.winapi) i32;
extern "user32" fn RegisterWindowMessageW([*:0]const u16) callconv(.winapi) u32;

const wide = std.unicode.utf8ToUtf16LeStringLiteral;
const class_name = wide("SchuhCursorNative");
var overlay: Handle = null;
var icon: Handle = null;
var taskbar_created: u32 = 0;

fn updateMotion() void {
    var animations: i32 = 1;
    if (SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animations, 0) != 0)
        app.setReducedMotion(animations == 0);
}

fn showExisting(open_settings: bool) void {
    // A second launch can race the first between mutex and HWND creation.
    for (0..50) |_| {
        if (FindWindowW(class_name, null)) |existing| {
            if (open_settings) {
                var pid: u32 = 0;
                _ = GetWindowThreadProcessId(existing, &pid);
                if (pid != 0) _ = AllowSetForegroundWindow(pid);
                _ = PostMessageW(existing, WM_SETTINGS, 0, 0);
            } else {
                _ = PostMessageW(existing, WM_TRAY, ID_TRAY, WM_LBUTTONUP);
            }
            return;
        }
        Sleep(20);
    }
}

fn rawInput(message: Message) void {
    var raw: RawInput = undefined;
    var size: u32 = @sizeOf(RawInput);
    const input_handle: Handle = @ptrFromInt(@as(usize, @bitCast(message.lparam)));
    const bytes = GetRawInputData(input_handle, RID_INPUT, &raw, &size, @sizeOf(RawHeader));
    if (bytes == std.math.maxInt(u32) or bytes < @sizeOf(RawHeader)) return;
    const point = app.Point{ .x = message.point.x, .y = message.point.y };
    // MSG.time wraps every 49 days. Keep the event spacing on the same clock as frame().
    const now = GetTickCount64();
    const age = @as(u32, @truncate(now)) -% message.time;
    const time = now -| age;
    switch (raw.header.kind) {
        0 => {
            if (bytes < @sizeOf(RawHeader) + @sizeOf(RawMouse)) return;
            const mouse = raw.data.mouse;
            if (mouse.button_flags == 0) return;
            if (settings.ownsMouse(point.x, point.y)) {
                // A drag started over the desktop may end inside the panel.
                if (mouse.button_flags & 0x02 != 0) app.input(.left_up, point, 0, time);
                return;
            }
            if (mouse.button_flags & 0x01 != 0) app.input(.left_down, point, 0, time);
            if (mouse.button_flags & 0x02 != 0) app.input(.left_up, point, 0, time);
            if (mouse.button_flags & 0x04 != 0) app.input(.right_down, point, 0, time);
            if (mouse.button_flags & 0x10 != 0) app.input(.middle_down, point, 0, time);
            if (mouse.button_flags & 0x400 != 0) app.input(.scroll, point, mouse.button_data, time);
            if (mouse.button_flags & 0x800 != 0) app.input(.horizontal_scroll, point, mouse.button_data, time);
        },
        1 => {
            if (bytes < @sizeOf(RawHeader) + @sizeOf(RawKeyboard) or settings.ownsKeyboard()) return;
            const keyboard = raw.data.keyboard;
            if (keyboard.flags & 1 != 0 or keyboard.virtual_key == 0xff) return;
            if (keyboard.virtual_key >= 0xad and keyboard.virtual_key <= 0xb3) return;
            var scan = keyboard.make_code;
            var extended = keyboard.flags & 6 != 0;
            if (scan == 0) {
                // Some devices report only a virtual key. Use the layout of
                // the foreground app to find its physical position.
                var pid: u32 = 0;
                const thread = GetWindowThreadProcessId(GetForegroundWindow(), &pid);
                const mapped = MapVirtualKeyExW(keyboard.virtual_key, 4, GetKeyboardLayout(thread));
                if (mapped == 0) return;
                scan = @truncate(mapped & 0xff);
                extended = mapped & 0xff00 != 0;
            }
            app.key(@import("keyboard.zig").windows(scan, extended), point, time);
        },
        else => {},
    }
}

fn appendMenu(menu: Handle, flags: u32, id: usize, label: []const u8) bool {
    var text: [256]u16 = undefined;
    if (label.len >= text.len) return false;
    const len = std.unicode.utf8ToUtf16Le(&text, label) catch return false;
    text[len] = 0;
    return AppendMenuW(menu, flags, id, text[0..len :0].ptr) != 0;
}

fn showTrayMenu(point: Point) void {
    const menu = CreatePopupMenu() orelse return;
    defer _ = DestroyMenu(menu);
    var previous_group: []const u8 = "";
    var group_menu: Handle = menu;
    for (app.menu, 0..) |item, index| {
        if (!std.mem.eql(u8, previous_group, item.group)) {
            previous_group = item.group;
            group_menu = menu;
            if (item.group.len != 0) {
                const submenu = CreatePopupMenu() orelse return;
                if (!appendMenu(menu, MF_POPUP, @intFromPtr(submenu), item.group)) {
                    _ = DestroyMenu(submenu);
                    return;
                }
                group_menu = submenu;
            }
        }
        const flags: u32 = if (app.checked(index) orelse false) MF_CHECKED else 0;
        if (!appendMenu(group_menu, flags, ID_FIRST_COMMAND + index, item.label)) return;
    }
    _ = SetForegroundWindow(overlay);
    const choice = TrackPopupMenu(menu, 0x100 | 0x02, point.x, point.y, 0, overlay, null);
    // The shell needs a queued WM_NULL to dismiss repeated tray popups correctly.
    _ = PostMessageW(overlay, 0, 0, 0);
    if (choice >= ID_FIRST_COMMAND and choice < ID_FIRST_COMMAND + app.menu.len) {
        const index: usize = @intCast(choice - ID_FIRST_COMMAND);
        if (std.mem.startsWith(u8, app.menu[index].label, "Settings")) {
            settings.requestSettings();
        } else {
            app.command(index);
        }
    }
}

fn windowProc(hwnd: Handle, message: u32, wparam: Wparam, lparam: Lparam) callconv(.winapi) Lresult {
    if (taskbar_created != 0 and message == taskbar_created) {
        _ = trayIcon(NIM_ADD);
        return 0;
    }
    switch (message) {
        WM_TRAY => {
            if (lparam == WM_LBUTTONUP) {
                app.command(0);
            } else if (lparam == WM_RBUTTONUP) {
                var point: Point = undefined;
                if (GetCursorPos(&point) != 0) showTrayMenu(point);
            }
            return 0;
        },
        WM_SETTINGS => {
            settings.requestSettings();
            return 0;
        },
        WM_SETTINGCHANGE => updateMotion(),
        WM_DESTROY => PostQuitMessage(0),
        else => {},
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

const overlay_style = WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST;

fn createWindow() !Handle {
    const instance = GetModuleHandleW(null);
    icon = LoadIconW(instance, 1) orelse LoadIconW(null, IDI_APPLICATION);
    if (RegisterClassW(&.{
        .style = 0,
        .wnd_proc = windowProc,
        .cls_extra = 0,
        .wnd_extra = 0,
        .instance = instance,
        .icon = icon,
        .cursor = null,
        .background = null,
        .menu_name = null,
        .class_name = class_name.ptr,
    }) == 0) return error.WindowClass;
    const hwnd = CreateWindowExW(overlay_style, class_name.ptr, wide("Schuh Cursor"), WS_POPUP, 0, 0, 1, 1, null, null, instance, null) orelse return error.WindowCreateFailed;
    errdefer _ = DestroyWindow(hwnd);
    const devices = [_]RawInputDevice{
        .{ .usage_page = 1, .usage = 2, .flags = RIDEV_INPUTSINK, .target = hwnd },
        .{ .usage_page = 1, .usage = 6, .flags = RIDEV_INPUTSINK, .target = hwnd },
    };
    if (RegisterRawInputDevices(&devices, devices.len, @sizeOf(RawInputDevice)) == 0) return error.InputRegistrationFailed;
    return hwnd;
}

fn trayIcon(operation: u32) bool {
    var data = std.mem.zeroes(NotifyIconData);
    data.size = @sizeOf(NotifyIconData);
    data.window = overlay;
    data.id = ID_TRAY;
    data.flags = NIF_MESSAGE | NIF_TIP | NIF_ICON;
    data.callback = WM_TRAY;
    data.icon = icon;
    const title = wide("Schuh Cursor");
    @memcpy(data.tip[0..title.len], title);
    return Shell_NotifyIconW(operation, &data) != 0;
}

// Cache the selected DIB for animation. Resizing the yarn region may grow it,
// but the layered window receives only the current frame's rectangle.
const Surface = struct {
    window: Handle,
    dc: Hdc,
    bitmap: Hbitmap = null,
    previous: Handle = null,
    pixels: [*]u32 = undefined,
    stride: usize = 0,
    rows: usize = 0,
    shown: bool = false,
    next_raise: u64 = 0,

    fn releaseBitmap(self: *Surface) void {
        if (self.bitmap != null) {
            _ = SelectObject(self.dc, self.previous);
            _ = DeleteObject(self.bitmap);
            self.bitmap = null;
            self.stride = 0;
            self.rows = 0;
        }
    }

    fn deinit(self: *Surface) void {
        self.releaseBitmap();
        _ = DeleteDC(self.dc);
    }

    pub fn acquire(self: *Surface, width: usize, height: usize) !app.Buffer {
        const fits = self.stride >= width and self.rows >= height;
        if (!fits or self.stride * self.rows / 4 > @max(width * height, 128 * 128)) {
            self.resizeBitmap(width, height) catch |err| if (!fits) return err;
        }
        return .{ .pixels = self.pixels[0 .. self.stride * height], .stride = self.stride };
    }

    fn resizeBitmap(self: *Surface, width: usize, height: usize) !void {
        var info = std.mem.zeroes(BitmapInfo);
        const stride = std.mem.alignForward(usize, width, if (width <= 256) 32 else 64);
        const rows = std.mem.alignForward(usize, height, if (height <= 256) 32 else 64);
        info.header.size = @sizeOf(BitmapInfoHeader);
        info.header.width = @intCast(stride);
        info.header.height = -@as(i32, @intCast(rows));
        info.header.planes = 1;
        info.header.bit_count = 32;
        var bits: ?*anyopaque = null;
        const bitmap = CreateDIBSection(self.dc, &info, 0, &bits, null, 0) orelse return error.BitmapCreateFailed;
        errdefer _ = DeleteObject(bitmap);
        const previous = SelectObject(self.dc, bitmap) orelse return error.BitmapSelectFailed;
        if (self.bitmap == null) {
            self.previous = previous;
        } else {
            _ = DeleteObject(self.bitmap);
        }
        self.bitmap = bitmap;
        self.pixels = @ptrCast(@alignCast(bits.?));
        self.stride = stride;
        self.rows = rows;
    }

    fn hide(self: *Surface) void {
        if (self.shown) _ = ShowWindow(self.window, SW_HIDE);
        self.shown = false;
        self.releaseBitmap();
    }

    fn draw(self: *Surface, frame: app.Bounds, now: u64) !void {
        if (frame.width <= 0 or frame.height <= 0) return self.hide();
        const size = Point{ .x = frame.width, .y = frame.height };
        const origin = Point{ .x = frame.x, .y = frame.y };
        const blend = Blend{ .op = AC_SRC_OVER, .flags = 0, .alpha = 255, .format = AC_SRC_ALPHA };
        if (UpdateLayeredWindow(self.window, null, &origin, &size, self.dc, &.{ .x = 0, .y = 0 }, 0, &blend, ULW_ALPHA) == 0) return error.LayeredUpdateFailed;
        if (!self.shown) _ = ShowWindow(self.window, SW_SHOWNOACTIVATE);
        self.raise(now);
        self.shown = true;
    }

    fn raise(self: *Surface, now: u64) void {
        if (!self.shown or now >= self.next_raise) {
            const no_size_move_activate = 0x0001 | 0x0002 | 0x0010;
            _ = SetWindowPos(self.window, HWND_TOPMOST, 0, 0, 0, 0, no_size_move_activate);
            self.next_raise = now + 500;
        }
    }
};

// A distant ball can be on a different monitor. Keep its own small,
// click-through bitmap until it comes close to the cat again.
const YarnLayer = struct {
    surface: ?Surface = null,
    used: bool = false,
    last: Ball = undefined,
    area: app.Bounds = undefined,
    desktop: app.Bounds = undefined,

    fn create() !Surface {
        const window = CreateWindowExW(overlay_style, wide("STATIC"), wide(""), WS_POPUP, 0, 0, 1, 1, null, null, GetModuleHandleW(null), null) orelse return error.WindowCreateFailed;
        errdefer _ = DestroyWindow(window);
        return .{ .window = window, .dc = CreateCompatibleDC(null) orelse return error.DcCreateFailed };
    }

    fn deinit(self: *YarnLayer) void {
        if (self.surface) |*surface| {
            surface.deinit();
            _ = DestroyWindow(surface.window);
            self.surface = null;
        }
    }

    fn unchanged(self: *const YarnLayer, ball: *const Ball) bool {
        const prev = &self.last;
        if (prev.x != ball.x or prev.y != ball.y or prev.z != ball.z or prev.r != ball.r or
            !std.meta.eql(prev.m, ball.m) or prev.tail_len != ball.tail_len) return false;
        for (prev.tail[0..prev.tail_len], ball.tail[0..ball.tail_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }

    pub fn draw(self: *YarnLayer, yarn: *const Yarn, area: app.Bounds, desktop: app.Bounds, now: u64) bool {
        if (self.surface == null) self.surface = create() catch return false;
        const surface = &self.surface.?;
        if (surface.shown and std.meta.eql(area, self.area) and std.meta.eql(desktop, self.desktop) and self.unchanged(&yarn.ball)) {
            surface.raise(now);
        } else {
            const height: usize = @intCast(area.height);
            const bitmap = surface.acquire(@intCast(area.width), height) catch return false;
            @memset(bitmap.pixels, 0);
            yarn.draw(bitmap.pixels, bitmap.stride, height, @floatFromInt(area.x), @floatFromInt(area.y));
            var screen = area;
            screen.x += desktop.x;
            screen.y += desktop.y;
            surface.draw(screen, now) catch return false;
            self.area = area;
            self.desktop = desktop;
            self.last = yarn.ball;
        }
        self.used = true;
        return true;
    }

    fn endFrame(self: *YarnLayer) void {
        if (!self.used) {
            if (self.surface) |*surface| surface.hide();
        }
        self.used = false;
    }
};

const AudioOutput = struct {
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    finished: std.atomic.Value(bool) = .init(false),
    quiet_since: ?u64 = null,
    clock: u64 = 0,
    retry_at: u64 = 0,

    fn deinit(self: *AudioOutput) void {
        self.stop.store(true, .release);
        if (self.thread) |thread| thread.join();
    }

    fn update(self: *AudioOutput, now: u64) void {
        const quiet = audio.muted();
        if (self.thread) |thread| {
            self.clock = now;
            if (!self.finished.load(.acquire)) {
                // Allow queued samples to finish. A quick toggle or a slider
                // passing through zero keeps the current output device.
                if (!quiet) {
                    self.quiet_since = null;
                } else if (self.quiet_since) |since| {
                    if (now -| since >= 250) self.stop.store(true, .release);
                } else self.quiet_since = now;
                return;
            }
            // Never wait on a driver from the animation loop. Join only
            // after cleanup has completed and the mixer is ours again.
            thread.join();
            self.thread = null;
            if (!self.stop.load(.acquire)) self.retry_at = now + 500;
        }
        // Include the final silent interval even if a modal tray menu
        // delayed the update that turns sound back on.
        if (self.clock != 0) {
            const blocks = (now -| self.clock) / 10;
            if (blocks != 0) {
                audio.advanceMuted(blocks);
                self.clock += blocks * 10;
            }
        }
        if (quiet) {
            if (self.clock == 0) self.clock = now;
            return;
        }
        self.clock = 0;
        if (now < self.retry_at) return;
        self.quiet_since = null;
        self.stop.store(false, .release);
        self.finished.store(false, .release);
        // Windows grows the stack on demand. Initially commit only enough
        // for the fixed PCM buffers, mixer scratch space and driver calls.
        self.thread = std.Thread.spawn(.{ .stack_size = 64 * 1024 }, audioLoop, .{self}) catch {
            self.retry_at = now + 500;
            return;
        };
    }
};

fn audioLoop(worker: *AudioOutput) void {
    defer worker.finished.store(true, .release);
    const ready = CreateEventW(null, 0, 0, null) orelse return;
    defer _ = CloseHandle(ready);
    // Ask Windows to schedule only this thread for time-sensitive audio.
    var task_index: u32 = 0;
    const task = AvSetMmThreadCharacteristicsW(wide("Audio"), &task_index);
    defer if (task != null) {
        _ = AvRevertMmThreadCharacteristics(task);
    };
    while (!worker.stop.load(.acquire)) {
        playAudio(ready, worker);
        // Keep the buddy available if the output device disappears.
        for (0..10) |_| {
            if (worker.stop.load(.acquire)) return;
            Sleep(50);
        }
    }
}

fn playAudio(ready: Handle, worker: *AudioOutput) void {
    const sample_rate = 44100;
    const format = WaveFormat{
        .format_tag = WAVE_FORMAT_PCM,
        .channels = 1,
        .samples_per_sec = sample_rate,
        .avg_bytes_per_sec = sample_rate * @sizeOf(i16),
        .block_align = 2,
        .bits_per_sample = 16,
        .size = 0,
    };
    var output: WaveOut = null;
    const callback_event = 0x50000;
    if (waveOutOpen(&output, WAVE_MAPPER, &format, @intFromPtr(ready), 0, callback_event) != 0) return;
    defer _ = waveOutClose(output);
    // WinMM can retain several headers before returning a batch. Prime
    // 80 ms before starting, then feed the mixer in 10 ms increments.
    var samples: [8][sample_rate / 100]i16 = undefined;
    var headers = std.mem.zeroes([samples.len]WaveHeader);
    var prepared: usize = 0;
    defer {
        _ = waveOutReset(output);
        for (headers[0..prepared]) |*header| _ = waveOutUnprepareHeader(output, header, @sizeOf(WaveHeader));
    }
    const paused = waveOutPause(output) == 0;
    for (&headers, &samples) |*header, *buffer| {
        header.data = @ptrCast(buffer);
        header.buffer_length = @sizeOf(@TypeOf(buffer.*));
        if (waveOutPrepareHeader(output, header, @sizeOf(WaveHeader)) != 0) return;
        prepared += 1;
        if (!audio.mixWhileRunning(buffer, &worker.stop)) return;
        if (waveOutWrite(output, header, @sizeOf(WaveHeader)) != 0) return;
    }
    if (paused and waveOutRestart(output) != 0) return;
    var next: usize = 0;
    var last_refill = GetTickCount64();
    while (!worker.stop.load(.acquire)) {
        // Events may be coalesced or late. Always check completed headers
        // before deciding the device stopped servicing the queue.
        const wait = WaitForSingleObject(ready, 15);
        if (wait != 0 and wait != 258) return; // WAIT_OBJECT_0 or WAIT_TIMEOUT
        const now = GetTickCount64();
        for (0..headers.len) |_| {
            const header = &headers[next];
            const flags: *volatile u32 = &header.flags;
            if (flags.* & WHDR_DONE == 0) break;
            if (!audio.mixWhileRunning(&samples[next], &worker.stop)) return;
            if (waveOutWrite(output, header, @sizeOf(WaveHeader)) != 0) return;
            next = (next + 1) % headers.len;
            last_refill = now;
        }
        if (now -| last_refill >= 500) return;
    }
}

pub fn run() !void {
    _ = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const mutex = CreateMutexW(null, 0, wide("Local\\SchuhCursorNativeSingleInstance")) orelse return error.InstanceLockFailed;
    defer _ = CloseHandle(mutex);
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        showExisting(panel.kind == .settings);
        return;
    }

    overlay = try createWindow();
    defer _ = DestroyWindow(overlay);
    try settings.create(icon);
    defer settings.close();
    updateMotion();
    taskbar_created = RegisterWindowMessageW(wide("TaskbarCreated"));
    if (!trayIcon(NIM_ADD)) return error.TrayUnavailable;
    defer _ = trayIcon(NIM_DELETE);

    var surface = Surface{ .window = overlay, .dc = CreateCompatibleDC(null) orelse return error.DcCreateFailed };
    defer surface.deinit();
    var yarn_layer = YarnLayer{};
    defer yarn_layer.deinit();
    var volume_monitor = VolumeMonitor.init();
    defer volume_monitor.deinit();
    var playback: AudioOutput = .{};
    defer playback.deinit();
    playback.update(GetTickCount64());

    var point: Point = .{ .x = 0, .y = 0 };
    while (!app.quitting and !panel.restart_requested) {
        // A finite batch also lets the animation advance with high polling-rate mice.
        var message: Message = undefined;
        for (0..512) |_| {
            if (PeekMessageW(&message, null, 0, 0, 1) == 0) break;
            if (message.message == 0x12) return;
            if (message.message == WM_INPUT and message.hwnd == overlay) {
                rawInput(message);
                _ = DefWindowProcW(overlay, WM_INPUT, message.wparam, message.lparam);
            } else {
                if (message.message == 0x100 and settings.ownsKeyboard()) _ = TranslateMessage(&message);
                _ = DispatchMessageW(&message);
            }
            if (app.quitting or panel.restart_requested) return;
        }
        _ = GetCursorPos(&point);
        const mouse = app.Point{ .x = point.x, .y = point.y };
        const bounds = app.Bounds{
            .x = GetSystemMetrics(SM_XVIRTUALSCREEN),
            .y = GetSystemMetrics(SM_YVIRTUALSCREEN),
            .width = GetSystemMetrics(SM_CXVIRTUALSCREEN),
            .height = GetSystemMetrics(SM_CYVIRTUALSCREEN),
        };
        const now = GetTickCount64();
        volume_monitor.update(mouse, now);
        settings.tick(now);
        const area = try app.frameInto(now, bounds, mouse, &surface, &yarn_layer);
        playback.update(now);
        try surface.draw(area, now);
        yarn_layer.endFrame();
        Sleep(16);
    }
}
