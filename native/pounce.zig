//! A seated wind-up, two-paw catch and a smaller hop back to the haunches.
//! The target is the OS pointer relative to the stationary cat in screen pixels.
const std = @import("std");
const poses = @import("pose.zig");
const clips = @import("clips.zig");
const sk = @import("skeleton.zig");
const Pose = poses.Pose;
const over = clips.over;
const smooth = poses.smooth;
pub const Target = struct { x: f64, y: f64 };
pub const contact_time = 0.495;

const seated = clips.sample(.sit, 0, -1);
const stalk = over(seated, .{
    .pelvis = .{ .y = 18, .z = -12 },
    .chest = .{ .y = 16, .z = 8 },
    .head = .{ .y = 37, .z = 17, .yaw = 0.19, .pitch = 0.08, .roll = 0 },
    .legBL = .{ .x = 13, .z = -4 },
    .legBR = .{ .x = -13, .z = -4 },
    .tail = .{ .lift = 0.19, .side = 0.24, .curlSide = -0.3, .curlUp = 0.85 },
    .eyes = .{ .open = 1.0, .lookY = -0.7, .lookX = -0.45 },
});
const launch = over(stalk, .{
    .pelvis = .{ .y = 24, .z = -14 },
    .chest = .{ .y = 28, .z = 12 },
    .head = .{ .y = 49, .z = 24, .yaw = 0.13, .pitch = 0.16 },
    .legFL = .{ .x = 10, .y = 12, .z = 33 },
    .legFR = .{ .x = -10, .y = 11, .z = 31 },
    .legBL = .{ .x = 10, .z = -21 },
    .legBR = .{ .x = -10, .z = -21 },
    .tail = .{ .lift = 0.73, .curlUp = 0.35 },
});
const flight = over(launch, .{
    .pelvis = .{ .y = 23, .z = -15 },
    .chest = .{ .y = 24, .z = 17 },
    .head = .{ .y = 43, .z = 26, .pitch = 0.28 },
    .legFL = .{ .x = 9, .y = 10, .z = 47 },
    .legFR = .{ .x = -9, .y = 9, .z = 47 },
    .legBL = .{ .x = 12, .z = -39, .y = 1, .curl = 0.88 },
    .legBR = .{ .x = -10, .z = -34, .y = 4, .curl = 0.78 },
    .earL = .{ .pitch = 0.49, .splay = 0.12 },
    .earR = .{ .pitch = 0.49, .splay = 0.12 },
    .tail = .{ .lift = 0.12, .side = -0.11, .curlSide = 0.2, .curlUp = 0.38, .ground = 0 },
});
const caught = over(stalk, .{
    .pelvis = .{ .y = 19, .z = -9 },
    .chest = .{ .y = 17, .z = 15 },
    .head = .{ .y = 38, .z = 24, .yaw = 0.16, .pitch = 0.24 },
    .legFL = .{ .x = 5.5, .z = 38 },
    .legFR = .{ .x = -5.5, .z = 38 },
    .legBL = .{ .x = 12, .z = -9 },
    .legBR = .{ .x = -12, .z = -9 },
    .earL = .{ .pitch = 0.31 },
    .earR = .{ .pitch = 0.31 },
    .tail = .{ .lift = 1.06, .side = 0.08, .curlUp = 0.28 },
});
const keys = [_]clips.Key{
    .{ .t = 0, .pose = seated },
    .{ .t = 0.08, .pose = over(seated, .{ .head = .{ .y = 56, .yaw = 0.18, .pitch = 0.3, .roll = 0.06 }, .eyes = .{ .lookX = -0.6, .lookY = -1 } }) },
    .{ .t = 0.19, .pose = stalk },
    .{ .t = 0.295, .pose = over(stalk, .{ .chest = .{ .y = 13, .z = 4 }, .head = .{ .y = 32, .z = 12 }, .tail = .{ .lift = 0.5 } }) },
    .{ .t = 0.337, .pose = launch },
    .{ .t = 0.414, .pose = flight },
    .{ .t = contact_time, .pose = caught, .hit = true },
    .{ .t = 0.53, .pose = over(caught, .{ .pelvis = .{ .y = 17 }, .chest = .{ .y = 13.5 }, .head = .{ .y = 32, .pitch = 0.34 }, .eyes = .{ .open = 0.05 } }) },
    .{ .t = 0.62, .pose = over(caught, .{ .head = .{ .y = 38, .pitch = 0.48, .roll = -0.12 }, .eyes = .{ .lookY = -1 } }) },
    .{ .t = 0.68, .pose = over(caught, .{ .head = .{ .y = 42, .yaw = 0.46, .pitch = 0.1 }, .pelvis = .{ .y = 18 } }) },
    .{ .t = 0.77, .pose = over(launch, .{ .legFL = .{ .z = 22, .curl = 0.65 }, .legFR = .{ .z = 22, .curl = 0.65 }, .tail = .{ .lift = 0.5, .side = 1.2 } }) },
    .{ .t = 0.86, .pose = over(seated, .{ .chest = .{ .y = 27 }, .head = .{ .y = 53, .pitch = 0.21 } }) },
    .{ .t = 0.94, .pose = over(seated, .{ .head = .{ .y = 64, .roll = -0.05 } }) },
    .{ .t = 1, .pose = seated },
};

fn arc(t: f64, start: f64, end: f64) f64 {
    const u = std.math.clamp((t - start) / (end - start), 0, 1);
    return 4 * u * (1 - u);
}

pub fn previewTarget(yaw: f64) Target {
    return .{ .x = 41.8 * @sin(yaw) + (if (yaw > 0) @as(f64, 18) else -18), .y = 41.8 * sk.sin_elev * @cos(yaw) - 10 };
}

pub fn sample(t: f64, yaw: f64, aim: ?Target) Pose {
    var p = clips.sequence(&keys, t, 0.045, 0.017, 0.009);
    const wiggle = clips.window(t, 0.145, 0.313, 0.036) * @sin((t - 0.145) * std.math.pi * 21);
    p.pelvis.x += 3.7 * wiggle;
    p.tail.side += wiggle * 0.38;
    p.tail.curlSide -= wiggle * 0.33;
    p.tail.curlUp += 0.35 * clips.bump(t, 0.26, 0.09) - 0.29 * clips.bump(t, 0.48, 0.11);
    p.tail.side += 0.31 * clips.bump(t, 0.56, 0.11) - 0.28 * clips.bump(t, 0.68, 0.09);
    if (yaw > 0) p = clips.mirror(p);
    const flight_height = arc(t, 0.328, contact_time);
    const hop = arc(t, 0.69, 0.855);
    p.root.y = 18 * flight_height + 8 * hop;
    p.shadow.scale = 1 - 0.013 * p.root.y;
    p.shadow.alpha = 1 - 0.022 * p.root.y;
    const reach = smooth(t, 0.302, contact_time) * (1 - smooth(t, 0.68, 0.86));
    if (reach > 0) {
        // Find the actual midpoint of the pads in the landing pose. The
        // follow controller has an intentional offset from the OS pointer.
        var contact = caught;
        contact.root.yaw = yaw;
        const mesh = sk.solve(contact);
        const pads = sk.project(mesh.legs[0].foot.lerp(mesh.legs[1].foot, 0.5));
        const target = aim orelse previewTarget(yaw);
        p.root.x = reach * (target.x - pads.x);
        p.root.z = reach * (target.y - pads.y) / sk.sin_elev;
    }
    const impact = smooth(t, 0.485, 0.502) * (1 - smooth(t, 0.525, 0.595));
    p.fx.impactL = impact;
    p.fx.impactR = impact;
    return p;
}

test "the center of the two front paws lands on the real cursor at either angle" {
    for ([_]f64{ -1.15, -0.75, 0.78, 1.12 }) |yaw| {
        const target = Target{ .x = if (yaw > 0) 54 else -52, .y = -2.25 };
        for ([_]f64{ contact_time, 0.53, 0.60 }) |phase| {
            var p = sample(phase, yaw, target);
            p.root.yaw += yaw;
            const mesh = sk.solve(p);
            const center = sk.project(mesh.legs[0].foot.lerp(mesh.legs[1].foot, 0.5));
            try std.testing.expectApproxEqAbs(target.x, center.x, 0.2);
            try std.testing.expectApproxEqAbs(target.y, center.y, 0.2);
        }
        try std.testing.expect(sample(0.41, yaw, target).root.y > 16);
        const back = sample(1, yaw, target);
        try std.testing.expect(back.root.x == 0 and back.root.z == 0 and back.root.y == 0);
    }
}
