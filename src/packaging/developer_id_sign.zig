const std = @import("std");
const log = std.log.scoped(.zigbuildx_developer_id_sign);
const zigcodesign = @import("zigcodesign");
const IpaSign = @import("ipa_sign.zig").IpaSign;

/// One program to sign, and where its signed copy goes.
const DeveloperIdFile = struct {
    const Self = @This();
    /// The program.
    in: []const u8,
    /// The signature's identifier.
    identifier: []const u8 = "",
    /// An entitlements plist; empty for none.
    entitlements: []const u8 = "",
    /// The signed copy.
    out: []const u8 = "",
};

/// What the command line asks for.
const DeveloperIdRequest = struct {
    const Self = @This();
    /// The zigsecrets store; empty for an identity from files.
    store: []const u8 = "",
    /// The team's ID, whose Mac programs the store's token is kept for.
    team: []const u8 = "",
    /// The certificate's file, DER or PEM; empty for a store's.
    certificate: []const u8 = "",
    /// The key's file, PEM.
    key: []const u8 = "",
    /// The programs.
    files: std.ArrayList(DeveloperIdFile) = .empty,
};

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
    const max_reason_bytes = 2048;
    /// The command line.
    const usage = "usage: zigbuildx-signing developer-id (--store=<file.zsec> --team=<team ID> | --certificate=<file> --key=<file>) (--in=<program> --identifier=<id> [--entitlements=<plist>] --out=<signed copy>)...";

    /// Runs `zigbuildx-signing developer-id`.
    ///
    /// - `process_init`: The process's allocator, IO and environment.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.DeveloperIdFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const request = Self.parse(process_init.arena.allocator(), args) catch |err| {
            if (err == error.InvalidArguments) log.err("{s}", .{Self.usage});
            return err;
        };
        Self.run(process_init.gpa, process_init.io, process_init.minimal.environ, &request, IpaSign.timestamp_url) catch |err| {
            var reason: [Self.max_reason_bytes]u8 = undefined;
            log.err("cannot sign for macOS: {s}", .{IpaSign.describe(err, &reason)});
            return error.DeveloperIdFailed;
        };
    }

    /// Checks the programs, reads the identity, once the Mac's owner approves when it is a store's, and signs.
    ///
    /// - `allocator`: Allocator for the identity and the signing work.
    /// - `io`: IO for the files, the store and the time stamps.
    /// - `environ`: The process's environment, for zigcodesign's file layer.
    /// - `request`: What to sign, and with which identity.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, request: *const DeveloperIdRequest, timestamp: []const u8) !void {
        var fs = try zigcodesign.fs.FileSystem.init(allocator, io, environ);
        defer fs.deinit();
        // Before anyone is asked to approve.
        for (request.files.items) |file| {
            try Self.expectMacProgram(allocator, io, &fs, file.in);
            if (file.entitlements.len != 0) try IpaSign.expectEntitlements(allocator, &fs, file.entitlements);
        }
        var certificates = try zigcodesign.certificate.SigningCertificates.init(allocator, &fs);
        defer certificates.deinit();
        if (request.store.len != 0) {
            try Self.loadStored(allocator, io, &fs, request, &certificates);
        } else {
            try IpaSign.loadFiles(&certificates, request.certificate, request.key);
        }
        var loaded = try zigcodesign.certificate.LoadedIdentity.init(allocator, io, &certificates);
        defer loaded.deinit();
        try IpaSign.expectIdentity(allocator, &loaded, &certificates, if (request.store.len != 0) "the store's key" else request.key, zigcodesign.Clock.unixSeconds(io));
        try Self.expectDeveloperId(allocator, certificates.certs.items[0]);
        const apple = zigcodesign.signing.AppleCmsProvider.init();
        const cms = apple.provider();
        var sign = try zigcodesign.command.Sign.init(allocator, io, &fs);
        defer sign.deinit();
        for (request.files.items) |file| {
            const paths = [_]zigcodesign.config.PathConfig{.{
                .binary_identifier = file.identifier,
                .code_signature_flags = &.{"runtime"},
                .entitlements_xml_file = if (file.entitlements.len != 0) file.entitlements else null,
            }};
            try sign.run(.{ .paths = &paths, .timestamp_url = timestamp, .timestamp_stall_seconds = IpaSign.stall_seconds, .input_path = file.in, .output_path = file.out }, &loaded, &cms);
        }
    }

    /// Loads a store's Developer ID Application identity, checked, once the Mac's owner approves.
    ///
    /// - `allocator`: Allocator for the store's values.
    /// - `io`: IO for the store.
    /// - `fs`: Reads the first program, whose platform picks the identity.
    /// - `request`: The store, the team and the programs.
    /// - `certificates`: Receives the key and certificate.
    /// - Returns: `error.SecretsStore` naming what is not ready, or that it was not approved.
    fn loadStored(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, request: *const DeveloperIdRequest, certificates: *zigcodesign.certificate.SigningCertificates) !void {
        // What zigsecrets keeps the token under; one it opens covers this team alone.
        const subject = try std.mem.concat(allocator, u8, &.{ zigcodesign.secrets.zigsecrets.signing.SigningToken.mac_prefix, request.team });
        defer allocator.free(subject);
        if (zigcodesign.secrets.zigsecrets.signing.SigningToken.macTeam(subject) == null) return zigcodesign.AppError.fail(error.SecretsStore, "\"{s}\" is not an Apple team ID (10 of A-Z and 0-9)", .{request.team});
        var config = try zigcodesign.secrets.SecretsConfig.forApp(allocator, io, request.store, subject, .sign);
        defer config.deinit();
        // A Developer ID identity has no apps, so this stays empty.
        var profiles = try zigcodesign.signing.ProvisioningProfiles.init(allocator);
        defer profiles.deinit();
        // Every program is a Mac's, so one identity signs them all.
        if (!try zigcodesign.secrets.StoreIdentity.load(allocator, io, fs, &config, request.files.items[0].in, false, certificates, &profiles)) {
            return zigcodesign.AppError.fail(error.SecretsStore, "a Simulator build is not signed with a Developer ID", .{});
        }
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
        if (target.path_type == .machO) if (target.platform) |platform| if (platform == .MACOS) return;
        return zigcodesign.AppError.fail(error.CliGeneralError, "{s} is not a macOS program", .{std.Io.Dir.path.basename(path)});
    }

    /// Fails unless a certificate is a Developer ID Application one: another signs just as well, and other Macs then refuse the program.
    ///
    /// - `allocator`: Allocator for the parse.
    /// - `der`: The certificate.
    /// - Returns: `error.CliGeneralError` naming what it is; allocation and certificate errors.
    fn expectDeveloperId(allocator: std.mem.Allocator, der: []const u8) !void {
        var certificate = try zigcodesign.certificate.AppleCertificate.init(allocator, der);
        defer certificate.deinit();
        const profile = try certificate.appleGuessProfile();
        if (profile == .developerIdApplication) return;
        return zigcodesign.AppError.fail(error.CliGeneralError, "the certificate is not a Developer ID Application one ({s})", .{if (profile) |known| known.name() else "not one of Apple's kinds"});
    }

    /// Reads the command line.
    ///
    /// - `allocator`: Allocator for the request's list.
    /// - `args`: The command line after the program's path.
    /// - Returns: The request, borrowing `args`; `error.InvalidArguments` when an argument is unknown, empty or out of place, a program lacks its identifier or `--out`, or the identity is not one store's or one pair of files'; allocation errors.
    fn parse(allocator: std.mem.Allocator, args: []const [:0]const u8) !DeveloperIdRequest {
        var request: DeveloperIdRequest = .{};
        var open: ?DeveloperIdFile = null;
        for (args[1..]) |arg| {
            const split = std.mem.findScalar(u8, arg, '=') orelse return error.InvalidArguments;
            const name = arg[0..split];
            const value = arg[split + 1 ..];
            if (value.len == 0) return error.InvalidArguments;
            if (open) |*file| {
                if (std.mem.eql(u8, name, "--identifier")) {
                    file.identifier = value;
                } else if (std.mem.eql(u8, name, "--entitlements")) {
                    file.entitlements = value;
                } else if (std.mem.eql(u8, name, "--out")) {
                    if (file.identifier.len == 0) return error.InvalidArguments;
                    file.out = value;
                    try request.files.append(allocator, file.*);
                    open = null;
                } else return error.InvalidArguments;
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
            } else return error.InvalidArguments;
        }
        if (open != null or request.files.items.len == 0) return error.InvalidArguments;
        const stored = request.store.len != 0 and request.team.len != 0;
        const filed = request.certificate.len != 0 and request.key.len != 0;
        const mixed = (request.store.len != 0 or request.team.len != 0) and (request.certificate.len != 0 or request.key.len != 0);
        if (mixed or (!stored and !filed)) return error.InvalidArguments;
        return request;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

const test_mac_team = "ABCDE12345";
const test_mac_subject = "apple/" ++ test_mac_team;

/// A scratch folder holding a macOS program, and identities to sign it with.
const TestMacPlace = struct {
    const Self = @This();
    /// The folder.
    tmp: std.testing.TmpDir,
    /// Owns every path and text here.
    arena: std.heap.ArenaAllocator,
    /// The folder's path.
    root: []const u8 = "",

    /// Makes the folder and the program, `tool`.
    ///
    /// - Returns: The folder, released with `deinit`; propagates failures.
    fn init() !Self {
        var self = Self{ .tmp = std.testing.tmpDir(.{}), .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
        errdefer self.deinit();
        self.root = try self.tmp.dir.realPathFileAlloc(std.testing.io, ".", self.arena.allocator());
        try self.addProgram("tool", .MACOS);
        return self;
    }

    /// Removes the folder.
    ///
    /// - `self`: The folder.
    fn deinit(self: *Self) void {
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// Returns a file's path in the folder.
    ///
    /// - `self`: The folder.
    /// - `name`: The file's name.
    /// - Returns: Its absolute path; allocation errors.
    fn path(self: *Self, name: []const u8) ![]const u8 {
        return std.Io.Dir.path.join(self.arena.allocator(), &.{ self.root, name });
    }

    /// Writes a program for one of Apple's platforms.
    ///
    /// - `self`: The folder.
    /// - `name`: Its name.
    /// - `platform`: The platform.
    /// - Returns: Build and IO errors.
    fn addProgram(self: *Self, name: []const u8, platform: std.macho.PLATFORM) !void {
        var builder = try zigcodesign.macho.MachOBuilder.initAarch64(std.testing.allocator, std.macho.MH_EXECUTE);
        builder.setMachoTarget(.{ .platform = platform, .minimum_os_version = .{ .major = 26, .minor = 0, .patch = 0 }, .sdk_version = .{ .major = 26, .minor = 0, .patch = 0 } });
        const bytes = try builder.writeMacho();
        defer std.testing.allocator.free(bytes);
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = bytes });
    }

    /// Makes an identity of the team's, and writes `<name>.cer` (DER), `<name>.pem` (its certificate) and `<name>.key.pem`.
    ///
    /// - `self`: The folder.
    /// - `name`: Names its files.
    /// - `kind`: What Apple would issue it for.
    /// - Returns: IO and certificate errors.
    fn addIdentity(self: *Self, name: []const u8, kind: zigcodesign.certificate.CertificateProfile) !void {
        const allocator = self.arena.allocator();
        const io = std.testing.io;
        var made = try zigcodesign.certificate.SelfSignedCertificate.create(std.testing.allocator, io, .{ .algorithm = .ecdsa, .profile = kind, .team_id = test_mac_team, .person_name = "Example", .country = "US", .validity_seconds = 365 * std.time.s_per_day });
        defer made.deinit();
        const key_der = try made.privateKeyPkcs8DerOwned();
        defer zigcodesign.secrets.zigsecrets.crypto.Secure.free(std.testing.allocator, key_der);
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.cer", .{name}), .data = made.certificate_der });
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.pem", .{name}), .data = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, made.certificate_der, "CERTIFICATE") });
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.key.pem", .{name}), .data = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, key_der, "PRIVATE KEY") });
    }

    /// Signs a program as `signed`, without a time stamp, so no test reaches the network.
    ///
    /// - `self`: The folder.
    /// - `identity`: The identity; its programs are replaced.
    /// - `name`: The program's name.
    /// - `entitlements`: Its entitlements file, or empty.
    /// - Returns: `DeveloperIdSign.run`'s errors.
    fn sign(self: *Self, identity: DeveloperIdRequest, name: []const u8, entitlements: []const u8) !void {
        var request = identity;
        request.files = .empty;
        try request.files.append(self.arena.allocator(), .{ .in = try self.path(name), .identifier = "com.example.tool", .entitlements = entitlements, .out = try self.path("signed") });
        try DeveloperIdSign.run(std.testing.allocator, std.testing.io, .{ .block = .empty }, &request, "none");
    }

    /// Expects signing to be refused with a reason, and no signed copy to be left.
    ///
    /// - `self`: The folder.
    /// - `identity`: The identity.
    /// - `name`: The program's name.
    /// - `reason`: Part of the reason.
    /// - Returns: The test's failure.
    fn expectRefused(self: *Self, identity: DeveloperIdRequest, name: []const u8, reason: []const u8) !void {
        // SAFETY: describe writes it before it is read.
        var buffer: [DeveloperIdSign.max_reason_bytes]u8 = undefined;
        const text = if (self.sign(identity, name, "")) |_| "signed" else |err| IpaSign.describe(err, &buffer);
        if (std.mem.find(u8, text, reason) == null) {
            std.debug.print("expected \"{s}\" in \"{s}\"\n", .{ reason, text });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.access(std.testing.io, "signed", .{}));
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
    }) |bad| try std.testing.expectError(error.InvalidArguments, DeveloperIdSign.parse(allocator, bad));
}

test "developer id signing with files takes a DER or PEM certificate, and turns on the hardened runtime" {
    const io = std.testing.io;
    var place = try TestMacPlace.init();
    defer place.deinit();
    try place.addIdentity("id", .developerIdApplication);
    try place.tmp.dir.writeFile(io, .{ .sub_path = "tool.entitlements", .data = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>com.example.marker</key><true/></dict></plist>" });
    const before = try place.tmp.dir.readFileAlloc(io, "tool", place.arena.allocator(), std.Io.Limit.unlimited);
    for ([_][]const u8{ "id.cer", "id.pem" }) |certificate| {
        const identity = DeveloperIdRequest{ .certificate = try place.path(certificate), .key = try place.path("id.key.pem") };
        try place.sign(identity, "tool", try place.path("tool.entitlements"));
        const signed = try place.tmp.dir.readFileAlloc(io, "signed", place.arena.allocator(), std.Io.Limit.unlimited);
        for ([_][]const u8{ "Developer ID Application: Example", "com.example.tool", "com.example.marker" }) |text| try std.testing.expect(std.mem.find(u8, signed, text) != null);
        // The code directory: its magic, length and version, then its flags; the runtime's is 0x10000, and ad hoc's 0x2.
        const directory = std.mem.find(u8, signed, "\xfa\xde\x0c\x02").?;
        try std.testing.expectEqual(0x10000, std.mem.readInt(u32, signed[directory + 12 ..][0..4], .big));
    }
    // One file holding both, however it is named for each.
    const both = try std.mem.concat(place.arena.allocator(), u8, &.{ try place.tmp.dir.readFileAlloc(io, "id.key.pem", place.arena.allocator(), std.Io.Limit.unlimited), "\n", try place.tmp.dir.readFileAlloc(io, "id.pem", place.arena.allocator(), std.Io.Limit.unlimited) });
    try place.tmp.dir.writeFile(io, .{ .sub_path = "both.pem", .data = both });
    for ([_][]const u8{ "both.pem", "./both.pem" }) |key| try place.sign(.{ .certificate = try place.path("both.pem"), .key = try std.mem.concat(place.arena.allocator(), u8, &.{ place.root, "/", key }) }, "tool", "");
    // The program itself is as it was.
    try std.testing.expectEqualSlices(u8, before, try place.tmp.dir.readFileAlloc(io, "tool", place.arena.allocator(), std.Io.Limit.unlimited));
}

test "developer id signing with files refuses another kind of certificate, another's key, and what is not a Mac's program" {
    var place = try TestMacPlace.init();
    defer place.deinit();
    try place.addIdentity("id", .developerIdApplication);
    try place.addIdentity("dev", .appleDevelopment);
    try place.addProgram("phone", .IOS);
    try place.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "notes", .data = "not a program" });
    const identity = DeveloperIdRequest{ .certificate = try place.path("id.cer"), .key = try place.path("id.key.pem") };
    try place.expectRefused(identity, "phone", "phone is not a macOS program");
    try place.expectRefused(identity, "notes", "notes is not a macOS program");
    try place.expectRefused(.{ .certificate = try place.path("dev.cer"), .key = try place.path("dev.key.pem") }, "tool", "not a Developer ID Application one (apple-development)");
    try place.expectRefused(.{ .certificate = identity.certificate, .key = try place.path("dev.key.pem") }, "tool", "the key is not the certificate's");
    try place.expectRefused(.{ .certificate = try place.path("gone.cer"), .key = identity.key }, "tool", "gone.cer");
    try place.expectRefused(.{ .certificate = identity.certificate, .key = try place.path("gone.pem") }, "tool", "gone.pem");
}

test "developer id signing from a store asks once, and refuses unapproved, with no token kept, or with no identity there" {
    const io = std.testing.io;
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    defer zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    var place = try TestMacPlace.init();
    defer place.deinit();
    const allocator = place.arena.allocator();
    try place.addIdentity("id", .developerIdApplication);
    const base = "codesign/apple/" ++ test_mac_team ++ "/developerid-app/";
    var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.createWith(std.testing.allocator, io, place.root, "team", "password");
    defer store.deinit();
    try store.set(base ++ "key", try place.tmp.dir.readFileAlloc(io, "id.key.pem", allocator, std.Io.Limit.unlimited));
    try store.set(base ++ "certificate", try place.tmp.dir.readFileAlloc(io, "id.pem", allocator, std.Io.Limit.unlimited));
    var token = try store.addGrant("build", &.{"codesign/apple/" ++ test_mac_team});
    defer token.deinit();
    try store.save();
    const identity = DeveloperIdRequest{ .store = try place.path("team.zsec"), .team = test_mac_team };

    // Refused with no one asked: nothing kept, or nothing to sign.
    try place.expectRefused(identity, "tool", "keeps no token");
    try place.expectRefused(.{ .store = identity.store, .team = "a/b" }, "tool", "is not an Apple team ID");
    try zigcodesign.secrets.zigsecrets.signing.SigningToken.save(test_mac_subject, "team.zsec", &token);
    defer zigcodesign.secrets.zigsecrets.signing.SigningToken.remove(test_mac_subject) catch |err| log.warn("the test keychain kept a token [{any}]", .{err});
    try place.expectRefused(identity, "gone", "gone is not a macOS program");
    try place.tmp.dir.writeFile(io, .{ .sub_path = "bad.plist", .data = "<plist><dict><key>x</dict>" });
    try std.testing.expectError(error.CliGeneralError, place.sign(identity, "tool", try place.path("bad.plist")));
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    zigcodesign.secrets.zigsecrets.access.TestTouchId.approves = false;
    try place.expectRefused(identity, "tool", "was not approved");
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();

    // Two programs, one approval.
    try place.addProgram("second", .MACOS);
    var request = identity;
    for ([_][2][]const u8{ .{ "tool", "one" }, .{ "second", "two" } }) |names| try request.files.append(allocator, .{ .in = try place.path(names[0]), .identifier = "com.example.tool", .out = try place.path(names[1]) });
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
    try place.expectRefused(identity, "tool", "developerid-app/certificate");
}
