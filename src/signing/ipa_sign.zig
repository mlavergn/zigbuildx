const std = @import("std");
const log = std.log.scoped(.zigbuildx_ipa_sign);
const zigcodesign = @import("zigcodesign");
const zigbuildx = @import("../module.zig");

/// Signs a bundle in process, with zigcodesign's module, and uploads it.
///
/// Compiled into the signing tool alone (`src/signing_tool.zig`), which hands
/// `signer` to `IpaRun`. The identity comes from files or from a zigsecrets
/// store, read with the token this Mac keeps for the app once its owner
/// approves; keys stay in this process's memory, and are zeroed there.
pub const IpaSign = struct {
    const Self = @This();
    /// Apple's time-stamp server, which an identity's signature is stamped by; zigcodesign's own default.
    pub const timestamp_url = "http://timestamp.apple.com/ts01";
    /// How long that server may take over one signature, in seconds, before the build fails.
    pub const stall_seconds: u32 = 60;
    /// The longest reason logged for a failure; a longer one is cut short.
    const max_reason_bytes = 1024;

    /// The process's allocator, IO and environment.
    process_init: std.process.Init,
    /// The team's App Store Connect key, read as the app was signed, when it is to be uploaded.
    api_key: ?zigcodesign.secrets.ApiKeyMaterial = null,

    /// Makes a signer that holds nothing yet.
    ///
    /// - `process_init`: The process it runs in.
    /// - Returns: The signer.
    pub fn init(process_init: std.process.Init) Self {
        return Self{ .process_init = process_init };
    }

    /// Zeroes the upload's key.
    ///
    /// - `self`: The signer.
    pub fn deinit(self: *Self) void {
        if (self.api_key) |*key| {
            key.deinit();
        }
        self.api_key = null;
    }

    /// Returns what `IpaRun` calls.
    ///
    /// - `self`: The signer; it stays put while the result is used.
    /// - Returns: Its functions.
    pub fn signer(self: *Self) zigbuildx.packaging.IpaSigner {
        return zigbuildx.packaging.IpaSigner{ .context = self, .sign = Self.sign, .upload = Self.upload };
    }

    /// Signs a copy of a program ad hoc, with the hardened runtime, so no other program can load code into it.
    ///
    /// - `allocator`: Allocator for the signing work.
    /// - `io`: IO for the files.
    /// - `environ`: The process's environment, for zigcodesign's file layer.
    /// - `program`: The program.
    /// - `out`: Where the signed copy goes; its name is the signature's identifier.
    /// - Returns: `error.IpaFailed` with the reason logged.
    pub fn harden(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, program: []const u8, out: []const u8) error{IpaFailed}!void {
        var reason: [Self.max_reason_bytes]u8 = undefined;
        const paths = [_]zigcodesign.config.PathConfig{.{ .binary_identifier = std.Io.Dir.path.basename(out), .code_signature_flags = &.{"runtime"} }};
        Self.signAdHoc(allocator, io, environ, .{
            .paths = &paths,
            .timestamp_url = "none",
            .input_path = program,
            .output_path = out,
        }) catch |err| {
            log.err("cannot sign {s}: {s}", .{ std.Io.Dir.path.basename(program), Self.describe(err, &reason) });
            return error.IpaFailed;
        };
    }

    /// The signing tool's log: zigbuildx's own messages as ever, and of the linked modules' only errors
    /// and what a store's items are about to need (a certificate or profile near its end).
    ///
    /// - `level`: The message's level.
    /// - `scope`: Its scope.
    /// - `format`: Its format.
    /// - `args`: Its arguments.
    pub fn logFn(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
        const own = comptime scope == .default or std.mem.startsWith(u8, @tagName(scope), "zigbuildx");
        // The rest narrate each step at `warn`, which would fill a build's output when nothing is wrong.
        const telling = comptime level == .err or (level == .warn and scope == .zigcodesign_keypath_check);
        if (own or telling) {
            std.log.defaultLog(level, scope, format, args);
        }
    }

    /// Loads an identity from its files, each read once and zeroed. One PEM holding both may be named for each.
    ///
    /// - `certificates`: Receives the key and the certificate.
    /// - `certificate`: The certificate's file, DER or PEM.
    /// - `key`: The key's file, PEM.
    /// - Returns: `error.CliGeneralError` naming a file that cannot be read; PEM, key and certificate errors.
    pub fn loadFiles(certificates: *zigcodesign.certificate.SigningCertificates, certificate: []const u8, key: []const u8) !void {
        // The key is taken from its own file alone, and the certificate from its: either may hold both, and two keys sign nothing.
        var keys = try zigcodesign.certificate.SigningCertificates.init(certificates.allocator, certificates.fs);
        defer keys.deinit();
        const key_data = try Self.readFile(certificates.fs, key);
        defer zigcodesign.secrets.zigsecrets.crypto.Secure.free(certificates.fs.allocator, key_data);
        try keys.addPem(key_data, key);
        const data = try Self.readFile(certificates.fs, certificate);
        defer zigcodesign.secrets.zigsecrets.crypto.Secure.free(certificates.fs.allocator, data);
        if (std.mem.find(u8, data, "-----BEGIN") != null) {
            try certificates.addPem(data, certificate);
        } else {
            try certificates.addCertificateDer(data);
        }
        std.mem.swap(std.ArrayList(*zigcodesign.certificate.InMemoryPrivateKey), &certificates.keys, &keys.keys);
    }

    /// Fails unless a file is an entitlements plist, so a bad one is named before anyone is asked to approve.
    ///
    /// - `allocator`: Allocator for the parse.
    /// - `fs`: Reads the file.
    /// - `path`: The file.
    /// - Returns: `error.CliGeneralError` naming the file and what is wrong; allocation errors.
    pub fn expectEntitlements(allocator: std.mem.Allocator, fs: *const zigcodesign.fs.FileSystem, path: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const data = try Self.readFile(fs, path);
        defer fs.allocator.free(data);
        const value = zigcodesign.plist.Value.parseXml(arena.allocator(), data) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return zigcodesign.AppError.fail(error.CliGeneralError, "the entitlements in {s} are not an XML plist [{t}]", .{ path, err }),
        };
        if (value != .dictionary) {
            return zigcodesign.AppError.fail(error.CliGeneralError, "the entitlements in {s} are not a dictionary", .{path});
        }
    }

    /// Fails unless an identity was loaded whose key is its certificate's, in date.
    ///
    /// - `allocator`: Allocator for the comparison.
    /// - `loaded`: The identity.
    /// - `certificates`: What it was loaded from, its certificate first.
    /// - `key_name`: The key's file, or what else to call it in the message.
    /// - `now_s`: Now, Unix seconds.
    /// - Returns: `error.CliGeneralError` naming what is wrong; allocation and certificate errors.
    pub fn expectIdentity(allocator: std.mem.Allocator, loaded: *const zigcodesign.certificate.LoadedIdentity, certificates: *const zigcodesign.certificate.SigningCertificates, key_name: []const u8, now_s: i64) !void {
        // zigcodesign skips a PEM block it does not read (an encrypted key, say), and with no key signs ad hoc.
        const key = loaded.key orelse
            return zigcodesign.AppError.fail(error.CliGeneralError, "{s} is not one that can sign: it must be an unencrypted PKCS#8 PEM, as `openssl pkcs8 -topk8 -nocrypt` writes it", .{key_name});
        // A key is only loaded with a certificate.
        var certificate = try zigcodesign.certificate.AppleCertificate.init(allocator, certificates.certs.items[0]);
        defer certificate.deinit();
        const public_key = try key.key.publicKeyDataOwned();
        defer key.key.allocator.free(public_key);
        if (!std.mem.eql(u8, public_key, try certificate.x509.getPublicKeyBytes())) {
            return zigcodesign.AppError.fail(error.CliGeneralError, "the key is not the certificate's: they are from different identities", .{});
        }
        if (certificate.timeConstraintsValid(now_s)) {
            return;
        }
        // SAFETY: writeRfc3339 writes it before it is read.
        var date: [32]u8 = undefined;
        var writer = std.Io.Writer.fixed(&date);
        const expired = now_s > certificate.notAfter();
        const limit = if (expired) certificate.notAfter() else certificate.notBefore();
        try zigcodesign.certificate.AppleCertificate.writeRfc3339(limit, &writer);
        const reason = if (expired) "expired on" else "is not valid until";
        return zigcodesign.AppError.fail(error.CliGeneralError, "the certificate {s} {s}", .{ reason, writer.buffered() });
    }

    /// Returns why zigcodesign failed.
    ///
    /// - `err`: Its error.
    /// - `buffer`: Holds the text; a longer reason is cut short.
    /// - Returns: The reason, a slice of `buffer`.
    pub fn describe(err: anyerror, buffer: []u8) []const u8 {
        var writer = std.Io.Writer.fixed(buffer);
        zigcodesign.AppError.describe(err, &writer) catch |cut| log.debug("the reason did not fit [{any}]", .{cut});
        return writer.buffered();
    }

    /// Signs `signature.app` in place.
    ///
    /// - `context`: The signer.
    /// - `signature`: The bundle and what signs it.
    /// - Returns: `error.IpaFailed` with the reason logged.
    fn sign(context: *anyopaque, signature: zigbuildx.packaging.IpaSignature) error{IpaFailed}!void {
        const self: *Self = @ptrCast(@alignCast(context));
        var reason: [Self.max_reason_bytes]u8 = undefined;
        self.deinit();
        self.api_key = Self.run(self.process_init.gpa, self.process_init.io, self.process_init.minimal.environ, signature, Self.timestamp_url) catch |err| {
            log.err("cannot sign {s}: {s}", .{ std.Io.Dir.path.basename(signature.app), Self.describe(err, &reason) });
            return error.IpaFailed;
        };
    }

    /// Uploads the `.ipa` of the app signed last.
    ///
    /// - `context`: The signer.
    /// - `ipa`: The `.ipa`.
    /// - `platform`: The app's platform.
    /// - Returns: `error.IpaFailed` with the reason logged.
    fn upload(context: *anyopaque, ipa: []const u8, platform: zigbuildx.packaging.IpaPlatform) error{IpaFailed}!void {
        const self: *Self = @ptrCast(@alignCast(context));
        const key = if (self.api_key) |*read| read else {
            log.err("no App Store Connect key was read to upload {s} with", .{std.Io.Dir.path.basename(ipa)});
            return error.IpaFailed;
        };
        return zigbuildx.packaging.IpaUpload.run(self.process_init.arena.allocator(), self.process_init.io, &zigbuildx.packaging.IpaUpload.altool, self.process_init.environ_map.get("TMPDIR"), ipa, platform, .{ .issuer_id = key.issuer_id, .key_id = key.key_id, .private_key = key.private_key });
    }

    /// Signs with no identity.
    ///
    /// - `allocator`: Allocator for the signing work.
    /// - `io`: IO for the files.
    /// - `environ`: The process's environment.
    /// - `options`: What is signed, and how.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn signAdHoc(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, options: zigcodesign.command.SignOptions) !void {
        var fs = try zigcodesign.fs.FileSystem.init(allocator, io, environ);
        defer fs.deinit();
        var command = try zigcodesign.command.Sign.init(allocator, io, &fs);
        defer command.deinit();
        try command.run(options, null, null);
    }

    /// Reads a file the build names.
    ///
    /// - `fs`: Reads the file; its allocator owns the contents.
    /// - `path`: The file.
    /// - Returns: The contents; `error.CliGeneralError` naming a file that cannot be read; allocation errors.
    fn readFile(fs: *const zigcodesign.fs.FileSystem, path: []const u8) ![]u8 {
        return fs.readCredential(path) catch |err| switch (err) {
            error.OutOfMemory, error.CliGeneralError => return err,
            else => return zigcodesign.AppError.fail(error.CliGeneralError, "cannot read {s} [{t}]", .{ path, err }),
        };
    }

    /// Loads the identity and signs; with an upload to come, reads its key first, so a missing one costs no signature.
    ///
    /// - `allocator`: Allocator for the signing work.
    /// - `io`: IO for the bundle, the identity and the time stamp.
    /// - `environ`: The process's environment.
    /// - `signature`: The bundle and what signs it.
    /// - `timestamp`: The time-stamp server, or `none`.
    /// - Returns: The upload's key, whose `deinit` zeroes it, or null when nothing is uploaded; zigcodesign's errors, their detail in its `AppError`.
    fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, signature: zigbuildx.packaging.IpaSignature, timestamp: []const u8) !?zigcodesign.secrets.ApiKeyMaterial {
        var api_key: ?zigcodesign.secrets.ApiKeyMaterial = null;
        errdefer if (api_key) |*key| {
            key.deinit();
        };
        var fs = try zigcodesign.fs.FileSystem.init(allocator, io, environ);
        defer fs.deinit();
        // Owns what the entitlements' expansion makes.
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        var entitlements = signature.entitlements;
        var template: ?zigbuildx.packaging.EntitlementsTemplate = null;
        if (entitlements.len != 0) {
            try Self.expectEntitlements(allocator, &fs, entitlements);
            template = try Self.readTemplate(arena.allocator(), &fs, entitlements, signature.store.len != 0 or signature.team.len != 0);
        }
        var team = signature.team;
        var certificates = try zigcodesign.certificate.SigningCertificates.init(allocator, &fs);
        defer certificates.deinit();
        var profiles = try zigcodesign.signing.ProvisioningProfiles.init(allocator);
        defer profiles.deinit();
        if (signature.store.len != 0) {
            const use: zigcodesign.secrets.zigsecrets.signing.SigningPurpose = if (signature.upload) .upload else .sign;
            var config = try zigcodesign.secrets.SecretsConfig.forApp(allocator, io, signature.store, signature.identifier, use);
            defer config.deinit();
            if (signature.upload) {
                api_key = try zigcodesign.secrets.StoreIdentity.apiKey(allocator, io, &config);
            }
            // False means a Simulator build, which is never signed from the store.
            if (!try zigcodesign.secrets.StoreIdentity.load(allocator, io, &fs, &config, signature.app, signature.development, &certificates, &profiles)) {
                return zigcodesign.AppError.fail(error.SecretsStore, "a Simulator build is signed ad hoc, never from the store", .{});
            }
            team = try arena.allocator().dupe(u8, (try zigcodesign.secrets.KeypathRef.parse(config.keypath)).team);
        } else if (signature.certificate.len != 0) {
            try Self.loadFiles(&certificates, signature.certificate, signature.key);
        }
        var loaded = try zigcodesign.certificate.LoadedIdentity.init(allocator, io, &certificates);
        defer loaded.deinit();
        if (signature.store.len != 0 or signature.certificate.len != 0) {
            const key_name = if (signature.store.len != 0) "the store's key" else signature.key;
            try Self.expectIdentity(allocator, &loaded, &certificates, key_name, zigcodesign.Clock.unixSeconds(io));
        }
        if (signature.profile.len != 0) {
            try Self.expectProfile(allocator, io, &fs, signature.profile, certificates.certs.items[0]);
        }
        if (template) |*found| {
            // zigcodesign takes a file; the consumer's own is never written to.
            entitlements = try std.Io.Dir.path.join(arena.allocator(), &.{ signature.work, "expanded.entitlements" });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = entitlements, .data = try found.expanded(arena.allocator(), team, signature.identifier) });
        }
        const apple = zigcodesign.signing.AppleCmsProvider.init();
        const cms = apple.provider();
        var command = try zigcodesign.command.Sign.init(allocator, io, &fs);
        defer command.deinit();
        const paths = [_]zigcodesign.config.PathConfig{.{ .entitlements_xml_file = entitlements }};
        try command.run(.{
            .paths = if (entitlements.len != 0) &paths else &.{},
            .timestamp_url = timestamp,
            .timestamp_stall_seconds = Self.stall_seconds,
            .input_path = signature.app,
            .provisioning_profiles = &profiles,
        }, &loaded, &cms);
        return api_key;
    }

    /// Reads an entitlements file's variables, failing on one that cannot be expanded, so it is named before anyone is asked to approve.
    ///
    /// - `allocator`: Owns the text; an arena.
    /// - `fs`: Reads the file.
    /// - `path`: The file.
    /// - `has_team`: Whether the team that signs is, or will be, known.
    /// - Returns: The template, or null when it names no variable; `error.CliGeneralError` naming the file and what is wrong; allocation errors.
    fn readTemplate(allocator: std.mem.Allocator, fs: *const zigcodesign.fs.FileSystem, path: []const u8, has_team: bool) !?zigbuildx.packaging.EntitlementsTemplate {
        const data = try Self.readFile(fs, path);
        defer fs.allocator.free(data);
        const template = zigbuildx.packaging.EntitlementsTemplate.init(try allocator.dupe(u8, data));
        if (!template.hasVariables()) {
            return null;
        }
        if (try template.problem(allocator, has_team)) |reason| {
            return zigcodesign.AppError.fail(error.CliGeneralError, "the entitlements in {s} {s}", .{ path, reason });
        }
        return template;
    }

    /// Fails unless a provisioning profile holds the signing certificate and is in date.
    ///
    /// - `allocator`: Allocator for the parse.
    /// - `io`: The clock.
    /// - `fs`: Reads the profile.
    /// - `path`: The profile.
    /// - `certificate_der`: The signing certificate.
    /// - Returns: `error.ProvisioningProfile` naming what is wrong; read errors.
    fn expectProfile(allocator: std.mem.Allocator, io: std.Io, fs: *const zigcodesign.fs.FileSystem, path: []const u8, certificate_der: []const u8) !void {
        const data = try fs.readFile(path);
        defer fs.allocator.free(data);
        // No team: with one, zigcodesign takes a distribution identity for the App Store's and refuses an Ad Hoc
        // profile. A profile that holds the certificate is its team's.
        try zigcodesign.signing.ProvisioningProfiles.check(allocator, data, certificate_der, null, zigcodesign.Clock.unixSeconds(io));
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// The team of the tests' identities.
const test_team = "ABCDE12345";
/// The bundle identifier of the tests' app.
const test_app = "com.example.app";
/// The ID of the tests' App Store Connect key.
const test_key_id = "ABCDE12345";

/// A self-signed identity in the scratch folder.
const TestIdentity = struct {
    const Self = @This();
    /// Its certificate, DER.
    certificate_der: []const u8,
    /// Its certificate, PEM.
    certificate_pem: []const u8,
    /// Its key, PEM.
    key_pem: []const u8,
    /// `certificate_pem`'s file.
    certificate: []const u8,
    /// `key_pem`'s file.
    key: []const u8,
};

/// A scratch folder holding an unsigned device app, `com.example.app`, and a
/// store with a development identity and profile for it.
const TestPlace = struct {
    const Self = @This();
    /// The folder.
    tmp: std.testing.TmpDir,
    /// Owns every path and text here.
    arena: std.heap.ArenaAllocator,
    /// `App.app`.
    app: []const u8 = "",
    /// Its executable.
    executable: []const u8 = "",
    /// The store.
    store: []const u8 = "",
    /// A token over the team.
    // SAFETY: init grants it before the place is returned.
    token: zigcodesign.secrets.zigsecrets.access.AccessToken = undefined,
    /// A token over no team.
    // SAFETY: init grants it before the place is returned.
    stray_token: zigcodesign.secrets.zigsecrets.access.AccessToken = undefined,
    /// The identity's certificate, PEM.
    certificate: []const u8 = "",
    /// Its key, PEM.
    key: []const u8 = "",
    /// An entitlements file.
    entitlements: []const u8 = "",

    /// Makes the folder and what it holds.
    ///
    /// - `io`: IO for the files and the keys.
    /// - Returns: The place, released with `deinit`; propagates failures.
    fn init(io: std.Io) !Self {
        const gpa = std.testing.allocator;
        var self = Self{ .tmp = std.testing.tmpDir(.{}), .arena = std.heap.ArenaAllocator.init(gpa) };
        errdefer self.deinit();
        const allocator = self.arena.allocator();
        const root = try self.tmp.dir.realPathFileAlloc(io, ".", allocator);

        const identity = try self.addIdentity(io, "example", .appleDevelopment);
        const profile = try self.profileFor(identity, "2099-01-01T00:00:00Z", true);

        var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.createWith(gpa, io, root, "team", "password");
        defer store.deinit();
        const prefix = "codesign/apple/" ++ test_team ++ "/development/";
        try store.set(prefix ++ "key", identity.key_pem);
        try store.set(prefix ++ "certificate", identity.certificate_pem);
        try store.set(prefix ++ "app/bundle-id", "com.example.app");
        try store.set(prefix ++ "app/profile", profile);
        try store.set("other/thing", "x");
        self.token = try store.addGrant("build", &.{"codesign/apple/" ++ test_team});
        self.stray_token = try store.addGrant("stray", &.{"other"});
        try store.save();
        try self.keep(&self.token);
        self.store = try std.Io.Dir.path.join(allocator, &.{ root, "team.zsec" });

        var builder = try zigcodesign.macho.MachOBuilder.initAarch64(gpa, std.macho.MH_EXECUTE);
        builder.setMachoTarget(.{ .platform = .IOS, .minimum_os_version = .{ .major = 17, .minor = 0, .patch = 0 }, .sdk_version = .{ .major = 17, .minor = 0, .patch = 0 } });
        const executable = try builder.writeMacho();
        defer gpa.free(executable);
        try self.tmp.dir.createDirPath(io, "App.app");
        try self.tmp.dir.writeFile(io, .{ .sub_path = "App.app/App", .data = executable });
        try self.tmp.dir.writeFile(io, .{ .sub_path = "App.app/Info.plist", .data = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.app</string><key>CFBundleExecutable</key><string>App</string></dict></plist>" });
        // A colon in the name: a path, never zigcodesign's `scope:path`.
        try self.tmp.dir.writeFile(io, .{ .sub_path = "app:1.entitlements", .data = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>com.example.marker</key><true/></dict></plist>" });
        self.app = try std.Io.Dir.path.join(allocator, &.{ root, "App.app" });
        self.executable = try std.Io.Dir.path.join(allocator, &.{ self.app, "App" });
        self.certificate = identity.certificate;
        self.key = identity.key;
        self.entitlements = try std.Io.Dir.path.join(allocator, &.{ root, "app:1.entitlements" });
        return self;
    }

    /// Removes the folder.
    ///
    /// - `self`: The place.
    fn deinit(self: *Self) void {
        zigcodesign.secrets.zigsecrets.signing.SigningToken.remove(test_app) catch |err| log.warn("the test keychain kept a token [{any}]", .{err});
        zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// Keeps a token for the app, in the test build's keychain, as ZigSecrets does.
    ///
    /// - `self`: The place.
    /// - `token`: The token.
    /// - Returns: The keychain's errors.
    fn keep(self: *Self, token: *const zigcodesign.secrets.zigsecrets.access.AccessToken) !void {
        _ = self;
        try zigcodesign.secrets.zigsecrets.signing.SigningToken.save(test_app, "team.zsec", token);
    }

    /// Changes entries of the store, as ZigSecrets does.
    ///
    /// - `self`: The place.
    /// - `entries`: (name, value) pairs, the names under the team.
    /// - Returns: The store's errors.
    fn setEntries(self: *Self, entries: []const [2][]const u8) !void {
        const allocator = std.testing.allocator;
        var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.openFile(allocator, std.testing.io, try zigcodesign.secrets.zigsecrets.store.SecretsFile.init(allocator, std.testing.io, self.store));
        defer store.deinit();
        try store.unlockWith("password");
        for (entries) |entry| {
            try store.set(try self.arena.allocator().print("codesign/apple/{s}/{s}", .{ test_team, entry[0] }), entry[1]);
        }
        try store.save();
    }

    /// Writes a file in the folder.
    ///
    /// - `self`: The place.
    /// - `io`: IO for the file.
    /// - `name`: Its name.
    /// - `data`: Its contents.
    /// - Returns: Its absolute path; IO errors.
    fn addFile(self: *Self, io: std.Io, name: []const u8, data: []const u8) ![]const u8 {
        try self.tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
        return self.tmp.dir.realPathFileAlloc(io, name, self.arena.allocator());
    }

    /// Makes an identity for the team, valid from now for a year, and writes its files.
    ///
    /// - `self`: The place.
    /// - `io`: IO for the files and the key.
    /// - `name`: Names its files.
    /// - `kind`: What Apple would issue it for.
    /// - Returns: The identity; IO and certificate errors.
    fn addIdentity(self: *Self, io: std.Io, name: []const u8, kind: zigcodesign.certificate.CertificateProfile) !TestIdentity {
        const gpa = std.testing.allocator;
        const allocator = self.arena.allocator();
        var made = try zigcodesign.certificate.SelfSignedCertificate.create(gpa, io, zigcodesign.certificate.SelfSignedCertificateOptions{
            .algorithm = .ecdsa,
            .profile = kind,
            .team_id = test_team,
            .person_name = "Example",
            .country = "US",
            .validity_seconds = 365 * std.time.s_per_day,
        });
        defer made.deinit();
        const key_der = try made.privateKeyPkcs8DerOwned();
        defer zigcodesign.secrets.zigsecrets.crypto.Secure.free(gpa, key_der);
        const key_pem = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, key_der, "PRIVATE KEY");
        const certificate_pem = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, made.certificate_der, "CERTIFICATE");
        return TestIdentity{
            .certificate_der = try allocator.dupe(u8, made.certificate_der),
            .certificate_pem = certificate_pem,
            .key_pem = key_pem,
            .certificate = try self.addFile(io, try allocator.print("{s}.certificate.pem", .{name}), certificate_pem),
            .key = try self.addFile(io, try allocator.print("{s}.key.pem", .{name}), key_pem),
        };
    }

    /// Makes a profile for the app that lists devices.
    ///
    /// - `self`: The place.
    /// - `identity`: Whose certificate it holds.
    /// - `expires`: When it ends, `2099-01-01T00:00:00Z`.
    /// - `development`: Whether a debugger may attach (Development), else Ad Hoc.
    /// - Returns: The profile; allocation errors.
    fn profileFor(self: *Self, identity: TestIdentity, expires: []const u8, development: bool) ![]const u8 {
        const allocator = self.arena.allocator();
        const says = zigcodesign.secrets.zigsecrets.signing.TestProfile{
            .team = test_team,
            .app_id = test_team ++ ".com.example.app",
            .expires = expires,
            .certificate = identity.certificate_der,
            .devices = true,
            .get_task_allow = development,
        };
        return zigcodesign.secrets.zigsecrets.signing.TestSigning.profile(allocator, try zigcodesign.secrets.zigsecrets.signing.TestSigning.plist(allocator, says), false);
    }

    /// Signs without a time stamp, so no test reaches the network.
    ///
    /// - `self`: The place.
    /// - `signature`: What signs the app; its `app` and `identifier` are the place's.
    /// - Returns: `IpaSign.run`'s errors.
    fn sign(self: *const Self, signature: zigbuildx.packaging.IpaSignature) !void {
        var with_app = signature;
        with_app.app = self.app;
        with_app.identifier = test_app;
        with_app.work = std.Io.Dir.path.dirname(self.app).?;
        var key = try IpaSign.run(std.testing.allocator, std.testing.io, .{ .block = .empty }, with_app, "none");
        if (key) |*read| {
            defer read.deinit();
            try std.testing.expect(signature.upload);
            try std.testing.expectEqualStrings(test_key_id, read.key_id);
        } else {
            try std.testing.expect(!signature.upload);
        }
    }

    /// Reports whether the signed executable holds some bytes: an entitlement's key, a certificate's name.
    ///
    /// - `self`: The place.
    /// - `bytes`: The bytes.
    /// - Returns: `true` when it does; IO errors.
    fn signedHolds(self: *Self, bytes: []const u8) !bool {
        const data = try self.tmp.dir.readFileAlloc(std.testing.io, "App.app/App", self.arena.allocator(), std.Io.Limit.limited(1 << 24));
        return std.mem.find(u8, data, bytes) != null;
    }

    /// Expects signing to be refused with a reason, and the app left unsigned.
    ///
    /// - `self`: The place.
    /// - `signature`: What signs the app.
    /// - `reason`: Part of the reason.
    /// - Returns: `error.TestUnexpectedResult` when it signs, says something else or leaves a signature.
    fn expectRefused(self: *const Self, signature: zigbuildx.packaging.IpaSignature, reason: []const u8) !void {
        var buffer: [IpaSign.max_reason_bytes]u8 = undefined;
        const text = if (self.sign(signature)) |_| "signed" else |err| IpaSign.describe(err, &buffer);
        if (std.mem.find(u8, text, reason) == null) {
            log.warn("expected \"{s}\" in \"{s}\"", .{ reason, text });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.statFile(std.testing.io, "App.app/_CodeSignature/CodeResources", .{}));
    }
};

test "signing from a store embeds the app's profile and signs with its identity" {
    var place = try TestPlace.init(std.testing.io);
    defer place.deinit();
    try place.sign(.{
        .app = "",
        .store = place.store,
        .development = true,
        .entitlements = place.entitlements,
    });
    _ = try place.tmp.dir.statFile(std.testing.io, "App.app/embedded.mobileprovision", .{});
    _ = try place.tmp.dir.statFile(std.testing.io, "App.app/_CodeSignature/CodeResources", .{});
    try std.testing.expect(try place.signedHolds("Apple Development: Example"));
    try std.testing.expect(try place.signedHolds("com.example.marker"));
}

test "signing from a store refuses without a token kept, with a stray or another store's, unapproved, and what the store lacks" {
    var place = try TestPlace.init(std.testing.io);
    defer place.deinit();
    const from_store: zigbuildx.packaging.IpaSignature = .{
        .app = "",
        .store = place.store,
        .development = true,
        .entitlements = place.entitlements,
    };
    // The store holds a development identity alone.
    var changed = from_store;
    changed.development = false;
    try place.expectRefused(changed, "appstore");
    changed = from_store;
    changed.store = "/nonexistent/team.zsec";
    try place.expectRefused(changed, "cannot open");
    // An upload reads the team's App Store Connect key before it signs.
    changed = from_store;
    changed.upload = true;
    try place.expectRefused(changed, "asc-");
    try std.testing.expect(!zigcodesign.secrets.zigsecrets.access.TestTouchId.last_allowed_recent);
    zigcodesign.secrets.zigsecrets.access.TestTouchId.approves = false;
    try place.expectRefused(from_store, "was not approved");
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();

    try place.keep(&place.stray_token);
    try place.expectRefused(from_store, "covers no single");
    // Refused with no one asked: nothing kept, or not this store's.
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    var stranger = zigcodesign.secrets.zigsecrets.access.AccessToken.generate(std.testing.io);
    defer stranger.deinit();
    try place.keep(&stranger);
    try place.expectRefused(from_store, "not one of");
    try zigcodesign.secrets.zigsecrets.signing.SigningToken.remove(test_app);
    try place.expectRefused(from_store, "keeps no token");
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
}

test "signing for an upload hands over the team's App Store Connect key, asking whatever was unlocked" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    try place.setEntries(&.{
        .{ "asc-issuer-id", "12345678-1234-1234-1234-123456789012" },
        .{ "asc-key-id", test_key_id },
        // Apple's key is EC P-256 in PKCS#8, as the test identity's.
        .{ "asc-key", try std.Io.Dir.cwd().readFileAlloc(io, place.key, place.arena.allocator(), std.Io.Limit.limited(4096)) },
    });
    try place.sign(.{
        .app = "",
        .store = place.store,
        .development = true,
        .upload = true,
        .entitlements = place.entitlements,
    });
    try std.testing.expectEqual(1, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    try std.testing.expect(!zigcodesign.secrets.zigsecrets.access.TestTouchId.last_allowed_recent);
    try std.testing.expect(try place.signedHolds("Apple Development: Example"));
}

test "signing from a store names its key when zigcodesign cannot sign with it" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const allocator = place.arena.allocator();
    const pem = try std.Io.Dir.cwd().readFileAlloc(io, place.key, allocator, std.Io.Limit.limited(4096));
    // zigsecrets' check reads a key under this label, and zigcodesign's loader does not.
    try place.setEntries(&.{.{ "development/key", try std.mem.replaceOwned(u8, allocator, pem, " PRIVATE KEY", " EC PRIVATE KEY") }});
    try place.expectRefused(.{
        .app = "",
        .store = place.store,
        .development = true,
        .entitlements = place.entitlements,
    }, "the store's key is not one that can sign");
}

test "signing with an identity's files takes a DER certificate, and one PEM holding both, however each is spelled" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const allocator = place.arena.allocator();
    const other = try place.addIdentity(io, "other", .appleDistribution);
    try place.sign(.{ .app = "", .certificate = try place.addFile(io, "other.cer", other.certificate_der), .key = other.key });
    try std.testing.expect(try place.signedHolds("Apple Distribution: Example"));
    const both = try place.addFile(io, "both.pem", try std.mem.concat(allocator, u8, &.{ other.key_pem, "\n", other.certificate_pem }));
    const respelled = try std.Io.Dir.path.join(allocator, &.{ std.Io.Dir.path.dirname(place.app).?, "App.app", "..", "both.pem" });
    for ([_][]const u8{ both, respelled, other.key }) |key| {
        // Signed ad hoc between, so each finds the certificate its own signature put there.
        try place.sign(.{ .app = "", .entitlements = place.entitlements });
        try std.testing.expect(!try place.signedHolds("Apple Distribution: Example"));
        try place.sign(.{ .app = "", .certificate = both, .key = key });
        try std.testing.expect(try place.signedHolds("Apple Distribution: Example"));
    }
}

test "signing names entitlements that do not read, before anyone is asked" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    for ([_][2][]const u8{ .{ "<plist><dict><key>x</dict>", "bad.plist are not an XML plist" }, .{ "<plist version=\"1.0\"><array/></plist>", "bad.plist are not a dictionary" } }) |bad| {
        const entitlements = try place.addFile(io, "bad.plist", bad[0]);
        try place.expectRefused(.{
            .app = "",
            .store = place.store,
            .development = true,
            .entitlements = entitlements,
        }, bad[1]);
    }
    try place.expectRefused(.{
        .app = "",
        .store = place.store,
        .development = true,
        .entitlements = "/nonexistent/gone.plist",
    }, "cannot read /nonexistent/gone.plist");
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
}

test "signing expands the entitlements' variables with the team that signs and the app" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const text = "<plist version=\"1.0\"><dict><key>application-identifier</key><string>$(AppIdentifierPrefix)$(CFBundleIdentifier)</string><key>com.apple.developer.team-identifier</key><string>$(TeamIdentifier)</string></dict></plist>";
    const entitlements = try place.addFile(io, "app.entitlements", text);
    // The store's token says the team; a profile's team comes with it.
    for ([_]zigbuildx.packaging.IpaSignature{
        .{
            .app = "",
            .store = place.store,
            .development = true,
            .entitlements = entitlements,
        },
        .{
            .app = "",
            .certificate = place.certificate,
            .key = place.key,
            .team = test_team,
            .entitlements = entitlements,
        },
    }) |signature| {
        // Others between: signed with none, the app would keep the last ones.
        try place.sign(.{ .app = "", .entitlements = place.entitlements });
        try std.testing.expect(!try place.signedHolds("<string>" ++ test_team ++ "." ++ test_app ++ "</string>"));
        try place.sign(signature);
        try std.testing.expect(try place.signedHolds("<string>" ++ test_team ++ "." ++ test_app ++ "</string>"));
        try std.testing.expect(try place.signedHolds("<string>" ++ test_team ++ "</string>"));
        try std.testing.expect(!try place.signedHolds("$("));
    }
    // The file itself is left as it was.
    try std.testing.expectEqualStrings(text, try place.tmp.dir.readFileAlloc(io, "app.entitlements", place.arena.allocator(), std.Io.Limit.limited(4096)));
    // Ad hoc there is no team, but the app is known.
    try place.sign(.{ .app = "", .entitlements = try place.addFile(io, "adhoc.entitlements", "<plist version=\"1.0\"><dict><key>group</key><string>group.$(CFBundleIdentifier)</string></dict></plist>") });
    try std.testing.expect(try place.signedHolds("<string>group." ++ test_app ++ "</string>"));
}

test "signing names an entitlements variable it cannot expand, before anyone is asked" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    const unknown = try place.addFile(io, "unknown.entitlements", "<plist version=\"1.0\"><dict><key>x</key><string>$(PRODUCT_NAME)</string></dict></plist>");
    try place.expectRefused(.{
        .app = "",
        .store = place.store,
        .development = true,
        .entitlements = unknown,
    }, "unknown.entitlements name $(PRODUCT_NAME)");
    const teamed = try place.addFile(io, "teamed.entitlements", "<plist version=\"1.0\"><dict><key>x</key><string>$(TeamIdentifier)</string></dict></plist>");
    try place.expectRefused(.{ .app = "", .entitlements = teamed }, "says which team signs");
    try place.expectRefused(.{
        .app = "",
        .certificate = place.certificate,
        .key = place.key,
        .entitlements = teamed,
    }, "says which team signs");
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
}

test "signing with an identity's files, then ad hoc, reads no store" {
    var place = try TestPlace.init(std.testing.io);
    defer place.deinit();
    try place.sign(.{ .app = "", .certificate = place.certificate, .key = place.key });
    try std.testing.expect(try place.signedHolds("Apple Development: Example"));
    try place.sign(.{ .app = "", .entitlements = place.entitlements });
    try std.testing.expect(!try place.signedHolds("Apple Development: Example"));
    try std.testing.expect(try place.signedHolds("com.example.marker"));
}

test "signing with an identity's files refuses a key it cannot read, another identity's key, and never signs ad hoc instead" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const from_files: zigbuildx.packaging.IpaSignature = .{ .app = "", .certificate = place.certificate, .key = place.key };
    var changed = from_files;
    // zigcodesign ignores a block it does not know by its label.
    for ([_][]const u8{ "ENCRYPTED PRIVATE KEY", "EC PRIVATE KEY" }) |label| {
        changed.key = try place.addFile(io, "unread.pem", try place.arena.allocator().print("-----BEGIN {s}-----\nAAAA\n-----END {s}-----\n", .{ label, label }));
        try place.expectRefused(changed, "unread.pem is not one that can sign");
    }
    const stranger = try place.addIdentity(io, "stranger", .appleDevelopment);
    changed.key = stranger.key;
    try place.expectRefused(changed, "the key is not the certificate's");
}

test "signing with an identity's files refuses a certificate out of date" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    var fs = try zigcodesign.fs.FileSystem.init(allocator, io, .{ .block = .empty });
    defer fs.deinit();
    var certificates = try zigcodesign.certificate.SigningCertificates.init(allocator, &fs);
    defer certificates.deinit();
    try certificates.resolve(&.{ .pem_files = &.{ place.key, place.certificate } }, false);
    var loaded = try zigcodesign.certificate.LoadedIdentity.init(allocator, io, &certificates);
    defer loaded.deinit();
    const now = zigcodesign.Clock.unixSeconds(io);
    try IpaSign.expectIdentity(allocator, &loaded, &certificates, place.key, now);
    // SAFETY: describe writes it before it is read.
    var buffer: [IpaSign.max_reason_bytes]u8 = undefined;
    const year = 365 * std.time.s_per_day;
    try std.testing.expectError(error.CliGeneralError, IpaSign.expectIdentity(allocator, &loaded, &certificates, place.key, now + 2 * year));
    try std.testing.expect(std.mem.find(u8, IpaSign.describe(error.CliGeneralError, &buffer), "the certificate expired on 2") != null);
    try std.testing.expectError(error.CliGeneralError, IpaSign.expectIdentity(allocator, &loaded, &certificates, place.key, now - year));
    try std.testing.expect(std.mem.find(u8, IpaSign.describe(error.CliGeneralError, &buffer), "is not valid until 2") != null);
}

test "signing with an identity's files refuses a profile that expired or lacks the certificate, and takes an Ad Hoc one" {
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const identity = try place.addIdentity(io, "distribution", .appleDistribution);
    const stranger = try place.addIdentity(io, "stranger", .appleDistribution);
    var signature: zigbuildx.packaging.IpaSignature = .{ .app = "", .certificate = identity.certificate, .key = identity.key };
    signature.profile = try place.addFile(io, "expired.mobileprovision", try place.profileFor(identity, "2020-01-01T00:00:00Z", false));
    try place.expectRefused(signature, "has expired");
    signature.profile = try place.addFile(io, "stranger.mobileprovision", try place.profileFor(stranger, "2099-01-01T00:00:00Z", false));
    try place.expectRefused(signature, "does not include the signing certificate");
    signature.profile = try place.addFile(io, "adhoc.mobileprovision", try place.profileFor(identity, "2099-01-01T00:00:00Z", false));
    try place.sign(signature);
    try std.testing.expect(try place.signedHolds("Apple Distribution: Example"));
}

test "signing the tool itself turns on the hardened runtime, the same bytes every time" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var place = try TestPlace.init(io);
    defer place.deinit();
    const scratch = place.arena.allocator();
    const root = std.Io.Dir.path.dirname(place.app).?;
    var signed: [2][]const u8 = undefined;
    for (&signed, [_][]const u8{ "one", "two" }) |*bytes, folder| {
        try place.tmp.dir.createDirPath(io, folder);
        const out = try std.Io.Dir.path.join(scratch, &.{ root, folder, "tool" });
        try IpaSign.harden(allocator, io, .{ .block = .empty }, place.executable, out);
        bytes.* = try std.Io.Dir.cwd().readFileAlloc(io, out, scratch, std.Io.Limit.limited(1 << 24));
    }
    try std.testing.expectEqualSlices(u8, signed[0], signed[1]);
    // The code directory: its magic, length and version, then its flags; the runtime's is 0x10000.
    const directory = std.mem.find(u8, signed[0], "\xfa\xde\x0c\x02").?;
    const flags = std.mem.readInt(u32, signed[0][directory + 12 ..][0..4], .big);
    try std.testing.expect(flags & 0x10000 != 0);
}
