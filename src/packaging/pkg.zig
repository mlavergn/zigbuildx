const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What `Pkg.add` packages, and the two identities it signs with: a
/// zigsecrets store's (`store` and `team`), or files' (the other four).
pub const PkgOptions = struct {
    const Self = @This();
    /// The programs, each signed as `DeveloperId` signs it and installed in `bin/` under its own name.
    programs: []const mod.DeveloperIdProgram,
    /// The package's identifier, three parts: `com.example.tool` installs to `/usr/local/example/tool`. macOS knows the package by it from one version to the next, so keep it.
    identifier: []const u8,
    /// The package's version (`1.2.3`).
    version: []const u8,
    /// `DeveloperIdOptions.store`, which must also hold the team's Developer ID Installer identity, under `developerid-installer/`.
    store: ?[]const u8 = null,
    /// With `store`: the Apple team's ID, 10 capital letters and digits.
    team: ?[]const u8 = null,
    /// The Developer ID Application certificate, which signs the programs, DER or PEM, instead of a store.
    certificate: ?[]const u8 = null,
    /// With `certificate`: its private key, unencrypted PKCS#8 PEM.
    key: ?[]const u8 = null,
    /// With `certificate`: the Developer ID Installer certificate, which signs the package, DER or PEM.
    installer_certificate: ?[]const u8 = null,
    /// With `installer_certificate`: its private key, unencrypted PKCS#8 PEM.
    installer_key: ?[]const u8 = null,
};

/// Builds a signed macOS installer package (`.pkg`) of command line programs.
///
/// The signing tool's `pkg` command does the work while the build runs, once
/// the Mac's owner approves: it signs a copy of each program with the team's
/// Developer ID Application identity, as `DeveloperId` does, has Apple's
/// `pkgbuild` package them, and signs the package with the team's Developer ID
/// Installer identity. The package puts its programs on `PATH`, and installs an
/// `uninstall.sh` (`PkgLayout`). It is not notarized. A failure fails the
/// build: no package is ever handed on unsigned.
pub const Pkg = struct {
    const Self = @This();
    /// The command the signing tool runs.
    pub const command_name = "pkg";

    /// Declares the step that builds the package; it runs again only when a program, its entitlements, a certificate's file, the options or the signing tool changes.
    ///
    /// - `b`: The build graph.
    /// - `options`: The programs, the package and the identities.
    /// - Returns: The signed package, `<name>-<version>.pkg`; the step fails while the options have a problem.
    pub fn add(b: *std.Build, options: PkgOptions) std.Build.LazyPath {
        const run = mod.DeveloperId.addRun(b, Self.command_name, .{
            .programs = options.programs,
            .store = options.store,
            .team = options.team,
            .certificate = options.certificate,
            .key = options.key,
        });
        if (Self.problem(b.allocator, options) catch @panic("OOM")) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        run.setName("pkg");
        if (options.installer_certificate) |certificate| {
            mod.DeveloperId.addCertificate(b, run, "--installer-certificate=", certificate);
        }
        if (options.installer_key) |key| {
            run.addArg(b.fmt("--installer-key={s}", .{key}));
        }
        run.addArg(b.fmt("--package={s}", .{options.identifier}));
        run.addArg(b.fmt("--version={s}", .{options.version}));
        const name = if (mod.PkgLayout.parse(options.identifier)) |layout| layout.name else "package";
        const version = if (Self.isValidVersion(options.version)) options.version else "0";
        const package = run.addOutputFileArg2(b.fmt("{s}-{s}.pkg", .{ name, version }), .{ .prefix = "--pkg=" });
        for (options.programs) |program| {
            mod.DeveloperId.addProgram(b, run, program);
            // Its name in `bin/`: the tool puts its signed copy there.
            run.addArg(b.fmt("--out={s}", .{program.exe.name}));
        }
        return package;
    }

    /// Describes the first thing wrong with what `DeveloperId` does not check, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `options`: The programs, the package and the identities.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, options: PkgOptions) !?[]u8 {
        if (mod.PkgLayout.parse(options.identifier) == null) {
            return try allocator.print("pkg: identifier \"{s}\" must be three parts of letters, digits and '-' (com.example.tool)", .{options.identifier});
        }
        if (!Self.isValidVersion(options.version)) {
            return try allocator.print("pkg: version \"{s}\" must be letters, digits, '.', '-' and '+', starting with a digit", .{options.version});
        }
        for (options.programs) |program| {
            if (!zigbuildx.platform.App.isValidName(program.exe.name)) {
                return try allocator.print("pkg: \"{s}\" cannot name a program", .{program.exe.name});
            }
        }
        for ([_]?[]const u8{ options.installer_certificate, options.installer_key }, [_][]const u8{ "installer_certificate", "installer_key" }) |value, name| {
            if (value) |text| {
                if (text.len == 0) {
                    return try allocator.print("pkg: {s} is empty; leave it null for none", .{name});
                }
            }
        }
        const from_files = options.certificate != null;
        if (from_files != (options.installer_certificate != null) or from_files != (options.installer_key != null)) {
            const message = if (from_files) "pkg: a package signed from files needs installer_certificate and installer_key too" else "pkg: installer_certificate and installer_key go with certificate and key";
            return try allocator.dupe(u8, message);
        }
        return null;
    }

    /// Reports whether text can be a package's version, and part of its file's name.
    ///
    /// - `text`: The text.
    /// - Returns: `true` for letters, digits, `.`, `-` and `+`, starting with a digit.
    fn isValidVersion(text: []const u8) bool {
        if (text.len == 0 or !std.ascii.isDigit(text[0])) {
            return false;
        }
        for (text) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and std.mem.findScalar(u8, ".-+", byte) == null) {
                return false;
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "pkg problem names the first bad option" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const stored = PkgOptions{
        .programs = &.{},
        .identifier = "com.example.tool",
        .version = "1.2.3",
        .store = "../secrets/team.zsec",
        .team = "ABCDE12345",
    };
    const filed = PkgOptions{
        .programs = &.{},
        .identifier = "com.example.tool",
        .version = "1.2.3-rc1+4",
        .certificate = "app.cer",
        .key = "app.pem",
        .installer_certificate = "installer.cer",
        .installer_key = "installer.pem",
    };
    try std.testing.expectEqual(null, try Pkg.problem(allocator, stored));
    try std.testing.expectEqual(null, try Pkg.problem(allocator, filed));
    var cases = [_]struct { options: PkgOptions, reason: []const u8 }{
        .{ .options = stored, .reason = "identifier \"com.example\"" },
        .{ .options = stored, .reason = "version \"v1\"" },
        .{ .options = stored, .reason = "version \"1/2\"" },
        .{ .options = stored, .reason = "go with certificate and key" },
        .{ .options = filed, .reason = "needs installer_certificate" },
        .{ .options = filed, .reason = "installer_key is empty" },
    };
    cases[0].options.identifier = "com.example";
    cases[1].options.version = "v1";
    cases[2].options.version = "1/2";
    cases[3].options.installer_key = "installer.pem";
    cases[4].options.installer_certificate = null;
    cases[5].options.installer_key = "";
    for (cases) |case| {
        const message = (try Pkg.problem(allocator, case.options)).?;
        try std.testing.expect(std.mem.find(u8, message, case.reason) != null);
    }
}
