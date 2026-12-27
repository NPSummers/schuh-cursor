const std = @import("std");
const poses = @import("pose.zig");
const sk = @import("skeleton.zig");
const body = @import("body.zig");
const details = @import("details.zig");
const Canvas = @import("canvas.zig").Canvas;
const Typing = @import("typing.zig").Typing;
const Sample = @import("typing.zig").Sample;
const headphones = @import("headphones.zig");
pub var reduced_motion = false;
pub var preview_wearing = false;
pub const releaseGrid = body.release;

pub fn draw(c: *Canvas, sample: Sample, outline: f64, shadow: bool, view: [4]f64) void {
    var adjusted: poses.Pose = undefined;
    const p = if (sample.headphones > 0 and sample.headphones < 1) blk: {
        adjusted = headphones.reach(sample.pose, sample.headphones);
        break :blk &adjusted;
    } else &sample.pose;
    const mesh = sk.solve(p.*);
    if (!body.build(&mesh, p)) return;
    if (shadow) body.shadow(c, p);
    details.effects(c, &mesh, p, false, view);
    const phones = headphones.Pair.from(&mesh, sample.headphones);
    if (phones) |set| if (outline > 0) set.border(c, outline);
    body.draw(c, &mesh, outline, sample.board, phones != null);
    details.face(c, &mesh, p, body.depth);
    if (phones) |set| set.draw(c);
    details.effects(c, &mesh, p, true, view);
}

// Match the 248 x 146 reference canvas, including its slight horizontal
// stretch when the preferences window lays it out in a wider grid cell.
const Preview = [248 * 146]u32;
var animated: ?*Preview = null;
var outline_image: ?*Preview = null;
var cached_outline: f32 = -1;
var cached_wearing = false;

pub fn releasePreview() void {
    // A preview may have grown the grid or created it while the buddy
    // was hidden. Let the next desktop pose choose its own size.
    if (animated != null or outline_image != null or mini_cache.outline >= 0) releaseGrid();
    releaseMini();
    if (animated) |image| std.heap.page_allocator.destroy(image);
    animated = null;
    if (outline_image) |image| std.heap.page_allocator.destroy(image);
    outline_image = null;
    cached_outline = -1;
}

// Cache a single loop of each visible action. Only the painted rectangle of
// each frame is retained, at the row's actual resolution and with its alpha.
// The UI thread owns the desktop canvas and this lazy cache.
const canvas = @import("canvas.zig");
const typing_index = std.meta.fields(poses.Clip).len;
const fixed_index = typing_index + 1;
const MiniFrame = struct {
    pixels: []const u32,
    x: i32,
    y: i32,
    width: usize,

    fn paint(self: MiniFrame, dest: []u32, stride: usize, left: i32, top: i32, w: i32, h: i32) void {
        const x = left + @divTrunc(w, 2) + self.x;
        const y = top + @divTrunc(h * 5, 6) + self.y;
        const x0 = @max(0, left, x);
        const y0 = @max(0, top, y);
        const x1 = @min(@as(i32, @intCast(stride)), left + w, x + @as(i32, @intCast(self.width)));
        const y1 = @min(@as(i32, @intCast(dest.len / stride)), top + h, y + @as(i32, @intCast(self.pixels.len / self.width)));
        if (x0 >= x1 or y0 >= y1) return;
        const len: usize = @intCast(x1 - x0);
        var src: usize = @as(usize, @intCast(y0 - y)) * self.width + @as(usize, @intCast(x0 - x));
        for (@intCast(y0)..@intCast(y1)) |dy| {
            const i = dy * stride + @as(usize, @intCast(x0));
            for (dest[i..][0..len], self.pixels[src..][0..len]) |*pixel, fg| pixel.* = canvas.over(pixel.*, fg);
            src += self.width;
        }
    }
};
const MiniCache = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    clips: [fixed_index + 1][]?MiniFrame = @splat(&.{}),
    outline: f32 = -1,
    reduced: bool = false,
    wearing: bool = false,
};
var mini_cache = MiniCache{};

fn releaseMini() void {
    mini_cache.arena.deinit();
    mini_cache = .{};
}

pub fn mini(dest: []u32, stride: usize, left: i32, top: i32, w: i32, h: i32, clip: []const u8, elapsed_ms: u64, outline: f32) void {
    if (w <= 0 or h <= 0 or stride == 0 or top + h <= 0 or left + w <= 0 or left >= stride or top >= dest.len / stride) return;
    const fixed = std.mem.eql(u8, clip, "outline");
    const typing = std.mem.eql(u8, clip, "typing");
    const name = std.meta.stringToEnum(poses.Clip, clip) orelse .idle;
    const index = if (fixed) fixed_index else if (typing) typing_index else @as(usize, @intFromEnum(name));
    const duration: u64 = if (typing) 3400 else @intFromFloat(@round(poses.duration(name) * 1000));
    const count = if (fixed or reduced_motion) 1 else (duration * 15 + 999) / 1000;
    const frame = elapsed_ms % duration * count / duration;
    if (mini_cache.outline != outline or mini_cache.reduced != reduced_motion or mini_cache.wearing != preview_wearing) {
        releaseMini();
        mini_cache.outline = outline;
        mini_cache.reduced = reduced_motion;
        mini_cache.wearing = preview_wearing;
    }
    const allocator = mini_cache.arena.allocator();
    const slots = &mini_cache.clips[index];
    if (slots.len == 0) {
        slots.* = allocator.alloc(?MiniFrame, @intCast(count)) catch return;
        @memset(slots.*, null);
    }
    const slot = &slots.*[@intCast(frame)];
    if (slot.* == null) {
        // Leave room for the hearts above a turn and impact marks below
        // swatting paws. Keep each clip's ground line fixed throughout.
        const scale: f64 = if (fixed) 0.76 else switch (name) {
            .pounce => 0.365,
            .purr360 => 0.37,
            .pawLeft, .pawRight, .pawBoth => 0.38,
            .roll, .sleep, .run => 0.44,
            else => 0.41,
        };
        const dy: i32 = switch (name) {
            .purr360 => 2,
            .pawLeft, .pawRight, .pawBoth => -2,
            .run, .spinFall => -1,
            else => if (typing or fixed) -1 else 0,
        };
        var c = Canvas.init(scale);
        const sample = previewSample(clip, frame * duration / count);
        draw(&c, sample, outline, false, .{ -76, -94, 76, 17 });
        if (name == .pounce) previewPointer(&c);
        const ink = Canvas.bounds();
        if (ink[2] <= ink[0] or ink[3] <= ink[1]) return;
        const width: usize = @intCast(ink[2] - ink[0]);
        const height: usize = @intCast(ink[3] - ink[1]);
        const data = allocator.alloc(u32, width * height) catch return;
        c.copyRect(data, width, @intCast(ink[0]), @intCast(ink[1]), width, height);
        slot.* = .{
            .pixels = data,
            .width = width,
            .x = ink[0] - canvas.origin_x - @as(i32, if (fixed) 9 else 0),
            .y = ink[1] - canvas.origin_y + dy,
        };
    }
    slot.*.?.paint(dest, stride, left, top, w, h);
}

pub fn preview(pixels: []u32, width: usize, left: i32, top: i32, w: i32, h: i32, clip: []const u8, elapsed_ms: u64, outline: f32) void {
    if (w <= 0 or h <= 0 or top + h <= 0 or top >= pixels.len / width) return;
    // Only the outline slider changes the seated preview. Keep its source
    // pixels while the panel is open, even when resizing or scrolling.
    const fixed = std.mem.eql(u8, clip, "outline");
    const slot = if (fixed) &outline_image else &animated;
    if (slot.* == null) slot.* = std.heap.page_allocator.create(Preview) catch return;
    const image = slot.*.?;
    if (!fixed or cached_outline != outline or cached_wearing != preview_wearing) {
        drawPreview(image, clip, elapsed_ms, outline);
        if (fixed) {
            cached_outline = outline;
            cached_wearing = preview_wearing;
        }
    }
    scalePreview(image, pixels, width, left, top, w, h);
}

pub fn previewSample(clip: []const u8, elapsed_ms: u64) Sample {
    var p = poses.sample(.sit, 0.15, -0.42);
    p.root.yaw = -0.42;
    var board: ?@import("typing.zig").Board = null;
    if (std.mem.eql(u8, clip, "headphones")) {
        const cycle: f64 = @floatFromInt(elapsed_ms % 5200);
        p = poses.sample(.sit, cycle / 5200, -0.55);
        p.root.yaw = -0.55;
        p.head.yaw = 0.13 + 0.26 * @sin(cycle * 2 * std.math.pi / 5200);
        return .{ .pose = p, .headphones = if (reduced_motion) 1 else headphones.demo(cycle) };
    } else if (std.mem.eql(u8, clip, "typing")) {
        const cycle = if (reduced_motion) 0 else elapsed_ms % 3400;
        const t: f64 = @floatFromInt(cycle);
        var typing = Typing{};
        const demo = [_]@import("keyboard.zig").Side{ .left, .right, .right, .left, .left, .right, .left, .left, .both, .right, .left };
        for (0..@min(demo.len, cycle / 180 + 1)) |i| {
            const time: f64 = @floatFromInt(i * 180);
            if (i == 5) typing.advance(800, true);
            typing.press(time, p, -1, demo[i]);
        }
        typing.advanceWithMotion(t, true, reduced_motion);
        if (t > 1900) {
            typing.moved(1900);
            if (t >= 2550) typing.advance(2550, true);
            typing.advance(t, true);
        }
        if (typing.busy()) {
            const sample = typing.sample(t);
            p = sample.pose;
            board = sample.board;
        }
    } else if (!std.mem.eql(u8, clip, "outline")) {
        const name = std.meta.stringToEnum(poses.Clip, clip) orelse .idle;
        const phase = if (reduced_motion) 0.42 else @mod(@as(f64, @floatFromInt(elapsed_ms)) / 1000 / poses.duration(name), 1);
        const yaw: f64 = switch (name) {
            .pounce => pounce_yaw,
            .groom, .groomTurn, .groomDeep, .knead => -0.82,
            else => -0.42,
        };
        p = poses.sample(name, phase, yaw);
        p.root.yaw += yaw;
    }
    return .{ .pose = p, .board = board, .headphones = if (preview_wearing) 1 else 0 };
}

const pounce_yaw = -1.0;

// Only the settings previews need a stand-in for the system pointer.
fn previewPointer(c: *Canvas) void {
    const at = @import("pounce.zig").previewTarget(pounce_yaw);
    const unit = @max(1, 0.55 / c.scale);
    c.begin();
    c.move(at.x, at.y);
    for ([_][2]f64{ .{ 0, 11 }, .{ 3, 8 }, .{ 6, 14 }, .{ 8, 13 }, .{ 5, 7 }, .{ 9, 7 } }) |pt|
        c.line(at.x + pt[0] * unit, at.y + pt[1] * unit);
    c.close();
    c.fill(0xffffff);
    c.stroke(0x221a29, @max(1, 0.9 / c.scale));
}

fn drawPreview(image: *Preview, clip: []const u8, elapsed_ms: u64, outline: f32) void {
    var c = Canvas.init(1.25);
    draw(&c, previewSample(clip, elapsed_ms), outline, false, .{ -99.2, -98.4, 99.2, 18.4 });
    if (std.mem.eql(u8, clip, "pounce")) previewPointer(&c);
    @memset(image, 0xffaeb3bb);
    c.blit(image, 248, 124, 123, .{ 0, 0, 248, 146 });
}

fn scalePreview(preview_pixels: *const Preview, pixels: []u32, width: usize, left: i32, top: i32, w: i32, h: i32) void {
    const height: i32 = @intCast(pixels.len / width);
    const stride: i32 = @intCast(width);
    const x0 = @max(0, left);
    const x1 = @min(stride, left + w);
    if (x0 >= x1) return;
    // Every row uses the same horizontal samples and weights.
    var columns: [268]struct { x: u8, next: u8, weight: u8 } = undefined;
    var start = x0;
    while (start < x1) : (start += columns.len) {
        const strip = columns[0..@min(columns.len, @as(usize, @intCast(x1 - start)))];
        for (strip, 0..) |*column, i| {
            const x = (@as(f64, @floatFromInt(start - left + @as(i32, @intCast(i)))) + 0.5) * 248 / @as(f64, @floatFromInt(w)) - 0.5;
            const sx: u8 = @intFromFloat(@max(0, x));
            column.* = .{ .x = sx, .next = @min(247, sx + 1), .weight = @intFromFloat((x - @floor(x)) * 256) };
        }
        for (@intCast(@max(0, top))..@intCast(@min(top + h, height))) |row| {
            const y = (@as(f64, @floatFromInt(@as(i32, @intCast(row)) - top)) + 0.5) * 146 / @as(f64, @floatFromInt(h)) - 0.5;
            const sy: usize = @intFromFloat(@max(0, y));
            const fy: u32 = @intFromFloat(@max(0, y - @floor(y)) * 256);
            const a = preview_pixels[sy * 248 ..][0..248];
            const b = preview_pixels[@as(usize, @min(145, sy + 1)) * 248 ..][0..248];
            const dest = pixels[row * width + @as(usize, @intCast(start)) ..][0..strip.len];
            for (dest, strip) |*pixel, col| {
                pixel.* = lerp(lerp(a[col.x], a[col.next], col.weight), lerp(b[col.x], b[col.next], col.weight), fy);
            }
        }
    }
}
fn lerp(a: u32, b: u32, t: u32) u32 {
    const rb = ((a & 0xff00ff) * (256 - t) + (b & 0xff00ff) * t) >> 8;
    const g = ((a & 0xff00) * (256 - t) + (b & 0xff00) * t) >> 8;
    return 0xff000000 | (rb & 0xff00ff) | (g & 0xff00);
}
test "miniatures preserve the row background, animate, and reuse one loop" {
    defer releasePreview();
    const bg = 0xff234567;
    var image: [80 * 60]u32 = @splat(bg);
    mini(&image, 80, 6, 6, 68, 48, "walk", 0, 2);
    const first = std.hash.Wyhash.hash(0, std.mem.asBytes(&image));
    try std.testing.expectEqual(bg, image[6 * 80 + 6]);
    try std.testing.expect(std.mem.countScalar(u32, &image, 0xff291911) > 24);
    const walk = @intFromEnum(poses.Clip.walk);
    const ptr = mini_cache.clips[walk][0].?.pixels.ptr;
    @memset(&image, bg);
    mini(&image, 80, 6, 6, 68, 48, "walk", 190, 2);
    try std.testing.expect(first != std.hash.Wyhash.hash(0, std.mem.asBytes(&image)));
    @memset(&image, bg);
    mini(&image, 80, 6, 6, 68, 48, "walk", 720, 2);
    try std.testing.expectEqual(first, std.hash.Wyhash.hash(0, std.mem.asBytes(&image)));
    try std.testing.expectEqual(ptr, mini_cache.clips[walk][0].?.pixels.ptr);
    mini(&image, 80, -32, -12, 68, 48, "typing", 1500, 4);
    try std.testing.expectEqual(0, mini_cache.clips[walk].len);
    try std.testing.expect(mini_cache.clips[typing_index].len > 1);
    reduced_motion = true;
    defer reduced_motion = false;
    mini(&image, 80, 0, 0, 68, 48, "typing", 0, 4);
    try std.testing.expectEqual(1, mini_cache.clips[typing_index].len);
    releasePreview();
    try std.testing.expectEqual(0, mini_cache.arena.queryCapacity());
}

test "miniature outline is seated, isolated from idle, clipped, and responds to the slider" {
    defer releasePreview();
    var image: [96 * 80]u32 = @splat(0);
    mini(&image, 96, 0, 0, 96, 80, "outline", 0, 0);
    const bare = std.hash.Wyhash.hash(0, std.mem.asBytes(&image));
    @memset(&image, 0);
    mini(&image, 96, 0, 0, 96, 80, "outline", 0, 4);
    try std.testing.expect(bare != std.hash.Wyhash.hash(0, std.mem.asBytes(&image)));
    try std.testing.expect(std.mem.countScalar(u32, &image, 0xfff6f6f3) > 30);
    @memset(&image, 0);
    mini(&image, 96, 36, 20, 24, 20, "idle", 0, 4);
    for (image, 0..) |pixel, i| {
        if (i % 96 < 36 or i % 96 >= 60 or i / 96 < 20 or i / 96 >= 40) try std.testing.expectEqual(0, pixel);
    }
    try std.testing.expect(mini_cache.clips[fixed_index][0] != null);
}

test "every demo draws the rig, with clipping above and below the panel" {
    defer releasePreview();
    var buf: [268 * 134]u32 = undefined;
    inline for (std.meta.fields(poses.Clip)) |field| {
        @memset(&buf, 0);
        preview(&buf, 268, 0, 0, 268, 134, field.name, 330, 2.35);
        try std.testing.expect(std.mem.countScalar(u32, &buf, 0xff291911) > 150);
    }
    preview(&buf, 268, 0, -12, 268, 134, "outline", 0, 0);
    preview(&buf, 268, 0, 1, 268, 134, "typing", 1130, 2);
    try std.testing.expect(std.mem.countScalar(u32, &buf, 0xff777c80) > 3);
}

test "outline preview stays independent of animation and refreshes with the slider" {
    defer releasePreview();
    var buf: Preview = undefined;
    preview(&buf, 248, 0, 0, 248, 146, "outline", 0, 0);
    const bare = std.hash.Wyhash.hash(0, std.mem.asBytes(&buf));
    preview(&buf, 248, 0, 0, 248, 146, "typing", 1200, 0);
    preview(&buf, 248, 0, 0, 248, 146, "outline", 1200, 0);
    try std.testing.expectEqual(bare, std.hash.Wyhash.hash(0, std.mem.asBytes(&buf)));
    preview(&buf, 248, 0, 0, 248, 146, "outline", 1210, 4);
    try std.testing.expect(bare != std.hash.Wyhash.hash(0, std.mem.asBytes(&buf)));
    releasePreview();
    try std.testing.expect(outline_image == null and animated == null);
}

test "headphones follow every clip, work with typing and obey the outline" {
    defer releasePreview();
    preview_wearing = true;
    defer preview_wearing = false;
    var pixels: Preview = undefined;
    for (std.enums.values(poses.Clip)) |clip| {
        const sample = previewSample(@tagName(clip), 340);
        try std.testing.expectEqual(1, sample.headphones);
        drawPreview(&pixels, @tagName(clip), 340, 0);
        try std.testing.expect(std.mem.countScalar(u32, &pixels, 0xff303137) > 2);
        // Effects such as the sleep lettering have their own white edge.
        // Adding a headset at width zero must not introduce any new one.
        preview_wearing = false;
        var original: Preview = undefined;
        drawPreview(&original, @tagName(clip), 340, 0);
        preview_wearing = true;
        for (pixels, original) |wearing, plain| {
            if (wearing == 0xfff6f6f3) try std.testing.expectEqual(plain, wearing);
        }
    }
    drawPreview(&pixels, "typing", 1200, 2.35);
    try std.testing.expect(std.mem.countScalar(u32, &pixels, 0xff303137) > 3);
    try std.testing.expect(std.mem.countScalar(u32, &pixels, 0xff777c80) > 3);
    const sample = previewSample("headphones", 1700);
    try std.testing.expect(sample.headphones == 1 and previewSample("headphones", 5000).headphones == 0);
    var bare: Preview = undefined;
    drawPreview(&bare, "headphones", 1700, 0);
    try std.testing.expectEqual(0, std.mem.countScalar(u32, &bare, 0xfff6f6f3));
    drawPreview(&pixels, "headphones", 1700, 2.35);
    var border_near_cup: usize = 0;
    for (bare, pixels, 0..) |a, b, i| {
        if (a == 0xff303137 or a == 0xffa9adb4) {
            try std.testing.expect(a == b);
            if (pixels[i - 3] == 0xfff6f6f3 or pixels[i + 3] == 0xfff6f6f3) border_near_cup += 1;
        }
    }
    try std.testing.expect(border_near_cup > 1);
    reduced_motion = true;
    defer reduced_motion = false;
    try std.testing.expectEqual(1, previewSample("headphones", 0).headphones);
}

test "typing sticker expands outside cat and keyboard without a border over either solid" {
    defer releaseGrid();
    const edge = 0xfff6f6f3;
    const size = @import("canvas.zig").size;
    const Blit = struct {
        fn paint(sample: Sample, outline: f64, dest: []u32) void {
            @memset(dest, 0);
            var c = Canvas.init(1);
            draw(&c, sample, outline, false, .{ -128, -164, 128, 92 });
            c.blit(dest, size, 128, 164, .{ 0, 0, size, size });
        }
    };
    const bare = try std.testing.allocator.alloc(u32, size * size);
    defer std.testing.allocator.free(bare);
    const bordered = try std.testing.allocator.alloc(u32, size * size);
    defer std.testing.allocator.free(bordered);
    for ([_]f64{ -0.81, 0.81 }) |yaw| {
        var anchor = poses.sample(.idle, 0, yaw);
        anchor.root.yaw = yaw;
        var typing = Typing{};
        typing.press(0, anchor, yaw, .left);
        for ([_]f64{ 405, 510, 590, 800, 980, 1800 }) |now| {
            if (now == 1800) {
                typing.moved(990);
                typing.advance(1640, true);
            }
            typing.advance(now, true);
            const sample = typing.sample(now);
            try std.testing.expect(sample.board != null);
            Blit.paint(sample, 0, bare);
            Blit.paint(sample, 2.35, bordered);
            try std.testing.expectEqual(0, std.mem.countScalar(u32, bare, edge));
            var keyboard_border: usize = 0;
            for (bare, bordered, 0..) |a, b, i| {
                if (a >= 0xff000000) try std.testing.expect(b != edge);
                if (a == 0xff353739 and bordered[i + 2 * size] == edge) keyboard_border += 1;
            }
            try std.testing.expect(keyboard_border > 1);
        }
    }
}
