//! Seated grooming clips. Mirror the whole pose to keep the working paw
//! and tail on the same side throughout a turn.
const std = @import("std");
const poses = @import("pose.zig");
const clips = @import("clips.zig");
const Pose = poses.Pose;
const smooth = poses.smooth;
const bump = clips.bump;
const mix = std.math.lerp;

pub fn sample(turn: bool, t: f64, yaw: f64) Pose {
    var p = clips.sample(.sit, t, 0);
    if (turn) {
        washSide(&p, t, @abs(yaw));
    } else {
        washPaw(&p, t, @abs(yaw));
    }
    return if (yaw > 0) clips.mirror(p) else p;
}

// A seated turn away from the viewer. Lean on the far paw and lift the
// hind leg only after the haunches have settled.
pub fn deepWash(t: f64, yaw: f64) Pose {
    var p = clips.sample(.sit, t, 0);
    const turn = smooth(t, 0.045, 0.29) * (1 - smooth(t, 0.73, 0.965));
    const glimpse = bump(t, 0.106, 0.106) - bump(t, 0.80, 0.12);
    const pivot = bump(t, 0.16, 0.135) + bump(t, 0.85, 0.135);
    const leg = smooth(t, 0.21, 0.39) * (1 - smooth(t, 0.67, 0.81));
    const fold = smooth(t, 0.24, 0.405) * (1 - smooth(t, 0.65, 0.795));
    const dip = bump(t, 0.414, 0.065) + bump(t, 0.52, 0.06) + bump(t, 0.647, 0.07);
    p.root.yaw = (@abs(yaw) - std.math.pi) * turn;
    p.mouth.lick = smooth(dip, 0.35, 1);
    p.pelvis.x += 3 * leg;
    p.pelvis.y += 6 * pivot + 1.2 * leg;
    p.pelvis.roll += 0.79 * leg;
    p.chest.x -= 5 * fold;
    p.chest.y -= 7 * fold + 3 * pivot + 1.5 * dip;
    p.chest.roll -= 0.19 * fold + 0.14 * glimpse;
    p.head.x -= 7 * fold + 1.5 * dip + 3 * glimpse;
    p.head.y -= 20 * fold + 8 * dip + 5 * pivot;
    p.head.z -= 3 * fold - 4 * pivot;
    p.head.pitch += 0.72 * fold + 0.58 * dip;
    p.head.yaw -= 0.34 * fold + 0.8 * glimpse;
    p.head.roll += 0.29 * fold + 0.13 * dip;
    p.eyes.lookX -= glimpse;
    p.earL.splay += 0.22 * dip;
    p.earR.pitch += 0.15 * dip;
    p.legFL.y += 6 * (bump(t, 0.19, 0.07) + bump(t, 0.81, 0.07));
    p.legFR.y += 6 * (bump(t, 0.12, 0.07) + bump(t, 0.88, 0.07));
    p.legBL.x += 19 * leg - 1.3 * dip;
    p.legBL.y += 44 * leg + 1.3 * dip;
    p.legBL.z -= 4 * leg;
    p.tail.side -= 3.2 * turn;
    p.tail.curlSide += 0.8 * turn;
    p.tail.lift += 0.35 * pivot;
    return if (yaw > 0) clips.mirror(p) else p;
}

fn washPaw(p: *Pose, t: f64, yaw: f64) void {
    const lift = smooth(t, 0.05, 0.21) * (1 - smooth(t, 0.81, 0.96));
    const bend = smooth(t, 0.02, 0.2) * (1 - smooth(t, 0.77, 0.97));
    const wipe = bump(t, 0.49, 0.12) + bump(t, 0.775, 0.125);
    const away = bump(t, 0.528, 0.084) + bump(t, 0.816, 0.084);
    p.fx.wash = lift;
    const dip = bump(t, 0.225, 0.073) + bump(t, 0.352, 0.069) + bump(t, 0.626, 0.073);
    p.mouth.lick = bump(t, 0.23, 0.057) + bump(t, 0.354, 0.055) + bump(t, 0.629, 0.057);
    p.root.yaw = (yaw - 1.23) * bend;
    p.chest.x -= 6.4 * bend;
    p.chest.roll += 0.17 * bend;
    p.head.y += -5 * bend - 3.6 * dip - 2 * wipe;
    p.head.z += 1.8 * bend;
    p.head.pitch += 0.07 * bend + 0.135 * dip;
    p.head.yaw -= 0.10 * bend;
    p.head.roll += -0.19 * bend + 0.32 * wipe;
    p.eyes.open *= 1 - smooth(bend, 0.65, 1);
    p.eyes.lookY -= bend;
    // Sweep up to the cheek, then arc outward on the downstroke.
    const paw = &p.legFL;
    paw.x = mix(paw.x, 8 + 10.5 * wipe + 3.5 * away, lift);
    paw.y = mix(paw.y, 29 + 3.5 * dip + 20 * wipe, lift);
    paw.z = mix(paw.z, 32 - 5 * wipe - 0.8 * away, lift);
    paw.curl = lift * (0.2 + 0.08 * wipe);
}

fn washSide(p: *Pose, t: f64, yaw: f64) void {
    const turn = smooth(t, 0.04, 0.29) * (1 - smooth(t, 0.72, 0.96));
    const look = smooth(t, 0.01, 0.23) * (1 - smooth(t, 0.74, 0.94));
    const dip = bump(t, 0.34, 0.105) + bump(t, 0.51, 0.095) + bump(t, 0.675, 0.106);
    p.mouth.lick = bump(t, 0.345, 0.068) + bump(t, 0.515, 0.068) + bump(t, 0.68, 0.068);
    p.root.yaw = (yaw - 1.47) * turn;
    p.chest.x += 6 * turn;
    p.chest.z += 4 * turn;
    p.chest.roll -= 0.23 * turn;
    p.pelvis.z -= 2 * turn;
    p.legBL.z -= 9 * turn;
    p.chest.y -= 1.8 * turn + 1.6 * dip;
    p.head.yaw = mix(p.head.yaw, 2.02 + 0.25 * dip, look);
    p.head.x = mix(p.head.x, 10.6, turn);
    p.head.y -= 11 * turn + 5 * dip;
    p.head.z += 13 * turn - 4 * dip;
    p.head.pitch += 0.11 * look + 0.13 * dip;
    p.head.roll -= 0.24 * turn + 0.05 * dip;
    p.eyes.open *= 1 - smooth(turn, 0.75, 1);
    p.eyes.lookX += look;
    p.eyes.lookY -= look;
    p.tail.curlSide -= 0.43 * turn;
    p.tail.lift += 0.22 * bump(t, 0.29, 0.16);
    p.tail.curlUp += 0.43 * turn;
}

test "both washes start and finish seated and reach the same side in either direction" {
    for ([_]f64{ -1.2, -0.55, 0.55, 1.2 }) |yaw| {
        for ([_]bool{ false, true }) |turn| {
            for ([_]f64{ 0, 1 }) |t| {
                try std.testing.expectEqualDeep(clips.sample(.sit, t, yaw), sample(turn, t, yaw));
            }
        }
        const paw = sample(false, 0.23, yaw);
        try std.testing.expect(paw.mouth.lick == 1);
        try std.testing.expect(if (yaw > 0) paw.legFR.y > 30 and paw.legFL.y == 0 else paw.legFL.y > 30 and paw.legFR.y == 0);
        const side = sample(true, 0.515, yaw);
        try std.testing.expect(side.mouth.lick == 1 and side.legFL.y == 0 and side.legFR.y == 0);
        // The muzzle should point back over the shoulder, opposite the body.
        try std.testing.expect((yaw + side.root.yaw + side.head.yaw) * yaw < 0);
    }
}

test "full turn faces away through three dips and lowers the hind paw before returning" {
    for ([_]f64{ -1.28, -0.53, 0.53, 1.28 }) |yaw| {
        for ([_]f64{ 0, 1 }) |t| {
            try std.testing.expectEqualDeep(clips.sample(.sit, t, yaw), deepWash(t, yaw));
        }
        const up = deepWash(0.58, yaw);
        for ([_]f64{ 0.414, 0.52, 0.647 }) |time| {
            const p = deepWash(time, yaw);
            try std.testing.expectApproxEqAbs(@as(f64, std.math.pi), @abs(yaw + p.root.yaw), 1e-9);
            try std.testing.expect((if (yaw > 0) p.legBR.y else p.legBL.y) > 40);
            try std.testing.expect(p.head.y < up.head.y - 5 and p.mouth.lick == 1);
            try std.testing.expect(p.legFL.y == 0 and p.legFR.y == 0);
        }
        const returning = deepWash(0.83, yaw);
        try std.testing.expect(returning.legBL.y == 0 and returning.legBR.y == 0);
    }
}
