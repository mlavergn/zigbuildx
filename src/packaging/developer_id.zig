const std = @import("std");
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What `DeveloperId.add` signs, and the identity it signs with: a zigsecrets
/// store's (`store` and `team`), or files' (`certificate` and `key`).
pub const DeveloperIdOptions = struct {
    const Self = @This();
    /// The programs. One approval signs them all, so name every one here rather than adding a step for each.
    programs: []const mod.DeveloperIdProgram,
    /// The zigsecrets store (`.zsec`) holding the team's Developer ID
    /// Application identity, under `codesign/apple/<team ID>/developerid-app/`,
    /// read with the token this Mac's login keychain keeps for the team's Mac
    /// programs (ZigSecrets' Use with Touch ID), once its owner approves.
    /// This and the other paths here are absolute or from the package root.
    store: ?[]const u8 = null,
    /// With `store`: the Apple team's ID, 10 capital letters and digits.
    team: ?[]const u8 = null,
    /// The identity's certificate, DER (as Apple issues it) or PEM, instead of a store.
    certificate: ?[]const u8 = null,
    /// With `certificate`: its private key, unencrypted PKCS#8 PEM; the same file when one PEM holds both.
    key: ?[]const u8 = null,
};

/// Signs macOS programs with a Developer ID Application certificate, so
/// another Mac can tell who made them.
///
/// The signing tool's `developer-id` command does the work while the build
/// runs, with zigcodesign's module linked in: it reads the identity from a
/// zigsecrets store, once the Mac's owner approves by Touch ID or their login
/// password, or from files; signs a copy of each program with the hardened
/// runtime; and has Apple time-stamp it. That is what notarization asks of a
/// program, which this does not do. A failure fails the build: no program is
/// ever handed on unsigned, or signed ad hoc instead.
pub const DeveloperId = struct {
    const Self = @This();
    /// The command the signing tool runs.
    pub const command_name = "developer-id";

    /// Declares the step that signs the programs; it runs again only when one of them, its entitlements, the certificate's file, the options or the signing tool changes.
    ///
    /// - `b`: The build graph.
    /// - `options`: The programs and the identity.
    /// - Returns: Each program's signed copy, in `programs`' order; the step fails while the options have a problem.
    pub fn add(b: *std.Build, options: DeveloperIdOptions) []const std.Build.LazyPath {
        const run = Self.addRun(b, Self.command_name, options);
        const signed = b.allocator.alloc(std.Build.LazyPath, options.programs.len) catch @panic("OOM");
        for (options.programs, signed) |program, *path| {
            Self.addProgram(b, run, program);
            path.* = run.addOutputFileArg2(program.exe.name, .{ .prefix = "--out=" });
        }
        return signed;
    }

    /// Declares a run of one of the signing tool's commands that take a Developer ID, with the identity's arguments; `Pkg` shares it.
    ///
    /// - `b`: The build graph.
    /// - `command`: The command.
    /// - `options`: The programs, checked but not yet added, and the identity.
    /// - Returns: The step, which fails while the options have a problem.
    pub fn addRun(b: *std.Build, command: []const u8, options: DeveloperIdOptions) *std.Build.Step.Run {
        const checkouts = mod.SigningCheckouts.folder(b) catch |err| std.process.fatal("cannot resolve the package root [{any}]", .{err});
        const unsignable = mod.SigningCheckouts.problem(b, "developer id", checkouts) catch @panic("OOM");
        const run = if (unsignable == null) zigbuildx.deps.ToolArtifact.addSigning(b, checkouts) else b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        if (unsignable) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        if (Self.problem(b.allocator, options, b.graph.host.result.os.tag) catch @panic("OOM")) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        run.setName("developer id");
        // The identity's paths are plain arguments, resolved by the tool from the package root: their contents are never copied into the cache.
        run.setCwd(b.path("."));
        run.addArg(command);
        if (options.store) |store| {
            run.addArg(b.fmt("--store={s}", .{store}));
        }
        if (options.team) |team| {
            run.addArg(b.fmt("--team={s}", .{team}));
        }
        if (options.certificate) |certificate| {
            Self.addCertificate(b, run, "--certificate=", certificate);
        }
        if (options.key) |key| {
            run.addArg(b.fmt("--key={s}", .{key}));
        }
        return run;
    }

    /// Adds a certificate's file to a run.
    ///
    /// - `b`: The build graph.
    /// - `run`: The run.
    /// - `prefix`: The argument's start.
    /// - `certificate`: The file, absolute or from the package root.
    pub fn addCertificate(b: *std.Build, run: *std.Build.Step.Run, prefix: []const u8, certificate: []const u8) void {
        run.addArg(b.fmt("{s}{s}", .{ prefix, certificate }));
        // Tracked by its hash, so another certificate at the same path signs every program again.
        const file = if (std.Io.Dir.path.isAbsolute(certificate)) b.graph.cwdRelativePath(certificate) else b.path(certificate);
        run.addFileInput(file);
    }

    /// Adds a program to a run, all but where its signed copy goes, which comes next.
    ///
    /// - `b`: The build graph.
    /// - `run`: The run.
    /// - `program`: The program.
    pub fn addProgram(b: *std.Build, run: *std.Build.Step.Run, program: mod.DeveloperIdProgram) void {
        run.addFileArg2(program.exe.getEmittedBin(), .{ .prefix = "--in=" });
        run.addArg(b.fmt("--identifier={s}", .{program.identifier}));
        if (program.entitlements) |entitlements| {
            run.addFileArg2(entitlements, .{ .prefix = "--entitlements=" });
        }
    }

    /// Describes the first thing wrong with `options`, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `options`: The programs and the identity.
    /// - `host`: The OS the build runs on.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, options: DeveloperIdOptions, host: std.Target.Os.Tag) !?[]u8 {
        if (options.programs.len == 0) {
            return try allocator.dupe(u8, "developer id: programs names no program to sign");
        }
        for (options.programs, 0..) |program, index| {
            const name = program.exe.name;
            const target = program.exe.root_module.resolved_target;
            if (target == null or target.?.result.os.tag != .macos) {
                return try allocator.print("developer id: {s} is not built for macOS (-Dtarget=aarch64-macos)", .{name});
            }
            if (program.exe.kind != .exe) {
                return try allocator.print("developer id: {s} is not a program", .{name});
            }
            if (!zigbuildx.platform.App.isValidIdentifier(program.identifier)) {
                return try allocator.print("developer id: {s}'s identifier \"{s}\" is not reverse DNS (com.example.tool)", .{ name, program.identifier });
            }
            for (options.programs[0..index]) |other| {
                // Both would be written to one file, and a Mac's disk ignores case.
                if (std.ascii.eqlIgnoreCase(other.exe.name, name)) {
                    return try allocator.print("developer id: two programs are named {s}; sign them with a step each", .{name});
                }
            }
        }
        // Empty is an option left unset: said here, before anyone is asked to approve.
        for ([_]?[]const u8{ options.store, options.team, options.certificate, options.key }, [_][]const u8{ "store", "team", "certificate", "key" }) |value, name| {
            if (value) |text| {
                if (text.len == 0) {
                    return try allocator.print("developer id: {s} is empty; leave it null for none", .{name});
                }
            }
        }
        const from_store = options.store != null or options.team != null;
        const from_files = options.certificate != null or options.key != null;
        if (from_store and from_files) {
            return try allocator.dupe(u8, "developer id: the identity is a store's or files', not both");
        }
        if (!from_store and !from_files) {
            return try allocator.dupe(u8, "developer id: no identity: name a store and team, or a certificate and key");
        }
        if (from_store and (options.store == null or options.team == null)) {
            return try allocator.dupe(u8, "developer id: store and team go together");
        }
        if (from_files and (options.certificate == null or options.key == null)) {
            return try allocator.dupe(u8, "developer id: certificate and key go together");
        }
        if (options.team) |team| {
            if (!Self.isTeamId(team)) {
                return try allocator.print("developer id: team \"{s}\" is not an Apple team ID (10 of A-Z and 0-9)", .{team});
            }
        }
        if (host != .macos) {
            return try allocator.dupe(u8, "developer id: signing needs a Mac");
        }
        return null;
    }

    /// Reports whether text can be an Apple team's ID.
    ///
    /// - `text`: The text.
    /// - Returns: `true` for 10 capital letters and digits.
    fn isTeamId(text: []const u8) bool {
        if (text.len != 10) {
            return false;
        }
        for (text) |byte| {
            if (!std.ascii.isUpper(byte) and !std.ascii.isDigit(byte)) {
                return false;
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Programs for the checks, which read only their name, kind and target.
const TestMacProgram = struct {
    const Self = @This();
    /// The module, holding the target.
    module: std.Build.Module,
    /// The program.
    exe: std.Build.Step.Compile,

    /// Fills in a program for an OS, in place, as it points at its own module.
    ///
    /// - `self`: The program.
    /// - `name`: Its name.
    /// - `os`: Its target's OS.
    fn fill(self: *Self, name: []const u8, os: std.Target.Os.Tag) void {
        var target = builtin.target;
        target.os.tag = os;
        self.module.resolved_target = .{ .query = .{}, .result = target };
        self.exe.root_module = &self.module;
        self.exe.name = name;
        self.exe.kind = .exe;
    }
};

test "developer id problem names the first bad option" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // SAFETY: fill writes what the checks read.
    var programs: [3]TestMacProgram = undefined;
    programs[0].fill("tool", .macos);
    programs[1].fill("Tool", .macos);
    programs[2].fill("other", .windows);
    const tool = mod.DeveloperIdProgram{ .exe = &programs[0].exe, .identifier = "com.example.tool" };
    const stored = DeveloperIdOptions{ .programs = &.{tool}, .store = "../secrets/team.zsec", .team = "ABCDE12345" };
    const filed = DeveloperIdOptions{ .programs = &.{tool}, .certificate = "id.cer", .key = "id.pem" };
    try std.testing.expectEqual(null, try DeveloperId.problem(allocator, stored, .macos));
    try std.testing.expectEqual(null, try DeveloperId.problem(allocator, filed, .macos));

    const cases = [_]struct { options: DeveloperIdOptions, text: []const u8 }{
        .{ .options = .{ .programs = &.{} }, .text = "no program" },
        .{ .options = .{ .programs = &.{.{ .exe = &programs[2].exe, .identifier = "com.example.other" }} }, .text = "other is not built for macOS" },
        .{ .options = .{ .programs = &.{.{ .exe = &programs[0].exe, .identifier = "my tool" }} }, .text = "identifier \"my tool\"" },
        .{ .options = .{ .programs = &.{.{ .exe = &programs[0].exe, .identifier = "tool" }} }, .text = "identifier \"tool\" is not reverse DNS" },
        .{ .options = .{ .programs = &.{ tool, .{ .exe = &programs[1].exe, .identifier = "com.example.b" } } }, .text = "two programs are named Tool" },
        .{ .options = .{ .programs = &.{tool} }, .text = "no identity" },
        .{ .options = .{ .programs = &.{tool}, .store = "", .team = "ABCDE12345" }, .text = "store is empty" },
        .{ .options = .{ .programs = &.{tool}, .certificate = "id.cer", .key = "" }, .text = "key is empty" },
        .{ .options = .{ .programs = &.{tool}, .store = "a.zsec" }, .text = "store and team go together" },
        .{ .options = .{ .programs = &.{tool}, .key = "id.pem" }, .text = "certificate and key go together" },
        .{ .options = .{
            .programs = &.{tool},
            .store = "a.zsec",
            .team = "ABCDE12345",
            .certificate = "id.cer",
        }, .text = "not both" },
        .{ .options = .{ .programs = &.{tool}, .store = "a.zsec", .team = "com.example.app" }, .text = "is not an Apple team ID" },
    };
    for (cases) |case| {
        try std.testing.expect(std.mem.find(u8, (try DeveloperId.problem(allocator, case.options, .macos)).?, case.text) != null);
    }
    try std.testing.expect(std.mem.find(u8, (try DeveloperId.problem(allocator, filed, .linux)).?, "needs a Mac") != null);
}
