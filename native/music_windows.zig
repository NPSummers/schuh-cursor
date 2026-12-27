//! Windows.Media.Control exposes playback state for players that
//! register with the shell. For other selected apps, use the per-process output
//! meter supplied by Core Audio. Neither path reads audio samples or track names.
//! All COM objects live on the music worker, including their final release.
const std = @import("std");
const matches = @import("music.zig").matches;
const Guid = std.os.windows.GUID;
const Handle = ?*anyopaque;
const HResult = i32;
const Omitted = *const anyopaque;

extern "api-ms-win-core-winrt-l1-1-0" fn RoInitialize(u32) callconv(.winapi) HResult;
extern "api-ms-win-core-winrt-l1-1-0" fn RoUninitialize() callconv(.winapi) void;
extern "api-ms-win-core-winrt-l1-1-0" fn RoGetActivationFactory(Handle, *const Guid, *?*Factory) callconv(.winapi) HResult;
extern "api-ms-win-core-winrt-string-l1-1-0" fn WindowsCreateString([*]const u16, u32, *Handle) callconv(.winapi) HResult;
extern "api-ms-win-core-winrt-string-l1-1-0" fn WindowsDeleteString(Handle) callconv(.winapi) HResult;
extern "api-ms-win-core-winrt-string-l1-1-0" fn WindowsGetStringRawBuffer(Handle, *u32) callconv(.winapi) [*]const u16;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn OpenProcess(u32, i32, u32) callconv(.winapi) Handle;
extern "kernel32" fn QueryFullProcessImageNameW(Handle, u32, [*]u16, *u32) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(Handle) callconv(.winapi) i32;
extern "ole32" fn CoCreateInstance(*const Guid, Handle, u32, *const Guid, *?*AudioDevices) callconv(.winapi) HResult;

// All interfaces have the same IUnknown prefix. Only declare vtable entries
// through the last call used, including the IInspectable prefix for WinRT.
const Unknown = extern struct {
    query: *const fn (*anyopaque, *const Guid, *Handle) callconv(.winapi) HResult,
    add_ref: Omitted,
    release: *const fn (*anyopaque) callconv(.winapi) u32,
};
const Inspectable = extern struct { unknown: Unknown, info: [3]Omitted };

fn Interface(comptime Vtable: type) type {
    return extern struct {
        vt: *const Vtable,

        fn release(self: *@This()) void {
            const unknown: *const Unknown = @ptrCast(self.vt);
            _ = unknown.release(self);
        }
        fn query(self: *@This(), comptime T: type, comptime iid: Guid) ?*T {
            const unknown: *const Unknown = @ptrCast(self.vt);
            var result: Handle = null;
            if (unknown.query(self, &iid, &result) < 0) return null;
            return @ptrCast(@alignCast(result));
        }
    };
}

const Factory = Interface(extern struct {
    base: Inspectable,
    request: *const fn (*anyopaque, *?*Request) callconv(.winapi) HResult,
});
const Request = Interface(extern struct {
    base: Inspectable,
    completed: [2]Omitted,
    results: *const fn (*anyopaque, *?*Manager) callconv(.winapi) HResult,
});
const AsyncInfo = Interface(extern struct {
    base: Inspectable,
    id: Omitted,
    status: *const fn (*anyopaque, *i32) callconv(.winapi) HResult,
});
const Manager = Interface(extern struct {
    base: Inspectable,
    current_session: Omitted,
    sessions: *const fn (*anyopaque, *?*Sessions) callconv(.winapi) HResult,
});
const Sessions = Interface(extern struct {
    base: Inspectable,
    at: *const fn (*anyopaque, u32, *?*Session) callconv(.winapi) HResult,
    size: *const fn (*anyopaque, *u32) callconv(.winapi) HResult,
});
const Session = Interface(extern struct {
    base: Inspectable,
    app_id: *const fn (*anyopaque, *Handle) callconv(.winapi) HResult,
    properties_and_timeline: [2]Omitted,
    playback: *const fn (*anyopaque, *?*Playback) callconv(.winapi) HResult,
});
const Playback = Interface(extern struct {
    base: Inspectable,
    controls: Omitted,
    status: *const fn (*anyopaque, *i32) callconv(.winapi) HResult,
});

const AudioDevices = Interface(extern struct {
    base: Unknown,
    endpoints: *const fn (*anyopaque, u32, u32, *?*Endpoints) callconv(.winapi) HResult,
});
const Endpoints = Interface(extern struct {
    base: Unknown,
    count: *const fn (*anyopaque, *u32) callconv(.winapi) HResult,
    item: *const fn (*anyopaque, u32, *?*Device) callconv(.winapi) HResult,
});
const Device = Interface(extern struct {
    base: Unknown,
    activate: *const fn (*anyopaque, *const Guid, u32, Handle, *?*AudioManager) callconv(.winapi) HResult,
});
const AudioManager = Interface(extern struct {
    base: Unknown,
    control_and_volume: [2]Omitted,
    enumerate: *const fn (*anyopaque, *?*AudioSessions) callconv(.winapi) HResult,
});
const AudioSessions = Interface(extern struct {
    base: Unknown,
    count: *const fn (*anyopaque, *i32) callconv(.winapi) HResult,
    at: *const fn (*anyopaque, i32, *?*AudioControl) callconv(.winapi) HResult,
});
const AudioControl = Interface(extern struct {
    base: Unknown,
    state: *const fn (*anyopaque, *i32) callconv(.winapi) HResult,
});
const AudioControl2 = Interface(extern struct {
    base: Unknown,
    control_and_ids: [11]Omitted,
    process_id: *const fn (*anyopaque, *u32) callconv(.winapi) HResult,
});
const Meter = Interface(extern struct {
    base: Unknown,
    peak: *const fn (*anyopaque, *f32) callconv(.winapi) HResult,
});

fn requestManager() ?*Request {
    const class = std.unicode.utf8ToUtf16LeStringLiteral("Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager");
    const statics = comptime Guid.parse("{2050C4EE-11A0-57DE-AED7-C97C70338245}");
    var name: Handle = null;
    if (WindowsCreateString(class, class.len, &name) < 0) return null;
    defer _ = WindowsDeleteString(name);
    var factory: ?*Factory = null;
    if (RoGetActivationFactory(name, &statics, &factory) < 0) return null;
    const f = factory orelse return null;
    defer f.release();
    var request: ?*Request = null;
    if (f.vt.request(f, &request) < 0) return null;
    return request;
}

// A paused player can still own an active Windows audio stream. Prefer the
// reported transport state on a per-app basis without suppressing other apps.
const Selection = struct {
    names: []const []const u8,
    answered: std.StaticBitSet(64) = .initEmpty(),

    fn record(self: *Selection, id: []const u8, status: i32) bool {
        const playing = 4; // GlobalSystemMediaTransportControlsSessionPlaybackStatus
        for (self.names, 0..) |_, i| {
            if (!matches(self.names[i..][0..1], id)) continue;
            if (status == playing) return true;
            if (i < self.answered.capacity()) self.answered.set(i);
        }
        return false;
    }
    fn fallback(self: *const Selection, id: []const u8) bool {
        for (self.names, 0..) |_, i| {
            if (i < self.answered.capacity() and self.answered.isSet(i)) continue;
            if (matches(self.names[i..][0..1], id)) return true;
        }
        return false;
    }
};

fn mediaPlaying(manager: *Manager, selected: *Selection) ?bool {
    var list: ?*Sessions = null;
    if (manager.vt.sessions(manager, &list) < 0) return null;
    const sessions = list orelse return null;
    defer sessions.release();
    var count: u32 = 0;
    if (sessions.vt.size(sessions, &count) < 0) return null;
    for (0..count) |i| {
        var item: ?*Session = null;
        if (sessions.vt.at(sessions, @intCast(i), &item) < 0) continue;
        const session = item orelse continue;
        defer session.release();
        var id: Handle = null;
        if (session.vt.app_id(session, &id) < 0) continue;
        defer _ = WindowsDeleteString(id);
        var len: u32 = 0;
        const value = WindowsGetStringRawBuffer(id, &len);
        if (len == 0 or len > 1024) continue;
        var buffer: [1024 * 3]u8 = undefined;
        const n = std.unicode.utf16LeToUtf8(&buffer, value[0..len]) catch continue;
        if (!matches(selected.names, buffer[0..n])) continue;
        var info: ?*Playback = null;
        if (session.vt.playback(session, &info) < 0) continue;
        const playback = info orelse continue;
        defer playback.release();
        var status: i32 = 0;
        if (playback.vt.status(playback, &status) >= 0 and selected.record(buffer[0..n], status)) return true;
    }
    return false;
}

fn selectedProcess(selected: *const Selection, control: *AudioControl) bool {
    const extended = control.query(AudioControl2, Guid.parse("{BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D}")) orelse return false;
    defer extended.release();
    var pid: u32 = 0;
    if (extended.vt.process_id(extended, &pid) < 0 or pid == 0 or pid == GetCurrentProcessId()) return false;
    const process = OpenProcess(0x1000, 0, pid) orelse return false; // PROCESS_QUERY_LIMITED_INFORMATION
    defer _ = CloseHandle(process);
    var path: [1024]u16 = undefined;
    var len: u32 = path.len;
    if (QueryFullProcessImageNameW(process, 0, &path, &len) == 0) return false;
    const start = if (std.mem.findScalarLast(u16, path[0..len], '\\')) |pos| pos + 1 else 0;
    var buffer: [path.len * 3]u8 = undefined;
    const n = std.unicode.utf16LeToUtf8(&buffer, path[start..len]) catch return false;
    return selected.fallback(buffer[0..n]);
}

fn devicePlaying(output: *Device, selected: *const Selection) bool {
    const manager_iid = comptime Guid.parse("{77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F}");
    var activated: ?*AudioManager = null;
    if (output.vt.activate(output, &manager_iid, 23, null, &activated) < 0) return false;
    const manager = activated orelse return false;
    defer manager.release();
    var list: ?*AudioSessions = null;
    if (manager.vt.enumerate(manager, &list) < 0) return false;
    const sessions = list orelse return false;
    defer sessions.release();
    var count: i32 = 0;
    if (sessions.vt.count(sessions, &count) < 0 or count <= 0) return false;
    for (0..@intCast(count)) |i| {
        var item: ?*AudioControl = null;
        if (sessions.vt.at(sessions, @intCast(i), &item) < 0) continue;
        const control = item orelse continue;
        defer control.release();
        var state: i32 = 0;
        if (control.vt.state(control, &state) < 0 or state != 1 or !selectedProcess(selected, control)) continue;
        const meter = control.query(Meter, Guid.parse("{C02216F6-8C67-4B5B-9D00-D008E73E0064}")) orelse continue;
        defer meter.release();
        var peak: f32 = 0;
        if (meter.vt.peak(meter, &peak) >= 0 and peak > 0.00001) return true;
    }
    return false;
}

pub const Monitor = struct {
    initialized: bool = false,
    request: ?*Request = null,
    manager: ?*Manager = null,
    retry_at: u64 = 0,
    devices: ?*AudioDevices = null,

    pub fn deinit(self: *Monitor) void {
        if (self.request) |request| request.release();
        if (self.manager) |manager| manager.release();
        if (self.devices) |devices| devices.release();
        if (self.initialized) RoUninitialize();
        self.* = .{};
    }

    fn updateManager(self: *Monitor) void {
        const now = GetTickCount64();
        if (self.manager != null) return;
        if (self.request == null) {
            if (now < self.retry_at) return;
            // Older Windows installations may lack the global transport API.
            self.retry_at = now + 30_000;
            self.request = requestManager();
        }
        const request = self.request orelse return;
        const async_iid = comptime Guid.parse("{00000036-0000-0000-C000-000000000046}");
        var status: i32 = -1;
        if (request.query(AsyncInfo, async_iid)) |info| {
            defer info.release();
            if (info.vt.status(info, &status) >= 0 and status == 0 and now < self.retry_at) return;
        }
        defer request.release();
        self.request = null;
        if (status == 1 and request.vt.results(request, &self.manager) >= 0) self.retry_at = 0;
    }

    fn audioPlaying(self: *Monitor, selected: *const Selection) bool {
        if (self.devices == null) {
            const clsid = comptime Guid.parse("{BCDE0395-E52F-467C-8E3D-C4579291692E}");
            const iid = comptime Guid.parse("{A95664D2-9614-4F35-A746-DE8DB63617E6}");
            if (CoCreateInstance(&clsid, null, 1, &iid, &self.devices) < 0) return false;
        }
        const devices = self.devices orelse return false;
        var outputs: ?*Endpoints = null;
        // eRender, DEVICE_STATE_ACTIVE. A player may use a different device
        // than the default speakers, or switch devices during playback.
        if (devices.vt.endpoints(devices, 0, 1, &outputs) < 0) {
            devices.release();
            self.devices = null;
            return false;
        }
        const endpoints = outputs orelse return false;
        defer endpoints.release();
        var count: u32 = 0;
        if (endpoints.vt.count(endpoints, &count) < 0) return false;
        for (0..count) |i| {
            var device: ?*Device = null;
            if (endpoints.vt.item(endpoints, @intCast(i), &device) < 0) continue;
            const output = device orelse continue;
            defer output.release();
            if (devicePlaying(output, selected)) return true;
        }
        return false;
    }

    pub fn poll(self: *Monitor, names: []const []const u8) bool {
        if (names.len == 0) return false;
        if (!self.initialized) {
            if (RoInitialize(1) < 0) return false; // RO_INIT_MULTITHREADED
            self.initialized = true;
        }
        var selected = Selection{ .names = names };
        self.updateManager();
        if (self.manager) |manager| {
            if (mediaPlaying(manager, &selected)) |playing| {
                if (playing) return true;
                if (selected.answered.count() == names.len) return false;
            } else {
                manager.release();
                self.manager = null;
            }
        }
        return self.audioPlaying(&selected);
    }
};

test "playing sessions win over paused sessions and only unanswered apps use the meter" {
    var selected = Selection{ .names = &.{ "Spotify", "VLC" } };
    try std.testing.expect(!selected.record("DifferentApp", 4));
    try std.testing.expect(!selected.record("Spotify", 5));
    try std.testing.expect(!selected.fallback("Spotify"));
    try std.testing.expect(selected.fallback("VLC"));
    try std.testing.expect(selected.record("Spotify", 4));
    try std.testing.expect(!selected.record("VLC", 3));
    try std.testing.expect(!selected.fallback("VLC"));
}
