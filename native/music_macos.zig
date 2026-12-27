//! macOS player status. CoreAudio's process list reports output activity
//! independently of input, without opening an audio stream or recording data.
const std = @import("std");
const matches = @import("music.zig").matches;

const Id = ?*anyopaque;
const Address = extern struct {
    selector: u32,
    scope: u32 = std.mem.readInt(u32, "glob", .big),
    element: u32 = 0,
};
extern fn AudioObjectGetPropertyData(u32, *const Address, u32, Id, *u32, *anyopaque) i32;
extern fn CFRelease(Id) void;
extern fn CFStringCreateWithCString(Id, [*:0]const u8, u32) Id;
extern fn CFStringGetCString(Id, [*]u8, isize, u32) u8;
extern fn CFGetTypeID(Id) usize;
extern fn CFStringGetTypeID() usize;
extern fn CFDictionaryGetValue(Id, Id) Id;
extern fn CFNotificationCenterGetDistributedCenter() Id;
extern fn CFNotificationCenterAddObserver(Id, Id, *const @TypeOf(playerChanged), Id, Id, isize) void;
extern fn CFNotificationCenterRemoveObserver(Id, Id, Id, Id) void;
extern fn objc_getClass([*:0]const u8) Id;
extern fn objc_autoreleasePoolPush() Id;
extern fn objc_autoreleasePoolPop(Id) void;
extern fn sel_registerName([*:0]const u8) Id;
extern fn objc_msgSend() void;

const utf8 = 0x08000100;
fn string(value: Id, buffer: []u8) ?[]const u8 {
    if (value == null or CFGetTypeID(value) != CFStringGetTypeID()) return null;
    if (CFStringGetCString(value, buffer.ptr, @intCast(buffer.len), utf8) == 0) return null;
    return std.mem.sliceTo(buffer, 0);
}

fn read(id: u32, comptime selector: *const [4]u8, destination: anytype) ?u32 {
    const property = Address{ .selector = std.mem.readInt(u32, selector, .big) };
    var bytes: u32 = @sizeOf(@TypeOf(destination.*));
    if (AudioObjectGetPropertyData(id, &property, 0, null, &bytes, @ptrCast(destination)) != 0) return null;
    return bytes;
}

// Apple Music and Spotify publish explicit pause/stop notifications, even
// when their output stays open. Older systems without process audio objects
// can use these notifications too, starting with the next player event.
const State = enum(u8) { unknown, playing, paused };
const Status = std.atomic.Value(State);
const Player = struct {
    bundle: [:0]const u8,
    notification: [:0]const u8,
    status: Status = .init(.unknown),

    fn isOpen(player: *const Player) bool {
        const bundle = CFStringCreateWithCString(null, player.bundle.ptr, utf8) orelse return false;
        defer CFRelease(bundle);
        const find: *const fn (Id, Id, Id) callconv(.c) Id = @ptrCast(&objc_msgSend);
        const count: *const fn (Id, Id) callconv(.c) usize = @ptrCast(&objc_msgSend);
        const apps = find(objc_getClass("NSRunningApplication"), sel_registerName("runningApplicationsWithBundleIdentifier:"), bundle);
        return count(apps, sel_registerName("count")) != 0;
    }
};

// Distributed callbacks run on the main thread. Their context must remain
// valid if the worker exits while the main loop has a pending notification.
var players = [_]Player{
    .{ .bundle = "com.apple.Music", .notification = "com.apple.Music.playerInfo" },
    .{ .bundle = "com.spotify.client", .notification = "com.spotify.client.PlaybackStateChanged" },
};

fn parseState(value: []const u8) State {
    if (std.ascii.eqlIgnoreCase(value, "Playing")) return .playing;
    if (std.ascii.eqlIgnoreCase(value, "Paused") or std.ascii.eqlIgnoreCase(value, "Stopped")) return .paused;
    return .unknown;
}

fn playerChanged(_: Id, observer: Id, _: Id, _: Id, info: Id) callconv(.c) void {
    const player: *Player = @ptrCast(@alignCast(observer orelse return));
    if (info == null) return;
    const key = CFStringCreateWithCString(null, "Player State", utf8) orelse return;
    defer CFRelease(key);
    var buffer: [40]u8 = undefined;
    const state = parseState(string(CFDictionaryGetValue(info, key), &buffer) orelse return);
    if (state != .unknown) player.status.store(state, .release);
}

fn processPlaying(id: u32, names: []const []const u8) bool {
    var running: u32 = 0;
    if ((read(id, "piro", &running) orelse 0) != @sizeOf(u32) or running == 0) return false;
    var bundle: Id = null;
    var buffer: [512]u8 = undefined;
    if ((read(id, "pbid", &bundle) orelse 0) == @sizeOf(Id) and bundle != null) {
        defer CFRelease(bundle);
        if (string(bundle, &buffer)) |identity| {
            if (std.ascii.eqlIgnoreCase(identity, "com.schuh.cursor")) return false;
            for (&players) |*player| {
                if (player.status.load(.acquire) == .paused and matches(&.{player.bundle}, identity)) return false;
            }
            if (matches(names, identity)) return true;
        }
    }
    // Support display names which are unrelated to the reverse-DNS ID.
    var pid: i32 = 0;
    if ((read(id, "ppid", &pid) orelse 0) != @sizeOf(i32) or pid <= 0) return false;
    const find: *const fn (Id, Id, i32) callconv(.c) Id = @ptrCast(&objc_msgSend);
    const app = find(objc_getClass("NSRunningApplication"), sel_registerName("runningApplicationWithProcessIdentifier:"), pid) orelse return false;
    const property: *const fn (Id, Id) callconv(.c) Id = @ptrCast(&objc_msgSend);
    return matches(names, string(property(app, sel_registerName("localizedName")), &buffer) orelse return false);
}

pub const Monitor = struct {
    observing: [players.len]bool = @splat(false),

    fn observe(self: *Monitor, index: usize, enabled: bool) void {
        if (enabled == self.observing[index]) return;
        const player = &players[index];
        const center = CFNotificationCenterGetDistributedCenter() orelse return;
        if (enabled) {
            const name = CFStringCreateWithCString(null, player.notification.ptr, utf8) orelse return;
            defer CFRelease(name);
            player.status.store(.unknown, .release);
            const deliver_immediately = 4;
            CFNotificationCenterAddObserver(center, player, playerChanged, name, null, deliver_immediately);
        } else {
            CFNotificationCenterRemoveObserver(center, player, null, null);
            player.status.store(.unknown, .release);
        }
        self.observing[index] = enabled;
    }

    pub fn poll(self: *Monitor, names: []const []const u8) bool {
        const pool = objc_autoreleasePoolPush();
        defer objc_autoreleasePoolPop(pool);
        var playing = false;
        for (&players, 0..) |*player, i| {
            self.observe(i, matches(names, player.bundle));
            if (!self.observing[i]) continue;
            const state = player.status.load(.acquire);
            if (state == .unknown) continue;
            if (!player.isOpen()) {
                player.status.store(.unknown, .release);
            } else if (state == .playing) playing = true;
        }
        if (playing or names.len == 0) return playing;

        // 'prs#' is kAudioHardwarePropertyProcessObjectList (macOS 14.2+).
        // Unsupported selectors just return an error on older systems.
        var processes: [512]u32 = undefined;
        const bytes = read(1, "prs#", &processes) orelse return false;
        if (bytes > @sizeOf(@TypeOf(processes)) or bytes % @sizeOf(u32) != 0) return false;
        for (processes[0 .. bytes / @sizeOf(u32)]) |id| {
            if (processPlaying(id, names)) return true;
        }
        return false;
    }

    pub fn deinit(self: *Monitor) void {
        for (0..players.len) |i| self.observe(i, false);
    }
};

test "explicit macOS media notifications distinguish playback from pause and stop" {
    try std.testing.expectEqual(State.playing, parseState("Playing"));
    try std.testing.expectEqual(State.paused, parseState("paused"));
    try std.testing.expectEqual(State.paused, parseState("Stopped"));
    try std.testing.expectEqual(State.unknown, parseState(""));
}
