//! The paws and keyboard share the same projection. Separate the pose from
//! painting so the whole sticker border sits behind both silhouettes.
const std = @import("std");
const sk = @import("skeleton.zig");
const poses = @import("pose.zig");
const Pose = poses.Pose;
const Canvas = @import("canvas.zig").Canvas;
const Side = @import("keyboard.zig").Side;
pub const Sample = struct { pose: Pose, board: ?Board = null, headphones: f64 = 0 };
const keys = [_]f64{ -8, 8 };
const h = sk.sin_elev;
const co = sk.cos_elev;
const Phase = enum { stowed, pulling, typing, waiting, stowing };
pub const Typing = struct {
    phase: Phase = .stowed,
    started: f64 = 0,
    position: f64 = 0,
    start_position: f64 = 0,
    heading: f64 = 1,
    wait: bool = false,
    pending: ?Side = null,
    anchor: Pose = .{},
    pressed: [2]f64 = @splat(-1e9),
    pub fn busy(self: *const Typing) bool {
        return self.phase != .stowed;
    }
    fn transition(self: *Typing, phase: Phase, now: f64) void {
        self.phase = phase;
        self.started = now;
        self.start_position = self.position;
    }
    pub fn press(self: *Typing, now: f64, anchor: Pose, direction: f64, side: Side) void {
        if (!self.busy()) {
            self.anchor = anchor;
            self.heading = if (direction < 0) -1 else 1;
        }
        self.wait = false;
        switch (self.phase) {
            .stowed, .stowing => self.transition(.pulling, now),
            .waiting => self.transition(.typing, now),
            else => {},
        }
        // A short tap that summons the board should still be visible when
        // the paws reach it. Never replay a backlog after the pull.
        if (self.phase == .pulling) self.pending = side else self.tap(now, side);
    }
    fn tap(self: *Typing, now: f64, side: Side) void {
        if (side != .right) self.pressed[0] = now;
        if (side != .left) self.pressed[1] = now;
    }
    pub fn moved(self: *Typing, now: f64) void {
        if (self.phase == .pulling) self.wait = true else if (self.phase == .typing) self.transition(.waiting, now);
    }
    pub fn advance(self: *Typing, now: f64, enabled: bool) void {
        self.advanceWithMotion(now, enabled, false);
    }
    pub fn advanceWithMotion(self: *Typing, now: f64, enabled: bool, reduced: bool) void {
        if (!enabled and self.busy() and self.phase != .stowing) self.transition(.stowing, now);
        if (self.phase == .waiting and now - self.started >= 650) self.transition(.stowing, now);
        if (self.phase != .pulling and self.phase != .stowing) return;
        const pulling = self.phase == .pulling;
        const goal: f64 = if (pulling) 1 else 0;
        const duration = (if (pulling) @as(f64, 800) else 550) * @abs(goal - self.start_position);
        const t = if (reduced or duration == 0) 1 else std.math.clamp((now - self.started) / duration, 0, 1);
        self.position = self.start_position + (goal - self.start_position) * t * t * (3 - 2 * t);
        if (t >= 1) {
            if (pulling) {
                if (self.pending) |side| self.tap(now, side);
            }
            self.pending = null;
            self.transition(if (!pulling) .stowed else if (self.wait) .waiting else .typing, now);
        }
    }
    pub fn sample(self: *const Typing, now: f64) Sample {
        const p = self.position;
        const sign = self.heading;
        const yaw = std.math.clamp(@abs(self.anchor.root.yaw), 0.48, 1.02);
        const sx = sign * @sin(yaw);
        const cx = @cos(yaw);
        var sit = poses.sample(.sit, @mod(now / 4000, 1), 0);
        sit.root.yaw = sign * yaw;
        sit.tail.side *= -sign;
        sit.tail.curlSide *= -sign;

        // Glance over the far shoulder, then follow the keyboard back
        // into view. Keep the hips planted throughout the turn.
        const turn = poses.smooth(p, 0.08, 0.24) * (1 - poses.smooth(p, 0.27, 0.50));
        const reach = poses.smooth(p, 0.10, 0.24);
        const lift = poses.smooth(p, 0.24, 0.55);
        const settle = poses.smooth(p, 0.65, 0.97);
        const carry = 1 - settle;
        sit.chest.x += sign * 3 * turn;
        sit.chest.z -= 2 * turn;
        sit.chest.roll = -sign * turn * 0.15;
        sit.head.x += sign * (7 * turn + 2 * lift * carry);
        sit.head.yaw = sign * (-0.08 + (1.55 - yaw) * turn + (0.86 - yaw) * lift * carry);
        sit.head.pitch = 0.15 + 0.08 * turn + 0.13 * lift * carry;
        sit.head.roll = -sign * 0.13 * turn;
        sit.eyes.lookX = sign * (turn + 0.5 * lift * carry);
        sit.eyes.lookY = -0.6 * lift * carry;

        // Reach behind the ribs in camera space, then bring the paw around
        // the chest. Rotate back into the rig's frame for the elbow solver.
        const hand_x = sign * (-2 + 36 * lift);
        const hand_z = -12 + 22 * lift;
        const far_key: usize = if (sign > 0) 1 else 0;
        const place = poses.smooth(p, 0.65, 0.79);
        var depth: [2]f64 = undefined;
        inline for (.{ "legFR", "legFL" }, 0..) |name, i| {
            depth[i] = std.math.clamp(1 - (now - self.pressed[i]) / 135, 0, 1);
            const limb = &@field(sit, name);
            const key_z = 25 + depth[i] * 3;
            const key_y = 5.6 - depth[i] * 2;
            if (i == far_key) {
                const held_x = std.math.lerp(sign * 12, hand_x * cx - hand_z * sx, reach);
                const held_z = std.math.lerp(23.0, hand_x * sx + hand_z * cx, reach);
                const held_y = std.math.lerp(21.0, 11 + 6 * lift, reach);
                limb.x = std.math.lerp(keys[i], held_x, carry);
                limb.z = std.math.lerp(key_z, held_z, carry);
                limb.y = std.math.lerp(key_y, held_y, carry);
                limb.curl = (0.7 - 0.5 * reach) * carry;
            } else {
                // Keep the seated paw on the ground until the board drops.
                // Catch the near edge, then ride it down to the first key.
                const edge_x = sign * 25 * cx - 22 * sx;
                const edge_z = sign * 25 * sx + 22 * cx;
                limb.x = std.math.lerp(limb.x, std.math.lerp(keys[i], edge_x, carry), place);
                limb.z = std.math.lerp(limb.z, std.math.lerp(key_z, edge_z, carry), place);
                limb.y = std.math.lerp(limb.y, std.math.lerp(key_y, 24.0, carry), place);
                limb.curl = 0.3 * place * carry;
            }
        }
        if (p < 0.38) return .{ .pose = poses.blend(self.anchor, sit, poses.smooth(p, 0, 0.16)) };

        var board = Board{ .sx = sx, .cx = cx, .x = 28 * sx, .y = 28 * cx * h + 2, .right = sign > 0, .depth = depth };
        if (carry > 0) {
            // Lead with the paw. Swing the board out from behind the grip
            // only once the paw clears the chest, then lay it flat.
            const open = poses.smooth(p, 0.38, 0.59);
            const angle = std.math.lerp(yaw, 1.55 - 0.82 * open, carry);
            const tilt = std.math.lerp(sk.elevation, 0.10 + 0.12 * open, carry);
            board.sx = sign * @sin(angle);
            board.cx = @cos(angle);
            board.sin_tilt = @sin(tilt);
            board.cos_tilt = @cos(tilt);
            // The rig stores FL first, whereas the keys are ordered FR, FL.
            const wrist = sk.project(sk.solve(sit).legs[1 - far_key].paw);
            // Support the bottom of the case on the paw. Once the second
            // paw catches it, roll the wrist around the edge onto the key.
            const release = poses.smooth(p, 0.75, 0.97);
            const grip = board.offset(
                std.math.lerp(-sign * 14, keys[far_key], settle),
                std.math.lerp(-3.4, 10.2 + 2.0 / co, release),
                std.math.lerp(9.0 - 8 * open, -3.0, settle),
            );
            board.x = wrist.x - grip.x;
            board.y = wrist.y - grip.y;
            board.carrying = p < 0.75;
        }
        return .{ .pose = sit, .board = board };
    }
};
pub const Board = struct {
    sx: f64,
    cx: f64,
    sin_tilt: f64 = h,
    cos_tilt: f64 = co,
    carrying: bool = false,
    x: f64,
    y: f64,
    right: bool,
    depth: [2]f64,
    pub fn drawOutline(b: Board, c: *Canvas, outline: f64) void {
        b.hull(c, -17, 17, -9, 10, 0, 4);
        c.stroke(0xf6f6f3, outline * 2);
        for (keys, b.depth) |key, d| {
            b.hull(c, key - 6, key + 6, -5, 6, 4, 7 - d * 2.1);
            c.stroke(0xf6f6f3, outline * 2);
        }
    }
    pub fn draw(b: Board, c: *Canvas) void {
        b.block(c, -17, 17, -9, 10, 0, 4, .{ 0x45484a, 0x353739, 0x777c80 });
        for (keys, b.depth) |key, d| b.block(c, key - 6, key + 6, -5, 6, 4, 7 - d * 2.1, .{ 0x73777a, 0x898e91, if (d > 0.15) 0xa8adb0 else 0xc2c6c8 });
    }
    fn offset(b: Board, x: f64, y: f64, z: f64) @import("canvas.zig").Vec2 {
        return .{ .x = x * b.cx + z * b.sx, .y = (z * b.cx - x * b.sx) * b.sin_tilt - y * b.cos_tilt };
    }
    fn vertex(b: Board, c: *Canvas, x: f64, y: f64, z: f64) void {
        const pt = b.offset(x, y, z);
        c.line(b.x + pt.x, b.y + pt.y);
    }
    fn hull(b: Board, c: *Canvas, l: f64, r: f64, back: f64, f: f64, bottom: f64, t: f64) void {
        const near = if (b.right) l else r;
        const far = if (b.right) r else l;
        c.begin();
        b.vertex(c, near, t, back);
        b.vertex(c, far, t, back);
        b.vertex(c, far, t, f);
        b.vertex(c, far, bottom, f);
        b.vertex(c, near, bottom, f);
        b.vertex(c, near, bottom, back);
        c.close();
    }
    fn face(b: Board, c: *Canvas, rgb: u32, corners: [4][3]f64) void {
        c.begin();
        for (corners) |p| b.vertex(c, p[0], p[1], p[2]);
        c.close();
        c.fill(rgb);
    }
    fn block(b: Board, c: *Canvas, l: f64, r: f64, back: f64, f: f64, bottom: f64, t: f64, shades: [3]u32) void {
        const s = if (b.right) l else r;
        b.hull(c, l, r, back, f, bottom, t);
        c.fill(shades[0]);
        b.face(c, shades[0], .{ .{ s, t, back }, .{ s, t, f }, .{ s, bottom, f }, .{ s, bottom, back } });
        b.face(c, shades[1], .{ .{ l, t, f }, .{ r, t, f }, .{ r, bottom, f }, .{ l, bottom, f } });
        b.face(c, shades[2], .{ .{ l, t, back }, .{ r, t, back }, .{ r, t, f }, .{ l, t, f } });
    }
};
test "direction and typing anchor survive movement and reversed stow" {
    var k = Typing{};
    k.press(0, .{}, -1, .right);
    k.moved(150);
    k.advance(800, true);
    try std.testing.expectEqual(Phase.waiting, k.phase);
    k.advance(1450, true);
    k.advance(1725, true);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), k.position, 1e-8);
    k.press(1725, .{}, 1, .left);
    try std.testing.expectEqual(@as(f64, -1), k.heading);
    k.advance(2125, true);
    try std.testing.expectEqual(@as(f64, 2125), k.pressed[0]);
    k.moved(2126);
    k.advance(2776, true);
    k.advance(3326, true);
    try std.testing.expect(!k.busy());
}

test "only the reaching paw lifts until the keyboard is lowered" {
    for ([_]f64{ -1.02, -0.81, -0.48, 0.48, 0.81, 1.02 }) |heading| {
        var anchor = poses.sample(.sit, 0, 0);
        anchor.root.yaw = heading;
        var typing = Typing{};
        typing.press(0, anchor, heading, .left);
        const free: usize = if (heading > 0) 1 else 0;
        const floor = sk.solve(anchor).legs[free].floor;
        for ([_]f64{ 160, 245, 320, 365, 412, 466, 480 }) |now| {
            typing.advance(now, true);
            const sample = typing.sample(now);
            const mesh = sk.solve(sample.pose);
            try std.testing.expectEqual(floor, mesh.legs[free].floor);
            try std.testing.expect(mesh.legs[1 - free].floor.y > 8);
            if (now < 350) {
                try std.testing.expect(sample.board == null);
            } else {
                const board = sample.board.?;
                const wrist = sk.project(mesh.legs[1 - free].paw);
                try std.testing.expect(board.carrying);
                try std.testing.expect(@abs(wrist.x - board.x) < 15);
                try std.testing.expect(wrist.y - board.y > 3 and wrist.y - board.y < 7);
            }
        }
        typing.advance(560, true);
        const lowering = typing.sample(560);
        try std.testing.expect(sk.solve(lowering.pose).legs[free].floor.y > 12);
        typing.advance(740, true);
        const placed = typing.sample(740);
        try std.testing.expect(!placed.board.?.carrying);
        try std.testing.expectEqual(@as(f64, 5.6), placed.pose.legFL.y);
        try std.testing.expectEqual(@as(f64, 5.6), placed.pose.legFR.y);
    }
}

test "breathing keeps the tail behind the typing cat and the keyboard still" {
    for ([_]f64{ -1.02, -0.81, -0.48, 0.48, 0.81, 1.02 }) |yaw| {
        var anchor = poses.sample(.idle, 0, yaw);
        anchor.root.yaw = yaw;
        var typing = Typing{};
        typing.press(0, anchor, yaw, .left);
        typing.advance(800, true);
        const rest = typing.sample(1000);
        for (0..120) |frame| {
            const sample = typing.sample(1000 + @as(f64, @floatFromInt(frame)) * 4000 / 120);
            const mesh = sk.solve(sample.pose);
            const tip = mesh.tail[mesh.tail.len - 1];
            try std.testing.expect(typing.heading * (tip.x - mesh.pelvis.x) < -35);
            try std.testing.expectEqual(rest.board.?, sample.board.?);
            try std.testing.expectEqual(rest.pose.legFL, sample.pose.legFL);
            try std.testing.expectEqual(rest.pose.legFR, sample.pose.legFR);
        }
    }
}

test "physical sides use the same projected buttons in both directions, including repeated taps" {
    for ([_]f64{ -0.98, -0.48, 0.48, 0.98 }) |yaw| {
        var p = poses.sample(.idle, 0, yaw);
        p.root.yaw = yaw;
        var k = Typing{};
        k.press(0, p, yaw, .left);
        k.advance(200, true);
        try std.testing.expect(k.sample(200).board == null);
        k.advance(800, true);
        const first = k.sample(800);
        try std.testing.expectEqual([2]f64{ 1, 0 }, first.board.?.depth);
        try std.testing.expect(first.pose.legFR.y < first.pose.legFL.y);
        k.press(1000, p, yaw, .left);
        k.press(1040, p, yaw, .left);
        const repeated = k.sample(1040);
        try std.testing.expectEqual([2]f64{ 1, 0 }, repeated.board.?.depth);
        try std.testing.expect(repeated.pose.legFR.y < repeated.pose.legFL.y);
        k.press(1220, p, yaw, .right);
        const right = k.sample(1220);
        try std.testing.expectEqual([2]f64{ 0, 1 }, right.board.?.depth);
        try std.testing.expect(right.pose.legFR.y > right.pose.legFL.y);
        k.press(1370, p, yaw, .both);
        try std.testing.expectEqual([2]f64{ 1, 1 }, k.sample(1370).board.?.depth);
        try std.testing.expectEqual([2]f64{ 0, 0 }, k.sample(1520).board.?.depth);
        try std.testing.expectEqual(yaw, k.sample(1520).pose.root.yaw);
    }
}
