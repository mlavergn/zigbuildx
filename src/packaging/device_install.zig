const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What `DeviceInstall.add` installs, and where.
pub const DeviceInstallOptions = struct {
    const Self = @This();
    /// The `.ipa`, or a watch's `.app`, signed for the device
    /// (`IpaOutput.installable`); null, as a build that signs none gives,
    /// fails the step.
    ipa: ?std.Build.LazyPath,
    /// The target it was built for: an iOS, tvOS or watchOS device's.
    target: std.Build.ResolvedTarget,
    /// The device's name, UDID, ECID, serial number or CoreDevice identifier;
    /// empty for the only one of the target's platform in reach.
    device: []const u8 = "",
    /// Launch the app once it is installed, ending a copy that still runs.
    launch: bool = false,
};

/// Installs an app on an iPhone, iPad, Apple TV or Apple Watch paired with this Mac.
///
/// The device tool's `install` command does the work while the build runs,
/// with zigcoredevice's module linked in, which drives Xcode's `devicectl`
/// over USB or Wi-Fi. An app already there is upgraded and keeps its data. A
/// locked device is waited for.
pub const DeviceInstall = struct {
    const Self = @This();
    /// The command the device tool runs.
    pub const command_name = "install";
    /// The checkout the device tool links; its library imports nothing but std.
    const checkout = "zigcoredevice";

    /// Declares the step that installs the app, run every time.
    ///
    /// - `b`: The build graph.
    /// - `options`: The app and the device.
    /// - Returns: The step; it fails while the options have a problem.
    pub fn add(b: *std.Build, options: DeviceInstallOptions) *std.Build.Step {
        const platform = mod.IpaPlatform.of(options.target.result);
        if (Self.problem(b.allocator, platform, options.ipa != null, b.graph.host.result.os.tag) catch @panic("OOM")) |message| {
            return &b.addFail(message).step;
        }
        const checkouts = zigbuildx.core.Checkouts.folder(b) catch |err| std.process.fatal("cannot resolve the package root [{any}]", .{err});
        if (zigbuildx.core.Checkouts.problem(b, checkouts, &.{Self.checkout}, "device install: it links zigcoredevice from its checkout") catch @panic("OOM")) |message| {
            return &b.addFail(message).step;
        }
        const run = zigbuildx.deps.ToolArtifact.addDevice(b, checkouts);
        run.setName("install on a device");
        run.addArgs(&.{ Self.command_name, b.fmt("--platform={s}", .{platform.?.sdkName()}), b.fmt("--device={s}", .{options.device}) });
        if (platform.?.packsIpa()) {
            run.addFileArg2(options.ipa.?, .{ .prefix = "--package=" });
        } else {
            run.addDirectoryArg2(options.ipa.?, .{ .prefix = "--package=" });
        }
        if (options.launch) {
            run.addArg("--launch");
        }
        // What is on the device is outside the build.
        run.has_side_effects = true;
        return &run.step;
    }

    /// Makes the device tool's root module for the build host, with zigcoredevice to import.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkout is in, absolute.
    /// - `optimize`: How it is compiled.
    /// - Returns: The module.
    pub fn addToolModule(b: *std.Build, parent: []const u8, optimize: std.lang.Optimize) *std.Build.Module {
        const module = b.createModule(.{
            .root_source_file = b.path("src/device_tool.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        });
        module.addImport(Self.checkout, zigbuildx.core.Checkouts.addModule(b, parent, Self.checkout, optimize));
        return module;
    }

    /// Describes the first thing wrong with what is installed, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `platform`: The target's platform, or null when it is not iOS, tvOS or watchOS.
    /// - `has_ipa`: Whether the build makes an `.ipa`, or a watch's signed `.app`.
    /// - `host`: The OS the build runs on.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, platform: ?mod.IpaPlatform, has_ipa: bool, host: std.Target.Os.Tag) !?[]u8 {
        const known = platform orelse return try allocator.dupe(u8, "device install: the target is not an iOS, tvOS or watchOS device's (-Dtarget=aarch64-ios.26.0)");
        if (known.isSimulator()) {
            return try allocator.print("device install: a device runs no app built for the Simulator (-Dtarget=aarch64-{s}.26.0); Simulator.addRun runs one", .{known.osTag()});
        }
        if (!has_ipa and !known.packsIpa()) {
            return try allocator.dupe(u8, "device install: a watch installs the signed .app, which is IpaOutput.installable (IpaOutput.ipa is null for a watch); it is null too unless signed with an identity (IpaOptions.signing)");
        }
        if (!has_ipa) {
            return try allocator.dupe(u8, "device install: the build makes no app signed for a device, which takes one signed with an identity (IpaOptions.signing)");
        }
        if (host != .macos) {
            return try allocator.dupe(u8, "device install: it needs a Mac with Xcode, whose devicectl reaches the device");
        }
        return null;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "problem names what keeps an app off a device" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // The platform, whether there is an app, the host, and what the message holds.
    const cases = [_]struct { ?mod.IpaPlatform, bool, std.Target.Os.Tag, ?[]const u8 }{
        .{ .iphoneos, true, .macos, null },
        .{ .appletvos, true, .macos, null },
        .{ .watchos, true, .macos, null },
        .{ .watchsimulator, false, .macos, "aarch64-watchos.26.0" },
        .{ null, true, .macos, "not an iOS, tvOS or watchOS device's" },
        // Said before the `.ipa`, which a Simulator build never makes.
        .{ .appletvsimulator, false, .macos, "aarch64-tvos.26.0" },
        .{ .iphoneos, false, .macos, "makes no app signed" },
        // A watch's `IpaOutput.ipa` is always null, however it is signed.
        .{ .watchos, false, .macos, "IpaOutput.installable" },
        .{ .iphoneos, true, .linux, "needs a Mac" },
    };
    for (cases) |case| {
        const message = try DeviceInstall.problem(arena.allocator(), case[0], case[1], case[2]);
        if (case[3]) |expected| {
            try std.testing.expect(std.mem.find(u8, message.?, expected) != null);
        } else {
            try std.testing.expectEqual(null, message);
        }
    }
}
