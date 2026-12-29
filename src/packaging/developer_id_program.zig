const std = @import("std");

/// One macOS program `DeveloperId.add` signs, or `Pkg.add` packages.
pub const DeveloperIdProgram = struct {
    const Self = @This();
    /// The program, built for a macOS target: a plain executable, not an `.app`.
    exe: *std.Build.Step.Compile,
    /// The signature's identifier, reverse DNS (`com.example.tool`): macOS knows the program by it and the team from one version to the next, so keep it.
    identifier: []const u8,
    /// An entitlements plist signed in; null for none, which most programs need.
    entitlements: ?std.Build.LazyPath = null,
};
