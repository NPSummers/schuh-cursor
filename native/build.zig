const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const exe = b.addExecutable(.{ .name = "schuh-cursor-native", .root_module = module });
    if (target.result.os.tag == .windows) {
        const resources = b.addWriteFiles();
        module.addWin32ResourceFile(.{
            .file = resources.add("schuh.rc", "1 ICON \"icon.ico\"\n"),
            .include_paths = &.{b.path("assets")},
        });
        module.linkSystemLibrary("user32", .{});
        module.linkSystemLibrary("gdi32", .{});
        module.linkSystemLibrary("shell32", .{});
        module.linkSystemLibrary("winmm", .{});
        module.linkSystemLibrary("avrt", .{});
        module.linkSystemLibrary("ole32", .{});
        module.linkSystemLibrary("api-ms-win-core-winrt-l1-1-0", .{});
        module.linkSystemLibrary("api-ms-win-core-winrt-string-l1-1-0", .{});
        module.linkSystemLibrary("kernel32", .{});
        exe.subsystem = .Windows;
    } else if (target.result.os.tag == .linux) {
        module.linkSystemLibrary("X11", .{});
        module.linkSystemLibrary("Xi", .{});
        module.linkSystemLibrary("gtk-3", .{});
        module.linkSystemLibrary("gdk-3", .{});
        module.linkSystemLibrary("gdk_pixbuf-2.0", .{});
        module.linkSystemLibrary("gobject-2.0", .{});
        module.linkSystemLibrary("glib-2.0", .{});
        module.linkSystemLibrary("gio-2.0", .{});
        module.linkSystemLibrary("cairo", .{});
        module.linkSystemLibrary("pulse", .{});
        module.linkSystemLibrary("pulse-mainloop-glib", .{});
        module.link_libc = true;
    } else if (target.result.os.tag == .macos) {
        // Zig resolves absolute framework and library paths relative to the
        // supplied SDK sysroot when compiling a macOS deployment target.
        if (b.sysroot) |sysroot| {
            b.addSearchPrefix("/usr");
            module.addFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sysroot, "System/Library/Frameworks" }) });
        }
        module.linkFramework("AppKit", .{});
        module.linkFramework("Foundation", .{});
        module.linkFramework("CoreGraphics", .{});
        module.linkFramework("CoreText", .{});
        module.linkFramework("CoreFoundation", .{});
        module.linkFramework("AudioToolbox", .{});
        module.linkFramework("CoreAudio", .{});
        module.linkSystemLibrary("objc", .{});
        module.link_libc = true;

        // A Finder-launchable app gives Input Monitoring a stable identity
        // and starts the menu-bar buddy without a terminal or Dock window.
        const bundle = "Schuh Cursor.app/Contents/";
        const binary = b.addInstallArtifact(exe, .{
            .dest_dir = .{ .override = .{ .custom = bundle ++ "MacOS" } },
        });
        b.getInstallStep().dependOn(&binary.step);
        b.installFile("assets/Info.plist", bundle ++ "Info.plist");
        b.installFile("assets/icon.icns", bundle ++ "Resources/icon.icns");
    }
    b.installArtifact(exe);

    // Reuse the executable's link settings so font and host tests exercise
    // exactly the libraries selected for the target desktop.
    const unit_tests = b.addTest(.{ .root_module = module });
    const run_tests = b.addRunArtifact(unit_tests);
    b.step("test", "Run Schuh Cursor tests").dependOn(&run_tests.step);
}
