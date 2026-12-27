const std = @import("std");
const builtin = @import("builtin");

// Screen pixels per second, shared by the follow controller and Settings.
pub const min_speed: i32 = 100;
pub const max_speed_limit: i32 = 1500;
pub const speed_step: i32 = 50;
pub const default_speed: i32 = 600;

// Both timers are in seconds. The sleep countdown begins on sitting.
pub var sit_delay: i32 = 5;
pub var timeout: i32 = 60;
pub var pounce_chance: i32 = 30;
pub var groom_chance: i32 = 35;
pub var knead_chance: i32 = 40;
pub var outline: f32 = 2.35;
pub var max_speed: i32 = default_speed;
pub var volume: i32 = 100;
pub var muted = false;
pub var intro_seen = false;
// Stable storage order follows the settings panel and sound mixer.
pub var actions: [10]bool = @splat(true);
pub var sounds: [8]bool = @splat(true);
pub var music_enabled = true;
pub const demo_count = std.meta.fields(@import("pose.zig").Clip).len + 1; // All poses plus typing.
pub var demo_clip: usize = 2;
pub const max_music_apps = 16;
pub const music_name_capacity = 64;
pub const MusicApps = struct {
    names: [max_music_apps][music_name_capacity]u8 = @splat(@splat(0)),
    lengths: [max_music_apps]u8 = @splat(0),
    len: usize = 0,

    pub fn name(self: *const MusicApps, index: usize) []const u8 {
        return self.names[index][0..self.lengths[index]];
    }
    pub fn add(self: *MusicApps, raw: []const u8) bool {
        const value = std.mem.trim(u8, raw, " \t");
        if (self.len == max_music_apps or value.len == 0 or value.len > music_name_capacity or !std.unicode.utf8ValidateSlice(value)) return false;
        for (value) |c| if (std.ascii.isControl(c)) return false;
        for (0..self.len) |i| if (std.ascii.eqlIgnoreCase(self.name(i), value)) return false;
        @memcpy(self.names[self.len][0..value.len], value);
        self.lengths[self.len] = @intCast(value.len);
        self.len += 1;
        return true;
    }
    pub fn remove(self: *MusicApps, index: usize) void {
        if (index >= self.len) return;
        self.len -= 1;
        for (index..self.len) |i| {
            self.names[i] = self.names[i + 1];
            self.lengths[i] = self.lengths[i + 1];
        }
        self.names[self.len] = @splat(0);
        self.lengths[self.len] = 0;
    }
};
pub var music_apps = MusicApps{};

const file_name = "schuh-cursor.preferences";
const ConfigBuffer = [512 + max_music_apps * (music_name_capacity + "music_app=\n".len)]u8;
const Storage = struct {
    io: std.Io,
    dir: std.Io.Dir,
    instance: ?std.Io.File = null,
    next_launch_check: u64 = 0,
    previous: ConfigBuffer = undefined,
    previous_len: usize = 0,

    fn remember(self: *Storage, bytes: []const u8) void {
        @memcpy(self.previous[0..bytes.len], bytes);
        self.previous_len = bytes.len;
    }
};
var storage: ?Storage = null;

// Win32 forwards launches with a named mutex and window messages. On Unix
// the per-user advisory lock is released by the kernel on exit, including
// after a crash. A second launch sends just a Show or Settings request.
pub const Launch = enum { show, settings };
pub fn claimInstance(settings: bool) !bool {
    const store = if (storage) |*s| s else return true;
    const handle = try store.dir.createFile(store.io, "schuh-cursor.lock", .{ .read = true, .truncate = false });
    errdefer handle.close(store.io);
    if (try handle.tryLock(store.io, .exclusive)) {
        try handle.setLength(store.io, 0);
        store.instance = handle;
        return true;
    }
    try handle.writePositionalAll(store.io, if (settings) "S" else "B", 0);
    handle.close(store.io);
    return false;
}
pub fn pollLaunch(now_ms: u64) ?Launch {
    const store = if (storage) |*s| s else return null;
    const handle = store.instance orelse return null;
    if (now_ms < store.next_launch_check) return null;
    store.next_launch_check = now_ms +| 150;
    var request: [1]u8 = undefined;
    if ((handle.readPositionalAll(store.io, &request, 0) catch return null) != 1) return null;
    handle.setLength(store.io, 0) catch return null;
    return if (request[0] == 'S') .settings else .show;
}

fn absolute(env: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const path = env.get(key) orelse return null;
    return if (std.fs.path.isAbsolute(path)) path else null;
}

fn configPath(allocator: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    const join = std.fs.path.join;
    switch (builtin.os.tag) {
        .windows => {
            if (absolute(env, "APPDATA") orelse absolute(env, "LOCALAPPDATA")) |dir|
                return join(allocator, &.{ dir, "Schuh Cursor" });
            const profile = absolute(env, "USERPROFILE") orelse return error.MissingConfigDirectory;
            return join(allocator, &.{ profile, "AppData", "Roaming", "Schuh Cursor" });
        },
        .macos => {
            const home = absolute(env, "HOME") orelse return error.MissingConfigDirectory;
            return join(allocator, &.{ home, "Library", "Application Support", "Schuh Cursor" });
        },
        .linux => {
            if (absolute(env, "XDG_CONFIG_HOME")) |dir|
                return join(allocator, &.{ dir, "schuh-cursor" });
            const home = absolute(env, "HOME") orelse return error.MissingConfigDirectory;
            return join(allocator, &.{ home, ".config", "schuh-cursor" });
        },
        else => return error.UnsupportedPlatform,
    }
}

fn parseBool(value: []const u8, fallback: bool) bool {
    if (std.mem.eql(u8, value, "1") or std.mem.eql(u8, value, "true") or std.mem.eql(u8, value, "on")) return true;
    if (std.mem.eql(u8, value, "0") or std.mem.eql(u8, value, "false") or std.mem.eql(u8, value, "off")) return false;
    return fallback;
}

fn decode(data: []const u8) void {
    defaults();
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.findScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t\r");
        if (std.mem.eql(u8, key, "sit_delay")) {
            sit_delay = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 1, 600);
        } else if (std.mem.eql(u8, key, "timeout")) {
            timeout = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 5, 600);
        } else if (std.mem.eql(u8, key, "pounce_chance")) {
            pounce_chance = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 0, 100);
        } else if (std.mem.eql(u8, key, "groom_chance")) {
            groom_chance = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 0, 100);
        } else if (std.mem.eql(u8, key, "knead_chance")) {
            knead_chance = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 0, 100);
        } else if (std.mem.eql(u8, key, "outline")) {
            const width = std.fmt.parseFloat(f32, value) catch continue;
            if (std.math.isFinite(width)) outline = std.math.clamp(width, 0, 4);
        } else if (std.mem.eql(u8, key, "max_speed")) {
            const speed = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, min_speed, max_speed_limit);
            max_speed = min_speed + @divTrunc(speed - min_speed + speed_step / 2, speed_step) * speed_step;
        } else if (std.mem.eql(u8, key, "volume")) {
            volume = std.math.clamp(std.fmt.parseInt(i32, value, 10) catch continue, 0, 100);
        } else if (std.mem.eql(u8, key, "muted")) {
            muted = parseBool(value, muted);
        } else if (std.mem.eql(u8, key, "intro_seen")) {
            intro_seen = parseBool(value, intro_seen);
        } else if (std.mem.eql(u8, key, "music_enabled")) {
            music_enabled = parseBool(value, music_enabled);
        } else if (std.mem.eql(u8, key, "demo_clip")) {
            const index = std.fmt.parseInt(usize, value, 10) catch continue;
            if (index < demo_count) demo_clip = index;
        } else if (std.mem.eql(u8, key, "music_app")) {
            _ = music_apps.add(value);
        } else if (std.mem.startsWith(u8, key, "action")) {
            const index = std.fmt.parseInt(usize, key["action".len..], 10) catch continue;
            if (index < actions.len) actions[index] = parseBool(value, actions[index]);
        } else if (std.mem.startsWith(u8, key, "sound")) {
            const index = std.fmt.parseInt(usize, key["sound".len..], 10) catch continue;
            if (index < sounds.len) sounds[index] = parseBool(value, sounds[index]);
        }
    }
}

fn encode(buffer: []u8) ![]const u8 {
    var writer = std.Io.Writer.fixed(buffer);
    try writer.print("timeout={d}\noutline={d:.3}\nmax_speed={d}\nvolume={d}\nmuted={d}\nintro_seen={d}\n", .{
        timeout, outline, max_speed, volume, @intFromBool(muted), @intFromBool(intro_seen),
    });
    try writer.print("sit_delay={d}\npounce_chance={d}\ngroom_chance={d}\nknead_chance={d}\n", .{ sit_delay, pounce_chance, groom_chance, knead_chance });
    for (actions, 0..) |value, index| try writer.print("action{d}={d}\n", .{ index, @intFromBool(value) });
    for (sounds, 0..) |value, index| try writer.print("sound{d}={d}\n", .{ index, @intFromBool(value) });
    try writer.print("music_enabled={d}\ndemo_clip={d}\n", .{ @intFromBool(music_enabled), demo_clip });
    for (0..music_apps.len) |i| try writer.print("music_app={s}\n", .{music_apps.name(i)});
    return writer.buffered();
}

// On Windows the standard library's path conversions touch several
// hundred KiB of stack, even for the small preferences file. Use a
// short-lived stack and join before returning so startup and settings
// edits do not permanently grow the UI stack. Fall back to synchronous
// inline I/O if a worker cannot be started.
fn fileOperation(comptime operation: anytype, args: anytype) !void {
    if (builtin.os.tag != .windows) return @call(.auto, operation, args);
    const Job = struct {
        params: @TypeOf(args),
        result: anyerror!void = undefined,
        fn run(self: *@This()) void {
            self.result = @call(.auto, operation, self.params);
        }
    };
    var job = Job{ .params = args };
    const thread = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, Job.run, .{&job}) catch
        return @call(.auto, operation, args);
    thread.join();
    return job.result;
}

pub fn init(io: std.Io, env: *const std.process.Environ.Map, allocator: std.mem.Allocator) !void {
    return fileOperation(load, .{ io, env, allocator });
}

fn load(io: std.Io, env: *const std.process.Environ.Map, allocator: std.mem.Allocator) !void {
    const path = try configPath(allocator, env);
    defer allocator.free(path);
    const dir = try std.Io.Dir.cwd().createDirPathOpen(io, path, .{});
    errdefer dir.close(io);

    var data: [8193]u8 = undefined;
    const bytes = dir.readFile(io, file_name, &data) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    if (bytes.len == data.len) return error.PreferencesTooLarge;
    decode(bytes);

    // Compare normalized values so a secondary instance that only opens
    // Settings cannot overwrite changes made by the running app on exit.
    var store = Storage{ .io = io, .dir = dir };
    store.previous_len = (try encode(&store.previous)).len;
    storage = store;
}

fn persist(store: *Storage) !void {
    var buffer: ConfigBuffer = undefined;
    const bytes = try encode(&buffer);
    if (std.mem.eql(u8, store.previous[0..store.previous_len], bytes)) return;

    try fileOperation(write, .{ store, bytes });
    store.remember(bytes);
}

fn write(store: *Storage, bytes: []const u8) !void {
    var replacement = try store.dir.createFileAtomic(store.io, file_name, .{ .replace = true });
    defer replacement.deinit(store.io);
    try replacement.file.writeStreamingAll(store.io, bytes);
    try replacement.file.sync(store.io);
    try replacement.replace(store.io);
}

pub fn save() void {
    const store = if (storage) |*value| value else return;
    persist(store) catch |err| std.log.warn("Could not save Schuh Cursor settings ({s})", .{@errorName(err)});
}

pub fn deinit() void {
    if (storage) |store| {
        save();
        if (store.instance) |handle| handle.close(store.io);
        store.dir.close(store.io);
        storage = null;
    }
}

pub fn reset() void {
    defaults();
    save();
}

fn defaults() void {
    sit_delay = 5;
    timeout = 60;
    pounce_chance = 30;
    groom_chance = 35;
    knead_chance = 40;
    outline = 2.35;
    max_speed = default_speed;
    volume = 100;
    muted = false;
    intro_seen = false;
    @memset(&actions, true);
    @memset(&sounds, true);
    music_enabled = true;
    music_apps = .{};
    demo_clip = 2;
}

test "seated actions and timers have defaults for older profiles and enforce limits" {
    defer reset();
    decode("timeout=45\ndemo_clip=15\n");
    try std.testing.expectEqual(45, timeout);
    try std.testing.expectEqual(15, demo_clip);
    try std.testing.expectEqual(5, sit_delay);
    try std.testing.expectEqual(30, pounce_chance);
    try std.testing.expectEqual(35, groom_chance);
    try std.testing.expectEqual(40, knead_chance);
    decode("sit_delay=-1\npounce_chance=135\ngroom_chance=-5\nknead_chance=130\n");
    try std.testing.expectEqual(1, sit_delay);
    try std.testing.expectEqual(100, pounce_chance);
    try std.testing.expectEqual(0, groom_chance);
    try std.testing.expectEqual(100, knead_chance);
    decode("sit_delay=1234\npounce_chance=-1\ngroom_chance=106\nknead_chance=-3\ndemo_clip=21\n");
    try std.testing.expectEqual(600, sit_delay);
    try std.testing.expectEqual(0, pounce_chance);
    try std.testing.expectEqual(100, groom_chance);
    try std.testing.expectEqual(0, knead_chance);
    try std.testing.expectEqual(2, demo_clip);
}

test "music choices are bounded, distinct and fit in the preferences file" {
    defer reset();
    decode("music_app= Apple Music \nmusic_app=apple music\nmusic_app=VLC\ndemo_clip=21\n");
    try std.testing.expectEqual(2, music_apps.len);
    try std.testing.expectEqual(2, demo_clip);
    music_apps.remove(0);
    try std.testing.expectEqualStrings("VLC", music_apps.name(0));
    try std.testing.expect(!music_apps.add(" \t") and !music_apps.add("test\nvolume=0") and !music_apps.add("a" ** 65));
    music_apps.remove(0);
    var long: [music_name_capacity]u8 = @splat('x');
    for (0..max_music_apps) |i| {
        long[0] = 'a' + @as(u8, @intCast(i));
        try std.testing.expect(music_apps.add(&long));
    }
    try std.testing.expect(!music_apps.add("Extra"));
    var buffer: ConfigBuffer = undefined;
    decode(try encode(&buffer));
    try std.testing.expectEqual(max_music_apps, music_apps.len);
    try std.testing.expectEqualStrings(&long, music_apps.name(max_music_apps - 1));
}

test "invalid fields cannot leak NaN, invalid indices or out-of-range controls" {
    defer reset();
    decode("timeout=700\nvolume=-8\noutline=1.05\r\noutline=nan\noutline=inf\n" ++
        "action2=off\naction10=off\nsound7=false\nsound8=false\nmuted=bad\nintro_seen=on\n");
    try std.testing.expectEqual(600, timeout);
    try std.testing.expectEqual(0, volume);
    try std.testing.expectEqual(@as(f32, 1.05), outline);
    try std.testing.expect(!actions[2] and !sounds[7] and !muted and intro_seen);
    decode("timeout=3\nvolume=125\noutline=8\n");
    try std.testing.expectEqual(5, timeout);
    try std.testing.expectEqual(100, volume);
    try std.testing.expectEqual(@as(f32, 4), outline);
}

test "old settings keep the default speed and stored speeds match the slider" {
    defer reset();
    decode("timeout=45\noutline=2.350\nvolume=67\n");
    try std.testing.expectEqual(default_speed, max_speed);
    decode("max_speed=9999\n");
    try std.testing.expectEqual(max_speed_limit, max_speed);
    decode("max_speed=-100\n");
    try std.testing.expectEqual(min_speed, max_speed);
    decode("max_speed=479\r\nmax_speed=invalid\n");
    try std.testing.expectEqual(500, max_speed);
}

test "first launch, completion, replay and changed settings survive atomic replacement" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(path);
    var env = std.process.Environ.Map.init(allocator);
    defer env.deinit();
    const key = switch (builtin.os.tag) {
        .windows => "APPDATA",
        .linux => "XDG_CONFIG_HOME",
        .macos => "HOME",
        else => return error.SkipZigTest,
    };
    try env.put(key, path);
    defer reset();
    defer deinit();
    try init(io, &env, allocator);
    try std.testing.expect(!intro_seen);
    if (builtin.os.tag != .windows) {
        try std.testing.expect(try claimInstance(false));
        try std.testing.expect(!try claimInstance(true));
        try std.testing.expectEqual(Launch.settings, pollLaunch(1).?);
        try std.testing.expect(pollLaunch(201) == null);
        try std.testing.expect(!try claimInstance(false));
        try std.testing.expectEqual(Launch.show, pollLaunch(401).?);
    }
    timeout = 345;
    sit_delay = 11;
    pounce_chance = 79;
    groom_chance = 53;
    knead_chance = 87;
    outline = 0;
    max_speed = 850;
    volume = 74;
    muted = true;
    intro_seen = true;
    actions[9] = false;
    sounds[7] = false;
    music_enabled = false;
    demo_clip = 20;
    try std.testing.expect(music_apps.add("Spotify") and music_apps.add("Apple Music"));
    save();
    deinit();
    reset();
    try std.testing.expectEqual(default_speed, max_speed);
    try init(io, &env, allocator);
    try std.testing.expect(intro_seen and muted and !actions[9] and !sounds[7]);
    try std.testing.expect(!music_enabled and demo_clip == 20 and music_apps.len == 2);
    try std.testing.expectEqual(11, sit_delay);
    try std.testing.expectEqual(79, pounce_chance);
    try std.testing.expectEqual(53, groom_chance);
    try std.testing.expectEqual(87, knead_chance);
    try std.testing.expectEqualStrings("Apple Music", music_apps.name(1));
    music_apps.remove(0);
    music_enabled = true;
    try std.testing.expectEqual(345, timeout);
    try std.testing.expectEqual(@as(f32, 0), outline);
    try std.testing.expectEqual(850, max_speed);
    try std.testing.expectEqual(74, volume);
    intro_seen = false;
    save();
    deinit();
    intro_seen = true;
    try init(io, &env, allocator);
    try std.testing.expect(!intro_seen);
    try std.testing.expectEqual(74, volume);
    try std.testing.expect(music_enabled and music_apps.len == 1);
    try std.testing.expectEqualStrings("Apple Music", music_apps.name(0));
}
