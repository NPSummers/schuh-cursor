//! Small premultiplied BGRA canvas in cat-local coordinates. The overlay and
//! preferences previews share this scratch space on the UI thread.
const std = @import("std");
pub const size = 256;
pub const origin_x = 128;
pub const origin_y = 164;
const sub = 8;
const Point = struct { x: f64, y: f64, start: bool = false };
const Cross = struct {
    x: f32,
    dir: i16,
    id: u16,
    fn newer(_: void, a: Cross, b: Cross) bool {
        return a.id > b.id;
    }
};
const Edge = struct { x: f64, step: f64, end: u16, next: u16, dir: i16 };
const Range = struct {
    lo: usize = size,
    hi: usize = 0,

    fn include(self: *Range, lo: usize, hi: usize) void {
        self.lo = @min(self.lo, lo);
        self.hi = @max(self.hi, hi);
    }
};
const Mask = [size * size]u8;
var path: [4096]Point = undefined;
var mask: Mask = undefined;
// A path is traced, then rasterized. Once its vertices have been appended
// to path, the sweep or shadow pass can reuse the contour storage.
pub const Vec2 = struct { x: f64, y: f64 };
const Contour = struct { points: [path.len]Vec2, temp: [path.len]Vec2 };
pub fn beginContour() *Contour {
    scratch = .{ .contour = undefined };
    return &scratch.contour;
}
var scratch: union {
    contour: Contour,
    sweep: struct {
        edges: [path.len + 1]Edge, // Zero terminates an edge chain.
        active: [path.len]Cross,
    },
    shadows: [size * sub]ShadowRow,
} = undefined;

var heads: [size * sub]u16 = @splat(0);
var coverage: [size]Range = undefined;
var painted: [size]Range = @splat(.{});
var pixels: [size * size]u32 = @splat(0);

// A shadow layer consists of many overlapping footprints. Most scanlines
// end up with just one interval, even when dozens of shapes contributed.
const ShadowRow = struct {
    const Interval = struct { left: f32, right: f32 };
    intervals: [5]Interval,
    count: u32,
    left_edge: f32,

    inline fn insert(row: *ShadowRow, right: f32) bool {
        const left = row.left_edge;
        if (left >= right) return false;
        const list = &row.intervals;
        if (row.count == 1 and left < list[0].right and right > list[0].left) {
            list[0].left = @min(list[0].left, left);
            list[0].right = @max(list[0].right, right);
            return true;
        }
        var i: usize = 0;
        while (i < row.count and list[i].right < left) i += 1;
        if (i == row.count or list[i].left > right) {
            if (row.count == list.len) return false;
            var j = row.count;
            while (j > i) : (j -= 1) list[j] = list[j - 1];
            list[i] = .{ .left = left, .right = right };
            row.count += 1;
            return true;
        }
        // Coincident endpoints need the general sweep's ordering.
        if (list[i].left == right or list[i].right == left) return false;
        list[i].left = @min(left, list[i].left);
        if (right <= list[i].right) return true;
        list[i].right = right;
        while (i + 1 < row.count and list[i + 1].left <= list[i].right) {
            if (list[i + 1].left == list[i].right) return false;
            list[i].right = @max(list[i].right, list[i + 1].right);
            row.count -= 1;
            var j = i + 1;
            while (j < row.count) : (j += 1) list[j] = list[j + 1];
        }
        return true;
    }
};
fn fi(i: anytype) f64 {
    return @floatFromInt(i);
}
fn limit(n: f64) usize {
    return @intFromFloat(std.math.clamp(n, 0, size));
}
const Pixels = @Vector(8, u32);
const Bytes = @Vector(8, u8);
fn all(a: u32) Pixels {
    return @splat(a);
}

// Packed red/blue and alpha/green pairs. Use the same rounded division by
// 255 for eight pixels at a time and the remaining single pixels.
fn times(pixel: anytype, a: @TypeOf(pixel)) @TypeOf(pixel) {
    const T = @TypeOf(pixel);
    const low: T = if (T == u32) 0x00ff00ff else @splat(0x00ff00ff);
    const half: T = if (T == u32) 0x00800080 else @splat(0x00800080);
    const shift = if (T == u32) 8 else @as(@Vector(8, u5), @splat(8));
    const rb = (pixel & low) * a + half;
    const ag = ((pixel >> shift) & low) * a + half;
    return (((rb + ((rb >> shift) & low)) >> shift) & low) | ((ag + ((ag >> shift) & low)) & ~low);
}
pub fn over(bg: u32, fg: u32) u32 {
    return if (fg == 0) bg else if (fg >= 0xff000000) fg else fg + times(bg, 255 - (fg >> 24));
}

pub const Canvas = struct {
    scale: f64 = 1,
    offset_x: f64 = 0,
    offset_y: f64 = 0,
    alpha: f64 = 1,
    scaleY: f64 = 1,
    clip: ?*const Mask = null,
    len: usize = 0,
    start: usize = 0,
    y0: usize = size,
    y1: usize = 0,
    pub fn init(scale: f64) Canvas {
        for (&painted, 0..) |*range, y| {
            if (range.lo >= range.hi) continue;
            @memset(pixels[y * size + range.lo .. y * size + range.hi], 0);
            range.* = .{};
        }
        return .{ .scale = scale };
    }
    /// Conservative half-open bounds relative to the bitmap's top-left.
    pub fn bounds() [4]i32 {
        var columns = Range{};
        var rows = Range{};
        for (&painted, 0..) |range, y| {
            if (range.lo >= range.hi) continue;
            columns.include(range.lo, range.hi);
            rows.include(y, y + 1);
        }
        if (rows.lo >= rows.hi) return .{ 0, 0, 0, 0 };
        return .{ @intCast(columns.lo), @intCast(rows.lo), @intCast(columns.hi), @intCast(rows.hi) };
    }
    // A cat-only overlay is a crop of this canvas, including the transparent
    // margins. Copy each row once instead of clearing and blending it.
    pub fn copyRect(_: *Canvas, dest: []u32, stride: usize, left: usize, top: usize, width: usize, height: usize) void {
        std.debug.assert(left + width <= size and top + height <= size and width <= stride);
        for (0..height) |row| {
            @memcpy(dest[row * stride ..][0..width], pixels[(row + top) * size + left ..][0..width]);
        }
    }
    pub fn blit(_: *Canvas, dest: []u32, stride: usize, x: i32, y: i32, clip_bounds: [4]i32) void {
        const dx = x - origin_x;
        const dy = y - origin_y;
        const x0 = @max(0, clip_bounds[0], dx);
        const y0 = @max(0, clip_bounds[1], dy);
        const x1 = @min(@as(i32, @intCast(stride)), clip_bounds[2], dx + size);
        const y1 = @min(@as(i32, @intCast(dest.len / stride)), clip_bounds[3], dy + size);
        if (x0 >= x1 or y0 >= y1) return;
        const left: usize = @intCast(x0 - dx);
        const right: usize = @intCast(x1 - dx);
        for (@intCast(y0)..@intCast(y1)) |row| {
            const y_src: usize = @intCast(@as(i32, @intCast(row)) - dy);
            const lo = @max(left, painted[y_src].lo);
            const hi = @min(right, painted[y_src].hi);
            if (lo >= hi) continue;
            const src = y_src * size + lo;
            const i = row * stride + @as(usize, @intCast(x0)) + (lo - left);
            for (dest[i..][0 .. hi - lo], pixels[src..][0 .. hi - lo]) |*d, s| d.* = over(d.*, s);
        }
    }
    pub fn begin(c: *Canvas) void {
        c.len = 0;
        c.start = 0;
    }
    fn append(c: *Canvas, p: Point) void {
        if (c.len >= path.len) return;
        path[c.len] = p;
        c.len += 1;
    }
    fn point(c: *Canvas, x: f64, y: f64) Point {
        return .{ .x = x * c.scale + origin_x + c.offset_x, .y = y * c.scale * c.scaleY + origin_y + c.offset_y };
    }
    pub fn move(c: *Canvas, x: f64, y: f64) void {
        c.start = c.len;
        var p = c.point(x, y);
        p.start = true;
        c.append(p);
    }
    pub fn line(c: *Canvas, x: f64, y: f64) void {
        if (c.len == 0) return c.move(x, y);
        c.append(c.point(x, y));
    }
    pub fn close(c: *Canvas) void {
        if (c.start >= c.len) return;
        var p = path[c.start];
        p.start = false;
        c.append(p);
    }
    pub fn quad(c: *Canvas, cx: f64, cy: f64, x: f64, y: f64) void {
        if (c.len == 0) c.move(cx, cy);
        const p = path[c.len - 1];
        const q = c.point(cx, cy);
        const r = c.point(x, y);
        const steps: usize = @intFromFloat(std.math.clamp(@ceil(@sqrt((@abs(p.x - 2 * q.x + r.x) + @abs(p.y - 2 * q.y + r.y)) * 4)), 1, 32));
        for (1..steps) |i| {
            const t = fi(i) / fi(steps);
            const u = 1 - t;
            c.append(.{ .x = p.x * u * u + 2 * t * u * q.x + t * t * r.x, .y = p.y * u * u + 2 * t * u * q.y + t * t * r.y });
        }
        c.append(r);
    }
    pub fn cubic(c: *Canvas, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64) void {
        if (c.len == 0) c.move(x1, y1);
        const p = path[c.len - 1];
        const q = c.point(x1, y1);
        const r = c.point(x2, y2);
        const end = c.point(x, y);
        for (1..13) |i| {
            const t = fi(i) / 12;
            const u = 1 - t;
            c.append(.{ .x = p.x * u * u * u + 3 * t * u * u * q.x + 3 * t * t * u * r.x + t * t * t * end.x, .y = p.y * u * u * u + 3 * t * u * u * q.y + 3 * t * t * u * r.y + t * t * t * end.y });
        }
    }
    pub fn arc(c: *Canvas, x: f64, y: f64, r: f64, a: f64, b: f64) void {
        const count: usize = @intFromFloat(@ceil(@max(8, @abs(b - a) * @sqrt(@max(1, r * c.scale) * 4))));
        for (0..count + 1) |i| {
            const theta = a + (b - a) * fi(i) / fi(count);
            c.line(x + r * @cos(theta), y + r * @sin(theta));
        }
    }
    // Bucket each edge at its first subpixel row. Only active edges need
    // to advance, avoiding an intersection allocation for every row crossed.
    const Sweep = struct {
        count: u16 = 0,
        active_count: usize = 0,
        remaining: usize = 131071, // Preserve the original intersection limit.

        fn edge(s: *Sweep, a: Point, b: Point) void {
            const top = if (a.y < b.y) a else b;
            const bot = if (a.y < b.y) b else a;
            const y0: usize = @intFromFloat(std.math.clamp(@ceil(top.y * sub - 0.5), 0, size * sub));
            const y1: usize = @intFromFloat(std.math.clamp(@ceil(bot.y * sub - 0.5), 0, size * sub));
            const rows = @min(y1 - y0, s.remaining);
            if (rows == 0) return;
            s.remaining -= rows;
            const slope = (bot.x - top.x) / (bot.y - top.y);
            s.count += 1;
            scratch.sweep.edges[s.count] = .{
                .x = top.x + ((fi(y0) + 0.5) / sub - top.y) * slope,
                .step = slope / sub,
                .dir = if (a.y < b.y) 1 else -1,
                .end = @intCast(y0 + rows),
                .next = heads[y0],
            };
            heads[y0] = s.count;
        }

        fn scan(s: *Sweep, iy: usize) []const Cross {
            // Adjacent rows have nearly the same ordering. Keep it, dropping
            // finished edges and advancing the others at full precision.
            const active = &scratch.sweep.active;
            var n: usize = 0;
            for (active[0..s.active_count]) |prev| {
                const e = &scratch.sweep.edges[prev.id];
                if (e.end == iy) continue;
                e.x += e.step;
                active[n] = .{ .x = @floatCast(e.x), .dir = e.dir, .id = prev.id };
                n += 1;
            }
            var incoming = heads[iy];
            heads[iy] = 0;
            while (incoming != 0) {
                const e = &scratch.sweep.edges[incoming];
                active[n] = .{ .x = @floatCast(e.x), .dir = e.dir, .id = incoming };
                n += 1;
                incoming = e.next;
            }
            s.active_count = n;
            // As before, use the newest 512 edges and break ties in reverse
            // path order, so subpixel coverage stays bit-identical.
            if (n > 512) {
                std.mem.sortUnstable(Cross, active[0..n], {}, Cross.newer);
                n = 512;
            }
            for (0..n) |i| {
                const hit = active[i];
                var j = i;
                while (j > 0) : (j -= 1) {
                    const prev = active[j - 1];
                    if (prev.x < hit.x or (prev.x == hit.x and prev.id > hit.id)) break;
                    active[j] = prev;
                }
                active[j] = hit;
            }
            return active[0..n];
        }
    };
    fn span(row: *[size + 1]f32, range: *Range, from: f32, to: f32) void {
        const l = std.math.clamp(from, 0, size);
        const r = std.math.clamp(to, 0, size);
        if (l >= r) return;
        const i: usize = @intFromFloat(l);
        const j: usize = @intFromFloat(r);
        range.include(i, @min(j + 2, size));
        const f = l - @floor(l);
        const g = r - @floor(r);
        row[i] += 1 - f;
        row[i + 1] += f;
        row[j] -= 1 - g;
        if (j < size) row[j + 1] -= g;
    }
    fn raster(c: *Canvas) void {
        scratch = .{ .sweep = undefined };
        const active = &scratch.sweep.active;
        var sweep = Sweep{};
        var start: usize = 0;
        c.y0 = size;
        c.y1 = 0;
        for (path[0..c.len], 0..) |p, i| {
            c.y0 = @min(c.y0, limit(p.y));
            c.y1 = @max(c.y1, limit(@ceil(p.y)));
            if (p.start) {
                if (i > 0) sweep.edge(path[i - 1], path[start]);
                start = i;
            } else if (i > 0) sweep.edge(path[i - 1], p);
        }
        if (c.len == 0) {
            c.y0 = 0;
            return;
        }
        sweep.edge(path[c.len - 1], path[start]);
        for (c.y0..c.y1) |row| {
            var accum: [size + 1]f32 = @splat(0);
            const range = &coverage[row];
            range.* = .{};
            for (row * sub..(row + 1) * sub) |iy| {
                // A single unbroken span only needs its endpoints advanced.
                // Leave the edge IDs in place for the next change in the path.
                if (sweep.active_count == 2 and heads[iy] == 0) {
                    const a = &scratch.sweep.edges[active[0].id];
                    const b = &scratch.sweep.edges[active[1].id];
                    if (a.end > iy and b.end > iy) {
                        a.x += a.step;
                        b.x += b.step;
                        if (a.dir != b.dir) span(&accum, range, @floatCast(@min(a.x, b.x)), @floatCast(@max(a.x, b.x)));
                        continue;
                    }
                }
                var winding: i32 = 0;
                var x: f32 = 0;
                for (sweep.scan(iy)) |hit| {
                    if (winding == 0) x = hit.x;
                    winding += hit.dir;
                    if (winding == 0) span(&accum, range, x, hit.x);
                }
            }
            finishRow(row, range, &accum);
        }
    }
    fn finishRow(row: usize, range: *Range, accum: *const [size + 1]f32) void {
        if (range.lo >= range.hi) return;
        var cover: f32 = 0;
        for (range.lo..range.hi) |i| {
            cover += accum[i];
            mask[row * size + i] = @intFromFloat(std.math.clamp(cover * (255.0 / @as(f32, sub)) + 0.5, 0, 255));
        }
        // Keep any rounding residue of the original prefix sum.
        const tail = mask[row * size + range.hi - 1];
        if (tail != 0 and range.hi < size) {
            @memset(mask[row * size + range.hi .. (row + 1) * size], tail);
            range.hi = size;
        }
    }

    // Walk both sides of each clockwise footprint from top to bottom.
    // Monotone contours with the same winding fill exactly their union.
    // Fall back before painting if any contour turns back or crosses itself.
    pub fn fillShadow(c: *Canvas, comptime sides: usize) void {
        if (c.len == 0 or c.len % (sides + 1) != 0 or c.len / (sides + 1) > 256) return c.fill(0);
        scratch = .{ .shadows = undefined };
        var min_y: f64 = size;
        var max_y: f64 = 0;
        for (path[0..c.len]) |p| {
            min_y = @min(min_y, p.y);
            max_y = @max(max_y, p.y);
        }
        c.y0 = limit(min_y);
        c.y1 = limit(@ceil(max_y));
        for (scratch.shadows[c.y0 * sub .. c.y1 * sub]) |*row| row.count = 0;
        var remaining: usize = 131071;
        var start: usize = 0;
        while (start < c.len) : (start += sides + 1) {
            const shape = path[start..][0..sides];
            var levels: [sides]usize = undefined;
            var top: usize = 0;
            var bottom: usize = 0;
            for (shape, 0..) |p, i| {
                levels[i] = @intFromFloat(std.math.clamp(@ceil(p.y * sub - 0.5), 0, size * sub));
                if (levels[i] < levels[top]) top = i;
                if (levels[i] > levels[bottom]) bottom = i;
            }
            const hits = 2 * (levels[bottom] - levels[top]);
            if (hits > remaining) return c.fill(0);
            remaining -= hits;
            inline for (.{ false, true }) |right| {
                var cur = top;
                while (cur != bottom) {
                    const next = if (right)
                        (if (cur + 1 == sides) 0 else cur + 1)
                    else
                        (if (cur == 0) sides - 1 else cur - 1);
                    const y0 = levels[cur];
                    const y1 = levels[next];
                    const a = shape[cur];
                    const b = shape[next];
                    cur = next;
                    if (y1 < y0) return c.fill(0);
                    if (y0 == y1) continue;
                    const slope = (b.x - a.x) / (b.y - a.y);
                    var x = a.x + ((fi(y0) + 0.5) / sub - a.y) * slope;
                    for (scratch.shadows[y0..y1]) |*row| {
                        if (right) {
                            if (!row.insert(@floatCast(x))) return c.fill(0);
                        } else row.left_edge = @floatCast(x);
                        x += slope / sub;
                    }
                }
            }
        }
        for (c.y0..c.y1) |y| {
            var accum: [size + 1]f32 = @splat(0);
            const range = &coverage[y];
            range.* = .{};
            for (scratch.shadows[y * sub .. (y + 1) * sub]) |*row| {
                for (row.intervals[0..row.count]) |pair| span(&accum, range, pair.left, pair.right);
            }
            finishRow(y, range, &accum);
        }
        c.paint(0);
    }
    pub fn clipOutside(c: *Canvas, dst: *Mask) void {
        c.raster();
        @memset(dst, 255);
        for (c.y0..c.y1) |row| {
            const range = coverage[row];
            if (range.lo >= range.hi) continue;
            for (row * size + range.lo..row * size + range.hi) |i| dst[i] = 255 - mask[i];
        }
        c.clip = dst;
    }
    pub fn saveMask(c: *Canvas, dst: *Mask) void {
        // The body intersects the fur with its silhouette in place. Clear
        // gaps between spans without erasing samples we still need to read.
        var cleared: usize = 0;
        for (c.y0..c.y1) |row| {
            const range = coverage[row];
            if (range.lo >= range.hi) continue;
            const lo = row * size + range.lo;
            const hi = row * size + range.hi;
            @memset(dst[cleared..lo], 0);
            if (c.clip) |cl| {
                for (lo..hi) |i| dst[i] = @intCast((@as(u32, mask[i]) * cl[i] + 127) / 255);
            } else @memcpy(dst[lo..hi], mask[lo..hi]);
            cleared = hi;
        }
        @memset(dst[cleared..], 0);
    }
    fn paint(c: *Canvas, rgb: u32) void {
        const alpha: u32 = @intFromFloat(std.math.clamp(c.alpha, 0, 1) * 255 + 0.5);
        for (c.y0..c.y1) |row| {
            const range = coverage[row];
            if (range.lo >= range.hi) continue;
            painted[row].include(range.lo, range.hi);
            var offset = row * size + range.lo;
            const end = row * size + range.hi;
            while (offset + 8 <= end) : (offset += 8) {
                var a: Pixels = @as(Bytes, mask[offset..][0..8].*);
                if (c.clip) |cl| {
                    const clip: Pixels = @as(Bytes, cl[offset..][0..8].*);
                    a = (a * clip + all(127)) / all(255);
                }
                a = (a * all(alpha) + all(127)) / all(255);
                const color = all(rgb | 0xff000000);
                const slice = pixels[offset..][0..8];
                slice.* = times(@as(Pixels, slice.*), all(255) - a) + times(color, a);
            }
            for (offset..end) |i| {
                var a: u32 = mask[i];
                if (a == 0) continue;
                if (c.clip) |cl| a = (a * cl[i] + 127) / 255;
                a = (a * alpha + 127) / 255;
                const color = rgb | 0xff000000;
                pixels[i] = if (a == 255) color else over(pixels[i], times(color, a));
            }
        }
    }
    pub fn fill(c: *Canvas, rgb: u32) void {
        c.raster();
        c.paint(rgb);
    }
    pub fn stroke(c: *Canvas, rgb: u32, width: f64) void {
        if (c.len < 2) return;
        const r = width * c.scale * 0.5;
        c.y0 = size;
        c.y1 = 0;
        var range = Range{};
        for (path[0..c.len]) |p| {
            c.y0 = @min(c.y0, limit(p.y - r - 1));
            c.y1 = @max(c.y1, limit(@ceil(p.y + r + 1)));
            range.include(limit(p.x - r - 1), limit(@ceil(p.x + r + 1)));
        }
        for (c.y0..c.y1) |y| {
            coverage[y] = range;
            @memset(mask[y * size + range.lo .. y * size + range.hi], 0);
        }
        for (path[1..c.len], path[0 .. c.len - 1]) |p, q| {
            if (p.start) continue;
            const dx = p.x - q.x;
            const dy = p.y - q.y;
            const length2 = dx * dx + dy * dy;
            if (length2 < 1e-10) continue;
            for (limit(@min(q.y, p.y) - r - 1)..limit(@ceil(@max(q.y, p.y) + r + 1))) |y| {
                const ey = fi(y) + 0.5 - q.y;
                for (limit(@min(q.x, p.x) - r - 1)..limit(@ceil(@max(q.x, p.x) + r + 1))) |x| {
                    const ex = fi(x) + 0.5 - q.x;
                    const t = std.math.clamp((ex * dx + ey * dy) / length2, 0, 1);
                    const sx = ex - t * dx;
                    const sy = ey - t * dy;
                    const cover = std.math.clamp(r + 0.5 - @sqrt(sx * sx + sy * sy), 0, @min(1, 2 * r));
                    mask[y * size + x] = @max(mask[y * size + x], @as(u8, @intFromFloat(255 * cover + 0.5)));
                }
            }
        }
        c.paint(rgb);
    }
};
test "nonzero winding, subpixel coverage and source-over" {
    var c = Canvas.init(1);
    c.move(0.5, 0);
    c.line(3, 0);
    c.line(3, 2);
    c.line(0.5, 2);
    c.fill(0xff0000);
    const i = origin_y * size + origin_x;
    try std.testing.expectEqual(@as(u32, 0x80800000), pixels[i]);
    try std.testing.expectEqual(@as(u32, 0xffff0000), pixels[i + 1]);
    try std.testing.expectEqual(@as(u32, 0xff807f00), over(0xff00ff00, pixels[i]));
}

test "a reversed contour clips strokes and reused canvas rows stay transparent" {
    var c = Canvas.init(1);
    c.move(-3, 0);
    c.line(6, 0);
    c.line(6, 5);
    c.line(-3, 5);
    c.move(0, 1);
    c.line(0, 4);
    c.line(3, 4);
    c.line(3, 1);
    c.fill(0xff0000);
    var cutout: Mask = undefined;
    c.saveMask(&cutout);
    c.clip = &cutout;
    c.begin();
    c.move(-4, 2.5);
    c.line(8, 2.5);
    c.stroke(0x0000ff, 1);
    var output = [_]u32{0} ** (12 * 5);
    c.blit(&output, 12, 4, 0, .{ 2, 0, 12, 5 });
    const row = output[24..36];
    try std.testing.expectEqual(0, row[1]); // Cropped by the destination.
    try std.testing.expectEqual(0xff0000ff, row[2]);
    try std.testing.expectEqual(0, row[5]); // Hole in the stroke mask.
    try std.testing.expectEqual(0xff0000ff, row[9]);
    try std.testing.expectEqual(0, row[10]);

    c = Canvas.init(1);
    c.move(-3, 0.5);
    c.line(-1, 0.5);
    c.move(4, 0.5);
    c.line(6, 0.5);
    c.stroke(0x00ff00, 1);
    @memset(&output, 0);
    c.blit(&output, 12, 4, 0, .{ 0, 0, 12, 5 });
    try std.testing.expectEqual(0xff00ff00, output[1]);
    try std.testing.expectEqual(0, output[5]); // Previous fill between the strokes.
    try std.testing.expectEqual(0xff00ff00, output[9]);
    try std.testing.expectEqual(0, row[2]);
}

test "vector compositing and scalar tail apply identical clipping and alpha" {
    var c = Canvas.init(1);
    try std.testing.expectEqual([4]i32{ 0, 0, 0, 0 }, Canvas.bounds());
    var clip: Mask = undefined;
    c.clip = &clip;
    c.alpha = 0.6;
    c.y0 = 0;
    c.y1 = 1;
    coverage[0] = .{ .lo = 1, .hi = size };
    const bg: u32 = 0xb3870922;
    for (1..size) |i| {
        mask[i] = @intCast(i);
        clip[i] = @truncate(i * 53);
        pixels[i] = bg;
    }
    c.paint(0x47cefe);
    try std.testing.expectEqual([4]i32{ 1, 0, size, 1 }, Canvas.bounds());
    for (1..size) |i| {
        const clipped = (@as(u32, mask[i]) * clip[i] + 127) / 255;
        const alpha = (clipped * 153 + 127) / 255;
        try std.testing.expectEqual(over(bg, times(@as(u32, 0xff47cefe), alpha)), pixels[i]);
    }
}

test "in-place coat mask preserves fractional coverage and clears gaps" {
    var c = Canvas.init(1);
    var clip: Mask = @splat(173);
    c.clip = &clip;
    c.y0 = 5;
    c.y1 = 8;
    coverage[5] = .{ .lo = 7, .hi = 12 };
    coverage[6] = .{};
    coverage[7] = .{ .lo = 2, .hi = 3 };
    @memset(mask[5 * size + 7 .. 5 * size + 12], 128);
    mask[7 * size + 2] = 255;
    c.saveMask(&clip);
    try std.testing.expectEqual(5, std.mem.countScalar(u8, &clip, 87));
    try std.testing.expectEqual(173, clip[7 * size + 2]);
    try std.testing.expectEqual(clip.len - 6, std.mem.countScalar(u8, &clip, 0));
}

test "shadow spans and sweep agree on overlaps, clipping, gaps and reversed winding" {
    var expected: [size * size]u32 = undefined;
    for (0..5) |scenario| {
        var c = Canvas.init(1);
        c.alpha = 0.021;
        c.scaleY = 0.375;
        c.offset_x = 0.17;
        c.offset_y = 0.23;
        for (0..8) |i| {
            const x = switch (scenario) {
                0 => fi(i) * 4.7,
                1 => fi(i) * 21 - 101,
                2 => fi(i) * 7 - 148,
                else => fi(i) * 10,
            };
            const r: f64 = if (scenario == 3 and i == 4) -10 else 10;
            c.move(x, -9);
            c.line(x + r, if (scenario == 4) 13 else 0);
            c.line(x, 9);
            c.line(x - r, 0);
            c.close();
        }
        c.fill(0);
        @memcpy(&expected, &pixels);
        // init clears the composited pixels while the path remains intact.
        _ = Canvas.init(1);
        c.fillShadow(4);
        try std.testing.expectEqualSlices(u32, &expected, &pixels);
    }
}
