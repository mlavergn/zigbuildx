const std = @import("std");
const log = std.log.scoped(.zigbuildx_pkg_sign);
const builtin = @import("builtin");
const zigcodesign = @import("zigcodesign");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What the command line asks for.
const PkgRequest = struct {
    const Self = @This();
    /// The programs, their `out` a name in the package's `bin/`, and the identity that signs them.
    programs: zigbuildx.packaging.DeveloperIdRequest = .{},
    /// The Developer ID Installer certificate's file, DER or PEM; empty for a store's.
    installer_certificate: []const u8 = "",
    /// Its key's file, PEM.
    installer_key: []const u8 = "",
    /// The package's identifier.
    identifier: []const u8 = "",
    /// The package's version.
    version: []const u8 = "",
    /// The signed package.
    out: []const u8 = "",
};

/// Builds a signed `.pkg` in process, but for Apple's `pkgbuild`, with zigcodesign's module.
///
/// Compiled into the signing tool alone (`src/signing_tool.zig`). Both
/// identities come from files, or from a zigsecrets store opened once, as
/// `DeveloperIdSign` opens it.
pub const PkgSign = struct {
    const Self = @This();
    /// The command line.
    const usage = "usage: zigbuildx-signing pkg (--store=<file.zsec> --team=<team ID> | --certificate=<file> --key=<file> --installer-certificate=<file> --installer-key=<file>) --package=<id> --version=<version> --pkg=<signed package> (--in=<program> --identifier=<id> [--entitlements=<plist>] --out=<name>)...";

    /// Runs `zigbuildx-signing pkg`.
    ///
    /// - `process_init`: The process's allocator, IO and environment.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.PkgFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const request = Self.parse(process_init.arena.allocator(), args) catch |err| {
            if (err == error.InvalidArguments) {
                log.err("{s}", .{Self.usage});
            }
            return err;
        };
        Self.run(process_init.gpa, process_init.io, process_init.minimal.environ, &request, mod.IpaSign.timestamp_url) catch |err| {
            // SAFETY: describe writes it before it is read.
            var reason: [mod.DeveloperIdSign.max_reason_bytes]u8 = undefined;
            log.err("cannot build the package: {s}", .{mod.IpaSign.describe(err, &reason)});
            return error.PkgFailed;
        };
    }

    /// Checks the programs, opens the store once its owner approves, signs the programs, packages them and signs the package.
    ///
    /// - `allocator`: Allocator for the identities and the signing work.
    /// - `io`: IO for the files, the store, the time stamps and Apple's tools.
    /// - `environ`: The process's environment, for zigcodesign's file layer.
    /// - `request`: What to package, and with which identities.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`; `error.ToolFailed` with `pkgbuild`'s output logged; IO errors.
    fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, request: *const PkgRequest, timestamp: []const u8) !void {
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const layout = zigbuildx.packaging.PkgLayout.parse(request.identifier) orelse return zigcodesign.AppError.fail(error.CliGeneralError, "\"{s}\" is not a package's identifier (com.example.tool)", .{request.identifier});
        var fs = try zigcodesign.fs.FileSystem.init(allocator, io, environ);
        defer fs.deinit();
        try mod.DeveloperIdSign.expectPrograms(allocator, io, &fs, &request.programs);

        const cwd = std.Io.Dir.cwd();
        const stage = try arena.print("{s}.stage", .{request.out});
        try cwd.deleteTree(io, stage);
        defer cwd.deleteTree(io, stage) catch |err| log.warn("cannot remove {s} [{any}]", .{ stage, err });
        const bin = try std.Io.Dir.path.join(arena, &.{ stage, zigbuildx.packaging.Pkgbuild.root_name, "bin" });
        try cwd.createDirPath(io, bin);
        var programs = request.programs;
        programs.files = .empty;
        for (request.programs.files.items) |file| {
            var staged = file;
            staged.out = try std.Io.Dir.path.join(arena, &.{ bin, file.out });
            try programs.files.append(arena, staged);
        }

        var config = if (programs.store.len != 0) try mod.DeveloperIdSign.approve(allocator, io, &programs) else null;
        defer if (config) |*approved| {
            approved.deinit();
        };
        const approved = if (config) |*open| open else null;
        try mod.DeveloperIdSign.signPrograms(allocator, io, &fs, &programs, approved, timestamp);
        for (programs.files.items) |file| {
            try cwd.setFilePermissions(io, file.out, .executable_file, .{});
        }

        const unsigned = try std.Io.Dir.path.join(arena, &.{ stage, "unsigned.pkg" });
        try zigbuildx.packaging.Pkgbuild.build(arena, io, &layout, request.version, stage, unsigned);
        const signed = try std.Io.Dir.path.join(arena, &.{ stage, "signed.pkg" });
        try Self.signPackage(allocator, io, &fs, request, approved, unsigned, signed, timestamp);
        if (!try zigbuildx.packaging.Pkgbuild.isSigned(arena, io, signed)) {
            return zigcodesign.AppError.fail(error.CliGeneralError, "{s} does not accept the package's signature", .{zigbuildx.packaging.Pkgbuild.pkgutil});
        }
        // Only a package whose signature checks out reaches `out`.
        try cwd.rename(signed, cwd, request.out, io);
    }

    /// Signs the package with the Developer ID Installer identity.
    ///
    /// - `allocator`: Allocator for the identity and the signing work.
    /// - `io`: IO for the files, the store and the time stamps.
    /// - `fs`: Reads and writes the files.
    /// - `request`: The identity's files.
    /// - `config`: What reads the store; null for the files.
    /// - `unsigned`: The package `pkgbuild` made.
    /// - `signed`: Where the signed one goes.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn signPackage(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, request: *const PkgRequest, config: ?*const zigcodesign.secrets.SecretsConfig, unsigned: []const u8, signed: []const u8, timestamp: []const u8) !void {
        var certificates = try zigcodesign.certificate.SigningCertificates.init(allocator, fs);
        defer certificates.deinit();
        var loaded = try mod.DeveloperIdSign.loadIdentity(allocator, io, &certificates, config, unsigned, request.installer_certificate, request.installer_key, .developerIdInstaller);
        defer loaded.deinit();
        const apple = zigcodesign.signing.AppleCmsProvider.init();
        const cms = apple.provider();
        var sign = try zigcodesign.command.Sign.init(allocator, io, fs);
        defer sign.deinit();
        try sign.run(.{
            .timestamp_url = timestamp,
            .timestamp_stall_seconds = mod.IpaSign.stall_seconds,
            .input_path = unsigned,
            .output_path = signed,
        }, &loaded, &cms);
    }

    /// Reads the command line: the package's own arguments, then `DeveloperIdSign.parse`'s.
    ///
    /// - `allocator`: Allocator for the request's lists.
    /// - `args`: The command line after the program's path.
    /// - Returns: The request, borrowing `args`; `error.InvalidArguments` when an argument is unknown, empty or missing, or a program's name is not one; allocation errors.
    fn parse(allocator: std.mem.Allocator, args: []const [:0]const u8) !PkgRequest {
        var request: PkgRequest = .{};
        var rest: std.ArrayList([:0]const u8) = .empty;
        for (args) |arg| {
            const field = for ([_]struct { []const u8, *[]const u8 }{
                .{ "--installer-certificate=", &request.installer_certificate },
                .{ "--installer-key=", &request.installer_key },
                .{ "--package=", &request.identifier },
                .{ "--version=", &request.version },
                .{ "--pkg=", &request.out },
            }) |own| {
                if (std.mem.startsWith(u8, arg, own[0])) {
                    break own;
                }
            } else {
                try rest.append(allocator, arg);
                continue;
            };
            field[1].* = arg[field[0].len..];
            if (field[1].len == 0) {
                return error.InvalidArguments;
            }
        }
        request.programs = try mod.DeveloperIdSign.parse(allocator, rest.items);
        if (request.identifier.len == 0 or request.version.len == 0 or request.out.len == 0) {
            return error.InvalidArguments;
        }
        const filed = request.programs.certificate.len != 0;
        if (filed != (request.installer_certificate.len != 0) or filed != (request.installer_key.len != 0)) {
            return error.InvalidArguments;
        }
        // Each is joined to `bin/`, and must stay there.
        for (request.programs.files.items) |file| {
            if (std.mem.findAny(u8, file.out, "/\\") != null or std.mem.eql(u8, file.out, ".") or std.mem.eql(u8, file.out, "..")) {
                return error.InvalidArguments;
            }
        }
        return request;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Builds packages in a `TestMacPlace`.
const TestPkg = struct {
    const Self = @This();

    /// Packages the place's `tool` as `tool.pkg`, without a time stamp, so no test reaches the network.
    ///
    /// - `place`: The folder.
    /// - `identity`: The identities; what is packaged is replaced.
    /// - Returns: `PkgSign.run`'s errors.
    fn build(place: *mod.TestMacPlace, identity: PkgRequest) !void {
        var request = identity;
        request.identifier = "com.example.tool";
        request.version = "1.2.3";
        request.out = try place.path("tool.pkg");
        request.programs.files = .empty;
        try request.programs.files.append(place.arena.allocator(), .{ .in = try place.path("tool"), .identifier = "com.example.tool", .out = "tool" });
        try PkgSign.run(std.testing.allocator, std.testing.io, .{ .block = .empty }, &request, "none");
    }

    /// Expects a package to be refused with a reason, and neither it nor its staging folder to be left.
    ///
    /// - `place`: The folder.
    /// - `identity`: The identities.
    /// - `reason`: Part of the reason.
    /// - Returns: The test's failure.
    fn expectRefused(place: *mod.TestMacPlace, identity: PkgRequest, reason: []const u8) !void {
        // SAFETY: describe writes it before it is read.
        var buffer: [mod.DeveloperIdSign.max_reason_bytes]u8 = undefined;
        const text = if (Self.build(place, identity)) |_| "built" else |err| mod.IpaSign.describe(err, &buffer);
        if (std.mem.find(u8, text, reason) == null) {
            log.warn("expected \"{s}\" in \"{s}\"", .{ reason, text });
            return error.TestUnexpectedResult;
        }
        for ([_][]const u8{ "tool.pkg", "tool.pkg.stage" }) |name| {
            try std.testing.expectError(error.FileNotFound, place.tmp.dir.access(std.testing.io, name, .{}));
        }
    }

    /// Expects `tool.pkg` to be signed by the installer identity and hold the program signed by the application one.
    ///
    /// - `place`: The folder.
    /// - Returns: The test's failure.
    fn expectPackage(place: *mod.TestMacPlace) !void {
        const allocator = place.arena.allocator();
        const io = std.testing.io;
        const checked = try std.process.run(allocator, io, .{ .argv = &.{ zigbuildx.packaging.Pkgbuild.pkgutil, "--check-signature", try place.path("tool.pkg") } });
        for ([_][]const u8{ "Status: signed", "Developer ID Installer: Example" }) |text| {
            try std.testing.expect(std.mem.find(u8, checked.stdout, text) != null);
        }
        try place.tmp.dir.deleteTree(io, "expanded");
        const expanded = try std.process.run(allocator, io, .{ .argv = &.{ zigbuildx.packaging.Pkgbuild.pkgutil, "--expand-full", try place.path("tool.pkg"), try place.path("expanded") } });
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, expanded.term);
        const program = "expanded/Payload/bin/tool";
        try place.tmp.dir.access(io, program, .{ .execute = true });
        try std.testing.expect(std.mem.find(u8, try place.tmp.dir.readFileAlloc(io, program, allocator, .unlimited), "Developer ID Application: Example") != null);
        try std.testing.expectError(error.FileNotFound, place.tmp.dir.access(io, "tool.pkg.stage", .{}));
    }
};

test "pkg signing reads its command line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const request = try PkgSign.parse(allocator, &.{ "pkg", "--store=a.zsec", "--team=ABCDE12345", "--package=com.example.tool", "--version=1.0", "--pkg=tool.pkg", "--in=one", "--identifier=com.example.one", "--out=one", "--in=two", "--identifier=com.example.two", "--out=two" });
    try std.testing.expectEqualStrings("com.example.tool", request.identifier);
    try std.testing.expectEqualStrings("1.0", request.version);
    try std.testing.expectEqualStrings("tool.pkg", request.out);
    try std.testing.expectEqualStrings("a.zsec", request.programs.store);
    try std.testing.expectEqual(2, request.programs.files.items.len);
    for ([_][]const [:0]const u8{
        &.{"pkg"},
        &.{ "pkg", "--store=a", "--team=b", "--version=1", "--pkg=c", "--in=d", "--identifier=e.f", "--out=g" },
        &.{ "pkg", "--store=a", "--team=b", "--package=x", "--pkg=c", "--in=d", "--identifier=e.f", "--out=g" },
        &.{ "pkg", "--store=a", "--team=b", "--package=x", "--version=1", "--in=d", "--identifier=e.f", "--out=g" },
        &.{ "pkg", "--store=a", "--team=b", "--package=x", "--version=1", "--pkg=c" },
        &.{ "pkg", "--store=a", "--team=b", "--package=x", "--version=1", "--pkg=c", "--in=d", "--identifier=e.f", "--out=../g" },
        &.{ "pkg", "--store=a", "--team=b", "--package=x", "--version=1", "--pkg=c", "--in=d", "--identifier=e.f", "--out=.." },
        &.{ "pkg", "--store=a", "--team=b", "--installer-key=k", "--package=x", "--version=1", "--pkg=c", "--in=d", "--identifier=e.f", "--out=g" },
        &.{ "pkg", "--certificate=a", "--key=b", "--package=x", "--version=1", "--pkg=c", "--in=d", "--identifier=e.f", "--out=g" },
    }) |bad| {
        try std.testing.expectError(error.InvalidArguments, PkgSign.parse(allocator, bad));
    }
}

test "pkg signing with files signs the program and the package, each with its own identity" {
    if (builtin.os.tag != .macos) {
        return error.SkipZigTest;
    }
    var place = try mod.TestMacPlace.init();
    defer place.deinit();
    try place.addIdentity("app", .developerIdApplication);
    try place.addIdentity("installer", .developerIdInstaller);
    const identity = PkgRequest{
        .programs = .{ .certificate = try place.path("app.cer"), .key = try place.path("app.key.pem") },
        .installer_certificate = try place.path("installer.cer"),
        .installer_key = try place.path("installer.key.pem"),
    };
    // Each in the other's place.
    var swapped = identity;
    swapped.installer_certificate = identity.programs.certificate;
    swapped.installer_key = identity.programs.key;
    try TestPkg.expectRefused(&place, swapped, "not a Developer ID Installer one (developer-id-application)");
    swapped = identity;
    swapped.programs.certificate = identity.installer_certificate;
    swapped.programs.key = identity.installer_key;
    try TestPkg.expectRefused(&place, swapped, "not a Developer ID Application one (developer-id-installer)");

    try TestPkg.build(&place, identity);
    try TestPkg.expectPackage(&place);
    // One already there is replaced.
    try TestPkg.build(&place, identity);
    try TestPkg.expectPackage(&place);
}

test "pkg signing from a store asks once for both identities, and refuses unapproved or without the installer's" {
    if (builtin.os.tag != .macos) {
        return error.SkipZigTest;
    }
    const io = std.testing.io;
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    defer zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    var place = try mod.TestMacPlace.init();
    defer place.deinit();
    const allocator = place.arena.allocator();
    var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.createWith(std.testing.allocator, io, place.root, "team", "password");
    defer store.deinit();
    const base = "codesign/apple/" ++ mod.TestMacPlace.team ++ "/";
    for ([_]zigcodesign.certificate.CertificateProfile{ .developerIdApplication, .developerIdInstaller }, [_][]const u8{ "developerid-app", "developerid-installer" }) |kind, folder| {
        try place.addIdentity(folder, kind);
        try store.set(try allocator.print("{s}{s}/key", .{ base, folder }), try place.tmp.dir.readFileAlloc(io, try allocator.print("{s}.key.pem", .{folder}), allocator, .unlimited));
        try store.set(try allocator.print("{s}{s}/certificate", .{ base, folder }), try place.tmp.dir.readFileAlloc(io, try allocator.print("{s}.pem", .{folder}), allocator, .unlimited));
    }
    var token = try store.addGrant("build", &.{"codesign/apple/" ++ mod.TestMacPlace.team});
    defer token.deinit();
    try store.save();
    try zigcodesign.secrets.zigsecrets.signing.SigningToken.save(mod.TestMacPlace.subject, "team.zsec", &token);
    defer zigcodesign.secrets.zigsecrets.signing.SigningToken.remove(mod.TestMacPlace.subject) catch |err| log.warn("the test keychain kept a token [{any}]", .{err});
    const identity = PkgRequest{ .programs = .{ .store = try place.path("team.zsec"), .team = mod.TestMacPlace.team } };

    zigcodesign.secrets.zigsecrets.access.TestTouchId.approves = false;
    try TestPkg.expectRefused(&place, identity, "was not approved");
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    try TestPkg.build(&place, identity);
    try std.testing.expectEqual(1, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    try TestPkg.expectPackage(&place);

    try place.tmp.dir.deleteFile(io, "tool.pkg");
    try std.testing.expect(try store.remove(base ++ "developerid-installer/certificate"));
    try store.save();
    try TestPkg.expectRefused(&place, identity, "developerid-installer/certificate");
}
