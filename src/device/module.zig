//! Barrel for `src/device/`: the device tool's command, and what it runs `devicectl` with, over zigcoredevice's module.
//!
//! Only `device_tool.zig` may use a type from here: nothing else has a
//! zigcoredevice to import. As in `src/signing/`, `device_tool.zig`'s test
//! block has the `refAllDecls`.

/// Installs an `.ipa` on a device: the `install` command.
pub const DeviceInstallRun = @import("device_install_run.zig").DeviceInstallRun;
/// Runs `devicectl` within a time limit.
pub const TimedRunner = @import("timed_runner.zig").TimedRunner;
