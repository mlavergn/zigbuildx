const std = @import("std");
const mod = @import("module.zig");

/// One install type's directory on each OS, as `install_layout.zon` spells it.
pub const InstallPlaces = struct {
    const Self = @This();
    /// On macOS.
    macos: []const u8,
    /// On Windows.
    windows: []const u8,
    /// On Linux.
    linux: []const u8,

    /// Returns the directory for one OS.
    ///
    /// - `self`: The directories.
    /// - `os`: The OS.
    /// - Returns: Its directory, tokens unfilled, or null for an OS the layout does not cover.
    pub fn forOs(self: *const Self, os: std.Target.Os.Tag) ?[]const u8 {
        return switch (os) {
            .macos => self.macos,
            .windows => self.windows,
            .linux => self.linux,
            else => null,
        };
    }
};

/// Where each install type goes for one user, per OS: zigbuildx's
/// `install_layout.zon`.
///
/// A directory holds `{name}` (the product's name) and `{product}` (the
/// package's `product_name`), which `directory` fills in at build time, and
/// `~`, `%LOCALAPPDATA%` and `%USERPROFILE%`, which `InstallPath.resolve`
/// fills in where the program runs, since only that machine knows its user.
pub const InstallLayout = struct {
    const Self = @This();
    /// The token for the product's name.
    pub const name_token = "{name}";
    /// The token for the package's product name.
    pub const product_token = "{product}";
    /// zigbuildx's layout.
    pub const default: Self = @import("install_layout.zon");

    /// Apps people open.
    application: InstallPlaces,
    /// Commands on `PATH`.
    binary: InstallPlaces,
    /// Programs started at login.
    login: InstallPlaces,
    /// Programs started at boot.
    daemon: InstallPlaces,

    /// Returns the directory for an install type on one OS, its tokens unfilled.
    ///
    /// - `self`: The layout.
    /// - `kind`: The install type.
    /// - `os`: The target's OS.
    /// - Returns: The directory as the layout spells it, or null for an OS the layout does not cover.
    pub fn template(self: *const Self, kind: mod.InstallType, os: std.Target.Os.Tag) ?[]const u8 {
        const places = switch (kind) {
            .application => &self.application,
            .binary => &self.binary,
            .login => &self.login,
            .daemon => &self.daemon,
        };
        return places.forOs(os);
    }

    /// Returns the directory for an install type on one OS, with the product's names filled in.
    ///
    /// - `self`: The layout.
    /// - `allocator`: Owns the directory.
    /// - `kind`: The install type.
    /// - `os`: The target's OS.
    /// - `name`: The product's name, checked by `PackageInfo.problem`.
    /// - `product`: The package's product name, checked likewise.
    /// - Returns: The directory, `~`, `%LOCALAPPDATA%` and `%USERPROFILE%` still to fill in, or null for an OS the layout does not cover; allocation errors.
    pub fn directory(self: *const Self, allocator: std.mem.Allocator, kind: mod.InstallType, os: std.Target.Os.Tag, name: []const u8, product: []const u8) !?[]u8 {
        var rest = self.template(kind, os) orelse return null;
        var text: std.ArrayList(u8) = .empty;
        errdefer text.deinit(allocator);
        // One pass over the template, so a name that holds a token is written as it is.
        while (rest.len != 0) {
            if (std.mem.startsWith(u8, rest, Self.name_token)) {
                try text.appendSlice(allocator, name);
                rest = rest[Self.name_token.len..];
            } else if (std.mem.startsWith(u8, rest, Self.product_token)) {
                try text.appendSlice(allocator, product);
                rest = rest[Self.product_token.len..];
            } else {
                try text.append(allocator, rest[0]);
                rest = rest[1..];
            }
        }
        return try text.toOwnedSlice(allocator);
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "the layout places each install type for one user on each OS" {
    const allocator = std.testing.allocator;
    const layout = InstallLayout.default;
    const cases = [_]struct { mod.InstallType, std.Target.Os.Tag, []const u8 }{
        .{ .application, .macos, "~/Applications" },
        .{ .application, .windows, "%LOCALAPPDATA%\\Programs\\Hello" },
        .{ .application, .linux, "~/.local/bin" },
        .{ .binary, .macos, "~/.local/bin" },
        .{ .binary, .windows, "%USERPROFILE%\\.local\\bin" },
        .{ .binary, .linux, "~/.local/bin" },
        .{ .login, .macos, "~/Library/Application Support/Acme" },
        .{ .login, .windows, "%LOCALAPPDATA%\\Acme" },
        .{ .login, .linux, "~/.local/share/Acme" },
        .{ .daemon, .macos, "~/Library/Application Support/Acme" },
        .{ .daemon, .windows, "%LOCALAPPDATA%\\Acme" },
        .{ .daemon, .linux, "~/.local/share/Acme" },
    };
    for (cases) |case| {
        const dir = (try layout.directory(allocator, case[0], case[1], "Hello", "Acme")).?;
        defer allocator.free(dir);
        try std.testing.expectEqualStrings(case[2], dir);
    }
}

test "every directory in the layout uses only the tokens it fills in" {
    for (std.enums.values(mod.InstallType)) |kind| {
        for ([_]std.Target.Os.Tag{ .macos, .windows, .linux }) |os| {
            var rest = InstallLayout.default.template(kind, os).?;
            while (std.mem.findScalar(u8, rest, '{')) |open| {
                const close = std.mem.findScalarPos(u8, rest, open, '}') orelse return error.UnclosedToken;
                const token = rest[open .. close + 1];
                try std.testing.expect(std.mem.eql(u8, token, InstallLayout.name_token) or std.mem.eql(u8, token, InstallLayout.product_token));
                rest = rest[close + 1 ..];
            }
        }
    }
}

test "the layout covers only macOS, Windows and Linux" {
    const allocator = std.testing.allocator;
    for (std.enums.values(mod.InstallType)) |kind| {
        for ([_]std.Target.Os.Tag{ .freebsd, .ios, .tvos, .wasi, .freestanding }) |os| {
            try std.testing.expectEqual(null, try InstallLayout.default.directory(allocator, kind, os, "Hello", "Acme"));
        }
    }
}

test "directory writes a name that holds a token as it is" {
    const allocator = std.testing.allocator;
    const dir = (try InstallLayout.default.directory(allocator, .application, .windows, "a{product}b", "Acme")).?;
    defer allocator.free(dir);
    try std.testing.expectEqualStrings("%LOCALAPPDATA%\\Programs\\a{product}b", dir);
}
