//! Barrel for `src/`: each folder as a namespace (`mod.deps.Deps`, `mod.core.Git`); what the tests compile.

const std = @import("std");
const builtin = @import("builtin");

/// Whether this code is compiled in Debug mode.
pub const is_debug = builtin.mode == .debug;

/// Generic helpers the extensions share, knowing nothing of manifests: `Checkouts`, `File`, `Git`, `RPath`.
pub const core = @import("core/module.zig");
/// Sibling and worktree dependencies, distribution builds and vendoring: `Deps`, `Sync`, `Stage`, `Vendor`, ….
pub const deps = @import("deps/module.zig");
/// The device tool's command and what it runs `devicectl` with, which alone need zigcoredevice: `DeviceInstallRun`, `TimedRunner`.
pub const device = @import("device/module.zig");
/// Zig's generated documentation, extended and served: `Docs`, `DocsServer`.
pub const docs = @import("docs/module.zig");
/// Where a product installs for one user, per OS and install type: `Install`, `InstallLayout`, `InstallPath`.
pub const install = @import("install/module.zig");
/// Installable packages of what the build makes: `Package`, `Deb`, `Rpm`, `Dmg`.
pub const packaging = @import("packaging/module.zig");
/// Target platforms' SDKs and toolchains, the app laid out as each runs it, and the user's directories: `Xcode`, `Swift`, `App`, `Android`, `Platform`.
pub const platform = @import("platform/module.zig");
/// The signing tool's commands, which alone need zigcodesign: `IpaSign`, `AuthenticodeSign`, `DeveloperIdSign`, `PkgSign`.
pub const signing = @import("signing/module.zig");
/// Fixtures for the tests: `TestTree`, `ZipBuilder`.
pub const testing = @import("testing/module.zig");
/// The host tool's command dispatch.
pub const Tool = @import("tool.zig").Tool;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(core);
    std.testing.refAllDecls(deps);
    std.testing.refAllDecls(platform);
    std.testing.refAllDecls(docs);
    std.testing.refAllDecls(packaging);
    std.testing.refAllDecls(install);
    std.testing.refAllDecls(testing);
}
