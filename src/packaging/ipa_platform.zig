const std = @import("std");

/// The Apple platform an `.ipa` (or a Simulator `.app`) is built for: its
/// SDK name and what its bundle's `Info.plist` and asset catalog say of it.
pub const IpaPlatform = enum {
    const Self = @This();
    /// iPhone and iPad devices.
    iphoneos,
    /// The iOS Simulator.
    iphonesimulator,
    /// Apple TV devices.
    appletvos,
    /// The tvOS Simulator.
    appletvsimulator,
    /// Apple Watch devices.
    watchos,
    /// The watchOS Simulator.
    watchsimulator,

    /// Returns the platform a target builds for.
    ///
    /// - `target`: The target.
    /// - Returns: The platform, or null for a target that is not iOS, tvOS or watchOS.
    pub fn of(target: std.Target) ?Self {
        const simulator = target.abi == .simulator;
        return switch (target.os.tag) {
            .ios => if (simulator) .iphonesimulator else .iphoneos,
            .tvos => if (simulator) .appletvsimulator else .appletvos,
            .watchos => if (simulator) .watchsimulator else .watchos,
            else => null,
        };
    }

    /// Returns the SDK's name, as `xcrun --sdk` and `DTPlatformName` take it.
    ///
    /// - `self`: The platform.
    /// - Returns: `appletvos`, `iphonesimulator`, ….
    pub fn sdkName(self: Self) []const u8 {
        return @tagName(self);
    }

    /// Returns the platform as `CFBundleSupportedPlatforms` names it.
    ///
    /// - `self`: The platform.
    /// - Returns: `AppleTVOS`, `iPhoneSimulator`, ….
    pub fn bundlePlatform(self: Self) []const u8 {
        return switch (self) {
            .iphoneos => "iPhoneOS",
            .iphonesimulator => "iPhoneSimulator",
            .appletvos => "AppleTVOS",
            .appletvsimulator => "AppleTVSimulator",
            .watchos => "WatchOS",
            .watchsimulator => "WatchSimulator",
        };
    }

    /// Reports whether the platform is a Simulator, which runs an unsigned or ad hoc `.app` and takes no `.ipa`.
    ///
    /// - `self`: The platform.
    /// - Returns: `true` for a Simulator.
    pub fn isSimulator(self: Self) bool {
        return switch (self) {
            .iphonesimulator, .appletvsimulator, .watchsimulator => true,
            .iphoneos, .appletvos, .watchos => false,
        };
    }

    /// Describes why no app is built for the platform.
    ///
    /// - `self`: The platform.
    /// - Returns: The message, or null for a platform apps are built for.
    pub fn problem(self: Self) ?[]const u8 {
        return switch (self) {
            // A device's `.ipa` wraps the watch app in an iPhone app's, which is not built here.
            .watchos => "a watchOS app is built for its Simulator only (aarch64-watchos.26.0-simulator)",
            .iphoneos, .iphonesimulator, .appletvos, .appletvsimulator, .watchsimulator => null,
        };
    }

    /// Returns the OS as Apple writes it, and as `simctl` heads its devices.
    ///
    /// - `self`: The platform.
    /// - Returns: `iOS`, `tvOS` or `watchOS`.
    pub fn osName(self: Self) []const u8 {
        return switch (self) {
            .iphoneos, .iphonesimulator => "iOS",
            .appletvos, .appletvsimulator => "tvOS",
            .watchos, .watchsimulator => "watchOS",
        };
    }

    /// Returns the OS as a Zig target names it.
    ///
    /// - `self`: The platform.
    /// - Returns: `ios`, `tvos` or `watchos`.
    pub fn osTag(self: Self) []const u8 {
        return switch (self) {
            .iphoneos, .iphonesimulator => "ios",
            .appletvos, .appletvsimulator => "tvos",
            .watchos, .watchsimulator => "watchos",
        };
    }

    /// Returns the `Info.plist` lines the platform's apps have beside the
    /// others': how an iPhone or an Apple TV launches one, or that a watch's
    /// is an app of its own, with no iPhone app beside it.
    ///
    /// - `self`: The platform.
    /// - Returns: The `<key>` lines, each ended.
    pub fn plistKeys(self: Self) []const u8 {
        return switch (self) {
            .iphoneos, .iphonesimulator, .appletvos, .appletvsimulator => "    <key>UILaunchScreen</key><dict/>\n    <key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>\n",
            .watchos, .watchsimulator => "    <key>WKApplication</key><true/>\n    <key>WKWatchOnly</key><true/>\n",
        };
    }

    /// Returns `UIDeviceFamily`'s array items: 3 for Apple TV, 4 for Apple Watch, 1 and 2 for iPhone and iPad.
    ///
    /// - `self`: The platform.
    /// - Returns: The `<integer>` elements.
    pub fn deviceFamilies(self: Self) []const u8 {
        return switch (self) {
            .iphoneos, .iphonesimulator => "<integer>1</integer><integer>2</integer>",
            .appletvos, .appletvsimulator => "<integer>3</integer>",
            .watchos, .watchsimulator => "<integer>4</integer>",
        };
    }

    /// Returns the devices `actool --target-device` compiles an asset catalog for.
    ///
    /// - `self`: The platform.
    /// - Returns: The device names.
    pub fn assetDevices(self: Self) []const []const u8 {
        return switch (self) {
            .iphoneos, .iphonesimulator => &.{ "iphone", "ipad" },
            .appletvos, .appletvsimulator => &.{"tv"},
            .watchos, .watchsimulator => &.{"watch"},
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "of names the platform of iOS, tvOS and watchOS targets, device or Simulator" {
    const io = std.testing.io;
    try std.testing.expectEqual(IpaPlatform.appletvos, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .tvos })).?);
    try std.testing.expectEqual(IpaPlatform.appletvsimulator, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .tvos, .abi = .simulator })).?);
    try std.testing.expectEqual(IpaPlatform.iphoneos, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .ios })).?);
    try std.testing.expectEqual(IpaPlatform.iphonesimulator, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .ios, .abi = .simulator })).?);
    try std.testing.expectEqual(IpaPlatform.watchos, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .watchos })).?);
    try std.testing.expectEqual(IpaPlatform.watchsimulator, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .watchos, .abi = .simulator })).?);
    try std.testing.expectEqual(null, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .macos })));
}

test "the plist and actool names follow the platform" {
    try std.testing.expectEqualStrings("appletvos", IpaPlatform.appletvos.sdkName());
    try std.testing.expectEqualStrings("AppleTVOS", IpaPlatform.appletvos.bundlePlatform());
    try std.testing.expectEqualStrings("<integer>3</integer>", IpaPlatform.appletvsimulator.deviceFamilies());
    try std.testing.expectEqualStrings("tv", IpaPlatform.appletvos.assetDevices()[0]);
    try std.testing.expectEqual(@as(usize, 2), IpaPlatform.iphoneos.assetDevices().len);
    try std.testing.expect(IpaPlatform.iphonesimulator.isSimulator());
    try std.testing.expect(!IpaPlatform.appletvos.isSimulator());
    try std.testing.expectEqualStrings("watchsimulator", IpaPlatform.watchsimulator.sdkName());
    try std.testing.expectEqualStrings("WatchSimulator", IpaPlatform.watchsimulator.bundlePlatform());
    try std.testing.expectEqualStrings("<integer>4</integer>", IpaPlatform.watchos.deviceFamilies());
    try std.testing.expectEqualStrings("watch", IpaPlatform.watchos.assetDevices()[0]);
    try std.testing.expect(IpaPlatform.watchsimulator.isSimulator() and !IpaPlatform.watchos.isSimulator());
    try std.testing.expectEqualStrings("watchOS", IpaPlatform.watchos.osName());
    try std.testing.expectEqualStrings("tvos", IpaPlatform.appletvsimulator.osTag());
    try std.testing.expectEqualStrings("iOS", IpaPlatform.iphoneos.osName());
}

test "problem refuses a watch device alone" {
    for (std.enums.values(IpaPlatform)) |platform| {
        try std.testing.expectEqual(platform == .watchos, platform.problem() != null);
    }
}
