const std = @import("std");

/// A file placed in an app bundle under its own name.
pub const AppFile = struct {
    const Self = @This();
    /// The file.
    path: std.Build.LazyPath,
    /// Its name in the bundle directory it lands in: `libshim.dylib` in `Contents/Frameworks`.
    name: []const u8,
};
