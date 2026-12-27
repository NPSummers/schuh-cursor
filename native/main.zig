const std = @import("std");
const builtin = @import("builtin");
const app = @import("app.zig");
const prefs = @import("preferences.zig");
const panel = @import("panel.zig");

pub fn main(init: std.process.Init.Minimal) !void {
    var threaded = std.Io.Threaded.init(std.heap.page_allocator, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    defer threaded.deinit();

    const io = threaded.io();
    try run(init, io);
    if (panel.restart_requested) try restart(io);
}

noinline fn restart(io: std.Io) !void {
    // The old host must release the tray, audio callbacks and Windows
    // single-instance mutex before the new process tries to claim them.
    const exe = try std.process.executablePathAlloc(io, std.heap.page_allocator);
    defer std.heap.page_allocator.free(exe);
    if (builtin.os.tag != .windows) return std.process.replace(io, .{ .argv = &.{exe} });
    const child = try std.process.spawn(io, .{
        .argv = &.{exe},
        .create_no_window = true,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    std.os.windows.CloseHandle(child.thread_handle);
    std.os.windows.CloseHandle(child.id.?);
}

// Only the open preferences directory and the launch mode outlive startup.
fn startup(init: std.process.Init.Minimal, io: std.Io) !bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const env = try init.environ.createMap(allocator);
    var args = try init.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    var settings = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--settings")) settings = true;
    }

    prefs.init(io, &env, allocator) catch |err| {
        std.log.warn("Could not load Schuh Cursor settings ({s})", .{@errorName(err)});
    };
    return settings;
}

fn run(init: std.process.Init.Minimal, io: std.Io) !void {
    const settings = try startup(init, io);
    defer prefs.deinit();
    app.init();
    defer app.deinit();
    defer panel.deinit();
    if (builtin.os.tag != .windows and !try prefs.claimInstance(settings)) return;
    const music = @import("music.zig");
    music.init(io);
    defer music.deinit();
    if (settings) panel.show(.settings) else if (!prefs.intro_seen) panel.show(.intro);
    switch (builtin.os.tag) {
        .windows => return @import("windows.zig").run(),
        .macos => return @import("macos.zig").run(),
        .linux => return @import("linux.zig").run(),
        else => return error.UnsupportedPlatform,
    }
}

test {
    _ = app;
    _ = panel;
    _ = prefs;
    _ = @import("audio.zig");
    _ = @import("controller.zig");
    _ = @import("render.zig");
    _ = @import("text.zig");
    _ = @import("volume.zig");
    _ = @import("yarn.zig");
}
