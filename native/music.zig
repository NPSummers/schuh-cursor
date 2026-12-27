//! Match the same selection against native session IDs and executable names.
//! Only a playback flag crosses from the OS worker to the animation thread.
const std = @import("std");
const prefs = @import("preferences.zig");
const Native = switch (@import("builtin").os.tag) {
    .windows => @import("music_windows.zig"),
    .linux => @import("music_linux.zig"),
    .macos => @import("music_macos.zig"),
    else => @compileError("Unsupported desktop"),
};

fn normalized(raw: []const u8, buffer: []u8) []const u8 {
    var id = std.mem.trim(u8, raw, " \t\"");
    if (std.mem.findScalarLast(u8, id, '/')) |i| id = id[i + 1 ..];
    if (std.mem.findScalarLast(u8, id, '\\')) |i| id = id[i + 1 ..];
    if (std.ascii.startsWithIgnoreCase(id, "org.mpris.MediaPlayer2.")) {
        id = id["org.mpris.MediaPlayer2.".len..];
        if (std.ascii.findIgnoreCase(id, ".instance")) |i| id = id[0..i];
    }
    // Packaged Windows apps have a publisher suffix followed by !App.
    if (std.mem.findScalar(u8, id, '!')) |i| {
        const family = id[0..i];
        id = family[0 .. std.mem.findScalarLast(u8, family, '_') orelse family.len];
    }
    for ([_][]const u8{ ".exe", ".app", ".desktop", " Helper (Renderer)", " Helper", ".helper" }) |suffix| {
        if (std.ascii.endsWithIgnoreCase(id, suffix)) id = id[0 .. id.len - suffix.len];
    }
    var len: usize = 0;
    for (id) |c| {
        if (c == ' ' or c == '-' or c == '_') continue;
        if (len == buffer.len) return "";
        buffer[len] = std.ascii.toLower(c);
        len += 1;
    }
    const name = buffer[0..len];
    const aliases = [_][2][]const u8{
        .{ "com.spotify.client", "spotify" },   .{ "spotifyab.spotifymusic", "spotify" },
        .{ "com.apple.music", "applemusic" },   .{ "appleinc.applemusicwin", "applemusic" },
        .{ "music", "applemusic" },             .{ "org.videolan.vlc", "vlc" },
        .{ "vlcmediaplayer", "vlc" },           .{ "videolan.vlc", "vlc" },
        .{ "com.google.chrome", "chrome" },     .{ "googlechrome", "chrome" },
        .{ "org.mozilla.firefox", "firefox" },  .{ "mozillafirefox", "firefox" },
        .{ "com.microsoft.edgemac", "msedge" }, .{ "microsoftedge", "msedge" },
        .{ "edge", "msedge" },                  .{ "com.apple.safari", "safari" },
        .{ "com.brave.browser", "brave" },      .{ "bravebrowser", "brave" },
    };
    for (aliases) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    return name;
}

pub fn matches(names: []const []const u8, identity: []const u8) bool {
    var id_buf: [256]u8 = undefined;
    var name_buf: [256]u8 = undefined;
    const id = normalized(identity, &id_buf);
    if (id.len == 0) return false;
    for (names) |name| {
        const wanted = normalized(name, &name_buf);
        if (std.mem.eql(u8, wanted, id)) return true;
        if (std.mem.findScalarLast(u8, id, '.')) |i| {
            if (wanted.len != 0 and std.mem.eql(u8, wanted, id[i + 1 ..])) return true;
        }
    }
    return false;
}

const Worker = struct {
    io: std.Io,
    wake: std.Io.Event = .unset,
    lock: std.Io.Mutex = .init,
    thread: ?std.Thread = null,
    stopping: bool = false,
    selection: prefs.MusicApps = .{},
    generation: usize = 0,
    next_poll: u64 = 0,
    active: std.atomic.Value(bool) = .init(false),

    fn run(self: *Worker, comptime Monitor: type) void {
        var monitor: Monitor = .{};
        defer monitor.deinit();
        var missed = false;
        while (true) {
            self.wake.waitUncancelable(self.io);
            self.lock.lockUncancelable(self.io);
            self.wake.reset();
            const stop = self.stopping;
            const apps = self.selection;
            const generation = self.generation;
            self.lock.unlock(self.io);
            if (stop) return;
            if (apps.len == 0) {
                monitor.deinit();
                monitor = .{};
                missed = false;
                continue;
            }
            var names: [prefs.max_music_apps][]const u8 = undefined;
            for (0..apps.len) |i| names[i] = apps.name(i);
            const detected = monitor.poll(names[0..apps.len]);
            self.lock.lockUncancelable(self.io);
            // Ignore a late result if the user disabled music or edited the
            // list during the query. Bridge a single gap between tracks.
            if (self.generation == generation) {
                if (detected or missed) self.active.store(detected, .release);
                missed = !detected;
            }
            self.lock.unlock(self.io);
        }
    }

    fn update(self: *Worker, now: u64, enabled: bool, apps: *const prefs.MusicApps, comptime Monitor: type) bool {
        // Only the UI thread mutates the selection. The worker reads its
        // own copy and never holds the mutex while calling the OS.
        const count = if (enabled) apps.len else 0;
        if (count == 0 and self.selection.len == 0) return false;
        const changed = count != self.selection.len or
            !std.mem.eql(u8, self.selection.lengths[0..count], apps.lengths[0..count]) or
            !std.mem.eql(u8, std.mem.sliceAsBytes(self.selection.names[0..count]), std.mem.sliceAsBytes(apps.names[0..count]));
        if (changed or now >= self.next_poll) {
            self.lock.lockUncancelable(self.io);
            defer self.lock.unlock(self.io);
            if (changed) {
                self.selection = if (enabled) apps.* else .{};
                self.generation +%= 1;
                self.active.store(false, .release);
            }
            if (self.thread == null) {
                self.thread = std.Thread.spawn(.{}, run, .{ self, Monitor }) catch {
                    self.next_poll = now +| 10000;
                    return false;
                };
            }
            self.next_poll = now +| 600;
            self.wake.set(self.io);
        }
        return self.active.load(.acquire);
    }
    fn stopAndJoin(self: *Worker) void {
        const thread = self.thread orelse return;
        self.lock.lockUncancelable(self.io);
        self.stopping = true;
        self.wake.set(self.io);
        self.lock.unlock(self.io);
        thread.join();
    }
};
var worker: ?Worker = null;

pub fn init(io: std.Io) void {
    worker = .{ .io = io };
}
pub fn deinit() void {
    if (worker) |*w| w.stopAndJoin();
    worker = null;
}
pub fn playing(now: u64, visible: bool) bool {
    const w = if (worker) |*value| value else return false;
    return w.update(now, visible and prefs.music_enabled, &prefs.music_apps, Native.Monitor);
}

test "playback matches app identities across hosts without substring matches" {
    const names = &[_][]const u8{ "Spotify", "Apple Music", "VLC", "Google Chrome", "Microsoft Edge", "Cool Player" };
    for ([_][]const u8{ "SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify", "AppleInc.AppleMusicWin_nzyj5cx40ttqa!App", "com.apple.Music", "com.spotify.client", "org.videolan.vlc", "org.mpris.MediaPlayer2.vlc.instance2134", "com.google.Chrome.helper", "Chrome", "MSEdge", "C:\\apps\\cool-player.exe", "/Applications/Cool Player.app" }) |id| {
        try std.testing.expect(matches(names, id));
    }
    for ([_][]const u8{ "", "SpotifyDownloader", "VLC2", "org.mozilla.firefox", "com.example.cool-player-tools" }) |id| try std.testing.expect(!matches(names, id));
}

test "deselection cancels an in-flight player response without blocking the UI" {
    const io = std.testing.io;
    const Fake = struct {
        var started: std.Io.Event = .unset;
        var resume_poll: std.Io.Event = .unset;
        var closed: std.Io.Event = .unset;
        fn poll(_: *@This(), names: []const []const u8) bool {
            started.set(std.testing.io);
            resume_poll.waitUncancelable(std.testing.io);
            return matches(names, "VLC");
        }
        fn deinit(_: *@This()) void {
            closed.set(std.testing.io);
        }
    };
    var w: Worker = .{ .io = io };
    defer w.stopAndJoin();
    defer Fake.resume_poll.set(io);
    var apps = prefs.MusicApps{};
    try std.testing.expect(!w.update(0, true, &apps, Fake));
    try std.testing.expect(w.thread == null);
    try std.testing.expect(apps.add("VLC"));
    try std.testing.expect(!w.update(1, false, &apps, Fake));
    try std.testing.expect(w.thread == null);
    try std.testing.expect(!w.update(2, true, &apps, Fake));
    const timeout: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };
    try Fake.started.waitTimeout(io, timeout);
    apps.remove(0);
    try std.testing.expect(!w.update(3, true, &apps, Fake));
    Fake.resume_poll.set(io);
    try Fake.closed.waitTimeout(io, timeout);
    try std.testing.expect(!w.active.load(.acquire));
}
