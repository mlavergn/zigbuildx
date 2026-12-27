//! Barrel for `src/packaging/`: installable packages of what the build makes (`.deb`, `.rpm`, `.dmg`, and a signed `.ipa`), and signed Windows and macOS programs.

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
/// How `Ipa.add` signs the bundle.
pub const IpaSigning = @import("ipa.zig").IpaSigning;
/// Where `Ipa.add` puts the app and the `.ipa`.
pub const IpaOutput = @import("ipa.zig").IpaOutput;
/// An iOS or tvOS platform, device or Simulator, and its names.
pub const IpaPlatform = @import("ipa_platform.zig").IpaPlatform;
/// The host tool's `ipa` command.
pub const IpaRun = @import("ipa_run.zig").IpaRun;
/// What signs and uploads, in the signing tool.
pub const IpaSigner = @import("ipa_signer.zig").IpaSigner;
/// Uploads an `.ipa` to App Store Connect, with Apple's `altool`.
pub const IpaUpload = @import("ipa_upload.zig").IpaUpload;
/// An App Store Connect API key.
pub const IpaUploadKey = @import("ipa_upload.zig").IpaUploadKey;
/// What signs a bundle, as `IpaRun` hands it to the signing tool.
pub const IpaSignature = @import("ipa_signature.zig").IpaSignature;
/// Signs Windows programs with Azure Artifact Signing.
pub const Authenticode = @import("authenticode.zig").Authenticode;
/// What `Authenticode.add` signs, and the account it signs with.
pub const AuthenticodeOptions = @import("authenticode.zig").AuthenticodeOptions;
/// Signs macOS programs with a Developer ID Application certificate.
pub const DeveloperId = @import("developer_id.zig").DeveloperId;
/// What `DeveloperId.add` signs, and the identity it signs with.
pub const DeveloperIdOptions = @import("developer_id.zig").DeveloperIdOptions;
/// One macOS program `DeveloperId.add` signs.
pub const DeveloperIdProgram = @import("developer_id.zig").DeveloperIdProgram;
/// Finds zigcodesign's source beside the package, and makes the module the signing tool links.
pub const SigningCheckouts = @import("signing_checkouts.zig").SigningCheckouts;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
