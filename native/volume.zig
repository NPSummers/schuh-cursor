//! Convert output-device readings to the two meow intensities shared by
//! every desktop host. Preserve mute independently of the volume scalar.
const std = @import("std");

level: f32 = 0,
muted: bool = false,
known: bool = false,

const Volume = @This();

pub fn observe(self: *Volume, level: f32, muted: bool) ?i32 {
    const previous = self.*;
    self.* = .{ .level = level, .muted = muted, .known = true };
    if (!previous.known) return null;
    if (previous.muted != muted) return @intFromBool(!muted and level > 0);
    const delta = level - previous.level;
    if (@abs(delta) <= 0.0001) return null;
    return @intFromBool(delta > 0);
}

test "first reading, jitter, volume direction and mute transitions" {
    var v: Volume = .{};
    try std.testing.expect(v.observe(0.5, false) == null);
    try std.testing.expect(v.observe(0.50004, false) == null);
    try std.testing.expectEqual(@as(?i32, 1), v.observe(0.501, false));
    try std.testing.expectEqual(@as(?i32, 0), v.observe(0.45, false));
    try std.testing.expectEqual(@as(?i32, 0), v.observe(0.6, true));
    try std.testing.expectEqual(@as(?i32, 1), v.observe(0.4, false));
    try std.testing.expectEqual(@as(?i32, 0), v.observe(0.0, true));
    try std.testing.expectEqual(@as(?i32, 0), v.observe(0.0, false));
    try std.testing.expect(v.observe(0.0, false) == null);
}
