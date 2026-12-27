//! The root of zigbuildx's signing tool: the host tool's `ipa` command with
//! zigcodesign linked in, `authenticode`, which signs Windows programs, and
//! `developer-id`, which signs macOS ones.
//!
//! A program of its own, compiled only by a build that signs
//! (`ToolArtifact.addSigning`), so every other build compiles `Tool` alone and
//! needs no zigcodesign. The barrel names neither this file nor
//! `packaging/ipa_sign.zig`, `packaging/authenticode_sign.zig` and
//! `packaging/developer_id_sign.zig`: a build runner and the tests compile the
//! barrel, and have no zigcodesign to import.

const std = @import("std");
const log = std.log.scoped(.zigbuildx_signing_tool);
const mod = @import("module.zig");
const IpaSign = @import("packaging/ipa_sign.zig").IpaSign;
const AuthenticodeSign = @import("packaging/authenticode_sign.zig").AuthenticodeSign;
const DeveloperIdSign = @import("packaging/developer_id_sign.zig").DeveloperIdSign;

/// Keeps the linked modules' narration out of a build's output.
pub const std_options: std.Options = .{ .logFn = IpaSign.logFn };

/// Runs `ipa`, `authenticode` or `developer-id`, signing in process; or `harden <tool> <out>`, which signs a copy of this tool for them to be run from.
///
/// - `init`: The process's allocator, IO, environment and arguments.
/// - Returns: The command's error; exits 1 instead on one it already reported.
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 4 and std.mem.eql(u8, args[1], mod.deps.ToolArtifact.harden_command)) {
        IpaSign.harden(init.gpa, init.io, init.minimal.environ, args[2], args[3]) catch std.process.exit(1);
        return;
    }
    if (args.len >= 2 and std.mem.eql(u8, args[1], mod.packaging.Authenticode.command_name)) {
        AuthenticodeSign.command(init, args[1..]) catch |err| switch (err) {
            error.InvalidArguments, error.AuthenticodeFailed => std.process.exit(1),
            else => return err,
        };
        return;
    }
    if (args.len >= 2 and std.mem.eql(u8, args[1], mod.packaging.DeveloperId.command_name)) {
        DeveloperIdSign.command(init, args[1..]) catch |err| switch (err) {
            error.InvalidArguments, error.DeveloperIdFailed => std.process.exit(1),
            else => return err,
        };
        return;
    }
    if (args.len < 2 or !std.mem.eql(u8, args[1], mod.packaging.Ipa.command_name)) {
        log.err("this tool runs only `{s}`, `{s}` and `{s}`", .{ mod.packaging.Ipa.command_name, mod.packaging.Authenticode.command_name, mod.packaging.DeveloperId.command_name });
        std.process.exit(1);
    }
    var signer = IpaSign.init(init);
    const result = mod.packaging.IpaRun.commandWith(init, args[1..], signer.signer());
    // Before an exit, which runs no `defer`: it may hold a key.
    signer.deinit();
    result catch |err| switch (err) {
        error.InvalidArguments, error.IpaFailed, error.ToolFailed => std.process.exit(1),
        else => return err,
    };
}

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(IpaSign);
    std.testing.refAllDecls(AuthenticodeSign);
    std.testing.refAllDecls(DeveloperIdSign);
}
