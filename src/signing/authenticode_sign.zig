const std = @import("std");
const log = std.log.scoped(.zigbuildx_authenticode_sign);
const zigcodesign = @import("zigcodesign");

/// One program to sign, and where its signed copy goes.
const AuthenticodeFile = struct {
    const Self = @This();
    /// The program.
    in: []const u8,
    /// The signed copy.
    out: []const u8,
};

/// What the command line asks for.
const AuthenticodeRequest = struct {
    const Self = @This();
    /// The zigsecrets store.
    store: []const u8 = "",
    /// The signing account.
    account: []const u8 = "",
    /// The program's name, as Windows shows it; empty for none.
    program: []const u8 = "",
    /// The programs.
    files: std.ArrayList(AuthenticodeFile) = .empty,
};

/// Signs Windows programs in process, with zigcodesign's module and an Azure
/// Artifact Signing account.
///
/// Compiled into the signing tool alone (`src/signing_tool.zig`). The
/// account's items come from a zigsecrets store, read with the token this Mac
/// keeps for it once its owner approves; the client secret stays in this
/// process's memory, and is zeroed there.
pub const AuthenticodeSign = struct {
    const Self = @This();
    /// The time-stamp server: zigcodesign's own default. Microsoft's answers in a form `std.http` refuses.
    pub const timestamp_url = "http://timestamp.digicert.com";
    /// How long Azure may take over one signature, and the time-stamp server over one stamp, in seconds.
    pub const stall_seconds: u32 = 60;
    /// The largest program read.
    pub const max_program_bytes: usize = 1 << 30;
    /// The longest reason logged for a failure; a longer one is cut short.
    const max_reason_bytes = 2048;
    /// The command line.
    const usage = "usage: zigbuildx-signing authenticode --store=<file.zsec> --account=<signing account> [--program=<name>] (--in=<program> --out=<signed copy>)...";

    /// Runs `zigbuildx-signing authenticode`.
    ///
    /// - `process_init`: The process's allocator and IO.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.AuthenticodeFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const request = Self.parse(process_init.arena.allocator(), args) catch |err| {
            if (err == error.InvalidArguments) {
                log.err("{s}", .{Self.usage});
            }
            return err;
        };
        Self.run(process_init.gpa, process_init.io, &request) catch |err| {
            var reason: [Self.max_reason_bytes]u8 = undefined;
            var writer = std.Io.Writer.fixed(&reason);
            zigcodesign.AppError.describe(err, &writer) catch |cut| log.debug("the reason did not fit [{any}]", .{cut});
            log.err("cannot sign for Windows: {s}", .{writer.buffered()});
            return error.AuthenticodeFailed;
        };
    }

    /// Checks the programs, reads the account once the Mac's owner approves, and signs.
    ///
    /// - `allocator`: Allocator for the store's values and the signing work.
    /// - `io`: IO for the files, the store and the network.
    /// - `request`: What to sign, and with which account.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn run(allocator: std.mem.Allocator, io: std.Io, request: *const AuthenticodeRequest) !void {
        // Holds the programs and what a signer makes of them.
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        // Before anyone is asked to approve.
        const programs = try arena.allocator().alloc([]const u8, request.files.items.len);
        for (request.files.items, programs) |file, *program| {
            program.* = try Self.readUnsigned(arena.allocator(), io, file.in);
        }
        var material = try zigcodesign.secrets.AzureMaterial.forAccount(allocator, io, request.store, request.account);
        defer material.deinit();
        var azure = try zigcodesign.authenticode.AzureSigning.init(allocator, io, material.azureAccount(Self.stall_seconds));
        defer azure.deinit();
        var signer = try zigcodesign.authenticode.AuthenticodeSigner.initAzure(arena.allocator(), io, &azure, request.program, .{ .url = Self.timestamp_url, .stall_seconds = Self.stall_seconds });
        defer signer.deinit();
        for (request.files.items, programs) |file, program| {
            try Self.signFile(&signer, program, file);
        }
    }

    /// Signs one program, and checks the signature before writing the copy.
    ///
    /// - `signer`: The signer; its allocator holds the copy.
    /// - `program`: The program, as `readUnsigned` read it.
    /// - `file`: Where it came from, and where the copy goes.
    /// - Returns: zigcodesign's errors, their detail in its `AppError`.
    fn signFile(signer: *zigcodesign.authenticode.AuthenticodeSigner, program: []const u8, file: AuthenticodeFile) !void {
        const signed = try zigcodesign.authenticode.PeSignature.sign(signer, program);
        _ = zigcodesign.authenticode.PeSignature.verify(signer.allocator, signed.bytes) catch |err| return zigcodesign.AppError.fail(error.Authenticode, "{s}'s new signature does not check out [{t}]", .{ std.Io.Dir.path.basename(file.in), err });
        std.Io.Dir.cwd().writeFile(signer.io, .{ .sub_path = file.out, .data = signed.bytes, .flags = .{ .permissions = .executable_file } }) catch |err| return zigcodesign.AppError.fail(error.Authenticode, "cannot write {s} [{t}]", .{ file.out, err });
    }

    /// Reads a Windows program with no signature yet.
    ///
    /// - `allocator`: Owns the program.
    /// - `io`: IO for the file.
    /// - `path`: The file.
    /// - Returns: The program; `error.Authenticode` naming the file and what is wrong; allocation errors.
    fn readUnsigned(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
        const name = std.Io.Dir.path.basename(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, std.Io.Limit.limited(Self.max_program_bytes)) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return zigcodesign.AppError.fail(error.Authenticode, "cannot read {s} [{t}]", .{ path, err }),
        };
        errdefer allocator.free(bytes);
        const layout = zigcodesign.authenticode.PeSignature.layout(bytes) catch return zigcodesign.AppError.fail(error.Authenticode, "{s} is not a Windows program", .{name});
        if (layout.table != 0) {
            return zigcodesign.AppError.fail(error.Authenticode, "{s} is already signed", .{name});
        }
        return bytes;
    }

    /// Reads the command line.
    ///
    /// - `allocator`: Allocator for the request's list.
    /// - `args`: The command line after the program's path.
    /// - Returns: The request, borrowing `args`; `error.InvalidArguments` when an argument is unknown, a required one missing, or an `--in` not followed by its `--out`; allocation errors.
    fn parse(allocator: std.mem.Allocator, args: []const [:0]const u8) !AuthenticodeRequest {
        var request: AuthenticodeRequest = .{};
        var in: ?[]const u8 = null;
        for (args[1..]) |arg| {
            const split = std.mem.findScalar(u8, arg, '=') orelse return error.InvalidArguments;
            const name = arg[0..split];
            const value = arg[split + 1 ..];
            if (in) |program| {
                if (!std.mem.eql(u8, name, "--out") or value.len == 0) {
                    return error.InvalidArguments;
                }
                try request.files.append(allocator, .{ .in = program, .out = value });
                in = null;
            } else if (std.mem.eql(u8, name, "--in")) {
                if (value.len == 0) {
                    return error.InvalidArguments;
                }
                in = value;
            } else if (std.mem.eql(u8, name, "--store")) {
                request.store = value;
            } else if (std.mem.eql(u8, name, "--account")) {
                request.account = value;
            } else if (std.mem.eql(u8, name, "--program")) {
                request.program = value;
            } else {
                return error.InvalidArguments;
            }
        }
        if (in != null or request.files.items.len == 0 or request.store.len == 0 or request.account.len == 0) {
            return error.InvalidArguments;
        }
        return request;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// A scratch folder holding a Windows program.
const TestPrograms = struct {
    const Self = @This();
    /// The folder.
    tmp: std.testing.TmpDir,
    /// Owns every path and text here.
    arena: std.heap.ArenaAllocator,
    /// `tool.exe`.
    tool: []const u8 = "",
    /// Where its signed copy goes.
    signed: []const u8 = "",
    /// The folder's path.
    root: []const u8 = "",

    /// Makes the folder and the program.
    ///
    /// - Returns: The folder, released with `deinit`; propagates failures.
    fn init() !Self {
        var self = Self{ .tmp = std.testing.tmpDir(.{}), .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
        errdefer self.deinit();
        const allocator = self.arena.allocator();
        self.root = try self.tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
        self.tool = try std.Io.Dir.path.join(allocator, &.{ self.root, "tool.exe" });
        self.signed = try std.Io.Dir.path.join(allocator, &.{ self.root, "signed.exe" });
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "tool.exe", .data = try zigcodesign.authenticode.PeFixture.image(allocator, .pe32Plus, 600) });
        return self;
    }

    /// Removes the folder.
    ///
    /// - `self`: The folder.
    fn deinit(self: *Self) void {
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// Expects a run to be refused, its message to hold a text, and no signed copy to be left.
    ///
    /// - `self`: The folder.
    /// - `store`: The store.
    /// - `in`: The program.
    /// - `text`: The text.
    /// - Returns: The test's failure.
    fn expectRefusal(self: *Self, store: []const u8, in: []const u8, text: []const u8) !void {
        var request = AuthenticodeRequest{ .store = store, .account = "example-signing" };
        try request.files.append(self.arena.allocator(), .{ .in = in, .out = self.signed });
        const result = AuthenticodeSign.run(std.testing.allocator, std.testing.io, &request);
        try std.testing.expect(std.meta.isError(result));
        var buffer: [AuthenticodeSign.max_reason_bytes]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buffer);
        if (result) |_| {
            unreachable;
        } else |err| {
            try zigcodesign.AppError.describe(err, &writer);
        }
        if (std.mem.find(u8, writer.buffered(), text) == null) {
            log.warn("\"{s}\" is not in: {s}", .{ text, writer.buffered() });
            return error.TestExpectedText;
        }
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.access(std.testing.io, "signed.exe", .{}));
    }
};

test "authenticode signing reads its command line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const request = try AuthenticodeSign.parse(allocator, &.{ "authenticode", "--store=a=b.zsec", "--account=x", "--program=My = Tool", "--in=one", "--out=1", "--in=two", "--out=2" });
    try std.testing.expectEqualStrings("a=b.zsec", request.store);
    try std.testing.expectEqualStrings("My = Tool", request.program);
    try std.testing.expectEqual(2, request.files.items.len);
    try std.testing.expectEqualStrings("two", request.files.items[1].in);
    try std.testing.expectEqualStrings("2", request.files.items[1].out);
    for ([_][]const [:0]const u8{
        &.{"authenticode"},
        &.{ "authenticode", "--store=a", "--account=x" },
        &.{ "authenticode", "--store=a", "--account=x", "--in=one" },
        &.{ "authenticode", "--store=a", "--account=x", "--in=one", "--in=two", "--out=2" },
        &.{ "authenticode", "--store=a", "--account=x", "--out=1" },
        &.{ "authenticode", "--store=", "--account=x", "--in=one", "--out=1" },
        &.{ "authenticode", "--account=x", "--in=one", "--out=1" },
        &.{ "authenticode", "--store=a", "--account=x", "--in=one", "--out=1", "--force" },
        &.{ "authenticode", "--store=a", "--account=x", "--in=one", "--out=1", "--other=1" },
    }) |bad| {
        try std.testing.expectError(error.InvalidArguments, AuthenticodeSign.parse(allocator, bad));
    }
}

test "authenticode signing writes a program Azure signed, and leaves nothing when it cannot be time-stamped" {
    const io = std.testing.io;
    var place = try TestPrograms.init();
    defer place.deinit();
    const allocator = place.arena.allocator();
    const identity = try zigcodesign.authenticode.AuthenticodeFixture.key(allocator, io, "Example Org", 1_790_000_000, zigcodesign.authenticode.zigcrypto.test_rsa_pem);
    var key = zigcodesign.authenticode.zigcrypto.SigningKey.init(allocator);
    defer key.deinit();
    try key.loadPem(identity.key_pem);
    var server = try zigcodesign.authenticode.AzureFixture.init(allocator, io, &key, try zigcodesign.authenticode.AzureFixture.pkcs7(allocator, &.{identity.certificate}));
    defer server.deinit();
    try server.start();
    var azure = try zigcodesign.authenticode.AzureSigning.init(allocator, io, try server.account());
    defer azure.deinit();
    var signer = try zigcodesign.authenticode.AuthenticodeSigner.initAzure(allocator, io, &azure, "Example", .{ .url = "http://127.0.0.1:9/tsa", .stall_seconds = 5 });
    defer signer.deinit();
    const file = AuthenticodeFile{ .in = place.tool, .out = place.signed };
    const program = try AuthenticodeSign.readUnsigned(allocator, io, place.tool);
    try std.testing.expectError(error.Authenticode, AuthenticodeSign.signFile(&signer, program, file));
    try std.testing.expectError(error.FileNotFound, place.tmp.dir.access(io, "signed.exe", .{}));
    // No stand-in time-stamp server listens here, so the rest goes without one.
    signer.timestamp = null;
    try AuthenticodeSign.signFile(&signer, program, file);
    const signed = try place.tmp.dir.readFileAlloc(io, "signed.exe", allocator, std.Io.Limit.unlimited);
    try std.testing.expectEqualSlices(u8, identity.certificate, (try zigcodesign.authenticode.PeSignature.verify(allocator, signed)).certificate);
    // The program itself is as it was, and its signed copy is refused as a program to sign.
    try std.testing.expectEqualSlices(u8, program, try AuthenticodeSign.readUnsigned(allocator, io, place.tool));
    try std.testing.expectError(error.Authenticode, AuthenticodeSign.readUnsigned(std.testing.allocator, io, place.signed));
}

test "authenticode signing refuses before asking, unapproved, and with no token kept" {
    const io = std.testing.io;
    zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    defer zigcodesign.secrets.zigsecrets.access.TestTouchId.reset();
    var place = try TestPrograms.init();
    defer place.deinit();
    const allocator = place.arena.allocator();
    var store = try zigcodesign.secrets.zigsecrets.store.SecretStore.createWith(std.testing.allocator, io, place.root, "team", "password");
    defer store.deinit();
    const base = "codesign/microsoft/example-signing/authenticode/";
    // Nothing answers there: were the approval not needed, the message would be another.
    try store.set(base ++ "endpoint", "https://nowhere.codesigning.azure.net/");
    try store.set(base ++ "profile", "example");
    try store.set(base ++ "tenant-id", "69a6de7e-1234-47e3-e053-5b8c7c11a4d1");
    try store.set(base ++ "client-id", "69a6de7e-1234-47e3-e053-5b8c7c11a4d2");
    try store.set(base ++ "client-secret", "Abc8Q~value");
    var token = try store.addGrant("windows", &.{"codesign/microsoft/example-signing"});
    defer token.deinit();
    try store.save();
    const path = try std.Io.Dir.path.join(allocator, &.{ place.root, "team.zsec" });

    try place.expectRefusal(path, place.tool, "keeps no token that signs Windows programs as example-signing");
    try zigcodesign.secrets.zigsecrets.signing.SigningToken.save("microsoft/example-signing", "team.zsec", &token);
    defer zigcodesign.secrets.zigsecrets.signing.SigningToken.remove("microsoft/example-signing") catch unreachable;
    try place.tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "not a program" });
    try place.expectRefusal(path, try std.Io.Dir.path.join(allocator, &.{ place.root, "notes.txt" }), "notes.txt is not a Windows program");
    try place.expectRefusal(path, "/nonexistent/gone.exe", "cannot read /nonexistent/gone.exe");
    try std.testing.expectEqual(0, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    zigcodesign.secrets.zigsecrets.access.TestTouchId.approves = false;
    try place.expectRefusal(path, place.tool, "was not approved");
    try std.testing.expectEqual(1, zigcodesign.secrets.zigsecrets.access.TestTouchId.asked);
    // Asked whatever was unlocked.
    try std.testing.expect(!zigcodesign.secrets.zigsecrets.access.TestTouchId.last_allowed_recent);
}
