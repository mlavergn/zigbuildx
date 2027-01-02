const std = @import("std");
const zigcodesign = @import("zigcodesign");

/// A scratch folder holding a macOS program, and identities to sign it with: `DeveloperIdSign`'s and `PkgSign`'s tests use it.
pub const TestMacPlace = struct {
    const Self = @This();
    /// The team of the identities.
    pub const team = "ABCDE12345";
    /// What zigsecrets keeps the token for the team's Mac programs under.
    pub const subject = "apple/" ++ team;

    /// The folder.
    tmp: std.testing.TmpDir,
    /// Owns every path and text here.
    arena: std.heap.ArenaAllocator,
    /// The folder's path.
    root: []const u8 = "",

    /// Makes the folder and the program, `tool`.
    ///
    /// - Returns: The folder, released with `deinit`; propagates failures.
    pub fn init() !Self {
        var self = Self{ .tmp = std.testing.tmpDir(.{}), .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
        errdefer self.deinit();
        self.root = try self.tmp.dir.realPathFileAlloc(std.testing.io, ".", self.arena.allocator());
        try self.addProgram("tool", .MACOS);
        return self;
    }

    /// Removes the folder.
    ///
    /// - `self`: The folder.
    pub fn deinit(self: *Self) void {
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// Returns a file's path in the folder.
    ///
    /// - `self`: The folder.
    /// - `name`: The file's name.
    /// - Returns: Its absolute path; allocation errors.
    pub fn path(self: *Self, name: []const u8) ![]const u8 {
        return std.Io.Dir.path.join(self.arena.allocator(), &.{ self.root, name });
    }

    /// Writes a program for one of Apple's platforms.
    ///
    /// - `self`: The folder.
    /// - `name`: Its name.
    /// - `platform`: The platform.
    /// - Returns: Build and IO errors.
    pub fn addProgram(self: *const Self, name: []const u8, platform: std.macho.PLATFORM) !void {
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
    pub fn addIdentity(self: *Self, name: []const u8, kind: zigcodesign.certificate.CertificateProfile) !void {
        const allocator = self.arena.allocator();
        const io = std.testing.io;
        // Apple's are RSA. An ECDSA signature's length varies, which a package's may never settle on; the rest take the quicker key.
        const algorithm: zigcodesign.certificate.SelfSignedKeyAlgorithm = if (kind == .developerIdInstaller) .rsa else .ecdsa;
        var made = try zigcodesign.certificate.SelfSignedCertificate.create(std.testing.allocator, io, .{
            .algorithm = algorithm,
            .profile = kind,
            .team_id = Self.team,
            .person_name = "Example",
            .country = "US",
            .validity_seconds = 365 * std.time.s_per_day,
        });
        defer made.deinit();
        const key_der = try made.privateKeyPkcs8DerOwned();
        defer zigcodesign.secrets.zigsecrets.crypto.Secure.free(std.testing.allocator, key_der);
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.cer", .{name}), .data = made.certificate_der });
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.pem", .{name}), .data = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, made.certificate_der, "CERTIFICATE") });
        try self.tmp.dir.writeFile(io, .{ .sub_path = try allocator.print("{s}.key.pem", .{name}), .data = try zigcodesign.secrets.zigsecrets.signing.zigcrypto.PEM.encodeOwned(allocator, key_der, "PRIVATE KEY") });
    }
};
