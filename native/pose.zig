//! Full-precision pose channels and composition for the procedural rig.
const clips = @import("clips.zig");
const std = @import("std");

pub const Pose = struct {
    root: struct { x: f64 = 0, y: f64 = 0, z: f64 = 0, yaw: f64 = 0, pitch: f64 = 0, roll: f64 = 0, pivotY: f64 = 0, squash: f64 = 1 } = .{},
    pelvis: struct { x: f64 = 0, y: f64 = 25, z: f64 = -15, roll: f64 = 0 } = .{},
    chest: struct { x: f64 = 0, y: f64 = 27, z: f64 = 13, roll: f64 = 0 } = .{},
    head: struct { x: f64 = 0, y: f64 = 50, z: f64 = 22, yaw: f64 = 0, pitch: f64 = 0, roll: f64 = 0 } = .{},
    earL: struct { pitch: f64 = 0, splay: f64 = 0 } = .{},
    earR: struct { pitch: f64 = 0, splay: f64 = 0 } = .{},
    legFL: struct { x: f64 = 10, y: f64 = 0, z: f64 = 17, curl: f64 = 0, press: f64 = 0 } = .{},
    legFR: struct { x: f64 = -10, y: f64 = 0, z: f64 = 17, curl: f64 = 0, press: f64 = 0 } = .{},
    legBL: struct { x: f64 = 10, y: f64 = 0, z: f64 = -17, curl: f64 = 0 } = .{},
    legBR: struct { x: f64 = -10, y: f64 = 0, z: f64 = -17, curl: f64 = 0 } = .{},
    tail: struct { lift: f64 = 0.6108652381980153, side: f64 = 0, curlUp: f64 = 0.6981317007977318, curlSide: f64 = 0, wave: f64 = 0, phase: f64 = 0, ground: f64 = 1 } = .{},
    eyes: struct { open: f64 = 1, lookX: f64 = 0, lookY: f64 = 0, happy: f64 = 0, dizzy: f64 = 0, phase: f64 = 0 } = .{},
    mouth: struct { open: f64 = 0, lick: f64 = 0 } = .{},
    spinner: struct { alpha: f64 = 0, phase: f64 = 0 } = .{},
    shadow: struct { alpha: f64 = 1, scale: f64 = 1 } = .{},
    fx: struct { zzz: f64 = 0, hearts: f64 = 0, stars: f64 = 0, impactL: f64 = 0, impactR: f64 = 0, purr: f64 = 0, meow: f64 = 0, loud: f64 = 1, boil: f64 = 0, phase: f64 = 0, wash: f64 = 0, knead: f64 = 0 } = .{},
};
pub const Clip = enum { idle, walk, run, sit, lieDown, sleep, wake, pawLeft, pawRight, pawBoth, spinFall, purr360, stretch, meow, roll, pounce, groom, groomTurn, groomDeep, knead };
const durations = [std.meta.fields(Clip).len]f64{ 4, 0.72, 0.44, 4, 2.1, 3.6, 2.8, 0.42, 0.42, 0.52, 3.6, 2.6, 2.8, 1.1, 0.64, 2.4, 3.2, 3.2, 3.9, 3.8 };

pub fn duration(clip: Clip) f64 {
    return durations[@intFromEnum(clip)];
}
pub fn smooth(x: f64, lo: f64, hi: f64) f64 {
    const t = std.math.clamp((x - lo) / (hi - lo), 0, 1);
    return t * t * (3 - 2 * t);
}
pub fn wrap(x: f64) f64 {
    return std.math.atan2(@sin(x), @cos(x));
}
pub fn angular(comptime group: []const u8, comptime field: []const u8) bool {
    const eq = std.mem.eql;
    return (eq(u8, group, "root") and (eq(u8, field, "yaw") or eq(u8, field, "pitch") or eq(u8, field, "roll"))) or (eq(u8, group, "head") and eq(u8, field, "yaw")) or (eq(u8, group, "tail") and eq(u8, field, "phase"));
}
pub fn blend(a: Pose, b: Pose, t: f64) Pose {
    @setEvalBranchQuota(12000);
    var out = a;
    inline for (std.meta.fields(Pose)) |g| {
        inline for (std.meta.fields(g.type)) |f| {
            const val = &@field(@field(out, g.name), f.name);
            const d = @field(@field(b, g.name), f.name) - val.*;
            val.* += (if (comptime angular(g.name, f.name)) wrap(d) else d) * t;
        }
    }
    return out;
}
pub fn sample(clip: Clip, t: f64, yaw: f64) Pose {
    return switch (clip) {
        .stretch => stretch(t, 0),
        .spinFall => @import("spin.zig").spinFall(t),
        .groom, .groomTurn => @import("groom.zig").sample(clip == .groomTurn, t, yaw),
        .groomDeep => @import("groom.zig").deepWash(t, yaw),
        .knead => @import("knead.zig").sample(t, yaw),
        .pounce => @import("pounce.zig").sample(t, yaw, null),
        .meow => blk: {
            var p = clips.idle(0);
            meow(&p, t, 1, t * duration(.meow));
            break :blk p;
        },
        else => clips.sample(clip, t, yaw),
    };
}
pub fn stretch(t: f64, height: f64) Pose {
    const deg = std.math.pi / 180.0;
    const a = t * 2 * std.math.pi;
    const q = std.math.clamp(height / 34, 0, 1);
    const breath = 0.5 - 0.5 * @cos(2 * a);
    const lean = 0.5 - 0.5 * @cos(a);
    return clips.over(clips.idle(0), .{
        .pelvis = .{ .x = 0, .y = 32 - 2 * q, .z = -20 - 1.5 * lean },
        .chest = .{ .x = 0, .y = 15.5 + 8 * q + 0.6 * breath, .z = 11 - lean },
        .head = .{ .x = 0, .y = 32 + 27 * q + 0.8 * breath, .z = 21 - 9 * q - lean, .yaw = 0, .roll = 3 * deg * @sin(a), .pitch = (4 - 2 * q) * deg },
        .earL = .{ .pitch = 14 * deg, .splay = 8 * deg },
        .earR = .{ .pitch = 14 * deg, .splay = 8 * deg },
        .tail = .{ .lift = 74 * deg, .curlUp = 34 * deg, .side = 12 * deg * @sin(a), .curlSide = 34 * deg * @sin((t - 0.14) * 2 * std.math.pi) },
        .legFL = .{ .x = 6.5 - q, .y = height, .z = 40, .curl = 0 },
        .legFR = .{ .x = q - 6.5, .y = height, .z = 40, .curl = 0 },
        .legBL = .{ .z = -22 },
        .legBR = .{ .z = -22 },
        .eyes = .{ .open = 1 - clips.bump(t, 0.5, 0.05) },
    });
}
pub fn meow(p: *Pose, t: f64, loud: f64, clock: f64) void {
    const bump = @min(1, @abs(t - 0.03) / 0.05);
    const amount = smooth(t, 0.03, 0.17) * (1 - smooth(t, 0.72, 0.95)) - 0.08 * (1 + @cos(bump * std.math.pi));
    const open = std.math.clamp(amount, 0, 1);
    const accent = amount * (0.6 + 0.4 * loud);
    const deg = std.math.pi / 180.0;
    p.pelvis.y -= 1.5 * accent;
    p.chest.y += 3 * accent;
    p.chest.z += 1.5 * accent;
    p.head.y += 6 * accent;
    p.head.z += 3 * accent;
    p.head.pitch -= 19 * deg * accent;
    inline for (.{ "earL", "earR" }) |name| {
        @field(p, name).pitch += 20 * deg * accent;
        @field(p, name).splay += 16 * deg * accent;
    }
    p.tail.lift += 16 * deg * accent;
    p.tail.curlUp -= 22 * deg * accent;
    p.mouth.open = @max(p.mouth.open, open * (0.62 + 0.38 * loud) * (1 + 0.07 * @sin(clock * 41)));
    p.head.x += 0.5 * open * loud * @sin(clock * 67);
    p.head.roll += 1.6 * deg * open * loud * @sin(clock * 53);
    p.eyes.happy = @max(p.eyes.happy, smooth(amount, 0.3, 0.7));
    p.fx.meow = @max(p.fx.meow, open);
    p.fx.loud = loud;
    p.fx.boil = @mod(@floor(clock * 7), 3);
}
test "procedural clips include both endpoints and camera dependent swats" {
    for (std.enums.values(Clip)) |clip| {
        for (0..301) |i| {
            const p = sample(clip, @as(f64, @floatFromInt(i)) / 300, 0.7);
            try std.testing.expect(std.math.isFinite(p.root.yaw) and p.root.squash > 0);
        }
    }
    try std.testing.expectApproxEqAbs(@as(f64, 40), sample(.pawLeft, 0.4, -1).legFL.z, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 55), sample(.pawLeft, 0.24, -1).legFL.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 47), sample(.pawLeft, 0.24, 1).legFL.y, 0.001);
}
