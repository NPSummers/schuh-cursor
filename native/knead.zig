//! Seated kneading. One paw stays planted while the other rolls up and reaches.
const std = @import("std");
const poses = @import("pose.zig");
const clips = @import("clips.zig");
const smooth = poses.smooth;
const mix = std.math.lerp;

// Ease into a run of quicker presses, then linger on the final one.
// The first and last short steps bring the paws out and tuck them away.
const beats = [_]f64{ 0, 0.102, 0.212, 0.313, 0.405, 0.491, 0.578, 0.672, 0.768, 0.883, 1 };
const steps = beats.len - 1;

fn beatAt(t: f64) f64 {
    for (beats[0..steps], beats[1..], 0..) |a, b, i| {
        if (t < b) return @as(f64, @floatFromInt(i)) + (t - a) / (b - a);
    }
    return steps;
}

pub fn sample(t: f64, yaw: f64) poses.Pose {
    var p = clips.sample(.sit, t, 0);
    const lean = clips.window(t, 0.01, 0.99, 0.18);
    p.fx.knead = lean;
    const beat = beatAt(t);
    const rhythm = clips.window(beat, 0, steps, 2.1);
    const phase = beat * std.math.pi;
    const sway = rhythm * @sin(phase);
    const nod = @sin(phase - 0.36);
    const dip = rhythm * nod * nod;

    // The shoulders transfer the load first. The hips stay quiet and the
    // head follows a little later, with one slow, contented blink.
    p.root.yaw += (@abs(yaw) - 0.245) * clips.window(beat, 0, steps, 1.1);
    p.chest.x += 3.1 * sway;
    p.chest.roll -= 0.205 * sway;
    p.chest.z += 8.3 * lean + 1.25 * dip;
    p.chest.y -= 2.6 * lean + 2.3 * dip;
    p.head.x += 2.25 * rhythm * @sin(phase - 0.63);
    p.head.y -= 9.3 * lean + 1.05 * dip + 1.6 * clips.bump(t, 0.63, 0.28);
    p.head.z += 8.4 * lean;
    p.head.yaw = mix(p.head.yaw, 0.14, lean);
    p.head.pitch += 0.26 * lean + 0.04 * dip;
    p.head.roll = mix(p.head.roll, -0.03, lean) - 0.075 * rhythm * @sin(phase - 0.76);
    p.eyes.happy = clips.window(t, 0.12, 0.93, 0.12);
    p.eyes.lookY -= lean;
    p.earL.splay += 0.15 * lean;
    p.earR.splay += 0.15 * lean;
    p.tail.lift += 0.11 * lean;
    p.tail.curlUp += 0.26 * clips.bump(t, 0.75, 0.17);

    // Tuck the hind feet behind the working paws before rocking forward.
    const tuck = clips.window(t, 0, 1, 0.12);
    p.legBL.z -= 10 * tuck;
    p.legBR.z -= 10 * tuck;
    p.legBL.x -= 4 * tuck;
    p.legBR.x += 4 * tuck;

    inline for (.{ "legFR", "legFL" }, 0..) |name, index| {
        const leg = &@field(p, name);
        const step = beat - @as(f64, @floatFromInt(index));
        const u = @mod(step, 2.0);
        const side: f64 = if (index == 0) -1 else 1;
        const out = clips.window(step, 0.1, 8.9, 0.62);
        // Curl on the way up, unfold before touching down, then keep the
        // pad in place until the other paw has taken the weight.
        const lift = smooth(u, 0.08, 0.39) * (1 - smooth(u, 0.49, 0.90));
        const curl = clips.window(u, 0.04, 0.76, 0.31);
        const strength = 0.39 + 0.61 * rhythm;
        // Arc around the white bib as the feet step out of the sit.
        const passing = 4 * out * (1 - out);
        leg.x += side * (3.6 * out + 1.15 * lift + 3.5 * passing);
        leg.z += out * (21.5 + 2.8 * clips.bump(u, 0.69, 0.215) - 4.5 * curl * out);
        leg.y += 8.6 * lift * strength * (0.48 + 0.52 * out);
        leg.curl = 0.7 * curl * strength;
        leg.press = out * clips.window(u, 0.90, 2.0, 0.37) * strength;
    }
    return if (yaw > 0) clips.mirror(p) else p;
}

test "kneading starts and ends seated and shifts weight to the planted paw" {
    for ([_]f64{ -1.25, -0.55, 0.55, 1.25 }) |yaw| {
        for ([_]f64{ 0, 1 }) |t|
            try std.testing.expectEqualDeep(clips.sample(.sit, t, yaw), sample(t, yaw));
        var last_lift: i8 = 0;
        var presses: usize = 0;
        for (0..381) |frame| {
            const p = sample(@as(f64, @floatFromInt(frame)) / 380, yaw);
            try std.testing.expect(p.legBL.y == 0 and p.legBR.y == 0);
            try std.testing.expect(p.legFL.y == 0 or p.legFR.y == 0);
            inline for (.{ "legFL", "legFR" }) |name| {
                const paw = @field(p, name);
                if (paw.press > 0) {
                    try std.testing.expect(paw.y == 0 and paw.curl == 0);
                    try std.testing.expectApproxEqAbs(39.5, paw.z, 0.001);
                }
            }
            if (@max(p.legFL.y, p.legFR.y) < 5) continue;
            const lift: i8 = if (p.legFL.y > 0) 1 else -1;
            try std.testing.expect(if (lift > 0) p.chest.x < 0 else p.chest.x > 0);
            try std.testing.expect(if (lift > 0) p.legFR.press > 0 else p.legFL.press > 0);
            if (lift != last_lift) presses += 1;
            last_lift = lift;
        }
        try std.testing.expectEqual(8, presses);
    }
}

test "kneading keeps both front mittens visible from either side" {
    const sk = @import("skeleton.zig");
    for ([_]f64{ -1.25, -0.55, 0.55, 1.25 }) |yaw| {
        for (20..81) |frame| {
            var p = sample(@as(f64, @floatFromInt(frame)) / 100, yaw);
            p.root.yaw += yaw;
            const mesh = sk.solve(p);
            const l = sk.project(mesh.legs[0].foot);
            const r = sk.project(mesh.legs[1].foot);
            try std.testing.expect(l.x - r.x > 16);
        }
    }
}
