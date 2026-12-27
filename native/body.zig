//! Project the rig's ellipsoids, combine their signed distance fields and
//! trace the contours. Scratch arrays belong to the single UI thread.
const std = @import("std");
const sk = @import("skeleton.zig");
const pose = @import("pose.zig");
const smooth = pose.smooth;
const Vec = sk.Vec;
const v = Vec.init;
const h = sk.sin_elev;
const co = sk.cos_elev;
const Canvas = @import("canvas.zig").Canvas;
const size = @import("canvas.zig").size;
const P = @import("canvas.zig").Vec2;
fn num(i: anytype) f64 {
    return @floatFromInt(i);
}
fn sq(x: f64) f64 {
    return x * x;
}
fn mix(a: f64, b: f64, t: f64) f64 {
    return a + (b - a) * t;
}
fn quadratic(a: f64, b: f64, c: f64, t: f64) f64 {
    return mix(mix(a, b, t), mix(b, c, t), t);
}
const RowF = @Vector(lanes, f32);
fn samples(field: []const f32, i: usize) V {
    return @floatCast(@as(RowF, field[i..][0..lanes].*));
}
fn smoothMin(a: V, b: V, r: f64) V {
    const overlap = @max(splat(0), splat(r) - @abs(a - b));
    return @min(a, b) - overlap * overlap / splat(4 * r);
}
fn directions(comptime steps: usize) [steps]P {
    var result: [steps]P = undefined;
    for (&result, 0..) |*p, i| {
        const t = num(i) * 2 * std.math.pi / num(steps);
        p.* = .{ .x = @cos(t), .y = @sin(t) };
    }
    return result;
}
const normals = directions(24);
const shadow_dirs = directions(12);
const Matrix = struct {
    xx: f64 = 0,
    xy: f64 = 0,
    xz: f64 = 0,
    yy: f64 = 0,
    yz: f64 = 0,
    zz: f64 = 0,
    fn add(m: *Matrix, a: Vec, s: f64) void {
        m.xx += a.x * a.x * s;
        m.xy += a.x * a.y * s;
        m.xz += a.x * a.z * s;
        m.yy += a.y * a.y * s;
        m.yz += a.y * a.z * s;
        m.zz += a.z * a.z * s;
    }
    fn axes(x: Vec, y: Vec, z: Vec, r: Vec) Matrix {
        var m = Matrix{};
        m.add(x, sq(r.x));
        m.add(y, sq(r.y));
        m.add(z, sq(r.z));
        return m;
    }
    fn scale(m: Matrix, r: f64) Matrix {
        var result = m;
        inline for (std.meta.fields(Matrix)) |field| @field(result, field.name) *= r * r;
        return result;
    }
};
const Shape = struct {
    part: usize,
    x: f64,
    y: f64,
    z: f64,
    height: f64,
    xx: f64,
    xy: f64,
    yy: f64,
    inv_x: f64,
    inv_xy: f64,
    inv_y: f64,
    slope_x: f64,
    slope_y: f64,
    range: f64,
    radius: f64,
    support: [normals.len]f64,
    shadow: P,
    shadow_x: f64,
    shadow_xy: f64,
    shadow_y: f64,
    shadow_r: f64,

    fn surface(s: *const Shape, x: f64, y: f64) f64 {
        const dx = x - s.x;
        const dy = y - s.y;
        if (dx * dx + dy * dy > s.xx + s.yy) return -1e9;
        const inside = 1 - (dx * dx * s.inv_x + 2 * dx * dy * s.inv_xy + dy * dy * s.inv_y);
        if (inside <= 0) return -1e9;
        return s.z + dx * s.slope_x + dy * s.slope_y + @sqrt(inside * s.range);
    }
};
const Group = struct { part: usize, first: usize, last: usize };
var shapes: [64]Shape = undefined;
var count: usize = 0;
var groups: [11]Group = undefined;
var group_count: usize = 0;
fn group(part: usize, first: usize) void {
    groups[group_count] = .{ .part = part, .first = first, .last = count - 1 };
    group_count += 1;
}
fn add(part: usize, center: Vec, mat: Matrix, floor: ?f64) void {
    var m = mat;
    if (floor) |base| {
        const dist = (center.y - base) / @sqrt(m.yy);
        if (dist < 1) {
            const squash = @max(0.3, dist);
            const spread = std.math.pow(f64, squash, -0.22);
            m.xy *= squash * spread;
            m.yz *= squash * spread;
            m.yy *= squash * squash;
            m.xx *= spread * spread;
            m.xz *= spread * spread;
            m.zz *= spread * spread;
        }
    }
    const p = sk.project(center);
    const xx = m.xx;
    const xy = m.xz * h - m.xy * co;
    const yy = m.zz * h * h - 2 * m.yz * h * co + m.yy * co * co;
    const xz = m.xz * co + m.xy * h;
    const yz = m.zz * h * co + m.yz * (h * h - co * co) - m.yy * h * co;
    const zz = m.zz * co * co + 2 * m.yz * h * co + m.yy * h * h;
    const det = @max(xx * yy - xy * xy, 1e-6);
    const sx = (yy * xz - xy * yz) / det;
    const sy = (xx * yz - xy * xz) / det;
    const fade = @exp(-@max(0, center.y) / 34);
    const ax = 0.34 * fade;
    const az = 0.13 * fade;
    const a = m.xx + 2 * ax * m.xy + ax * ax * m.yy;
    const b = m.xz + ax * m.yz + az * m.xy + ax * az * m.yy;
    const d = m.zz + 2 * az * m.yz + az * az * m.yy;
    const eig = @sqrt(sq((a - d) / 2) + b * b);
    const s = &shapes[count];
    count += 1;
    s.* = .{ .part = part, .x = p.x, .y = p.y, .z = p.depth, .height = center.y, .xx = xx, .xy = xy, .yy = yy, .inv_x = yy / det, .inv_xy = -xy / det, .inv_y = xx / det, .slope_x = sx, .slope_y = sy, .range = @max(0, zz - sx * xz - sy * yz), .radius = @sqrt((xx + yy) / 2), .support = undefined, .shadow = .{ .x = center.x + 0.34 * 34 * (1 - fade), .y = center.z + 0.13 * 34 * (1 - fade) }, .shadow_x = a, .shadow_xy = b, .shadow_y = d, .shadow_r = @sqrt(@max(0, (a + d) / 2 + if (part >= 7) eig else -eig)) };
    for (normals, 0..) |n, i| s.support[i] = p.x * n.x + p.y * n.y + @sqrt(xx * n.x * n.x + 2 * xy * n.x * n.y + yy * n.y * n.y);
}
pub fn depth(x: f64, y: f64, mask: u16) f64 {
    var z: f64 = -1e9;
    for (shapes[0..count]) |*s| if (mask & (@as(u16, 1) << @intCast(s.part)) == 0) {
        z = @max(z, s.surface(x, y));
    };
    return z;
}
pub fn build(mesh: *const sk.Mesh, p: *const pose.Pose) bool {
    count = 0;
    group_count = 0;
    const ball = Matrix.axes(mesh.vec(v(1, 0, 0)), mesh.vec(v(0, 1, 0)), mesh.vec(v(0, 0, 1)), v(1, 1, 1));
    const up = mesh.up;
    const stretch = std.math.clamp(std.math.pow(f64, 28 / @max(mesh.sl, 8), 0.25), 0.93, 1.13);
    const chest = mix(14.6, 16.4, up) * stretch;
    const base = p.root.y;
    for (0..6) |i| {
        const t = num(i) / 5;
        const r = quadratic(mix(14.8, 19, up) * stretch, mix(14.4, 19, up) * stretch, chest, t);
        add(0, mesh.pelvis.quad(mesh.mid, mesh.chest, t), ball.scale(r), base);
    }
    for (1..4) |i| {
        const t = num(i) / 3;
        add(0, mesh.chest.quad(mesh.neckCtl, mesh.head, t), ball.scale(mix(chest, mix(10.6, 12.6, up), @sqrt(t))), base);
    }
    group(0, 0);
    for (mesh.legs, 1..) |leg, part| {
        const start = count;
        const hip = leg.hip.lerp(if (leg.front) mesh.chest else mesh.pelvis, 0.22);
        const knee = leg.knee.scale(1.7).sub(leg.hip.add(leg.paw).scale(0.35));
        const thigh = if (leg.front) 7.4 else mix(8.6, 12, up);
        const shin = if (leg.front) 6.4 else mix(7.2, 9.5, up);
        for (0..5) |i| {
            const t = num(i) / 4;
            add(part, hip.quad(knee, leg.paw, t), ball.scale(quadratic(thigh, shin, 5.1, t)), base);
        }
        // A loaded pad spreads across the floor. Lower only the soft pad
        // into the existing floor clamp, leaving the ankle target planted.
        const press = switch (part) {
            1 => p.legFL.press,
            2 => p.legFR.press,
            else => 0,
        };
        var foot = ball.scale(4.5);
        foot.add(mesh.vec(leg.dir), 49 - 4.5 * 4.5);
        foot.add(mesh.vec(v(0, 1, 0).cross(leg.dir).unitOr(v(1, 0, 0))), sq(5.2 + press * 1.45) - sq(4.5));
        var pad = leg.foot;
        pad.y -= 1.45 * press;
        add(part, pad, foot, base);
        group(part, start);
    }
    const tail = count;
    for (mesh.tail, 0..) |pt, i| add(5, pt, ball.scale(sk.tailRadius(num(i))), null);
    group(5, tail);
    const a = mesh.headAxes;
    const skull = Matrix.axes(a.x, a.y, a.z, sk.skull);
    add(6, mesh.head, skull, null);
    group(6, count - 1);
    inline for (.{ "earL", "earR" }, 0..) |key, i| {
        const start = count;
        const ear = @field(p, key);
        for (0..6) |j| {
            const t = num(j) / 5;
            const ear_height = 21 * (0.4 * t + 0.6 * t * t);
            const pt = sk.earPoint(if (i == 0) 1 else -1, ear.pitch, ear.splay, ear_height);
            const ca = @cos(pt.a);
            const sa = @sin(pt.a);
            const cb = @cos(pt.b);
            const sb = @sin(pt.b);
            add(7 + i, mesh.hp(pt.x, pt.y, pt.z), Matrix.axes(a.apply(v(cb, sb, 0)), a.apply(v(-ca * sb, ca * cb, sa)), a.apply(v(sa * sb, -sa * cb, ca)), v(pt.hw, 1 + 0.03 * ear_height, pt.th)), null);
        }
        group(7 + i, start);
        add(6, mesh.head, skull.scale(0.995), null);
        group(7 + i, count - 2);
    }
    return fields(mesh, p);
}
pub fn shadow(c: *Canvas, p: *const pose.Pose) void {
    const opacity = std.math.clamp(p.shadow.alpha, 0, 1) * 0.16;
    if (opacity <= 0.002) return;
    const scale = p.shadow.scale;
    const Vertex = struct { pt: P, limit: f64, projection: f64 };
    var verts: [shapes.len][shadow_dirs.len]Vertex = undefined;
    for (shapes[0..count], 0..) |*s, i| {
        const x = mix(p.root.x, s.shadow.x, scale);
        const y = mix(p.root.z, s.shadow.y, scale);
        for (shadow_dirs, 0..) |n, j| {
            const dx = (s.shadow_x * n.x + s.shadow_xy * n.y) * scale * scale;
            const dy = (s.shadow_xy * n.x + s.shadow_y * n.y) * scale * scale;
            const len = @max(0.0001, @sqrt(@max(0, dx * n.x + dy * n.y)));
            verts[i][j] = .{ .pt = .{ .x = x + dx / len, .y = y + dy / len }, .limit = -0.95 * len, .projection = x * n.x + y * n.y + len };
        }
    }
    c.alpha = 1 - std.math.pow(f64, 1 - opacity, 1.0 / 8.0);
    c.scaleY = h;
    for (0..8) |layer| {
        const factor = mix(-4.5, 4.5, num(layer) / 7);
        c.begin();
        for (groups[0..group_count]) |g| {
            const step = if (g.part >= 7 and g.last > g.first) g.last - g.first else if (g.part == 5) @as(usize, 2) else 1;
            var i = g.first;
            while (i < @max(g.first + 1, g.last)) : (i += step) {
                const j = @min(i + step, g.last);
                const l = factor * (0.55 + @max(0, shapes[i].height) / 38);
                const r = factor * (0.55 + @max(0, shapes[j].height) / 38);
                if (l < -shapes[i].shadow_r and r < -shapes[j].shadow_r) continue;
                for (shadow_dirs, 0..) |n, k| {
                    const a = verts[i][k];
                    const b = verts[j][k];
                    const al = @max(l, a.limit);
                    const bl = @max(r, b.limit);
                    const left = a.projection + al >= b.projection + bl;
                    const pt = if (left) a.pt else b.pt;
                    const distance = if (left) al else bl;
                    const x = pt.x + n.x * distance;
                    const y = pt.y + n.y * distance;
                    if (k == 0) c.move(x, y) else c.line(x, y);
                }
                c.close();
            }
        }
        c.fillShadow(shadow_dirs.len);
    }
    c.alpha = 1;
    c.scaleY = 1;
}

// Distance in rig coordinates. This is the normal-detail grid at both the
// desktop scale and the original 1.25x preview scale.
const step_px = 1.25;
const max_side = 192;

// Pad the final row for both the hull vectors and 16-wide contour reads.
// Lane masks exclude out-of-range samples, including the next row.
const lanes = @min(8, std.simd.suggestVectorLength(f64) orelse 2);
const V = @Vector(lanes, f64);
const Mask = std.meta.Int(.unsigned, lanes);
const padding = 16;
const Field = []f32;
fn splat(n: f64) V {
    return @splat(n);
}
fn laneMask(vs: @Vector(lanes, bool)) Mask {
    return @bitCast(vs);
}

var gx: f64 = 0;
var gy: f64 = 0;
var width: usize = 0;
var height: usize = 0;
var parts: [9]Field = undefined;
var silhouette: Field = undefined;
// Torso distances expire once we merge the parts. Keep the unblurred
// silhouette for the ear tips here, then reuse the same space for fur.
var coat: Field = undefined;
var grid: []f32 = &.{};
var links: []u32 = undefined;
var clip_mask: *[size * size]u8 = undefined;

// Preserve the coat pass's front depths only when needed. The accessory
// pass can reuse the clipping mask once the keyboard has been drawn.
var front_depths: [max_side * max_side]f32 = undefined;
var head_plane: f64 = 0;
pub fn accessoryMask() *[size * size]u8 {
    return clip_mask;
}

pub fn visibleOverCoat(x: f64, y: f64, z: f64, scale: f64) u8 {
    const u = (x - gx) / step_px;
    const v_ = (y - gy) / step_px;
    if (u < 0 or v_ < 0 or u >= num(width - 1) or v_ >= num(height - 1)) return 255;
    const col: usize = @intFromFloat(u);
    const row: usize = @intFromFloat(v_);
    const a = u - num(col);
    const b = v_ - num(row);
    const i = row * width + col;
    // The smoothed silhouette fills small gaps between ear and leg bones.
    // Sample that same boundary when an accessory is behind the cat.
    var distance: f64 = 0;
    var weighted: f64 = 0;
    var weight: f64 = 0;
    for ([_]usize{ i, i + 1, i + width, i + width + 1 }, [_]f64{ (1 - a) * (1 - b), a * (1 - b), (1 - a) * b, a * b }) |k, w| {
        distance += silhouette[k] * w;
        if (front_depths[k] > -1e8) {
            weighted += front_depths[k] * w;
            weight += w;
        }
    }
    const edge = 0.5 + distance * scale;
    // No bone sample in the rounded join between the head and an ear.
    // Keep the front band intact there, and hide it on a rear view.
    const surface = if (weight > 0) weighted / weight else head_plane;
    const overlap = 0.5 + (z - surface) * scale * 0.5;
    return @intFromFloat(255 * std.math.clamp(@max(edge, overlap), 0, 1));
}

pub fn release() void {
    std.heap.page_allocator.free(grid);
    grid = &.{};
}

fn resizeGrid(cells: usize) bool {
    // Keep one allocation for all ten fields, sized for the largest pose
    // encountered since the cat was shown. Grow only in page-sized steps.
    if (grid.len != 0 and silhouette.len >= cells + padding) return true;
    const field_len = std.mem.alignForward(usize, cells + padding, 1024);
    const mask_len = @max(field_len, size * size / @sizeOf(f32));
    const total = parts.len * field_len + mask_len;
    const allocated = std.heap.page_allocator.alloc(f32, total) catch return false;
    release();
    grid = allocated;
    for (&parts, 0..) |*part, i| part.* = grid[i * field_len ..][0..field_len];
    // Keep both ears adjacent for tracing and use the last, larger slot
    // for the tail. Its storage also fits a full-resolution clip mask.
    silhouette = parts[5];
    parts[5] = grid[parts.len * field_len ..][0..mask_len];
    coat = parts[0];
    links = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(grid[7 * field_len .. 9 * field_len]));
    clip_mask = std.mem.sliceAsBytes(parts[5])[0 .. size * size];
    return true;
}
fn xAt(i: usize) f64 {
    return gx + step_px * num(i);
}
fn yAt(j: usize) f64 {
    return gy + step_px * num(j);
}
fn cell(x: f64, y: f64) usize {
    const i: usize = @intFromFloat(std.math.clamp(@round((x - gx) / step_px), 0, num(width - 1)));
    const j: usize = @intFromFloat(std.math.clamp(@round((y - gy) / step_px), 0, num(height - 1)));
    return j * width + i;
}
fn hull(field: Field, ai: usize, bi: usize, soft: f64, inset: f64) void {
    const a = &shapes[ai];
    const b = &shapes[bi];
    var support: [normals.len]f64 = undefined;
    for (&support, a.support, b.support) |*d, l, r| d.* = @max(l, r) - inset;
    const x0: usize = @intFromFloat(@max(0, @floor((-support[12] - 7 - gx) / step_px)));
    const y0: usize = @intFromFloat(@max(0, @floor((-support[18] - 7 - gy) / step_px)));
    const x1: usize = @intFromFloat(std.math.clamp(@ceil((support[0] + 7 - gx) / step_px) + 1, 0, num(width)));
    const y1: usize = @intFromFloat(std.math.clamp(@ceil((support[6] + 7 - gy) / step_px) + 1, 0, num(height)));
    if (x0 >= x1 or y0 >= y1) return;
    const cx = (a.x + b.x) / 2;
    const cy = (a.y + b.y) / 2;
    const r = @sqrt(@max(@max(a.xx, a.yy) + @abs(a.xy), @max(b.xx, b.yy) + @abs(b.xy))) + @sqrt(sq(a.x - b.x) + sq(a.y - b.y)) / 2 - inset;

    const F = @Vector(lanes, f32);
    var init: V = undefined;
    inline for (0..lanes) |i| init[i] = xAt(x0 + i);
    const x_limit = splat(xAt(x1));
    for (y0..y1) |j| {
        const y = yAt(j);
        const dy = splat(sq(y - cy));
        var col = x0;
        var x_block = init;
        while (col < x1) : ({
            col += lanes;
            x_block += splat(lanes * step_px);
        }) {
            const idx0 = j * width + col;
            const slot = field[idx0..][0..lanes];
            const prev: F = slot.*;
            const d: V = @floatCast(prev);
            const limit = @min(d + splat(soft), splat(7));
            const dx = x_block - splat(cx);
            const reach = splat(r) + limit;
            var bits = laneMask(x_block < x_limit) & laneMask(d >= splat(-7)) &
                laneMask(reach >= splat(0)) & laneMask(dx * dx + dy <= reach * reach);
            if (bits == 0) continue;

            // Every third support is a candidate. Carry its neighbours
            // through the same comparisons, preserving the first on ties.
            var distance: [24]V = undefined;
            inline for (0..24) |k| {
                distance[k] = splat(normals[k].x) * x_block + splat(normals[k].y * y) - splat(support[k]);
            }
            var best = distance[0];
            var before = distance[23];
            var after = distance[1];
            var prev2 = distance[22];
            var next2 = distance[2];
            var prev3 = distance[21];
            var next3 = distance[3];
            inline for (1..8) |n| {
                const k = n * 3;
                const higher = distance[k] > best;
                best = @select(f64, higher, distance[k], best);
                before = @select(f64, higher, distance[(k + 23) % 24], before);
                after = @select(f64, higher, distance[(k + 1) % 24], after);
                prev2 = @select(f64, higher, distance[(k + 22) % 24], prev2);
                next2 = @select(f64, higher, distance[(k + 2) % 24], next2);
                prev3 = @select(f64, higher, distance[(k + 21) % 24], prev3);
                next3 = @select(f64, higher, distance[(k + 3) % 24], next3);
            }
            bits &= @bitCast(best <= limit);
            if (bits == 0) continue;
            // The uphill search can move at most twice. The third
            // neighbour in either direction was already a candidate
            // and cannot exceed the winner. Check forward first.
            const forward = after > best;
            const backward = before > best;
            const ahead = @select(f64, forward, after, before);
            const further = @select(f64, forward, next2, prev2);
            const end = @select(f64, forward, next3, prev3);
            const moved = ahead > best;
            const two = further > ahead;
            const far = @select(f64, two, end, further);
            const near = @select(f64, two, ahead, best);
            before = @select(f64, forward, near, @select(f64, backward, far, before));
            after = @select(f64, forward, far, @select(f64, backward, near, after));
            best = @select(f64, moved, @select(f64, two, further, ahead), best);
            const curvature = splat(2) * best - before - after;
            const correction = (after - before) * (after - before) / (splat(8) * @max(curvature, splat(1e-6)));
            best = @select(f64, curvature > splat(1e-6), best + correction, best);
            var next = @min(d, best);
            if (soft > 0) {
                const bias = @max(splat(0), splat(soft) - @abs(d - best));
                next -= bias * bias / splat(4 * soft);
            }

            slot.* = @select(f32, @as(@Vector(lanes, bool), @bitCast(bits)), @as(F, @floatCast(next)), prev);
        }
    }
}
fn blur(field: Field, temp: Field, passes: usize) void {
    for (0..passes) |_| {
        for (0..height) |y| {
            const l = y * width;
            const r = l + width - 1;
            temp[l] = field[l];
            temp[r] = field[r];
            for (l + 1..r) |i| temp[i] = (field[i - 1] + 2 * field[i] + field[i + 1]) * 0.25;
        }
        for (width..(height - 1) * width) |i| field[i] = (temp[i - width] + 2 * temp[i] + temp[i + width]) * 0.25;
    }
}
fn fields(mesh: *const sk.Mesh, p: *const pose.Pose) bool {
    gx = 1e6;
    gy = 1e6;
    var right: f64 = -1e6;
    var bottom: f64 = -1e6;
    for (shapes[0..count]) |*s| {
        gx = @min(gx, s.x - @sqrt(s.xx));
        gy = @min(gy, s.y - @sqrt(s.yy));
        right = @max(right, s.x + @sqrt(s.xx));
        bottom = @max(bottom, s.y + @sqrt(s.yy));
    }
    gx = @floor((gx - 7) / step_px) * step_px;
    gy = @floor((gy - 7) / step_px) * step_px;
    width = @intFromFloat(@min(max_side, @ceil((right + 7 - gx) / step_px) + 1));
    height = @intFromFloat(@min(max_side, @ceil((bottom + 7 - gy) / step_px) + 1));
    const len = width * height;
    if (!resizeGrid(len)) return false;
    for (parts) |field| @memset(field[0 .. len + padding], 30);
    for (groups[0..group_count]) |g| {
        const end = @max(g.last, g.first + 1);
        for (g.first..end) |i| {
            const paw = g.part >= 1 and g.part <= 4 and i == end - 1;
            hull(parts[g.part], i, @min(i + 1, g.last), if (paw) 2.5 else 0, 0);
        }
    }
    const low = (1 - smooth(mesh.pelvis.y - p.root.y, 17, 24)) * (1 - smooth(@abs(p.root.roll), 0.2, 0.6));
    if (low > 0.02) {
        for (1..5) |i| {
            const a = groups[i].last;
            const ah = @max(0, shapes[a].height - p.root.y - 5);
            // Fade the seated fill between feet as the front paws reach
            // forward. Keep them separate even when both touch down.
            const join = if (i <= 2) low * (1 - p.fx.knead) else low;
            if (join > 0.02) for (i + 1..5) |j| {
                const b = groups[j].last;
                const bh = @max(0, shapes[b].height - p.root.y - 5);
                hull(parts[0], a, b, 0, 3.5 + 14 * (1 - join) + 1.2 * @max(ah, bh));
            };
            if (i <= 2 and mesh.up > 0.05) hull(parts[0], 5, a, 0, 14 * (1 - low * mesh.up) + 1.2 * ah + p.fx.knead);
        }
    }
    for (1..5) |i| blur(parts[i], silhouette, 2);

    const softness = 0.5 + 4.5 * (1 - low);
    var index: usize = 0;
    while (index < len) : (index += lanes) {
        const torso = samples(parts[0], index);
        const skull = samples(parts[6], index);
        // For fixed torso and radius, smoothMin increases monotonically
        // with leg distance. Only the closest leg can affect the result.
        const legs = @min(samples(parts[1], index), samples(parts[2], index), samples(parts[3], index), samples(parts[4], index));
        const ears = @min(samples(parts[7], index), samples(parts[8], index));
        const value = @min(smoothMin(torso, skull, 4), smoothMin(torso, legs, softness));
        silhouette[index..][0..lanes].* = @as(RowF, @floatCast(@min(value, smoothMin(skull, ears, 2))));
    }
    @memset(silhouette[len..][0..padding], 30);
    @memcpy(coat[0..len], silhouette[0..len]);
    blur(silhouette, parts[8], 4);
    // Reintroduce the unblurred shape within twelve pixels of either
    // ear tip. Leave this blend in f64 until the tail is merged.
    const left = sk.project(mesh.earL.tip);
    const r = sk.project(mesh.earR.tip);
    var init: V = undefined;
    inline for (0..lanes) |i| init[i] = xAt(i);
    const x_limit = splat(xAt(width));
    for (0..height) |row| {
        const y = yAt(row);
        const ly = sq(y - left.y);
        const ry = sq(y - r.y);
        var x = init;
        var col: usize = 0;
        while (col < width) : ({
            col += lanes;
            x += splat(lanes * step_px);
        }) {
            const i = row * width + col;
            const slot = silhouette[i..][0..lanes];
            var dist = samples(silhouette, i);
            if (@min(ly, ry) < 144) {
                const lx = x - splat(left.x);
                const rx = x - splat(r.x);
                const d2 = @min(lx * lx + splat(ly), rx * rx + splat(ry));
                if (@reduce(.Or, d2 < splat(144))) {
                    const t = @min(splat(1), @max(splat(0), (@sqrt(d2) - splat(4)) / splat(8)));
                    const original = samples(coat, i);
                    dist = @select(f64, d2 < splat(144), original + (dist - original) * (t * t * (splat(3) - splat(2) * t)), dist);
                }
            }
            const next: RowF = @floatCast(smoothMin(dist, samples(parts[5], i), 5));
            slot.* = @select(f32, x < x_limit, next, slot.*);
        }
    }
    blur(silhouette, parts[8], 1);
    return true;
}
fn paintCoat(mesh: *const sk.Mesh, keep_depths: bool) void {
    if (keep_depths) head_plane = sk.project(mesh.head).depth;
    const axes = mesh.headAxes;
    const sides = axes.y.cross(axes.z);
    const up = axes.z.cross(axes.x);
    const front = axes.x.cross(axes.y);
    const head_scale = axes.x.dot(sides);
    const forward = mesh.chest.sub(mesh.pelvis).unit();
    const side = mesh.back.cross(forward).unit();
    var knees: [4]Vec = undefined;
    for (mesh.legs, 0..) |leg, i| knees[i] = leg.knee.sub(leg.paw).unit();
    // Find the visible fur one row at a time. An ellipsoid can only
    // contribute inside its projected bounds. Preserve draw order on ties.
    const Span = struct { first: usize, end: usize };
    var spans: [shapes.len]Span = undefined;
    for (shapes[0..count], 0..) |*s, k| {
        const radius = @sqrt(s.xx);
        spans[k] = .{
            .first = @intFromFloat(std.math.clamp(@floor((s.x - radius - gx) / step_px), 0, num(width))),
            .end = @intFromFloat(std.math.clamp(@ceil((s.x + radius - gx) / step_px) + 1, 0, num(width))),
        };
    }

    const Part = @Vector(lanes, u8);
    const zero: V = @splat(0);
    var xs: [max_side + lanes]f64 = undefined;
    for (&xs, 0..) |*x, i| x.* = xAt(i);
    @memset(coat[0 .. width * height], -3);
    for (0..height) |row| {
        const y = yAt(row);
        var depths: [max_side + lanes]f64 = @splat(-1e9);
        var owners: [max_side + lanes]u8 = @splat(9);
        for (shapes[0..count], spans[0..count]) |*s, span| {
            const dy = y - s.y;
            if (sq(dy) > s.yy + 1e-6) continue;
            var col = span.first;
            while (col < span.end) : (col += lanes) {
                const x: V = xs[col..][0..lanes].*;
                const dx = x - splat(s.x);
                const inside = splat(1) - (dx * dx * splat(s.inv_x) + splat(2) * dx * splat(dy) * splat(s.inv_xy) + splat(dy * dy * s.inv_y));
                const z = splat(s.z) + dx * splat(s.slope_x) + splat(dy * s.slope_y) + @sqrt(@max(zero, inside) * splat(s.range));
                const prev: V = depths[col..][0..lanes].*;
                const circle = dx * dx + splat(dy * dy) <= splat(s.xx + s.yy);
                const nearer: @Vector(lanes, bool) = @bitCast(laneMask(x < splat(xs[span.end])) & laneMask(circle) & laneMask(inside > zero) & laneMask(z > prev));
                depths[col..][0..lanes].* = @select(f64, nearer, z, prev);
                owners[col..][0..lanes].* = @select(u8, nearer, @as(Part, @splat(@intCast(s.part))), owners[col..][0..lanes].*);
            }
        }
        if (keep_depths) {
            for (front_depths[row * width ..][0..width], depths[0..width]) |*dest, z| dest.* = @floatCast(z);
        }
        for (0..width) |col| {
            const i = row * width + col;
            const part = owners[col];
            if (part > 6 or part == 5 or silhouette[i] > 2) continue;
            const x = xAt(col);
            const best = depths[col];
            const pt = v(x, best * h - y * co, best * co + y * h);
            const white = switch (part) {
                6 => blk: {
                    const offset = pt.sub(mesh.head);
                    const across = @abs(offset.dot(sides) / head_scale + 0.6);
                    const high = offset.dot(up) / head_scale;
                    const face = offset.dot(front) / head_scale;
                    const triangle = @min(8.5, (19 - high) * 0.53);
                    const blaze = @min(triangle - across, face - 6.5);
                    const muzzle = @min(0.2 - 0.24 * across - 0.008 * sq(across) - high, face - 4.5);
                    break :blk @max(blaze, muzzle);
                },
                0 => blk: {
                    const offset = pt.sub(mesh.chest);
                    const along = offset.dot(forward);
                    const across = offset.dot(side);
                    const back = offset.dot(mesh.back);
                    const bib = mix(8.5, 15.5, smooth(along, -17, 4));
                    break :blk @min(bib - @abs(across), along + 3 - 0.035 * sq(across) - 0.45 * back, 2.5 - back);
                },
                1...4 => 3.5 - pt.sub(mesh.legs[part - 1].paw).dot(knees[part - 1]),
                else => continue,
            };
            coat[i] = @floatCast(std.math.clamp(white, -3, 3));
        }
    }
    blur(coat, parts[8], 4);
}

// Marching squares stores one successor per oriented edge. Chaining those
// edges preserves holes (for example between the paws) under nonzero fill.
// Following a chain clears every link in it, including incomplete contours.
// After the coat pass the contour links and clipping mask occupy the
// two ear grids and the tail grid.
fn crossings(field: []const f32, i: usize, threshold: f32) u16 {
    const Row = @Vector(16, f32);
    const levels: Row = @splat(threshold);
    const top: Row = field[i..][0..16].*;
    const bottom: Row = field[i + width ..][0..16].*;
    const next_top: Row = field[i + 1 ..][0..16].*;
    const next_bottom: Row = field[i + width + 1 ..][0..16].*;
    const a: u16 = @bitCast(top < levels);
    const b: u16 = @bitCast(bottom < levels);
    const c: u16 = @bitCast(next_top < levels);
    const d: u16 = @bitCast(next_bottom < levels);
    return (a ^ b) | (a ^ c) | (b ^ d);
}
fn trace(c: *Canvas, field: []const f32, level: f64, passes: usize, rim: ?Group) void {
    const workspace = @import("canvas.zig").beginContour();
    const points = &workspace.points;
    const smooth_points = &workspace.temp;
    var start: usize = width * height * 2;
    var end: usize = 0;
    // Round up so the vector test exactly matches comparing f32 to f64.
    const rounded: f32 = @floatCast(level);
    const threshold = if (rounded < level) std.math.nextAfter(f32, rounded, std.math.inf(f32)) else rounded;
    for (0..height - 1) |y| {
        const row_end = (y + 1) * width - 1;
        var col = y * width;
        while (col < row_end) : (col += 16) {
            const left = row_end - col;
            var live = crossings(field, col, threshold);
            if (live == 0) continue;
            if (left < 16) live &= (@as(u16, 1) << @intCast(left)) - 1;
            // Only this block and the cells immediately below it can
            // receive links. Skip untouched rows when chaining edges.
            start = @min(start, col * 2);
            end = (col + @min(16, left) + width) * 2;
            while (live != 0) : (live &= live - 1) {
                const i = col + @ctz(live);
                const pattern: u4 = @as(u4, @intFromBool(field[i] < level)) |
                    (@as(u4, @intFromBool(field[i + 1] < level)) << 1) |
                    (@as(u4, @intFromBool(field[i + 1 + width] < level)) << 2) |
                    (@as(u4, @intFromBool(field[i + width] < level)) << 3);
                const t: u32 = @intCast(i * 2);
                const l = t + 1;
                const r = t + 3;
                const b: u32 = @intCast((i + width) * 2);
                switch (pattern) {
                    1 => links[l] = t,
                    2 => links[t] = r,
                    3 => links[l] = r,
                    4 => links[r] = b,
                    5 => {
                        links[l] = t;
                        links[r] = b;
                    },
                    6 => links[t] = b,
                    7 => links[l] = b,
                    8 => links[b] = l,
                    9 => links[b] = t,
                    10 => {
                        links[t] = r;
                        links[b] = l;
                    },
                    11 => links[b] = r,
                    12 => links[r] = l,
                    13 => links[r] = t,
                    14 => links[t] = l,
                    else => {},
                }
            }
        }
    }
    while (start < end) : (start += 1) {
        if (start + 8 <= end) {
            const block: @Vector(8, u32) = links[start..][0..8].*;
            if (@reduce(.Or, block) == 0) {
                start += 7;
                continue;
            }
        }
        if (links[start] == 0) continue;
        var at = start;
        var n: usize = 0;
        while (links[at] != 0) {
            const i = at / 2;
            const vertical = at % 2 == 1;
            const val: f64 = field[i];
            const f = std.math.clamp((level - val) / (field[if (vertical) i + width else i + 1] - val), 0, 1);
            if (n < points.len) {
                points[n] = .{ .x = xAt(i % width) + if (vertical) 0 else f * step_px, .y = yAt(i / width) + if (vertical) f * step_px else 0 };
                n += 1;
            }
            const next = links[at];
            links[at] = 0;
            at = next;
        }
        if (n < 6) continue;
        for (0..passes) |_| {
            for (0..n) |i| {
                const a = points[if (i == 0) n - 1 else i - 1];
                const b = points[i];
                const d = points[if (i + 1 == n) 0 else i + 1];
                smooth_points[i] = .{ .x = (a.x + 2 * b.x + d.x) / 4, .y = (a.y + 2 * b.y + d.y) / 4 };
            }
            @memcpy(points[0..n], smooth_points[0..n]);
        }
        if (rim) |g| {
            // Smoothing has finished. Reuse its buffer for normals.
            shade(c, points[0..n], smooth_points[0..n], g);
            continue;
        }
        c.move((points[n - 1].x + points[0].x) / 2, (points[n - 1].y + points[0].y) / 2);
        for (points[0..n], 0..) |p, i| {
            const q = points[(i + 1) % n];
            c.quad(p.x, p.y, (p.x + q.x) / 2, (p.y + q.y) / 2);
        }
        c.close();
    }
}
var strength: [4096]f64 = undefined;
var weights: [4096]f64 = undefined;
// Each contour has at least six points. All smoothing offsets are
// within one wrap, so a single subtraction handles the seam.
fn wrap(i: usize, n: usize) usize {
    return if (i < n) i else i - n;
}
fn shade(c: *Canvas, contour: []const P, dirs: []P, g: Group) void {
    const n = contour.len;
    const head = g.part == 6;
    const skip: u16 = if (head) 0x1c0 else @as(u16, 1) << @intCast(g.part);
    var visible = false;
    for (contour, 0..) |p, i| {
        strength[i] = 0;
        const a = contour[wrap(i + n - 2, n)];
        const b = contour[wrap(i + 2, n)];
        const len = @max(1e-9, @sqrt(sq(b.x - a.x) + sq(b.y - a.y)));
        const nx = (b.y - a.y) / len;
        const ny = (a.x - b.x) / len;
        dirs[i] = .{ .x = nx, .y = ny };
        if (coat[cell(p.x + nx * 1.4, p.y + ny * 1.4)] <= 0 or coat[cell(p.x - nx * 1.4, p.y - ny * 1.4)] <= 0) continue;
        const inset: f64 = -silhouette[cell(p.x, p.y)];
        if (inset <= 0.8) continue;
        var z: f64 = 0;
        var total: f64 = 0;
        for (shapes[g.first .. g.last + 1]) |*s| {
            const dx = p.x - s.x;
            const dy = p.y - s.y;
            const d = @sqrt(dx * dx + dy * dy) - s.radius;
            if (d > 12) continue;
            const weight = @exp(-@max(0, d) / 1.5);
            z += weight * (s.z + s.slope_x * dx + s.slope_y * dy);
            total += weight;
        }
        if (total < 1e-9) continue;
        z /= total;
        const other = depth(p.x + nx * 0.6, p.y + ny * 0.6, skip);
        if (other < -1e8 or other >= z + 0.4) continue;
        strength[i] = smooth(z - other, if (head) 0.8 else 0.6, if (head) 5 else 3.6) * smooth(inset, 0.8, 2.6);
        if (strength[i] > 0) visible = true;
    }
    if (!visible) return;
    // Close short gaps and filter isolated slivers of shadow.
    for (0..6) |pass| {
        for (0..n) |i| {
            var result: f64 = if (pass < 4) strength[i] else 0;
            const start = wrap(i + n - 2, n);
            for (0..5) |j| {
                const s = strength[wrap(start + j, n)];
                result = switch (pass) {
                    0, 3 => @max(result, s),
                    1, 2 => @min(result, s),
                    else => result + s / 5,
                };
            }
            weights[i] = result;
        }
        @memcpy(strength[0..n], weights[0..n]);
    }
    var offset: usize = 0;
    while (offset < n and strength[offset] > 0.04) offset += 1;
    var i: usize = 0;
    while (i < n) {
        if (strength[wrap(offset + i, n)] <= 0.04) {
            i += 1;
            continue;
        }
        const first = i;
        var len: f64 = 0;
        var peak: f64 = 0;
        while (i < n and strength[wrap(offset + i, n)] > 0.04) : (i += 1) {
            const j = wrap(offset + i, n);
            const a = contour[j];
            const b = contour[wrap(j + 1, n)];
            len += @sqrt(sq(a.x - b.x) + sq(a.y - b.y));
            peak = @max(peak, strength[j]);
        }
        if (len <= 4 or peak <= 0.25) continue;
        for (first..i) |k| {
            const p = contour[wrap(offset + k, n)];
            if (k == first) c.move(p.x, p.y) else c.line(p.x, p.y);
        }
        var k = i;
        while (k > first) {
            k -= 1;
            const j = wrap(offset + k, n);
            const p = contour[j];
            const dist = strength[j] * @max(1.2, 1 / c.scale);
            c.line(p.x - dirs[j].x * dist, p.y - dirs[j].y * dist);
        }
        c.close();
    }
}
pub fn draw(c: *Canvas, mesh: *const sk.Mesh, outline: f64, board: ?@import("typing.zig").Board, keep_depths: bool) void {
    paintCoat(mesh, keep_depths);
    @memset(links[0 .. width * height * 2], 0);
    if (outline > 0) {
        c.begin();
        trace(c, silhouette, outline, 6, null);
        c.fill(0xf6f6f3);
        if (board) |keyboard| keyboard.drawOutline(c, outline);
    }
    c.begin();
    trace(c, silhouette, 0, 1, null);
    c.fill(0x291911);
    c.saveMask(clip_mask);
    c.clip = clip_mask;

    c.begin();
    trace(c, coat, 0, 3, null);
    c.fill(0xf4eee2);
    c.saveMask(clip_mask);
    c.begin();
    for (groups[1..7]) |g| {
        if (g.part == 5) continue;
        trace(c, parts[g.part], 0, 3, g);
    }
    c.fill(0xd2bfae);
    c.clip = null;
    if (board) |keyboard| {
        // The case passes in front of the palm as it comes around the
        // chest. Only the set-down and typing poses have paws over it.
        c.begin();
        if (keyboard.carrying) {
            const chest = shapes[5];
            c.arc(chest.x, chest.y, chest.radius, 0, 2 * std.math.pi);
        } else {
            trace(c, parts[1], 0, 1, null);
            trace(c, parts[2], 0, 1, null);
        }
        c.clipOutside(clip_mask);
        keyboard.draw(c);
        c.clip = null;
    }
}
test "procedural coat, zero-width outline, and depth" {
    defer release();
    const p = pose.sample(.sit, 0.15, -0.42);
    const mesh = sk.solve(p);
    var c = Canvas.init(1);
    try std.testing.expect(build(&mesh, &p));
    shadow(&c, &p);
    draw(&c, &mesh, 0, null, false);
    var dest: [size * size]u32 = undefined;
    @memset(&dest, 0);
    c.blit(&dest, size, 128, 164, .{ 0, 0, size, size });
    try std.testing.expect(std.mem.countScalar(u32, &dest, 0xff291911) > 400);
    try std.testing.expect(std.mem.countScalar(u32, &dest, 0xfff4eee2) > 100);
    try std.testing.expectEqual(0, std.mem.countScalar(u32, &dest, 0xfff6f6f3));
}

test "pressing spreads the loaded paw without moving the other paw" {
    defer release();
    var p = pose.sample(.knead, 0.25, -0.82);
    p.root.yaw -= 0.82;
    const mesh = sk.solve(p);
    try std.testing.expect(p.legFL.press > 0.9 and p.legFR.press == 0);
    try std.testing.expect(build(&mesh, &p));
    const loaded = shapes[groups[1].last];
    const lifted = shapes[groups[2].last];
    p.legFL.press = 0;
    try std.testing.expect(build(&mesh, &p));
    const normal = shapes[groups[1].last];
    try std.testing.expect(loaded.xx > normal.xx and loaded.yy < normal.yy);
    try std.testing.expectApproxEqAbs(normal.x, loaded.x, 0.001);
    try std.testing.expectEqualDeep(lifted, shapes[groups[2].last]);
}

test "kneading leaves room for the outline between both planted front paws" {
    defer release();
    for ([_]f64{ -0.82, 0.82 }) |yaw| {
        // Each handoff has both feet on the floor, where the seated
        // silhouette would otherwise fill the space between the pads.
        for ([_]f64{ 0.212, 0.313, 0.405, 0.491, 0.578, 0.672, 0.768 }) |t| {
            var p = pose.sample(.knead, t, yaw);
            p.root.yaw += yaw;
            const mesh = sk.solve(p);
            try std.testing.expect(build(&mesh, &p));
            const middle = sk.project(mesh.legs[0].foot.lerp(mesh.legs[1].foot, 0.5));
            try std.testing.expect(silhouette[cell(middle.x, middle.y)] > 2.35);
        }
    }
}

test "reused grids and partial vector rows preserve contours across pose changes" {
    defer release();
    var dest: [size * size]u32 = undefined;
    var first: u64 = 0;
    for ([_]pose.Clip{ .run, .sit, .sleep, .run }, 0..) |clip, i| {
        const p = pose.sample(clip, 0.37, -0.76);
        const mesh = sk.solve(p);
        var c = Canvas.init(1);
        try std.testing.expect(build(&mesh, &p));
        draw(&c, &mesh, 2.35, null, false);
        @memset(&dest, 0);
        c.blit(&dest, size, 128, 164, .{ 0, 0, size, size });
        const hash = std.hash.Wyhash.hash(0, std.mem.asBytes(&dest));
        if (i == 0) first = hash else if (clip == .run) try std.testing.expectEqual(first, hash);
        try std.testing.expect(std.mem.allEqual(u32, links[0 .. width * height * 2], 0));
        if (i == 2) {
            release();
            try std.testing.expectEqual(0, grid.len);
        }
    }
}
