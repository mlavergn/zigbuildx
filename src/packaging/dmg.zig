const std = @import("std");
const log = std.log.scoped(.zigbuildx_dmg);
const builtin = @import("builtin");

/// Writes a plain macOS disk image: an `.app` and a link to `/Applications` to drag it onto.
///
/// Made with `hdiutil create -format UDZO` from a folder beside the output
/// holding a `ditto` copy of the bundle (links, modes and any signature kept)
/// and the link; the folder is removed once the image is written. No window
/// layout or background. Unsigned, and the bundle inside is as given: a
/// signed `.app` stays signed, and signing or notarizing the image is done
/// to the finished file elsewhere. `hdiutil` exists only on macOS.
pub const Dmg = struct {
    const Self = @This();
    /// The disk image tool.
    pub const hdiutil = "/usr/bin/hdiutil";
    /// The copier that keeps a bundle's links, modes and signature.
    pub const ditto = "/usr/bin/ditto";
    /// The image format: zlib-compressed and read-only.
    pub const format = "UDZO";
    /// The name of the link to `/Applications` beside the app.
    pub const applications_link = "Applications";

    /// Writes a disk image holding `app` and an `/Applications` link, replacing any at `out`.
    ///
    /// - `allocator`: Allocator for paths and the tools' output.
    /// - `io`: IO for the filesystem and the tools.
    /// - `app`: The `.app` directory.
    /// - `volume_name`: The mounted volume's name.
    /// - `out`: The `.dmg` to write.
    /// - Returns: `error.ToolFailed` when `ditto` or `hdiutil` fails, with its output logged; IO errors.
    pub fn create(allocator: std.mem.Allocator, io: std.Io, app: []const u8, volume_name: []const u8, out: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        const stage = try allocator.print("{s}.stage", .{out});
        try cwd.deleteTree(io, stage);
        try cwd.createDirPath(io, stage);
        defer cwd.deleteTree(io, stage) catch |err| log.warn("cannot remove {s} [{any}]", .{ stage, err });
        try Self.run(allocator, io, &.{ ditto, app, try std.Io.Dir.path.join(allocator, &.{ stage, std.Io.Dir.path.basename(app) }) });
        try cwd.symLink(io, "/Applications", try std.Io.Dir.path.join(allocator, &.{ stage, applications_link }), .{ .is_directory = true });
        cwd.deleteFile(io, out) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        try Self.run(allocator, io, &.{ hdiutil, "create", "-quiet", "-volname", volume_name, "-srcfolder", stage, "-ov", "-format", format, out });
    }

    /// Runs a tool and fails when it fails.
    ///
    /// - `allocator`: Allocator for its output.
    /// - `io`: IO for the process.
    /// - `argv`: The command.
    /// - Returns: `error.ToolFailed` with its output logged; spawn errors.
    fn run(allocator: std.mem.Allocator, io: std.Io, argv: []const []const u8) !void {
        const result = try std.process.run(allocator, io, .{ .argv = argv });
        switch (result.term) {
            .exited => |code| if (code == 0) return,
            else => {},
        }
        log.err("{s} failed [{any}]:\n{s}{s}", .{ argv[0], result.term, result.stdout, result.stderr });
        return error.ToolFailed;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "create writes an image hdiutil reads and removes its staging folder" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    try tmp.dir.createDirPath(io, "Hello.app/Contents/MacOS");
    try tmp.dir.writeFile(io, .{ .sub_path = "Hello.app/Contents/Info.plist", .data = "<plist version=\"1.0\"><dict/></plist>\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "Hello.app/Contents/MacOS/Hello", .data = "#!/bin/sh\n" });
    const out = try std.Io.Dir.path.join(allocator, &.{ root, "Hello-1.0.0.dmg" });
    try Dmg.create(allocator, io, try std.Io.Dir.path.join(allocator, &.{ root, "Hello.app" }), "Hello", out);

    const listing = try std.process.run(allocator, io, .{ .argv = &.{ Dmg.hdiutil, "imageinfo", out } });
    try std.testing.expect(std.mem.find(u8, listing.stdout, Dmg.format) != null);
    // The staging folder is gone; only the image is left.
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "Hello-1.0.0.dmg.stage", .{}));
}
