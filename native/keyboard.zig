//! Classify the physical key before leaving the OS input callback. The
//! simulation only needs a side, regardless of the character on the keycap.
const std = @import("std");
pub const Side = enum { left, right, both };

// PC set 1 positions. On a US board the split falls between 5/6, T/Y,
// G/H and B/N. ISO and JIS keep the same positions for the letter rows.
fn pc(scan: u16) Side {
    return switch (scan) {
        0x01...0x06, // escape and left half of the number row
        0x0f...0x14, // tab through T
        0x1d...0x22, // left control through G
        0x29,
        0x2a,
        0x2c...0x30, // grave, left shift, Z through B
        0x38,
        0x3a...0x40,
        0x56, // left alt, caps, F1-F6, ISO extra
        => .left,
        0x39 => .both, // the space bar spans the split
        else => .right,
    };
}

pub fn windows(scan: u16, extended: bool) Side {
    if (extended) return if (scan == 0x5b) .left else .right;
    return pc(scan);
}

pub fn linux(code: u8) Side {
    // The evdev XKB keycode set starts eight codes above Linux input-event
    // positions. Up to the ISO key these coincide with PC scan positions.
    const position = code -| 8;
    return switch (position) {
        0...88 => pc(position),
        94, 125 => .left, // Muhenkan and left Meta
        else => .right,
    };
}

pub fn mac(code: i64) Side {
    // Apple virtual key positions are layout-independent, including the
    // extra ISO key. The command keys are distinct on both sides.
    return switch (code) {
        0...3, 5...15, 17...21, 23, 50, 53, 55...59, 63, 96, 97, 99, 102, 118, 120, 122 => .left,
        49 => .both,
        else => .right,
    };
}

test "physical boundaries stay aligned across PC, XKB and Apple layouts" {
    const rows = [_][4]u8{
        .{ 0x06, 0x07, 23, 22 }, .{ 0x14, 0x15, 17, 16 },
        .{ 0x22, 0x23, 5, 4 },   .{ 0x30, 0x31, 11, 45 },
        .{ 0x2a, 0x36, 56, 60 }, .{ 0x10, 0x19, 12, 35 },
    };
    for (rows) |r| {
        try std.testing.expectEqual(Side.left, windows(r[0], false));
        try std.testing.expectEqual(Side.right, windows(r[1], false));
        try std.testing.expectEqual(Side.left, linux(r[0] + 8));
        try std.testing.expectEqual(Side.right, linux(r[1] + 8));
        try std.testing.expectEqual(Side.left, mac(r[2]));
        try std.testing.expectEqual(Side.right, mac(r[3]));
    }
    try std.testing.expectEqual(Side.right, windows(0x1d, true));
    try std.testing.expectEqual(Side.left, windows(0x5b, true));
    try std.testing.expectEqual(Side.right, linux(105));
    try std.testing.expectEqual(Side.left, linux(133));
    try std.testing.expectEqual(Side.both, windows(0x39, false));
    try std.testing.expectEqual(Side.both, linux(65));
    try std.testing.expectEqual(Side.both, mac(49));
}
