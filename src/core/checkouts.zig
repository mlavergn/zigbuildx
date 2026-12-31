const std = @import("std");

/// Packages checked out beside the one being built (`../<name>`), for a host
/// tool that links their modules.
///
/// Zig refuses a fetched package a `.path` outside itself, and cannot fetch
/// from a repository that needs credentials, so neither kind of dependency
/// reaches them from zigbuildx's own `build.zig.zon`. Their modules are made
/// from their roots instead, only in a build that needs the tool.
pub const Checkouts = struct {
    const Self = @This();
    /// Each checkout's module root, from its own root.
    const module_root = "src/module.zig";

    /// Returns the folder the checkouts are in: the one holding `b`'s package.
    ///
    /// - `b`: The build graph of the package being built.
    /// - Returns: Its absolute path; IO errors.
    pub fn folder(b: *std.Build) ![]const u8 {
        const root = try b.root.root_dir.handle.realPathFileAlloc(b.graph.io, b.root.subPathOrDot(), b.allocator);
        return std.Io.Dir.path.dirname(root) orelse root;
    }

    /// Describes a checkout that is needed and missing, as the build's failure message.
    ///
    /// - `b`: The build graph of the package being built.
    /// - `parent`: The folder the checkouts are in.
    /// - `names`: The checkouts needed.
    /// - `need`: What needs them, to start the message with.
    /// - Returns: The message, or null when every checkout is there; allocation errors.
    pub fn problem(b: *std.Build, parent: []const u8, names: []const []const u8, need: []const u8) !?[]const u8 {
        // A cached configure would keep this answer: ask again once something is added to the folder or taken from it.
        b.dependOnDirectoryContents(b.graph.cwdRelativePath(parent));
        const name = try Self.missing(b.allocator, b.graph.io, parent, names) orelse return null;
        return try b.allocator.print("{s}, and {s}{c}{s} is missing; clone it there", .{ need, parent, std.Io.Dir.path.sep, name });
    }

    /// Makes one checkout's module for the build host, with nothing imported yet.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `name`: The checkout.
    /// - `optimize`: How it is compiled.
    /// - Returns: The module.
    pub fn addModule(b: *std.Build, parent: []const u8, name: []const u8, optimize: std.lang.Optimize) *std.Build.Module {
        return b.createModule(.{
            .root_source_file = b.graph.cwdRelativePath(b.pathJoin(&.{ parent, name, Self.module_root })),
            .target = b.graph.host,
            .optimize = optimize,
        });
    }

    /// Names the first checkout missing from a folder.
    ///
    /// - `allocator`: Allocator for paths.
    /// - `io`: IO for the folder.
    /// - `parent`: The folder.
    /// - `names`: The checkouts to look for.
    /// - Returns: Its name, or null when all are there; allocation errors.
    fn missing(allocator: std.mem.Allocator, io: std.Io, parent: []const u8, names: []const []const u8) !?[]const u8 {
        for (names) |name| {
            const path = try std.Io.Dir.path.join(allocator, &.{ parent, name, Self.module_root });
            defer allocator.free(path);
            std.Io.Dir.cwd().access(io, path, .{}) catch return name;
        }
        return null;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "missing names the first checkout that is not there" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const parent = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(parent);
    const names = [_][]const u8{ "liba", "libb" };
    for (names) |name| {
        try std.testing.expectEqualStrings(name, (try Checkouts.missing(allocator, io, parent, &names)).?);
        // A folder without the module's root is not a checkout.
        try tmp.dir.createDirPath(io, name);
        try std.testing.expectEqualStrings(name, (try Checkouts.missing(allocator, io, parent, &names)).?);
        const src = try std.Io.Dir.path.join(allocator, &.{ name, "src" });
        defer allocator.free(src);
        try tmp.dir.createDirPath(io, src);
        const root = try std.Io.Dir.path.join(allocator, &.{ src, "module.zig" });
        defer allocator.free(root);
        try tmp.dir.writeFile(io, .{ .sub_path = root, .data = "" });
    }
    try std.testing.expectEqual(null, try Checkouts.missing(allocator, io, parent, &names));
}
