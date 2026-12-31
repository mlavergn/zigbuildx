const std = @import("std");
const zigbuildx = @import("../module.zig");

/// The checkouts, each a sibling of the package (`../zigcodesign`), named as
/// the module it holds is imported: zigcodesign, then the packages it imports.
const SigningCheckout = enum {
    const Self = @This();

    /// What signs: the module the signing tool links.
    zigcodesign,
    /// Keys, certificates and their encodings.
    zigcrypto,
    /// The stores identities and tokens are kept in.
    zigsecrets,
    /// Where a store's bytes are kept.
    zigstorage,
};

/// Finds zigcodesign's source, and what it imports, checked out beside the
/// package being built, and makes the module zigbuildx's signing tool links.
///
/// Zig refuses a fetched package a `.path` outside itself, and cannot fetch
/// from a repository that needs credentials, so neither kind of dependency
/// reaches them from zigbuildx's own `build.zig.zon`. The modules are made
/// here from their roots instead, with what each one's own `build.zig` gives it.
pub const SigningCheckouts = struct {
    const Self = @This();
    /// Each checkout's module root, from its own root.
    const module_root = "src/module.zig";
    /// The version the modules report, which only their own command lines show.
    const version = "linked by zigbuildx";

    /// Returns the folder the checkouts are in: the one holding `b`'s package.
    ///
    /// - `b`: The build graph of the package that signs.
    /// - Returns: Its absolute path; IO errors.
    pub fn folder(b: *std.Build) ![]const u8 {
        const root = try b.root.root_dir.handle.realPathFileAlloc(b.graph.io, b.root.subPathOrDot(), b.allocator);
        return std.Io.Dir.path.dirname(root) orelse root;
    }

    /// Names the first checkout missing from a folder.
    ///
    /// - `allocator`: Allocator for paths.
    /// - `io`: IO for the folder.
    /// - `parent`: The folder.
    /// - Returns: Its name, or null when all are there; allocation errors.
    pub fn missing(allocator: std.mem.Allocator, io: std.Io, parent: []const u8) !?[]const u8 {
        for (std.enums.values(SigningCheckout)) |checkout| {
            const path = try std.Io.Dir.path.join(allocator, &.{ parent, @tagName(checkout), Self.module_root });
            defer allocator.free(path);
            std.Io.Dir.cwd().access(io, path, .{}) catch return @tagName(checkout);
        }
        return null;
    }

    /// Describes the checkout signing needs and cannot find, as the build's failure message.
    ///
    /// - `b`: The build graph of the package that signs.
    /// - `name`: What is signed, to start the message with.
    /// - `parent`: The folder the checkouts are in.
    /// - Returns: The message, or null when every checkout is there; allocation errors.
    pub fn problem(b: *std.Build, name: []const u8, parent: []const u8) !?[]const u8 {
        const checkout = try Self.missing(b.allocator, b.graph.io, parent) orelse return null;
        // A cached configure would keep the failure: run again once the folder's contents change.
        b.dependOnDirectoryContents(b.graph.cwdRelativePath(parent));
        return try b.allocator.print("{s}: signing links zigcodesign from its checkout, and {s}{c}{s} is missing; clone it there", .{ name, parent, std.Io.Dir.path.sep, checkout });
    }

    /// Makes the signing tool's root module for the build host, with zigcodesign to import.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `optimize`: How it is compiled; anything but `.debug` is stripped.
    /// - Returns: The module; errors from finding the Mac's SDK.
    pub fn addToolModule(b: *std.Build, parent: []const u8, optimize: std.lang.Optimize) !*std.Build.Module {
        const module = b.createModule(.{
            .root_source_file = b.path("src/signing_tool.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            // Debug information names the project it was built in. Without it every project's tool is the same
            // file, so the keychain, which trusts a program by its contents, asks its owner once for them all.
            .strip = if (optimize == .debug) null else true,
        });
        Self.import(module, .zigcodesign, try Self.addModule(b, parent, optimize));
        return module;
    }

    /// Makes zigcodesign's module for the build host, from the checkouts.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `optimize`: How it is compiled.
    /// - Returns: The module; errors from finding the Mac's SDK.
    fn addModule(b: *std.Build, parent: []const u8, optimize: std.lang.Optimize) !*std.Build.Module {
        var xcode = try zigbuildx.platform.Xcode.initFor(b, b.graph.host);
        const apple = b.graph.host.result.os.tag == .macos;
        const zigcrypto = Self.moduleOf(b, parent, .zigcrypto, optimize);

        const zigstorage = Self.moduleOf(b, parent, .zigstorage, optimize);
        const storage_options = b.addOptions();
        storage_options.addOption([]const u8, "version", Self.version);
        // Where its own tests find their fixtures; nothing else reads it.
        storage_options.addOption([]const u8, "source_root", "");
        zigstorage.addOptions("build_options", storage_options);
        if (b.graph.host.result.os.tag != .windows) {
            zigstorage.link_libc = true;
        }
        if (apple) {
            xcode.linkFramework(zigstorage, "CoreFoundation");
        }

        const zigsecrets = Self.moduleOf(b, parent, .zigsecrets, optimize);
        Self.import(zigsecrets, .zigcrypto, zigcrypto);
        if (apple) {
            xcode.linkFramework(zigsecrets, "Security");
            xcode.linkFramework(zigsecrets, "CoreFoundation");
            // Its `TouchId`.
            xcode.linkFramework(zigsecrets, "LocalAuthentication");
            xcode.linkFramework(zigsecrets, "Foundation");
        }

        const zigcodesign = Self.moduleOf(b, parent, .zigcodesign, optimize);
        const codesign_options = b.addOptions();
        codesign_options.addOption([]const u8, "version", Self.version);
        zigcodesign.addOptions("config", codesign_options);
        Self.import(zigcodesign, .zigcrypto, zigcrypto);
        Self.import(zigcodesign, .zigstorage, zigstorage);
        Self.import(zigcodesign, .zigsecrets, zigsecrets);
        return zigcodesign;
    }

    /// Makes one checkout's module, with nothing imported yet.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `checkout`: The checkout.
    /// - `optimize`: How it is compiled.
    /// - Returns: The module.
    fn moduleOf(b: *std.Build, parent: []const u8, checkout: SigningCheckout, optimize: std.lang.Optimize) *std.Build.Module {
        return b.createModule(.{
            .root_source_file = b.graph.cwdRelativePath(b.pathJoin(&.{ parent, @tagName(checkout), Self.module_root })),
            .target = b.graph.host,
            .optimize = optimize,
        });
    }

    /// Lets a module import a checkout's, under its name.
    ///
    /// - `module`: The module that imports it.
    /// - `checkout`: The checkout.
    /// - `imported`: The checkout's module.
    fn import(module: *std.Build.Module, checkout: SigningCheckout, imported: *std.Build.Module) void {
        module.addImport(@tagName(checkout), imported);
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
    try std.testing.expectEqualStrings("zigcodesign", (try SigningCheckouts.missing(allocator, io, parent)).?);
    for (std.enums.values(SigningCheckout)) |checkout| {
        const name = @tagName(checkout);
        // A folder without the module's root is not a checkout.
        try tmp.dir.createDirPath(io, name);
        try std.testing.expectEqualStrings(name, (try SigningCheckouts.missing(allocator, io, parent)).?);
        const src = try std.Io.Dir.path.join(allocator, &.{ name, "src" });
        defer allocator.free(src);
        try tmp.dir.createDirPath(io, src);
        const root = try std.Io.Dir.path.join(allocator, &.{ src, "module.zig" });
        defer allocator.free(root);
        try tmp.dir.writeFile(io, .{ .sub_path = root, .data = "" });
    }
    try std.testing.expectEqual(null, try SigningCheckouts.missing(allocator, io, parent));
}
