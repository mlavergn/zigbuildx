const std = @import("std");

/// Where a `.pkg` installs, and the scripts it installs with, from its identifier alone.
///
/// `<domain>.<organization>.<name>` installs to `/usr/local/<organization>/<name>`,
/// its programs in `bin/`, which `postinstall` puts on `PATH` through
/// `/etc/paths.d/<name>`. `uninstall.sh`, installed beside `bin/`, undoes both,
/// and `preinstall` runs an earlier version's first.
///
/// The parts are pasted into shell scripts that run as root, `rm -r` among
/// their commands, so `parse` takes letters, digits and `-` alone.
pub const PkgLayout = struct {
    const Self = @This();
    /// The longest identifier taken.
    pub const max_identifier_bytes = 128;
    /// The name `uninstall.sh` is installed under.
    pub const uninstall_name = "uninstall.sh";
    /// The script that removes an earlier version.
    pub const preinstall = @embedFile("pkg_scripts/preinstall");
    /// The script that puts the programs on `PATH`.
    pub const postinstall = @embedFile("pkg_scripts/postinstall");
    /// The script that removes the package.
    pub const uninstall = @embedFile("pkg_scripts/uninstall.sh");

    /// The package's identifier (`com.example.tool`).
    identifier: []const u8,
    /// Its second part (`example`).
    organization: []const u8,
    /// Its last part (`tool`).
    name: []const u8,

    /// Reads a package's identifier.
    ///
    /// - `identifier`: The identifier.
    /// - Returns: The layout, borrowing it; null unless it is three parts of letters, digits and `-`, each starting with a letter or digit, and at most `max_identifier_bytes`.
    pub fn parse(identifier: []const u8) ?Self {
        if (identifier.len > Self.max_identifier_bytes) {
            return null;
        }
        // SAFETY: the loop fills all three, or returns.
        var parts: [3][]const u8 = undefined;
        var split = std.mem.splitScalar(u8, identifier, '.');
        for (&parts) |*part| {
            part.* = split.next() orelse return null;
            if (!Self.isValidPart(part.*)) {
                return null;
            }
        }
        if (split.next() != null) {
            return null;
        }
        return Self{ .identifier = identifier, .organization = parts[1], .name = parts[2] };
    }

    /// Returns the directory the package installs to.
    ///
    /// - `self`: The layout.
    /// - `allocator`: Owns the result.
    /// - Returns: `/usr/local/<organization>/<name>`; allocation errors.
    pub fn location(self: *const Self, allocator: std.mem.Allocator) ![]const u8 {
        return allocator.print("/usr/local/{s}/{s}", .{ self.organization, self.name });
    }

    /// Fills in one of the scripts.
    ///
    /// - `self`: The layout.
    /// - `allocator`: Owns the result and what makes it: use an arena.
    /// - `template`: `preinstall`, `postinstall` or `uninstall`.
    /// - Returns: The script; allocation errors.
    pub fn fill(self: *const Self, allocator: std.mem.Allocator, template: []const u8) ![]const u8 {
        var text = template;
        for ([_][2][]const u8{ .{ "{location}", try self.location(allocator) }, .{ "{name}", self.name }, .{ "{identifier}", self.identifier } }) |variable| {
            text = try std.mem.replaceOwned(u8, allocator, text, variable[0], variable[1]);
        }
        return text;
    }

    /// Reports whether part of an identifier is safe in a path and a root shell script.
    ///
    /// - `part`: The part.
    /// - Returns: `true` for letters, digits and `-`, starting with a letter or digit.
    fn isValidPart(part: []const u8) bool {
        if (part.len == 0 or part[0] == '-') {
            return false;
        }
        for (part) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-') {
                return false;
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "parse takes three safe parts, and nothing that could leave the directory or the script" {
    const layout = PkgLayout.parse("org.example-co.my-tool").?;
    try std.testing.expectEqualStrings("example-co", layout.organization);
    try std.testing.expectEqualStrings("my-tool", layout.name);
    for ([_][]const u8{ "", "tool", "com.tool", "com.example.tool.extra", "com.example.", "com..tool", "com.example.-rf", "com.example.a/b", "com.example.a b", "com.example.$(id)", "com.example.a\"b", "com.example.a\nb" }) |bad| {
        try std.testing.expectEqual(null, PkgLayout.parse(bad));
    }
    const long: [PkgLayout.max_identifier_bytes]u8 = @splat('a');
    try std.testing.expectEqual(null, PkgLayout.parse("com.example." ++ &long));
}

test "fill leaves no variable in any script" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const layout = PkgLayout.parse("com.example.tool").?;
    try std.testing.expectEqualStrings("/usr/local/example/tool", try layout.location(allocator));
    for ([_][]const u8{ PkgLayout.preinstall, PkgLayout.postinstall, PkgLayout.uninstall }) |template| {
        const script = try layout.fill(allocator, template);
        try std.testing.expect(std.mem.startsWith(u8, script, "#!/bin/bash\n"));
        for ([_][]const u8{ "{location}", "{name}", "{identifier}" }) |variable| {
            try std.testing.expect(std.mem.find(u8, script, variable) == null);
        }
    }
    try std.testing.expect(std.mem.find(u8, try layout.fill(allocator, PkgLayout.postinstall), "echo \"/usr/local/example/tool/bin\" > \"/etc/paths.d/tool\"\n") != null);
    const uninstall = try layout.fill(allocator, PkgLayout.uninstall);
    try std.testing.expect(std.mem.find(u8, uninstall, "rm -r \"/usr/local/example/tool\"\n") != null);
    try std.testing.expect(std.mem.find(u8, uninstall, "pkgutil --forget \"com.example.tool\"\n") != null);
}
