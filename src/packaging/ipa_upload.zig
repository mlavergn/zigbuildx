const std = @import("std");
const log = std.log.scoped(.zigbuildx_ipa_upload);
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// An App Store Connect API key, as `altool` takes one.
pub const IpaUploadKey = struct {
    const Self = @This();
    /// The team's issuer ID; not secret.
    issuer_id: []const u8,
    /// The key's ID; not secret.
    key_id: []const u8,
    /// The private key, the `.p8`'s PEM; borrowed.
    private_key: []const u8,
};

/// One thing `altool` does with the app.
const IpaUploadStep = struct {
    const Self = @This();
    /// Its option.
    option: []const u8,
    /// What its result starts with: `VERIFY SUCCEEDED with no errors`.
    result: []const u8,
    /// What the build says meanwhile.
    doing: []const u8,
    /// What to know when it does not say how it went.
    unsure: []const u8,
};

/// Uploads an `.ipa` to App Store Connect, for TestFlight, with Apple's `altool`.
///
/// `altool` reads its key from a file, so the key is a `SecretFile` for as
/// long as `altool` runs.
pub const IpaUpload = struct {
    const Self = @This();
    /// Apple's uploader.
    pub const altool = [_][]const u8{ mod.IpaRun.xcrun, "altool" };
    /// What `altool` does, in order: nothing is uploaded unless it validates.
    const steps = [_]IpaUploadStep{
        .{
            .option = "--validate-app",
            .result = "VERIFY",
            .doing = "validating",
            .unsure = "nothing was uploaded",
        },
        .{
            .option = "--upload-app",
            .result = "UPLOAD",
            .doing = "uploading",
            .unsure = "look for it in App Store Connect before uploading again",
        },
    };
    /// The temporary folder when the environment names none.
    const default_temporary = "/tmp";
    /// Starts the name of the key's folder.
    const folder_prefix = "zigbuildx-upload-";

    /// Validates the `.ipa`, then uploads it.
    ///
    /// - `allocator`: Allocator for paths and the uploader's output; an arena.
    /// - `io`: IO for the key's file and the uploader.
    /// - `uploader`: The uploader's command, `altool`.
    /// - `temporary`: The system's temporary folder; null for the default.
    /// - `ipa`: The `.ipa`.
    /// - `platform`: The app's platform, a device's.
    /// - `key`: The team's key.
    /// - Returns: `error.IpaFailed` with the uploader's output logged, or why the key could not be written.
    pub fn run(allocator: std.mem.Allocator, io: std.Io, uploader: []const []const u8, temporary: ?[]const u8, ipa: []const u8, platform: mod.IpaPlatform, key: IpaUploadKey) error{IpaFailed}!void {
        const problem = Self.upload(allocator, io, uploader, temporary orelse default_temporary, ipa, platform, key) catch |err| {
            log.err("cannot upload {s} [{any}]", .{ std.Io.Dir.path.basename(ipa), err });
            return error.IpaFailed;
        };
        if (problem) |message| {
            log.err("{s}", .{message});
            return error.IpaFailed;
        }
        log.info("{s} is uploaded to App Store Connect; TestFlight lists it once Apple has processed it", .{std.Io.Dir.path.basename(ipa)});
    }

    /// Writes the key, and hands the `.ipa` to the uploader.
    ///
    /// - `allocator`: Allocator for paths and the uploader's output.
    /// - `io`: IO for the key's file and the uploader.
    /// - `uploader`: The uploader's command.
    /// - `temporary`: The folder the key's own is made in.
    /// - `ipa`: The `.ipa`.
    /// - `platform`: The app's platform.
    /// - `key`: The team's key.
    /// - Returns: What went wrong with the uploader's output, or null once uploaded; IO errors.
    fn upload(allocator: std.mem.Allocator, io: std.Io, uploader: []const []const u8, temporary: []const u8, ipa: []const u8, platform: mod.IpaPlatform, key: IpaUploadKey) !?[]const u8 {
        const name = std.Io.Dir.path.basename(ipa);
        // Before the key is written: a watch app goes to the store only inside an iPhone's.
        const platform_type = switch (platform) {
            .iphoneos, .iphonesimulator => "ios",
            .appletvos, .appletvsimulator => "appletvos",
            .watchos, .watchsimulator => return try allocator.print("{s}: a watchOS app is not uploaded on its own", .{name}),
        };
        var key_file = try zigbuildx.core.SecretFile.init(allocator, io, temporary, Self.folder_prefix, "key.p8", key.private_key);
        defer key_file.deinit();
        for (Self.steps) |step| {
            // Its output comes only once it is done.
            log.info("{s} {s} with App Store Connect, which can take minutes", .{ step.doing, name });
            var argv: std.ArrayList([]const u8) = .empty;
            try argv.appendSlice(allocator, uploader);
            try argv.appendSlice(allocator, &.{ step.option, "-f", ipa, "-t", platform_type, "--api-key", key.key_id, "--api-issuer", key.issuer_id, "--p8-file-path", key_file.paths.path });
            const result = try std.process.run(allocator, io, .{ .argv = argv.items });
            const said = try std.mem.concat(allocator, u8, &.{ result.stdout, result.stderr });
            const exited = result.term == .exited and result.term.exited == 0;
            if (!exited or Self.says(said, step.result, " FAILED with ")) {
                return try allocator.print("altool {s} failed for {s}:\n{s}", .{ step.option, name, said });
            }
            if (!Self.says(said, step.result, " SUCCEEDED with ")) {
                return try allocator.print("altool {s} did not say that it succeeded for {s}; {s}:\n{s}", .{ step.option, name, step.unsure, said });
            }
        }
        return null;
    }

    /// Reports whether the uploader's output states an outcome, with the file's name in it or not:
    /// `UPLOAD SUCCEEDED with no errors`, `UPLOAD 'Hello.ipa' FAILED with 1 error`.
    ///
    /// - `text`: The output.
    /// - `result`: What the line names, `UPLOAD`.
    /// - `outcome`: How it went.
    /// - Returns: `true` when a line says so.
    fn says(text: []const u8, result: []const u8, outcome: []const u8) bool {
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |line| {
            const at = std.mem.find(u8, line, outcome) orelse continue;
            if (std.mem.find(u8, line[0..at], result) != null) {
                return true;
            }
        }
        return false;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Uploads to a script, and what they leave.
const TestUpload = struct {
    const Self = @This();
    /// The script's reply when all goes well, as `altool` words it.
    const succeeds = "case \"$1\" in --validate-app) echo 'VERIFY SUCCEEDED with no errors';; *) echo \"UPLOAD 'Hello.ipa' SUCCEEDED with no errors\" >&2;; esac";

    /// Runs an upload with a shell script for `altool`, which copies what it was given beside itself.
    ///
    /// - `tmp`: The scratch folder; the script writes `args` (its arguments), `key` (the key's file) and `modes` there.
    /// - `allocator`: An arena.
    /// - `reply`: The script's last lines.
    /// - Returns: The upload's result.
    fn run(tmp: *std.testing.TmpDir, allocator: std.mem.Allocator, reply: []const u8) !?[]const u8 {
        const io = std.testing.io;
        const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
        const script = try allocator.print("cd \"$0\"; echo \"$@\" >> args; for last; do :; done; cp \"$last\" key; ls -ld \"$last\" \"$(dirname \"$last\")\" | cut -c1-10 > modes; {s}", .{reply});
        const key: IpaUploadKey = .{ .issuer_id = "issuer", .key_id = "KEYID", .private_key = "PRIVATE" };
        return IpaUpload.upload(allocator, io, &.{ "/bin/sh", "-c", script, root }, root, "Hello.ipa", .appletvos, key);
    }

    /// Expects no key's folder left behind.
    ///
    /// - `tmp`: The scratch folder.
    /// - Returns: `error.TestUnexpectedResult` when one is; IO errors.
    fn expectNoKey(tmp: *std.testing.TmpDir) !void {
        var entries = tmp.dir.iterate();
        while (try entries.next(std.testing.io)) |entry| try std.testing.expect(!std.mem.startsWith(u8, entry.name, IpaUpload.folder_prefix));
    }
};

test "upload validates, then uploads, with the key in the owner's file, gone after" {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try std.testing.expectEqual(null, try TestUpload.run(&tmp, arena.allocator(), TestUpload.succeeds));
    const args = try tmp.dir.readFileAlloc(std.testing.io, "args", arena.allocator(), std.Io.Limit.limited(4096));
    var lines = std.mem.tokenizeScalar(u8, args, '\n');
    try std.testing.expect(std.mem.startsWith(u8, lines.next().?, "--validate-app -f Hello.ipa -t appletvos --api-key KEYID --api-issuer issuer --p8-file-path "));
    try std.testing.expect(std.mem.startsWith(u8, lines.next().?, "--upload-app -f Hello.ipa -t appletvos "));
    try std.testing.expectEqual(null, lines.next());
    try std.testing.expect(std.mem.find(u8, args, "PRIVATE") == null);
    try std.testing.expectEqualStrings("PRIVATE", try tmp.dir.readFileAlloc(std.testing.io, "key", arena.allocator(), std.Io.Limit.limited(64)));
    try std.testing.expectEqualStrings("drwx------\n-rw-------\n", try tmp.dir.readFileAlloc(std.testing.io, "modes", arena.allocator(), std.Io.Limit.limited(64)));
    try TestUpload.expectNoKey(&tmp);
}

test "upload fails when altool exits so, says so, or says nothing, uploads nothing it could not validate, and leaves no key" {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // The reply, part of the problem, and how many of the two steps ran.
    const cases = [_]struct { []const u8, []const u8, usize }{
        .{ "echo 'no such app'; exit 1", "--validate-app failed for Hello.ipa:\nno such app", 1 },
        .{ TestUpload.succeeds ++ "; exit 1", "--validate-app failed", 1 },
        .{ "echo 'VERIFY FAILED with 1 error'", "--validate-app failed", 1 },
        .{ "true", "nothing was uploaded", 1 },
        .{ "case \"$1\" in --validate-app) echo 'VERIFY SUCCEEDED with no errors';; *) echo \"UPLOAD 'Hello.ipa' FAILED with 1 error\";; esac", "--upload-app failed", 2 },
        .{ "case \"$1\" in --validate-app) echo 'VERIFY SUCCEEDED with no errors';; esac", "look for it in App Store Connect", 2 },
    };
    for (cases) |case| {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        const problem = try TestUpload.run(&tmp, arena.allocator(), case[0]) orelse return error.TestUnexpectedResult;
        try std.testing.expect(std.mem.find(u8, problem, case[1]) != null);
        const args = try tmp.dir.readFileAlloc(std.testing.io, "args", arena.allocator(), std.Io.Limit.limited(4096));
        try std.testing.expectEqual(case[2], std.mem.countScalar(u8, args, '\n'));
        try TestUpload.expectNoKey(&tmp);
    }
}
