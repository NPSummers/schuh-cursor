//! Procedural animation curves. Clip times are normalized to [0, 1], angles
//! are radians, and the key poses below specify only the changing channels.
const std = @import("std");
const poses = @import("pose.zig");
const Pose = poses.Pose;
const smooth = poses.smooth;
const pi: f64 = std.math.pi;
const tau = 2 * pi;
const deg = pi / 180.0;
const clamp = std.math.clamp;

fn sine(t: f64) f64 {
    return @sin(t * tau);
}
fn cosine(t: f64) f64 {
    return @cos(t * tau);
}
fn rise(t: f64) f64 {
    return 0.5 - 0.5 * cosine(t);
}
fn fraction(t: f64) f64 {
    return t - @floor(t);
}

pub fn bump(t: f64, center: f64, width: f64) f64 {
    const phase = @abs(t - center) / width;
    return if (phase >= 1) 0 else (1 + @cos(pi * phase)) / 2;
}
pub fn window(t: f64, start: f64, end: f64, edge: f64) f64 {
    return smooth(t, start, start + edge) * (1 - smooth(t, end - edge, end));
}

pub fn over(base: Pose, patch: anytype) Pose {
    var out = base;
    inline for (std.meta.fields(@TypeOf(patch))) |joint| {
        const values = @field(patch, joint.name);
        inline for (std.meta.fields(joint.type)) |field|
            @field(@field(out, joint.name), field.name) = @field(values, field.name);
    }
    return out;
}

pub const Key = struct {
    t: f64,
    pose: Pose,
    hit: bool = false,
};

// Shape-preserving cubic Hermite interpolation. A contact key arrives at
// twice the incoming slope and departs at rest, for a crisp paw or body hit.
fn tangent(interval_a: f64, interval_b: f64, slope_a: f64, slope_b: f64) f64 {
    if (slope_a * slope_b <= 0) return 0;
    const wa = 2 * interval_b + interval_a;
    const wb = interval_b + 2 * interval_a;
    return (wa + wb) / (wa / slope_a + wb / slope_b);
}
fn hermite(a: f64, b: f64, slope_a: f64, slope_b: f64, dt: f64, u: f64) f64 {
    const q = u * u;
    const cube = q * u;
    return (2 * cube - 3 * q + 1) * a + (cube - 2 * q + u) * dt * slope_a + (3 * q - 2 * cube) * b + (cube - q) * dt * slope_b;
}

const Segment = struct {
    i: usize,
    dt: f64,
    u: f64,

    fn at(keys: []const Key, t: f64, delay: f64) Segment {
        // Start and finish in sync with the body; delay only in mid-motion.
        const phase = if (delay > 0) clamp(t - delay * window(t, 0, 1, 3 * delay), 0, 1) else t;
        var i: usize = 0;
        while (i + 2 < keys.len and phase >= keys[i + 1].t) : (i += 1) {}
        const dt = keys[i + 1].t - keys[i].t;
        return .{ .i = i, .dt = dt, .u = clamp((phase - keys[i].t) / dt, 0, 1) };
    }

    fn channel(self: Segment, keys: []const Key, comptime group: []const u8, comptime name: []const u8) f64 {
        const i = self.i;
        const a = @field(@field(keys[i].pose, group), name);
        const b = @field(@field(keys[i + 1].pose, group), name);
        const slope = (b - a) / self.dt;
        var outgoing: f64 = 0;
        var incoming: f64 = 0;
        if (i > 0 and !keys[i].hit) {
            const before = @field(@field(keys[i - 1].pose, group), name);
            const dt = keys[i].t - keys[i - 1].t;
            outgoing = tangent(dt, self.dt, (a - before) / dt, slope);
        }
        if (i + 2 < keys.len) {
            const after = @field(@field(keys[i + 2].pose, group), name);
            const dt = keys[i + 2].t - keys[i + 1].t;
            incoming = if (keys[i + 1].hit) 2 * slope else tangent(self.dt, dt, slope, (after - b) / dt);
        }
        return hermite(a, b, outgoing, incoming, self.dt, self.u);
    }
};

pub fn sequence(keys: []const Key, t: f64, tail_delay: f64, ear_delay: f64, head_delay: f64) Pose {
    @setEvalBranchQuota(8000);
    const body = Segment.at(keys, t, 0);
    const ears = Segment.at(keys, t, ear_delay);
    const tail = Segment.at(keys, t, tail_delay);
    const head = Segment.at(keys, t, head_delay);
    var p: Pose = undefined;
    inline for (std.meta.fields(Pose)) |joint| {
        const eq = std.mem.eql;
        const phase = if (comptime eq(u8, joint.name, "tail")) tail else if (comptime eq(u8, joint.name, "head")) head else if (comptime eq(u8, joint.name, "earL") or eq(u8, joint.name, "earR")) ears else body;
        inline for (std.meta.fields(joint.type)) |field|
            @field(@field(p, joint.name), field.name) = phase.channel(keys, joint.name, field.name);
    }
    return p;
}

pub fn turnFeet(p: *Pose, angle: f64, stride: f64, duty: f64, lift: f64, weight: f64) void {
    inline for (.{ "legFL", "legBR", "legFR", "legBL" }, .{ 0.0, 0.04, 0.5, 0.54 }) |name, offset| {
        const phase = fraction(angle / stride - offset);
        const leg = &@field(p, name);
        var turn = stride * (duty / 2 - phase);
        if (phase >= duty) {
            const t = (phase - duty) / (1 - duty);
            turn = stride * duty * (smooth(t, 0, 1) - 0.5);
            const arc = @sin(pi * t);
            leg.y += lift * weight * arc;
            leg.curl = @max(leg.curl, 0.9 * weight * arc * arc);
        }
        turn *= weight;
        const x = leg.x;
        leg.x = x * @cos(turn) + leg.z * @sin(turn);
        leg.z = leg.z * @cos(turn) - x * @sin(turn);
    }
}

pub fn shake(p: *Pose, t: f64, lo: f64, hi: f64, turns: f64) void {
    if (t <= lo or t >= hi) return;
    const progress = (t - lo) / (hi - lo);
    const strength = std.math.pow(f64, @sin(pi * progress), 1.2);
    const phase = turns * progress;
    const flick = sine(phase - 0.16);
    p.head.roll += 15 * deg * strength * sine(phase);
    p.head.yaw += 13 * deg * strength * sine(phase);
    p.earL.splay += 20 * deg * strength * (0.6 - flick);
    p.earR.splay += 20 * deg * strength * (0.6 + flick);
    p.chest.roll += 4 * deg * strength * sine(phase - 0.1);
    p.tail.curlSide -= 14 * deg * strength * sine(phase - 0.3);
    p.eyes.open *= 1 - 0.95 * smooth(progress, 0, 0.2) * (1 - smooth(progress, 0.8, 1));
}

const standing = Pose{
    .pelvis = .{ .y = 28, .z = -16.5 },
    .chest = .{ .y = 29.5, .z = 14 },
    .head = .{ .y = 53, .z = 23 },
};

pub fn idle(t: f64) Pose {
    var p = standing;
    const breath = rise(2 * t);
    p.chest.y += 0.9 * breath;
    p.pelvis.y += 0.5 * breath;
    p.head.y += 1.4 * rise(2 * t - 0.08);
    p.head.x = 0.9 * sine(t);
    p.head.yaw = 6 * deg * bump(t, 0.62, 0.2);
    p.head.roll = 4 * deg * bump(t, 0.62, 0.22);
    p.pelvis.x = 0.7 * sine(t);
    p.chest.x = p.pelvis.x;
    p.tail.lift = 50 * deg;
    p.tail.side = 14 * deg * sine(t);
    p.tail.curlSide = 30 * deg * sine(t - 0.14);
    p.tail.curlUp = 55 * deg + 8 * deg * sine(2 * t - 0.2);
    p.eyes.open = 1 - bump(t, 0.3, 0.035);
    const twitch = bump(t, 0.545, 0.022) + 0.7 * bump(t, 0.6, 0.022);
    p.earL.splay = 24 * deg * twitch;
    p.earL.pitch = 14 * deg * twitch;
    return p;
}

const rest = idle(0);

// Foot motion is linear against the ground. Match that velocity at both
// ends of the return swing to avoid skating as the paw leaves the floor.
const Step = struct {
    z: f64,
    y: f64 = 0,
    curl: f64 = 0,
    swing: f64 = 0,
    fn at(t: f64, stride: f64, duty: f64, height: f64) Step {
        const phase = fraction(t);
        const half = stride * duty / 2;
        if (phase < duty) return .{ .z = half - stride * phase };
        const lift = (phase - duty) / (1 - duty);
        const slope = -stride * (1 - duty);
        const curl = @sin(pi * std.math.pow(f64, lift, 0.7));
        return .{
            .z = hermite(-half, half, slope, slope, 1, lift),
            .y = height * std.math.pow(f64, @sin(pi * std.math.pow(f64, lift, 0.85)), 1.25),
            .curl = curl * curl,
            .swing = @sin(pi * lift),
        };
    }
};

fn walk(t: f64) Pose {
    var p = standing;
    inline for (.{ "legBL", "legFL", "legBR", "legFR" }, .{ 0.0, 0.25, 0.5, 0.75 }) |name, offset| {
        const step = Step.at(t - offset, 40, 0.62, if (name[3] == 'F') 10.5 else 9);
        const leg = &@field(p, name);
        leg.z += step.z;
        leg.y = step.y;
        leg.curl = 0.8 * step.curl;
        leg.x = @as(f64, if (name[4] == 'L') 1 else -1) * (8.6 - 1.4 * step.swing);
    }
    p.pelvis.y = 27.4 + 1.3 * cosine(2 * t - 0.62);
    p.chest.y = 29 + 1.3 * cosine(2 * t - 0.62 - 0.5);
    p.pelvis.x = 1.6 * cosine(t - 0.31);
    p.chest.x = 1.4 * cosine(t - 0.56);
    p.pelvis.roll = 6 * deg * cosine(t - 0.31);
    p.chest.roll = 5 * deg * cosine(t - 0.56);
    p.head.y = 52 + 1.2 * cosine(2 * t - 1.28);
    p.head.z = 24.5 + 0.8 * cosine(2 * t - 0.3);
    p.head.x = cosine(t - 0.62);
    p.head.pitch = 3 * deg + 2.2 * deg * cosine(2 * t - 0.2);
    p.head.roll = -2 * deg * cosine(t - 0.6);
    p.earL.pitch = 5 * deg + 3 * deg * cosine(2 * t - 0.45);
    p.earR.pitch = p.earL.pitch;
    p.tail = .{
        .lift = 48 * deg + 4 * deg * cosine(2 * t - 0.8),
        .curlUp = 62 * deg + 9 * deg * cosine(2 * t - 1.05),
        .side = 12 * deg * cosine(t - 0.45),
        .curlSide = 30 * deg * cosine(t - 0.68),
    };
    return p;
}

fn run(t: f64) Pose {
    var p = standing;
    inline for (.{ "legBL", "legBR", "legFR", "legFL" }, .{ 0.0, 0.07, 0.43, 0.51 }) |name, offset| {
        const front = name[3] == 'F';
        const step = Step.at(t - offset, 100, 0.27, if (front) 13 else 12);
        const leg = &@field(p, name);
        leg.z = @as(f64, if (front) 22 else -16) + step.z;
        leg.y = step.y;
        leg.curl = 0.9 * step.curl;
        leg.x = @as(f64, if (name[4] == 'L') 1 else -1) * @as(f64, if (front) 7.5 else 9);
    }
    const extension = cosine(t - 0.36);
    const lift = 0.5 + 0.5 * cosine(2 * t - 0.74);
    p.pelvis.y = 26 + 4 * lift + 4.5 * cosine(t - 0.86);
    p.chest.y = 27 + 4 * lift + 4 * cosine(t - 0.3);
    p.pelvis.z = -16 - 4.5 * extension;
    p.chest.z = 14 + 5 * extension;
    p.head.y = 47 + 4 * lift + 2.6 * extension;
    p.head.z = 27 + 5 * extension;
    p.head.pitch = 7 * deg - 6 * deg * cosine(t - 0.42);
    p.earL.pitch = 18 * deg + 7 * deg * cosine(t - 0.62);
    p.earR.pitch = p.earL.pitch;
    p.earL.splay = 6 * deg;
    p.earR.splay = 6 * deg;
    p.tail = .{
        .lift = 20 * deg + 13 * deg * cosine(t - 0.16),
        .curlUp = 12 * deg + 28 * deg * cosine(t - 0.42),
        .side = 5 * deg * sine(t),
        .curlSide = 10 * deg * sine(t - 0.15),
        .wave = 0.1,
        .phase = -tau * t,
    };
    p.shadow.scale = 1 - 0.1 * lift;
    p.shadow.alpha = 1 - 0.15 * lift;
    return p;
}

const sitting = Pose{
    .pelvis = .{ .y = 14, .z = -6 },
    .chest = .{ .y = 33, .z = 3.5 },
    .head = .{ .y = 62.5, .z = 12, .yaw = 0.47, .roll = 0.15, .pitch = -0.04 },
    .legFL = .{ .x = 7.5, .z = 18 },
    .legFR = .{ .x = -7.5, .z = 18 },
    .legBL = .{ .x = 16, .z = 8 },
    .legBR = .{ .x = -16, .z = 8 },
    .tail = .{ .lift = 0, .side = 2.35, .curlUp = 0, .curlSide = -2.1 },
};

fn sit(t: f64) Pose {
    var p = sitting;
    p.chest.y += 0.9 * rise(2 * t);
    p.head.y += 1.3 * rise(2 * t - 0.08);
    p.head.x = 0.5 * sine(t);
    p.head.roll += 3 * deg * sine(t);
    p.tail.curlSide += 16 * deg * sine(t - 0.1);
    p.tail.side += 4 * deg * sine(t);
    p.tail.curlUp += 14 * deg * bump(t, 0.55, 0.13);
    p.eyes.open = 1 - bump(t, 0.4, 0.035);
    const twitch = bump(t, 0.7, 0.025);
    p.earR.splay += 22 * deg * twitch;
    p.earR.pitch += 12 * deg * twitch;
    return p;
}

const curled = Pose{
    .pelvis = .{ .x = 6, .y = 12, .z = -15 },
    .chest = .{ .x = -2, .y = 12, .z = 5 },
    .head = .{ .x = 4, .y = 14, .z = 22, .yaw = 52 * deg, .pitch = 10 * deg, .roll = 14 * deg },
    .earL = .{ .pitch = 8 * deg, .splay = 6 * deg },
    .earR = .{ .pitch = 8 * deg, .splay = 4 * deg },
    .legFL = .{ .x = 13, .z = 9, .curl = 1 },
    .legFR = .{ .x = -4, .z = 16, .curl = 1 },
    .legBL = .{ .x = 17, .z = 1, .curl = 0.6 },
    .legBR = .{ .x = -9, .z = -10, .curl = 0.6 },
    .tail = .{ .lift = -10 * deg, .side = 84 * deg, .curlUp = 0, .curlSide = 140 * deg },
    .eyes = .{ .open = 0 },
    .shadow = .{ .scale = 1.05 },
};

fn sleep(t: f64) Pose {
    var p = curled;
    const breath = rise(t);
    p.root.squash = 1 + 0.035 * breath;
    p.chest.y += 1.3 * breath;
    p.pelvis.y += breath;
    p.head.y += 0.7 * rise(t - 0.08);
    p.tail.curlSide += 5 * deg * breath;
    p.earL.splay += 14 * deg * (bump(t, 0.72, 0.03) + 0.6 * bump(t, 0.79, 0.03));
    p.fx.zzz = 1;
    p.fx.phase = t;
    return p;
}

const sleeping = sleep(0);
const lie_keys = blk: {
    @setEvalBranchQuota(12000);
    const upright = over(sitting, .{ .head = .{ .pitch = 3 * deg } });
    const crouch = over(sitting, .{
        .pelvis = .{ .y = 11, .z = -12 },
        .chest = .{ .y = 12, .z = 6 },
        .head = .{ .y = 32, .z = 16, .pitch = 6 * deg, .yaw = 8 * deg },
        .legFL = .{ .x = 8, .z = 24 },
        .legFR = .{ .x = -8, .z = 24 },
        .legBL = .{ .x = 13, .z = -5 },
        .legBR = .{ .x = -12, .z = -6 },
        .tail = .{ .side = 112 * deg, .curlSide = 0 },
        .eyes = .{ .open = 0.78 },
    });
    const tuck = over(curled, .{
        .pelvis = .{ .y = 13 },
        .chest = .{ .y = 13 },
        .head = .{ .y = 22, .x = 5, .z = 21, .yaw = 36 * deg, .roll = 5 * deg, .pitch = 2 * deg },
        .legFL = .{ .z = 19, .curl = 0.6 },
        .legFR = .{ .z = 19, .curl = 0.6 },
        .tail = .{ .curlSide = 100 * deg },
        .eyes = .{ .open = 0.08 },
    });
    const sink = over(sleeping, .{ .root = .{ .squash = 0.95 }, .head = .{ .y = 13.2 }, .fx = .{ .zzz = 0 } });
    break :blk [_]Key{
        .{ .t = 0, .pose = rest },                                        .{ .t = 0.26, .pose = upright },
        .{ .t = 0.36, .pose = over(upright, .{ .head = .{ .y = 61 } }) }, .{ .t = 0.58, .pose = crouch },
        .{ .t = 0.78, .pose = tuck },                                     .{ .t = 0.9, .pose = sink },
        .{ .t = 1, .pose = sleeping },
    };
};

fn lieDown(t: f64) Pose {
    var p = sequence(&lie_keys, t, 0.05, 0.03, 0.02);
    p.eyes.open *= 1 - bump(t, 0.33, 0.045);
    p.legBL.y += 3.5 * bump(t, 0.12, 0.07);
    p.legBR.y += 3.5 * bump(t, 0.19, 0.07);
    p.legFL.y += 3 * bump(t, 0.43, 0.05);
    p.legFR.y += 3 * bump(t, 0.5, 0.05);
    p.fx.zzz = smooth(t, 0.92, 1);
    p.fx.phase = 0;
    return p;
}

const wake_keys = blk: {
    @setEvalBranchQuota(12000);
    const peek = over(curled, .{
        .head = .{ .y = 24, .x = 8, .yaw = 26 * deg, .roll = 4 * deg, .pitch = 0 },
        .eyes = .{ .open = 0.55 },
    });
    const upright = over(rest, .{
        .pelvis = .{ .y = 21, .z = -14 },
        .chest = .{ .y = 19, .z = 7 },
        .head = .{ .y = 40, .z = 18, .pitch = 4 * deg },
        .legFL = .{ .z = 20 },
        .legFR = .{ .z = 20 },
        .tail = .{ .lift = 30 * deg, .side = 20 * deg, .curlSide = 30 * deg },
        .eyes = .{ .open = 0.6 },
    });
    const stretch = over(rest, .{
        .pelvis = .{ .y = 32, .z = -18 },
        .chest = .{ .y = 13, .z = 7 },
        .head = .{ .y = 27, .z = 21, .pitch = -8 * deg },
        .legFL = .{ .x = 11, .z = 38 },
        .legFR = .{ .x = -11, .z = 38 },
        .legBL = .{ .x = 11, .z = -18 },
        .legBR = .{ .x = -11, .z = -18 },
        .earL = .{ .pitch = 13 * deg, .splay = 10 * deg },
        .earR = .{ .pitch = 13 * deg, .splay = 10 * deg },
        .tail = .{ .lift = 88 * deg, .curlUp = 55 * deg },
        .eyes = .{ .open = 0 },
    });
    const reach = over(stretch, .{
        .pelvis = .{ .y = 33.5, .z = -19 },
        .chest = .{ .y = 11.5 },
        .head = .{ .y = 25, .pitch = -14 * deg },
        .legFL = .{ .z = 40 },
        .legFR = .{ .z = 40 },
        .tail = .{ .lift = 96 * deg, .curlUp = 40 * deg },
    });
    const recover = over(rest, .{
        .pelvis = .{ .y = 27 },
        .chest = .{ .y = 31, .z = 15 },
        .head = .{ .y = 55, .z = 24, .pitch = -3 * deg },
        .eyes = .{ .open = 0.35 },
    });
    break :blk [_]Key{
        .{ .t = 0, .pose = sleeping },                                  .{ .t = 0.13, .pose = peek },
        .{ .t = 0.2, .pose = over(peek, .{ .head = .{ .y = 24.6 } }) }, .{ .t = 0.34, .pose = upright },
        .{ .t = 0.46, .pose = stretch },                                .{ .t = 0.6, .pose = reach },
        .{ .t = 0.74, .pose = recover },                                .{ .t = 0.9, .pose = rest },
        .{ .t = 1, .pose = rest },
    };
};

fn wake(t: f64) Pose {
    var p = sequence(&wake_keys, t, 0.035, 0.025, 0);
    p.fx.zzz = 1 - smooth(t, 0, 0.09);
    p.fx.phase = 0;
    p.legFL.y += 4 * bump(t, 0.27, 0.05) + 3 * bump(t, 0.4, 0.05) + 5 * bump(t, 0.66, 0.05);
    p.legFR.y += 4 * bump(t, 0.31, 0.05) + 3 * bump(t, 0.43, 0.05) + 5 * bump(t, 0.7, 0.05);
    p.tail.curlSide += 8 * deg * (window(t, 0.44, 0.62, 0.05) * @sin(t * 230));
    shake(&p, t, 0.76, 0.93, 3.5);
    p.eyes.open *= 1 - bump(t, 0.17, 0.03);
    return p;
}

// The right-paw swat starts from a mirrored rest pose and is mirrored back
// after interpolation. This keeps even the asymmetric rest tail continuous.
pub fn mirror(p: Pose) Pose {
    @setEvalBranchQuota(10000);
    var out = p;
    inline for (.{ "ear", "legF", "legB" }) |joint| {
        const left = joint ++ "L";
        const right = joint ++ "R";
        inline for (std.meta.fields(@TypeOf(@field(p, left)))) |field| {
            @field(@field(out, left), field.name) = @field(@field(p, right), field.name);
            @field(@field(out, right), field.name) = @field(@field(p, left), field.name);
        }
    }
    inline for (std.meta.fields(Pose)) |joint| {
        inline for (.{ "x", "yaw", "roll", "side", "curlSide", "lookX" }) |field| {
            if (@hasField(joint.type, field)) {
                const value = &@field(@field(out, joint.name), field);
                value.* = -value.*;
            }
        }
    }
    out.fx.impactL = p.fx.impactR;
    out.fx.impactR = p.fx.impactL;
    return out;
}

const hit_time = 0.4;
fn swatKeys(comptime base: Pose, comptime far: bool) [6]Key {
    @setEvalBranchQuota(15000);
    const reach = over(base, .{
        .root = .{ .yaw = if (far) 24 * deg else 0 },
        .pelvis = .{ .x = 0, .y = 21, .z = if (far) -13 else -15 },
        .chest = .{ .x = -4, .y = 36, .z = if (far) 7 else 2, .roll = 10 * deg },
        .head = .{ .x = -9, .y = 57, .z = if (far) 14 else 6, .yaw = if (far) 2 * deg else 4 * deg, .pitch = 2 * deg, .roll = if (far) -16 * deg else -14 * deg },
        .legFL = .{ .x = if (far) 38 else 27, .y = if (far) 55 else 47, .z = if (far) 10 else 26, .curl = if (far) 0.1 else 0.15 },
        .legFR = .{ .z = 16 },
        .earL = .{ .pitch = 10 * deg },
        .earR = .{ .pitch = 10 * deg },
        .tail = .{ .side = -10 * deg, .curlSide = -24 * deg },
    });
    const contact = over(base, .{
        .pelvis = .{ .x = 0, .y = 26.5, .z = -12 },
        .chest = .{ .x = 2, .y = 20.5, .z = 18, .roll = 7 * deg },
        .head = .{ .x = 0, .y = 39, .z = 25, .yaw = 6 * deg, .pitch = 14 * deg, .roll = 5 * deg },
        .legFL = .{ .x = 5, .y = 0, .z = 40, .curl = 0 },
        .legFR = .{ .z = 16 },
        .earL = .{ .pitch = 24 * deg, .splay = 6 * deg },
        .earR = .{ .pitch = 24 * deg, .splay = 6 * deg },
        .tail = .{ .lift = 60 * deg, .side = 4 * deg, .curlSide = 4 * deg },
    });
    const sink = over(contact, .{ .chest = .{ .y = 19.8 }, .head = .{ .y = 38 }, .legFL = .{ .z = 40.6 } });
    const retreat = over(base, .{
        .chest = .{ .y = 28, .z = 14.5 },
        .head = .{ .y = 50, .z = 23.5, .pitch = 4 * deg },
        .legFL = .{ .x = 9, .y = 7, .z = 25, .curl = 0.5 },
    });
    return .{
        .{ .t = 0, .pose = base },                        .{ .t = 0.24, .pose = reach },
        .{ .t = hit_time, .pose = contact, .hit = true }, .{ .t = 0.55, .pose = sink },
        .{ .t = 0.76, .pose = retreat },                  .{ .t = 1, .pose = base },
    };
}

const swat_keys = [_][2][6]Key{
    .{ swatKeys(rest, false), swatKeys(rest, true) },
    .{ swatKeys(mirror(rest), false), swatKeys(mirror(rest), true) },
};

const both_keys = blk: {
    @setEvalBranchQuota(12000);
    const dip = over(rest, .{
        .pelvis = .{ .y = 22, .z = -15 },
        .chest = .{ .y = 25, .z = 9 },
        .head = .{ .x = 0, .y = 46, .z = 19, .pitch = 6 * deg },
        .earL = .{ .pitch = 8 * deg },
        .earR = .{ .pitch = 8 * deg },
        .legFL = .{ .x = 11, .y = 4, .z = 19, .curl = 0.5 },
        .legFR = .{ .x = -11, .y = 4, .z = 19, .curl = 0.5 },
    });
    const reach = over(rest, .{
        .pelvis = .{ .x = 0, .y = 21, .z = -13 },
        .chest = .{ .x = 0, .y = 43, .z = 0 },
        .head = .{ .x = 0, .y = 65, .z = 6, .yaw = 0, .pitch = -4 * deg, .roll = 0 },
        .earL = .{ .pitch = 10 * deg, .splay = 8 * deg },
        .earR = .{ .pitch = 10 * deg, .splay = 8 * deg },
        .tail = .{ .lift = 25 * deg, .curlUp = 50 * deg, .side = 0, .curlSide = 0 },
        .eyes = .{ .open = 1.12 },
        .legFL = .{ .x = 39, .y = 58, .z = 9, .curl = 0.1 },
        .legFR = .{ .x = -39, .y = 58, .z = 9, .curl = 0.1 },
    });
    const contact = over(rest, .{
        .pelvis = .{ .x = 0, .y = 28, .z = -11 },
        .chest = .{ .x = 0, .y = 19.5, .z = 18 },
        .head = .{ .x = 0, .y = 37, .z = 26, .yaw = 0, .pitch = 16 * deg, .roll = 0 },
        .earL = .{ .pitch = 28 * deg, .splay = 10 * deg },
        .earR = .{ .pitch = 28 * deg, .splay = 10 * deg },
        .tail = .{ .lift = 72 * deg, .side = 0, .curlSide = 0 },
        .legFL = .{ .x = 7.5, .y = 0, .z = 40, .curl = 0 },
        .legFR = .{ .x = -7.5, .y = 0, .z = 40, .curl = 0 },
    });
    const sink = over(contact, .{ .chest = .{ .y = 18.6 }, .head = .{ .y = 35.5 } });
    const retreat = over(rest, .{
        .chest = .{ .y = 28, .z = 14.5 },
        .head = .{ .x = 0, .y = 50, .z = 23.5, .pitch = 4 * deg },
        .legFL = .{ .x = 9.5, .y = 6, .z = 25, .curl = 0.5 },
        .legFR = .{ .x = -9.5, .y = 6, .z = 25, .curl = 0.5 },
    });
    break :blk [_]Key{
        .{ .t = 0, .pose = rest },                        .{ .t = 0.07, .pose = dip },  .{ .t = 0.27, .pose = reach },
        .{ .t = hit_time, .pose = contact, .hit = true }, .{ .t = 0.56, .pose = sink }, .{ .t = 0.78, .pose = retreat },
        .{ .t = 1, .pose = rest },
    };
};

// Counter-rotate supporting paws so they stay planted through the reach.
fn plant(leg: anytype, angle: f64) void {
    const x = leg.x;
    leg.x = x * @cos(angle) - leg.z * @sin(angle);
    leg.z = leg.z * @cos(angle) + x * @sin(angle);
}

fn swat(clip: poses.Clip, t: f64, yaw: f64) Pose {
    var p: Pose = undefined;
    if (clip == .pawBoth) {
        p = sequence(&both_keys, t, 0.07, 0.03, 0);
        p.root.yaw += -38 * deg * @sin(yaw) * smooth(t, 0.04, 0.24) * (1 - smooth(t, 0.28, hit_time));
    } else {
        const keys = &swat_keys[@intFromBool(clip == .pawRight)];
        const side = if (clip == .pawLeft) -@sin(yaw) else @sin(yaw);
        const far = @max(smooth(side, -0.6, 0.6), smooth(-@cos(yaw), -0.1, 0.6));
        const near_pose = sequence(&keys[0], t, 0.07, 0.03, 0);
        const far_pose = sequence(&keys[1], t, 0.07, 0.03, 0);
        p = poses.blend(near_pose, far_pose, far);
        plant(&p.legFR, p.root.yaw);
    }
    plant(&p.legBL, p.root.yaw);
    plant(&p.legBR, p.root.yaw);
    if (t >= hit_time) {
        const progress = (t - hit_time) / 0.36;
        p.fx.impactL = std.math.pow(f64, clamp(1 - progress, 0, 1), 1.4);
        if (clip == .pawBoth) p.fx.impactR = p.fx.impactL;
        p.fx.phase = if (t < 1) clamp(progress, 0, 1) else 0;
    }
    return if (clip == .pawRight) mirror(p) else p;
}

const purr_keys = blk: {
    @setEvalBranchQuota(6000);
    const lower = over(rest, .{
        .chest = .{ .y = 27 },
        .head = .{ .y = 49, .pitch = 6 * deg },
        .pelvis = .{ .y = 26 },
        .tail = .{ .lift = 60 * deg },
    });
    const proud = over(rest, .{
        .chest = .{ .y = 32, .z = 14 },
        .pelvis = .{ .y = 29.5 },
        .head = .{ .y = 57, .z = 22, .pitch = -7 * deg },
        .tail = .{ .lift = 90 * deg, .curlUp = 6 * deg },
    });
    const settle = over(rest, .{ .chest = .{ .y = 28.5 }, .head = .{ .y = 51 } });
    break :blk [_]Key{
        .{ .t = 0, .pose = rest },      .{ .t = 0.07, .pose = lower },
        .{ .t = 0.17, .pose = proud },  .{ .t = 0.84, .pose = proud },
        .{ .t = 0.93, .pose = settle }, .{ .t = 1, .pose = rest },
    };
};

fn purr(t: f64) Pose {
    var p = sequence(&purr_keys, t, 0.03, 0.02, 0);
    const strength = window(t, 0.07, 0.95, 0.1);
    // Integrate a turn with a constant speed middle and short ramps.
    const u = clamp((t - 0.09) / 0.8, 0, 1);
    const ramp: f64 = 0.16;
    const angle = if (u < ramp) u * u / (2 * ramp) else if (u > 1 - ramp) 1 - ramp - (1 - u) * (1 - u) / (2 * ramp) else u - ramp / 2;
    p.root.yaw = if (t >= 0.89) tau else tau * angle / (1 - ramp);
    const phase = p.root.yaw / tau * 6;
    turnFeet(&p, p.root.yaw, tau / 6, 0.56, 12, window(t, 0.08, 0.92, 0.07));
    p.chest.y += 1.9 * strength * rise(2 * phase - 0.05);
    p.pelvis.y += 1.6 * strength * rise(2 * phase - 0.12);
    p.head.y += 2 * strength * rise(2 * phase - 0.16);
    p.head.roll += 7 * deg * strength * sine(phase - 0.1);
    p.head.yaw += 14 * deg * strength;
    p.chest.roll += 4 * deg * strength * sine(phase);
    p.pelvis.roll -= 4 * deg * strength * sine(phase);
    p.tail.wave += 0.1 * strength;
    p.tail.phase = -tau * 9 * t;
    p.tail.curlSide += 9 * deg * strength * @sin(tau * 17 * t) - 10 * deg * strength * window(t, 0.1, 0.9, 0.15);
    p.eyes.happy = smooth(t, 0.09, 0.14) * (1 - smooth(t, 0.9, 0.95));
    p.fx.purr = strength;
    p.fx.hearts = window(t, 0.16, 0.97, 0.1);
    p.fx.phase = if (t < 1) fraction(t * 2) else 0;
    return p;
}

fn roll(t: f64) Pose {
    var p = Pose{
        .root = .{ .pivotY = 22, .pitch = tau * t },
        .pelvis = .{ .y = 18, .z = -10 },
        .chest = .{ .y = 26, .z = 0 },
        .head = .{ .y = 21, .z = 14, .pitch = 32 * deg },
        .legFL = .{ .x = 7, .y = 3, .z = 6, .curl = 1 },
        .legFR = .{ .x = -7, .y = 3, .z = 6, .curl = 1 },
        .legBL = .{ .x = 9, .y = 2, .z = -2, .curl = 1 },
        .legBR = .{ .x = -9, .y = 2, .z = -2, .curl = 1 },
        .tail = .{ .lift = -115 * deg, .curlUp = -120 * deg, .ground = 0 },
    };
    const tuck = std.math.pow(f64, 0.5 + 0.5 * @cos(p.root.pitch - 130 * deg), 1.5);
    p.earL.pitch = (10 + 85 * tuck) * deg;
    p.earR.pitch = p.earL.pitch;
    p.root.y = 2 * tuck;
    p.shadow.scale = 1 - 0.06 * tuck;
    return p;
}

pub fn sample(clip: poses.Clip, t: f64, yaw: f64) Pose {
    return switch (clip) {
        .idle => idle(t),
        .walk => walk(t),
        .run => run(t),
        .sit, .lieDown, .sleep, .wake => blk: {
            // The original rest poses face left. Mirror the local joints on
            // the opposite side so the face stays visible and the tail curls
            // behind the haunches throughout the sleep cycle.
            const p = switch (clip) {
                .sit => sit(t),
                .lieDown => lieDown(t),
                .sleep => sleep(t),
                .wake => wake(t),
                else => unreachable,
            };
            break :blk if (yaw > 0) mirror(p) else p;
        },
        .pawLeft, .pawRight, .pawBoth => swat(clip, t, yaw),
        .purr360 => purr(t),
        .roll => roll(t),
        .spinFall, .stretch, .meow, .pounce, .groom, .groomTurn, .groomDeep, .knead => unreachable,
    };
}

test "reference pose heights between authored keyframes" {
    const cases = [_]struct { poses.Clip, f64 }{
        .{ .idle, 54.06762224097291 },     .{ .walk, 50.83404192050239 },    .{ .run, 53.59363460494682 },
        .{ .sit, 63.491363509474844 },     .{ .lieDown, 61.21684724498416 }, .{ .sleep, 14.439169753989184 },
        .{ .wake, 37.99847308337096 },     .{ .pawLeft, 44.933671875 },      .{ .pawRight, 44.933671875 },
        .{ .pawBoth, 48.098934911242615 }, .{ .purr360, 58.21814324139655 }, .{ .roll, 21 },
    };
    for (cases) |case| try std.testing.expectApproxEqAbs(case[1], sample(case[0], 0.371, 0.42).head.y, 1e-9);
}

test "gaits, tucked roll and six-step turn match the reference" {
    const expect = std.testing.expectApproxEqAbs;
    const walking = walk(0.137);
    try expect(25.4122977110366, walking.legFL.z, 1e-9);
    try expect(0.09767795103779199, walking.legBR.curl, 1e-9);
    try expect(0.0487105069899172, walking.pelvis.roll, 1e-9);
    const running = run(0.427);
    try expect(2.905055911647479, running.legFL.y, 1e-9);
    try expect(-2.6829201261656834, running.tail.phase, 1e-9);
    const turning = purr(0.371);
    try expect(14.049223325519879, turning.legFL.x, 1e-9);
    try expect(8.018949510210916, turning.legBR.y, 1e-9);
    try expect(1.6099362700399034, roll(0.314).earL.pitch, 1e-9);
}

test "sleep transition uses delayed head, tail and ears" {
    const expect = std.testing.expectApproxEqAbs;
    const tuck = lieDown(0.422);
    try expect(0.4384747574838344, tuck.head.yaw, 1e-9);
    try expect(2.814460020065795, tuck.legFL.y, 1e-9);
    try expect(-2.087576207724823, tuck.tail.curlSide, 1e-9);
    const head_shake = wake(0.817);
    try expect(0.17002414079478653, head_shake.head.yaw, 1e-9);
    try expect(0.20202962631749966, head_shake.earR.splay, 1e-9);
    try expect(-0.2560920447333255, head_shake.tail.curlSide, 1e-9);
}

test "camera angle changes the swat while the other paws stay planted" {
    const expect = std.testing.expectApproxEqAbs;
    const left = swat(.pawLeft, 0.371, 0.42);
    try expect(15.6748334595332, left.legFL.y, 1e-9);
    try expect(15.904321817728526, left.legFR.z, 1e-9);
    const right = swat(.pawRight, 0.371, 0.42);
    try expect(11.969167605323015, right.legFL.x, 1e-9);
    try expect(17.94930716546679, right.legFR.y, 1e-9);
    const both = swat(.pawBoth, 0.337, 0.42);
    try expect(-12.356833306329037, both.legBR.x, 1e-9);
    try expect(-0.14535142219859631, both.root.yaw, 1e-9);
    try expect(0, swat(.pawRight, 0.399999, 0.42).fx.impactR, 1e-9);
    try expect(1, swat(.pawRight, 0.4, 0.42).fx.impactR, 1e-9);
}
