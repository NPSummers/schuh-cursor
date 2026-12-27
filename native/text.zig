//! Native system typography for the two small panels. Cache the grayscale
//! coverage for whole labels, preserving the platform font's shaping and
//! kerning without allocating native font objects on every animation frame.
const std = @import("std");
const builtin = @import("builtin");

pub const Style = enum {
    title,
    heading,
    body,
    caption,

    fn size(self: Style) i32 {
        return switch (self) {
            .title => 15,
            .heading, .caption => 12,
            .body => 13,
        };
    }
    fn bold(self: Style) bool {
        return self == .title or self == .heading;
    }
};

const stride = 448;
pub const height = 24;
const Handle = ?*anyopaque;
const max_text = 128;

pub const Label = struct {
    name: [max_text]u8,
    len: usize,
    style: Style,
    width: i32,
    alpha: []u8,
};

// Let small masks share allocator pages. Apple Silicon uses 16 KiB pages,
// and a typical text mask needs only one or two KiB.
const mask_allocator = if (builtin.link_libc) std.heap.c_allocator else std.heap.page_allocator;
var cache: [80]Label = undefined;
var used: usize = 0;
var next: usize = 0;

pub fn deinit() void {
    for (cache[0..used]) |item| mask_allocator.free(item.alpha);
    used = 0;
    next = 0;
}

// Allocate only the cropped mask. Reuse a slot's storage when replacing
// labels of similar width, for example while dragging a slider.
fn reserve(count: usize) *Label {
    const item = &cache[next];
    if (used < cache.len or item.alpha.len < count) {
        const mask = mask_allocator.alloc(u8, count) catch {
            // The panel consumes labels immediately, so even without cache
            // space it can draw one label at a time with the normal metrics.
            const fallback = struct {
                var alpha: [stride * height]u8 = undefined;
                var entry: Label = undefined;
            };
            fallback.entry.alpha = &fallback.alpha;
            return &fallback.entry;
        };
        if (used == cache.len) mask_allocator.free(item.alpha);
        item.alpha = mask;
    }
    next = (next + 1) % cache.len;
    used = @min(used + 1, cache.len);
    return item;
}

pub fn label(style: Style, text: []const u8) *const Label {
    std.debug.assert(text.len <= max_text);
    for (cache[0..used]) |*item| {
        if (item.style == style and std.mem.eql(u8, item.name[0..item.len], text)) return item;
    }

    var name: [max_text:0]u8 = undefined;
    @memcpy(name[0..text.len], text);
    name[text.len] = 0;
    const backend = switch (builtin.os.tag) {
        .windows => Gdi,
        .linux => Cairo,
        .macos => CoreText,
        else => @compileError("Unsupported system font backend"),
    };
    var pixels: [stride * height]u32 = @splat(0xffffffff);
    backend.raster(&pixels, style, name[0..text.len :0]);

    // Crop the spare horizontal space once. The shared vertical baseline
    // keeps adjacent rows aligned, including strings without descenders.
    var left: usize = stride;
    var right: usize = 0;
    for (pixels, 0..) |pixel, i| {
        if ((pixel & 255) == 255) continue;
        left = @min(left, i % stride);
        right = @max(right, i % stride + 1);
    }
    const width = right -| left;
    const item = reserve(width * height);
    item.style = style;
    item.len = text.len;
    @memcpy(item.name[0..text.len], text);
    item.width = @intCast(width);
    for (0..height) |y| {
        for (0..width) |x| item.alpha[y * width + x] = ~@as(u8, @truncate(pixels[y * stride + left + x]));
    }
    return item;
}

const Gdi = struct {
    extern "gdi32" fn CreateCompatibleDC(Handle) callconv(.winapi) Handle;
    extern "gdi32" fn DeleteDC(Handle) callconv(.winapi) i32;
    extern "gdi32" fn CreateDIBSection(Handle, *const [11]u32, u32, *?*anyopaque, Handle, u32) callconv(.winapi) Handle;
    extern "gdi32" fn SelectObject(Handle, Handle) callconv(.winapi) Handle;
    extern "gdi32" fn DeleteObject(Handle) callconv(.winapi) i32;
    extern "gdi32" fn CreateFontW(i32, i32, i32, i32, i32, u32, u32, u32, u32, u32, u32, u32, u32, [*:0]const u16) callconv(.winapi) Handle;
    extern "gdi32" fn SetTextAlign(Handle, u32) callconv(.winapi) u32;
    extern "gdi32" fn TextOutW(Handle, i32, i32, [*]const u16, i32) callconv(.winapi) i32;
    extern "gdi32" fn GdiFlush() callconv(.winapi) i32;

    fn raster(out: []u32, style: Style, value: [:0]const u8) void {
        const dc = CreateCompatibleDC(null) orelse return;
        defer _ = DeleteDC(dc);
        // Supersample small type so GDI hinting doesn't snap each glyph to
        // a whole pixel. This also works with ClearType disabled.
        const scale = 3;
        const info = [11]u32{ 40, stride * scale, @bitCast(@as(i32, -height * scale)), 32 << 16 | 1, 0, 0, 0, 0, 0, 0, 0 };
        var buffer: Handle = null;
        const bmp = CreateDIBSection(dc, &info, 0, &buffer, null, 0) orelse return;
        defer _ = DeleteObject(bmp);
        const previous_bmp = SelectObject(dc, bmp);
        defer _ = SelectObject(dc, previous_bmp);
        const weight: i32 = switch (style) {
            .title => 700,
            .heading => 600,
            else => 400,
        };
        const font = CreateFontW(-style.size() * scale, 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 4, 0, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI")) orelse return;
        defer _ = DeleteObject(font);
        const previous_font = SelectObject(dc, font);
        defer _ = SelectObject(dc, previous_font);

        const bits: [*]u32 = @ptrCast(@alignCast(buffer orelse return));
        @memset(bits[0 .. out.len * scale * scale], 0xffffffff);
        var wchar: [max_text]u16 = undefined;
        const len = std.unicode.utf8ToUtf16Le(&wchar, value) catch return;
        _ = SetTextAlign(dc, 24); // TA_BASELINE
        _ = TextOutW(dc, 2 * scale, 17 * scale, &wchar, @intCast(len));
        _ = GdiFlush();
        for (out, 0..) |*pixel, i| {
            const base = (i / stride * stride * scale + i % stride) * scale;
            var total: u32 = 0;
            inline for (0..scale) |iy| {
                inline for (0..scale) |ix| total += bits[base + iy * stride * scale + ix] & 255;
            }
            pixel.* = total / (scale * scale);
        }
    }
};

const Cairo = struct {
    extern fn cairo_image_surface_create_for_data([*]u8, c_int, c_int, c_int, c_int) Handle;
    extern fn cairo_surface_destroy(Handle) void;
    extern fn cairo_surface_flush(Handle) void;
    extern fn cairo_create(Handle) Handle;
    extern fn cairo_destroy(Handle) void;
    extern fn cairo_select_font_face(Handle, [*:0]const u8, c_int, c_int) void;
    extern fn cairo_set_font_size(Handle, f64) void;
    extern fn cairo_move_to(Handle, f64, f64) void;
    extern fn cairo_show_text(Handle, [*:0]const u8) void;

    fn raster(out: []u32, style: Style, value: [:0]const u8) void {
        const surface = cairo_image_surface_create_for_data(@ptrCast(out.ptr), 0, stride, height, stride * 4) orelse return;
        defer cairo_surface_destroy(surface);
        const dc = cairo_create(surface) orelse return;
        defer cairo_destroy(dc);
        cairo_select_font_face(dc, "Sans", 0, @intFromBool(style.bold()));
        cairo_set_font_size(dc, @floatFromInt(style.size()));
        cairo_move_to(dc, 2, 17);
        cairo_show_text(dc, value.ptr);
        cairo_surface_flush(surface);
    }
};

const CoreText = struct {
    extern const kCTFontAttributeName: Handle;
    extern fn CFRelease(Handle) void;
    extern fn CFStringCreateWithCString(Handle, [*:0]const u8, u32) Handle;
    extern fn CFDictionaryCreate(Handle, [*]const Handle, [*]const Handle, isize, Handle, Handle) Handle;
    extern fn CFAttributedStringCreate(Handle, Handle, Handle) Handle;
    extern fn CTFontCreateUIFontForLanguage(u32, f64, Handle) Handle;
    extern fn CTLineCreateWithAttributedString(Handle) Handle;
    extern fn CTLineDraw(Handle, Handle) void;
    extern fn CGColorSpaceCreateDeviceRGB() Handle;
    extern fn CGBitmapContextCreate(*anyopaque, usize, usize, usize, usize, Handle, u32) Handle;
    extern fn CGContextSetTextPosition(Handle, f64, f64) void;
    extern fn CGContextFlush(Handle) void;

    fn raster(out: []u32, style: Style, value: [:0]const u8) void {
        const name = CFStringCreateWithCString(null, value.ptr, 0x08000100) orelse return;
        defer CFRelease(name);
        // kCTFontUIFontSystem, kCTFontUIFontEmphasizedSystem
        const font = CTFontCreateUIFontForLanguage(if (style.bold()) 3 else 2, @floatFromInt(style.size()), null) orelse return;
        defer CFRelease(font);
        const attributes = CFDictionaryCreate(null, &.{kCTFontAttributeName}, &.{font}, 1, null, null) orelse return;
        defer CFRelease(attributes);
        const attributed = CFAttributedStringCreate(null, name, attributes) orelse return;
        defer CFRelease(attributed);
        const line = CTLineCreateWithAttributedString(attributed) orelse return;
        defer CFRelease(line);
        const space = CGColorSpaceCreateDeviceRGB() orelse return;
        defer CFRelease(space);
        const dc = CGBitmapContextCreate(out.ptr, stride, height, 8, stride * 4, space, 0x2002) orelse return;
        defer CFRelease(dc);
        CGContextSetTextPosition(dc, 2, height - 17);
        CTLineDraw(line, dc);
        CGContextFlush(dc);
    }
};

test "native labels preserve proportional advances and grayscale coverage" {
    defer deinit();
    const small = label(.body, "iiii");
    const large = label(.body, "WWWW");
    try std.testing.expect(small.width > 0 and small.width < large.width);
    for (large.alpha[0 .. @as(usize, @intCast(large.width)) * height]) |a| {
        if (a != 0 and a != 255) return;
    }
    return error.MissingAntialiasing;
}

test "cached masks are cropped, reused and released after eviction" {
    defer deinit();
    const first = label(.body, "i");
    try std.testing.expectEqual(@as(usize, @intCast(first.width)) * height, first.alpha.len);
    try std.testing.expect(first == label(.body, "i"));
    var buffer: [32]u8 = undefined;
    for (0..cache.len) |i| {
        const text = try std.fmt.bufPrint(&buffer, "Max speed {d}", .{i});
        const item = label(.body, text);
        try std.testing.expect(item.alpha.len >= @as(usize, @intCast(item.width)) * height);
    }
    try std.testing.expectEqual(cache.len, used);
    deinit();
    try std.testing.expectEqual(0, used);
    try std.testing.expectEqual(0, next);
    try std.testing.expect(label(.body, "i").width > 0);
}
