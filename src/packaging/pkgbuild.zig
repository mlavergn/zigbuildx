const std = @import("std");
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// Builds a macOS installer package with Apple's `pkgbuild`, and checks a signed one with `pkgutil`.
///
/// The package is unsigned: `pkgbuild --sign` takes an identity from the
/// keychain alone, so `PkgSign` signs it afterwards. Both tools exist only on macOS.
pub const Pkgbuild = struct {
    const Self = @This();
    /// Apple's package builder.
    pub const pkgbuild = "/usr/bin/pkgbuild";
    /// Apple's package inspector.
    pub const pkgutil = "/usr/sbin/pkgutil";
    /// The payload's directory in the staging folder; its `bin/` holds the programs.
    pub const root_name = "root";
    /// The install scripts' directory in the staging folder.
    pub const scripts_name = "scripts";

    /// Adds the scripts to a staging folder whose payload is in place, and builds the package.
    ///
    /// - `allocator`: Allocator for paths, the scripts and the tool's output: use an arena.
    /// - `io`: IO for the files and the tool.
    /// - `layout`: Where it installs.
    /// - `version`: Its version.
    /// - `stage`: The staging folder, holding `root_name`.
    /// - `out`: The unsigned `.pkg` to write.
    /// - Returns: `error.ToolFailed` with `pkgbuild`'s output logged; IO errors.
    pub fn build(allocator: std.mem.Allocator, io: std.Io, layout: *const mod.PkgLayout, version: []const u8, stage: []const u8, out: []const u8) !void {
        const root = try std.Io.Dir.path.join(allocator, &.{ stage, Self.root_name });
        const scripts = try std.Io.Dir.path.join(allocator, &.{ stage, Self.scripts_name });
        try std.Io.Dir.cwd().createDirPath(io, scripts);
        for ([_][3][]const u8{
            .{ scripts, "preinstall", mod.PkgLayout.preinstall },
            .{ scripts, "postinstall", mod.PkgLayout.postinstall },
            .{ root, mod.PkgLayout.uninstall_name, mod.PkgLayout.uninstall },
        }) |script| {
            try std.Io.Dir.cwd().writeFile(io, .{
                .sub_path = try std.Io.Dir.path.join(allocator, &.{ script[0], script[1] }),
                .data = try layout.fill(allocator, script[2]),
                .flags = .{ .permissions = .executable_file },
            });
        }
        // `recommended`, its default, installs everything as root's, whoever builds it.
        try zigbuildx.core.Process.run(allocator, io, &.{ Self.pkgbuild, "--quiet", "--root", root, "--scripts", scripts, "--identifier", layout.identifier, "--version", version, "--install-location", try layout.location(allocator), "--ownership", "recommended", out });
    }

    /// Reports whether Apple's own tool reads a package's signature.
    ///
    /// - `allocator`: Allocator for the tool's output.
    /// - `io`: IO for the tool.
    /// - `path`: The package.
    /// - Returns: `false` when it is unsigned or its signature is broken; spawn errors.
    pub fn isSigned(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !bool {
        // Its exit code also fails a certificate this Mac does not trust, such as a test's.
        const result = try std.process.run(allocator, io, .{ .argv = &.{ Self.pkgutil, "--check-signature", path } });
        return std.mem.find(u8, result.stdout, "Status: signed") != null;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "build packages the payload, its uninstaller and the scripts, unsigned" {
    if (builtin.os.tag != .macos) {
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    try tmp.dir.createDirPath(io, "root/bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "root/bin/tool", .data = "#!/bin/sh\n", .flags = .{ .permissions = .executable_file } });
    const out = try std.Io.Dir.path.join(allocator, &.{ root, "tool.pkg" });
    const layout = mod.PkgLayout.parse("com.example.tool").?;
    try Pkgbuild.build(allocator, io, &layout, "1.2.3", root, out);

    const files = try zigbuildx.core.Process.output(allocator, io, &.{ Pkgbuild.pkgutil, "--payload-files", out });
    for ([_][]const u8{ "./bin/tool", "./uninstall.sh" }) |file| {
        try std.testing.expect(std.mem.find(u8, files, file) != null);
    }
    const expanded = try std.Io.Dir.path.join(allocator, &.{ root, "expanded" });
    try zigbuildx.core.Process.run(allocator, io, &.{ Pkgbuild.pkgutil, "--expand", out, expanded });
    const info = try tmp.dir.readFileAlloc(io, "expanded/PackageInfo", allocator, .unlimited);
    for ([_][]const u8{ "identifier=\"com.example.tool\"", "version=\"1.2.3\"", "install-location=\"/usr/local/example/tool\"", "auth=\"root\"" }) |text| {
        try std.testing.expect(std.mem.find(u8, info, text) != null);
    }
    for ([_][]const u8{ "expanded/Scripts/preinstall", "expanded/Scripts/postinstall" }) |script| {
        try tmp.dir.access(io, script, .{ .execute = true });
    }
    try std.testing.expect(!try Pkgbuild.isSigned(allocator, io, out));
}
