//! Barrel for `src/install/`: where a product installs for one user, per OS and install type.

const std = @import("std");

/// What a product is, which decides where it installs for one user.
pub const InstallType = @import("install_type.zig").InstallType;
/// Where each install type goes for one user, per OS: `install_layout.zon`.
pub const InstallLayout = @import("install_layout.zig").InstallLayout;
/// One install type's directory on each OS.
pub const InstallPlaces = @import("install_layout.zig").InstallPlaces;
/// Where a product installs for one user, for the target's OS.
pub const Install = @import("install.zig").Install;
/// What `Install.resolve` looks up.
pub const InstallOptions = @import("install.zig").InstallOptions;
/// A product's entry and install directory for the target, without `Install`'s module.
pub const InstallLookup = @import("install_lookup.zig").InstallLookup;
/// Fills in an install directory where the program runs: the module `Install.resolve` hands a program.
pub const InstallPath = @import("install_path.zig").InstallPath;
/// Installs a product for the user running the build: `UserInstall.add`.
pub const UserInstall = @import("user_install.zig").UserInstall;
/// What `UserInstall.add` installs.
pub const UserInstallOptions = @import("user_install.zig").UserInstallOptions;
/// The host tool's `install-user` command, which `UserInstall` runs.
pub const UserInstallRun = @import("user_install_run.zig").UserInstallRun;

// Other folders, for this folder's files.

/// Generic helpers: `File`.
pub const core = @import("../module.zig").core;
/// Dependencies, for the host tool's artifact: `ToolArtifact`.
pub const deps = @import("../module.zig").deps;
/// Installable packages and `package.zon`: `Package`, `PackageInfo`, `PackageProduct`.
pub const packaging = @import("../module.zig").packaging;
/// Target platforms and the app: `App`, `AppBundle`.
pub const platform = @import("../module.zig").platform;

test {
    std.testing.refAllDecls(@This());
}
