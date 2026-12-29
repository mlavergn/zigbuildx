const std = @import("std");

/// What `Install.resolve` and `InstallLookup.find` look up.
pub const InstallOptions = struct {
    const Self = @This();
    /// The product's name in `package.zon`'s `.products`.
    name: []const u8,
    /// The target the product is built for; its OS picks the directory.
    target: std.Build.ResolvedTarget,
};
