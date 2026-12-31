const std = @import("std");
const log = std.log.scoped(.zigbuildx_developer_id_sign);
const zigcodesign = @import("zigcodesign");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// Signs macOS programs in process, with zigcodesign's module and a Developer
/// ID Application identity.
///
/// Compiled into the signing tool alone (`src/signing_tool.zig`). The identity
/// comes from files or from a zigsecrets store, read with the token this Mac
/// keeps for the team's Mac programs once its owner approves; the key stays in
/// this process's memory, and is zeroed there.
pub const DeveloperIdSign = struct {
    const Self = @This();
    /// The longest reason logged for a failure; a longer one is cut short.
    pub const max_reason_bytes = 2048;
    /// The command line.
    const usage = "usage: zigbuildx-signing developer-id (--store=<file.zsec> --team=<team ID> | --certificate=<file> --key=<file>) (--in=<program> --identifier=<id> [--entitlements=<plist>] --out=<signed copy>)...";

    /// Runs `zigbuildx-signing developer-id`.
    ///
    /// - `process_init`: The process's allocator, IO and environment.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.DeveloperIdFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const request = Self.parse(process_init.arena.allocator(), args) catch |err| {
            if (err == error.InvalidArguments) {
                log.err("{s}", .{Self.usage});
            }
            return err;
        };
        Self.run(process_init.gpa, process_init.io, process_init.minimal.environ, &request, mod.IpaSign.timestamp_url) catch |err| {
            var reason: [Self.max_reason_bytes]u8 = undefined;
            log.err("cannot sign for macOS: {s}", .{mod.IpaSign.describe(err, &reason)});
            return error.DeveloperIdFailed;
        };
    }

    /// Fails unless every program is a Mac's and its entitlements are a plist: called before anyone is asked to approve.
    ///
    /// - `allocator`: Allocator for the files.
    /// - `io`: IO for the files.
    /// - `fs`: Reads the files.
    /// - `request`: The programs.
    /// - Returns: `error.CliGeneralError` naming the file; IO errors.
    pub fn expectPrograms(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, request: *const zigbuildx.packaging.DeveloperIdRequest) !void {
        for (request.files.items) |file| {
            try Self.expectMacProgram(allocator, io, fs, file.in);
            if (file.entitlements.len != 0) {
                try mod.IpaSign.expectEntitlements(allocator, fs, file.entitlements);
            }
        }
    }

    /// Opens the store for the team's Mac programs, once the Mac's owner approves.
    ///
    /// - `allocator`: Allocator for the store's token.
    /// - `io`: IO for the store.
    /// - `request`: The store and the team.
    /// - Returns: What reads the store, whose `deinit` zeroes its token; `error.SecretsStore` naming what is not ready, or that it was not approved.
    pub fn approve(allocator: std.mem.Allocator, io: std.Io, request: *const zigbuildx.packaging.DeveloperIdRequest) !zigcodesign.secrets.SecretsConfig {
        // What zigsecrets keeps the token under; one it opens covers this team alone.
        const subject = try std.mem.concat(allocator, u8, &.{ zigcodesign.secrets.zigsecrets.signing.SigningToken.mac_prefix, request.team });
        defer allocator.free(subject);
        if (zigcodesign.secrets.zigsecrets.signing.SigningToken.macTeam(subject) == null) {
            return zigcodesign.AppError.fail(error.SecretsStore, "\"{s}\" is not an Apple team ID (10 of A-Z and 0-9)", .{request.team});
        }
        return zigcodesign.secrets.SecretsConfig.forApp(allocator, io, request.store, subject, .sign);
    }

    /// Signs the programs, each into its `out`.
    ///
    /// - `allocator`: Allocator for the identity and the signing work.
    /// - `io`: IO for the files, the store and the time stamps.
    /// - `fs`: Reads and writes the files.
    /// - `request`: The programs, and the identity's files.
    /// - `config`: What reads the store, from `approve`; null for an identity from files.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    pub fn signPrograms(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, request: *const zigbuildx.packaging.DeveloperIdRequest, config: ?*const zigcodesign.secrets.SecretsConfig, timestamp: []const u8) !void {
        var certificates = try zigcodesign.certificate.SigningCertificates.init(allocator, fs);
        defer certificates.deinit();
        // Every program is a Mac's, so the first one's identity signs them all.
        var loaded = try Self.loadIdentity(allocator, io, &certificates, config, request.files.items[0].in, request.certificate, request.key, .developerIdApplication);
        defer loaded.deinit();
        const apple = zigcodesign.signing.AppleCmsProvider.init();
        const cms = apple.provider();
        var sign = try zigcodesign.command.Sign.init(allocator, io, fs);
        defer sign.deinit();
        for (request.files.items) |file| {
            const paths = [_]zigcodesign.config.PathConfig{.{
                .binary_identifier = file.identifier,
                .code_signature_flags = &.{"runtime"},
                .entitlements_xml_file = if (file.entitlements.len != 0) file.entitlements else null,
            }};
            try sign.run(.{
                .paths = &paths,
                .timestamp_url = timestamp,
                .timestamp_stall_seconds = mod.IpaSign.stall_seconds,
                .input_path = file.in,
                .output_path = file.out,
            }, &loaded, &cms);
        }
    }

    /// Loads a Developer ID identity, checked: its key its certificate's, in date, and of the kind asked for.
    ///
    /// - `allocator`: Allocator for the identity.
    /// - `io`: IO for the store and the files.
    /// - `certificates`: Receives the key and certificate; it outlives the result.
    /// - `config`: What reads the store; null for the files.
    /// - `path`: What is signed, which picks the store's identity: a program, or a `.pkg`.
    /// - `certificate`: The certificate's file, without a store.
    /// - `key`: The key's file, without a store.
    /// - `kind`: The kind of certificate.
    /// - Returns: The identity, released with `deinit`; `error.SecretsStore` or `error.CliGeneralError` naming what is wrong.
    pub fn loadIdentity(allocator: std.mem.Allocator, io: std.Io, certificates: *zigcodesign.certificate.SigningCertificates, config: ?*const zigcodesign.secrets.SecretsConfig, path: []const u8, certificate: []const u8, key: []const u8, kind: zigcodesign.certificate.CertificateProfile) !zigcodesign.certificate.LoadedIdentity {
        if (config) |approved| {
            // A Developer ID identity has no apps, so this stays empty.
            var profiles = try zigcodesign.signing.ProvisioningProfiles.init(allocator);
            defer profiles.deinit();
            if (!try zigcodesign.secrets.StoreIdentity.load(allocator, io, certificates.fs, approved, path, false, certificates, &profiles)) {
                return zigcodesign.AppError.fail(error.SecretsStore, "a Simulator build is not signed with a Developer ID", .{});
            }
        } else {
            try mod.IpaSign.loadFiles(certificates, certificate, key);
        }
        var loaded = try zigcodesign.certificate.LoadedIdentity.init(allocator, io, certificates);
        errdefer loaded.deinit();
        const key_name = if (config != null) "the store's key" else key;
        try mod.IpaSign.expectIdentity(allocator, &loaded, certificates, key_name, zigcodesign.Clock.unixSeconds(io));
        try Self.expectKind(allocator, certificates.certs.items[0], kind);
        return loaded;
    }

    /// Reads the command line.
    ///
    /// - `allocator`: Allocator for the request's list.
    /// - `args`: The command line after the program's path.
    /// - Returns: The request, borrowing `args`; `error.InvalidArguments` when an argument is unknown, empty or out of place, a program lacks its identifier or `--out`, or the identity is not one store's or one pair of files'; allocation errors.
    pub fn parse(allocator: std.mem.Allocator, args: []const [:0]const u8) !zigbuildx.packaging.DeveloperIdRequest {
        var request: zigbuildx.packaging.DeveloperIdRequest = .{};
        var open: ?zigbuildx.packaging.DeveloperIdFile = null;
        for (args[1..]) |arg| {
            const split = std.mem.findScalar(u8, arg, '=') orelse return error.InvalidArguments;
            const name = arg[0..split];
            const value = arg[split + 1 ..];
            if (value.len == 0) {
                return error.InvalidArguments;
            }
            if (open) |*file| {
                if (std.mem.eql(u8, name, "--identifier")) {
                    file.identifier = value;
                } else if (std.mem.eql(u8, name, "--entitlements")) {
                    file.entitlements = value;
                } else if (std.mem.eql(u8, name, "--out")) {
                    if (file.identifier.len == 0) {
                        return error.InvalidArguments;
                    }
                    file.out = value;
                    try request.files.append(allocator, file.*);
                    open = null;
                } else {
                    return error.InvalidArguments;
                }
            } else if (std.mem.eql(u8, name, "--in")) {
                open = .{ .in = value };
            } else if (std.mem.eql(u8, name, "--store")) {
                request.store = value;
            } else if (std.mem.eql(u8, name, "--team")) {
                request.team = value;
            } else if (std.mem.eql(u8, name, "--certificate")) {
                request.certificate = value;
            } else if (std.mem.eql(u8, name, "--key")) {
                request.key = value;
            } else {
                return error.InvalidArguments;
            }
        }
        if (open != null or request.files.items.len == 0) {
            return error.InvalidArguments;
        }
        const stored = request.store.len != 0 and request.team.len != 0;
        const filed = request.certificate.len != 0 and request.key.len != 0;
        const mixed = (request.store.len != 0 or request.team.len != 0) and (request.certificate.len != 0 or request.key.len != 0);
        if (mixed or (!stored and !filed)) {
            return error.InvalidArguments;
        }
        return request;
    }

    /// Checks the programs, reads the identity, once the Mac's owner approves when it is a store's, and signs.
    ///
    /// - `allocator`: Allocator for the identity and the signing work.
    /// - `io`: IO for the files, the store and the time stamps.
    /// - `environ`: The process's environment, for zigcodesign's file layer.
    /// - `request`: What to sign, and with which identity.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, request: *const zigbuildx.packaging.DeveloperIdRequest, timestamp: []const u8) !void {
        var fs = try zigcodesign.fs.FileSystem.init(allocator, io, environ);
        defer fs.deinit();
        try Self.expectPrograms(allocator, io, &fs, request);
        var config = if (request.store.len != 0) try Self.approve(allocator, io, request) else null;
        defer if (config) |*approved| {
            approved.deinit();
        };
        const approved_config: ?*const zigcodesign.secrets.SecretsConfig = if (config) |*approved| approved else null;
        try Self.signPrograms(allocator, io, &fs, request, approved_config, timestamp);
    }

    /// Fails unless a file is a macOS program.
    ///
    /// - `allocator`: Allocator for the file.
    /// - `io`: IO for the file.
    /// - `fs`: Reads the file.
    /// - `path`: The file.
    /// - Returns: `error.CliGeneralError` naming the file; IO errors.
    fn expectMacProgram(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, path: []const u8) !void {
        var target = try zigcodesign.secrets.KindResolver.inspect(allocator, io, fs, path);
        defer target.deinit();
        if (target.path_type == .machO) {
            if (target.platform) |platform| {
                if (platform == .MACOS) {
                    return;
                }
            }
        }
        return zigcodesign.AppError.fail(error.CliGeneralError, "{s} is not a macOS program", .{std.Io.Dir.path.basename(path)});
    }

    /// Fails unless a certificate is of the Developer ID kind asked for: another signs just as well, and other Macs then refuse what it signed.
    ///
    /// - `allocator`: Allocator for the parse.
    /// - `der`: The certificate.
    /// - `kind`: Developer ID Application or Installer.
    /// - Returns: `error.CliGeneralError` naming what it is; allocation and certificate errors.
    fn expectKind(allocator: std.mem.Allocator, der: []const u8, kind: zigcodesign.certificate.CertificateProfile) !void {
        var certificate = try zigcodesign.certificate.AppleCertificate.init(allocator, der);
        defer certificate.deinit();
        const profile = try certificate.appleGuessProfile();
        if (profile == kind) {
            return;
        }
        const wanted = if (kind == .developerIdInstaller) "Installer" else "Application";
        const found = if (profile) |known| known.name() else "not one of Apple's kinds";
        return zigcodesign.AppError.fail(error.CliGeneralError, "the certificate is not a Developer ID {s} one ({s})", .{ wanted, found });
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Signs programs in a `TestMacPlace`.
const TestDeveloperId = struct {
    const Self = @This();

    /// Signs a program as `signed`, without a time stamp, so no test reaches the network.
    ///
    /// - `place`: The folder.
    /// - `identity`: The identity; its programs are replaced.
    /// - `name`: The program's name.
    /// - `entitlements`: Its entitlements file, or empty.
    /// - Returns: `DeveloperIdSign.run`'s errors.
    fn sign(place: *mod.TestMacPlace, identity: zigbuildx.packaging.DeveloperIdRequest, name: []const u8, entitlements: []const u8) !void {
        var request = identity;
        request.files = .empty;
        try request.files.append(place.arena.allocator(), .{
            .in = try place.path(name),
            .identifier = "com.example.tool",
            .entitlements = entitlements,
            .out = try place.path("signed"),
        });
        try DeveloperIdSign.run(std.testing.allocator, std.testing.io, .{ .block = .empty }, &request, "none");
    }

    /// Expects signing to be refused with a reason, and no signed copy to be left.
    ///
    /// - `place`: The folder.
    /// - `identity`: The identity.
    /// - `name`: The program's name.
    /// - `reason`: Part of the reason.
    /// - Returns: The test's failure.
    fn expectRefused(place: *mod.TestMacPlace, identity: zigbuildx.packaging.DeveloperIdRequest, name: []const u8, reason: []const u8) !void {
        // SAFETY: describe writes it before it is read.
        var buffer: [DeveloperIdSign.max_reason_bytes]u8 = undefined;
        const text = if (Self.sign(place, identity, name, "")) |_| "signed" else |err| mod.IpaSign.describe(err, &buffer);
        if (std.mem.find(u8, text, reason) == null) {
            log.warn("expected \"{s}\" in \"{s}\"", .{ reason, text });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectError(error.FileNotFound, place.tmp.dir.access(std.testing.io, "signed", .{}));
    }
};

test "developer id signing reads its command line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const request = try DeveloperIdSign.parse(allocator, &.{ "developer-id", "--store=a=b.zsec", "--team=ABCDE12345", "--in=one", "--identifier=com.example.one", "--out=1", "--in=two", "--identifier=com.example.two", "--entitlements=two.plist", "--out=2" });
    try std.testing.expectEqualStrings("a=b.zsec", request.store);
    try std.testing.expectEqualStrings("ABCDE12345", request.team);
    try std.testing.expectEqual(2, request.files.items.len);
    try std.testing.expectEqualStrings("", request.files.items[0].entitlements);
    try std.testing.expectEqualStrings("com.example.two", request.files.items[1].identifier);
    try std.testing.expectEqualStrings("two.plist", request.files.items[1].entitlements);
    try std.testing.expectEqualStrings("2", request.files.items[1].out);
    try std.testing.expectEqualStrings("k", (try DeveloperIdSign.parse(allocator, &.{ "developer-id", "--certificate=c", "--key=k", "--in=one", "--identifier=a.b", "--out=1" })).key);
    for ([_][]const [:0]const u8{
        &.{"developer-id"},
        &.{ "developer-id", "--store=a", "--team=b" },
        &.{ "developer-id", "--in=one", "--identifier=a.b", "--out=1" },
        &.{ "developer-id", "--store=a", "--in=one", "--identifier=a.b", "--out=1" },
        &.{ "developer-id", "--certificate=c", "--in=one", "--identifier=a.b", "--out=1" },
        &.{ "developer-id", "--store=a", "--team=b", "--key=k", "--in=one", "--identifier=a.b", "--out=1" },
        &.{ "developer-id", "--store=a", "--team=b", "--in=one", "--out=1" },
        &.{ "developer-id", "--store=a", "--team=b", "--in=one", "--identifier=a.b" },
        &.{ "developer-id", "--store=a", "--team=b", "--in=one", "--identifier=", "--out=1" },
        &.{ "developer-id", "--store=a", "--team=b", "--out=1" },
        &.{ "developer-id", "--store=a", "--team=b", "--in=one", "--identifier=a.b", "--out=1", "--force" },
    }) |bad| {
        try std.testing.expectError(error.InvalidArguments, DeveloperIdSign.parse(allocator, bad));
    }
}

test "developer id signing with files takes a DER or PEM certificate, and turns on the hardened runtime" {
    const io = std.testing.io;
    var place = try mod.TestMacPlace.init();
    defer place.deinit();
    try place.addIdentity("id", .developerIdApplication);
    try place.tmp.dir.writeFile(io, .{ .sub_path = "tool.entitlements", .data = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>com.example.marker</key><true/></dict></plist>" });
    const before = try place.tmp.dir.readFileAlloc(io, "tool", place.arena.allocator(), std.Io.Limit.unlimited);
    for ([_][]const u8{ "id.cer", "id.pem" }) |certificate| {
        const identity = zigbuildx.packaging.DeveloperIdRequest{ .certificate = try place.path(certificate), .key = try place.path("id.key.pem") };
        try TestDeveloperId.sign(&place, identity, "tool", try place.path("tool.entitlements"));
        const signed = try place.tmp.dir.readFileAlloc(io, "signed", place.arena.allocator(), std.Io.Limit.unlimited);
        for ([_][]const u8{ "Developer ID Application: Example", "com.example.tool", "com.example.marker" }) |text| {
            try std.testing.expect(std.mem.find(u8, signed, text) != null);
        }
        // The code directory: its magic, length and version, then its flags; the runtime's is 0x10000, and ad hoc's 0x2.
        const directory = std.mem.find(u8, signed, "\xfa\xde\x0c\x02").?;
        try std.testing.expectEqual(0x10000, std.mem.readInt(u32, signed[directory + 12 ..][0..4], .big));
    }
    // One file holding both, however it is named for each.
    const both = try std.mem.concat(place.arena.allocator(), u8, &.{ try place.tmp.dir.readFileAlloc(io, "id.key.pem", place.arena.allocator(), std.Io.Limit.unlimited), "\n", try place.tmp.dir.readFileAlloc(io, "id.pem", place.arena.allocator(), std.Io.Limit.unlimited) });
    try place.tmp.dir.writeFile(io, .{ .sub_path = "both.pem", .data = both });
    for ([_][]const u8{ "both.pem", "./both.pem" }) |key| {
        try TestDeveloperId.sign(&place, .{ .certificate = try place.path("both.pem"), .key = try std.mem.concat(place.arena.allocator(), u8, &.{ place.root, "/", key }) }, "tool", "");
    }
    // The program itself is as it was.
    try std.testing.expectEqualSlices(u8, before, try place.tmp.dir.readFileAlloc(io, "tool", place.arena.allocator(), std.Io.Limit.unlimited));
}

test "developer id signing with files refuses another kind of certificate, another's key, and what is not a Mac's program" {
    var place = try mod.TestMacPlace.init();
    defer place.deinit();
    try place.addIdentity("id", .developerIdApplication);
    try place.addIdentity("dev", .appleDevelopment);
    try place.addProgram("phone", .IOS);
    try place.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "notes", .data = "not a program" });
    const identity = zigbuildx.packaging.DeveloperIdRequest{ .certificate = try place.path("id.cer"), .key = try place.path("id.key.pem") };
    try TestDeveloperId.expectRefused(&place, identity, "phone", "phone is not a macOS program");
    try TestDeveloperId.expectRefused(&place, identity, "notes", "notes is not a macOS program");
    try TestDeveloperId.expectRefused(&place, .{ .certificate = try place.path("dev.cer"), .key = try place.path("dev.key.pem") }, "tool", "not a Developer ID Application one (apple-development)");
    try TestDeveloperId.expectRefused(&place, .{ .certificate = identity.certificate, .key = try place.path("dev.key.pem") }, "tool", "the key is not the certificate's");
    try TestDeveloperId.expectRefused(&place, .{ .certificate = try place.path("gone.cer"), .key = identity.key }, "tool", "gone.cer");
    try TestDeveloperId.expectRefused(&place, .{ .certificate = identity.certificate, .key = try place.path("gone.pem") }, "tool", "gone.pem");
}

test "developer id signing from a store asks once, and refuses unapproved, with no token kept, or with no identity there" {
    const io = std.testing.io;
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    defer zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    var place = try mod.TestMacPlace.init();
    defer place.deinit();
    const allocator = place.arena.allocator();
    try place.addIdentity("id", .developerIdApplication);
    const base = "codesign/apple/" ++ mod.TestMacPlace.team ++ "/developerid-app/";
    var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.createWith(std.testing.allocator, io, place.root, "team", "password");
    defer store.deinit();
    try store.set(base ++ "key", try place.tmp.dir.readFileAlloc(io, "id.key.pem", allocator, std.Io.Limit.unlimited));
    try store.set(base ++ "certificate", try place.tmp.dir.readFileAlloc(io, "id.pem", allocator, std.Io.Limit.unlimited));
    var token = try store.addGrant("build", &.{"codesign/apple/" ++ mod.TestMacPlace.team});
    defer token.deinit();
    try store.save();
    const identity = zigbuildx.packaging.DeveloperIdRequest{ .store = try place.path("team.zsec"), .team = mod.TestMacPlace.team };

    // Refused with no one asked: nothing kept, or nothing to sign.
    try TestDeveloperId.expectRefused(&place, identity, "tool", "keeps no token");
    try TestDeveloperId.expectRefused(&place, .{ .store = identity.store, .team = "a/b" }, "tool", "is not an Apple team ID");
    try zigcodesign.secrets.zigsecrets.signing.SigningToken.save(mod.TestMacPlace.subject, "team.zsec", &token);
    defer zigcodesign.secrets.zigsecrets.signing.SigningToken.remove(mod.TestMacPlace.subject) catch |err| log.warn("the test keychain kept a token [{any}]", .{err});
    try TestDeveloperId.expectRefused(&place, identity, "gone", "gone is not a macOS program");
    try place.tmp.dir.writeFile(io, .{ .sub_path = "bad.plist", .data = "<plist><dict><key>x</dict>" });
    try std.testing.expectError(error.CliGeneralError, TestDeveloperId.sign(&place, identity, "tool", try place.path("bad.plist")));
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    zigcodesign.secrets.zigsecrets.access.TestTouchId.approves = false;
    try TestDeveloperId.expectRefused(&place, identity, "tool", "was not approved");
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();

    // Two programs, one approval.
    try place.addProgram("second", .MACOS);
    var request = identity;
    for ([_][2][]const u8{ .{ "tool", "one" }, .{ "second", "two" } }) |names| {
        try request.files.append(allocator, .{ .in = try place.path(names[0]), .identifier = "com.example.tool", .out = try place.path(names[1]) });
    }
    try DeveloperIdSign.run(std.testing.allocator, io, .{ .block = .empty }, &request, "none");
    try std.testing.expectEqual(1, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    // Asked whatever was unlocked.
    try std.testing.expect(!zigcodesign.secrets.zigsecrets.access.TestTouchId.last_allowed_recent);
    for ([_][]const u8{ "one", "two" }) |name| {
        const signed = try place.tmp.dir.readFileAlloc(io, name, allocator, std.Io.Limit.unlimited);
        try std.testing.expect(std.mem.find(u8, signed, "Developer ID Application: Example") != null);
    }

    try std.testing.expect(try store.remove(base ++ "certificate"));
    try store.save();
    try TestDeveloperId.expectRefused(&place, identity, "tool", "developerid-app/certificate");
}
