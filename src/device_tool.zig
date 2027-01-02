//! The root of zigbuildx's device tool: `install`, which puts an app on an
//! iPhone, iPad, Apple TV or Apple Watch with zigcoredevice linked in.
//!
//! A program of its own, compiled only by a build that installs on a device
//! (`ToolArtifact.addDevice`), so every other build, one that signs included,
//! needs no zigcoredevice. Its commands are in `src/device/`, which no other
//! program may use a type from.

const std = @import("std");
const log = std.log.scoped(.zigbuildx_device_tool);
const mod = @import("module.zig");

/// Runs `install`.
///
/// - `init`: The process's allocator, IO and arguments.
/// - Returns: The command's error; exits 1 instead on one it already reported.
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2 or !std.mem.eql(u8, args[1], mod.packaging.DeviceInstall.command_name)) {
        log.err("this tool runs only `{s}`", .{mod.packaging.DeviceInstall.command_name});
        std.process.exit(1);
    }
    mod.device.DeviceInstallRun.command(init, args[1..]) catch |err| switch (err) {
        error.InvalidArguments, error.DeviceFailed => std.process.exit(1),
        else => return err,
    };
}

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(mod.device);
    std.testing.refAllDecls(mod.device.DeviceInstallRun);
    std.testing.refAllDecls(mod.device.TimedRunner);
}
