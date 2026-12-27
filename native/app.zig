//! One desktop simulation for the native hosts. Coordinates inside the rig are
//! relative to the virtual desktop, even if a monitor lies left of the primary.
const std = @import("std");
const prefs = @import("preferences.zig");
const audio = @import("audio.zig");
const motion = @import("controller.zig");
const thread = @import("yarn.zig");
const Typing = @import("typing.zig").Typing;
const Side = @import("keyboard.zig").Side;
const Clip = @import("pose.zig").Clip;
const canvas = @import("canvas.zig");
const render = @import("render.zig");
const music = @import("music.zig");
const Headphones = @import("headphones.zig").Animation;

pub const Point = struct { x: i32, y: i32 };
pub const Bounds = struct { x: i32, y: i32, width: i32, height: i32 };
pub const Input = enum { left_down, left_up, right_down, middle_down, scroll, horizontal_scroll, key_left, key_right, key_both, volume };
pub const Frame = struct { x: i32, y: i32, width: i32, height: i32, pixels: []const u32 };
pub const Buffer = struct { pixels: []u32, stride: usize };
pub const MenuItem = struct { label: [:0]const u8, group: [:0]const u8 = "", action: Action };
const Action = union(enum) { show, hide, spawn, drag, reset, hide_yarn, animation: Clip, sound, settings, quit };
fn animation(label: [:0]const u8, clip: Clip) MenuItem {
    return .{ .label = label, .group = "Animations", .action = .{ .animation = clip } };
}
pub const menu = [_]MenuItem{
    .{ .label = "Show buddy", .action = .show },
    .{ .label = "Hide buddy", .action = .hide },
    .{ .label = "Spawn yarn", .action = .spawn },
    .{ .label = "Drag yarn", .action = .drag },
    .{ .label = "Reset yarn", .action = .reset },
    .{ .label = "Hide yarn", .action = .hide_yarn },
    animation("Walk", .walk),
    animation("Run", .run),
    animation("Left paw", .pawLeft),
    animation("Right paw", .pawRight),
    animation("Both paws", .pawBoth),
    animation("Roll", .roll),
    animation("Meow", .meow),
    animation("Purr and turn", .purr360),
    animation("Spin and fall", .spinFall),
    animation("Pounce", .pounce),
    animation("Paw wash", .groom),
    animation("Turn and groom", .groomTurn),
    animation("Full turn wash", .groomDeep),
    animation("Make biscuits", .knead),
    animation("Rest", .lieDown),
    .{ .label = "Sound effects", .action = .sound },
    .{ .label = "Settings\u{2026}", .action = .settings },
    .{ .label = "Quit", .action = .quit },
};
const empty = Frame{ .x = 0, .y = 0, .width = 0, .height = 0, .pixels = &.{} };
const Event = struct { kind: Input, point: Point, delta: i32, time_ms: u64 };
pub const mix = audio.mix;
pub var quitting = false;
var desktop: Desktop = .{};

pub fn init() void {
    quitting = false;
    render.preview_wearing = false;
    desktop = .{};
    audio.frame("idle");
}
pub fn deinit() void {
    desktop.release();
    render.releaseGrid();
}
pub fn setReducedMotion(value: bool) void {
    render.reduced_motion = value;
    if (desktop.placed) desktop.controller.setReducedMotion(value);
}
pub fn key(side: Side, point: Point, time_ms: u64) void {
    input(switch (side) {
        .left => .key_left,
        .right => .key_right,
        .both => .key_both,
    }, point, 0, time_ms);
}
pub fn input(kind: Input, point: Point, delta: i32, time_ms: u64) void {
    if (!desktop.visible) return;
    // Resolve the event against the bounds and cursor sample of this frame.
    // Never discard a release if the host is catching up after a long stall.
    if (desktop.count == desktop.events.len) {
        if (kind != .left_up) return;
        desktop.count -= 1;
    }
    desktop.events[desktop.count] = .{ .kind = kind, .point = point, .delta = delta, .time_ms = time_ms };
    desktop.count += 1;
}
pub fn checked(index: usize) ?bool {
    return if (index < menu.len and menu[index].action == .sound) !prefs.muted else null;
}
pub fn command(index: usize) void {
    if (index >= menu.len) return;
    const action = menu[index].action;
    switch (action) {
        .show => {
            desktop.visible = true;
            desktop.heartbeat = 0;
        },
        .hide => {
            desktop.visible = false;
            render.releaseGrid();
            desktop.count = 0;
            desktop.pending_action = null;
            desktop.drop();
            desktop.typing = .{};
            audio.frame("idle");
        },
        .hide_yarn => desktop.hideYarn(),
        .sound => {
            prefs.muted = !prefs.muted;
            prefs.save();
            desktop.publishState();
        },
        .settings => {}, // The native host activates its panel.
        .quit => quitting = true,
        else => {
            desktop.visible = true;
            desktop.pending_action = action;
        },
    }
}
pub fn frame(now_ms: u64, bounds: Bounds, mouse: Point) Frame {
    const area = frameInto(now_ms, bounds, mouse, &desktop, null) catch return empty;
    return packedFrame(area);
}

fn packedFrame(area: Bounds) Frame {
    const count = @as(usize, @intCast(area.width)) * @as(usize, @intCast(area.height));
    return .{ .x = area.x, .y = area.y, .width = area.width, .height = area.height, .pixels = desktop.pixels[0..count] };
}

/// Keep integrating motion and delivering input on every tick. The desktop
/// can retain its previous bitmap between samples of a slow breathing cycle.
/// A null result keeps both existing layers. An empty frame hides both.
pub const Presentation = struct {
    last_draw: ?u64 = null,
    active_until: u64 = 0,
    last_state: ?Clip = null,
    outline: f32 = -1,
    was_typing: bool = false,
    headphones: f64 = 0,
    had_yarn: bool = false,
    reduced: bool = false,

    pub fn next(self: *Presentation, now_ms: u64, bounds: Bounds, mouse: Point, yarn_layer: anytype) ?Frame {
        const changed = desktop.count > 0 or desktop.pending_action != null or
            !std.meta.eql(bounds, desktop.bounds) or !std.meta.eql(desktop.local(mouse), desktop.cursor);
        if (!advanceFrame(now_ms, bounds, mouse)) {
            if (self.last_draw == null) return null;
            self.* = .{};
            return empty;
        }
        const pet = &(desktop.pet orelse return empty);
        const typing = desktop.typing.busy();
        const quiet = if (typing)
            desktop.typing.phase == .typing or desktop.typing.phase == .waiting
        else
            pet.state == .idle or pet.state == .sit or pet.state == .sleep;
        const y = &desktop.yarn;
        const moving_yarn = desktop.has_yarn and (y.held or y.pending or y.rewind != null or
            y.ball.vx != 0 or y.ball.vy != 0 or y.ball.vz != 0 or y.ball.y != 0);
        // Keep transitions, key strikes and eyes tracking the pointer smooth.
        if (changed or !quiet or moving_yarn or self.was_typing != typing or self.headphones != desktop.headphones.position or
            self.had_yarn != desktop.has_yarn or self.last_state != pet.state or
            self.outline != prefs.outline or self.reduced != render.reduced_motion)
        {
            self.active_until = now_ms +| 350;
        }
        if (now_ms >= self.active_until) {
            const interval: u64 = if (pet.state == .sleep and !typing) 63 else 46;
            if (self.last_draw) |last| if (now_ms -| last < interval) return null;
        }
        const area = desktop.paint(now_ms, &desktop, yarn_layer) catch {
            self.* = .{};
            return empty;
        };
        self.last_draw = now_ms;
        self.last_state = pet.state;
        self.outline = prefs.outline;
        self.was_typing = typing;
        self.headphones = desktop.headphones.position;
        self.had_yarn = desktop.has_yarn;
        self.reduced = render.reduced_motion;
        return packedFrame(area);
    }
};

const no_area = Bounds{ .x = 0, .y = 0, .width = 0, .height = 0 };

// Windows can supply the layered window bitmap directly. Other hosts use
// the tightly packed frame above, with the same drawing and clipping.
pub fn frameInto(now_ms: u64, bounds: Bounds, mouse: Point, target: anytype, yarn_layer: anytype) !Bounds {
    if (!advanceFrame(now_ms, bounds, mouse)) return no_area;
    return desktop.paint(now_ms, target, yarn_layer);
}

fn advanceFrame(now_ms: u64, bounds: Bounds, mouse: Point) bool {
    if (bounds.width <= 0 or bounds.height <= 0) return false;
    desktop.advance(now_ms, bounds, mouse);
    if (desktop.visible) return true;
    desktop.release();
    desktop.publishState();
    return false;
}
fn ballPoint(p: motion.Point) thread.Point {
    return .{ .x = @floatCast(p.x), .z = @floatCast(p.y) };
}
fn rounded(f: f64) i32 {
    return @intFromFloat(@round(f));
}

const Desktop = struct {
    visible: bool = true,
    placed: bool = false,
    controller: motion.Controller = undefined,
    pet: ?motion.Pet = null,
    cursor: motion.Point = .{},
    heading: f64 = 1,
    bounds: Bounds = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    last_ms: ?u64 = null,
    heartbeat: u64 = 0,
    events: [256]Event = undefined,
    count: usize = 0,
    pending_action: ?Action = null,
    typing: Typing = .{},
    headphones: Headphones = .{},
    typing_origin: motion.Point = .{},
    has_yarn: bool = false,
    yarn: thread.Yarn = thread.Yarn.init(),
    pixels: []u32 = &.{},

    fn release(self: *Desktop) void {
        std.heap.page_allocator.free(self.pixels);
        self.pixels = &.{};
    }
    fn acquire(self: *Desktop, width: usize, height: usize) !Buffer {
        const count = try std.math.mul(usize, width, height);
        // A yarn trail spanning monitors can dwarf the normal cat frame.
        // Reclaim that space once the visible area has shrunk substantially.
        if (self.pixels.len < count or self.pixels.len / 4 > @max(count, 128 * 128)) {
            if (count > std.math.maxInt(usize) / @sizeOf(u32) - 16384) return error.OutOfMemory;
            const capacity = std.mem.alignForward(usize, count, 16384);
            const buffer = try std.heap.page_allocator.alloc(u32, capacity);
            self.release();
            self.pixels = buffer;
        }
        return .{ .pixels = self.pixels[0..count], .stride = width };
    }
    fn local(self: *const Desktop, p: Point) motion.Point {
        return .{ .x = @floatFromInt(@as(i64, p.x) - self.bounds.x), .y = @floatFromInt(@as(i64, p.y) - self.bounds.y) };
    }
    fn drop(self: *Desktop) void {
        if (self.yarn.held) self.controller.drop();
        self.yarn.pointerUp();
    }
    fn reset(self: *Desktop) void {
        if (!self.has_yarn) return;
        self.drop();
        self.yarn.reset(render.reduced_motion);
    }
    fn hideYarn(self: *Desktop) void {
        if (self.pending_action) |action| switch (action) {
            .spawn, .drag, .reset => self.pending_action = null,
            else => {},
        };
        if (!self.has_yarn) return;
        self.drop();
        self.has_yarn = false;
        // Spawn winds a fresh ball using the existing monitor bounds.
        self.yarn.rewind = null;
        self.heartbeat = 0;
    }
    fn grab(self: *Desktop, automatic: bool, now: f64) void {
        if (!self.has_yarn or self.yarn.held or self.yarn.rewind != null) return;
        const r: f64 = self.yarn.ball.r;
        if (r > 0 and self.controller.grab(r * 1.45, r * thread.elev_cos)) {
            if (!self.yarn.beginHold(automatic, now)) self.controller.drop();
        }
    }
    fn meow(self: *Desktop, loud: bool) void {
        if (self.controller.anim.clip == .spinFall) return;
        self.controller.meow(if (loud) 1 else 0);
        audio.meow(loud);
    }
    fn handle(self: *Desktop, event: Event, now: f64) void {
        if (event.kind == .volume) return self.meow(event.delta != 0);
        const side: ?Side = switch (event.kind) {
            .key_left => .left,
            .key_right => .right,
            .key_both => .both,
            else => null,
        };
        if (side) |pressed| {
            if (self.yarn.held or !prefs.actions[9]) return;
            if (self.pet == null) self.pet = self.controller.update(0.001, now);
            const pose = self.pet.?.pose;
            const facing = @sin(pose.root.yaw);
            self.typing_origin = self.cursor;
            self.typing.press(now, pose, if (@abs(facing) > 0.12) facing else self.heading, pressed);
            self.yarn.pending = false;
            audio.typingTap();
            return;
        }
        if (self.typing.busy()) return;
        const p = self.local(event.point);
        switch (event.kind) {
            .left_down => {
                if (self.has_yarn) switch (self.yarn.pointerDown(ballPoint(p), event.time_ms)) {
                    .none => {},
                    .pending => return,
                    .reset => return self.reset(),
                };
                self.controller.press(.pawLeft, p.x, p.y, now);
            },
            .left_up => if (!self.yarn.automatic_hold) self.drop(),
            .right_down => self.controller.press(.pawRight, p.x, p.y, now),
            .middle_down => self.controller.press(.pawBoth, p.x, p.y, now),
            .scroll => self.controller.scroll(-@as(f64, @floatFromInt(event.delta)), now),
            .horizontal_scroll => self.controller.scroll(@floatFromInt(event.delta), now),
            .key_left, .key_right, .key_both, .volume => unreachable,
        }
    }
    fn apply(self: *Desktop, action: Action, now: f64) void {
        switch (action) {
            .spawn => {
                self.drop();
                self.yarn.spawn(ballPoint(self.cursor));
                self.has_yarn = true;
            },
            .drag => self.grab(true, now),
            .reset => self.reset(),
            .animation => |clip| if (clip == .meow) self.meow(true) else self.controller.trigger(clip),
            else => unreachable,
        }
    }
    fn publishState(self: *const Desktop) void {
        audio.frame(if (self.visible and !self.typing.busy() and self.pet != null) @tagName(self.pet.?.state) else "idle");
    }
    fn accessories(self: *Desktop, now: f64, dt: f64, playing: bool) void {
        const enabled = prefs.actions[9] and !self.yarn.held;
        // Only one prop can be carried at a time. Finish the current reach
        // first. A new keystroke stays pending until the board is set down.
        const moving = self.headphones.position > 0 and self.headphones.position < 1;
        if (moving and !render.reduced_motion) {
            self.headphones.advance(dt, playing, false);
            if (self.typing.phase == .pulling) self.typing.started = now;
            return;
        }
        self.typing.advanceWithMotion(now, enabled, render.reduced_motion);
        if (self.typing.phase != .pulling and self.typing.phase != .stowing)
            self.headphones.advance(dt, playing, render.reduced_motion);
    }
    fn advance(self: *Desktop, now_ms: u64, bounds: Bounds, mouse: Point) void {
        const now: f64 = @floatFromInt(now_ms);
        const dt = if (self.last_ms) |last| @min(@as(f64, @floatFromInt(now_ms -| last)) / 1000, 0.05) else 0.016;
        self.last_ms = now_ms;
        render.preview_wearing = music.playing(now_ms, self.visible);
        const resized = !std.meta.eql(bounds, self.bounds);
        self.bounds = bounds;
        const next = self.local(mouse);
        if (!self.placed) {
            self.cursor = next;
            self.controller = motion.Controller.init(next.x - 52, next.y + 34);
            self.controller.rng = .init(now_ms);
            self.controller.setRestSide(self.heading);
            self.controller.setReducedMotion(render.reduced_motion);
            self.placed = true;
        }
        if (resized) {
            self.controller.setBounds(@floatFromInt(bounds.width), @floatFromInt(bounds.height));
            self.yarn.setBounds(0, @floatFromInt(bounds.width), 0, @floatFromInt(bounds.height), 1, false);
        }
        const dx = next.x - self.cursor.x;
        const dy = next.y - self.cursor.y;
        const sample = resized or @abs(dx) >= 3 or @abs(dy) >= 3 or self.count > 0 or self.pending_action != null or now_ms >= self.heartbeat;
        if (sample) {
            if (self.typing.busy()) {
                // A slow series of one-pixel moves can also leave the keyboard.
                const tx = next.x - self.typing_origin.x;
                const ty = next.y - self.typing_origin.y;
                if (tx * tx + ty * ty > 16) self.typing.moved(now);
            } else if (dx * dx + dy * dy > 16 and @abs(dx) > 2) {
                self.heading = if (dx > 0) 1 else -1;
                self.controller.setRestSide(self.heading);
            }
            self.cursor = next;
            self.heartbeat = now_ms +| 250;
        }
        if (!self.visible) {
            self.headphones = .{};
            return;
        }
        self.controller.cursor = next;
        for (self.events[0..self.count]) |event| self.handle(event, now);
        self.count = 0;
        const busy = self.typing.busy();
        if (!busy and self.has_yarn and self.yarn.readyToGrab(ballPoint(self.cursor), now_ms)) self.grab(false, now);
        if (sample and !busy and !self.yarn.automatic_hold) self.follow(now);
        if (self.pending_action) |action| {
            self.apply(action, now);
            self.pending_action = null;
        }
        self.accessories(now, dt, render.preview_wearing);
        if (busy and !self.typing.busy()) {
            self.follow(now);
            self.controller.resumeAfterTyping();
        }
        const previous = self.pet;
        // Nothing advances the locomotion, yaw or sleep clock until the board is hidden.
        if (!self.typing.busy()) {
            self.pet = self.controller.update(dt, now);
            const pet = &self.pet.?;
            if (pet.hit) |hit| {
                audio.paw(hit == .pawBoth);
                if (self.has_yarn) self.yarn.hit(ballPoint(pet.hotspot), @floatCast(if (previous) |prev| prev.pose.root.yaw else 0));
            }
        }
        if (self.has_yarn) {
            const pet = &self.pet.?;
            const seconds: f32 = @floatCast(dt);
            if (self.yarn.held) {
                if (self.yarn.automatic_hold) {
                    const target = self.yarn.automaticPoint(now, @floatFromInt(bounds.width));
                    self.controller.pointerMove(target.x, target.z, now);
                }
                self.yarn.followGrip(ballPoint(pet.grip orelse pet.hotspot), seconds, now);
                if (!self.yarn.held) {
                    self.controller.drop();
                    self.heartbeat = 0;
                }
            } else if (previous) |prev| {
                _ = self.yarn.bump(ballPoint(.{ .x = prev.x, .y = prev.y }), ballPoint(.{ .x = pet.x, .y = pet.y }), seconds);
            }
            self.yarn.step(seconds, self.yarn.held);
        }
        self.publishState();
    }
    fn follow(self: *Desktop, now: f64) void {
        self.controller.pointerMove(self.cursor.x - self.heading * 18, self.cursor.y + 10, now);
    }
    fn paint(self: *Desktop, now: u64, target: anytype, yarn_layer: anytype) !Bounds {
        const pet = &(self.pet orelse return no_area);
        const ax = rounded(pet.x);
        const ay = rounded(pet.y);
        var c = canvas.Canvas.init(1);
        c.offset_x = pet.x - @as(f64, @floatFromInt(ax));
        c.offset_y = pet.y - @as(f64, @floatFromInt(ay));
        var sample: @import("typing.zig").Sample = if (self.typing.busy()) self.typing.sample(@floatFromInt(now)) else .{ .pose = pet.pose };
        sample.headphones = self.headphones.position;
        render.draw(&c, sample, prefs.outline, true, .{ -pet.x, -pet.y, self.controller.width - pet.x, self.controller.height - pet.y });

        // Keep the window stable during breathing. Grow outwards only for
        // poses and effects that reach beyond the usual 128 x 128 region.
        const ink = canvas.Canvas.bounds();
        const left = @min(64, ink[0] & ~@as(i32, 31));
        const top = @min(64, ink[1] & ~@as(i32, 31));
        var x = ax - canvas.origin_x + left;
        var y = ay - canvas.origin_y + top;
        var right = ax - canvas.origin_x + @max(192, (ink[2] + 31) & ~@as(i32, 31));
        var bottom = ay - canvas.origin_y + @max(192, (ink[3] + 31) & ~@as(i32, 31));
        var together = self.has_yarn;
        if (together) {
            const area = self.yarn.box();
            const x0 = @max(0, @as(i32, @intFromFloat(@floor(area.x0))));
            const y0 = @max(0, @as(i32, @intFromFloat(@floor(area.z0))));
            const x1 = @min(self.bounds.width, @as(i32, @intFromFloat(@ceil(area.x1))));
            const y1 = @min(self.bounds.height, @as(i32, @intFromFloat(@ceil(area.z1))));
            // Avoid allocating a monitor-sized transparent gap. Where the
            // two can overlap, always composite the cat over the thread here.
            if (x0 >= x1 or y0 >= y1) {
                together = false;
            } else if (@TypeOf(yarn_layer) != @TypeOf(null) and (x0 > right + 64 or x1 < x - 64 or y0 > bottom + 64 or y1 < y - 64)) {
                together = !yarn_layer.draw(&self.yarn, .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 }, self.bounds, now);
            }
            if (together) {
                x = @min(x, x0);
                y = @min(y, y0);
                right = @max(right, x1);
                bottom = @max(bottom, y1);
            }
        }
        // Clip only at the virtual desktop edge. The thread may span monitors.
        x = @max(0, x);
        y = @max(0, y);
        const w = @min(self.bounds.width, right) - x;
        const h = @min(self.bounds.height, bottom) - y;
        if (w <= 0 or h <= 0) return no_area;
        const height: usize = @intCast(h);
        const buffer = try target.acquire(@intCast(w), height);
        const stride = buffer.stride;
        const pixels = buffer.pixels;
        if (together) {
            @memset(pixels, 0);
            self.yarn.draw(pixels, stride, height, @floatFromInt(x), @floatFromInt(y));
            c.blit(pixels, stride, ax - x, ay - y, .{ 0, 0, w, h });
        } else {
            c.copyRect(pixels, stride, @intCast(x - ax + canvas.origin_x), @intCast(y - ay + canvas.origin_y), @intCast(w), height);
        }
        return .{ .x = self.bounds.x + x, .y = self.bounds.y + y, .width = w, .height = h };
    }
};

const test_bounds = Bounds{ .x = -1920, .y = -180, .width = 3840, .height = 1260 };
const test_mouse = Point{ .x = -1080, .y = 420 };
fn tick(now_ms: u64, point: Point) void {
    desktop.advance(now_ms, test_bounds, point);
}
fn settle() void {
    init();
    for (0..60) |i| tick(i * 20, test_mouse);
}
fn menuIndex(comptime tag: std.meta.Tag(Action)) usize {
    inline for (menu, 0..) |item, index| {
        if (comptime item.action == tag) return index;
    }
    @compileError("Missing tray command " ++ @tagName(tag));
}
test "presentation samples slow poses while keeping simulation and input at full speed" {
    settle();
    defer deinit();
    defer prefs.reset();
    var presentation: Presentation = .{};
    for (60..150) |i| tick(i * 20, test_mouse);
    _ = presentation.next(3000, test_bounds, test_mouse, null);
    var drawn: usize = 0;
    for (0..60) |i| {
        const now = 3400 + i * 1000 / 60;
        if (presentation.next(now, test_bounds, test_mouse, null)) |_| drawn += 1;
        try std.testing.expectEqual(now, desktop.last_ms.?);
        try std.testing.expectEqual(@as(f64, @floatFromInt(now)), desktop.controller.now);
    }
    try std.testing.expect(drawn >= 19 and drawn <= 21);
    try std.testing.expect(presentation.next(4390, test_bounds, test_mouse, null) == null);
    prefs.outline = 0;
    try std.testing.expect(presentation.next(4391, test_bounds, test_mouse, null) != null);
    for (0..60) |i| {
        const pos = Point{ .x = test_mouse.x + @as(i32, @intCast(i)) * 15, .y = test_mouse.y };
        const now = 4400 + i * 1000 / 60;
        try std.testing.expect(presentation.next(now, test_bounds, pos, null) != null);
    }
    // A stationary pointer can still leave the cat catching up.
    const far = Point{ .x = test_mouse.x + 885, .y = test_mouse.y };
    for (0..30) |i| try std.testing.expect(presentation.next(5400 + i * 1000 / 60, test_bounds, far, null) != null);
}
test "presentation repaints immediately on hide, restore, typing, sleep and wake" {
    prefs.sit_delay = 2;
    prefs.timeout = 8;
    defer prefs.reset();
    settle();
    defer deinit();
    var presentation: Presentation = .{};
    for (60..620) |i| tick(i * 20, test_mouse);
    try std.testing.expectEqual(Clip.sleep, desktop.pet.?.state);
    _ = presentation.next(12400, test_bounds, test_mouse, null);
    var asleep: usize = 0;
    for (0..60) |i| {
        if (presentation.next(12800 + i * 1000 / 60, test_bounds, test_mouse, null)) |_| asleep += 1;
    }
    try std.testing.expect(asleep >= 14 and asleep <= 16);
    try std.testing.expect(presentation.next(13790, test_bounds, test_mouse, null) == null);
    input(.left_down, test_mouse, 0, 13791);
    try std.testing.expect(presentation.next(13791, test_bounds, test_mouse, null) != null);
    command(menuIndex(.hide));
    try std.testing.expectEqual(0, presentation.next(13800, test_bounds, test_mouse, null).?.width);
    try std.testing.expect(presentation.next(13900, test_bounds, test_mouse, null) == null);
    command(menuIndex(.show));
    try std.testing.expect(presentation.next(13910, test_bounds, test_mouse, null).?.pixels.len > 0);
    key(.left, test_mouse, 13920);
    for (0..40) |i| try std.testing.expect(presentation.next(13920 + i * 1000 / 60, test_bounds, test_mouse, null) != null);
    try std.testing.expect(desktop.typing.busy());
}
test "keyboard locks both directions at the original position and resumes at the latest cursor after stowing" {
    defer prefs.reset();
    for ([_]f64{ -1, 1 }) |direction| {
        settle();
        defer deinit();
        const moved = Point{ .x = 110, .y = 640 };
        desktop.pet.?.pose.root.yaw = direction * 0.81;
        const anchor = desktop.pet.?;
        const idle = desktop.controller.idle_for;
        key(.left, test_mouse, 1200);
        tick(1200, test_mouse);
        try std.testing.expectEqual(direction, desktop.typing.heading);
        try std.testing.expectEqual(0, desktop.typing.position);
        const early = frame(1390, test_bounds, test_mouse);
        try std.testing.expectEqual(0, std.mem.countScalar(u32, early.pixels, 0xff777c80));
        const board = frame(2000, test_bounds, test_mouse);
        try std.testing.expect(std.mem.countScalar(u32, board.pixels, 0xff353739) > 25);
        key(.right, test_mouse, 2010);
        tick(2010, test_mouse);
        try std.testing.expect(desktop.typing.pressed[0] != desktop.typing.pressed[1]);
        for ([_]u64{ 2020, 2400, 2670, 2900, 3219 }) |ms| {
            tick(ms, moved);
            try std.testing.expect(desktop.typing.busy());
            try std.testing.expectEqual(direction, desktop.typing.heading);
            try std.testing.expectEqual(anchor.x, desktop.pet.?.x);
            try std.testing.expectEqual(anchor.y, desktop.pet.?.y);
            try std.testing.expectEqual(idle, desktop.controller.idle_for);
        }
        tick(3220, moved);
        try std.testing.expect(!desktop.typing.busy());
        const start = desktop.pet.?;
        const max_speed: f64 = @floatFromInt(prefs.default_speed);
        try std.testing.expect(start.x - anchor.x <= 0.001 * max_speed);
        tick(3220, moved);
        try std.testing.expectEqual(start.x, desktop.pet.?.x);
        for (1..31) |i| tick(3220 + i * 20, moved);
        const dx = desktop.pet.?.x - start.x;
        const dy = desktop.pet.?.y - start.y;
        try std.testing.expect(dx > 300 and @sqrt(dx * dx + dy * dy) <= 0.6 * max_speed + 1e-8);
        try std.testing.expect(desktop.controller.idle_for < 1);
        for (31..121) |i| tick(3220 + i * 20, moved);
        try std.testing.expect(@abs(desktop.pet.?.x - desktop.cursor.x) < 65);
        try std.testing.expect(@abs(desktop.pet.?.y - desktop.cursor.y) < 30);
    }
}
test "volume, mute and animation switches remain independent" {
    settle();
    defer deinit();
    defer prefs.reset();
    var buffer: [8192]i16 = undefined;
    const sound = menuIndex(.sound);
    command(sound);
    try std.testing.expectEqual(false, checked(sound).?);
    input(.volume, test_mouse, 0, 1200);
    for (0..18) |i| tick(1200 + i * 20, test_mouse);
    mix(&buffer);
    try std.testing.expect(std.mem.allEqual(i16, &buffer, 0));
    try std.testing.expect(desktop.pet.?.pose.fx.meow > 0.85 and desktop.pet.?.pose.fx.loud == 0);
    command(sound);
    try std.testing.expectEqual(true, checked(sound).?);
    input(.volume, test_mouse, 1, 1600);
    tick(1600, test_mouse);
    mix(&buffer);
    try std.testing.expect(!std.mem.allEqual(i16, &buffer, 0));
    try std.testing.expect(!desktop.typing.busy());
    prefs.actions[9] = false;
    key(.left, test_mouse, 1620);
    tick(1620, test_mouse);
    try std.testing.expect(!desktop.typing.busy());
    prefs.actions[5] = false;
    input(.scroll, test_mouse, 120, 1640);
    tick(1640, test_mouse);
    try std.testing.expect(desktop.controller.anim.clip != .roll);
    prefs.actions[5] = true;
    input(.scroll, test_mouse, 120, 1660);
    tick(1660, test_mouse);
    try std.testing.expectEqual(Clip.roll, desktop.controller.anim.clip);
    try std.testing.expectEqual(Clip.meow, desktop.pet.?.state);
    try std.testing.expectEqual(-1, desktop.controller.wheel.direction);
    input(.horizontal_scroll, test_mouse, 120, 1680);
    tick(1680, test_mouse);
    try std.testing.expectEqual(1, desktop.controller.wheel.direction);
}
test "sound settings are published while the buddy is hidden" {
    settle();
    defer deinit();
    defer prefs.reset();
    command(1);
    prefs.muted = true;
    _ = frame(1200, test_bounds, test_mouse);
    try std.testing.expect(audio.muted());
    prefs.muted = false;
    _ = frame(1220, test_bounds, test_mouse);
    try std.testing.expect(!audio.muted());
}
test "desktop spans negative coordinates, hides and restores, and keeps distant yarn and cat visible together" {
    settle();
    defer deinit();
    const first = frame(1200, test_bounds, test_mouse);
    try std.testing.expect(first.x < 0);
    try std.testing.expect(first.pixels.len < canvas.size * canvas.size);
    try std.testing.expect(std.mem.countScalar(u32, first.pixels, 0xff291911) > 200);
    command(1);
    try std.testing.expectEqual(0, frame(1220, test_bounds, test_mouse).width);
    try std.testing.expectEqual(0, desktop.pixels.len);
    command(0);
    command(2);
    tick(1240, test_mouse);
    try std.testing.expect(desktop.has_yarn);
    const far = Point{ .x = 730, .y = 550 };
    for (1..180) |i| tick(1240 + i * 20, far);
    const both = frame(4840, test_bounds, far);
    try std.testing.expect(both.x < 0 and both.x + both.width > 550);
    try std.testing.expect(std.mem.countScalar(u32, both.pixels, 0xff8900c4) > 10);
    try std.testing.expect(std.mem.countScalar(u32, both.pixels, 0xff291911) > 200);
    try std.testing.expectEqual(@as(usize, @intCast(both.width * both.height)), both.pixels.len);
    for (both.pixels) |p| {
        const alpha = p >> 24;
        try std.testing.expect((p & 255) <= alpha and ((p >> 8) & 255) <= alpha and ((p >> 16) & 255) <= alpha);
    }
    // A native bitmap may have extra space at the end of each row.
    const Padded = struct {
        pixels: []u32,
        fn acquire(self: @This(), w: usize, _: usize) !Buffer {
            return .{ .pixels = self.pixels, .stride = w + 37 };
        }
    };
    const width: usize = @intCast(both.width);
    const height: usize = @intCast(both.height);
    const pixels = try std.testing.allocator.alloc(u32, (width + 37) * height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0xffffffff);
    const area = try desktop.paint(4840, Padded{ .pixels = pixels }, null);
    try std.testing.expectEqual(both.x, area.x);
    try std.testing.expectEqual(both.y, area.y);
    for (0..height) |row| {
        try std.testing.expectEqualSlices(u32, both.pixels[row * width ..][0..width], pixels[row * (width + 37) ..][0..width]);
    }
    // Compare the two compact layers in screen coordinates against the
    // single-surface host. They must cover the exact same pixels.
    const Split = struct {
        pixels: []u32,
        stride: usize,
        origin: Point,
        used: bool = false,

        fn draw(self: *@This(), yarn: *const thread.Yarn, rect: Bounds, bounds: Bounds, _: u64) bool {
            self.used = true;
            const x: usize = @intCast(rect.x + bounds.x - self.origin.x);
            const y: usize = @intCast(rect.y + bounds.y - self.origin.y);
            yarn.draw(self.pixels[y * self.stride + x ..], self.stride, @intCast(rect.height), @floatFromInt(rect.x), @floatFromInt(rect.y));
            return true;
        }
    };
    const combined = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(combined);
    @memset(combined, 0);
    var split = Split{ .pixels = combined, .stride = width, .origin = .{ .x = both.x, .y = both.y } };
    var cat = Desktop{};
    defer cat.release();
    const rect = try desktop.paint(4840, &cat, &split);
    try std.testing.expect(split.used);
    try std.testing.expect(cat.pixels.len < desktop.pixels.len);
    const offset = @as(usize, @intCast(rect.y - both.y)) * width + @as(usize, @intCast(rect.x - both.x));
    const cat_width: usize = @intCast(rect.width);
    for (0..@intCast(rect.height)) |row| {
        @memcpy(combined[offset + row * width ..][0..cat_width], cat.pixels[row * cat_width ..][0..cat_width]);
    }
    try std.testing.expectEqualSlices(u32, both.pixels, combined);
    const big = desktop.pixels.len;
    _ = try desktop.acquire(canvas.size, canvas.size);
    try std.testing.expect(desktop.pixels.len < big);
}
test "Hide yarn cancels a drag, preserves the buddy and allows spawning again" {
    settle();
    defer deinit();
    command(menuIndex(.spawn));
    tick(1200, test_mouse);
    const center = desktop.yarn.center();
    command(menuIndex(.drag));
    tick(1220, test_mouse);
    try std.testing.expect(desktop.yarn.automatic_hold);
    command(menuIndex(.hide_yarn));
    const cat = frame(1240, test_bounds, test_mouse);
    try std.testing.expect(desktop.visible and !desktop.has_yarn);
    try std.testing.expect(!desktop.yarn.held and !desktop.yarn.automatic_hold);
    try std.testing.expect(std.mem.countScalar(u32, cat.pixels, 0xff291911) > 200);
    try std.testing.expectEqual(0, std.mem.countScalar(u32, cat.pixels, 0xff8900c4));
    command(menuIndex(.spawn));
    tick(1260, test_mouse);
    try std.testing.expect(desktop.has_yarn);
    try std.testing.expectEqual(center, desktop.yarn.center());
    command(menuIndex(.hide));
    command(menuIndex(.hide_yarn));
    try std.testing.expect(!desktop.visible and !desktop.has_yarn);
    command(menuIndex(.spawn));
    command(menuIndex(.hide_yarn));
    tick(1280, test_mouse);
    try std.testing.expect(!desktop.has_yarn);
}
test "thread follows the grip, double tap rewinds at the end, automatic drag releases" {
    settle();
    defer deinit();
    command(2);
    tick(1200, test_mouse);
    const center = desktop.yarn.center();
    const ball = Point{ .x = rounded(center.x) + test_bounds.x, .y = rounded(center.z) + test_bounds.y };
    input(.left_down, ball, 0, 1220);
    tick(1220, ball);
    try std.testing.expect(desktop.yarn.pending and !desktop.yarn.held);
    var cursor = ball;
    for (1..60) |i| {
        cursor.x += 8;
        tick(1220 + 20 * i, cursor);
    }
    try std.testing.expect(desktop.yarn.held and desktop.yarn.unwound > 0);
    input(.left_up, cursor, 0, 2420);
    tick(2420, cursor);
    try std.testing.expect(!desktop.yarn.held);
    const tip = desktop.yarn.ball.tail[desktop.yarn.ball.tail_len - 1];
    const end = Point{ .x = rounded(tip.x) + test_bounds.x, .y = rounded(tip.z * thread.elev_sin) + test_bounds.y };
    for ([_]u64{ 2440, 2560 }) |ms| {
        input(.left_down, end, 0, ms);
        input(.left_up, end, 0, ms + 5);
        tick(ms + 5, end);
    }
    try std.testing.expect(desktop.yarn.rewind != null);
    for (1..75) |i| tick(2565 + i * 20, end);
    try std.testing.expect(desktop.yarn.rewind == null and desktop.yarn.ball.r == 17);
    try std.testing.expect(desktop.yarn.ball.x > center.x + 100);
    command(3);
    tick(4100, end);
    try std.testing.expect(desktop.yarn.automatic_hold);
    for (1..175) |i| tick(4100 + i * 20, end);
    try std.testing.expect(!desktop.yarn.held and desktop.yarn.unwound > 0);
    command(4);
    tick(7600, end);
    try std.testing.expect(desktop.yarn.rewind != null);
}
test "idle sitting precedes configured sleep and movement wakes the cat" {
    prefs.timeout = 9;
    prefs.pounce_chance = 0;
    prefs.groom_chance = 0;
    prefs.knead_chance = 0;
    defer prefs.reset();
    settle();
    defer deinit();
    for (60..360) |i| tick(i * 20, test_mouse);
    try std.testing.expectEqual(Clip.sit, desktop.pet.?.state);
    for (360..690) |i| tick(i * 20, test_mouse);
    try std.testing.expectEqual(Clip.sit, desktop.pet.?.state);
    for (690..810) |i| tick(i * 20, test_mouse);
    try std.testing.expectEqual(Clip.sleep, desktop.pet.?.state);
    tick(16200, .{ .x = -840, .y = 400 });
    try std.testing.expect(desktop.pet.?.state != .sleep);
}
test "both prop handoffs wait for free paws and the keyboard toggle works while listening" {
    defer prefs.reset();
    var d: Desktop = .{};
    d.accessories(0, 0.02, true);
    d.typing.press(20, .{}, -1, .left);
    for (1..50) |i| d.accessories(@floatFromInt(i * 20), 0.02, true);
    try std.testing.expect(d.typing.position == 0 and d.typing.pending == .left);
    for (50..70) |i| d.accessories(@floatFromInt(i * 20), 0.02, true);
    try std.testing.expect(d.typing.position > 0 and d.headphones.position == 1);
    d.accessories(1500, 0.02, false);
    try std.testing.expectEqual(1, d.headphones.position);
    d.accessories(2200, 0.02, true);
    try std.testing.expect(d.typing.position == 1 and d.headphones.position == 1);
    prefs.actions[9] = false;
    d.accessories(2300, 0.02, true);
    d.accessories(3000, 0.02, true);
    try std.testing.expect(!d.typing.busy() and d.headphones.position == 1);
    d.accessories(3020, 0.02, false);
    try std.testing.expect(d.headphones.position < 1);
}
test "idle side follows the latest horizontal approach" {
    defer prefs.reset();
    prefs.pounce_chance = 0;
    prefs.groom_chance = 0;
    prefs.knead_chance = 0;
    init();
    defer deinit();
    tick(0, test_mouse);
    const left = Point{ .x = -1500, .y = 420 };
    for (0..360) |i| tick(1200 + i * 20, left);
    try std.testing.expectEqual(Clip.sit, desktop.pet.?.state);
    const left_offset = desktop.pet.?.x - desktop.cursor.x;
    deinit();
    init();
    tick(0, test_mouse);
    const right = Point{ .x = -650, .y = 420 };
    for (0..360) |i| tick(1200 + i * 20, right);
    try std.testing.expectEqual(Clip.sit, desktop.pet.?.state);
    const right_offset = desktop.pet.?.x - desktop.cursor.x;
    try std.testing.expect(left_offset > 10);
    try std.testing.expect(right_offset < -10);
}

test "a slow mouse still dismisses the board and reduced motion respects the wait" {
    settle();
    defer deinit();
    defer setReducedMotion(false);
    setReducedMotion(true);
    key(.right, test_mouse, 1200);
    tick(1200, test_mouse);
    try std.testing.expectEqual(1, desktop.typing.position);
    var p = test_mouse;
    for (1..8) |n| {
        p.x -= 1;
        tick(1200 + 20 * n, p);
    }
    tick(1969, p);
    try std.testing.expect(desktop.typing.busy());
    tick(1970, p);
    try std.testing.expect(!desktop.typing.busy());
}

test "all tray animations are dispatched and render a visible native frame" {
    var count: usize = 0;
    for (menu, 0..) |item, index| {
        if (item.action != .animation) continue;
        count += 1;
        settle();
        defer deinit();
        command(index);
        var played = false;
        for (0..135) |i| {
            const now = 1200 + i * 20;
            const snapshot = frame(now, test_bounds, test_mouse);
            if (desktop.pet.?.state == item.action.animation) {
                try std.testing.expect(std.mem.countScalar(u32, snapshot.pixels, 0xff291911) > 200);
                played = true;
                break;
            }
        }
        if (!played) std.debug.print("Tray command did not play {s}\n", .{item.label});
        try std.testing.expect(played);
    }
    try std.testing.expectEqual(15, count);
}
