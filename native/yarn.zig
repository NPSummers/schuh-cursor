const std = @import("std");

pub const elevation: f32 = 22.0 * std.math.pi / 180.0;
pub const elev_sin: f32 = @sin(elevation);
pub const elev_cos: f32 = @cos(elevation);
const tau: f32 = std.math.pi * 2.0;
// Fifteen starting points, then one point per 0.55 radii for 60 radii of yarn.
const max_tail: usize = 15 + @as(usize, @intFromFloat(@ceil(60.0 / 0.55)));

pub const Point = struct { x: f32, z: f32 };
pub const Bounds = struct { x0: f32, x1: f32, z0: f32, z1: f32 };
pub const Home = struct { x: f32, z: f32, r: f32 };
pub const TapResult = enum { none, pending, reset };

pub const Ball = struct {
    x: f32 = 0,
    z: f32 = 0,
    y: f32 = 0,
    vx: f32 = 0,
    vz: f32 = 0,
    vy: f32 = 0,
    r: f32 = 0,
    tail: [max_tail]Point = undefined,
    tail_len: usize = 0,
    m: [9]f32 = initial_orientation,
};

const initial_orientation = [9]f32{ 0.8, 0.36, 0.48, -0.6, 0.48, 0.64, 0, -0.8, 0.6 };

const Rewind = struct {
    elapsed: f32 = 0,
    duration: f32 = 0,
    from: f32 = 0,
    path: [max_tail + 1]Point = undefined,
    path_len: usize = 0,
};

pub const Yarn = struct {
    ball: Ball = .{},
    bounds: Bounds = .{ .x0 = 0, .x1 = 1, .z0 = 0, .z1 = 1 },
    home: Home = .{ .x = 0, .z = 0, .r = 17 },
    placed: bool = false,
    unwound: f32 = 0,
    next_segment: f32 = 0,
    rewind: ?Rewind = null,
    held: bool = false,
    automatic_hold: bool = false,
    hold_started: f64 = 0,
    hold_origin: Point = .{ .x = 0, .z = 0 },
    last_tap_ms: u64 = 0,
    last_tap: Point = .{ .x = 0, .z = 0 },
    has_tap: bool = false,
    pending: bool = false,
    viewport: Bounds = .{ .x0 = 0, .x1 = 1, .z0 = 0, .z1 = 1 },

    pub fn init() Yarn {
        return .{};
    }

    pub fn setBounds(self: *Yarn, x: f32, width: f32, top: f32, bottom: f32, scale: f32, reset_position: bool) void {
        self.viewport = .{ .x0 = x, .x1 = x + width, .z0 = top, .z1 = bottom };
        const base_radius = 17 * @max(scale, 0.01);
        const margin = base_radius + 8;
        self.bounds = .{
            .x0 = x + margin,
            .x1 = x + width - margin - base_radius * 0.4,
            .z0 = (top + margin * 1.2) / elev_sin,
            .z1 = (bottom - base_radius * 0.6) / elev_sin,
        };
        self.home = .{
            .x = clamp(x + width * (if (width < 560) @as(f32, 0.8) else 0.74), self.bounds.x0, self.bounds.x1),
            .z = clamp((top + (bottom - top) * (if (width < 560) @as(f32, 0.88) else 0.78)) / elev_sin, self.bounds.z0, self.bounds.z1),
            .r = base_radius,
        };
        if (!self.placed or reset_position) self.wind(self.home.x, self.home.z);
        self.ball.r = self.home.r * @sqrt(@max(0, 1 - self.unwound));
        self.ball.x = clamp(self.ball.x, self.bounds.x0, self.bounds.x1);
        self.ball.z = clamp(self.ball.z, self.bounds.z0, self.bounds.z1);
    }

    /// Points passed to interaction methods use desktop coordinates. Only the
    /// internal ball, tail and world-space physics methods use projected depth.
    pub fn spawn(self: *Yarn, cursor: Point) void {
        const v = self.viewport;
        const direction: f32 = if (cursor.x < (v.x0 + v.x1) * 0.5) 1 else -1;
        self.wind(clamp(cursor.x + direction * 52, v.x0 + 26, v.x1 - 26), clamp(cursor.z + 34, v.z0 + 32, v.z1 - 12) / elev_sin);
    }

    pub fn wind(self: *Yarn, x: f32, z: f32) void {
        self.pointerUp();
        self.has_tap = false;
        self.placed = true;
        self.rewind = null;
        self.unwound = 0;
        self.next_segment = 0;
        self.ball.m = initial_orientation;
        self.ball.x = x;
        self.ball.z = z;
        self.ball.r = self.home.r;
        self.ball.y = 0;
        self.ball.vx = 0;
        self.ball.vz = 0;
        self.ball.vy = 0;
        self.ball.tail_len = 15;
        for (0..self.ball.tail_len) |i| {
            self.ball.tail[i] = .{
                .x = x + self.ball.r * 0.2 + @as(f32, @floatFromInt(i)) * self.ball.r * 0.2,
                .z = z + self.ball.r * 0.5 + @sin(@as(f32, @floatFromInt(i)) * 0.62) * self.ball.r * 0.42,
            };
        }
    }

    fn rotate(self: *Yarn, dx: f32, dz: f32) void {
        const len = @sqrt(dx * dx + dz * dz);
        if (len < 0.0001 or self.ball.r == 0) return;
        const angle = len / self.ball.r;
        const nx = dx / len;
        const nz = dz / len;
        const c = @cos(angle);
        const s = @sin(angle);
        const t = 1 - c;
        const r = [9]f32{
            t * nx * nx + c, -s * nz, t * nx * nz,
            s * nz,          c,       -s * nx,
            t * nx * nz,     s * nx,  t * nz * nz + c,
        };
        var out: [9]f32 = undefined;
        for (0..3) |i| for (0..3) |j| {
            out[i * 3 + j] = r[i * 3] * self.ball.m[j] + r[i * 3 + 1] * self.ball.m[3 + j] + r[i * 3 + 2] * self.ball.m[6 + j];
        };
        self.ball.m = out;
    }

    pub fn push(self: *Yarn, vx: f32, vz: f32, vy: f32) void {
        self.ball.vx += vx;
        self.ball.vz += vz;
        self.ball.vy = @max(self.ball.vy, vy);
        const speed = @sqrt(self.ball.vx * self.ball.vx + self.ball.vz * self.ball.vz);
        if (speed > 1500) {
            self.ball.vx *= 1500 / speed;
            self.ball.vz *= 1500 / speed;
        }
    }

    pub fn carry(self: *Yarn, x: f32, z: f32, dt: f32) void {
        const dx = x - self.ball.x;
        const dz = z - self.ball.z;
        const travel_distance = @sqrt(dx * dx + (dz * elev_sin) * (dz * elev_sin));
        if (travel_distance > 0 and self.unwound < 1) {
            const payout = self.home.r * 60;
            const spacing = self.home.r * 0.55;
            const paid = @min(travel_distance, (1 - self.unwound) * payout);
            while (self.next_segment < paid and self.ball.tail_len < max_tail) {
                const t = self.next_segment / travel_distance;
                // Insert the new segment at the spool so the loose end stays put.
                std.mem.copyBackwards(Point, self.ball.tail[1 .. self.ball.tail_len + 1], self.ball.tail[0..self.ball.tail_len]);
                self.ball.tail[0] = .{ .x = self.ball.x + dx * t, .z = self.ball.z + dz * t };
                self.ball.tail_len += 1;
                self.next_segment += spacing;
            }
            self.next_segment -= paid;
            self.unwound = @min(1, self.unwound + paid / payout);
            if (1 - self.unwound < 0.000001) self.unwound = 1;
        }
        const blend = 1 - @exp(-dt / 0.06);
        const inv = 1 / @max(dt, 0.004);
        self.ball.x = x;
        self.ball.z = z;
        self.ball.y = 0;
        self.ball.vy = 0;
        self.rotate(dx, dz);
        self.ball.r = self.home.r * @sqrt(@max(0, 1 - self.unwound));
        self.ball.vx += (dx * inv - self.ball.vx) * blend;
        self.ball.vz += (dz * inv - self.ball.vz) * blend;
    }

    pub fn step(self: *Yarn, dt: f32, held: bool) void {
        if (self.rewind != null) {
            self.stepRewind(dt);
            return;
        }
        const speed = if (held) 0 else @sqrt(self.ball.vx * self.ball.vx + self.ball.vz * self.ball.vz);
        const settle = 1 - @exp(-dt / 0.09);
        if (!held) {
            if (self.ball.x < self.bounds.x0) {
                const out = self.bounds.x0 - self.ball.x;
                self.ball.x += if (@abs(out) < 0.5) out else out * settle;
                self.ball.vx = 0;
            }
            if (self.ball.x > self.bounds.x1) {
                const out = self.bounds.x1 - self.ball.x;
                self.ball.x += if (@abs(out) < 0.5) out else out * settle;
                self.ball.vx = 0;
            }
            if (self.ball.z < self.bounds.z0) {
                const out = self.bounds.z0 - self.ball.z;
                self.ball.z += if (@abs(out) < 0.5) out else out * settle;
                self.ball.vz = 0;
            }
            if (self.ball.z > self.bounds.z1) {
                const out = self.bounds.z1 - self.ball.z;
                self.ball.z += if (@abs(out) < 0.5) out else out * settle;
                self.ball.vz = 0;
            }
        }
        if (speed > 0) {
            const drag = @max(0, speed * @exp(-1.05 * dt) - 46 * dt);
            const keep = drag / speed;
            self.ball.vx *= keep;
            self.ball.vz *= keep;
            const dx = self.ball.vx * dt;
            const dz = self.ball.vz * dt;
            self.ball.x += dx;
            self.ball.z += dz;
            self.rotate(dx, dz);
            if (self.ball.x < self.bounds.x0 and self.ball.vx < 0) {
                self.ball.x = self.bounds.x0;
                self.ball.vx = @abs(self.ball.vx) * 0.72;
            }
            if (self.ball.x > self.bounds.x1 and self.ball.vx > 0) {
                self.ball.x = self.bounds.x1;
                self.ball.vx = -@abs(self.ball.vx) * 0.72;
            }
            if (self.ball.z < self.bounds.z0 and self.ball.vz < 0) {
                self.ball.z = self.bounds.z0;
                self.ball.vz = @abs(self.ball.vz) * 0.72;
            }
            if (self.ball.z > self.bounds.z1 and self.ball.vz > 0) {
                self.ball.z = self.bounds.z1;
                self.ball.vz = -@abs(self.ball.vz) * 0.72;
            }
        }
        if (self.ball.y > 0 or self.ball.vy > 0) {
            self.ball.vy -= 1500 * dt;
            self.ball.y += self.ball.vy * dt;
            if (self.ball.y <= 0) {
                self.ball.y = 0;
                self.ball.vy = if (self.ball.vy < -90) -self.ball.vy * 0.42 else 0;
            }
        }
        var px = self.ball.x;
        var pz = self.ball.z;
        const spacing = self.home.r * 0.55;
        for (0..self.ball.tail_len) |i| {
            var seg = &self.ball.tail[i];
            const dx = seg.x - px;
            const dz = (seg.z - pz) * elev_sin;
            const d = @sqrt(dx * dx + dz * dz);
            if (d > spacing) {
                const ux = dx / d;
                const uz = dz / d;
                const wave = @min(d - spacing, spacing) * 0.5 * @sin(@as(f32, @floatFromInt(i)) * 0.75);
                seg.x = px + ux * spacing - uz * wave;
                seg.z = pz + (uz * spacing + ux * wave) / elev_sin;
            }
            px = seg.x;
            pz = seg.z;
        }
    }

    pub fn reset(self: *Yarn, reduced_motion: bool) void {
        if (!self.placed or self.rewind != null) return;
        self.pointerUp();
        self.has_tap = false;
        if (reduced_motion or self.unwound == 0) {
            self.wind(self.ball.x, self.ball.z);
            return;
        }
        self.ball.y = 0;
        self.ball.vx = 0;
        self.ball.vz = 0;
        self.ball.vy = 0;
        var r = Rewind{ .duration = 0.65 + 0.65 * self.unwound, .from = self.unwound };
        r.path[0] = .{ .x = self.ball.x, .z = self.ball.z };
        r.path_len = 1;
        for (0..self.ball.tail_len) |i| {
            r.path[r.path_len] = self.ball.tail[i];
            r.path_len += 1;
        }
        self.rewind = r;
    }

    fn stepRewind(self: *Yarn, dt: f32) void {
        if (self.rewind == null) return;
        var r = &self.rewind.?;
        r.elapsed += dt;
        const t = r.elapsed / r.duration;
        if (t >= 1) {
            self.wind(self.ball.x, self.ball.z);
            return;
        }
        const progress = t * t * (3 - 2 * t);
        self.unwound = r.from * (1 - progress);
        self.ball.r = self.home.r * @sqrt(@max(0, 1 - self.unwound));
        self.rotate(self.home.r * dt * 12, 0);
        const remaining = @as(f32, @floatFromInt(r.path_len - 1)) * (1 - progress);
        self.ball.tail_len = @min(max_tail, @as(usize, @intFromFloat(@ceil(remaining))));
        for (0..self.ball.tail_len) |ii| {
            const along = @min(@as(f32, @floatFromInt(ii + 1)), remaining);
            if (along <= 0) break;
            const ci = @as(usize, @intFromFloat(@ceil(along)));
            const ai = if (ci > 0) ci - 1 else 0;
            const bi = @min(ci, r.path_len - 1);
            const a = r.path[ai];
            const b = r.path[bi];
            const blend = along - @as(f32, @floatFromInt(ci)) + 1;
            const dx = b.x - a.x;
            const dz = (b.z - a.z) * elev_sin;
            const len = @sqrt(dx * dx + dz * dz);
            const length = if (len > 0) len else 1;
            const curl = self.home.r * 0.36 * @sin(std.math.pi * t) * @exp(-along / 18) * @sin(along * 1.25 - t * tau * 4);
            self.ball.tail[ii] = .{ .x = a.x + dx * blend - (dz / length) * curl, .z = a.z + (b.z - a.z) * blend + (dx / length) * curl / elev_sin };
        }
    }

    pub fn center(self: *const Yarn) Point {
        return .{ .x = self.ball.x, .z = self.ball.z * elev_sin - (self.ball.y + self.ball.r) * elev_cos };
    }

    pub fn nearBall(self: *const Yarn, p: Point, extra: f32) bool {
        if (!self.placed or self.rewind != null or self.ball.r == 0) return false;
        const c = self.center();
        return @sqrt((p.x - c.x) * (p.x - c.x) + (p.z - c.z) * (p.z - c.z)) <= self.ball.r + extra;
    }

    pub fn nearThread(self: *const Yarn, p: Point) bool {
        if (!self.placed or self.rewind != null) return false;
        if (self.nearBall(p, 12)) return true;
        var previous = Point{ .x = self.ball.x, .z = self.ball.z * elev_sin };
        for (0..self.ball.tail_len) |i| {
            const current = Point{ .x = self.ball.tail[i].x, .z = self.ball.tail[i].z * elev_sin - 1.5 };
            const dx = current.x - previous.x;
            const dz = current.z - previous.z;
            const ls = dx * dx + dz * dz;
            const t = if (ls > 0) clamp(((p.x - previous.x) * dx + (p.z - previous.z) * dz) / ls, 0, 1) else 0;
            if (@sqrt((p.x - previous.x - dx * t) * (p.x - previous.x - dx * t) + (p.z - previous.z - dz * t) * (p.z - previous.z - dz * t)) <= 14) return true;
            previous = current;
        }
        return false;
    }

    pub fn pointerDown(self: *Yarn, p: Point, now_ms: u64) TapResult {
        self.pending = false;
        if (!self.nearThread(p)) {
            self.has_tap = false;
            return .none;
        }
        const double = self.has_tap and now_ms -% self.last_tap_ms <= 500 and distance(self.last_tap, p) < 22;
        if (double) {
            self.has_tap = false;
            return .reset;
        }
        self.last_tap = p;
        self.last_tap_ms = now_ms;
        self.has_tap = true;
        self.pending = self.nearBall(p, 12);
        return .pending;
    }

    pub fn readyToGrab(self: *const Yarn, cursor: Point, now_ms: u64) bool {
        return self.pending and !self.held and self.ball.r != 0 and self.rewind == null and
            (distance(cursor, self.last_tap) >= 7 or now_ms -| self.last_tap_ms > 220);
    }

    pub fn pointerUp(self: *Yarn) void {
        self.pending = false;
        self.held = false;
        self.automatic_hold = false;
    }

    pub fn beginHold(self: *Yarn, automatic: bool, now_ms: f64) bool {
        if (self.rewind != null or self.ball.r == 0 or self.held) return false;
        self.pending = false;
        self.held = true;
        self.automatic_hold = automatic;
        self.hold_started = now_ms;
        self.hold_origin = self.center();
        return true;
    }

    pub fn followGrip(self: *Yarn, grip: Point, dt: f32, now_ms: f64) void {
        if (!self.held) return;
        const blend = 1 - @exp(-dt / 0.06);
        const target_depth = (grip.z + self.ball.r * elev_cos) / elev_sin;
        self.carry(self.ball.x + (grip.x - self.ball.x) * blend, self.ball.z + (target_depth - self.ball.z) * blend, dt);
        if (self.ball.r == 0 or (self.automatic_hold and now_ms - self.hold_started > 3400)) {
            self.pointerUp();
            if (self.ball.r == 0) {
                self.ball.vx = 0;
                self.ball.vz = 0;
            }
        }
    }

    /// Return the deterministic pointer path used by the tray's automatic
    /// yarn demo. The caller feeds this into the cat controller while holding.
    pub fn automaticPoint(self: *const Yarn, now_ms: f64, viewport_width: f32) Point {
        const elapsed = @max(0, now_ms - self.hold_started);
        const t: f32 = @floatCast(@min(elapsed / 3200.0, 1.0) * std.math.pi * 2.0);
        const direction: f32 = if (self.hold_origin.x > self.viewport.x0 + viewport_width / 2) -1 else 1;
        const horizontal = @min(360.0, viewport_width * 0.42) * (1 - @cos(t)) / 2;
        return .{
            .x = self.hold_origin.x + direction * horizontal,
            .z = @max(self.viewport.z0, self.hold_origin.z - 110 * (1 - @cos(t)) / 2 + @sin(t) * 32),
        };
    }

    /// Kick at the paw's impact time, using yaw when the contact is centred.
    pub fn hit(self: *Yarn, hotspot: Point, yaw: f32) void {
        if (self.held or self.rewind != null or self.ball.r == 0) return;
        const dx = self.ball.x - hotspot.x;
        const dz = self.ball.z - hotspot.z / elev_sin;
        const d = @sqrt(dx * dx + dz * dz);
        if (d >= self.ball.r + 26) return;
        const ux = if (d > 3) dx / d else @sin(yaw);
        const uz = if (d > 3) dz / d else @cos(yaw);
        self.push(ux * 760, uz * 760, 210);
    }

    /// Continuous collision test against the ball. This tests the complete
    /// cat movement segment so a fast frame cannot tunnel through the yarn.
    /// Returns true when an impulse was applied.
    pub fn bump(self: *Yarn, previous: Point, current: Point, dt: f32) bool {
        if (self.held or self.rewind != null or self.ball.r == 0 or self.ball.y > self.ball.r) return false;
        const dx = current.x - previous.x;
        const dz = (current.z - previous.z) / elev_sin;
        const travel_sq = dx * dx + dz * dz;
        if (travel_sq < 0.001) return false;
        const x = self.ball.x - previous.x;
        const z = self.ball.z - previous.z / elev_sin;
        const reach = self.ball.r + 19;
        const approach = x * dx + z * dz;
        const offset = x * x + z * z - reach * reach;
        const discriminant = approach * approach - travel_sq * offset;
        if (discriminant < 0) return false;
        const contact = if (offset <= 0) 0 else (approach - @sqrt(discriminant)) / travel_sq;
        if (contact < 0 or contact > 1) return false;
        const nx = x - dx * contact;
        const nz = z - dz * contact;
        const distance_n = @sqrt(nx * nx + nz * nz);
        if (distance_n < 0.01) return false;
        const ux = nx / distance_n;
        const uz = nz / distance_n;
        const inv_dt = 1 / @max(dt, 0.001);
        const closing = (dx * inv_dt - self.ball.vx) * ux + (dz * inv_dt - self.ball.vz) * uz;
        if (closing <= 6) return false;
        const impulse = clamp(closing * 1.5, 70, 720);
        self.push(ux * impulse, uz * impulse, 0);
        return true;
    }

    /// Screen-space coverage, including the shadow below a bouncing ball.
    pub fn box(self: *const Yarn) Bounds {
        const b = &self.ball;
        const floor = b.z * elev_sin;
        var area = Bounds{
            .x0 = b.x - b.r * 1.5,
            .x1 = b.x + b.r * 2 + b.y * 0.4,
            .z0 = floor - (b.y + b.r * 2) * elev_cos - 8,
            .z1 = floor + b.r * 1.3 + b.y * 0.08,
        };
        for (b.tail[0..b.tail_len]) |p| {
            area.x0 = @min(area.x0, p.x);
            area.x1 = @max(area.x1, p.x);
            area.z0 = @min(area.z0, p.z * elev_sin);
            area.z1 = @max(area.z1, p.z * elev_sin);
        }
        return .{ .x0 = area.x0 - 8, .x1 = area.x1 + 8, .z0 = area.z0 - 8, .z1 = area.z1 + 8 };
    }

    /// Draw onto premultiplied ARGB pixels before the cat. The surface can
    /// represent any clipped part of the desktop, including negative origins.
    pub fn draw(self: *const Yarn, pixels: []u32, width: usize, height: usize, origin_x: f32, origin_y: f32) void {
        if (!self.placed or width == 0 or height == 0) return;
        const surface = Surface{ .pixels = pixels, .width = width, .height = height, .origin = .{ .x = origin_x, .z = origin_y } };
        const b = &self.ball;
        const r = b.r;
        if (r > 0) {
            const shadow = Point{ .x = b.x + r * 0.5 + b.y * 0.34, .z = b.z * elev_sin + r * 0.1 + b.y * 0.08 };
            for (0..6) |i| {
                const rr = r * (1.22 - float(i) * 0.12);
                surface.ellipse(shadow, rr, rr * elev_sin, 0x08000000);
            }
        }

        var path = Path{};
        var start = Point{ .x = b.x, .z = b.z * elev_sin - 1.5 - b.y * elev_cos };
        for (b.tail[0..b.tail_len], 0..) |p, i| {
            const control = projectTail(p);
            if (i == b.tail_len - 1) {
                path.line(start, control);
            } else {
                const end = midpoint(control, projectTail(b.tail[i + 1]));
                path.quadratic(start, control, end);
                start = end;
            }
        }
        const thread_radius = self.home.r * 0.135 * 0.5;
        path.paint(surface, thread_radius, purple, null);
        if (r <= 0) return;

        const c = self.center();
        const rim = r + @min(3.4, r * 0.3);
        surface.ellipse(c, rim, rim, outline);
        surface.ellipse(c, r, r, purple);
        path.len = 0;
        const m = b.m;
        for (&stripes) |*ring| {
            var previous: ?Point = null;
            for (ring.points[0..ring.len]) |p| {
                const x = m[0] * p[0] + m[1] * p[1] + m[2] * p[2];
                const y = m[3] * p[0] + m[4] * p[1] + m[5] * p[2];
                const z = m[6] * p[0] + m[7] * p[1] + m[8] * p[2];
                if (z * elev_cos + y * elev_sin < 0) {
                    previous = null;
                    continue;
                }
                const point = Point{ .x = c.x + x * r, .z = c.z + (z * elev_sin - y * elev_cos) * r };
                if (previous) |a| path.line(a, point);
                previous = point;
            }
        }
        path.paint(surface, r * 0.039, 0xffb44ce0, .{ .center = c, .radius = r });
    }
};

const outline = 0xfff6f6f3;
const purple = 0xff8900c4;

fn clamp(v: f32, lo: f32, hi: f32) f32 {
    return @max(lo, @min(hi, v));
}

fn float(i: usize) f32 {
    return @floatFromInt(i);
}

fn distance(a: Point, b: Point) f32 {
    const dx = a.x - b.x;
    const dz = a.z - b.z;
    return @sqrt(dx * dx + dz * dz);
}

fn midpoint(a: Point, b: Point) Point {
    return .{ .x = (a.x + b.x) * 0.5, .z = (a.z + b.z) * 0.5 };
}

fn projectTail(p: Point) Point {
    return .{ .x = p.x, .z = p.z * elev_sin - 1.5 };
}

const Ring = struct {
    points: [19][3]f32 = undefined,
    len: usize = 0,
};

// Five small arcs on each of the six faces of a unit sphere. The matrix
// changes every frame, but the underlying wool pattern never changes.
const stripes = blk: {
    @setEvalBranchQuota(20_000);
    var rings = [_]Ring{.{}} ** 30;
    var index = 0;
    for (0..3) |axis| {
        const other = (axis + 1) % 3;
        const third = 3 - axis - other;
        for ([_]f32{ 1, -1 }) |sign| {
            for (0..5) |band| {
                const offset = (float(band) - 2) * 0.27;
                const radius = @sqrt(1 - offset * offset);
                const ring = &rings[index];
                for (0..19) |i| {
                    const angle = (float(i) - 9) / 9 * 0.86;
                    var p: [3]f32 = undefined;
                    p[other] = offset;
                    p[axis] = sign * radius * @cos(angle);
                    p[third] = radius * @sin(angle);
                    if (@abs(p[axis]) < @max(@abs(p[other]), @abs(p[third])) - 0.03) continue;
                    ring.points[ring.len] = p;
                    ring.len += 1;
                }
                index += 1;
            }
        }
    }
    break :blk rings;
};

/// Source-over with a straight ARGB brush onto premultiplied host pixels.
fn composite(dst: *u32, color: u32, coverage: f32) void {
    if (coverage <= 0) return;
    const a: u32 = @intFromFloat(@round(@min(1, coverage) * @as(f32, @floatFromInt(color >> 24))));
    if (a == 255) {
        dst.* = color;
        return;
    }
    // The canvas compositor premultiplies the brush, then attenuates the
    // destination in 8.8 fixed point. This matters for the six shadow layers.
    const keep = 256 - a;
    var result = (a + ((dst.* >> 24) * keep) / 256) << 24;
    inline for (.{ 0, 8, 16 }) |shift| {
        const src = (color >> shift) & 255;
        const old = (dst.* >> shift) & 255;
        result |= ((src * a + 127) / 255 + (old * keep) / 256) << shift;
    }
    dst.* = result;
}

const Rect = struct { left: usize, right: usize, top: usize, bottom: usize };

const Surface = struct {
    pixels: []u32,
    width: usize,
    height: usize,
    origin: Point,

    fn clip(self: Surface, a: Point, b: Point, rx: f32, ry: f32) Rect {
        return .{
            .left = @intFromFloat(clamp(@floor(@min(a.x, b.x) - rx - self.origin.x), 0, float(self.width))),
            .top = @intFromFloat(clamp(@floor(@min(a.z, b.z) - ry - self.origin.z), 0, float(self.height))),
            .right = @intFromFloat(clamp(@ceil(@max(a.x, b.x) + rx - self.origin.x), 0, float(self.width))),
            .bottom = @intFromFloat(clamp(@ceil(@max(a.z, b.z) + ry - self.origin.z), 0, float(self.height))),
        };
    }

    fn sample(self: Surface, x: usize, y: usize) Point {
        return .{ .x = self.origin.x + float(x) + 0.5, .z = self.origin.z + float(y) + 0.5 };
    }

    fn ellipse(self: Surface, c: Point, rx: f32, ry: f32, color: u32) void {
        const area = self.clip(c, c, rx + 0.5, ry + 0.5);
        for (area.top..area.bottom) |y| {
            for (area.left..area.right) |x| {
                const p = self.sample(x, y);
                const dx = (p.x - c.x) / rx;
                const dy = (p.z - c.z) / ry;
                const d = @sqrt(dx * dx + dy * dy);
                const gradient = @sqrt(dx * dx / (rx * rx) + dy * dy / (ry * ry));
                const coverage = if (gradient > 0) (1 - d) * d / gradient + 0.5 else 1;
                composite(&self.pixels[y * self.width + x], color, coverage);
            }
        }
    }
};

const Circle = struct { center: Point, radius: f32 };
const Segment = struct { a: Point, b: Point };

const Path = struct {
    // At most four chords per quadratic or eighteen per projected stripe.
    // The same stack storage is reused for both paths.
    lines: [@max(4 * max_tail, stripes.len * 18)]Segment = undefined,
    len: usize = 0,

    fn line(self: *Path, a: Point, b: Point) void {
        self.lines[self.len] = .{ .a = a, .b = b };
        self.len += 1;
    }

    fn quadratic(self: *Path, start: Point, control: Point, end: Point) void {
        const a = midpoint(start, control);
        const b = midpoint(control, end);
        const middle = midpoint(a, b);
        // Halving a quadratic reduces its chord error by a factor of four.
        // Keep two chords where each is within a fifth of a pixel.
        if (distance(middle, midpoint(start, end)) <= 0.8) {
            self.line(start, middle);
            self.line(middle, end);
            return;
        }
        const first = midpoint(midpoint(start, a), midpoint(a, middle));
        const last = midpoint(midpoint(middle, b), midpoint(b, end));
        self.line(start, first);
        self.line(first, middle);
        self.line(middle, last);
        self.line(last, end);
    }

    // Area of a square pixel covered by the local tangent to a stroke.
    // A diagonal can graze a corner beyond half a pixel from the centre.
    fn edgeCoverage(dx: f32, dy: f32, radius: f32) f32 {
        const major = @max(@abs(dx), @abs(dy));
        if (major == 0) return 1;
        const minor = @min(@abs(dx), @abs(dy));
        const d = @sqrt(dx * dx + dy * dy);
        // Scale by d to avoid normalizing the two components separately.
        const offset = (d - radius) * d;
        const outer = 0.5 * (major + minor);
        if (offset >= outer) return 0;
        if (offset <= -outer) return 1;
        if (@abs(offset) <= 0.5 * (major - minor)) return 0.5 - offset / major;
        const leg = outer - @abs(offset);
        const corner = leg * leg / (2 * major * minor);
        return if (offset > 0) corner else 1 - corner;
    }

    // Canvas uses hairlines for the wool as the ball shrinks. The width
    // determines opacity and each segment contributes only the fraction of
    // the pixel it crosses along its longer axis.
    fn hairlines(self: *const Path, surface: Surface, width: f32, color: u32, circle: Circle) void {
        const intensity = @floor(width * 256);
        for (self.lines[0..self.len], 0..) |segment, i| {
            const dx = segment.b.x - segment.a.x;
            const dy = segment.b.z - segment.a.z;
            if (dx == 0 and dy == 0) continue;
            const vertical = @abs(dy) > @abs(dx);
            const slope = if (vertical) dx / dy else dy / dx;
            const major = if (vertical) dy else dx;
            const base = if (vertical) segment.a.z else segment.a.x;
            const other = if (vertical) segment.a.x else segment.a.z;
            // Each round end contributes half a disk of diameter one.
            const cap = std.math.pi / 8.0 / @sqrt(1 + slope * slope) * std.math.sign(major);
            const start = if (i == 0 or !std.meta.eql(self.lines[i - 1].b, segment.a)) base - cap else base;
            const end = if (i + 1 == self.len or !std.meta.eql(self.lines[i + 1].a, segment.b)) base + major + cap else base + major;
            const area = surface.clip(segment.a, segment.b, 1.5, 1.5);
            for (area.top..area.bottom) |y| {
                for (area.left..area.right) |x| {
                    const p = surface.sample(x, y);
                    const u = if (vertical) p.z else p.x;
                    const v = if (vertical) p.x else p.z;
                    const span = @min(@max(start, end), u + 0.5) - @max(@min(start, end), u - 0.5);
                    if (span <= 0) continue;
                    const coverage = 1 - @abs(v - other - (u - base) * slope);
                    if (coverage <= 0) continue;
                    const clip = clamp(circle.radius + 0.5 - distance(p, circle.center), 0, 1);
                    // Quantize spans at 1/64 pixel and alpha at 8 bits.
                    const fraction = @floor(64 * span) / 64;
                    const opacity = @floor(intensity * clip * fraction * coverage) / 256;
                    composite(&surface.pixels[y * surface.width + x], color, opacity);
                }
            }
        }
    }

    /// For strokes wider than a pixel, compute coverage once across all
    /// overlapping segments so the joins leave no extra dots.
    fn paint(self: *const Path, surface: Surface, radius: f32, color: u32, circle: ?Circle) void {
        if (self.len == 0) return;
        if (circle != null and radius <= 0.5) return self.hairlines(surface, radius * 2, color, circle.?);
        // The outline uses the same closest point as the thread. Accumulate
        // both masks in one pass, preserving their original paint order.
        const outer = if (circle == null) radius + 1.5 else radius;
        const reach = outer + @sqrt(0.5);
        var rects: [@typeInfo(@TypeOf(self.lines)).array.len]Rect = undefined;
        var area = Rect{ .left = surface.width, .top = surface.height, .right = 0, .bottom = 0 };
        for (self.lines[0..self.len], 0..) |segment, i| {
            const rect = surface.clip(segment.a, segment.b, reach, reach);
            rects[i] = rect;
            if (rect.left == rect.right or rect.top == rect.bottom) continue;
            area.left = @min(area.left, rect.left);
            area.top = @min(area.top, rect.top);
            area.right = @max(area.right, rect.right);
            area.bottom = @max(area.bottom, rect.bottom);
        }
        const tile = 32;
        var active: [rects.len]u16 = undefined;
        var top = area.top;
        while (top < area.bottom) : (top += tile) {
            // A trail crossing a large desktop is usually thin. Only visit
            // tiles and segments that intersect this horizontal strip.
            const bottom = @min(top + tile, area.bottom);
            var count: usize = 0;
            var left = area.right;
            var end: usize = 0;
            for (rects[0..self.len], 0..) |rect, i| {
                if (rect.bottom <= top or rect.top >= bottom or rect.left == rect.right) continue;
                active[count] = @intCast(i);
                count += 1;
                left = @min(left, rect.left);
                end = @max(end, rect.right);
            }
            while (left < end) : (left += tile) {
                const right = @min(left + tile, end);
                var coverage: [tile * tile]f32 = undefined;
                var rim: [tile * tile]f32 = undefined;
                var empty = true;
                for (active[0..count]) |i| {
                    const rect = rects[i];
                    if (rect.right <= left or rect.left >= right) continue;
                    const segment = self.lines[i];
                    if (empty) {
                        @memset(&coverage, 0);
                        if (circle == null) @memset(&rim, 0);
                        empty = false;
                    }
                    const dx = segment.b.x - segment.a.x;
                    const dy = segment.b.z - segment.a.z;
                    const inv = 1 / @max(1e-12, dx * dx + dy * dy);
                    for (@max(top, rect.top)..@min(bottom, rect.bottom)) |y| {
                        for (@max(left, rect.left)..@min(right, rect.right)) |x| {
                            const p = surface.sample(x, y);
                            const ox = p.x - segment.a.x;
                            const oy = p.z - segment.a.z;
                            const t = clamp((ox * dx + oy * dy) * inv, 0, 1);
                            const ex = ox - dx * t;
                            const ey = oy - dy * t;
                            const idx = (y - top) * tile + x - left;
                            if (coverage[idx] == 1) continue;
                            if (circle == null and rim[idx] < 1) {
                                rim[idx] = @max(rim[idx], edgeCoverage(ex, ey, outer));
                                // The 1.5-pixel rim is wider than the pixel diagonal.
                                if (rim[idx] < 1) continue;
                            }
                            coverage[idx] = @max(coverage[idx], edgeCoverage(ex, ey, radius));
                        }
                    }
                }
                if (empty) continue;
                for (top..bottom) |y| {
                    for (left..right) |x| {
                        const idx = (y - top) * tile + x - left;
                        const dst = &surface.pixels[y * surface.width + x];
                        if (circle == null) {
                            if (rim[idx] <= 0) continue;
                            composite(dst, outline, rim[idx]);
                        }
                        var alpha = coverage[idx];
                        if (alpha <= 0) continue;
                        if (circle) |c| alpha = @min(alpha, c.radius + 0.5 - distance(surface.sample(x, y), c.center));
                        composite(dst, color, alpha);
                    }
                }
            }
        }
    }
};

test "yarn winds and unwinds" {
    var yarn = Yarn.init();
    yarn.setBounds(0, 1000, 0, 800, 1, true);
    try std.testing.expect(yarn.ball.r > 0);
    const old = yarn.ball.r;
    yarn.carry(yarn.ball.x + 160, yarn.ball.z, 0.016);
    try std.testing.expect(yarn.ball.r < old);
    yarn.reset(false);
    try std.testing.expect(yarn.rewind != null);
    for (0..100) |_| yarn.step(0.03, false);
    try std.testing.expect(yarn.rewind == null);
}

test "subpixel stripes fade as the ball unwinds" {
    var y = Yarn.init();
    y.setBounds(0, 100, 0, 100, 1, true);
    y.wind(50, (50 + 5 * elev_cos) / elev_sin);
    y.ball.r = 5;
    var pixels = [_]u32{0} ** (10 * 10);
    y.draw(&pixels, 10, 10, 45, 45);
    // The base is #8900C4, so green measures just the wool highlights.
    // The original canvas produces a sum of 804 across these 52 pixels.
    var green: u32 = 0;
    for (pixels, 0..) |pixel, i| {
        const x = float(i % 10) - 4.5;
        const z = float(i / 10) - 4.5;
        if (x * x + z * z < 4.3 * 4.3) green += (pixel >> 8) & 255;
    }
    try std.testing.expectApproxEqAbs(@as(f32, 804), @as(f32, @floatFromInt(green)), 104);
    y.wind(50, 50 / elev_sin);
    y.ball.y = 60;
    @memset(&pixels, 0);
    y.draw(&pixels, 10, 10, 74, 51);
    try std.testing.expectEqual(@as(u32, 0x2a000000), pixels[55]);
}

test "rolling, carrying and curling trace matches the original desktop renderer" {
    var y: Yarn = .{};
    y.setBounds(-1920, 3840, -200, 1080, 1, true);
    const close = std.testing.expectApproxEqAbs;
    try close(@as(f32, 921.6), y.ball.x, 0.001);
    try close(@as(f32, 782.6379), y.center().z, 0.001);
    y.push(450, -125, 210);
    for (0..10) |_| y.step(0.016, false);
    try close(@as(f32, 986.7279), y.ball.x, 0.001);
    try close(@as(f32, 764.2896), y.center().z, 0.001);
    try close(@as(f32, 12.48), y.ball.y, 0.001);
    try close(@as(f32, -0.994907), y.ball.m[8], 0.0001);
    for (0..24) |i| {
        y.carry(y.ball.x - 21, y.ball.z + @sin(float(i) * 0.5) * 25, 0.016);
        y.step(0.016, true);
    }
    try close(@as(f32, 11.798054), y.ball.r, 0.001);
    try std.testing.expectEqual(@as(usize, 72), y.ball.tail_len);
    try close(@as(f32, 972.6), y.ball.tail[71].x, 0.001);
    try close(@as(f32, 0.516315), y.ball.m[0], 0.0001);
    y.reset(false);
    for (0..12) |_| y.step(0.016, false);
    try close(@as(f32, 12.409554), y.ball.r, 0.001);
    try std.testing.expectEqual(@as(usize, 65), y.ball.tail_len);
    try close(@as(f32, 948.4305), y.ball.tail[64].x, 0.002);
    try close(@as(f32, 2133.6451), y.ball.tail[64].z, 0.002);
}

test "a short click does not drag, holding or moving does" {
    var y: Yarn = .{};
    y.setBounds(-900, 900, -250, 500, 1, true);
    y.spawn(.{ .x = -850, .z = -200 });
    try std.testing.expectEqual(@as(f32, -798), y.ball.x);
    const c = y.center();
    try std.testing.expectEqual(TapResult.pending, y.pointerDown(c, 3000));
    try std.testing.expect(!y.readyToGrab(c, 3220));
    try std.testing.expect(y.readyToGrab(c, 3221));
    try std.testing.expect(y.readyToGrab(.{ .x = c.x + 7, .z = c.z }, 3001));
    y.pointerUp();
    try std.testing.expect(!y.readyToGrab(c, 3222));
    try std.testing.expectEqual(TapResult.none, y.pointerDown(.{ .x = -20, .z = 30 }, 3300));
    try std.testing.expectEqual(TapResult.pending, y.pointerDown(c, 3350));
    try std.testing.expect(y.beginHold(false, 3600));
    for (0..120) |i| {
        y.followGrip(.{ .x = c.x + 350 - @cos(float(i) * 0.05) * 350, .z = c.z }, 0.016, 3600 + float(i) * 16);
        y.step(0.016, y.held);
    }
    try std.testing.expect(!y.held);
    try std.testing.expectEqual(@as(f32, 0), y.ball.r);
    try std.testing.expectEqual(@as(f32, 0), y.ball.vx);
    try std.testing.expectEqual(@as(usize, max_tail), y.ball.tail_len);
    const finish = y.ball.x;
    const thread = projectTail(y.ball.tail[22]);
    try std.testing.expectEqual(TapResult.pending, y.pointerDown(thread, 6000));
    try std.testing.expect(!y.pending);
    try std.testing.expectEqual(TapResult.reset, y.pointerDown(thread, 6500));
    y.reset(false);
    try std.testing.expect(!y.nearThread(thread));
    try std.testing.expect(!y.beginHold(false, 6550));
    for (0..84) |_| y.step(0.016, false);
    try std.testing.expectEqual(finish, y.ball.x);
    try std.testing.expectEqual(@as(f32, 17), y.ball.r);
    try std.testing.expectEqual(TapResult.pending, y.pointerDown(y.center(), 6600));
}

test "automatic drag follows the reference path and releases after 3.4 seconds" {
    var y: Yarn = .{};
    y.setBounds(-1300, 1200, -700, 200, 1, true);
    y.spawn(.{ .x = -400, .z = -200 });
    try std.testing.expect(y.beginHold(true, 1000));
    const target = y.automaticPoint(2600, 1200);
    try std.testing.expectApproxEqAbs(y.hold_origin.x - 360, target.x, 0.001);
    try std.testing.expectApproxEqAbs(y.hold_origin.z - 110, target.z, 0.001);
    try std.testing.expect(!y.bump(.{ .x = -500, .z = -180 }, .{ .x = -200, .z = -180 }, 0.016));
    y.followGrip(target, 0.016, 4400);
    try std.testing.expect(y.held);
    y.followGrip(target, 0.016, 4401);
    try std.testing.expect(!y.held);
}

test "swept collision catches a fast frame while a raised ball clears the cat" {
    var y: Yarn = .{};
    y.setBounds(0, 1000, 0, 800, 1, true);
    y.wind(500, 300 / elev_sin);
    const start = Point{ .x = 400, .z = 300 };
    const end = Point{ .x = 620, .z = 300 };
    try std.testing.expect(y.bump(start, end, 0.016));
    try std.testing.expectEqual(@as(f32, 720), y.ball.vx);
    y.hit(.{ .x = 500, .z = 300 }, std.math.pi * 0.5);
    try std.testing.expectEqual(@as(f32, 1480), y.ball.vx);
    y.step(0.016, false);
    try std.testing.expect(y.ball.y > 0);
    y.ball.y = 20;
    try std.testing.expect(!y.bump(start, end, 0.016));
}

test "draw uses premultiplied pixels and clips to any desktop subrectangle" {
    var y: Yarn = .{};
    y.setBounds(-1800, 2000, -500, 600, 1, true);
    y.wind(-411, -128 / elev_sin);
    var pixels = [_]u32{0} ** (100 * 70);
    y.draw(&pixels, 100, 70, -445, -175);
    const area = y.box();
    var purple_count: usize = 0;
    var stripe_count: usize = 0;
    var shadow_count: usize = 0;
    var soft_edges: usize = 0;
    for (pixels, 0..) |pixel, i| {
        if (pixel == 0) continue;
        const a = pixel >> 24;
        const red = (pixel >> 16) & 255;
        const green = (pixel >> 8) & 255;
        const blue = pixel & 255;
        try std.testing.expect(red <= a and green <= a and blue <= a);
        const x = float(i % 100) - 445;
        const z = float(i / 100) - 175;
        try std.testing.expect(x >= area.x0 and x <= area.x1 and z >= area.z0 and z <= area.z1);
        if (pixel == purple) purple_count += 1;
        if (pixel == 0xffb44ce0) stripe_count += 1;
        if (a < 255 and pixel & 0xffffff == 0) shadow_count += 1;
        if (a < 255 and red > 0) soft_edges += 1;
    }
    try std.testing.expect(purple_count > 200 and stripe_count > 10 and shadow_count > 10 and soft_edges > 30);
    var sub = [_]u32{0} ** (25 * 20);
    y.draw(&sub, 25, 20, -420, -139);
    for (0..20) |row| try std.testing.expectEqualSlices(u32, pixels[(row + 36) * 100 + 25 ..][0..25], sub[row * 25 ..][0..25]);
    @memset(&sub, 0);
    y.draw(&sub, 25, 20, 0, 0);
    for (sub) |color| try std.testing.expectEqual(@as(u32, 0), color);
    y.carry(y.ball.x + 1200, y.ball.z, 0.016);
    y.step(0.016, true);
    y.draw(&sub, 25, 20, 120, -140);
    try std.testing.expect(std.mem.indexOfScalar(u32, &sub, purple) != null);
}

test "crossing thread and rim match independent masks across tile boundaries" {
    var path = Path{};
    path.line(.{ .x = -7, .z = 2.4 }, .{ .x = 77.2, .z = 54 });
    path.line(.{ .x = 77.2, .z = 54 }, .{ .x = -4.2, .z = 67 });
    path.line(.{ .x = -4.2, .z = 67 }, .{ .x = 84, .z = 0.3 });
    var pixels = [_]u32{0x90553f2f} ** (85 * 67);
    const surface = Surface{ .pixels = &pixels, .width = 85, .height = 67, .origin = .{ .x = -0.25, .z = 0 } };
    const radius = 1.1475;
    path.paint(surface, radius, purple, null);
    for (pixels, 0..) |actual, i| {
        const p = surface.sample(i % surface.width, i / surface.width);
        var expected: u32 = 0x90553f2f;
        inline for (.{ radius + 1.5, radius }, .{ outline, purple }) |r, color| {
            var alpha: f32 = 0;
            for (path.lines[0..path.len]) |segment| {
                const dx = segment.b.x - segment.a.x;
                const dy = segment.b.z - segment.a.z;
                const inv = 1 / (dx * dx + dy * dy);
                const ox = p.x - segment.a.x;
                const oy = p.z - segment.a.z;
                const t = clamp((ox * dx + oy * dy) * inv, 0, 1);
                alpha = @max(alpha, Path.edgeCoverage(ox - t * dx, oy - t * dy, r));
            }
            composite(&expected, color, alpha);
        }
        try std.testing.expectEqual(expected, actual);
    }
}
