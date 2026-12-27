//! The media worker reads a player's explicit MPRIS state first. Programs
//! without a media session can still be detected via their playback streams.
const std = @import("std");
const matches = @import("music.zig").matches;
const capacity = @import("preferences.zig").max_music_apps;
const Handle = *anyopaque;
const Data = ?*anyopaque;
const Document = [*:0]const u8;

extern fn g_get_monotonic_time() i64;
extern fn g_bus_get_sync(c_int, Data, Data) ?Handle;
extern fn g_dbus_connection_is_closed(Handle) c_int;
extern fn g_dbus_connection_call_sync(Handle, Document, Document, Document, Document, Data, Document, c_uint, c_int, Data, Data) ?Handle;
extern fn g_object_unref(Handle) void;
extern fn g_free(Handle) void;
extern fn g_variant_new(Document, ...) Handle;
extern fn g_variant_get_child_value(Handle, usize) Handle;
extern fn g_variant_get_strv(Handle, *usize) [*]Document;
extern fn g_variant_get_string(Handle, ?*usize) Document;
extern fn g_variant_get_variant(Handle) Handle;
extern fn g_variant_is_of_type(Handle, Document) c_int;
extern fn g_variant_unref(Handle) void;

const Fallback = struct {
    names: [capacity][]const u8 = undefined,
    len: usize = 0,

    fn init(names: []const []const u8) Fallback {
        var result = Fallback{ .len = @min(capacity, names.len) };
        @memcpy(result.names[0..result.len], names[0..result.len]);
        return result;
    }

    fn applyStatus(self: *Fallback, player: []const u8, status: []const u8) bool {
        if (std.mem.eql(u8, status, "Playing")) return true;
        if (!std.mem.eql(u8, status, "Paused") and !std.mem.eql(u8, status, "Stopped")) return false;
        // A paused player can leave its audio stream open. Suppress only
        // that program, keeping other players eligible for the fallback.
        var index: usize = 0;
        while (index < self.len) {
            if (matches(self.names[index..][0..1], player)) {
                self.len -= 1;
                self.names[index] = self.names[self.len];
            } else index += 1;
        }
        return false;
    }
};

const no_auto_start = 1;
fn sessionPlaying(bus: Handle, names: []const []const u8, fallback: *Fallback) bool {
    const deadline = g_get_monotonic_time() + 250_000;
    const reply = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames", null, "(as)", no_auto_start, 100, null, null) orelse return false;
    defer g_variant_unref(reply);
    const all = g_variant_get_child_value(reply, 0);
    defer g_variant_unref(all);
    // Borrow the service names in one batch instead of allocating a
    // GVariant per D-Bus connection on every poll.
    var count: usize = 0;
    const services = g_variant_get_strv(all, &count);
    defer g_free(@ptrCast(services));
    for (services[0..count]) |service| {
        const id = std.mem.span(service);
        if (!std.mem.startsWith(u8, id, "org.mpris.MediaPlayer2.") or !matches(names, id)) continue;

        const left = @divTrunc(deadline - g_get_monotonic_time(), 1000);
        if (left <= 0) break;
        // Get just PlaybackStatus. No song metadata or media is requested.
        const params = g_variant_new("(ss)", @as(Document, "org.mpris.MediaPlayer2.Player"), @as(Document, "PlaybackStatus"));
        const result = g_dbus_connection_call_sync(bus, id.ptr, "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties", "Get", params, "(v)", no_auto_start, @intCast(@min(left, 100)), null, null) orelse continue;
        defer g_variant_unref(result);
        const boxed = g_variant_get_child_value(result, 0);
        defer g_variant_unref(boxed);
        const status = g_variant_get_variant(boxed);
        defer g_variant_unref(status);
        if (g_variant_is_of_type(status, "s") != 0 and fallback.applyStatus(id, std.mem.span(g_variant_get_string(status, null)))) return true;
    }
    return false;
}

// Prefix of PulseAudio's pa_sink_input_info through the corked flag.
const Input = extern struct {
    index: u32,
    name: ?Document,
    owner_module: u32,
    client: u32,
    sink: u32,
    sample_spec: extern struct { format: c_int, rate: u32, channels: u8 },
    channel_map: extern struct { channels: u8, map: [32]c_int },
    volume: extern struct { channels: u8, values: [32]u32 },
    buffer_usec: u64,
    sink_usec: u64,
    resample_method: ?Document,
    driver: ?Document,
    mute: c_int,
    proplist: ?Handle,
    corked: c_int,
};

extern fn pa_mainloop_new() ?Handle;
extern fn pa_mainloop_get_api(Handle) Handle;
extern fn pa_mainloop_prepare(Handle, c_int) c_int;
extern fn pa_mainloop_poll(Handle) c_int;
extern fn pa_mainloop_dispatch(Handle) c_int;
extern fn pa_mainloop_free(Handle) void;
extern fn pa_context_new(Handle, Document) ?Handle;
extern fn pa_context_connect(Handle, ?Document, c_int, Data) c_int;
extern fn pa_context_get_state(Handle) c_int;
extern fn pa_context_get_sink_input_info_list(Handle, *const @TypeOf(onInput), Data) ?Handle;
extern fn pa_context_disconnect(Handle) void;
extern fn pa_context_unref(Handle) void;
extern fn pa_operation_get_state(Handle) c_int;
extern fn pa_operation_cancel(Handle) void;
extern fn pa_operation_unref(Handle) void;
extern fn pa_proplist_gets(Handle, Document) ?Document;
extern fn getpid() c_int;

const Query = struct {
    names: []const []const u8,
    found: bool = false,
};

fn onInput(_: Handle, info: ?*const Input, _: c_int, data: Data) callconv(.c) void {
    const input = info orelse return;
    const query: *Query = @ptrCast(@alignCast(data orelse return));
    if (query.found or input.corked != 0) return;
    const props = input.proplist orelse return;
    if (pa_proplist_gets(props, "application.process.id")) |value| {
        const pid = std.fmt.parseInt(c_int, std.mem.span(value), 10) catch 0;
        if (pid == getpid()) return;
    }
    if (pa_proplist_gets(props, "media.role")) |value| {
        const role = std.mem.span(value);
        if (std.mem.eql(u8, role, "event") or std.mem.eql(u8, role, "phone")) return;
    }
    for ([_]Document{ "application.id", "application.process.binary", "application.name" }) |key| {
        const value = pa_proplist_gets(props, key) orelse continue;
        if (matches(query.names, std.mem.span(value))) {
            query.found = true;
            return;
        }
    }
}

// A private main loop keeps playback checks off GTK's audio mixer. The same
// connection works with PipeWire's Pulse server. Never start a server.
const Pulse = struct {
    loop: ?Handle = null,
    context: ?Handle = null,

    fn reset(self: *Pulse) void {
        if (self.context) |context| {
            pa_context_disconnect(context);
            pa_context_unref(context);
        }
        if (self.loop) |loop| pa_mainloop_free(loop);
        self.* = .{};
    }

    fn step(loop: Handle, deadline: i64) bool {
        const remaining = deadline - g_get_monotonic_time();
        return remaining > 0 and pa_mainloop_prepare(loop, @intCast(remaining)) >= 0 and
            pa_mainloop_poll(loop) >= 0 and pa_mainloop_dispatch(loop) >= 0;
    }

    fn query(self: *Pulse, names: []const []const u8) ?bool {
        const deadline = g_get_monotonic_time() + 150_000;
        if (self.loop == null) {
            self.loop = pa_mainloop_new() orelse return null;
            self.context = pa_context_new(pa_mainloop_get_api(self.loop.?), "Schuh Cursor") orelse return null;
            const no_autospawn = 1;
            if (pa_context_connect(self.context.?, null, no_autospawn, null) < 0) return null;
        }
        const context = self.context.?;
        const loop = self.loop.?;
        const ready = 4;
        while (pa_context_get_state(context) < ready) {
            if (!step(loop, deadline)) return null;
        }
        if (pa_context_get_state(context) != ready) return null;
        var result = Query{ .names = names };
        const op = pa_context_get_sink_input_info_list(context, onInput, &result) orelse return null;
        defer pa_operation_unref(op);
        while (pa_operation_get_state(op) == 0) {
            if (!step(loop, deadline)) {
                // Cancel before the stack-backed callback data expires.
                pa_operation_cancel(op);
                return null;
            }
        }
        return if (pa_operation_get_state(op) == 1) result.found else null;
    }
};

pub const Monitor = struct {
    bus: ?Handle = null,
    pulse: Pulse = .{},

    pub fn poll(self: *Monitor, names: []const []const u8) bool {
        if (names.len == 0) return false;
        if (self.bus) |bus| {
            if (g_dbus_connection_is_closed(bus) != 0) {
                g_object_unref(bus);
                self.bus = null;
            }
        }
        const session_bus = 2;
        if (self.bus == null) self.bus = g_bus_get_sync(session_bus, null, null);
        var fallback = Fallback.init(names);
        if (self.bus) |bus| {
            if (sessionPlaying(bus, names, &fallback)) return true;
        }
        if (fallback.len == 0) return false;
        return self.pulse.query(fallback.names[0..fallback.len]) orelse {
            self.pulse.reset();
            return false;
        };
    }

    pub fn deinit(self: *Monitor) void {
        if (self.bus) |bus| g_object_unref(bus);
        self.pulse.reset();
        self.* = .{};
    }
};

test "a paused player only suppresses its own stream, and another instance may still play" {
    var filter = Fallback.init(&.{ "Spotify", "Firefox", "VLC" });
    try std.testing.expect(!filter.applyStatus("org.mpris.MediaPlayer2.firefox.instance_1", "Paused"));
    try std.testing.expect(!matches(filter.names[0..filter.len], "firefox"));
    try std.testing.expect(matches(filter.names[0..filter.len], "spotify"));
    try std.testing.expect(filter.applyStatus("org.mpris.MediaPlayer2.firefox.instance_2", "Playing"));
    try std.testing.expect(!filter.applyStatus("org.mpris.MediaPlayer2.vlc", "Stopped"));
    try std.testing.expectEqual(@as(usize, 1), filter.len);
    try std.testing.expect(!filter.applyStatus("org.mpris.MediaPlayer2.spotify", "Other"));
    try std.testing.expectEqual(@as(usize, 1), filter.len);
}
