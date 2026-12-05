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
/// Fills in an install directory where the program runs: the module `Install.resolve` hands a program.
pub const InstallPath = @import("install_path.zig").InstallPath;

// Other folders, for this folder's files.

/// Installable packages and `package.zon`: `Package`, `PackageInfo`, `PackageProduct`.
pub const packaging = @import("../module.zig").packaging;

test {
    std.testing.refAllDecls(@This());
}
