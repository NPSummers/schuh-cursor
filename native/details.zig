//! The tuxedo face uses decals on the ellipsoidal skull. Visibility is
//! evaluated per contour point so paws and ears can pass in front of it.
const std = @import("std");
const skeleton = @import("skeleton.zig");
const Canvas = @import("canvas.zig").Canvas;
const Pose = @import("pose.zig").Pose;
const Mesh = skeleton.Mesh;
const Vec = skeleton.Vec;
const project = skeleton.project;
const sin_elev = skeleton.sin_elev;
const cos_elev = skeleton.cos_elev;
const pi: f64 = std.math.pi;
const tau = 2 * pi;
const Pair = [2]f64;
const sides = [_]f64{ 1, -1 };
const ink = 0x050505;
const sticker = 0xf6f6f3;
const amber = 0xeab73c;
const head_scale = 0.8;

fn float(i: usize) f64 {
    return @floatFromInt(i);
}

fn clamp(value: f64, low: f64, high: f64) f64 {
    return if (value < low) low else @min(value, high);
}

fn lerp(a: f64, b: f64, t: f64) f64 {
    return a + (b - a) * t;
}

fn smooth(value: f64, low: f64, high: f64) f64 {
    const t = clamp((value - low) / (high - low), 0, 1);
    return t * t * (3 - 2 * t);
}

const Depth = *const fn (x: f64, y: f64, mask: u16) f64;
const Sample = struct { x: f64, y: f64, facing: f64, visible: bool };

const Decal = struct {
    mesh: *const Mesh,
    depth: Depth,
    tolerance: f64,
    center: Vec,
    right: Vec,
    up: Vec,

    fn surface(p: Vec) Vec {
        const r = skeleton.skull;
        const scaled = Vec.init(p.x / r.x, p.y / r.y, p.z / r.z);
        return p.scale(1 / scaled.len());
    }

    fn normal(p: Vec) Vec {
        const r = skeleton.skull;
        return Vec.init(p.x / (r.x * r.x), p.y / (r.y * r.y), p.z / (r.z * r.z));
    }

    fn init(mesh: *const Mesh, depth: Depth, az: f64, el: f64, tolerance: f64) Decal {
        const center = surface(Vec.init(@sin(az) * @cos(el), @sin(el), @cos(az) * @cos(el)));
        const n = normal(center).unit();
        const right = Vec.init(n.z, 0, -n.x).unitOr(Vec.init(1, 0, 0));
        return .{ .mesh = mesh, .depth = depth, .tolerance = tolerance, .center = center, .right = right, .up = n.cross(right) };
    }

    fn at(self: Decal, x: f64, y: f64) Sample {
        const p = surface(self.center.add(self.right.scale(x)).add(self.up.scale(y)));
        const n = normal(p);
        const world_normal = self.mesh.headAxes.apply(n);
        const facing = (world_normal.y * sin_elev + world_normal.z * cos_elev) / n.len() / head_scale;
        const pos = project(self.mesh.hp(p.x, p.y, p.z));
        return .{
            .x = pos.x,
            .y = pos.y,
            .facing = facing,
            .visible = facing > 0.06 and self.depth(pos.x, pos.y, 1 << 6) < pos.depth + self.tolerance,
        };
    }

    fn eye(self: Decal, x: f64, y: f64, side: f64) Sample {
        return self.at(x, y * 0.48 + x * side * 0.13);
    }
};

fn strokeDecal(c: *Canvas, samples: []const Sample, closed: bool, width: f64, min_width: f64, rgb: u32) void {
    var visible: usize = 0;
    var facing: f64 = 0;
    var start: usize = 0;
    for (samples, 0..) |point, i| {
        if (point.visible) {
            visible += 1;
            facing += point.facing;
        } else if (closed) {
            // Start on a gap to keep the visible part continuous around point 0.
            start = i;
        }
    }
    if (visible < 2) return;
    c.begin();
    var pen_down = false;
    for (0..samples.len) |i| {
        const point = samples[(start + i) % samples.len];
        if (point.visible) {
            if (pen_down) c.line(point.x, point.y) else c.move(point.x, point.y);
        }
        pen_down = point.visible;
    }
    if (closed and visible == samples.len) c.close();
    const scale = 0.45 + 0.55 * clamp(facing / float(visible) * 1.15, 0, 1);
    c.stroke(rgb, @max(min_width, width * scale));
}

fn fillDecal(c: *Canvas, samples: []const Sample, rgb: u32, minimum: usize) void {
    var visible: usize = 0;
    c.begin();
    for (samples) |point| {
        if (!point.visible) continue;
        if (visible == 0) c.move(point.x, point.y) else c.line(point.x, point.y);
        visible += 1;
    }
    if (visible < minimum) return;
    c.close();
    c.fill(rgb);
}

fn drawNose(c: *Canvas, mesh: *const Mesh, pose: *const Pose, depth: Depth) void {
    const decal = Decal.init(mesh, depth, 0, -0.12, 0.6);
    const center = decal.at(0, 0);
    if (!center.visible) return;
    const alpha = c.alpha;
    defer c.alpha = alpha;
    c.alpha *= smooth(center.facing, 0.08, 0.3);
    const contour = [_]Pair{
        .{ -3.3, 0.65 }, .{ -2.9, 1.55 }, .{ -1.55, 2.15 }, .{ 0, 1.8 },   .{ 1.55, 2.15 },
        .{ 2.9, 1.55 },  .{ 3.3, 0.65 },  .{ 1.55, -0.85 }, .{ 0, -2.05 }, .{ -1.55, -0.85 },
    };
    var nose: [contour.len]Sample = undefined;
    for (contour, &nose) |local, *point| {
        point.* = decal.at(local[0], local[1]);
        if (!point.visible) break;
    } else {
        const last = nose[nose.len - 1];
        c.begin();
        c.move((last.x + nose[0].x) * 0.5, (last.y + nose[0].y) * 0.5);
        for (nose, 0..) |point, i| {
            const next = nose[(i + 1) % nose.len];
            c.quad(point.x, point.y, (point.x + next.x) * 0.5, (point.y + next.y) * 0.5);
        }
        c.close();
        c.fill(0xca7680);
    }
    if (pose.mouth.open > 0.12) return;
    const lip = decal.at(0, -4.2);
    strokeDecal(c, &.{ decal.at(0, -1.5), lip }, false, 0.75, 0.35, 0x9b6d62);
    for (sides) |side| {
        strokeDecal(c, &.{ lip, decal.at(1.4 * side, -4.3), decal.at(2.9 * side, -5), decal.at(4.4 * side, -6.4) }, false, 0.72, 0.35, 0x9b6d62);
    }
}

fn drawEye(c: *Canvas, mesh: *const Mesh, pose: *const Pose, depth: Depth, side: f64) void {
    const eye = pose.eyes;
    const decal = Decal.init(mesh, depth, side * 0.43 + clamp(eye.lookX, -1, 1) * 0.09, 0.17 + clamp(eye.lookY, -1, 1) * 0.09, 0.3);
    const opacity = smooth(decal.at(0, 0).facing, 0.08, 0.26);
    if (opacity <= 0) return;
    const alpha = c.alpha;
    defer c.alpha = alpha;
    c.alpha *= opacity;
    const min_width = 0.95 / c.scale;
    const high = c.scale > 3;
    const open = clamp(eye.open, 0, 1.25);
    const happy = clamp(eye.happy, 0, 1);
    const dizzy = clamp(eye.dizzy, 0, 1);
    const closed = @max(happy, 1 - smooth(open, 0.3, 0.55));
    var points: [45]Sample = undefined;
    if (dizzy > 0.5) {
        const count: usize = if (high) 44 else 30;
        for (0..count + 1) |i| {
            const t = float(i) / float(count);
            const angle = t * tau * 2.15 + eye.phase * side;
            const radius = 4.9 * (0.06 + 0.94 * t);
            points[i] = decal.eye(@cos(angle) * radius * side, @sin(angle) * radius, side);
        }
        strokeDecal(c, points[0 .. count + 1], false, 0.65 * 0.92, min_width, 0x291911);
        return;
    }
    const radius = 4.4 * lerp(1, 0.75, dizzy * 2);
    const h = @min(open, 1);
    const top = if (open > 1) open else if (h > 0.12) lerp(0.3, 1, (h - 0.12) / 0.88) else lerp(-0.5, 0.3, h / 0.12);
    const bottom = if (open > 1) -open else lerp(-0.5, -1, @min(1, h / 0.3));
    const tilt = 0.16 * smooth(h, 0, 0.3) * (1 - smooth(h, 0.45, 0.95)) * (1 - happy) * side;
    const offset = lerp(lerp(1.2, 0, h), -2, happy);
    const count: usize = if (high) 40 else 26;
    for (0..count) |i| {
        const angle = float(i) / float(count) * tau;
        const x = @cos(angle);
        const y = @sin(angle);
        const lid = if (y > 0) lerp(top, 0.62, happy) - tilt * x else -lerp(bottom, 0.62, happy);
        points[i] = decal.eye(x * radius * lerp(1, 1.04, @max(happy, 1 - h)), offset + radius * lid * y, side);
    }
    if (closed <= 0.5) fillDecal(c, points[0..count], 0x090707, 6);
    strokeDecal(c, points[0..count], true, 0.65 * lerp(1, 1.12, happy), min_width, 0x291911);
    if (h > 0.45 and closed < 0.5) {
        const shine = decal.eye(-0.8, 0.8, side);
        if (shine.visible) {
            c.begin();
            c.arc(shine.x, shine.y, 0.7, 0, tau);
            c.fill(0xefe5d3);
        }
    }
}

fn drawMouth(c: *Canvas, mesh: *const Mesh, pose: *const Pose, depth: Depth) void {
    const open = clamp(pose.mouth.open, 0, 1.15);
    if (open <= 0.03) return;
    const decal = Decal.init(mesh, depth, 0, -0.3, 0.6);
    const opacity = smooth(decal.at(0, 0).facing, 0.06, 0.24);
    if (opacity <= 0) return;
    const alpha = c.alpha;
    defer c.alpha = alpha;
    c.alpha *= opacity;
    const width = lerp(2.8, 8, @sqrt(@min(1, open)));
    const height = 12.5 * open;
    const offset = 3.2 - 1.6 * open;
    const count: usize = if (c.scale > 3) 36 else 22;
    var mouth: [36]Sample = undefined;
    var tongue: [36]Sample = undefined;
    for (0..count) |i| {
        const angle = float(i) / float(count) * tau;
        const x = @cos(angle) * width;
        const y = @sin(angle);
        mouth[i] = decal.at(x * (if (y < 0) 1 - 0.1 * y * y else 1), offset + y * (if (y > 0) 2.2 * open else height));
        const factor: f64 = if (y > 0) 0.26 else 0.2;
        tongue[i] = decal.at(x * 0.62, offset - height * 0.72 + y * height * factor);
    }
    fillDecal(c, mouth[0..count], 0x6b1420, 3);
    fillDecal(c, tongue[0..count], 0xf2878c, 3);
    if (open > 0.35) {
        for (sides) |side| {
            fillDecal(c, &.{
                decal.at(side * width * 0.74, 3.2 - 0.5 * open),
                decal.at(side * width * 0.34, 3.2 + 0.3 * open),
                decal.at(side * width * 0.52, 3.2 - 4.2 * open),
            }, 0xffffff, 3);
        }
    }
}

// Use the same fur mask and shadow as the coat. This keeps the raised
// mitten distinct from the cream muzzle without outlining dark fur.
fn drawWash(c: *Canvas, mesh: *const Mesh, amount: f64) void {
    const paw = if (mesh.legs[0].foot.y > mesh.legs[1].foot.y) mesh.legs[0].foot else mesh.legs[1].foot;
    const hand = project(paw);
    const head = project(mesh.head);
    const angle = std.math.atan2(head.y - hand.y, head.x - hand.x);
    const alpha = c.alpha;
    defer c.alpha = alpha;
    const clip = c.clip;
    c.clip = @import("body.zig").accessoryMask();
    defer c.clip = clip;
    c.alpha *= amount;
    c.begin();
    c.arc(hand.x, hand.y, 5.5, angle - 1.55, angle + 1.55);
    c.stroke(0xd2bfae, 1.1);
}

fn drawLick(c: *Canvas, mesh: *const Mesh, amount: f64, depth: Depth) void {
    const reach = clamp(amount, 0, 1);
    if (reach < 0.015) return;
    const lip = Decal.init(mesh, depth, 0, -0.3, 1);
    const start = lip.at(0, 0);
    if (!start.visible) return;
    const alpha = c.alpha;
    defer c.alpha = alpha;
    c.alpha *= smooth(reach, 0, 0.18) * smooth(start.facing, 0.06, 0.25);
    const tip = project(mesh.hp(0, lip.center.y - 4.3 * reach, lip.center.z + 4.2 * reach));
    const x = tip.x - start.x;
    const y = tip.y - start.y;
    const width = 2.15 / @max(1, @sqrt(x * x + y * y));
    const dx = y * width;
    const dy = -x * width;
    c.begin();
    c.move(start.x - dx, start.y - dy);
    c.quad(start.x, start.y - 1.8, start.x + dx, start.y + dy);
    c.line(tip.x + 0.9 * dx, tip.y + 0.9 * dy);
    c.cubic(tip.x + 0.9 * dx - dy, tip.y + 0.9 * dy + dx, tip.x - 0.9 * dx - dy, tip.y - 0.9 * dy + dx, tip.x - 0.9 * dx, tip.y - 0.9 * dy);
    c.close();
    c.fill(0xf2878c);
    c.stroke(0xb55865, 0.6);
    c.begin();
    c.move(start.x, start.y);
    c.line(start.x + 0.42 * x, start.y + 0.42 * y);
    c.stroke(0xd66775, 0.65);
}

// Two short creases open as the toes spread. Clip them to the cream coat.
fn toes(c: *Canvas, leg: skeleton.Leg, press: f64) void {
    if (press < 0.01 or c.scale < 0.7) return;
    const pad = project(leg.foot);
    const alpha = c.alpha;
    defer c.alpha = alpha;
    const clip = c.clip;
    defer c.clip = clip;
    c.clip = @import("body.zig").accessoryMask();
    c.alpha *= press;
    c.begin();
    for (sides) |side| {
        const x = pad.x + side * (1.4 + 0.5 * press);
        c.move(x, pad.y + 2.0);
        c.quad(x + 0.35 * side, pad.y + 3.0, x + side * 0.28, pad.y + 5.3);
    }
    c.stroke(0xc6ac99, 0.92);
}

pub fn face(c: *Canvas, mesh: *const Mesh, pose: *const Pose, depth: Depth) void {
    toes(c, mesh.legs[0], pose.legFL.press);
    toes(c, mesh.legs[1], pose.legFR.press);
    if (pose.fx.wash > 0) drawWash(c, mesh, pose.fx.wash);
    for (sides) |side| drawEye(c, mesh, pose, depth, side);
    drawNose(c, mesh, pose, depth);
    drawMouth(c, mesh, pose, depth);
    if (pose.mouth.lick > 0 and pose.mouth.open < 0.12) drawLick(c, mesh, pose.mouth.lick, depth);
}

// The speech bubble and lettering use the same pen strokes and seeded
// variations as the cat's animation. No font lookup or text rasterizer.
const Letter = struct {
    width: f64,
    rotation: f64,
    dy: f64,
    path: []const Pair,
    second: []const Pair = &.{},
};

const meow = [_]Letter{
    .{ .width = 10.6, .rotation = -7, .dy = 0.7, .path = &.{
        .{ 0.2, 10.3 }, .{ 0.9, 0.1 }, .{ 4.7, 6.6 }, .{ 8.5, -0.3 }, .{ 9.5, 10 },
    } },
    .{ .width = 6.6, .rotation = 4, .dy = -0.8, .path = &.{
        .{ 6.3, 0.2 }, .{ 0.5, 0 }, .{ 0, 9.8 }, .{ 6.6, 10.1 },
    }, .second = &.{ .{ -0.3, 5.1 }, .{ 5.3, 4.6 } } },
    .{ .width = 9.4, .rotation = -3, .dy = 0.5, .path = &.{
        .{ 5.4, -0.2 }, .{ 1.5, 0.9 }, .{ -0.1, 5.2 }, .{ 1.8, 9.4 }, .{ 5.2, 10.1 },
        .{ 8.8, 8 },    .{ 9.3, 4 },   .{ 7.3, 0.6 },  .{ 4, 0.1 },
    } },
    .{ .width = 12, .rotation = 6, .dy = -0.3, .path = &.{
        .{ 0, -0.2 }, .{ 2.8, 10.1 }, .{ 6, 2.6 }, .{ 8.9, 9.8 }, .{ 12.1, -0.6 },
    } },
    .{ .width = 1.2, .rotation = 9, .dy = -0.9, .path = &.{
        .{ 0.9, -0.9 }, .{ 0.4, 6.3 },
    }, .second = &.{ .{ 0.1, 9.7 }, .{ 0.4, 10 } } },
};

fn noise(seed: f64) f64 {
    const v = @sin(seed * 127.1 + 3.7) * 43758.5453;
    return (v - @floor(v)) * 2 - 1;
}

fn transform(x: f64, y: f64, angle: f64, scale: f64, point: Pair) Pair {
    const dx = point[0] * scale;
    const dy = point[1] * scale;
    return .{ x + dx * @cos(angle) - dy * @sin(angle), y + dx * @sin(angle) + dy * @cos(angle) };
}

fn drawLetter(c: *Canvas, index: usize, x: f64, y: f64, scale: f64, boil: f64) void {
    const letter = meow[index];
    const angle = (letter.rotation + 1.6 * noise(float(index) + boil)) * pi / 180;
    for ([_][]const Pair{ letter.path, letter.second }, 0..) |path, j| {
        if (path.len == 0) continue;
        var points: [9]Pair = undefined;
        for (path, 0..) |p, k| {
            const seed = float(index * 40 + j * 9 + k) + boil;
            points[k] = transform(x + letter.width * 0.5 * scale, y + letter.dy * scale, angle, scale, .{
                p[0] - letter.width * 0.5 + noise(seed) * 0.32,
                p[1] - 5 + noise(seed + 0.5) * 0.32,
            });
        }
        c.begin();
        c.move(points[0][0], points[0][1]);
        for (1..path.len) |k| {
            const a = points[k - 1];
            const b = points[k];
            if (index == 2) {
                // The O is the only rounded letter.
                if (k + 1 < path.len) {
                    const next = points[k + 1];
                    c.quad(b[0], b[1], (b[0] + next[0]) * 0.5, (b[1] + next[1]) * 0.5);
                } else c.line(b[0], b[1]);
            } else {
                const bend = 0.045 * noise(float(index * 7 + j * 3 + k));
                c.quad((a[0] + b[0]) * 0.5 - (b[1] - a[1]) * bend, (a[1] + b[1]) * 0.5 + (b[0] - a[0]) * bend, b[0], b[1]);
            }
        }
        c.stroke(ink, (2.45 + 0.35 * noise(float(index * 3 + j))) * scale);
    }
}

// Construct both edges from the tangents to taper the start and end of
// each ink line independently of the canvas stroke width.
fn inkLine(c: *Canvas, points: []const Pair, radius: []const f64) void {
    var other: [65]Pair = undefined;
    c.begin();
    for (points, 0..) |p, i| {
        const a = points[i -| 1];
        const b = points[@min(points.len - 1, i + 1)];
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const length = @sqrt(dx * dx + dy * dy);
        const f = radius[i] / (if (length > 0) length else 1);
        if (i == 0) c.move(p[0] - dy * f, p[1] + dx * f) else c.line(p[0] - dy * f, p[1] + dx * f);
        other[i] = .{ p[0] + dy * f, p[1] - dx * f };
    }
    var i = points.len;
    while (i > 0) {
        i -= 1;
        c.line(other[i][0], other[i][1]);
    }
    c.close();
    c.fill(ink);
    for ([_]usize{ 0, points.len - 1 }) |end| {
        c.begin();
        c.arc(points[end][0], points[end][1], radius[end], 0, tau);
        c.fill(ink);
    }
}

const Bubble = struct {
    x: f64,
    y: f64,
    rx: f64,
    ry: f64,
    phase: f64,
    jitter: f64,
    overlap: f64,
    width: f64,

    fn contour(b: Bubble, angle: f64, large: bool) Pair {
        const wave = 1 + b.jitter * (@sin(2 * angle + b.phase) * 0.5 + @sin(3 * angle + b.phase * 1.7) * 0.35 + @sin(5 * angle + b.phase * 2.3) * 0.18);
        var x = @cos(angle);
        var y = @sin(angle);
        if (large) {
            x = std.math.copysign(std.math.pow(f64, @abs(x), 0.86), x);
            y = std.math.copysign(std.math.pow(f64, @abs(y), 0.86), y);
        }
        return .{ b.x + x * b.rx * wave, b.y + y * b.ry * wave };
    }

    fn draw(b: Bubble, c: *Canvas, scale: f64) void {
        const large = b.rx > 9 * scale;
        const count: usize = if (large) 64 else 24;
        c.begin();
        for (0..count) |i| {
            const p = b.contour(-2.2 + float(i) / float(count) * tau, large);
            if (i == 0) c.move(p[0], p[1]) else c.line(p[0], p[1]);
        }
        c.close();
        c.fill(0xffffff);
        if (!large) c.stroke(0xffffff, b.width + 3 * scale);
        var points: [65]Pair = undefined;
        var radius: [65]f64 = undefined;
        for (0..count + 1) |i| {
            const t = float(i) / float(count);
            const p = b.contour(-2.2 + t * (tau + b.overlap), large);
            const drift = 1 + b.jitter * 1.5 * (smooth(t, 0.8, 1) - smooth(1 - t, 0.86, 1) * 0.5);
            points[i] = .{ lerp(b.x, p[0], drift), lerp(b.y, p[1], drift) };
            radius[i] = 0.5 * b.width * (0.8 + 0.3 * @sin(t * 9 + b.phase) * @sin(t * 4 + 1)) * (0.45 + 0.55 * smooth(@min(t, 1 - t), 0, 0.09));
        }
        inkLine(c, points[0 .. count + 1], radius[0 .. count + 1]);
    }
};

fn speech(c: *Canvas, mesh: *const Mesh, pose: *const Pose, view: [4]f64, alpha: f64) void {
    const loud = clamp(pose.fx.loud, 0, 1);
    const amount = clamp(pose.fx.meow, 0, 1);
    const count: usize = if (loud > 0.5) 5 else 4;
    const spacing = 3.1;
    const boil = pose.fx.boil * 31;
    const scale = lerp(0.72, 1, loud) * lerp(0.35, 1, amount);
    var width: f64 = -spacing;
    for (meow[0..count]) |letter| width += letter.width + spacing;
    const rx = (width * 0.5 + 10.5) * scale;
    const ry = 13.6 * scale;
    const head = project(mesh.head);
    const dir = clamp(mesh.headAxes.z.x / head_scale * 1.5, -1, 1);
    const x = clamp(head.x + dir * 24, view[0] + rx + 5, view[2] - rx - 5);
    const y = clamp(head.y - 53.5 - 4 * loud, view[1] + ry + 4.5, view[3]);
    const from = head.x + dir * 5;
    const tx = x + clamp((from - x) * 0.55, -rx * 0.62, rx * 0.62);
    const u = (tx - x) / rx;
    const ty = y + ry * @sqrt(1 - u * u) + 1.2 * scale;
    const slide = clamp(from - tx, -8, 8) * scale;
    c.alpha = alpha * smooth(amount, 0.05, 0.4);
    const bubbles = [_]Bubble{
        .{ .x = tx + slide * 0.35, .y = ty + 4.6 * scale, .rx = 3.9 * scale, .ry = 3 * scale, .phase = 1.3 + boil, .jitter = 0.1, .overlap = 0.4, .width = 1.7 * scale },
        .{ .x = tx + slide, .y = ty + 11.2 * scale, .rx = 2.2 * scale, .ry = 1.8 * scale, .phase = 4.1 + boil, .jitter = 0.1, .overlap = 0.4, .width = 1.4 * scale },
        .{ .x = x, .y = y, .rx = rx, .ry = ry, .phase = 0.6 + boil * 0.4, .jitter = 0.045, .overlap = 0.3, .width = 3 * scale },
    };
    for (bubbles) |bubble| bubble.draw(c, scale);
    var left = x - width * 0.5 * scale;
    for (meow[0..count], 0..) |letter, i| {
        drawLetter(c, i, left, y, scale, boil);
        left += (letter.width + spacing) * scale;
    }
}

fn drawStars(c: *Canvas, mesh: *const Mesh, phase: f64, amount: f64, front: bool, alpha: f64) void {
    const orbit = 24 * (0.7 + 0.3 * amount);
    var stars: [5]Vec = undefined;
    for (0..stars.len) |i| {
        const angle = (float(i) / 5 + phase) * tau;
        const star = mesh.head.add(Vec.init(@cos(angle) * orbit, 40 + 1.5 * @sin(angle * 2), @sin(angle) * orbit));
        var j = i;
        while (j > 0 and stars[j - 1].z > star.z) : (j -= 1) stars[j] = stars[j - 1];
        stars[j] = star;
    }
    c.alpha = alpha * clamp(amount * 1.5, 0, 1);
    for (stars) |star| {
        if ((star.z >= mesh.head.z) != front) continue;
        const p = project(star);
        const radius = 4.1 * (0.85 + 0.15 * (star.z - mesh.head.z) / orbit) * lerp(0.4, 1, amount);
        c.begin();
        for (0..10) |i| {
            const angle = -pi / 2 + float(i) * pi / 5;
            const r = if (i & 1 == 1) radius * 0.52 else radius;
            const x = p.x + @cos(angle) * r;
            const y = p.y + @sin(angle) * r;
            if (i == 0) c.move(x, y) else c.line(x, y);
        }
        c.close();
        c.stroke(sticker, 2.6);
        c.fill(amber);
    }
}

fn drawSleep(c: *Canvas, mesh: *const Mesh, phase: f64, amount: f64, alpha: f64) void {
    const head = project(mesh.head);
    for (0..3) |i| {
        const t = @mod(phase + float(i) / 3, 1);
        const fade = smooth(t, 0, 0.18) * (1 - smooth(t, 0.72, 1)) * amount;
        if (fade < 0.02) continue;
        c.alpha = alpha * fade;
        const x = head.x + 17 + t * 17 + @sin(t * 7) * 2.2;
        const y = head.y - 20 - t * 30;
        const angle = -0.14 + 0.1 * @sin(t * 6);
        const scale = lerp(2.4, 5.4, t);
        const width = lerp(1.5, 2.2, t);
        c.begin();
        const zigzag = [_]Pair{ .{ -0.8, -1 }, .{ 0.8, -1 }, .{ -0.8, 1 }, .{ 0.8, 1 } };
        for (zigzag, 0..) |point, k| {
            const p = transform(x, y, angle, scale, point);
            if (k == 0) c.move(p[0], p[1]) else c.line(p[0], p[1]);
        }
        c.stroke(sticker, width + 2.6);
        c.stroke(0x3a3a3a, width);
    }
}

fn drawHearts(c: *Canvas, mesh: *const Mesh, phase: f64, amount: f64, alpha: f64) void {
    const head = project(mesh.head);
    const heart = [_][3]Pair{
        .{ .{ -1.5, -0.05 }, .{ -1.15, -1.15 }, .{ -0.5, -1.05 } },
        .{ .{ -0.2, -1 }, .{ 0, -0.75 }, .{ 0, -0.5 } },
        .{ .{ 0, -0.75 }, .{ 0.2, -1 }, .{ 0.5, -1.05 } },
        .{ .{ 1.15, -1.15 }, .{ 1.5, -0.05 }, .{ 0, 1 } },
    };
    for (0..3) |i| {
        const t = @mod(phase + float(i) / 3, 1);
        const fade = smooth(t, 0, 0.15) * (1 - smooth(t, 0.7, 1)) * amount;
        if (fade < 0.02) continue;
        c.alpha = alpha * fade;
        const side: f64 = if (i == 1) -1 else 1;
        const scale = lerp(2.6, 4.8, smooth(t, 0, 0.5));
        const x = head.x + side * (22 + 9 * t + 2.5 * @sin(t * 9 + float(i)));
        const y = head.y - 14 - t * 32;
        const angle = 0.16 * @sin(t * 8 + float(i));
        const start = transform(x, y, angle, scale, .{ 0, 1 });
        c.begin();
        c.move(start[0], start[1]);
        for (heart) |curve| {
            const a = transform(x, y, angle, scale, curve[0]);
            const b = transform(x, y, angle, scale, curve[1]);
            const end = transform(x, y, angle, scale, curve[2]);
            c.cubic(a[0], a[1], b[0], b[1], end[0], end[1]);
        }
        c.close();
        c.stroke(sticker, 2.6);
        c.fill(amber);
    }
}

fn drawPurr(c: *Canvas, mesh: *const Mesh, phase: f64, amount: f64, alpha: f64) void {
    const y = project(mesh.chest.lerp(mesh.head, 0.15)).y;
    const left = @min(mesh.pelvis.x - 17, mesh.chest.x - 18, mesh.head.x - 24);
    const right = @max(mesh.pelvis.x + 17, mesh.chest.x + 18, mesh.head.x + 24);
    for ([_]f64{ -1, 1 }) |side| {
        for (0..3) |i| {
            const t = @mod(phase * 2 + float(i) / 3, 1);
            const fade = smooth(t, 0, 0.25) * (1 - smooth(t, 0.55, 1)) * amount;
            if (fade < 0.02) continue;
            c.alpha = alpha * fade;
            const angle: f64 = if (side > 0) 0 else pi;
            c.begin();
            c.arc(if (side > 0) right - 24 else left + 24, y, 29 + t * 11, angle - 0.3, angle + 0.3);
            c.stroke(0x8d8d8d, 1.5);
        }
    }
}

fn drawImpact(c: *Canvas, foot: Vec, dir: Vec, root_y: f64, both: bool, amount: f64, alpha: f64) void {
    if (amount < 0.01) return;
    c.alpha = alpha * clamp(amount * 1.8, 0, 1);
    const inner = @as(f64, if (both) 17 else 11) + (1 - amount) * 7;
    const length = (3 + 5 * amount) * @as(f64, if (both) 1.15 else 1);
    const angle = std.math.atan2(dir.x, dir.z);
    c.begin();
    for (0..5) |i| {
        const a = angle + (float(i) - 2) * 0.62;
        const outer = inner + (if (i & 1 == 1) length * 0.6 else length);
        c.move(foot.x + @sin(a) * inner, (foot.z + @cos(a) * inner) * sin_elev - root_y * cos_elev);
        c.line(foot.x + @sin(a) * outer, (foot.z + @cos(a) * outer) * sin_elev - root_y * cos_elev);
    }
    c.stroke(sticker, 4.4);
    c.stroke(0x2b2b2b, 2);
}

/// The clipping rectangle is in the same cat-local coordinates as the mesh.
pub fn effects(c: *Canvas, mesh: *const Mesh, pose: *const Pose, front: bool, view: [4]f64) void {
    const fx = pose.fx;
    const alpha = c.alpha;
    defer c.alpha = alpha;
    const phase = @mod(fx.phase, 1);
    if (fx.stars > 0.01) drawStars(c, mesh, phase, fx.stars, front, alpha);
    if (front) {
        if (fx.zzz > 0.01) drawSleep(c, mesh, phase, fx.zzz, alpha);
        if (fx.hearts > 0.01) drawHearts(c, mesh, phase, fx.hearts, alpha);
        if (fx.meow > 0.01) speech(c, mesh, pose, view, alpha);
    } else if (fx.purr > 0.01) {
        drawPurr(c, mesh, phase, fx.purr, alpha);
    }
    if (fx.impactL <= 0.01 and fx.impactR <= 0.01) return;
    const dir = mesh.dir(Vec.init(0, 0, 1));
    if ((dir.z > 0.1) != front) return;
    const fl = mesh.legs[0].foot;
    const fr = mesh.legs[1].foot;
    if (fx.impactL > 0.01 and fx.impactR > 0.01) {
        drawImpact(c, fl.lerp(fr, 0.5), dir, pose.root.y, true, @max(fx.impactL, fx.impactR), alpha);
    } else {
        drawImpact(c, fl, dir, pose.root.y, false, fx.impactL, alpha);
        drawImpact(c, fr, dir, pose.root.y, false, fx.impactR, alpha);
    }
}

fn noOcclusion(_: f64, _: f64, mask: u16) f64 {
    std.debug.assert(mask == 1 << 6);
    return -1e9;
}

fn blockingPaw(_: f64, _: f64, _: u16) f64 {
    return 1e9;
}

test "decal projection matches the reference skull and respects depth occlusion" {
    const mesh = skeleton.solve(.{});
    const nose = Decal.init(&mesh, noOcclusion, 0, -0.12, 0.6).at(0, 0);
    const eye = Decal.init(&mesh, noOcclusion, 0.43, 0.17, 0.3).at(3.2, 2.1);
    try std.testing.expect(nose.visible and eye.visible);
    try std.testing.expectApproxEqAbs(@as(f64, -26.738362954768583), nose.y, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.8701599060458239), nose.facing, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 9.80405354917474), eye.x, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -34.07768986705912), eye.y, 1e-9);
    try std.testing.expect(!Decal.init(&mesh, blockingPaw, 0.43, 0.17, 0.3).at(3.2, 2.1).visible);
}

test "face, speech and impact layers preserve the caller's alpha and depth" {
    const view = [4]f64{ -128, -164, 128, 92 };
    var p = Pose{};
    const mesh = skeleton.solve(p);
    var c = Canvas.init(1);
    var pixels = [_]u32{0} ** (256 * 256);
    face(&c, &mesh, &p, blockingPaw);
    c.blit(&pixels, 256, 128, 164, .{ 0, 0, 256, 256 });
    try std.testing.expect(std.mem.allEqual(u32, &pixels, 0));
    face(&c, &mesh, &p, noOcclusion);
    c.blit(&pixels, 256, 128, 164, .{ 0, 0, 256, 256 });
    try std.testing.expect(std.mem.indexOfScalar(u32, &pixels, 0xffca7680) != null);
    try std.testing.expect(std.mem.indexOfScalar(u32, &pixels, 0xff090707) != null);
    c = Canvas.init(1);
    @memset(&pixels, 0);
    p.fx = .{ .meow = 1, .loud = 1, .impactL = 1, .impactR = 1 };
    effects(&c, &mesh, &p, false, view);
    c.blit(&pixels, 256, 128, 164, .{ 0, 0, 256, 256 });
    try std.testing.expect(std.mem.allEqual(u32, &pixels, 0));
    effects(&c, &mesh, &p, true, view);
    c.blit(&pixels, 256, 128, 164, .{ 0, 0, 256, 256 });
    try std.testing.expect(std.mem.indexOfScalar(u32, &pixels, 0xffffffff) != null);
    try std.testing.expect(std.mem.indexOfScalar(u32, &pixels, 0xff050505) != null);
    try std.testing.expect(std.mem.indexOfScalar(u32, &pixels, 0xff2b2b2b) != null);
    p.eyes.dizzy = 1;
    p.mouth.open = 1;
    p.fx = .{ .phase = -0.4, .stars = 0.9, .hearts = 1, .zzz = 1, .purr = 1, .impactL = 0.75 };
    c.alpha = 0.57;
    effects(&c, &mesh, &p, false, view);
    try std.testing.expectEqual(@as(f64, 0.57), c.alpha);
    face(&c, &mesh, &p, noOcclusion);
    try std.testing.expectEqual(@as(f64, 0.57), c.alpha);
    effects(&c, &mesh, &p, true, view);
    try std.testing.expectEqual(@as(f64, 0.57), c.alpha);
}
