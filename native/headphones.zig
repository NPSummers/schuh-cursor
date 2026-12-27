//! A folding headset carried by the forepaws. Once fitted, all attachment
//! points use the head's axes, including during turns and upside-down poses.
const std = @import("std");
const poses = @import("pose.zig");
const sk = @import("skeleton.zig");
const body = @import("body.zig");
const canvas = @import("canvas.zig");
const Canvas = canvas.Canvas;
const Vec = sk.Vec;
const v = Vec.init;
const smooth = poses.smooth;
const mix = std.math.lerp;
const up_time = 1.18;
const down_time = 0.98;

pub const Animation = struct {
    position: f64 = 0,

    pub fn advance(self: *Animation, dt: f64, on: bool, reduced: bool) void {
        if (reduced) {
            self.position = if (on) 1 else 0;
        } else if (on) {
            self.position = @min(1, self.position + dt / up_time);
        } else {
            self.position = @max(0, self.position - dt / down_time);
        }
    }
};

pub fn demo(ms: f64) f64 {
    return std.math.clamp(@min((ms - 270) / (up_time * 1000), (4880 - ms) / (down_time * 1000)), 0, 1);
}

pub fn reach(base: poses.Pose, t: f64) poses.Pose {
    const grip = smooth(t, 0, 0.22) * (1 - smooth(t, 0.76, 1));
    const dip = smooth(t, 0, 0.27) * (1 - smooth(t, 0.67, 0.93));
    const blink = smooth(t, 0.37, 0.50) * (1 - smooth(t, 0.70, 0.82));
    var p = base;
    p.head.pitch = mix(p.head.pitch, 0.37, dip);
    p.head.yaw *= 1 - 0.9 * dip;
    p.head.roll *= 1 - dip;
    p.head.y = mix(p.head.y, p.chest.y + 20, dip);
    p.eyes.lookY = mix(p.eyes.lookY, -1.0, dip);
    p.eyes.open *= 1 - blink;
    p.earL.splay += 0.18 * blink;
    p.earR.splay += 0.18 * blink;

    // Convert the two actual grips back to the rig's local ankle targets.
    // This also accounts for head pitch, body squash and the ground clamp.
    const mesh = sk.solve(p);
    const set = Pair.place(&mesh, t);
    inline for (.{ "legFL", "legFR" }, [_]f64{ 1, -1 }) |name, sign| {
        const hand = &@field(p, name);
        hand.press *= 1 - grip;
        const target = set.at(sign * 31.5, -10.5, 8).sub(mesh.pt(.{}));
        hand.x = mix(hand.x, target.dot(mesh.rotation.x) / mesh.kx, grip);
        hand.y = mix(hand.y, @max(0, target.dot(mesh.rotation.y) / mesh.sq - 4.6), grip);
        hand.z = mix(hand.z, target.dot(mesh.rotation.z) / mesh.kx, grip);
        hand.curl = mix(hand.curl, 0.25, grip);
    }
    return p;
}

const Point = sk.Projection;
const band_segments = 24;
const sticker = 0xf6f6f3;
const Mask = [canvas.size * canvas.size]u8;
fn pixel(x: f64) usize {
    return @intFromFloat(std.math.clamp(x, 0, canvas.size));
}
fn coord(n: usize) f64 {
    return @as(f64, @floatFromInt(n)) + 0.5;
}

// Draw in front of the visible coat only where the headset is closer to
// the viewer. The same mask handles the far pad, the ears and gripping paws.
const visibility = body.visibleOverCoat;

pub const Pair = struct {
    center: Vec,
    x: Vec,
    y: Vec,
    z: Vec,
    scale: f64,

    pub fn from(mesh: *const sk.Mesh, t: f64) ?Pair {
        if (t <= 0.17) return null;
        return place(mesh, t);
    }
    fn place(mesh: *const sk.Mesh, t: f64) Pair {
        const open = smooth(t, 0.17, 0.45);
        const lift = smooth(t, 0.29, 0.65);
        const seat = smooth(t, 0.49, 0.77);
        const settle = smooth(t, 0.63, 0.78);
        const worn = mesh.hp(0, 5, 4);
        if (t >= 0.78) return .{ .center = worn, .x = mesh.headAxes.x, .y = mesh.headAxes.y, .z = mesh.headAxes.z, .scale = 1 };
        // Start folded between the paws, unfold towards the viewer, then
        // arc up and back over the brow before compressing the cushions.
        const start = mesh.chest.add(mesh.vec(v(0, -11, 8 + 17 * open)));
        const front = mesh.hp(0, 11, 24);
        const center = start.lerp(front, lift).lerp(worn, seat);
        const size = 0.16 + 0.84 * open;
        const tilt = 0.96 * (1 - open) + 0.28 * (1 - seat);
        const c = @cos(tilt);
        const s = @sin(tilt);
        return .{
            .center = center,
            .x = mesh.vec(v(0.8, 0, 0)).lerp(mesh.headAxes.x, seat).scale(size * (1 + 0.09 * (1 - settle))),
            .y = mesh.vec(v(0, c, s)).scale(0.8).lerp(mesh.headAxes.y, seat).scale(size),
            .z = mesh.vec(v(0, -s, c)).scale(0.8).lerp(mesh.headAxes.z, seat).scale(size),
            .scale = size,
        };
    }
    fn at(self: Pair, x: f64, y: f64, z: f64) Vec {
        return self.center.add(self.x.scale(x)).add(self.y.scale(y)).add(self.z.scale(z));
    }

    fn band(self: Pair, c: *Canvas) [band_segments + 1]Point {
        var points: [band_segments + 1]Point = undefined;
        c.begin();
        for (&points, 0..) |*p, i| {
            const angle = @as(f64, @floatFromInt(i)) * std.math.pi / band_segments;
            const a = @sin(angle);
            p.* = sk.project(self.at(29.5 * @cos(angle), 3 + 18.5 * a, 0.5 + 2.5 * a));
            c.line(p.x, p.y);
        }
        return points;
    }

    pub fn border(self: Pair, c: *Canvas, width: f64) void {
        _ = self.band(c);
        c.stroke(sticker, self.scale * 5.1 + 2 * width);
        for ([_]f64{ -1, 1 }) |side| {
            self.pad(side).path(c);
            c.stroke(sticker, 2 * width);
        }
    }

    fn pad(self: Pair, side: f64) Ellipse {
        return Ellipse.make(self, side * 29, 0, 0, 8.6, 13.4, 12);
    }
    fn cup(self: Pair, c: *Canvas, side: f64, mask: *Mask) void {
        const cushion = self.pad(side);
        cushion.clip(c, mask);
        cushion.path(c);
        c.fill(0x303137);
        self.padSurface(c, side, 29, 0.5, 0, 7.45, 12, 10.9, 0x52545b);
        // The shell turns edge-on smoothly. Its inner face is padded.
        const facing = sk.project(self.x).depth * side / self.scale;
        if (facing < 0) {
            self.padSurface(c, side, 25.4, 0.4, 0, 3.7, 9.2, 8.3, 0x36373c);
            self.padSurface(c, side, 24.8, 0.4, 0, 2.8, 6.4, 5.9, 0x222329);
        }
        const rim = 1 - smooth(-facing, 0.05, 0.47);
        if (rim > 0) {
            const height = 0.65 + 0.35 * rim;
            self.padSurface(c, side, 34 - 2 * rim, 0.4, 0, 5.3 * rim, 11.8 * height, 10.7 * rim, 0x83868d);
            self.padSurface(c, side, 34.6 - 2 * rim, 1.4, 0, 4.6 * rim, 10.7 * height, 10.2 * rim, 0xcdd0d4);
            self.padSurface(c, side, 35 - 2 * rim, 0, 0, 4.1 * rim, 9.6 * height, 9.5 * rim, 0xa9adb4);
        }
        if (facing > 0.02) {
            const face = smooth(facing, 0.02, 0.24);
            self.padSurface(c, side, 36.3, 0, 0, 1.2 * face, 7.4 * face, 6.9 * face, 0x858991);
            self.padSurface(c, side, 36.5, 0.45, 0, 1.1 * face, 6.8 * face, 6.3 * face, 0xbbc0c6);
        }
        c.clip = null;
    }
    fn padSurface(self: Pair, c: *Canvas, side: f64, x: f64, y: f64, z: f64, rx: f64, ry: f64, rz: f64, color: u32) void {
        Ellipse.make(self, side * x, y, z, rx, ry, rz).path(c);
        c.fill(color);
    }

    pub fn draw(self: Pair, c: *Canvas) void {
        const mask = body.accessoryMask();
        const path = self.band(c);
        // Reuse the body mask for the small strip occupied by the headband.
        @memset(mask, 0);
        const radius = self.scale * 2.55;
        const r = radius + 1 / c.scale;
        const ox = canvas.origin_x + c.offset_x;
        const oy = canvas.origin_y + c.offset_y;
        for (path[0..band_segments], path[1..]) |a, b| {
            const dx = b.x - a.x;
            const dy = b.y - a.y;
            const inv = 1 / @max(0.00001, dx * dx + dy * dy);
            const left = pixel(ox + (@min(a.x, b.x) - r) * c.scale);
            const right = pixel(ox + (@max(a.x, b.x) + r) * c.scale + 1);
            const top = pixel(oy + (@min(a.y, b.y) - r) * c.scale);
            const bottom = pixel(oy + (@max(a.y, b.y) + r) * c.scale + 1);
            for (top..bottom) |j| {
                const y = (coord(j) - oy) / c.scale;
                for (left..right) |i| {
                    const slot = &mask[j * canvas.size + i];
                    if (slot.* == 255) continue;
                    const x = (coord(i) - ox) / c.scale;
                    const t = std.math.clamp(((x - a.x) * dx + (y - a.y) * dy) * inv, 0, 1);
                    const u = x - (a.x + t * dx);
                    const w = y - (a.y + t * dy);
                    if (u * u + w * w > r * r) continue;
                    slot.* = @max(slot.*, visibility(x, y, mix(a.depth, b.depth, t) + radius, c.scale));
                }
            }
        }
        c.clip = mask;
        c.stroke(0x35373e, self.scale * 5.1);
        c.stroke(0xa1a5ad, self.scale * 3.15);
        c.stroke(0xd2d5da, self.scale * 1.25);
        const near: f64 = if (sk.project(self.x).depth > 0) 1 else -1;
        self.cup(c, -near, mask);
        self.cup(c, near, mask);
    }
};

// Project an ellipsoid to a tilted ellipse. Keep the depth components for
// the near surface, so a partially hidden cushion can pass behind a cheek.
const Ellipse = struct {
    center: Point,
    xx: f64,
    yx: f64,
    yy: f64,
    zx: f64,
    zy: f64,
    zz: f64,

    fn make(set: Pair, x: f64, y: f64, z: f64, rx: f64, ry: f64, rz: f64) Ellipse {
        const a = sk.project(set.x.scale(rx));
        const b = sk.project(set.y.scale(ry));
        const d = sk.project(set.z.scale(rz));
        const u = v(a.x, b.x, d.x);
        const w = v(a.y, b.y, d.y);
        const q = v(a.depth, b.depth, d.depth);
        const xx = @max(0.001, u.len());
        const yx = u.dot(w) / xx;
        const yy = @sqrt(@max(0.00001, w.dot(w) - yx * yx));
        const zx = u.dot(q) / xx;
        const zy = (w.dot(q) - zx * yx) / yy;
        return .{ .center = sk.project(set.at(x, y, z)), .xx = xx, .yx = yx, .yy = yy, .zx = zx, .zy = zy, .zz = @sqrt(@max(0, q.dot(q) - zx * zx - zy * zy)) };
    }
    fn path(e: Ellipse, c: *Canvas) void {
        c.begin();
        inline for (0..24) |i| {
            const angle = comptime @as(f64, @floatFromInt(i)) * 2 * std.math.pi / 24;
            c.line(e.center.x + e.xx * @cos(angle), e.center.y + e.yx * @cos(angle) + e.yy * @sin(angle));
        }
        c.close();
    }
    fn clip(e: Ellipse, c: *Canvas, mask: *Mask) void {
        const x = canvas.origin_x + c.offset_x + e.center.x * c.scale;
        const y = canvas.origin_y + c.offset_y + e.center.y * c.scale;
        const dy = @sqrt(e.yx * e.yx + e.yy * e.yy) * c.scale + 2;
        const dx = e.xx * c.scale + 2;
        for (pixel(y - dy)..pixel(y + dy + 1)) |j| {
            for (pixel(x - dx)..pixel(x + dx + 1)) |i| {
                const px = (coord(i) - x) / c.scale;
                const py = (coord(j) - y) / c.scale;
                const a = px / e.xx;
                const b = (py - a * e.yx) / e.yy;
                const depth = e.center.depth + e.zx * a + e.zy * b + e.zz * @sqrt(@max(0, 1 - a * a - b * b));
                mask[j * canvas.size + i] = visibility(e.center.x + px, e.center.y + py, depth, c.scale);
            }
        }
        c.clip = mask;
    }
};

test "a playback reversal retraces the lift and reduced motion fits instantly" {
    var state = Animation{};
    state.advance(0.55 * up_time, true, false);
    try std.testing.expectApproxEqAbs(0.55, state.position, 0.001);
    state.advance(0.15 * down_time, false, false);
    try std.testing.expectApproxEqAbs(0.4, state.position, 0.001);
    state.advance(0, true, true);
    try std.testing.expectEqual(1, state.position);
    state.advance(0, false, true);
    try std.testing.expectEqual(0, state.position);
}
