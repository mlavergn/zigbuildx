//! The root of zigbuildx's signing tool: the host tool's `ipa` command with
//! zigcodesign linked in.
//!
//! A program of its own, compiled only by a build whose `Ipa` signs
//! (`ToolArtifact.addSigning`), so every other build compiles `Tool` alone and
//! needs no zigcodesign. The barrel names neither this file nor
//! `packaging/ipa_sign.zig`: a build runner and the tests compile the barrel,
//! and have no zigcodesign to import.

const std = @import("std");
const log = std.log.scoped(.zigbuildx_signing_tool);
const mod = @import("module.zig");
const IpaSign = @import("packaging/ipa_sign.zig").IpaSign;

/// Keeps the linked modules' narration out of a build's output.
pub const std_options: std.Options = .{ .logFn = IpaSign.logFn };

/// Runs `zigbuildx ipa`, signing in process.
///
/// - `init`: The process's allocator, IO, environment and arguments.
/// - Returns: The command's error; exits 1 instead on one it already reported.
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2 or !std.mem.eql(u8, args[1], mod.packaging.Ipa.command_name)) {
        log.err("this tool runs only `{s}`", .{mod.packaging.Ipa.command_name});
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
}
