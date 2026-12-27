//! Wind-up, three accelerating turns, tumble and recovery. At peak speed
//! the paws reverse within a few milliseconds. Evaluate them at render time.
const std = @import("std");
const poses = @import("pose.zig");
const Pose = poses.Pose;
const clips = @import("clips.zig");
const over = clips.over;
const deg = std.math.pi / 180.0;
const tau = 2 * std.math.pi;

const frames = blk: {
    @setEvalBranchQuota(50000);
    const rest = clips.idle(0);
    const wide = over(rest, .{
        .legFL = .{ .x = 14, .z = 19 },
        .legFR = .{ .x = -14, .z = 19 },
        .legBL = .{ .x = 14, .z = -19 },
        .legBR = .{ .x = -14, .z = -19 },
    });
    const windup = over(rest, .{
        .root = .{ .yaw = -26 * deg },
        .chest = .{ .y = 22 },
        .pelvis = .{ .y = 21 },
        .head = .{ .y = 42, .yaw = -14 * deg },
        .tail = .{ .side = 20 * deg, .curlSide = 40 * deg },
        .earL = .{ .pitch = 8 * deg },
        .earR = .{ .pitch = 8 * deg },
    });
    const spin = over(wide, .{
        .chest = .{ .y = 26 },
        .pelvis = .{ .y = 24 },
        .head = .{ .y = 48, .pitch = -2 * deg },
        .earL = .{ .pitch = 8 * deg, .splay = 14 * deg },
        .earR = .{ .pitch = 8 * deg, .splay = 14 * deg },
        .tail = .{ .lift = 30 * deg, .curlUp = 10 * deg, .side = -25 * deg, .curlSide = -95 * deg },
        .eyes = .{ .dizzy = 0.7 },
    });
    const left = over(wide, .{
        .root = .{ .roll = -10 * deg },
        .chest = .{ .x = 6, .y = 24 },
        .pelvis = .{ .x = 3, .y = 22 },
        .head = .{ .x = 12, .y = 44, .roll = -18 * deg, .pitch = 4 * deg },
        .tail = .{ .lift = 45 * deg, .side = 25 * deg, .curlSide = 60 * deg },
        .eyes = .{ .dizzy = 1 },
        .legFR = .{ .y = 9, .x = -14, .z = 21, .curl = 0.3 },
        .legBR = .{ .y = 4 },
    });
    const right = over(wide, .{
        .root = .{ .roll = 13 * deg, .yaw = -10 * deg },
        .chest = .{ .x = -6, .y = 25 },
        .pelvis = .{ .x = -4, .y = 22 },
        .head = .{ .x = -14, .y = 45, .roll = 20 * deg, .pitch = -6 * deg },
        .tail = .{ .lift = 60 * deg, .side = -20 * deg, .curlSide = -50 * deg },
        .eyes = .{ .dizzy = 1 },
        .legFL = .{ .y = 17, .x = 18, .z = 22, .curl = 0.2 },
        .legBL = .{ .y = 9, .x = 17 },
    });
    const fall = over(rest, .{
        .root = .{ .roll = 90 * deg, .yaw = -30 * deg, .x = 24, .z = 6, .y = 7 },
        .chest = .{ .y = 25, .z = 11 },
        .pelvis = .{ .y = 25 },
        .head = .{ .x = -2, .y = 38, .z = 27, .yaw = 8 * deg, .pitch = 40 * deg },
        .legFL = .{ .x = 12, .y = -6, .z = 18 },
        .legFR = .{ .x = -6, .y = -8, .z = 23 },
        .legBL = .{ .x = 12, .y = -6, .z = -18 },
        .legBR = .{ .x = -6, .y = -8, .z = -23 },
        .tail = .{ .lift = 25 * deg, .side = -10 * deg, .curlUp = 25 * deg, .curlSide = 0 },
        .eyes = .{ .dizzy = 1 },
    });
    const landed = over(fall, .{
        .root = .{ .roll = 150 * deg, .yaw = -35 * deg, .x = 12, .z = 9, .y = 9 },
        .head = .{ .y = 34, .yaw = -25 * deg, .pitch = 62 * deg },
        .legFL = .{ .x = 24, .y = -13, .z = 13 },
        .legFR = .{ .x = -24, .y = -9, .z = 12 },
        .legBL = .{ .x = 26, .y = -8, .z = -22 },
        .legBR = .{ .x = -18, .y = -13, .z = -22 },
        .tail = .{ .side = 0, .curlUp = -20 * deg, .curlSide = -55 * deg },
    });
    const rebound = over(landed, .{
        .root = .{ .roll = 162 * deg, .y = 13 },
        .head = .{ .pitch = 50 * deg },
        .legFL = .{ .x = 28, .y = -14, .z = 18 },
        .legBL = .{ .x = 30, .y = -8, .z = -28 },
        .legFR = .{ .x = -23, .y = -10 },
        .legBR = .{ .x = -21, .y = -14 },
        .tail = .{ .curlUp = 20 * deg },
    });
    const rise = over(rest, .{
        .root = .{ .roll = 34 * deg, .yaw = -14 * deg, .x = 8, .y = 3 },
        .chest = .{ .y = 18 },
        .pelvis = .{ .y = 17 },
        .head = .{ .x = 5, .y = 37, .z = 21, .pitch = 14 * deg, .roll = -16 * deg },
        .eyes = .{ .dizzy = 0.5 },
        .legFL = .{ .x = 15, .z = 20 },
        .legFR = .{ .x = -6, .z = 17 },
        .legBL = .{ .x = 14 },
        .legBR = .{ .x = -7 },
    });
    const recover = over(wide, .{
        .chest = .{ .y = 25 },
        .pelvis = .{ .y = 23.5 },
        .head = .{ .y = 46, .pitch = 5 * deg },
    });
    break :blk [_]clips.Key{
        .{ .t = 0, .pose = rest },
        .{ .t = 0.05, .pose = windup },
        .{ .t = 0.13, .pose = spin },
        .{ .t = 0.34, .pose = spin },
        .{ .t = 0.43, .pose = left },
        .{ .t = 0.51, .pose = right },
        .{ .t = 0.57, .pose = fall, .hit = true },
        .{ .t = 0.61, .pose = rebound },
        .{ .t = 0.65, .pose = landed },
        .{ .t = 0.82, .pose = landed },
        .{ .t = 0.885, .pose = rise },
        .{ .t = 0.925, .pose = recover },
        .{ .t = 1, .pose = rest },
    };
};

// Integrate the angular speed at the same 200 midpoint samples as the original.
const turns = blk: {
    @setEvalBranchQuota(200000);
    var sum: [201]f64 = undefined;
    sum[0] = 0;
    for (0..200) |i| {
        const t = (@as(f64, @floatFromInt(i)) + 0.5) / 200;
        sum[i + 1] = sum[i] + @min(1, t / 0.14) * std.math.pow(f64, 1 - t, 0.75);
    }
    break :blk sum;
};
fn sin(t: f64) f64 {
    return @sin(t * tau);
}

pub fn spinFall(t: f64) Pose {
    var p = clips.sequence(&frames, t, 0.02, 0.012, 0);
    // Move the pivot into the body before applying the spin.
    inline for (.{ "pelvis", "chest", "head", "legFL", "legFR", "legBL", "legBR" }) |name| {
        const joint = &@field(p, name);
        joint.x += p.root.x * @cos(p.root.roll);
        joint.y -= p.root.x * @sin(p.root.roll);
        joint.z += p.root.z;
    }
    const phase = std.math.clamp((t - 0.05) / (0.4 - 0.05), 0, 1);
    const f = phase * 200;
    const i = @min(199, @as(usize, @intFromFloat(f)));
    const step = turns[i] + (turns[i + 1] - turns[i]) * (f - @as(f64, @floatFromInt(i)));
    const yaw = 3 * tau * step / turns[200];
    const weight = clips.window(t, 0.07, 0.43, 0.05);
    p.root.yaw += yaw;
    clips.turnFeet(&p, yaw, tau * 0.42, 0.5, 12, weight);
    p.root.x = 3.5 * weight * sin(yaw / tau);
    p.root.z = 3.5 * weight * @cos(tau * (yaw / tau));
    p.root.roll += 6 * deg * weight * sin(phase * 3);
    p.head.roll += 9 * deg * weight * sin(phase * 3 - 0.12);

    const kick = clips.window(t, 0.64, 0.85, 0.05);
    const beat = (t - 0.64) / 0.115;
    p.legFL.z += 3.5 * kick * sin(beat);
    p.legBL.z += 3 * kick * sin(beat - 0.3);
    p.legFR.z += 2 * kick * sin(beat - 0.5);
    p.legBR.y += 2 * kick * sin(beat - 0.2);
    p.head.roll += 7 * deg * kick * sin(beat * 0.5);
    p.tail.curlUp += 40 * deg * clips.bump(t, 0.745, 0.05);
    p.eyes.dizzy = poses.smooth(t, 0.12, 0.2) * (1 - poses.smooth(t, 0.885, 0.9));
    clips.shake(&p, t, 0.885, 0.985, 3);
    p.eyes.phase = if (t < 0.92) 3 * t * tau else 0;
    p.fx.stars = poses.smooth(t, 0.52, 0.6) * (1 - poses.smooth(t, 0.85, 0.9));
    p.fx.phase = if (t < 0.95) 3 * t - @floor(3 * t) else 0;
    return p;
}

test "spin, tumble and recovery at subframe times from CatClips.spinFall" {
    // Columns are phase, yaw, roll, left front paw (x,y,z), head roll,
    // lateral tail curl, stars and eyelid openness.
    const golden = [_][10]f64{
        .{ 0.088888888889, 1.320891422007, 0.029049651381, 8.606034078103, 2.061647948568, 19.759700244263, 0.048986082159, 0.366097456019, 0, 1 },
        .{ 0.144444444444, 6.521369231, -0.097480871005, 1.209429303809, 0, 23.569838369388, -0.145875283814, -1.625552496976, 0, 1 },
        .{ 0.235, 13.116197719535, -0.053710686731, 22.618824571671, 2.229580780412, 6.737119191166, 0.033577523707, -1.658062789395, 0, 1 },
        .{ 0.57, 18.32595714594, 1.570796326795, 12, -30, 24, 0, -0.48481368111, 0.68359375, 1 },
        .{ 0.745, 18.238690683341, 2.617993877991, 13.607695154587, -19, 20.181456174876, 0.032961893776, -0.959931088597, 1, 1 },
        .{ 0.917, 18.831674145129, 0.036693802194, 14.926517466437, -0.025909021812, 19.23569804287, -0.082184552976, -0.235044500212, 0, 0.05 },
    };
    for (golden) |row| {
        const p = spinFall(row[0]);
        const got = [_]f64{ p.root.yaw, p.root.roll, p.legFL.x, p.legFL.y, p.legFL.z, p.head.roll, p.tail.curlSide, p.fx.stars, p.eyes.open };
        for (row[1..], got) |expected, value| try std.testing.expectApproxEqAbs(expected, value, 1e-8);
    }
}
