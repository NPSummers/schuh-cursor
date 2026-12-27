//! Shared settings and welcome panels, rendered into the native window's BGRA
//! surface. A single layout pass supplies geometry for painting, pointer hit
//! testing, keyboard focus, menu placement and scrolling.
const std = @import("std");
const prefs = @import("preferences.zig");
const fonts = @import("text.zig");
const render = @import("render.zig");
const music = @import("music.zig");
const poses = @import("pose.zig");

pub const Kind = enum { closed, intro, settings };
pub const Event = enum { down, up, move, scroll, close, escape, tab, enter, left, right, up_key, down_key };
pub var kind: Kind = .closed;
pub var restart_requested = false;

pub const min_width = 570;
pub const min_height = 460;
const default_width = 720;
const default_height = 622;
const max_content_width = 740;
const windows_scroll = @import("builtin").os.tag == .windows;
const scrollbar_width = 15;
const intro_width = 460;
const intro_height = 338;
const header = 48;
const margin = 18;
const row_height = 50;
const sidebar_width = 202;
const mac = @import("builtin").os.tag == .macos;
var settings_width: i32 = default_width;
var settings_height: i32 = default_height;
var group_left: i32 = margin;
var group_width: i32 = default_width - 2 * margin;
var right: i32 = default_width - margin - 15;
const preview_height = 134;
const sound_indices = [_]usize{ 0, 1, 7, 3, 4, 6 };
const Actions = [prefs.actions.len][]const u8;
const sounds = [sound_indices.len][]const u8{ "Meows", "Paw taps", "Keyboard clicks", "Purring", "Rolling", "Sleep" };
const actions: Actions = .{ "Follow cursor", "Run", "Left paw", "Right paw", "Both paws", "Roll", "Purr and turn", "Spin and fall", "Rest", "Typing" };
const action_previews = [_][]const u8{ "walk", "run", "pawLeft", "pawRight", "pawBoth", "roll", "purr360", "spinFall", "sleep", "typing" };
const Category = enum { general, appearance, actions, sound, music };
const categories = std.enums.values(Category);
const sidebar_names = [categories.len][]const u8{ "General", "Appearance", "Actions", "Sound", "Music" };
const sidebar_colors = [categories.len]u32{ 0xff86878f, 0xff201f23, 0xff2689ed, 0xffff385d, 0xffad55dd };
const suggestions = [_][]const u8{ "Spotify", if (@import("builtin").os.tag == .linux) "Firefox" else "Apple Music", "VLC" };
const search_box = Rect{ .x = 10, .y = 48, .w = sidebar_width - 20, .h = 28 };
const clear_box = Rect{ .x = search_box.x + search_box.w - 24, .y = search_box.y, .w = 24, .h = search_box.h };

fn sidebarRect(index: usize) Rect {
    return .{ .x = 9, .y = 93 + @as(i32, @intCast(index)) * 36, .w = sidebar_width - 18, .h = 34 };
}

const Clip = struct { id: []const u8, label: []const u8 };
const clips = [prefs.demo_count]Clip{
    .{ .id = "idle", .label = "Idle" },               .{ .id = "sit", .label = "Sit" },
    .{ .id = "walk", .label = "Walk" },               .{ .id = "run", .label = "Run" },
    .{ .id = "pawLeft", .label = "Left paw" },        .{ .id = "pawRight", .label = "Right paw" },
    .{ .id = "pawBoth", .label = "Both paws" },       .{ .id = "meow", .label = "Meow" },
    .{ .id = "roll", .label = "Roll" },               .{ .id = "purr360", .label = "Purr and turn" },
    .{ .id = "spinFall", .label = "Spin and fall" },  .{ .id = "stretch", .label = "Stretch" },
    .{ .id = "lieDown", .label = "Lie down" },        .{ .id = "sleep", .label = "Sleep" },
    .{ .id = "wake", .label = "Wake up" },            .{ .id = "typing", .label = "Typing" },
    .{ .id = "pounce", .label = "Pounce" },           .{ .id = "groom", .label = "Paw wash" },
    .{ .id = "groomTurn", .label = "Turn to groom" }, .{ .id = "groomDeep", .label = "Full turn wash" },
    .{ .id = "knead", .label = "Make biscuits" },
};

const State = struct {
    scroll: i32 = 0,
    focus: ?usize = null,
    keyboard: bool = false,
    drag: ?Control = null,
    thumb_offset: ?i32 = null,
    mouse_x: i32 = -1,
    mouse_y: i32 = -1,
    clip: usize = 2,
    started: ?u64 = null,
    highlighted: ?usize = null,
    category: Category = .general,
    sidebar_focus: bool = false,
    dirty: bool = true,
    last_draw: u64 = 0,
    last_mute: bool = false,
    last_wearing: bool = false,
    last_reduced_motion: bool = false,
    animation_area: ?Rect = null,
    search: [48]u8 = undefined,
    search_len: usize = 0,
    search_active: bool = false,
    app: [prefs.music_name_capacity]u8 = undefined,
    app_len: usize = 0,
    app_error: ?[]const u8 = null,
};

var ui = State{};
var pixels: []u32 = &.{};

fn setSize(w: i32, h: i32) void {
    settings_width = w;
    settings_height = h;
    updateWidth(Layout.create().limit);
}

fn updateWidth(scroll_limit: i32) void {
    const viewport = settings_width - sidebar_width - @as(i32, if (windows_scroll and scroll_limit > 0) scrollbar_width else 0);
    const content = @min(viewport, max_content_width);
    group_left = sidebar_width + @divTrunc(viewport - content, 2) + margin;
    group_width = content - 2 * margin;
    right = group_left + group_width - 15;
}

// Only a visible panel needs a backing store. Hosts assume dimensions()
// always describes a complete drawable surface, even if a resize fails.
fn ensurePixels(count: usize) bool {
    const shrinking = count < pixels.len / 3;
    if (count <= pixels.len and !shrinking) return true;
    const capacity = if (shrinking) count else @max(count, pixels.len + pixels.len / 4);
    const next = std.heap.page_allocator.alloc(u32, capacity) catch return shrinking;
    std.heap.page_allocator.free(pixels);
    pixels = next;
    return true;
}

pub fn resize(width: i32, height: i32) void {
    if (kind != .settings) return;
    const w = @max(min_width, width);
    const h = @max(min_height, height);
    if (w == settings_width and h == settings_height) return;
    const count: usize = @intCast(std.math.mul(i32, w, h) catch return);
    if (!ensurePixels(count)) return;
    setSize(w, h);
    ui.dirty = true;
    ui.thumb_offset = null;
    const doc = Layout.create();
    ui.scroll = @min(ui.scroll, doc.limit);
    if (ui.keyboard and ui.focus != null) doc.reveal(ui.focus.?);
}

pub fn deinit() void {
    std.heap.page_allocator.free(pixels);
    pixels = &.{};
    fonts.deinit();
    render.releasePreview();
    kind = .closed;
    setSize(default_width, default_height);
}

pub fn show(next: Kind) void {
    if (ui.drag != null) prefs.save();
    if (next != .settings) deinit();
    ui = .{ .clip = if (prefs.demo_clip < clips.len) prefs.demo_clip else 2 };
    kind = next;
    const size = dimensions();
    if (!ensurePixels(@intCast(size.width * size.height))) return deinit();
    if (next == .settings) updateWidth(Layout.create().limit);
}

pub fn dimensions() struct { width: i32, height: i32 } {
    return switch (kind) {
        .intro => .{ .width = intro_width, .height = intro_height },
        .settings => .{ .width = settings_width, .height = settings_height },
        .closed => .{ .width = 0, .height = 0 },
    };
}

const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    fn contains(self: Rect, x: i32, y: i32) bool {
        return x >= self.x and x < self.x + self.w and y >= self.y and y < self.y + self.h;
    }
    fn hovered(self: Rect) bool {
        return ui.highlighted == null and self.contains(ui.mouse_x, ui.mouse_y);
    }
    fn inset(self: Rect, n: i32) Rect {
        return .{ .x = self.x + n, .y = self.y + n, .w = self.w - 2 * n, .h = self.h - 2 * n };
    }
};

const Control = enum {
    sit_delay,
    timeout,
    pounce_chance,
    groom_chance,
    knead_chance,
    outline,
    max_speed,
    replay,
    volume,
    mute,
    sound,
    animation,
    action,
    headphones,
    add_app,
    remove_app,
    suggest_app,

    fn isToggle(self: Control) bool {
        return switch (self) {
            .mute, .sound, .action, .headphones => true,
            else => false,
        };
    }

    fn isChance(self: Control) bool {
        return self == .pounce_chance or self == .groom_chance or self == .knead_chance;
    }

    fn steps(self: Control) i32 {
        return switch (self) {
            .sit_delay => 599,
            .timeout => 119,
            .outline => 80,
            .max_speed => @divExact(prefs.max_speed_limit - prefs.min_speed, prefs.speed_step),
            .volume, .pounce_chance, .groom_chance, .knead_chance => 100,
            else => 0,
        };
    }
    fn step(self: Control) i32 {
        return switch (self) {
            .sit_delay => prefs.sit_delay - 1,
            .timeout => @divTrunc(prefs.timeout - 5, 5),
            .pounce_chance => prefs.pounce_chance,
            .groom_chance => prefs.groom_chance,
            .knead_chance => prefs.knead_chance,
            .outline => @intFromFloat(@round(prefs.outline * 20)),
            .max_speed => @divTrunc(prefs.max_speed - prefs.min_speed, prefs.speed_step),
            .volume => prefs.volume,
            else => unreachable,
        };
    }
    fn setStep(self: Control, index: i32) void {
        const n = std.math.clamp(index, 0, self.steps());
        switch (self) {
            .sit_delay => prefs.sit_delay = 1 + n,
            .timeout => prefs.timeout = 5 + 5 * n,
            .pounce_chance => prefs.pounce_chance = n,
            .groom_chance => prefs.groom_chance = n,
            .knead_chance => prefs.knead_chance = n,
            .outline => prefs.outline = @as(f32, @floatFromInt(n)) / 20,
            .max_speed => prefs.max_speed = prefs.min_speed + prefs.speed_step * n,
            .volume => prefs.volume = n,
            else => unreachable,
        }
    }
    fn track(self: Control) struct { left: i32, width: i32 } {
        const reserved: i32 = if (self == .sit_delay or self == .timeout) 236 else 214;
        const width = @min(200, group_width - reserved);
        if (self == .outline) return .{ .left = group_left + 16, .width = group_width - 146 };
        if (self.isChance()) return .{ .left = group_left + 16, .width = group_width - 116 };
        if (self == .volume) return .{ .left = right - width - 24, .width = width };
        return .{ .left = right - width, .width = width };
    }
    fn knob(self: Control, travel: i32) i32 {
        // Give the first few seconds of a ten-minute track enough space
        // for precise pointer control. Arrow keys always move one second.
        if (self == .sit_delay) {
            const fraction = @log(@as(f64, @floatFromInt(prefs.sit_delay))) / @log(600.0);
            return @intFromFloat(@round(fraction * @as(f64, @floatFromInt(travel))));
        }
        return @divTrunc(travel * self.step() + @divTrunc(self.steps(), 2), self.steps());
    }
    fn slide(self: Control, x: i32) void {
        const line = self.track();
        const travel = line.width - 19;
        const offset = std.math.clamp(x - line.left - 9, 0, travel);
        if (self == .sit_delay) {
            const fraction = @as(f64, @floatFromInt(offset)) / @as(f64, @floatFromInt(travel));
            return self.setStep(@intFromFloat(@round(@exp(fraction * @log(600.0))) - 1));
        }
        self.setStep(@divTrunc(offset * self.steps() + @divTrunc(travel, 2), travel));
    }
};

const Row = struct {
    control: Control,
    index: usize,
    label: []const u8,
    top: i32,

    fn height(self: Row) i32 {
        return switch (self.control) {
            .outline => 106,
            .action => 52,
            .headphones, .sit_delay, .timeout => 58,
            .pounce_chance, .groom_chance, .knead_chance => 78,
            .add_app => if (ui.app_error == null) 54 else 72,
            .remove_app, .suggest_app => 42,
            else => row_height,
        };
    }

    fn center(self: Row) i32 {
        return self.top - ui.scroll + @divTrunc(self.height(), 2);
    }

    fn sliderY(self: Row) i32 {
        const offset: i32 = switch (self.control) {
            .outline => 14,
            .pounce_chance, .groom_chance, .knead_chance => 20,
            else => 0,
        };
        return self.center() + offset;
    }

    fn caption(self: Row) []const u8 {
        return switch (self.control) {
            .sit_delay => "Mouse idle time",
            .timeout => "Starts when seated.",
            .pounce_chance => "One try per sit to catch the cursor.",
            .groom_chance => "Only if the cat skips a pounce.",
            .knead_chance => "If he skips pouncing and grooming.",
            else => unreachable,
        };
    }

    fn target(self: Row) Rect {
        const y = self.center();
        const line = self.control.track();
        return switch (self.control) {
            .sit_delay, .timeout, .pounce_chance, .groom_chance, .knead_chance, .outline, .max_speed, .volume => .{ .x = line.left, .y = self.sliderY() - 12, .w = line.width, .h = 24 },
            .replay => .{ .x = right - 92, .y = y - 13, .w = 92, .h = 26 },
            .animation => .{ .x = right - 121, .y = y - 14, .w = 121, .h = 27 },
            .add_app => .{ .x = right - 70, .y = self.top - ui.scroll + 14, .w = 70, .h = 26 },
            .remove_app, .suggest_app => .{ .x = right - 70, .y = y - 13, .w = 70, .h = 26 },
            else => .{ .x = group_left + 1, .y = self.top - ui.scroll, .w = group_width - 2, .h = self.height() },
        };
    }

    fn appField(self: Row) Rect {
        return .{ .x = group_left + 15, .y = self.target().y - 1, .w = group_width - 110, .h = 28 };
    }

    fn active(self: Row) bool {
        return switch (self.control) {
            .mute => prefs.muted,
            .sound => prefs.sounds[self.index],
            .action => prefs.actions[self.index],
            .headphones => prefs.music_enabled,
            else => unreachable,
        };
    }
};

const Group = struct { title: []const u8, top: i32, height: i32 = 0 };

fn appSelected(name: []const u8) bool {
    if (prefs.music_apps.len == 0) return false;
    var selected: [prefs.max_music_apps][]const u8 = undefined;
    for (0..prefs.music_apps.len) |i| selected[i] = prefs.music_apps.name(i);
    return music.matches(selected[0..prefs.music_apps.len], name);
}

// All coordinates in the layout are document coordinates. Only the final
// placement of a row or group applies the scroll offset.
const Layout = struct {
    rows: [11 + sounds.len + actions.len + 3 + prefs.max_music_apps + suggestions.len]Row = undefined,
    count: usize = 0,
    groups: [11]Group = undefined,
    group_count: usize = 0,
    cursor: i32 = header + 4,
    preview: ?i32 = null,
    music_demo: bool = false,
    limit: i32 = 0,

    fn section(self: *Layout, category: Category, name: []const u8, control: Control, label: []const u8, index: usize) void {
        const category_name = sidebar_names[@intFromEnum(category)];
        const query = std.mem.trim(u8, ui.search[0..ui.search_len], " ");
        if (query.len == 0) {
            if (category != ui.category) return;
        } else if (std.ascii.indexOfIgnoreCase(category_name, query) == null and
            std.ascii.indexOfIgnoreCase(name, query) == null and
            std.ascii.indexOfIgnoreCase(label, query) == null and
            (control != .replay or std.ascii.indexOfIgnoreCase("Replay intro", query) == null)) return;

        // Only start a group when its first matching row is included.
        if (self.group_count == 0 or !std.mem.eql(u8, self.groups[self.group_count - 1].title, name)) {
            if (self.group_count > 0) self.cursor += 16;
            self.cursor += 21;
            self.groups[self.group_count] = .{ .title = name, .top = self.cursor };
            self.group_count += 1;
            self.cursor += 1;
        }
        const row = Row{ .control = control, .label = label, .index = index, .top = self.cursor };
        self.rows[self.count] = row;
        self.count += 1;
        self.cursor += row.height();
        if (control == .animation or (control == .headphones and self.preview == null)) {
            self.preview = self.cursor;
            self.music_demo = control == .headphones;
            self.cursor += preview_height + 14;
        }
        const group = &self.groups[self.group_count - 1];
        group.height = self.cursor + 1 - group.top;
    }
    fn create() Layout {
        var doc = Layout{};
        doc.section(.general, "Movement and rest", .max_speed, "Max speed", 0);
        doc.section(.general, "Movement and rest", .sit_delay, "Sit after", 0);
        doc.section(.general, "Movement and rest", .timeout, "Sleep after", 0);
        doc.section(.general, "While sitting", .pounce_chance, "Pounce chance", 0);
        doc.section(.general, "While sitting", .groom_chance, "Grooming chance", 0);
        doc.section(.general, "While sitting", .knead_chance, "Make biscuits", 0);
        doc.section(.general, "Getting started", .replay, "Tutorial", 0);
        doc.section(.appearance, "Outline", .outline, "Outline thickness", 0);
        doc.section(.appearance, "Preview", .animation, "Demo animation", 0);
        for (actions, 0..) |name, i| doc.section(.actions, "Enabled actions", .action, name, i);
        doc.section(.sound, "Sound effects", .volume, "Effects volume", 0);
        doc.section(.sound, "Sound effects", .mute, "Mute effects", 0);
        for (sounds, 0..) |name, i| doc.section(.sound, "Individual sounds", .sound, name, sound_indices[i]);
        if (ui.category == .music or ui.search_len > 0) {
            doc.section(.music, "Animations", .headphones, "Music headphones", 0);
            doc.section(.music, "Animations", .action, "Keyboard animation", 9);
            const full = prefs.music_apps.len == prefs.max_music_apps;
            const title = if (full) "Music apps (limit reached)" else "Music apps";
            if (!full) doc.section(.music, title, .add_app, "App name or executable", 0);
            for (0..prefs.music_apps.len) |i| doc.section(.music, title, .remove_app, prefs.music_apps.name(i), i);
            if (!full) {
                for (suggestions, 0..) |label, i| {
                    if (!appSelected(label)) doc.section(.music, "Suggestions", .suggest_app, label, i);
                }
            }
        }
        doc.limit = @max(doc.cursor + margin - settings_height, 0);
        return doc;
    }
    fn reveal(self: *const Layout, index: usize) void {
        const row = self.rows[index];
        const bottom = if (row.control == .animation or (row.control == .headphones and self.music_demo)) self.preview.? + preview_height + 14 else row.top + row.height();
        ui.scroll = std.math.clamp(ui.scroll, bottom - settings_height + 8, row.top - header - 8);
        ui.scroll = std.math.clamp(ui.scroll, 0, self.limit);
    }
    const track_top = if (windows_scroll) 18 else header + 4;
    fn trackLength() i32 {
        return settings_height - track_top - (if (windows_scroll) 18 else 4);
    }
    fn thumb(self: *const Layout) Rect {
        const track = trackLength();
        const viewport = if (windows_scroll) settings_height else track;
        const height: i32 = @intCast(@divTrunc(@as(i64, track) * viewport, viewport + self.limit));
        const offset = @divTrunc(ui.scroll * (track - height), @max(1, self.limit));
        return .{ .x = settings_width - (if (windows_scroll) 12 else 9), .y = track_top + offset, .w = if (windows_scroll) 9 else 5, .h = height };
    }
};

fn optionHeight() i32 {
    return @min(24, @divTrunc(settings_height - header - 20, @as(i32, clips.len)));
}

fn menuRect(doc: *const Layout) Rect {
    const option_height = optionHeight();
    const height: i32 = @as(i32, clips.len) * option_height + 8;
    const row = doc.rows[ui.focus.?];
    const top = row.center() - 4 - @divTrunc(option_height, 2) - @as(i32, @intCast(ui.clip)) * option_height;
    return .{ .x = right - 162, .y = std.math.clamp(top, header + 6, settings_height - height - 6), .w = 162, .h = height };
}

fn choose(clip: usize) void {
    ui.clip = clip;
    prefs.demo_clip = clip;
    prefs.save();
    ui.highlighted = null;
    ui.started = null;
}

fn popup(doc: *const Layout, event: Event, x: i32, y: i32, delta: i32) void {
    const current = ui.highlighted.?;
    switch (event) {
        .escape => ui.highlighted = null,
        .enter => choose(current),
        .tab => {
            choose(current);
            focusNext(doc, false);
        },
        .up_key, .left => ui.highlighted = current -| 1,
        .down_key, .right => ui.highlighted = @min(current + 1, clips.len - 1),
        .scroll => ui.highlighted = if (delta > 0) current -| 1 else @min(current + 1, clips.len - 1),
        .down, .move => {
            const rect = menuRect(doc).inset(4);
            if (rect.contains(x, y)) {
                const item: usize = @intCast(@divTrunc(y - rect.y, optionHeight()));
                if (event == .down) choose(item) else ui.highlighted = item;
            } else if (event == .down) ui.highlighted = null;
        },
        else => {},
    }
}

fn resetList() void {
    ui.focus = null;
    ui.scroll = 0;
    ui.thumb_offset = null;
    ui.started = null;
    ui.highlighted = null;
    ui.dirty = true;
    updateWidth(Layout.create().limit);
}

fn selectCategory(category: Category) void {
    if (ui.category != category or ui.search_len > 0) render.releasePreview();
    ui.category = category;
    ui.search_active = false;
    ui.search_len = 0;
    ui.app_len = 0;
    ui.app_error = null;
    ui.sidebar_focus = true;
    resetList();
}

fn focusNext(doc: *const Layout, reverse: bool) void {
    ui.keyboard = true;
    if (ui.search_active or (ui.focus == null and !ui.sidebar_focus and !reverse)) {
        ui.search_active = false;
        ui.sidebar_focus = true;
        return;
    }
    ui.sidebar_focus = false;
    if (doc.count == 0 or (!reverse and ui.focus == doc.count - 1)) {
        ui.search_active = true;
        ui.focus = null;
        return;
    }
    ui.focus = if (reverse) ((ui.focus orelse 0) + doc.count - 1) % doc.count else ((ui.focus orelse (doc.count - 1)) + 1) % doc.count;
    doc.reveal(ui.focus.?);
}

fn editingApp() bool {
    const index = ui.focus orelse return false;
    return Layout.create().rows[index].control == .add_app;
}

// Adding or removing a player can also move a suggestion to a new group,
// change the search results and make the scrollbar appear or disappear.
fn refreshApps(keep_input: bool) void {
    const doc = Layout.create();
    updateWidth(doc.limit);
    ui.scroll = @min(ui.scroll, doc.limit);
    if (keep_input and prefs.music_apps.len < prefs.max_music_apps) {
        doc.reveal(ui.focus.?);
    } else ui.focus = null;
    ui.dirty = true;
}

fn activate(row: Row) void {
    switch (row.control) {
        .replay => {
            prefs.intro_seen = false;
            restart_requested = true;
            show(.closed);
        },
        .mute => prefs.muted = !prefs.muted,
        .sound => prefs.sounds[row.index] = !prefs.sounds[row.index],
        .action => prefs.actions[row.index] = !prefs.actions[row.index],
        .headphones => prefs.music_enabled = !prefs.music_enabled,
        .add_app, .suggest_app => {
            const manual = row.control == .add_app;
            const name = if (manual) std.mem.trim(u8, ui.app[0..ui.app_len], " ") else row.label;
            if (appSelected(name) or !prefs.music_apps.add(name)) {
                ui.app_error = if (name.len == 0) "Enter an app name." else "This app is already in your list.";
                return refreshApps(manual);
            }
            ui.app_error = null;
            if (manual or prefs.music_apps.len == prefs.max_music_apps) ui.app_len = 0;
            refreshApps(manual);
        },
        .remove_app => {
            prefs.music_apps.remove(row.index);
            ui.app_error = null;
            refreshApps(false);
        },
        .animation => {
            ui.highlighted = ui.clip;
            return;
        },
        .sit_delay, .timeout, .pounce_chance, .groom_chance, .knead_chance, .outline, .max_speed, .volume => return,
    }
    prefs.save();
}

fn handleKey(doc: *const Layout, event: Event) void {
    ui.keyboard = true;
    if (ui.sidebar_focus and (event == .up_key or event == .down_key)) {
        const i: usize = @intFromEnum(ui.category);
        selectCategory(categories[if (event == .up_key) i -| 1 else @min(i + 1, categories.len - 1)]);
        return;
    }
    if (ui.search_active and (event == .enter or event == .down_key) and doc.count > 0) {
        ui.search_active = false;
        ui.focus = 0;
        return doc.reveal(0);
    }
    if (event == .tab or ui.focus == null) return focusNext(doc, false);
    const row = doc.rows[ui.focus.?];
    doc.reveal(ui.focus.?);
    if (event == .enter) return activate(row);
    const increase = event == .right or event == .up_key;
    if (row.control.steps() > 0) {
        row.control.setStep(row.control.step() + @as(i32, if (increase) 1 else -1));
        prefs.save();
    } else if (row.control == .animation) {
        const back = event == .left or event == .up_key;
        choose(if (back) ui.clip -| 1 else @min(ui.clip + 1, clips.len - 1));
    } else if (event == .up_key or event == .down_key) {
        focusNext(doc, event == .up_key);
    } else if (row.control.isToggle() and row.active() != increase) activate(row);
}

// Only controls with a hover state need painting as the pointer crosses
// them. Moving through otherwise static settings should leave the panel idle.
fn hoverChanged(box: Rect, x: i32, y: i32) bool {
    return box.contains(x, y) != box.contains(ui.mouse_x, ui.mouse_y);
}

fn needsHoverUpdate(x: i32, y: i32) bool {
    if (kind == .intro) return hoverChanged(introLayout().start, x, y);
    if (ui.drag != null or ui.thumb_offset != null or ui.highlighted != null) return true;
    for (categories, 0..) |_, i| if (hoverChanged(sidebarRect(i), x, y)) return true;
    const doc = Layout.create();
    if (windows_scroll and doc.limit > 0 and hoverChanged(doc.thumb(), x, y)) return true;
    for (doc.rows[0..doc.count]) |row| {
        if (!row.control.isToggle() and row.control.steps() == 0 and hoverChanged(row.target(), x, y)) return true;
    }
    return false;
}

pub fn handle(event: Event, x: i32, y: i32, delta: i32) void {
    if (kind == .closed) return;
    if (event == .move and !needsHoverUpdate(x, y)) {
        ui.mouse_x = x;
        ui.mouse_y = y;
        return;
    }
    ui.dirty = true;
    if (event == .move or event == .down) {
        ui.mouse_x = x;
        ui.mouse_y = y;
    }
    if (kind == .intro) {
        if (event == .close or event == .escape) return show(.closed);
        if (event == .enter or (event == .down and introLayout().start.contains(x, y))) {
            prefs.intro_seen = true;
            prefs.save();
            show(.closed);
        } else if (event == .tab) ui.keyboard = true;
        return;
    }
    if (event == .escape and editingApp()) {
        ui.app_error = null;
        ui.app_len = 0;
        return refreshApps(false);
    }
    if (event == .escape and ui.highlighted == null and (ui.search_active or ui.search_len > 0)) {
        ui.search_len = 0;
        ui.search_active = false;
        return resetList();
    }
    if (event == .close or (event == .escape and ui.highlighted == null)) return show(.closed);
    const doc = Layout.create();
    if (ui.highlighted != null) return popup(&doc, event, x, y, delta);
    switch (event) {
        .up => {
            if (ui.drag != null) prefs.save();
            ui.drag = null;
            ui.thumb_offset = null;
        },
        .move => {
            if (ui.drag) |slider| slider.slide(x);
            if (ui.thumb_offset) |offset| {
                const length = Layout.trackLength() - doc.thumb().h;
                if (length > 0) ui.scroll = @divTrunc(std.math.clamp(y - Layout.track_top - offset, 0, length) * doc.limit, length);
            }
        },
        .scroll => {
            if (ui.drag == null and ui.thumb_offset == null) ui.scroll = std.math.clamp(ui.scroll - @divTrunc(delta, 4), 0, doc.limit);
        },
        .down => {
            ui.keyboard = false;
            if (y < 0 or y >= settings_height) return;
            ui.search_active = search_box.contains(x, y);
            ui.sidebar_focus = false;
            if (ui.search_active) {
                ui.focus = null;
                if (clear_box.contains(x, y) and ui.search_len > 0) {
                    ui.search_len = 0;
                    resetList();
                }
                return;
            }
            if (x < sidebar_width) {
                for (categories, 0..) |category, i| {
                    if (sidebarRect(i).contains(x, y)) return selectCategory(category);
                }
                return;
            }
            if (doc.limit > 0 and x >= settings_width - scrollbar_width) {
                if (windows_scroll and (y < Layout.track_top or y >= settings_height - Layout.track_top)) {
                    const step: i32 = if (y < Layout.track_top) -row_height else row_height;
                    ui.scroll = std.math.clamp(ui.scroll + step, 0, doc.limit);
                    return;
                }
                if (!windows_scroll and y < header) return;
                const thumb = doc.thumb();
                if (y >= thumb.y and y < thumb.y + thumb.h) {
                    ui.thumb_offset = y - thumb.y;
                } else {
                    const page = settings_height - header - row_height;
                    ui.scroll = std.math.clamp(ui.scroll + @as(i32, if (y < thumb.y) -page else page), 0, doc.limit);
                }
                return;
            }
            if (y < header) return;
            for (doc.rows[0..doc.count], 0..) |row, i| {
                if (row.control == .add_app and row.appField().contains(x, y)) {
                    ui.focus = i;
                    return doc.reveal(i);
                }
                if (!row.target().contains(x, y)) continue;
                ui.focus = i;
                if (row.control.steps() > 0) {
                    ui.drag = row.control;
                    row.control.slide(x);
                } else activate(row);
                return;
            }
            ui.focus = null;
        },
        else => handleKey(&doc, event),
    }
}
const bg = 0xfff6f3f1;
const group_bg = 0xfff0ecea;
const separator = 0xffdfdbd9;
const ink = 0xff292728;
const secondary = 0xff6e6967;
const accent = 0xff8900c4;
const accent_dark = 0xff650092;

fn blend(pixel: *u32, color: u32, opacity: u32) void {
    const a = opacity + 1;
    const b = 256 - a;
    const rb = (color & 0xff00ff) * a + (pixel.* & 0xff00ff) * b;
    const g = (color & 0xff00) * a + (pixel.* & 0xff00) * b;
    pixel.* = 0xff000000 | ((rb >> 8) & 0xff00ff) | ((g >> 8) & 0xff00);
}

const Surface = struct {
    w: i32,
    h: i32,

    fn put(self: Surface, x: i32, y: i32, color: u32, opacity: u32) void {
        if (opacity == 0 or y < 0 or y >= self.h or x < 0 or x >= self.w) return;
        blend(&pixels[@intCast(y * self.w + x)], color, opacity);
    }

    fn rect(self: Surface, x: i32, y: i32, width: i32, height: i32, color: u32) void {
        if (width <= 0 or height <= 0) return;
        const l = @max(0, x);
        const r = @min(self.w, x + width);
        if (l >= r) return;
        var row: i32 = @max(0, y);
        while (row < @min(self.h, y + height)) : (row += 1)
            @memset(pixels[@intCast(row * self.w + l)..@intCast(row * self.w + r)], color);
    }

    fn rounded(self: Surface, box: Rect, radius: i32, color: u32) void {
        if (box.y >= self.h or box.y + box.h <= 0) return;
        const r = @min(radius, @divTrunc(box.w, 2), @divTrunc(box.h, 2));
        self.rect(box.x, box.y + r, box.w, box.h - 2 * r, color);
        self.rect(box.x + r, box.y, box.w - 2 * r, r, color);
        self.rect(box.x + r, box.y + box.h - r, box.w - 2 * r, r, color);
        // Only the four small corner squares need antialiasing.
        var y: i32 = 0;
        while (y < r) : (y += 1) {
            const dy: f32 = @floatFromInt(r - y);
            var x: i32 = 0;
            while (x < r) : (x += 1) {
                const dx: f32 = @floatFromInt(r - x);
                const d = @sqrt((dx - 0.5) * (dx - 0.5) + (dy - 0.5) * (dy - 0.5));
                const coverage = std.math.clamp(@as(f32, @floatFromInt(r)) + 0.5 - d, 0, 1);
                const a: u32 = @intFromFloat(coverage * 255);
                const far_x = box.x + box.w - 1 - x;
                const far_y = box.y + box.h - 1 - y;
                self.put(box.x + x, box.y + y, color, a);
                self.put(far_x, box.y + y, color, a);
                self.put(box.x + x, far_y, color, a);
                self.put(far_x, far_y, color, a);
            }
        }
    }

    fn text(self: Surface, x: i32, y: i32, value: []const u8, style: fonts.Style, color: u32, alignment: enum { left, center, right }) void {
        if (y + fonts.height / 2 <= 0 or y - fonts.height / 2 >= self.h) return;
        const mask = fonts.label(style, value);
        const origin = x - switch (alignment) {
            .left => @as(i32, 0),
            .center => @divTrunc(mask.width, 2),
            .right => mask.width,
        };
        const width: usize = @intCast(mask.width);
        for (0..fonts.height) |iy| {
            const py = y + @as(i32, @intCast(iy)) - fonts.height / 2;
            if (py < 0 or py >= self.h) continue;
            for (mask.alpha[iy * width ..][0..width], 0..) |a, ix|
                self.put(origin + @as(i32, @intCast(ix)), py, color, a);
        }
    }

    fn focusRing(self: Surface, box: Rect) void {
        self.rounded(box.inset(-4), 11, accent);
        self.rounded(box.inset(-2), 9, group_bg);
    }
    fn button(self: Surface, box: Rect, name: []const u8, primary: bool, menu: bool) void {
        const hover = box.hovered();
        const fill: u32 = if (primary) (if (hover) accent_dark else accent) else (if (hover) 0xfff1f1f1 else 0xffffffff);
        self.rounded(box, 8, if (primary) fill else 0xffd0d0d0);
        self.rounded(box.inset(1), 7, fill);
        const center = box.y + @divTrunc(box.h, 2);
        if (menu) {
            self.text(box.x + 16, center + 1, name, .body, ink, .left);
            self.chevron(box.x + box.w - 9, center, true);
        } else {
            self.text(box.x + @divTrunc(box.w, 2), center, name, .body, if (primary) 0xffffffff else ink, .center);
        }
    }
    fn toggle(self: Surface, center: i32, active: bool, focused: bool) void {
        const track = Rect{ .x = right - 38, .y = center - 11, .w = 38, .h = 22 };
        if (focused) self.focusRing(track);
        self.rounded(track, 11, if (active) accent else 0xffcccccc);
        const x = right - @as(i32, if (active) 20 else 36);
        self.rounded(.{ .x = x, .y = center - 8, .w = 18, .h = 18 }, 9, if (active) accent_dark else 0xffb5b5b5);
        self.rounded(.{ .x = x, .y = center - 9, .w = 18, .h = 18 }, 9, 0xfff5f5f5);
    }

    fn diagonal(self: Surface, x: i32, y: i32, dy: i32, length: i32, color: u32) void {
        var i: i32 = 0;
        while (i <= length) : (i += 1) {
            self.put(x + i, y + i * dy, color, 255);
            self.put(x + i, y + i * dy + 1, color, 104);
            self.put(x + i, y + i * dy - 1, color, 104);
        }
    }
    fn chevron(self: Surface, x: i32, y: i32, open: bool) void {
        const color = 0xff5c5c60;
        if (open) {
            self.diagonal(x - 4, y - 2, 1, 4, color);
            self.diagonal(x, y + 2, -1, 4, color);
        } else {
            self.diagonal(x - 2, y - 4, 1, 4, color);
            self.diagonal(x - 2, y + 4, -1, 4, color);
        }
    }

    fn speaker(self: Surface, x: i32, y: i32, loud: bool) void {
        self.rect(x, y - 2, 4, 4, ink);
        for (0..4) |i| {
            const d: i32 = @intCast(i);
            self.rect(x + 4 + d, y - 2 - d, 1, 4 + 2 * d, ink);
        }
        if (loud) {
            for (0..8) |i| {
                const dy = @as(i32, @intCast(i)) - 4;
                const a: f32 = @as(f32, @floatFromInt(dy)) + 0.5;
                for (0..7) |j| {
                    const d = @sqrt(@as(f32, @floatFromInt(j * j)) + a * a);
                    const inner = if (@abs(a) < 2.5) @abs(d - 2.8) else 2;
                    const coverage = std.math.clamp(1.07 - @min(inner, @abs(d - 5.9)), 0, 1);
                    self.put(x + 8 + @as(i32, @intCast(j)), y + dy, ink, @intFromFloat(coverage * 255));
                }
            }
        }
    }

    fn slider(self: Surface, row: Row, focused: bool) void {
        const center = row.sliderY();
        const c = row.control;
        const line = c.track();
        const offset = 9 + c.knob(line.width - 19);
        const x = line.left + offset;
        if (c == .volume) {
            self.speaker(line.left - 24, center, false);
            self.speaker(line.left + line.width + 10, center, true);
        } else {
            var buffer: [32]u8 = undefined;
            const value = sliderText(c, &buffer);
            if (c == .outline) {
                const box = Rect{ .x = right - 96, .y = row.center() - 40, .w = 96, .h = 80 };
                self.rounded(box, 8, 0xffaeb3bb);
                mini(box, "outline", 0);
                self.text(line.left + line.width - 3, center - 32, value, .body, secondary, .right);
            } else if (c.isChance()) {
                self.text(line.left + line.width - 3, row.center() - 20, value, .body, secondary, .right);
            } else self.text(line.left - 10, center, value, .body, secondary, .right);
        }
        self.rounded(.{ .x = line.left, .y = center - 2, .w = line.width, .h = 4 }, 2, 0xffcdcdcf);
        self.rounded(.{ .x = line.left, .y = center - 2, .w = offset, .h = 4 }, 2, accent);
        const knob = Rect{ .x = x - 9, .y = center - 9, .w = 19, .h = 19 };
        if (focused) self.rounded(knob.inset(-3), 13, accent);
        self.rounded(.{ .x = x - 9, .y = center - 8, .w = 19, .h = 19 }, 9, 0xffc8c8c8);
        self.rounded(knob, 9, 0xffd0d0d1);
        self.rounded(knob.inset(1), 8, if (ui.drag == c) 0xffffffff else 0xfff2f2f2);
    }

    fn mini(box: Rect, clip: []const u8, elapsed: u64) void {
        const buffer = pixels[0..@intCast(settings_width * settings_height)];
        render.mini(buffer, @intCast(settings_width), box.x, box.y, box.w, box.h, clip, elapsed, prefs.outline);
    }

    // Measuring text rasterizes a label. Bisect long app names to avoid
    // filling the font cache with every possible prefix on narrow windows.
    fn fittedName(name: []const u8, width: i32, keep_end: bool) []const u8 {
        if (fonts.label(.body, name).width <= width) return name;
        var best: []const u8 = "";
        var lo: usize = 0;
        var hi = name.len;
        while (lo + 1 < hi) {
            const len = (lo + hi) / 2;
            var split = if (keep_end) name.len - len else len;
            while (split > 0 and name[split] & 0xc0 == 0x80) split -= 1;
            const part = if (keep_end) name[split..] else name[0..split];
            if (fonts.label(.body, part).width <= width) {
                best = part;
                lo = len;
            } else hi = len;
        }
        return best;
    }

    fn appEntry(self: Surface, row: Row, focused: bool) void {
        const field = row.appField();
        const y = field.y + 14;
        const x = field.x + 9;
        if (focused) self.rounded(field.inset(-2), 9, accent);
        self.rounded(field, 7, if (focused) accent else 0xffcdcbca);
        self.rounded(field.inset(1), 6, 0xffffffff);
        const value = fittedName(ui.app[0..ui.app_len], @min(field.w - 20, 430), true);
        if (value.len == 0) {
            self.text(x, y, row.label, .body, secondary, .left);
        } else self.text(x, y, value, .body, ink, .left);
        if (focused) {
            const width = if (value.len == 0) 0 else fonts.label(.body, value).width + 2;
            self.rect(x + width - 1, y - 8, 1, 16, accent);
        }
        if (ui.app_error) |message| self.text(x, y + 27, message, .caption, 0xffae324b, .left);
        self.button(row.target(), "Add", true, false);
    }

    fn appName(self: Surface, row: Row) void {
        const x = group_left + 15;
        const max = @min(row.target().x - x - 12, 430);
        var name = row.label;
        if (fonts.label(.body, name).width > max) {
            const dots = fonts.label(.body, "...").width;
            name = fittedName(name, max - dots - 2, false);
            self.text(x + fonts.label(.body, name).width + 2, row.center(), "...", .body, ink, .left);
        }
        self.text(x, row.center(), name, .body, ink, .left);
    }

    fn drawRow(self: Surface, row: Row, index: usize) void {
        const y = row.center();
        const half = @divTrunc(row.height(), 2);
        if (y + half <= header or y - half >= self.h) return;
        const c = row.control;
        const focused = ui.keyboard and ui.focus == index;
        const box = row.target();
        const label_y = switch (c) {
            .outline => y - 18,
            .headphones, .sit_delay, .timeout => y - 8,
            .pounce_chance, .groom_chance, .knead_chance => y - 20,
            else => y,
        };
        if (c != .add_app and c != .remove_app) self.text(group_left + 15, label_y, row.label, .body, ink, .left);
        switch (c) {
            .outline, .max_speed, .volume => self.slider(row, focused),
            .sit_delay, .timeout, .pounce_chance, .groom_chance, .knead_chance => {
                self.text(group_left + 15, label_y + 18, row.caption(), .caption, secondary, .left);
                self.slider(row, focused);
            },
            .mute, .sound, .action => self.toggle(y, row.active(), focused),
            .headphones => {
                self.text(group_left + 15, y + 10, "Wear while a selected app plays.", .caption, secondary, .left);
                self.toggle(y, row.active(), focused);
            },
            .remove_app, .suggest_app => {
                if (c == .remove_app) self.appName(row);
                if (focused) self.focusRing(box);
                self.button(box, if (c == .remove_app) "Remove" else "Add", false, false);
            },
            .add_app => self.appEntry(row, ui.focus == index),
            .animation, .replay => {
                if (focused) self.focusRing(box);
                self.button(box, if (c == .animation) clips[ui.clip].label else "Replay intro", false, c == .animation);
            },
        }
    }

    fn drawScrollbar(self: Surface, doc: *const Layout) void {
        if (doc.limit == 0) return;
        const thumb = doc.thumb();
        if (!windows_scroll) {
            self.rounded(thumb, 2, if (ui.thumb_offset != null) 0xff98989b else 0xffc3c3c6);
            return;
        }
        const normal = 0xff8b8b8b;
        self.rect(settings_width - scrollbar_width, 0, scrollbar_width, settings_height, 0xfffcfcfc);
        self.rounded(thumb, 4, if (ui.thumb_offset != null or thumb.hovered()) 0xff626262 else normal);
        for (0..6) |i| {
            const radius = @min(4, @as(i32, @intCast(i)));
            const y = 6 + @as(i32, @intCast(i));
            self.rect(thumb.x + 4 - radius, y, 1 + 2 * radius, 1, normal);
            self.rect(thumb.x + 4 - radius, settings_height - 1 - y, 1 + 2 * radius, 1, normal);
        }
    }

    fn drawMenu(self: Surface, doc: *const Layout) void {
        const box = menuRect(doc);
        const option_height = optionHeight();
        var shadow = box.inset(-3);
        shadow.y += 2;
        self.rounded(shadow, 13, 0xffcfcfd0);
        self.rounded(box, 10, 0xffb9b9bb);
        self.rounded(box.inset(1), 9, 0xfffafafa);
        for (clips, 0..) |clip, i| {
            const y = box.y + 4 + @as(i32, @intCast(i)) * option_height;
            const active = ui.highlighted == i;
            if (active) self.rounded(.{ .x = box.x + 4, .y = y, .w = box.w - 8, .h = option_height }, 6, accent);
            const color: u32 = if (active) 0xffffffff else ink;
            self.text(box.x + 28, y + @divTrunc(option_height, 2), clip.label, .body, color, .left);
            if (ui.clip == i) {
                const center = y + @divTrunc(option_height, 2);
                self.diagonal(box.x + 11, center, 1, 3, color);
                self.diagonal(box.x + 14, center + 3, -1, 7, color);
            }
        }
    }
};

fn sliderText(c: Control, buf: []u8) []const u8 {
    if (c == .outline) return std.fmt.bufPrint(buf, "{d} px", .{prefs.outline}) catch unreachable;
    if (c == .max_speed) return std.fmt.bufPrint(buf, "{d} px/s", .{prefs.max_speed}) catch unreachable;
    if (c.isChance()) return std.fmt.bufPrint(buf, "{d}%", .{c.step()}) catch unreachable;
    const delay = if (c == .sit_delay) prefs.sit_delay else prefs.timeout;
    const minutes = @divTrunc(delay, 60);
    const seconds = @mod(delay, 60);
    if (minutes == 0) return std.fmt.bufPrint(buf, "{d} sec", .{seconds}) catch unreachable;
    if (seconds == 0) return std.fmt.bufPrint(buf, "{d} min", .{minutes}) catch unreachable;
    return std.fmt.bufPrint(buf, "{d}m {d}s", .{ minutes, seconds }) catch unreachable;
}

const IntroLayout = struct {
    const copy = "Move your cursor and schuh cursor follows. Drag the purple yarn with the cat. Double-click the thread to rewind it.";
    const inset = margin + 16;
    const max_width = intro_width - 2 * inset;
    lines: [8][]const u8 = undefined,
    count: usize = 0,
    start: Rect = .{ .x = inset, .y = 124, .w = 52, .h = 26 },

    // The original paragraph has a line height of 1.5 times its 13px font.
    fn offset(index: usize) i32 {
        return @intCast((index * 39 + 1) / 2);
    }

    fn wrap(width: i32) IntroLayout {
        var layout = IntroLayout{};
        var first: usize = 0;
        var word: usize = 0;
        while (word < copy.len) {
            const end = word + (std.mem.findScalar(u8, copy[word..], ' ') orelse copy.len - word);
            if (word > first and fonts.label(.body, copy[first..end]).width > width) {
                layout.lines[layout.count] = copy[first .. word - 1];
                layout.count += 1;
                first = word;
            }
            word = end + 1;
        }
        layout.lines[layout.count] = copy[first..];
        layout.count += 1;
        layout.start.y += offset(layout.count);
        layout.start.w = @max(layout.start.w, fonts.label(.body, "Start").width + 24);
        return layout;
    }
};

fn introLayout() *const IntroLayout {
    const cache = struct {
        var layout: ?IntroLayout = null;
    };
    if (cache.layout == null) cache.layout = IntroLayout.wrap(IntroLayout.max_width);
    return &cache.layout.?;
}

fn drawIntro(surface: Surface) void {
    const layout = introLayout();
    const start = layout.start;
    for ([_]u32{ 0xffff6058, 0xffffbe2f, 0xff29c941 }, 0..) |color, i| {
        surface.rounded(.{ .x = 19 + @as(i32, @intCast(i)) * 18, .y = 18, .w = 11, .h = 11 }, 5, color);
    }
    surface.text(78, 24, "schuh cursor", .title, ink, .left);
    surface.rect(0, header - 1, intro_width, 1, 0xffdadada);
    surface.rounded(.{ .x = margin, .y = header + margin, .w = intro_width - 2 * margin, .h = start.y + start.h + 16 - header - margin }, 13, group_bg);
    surface.text(39, 90, "Your desktop buddy", .heading, secondary, .left);
    for (layout.lines[0..layout.count], 0..) |line, i|
        surface.text(IntroLayout.inset, 121 + IntroLayout.offset(i), line, .body, ink, .left);
    if (ui.keyboard) surface.focusRing(start);
    surface.button(start, "Start", true, false);
}

fn categoryIcon(self: Surface, index: usize, x: i32, y: i32) void {
    const white = 0xffffffff;
    const color = sidebar_colors[index];
    self.rounded(.{ .x = x, .y = y, .w = 24, .h = 24 }, 6, color);
    switch (categories[index]) {
        .general => {
            for (0..3) |i| {
                const line = y + 6 + @as(i32, @intCast(i)) * 5;
                const knob = x + @as(i32, if (i == 1) 13 else 7);
                self.rect(x + 4, line, 16, 2, white);
                self.rounded(.{ .x = knob - 1, .y = line - 2, .w = 6, .h = 6 }, 3, color);
                self.rounded(.{ .x = knob, .y = line - 1, .w = 4, .h = 4 }, 2, white);
            }
        },
        .appearance => {
            const disc = Rect{ .x = x + 3, .y = y + 3, .w = 18, .h = 18 };
            self.rounded(disc, 9, white);
            self.rounded(disc.inset(2), 7, color);
            for (0..14) |i| {
                const dy = @as(f32, @floatFromInt(i)) - 6.5;
                self.rect(x + 12, y + 5 + @as(i32, @intCast(i)), @intFromFloat(@round(@sqrt(49 - dy * dy))), 1, white);
            }
        },
        .actions => {
            for ([_]i32{ 3, 7, 13, 17 }, 0..) |left, i| {
                const top = y + @as(i32, if (i == 0 or i == 3) 8 else 4);
                self.rounded(.{ .x = x + left, .y = top, .w = 4, .h = 5 }, 2, white);
            }
            self.rounded(.{ .x = x + 6, .y = y + 13, .w = 12, .h = 7 }, 3, white);
            self.rounded(.{ .x = x + 8, .y = y + 11, .w = 8, .h = 6 }, 3, white);
        },
        .sound => {
            self.rect(x + 4, y + 9, 4, 6, white);
            for (0..5) |i| {
                const d: i32 = @intCast(i);
                self.rect(x + 7 + d, y + 9 - d, 1, 6 + 2 * d, white);
            }
            for ([_]i32{ 3, 6 }) |radius| {
                var offset = -radius + 1;
                while (offset < radius) : (offset += 1) {
                    const dx: i32 = @intFromFloat(@round(@sqrt(@as(f32, @floatFromInt(radius * radius - offset * offset)))));
                    self.rect(x + 13 + dx, y + 12 + offset, 2, 1, white);
                }
            }
        },
        .music => {
            self.rect(x + 8, y + 6, 2, 11, white);
            self.rect(x + 16, y + 4, 2, 11, white);
            for (0..10) |i| self.rect(x + 8 + @as(i32, @intCast(i)), y + 6 - @as(i32, @intCast((i + 1) / 4)), 1, 3, white);
            self.rounded(.{ .x = x + 4, .y = y + 15, .w = 6, .h = 5 }, 2, white);
            self.rounded(.{ .x = x + 12, .y = y + 13, .w = 6, .h = 5 }, 2, white);
        },
    }
}

fn drawSidebar(self: Surface) void {
    self.rect(0, 0, sidebar_width, settings_height, 0xffede6ce);
    self.rect(sidebar_width - 1, 0, 1, settings_height, 0xffd5cdb6);
    if (!mac) self.text(17, 24, "Schuh Cursor", .title, ink, .left);
    const fill: u32 = if (ui.search_active) 0xfffdfbf6 else 0xffe1d9bf;
    if (ui.search_active) self.rounded(search_box.inset(-2), 9, accent);
    self.rounded(search_box, 7, fill);
    const ring = Rect{ .x = 18, .y = 55, .w = 11, .h = 11 };
    self.rounded(ring, 5, secondary);
    self.rounded(ring.inset(1), 4, fill);
    self.diagonal(27, 64, 1, 4, secondary);
    self.rect(0, 84, sidebar_width, 1, 0xffd5cdb6);
    var query: []const u8 = ui.search[0..ui.search_len];
    while (query.len > 0 and fonts.label(.body, query).width > clear_box.x - 43) query = query[1..];
    self.text(37, 62, if (query.len == 0) "Search" else query, .body, if (query.len == 0) secondary else ink, .left);
    if (ui.search_active) {
        const width = if (query.len == 0) 0 else fonts.label(.body, query).width + 2;
        self.rect(36 + width, 54, 1, 16, accent);
    }
    if (ui.search_len > 0) {
        self.rounded(.{ .x = clear_box.x + 4, .y = 55, .w = 14, .h = 14 }, 7, secondary);
        self.diagonal(clear_box.x + 8, 59, 1, 5, fill);
        self.diagonal(clear_box.x + 8, 64, -1, 5, fill);
    }
    for (sidebar_names, 0..) |name, i| {
        const box = sidebarRect(i);
        const selected = ui.category == categories[i] and ui.search_len == 0;
        if (selected) {
            if (ui.keyboard and ui.sidebar_focus) self.rounded(box.inset(-2), 8, accent_dark);
            self.rounded(box, 6, accent);
        } else if (box.hovered()) self.rounded(box, 6, 0xffe2d8de);
        categoryIcon(self, i, box.x + 6, box.y + 5);
        self.text(box.x + 38, box.y + 17, name, .body, if (selected) 0xffffffff else ink, .left);
    }
}

// Animated frames reuse the window bitmap. Keep each preview inside the
// scrolling viewport so it cannot paint over the sticky header.
fn includePreview(box: Rect) bool {
    const y = @max(header, box.y);
    const bottom = @min(settings_height, box.y + box.h);
    if (bottom <= y) return false;
    if (ui.animation_area) |area| {
        const x0 = @min(area.x, box.x);
        const y0 = @min(area.y, y);
        ui.animation_area = .{
            .x = x0,
            .y = y0,
            .w = @max(area.x + area.w, box.x + box.w) - x0,
            .h = @max(area.y + area.h, bottom) - y0,
        };
    } else ui.animation_area = .{ .x = box.x, .y = y, .w = box.w, .h = bottom - y };
    return true;
}

fn drawPreviews(surface: Surface, doc: *const Layout, elapsed: u64) void {
    ui.animation_area = null;
    const stride: usize = @intCast(settings_width);
    const buffer = pixels[header * stride .. @intCast(settings_width * settings_height)];
    for (doc.rows[0..doc.count]) |row| {
        var time = elapsed;
        const clip: []const u8 = switch (row.control) {
            .action => action_previews[row.index],
            .pounce_chance => "pounce",
            .knead_chance => "knead",
            .groom_chance => blk: {
                const wash: u64 = @intFromFloat(@round(poses.duration(.groom) * 1000));
                const turn: u64 = @intFromFloat(@round(poses.duration(.groomTurn) * 1000));
                time %= wash + turn;
                if (time < wash) break :blk "groom";
                time -= wash;
                break :blk "groomTurn";
            },
            else => continue,
        };
        const x = if (row.control == .action) right - 122 else right - 68;
        const box = Rect{ .x = x, .y = row.center() - 24, .w = 68, .h = 48 };
        if (!includePreview(box)) continue;
        const top = @max(header, box.y);
        surface.rect(box.x, top, box.w, box.y + box.h - top, group_bg);
        render.mini(buffer, stride, box.x, box.y - header, box.w, box.h, clip, time, prefs.outline);
    }
    if (doc.preview) |top| {
        const mid = group_left + @divTrunc(group_width, 2);
        const box = Rect{ .x = mid - 114, .y = top - ui.scroll, .w = 228, .h = preview_height };
        const clip = if (doc.music_demo) "headphones" else clips[ui.clip].id;
        if (includePreview(box)) render.preview(buffer, stride, box.x, box.y - header, box.w, box.h, clip, elapsed, prefs.outline);
    }
}

fn drawSettings(surface: Surface, now_ms: u64, previews_only: bool) void {
    const doc = Layout.create();
    if (ui.started == null) ui.started = now_ms;
    const elapsed = now_ms -| ui.started.?;
    if (previews_only) return drawPreviews(surface, &doc, elapsed);
    drawSidebar(surface);
    for (doc.groups[0..doc.group_count]) |g| {
        const top = g.top - ui.scroll;
        const box = Rect{ .x = group_left, .y = top, .w = group_width, .h = g.height };
        surface.text(group_left + 5, top - 14, g.title, .heading, secondary, .left);
        surface.rounded(box, 8, 0xffe5e0dd);
        surface.rounded(box.inset(1), 7, group_bg);
    }
    if (doc.count == 0) surface.text(group_left + 5, header + 26, "No matching settings", .body, secondary, .left);
    for (doc.rows[0..doc.count], 0..) |row, i| {
        if (i != 0 and doc.rows[i - 1].top + doc.rows[i - 1].height() == row.top)
            surface.rect(group_left + 14, row.top - ui.scroll, group_width - 28, 1, separator);
        surface.drawRow(row, i);
    }
    if (doc.preview) |top| {
        surface.rounded(.{ .x = group_left + 14, .y = top - ui.scroll, .w = group_width - 28, .h = preview_height }, 7, 0xffaeb3bb);
    }
    drawPreviews(surface, &doc, elapsed);
    surface.rect(sidebar_width, 0, settings_width - sidebar_width, header, bg);
    surface.text(group_left + 5, 24, if (ui.search_len > 0) "Search Results" else sidebar_names[@intFromEnum(ui.category)], .title, ink, .left);
    surface.drawScrollbar(&doc);
    if (ui.highlighted != null) surface.drawMenu(&doc);
}

/// The same area can limit the native window's invalidation on a Retina
/// display. User input and pop-up menus always use a complete paint.
pub fn previewArea() ?Rect {
    if (kind != .settings or ui.dirty or ui.last_mute != prefs.muted or ui.last_wearing != render.preview_wearing or ui.highlighted != null) return null;
    return ui.animation_area;
}

pub fn draw(now_ms: u64) []const u32 {
    const size = dimensions();
    const output = pixels[0..@intCast(size.width * size.height)];
    const previews_only = previewArea() != null;
    ui.dirty = false;
    ui.last_draw = now_ms;
    ui.last_mute = prefs.muted;
    ui.last_wearing = render.preview_wearing;
    ui.last_reduced_motion = render.reduced_motion;
    if (!previews_only) @memset(output, bg);
    const surface = Surface{ .w = size.width, .h = size.height };
    switch (kind) {
        .intro => drawIntro(surface),
        .settings => drawSettings(surface, now_ms, previews_only),
        .closed => {},
    }
    return output;
}

pub fn needsDraw(now_ms: u64) bool {
    if (kind == .closed) return false;
    return ui.dirty or ui.last_mute != prefs.muted or ui.last_wearing != render.preview_wearing or
        (ui.animation_area != null and (ui.last_reduced_motion != render.reduced_motion or
            (!render.reduced_motion and now_ms -| ui.last_draw >= 66)));
}

fn previousCharacter(text: []const u8) usize {
    var index = text.len -| 1;
    while (index > 0 and text[index] & 0xc0 == 0x80) index -= 1;
    return index;
}

fn appInput(character: u32) bool {
    if (character == 8 or character == 127) {
        ui.app_len = previousCharacter(ui.app[0..ui.app_len]);
    } else {
        // Exclude control keys, X11 keysyms and AppKit function keys.
        const code = if (@import("builtin").os.tag == .linux and character > 255)
            std.math.sub(u32, character, 0x01000000) catch return false
        else
            character;
        if (code < 32 or (code >= 127 and code < 160) or code > 0x10ffff) return false;
        if (mac and character >= 0xf700 and character <= 0xf8ff) return false;
        var bytes: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(@intCast(code), &bytes) catch return false;
        if (ui.app_len + len > ui.app.len) {
            ui.app_error = "App name is too long.";
            refreshApps(true);
            return true;
        }
        @memcpy(ui.app[ui.app_len..][0..len], bytes[0..len]);
        ui.app_len += len;
    }
    ui.app_error = null;
    refreshApps(true);
    return true;
}

pub fn input(character: u32) bool {
    if (kind != .settings) return false;
    if (!ui.search_active) return if (editingApp()) appInput(character) else false;
    if (character == 8 or character == 127) {
        ui.search_len -|= 1;
    } else if (character >= 32 and character <= 126) {
        if (ui.search_len == ui.search.len) return true;
        ui.search[ui.search_len] = @intCast(character);
        ui.search_len += 1;
    } else return false;
    resetList();
    return true;
}

fn clickCategory(category: Category) void {
    const rect = sidebarRect(@intFromEnum(category));
    handle(.down, rect.x + 12, rect.y + 16, 0);
    handle(.up, rect.x + 12, rect.y + 16, 0);
}

test "slider steps, capture outside the window, focus and keyboard editing" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    var doc = Layout.create();
    const y = doc.rows[2].center();
    handle(.down, Control.timeout.track().left, y, 0);
    try std.testing.expectEqual(5, prefs.timeout);
    handle(.move, 800, -10, 0);
    handle(.up, 800, -10, 0);
    try std.testing.expectEqual(600, prefs.timeout);
    handle(.left, 0, 0, 0);
    try std.testing.expectEqual(595, prefs.timeout);
    clickCategory(.appearance);
    doc = Layout.create();
    handle(.tab, 0, 0, 0);
    handle(.right, 0, 0, 0);
    try std.testing.expectEqual(@as(f32, 2.4), prefs.outline);
    handle(.down, Control.outline.track().left, doc.rows[0].sliderY(), 0);
    handle(.up, Control.outline.track().left, doc.rows[0].sliderY(), 0);
    try std.testing.expectEqual(@as(f32, 0), prefs.outline);
    clickCategory(.general);
    handle(.tab, 0, 0, 0);
    handle(.right, 0, 0, 0);
    try std.testing.expectEqual(prefs.default_speed + prefs.speed_step, prefs.max_speed);
    clickCategory(.sound);
    doc = Layout.create();
    handle(.down, Control.volume.track().left, doc.rows[0].center(), 0);
    handle(.up, Control.volume.track().left, doc.rows[0].center(), 0);
    try std.testing.expectEqual(0, prefs.volume);
}

test "timers and chance sliders fit narrow windows and support exact keyboard adjustments" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    resize(min_width, min_height);
    const doc = Layout.create();
    for (doc.rows[1..6], [_]Control{ .sit_delay, .timeout, .pounce_chance, .groom_chance, .knead_chance }) |row, control| {
        try std.testing.expectEqual(control, row.control);
        if (row.sliderY() + 12 > settings_height) handle(.scroll, right - 50, settings_height - 20, -10000);
        const track = row.target();
        const y = row.sliderY();
        try std.testing.expect(y + 12 <= settings_height);
        const caption_end = group_left + 15 + fonts.label(.caption, row.caption()).width;
        if (control == .sit_delay or control == .timeout) {
            try std.testing.expect(caption_end + 5 <= track.x - 10 - fonts.label(.body, "9m 59s").width);
        } else try std.testing.expect(caption_end + 5 <= right - 68);
        handle(.down, track.x, y, 0);
        try std.testing.expectEqual(0, control.step());
        handle(.move, track.x + track.w, y, 0);
        handle(.up, track.x + track.w, y, 0);
        try std.testing.expectEqual(control.steps(), control.step());
        handle(.left, 0, 0, 0);
        try std.testing.expectEqual(control.steps() - 1, control.step());
    }
    try std.testing.expectEqual(599, prefs.sit_delay);
    try std.testing.expectEqual(595, prefs.timeout);
    try std.testing.expectEqual(99, prefs.pounce_chance);
    try std.testing.expectEqual(99, prefs.groom_chance);
    try std.testing.expectEqual(99, prefs.knead_chance);
    const track = Control.sit_delay.track();
    for (0..10) |i| {
        Control.sit_delay.setStep(@intCast(i));
        const x = track.left + 9 + Control.sit_delay.knob(track.width - 19);
        Control.sit_delay.slide(x);
        try std.testing.expectEqual(@as(i32, @intCast(i)), Control.sit_delay.step());
    }
    handle(.down, 40, 62, 0);
    for ("pounce") |c| try std.testing.expect(input(c));
    const results = Layout.create();
    try std.testing.expectEqual(1, results.count);
    try std.testing.expectEqual(Control.pounce_chance, results.rows[0].control);
}

test "making biscuits fits the default window and its filtered preview animates" {
    defer prefs.reset();
    defer show(.closed);
    const old_motion = render.reduced_motion;
    defer render.reduced_motion = old_motion;
    render.reduced_motion = false;
    show(.settings);
    try std.testing.expectEqual(0, Layout.create().limit);
    resize(min_width, min_height);
    handle(.down, 40, 62, 0);
    for ("biscuits") |c| try std.testing.expect(input(c));
    const doc = Layout.create();
    try std.testing.expectEqual(1, doc.count);
    const row = doc.rows[0];
    try std.testing.expectEqual(Control.knead_chance, row.control);
    const first = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(draw(0)));
    const preview = previewArea().?;
    try std.testing.expect(preview.x > row.target().x + row.target().w);
    try std.testing.expect(preview.y <= row.center() and preview.y + preview.h >= row.center());
    try std.testing.expect(first != std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(draw(1000))));
}

test "max speed slider fits, tracks dragging and clamps at both ends" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    for ([_]i32{ default_width, min_width }, [_]i32{ default_height, min_height }) |width, height| {
        resize(width, height);
        const row = Layout.create().rows[0];
        const track = row.target();
        const y = row.center();
        handle(.down, track.x, y, 0);
        try std.testing.expectEqual(prefs.min_speed, prefs.max_speed);
        handle(.move, track.x + @divTrunc(track.w, 2), y, 0);
        try std.testing.expectEqual(@divExact(prefs.min_speed + prefs.max_speed_limit, 2), prefs.max_speed);
        handle(.move, settings_width + 10, y, 0);
        handle(.up, settings_width + 10, y, 0);
        handle(.right, 0, 0, 0);
        try std.testing.expectEqual(prefs.max_speed_limit, prefs.max_speed);
        var buffer: [32]u8 = undefined;
        const value = sliderText(row.control, &buffer);
        try std.testing.expectEqualStrings("1500 px/s", value);
        const label_end = group_left + 15 + fonts.label(.body, row.label).width;
        try std.testing.expect(label_end + 10 <= track.x - 10 - fonts.label(.body, value).width);
        handle(.left, 0, 0, 0);
        try std.testing.expectEqual(prefs.max_speed_limit - prefs.speed_step, prefs.max_speed);
    }
}

test "categories, scrolling and final items share layout coordinates" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    resize(min_width, min_height);
    clickCategory(.sound);
    var doc = Layout.create();
    try std.testing.expectEqual(2 + sounds.len, doc.count);
    handle(.scroll, 0, 0, -10000);
    try std.testing.expect(ui.scroll == doc.limit and doc.limit > 0);
    const sound = doc.rows[doc.count - 1];
    const enabled = sound.active();
    handle(.down, right - 18, sound.center(), 0);
    try std.testing.expect(enabled != prefs.sounds[sound_indices[sounds.len - 1]]);
    clickCategory(.actions);
    try std.testing.expectEqual(0, ui.scroll);
    doc = Layout.create();
    try std.testing.expect(doc.count == actions.len);
    handle(.scroll, 0, 0, -10000);
    try std.testing.expect(ui.scroll == doc.limit and doc.limit > 0);
    const action = doc.rows[doc.count - 1];
    const was_enabled = action.active();
    handle(.down, right - 18, action.center(), 0);
    try std.testing.expect(was_enabled != prefs.actions[actions.len - 1]);
    clickCategory(.general);
    try std.testing.expectEqual(@as(usize, 7), Layout.create().count);
}

test "search filters across categories, edits the matching action and restores the current tab" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    clickCategory(.sound);
    try std.testing.expect(!input('z'));
    handle(.down, 40, 62, 0);
    for ("TyPiNg") |c| try std.testing.expect(input(c));
    const doc = Layout.create();
    try std.testing.expectEqual(1, doc.count);
    try std.testing.expectEqualStrings("Typing", doc.rows[0].label);
    const was_enabled = doc.rows[0].active();
    handle(.enter, 0, 0, 0);
    handle(.enter, 0, 0, 0);
    try std.testing.expect(was_enabled != prefs.actions[actions.len - 1]);
    handle(.escape, 0, 0, 0);
    try std.testing.expect(kind == .settings and ui.category == .sound and ui.search_len == 0);
    try std.testing.expectEqual(2 + sounds.len, Layout.create().count);

    handle(.down, 40, 62, 0);
    for ("paw!") |c| try std.testing.expect(input(c));
    try std.testing.expectEqual(0, Layout.create().count);
    _ = draw(0);
    try std.testing.expect(input(8));
    const matches = Layout.create();
    try std.testing.expectEqual(4, matches.count);
    try std.testing.expectEqual(2, matches.group_count);
    handle(.down, clear_box.x + 10, 62, 0);
    try std.testing.expect(ui.search_active and ui.search_len == 0);
    clickCategory(.general);
    handle(.down_key, 0, 0, 0);
    try std.testing.expectEqual(Category.appearance, ui.category);
}

test "music uses the same typing setting and adds, filters and removes players" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    clickCategory(.music);
    var doc = Layout.create();
    try std.testing.expect(doc.music_demo and doc.preview != null);
    try std.testing.expectEqual(0, doc.limit);
    try std.testing.expectEqual(3 + suggestions.len, doc.count);
    _ = draw(0);
    const region = previewArea().?;
    try std.testing.expect(region.y == doc.preview and region.y + region.h >= doc.rows[1].center());
    handle(.down, right - 12, doc.rows[0].center(), 0);
    try std.testing.expect(!prefs.music_enabled);
    handle(.right, 0, 0, 0);
    try std.testing.expect(prefs.music_enabled);
    handle(.down, right - 12, doc.rows[1].center(), 0);
    clickCategory(.actions);
    const typing = Layout.create().rows[9];
    try std.testing.expect(!typing.active());
    handle(.down, right - 12, typing.center(), 0);
    clickCategory(.music);
    try std.testing.expect(doc.rows[1].active());

    const field = doc.rows[2].appField();
    handle(.down, field.x + 5, field.y + 7, 0);
    try std.testing.expect(input(0xe9));
    try std.testing.expect(input(8));
    for ("  Custom Player ") |c| try std.testing.expect(input(c));
    try std.testing.expectEqual(0, prefs.music_apps.len);
    handle(.enter, 0, 0, 0);
    try std.testing.expectEqualStrings("Custom Player", prefs.music_apps.name(0));
    try std.testing.expect(editingApp() and ui.app_len == 0);
    for ("custom-player.exe") |c| try std.testing.expect(input(c));
    handle(.down, right - 12, field.y + 7, 0);
    try std.testing.expectEqual(1, prefs.music_apps.len);
    try std.testing.expect(ui.app_error != null);
    _ = draw(200);
    handle(.escape, 0, 0, 0);
    try std.testing.expect(kind == .settings and ui.app_error == null and ui.app_len == 0);

    doc = Layout.create();
    handle(.down, right - 12, doc.rows[4].center(), 0);
    try std.testing.expectEqualStrings("Spotify", prefs.music_apps.name(1));
    handle(.down, 40, 62, 0);
    for ("SpOtIfY") |c| try std.testing.expect(input(c));
    doc = Layout.create();
    try std.testing.expectEqual(1, doc.count);
    try std.testing.expectEqual(Control.remove_app, doc.rows[0].control);
    handle(.down, group_left + 20, doc.rows[0].center(), 0);
    try std.testing.expectEqual(2, prefs.music_apps.len);
    handle(.down, right - 12, doc.rows[0].center(), 0);
    try std.testing.expectEqual(1, prefs.music_apps.len);
    try std.testing.expectEqual(Control.suggest_app, Layout.create().rows[0].control);
    handle(.escape, 0, 0, 0);
    handle(.down, field.x + 5, field.y + 7, 0);
    try std.testing.expect(input('a'));
    clickCategory(.general);
    try std.testing.expectEqual(0, ui.app_len);
}

test "full music list stays scrollable and a removal restores the app field" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    resize(min_width, min_height);
    clickCategory(.music);
    for ([_]bool{ true, false }) |end| {
        const long = "Musik播放器" ** 5;
        const fit = Surface.fittedName(long, 125, end);
        try std.testing.expect(fit.len > 0 and fit.len < long.len and std.unicode.utf8ValidateSlice(fit));
        try std.testing.expect(if (end) std.mem.endsWith(u8, long, fit) else std.mem.startsWith(u8, long, fit));
        try std.testing.expect(fonts.label(.body, fit).width <= 125);
    }
    const field = Layout.create().rows[2].appField();
    handle(.down, field.x + 4, field.y + 8, 0);
    for (0..prefs.max_music_apps) |i| {
        try std.testing.expect(input('a' + @as(u32, @intCast(i))));
        if (i == prefs.max_music_apps - 1) {
            for (1..prefs.music_name_capacity) |_| try std.testing.expect(input('W'));
            _ = draw(0);
        }
        handle(.enter, 0, 0, 0);
    }
    try std.testing.expectEqual(prefs.max_music_apps, prefs.music_apps.len);
    try std.testing.expect(!editingApp());
    const doc = Layout.create();
    try std.testing.expectEqual(Control.remove_app, doc.rows[2].control);
    handle(.scroll, 0, 0, -10000);
    try std.testing.expect(doc.limit == ui.scroll and ui.scroll > 0);
    _ = draw(400);
    try std.testing.expect(previewArea() == null);
    handle(.down, right - 16, doc.rows[doc.count - 1].center(), 0);
    try std.testing.expectEqual(prefs.max_music_apps - 1, prefs.music_apps.len);
    try std.testing.expectEqual(Control.add_app, Layout.create().rows[2].control);
    _ = draw(700);
}

test "static settings stay idle and inline action previews paint each row at the preview frame rate" {
    defer prefs.reset();
    defer show(.closed);
    const old_motion = render.reduced_motion;
    defer render.reduced_motion = old_motion;
    render.reduced_motion = false;
    show(.settings);
    clickCategory(.sound);
    handle(.move, 300, 325, 0);
    try std.testing.expect(needsDraw(0));
    _ = draw(0);
    try std.testing.expect(!needsDraw(1000));
    handle(.move, 380, 350, 0);
    try std.testing.expect(!needsDraw(1000));
    handle(.move, 30, 146, 0);
    try std.testing.expect(needsDraw(1000));
    _ = draw(1000);
    handle(.move, 45, 146, 0);
    try std.testing.expect(!needsDraw(1000));
    prefs.muted = !prefs.muted;
    try std.testing.expect(needsDraw(1001));
    _ = draw(1001);
    try std.testing.expect(!needsDraw(1500));
    clickCategory(.actions);
    const doc = Layout.create();
    const first = draw(2000);
    for (doc.rows[0..doc.count]) |row| {
        var fur_pixels: usize = 0;
        var y = row.top;
        while (y < row.top + row.height()) : (y += 1) {
            const start: usize = @intCast(y * settings_width + right - 122);
            fur_pixels += std.mem.countScalar(u32, first[start..][0..68], 0xff291911);
        }
        try std.testing.expect(fur_pixels > 10);
    }
    try std.testing.expect(!needsDraw(2065));
    try std.testing.expect(needsDraw(2066));
    const initial = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(first));
    try std.testing.expect(initial != std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(draw(3130))));
    render.reduced_motion = true;
    try std.testing.expect(needsDraw(3131));
    _ = draw(3300);
    try std.testing.expect(!needsDraw(4000));
}

test "partial animation draws match complete repaints even while scrolled" {
    defer show(.closed);
    show(.settings);
    resize(min_width, min_height);
    for ([_]Category{ .general, .actions, .appearance, .music }) |category| {
        clickCategory(category);
        try std.testing.expect(previewArea() == null);
        if (category != .appearance) handle(.scroll, 480, 300, -117);
        _ = draw(0);
        const area = previewArea().?;
        try std.testing.expect(area.y >= header and area.y + area.h <= min_height);
        try std.testing.expect(area.w <= 228);
        const partial = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(draw(1270)));
        ui.dirty = true;
        try std.testing.expectEqual(partial, std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(draw(1270))));
    }
}

test "preview menu, replay, welcome completion and dismissal" {
    defer prefs.reset();
    defer restart_requested = false;
    defer show(.closed);
    show(.settings);
    clickCategory(.appearance);
    var doc = Layout.create();
    handle(.down, right - 24, doc.rows[1].center(), 0);
    handle(.down_key, 0, 0, 0);
    handle(.enter, 0, 0, 0);
    try std.testing.expectEqualStrings("run", clips[ui.clip].id);
    handle(.enter, 0, 0, 0);
    const rect = menuRect(&doc);
    handle(.down, rect.x + 40, rect.y + rect.h - 12, 0);
    try std.testing.expectEqualStrings("knead", clips[ui.clip].id);
    show(.closed);
    show(.settings);
    clickCategory(.appearance);
    try std.testing.expectEqualStrings("knead", clips[ui.clip].id);
    handle(.down, right - 24, doc.rows[1].center(), 0);
    handle(.escape, 0, 0, 0);
    try std.testing.expect(ui.highlighted == null and kind == .settings);
    prefs.intro_seen = true;
    clickCategory(.general);
    doc = Layout.create();
    handle(.down, right - 20, doc.rows[doc.count - 1].center(), 0);
    try std.testing.expect(restart_requested and kind == .closed and !prefs.intro_seen);
    restart_requested = false;
    show(.intro);
    const start = introLayout().start;
    handle(.down, start.x + 10, start.y + 10, 0);
    try std.testing.expect(kind == .closed and prefs.intro_seen);
    prefs.intro_seen = false;
    show(.intro);
    handle(.close, 0, 0, 0);
    try std.testing.expect(kind == .closed and !prefs.intro_seen);
}

test "intro fits system font metrics and moves the start button below wrapped lines" {
    defer fonts.deinit();
    for ([_]i32{ IntroLayout.max_width, 320, 260 }) |width| {
        const layout = IntroLayout.wrap(width);
        const lines = layout.lines[0..layout.count];
        for (lines) |line| try std.testing.expect(fonts.label(.body, line).width <= width);
        const copy = try std.mem.join(std.testing.allocator, " ", lines);
        defer std.testing.allocator.free(copy);
        try std.testing.expectEqualStrings(IntroLayout.copy, copy);
        try std.testing.expect(layout.start.y > 121 + IntroLayout.offset(layout.count - 1) + 12);
        try std.testing.expect(layout.start.y + layout.start.h + 16 <= intro_height - margin);
    }
}

test "welcome, scrolling, pop-up and previews draw inside the window" {
    defer show(.closed);
    show(.intro);
    try std.testing.expectEqual(intro_width * intro_height, draw(0).len);
    show(.settings);
    clickCategory(.appearance);
    const doc = Layout.create();
    const first = draw(100);
    try std.testing.expectEqual(default_width * default_height, first.len);
    try std.testing.expect(doc.preview != null);
    try std.testing.expectEqual(@as(u32, 0xffaeb3bb), first[@intCast(doc.preview.? * settings_width + group_left + 26)]);
    handle(.down, right - 20, doc.rows[1].center(), 0);
    _ = draw(200);
    handle(.escape, 0, 0, 0);
    resize(min_width, min_height);
    clickCategory(.actions);
    handle(.scroll, 0, 0, -10000);
    const scrolled = draw(300);
    try std.testing.expectEqual(@as(u32, bg), scrolled[@intCast((header - 1) * settings_width + group_left)]);
    show(.closed);
    try std.testing.expectEqual(0, pixels.len);
    try std.testing.expectEqual(0, draw(400).len);
    show(.settings);
    try std.testing.expectEqual(default_width * default_height, draw(500).len);
}

test "resizing reflows sliders, centers content, clamps scrolling and preserves the fixed intro" {
    defer prefs.reset();
    defer show(.closed);
    show(.settings);
    resize(120, 80);
    try std.testing.expectEqual(min_width * min_height, draw(0).len);
    const narrow = Layout.create();
    handle(.down, right - 1, narrow.rows[2].center(), 0);
    handle(.up, right - 1, narrow.rows[2].center(), 0);
    try std.testing.expectEqual(600, prefs.timeout);
    clickCategory(.appearance);
    const appearance = Layout.create();
    handle(.down, right - 20, appearance.rows[1].center(), 0);
    const menu = menuRect(&appearance);
    try std.testing.expect(menu.y >= header and menu.y + menu.h <= settings_height);
    _ = draw(16);
    for ([_][]const u8{ "pounce", "groom", "groomTurn", "groomDeep", "knead" }, 16..) |id, index| {
        if (ui.highlighted == null) handle(.down, right - 20, appearance.rows[1].center(), 0);
        const popup_rect = menuRect(&appearance);
        const y = popup_rect.y + 4 + @as(i32, @intCast(index)) * optionHeight();
        handle(.down, popup_rect.x + 40, y + 10, 0);
        try std.testing.expectEqualStrings(id, clips[ui.clip].id);
        try std.testing.expectEqual(index, prefs.demo_clip);
    }
    handle(.down, right - 20, appearance.rows[1].center(), 0);
    handle(.escape, 0, 0, 0);
    clickCategory(.actions);
    handle(.scroll, 0, 0, -10000);
    try std.testing.expect(ui.scroll > 0);
    resize(1220, 920);
    try std.testing.expectEqual(1220 * 920, draw(32).len);
    try std.testing.expectEqual(0, ui.scroll);
    try std.testing.expectEqual(max_content_width - 2 * margin, group_width);
    try std.testing.expectEqual(settings_width + sidebar_width, group_width + 2 * group_left);
    clickCategory(.sound);
    const sound = Layout.create();
    handle(.down, right, sound.rows[1].center(), 0);
    try std.testing.expect(prefs.muted);
    handle(.down, settings_width - 8, header + 15, 0);
    try std.testing.expect(ui.thumb_offset == null);
    const large = pixels.len;
    resize(min_width, min_height);
    try std.testing.expect(pixels.len < large);
    show(.intro);
    resize(1220, 920);
    try std.testing.expectEqual(intro_width * intro_height, draw(64).len);
    show(.settings);
    try std.testing.expectEqual(default_width * default_height, draw(128).len);
}

test "scrollbar drag, arrow buttons and content width follow the host convention" {
    defer show(.closed);
    show(.settings);
    resize(default_width, min_height);
    clickCategory(.appearance);
    const full_width = group_width;
    clickCategory(.actions);
    const doc = Layout.create();
    const thumb = doc.thumb();
    const x = thumb.x + 2;
    try std.testing.expect(thumb.h > 0 and thumb.h < Layout.trackLength());
    try std.testing.expectEqual(full_width - (if (windows_scroll) scrollbar_width else 0), group_width);
    if (windows_scroll) {
        handle(.down, x, settings_height - 7, 0);
        try std.testing.expectEqual(row_height, ui.scroll);
        handle(.down, x, 7, 0);
        try std.testing.expectEqual(0, ui.scroll);
    }
    handle(.down, x, thumb.y + 2, 0);
    handle(.move, x, settings_height, 0);
    handle(.up, x, settings_height, 0);
    try std.testing.expectEqual(doc.limit, ui.scroll);
    resize(default_width, 800);
    try std.testing.expectEqual(full_width, group_width);
    try std.testing.expectEqual(0, ui.scroll);
}
