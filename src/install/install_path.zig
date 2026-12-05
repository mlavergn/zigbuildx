const std = @import("std");

/// Fills in where a product installs, on the machine it runs on: the part of
/// an `InstallLayout` directory only that machine's user knows.
///
/// A program gets this file as a module from `Install.resolve` (it imports
/// only std, so it builds into any program), and the directory as a string it
/// passes its own build options: `InstallPath.resolve(allocator, builtin.os.tag,
/// environ_map, options.install_dir)`.
pub const InstallPath = struct {
    const Self = @This();

    /// Fills in a leading `~`, `%LOCALAPPDATA%` and `%USERPROFILE%`.
    ///
    /// - `allocator`: Owns the directory.
    /// - `os`: The OS it runs on: Windows' home is `USERPROFILE`, elsewhere `HOME`.
    /// - `environ_map`: The process environment.
    /// - `template`: The directory from the build (`Install.directory`).
    /// - Returns: The directory, or null when the environment names no home; allocation errors.
    pub fn resolve(allocator: std.mem.Allocator, os: std.Target.Os.Tag, environ_map: *const std.process.Environ.Map, template: []const u8) !?[]u8 {
        var text: []u8 = try allocator.dupe(u8, template);
        errdefer allocator.free(text);
        if (std.mem.startsWith(u8, text, "~") and (text.len == 1 or text[1] == '/' or text[1] == '\\')) {
            const home = Self.value(environ_map, if (os == .windows) "USERPROFILE" else "HOME") orelse return Self.none(allocator, text);
            const homed = try std.mem.concat(allocator, u8, &.{ home, text[1..] });
            allocator.free(text);
            text = homed;
        }
        if (std.mem.find(u8, text, "%LOCALAPPDATA%") != null) {
            const local = if (Self.value(environ_map, "LOCALAPPDATA")) |found| try allocator.dupe(u8, found) else blk: {
                const profile = Self.value(environ_map, "USERPROFILE") orelse return Self.none(allocator, text);
                break :blk try std.mem.concat(allocator, u8, &.{ profile, "\\AppData\\Local" });
            };
            defer allocator.free(local);
            text = try Self.replaced(allocator, text, "%LOCALAPPDATA%", local);
        }
        if (std.mem.find(u8, text, "%USERPROFILE%") != null) {
            const profile = Self.value(environ_map, "USERPROFILE") orelse return Self.none(allocator, text);
            text = try Self.replaced(allocator, text, "%USERPROFILE%", profile);
        }
        return text;
    }

    /// Reads an environment variable that is set and not empty.
    ///
    /// - `environ_map`: The process environment.
    /// - `key`: The variable.
    /// - Returns: Its value, or null when it is unset or empty.
    fn value(environ_map: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
        const found = environ_map.get(key) orelse return null;
        return if (found.len == 0) null else found;
    }

    /// Returns `text` with every `token` replaced, freeing `text` once it is.
    ///
    /// - `allocator`: Owns `text` and the result.
    /// - `text`: The directory so far, still the caller's on an error.
    /// - `token`: What to replace.
    /// - `with`: What replaces it.
    /// - Returns: The new text; allocation errors.
    fn replaced(allocator: std.mem.Allocator, text: []u8, token: []const u8, with: []const u8) ![]u8 {
        // Freed only on success: `resolve`'s errdefer frees `text` on an error.
        const result = try std.mem.replaceOwned(u8, allocator, text, token, with);
        allocator.free(text);
        return result;
    }

    /// Frees `text` and returns that there is no directory.
    ///
    /// - `allocator`: Owns `text`.
    /// - `text`: The directory so far.
    /// - Returns: Always null.
    fn none(allocator: std.mem.Allocator, text: []u8) ?[]u8 {
        allocator.free(text);
        return null;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "resolve fills in the home, LOCALAPPDATA and USERPROFILE" {
    const allocator = std.testing.allocator;
    var environ: std.process.Environ.Map = .init(allocator);
    defer environ.deinit();
    try environ.put("HOME", "/Users/alice");
    try environ.put("USERPROFILE", "C:\\Users\\alice");

    const cases = [_]struct { std.Target.Os.Tag, []const u8, []const u8 }{
        .{ .macos, "~/Library/Application Support/Acme", "/Users/alice/Library/Application Support/Acme" },
        .{ .linux, "~/.local/bin", "/Users/alice/.local/bin" },
        .{ .windows, "%USERPROFILE%\\.local\\bin", "C:\\Users\\alice\\.local\\bin" },
        // No LOCALAPPDATA: the profile's own.
        .{ .windows, "%LOCALAPPDATA%\\Acme", "C:\\Users\\alice\\AppData\\Local\\Acme" },
        .{ .linux, "/opt/acme", "/opt/acme" },
        // Only a leading ~ that is a whole component is the home.
        .{ .linux, "~acme/bin", "~acme/bin" },
    };
    for (cases) |case| {
        const dir = (try InstallPath.resolve(allocator, case[0], &environ, case[1])).?;
        defer allocator.free(dir);
        try std.testing.expectEqualStrings(case[2], dir);
    }

    try environ.put("LOCALAPPDATA", "D:\\Local");
    const local = (try InstallPath.resolve(allocator, .windows, &environ, "%LOCALAPPDATA%\\Programs\\Hello")).?;
    defer allocator.free(local);
    try std.testing.expectEqualStrings("D:\\Local\\Programs\\Hello", local);
}

test "resolve answers null without the home it needs" {
    const allocator = std.testing.allocator;
    var environ: std.process.Environ.Map = .init(allocator);
    defer environ.deinit();
    try environ.put("HOME", "");
    try std.testing.expectEqual(null, try InstallPath.resolve(allocator, .linux, &environ, "~/.local/bin"));
    try std.testing.expectEqual(null, try InstallPath.resolve(allocator, .windows, &environ, "%LOCALAPPDATA%\\Acme"));
    try std.testing.expectEqual(null, try InstallPath.resolve(allocator, .windows, &environ, "%USERPROFILE%\\.local\\bin"));
}

test "resolve frees what it allocated when an allocation fails" {
    // Resolves under an allocator that fails, freeing the directory it gets.
    const Check = struct {
        const Self = @This();

        /// Resolves `template` with a home and a profile set.
        ///
        /// - `allocator`: The failing allocator.
        /// - `os`: The OS it runs on.
        /// - `template`: The directory from the build.
        /// - Returns: Allocation errors.
        fn run(allocator: std.mem.Allocator, os: std.Target.Os.Tag, template: []const u8) !void {
            var environ: std.process.Environ.Map = .init(allocator);
            defer environ.deinit();
            try environ.put("HOME", "/Users/alice");
            try environ.put("USERPROFILE", "C:\\Users\\alice");
            const dir = (try InstallPath.resolve(allocator, os, &environ, template)).?;
            allocator.free(dir);
        }
    };
    const allocator = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .linux, "~/.local/bin" });
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .windows, "%LOCALAPPDATA%\\Acme" });
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .windows, "%USERPROFILE%\\.local\\bin" });
}
