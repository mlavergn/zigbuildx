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

    /// Returns the platform a target builds for.
    ///
    /// - `target`: The target.
    /// - Returns: The platform, or null for a target that is not iOS or tvOS.
    pub fn of(target: std.Target) ?Self {
        const simulator = target.abi == .simulator;
        return switch (target.os.tag) {
            .ios => if (simulator) .iphonesimulator else .iphoneos,
            .tvos => if (simulator) .appletvsimulator else .appletvos,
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
        };
    }

    /// Reports whether the platform is a Simulator, which runs an unsigned or ad hoc `.app` and takes no `.ipa`.
    ///
    /// - `self`: The platform.
    /// - Returns: `true` for a Simulator.
    pub fn isSimulator(self: Self) bool {
        return self == .iphonesimulator or self == .appletvsimulator;
    }

    /// Reports whether the platform is tvOS.
    ///
    /// - `self`: The platform.
    /// - Returns: `true` for an Apple TV or its Simulator.
    pub fn isTv(self: Self) bool {
        return self == .appletvos or self == .appletvsimulator;
    }

    /// Returns `UIDeviceFamily`'s array items: 3 for Apple TV, 1 and 2 for iPhone and iPad.
    ///
    /// - `self`: The platform.
    /// - Returns: The `<integer>` elements.
    pub fn deviceFamilies(self: Self) []const u8 {
        return if (self.isTv()) "<integer>3</integer>" else "<integer>1</integer><integer>2</integer>";
    }

    /// Returns the devices `actool --target-device` compiles an asset catalog for.
    ///
    /// - `self`: The platform.
    /// - Returns: The device names.
    pub fn assetDevices(self: Self) []const []const u8 {
        return if (self.isTv()) &.{"tv"} else &.{ "iphone", "ipad" };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "of names the platform of iOS and tvOS targets, device or Simulator" {
    const io = std.testing.io;
    try std.testing.expectEqual(IpaPlatform.appletvos, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .tvos })).?);
    try std.testing.expectEqual(IpaPlatform.appletvsimulator, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .tvos, .abi = .simulator })).?);
    try std.testing.expectEqual(IpaPlatform.iphoneos, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .ios })).?);
    try std.testing.expectEqual(IpaPlatform.iphonesimulator, IpaPlatform.of(try std.zig.system.resolveTargetQuery(io, .{ .cpu_arch = .aarch64, .os_tag = .ios, .abi = .simulator })).?);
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
}
