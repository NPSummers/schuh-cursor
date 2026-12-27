//! Shared 44.1 kHz mono sound engine. Only the UI thread reads preferences.
//! The device callback owns the voices, never allocates, and never takes a lock.
const std = @import("std");
const builtin = @import("builtin");
const prefs = @import("preferences.zig");

const hz = 44100;
const skip = 1105; // Decoder/encoder delay in the original untagged clips.
const attack_frames = hz / 2000; // Half a millisecond to soften abrupt starts.
const loop_start = skip + hz / 10;
const Effect = enum(u3) { meow, paw, yarn, purr, roll, fall, sleep, typing };
const Pulse = enum(u3) { quiet, loud, pat, pats, rub, drop, fall, key };
const State = enum(u8) { idle, stretch, spinFall, purr360, roll, sleep };
const Settings = packed struct(u32) {
    volume: u8 = 100,
    enabled: u8 = 255,
    state: State = .idle,
    pending: u8 = 0,

    fn active(self: Settings, effect: Effect) bool {
        return self.volume > 0 and self.enabled & (@as(u8, 1) << @intFromEnum(effect)) != 0;
    }

    fn loopEnabled(self: Settings) bool {
        return switch (self.state) {
            .sleep => self.active(.sleep),
            .purr360 => self.active(.purr),
            .roll => self.active(.roll),
            else => false,
        };
    }
};

// The smallest retrigger interval is 20 ms, longer than a device period.
// Duplicate pulses within the same period can therefore be coalesced.
var control = std.atomic.Value(u32).init(@bitCast(Settings{}));
var current: State = .idle;
var mixer: Mixer = .{};

fn publish(pulse: ?Pulse) void {
    var settings: Settings = .{
        .volume = if (prefs.muted) 0 else @intCast(std.math.clamp(prefs.volume, 0, 100)),
        .enabled = 0,
        .state = current,
    };
    for (prefs.sounds, 0..) |on, i| {
        if (on) settings.enabled |= @as(u8, 1) << @intCast(i);
    }
    var prev = control.load(.monotonic);
    while (true) {
        const old: Settings = @bitCast(prev);
        settings.pending = if (settings.volume == 0 or settings.enabled == 0) 0 else old.pending;
        if (pulse) |p| {
            if (settings.active(shots[@intFromEnum(p)].effect)) settings.pending |= @as(u8, 1) << @intFromEnum(p);
        }
        if (builtin.os.tag == .macos or builtin.is_test) {
            // A tap, new loop or unmute can arrive between the last silent
            // device callback and the UI's next check for an idle queue.
            if (settings.pending != 0 or (settings.loopEnabled() and (old.state != settings.state or !old.loopEnabled())))
                OnDemand.silent_frames.store(0, .release);
        }
        const next: u32 = @bitCast(settings);
        if (prev == next) break;
        prev = control.cmpxchgWeak(prev, next, .release, .monotonic) orelse break;
    }
}

pub fn meow(loud: bool) void {
    publish(if (loud) .loud else .quiet);
}
pub fn paw(both: bool) void {
    publish(if (both) .pats else .pat);
}
pub fn typingTap() void {
    publish(.key);
}
pub fn frame(name: []const u8) void {
    const prev = current;
    current = std.meta.stringToEnum(State, name) orelse .idle;
    if (current != prev) {
        if (current == .stretch and prefs.sounds[@intFromEnum(Effect.paw)]) return publish(.rub);
        if (current == .spinFall) return publish(.fall);
        if (prev == .stretch) return publish(.drop);
    }
    publish(null);
}

pub fn mix(samples: []i16) void {
    _ = mixWhileRunning(samples, null);
}

/// AudioQueue can release the hardware after a period with no voices.
/// Never inspect the mixer's voice state from the UI while it is running.
pub const OnDemand = struct {
    var silent_frames = std.atomic.Value(u64).init(0);

    /// Called by the UI only while the device is closed.
    pub fn shouldStart() bool {
        const snapshot: Settings = @bitCast(control.load(.acquire));
        return snapshot.pending != 0 or mixer.startsLoop(snapshot);
    }

    /// Called only by the playback thread, or when priming the queue.
    pub fn fill(samples: []i16) void {
        mix(samples);
        if (mixer.hasVoices()) {
            silent_frames.store(0, .release);
        } else {
            _ = silent_frames.fetchAdd(samples.len, .release);
        }
    }

    pub fn canClose() bool {
        return silent_frames.load(.acquire) >= 2 * hz;
    }
};

/// If a device is closing after a mute, leave any newly published taps
/// for its replacement. Check the stop flag after reading the snapshot
/// and again if the UI replaces it while we try to claim a pulse.
pub fn mixWhileRunning(samples: []i16, stop: ?*const std.atomic.Value(bool)) bool {
    var value = control.load(.acquire);
    while (true) {
        if (stop) |flag| if (flag.load(.acquire)) return false;
        const snapshot: Settings = @bitCast(value);
        if (snapshot.pending != 0) {
            var cleared = snapshot;
            cleared.pending = 0;
            if (control.cmpxchgWeak(value, @bitCast(cleared), .acquire, .acquire)) |next| {
                value = next;
                continue;
            }
        }
        mixer.render(snapshot, samples);
        return true;
    }
}

pub fn muted() bool {
    const settings: Settings = @bitCast(control.load(.acquire));
    return settings.volume == 0 or settings.enabled == 0;
}

/// Used only while no playback thread owns the mixer. Account for silent
/// time in full 10 ms device blocks, including the cutoff for sleep audio.
pub fn advanceMuted(blocks: u64) void {
    mixer.silence(current, blocks * (hz / 100));
}

// The bundled mono WAVs are decoded once from the original MP3s at asset
// preparation time. Verify their canonical 44-byte header at compile time.
fn pcm(comptime name: []const u8) []const u8 {
    const wav = @embedFile("assets/audio/" ++ name ++ ".wav");
    if (!std.mem.eql(u8, wav[0..4], "RIFF") or !std.mem.eql(u8, wav[8..16], "WAVEfmt ") or
        std.mem.readInt(u16, wav[20..22], .little) != 1 or std.mem.readInt(u16, wav[22..24], .little) != 1 or
        std.mem.readInt(u32, wav[24..28], .little) != hz or std.mem.readInt(u16, wav[34..36], .little) != 16 or
        !std.mem.eql(u8, wav[36..40], "data") or std.mem.readInt(u32, wav[40..44], .little) != wav.len - 44)
        @compileError("Invalid 44.1 kHz mono PCM asset: " ++ name);
    return wav[44..];
}

const Shot = struct {
    data: []const u8,
    effect: Effect,
    rate: f64 = 1,
    gain: f32 = 1,
    vary: f64 = 0.1,
    gap_ms: u32 = 40,
};

// Pulse order. The custom meow replaces both voices in the desktop build.
const shots = [_]Shot{
    .{ .data = pcm("meow"), .effect = .meow, .rate = 0.88, .gap_ms = 350 },
    .{ .data = pcm("meow"), .effect = .meow, .rate = 0.88, .gap_ms = 700 },
    .{ .data = pcm("pat"), .effect = .paw, .vary = 0.16 },
    .{ .data = pcm("pats"), .effect = .paw, .vary = 0.16 },
    .{ .data = pcm("rub"), .effect = .yarn },
    .{ .data = pcm("drop"), .effect = .yarn },
    .{ .data = pcm("fall"), .effect = .fall, .vary = 0 },
    .{ .data = pcm("pat"), .effect = .typing, .rate = 1.35, .vary = 0.04, .gain = 0.48, .gap_ms = 20 },
};

const Loop = struct {
    state: State,
    effect: Effect,
    data: []const u8,
    rate: f64,
    length: f64,
    fade_in: f32,
    fade_out: f32,
};

const loops = [_]Loop{
    .{ .state = .purr360, .effect = .purr, .data = pcm("purr"), .rate = 0.88, .length = 8.03263 * hz, .fade_in = 0.35, .fade_out = 0.6 },
    .{ .state = .roll, .effect = .roll, .data = pcm("roll"), .rate = 1, .length = 0.46 * hz, .fade_in = 0.08, .fade_out = 0.12 },
    .{ .state = .sleep, .effect = .sleep, .data = pcm("sleep"), .rate = 0.88, .length = 5.37363 * hz, .fade_in = 1.2, .fade_out = 1.6 },
};

const Voice = struct {
    data: []const u8 = &.{},
    effect: Effect = .paw,
    pos: f64 = 0,
    rate: f64 = 1,
    gain: f32 = 1,
    attack_left: u8 = 0,

    fn sample(self: *Voice) f32 {
        const index: usize = @intFromFloat(self.pos);
        const i = index * 2;
        const a: f32 = @floatFromInt(std.mem.readInt(i16, self.data[i..][0..2], .little));
        const b: f32 = if (i + 4 <= self.data.len) @floatFromInt(std.mem.readInt(i16, self.data[i + 2 ..][0..2], .little)) else 0;
        const frac: f32 = @floatCast(self.pos - @floor(self.pos));
        self.pos += self.rate;
        var gain = self.gain;
        if (self.attack_left > 0) {
            gain *= @as(f32, @floatFromInt(attack_frames - self.attack_left)) / attack_frames;
            self.attack_left -= 1;
        }
        return (a + (b - a) * frac) * gain;
    }
};

const Mixer = struct {
    voices: [32]Voice = @splat(.{}),
    sustained: [loops.len]Voice = @splat(.{}),
    last: [shots.len]?u64 = @splat(null),
    clock: u64 = 0,
    sleeping: u64 = 0,
    rng: std.Random.DefaultPrng = .init(0x291911),

    fn start(self: *Mixer, i: usize) void {
        const shot = shots[i];
        const group = if (shot.effect == .meow) 0 else i;
        if (self.last[group]) |last| {
            if (self.clock - last < shot.gap_ms * hz / 1000) return;
        }
        for (&self.voices) |*v| {
            if (v.data.len != 0) continue;
            self.last[group] = self.clock;
            v.* = .{
                .data = shot.data,
                .effect = shot.effect,
                // The custom meow's MP3 delay was already trimmed at decode.
                .pos = if (shot.effect == .meow) 0 else skip,
                .attack_left = attack_frames,
                .gain = shot.gain,
                .rate = shot.rate * (1 + (self.rng.random().float(f64) - 0.5) * shot.vary),
            };
            return;
        }
    }

    fn silence(self: *Mixer, state: State, frames: u64) void {
        for (&self.voices) |*v| if (v.data.len != 0) {
            v.* = .{};
        };
        self.sustained = @splat(.{});
        self.last = @splat(null);
        self.clock += frames;
        self.sleeping = if (state == .sleep) self.sleeping + frames else 0;
    }

    fn startsLoop(self: *const Mixer, settings: Settings) bool {
        return settings.loopEnabled() and (settings.state != .sleep or self.sleeping < hz * 14);
    }

    fn hasVoices(self: *const Mixer) bool {
        for (&self.voices) |*v| if (v.data.len != 0) return true;
        for (&self.sustained) |*v| if (v.data.len != 0) return true;
        return false;
    }

    fn render(self: *Mixer, settings: Settings, out: []i16) void {
        if (settings.volume == 0 or settings.enabled == 0) {
            @memset(out, 0);
            return self.silence(settings.state, out.len);
        }
        if (settings.state != .sleep) self.sleeping = 0;
        for (&self.voices) |*v| {
            if (!settings.active(v.effect)) v.* = .{};
        }
        for (shots, 0..) |shot, i| {
            if (!settings.active(shot.effect)) {
                self.last[i] = null;
            } else if (settings.pending & (@as(u8, 1) << @intCast(i)) != 0) {
                self.start(i);
            }
        }
        // Keep the device queue primed between sounds without mixing and
        // converting a whole buffer of zeros on every callback.
        if (!self.startsLoop(settings) and !self.hasVoices()) {
            @memset(out, 0);
            self.clock += out.len;
            if (settings.state == .sleep) self.sleeping += out.len;
            return;
        }
        const volume = @as(f32, @floatFromInt(settings.volume)) / 100;
        var remaining = out;
        while (remaining.len != 0) {
            var buf: [512]f32 = undefined;
            const block = buf[0..@min(remaining.len, buf.len)];
            @memset(block, 0);
            for (&self.voices) |*v| {
                if (v.data.len == 0) continue;
                for (block) |*value| {
                    if (v.pos >= @as(f64, @floatFromInt(v.data.len / 2))) {
                        v.* = .{};
                        break;
                    }
                    value.* += v.sample();
                }
            }
            inline for (loops, &self.sustained) |spec, *v| {
                if (!settings.active(spec.effect)) {
                    v.* = .{};
                } else {
                    const on = settings.state == spec.state and (spec.state != .sleep or self.sleeping < hz * 14);
                    if (on and v.data.len == 0)
                        v.* = .{ .data = spec.data, .effect = spec.effect, .pos = loop_start, .rate = spec.rate, .gain = 0.0001 };
                    if (v.data.len != 0) {
                        for (block) |*value| {
                            if (on) {
                                v.gain = @min(1, v.gain + 1 / (hz * spec.fade_in));
                            } else {
                                v.gain *= @exp(-3 / (hz * spec.fade_out));
                                if (v.gain < 0.00248) {
                                    v.* = .{};
                                    break;
                                }
                            }
                            if (v.pos >= loop_start + spec.length) v.pos -= spec.length;
                            value.* += v.sample();
                        }
                    }
                }
            }
            for (remaining[0..block.len], block) |*sample, value|
                sample.* = @intFromFloat(std.math.clamp(value * volume, -32768, 32767));
            remaining = remaining[block.len..];
            self.clock += block.len;
            if (settings.state == .sleep) self.sleeping += block.len;
        }
    }
};

fn audible(samples: []const i16) bool {
    for (samples) |s| if (@abs(s) > 5) return true;
    return false;
}

test "one-shots start at zero and preserve the decoded meow onset" {
    for (shots, 0..) |shot, i| {
        var m: Mixer = .{};
        m.start(i);
        // Compare directly with the source PCM, including the softer key tap.
        m.voices[0].rate = 1;
        m.voices[0].gain = 1;
        var start: [skip + 1]i16 = undefined;
        m.render(.{}, &start);
        try std.testing.expectEqual(0, start[0]);
        const offset: usize = if (shot.effect == .meow) 0 else skip;
        for (start[attack_frames..], attack_frames..) |sample, frame_index| {
            const source = shot.data[(frame_index + offset) * 2 ..];
            try std.testing.expectEqual(std.mem.readInt(i16, source[0..2], .little), sample);
        }
    }
}

test "uneven device refills preserve every mixed sample across attacks and loop wraps" {
    var whole: Mixer = .{};
    var chunked: Mixer = .{};
    var settings: Settings = .{ .state = .roll, .pending = 0b10000101 }; // meow, paw and key
    var expected: [hz]i16 = undefined;
    whole.render(settings, &expected);
    const sizes = [_]usize{ 1, 7, 441, 441, 512, 1024, 83 };
    var buffer: [1024]i16 = undefined;
    var offset: usize = 0;
    var i: usize = 0;
    while (offset < expected.len) : (i += 1) {
        const count = @min(sizes[i % sizes.len], expected.len - offset);
        chunked.render(settings, buffer[0..count]);
        settings.pending = 0;
        try std.testing.expectEqualSlices(i16, expected[offset..][0..count], buffer[0..count]);
        offset += count;
    }
}

test "every trigger plays its bundled samples and respects its own switch" {
    var buffer: [16384]i16 = undefined;
    for (shots, 0..) |shot, i| {
        var m: Mixer = .{};
        var settings: Settings = .{ .pending = @as(u8, 1) << @intCast(i) };
        m.render(settings, &buffer);
        try std.testing.expect(audible(&buffer));
        settings.enabled &= ~(@as(u8, 1) << @intFromEnum(shot.effect));
        m.render(settings, &buffer);
        try std.testing.expect(!audible(&buffer));
    }
}

test "disabling and re-enabling the master immediately restores playback" {
    const old = prefs.muted;
    defer prefs.muted = old;
    var buffer: [4096]i16 = undefined;
    meow(true);
    mix(&buffer);
    try std.testing.expect(audible(&buffer));
    prefs.muted = true;
    frame("idle");
    mix(&buffer);
    try std.testing.expect(!audible(&buffer));
    prefs.muted = false;
    meow(true);
    mix(&buffer);
    try std.testing.expect(audible(&buffer));
    paw(true);
    typingTap();
    mix(&buffer);
    try std.testing.expect(audible(&buffer));
}

test "loop regions wrap, fade away, and stop after fourteen seconds asleep" {
    var buffer: [512]i16 = undefined;
    for (loops, 0..) |spec, index| {
        var m: Mixer = .{};
        const settings: Settings = .{ .state = spec.state };
        for (0..920) |_| m.render(settings, &buffer);
        try std.testing.expect(audible(&buffer));
        const pos = m.sustained[index].pos;
        try std.testing.expect(pos >= loop_start and pos <= loop_start + spec.length + spec.rate);
        for (0..600) |_| m.render(if (spec.state == .sleep) settings else .{}, &buffer);
        try std.testing.expect(!audible(&buffer));
    }
}

test "disconnected muted device preserves sleep timeout and the first tap after unmuting" {
    var m: Mixer = .{};
    var samples: [441]i16 = undefined;
    const tap: Settings = .{ .pending = 1 << @intFromEnum(Pulse.key) };
    m.render(tap, &samples);
    try std.testing.expect(m.voices[0].data.len != 0);
    m.silence(.sleep, 14 * hz);
    m.render(.{ .state = .sleep }, &samples);
    try std.testing.expect(std.mem.allEqual(i16, &samples, 0));
    try std.testing.expectEqual(14 * hz + samples.len, m.sleeping);
    m.render(tap, &samples);
    try std.testing.expect(m.voices[0].data.len != 0 and m.sleeping == 0);
    m.render(.{ .volume = 0 }, &samples);
    try std.testing.expect(m.voices[0].data.len == 0);
    m.render(tap, &samples);
    try std.testing.expect(m.voices[0].data.len != 0);
}

test "stopping audio worker leaves the first unmuted tap for its replacement" {
    const saved = control.load(.monotonic);
    defer control.store(saved, .monotonic);
    const before = mixer;
    defer mixer = before;
    mixer = .{};
    const stop = std.atomic.Value(bool).init(true);
    var samples: [441]i16 = undefined;
    const tap: Settings = .{ .pending = 1 << @intFromEnum(Pulse.key) };
    control.store(@bitCast(tap), .release);
    try std.testing.expect(!mixWhileRunning(&samples, &stop));
    try std.testing.expectEqual(@as(u32, @bitCast(tap)), control.load(.acquire));
    mix(&samples);
    try std.testing.expect(audible(&samples));
    try std.testing.expectEqual(0, @as(Settings, @bitCast(control.load(.acquire))).pending);
}

test "on-demand device closes only after silence and wakes for taps and loops" {
    const saved = control.load(.monotonic);
    defer control.store(saved, .monotonic);
    const before = mixer;
    defer mixer = before;
    const state = current;
    defer current = state;
    const silent = OnDemand.silent_frames.load(.monotonic);
    defer OnDemand.silent_frames.store(silent, .monotonic);
    const muted_before = prefs.muted;
    defer prefs.muted = muted_before;
    prefs.muted = false;
    current = .idle;
    mixer = .{};
    control.store(@bitCast(Settings{}), .release);
    OnDemand.silent_frames.store(0, .release);
    var samples: [441]i16 = undefined;
    try std.testing.expect(!OnDemand.shouldStart());
    for (0..200) |_| OnDemand.fill(&samples);
    try std.testing.expect(OnDemand.canClose());
    typingTap();
    try std.testing.expect(!OnDemand.canClose());
    try std.testing.expect(OnDemand.shouldStart());
    advanceMuted(32);
    OnDemand.fill(&samples);
    try std.testing.expect(audible(&samples));
    for (0..200) |_| OnDemand.fill(&samples);
    try std.testing.expect(!OnDemand.canClose());
    for (0..100) |_| OnDemand.fill(&samples);
    try std.testing.expect(OnDemand.canClose());
    advanceMuted(3000);
    frame("purr360");
    try std.testing.expect(OnDemand.shouldStart());
    try std.testing.expect(!OnDemand.canClose());
    for (0..100) |_| OnDemand.fill(&samples);
    try std.testing.expect(audible(&samples));
    prefs.muted = true;
    frame("purr360");
    for (0..200) |_| OnDemand.fill(&samples);
    try std.testing.expect(OnDemand.canClose() and !OnDemand.shouldStart());
    advanceMuted(3000);
    prefs.muted = false;
    frame("purr360");
    try std.testing.expect(OnDemand.shouldStart() and !OnDemand.canClose());
    for (0..100) |_| OnDemand.fill(&samples);
    try std.testing.expect(audible(&samples));
    frame("idle");
    for (0..220) |_| OnDemand.fill(&samples);
    try std.testing.expect(!OnDemand.canClose()); // fade-out is part of playback
    for (0..200) |_| OnDemand.fill(&samples);
    try std.testing.expect(OnDemand.canClose());
    frame("sleep");
    try std.testing.expect(OnDemand.shouldStart());
    prefs.muted = true;
    frame("sleep");
    try std.testing.expect(!OnDemand.shouldStart());
    advanceMuted(1400);
    prefs.muted = false;
    frame("sleep");
    try std.testing.expect(!OnDemand.shouldStart());
    meow(true);
    try std.testing.expect(OnDemand.shouldStart());
    OnDemand.fill(&samples);
    try std.testing.expect(audible(&samples));
}
