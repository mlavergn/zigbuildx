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
    /// - `os`: The OS it runs on, for `home`'s rule.
    /// - `environ_map`: The process environment.
    /// - `template`: The directory from the build (`Install.directory`).
    /// - Returns: The directory, or null when the environment names no home; allocation errors.
    pub fn resolve(allocator: std.mem.Allocator, os: std.Target.Os.Tag, environ_map: *const std.process.Environ.Map, template: []const u8) !?[]u8 {
        var text: []u8 = try allocator.dupe(u8, template);
        errdefer allocator.free(text);
        if (Self.startsAtHome(text)) {
            const found = Self.home(os, environ_map) orelse return Self.none(allocator, text);
            // A home that ends in a separator would otherwise double it on the join.
            const homed = try std.mem.concat(allocator, u8, &.{ std.mem.trimEnd(u8, found, "/\\"), text[1..] });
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

    /// Fills in a leading `~`, `%LOCALAPPDATA%` and `%USERPROFILE%` from a home the caller already holds.
    ///
    /// - `allocator`: Owns the directory.
    /// - `home_dir`: The user's home, as `home` reads it; empty leaves the path relative, as a join with it would.
    /// - `template`: The directory from the build, or a path under one (`package.config_path ++ "/logs"`).
    /// - Returns: The directory; allocation errors.
    pub fn resolveFrom(allocator: std.mem.Allocator, home_dir: []const u8, template: []const u8) ![]u8 {
        // A home that ends in a separator would otherwise double it on the join.
        const base = std.mem.trimEnd(u8, home_dir, "/\\");
        var text: []u8 = try allocator.dupe(u8, template);
        errdefer allocator.free(text);
        if (Self.startsAtHome(text)) {
            // No home: `~/x` becomes `x`, never `/x` at the file system's root.
            const rest = if (home_dir.len == 0) text[@min(text.len, 2)..] else text[1..];
            const homed = try std.mem.concat(allocator, u8, &.{ base, rest });
            allocator.free(text);
            text = homed;
        }
        if (std.mem.find(u8, text, "%LOCALAPPDATA%") != null) {
            const local = try std.mem.concat(allocator, u8, &.{ base, "\\AppData\\Local" });
            defer allocator.free(local);
            text = try Self.replaced(allocator, text, "%LOCALAPPDATA%", local);
        }
        if (std.mem.find(u8, text, "%USERPROFILE%") != null) text = try Self.replaced(allocator, text, "%USERPROFILE%", base);
        return text;
    }

    /// Reads the user's home: `USERPROFILE` on Windows, `HOME` elsewhere.
    ///
    /// - `os`: The OS it runs on: Windows never reads `HOME`, which only a ported shell or the user sets, so a program finds one home however it starts.
    /// - `environ_map`: The process environment.
    /// - Returns: The home, borrowed from `environ_map`, or null when it is unset or empty.
    pub fn home(os: std.Target.Os.Tag, environ_map: *const std.process.Environ.Map) ?[]const u8 {
        return Self.value(environ_map, if (os == .windows) "USERPROFILE" else "HOME");
    }

    /// Reports whether a path starts with `~` as a whole component, which is the home.
    ///
    /// - `text`: The path.
    /// - Returns: `true` for `~`, or `~` then `/` or `\\`.
    fn startsAtHome(text: []const u8) bool {
        return std.mem.startsWith(u8, text, "~") and (text.len == 1 or text[1] == '/' or text[1] == '\\');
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

    // Windows' `~` is USERPROFILE even when a ported shell sets HOME.
    const profiled = (try InstallPath.resolve(allocator, .windows, &environ, "~\\.config\\acme")).?;
    defer allocator.free(profiled);
    try std.testing.expectEqualStrings("C:\\Users\\alice\\.config\\acme", profiled);
    try environ.put("HOME", "");
    try std.testing.expectEqual(null, try InstallPath.resolve(allocator, .linux, &environ, "~/.config/acme"));
    // A trailing separator on the home is not doubled.
    try environ.put("HOME", "/Users/alice/");
    const trimmed = (try InstallPath.resolve(allocator, .linux, &environ, "~/.config/acme")).?;
    defer allocator.free(trimmed);
    try std.testing.expectEqualStrings("/Users/alice/.config/acme", trimmed);

    try environ.put("LOCALAPPDATA", "D:\\Local");
    const local = (try InstallPath.resolve(allocator, .windows, &environ, "%LOCALAPPDATA%\\Programs\\Hello")).?;
    defer allocator.free(local);
    try std.testing.expectEqualStrings("D:\\Local\\Programs\\Hello", local);
}

test "resolveFrom fills in a home the caller holds" {
    const allocator = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "/home/alice", "~/.config/acme/logs", "/home/alice/.config/acme/logs" },
        .{ "/home/alice/", "~/.config/acme", "/home/alice/.config/acme" },
        .{ "C:\\Users\\alice", "~\\.config\\acme", "C:\\Users\\alice\\.config\\acme" },
        .{ "C:\\Users\\alice", "%USERPROFILE%\\.local\\bin", "C:\\Users\\alice\\.local\\bin" },
        .{ "C:\\Users\\alice", "%LOCALAPPDATA%\\Acme", "C:\\Users\\alice\\AppData\\Local\\Acme" },
        .{ "/home/alice", "~acme/bin", "~acme/bin" },
        // No home: relative, never at the root; a home of `/` is the root.
        .{ "", "~/.config/acme", ".config/acme" },
        .{ "", "~", "" },
        .{ "/", "~/.config/acme", "/.config/acme" },
    };
    for (cases) |case| {
        const dir = try InstallPath.resolveFrom(allocator, case[0], case[1]);
        defer allocator.free(dir);
        try std.testing.expectEqualStrings(case[2], dir);
    }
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
    // Resolves under a home the caller holds, likewise.
    const CheckFrom = struct {
        const Self = @This();

        /// Resolves `template` under a fixed home.
        ///
        /// - `allocator`: The failing allocator.
        /// - `template`: The directory from the build.
        /// - Returns: Allocation errors.
        fn run(allocator: std.mem.Allocator, template: []const u8) !void {
            allocator.free(try InstallPath.resolveFrom(allocator, "/Users/alice", template));
        }
    };
    const allocator = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .linux, "~/.local/bin" });
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .windows, "%LOCALAPPDATA%\\Acme" });
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{ .windows, "%USERPROFILE%\\.local\\bin" });
    try std.testing.checkAllAllocationFailures(allocator, CheckFrom.run, .{"~/.config/acme"});
    try std.testing.checkAllAllocationFailures(allocator, CheckFrom.run, .{"%LOCALAPPDATA%\\%USERPROFILE%"});
}
