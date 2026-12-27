//! The procedural CatRig skeleton, in world units. Y is height and Z is forward.
const std = @import("std");
const Pose = @import("pose.zig").Pose;

pub const elevation = 22.0 * std.math.pi / 180.0;
pub const sin_elev = @sin(elevation);
pub const cos_elev = @cos(elevation);
pub const skull = Vec.init(27, 21.5, 22.5);
const up_axis = Vec.init(0, 1, 0);
const down = Vec.init(0, -1, 0);
const forward_axis = Vec.init(0, 0, 1);
const tail_segments = 12;

pub const Vec = struct {
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,

    pub fn init(x: f64, y: f64, z: f64) Vec {
        return .{ .x = x, .y = y, .z = z };
    }
    pub fn from(v: anytype) Vec {
        return init(v.x, v.y, v.z);
    }
    pub fn add(v: Vec, w: Vec) Vec {
        return init(v.x + w.x, v.y + w.y, v.z + w.z);
    }
    pub fn sub(v: Vec, w: Vec) Vec {
        return init(v.x - w.x, v.y - w.y, v.z - w.z);
    }
    pub fn scale(v: Vec, k: f64) Vec {
        return init(v.x * k, v.y * k, v.z * k);
    }
    pub fn dot(v: Vec, w: Vec) f64 {
        return v.x * w.x + v.y * w.y + v.z * w.z;
    }
    pub fn cross(v: Vec, w: Vec) Vec {
        return init(v.y * w.z - v.z * w.y, v.z * w.x - v.x * w.z, v.x * w.y - v.y * w.x);
    }
    pub fn len(v: Vec) f64 {
        return @sqrt(v.dot(v));
    }
    pub fn unitOr(v: Vec, fallback: Vec) Vec {
        const length = v.len();
        return if (length > 1e-6) v.scale(1 / length) else fallback;
    }
    pub fn unit(v: Vec) Vec {
        return v.unitOr(forward_axis);
    }
    pub fn lerp(v: Vec, w: Vec, t: f64) Vec {
        return v.add(w.sub(v).scale(t));
    }
    pub fn quad(v: Vec, control: Vec, end: Vec, t: f64) Vec {
        const a = 1 - t;
        return v.scale(a * a).add(control.scale(2 * a * t)).add(end.scale(t * t));
    }
    pub fn rotate(v: Vec, axis: Vec, angle: f64) Vec {
        const c = @cos(angle);
        return v.scale(c).add(axis.cross(v).scale(@sin(angle))).add(axis.scale(v.dot(axis) * (1 - c)));
    }
    fn perpendicular(v: Vec, axis: Vec) Vec {
        return v.sub(axis.scale(v.dot(axis)));
    }
};

pub const Projection = struct { x: f64, y: f64, depth: f64 };
pub fn project(v: Vec) Projection {
    return .{ .x = v.x, .y = v.z * sin_elev - v.y * cos_elev, .depth = v.z * cos_elev + v.y * sin_elev };
}

fn smooth(value: f64, lo: f64, hi: f64) f64 {
    const t = std.math.clamp((value - lo) / (hi - lo), 0, 1);
    return t * t * (3 - 2 * t);
}

pub const Axes = struct {
    x: Vec,
    y: Vec,
    z: Vec,

    // Local roll, pitch, then yaw, in the same order as the pose tracks.
    fn rotation(yaw: f64, pitch: f64, roll: f64) Axes {
        const cy = @cos(yaw);
        const sy = @sin(yaw);
        const cp = @cos(pitch);
        const sp = @sin(pitch);
        const cr = @cos(roll);
        const sr = @sin(roll);
        return .{
            .x = Vec.init(cr * cy + sr * sp * sy, sr * cp, -cr * sy + sr * sp * cy),
            .y = Vec.init(-sr * cy + cr * sp * sy, cr * cp, sr * sy + cr * sp * cy),
            .z = Vec.init(cp * sy, -sp, cp * cy),
        };
    }
    pub fn apply(axes: Axes, v: Vec) Vec {
        return axes.x.scale(v.x).add(axes.y.scale(v.y)).add(axes.z.scale(v.z));
    }
};

pub const EarPoint = struct { x: f64, y: f64, z: f64, hw: f64, th: f64, a: f64, b: f64 };
pub const Ear = struct { base: Vec, tip: Vec };
pub const Leg = struct {
    hip: Vec,
    knee: Vec,
    paw: Vec,
    foot: Vec,
    toe: Vec,
    floor: Vec,
    dir: Vec, // Local to the body, unlike the six world-space points.
    side: f64,
    front: bool,
};

pub const Mesh = struct {
    root: Vec,
    pelvis: Vec,
    spine: Vec,
    chest: Vec,
    neck: Vec,
    head: Vec,
    mid: Vec,
    neckCtl: Vec,
    back: Vec,
    up: f64,
    sl: f64,
    tail: [tail_segments + 1]Vec,
    legs: [4]Leg, // FL, FR, BL, BR
    earL: Ear,
    earR: Ear,
    headAxes: Axes,
    rotation: Axes,
    pivotY: f64,
    sq: f64,
    kx: f64,
    lift: f64,

    pub fn hp(m: *const Mesh, x: f64, y: f64, z: f64) Vec {
        return m.head.add(m.headAxes.apply(Vec.init(x, y, z)));
    }
    pub fn dir(m: *const Mesh, v: Vec) Vec {
        return m.rotation.apply(v);
    }
    pub fn vec(m: *const Mesh, v: Vec) Vec {
        return m.dir(Vec.init(v.x * m.kx, v.y * m.sq, v.z * m.kx));
    }
    pub fn pt(m: *const Mesh, v: Vec) Vec {
        const p = m.dir(Vec.init(v.x * m.kx, v.y * m.sq - m.pivotY, v.z * m.kx));
        return Vec.init(p.x + m.root.x, p.y + m.pivotY + m.root.y + m.lift, p.z + m.root.z);
    }
    fn ear(m: *const Mesh, side: f64, angles: anytype) Ear {
        const tip = earPoint(side, angles.pitch, angles.splay, 0);
        const base = earPoint(side, angles.pitch, angles.splay, 21);
        return .{ .tip = m.hp(tip.x, tip.y, tip.z), .base = m.hp(base.x, base.y, base.z) };
    }
};

fn earWidth(height: f64, width: f64, power: f64) f64 {
    return 1 + width * std.math.pow(f64, 1 - std.math.pow(f64, 1 - @min(height / 34, 1), power), 0.86);
}

pub fn earPoint(side: f64, pitch: f64, splay: f64, height: f64) EarPoint {
    const outer = earWidth(height, 10.4, 1.9);
    const inner = earWidth(height, 12.5, 1.6);
    const taper = smooth(-height, -34, -10);
    const a = -pitch * taper;
    const b = -splay * taper;
    const x = 17.8 + (outer - inner) / 2 - 15;
    const y = 34.5 - height - 13;
    const z = -2.5 + 0.06 * height + 2;
    const py = y * @cos(a) - z * @sin(a);
    return .{
        .x = side * (15 + x * @cos(b) - py * @sin(b)),
        .y = 13 + x * @sin(b) + py * @cos(b),
        .z = -2 + y * @sin(a) + z * @cos(a),
        .hw = (outer + inner) / 2,
        .th = earWidth(height, 9.5, 1.5),
        .a = a,
        .b = side * b,
    };
}

// The bones can lengthen to 170% for reaching. Keep the knee in the plane
// spanned by the target and the bend direction, including folded poses.
fn solveKnee(hip: Vec, target: Vec, upper: f64, lower: f64, bend: Vec) struct { knee: Vec, paw: Vec } {
    const delta = target.sub(hip);
    const reach = (upper + lower) * 0.985;
    const distance = delta.len();
    const stretch = std.math.clamp(distance / reach, 1, 1.7);
    const a = upper * stretch;
    const b = lower * stretch;
    const axis = delta.unitOr(down);
    const paw = if (distance > reach * 1.7) hip.add(axis.scale(reach * 1.7)) else target;
    const d = @max(@min(distance, reach * 1.7), @abs(a - b) + 0.5);
    var normal = bend.perpendicular(axis);
    if (normal.len() < 0.05) normal = up_axis.perpendicular(axis);
    const along = std.math.clamp((a * a - b * b + d * d) / (2 * d), -a, a);
    const offset = @sqrt(@max(0, a * a - along * along));
    return .{ .knee = hip.add(axis.scale(along)).add(normal.unitOr(up_axis).scale(offset)), .paw = paw };
}

fn solveLeg(m: *const Mesh, forward: Vec, joint: anytype, target: anytype, side: f64, front: bool) Leg {
    const right = Vec.init(forward.z, 0, -forward.x);
    const across = side * (if (front) 8.6 else 9.2 + 2 * m.up);
    const height = if (front) -5 - m.up else -5 + 4 * m.up;
    const advance = if (front) 1 + 9.5 * m.up else 2.5 * m.up;
    const c = @cos(joint.roll);
    const s = @sin(joint.roll);
    const hip = Vec.from(joint).add(up_axis.scale(across * s + height * c))
        .add(right.scale(across * c - height * s)).add(forward.scale(advance));
    const floor = Vec.from(target);
    const ankle = floor.add(up_axis.scale(4.6));
    const toward = ankle.sub(hip).unitOr(down);
    const sign: f64 = if (front) -1 else 1;
    const lateral = toward.dot(right);
    const bend = toward.cross(right).scale(sign)
        .add((if (front) up_axis else forward).scale(0.7 * sign * lateral * lateral))
        .add(right.scale(0.28 * side));
    const ik = if (front) solveKnee(hip, ankle, 10.5, 10.5, bend) else solveKnee(hip, ankle, 11.5, 11, bend);
    const resting = Vec.init(0.1 * side, 0, 1).add(forward.scale(0.6)).unit();
    const raised = ik.paw.sub(ik.knee).unitOr(down).add(forward.scale(if (front) 0.9 else 0)).unit();
    var direction = resting.lerp(raised, smooth(target.y, 4, 16) * 0.85).unitOr(resting);
    direction = direction.lerp(Vec.init(0, -1, -0.25), std.math.clamp(target.curl, 0, 1) * 0.8).unitOr(resting);
    const foot = ik.paw.add(direction.scale(1.8)).add(down.scale(0.2));
    return .{
        .hip = m.pt(hip),
        .knee = m.pt(ik.knee),
        .paw = m.pt(ik.paw),
        .foot = m.pt(foot),
        .toe = m.pt(foot.add(direction.scale(6.5))),
        .floor = m.pt(floor),
        .dir = direction,
        .side = side,
        .front = front,
    };
}

pub fn tailRadius(index: f64) f64 {
    return 4.5 + (1.7 - 4.5) * std.math.pow(f64, index / tail_segments, 0.9);
}

fn horizontal(v: Vec) Vec {
    return Vec.init(v.x, 0, v.z);
}

// Transport a bending frame along the tail. A partly grounded pose also blends
// the frame itself so the bend of subsequent segments stays continuous.
fn solveTail(m: *Mesh, base: Vec, forward: Vec, tail: anytype) void {
    const step = 52.0 / @as(f64, tail_segments);
    const ground = std.math.clamp(tail.ground, 0, 1);
    const sin_lift = @sin(tail.lift);
    const cos_lift = @cos(tail.lift);
    var tangent = m.dir(forward.scale(-cos_lift).add(up_axis.scale(sin_lift)).rotate(up_axis, -tail.side));
    var normal = m.dir(forward.scale(sin_lift).add(up_axis.scale(cos_lift)).rotate(up_axis, -tail.side));
    const heading = horizontal(m.dir(forward.scale(-1).rotate(up_axis, -tail.side)));
    var flat = if (heading.len() > 0.05) heading.unit() else forward_axis;
    m.tail[0] = m.pt(base);
    m.tail[0].y += ground * @max(0, m.root.y + tailRadius(0) - m.tail[0].y);
    const curl = tail.curlUp / tail_segments;
    const c = @cos(curl);
    const s = @sin(curl);
    var prev_wave: f64 = 0;
    for (1..tail_segments + 1) |i| {
        const index: f64 = @floatFromInt(i);
        const t = index / tail_segments;
        const wave = tail.wave * @sin(tail.phase - 3.6 * t) * (0.15 + 0.85 * t);
        const side = std.math.clamp(tail.curlSide / tail_segments + wave - prev_wave, -1.2, 1.2);
        prev_wave = wave;
        const turned = tangent.sub(normal.cross(tangent).scale(@tan(side))).unit();
        tangent = turned.scale(c).add(normal.scale(s)).unit();
        normal = normal.sub(turned.scale(s / @max(0.2, c))).unit().perpendicular(tangent).unit();

        const prev = m.tail[i - 1];
        var point = prev.add(tangent.scale(step));
        const floor = m.root.y + tailRadius(index);
        if (ground > 0 and point.y < floor) {
            const old_point = point;
            const old_normal = normal;
            const correction = @min(1, (floor - point.y) / step);
            const y = point.y + (floor - point.y) * ground;
            const dy = std.math.clamp(y - prev.y, -step, step);
            const span = @sqrt(@max(0.05, step * step - dy * dy));
            const push = @max(0, 0.45 - tangent.dot(flat));
            const outward = horizontal(tangent).add(flat.scale(push)).unitOr(flat);
            point = prev.add(outward.scale(span));
            point.y = y;
            tangent = point.sub(prev).unit();
            normal = normal.add(up_axis.scale(3 * correction * ground)).perpendicular(tangent).unitOr(up_axis);
            if (ground < 1) {
                point = old_point.lerp(point, ground);
                tangent = point.sub(prev).unit();
                normal = old_normal.lerp(normal, ground).perpendicular(tangent).unitOr(old_normal);
            }
        }
        const dir = horizontal(tangent);
        flat = flat.scale(1 - dir.len()).add(dir).unitOr(.{});
        m.tail[i] = point;
    }
}

pub fn solve(pose: Pose) Mesh {
    var m: Mesh = undefined;
    m.root = Vec.from(pose.root);
    m.rotation = Axes.rotation(pose.root.yaw, pose.root.pitch, pose.root.roll);
    m.pivotY = pose.root.pivotY;
    m.sq = std.math.clamp(pose.root.squash, 0.4, 2);
    m.kx = 1 / @sqrt(m.sq);
    m.lift = 0;

    const pelvis = Vec.from(pose.pelvis);
    const chest = Vec.from(pose.chest);
    const torso = chest.sub(pelvis);
    const axis = torso.unit();
    m.sl = torso.len();
    m.up = smooth(axis.y, 0.05, 0.85);
    const forward = Vec.init(torso.x, 0, @max(torso.z, -6) + 9 + 6 * m.up).unit();
    const back = up_axis.lerp(forward.scale(-1), m.up).perpendicular(axis).unitOr(up_axis);
    const center = pelvis.lerp(chest, 0.5);
    const mid = center.add(back.scale(std.math.clamp(1.5 + (28 - m.sl) * 0.35, -2, 7)));
    m.lift = @max(0, 8 - @min(m.pt(pelvis).y - m.root.y, m.pt(chest).y - m.root.y));
    m.pelvis = m.pt(pelvis);
    m.chest = m.pt(chest);
    m.spine = m.pt(center.lerp(mid, 0.5));
    m.mid = m.pt(mid);
    m.back = m.dir(back);

    const head = pose.head;
    const axes = Axes.rotation(head.yaw, head.pitch, head.roll);
    m.headAxes = .{
        .x = m.vec(axes.x.scale(0.8)),
        .y = m.vec(axes.y.scale(0.8)),
        .z = m.vec(axes.z.scale(0.8)),
    };
    m.head = m.pt(chest.lerp(Vec.from(head), 0.85));
    const radius = Vec.init(m.headAxes.x.y * skull.x, m.headAxes.y.y * skull.y, m.headAxes.z.y * skull.z).len();
    m.head.y += @max(0, radius - (m.head.y - m.root.y));
    m.neckCtl = m.pt(chest.add(axis.scale(6)));
    m.neck = m.neckCtl.lerp(m.head, 0.45);
    m.earL = m.ear(1, pose.earL);
    m.earR = m.ear(-1, pose.earR);
    m.legs = .{
        solveLeg(&m, forward, pose.chest, pose.legFL, 1, true),
        solveLeg(&m, forward, pose.chest, pose.legFR, -1, true),
        solveLeg(&m, forward, pose.pelvis, pose.legBL, 1, false),
        solveLeg(&m, forward, pose.pelvis, pose.legBR, -1, false),
    };
    const base = pelvis.add(axis.scale(-9 - m.up)).add(forward.scale(-3 - 7 * m.up)).add(back.scale(3 * (1 - m.up)));
    solveTail(&m, base, forward, pose.tail);
    return m;
}

fn expectVec(v: Vec, x: f64, y: f64, z: f64) !void {
    try std.testing.expectApproxEqAbs(x, v.x, 1e-9);
    try std.testing.expectApproxEqAbs(y, v.y, 1e-9);
    try std.testing.expectApproxEqAbs(z, v.z, 1e-9);
}

// Golden values from the original web rig's CatRig.solve and CatRig.project.
test "rest pose matches reference head, limbs, spine and tail" {
    const m = solve(.{});
    try expectVec(m.spine, 0, 26.735641654043654, -1.0525458324316894);
    try expectVec(m.neck, 0, 36.0326152649601, 19.734113709441424);
    try expectVec(m.head, 0, 46.55, 20.65);
    try expectVec(m.earL.base, 13.755886452328253, 57.35, 19.658);
    try expectVec(m.legs[0].knee, 10.814573180142268, 12.49940628167954, 10.13080420055195);
    try expectVec(m.legs[3].toe, -10.517739775087998, 4.4, -8.716163598592026);
    try expectVec(m.tail[12], 0, 69.91923310865845, -55.20870440007683);
    const p = project(m.head);
    try std.testing.expectApproxEqAbs(-35.42478227604537, p.y, 1e-9);
    try std.testing.expectApproxEqAbs(36.58428352031486, p.depth, 1e-9);
}

test "squashed pose with a reaching paw, curled leg and partial tail contact matches reference" {
    const m = solve(.{
        .root = .{ .x = 8, .y = 2, .z = -13, .yaw = -0.9, .pitch = 0.23, .roll = -0.42, .pivotY = 19, .squash = 0.64 },
        .pelvis = .{ .x = -4, .y = 10, .z = -12, .roll = 0.2 },
        .chest = .{ .x = 2, .y = 28, .z = 6, .roll = -0.15 },
        .head = .{ .x = 4, .y = 34, .z = 11, .yaw = 0.36, .pitch = 0.31, .roll = -0.26 },
        .earL = .{ .pitch = 0.6, .splay = -0.2 },
        .earR = .{ .pitch = -0.3, .splay = 0.54 },
        .legFL = .{ .x = 15, .y = 17, .z = 70, .curl = 0.4 },
        .legBR = .{ .x = -7, .y = 5, .z = -38, .curl = 0.9 },
        .tail = .{ .lift = -0.9, .side = 0.36, .curlUp = -1.3, .curlSide = 1.2, .wave = 0.49, .phase = 1.85, .ground = 0.72 },
    });
    try expectVec(m.mid, 10.879640654375628, 17.618818513841052, -19.937279894537564);
    try expectVec(m.neckCtl, 1.1870091275971681, 17.827160492388224, -1.8602078791147143);
    try expectVec(m.back, 0.5676451496349767, 0.8124852988363152, -0.13284059345978788);
    try expectVec(m.head, 1.3872341828972523, 18.184480354571278, -1.2243974835950588);
    try expectVec(m.hp(1.5, -3.25, 19.2), -6.9079321978724515, 7.732196489081531, 10.638602482551393);
    try expectVec(m.earR.tip, -21.174959748167247, 33.61266974167355, 10.00760184849748);
    try expectVec(m.earL.base, 18.587633421464542, 15.978169565019076, 10.07152808476226);
    try expectVec(m.legs[0].paw, -28.34616363620065, -4.46761180446412, 32.857394125381134);
    try expectVec(m.legs[1].knee, -13.23358598837617, 13.210494826948423, -15.024023173844858);
    try expectVec(m.legs[2].hip, 23.995546916624825, 10.003480280420932, -21.391428880550563);
    try expectVec(m.legs[3].toe, 35.91180854160178, 18.73939994751654, -54.7974396826168);
    try expectVec(m.tail[4], 35.17983543951517, 4.3419101363980985, -53.9594168278789);
    try expectVec(m.tail[12], 67.42776627533142, 3.2106804598100958, -64.28813083273695);
}
