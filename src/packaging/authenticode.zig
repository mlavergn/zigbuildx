const std = @import("std");
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What `Authenticode.add` signs, and the account it signs with.
pub const AuthenticodeOptions = struct {
    const Self = @This();
    /// The programs, each built for a Windows target. One approval signs them all, so name every one here rather than adding a step for each.
    exes: []const *std.Build.Step.Compile,
    /// The zigsecrets store (`.zsec`) holding the account's items, absolute or from the package root.
    store: []const u8,
    /// The Azure Artifact Signing account's name: its items are under `codesign/microsoft/<account>/authenticode/`.
    account: []const u8,
    /// The program's name, as Windows shows it when it asks whether to run it; empty for none.
    program: []const u8 = "",
};

/// Signs Windows programs with Azure Artifact Signing.
///
/// The signing tool's `authenticode` command does the work while the build
/// runs, with zigcodesign's module linked in: it reads the account from a
/// zigsecrets store, with the access token this Mac's login keychain keeps
/// for it (ZigSecrets' Use with Touch ID), once the Mac's owner approves by
/// Touch ID or their login password; has Azure sign each program's hash, and
/// a time-stamp server stamp it; and writes signed copies. The programs
/// never leave the Mac, and Azure keeps the signing key. A failure fails the
/// build: no program is ever handed on unsigned.
pub const Authenticode = struct {
    const Self = @This();
    /// The command the signing tool runs.
    pub const command_name = "authenticode";

    /// Declares the step that signs the programs; it runs again only when one of them, the account or the signing tool changes.
    ///
    /// - `b`: The build graph.
    /// - `options`: The programs and the account.
    /// - Returns: Each program's signed copy, in `exes`' order; the step fails while the options have a problem.
    pub fn add(b: *std.Build, options: AuthenticodeOptions) []const std.Build.LazyPath {
        const checkouts = mod.SigningCheckouts.folder(b) catch |err| std.process.fatal("cannot resolve the package root [{any}]", .{err});
        const unsignable = mod.SigningCheckouts.problem(b, "authenticode", checkouts) catch @panic("OOM");
        const run = if (unsignable == null) zigbuildx.deps.ToolArtifact.addSigning(b, checkouts) else b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        if (unsignable) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        if (Self.problem(b.allocator, options, b.graph.host.result.os.tag) catch @panic("OOM")) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        run.setName(b.fmt("authenticode {s}", .{options.account}));
        // The store is a plain argument, resolved by the tool from the package root: its contents are never hashed into the cache.
        run.setCwd(b.path("."));
        run.addArgs(&.{ Self.command_name, b.fmt("--store={s}", .{options.store}), b.fmt("--account={s}", .{options.account}), b.fmt("--program={s}", .{options.program}) });
        const signed = b.allocator.alloc(std.Build.LazyPath, options.exes.len) catch @panic("OOM");
        for (options.exes, signed) |exe, *path| {
            run.addFileArg2(exe.getEmittedBin(), .{ .prefix = "--in=" });
            path.* = run.addOutputFileArg2(b.fmt("{s}.exe", .{exe.name}), .{ .prefix = "--out=" });
        }
        return signed;
    }

    /// Describes the first thing wrong with `options`, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `options`: The programs and the account.
    /// - `host`: The OS the build runs on.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, options: AuthenticodeOptions, host: std.Target.Os.Tag) !?[]u8 {
        if (options.exes.len == 0) {
            return try allocator.dupe(u8, "authenticode: exes names no program to sign");
        }
        for (options.exes, 0..) |exe, index| {
            const target = exe.root_module.resolved_target;
            if (target == null or target.?.result.os.tag != .windows) {
                return try allocator.print("authenticode: {s} is not built for Windows (-Dtarget=x86_64-windows)", .{exe.name});
            }
            if (exe.kind != .exe) {
                return try allocator.print("authenticode: {s} is not a program", .{exe.name});
            }
            for (options.exes[0..index]) |other| {
                // Both would be written to one file; Windows ignores case, and so does a Mac.
                if (std.ascii.eqlIgnoreCase(other.name, exe.name)) {
                    return try allocator.print("authenticode: two programs are named {s}; sign them with a step each", .{exe.name});
                }
            }
        }
        // Empty is an option left unset: said here, before anyone is asked to approve.
        if (options.store.len == 0) {
            return try allocator.dupe(u8, "authenticode: store names no .zsec file");
        }
        if (!Self.isAccountName(options.account)) {
            return try allocator.print("authenticode: account \"{s}\" is not an Azure signing account's name (letters, digits and hyphens)", .{options.account});
        }
        if (std.mem.findAny(u8, options.program, "\r\n\x00") != null) {
            return try allocator.dupe(u8, "authenticode: program holds a line break");
        }
        if (host != .macos) {
            return try allocator.dupe(u8, "authenticode: signing needs a Mac, whose keychain keeps the account's token");
        }
        return null;
    }

    /// Reports whether text can be an Azure signing account's name.
    ///
    /// - `text`: The text.
    /// - Returns: `true` for up to 64 letters, digits and hyphens, starting with a letter or digit.
    fn isAccountName(text: []const u8) bool {
        if (text.len == 0 or text.len > 64 or text[0] == '-') {
            return false;
        }
        for (text) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-') {
                return false;
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Programs for the checks, which read only their name, kind and target.
const TestProgram = struct {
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

test "authenticode problem names the first bad option" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // SAFETY: fill writes what the checks read.
    var programs: [3]TestProgram = undefined;
    programs[0].fill("tool", .windows);
    programs[1].fill("Tool", .windows);
    programs[2].fill("native", .linux);
    const good = AuthenticodeOptions{
        .exes = &.{&programs[0].exe},
        .store = "../secrets/team.zsec",
        .account = "example-signing",
        .program = "Example",
    };
    try std.testing.expectEqual(null, try Authenticode.problem(allocator, good, .macos));

    const cases = [_]struct { options: AuthenticodeOptions, text: []const u8 }{
        .{ .options = .{ .exes = &.{}, .store = "a.zsec", .account = "a" }, .text = "no program" },
        .{ .options = .{ .exes = &.{&programs[2].exe}, .store = "a.zsec", .account = "a" }, .text = "native is not built for Windows" },
        .{ .options = .{ .exes = &.{ &programs[0].exe, &programs[1].exe }, .store = "a.zsec", .account = "a" }, .text = "two programs are named Tool" },
        .{ .options = .{ .exes = good.exes, .store = "", .account = "a" }, .text = "store names no .zsec" },
        .{ .options = .{ .exes = good.exes, .store = "a.zsec", .account = "" }, .text = "account \"\"" },
        .{ .options = .{ .exes = good.exes, .store = "a.zsec", .account = "a/../b" }, .text = "account \"a/../b\"" },
        .{ .options = .{
            .exes = good.exes,
            .store = "a.zsec",
            .account = "a",
            .program = "a\nb",
        }, .text = "line break" },
    };
    for (cases) |case| {
        try std.testing.expect(std.mem.find(u8, (try Authenticode.problem(allocator, case.options, .macos)).?, case.text) != null);
    }
    try std.testing.expect(std.mem.find(u8, (try Authenticode.problem(allocator, good, .linux)).?, "needs a Mac") != null);
}
