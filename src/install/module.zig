//! Barrel for `src/install/`: where a product installs for one user, per OS and install type.

const std = @import("std");

/// Where a product installs for one user, for the target's OS.
pub const Install = @import("install.zig").Install;
/// Where each install type goes for one user, per OS: `install_layout.zon`.
pub const InstallLayout = @import("install_layout.zig").InstallLayout;
/// One install type's directory on each OS.
pub const InstallPlaces = @import("install_layout.zig").InstallPlaces;
/// A product's entry and install directory for the target, without `Install`'s module.
pub const InstallLookup = @import("install_lookup.zig").InstallLookup;
/// What `Install.resolve` looks up.
pub const InstallOptions = @import("install_options.zig").InstallOptions;
/// Fills in an install directory where the program runs: the module `Install.resolve` hands a program.
pub const InstallPath = @import("install_path.zig").InstallPath;
/// What a product is, which decides where it installs for one user.
pub const InstallType = @import("install_type.zig").InstallType;
/// Installs a product for the user running the build: `UserInstall.add`.
pub const UserInstall = @import("user_install.zig").UserInstall;
/// What `UserInstall.add` installs.
pub const UserInstallOptions = @import("user_install.zig").UserInstallOptions;
/// The host tool's `install-user` command, which `UserInstall` runs.
pub const UserInstallRun = @import("user_install_run.zig").UserInstallRun;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
