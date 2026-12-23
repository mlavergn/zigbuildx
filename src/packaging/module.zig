//! Barrel for `src/packaging/`: installable packages of what the build makes (`.deb`, `.rpm`, `.dmg`, and a signed `.ipa`).

const std = @import("std");

/// Builds installable packages: `zig build package`.
pub const Package = @import("package.zig").Package;
/// What `Package.add` packages.
pub const PackageOptions = @import("package.zig").PackageOptions;
/// A file a package installs from the build, under `/usr`.
pub const PackageFile = @import("package.zig").PackageFile;
/// A shared library a package installs in `/usr/lib/<name>/`.
pub const PackageLibrary = @import("package.zig").PackageLibrary;
/// What a package says about itself: a project's `package.zon`.
pub const PackageInfo = @import("package_info.zig").PackageInfo;
/// One thing a project installs for one user, from `package.zon`'s `.products`.
pub const PackageProduct = @import("package_product.zig").PackageProduct;
/// Where a product keeps its files, as `package.zon`'s `.paths` overrides zigbuildx's layout.
pub const PackagePaths = @import("package_paths.zig").PackagePaths;
/// The host tool's `package` command.
pub const PackageRun = @import("package_run.zig").PackageRun;
/// What a package installs, sorted, with every directory.
pub const Payload = @import("payload.zig").Payload;
/// One entry a package installs.
pub const PayloadFile = @import("payload_file.zig").PayloadFile;
/// Writes a Debian binary package in process.
pub const Deb = @import("deb.zig").Deb;
/// Writes an RPM binary package in process.
pub const Rpm = @import("rpm.zig").Rpm;
/// Writes a plain macOS disk image of an `.app`.
pub const Dmg = @import("dmg.zig").Dmg;
/// Builds an iOS or tvOS app and, signed for a device, its `.ipa`.
pub const Ipa = @import("ipa.zig").Ipa;
/// What `Ipa.add` builds.
pub const IpaOptions = @import("ipa.zig").IpaOptions;
/// How `Ipa.add` signs the bundle, through zigcodesign.
pub const IpaSigning = @import("ipa.zig").IpaSigning;
/// Where `Ipa.add` puts the app and the `.ipa`.
pub const IpaOutput = @import("ipa.zig").IpaOutput;
/// An iOS or tvOS platform, device or Simulator, and its names.
pub const IpaPlatform = @import("ipa_platform.zig").IpaPlatform;
/// The host tool's `ipa` command.
pub const IpaRun = @import("ipa_run.zig").IpaRun;

// Other folders, for this folder's files.

/// Generic helpers the extensions share: `File`, `Git`, `RPath`.
pub const core = @import("../module.zig").core;
/// Dependencies and the host tool: `Manifest`, `ToolArtifact`, ….
pub const deps = @import("../module.zig").deps;
/// Where products install for one user: `InstallType`, for `PackageProduct`.
pub const install = @import("../module.zig").install;
/// Target platforms and the app: `App`, `AppBundle`, ….
pub const platform = @import("../module.zig").platform;

test {
    std.testing.refAllDecls(@This());
}
