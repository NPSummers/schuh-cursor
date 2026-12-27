//! Motion and behaviour for the desktop cat. Inputs are screen pixels and
//! milliseconds. The solver works in ground-plane units and seconds.
const std = @import("std");
const poses = @import("pose.zig");
const pounce = @import("pounce.zig");
const prefs = @import("preferences.zig");
const Pose = poses.Pose;
const Clip = poses.Clip;
const wrap = poses.wrap;
const smooth = poses.smooth;
const clamp = std.math.clamp;
const pi = std.math.pi;
const tau = 2 * pi;
const elevation = @import("skeleton.zig").sin_elev;
const depth_weight = std.math.pow(f64, elevation, 0.62);
const initial_yaw = -pi / 4.0;
const legs = .{ "legFL", "legFR", "legBL", "legBR" };

// Clip landmarks and midpoint samples from CatController's gait analysis.
const reach: f64 = 41.8;
const paw_hit = 0.4;
const sit_at = 0.2775;
const rise_at = 0.36;
const walk_mid = [_]f64{ 17.015760989886232, 17.015760989886232, -16.984239010113768, -16.984239010113768 };
const run_mid = [_]f64{ 22.003043767137402, 21.991396456827893, -16.007518844065594, -16.006437847443095 };
fn airAt(t: f64) f64 {
    const frame = @floor(fraction(t) * 72);
    if (frame >= 26 and frame < 30) return (frame - 26 + 0.5) / 4;
    if (frame >= 57 and frame < 71) return (frame - 57 + 0.5) / 14;
    return -1;
}

fn fraction(n: f64) f64 {
    return n - @floor(n);
}
fn number(i: usize) f64 {
    return @floatFromInt(i);
}
fn ease(dt: f64, lag: f64) f64 {
    return 1 - @exp(-dt / lag);
}
fn lerp(a: f64, b: f64, t: f64) f64 {
    return a + (b - a) * t;
}
fn limit(v: f64, bound: f64) f64 {
    return bound * std.math.tanh(v / bound);
}
fn sign(n: f64) f64 {
    return if (n < 0) -1 else if (n > 0) 1 else 0;
}
fn nonzero(n: f64) f64 {
    return if (n == 0) 1 else n;
}
fn resting(clip: Clip) bool {
    return seated(clip) or clip == .lieDown or clip == .sleep;
}
fn seated(clip: Clip) bool {
    return clip == .sit or clip == .pounce or clip == .groom or clip == .groomTurn or clip == .groomDeep or clip == .knead;
}
fn spinning(clip: Clip) bool {
    return clip == .spinFall or clip == .purr360;
}
fn enabled(clip: Clip) bool {
    return switch (clip) {
        .walk => prefs.actions[0],
        .run => prefs.actions[1],
        .pawLeft => prefs.actions[2],
        .pawRight => prefs.actions[3],
        .pawBoth => prefs.actions[4],
        .roll => prefs.actions[5],
        .purr360 => prefs.actions[6],
        .spinFall => prefs.actions[7],
        .lieDown, .sleep, .wake, .sit, .groom, .groomTurn, .groomDeep, .knead => prefs.actions[8],
        .pounce => prefs.actions[8] and prefs.actions[0],
        else => true,
    };
}

pub const Point = struct {
    x: f64 = 0,
    y: f64 = 0,
    fn init(x: f64, y: f64) Point {
        return .{ .x = x, .y = y };
    }
    fn add(a: Point, b: Point) Point {
        return pt(a.x + b.x, a.y + b.y);
    }
    fn sub(a: Point, b: Point) Point {
        return pt(a.x - b.x, a.y - b.y);
    }
    fn scale(a: Point, t: f64) Point {
        return pt(a.x * t, a.y * t);
    }
    fn dot(a: Point, b: Point) f64 {
        return a.x * b.x + a.y * b.y;
    }
    fn len(a: Point) f64 {
        return @sqrt(a.dot(a));
    }
    fn weighted(a: Point) f64 {
        return pt(a.x, a.y * depth_weight).len();
    }
    fn blend(a: Point, b: Point, t: f64) Point {
        return a.add(b.sub(a).scale(t));
    }
    fn cap(a: Point, maximum: f64) Point {
        const d = a.len();
        return if (d > maximum) a.scale(maximum / d) else a;
    }
    fn angle(a: Point) f64 {
        return std.math.atan2(a.x, a.y);
    }
    fn side(a: Point) Point {
        return pt(a.y, -a.x);
    }
    // On the ground plane y holds depth (the rig's local Z axis).
    fn ground(a: Point) Point {
        return pt(a.x, a.y / elevation);
    }
    fn screen(a: Point) Point {
        return pt(a.x, a.y * elevation);
    }
};
const pt = Point.init;
fn heading(angle: f64) Point {
    return pt(@sin(angle), @cos(angle));
}

pub const Pet = struct {
    pose: Pose,
    x: f64,
    y: f64,
    state: Clip,
    hotspot: Point,
    grip: ?Point = null,
    hit: ?Clip = null,
};

const Sample = struct { point: Point, time: f64 };
const Stroke = struct {
    len: f64,
    duration: f64,
    path: f64,
    direction: Point,
    start: f64,
    end: f64,
    midpoint: Point,
};
const Gesture = struct { count: usize = 0, clip: ?Clip = null, center: Point = .{}, len: f64 = 0 };
const Strokes = struct {
    count: usize = 0,
    items: [24]Stroke = undefined, // newest first
    last: ?Point = null,
    start: Sample = undefined,
    end: Sample = undefined,
    path: f64 = 0,
    path_at_end: f64 = 0,

    // Finalize a stroke only once the cursor has reversed far enough that
    // ordinary pointer noise cannot count as a direction change.
    fn add(self: *Strokes, sample: Sample) bool {
        const last = self.last orelse {
            self.last = sample.point;
            self.start = sample;
            self.end = sample;
            return false;
        };
        const distance = sample.point.sub(last).len();
        const delta = self.end.point.sub(self.start.point);
        const len = delta.len();
        if (distance < 2.5) {
            if (len < 4) self.start.time = sample.time;
            return false;
        }
        self.last = sample.point;
        self.path += distance;
        const after = sample.point.sub(self.end.point);
        const projection = after.dot(delta) / nonzero(len);
        if (len < 4 or projection >= 0) {
            self.end = sample;
            self.path_at_end = self.path;
            return false;
        }
        if (-projection < @max(5, 0.1 * len)) return false;
        self.count = @min(self.items.len, self.count + 1);
        std.mem.copyBackwards(Stroke, self.items[1..self.count], self.items[0 .. self.count - 1]);
        self.items[0] = .{ .len = len, .duration = @max(0.004, (self.end.time - self.start.time) / 1000), .path = self.path_at_end, .direction = delta.scale(1 / len), .start = self.start.time, .end = self.end.time, .midpoint = self.start.point.blend(self.end.point, 0.5) };
        self.start = self.end;
        self.end = sample;
        self.path = after.len();
        self.path_at_end = self.path;
        return true;
    }
    const Stats = struct {
        len: f64 = 0,
        duration: f64 = 0,
        shortest: f64 = std.math.inf(f64),
        longest: f64 = 0,
        slowest: f64 = std.math.inf(f64),
        fn summarize(items: []const Stroke) Stats {
            var stats = Stats{};
            for (items) |s| {
                stats.len += s.len;
                stats.duration += s.duration;
                stats.shortest = @min(stats.shortest, s.len);
                stats.longest = @max(stats.longest, s.len);
                stats.slowest = @min(stats.slowest, s.len / s.duration);
            }
            return stats;
        }
        fn speed(s: Stats) f64 {
            return s.len / s.duration;
        }
    };
    fn read(self: *const Strokes, now: f64) Gesture {
        var g = Gesture{};
        if (self.count == 0 or now - self.items[0].end >= 420) return g;
        for (self.items[0..self.count], 0..) |s, i| {
            const tolerance: f64 = if (s.len < 32) 4.5 else 1.5;
            if (s.len < 7 or s.duration > 0.6 or s.path / s.len > 1.27 + tolerance / s.len) break;
            if (i > 0 and (s.direction.dot(self.items[i - 1].direction) > -0.78 or self.items[i - 1].start - s.end > 60)) break;
            g.count += 1;
        }
        const count = @min(2, g.count);
        for (self.items[0..count]) |s| {
            g.center = g.center.add(s.midpoint.scale(1 / number(count)));
            g.len = @max(g.len, s.len);
        }
        if (g.count >= 4) {
            const hard = Stats.summarize(self.items[0..4]);
            if (hard.duration <= 1 and hard.len / 4 >= 55 and hard.speed() >= 1100 and hard.slowest >= 420 and hard.shortest / hard.longest >= 0.25) {
                g.clip = .spinFall;
                return g;
            }
        }
        var n: usize = 0;
        for (self.items[0..g.count], 0..) |s, i| {
            if (now - s.start >= 2600 or s.len > 200 or s.duration < 0.06) continue;
            if (n != i) return g; // Every stroke in the selected prefix has to qualify.
            n += 1;
        }
        if (n < 3) return g;
        const soft = self.items[0..n];
        const all = Stats.summarize(soft);
        const first = Stats.summarize(soft[0..3]);
        const speed = Stats.summarize(soft[0..2]).speed();
        const drift = soft[0].midpoint.sub(soft[2].midpoint).len();
        const current = self.end.point.sub(self.start.point).len();
        const growing = speed > 1.5 * Stats.summarize(soft[2..]).speed() or
            (current > 0.6 * soft[0].len and current / @max(0.03, (self.end.time - self.start.time) / 1000) > 1.875 * all.speed());
        if (now - soft[n - 1].start >= 450 and all.duration / number(n) <= 0.36 and all.speed() >= 40 and all.speed() < 1100 and
            speed < 1100 and first.shortest / first.longest >= 0.3 and drift < 1.1 * all.len / number(n) and !growing) g.clip = .purr360;
        return g;
    }
};

const Tap = struct {
    clip: Clip,
    t: f64 = 0,
    hit: ?Point = null,
    chained: bool = false,
    moving: ?f64 = null,
    fn affects(self: Tap, i: usize) bool {
        return (i == 0 and self.clip != .pawRight) or (i == 1 and self.clip != .pawLeft);
    }
};
const TapQueue = struct {
    clips: [3]Clip = undefined,
    count: usize = 0,
    fn push(self: *TapQueue, clip: Clip) void {
        self.count = @min(3, self.count + 1);
        self.clips[self.count - 1] = clip;
    }
    fn shift(self: *TapQueue) Clip {
        const c = self.clips[0];
        self.count -= 1;
        std.mem.copyForwards(Clip, self.clips[0..self.count], self.clips[1 .. self.count + 1]);
        return c;
    }
};
const Step = struct { u: f64 = 0, duration: f64, start: Point, target: ?Point = null, height: f64 };
const Foot = struct {
    pos: Point = .{},
    base: Point = .{},
    offset: Point = .{},
    y: f64 = 0,
    height: f64 = 0,
    curl: f64 = 0,
    step: ?Step = null,
    down: bool = true,
};
const Grip = struct {
    on: bool = true,
    amount: f64 = 0,
    height: f64 = 0,
    dy: f64 = 0,
    offset: f64 = 0,
    elapsed: f64 = 0,
    until: f64 = std.math.inf(f64),
    pos: Point = .{},
};
const Vocal = struct { t: f64 = 0, clock: f64 = 0, loud: f64, target: f64 };
const Orbit = struct { t: f64 = 0, duration: f64, radius: f64, sign: f64, yaw: f64, center: Point };
const Animation = struct { clip: Clip = .idle, t: f64 = 0, full: bool = false, center: Point = .{}, len: f64 = 0, far: f64 = 0, rate: f64 = 0, sum: f64 = 0 };

// One decision per sitting spell, independent of the host's frame rate.
// Leave enough time for the longest seated action to finish before the shortest sleep delay.
const Rest = struct {
    elapsed: f64 = 0,
    timing: f64 = 0,
    attempted: bool = false,
    aim: ?pounce.Target = null,

    fn choose(random: std.Random, can_pounce: bool) Clip {
        if (can_pounce and random.intRangeLessThan(i32, 0, 100) < prefs.pounce_chance) return .pounce;
        if (random.intRangeLessThan(i32, 0, 100) < prefs.groom_chance) {
            // Only one in a hundred washes is the full turn. The two everyday
            // poses split the remaining chances equally.
            if (random.uintLessThan(u8, 100) == 0) return .groomDeep;
            return if (random.boolean()) .groomTurn else .groom;
        }
        return if (random.intRangeLessThan(i32, 0, 100) < prefs.knead_chance) .knead else .sit;
    }
};
const Transition = struct {
    t: f64 = 0,
    duration: f64,
    offset: Pose = undefined,
    velocity: Pose = undefined,
    fn weights(duration: f64, elapsed: f64) [2]f64 {
        const x = @min(1, elapsed / duration);
        const x3 = x * x * x;
        return .{ 1 - 10 * x3 + 15 * x3 * x - 6 * x3 * x * x, (x - 6 * x3 + 8 * x3 * x - 3 * x3 * x * x) * duration };
    }
};

pub const Controller = struct {
    reduced_motion: bool = false,
    width: f64 = std.math.inf(f64),
    height: f64 = std.math.inf(f64),
    now: f64 = 0,
    pointer: Point,
    last_move: ?f64 = null,
    history: [400]Sample = undefined,
    history_len: usize = 0,
    strokes: Strokes = .{},
    gesture: Gesture = .{},
    gesture_time: f64 = -1e9,
    armed: bool = true,
    reacted: bool = false,
    cooldown: f64 = -1e9,
    purr_cooldown: f64 = -1e9,
    pending_spin: ?Clip = null,
    hold: f64 = 0,
    hold_center: Point = .{},
    pos: Point,
    velocity: Point = .{},
    target: Point,
    yaw: f64 = initial_yaw,
    desired_yaw: f64 = initial_yaw,
    // Updated by the desktop host from the cursor's horizontal travel.
    // This keeps the resting side independent from a transient turn.
    rest_side: f64 = -1,
    angular_speed: f64 = 0,
    turn_sign: f64 = 0,
    dash: ?struct { speed: f64 = 0, max: f64 } = null,
    backtrack: f64 = 0,
    retreating: bool = false,
    sidestep: f64 = 0,
    turn: ?struct { to: f64, rate: f64 } = null,
    orbit: ?Orbit = null,
    pending_rest: ?Clip = null,
    speed: f64 = 0,
    gait: Clip = .idle,
    phase: f64 = 0,
    idle_phase: f64 = 0,
    still_for: f64 = 0,
    fast_for: f64 = 0,
    slip: f64 = 0,
    wake_jump: f64 = 0,
    air: f64 = 0,
    idle_for: f64 = 0,
    sitting: Rest = .{},
    rng: std.Random.DefaultPrng = .init(0),
    // The desktop passes its unmodified mouse position separately from
    // the offset point used for ordinary following.
    cursor: ?Point = null,
    idle_origin: Point,
    slop: f64 = 0,
    anim: Animation = .{},
    tap: ?Tap = null,
    taps: TapQueue = .{},
    delayed: TapQueue = .{},
    voice: ?Vocal = null,
    grip: ?Grip = null,
    wheel: struct { delta: f64 = 0, direction: f64 = 1, rate: f64 = 0, until: f64 = -1e9, demo: f64 = -1e9 } = .{},
    latest: Pose,
    previous: Pose,
    prev_dt: f64 = 1.0 / 60.0,
    blend: ?Transition = null,
    effect_phase: f64 = 0,
    eye_phase: f64 = 0,
    spring: struct { velocity: Point = .{}, lagged: Point = .{}, accel: Point = .{}, tail: f64 = 0, tail_rate: f64 = 0 } = .{},
    gaze: struct { yaw: f64 = 0, x: f64 = 0, y: f64 = 0, weight: f64 = 1 } = .{},
    feet: [4]Foot = @splat(.{}),
    planted: bool = false,
    last: ?Pet = null,

    pub fn init(x: f64, y: f64) Controller {
        const pointer = pt(x, y);
        const start_pose = poses.sample(.idle, 0, 0);
        return .{
            .pointer = pointer,
            .idle_origin = pointer,
            .target = pointer.ground(),
            .pos = pointer.ground().sub(heading(initial_yaw).scale(reach)),
            .latest = start_pose,
            .previous = start_pose,
        };
    }
    fn bounded(self: *const Controller, p: Point) Point {
        return pt(clamp(p.x, 0, self.width), clamp(p.y, 0, self.height));
    }
    pub fn setReducedMotion(self: *Controller, value: bool) void {
        if (self.reduced_motion == value) return;
        self.reduced_motion = value;
        self.transition(0.15);
    }
    pub fn setRestSide(self: *Controller, side: f64) void {
        if (!std.math.isFinite(side) or side == 0) return;
        self.rest_side = if (side < 0) -1 else 1;
    }
    fn startDash(self: *Controller) void {
        if (!enabled(.walk) and self.grip == null) return;
        self.dash = .{ .max = clamp((self.pointer.ground().sub(self.pos).len() - reach) / 0.3, 500, 9000) };
    }
    pub fn setBounds(self: *Controller, width: f64, height: f64) void {
        self.width = if (width > 0) width else std.math.inf(f64);
        self.height = if (height > 0) height else std.math.inf(f64);
        const p = self.bounded(self.pointer);
        if (p.x != self.pointer.x or p.y != self.pointer.y) {
            self.pointer = p;
            self.history_len = 0;
            self.strokes = .{};
            self.startDash();
        }
    }
    pub fn pointerMove(self: *Controller, x: f64, y: f64, now: f64) void {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return;
        const p = self.bounded(pt(x, y));
        const timestamp = if (std.math.isFinite(now)) @max(now, self.last_move orelse now) else self.now;
        const jumped = p.sub(self.pointer).len() > 150 and (timestamp - (self.last_move orelse -1e9) > 70);
        self.pointer = p;
        self.last_move = timestamp;
        if (jumped) {
            self.startDash();
            self.strokes = .{};
            self.history_len = 0;
            self.velocity = .{};
        }
        const sample = Sample{ .point = p, .time = timestamp };
        if (self.history_len == self.history.len) {
            std.mem.copyForwards(Sample, self.history[0..200], self.history[200..400]);
            self.history_len = 200;
        }
        self.history[self.history_len] = sample;
        self.history_len += 1;
        if (self.orbit) |orbit| {
            if (p.sub(orbit.center).len() > 18) self.orbit = null;
        }
        if (jumped or self.orbit != null or !self.strokes.add(sample)) return;
        self.gesture = self.strokes.read(timestamp);
        if (self.gesture.count >= 2) self.gesture_time = timestamp;
        const clip = self.gesture.clip orelse return;
        if (!enabled(clip) or self.anim.clip == .spinFall or self.grip != null or !self.armed or timestamp < self.cooldown) return;
        if (clip == .purr360 and (self.reacted or timestamp < self.purr_cooldown or self.anim.clip == .purr360)) return;
        self.pending_spin = clip;
        self.armed = false;
    }
    // Estimate velocity over a 50 ms window independent of the rendering rate.
    fn pointerVelocity(self: *const Controller) Point {
        const samples = self.history[0..self.history_len];
        if (samples.len < 2) return .{};
        var i = samples.len - 1;
        const last = samples[i];
        const start = @max(self.now, last.time) - 50;
        while (i > 0 and samples[i].time > start) i -= 1;
        const a = samples[i];
        var p = a.point;
        if (a.time < start and i + 1 < samples.len) {
            const b = samples[i + 1];
            const t = clamp((start - a.time) / @max(1, b.time - a.time), 0, 1);
            p = if (b.time - a.time > 120) b.point else a.point.blend(b.point, t);
        }
        return last.point.sub(p).scale(20);
    }
    pub fn scroll(self: *Controller, delta: f64, now: f64) void {
        if (!enabled(.roll) or delta == 0 or !std.math.isFinite(delta)) return;
        self.wheel.delta += clamp(delta, -600, 600);
        self.wheel.direction = sign(delta);
        self.wheel.until = @max(self.wheel.until, @min(now, self.now + 100) + 160);
    }
    fn resetIdle(self: *Controller, slop: f64) void {
        self.idle_for = 0;
        self.idle_origin = self.pointer;
        self.slop = slop;
    }
    pub fn press(self: *Controller, clip: Clip, x: f64, y: f64, now: f64) void {
        if (!enabled(clip) or (clip != .pawLeft and clip != .pawRight and clip != .pawBoth)) return;
        self.pointerMove(x, y, now);
        self.orbit = null;
        self.pending_rest = null;
        self.resetIdle(0);
        if (self.anim.clip == .spinFall or (self.grip != null and self.grip.?.on)) return;
        if (self.delayed.count > 0 or self.dash != null) {
            if (self.delayed.count == 0) self.wake(true);
            if (self.delayed.count == 3) _ = self.delayed.shift();
            self.delayed.push(clip);
        } else self.queueTap(clip);
    }
    fn queueTap(self: *Controller, clip: Clip) void {
        if (self.anim.clip == .purr360) self.play(.idle, 0.12, 0);
        if (resting(self.anim.clip) or self.anim.clip == .wake or self.anim.clip == .roll) self.idle(0.13);
        if (self.tap != null) {
            self.taps.push(clip);
        } else {
            self.tap = .{ .clip = clip };
            self.taps.count = 0;
        }
    }
    fn clearTaps(self: *Controller) void {
        self.tap = null;
        self.taps.count = 0;
        self.delayed.count = 0;
    }
    fn transition(self: *Controller, duration: f64) void {
        self.blend = .{ .duration = duration };
    }
    fn play(self: *Controller, clip: Clip, duration: f64, start: f64) void {
        if (spinning(self.anim.clip) or self.anim.clip == .lieDown) {
            const offset = self.latest.root.yaw;
            self.yaw = wrap(self.yaw + offset);
            self.desired_yaw = wrap(self.desired_yaw + offset);
            self.previous.root.yaw -= offset;
            self.latest.root.yaw = 0;
            self.angular_speed = 0;
        }
        self.anim = .{ .clip = clip, .t = start };
        self.transition(duration);
    }
    fn idle(self: *Controller, duration: f64) void {
        self.play(.idle, duration, 0);
        self.gait = .idle;
        self.idle_phase = 0;
    }
    fn wake(self: *Controller, fast: bool) void {
        const c = self.anim.clip;
        if (seated(c) or c == .roll or (c == .lieDown and self.anim.t < sit_at + 0.12)) {
            self.idle(0.17);
        } else if (c == .purr360) {
            self.idle(0.14);
        } else if (c == .lieDown or c == .sleep) {
            self.play(.wake, if (c == .sleep) 0.05 else 0.12, 0);
            self.anim.full = !fast;
            if (fast and !self.reduced_motion) self.wake_jump = 1;
        } else if (c == .wake and fast and self.anim.full) {
            if (self.anim.t > rise_at) self.idle(0.16) else self.anim.full = false;
        }
    }
    pub fn meow(self: *Controller, loud: f64) void {
        if (self.anim.clip == .spinFall) return;
        const level = clamp(loud, 0, 1);
        self.resetIdle(0);
        if (resting(self.anim.clip) or self.anim.clip == .wake) self.idle(0.16);
        if (self.voice) |*voice| {
            voice.target = level;
            if (voice.t > 0.72) {
                const amount = 1 - smooth(voice.t, 0.72, 0.95);
                var low: f64 = 0.05;
                var high: f64 = 0.17;
                for (0..12) |_| {
                    const mid = (low + high) / 2;
                    const value = smooth(mid, 0.03, 0.17) - 0.08 * (1 + @cos(@min(1, @abs(mid - 0.03) / 0.05) * pi));
                    if (value < amount) low = mid else high = mid;
                }
                voice.t = low;
            } else voice.t = @min(0.17, voice.t);
        } else self.voice = .{ .loud = level, .target = level };
    }
    pub fn grab(self: *Controller, height: f64, dy: f64) bool {
        if (self.anim.clip == .spinFall) return false;
        self.orbit = null;
        self.turn = null;
        self.pending_rest = null;
        self.clearTaps();
        self.slop = 0;
        if (self.anim.clip != .idle) self.idle(0.16);
        const prev = self.grip orelse Grip{};
        self.grip = .{ .height = height, .dy = dy, .amount = prev.amount, .offset = prev.offset, .elapsed = prev.elapsed };
        return true;
    }
    pub fn drop(self: *Controller) void {
        if (self.grip) |*g| g.on = false;
    }
    pub fn trigger(self: *Controller, clip: Clip) void {
        if (!enabled(clip)) return;
        if (self.grip != null and std.math.isFinite(self.grip.?.until)) self.drop();
        self.orbit = null;
        self.dash = null;
        self.turn = null;
        self.pending_rest = null;
        if (clip == .pawLeft or clip == .pawRight or clip == .pawBoth) {
            if (self.anim.clip != .spinFall) {
                self.queueTap(clip);
                self.idle_for = 0;
            }
            return;
        }
        self.clearTaps();
        self.resetIdle(24);
        switch (clip) {
            .spinFall, .purr360 => {
                self.pending_spin = clip;
                self.armed = false;
            },
            .meow => self.meow(1),
            .stretch => {
                if (self.grab(0, 0)) self.grip.?.until = self.now + 2400;
            },
            .roll => {
                self.wheel.direction = 1;
                self.wheel.rate = 1800;
                self.wheel.demo = self.now + 1600;
                self.wheel.until = self.wheel.demo;
            },
            .walk, .run => {
                self.wake(true);
                if (self.anim.clip == .spinFall) return;
                const run = clip == .run and !self.reduced_motion;
                const radius: f64 = if (run) 135 else 46;
                const speed: f64 = if (run) 340 else 105;
                const rel = pt(if (std.math.isFinite(self.width)) self.width / 2 - self.pos.x else 1, if (std.math.isFinite(self.height)) self.height / 2 / elevation - self.pos.y else 0);
                self.orbit = .{ .duration = tau * radius / speed, .radius = radius, .sign = if (rel.dot(heading(self.yaw).side()) >= 0) 1 else -1, .yaw = self.yaw, .center = self.pointer };
            },
            .lieDown, .sit, .sleep, .pounce, .groom, .groomTurn, .groomDeep, .knead => {
                if (@abs(wrap(self.restAngle() - self.yaw)) > 0.05 or self.anim.clip == .spinFall) {
                    if (self.anim.clip != .idle) self.idle(0.16);
                    self.gait = .idle;
                    self.pending_rest = clip;
                } else self.rest(clip);
            },
            .idle => self.idle(0.16),
            else => {
                self.play(clip, 0.32, 0);
                self.anim.full = true;
            },
        }
    }
    fn rest(self: *Controller, clip: Clip) void {
        self.pending_rest = null;
        self.idle_for = @floatFromInt(prefs.sit_delay);
        self.sitting = .{ .timing = self.rng.random().float(f64), .attempted = clip != .sit };
        if (clip == .pounce) self.sitting.aim = self.pounceTarget();
        self.play(clip, if (clip == .lieDown) 0.16 else 0.34, 0);
    }
    pub fn resumeAfterTyping(self: *Controller) void {
        self.idle_for = 0;
        if (seated(self.anim.clip)) self.rest(.sit);
    }
    fn pounceTarget(self: *const Controller) ?pounce.Target {
        const relative = (self.cursor orelse self.pointer).sub(self.pos.screen());
        // A disabled follower, monitor change or an unfinished dash can
        // leave the pointer much further away than one short hop.
        if (relative.len() > 73 or @abs(relative.y) > 28) return null;
        return .{ .x = relative.x, .y = relative.y };
    }
    fn seatedActivity(self: *Controller, dt: f64) void {
        const s = &self.sitting;
        s.elapsed += dt;
        const sleep_after: f64 = @floatFromInt(prefs.timeout);
        if (s.elapsed + 1e-9 >= sleep_after) return self.play(.lieDown, 0.12, sit_at);
        if (self.anim.clip != .sit) {
            if (self.anim.t >= 1 or self.reduced_motion) self.play(.sit, 0.13, 0);
            return;
        }
        if (s.attempted or self.reduced_motion) return;
        const longest = comptime @max(
            poses.duration(.pounce),
            poses.duration(.groom),
            poses.duration(.groomTurn),
            poses.duration(.groomDeep),
            poses.duration(.knead),
        );
        const latest = @min(11.0, sleep_after - longest - 0.3);
        if (s.elapsed < lerp(0.75, latest, s.timing)) return;
        s.attempted = true;
        s.aim = self.pounceTarget();
        const action = Rest.choose(self.rng.random(), enabled(.pounce) and s.aim != null);
        if (action != .sit) self.play(action, 0.15, 0);
    }
    fn edgeCost(self: *const Controller, angle: f64) f64 {
        const p = self.pointer.sub(heading(angle).scale(reach).screen());
        const vertical: f64 = if (p.y > 60 and p.y < self.height) 0 else 50;
        return 0.06 * @max(0, 20 - p.x, p.x - (self.width - 20)) + vertical;
    }
    fn restAngle(self: *const Controller) f64 {
        const a = wrap(self.yaw);
        // The authored reference range is centered at -0.925 radians. Its
        // mirrored range is used when the cursor approached from the other
        // horizontal direction.
        const center = 0.925 * self.rest_side;
        const lo = center - 0.175;
        const hi = center + 0.175;
        if (@abs(wrap(a - center)) < 0.425 and self.edgeCost(a) == 0) return a;
        var best: f64 = 0;
        var least: f64 = 1e9;
        for (0..41) |i| {
            const angle = (number(i) - 20) * pi / 20;
            const cost = @abs(wrap(angle - a)) + 3 * @abs(wrap(angle - clamp(angle, lo, hi))) + self.edgeCost(angle);
            if (cost < least) {
                best = angle;
                least = cost;
            }
        }
        return best;
    }

    // A damped heading spring follows a small predictive lead. The paw
    // hotspot trails the cursor more tightly than the body does.
    fn move(self: *Controller, dt: f64, goal: Point, velocity: Point) void {
        var delta = goal.sub(self.pos);
        var distance = @max(delta.len(), 1e-6);
        const speed = velocity.weighted();
        if (!self.retreating and self.backtrack > 7 and speed > 110 and self.hold == 0 and self.turn == null) self.retreating = true;
        if (self.retreating and (speed < 70 or self.hold > 0 or delta.dot(velocity) > 0.3 * reach * velocity.len())) self.retreating = false;
        const anticipation = smooth(speed, 150, 420);
        const lead = velocity.scale(lerp(0.045, 0.115, anticipation) * (1 - self.hold)).cap(1.6 * reach);
        const predicted = delta.add(lead);
        if (self.turn) |turn| {
            self.desired_yaw = wrap(self.desired_yaw + clamp(wrap(turn.to - self.desired_yaw), -turn.rate * dt, turn.rate * dt));
        } else if (self.retreating) {
            self.desired_yaw = velocity.angle();
        } else if (self.hold < 0.3 and predicted.len() > lerp(0.45, 0.2, anticipation) * reach) self.desired_yaw = predicted.angle();
        var angle = wrap(self.desired_yaw - self.yaw);
        if (@abs(angle) > 2.6 and self.turn_sign == 0) self.turn_sign = if (@sin(self.yaw) > 0) -1 else 1;
        if (@abs(angle) > 2.4 and self.turn_sign != 0 and sign(angle) != self.turn_sign) {
            angle += tau * self.turn_sign;
        } else self.turn_sign = if (@abs(angle) > 0.6) sign(angle) else 0;
        self.angular_speed = clamp(self.angular_speed + (441 * angle - 42 * self.angular_speed) * dt, -17, 17);
        self.yaw = wrap(self.yaw + self.angular_speed * dt);
        const f = heading(self.yaw);
        const old = self.pos;
        const speed_limit: f64 = @floatFromInt(prefs.max_speed);
        if (self.turn != null) {
            self.pos = self.pos.add(delta.sub(f.scale(reach)).cap(700 * dt));
        } else if (distance > reach) {
            const over = distance - reach;
            var left: f64 = undefined;
            if (self.dash) |*dash| {
                dash.max = @max(dash.max, over / 0.35);
                // Dash timing and queued taps use ground units along this heading.
                const peak = @min(dash.max, speed_limit * distance / delta.screen().len());
                dash.speed = @min(dash.speed + peak / 0.07 * dt, peak, over / 0.055 + 40);
                left = @max(0, over - dash.speed * dt);
                if (left < 5) self.dash = null;
            } else left = @min(over * @exp(-dt / 0.026), 34);
            self.pos = self.pos.add(delta.scale((over - left) / distance));
        } else self.dash = null;

        if (self.turn == null and self.dash == null) {
            delta = goal.sub(self.pos);
            distance = @max(delta.len(), 1e-6);
            const facing = if (distance < 0.45 * reach) 1 else smooth(delta.dot(f) / distance, -0.1, 0.7);
            const error_vec = delta.sub(f.scale(reach));
            const gap = error_vec.len();
            var max_speed = 200 * (gap / nonzero(error_vec.weighted())) * facing * (1 - 0.92 * smooth(speed, 260, 700));
            if (distance >= reach + 0.5) max_speed *= 0.4;
            if (self.retreating) max_speed *= 0.15;
            const back = smooth(self.backtrack, 4, 13) * (1 - smooth(speed, 95, 125));
            const along = velocity.dot(f);
            const correction = (1 - 0.85 * back * smooth(-along, 4, 25)) * @min(gap * ease(dt, 0.06), max_speed * dt);
            if (gap > 1e-6) self.pos = self.pos.add(error_vec.scale(correction / gap));
            if (along < -4) {
                self.backtrack = @min(60, self.backtrack - along * dt * f.weighted());
                const side = velocity.dot(f.side());
                if (@abs(side) > 0.3 * speed) {
                    if (self.backtrack < 10) self.sidestep = if (side > 0) -1 else 1;
                } else if (self.sidestep == 0) self.sidestep = if (f.x > 0) 1 else -1;
                self.pos = self.pos.add(f.side().scale(@min(5.5 * back * (-along), 430) * dt * self.sidestep));
            } else {
                self.backtrack = @max(0, self.backtrack - 40 * dt - @max(0, along) * dt);
                if (self.backtrack == 0) self.sidestep = 0;
            }
        }
        // Limit the combined step, including turns, corrections and sidesteps.
        // Measuring after projection gives the same cap in every direction.
        const movement = self.pos.sub(old);
        const pixels = movement.screen().len();
        if (pixels > speed_limit * dt) self.pos = old.add(movement.scale(speed_limit * dt / pixels));
        self.velocity = self.pos.sub(old).scale(1 / dt);
    }
    fn beginSpin(self: *Controller, clip: Clip) void {
        if (clip == .purr360 and self.anim.clip == .spinFall) return;
        self.clearTaps();
        self.turn = null;
        self.orbit = null;
        self.dash = null;
        self.play(clip, 0.1, 0);
        self.anim.center = if (self.hold > 0) self.hold_center else self.target;
        self.anim.len = if (self.gesture.len != 0) self.gesture.len else 40;
        if (clip == .purr360) self.armed = true;
        self.reacted = true;
    }
    fn advance(self: *Controller, dt: f64, moved: bool, displacement: f64, speed: f64) void {
        if (self.now - self.gesture_time > 350) {
            self.gesture = .{};
            if (self.now > self.cooldown and !spinning(self.anim.clip)) {
                self.armed = true;
                self.reacted = false;
            }
        }
        if (self.grip) |*g| {
            self.idle_for = 0;
            if (self.now > g.until) g.on = false;
        }
        if (self.pending_spin) |clip| {
            self.pending_spin = null;
            self.beginSpin(clip);
        }
        const wheel = &self.wheel;
        wheel.rate = lerp(wheel.rate, if (self.now < wheel.demo) 1800 else @abs(wheel.delta) / dt, ease(dt, 0.14));
        wheel.delta = 0;
        const scrolling = self.now < wheel.until and enabled(.roll);
        const a = &self.anim;
        if (scrolling and a.clip != .roll and a.clip != .spinFall and self.tap == null and self.delayed.count == 0 and self.grip == null) {
            self.orbit = null;
            self.turn = null;
            self.pending_rest = null;
            self.play(.roll, 0.15, 0);
            if (self.dash == null and self.speed < 20) self.turn = .{ .to = if (@sin(self.yaw) > 0) 65 * pi / 180.0 else -65 * pi / 180.0, .rate = 260 / reach };
        }
        const duration = if (self.reduced_motion and spinning(a.clip)) 1.5 else poses.duration(a.clip);
        switch (a.clip) {
            .spinFall => {
                a.t += dt / duration;
                self.idle_for = 0;
                self.idle_origin = self.pointer;
                if (a.t >= 1) {
                    self.idle(0.12);
                    self.cooldown = self.now + 1200;
                    self.armed = false;
                    if (self.pointer.ground().sub(self.pos).len() > reach + 30) self.startDash();
                }
            },
            .purr360 => {
                a.t += dt / duration;
                self.idle_for = 0;
                self.idle_origin = self.pointer;
                a.far = if (self.pointer.ground().sub(a.center).len() > @max(80, a.len * 1.2)) a.far + dt else 0;
                if (a.t >= 1 or a.far > 0.14) {
                    self.idle(if (a.far > 0.14) 0.14 else 0.1);
                    self.purr_cooldown = self.now + 1200;
                }
            },
            .wake => {
                const fast = !a.full;
                a.t += dt / (if (fast) 0.26 / rise_at else duration);
                const finished = if (fast) a.t >= rise_at else a.t >= 1;
                if (a.full and (displacement > @max(26, self.slop) or (speed > 260 and displacement > self.slop + 8))) self.wake(true);
                if (finished) {
                    self.idle(if (fast) 0.18 else 0.05);
                    self.resetIdle(0);
                }
            },
            .sit, .lieDown, .sleep, .pounce, .groom, .groomTurn, .groomDeep, .knead => {
                a.t += dt / duration;
                if (moved or !enabled(.sit)) {
                    self.wake(displacement > 26 or speed > 260);
                } else if (a.clip == .lieDown and a.t >= 1) {
                    self.play(.sleep, 0.05, 0);
                } else if (seated(a.clip)) self.seatedActivity(dt);
            },
            .roll => {
                self.idle_for = 0;
                const rate = if (scrolling) wheel.direction * lerp(1.15, 3, smooth(wheel.rate, 250, 4500)) else nonzero(sign(a.rate)) * @max(@abs(a.rate), 3.3);
                a.rate = lerp(a.rate, rate, ease(dt, 0.07));
                const before = @floor(a.t - 0.9);
                a.t += a.rate * dt;
                a.sum += @abs(a.rate) * dt;
                if (!scrolling and (self.reduced_motion or (@floor(a.t - 0.9) != before and a.sum > 0.6))) {
                    self.idle(0.26);
                    self.resetIdle(0);
                }
            },
            else => {},
        }
        if (moved and a.clip != .wake) {
            self.resetIdle(0);
            self.turn = null;
        }
        if (self.tap != null or self.dash != null or self.orbit != null) self.idle_for = @min(self.idle_for, 0.05);
    }
    fn follow(self: *Controller, dt: f64, moved: bool, cursor: Point, velocity: *Point) bool {
        var goal = cursor;
        const holding = self.grip == null and self.gesture.count >= 2 and !spinning(self.anim.clip) and self.orbit == null;
        if (holding) {
            const center = self.gesture.center.ground();
            if (self.hold < 0.02) self.hold_center = center;
            self.hold_center = self.hold_center.blend(center, ease(dt, 0.1));
            if (cursor.sub(self.hold_center).len() > self.gesture.len * 1.25 + 40) self.gesture = .{};
        }
        self.hold = lerp(self.hold, if (holding) 1 else 0, ease(dt, 0.05));
        if (self.hold < 0.003) self.hold = 0;
        if (self.hold > 0) {
            goal = goal.blend(self.hold_center, self.hold);
            velocity.* = velocity.scale(1 - self.hold);
        }
        if (self.anim.clip == .purr360) {
            goal = self.anim.center;
            velocity.* = .{};
        }
        if (self.orbit) |*orbit| {
            orbit.t += dt;
            const t = @min(1, orbit.t / orbit.duration);
            const arc = (t - @sin(tau * t) / tau * 0.35) * tau;
            const center = orbit.center.ground().add(heading(orbit.yaw).side().scale(orbit.sign * orbit.radius));
            goal = center.add(heading(orbit.yaw - orbit.sign * pi / 2 + orbit.sign * arc).scale(orbit.radius));
            velocity.* = goal.sub(self.target).scale(1 / dt);
            if (t >= 1) self.orbit = null;
        }
        if (moved or self.anim.clip != .idle) self.pending_rest = null;
        const can_move = enabled(.walk) or self.orbit != null or self.grip != null;
        if (!can_move) {
            self.dash = null;
            self.turn = null;
            if (self.pending_rest) |clip| self.rest(clip);
        }
        if (self.pending_rest) |clip| {
            if (self.turn == null and cursor.sub(self.pos).sub(heading(self.yaw).scale(reach)).len() < 6) {
                const angle = self.restAngle();
                if (@abs(wrap(angle - self.yaw)) > 0.05) self.turn = .{ .to = angle, .rate = 150 / reach } else self.rest(clip);
            }
        }
        const ready = self.anim.clip == .idle and self.grip == null and self.tap == null and self.dash == null and self.hold == 0 and self.gait == .idle and self.pending_rest == null;
        if (can_move and ready and self.turn == null and self.idle_for > 0.5) {
            const angle = self.restAngle();
            if (@abs(wrap(angle - self.yaw)) > 0.25) self.turn = .{ .to = angle, .rate = 95 / reach };
        }
        if (can_move and ready and self.turn == null and self.voice != null and self.voice.?.t < 0.5 and @cos(self.yaw) < 0.45)
            self.turn = .{ .to = self.restAngle(), .rate = 330 / reach };
        if (self.turn) |turn| {
            if (@abs(wrap(turn.to - self.yaw)) < 0.03 or self.tap != null) self.turn = null;
        }
        const a = self.anim;
        if (a.clip == .spinFall and a.t > 0.05 and a.t < 0.4) {
            self.yaw = wrap(self.yaw + wrap(initial_yaw - self.yaw) * @min(1, dt / (0.4 - a.t) / poses.duration(.spinFall)));
            self.desired_yaw = self.yaw;
        }
        if (can_move and a.clip != .spinFall and !resting(a.clip) and !(a.clip == .wake and a.full)) {
            const steps = @max(1, @ceil(dt / 0.006));
            var average = Point{};
            for (0..@as(usize, @intFromFloat(steps))) |i| {
                self.move(dt / steps, self.target.blend(goal, number(i + 1) / steps), velocity.*);
                average = average.add(self.velocity.scale(1 / steps));
            }
            self.velocity = average;
        } else {
            self.velocity = .{};
            self.angular_speed *= @exp(-dt / 0.05);
        }
        self.target = goal;
        return ready;
    }

    // Match the planted feet before changing gait to avoid jumping to a
    // different part of the stride as the speed crosses a threshold.
    fn bestPhase(self: *const Controller) f64 {
        if (!self.planted) return 0;
        const forward = heading(self.yaw);
        var best: f64 = 0;
        var least: f64 = 1e9;
        for (0..24) |i| {
            const t = number(i) / 24;
            const pose = poses.sample(self.gait, t, 0);
            var score: f64 = 0;
            inline for (legs, 0..) |name, j| {
                const leg = @field(pose, name);
                const foot = self.feet[j];
                const diff = foot.pos.sub(self.pos).dot(forward) - leg.z;
                const dy = foot.y - leg.y;
                score += diff * diff + 2 * dy * dy;
            }
            if (score < least) {
                least = score;
                best = t;
            }
        }
        return best;
    }
    fn changeGait(self: *Controller, dt: f64, speed: f64) void {
        const old = self.gait;
        if ((self.grip != null or !enabled(.run)) and self.gait == .run) self.gait = .walk;
        self.still_for = if (speed < 9) self.still_for + dt else 0;
        if (self.reduced_motion) {
            if (speed > 20) self.gait = .walk else if (self.still_for > 0.05) self.gait = .idle;
        } else if (self.gait == .run) {
            if (speed < 130) self.gait = if (speed < 20) .idle else .walk;
        } else {
            if (speed > 185 and self.grip == null and enabled(.run)) self.fast_for += dt;
            if (speed > 185 and self.grip == null and enabled(.run) and self.fast_for > 0.07 * (1 - smooth(speed, 190, 290))) {
                self.gait = .run;
            } else if (self.gait == .walk) {
                if (self.still_for > 0.05) self.gait = .idle;
            } else if (speed > 20 and self.turn == null) self.gait = .walk;
        }
        if (speed <= 185) self.fast_for = 0;
        if (self.gait != old) {
            if (self.gait == .idle) {
                self.idle_phase = 0;
                self.transition(0.17);
            } else {
                self.phase = self.bestPhase();
                self.transition(if (old == .idle) 0.13 else 0.11);
            }
        }
        if (self.gait == .idle) self.idle_phase += dt / poses.duration(.idle);
    }
    fn locomotion(self: *Controller, dt: f64, cursor: Point, ready: bool) Pose {
        const forward = heading(self.yaw);
        const along = self.velocity.dot(forward);
        const side = self.velocity.dot(forward.side());
        self.speed = lerp(self.speed, pt(along, 0.45 * side).len(), ease(dt, 0.045));
        if (self.delayed.count != 0) {
            const over = cursor.sub(self.pos).len() - reach;
            if (self.dash == null or over / @max(self.dash.?.speed, 1) < 0.07) {
                while (self.delayed.count > 0) self.queueTap(self.delayed.shift());
            }
        }
        const speed = self.speed * pt(forward.x, forward.y * 0.72).len();
        if (self.anim.clip == .idle) self.changeGait(dt, speed);
        var stretch: f64 = 1;
        self.slip = 0;
        var lift: f64 = 0;
        if (self.anim.clip == .idle and self.gait != .idle) {
            const run = self.gait == .run;
            const stride: f64 = if (run) 100 else 40;
            const effort: f64 = if (run) 2.9 else 2.4;
            const base_rate: f64 = if (run) 4.6 else 3.5;
            const f2 = forward.y * forward.y;
            stretch = clamp(self.speed / (stride * effort), 1, lerp(1.32, 1.8, f2 * f2));
            var rate = if (@abs(along) > 0.4 * self.velocity.len()) along / (stride * stretch) else 0;
            const max_rate = base_rate * 1.02;
            if (run or self.reduced_motion) self.slip = smooth(@abs(rate) / max_rate, 1, 1.25);
            if (run and self.slip > 0) {
                const excess = clamp(@abs(rate) / max_rate, 1, 4);
                const air = airAt(self.phase);
                const fast = smooth(excess, 1, 2);
                rate = sign(rate) * (if (air >= 0) lerp(max_rate, 2.7, fast) else max_rate * lerp(1, 1.45, fast));
                if (air >= 0) lift = @sin(pi * air) * 9 * smooth(excess, 1, 2.4);
            } else rate = clamp(rate, -max_rate, max_rate);
            if (run and @abs(rate) < 1.6 and rate >= -0.3) rate = 1.6;
            self.phase = fraction(self.phase + rate * dt);
        }
        self.air = lerp(self.air, lift, ease(dt, 0.03));
        if ((ready or self.reduced_motion) and self.anim.clip == .idle and self.tap == null and self.delayed.count == 0 and self.dash == null and self.orbit == null and self.turn == null and self.hold == 0 and self.gait == .idle and self.pending_rest == null and self.idle_for >= @as(f64, @floatFromInt(prefs.sit_delay)) and enabled(.sit))
            self.rest(.sit);
        const clip = self.anim.clip;
        if (self.reduced_motion) {
            // Keep the event, sound and timing, using one representative
            // pose for high-motion clips instead of spinning the whole body.
            switch (clip) {
                .roll => return poses.sample(.roll, 0.86, 0),
                .spinFall => return poses.sample(.spinFall, 0.74, 0),
                .purr360 => {
                    var p = poses.sample(.purr360, 0.5, 0);
                    p.root.yaw = 0;
                    return p;
                },
                .idle => if (self.gait == .idle or self.slip > 0) return poses.sample(.idle, 0, 0),
                else => {},
            }
        }
        if (clip == .pounce) return pounce.sample(@min(1, self.anim.t), self.yaw, self.sitting.aim);
        if (clip != .idle) {
            const looping = clip == .sit or clip == .sleep or clip == .roll or clip == .stretch;
            return poses.sample(clip, if (looping) fraction(self.anim.t) else @min(1, self.anim.t), self.yaw);
        }
        if (self.gait == .idle) return poses.sample(.idle, fraction(self.idle_phase), 0);
        var p = poses.sample(self.gait, self.phase, 0);
        if (stretch > 1) {
            const mid = if (self.gait == .run) run_mid else walk_mid;
            inline for (legs, 0..) |name, i| {
                const z = &@field(p, name).z;
                z.* = mid[i] + (z.* - mid[i]) * stretch;
            }
        }
        return p;
    }

    fn addTap(self: *Controller, p: *Pose, dt: f64) ?Clip {
        const tap = if (self.tap) |*t| t else return null;
        const rate: f64 = if (self.taps.count > 0) 1.7 else 1;
        tap.t += dt / poses.duration(tap.clip) * (if (tap.t < paw_hit) rate else rate * 1.25);
        var event: ?Clip = null;
        if (tap.t >= paw_hit and tap.hit == null) {
            tap.hit = self.target;
            event = tap.clip;
        }
        if (self.taps.count > 0 and tap.hit != null and event == null and tap.t > paw_hit + 0.08) {
            tap.* = .{ .clip = self.taps.shift(), .t = 0.1, .chained = true };
            self.transition(0.07);
        }
        if (tap.t >= 1) {
            self.tap = null;
            self.idle_for = 0;
            return null;
        }
        const target = poses.sample(tap.clip, tap.t, self.yaw);
        const base = poses.sample(tap.clip, 0, self.yaw);
        const moving: f64 = if (self.gait == .idle) 0 else 1;
        const weight = lerp(tap.moving orelse moving, moving, ease(dt, 0.05));
        tap.moving = weight;
        const amount = (if (tap.chained) 1 else smooth(tap.t, 0, 0.1)) * (1 - smooth(tap.t, 0.76, 1));
        @setEvalBranchQuota(30000);
        inline for (std.meta.fields(Pose)) |group| {
            const name = group.name;
            const eq = std.mem.eql;
            if (comptime eq(u8, name, "spinner") or eq(u8, name, "shadow")) continue;
            const active = if (comptime eq(u8, name, "legFL")) tap.affects(0) else if (comptime eq(u8, name, "legFR")) tap.affects(1) else false;
            const damp: f64 = if (comptime eq(u8, name, "fx")) 0 else if (comptime std.mem.startsWith(u8, name, "leg")) 1 else if (comptime eq(u8, name, "pelvis")) 0.55 else if (comptime eq(u8, name, "root")) 0.6 else if (comptime eq(u8, name, "chest")) 0.3 else 0.15;
            inline for (std.meta.fields(group.type)) |field| {
                if (comptime eq(u8, name, "fx") and eq(u8, field.name, "phase")) continue;
                const v = &@field(@field(p, name), field.name);
                const to = @field(@field(target, name), field.name);
                const from = @field(@field(base, name), field.name);
                if (active) v.* = lerp(v.*, to, amount) else v.* += (to - from) * (1 - damp * weight);
            }
        }
        return event;
    }
    fn addGrip(self: *Controller, p: *Pose, dt: f64, cursor: Point) void {
        const g = if (self.grip) |*grip| grip else return;
        const close = self.dash == null and cursor.sub(self.pos).len() < reach + 34;
        g.elapsed += dt;
        g.amount = lerp(g.amount, if (g.on and close and self.anim.clip == .idle) 1 else 0, ease(dt, 0.075));
        if (self.anim.clip == .spinFall or (!g.on and g.amount < 0.01)) {
            self.grip = null;
            return;
        }
        const stretch = poses.stretch(if (self.reduced_motion) 0 else fraction(g.elapsed / poses.duration(.stretch)), g.height);
        inline for (.{ "pelvis", "chest", "head", "earL", "earR", "tail", "legFL", "legFR" }, .{ 0.85, 0.9, 0.9, 1, 1, 0.9, 1, 1 }) |group, weight| {
            inline for (std.meta.fields(@TypeOf(@field(p, group)))) |field| {
                const v = &@field(@field(p, group), field.name);
                v.* = lerp(v.*, @field(@field(stretch, group), field.name), g.amount * weight);
            }
        }
        p.legBL.z -= 5 * g.amount;
        p.legBR.z -= 5 * g.amount;
    }
    fn addVoice(self: *Controller, p: *Pose, dt: f64) void {
        if (self.voice) |*voice| {
            voice.t += dt / poses.duration(.meow);
            voice.clock += dt;
            voice.loud = lerp(voice.loud, voice.target, ease(dt, 0.05));
            self.idle_for = @min(self.idle_for, 0.1);
            if (voice.t >= 1 or self.anim.clip == .spinFall) {
                self.voice = null;
            } else poses.meow(p, voice.t, voice.loud, if (self.reduced_motion) 0 else voice.clock);
        }
    }

    // Decay the difference between the old animation and the new target.
    // Preserve incoming velocity and angular wrap. Tail motion settles later.
    fn smoothPose(self: *Controller, p: *Pose, dt: f64) void {
        @setEvalBranchQuota(50000);
        if (self.blend) |*blend| {
            const fresh = blend.t == 0;
            blend.t += dt;
            const weights = Transition.weights(blend.duration, blend.t);
            const tail_weights = Transition.weights(blend.duration * 1.6, blend.t);
            const eq = std.mem.eql;
            inline for (std.meta.fields(Pose)) |group| {
                const g = group.name;
                if (comptime eq(u8, g, "spinner")) continue;
                const w = if (comptime eq(u8, g, "tail")) tail_weights else weights;
                inline for (std.meta.fields(group.type)) |field| {
                    const f = field.name;
                    if (comptime (eq(u8, g, "eyes") or eq(u8, g, "fx")) and eq(u8, f, "phase")) continue;
                    const v = &@field(@field(p, g), f);
                    const offset = &@field(@field(blend.offset, g), f);
                    const velocity = &@field(@field(blend.velocity, g), f);
                    if (fresh) {
                        const cur = @field(@field(self.latest, g), f);
                        var delta = cur - v.*;
                        var speed = cur - @field(@field(self.previous, g), f);
                        if (comptime poses.angular(g, f)) {
                            delta = wrap(delta);
                            speed = wrap(speed);
                        }
                        speed /= self.prev_dt;
                        const cap = 3 * @abs(delta) / blend.duration;
                        offset.* = delta;
                        velocity.* = sign(speed) * @min(@abs(speed), if (speed * delta > 0) cap * 0.5 else cap);
                    }
                    v.* += offset.* * w[0] + velocity.* * w[1];
                }
            }
            inline for (.{ "zzz", "hearts", "stars", "impactL", "impactR", "purr", "meow", "loud", "wash", "knead" }) |f| @field(p.fx, f) = clamp(@field(p.fx, f), 0, 1);
            p.mouth.lick = clamp(p.mouth.lick, 0, 1);
            p.legFL.press = clamp(p.legFL.press, 0, 1);
            p.legFR.press = clamp(p.legFR.press, 0, 1);
            inline for (.{ "open", "happy", "dizzy" }) |f| @field(p.eyes, f) = clamp(@field(p.eyes, f), 0, 1);
            inline for (legs) |name| {
                const leg = &@field(p, name);
                leg.curl = clamp(leg.curl, 0, 1);
                if (p.root.roll == 0) leg.y = @max(0, leg.y);
            }
            if (blend.t >= blend.duration * 1.6) self.blend = null;
        }
        self.previous = self.latest;
        self.latest = p.*;
        self.prev_dt = dt;
        const clip = self.anim.clip;
        self.effect_phase = if (clip == .sleep or spinning(clip)) p.fx.phase else fraction(self.effect_phase + dt * 0.35);
        p.fx.phase = self.effect_phase;
        if (clip == .spinFall) self.eye_phase = p.eyes.phase else p.eyes.phase = self.eye_phase;
    }

    fn addInertia(self: *Controller, p: *Pose, dt: f64, velocity: Point, cursor: Point) void {
        const idle_pose = self.anim.clip == .idle and !self.reduced_motion;
        const gaze = &self.gaze;
        gaze.weight = lerp(gaze.weight, if (idle_pose) 1 else if (self.anim.clip == .sit) 0.25 else 0, ease(dt, 0.09));
        const spring = &self.spring;
        const step = dt / 4;
        for (0..4) |_| {
            spring.velocity = spring.velocity.blend(self.velocity, ease(step, 0.03));
            const force = spring.velocity.sub(spring.lagged).scale(300).sub(spring.accel.scale(17));
            spring.accel = spring.accel.add(force.scale(step));
            spring.lagged = spring.lagged.add(spring.accel.scale(step));
            spring.tail_rate += ((clamp(self.angular_speed, -9, 9) * 0.075 - spring.tail) * 210 - spring.tail_rate * 13) * step;
            spring.tail += spring.tail_rate * step;
        }
        if (self.reduced_motion) return;
        const forward = heading(self.yaw);
        const lag = spring.lagged.sub(spring.velocity);
        const along = limit(lag.dot(forward) * 0.02, 6) * gaze.weight;
        const side = limit(lag.dot(forward.side()) * 0.016, 4) * gaze.weight;
        p.pelvis.z += along * 0.4;
        p.chest.z += along * 0.8;
        p.head.z += along * 1.35;
        p.head.y -= @abs(along) * 0.3;
        p.chest.y -= @abs(along) * 0.15;
        p.head.pitch += along * 0.022;
        p.pelvis.x += side * 0.3;
        p.chest.x += side * 0.6;
        p.head.x += side * 1.1;
        p.head.roll -= side * 0.02;
        p.earL.pitch += @max(0, -along) * 0.02;
        p.earR.pitch += @max(0, -along) * 0.02;
        const swish = limit(spring.tail, 0.75) * gaze.weight;
        p.tail.side -= swish * 0.6;
        p.tail.curlSide -= swish * 1.5;
        p.tail.curlUp += limit(along * 0.05, 0.3);

        const look = cursor.add(velocity.scale(0.12)).sub(self.pos);
        const distance = look.len();
        var yaw: f64 = 0;
        var eye = Point{};
        if (idle_pose and distance > 0.5 * reach) {
            const angle = wrap(look.angle() - self.yaw);
            yaw = clamp(angle, -0.85, 0.85);
            if (@abs(angle) > 2.6) yaw *= 0.3;
            eye.x = clamp(angle * 1.4, -1, 1);
            eye.y = -clamp((reach - distance) / reach, 0, 0.6);
            if (self.tap != null) eye.y -= 0.35;
        }
        const mix = ease(dt, 0.055);
        gaze.yaw = lerp(gaze.yaw, yaw * 0.8, mix);
        gaze.x = lerp(gaze.x, eye.x, mix);
        gaze.y = lerp(gaze.y, eye.y, mix);
        p.head.yaw += gaze.yaw * gaze.weight;
        p.head.roll -= gaze.yaw * 0.12 * gaze.weight;
        p.eyes.lookX = clamp(p.eyes.lookX + gaze.x * gaze.weight, -1, 1);
        p.eyes.lookY = clamp(p.eyes.lookY + gaze.y * gaze.weight, -1, 1);
    }

    // A planted paw stays fixed in the world until its stride becomes too
    // long. Prefer moving one paw from each pair, largest displacement first.
    fn plantFeet(self: *Controller, p: *Pose, dt: f64, lift: f64) void {
        const forward = heading(self.yaw + p.root.yaw);
        const center = self.pos.add(pt(p.root.x, p.root.z));
        const free = lift > 1.2 or (self.anim.clip != .idle and self.anim.clip != .sit);
        const speed = self.velocity.weighted() + @abs(self.angular_speed) * 20;
        const duration = clamp(0.17 - speed * 0.0002, 0.09, 0.17);
        const gripping = self.grip != null and self.grip.?.amount > 0.02;
        var moving: usize = 0;
        for (self.feet) |f| if (f.step != null) {
            moving += 1;
        };
        const Candidate = struct { distance: f64, index: usize };
        var candidates: [4]Candidate = undefined;
        var count: usize = 0;
        inline for (legs, 0..) |name, i| {
            const leg = @field(p, name);
            const base = center.add(forward.side().scale(leg.x)).add(forward.scale(leg.z));
            const foot = &self.feet[i];
            if (!self.planted) foot.pos = base;
            foot.base = base;
            foot.curl = leg.curl;
            const active = if (self.tap) |tap| tap.affects(i) else gripping and i < 2;
            if (free or leg.y > 0.9 or active) {
                foot.step = null;
                foot.down = false;
                const lag: f64 = if (active) 0.03 else if (free) 0.05 else 0.04;
                const decay = @exp(-dt / lag);
                foot.offset = foot.offset.scale(decay);
                foot.height *= decay;
            } else if (foot.step) |*step| {
                step.u = @min(1, step.u + dt / step.duration);
                const t = step.u;
                const predicted = base.add(pt(clamp(self.velocity.x * step.duration * 0.6, -14, 14), clamp(self.velocity.y * step.duration * 0.6, -14, 14)));
                step.target = if (step.target) |dest| dest.blend(predicted, 1 - smooth(t, 0.35, 0.7)) else predicted;
                foot.offset = step.start.blend(step.target.?, smooth(t, 0, 1)).sub(base);
                foot.height = step.height * @sin(pi * t);
                foot.curl = @max(foot.curl, 0.5 * @sin(pi * t));
                if (t >= 1) {
                    foot.step = null;
                    foot.down = true;
                    foot.height = 0;
                }
            } else {
                if (foot.down) foot.offset = foot.pos.sub(base) else foot.down = true;
                foot.height *= @exp(-dt / 0.03);
                if (self.slip > 0 and self.gait != .idle) foot.offset = foot.offset.scale(@exp(-dt / 0.05 * self.slip));
                const distance = foot.offset.weighted();
                var insert = count;
                while (insert > 0 and candidates[insert - 1].distance < distance) : (insert -= 1) candidates[insert] = candidates[insert - 1];
                candidates[insert] = .{ .distance = distance, .index = i };
                count += 1;
            }
        }
        self.planted = true;
        const threshold: f64 = if (self.speed < 14 and @abs(self.angular_speed) < 0.6 and self.gait == .idle) 2.2 else 9;
        const max_step: f64 = if (self.gait == .run) 17 * 1.4 else 17;
        for (candidates[0..count]) |candidate| {
            const d = candidate.distance;
            const foot = &self.feet[candidate.index];
            if (d > max_step or (d > threshold and moving < 2 and self.feet[candidate.index ^ 1].step == null)) {
                foot.step = .{ .duration = if (d > max_step) duration * 0.75 else duration, .start = foot.pos, .height = clamp(3 + d * 0.35, 3, 9) };
                moving += 1;
            }
        }
        const facing = heading(self.yaw);
        inline for (legs, 0..) |name, i| {
            const leg = &@field(p, name);
            const foot = &self.feet[i];
            var pos = foot.base.add(foot.offset);
            if (i < 2 and self.tap == null and gripping) {
                const g = &self.grip.?;
                const origin = self.pos.add(facing.scale(reach));
                const diff = self.target.sub(origin).cap(26);
                g.pos = origin.add(diff);
                pos = pos.add(diff.scale(g.amount));
                p.chest.x += diff.dot(facing.side()) * 0.15 * g.amount;
                p.chest.z += diff.dot(facing) * 0.15 * g.amount;
            } else if (self.tap) |tap| {
                if (tap.affects(i)) {
                    const hit = @field(poses.sample(tap.clip, paw_hit, self.yaw), name);
                    const x = if (tap.clip == .pawBoth) 0 else hit.x;
                    const amount = smooth(tap.t, 0.12, paw_hit) * (1 - smooth(tap.t, 0.56, 0.86));
                    const origin = self.pos.add(facing.side().scale(x)).add(facing.scale(hit.z + 1.8));
                    const diff = (tap.hit orelse self.target).sub(origin).cap(26).scale(amount);
                    const share: f64 = if (tap.clip == .pawBoth) 0.125 else 0.25;
                    pos = pos.add(diff);
                    p.chest.x += diff.dot(facing.side()) * share;
                    p.chest.z += diff.dot(facing) * share;
                }
            }
            foot.pos = pos;
            foot.y = leg.y + foot.height;
            const rel = pos.sub(center);
            leg.x = rel.dot(forward.side());
            leg.z = rel.dot(forward);
            leg.y = foot.y;
            leg.curl = foot.curl;
        }
    }
    fn displayState(self: *const Controller) Clip {
        if (self.anim.clip == .spinFall) return .spinFall;
        if (self.tap) |tap| return tap.clip;
        if (self.grip != null and self.grip.?.on) return .stretch;
        if (self.voice != null) return .meow;
        if (self.anim.clip != .idle) return self.anim.clip;
        return if (self.turn != null) .walk else self.gait;
    }
    pub fn update(self: *Controller, elapsed: f64, now: f64) Pet {
        self.now = now;
        if (elapsed < 1e-4 and self.last != null) {
            var previous = self.last.?;
            previous.hit = null;
            return previous;
        }
        const dt = clamp(elapsed, 1e-4, 0.05);
        const input = self.pointerVelocity();
        const displacement = self.pointer.sub(self.idle_origin).len();
        self.idle_for += dt;
        const threshold: f64 = switch (self.anim.clip) {
            .sleep, .lieDown => 5,
            .sit, .pounce, .groom, .groomTurn, .groomDeep, .knead => 3.5,
            else => 2.5,
        };
        const moved = displacement > @max(self.slop, threshold);
        self.advance(dt, moved, displacement, input.len());
        var cursor = self.pointer;
        if (self.grip) |*g| {
            g.offset = lerp(g.offset, if (g.on) g.dy else 0, ease(dt, 0.06));
            cursor.y += g.offset;
        }
        cursor = cursor.ground();
        var velocity = input.ground();
        const ready = self.follow(dt, moved, cursor, &velocity);
        var p = self.locomotion(dt, cursor, ready);
        const hit = self.addTap(&p, dt);
        self.addGrip(&p, dt, cursor);
        self.addVoice(&p, dt);
        self.smoothPose(&p, dt);
        self.addInertia(&p, dt, velocity, cursor);
        self.wake_jump = @max(0, self.wake_jump - dt / 0.3);
        var lift = self.air + 11 * @sin(pi * self.wake_jump);
        if (self.anim.clip == .idle) lift += 4.5 * smooth(@abs(self.angular_speed), 9, 15);
        if (self.reduced_motion) lift = 0;
        if (lift > 0) {
            p.root.y += lift;
            p.shadow.scale *= 1 - 0.012 * lift;
            p.shadow.alpha *= 1 - 0.015 * lift;
        }
        self.plantFeet(&p, dt, lift);
        p.root.yaw += self.yaw;
        self.last = .{
            .pose = p,
            .x = self.pos.x,
            .y = self.pos.y * elevation,
            .state = self.displayState(),
            .hotspot = self.pointer,
            .grip = if (self.grip != null and self.grip.?.amount > 0.02) self.grip.?.pos.screen() else null,
            .hit = hit,
        };
        return self.last.?;
    }
};

fn checkTravel(c: *Controller, dt: f64, now: f64) !f64 {
    const before = c.pos.screen();
    const pet = c.update(dt, now);
    const pixels = pt(pet.x, pet.y).sub(before).len();
    const speed_limit: f64 = @floatFromInt(prefs.max_speed);
    try std.testing.expect(pixels <= speed_limit * dt + 1e-8);
    return pixels;
}

test "rest angle keeps both clear sides available" {
    var c = Controller.init(960, 400);
    c.setBounds(1920, 1080);
    c.pointerMove(960, 400, 0);
    c.setRestSide(1);
    c.yaw = 0.9;
    try std.testing.expectApproxEqAbs(@as(f64, 0.9), c.restAngle(), @as(f64, pi) / 20);
    c.setRestSide(-1);
    c.yaw = -0.9;
    try std.testing.expectApproxEqAbs(@as(f64, -0.9), c.restAngle(), @as(f64, pi) / 20);
}

test "long jumps reach the selected speed in screen pixels in every direction" {
    const old = prefs.max_speed;
    defer prefs.max_speed = old;
    for ([_]i32{ prefs.min_speed, prefs.default_speed, prefs.max_speed_limit }) |speed| {
        prefs.max_speed = speed;
        for ([_]Point{ pt(7500, 400), pt(400, 4000), pt(7500, 4000) }) |goal| {
            for ([_]usize{ 30, 60, 144 }) |fps| {
                var c = Controller.init(400, 400);
                c.pointerMove(goal.x, goal.y, 0);
                var pixels: f64 = 0;
                for (0..fps) |i| pixels += try checkTravel(&c, 1 / number(fps), 1000 * number(i + 1) / number(fps));
                // The dash accelerates for 70 ms, then cruises at the cap.
                try std.testing.expect(pixels > 0.95 * @as(f64, @floatFromInt(speed)));
            }
        }
    }
}

test "lowering speed mid-dash slows the very next step and defers paw contact until arrival" {
    const old = prefs.max_speed;
    defer prefs.max_speed = old;
    prefs.max_speed = prefs.max_speed_limit;
    var c = Controller.init(100, 300);
    c.press(.pawLeft, 730, 300, 0);
    for (1..11) |i| _ = try checkTravel(&c, 0.02, number(i) * 20);
    try std.testing.expect(c.dash != null);
    prefs.max_speed = prefs.min_speed;
    var hits: usize = 0;
    for (11..311) |i| {
        _ = try checkTravel(&c, 0.02, number(i) * 20);
        if (c.last.?.hit) |clip| {
            try std.testing.expectEqual(Clip.pawLeft, clip);
            try std.testing.expect(c.pointer.ground().sub(c.pos).len() <= reach + 1);
            hits += 1;
        }
    }
    try std.testing.expectEqual(1, hits);
    try std.testing.expect(c.dash == null);
}

test "ordinary following, reversals and turns respect the limit without a dash" {
    const old = prefs.max_speed;
    defer prefs.max_speed = old;
    prefs.max_speed = prefs.min_speed;
    var c = Controller.init(900, 500);
    c.pointerMove(900, 500, 0);
    for (1..91) |i| {
        const now = number(i) * 16;
        c.pointerMove(if (i < 30) 1850 else 400, if (i < 60) 700 else 100, now);
        try std.testing.expect(c.dash == null);
        _ = try checkTravel(&c, 0.016, now);
    }
    c.trigger(.walk);
    for (1..161) |i| _ = try checkTravel(&c, 0.02, 1440 + number(i) * 20);
}

// The original JavaScript fixtures predate the speed slider. Keep their
// frame-by-frame pose comparisons independent of the new travel limit.
const reference_speed = std.math.maxInt(i32);

test "reference trajectory with turns, queued hits, roll, grip, spin and rest" {
    defer prefs.reset();
    prefs.max_speed = reference_speed;
    // This recorded path resumes running from a quiet sit.
    prefs.pounce_chance = 0;
    prefs.groom_chance = 0;
    prefs.knead_chance = 0;
    // Fixed 20 ms input script measured with the original web controller.
    const Fixture = struct { frame: usize, state: Clip, x: f64, y: f64, yaw: f64, head_y: f64, paw_z: f64 };
    const expected = [_]Fixture{
        .{ .frame = 0, .state = .walk, .x = 449.65285194, .y = 331.47379560, .yaw = -0.82866551, .head_y = 52.46043587, .paw_z = 16.65243222 },
        .{ .frame = 15, .state = .walk, .x = 482.94545327, .y = 332.57442581, .yaw = 2.46459295, .head_y = 52.31269339, .paw_z = 5.73739018 },
        .{ .frame = 27, .state = .run, .x = 572.55819974, .y = 322.38393713, .yaw = 1.72390110, .head_y = 53.54373888, .paw_z = 45.55878547 },
        .{ .frame = 48, .state = .pawLeft, .x = 691.63342393, .y = 408.91837077, .yaw = 0.18047949, .head_y = 34.43647257, .paw_z = 60.37305539 },
        .{ .frame = 56, .state = .pawRight, .x = 709.09415990, .y = 464.84299331, .yaw = 0.11860099, .head_y = 36.24576341, .paw_z = -9.98349335 },
        .{ .frame = 65, .state = .pawBoth, .x = 405.64578079, .y = 500.63639398, .yaw = -1.15363925, .head_y = 31.38162255, .paw_z = 39.48468242 },
        .{ .frame = 147, .state = .idle, .x = 417.09359453, .y = 495.07767963, .yaw = -1.11287937, .head_y = 21.12858390, .paw_z = 6.04449246 },
        .{ .frame = 398, .state = .sit, .x = 417.09358534, .y = 495.07766956, .yaw = -1.11288033, .head_y = 54.36830035, .paw_z = 17.00000000 },
        .{ .frame = 501, .state = .run, .x = 481.04918217, .y = 431.67819248, .yaw = 2.03995095, .head_y = 46.41044032, .paw_z = 22.94565206 },
        .{ .frame = 568, .state = .stretch, .x = 779.54962633, .y = 428.64125872, .yaw = -0.56855648, .head_y = 55.23804603, .paw_z = 39.44389359 },
        .{ .frame = 605, .state = .purr360, .x = 787.96535795, .y = 417.70648593, .yaw = -0.82820813, .head_y = 52.09935979, .paw_z = 14.50155213 },
        .{ .frame = 735, .state = .idle, .x = 788.43910792, .y = 417.51220497, .yaw = -0.82995204, .head_y = 53.08939629, .paw_z = 17.00000000 },
        .{ .frame = 745, .state = .spinFall, .x = 788.48774454, .y = 417.45384305, .yaw = -0.83260163, .head_y = 52.98881994, .paw_z = 17.08263941 },
        .{ .frame = 925, .state = .idle, .x = 788.12841470, .y = 417.31142184, .yaw = -0.78912591, .head_y = 53.08985149, .paw_z = 17.00000000 },
        .{ .frame = 978, .state = .walk, .x = 765.00007596, .y = 436.30609462, .yaw = -0.26809270, .head_y = 52.44853680, .paw_z = 29.83864076 },
    };
    var checked: usize = 0;
    prefs.timeout = 7;
    var c = Controller.init(418, 344);
    c.setBounds(1920, 1080);
    for (0..980) |i| {
        const f = number(i);
        const x: f64 = switch (i) {
            0...7 => 452,
            8...31 => 452 + (f - 8) * 9,
            32...57 => 668 + (f - 32) * 2,
            58...61 => 720 - (f - 58) * 90,
            62...89 => 360 + (f - 62) * 0.7,
            90...489 => 379.6,
            490...549 => 393.6 + @min(28, f - 490) * 13,
            else => 757.6,
        };
        const y: f64 = if (i < 32) 320 else if (i < 58) 320 + 7 * (f - 32) else if (i < 490) 502 else 428;
        const now = 20 * (f + 1);
        c.pointerMove(x, y, now);
        switch (i) {
            40 => c.press(.pawLeft, x, y, now),
            51 => c.press(.pawRight, x, y, now),
            54 => c.press(.pawBoth, x, y, now),
            120, 125 => c.scroll(-120, now),
            535 => c.meow(1),
            560 => try std.testing.expect(c.grab(22, 15)),
            590 => c.drop(),
            605 => c.trigger(.purr360),
            745 => c.trigger(.spinFall),
            938 => c.trigger(.walk),
            else => {},
        }
        const p = c.update(0.02, now);
        const expected_hit: ?Clip = switch (i) {
            48 => .pawLeft,
            56 => .pawRight,
            65 => .pawBoth,
            else => null,
        };
        try std.testing.expectEqual(expected_hit, p.hit);
        if (i == 568) try std.testing.expectApproxEqAbs(442.2531939745, p.grip.?.y, 1e-5);
        if (checked >= expected.len or i != expected[checked].frame) continue;
        const e = expected[checked];
        try std.testing.expectEqual(e.state, p.state);
        try std.testing.expectApproxEqAbs(e.x, p.x, 1e-5);
        try std.testing.expectApproxEqAbs(e.y, p.y, 1e-5);
        try std.testing.expectApproxEqAbs(e.yaw, p.pose.root.yaw, 1e-4);
        try std.testing.expectApproxEqAbs(e.head_y, p.pose.head.y, 0.01);
        try std.testing.expectApproxEqAbs(e.paw_z, p.pose.legFL.z, 0.01);
        checked += 1;
    }
    try std.testing.expectEqual(expected.len, checked);
}

test "gentle strokes purr, fast strokes tumble, settings gate both" {
    const old = prefs.actions;
    defer prefs.actions = old;
    for ([_]bool{ true, false }) |on| {
        prefs.actions[6] = on;
        prefs.actions[7] = on;
        for ([_]bool{ true, false }) |gentle| {
            var c = Controller.init(418, 344);
            const count: usize = if (gentle) 5 else 6;
            const period: f64 = if (gentle) 180 else 60;
            const distance: f64 = if (gentle) 44 else 136;
            for (0..count) |i| {
                const now = number(i + 1) * period;
                c.pointerMove(418 + number(i % 2) * distance, 344, now);
                _ = c.update(0.02, now);
            }
            if (on) {
                const expected: Clip = if (gentle) .purr360 else .spinFall;
                try std.testing.expectEqual(expected, c.last.?.state);
            } else try std.testing.expect(!spinning(c.last.?.state));
        }
    }
}

test "sleep countdown starts at sitting and preserves slow and fast wake timing" {
    defer prefs.reset();
    prefs.pounce_chance = 0;
    prefs.groom_chance = 0;
    prefs.knead_chance = 0;
    prefs.max_speed = reference_speed;
    prefs.timeout = 7;
    for ([_]bool{ true, false }) |fast| {
        var c = Controller.init(418, 344);
        c.setBounds(1920, 1080);
        for (0..880) |i| {
            const now = number(i + 1) * 20;
            const x: f64 = if (i <= 720) 418 else if (fast) 618 else 425;
            c.pointerMove(x, 344, now);
            const pet = c.update(0.02, now);
            const expected: Clip = switch (i) {
                0...249 => .idle,
                250...599 => .sit,
                600...675 => .lieDown,
                676...720 => .sleep,
                721...734 => .wake,
                735...759 => if (fast) .idle else .wake,
                760...807 => if (fast) .walk else .wake,
                808...861 => if (fast) .idle else .wake,
                862...871 => if (fast) .idle else .walk,
                else => .idle,
            };
            try std.testing.expectEqual(expected, pet.state);
        }
    }
}

test "one chance per sit and a fixed sleep deadline across different frame rates" {
    defer prefs.reset();
    prefs.sit_delay = 2;
    prefs.timeout = 5;
    const Scenario = enum { pounce, wash, quiet, reduced, knead };
    for ([_]usize{ 30, 60, 144 }) |fps| {
        const dt = 1 / number(fps);
        for (std.enums.values(Scenario)) |mode| {
            prefs.pounce_chance = if (mode == .pounce or mode == .reduced) 100 else 0;
            prefs.groom_chance = if (mode == .wash or mode == .reduced) 100 else 0;
            prefs.knead_chance = if (mode == .quiet) 0 else 100;
            var c = Controller.init(418, 344);
            c.setReducedMotion(mode == .reduced);
            var first_sit: ?f64 = null;
            var activity: ?Clip = null;
            var finished = false;
            var sleeping = false;
            for (0..9 * fps) |i| {
                const time = number(i + 1) * dt;
                const pet = c.update(dt, time * 1000);
                if (pet.state == .sit) {
                    if (first_sit == null) first_sit = time;
                    if (activity != null) finished = true;
                } else if (seated(pet.state)) {
                    try std.testing.expect(first_sit != null and !finished);
                    try std.testing.expect(pet.hit == null);
                    if (activity) |previous| try std.testing.expectEqual(previous, pet.state);
                    activity = pet.state;
                } else if (pet.state == .lieDown and !sleeping) {
                    try std.testing.expectApproxEqAbs(2.0, first_sit.?, dt + 1e-7);
                    try std.testing.expectApproxEqAbs(5.0, time - first_sit.?, dt + 1e-7);
                    sleeping = true;
                }
            }
            try std.testing.expect(sleeping and c.last.?.state == .sleep);
            switch (mode) {
                .pounce => try std.testing.expect(finished and activity == .pounce),
                .wash => try std.testing.expect(finished and (activity == .groom or activity == .groomTurn or activity == .groomDeep)),
                .knead => try std.testing.expect(finished and activity == .knead),
                .quiet, .reduced => try std.testing.expect(activity == null),
            }
        }
    }
}

test "mouse movement interrupts each seated action and resets both timers" {
    defer prefs.reset();
    prefs.sit_delay = 1;
    prefs.timeout = 5;
    for ([_]Clip{ .pounce, .groom, .groomTurn, .groomDeep, .knead }) |clip| {
        var c = Controller.init(600, 400);
        c.rest(clip);
        for (0..52) |i| _ = c.update(0.02, number(i) * 20);
        try std.testing.expectEqual(clip, c.last.?.state);
        c.pointerMove(614, 400, 1040);
        const pet = c.update(0.02, 1040);
        try std.testing.expect(!resting(pet.state) and c.idle_for == 0);
        for (53..142) |i| _ = c.update(0.02, number(i) * 20);
        try std.testing.expect(seated(c.anim.clip) and c.sitting.elapsed < 1);
    }
}

test "full turns are rare among washes and all washes respect the grooming setting" {
    defer prefs.reset();
    prefs.pounce_chance = 0;
    prefs.groom_chance = 100;
    var rng = std.Random.DefaultPrng.init(124);
    var deep: usize = 0;
    var paw: usize = 0;
    var side: usize = 0;
    for (0..10000) |_| switch (Rest.choose(rng.random(), true)) {
        .groom => paw += 1,
        .groomTurn => side += 1,
        .groomDeep => deep += 1,
        else => return error.UnexpectedActivity,
    };
    try std.testing.expect(deep > 50 and deep < 150);
    try std.testing.expect(paw > 4500 and side > 4500);
    prefs.groom_chance = 0;
    prefs.knead_chance = 0;
    for (0..1000) |_| try std.testing.expectEqual(Clip.sit, Rest.choose(rng.random(), true));
}

test "even the latest full wash fits into a five-second seated interval" {
    defer prefs.reset();
    prefs.timeout = 5;
    prefs.groom_chance = 100;
    prefs.pounce_chance = 0;
    var c = Controller.init(418, 344);
    c.rest(.sit);
    c.sitting.timing = 1;
    // Find a full wash using the same generator as the desktop.
    for (0..4096) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        if (Rest.choose(prng.random(), true) == .groomDeep) {
            c.rng = .init(seed);
            break;
        }
    } else return error.MissingFullWash;
    var frames: usize = 0;
    for (1..251) |i| {
        const pet = c.update(0.02, number(i) * 20);
        if (pet.state == .groomDeep) frames += 1;
        if (i == 249) try std.testing.expectEqual(Clip.sit, pet.state);
        if (i == 250) try std.testing.expectEqual(Clip.lieDown, pet.state);
    }
    try std.testing.expectApproxEqAbs(poses.duration(.groomDeep), number(frames) * 0.02, 0.021);
}

test "reduced motion retains event timing, freezes spins and skips running" {
    const old_speed = prefs.max_speed;
    defer prefs.max_speed = old_speed;
    prefs.max_speed = reference_speed;
    var c = Controller.init(418, 344);
    c.setBounds(1920, 1080);
    for (0..345) |i| {
        const now = number(i + 1) * 20;
        const x = 418 + number(@min(20, i -| 95)) * 28;
        c.pointerMove(x, 344, now);
        switch (i) {
            5 => c.setReducedMotion(true),
            10 => c.trigger(.spinFall),
            130 => c.trigger(.purr360),
            226 => c.scroll(-120, now),
            270 => c.meow(0.4),
            330 => c.setReducedMotion(false),
            else => {},
        }
        const p = c.update(0.02, now);
        const expected: Clip = switch (i) {
            10...84 => .spinFall,
            85...129, 234...241, 259...269 => .walk,
            130...204 => .purr360,
            226...233 => .roll,
            270...323 => .meow,
            else => .idle,
        };
        try std.testing.expectEqual(expected, p.state);
        switch (i) {
            20, 72 => {
                try std.testing.expectApproxEqAbs(2.61799387799, p.pose.root.roll, 1e-5);
                try std.testing.expectApproxEqAbs(19.442074125, p.pose.legFL.z, 1e-5);
            },
            105 => try std.testing.expectApproxEqAbs(53.086585324, p.pose.head.y, 1e-5),
            160, 200 => try std.testing.expectApproxEqAbs(57.006800291, p.pose.head.y, 1e-5),
            232 => try std.testing.expectApproxEqAbs(21.085817751, p.pose.head.y, 1e-4),
            280 => try std.testing.expectApproxEqAbs(55.381255299, p.pose.head.y, 0.01),
            343 => try std.testing.expectApproxEqAbs(53.655985161, p.pose.head.y, 0.01),
            else => {},
        }
    }
}

test "disabled following stays planted and can resume" {
    const old = prefs.actions;
    defer prefs.actions = old;
    prefs.actions[0] = false;
    prefs.actions[2] = false;
    var c = Controller.init(418, 344);
    const start = c.pos;
    c.press(.pawLeft, 700, 500, 0);
    for (0..125) |i| {
        const now = number(i + 1) * 20;
        c.pointerMove(700, 500, now);
        const p = c.update(0.02, now);
        try std.testing.expectEqual(Clip.idle, p.state);
        try std.testing.expectEqual(start, c.pos);
    }
    prefs.actions[0] = true;
    try std.testing.expect(c.update(0.02, 2520).x > start.x);
}

test "a paw contact is emitted once at 40 percent" {
    var c = Controller.init(418, 344);
    c.press(.pawLeft, 418, 344, 0);
    for (1..11) |i| {
        const p = c.update(poses.duration(.pawLeft) * 0.1, number(i) * 42);
        try std.testing.expectEqual(@as(?Clip, if (i == 4) .pawLeft else null), p.hit);
        if (i == 4) try std.testing.expectApproxEqAbs(1.0, p.pose.fx.impactL, 1e-6);
    }
}
