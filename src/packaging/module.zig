//! Barrel for `src/packaging/`: installable packages of what the build makes (`.deb`, `.rpm`, `.dmg`, and a signed `.ipa` and `.pkg`), and signed Windows and macOS programs.

const std = @import("std");

/// Signs Windows programs with Azure Artifact Signing.
pub const Authenticode = @import("authenticode.zig").Authenticode;
/// What `Authenticode.add` signs, and the account it signs with.
pub const AuthenticodeOptions = @import("authenticode.zig").AuthenticodeOptions;
/// Writes a Debian binary package in process.
pub const Deb = @import("deb.zig").Deb;
/// Signs macOS programs with a Developer ID Application certificate.
pub const DeveloperId = @import("developer_id.zig").DeveloperId;
/// What `DeveloperId.add` signs, and the identity it signs with.
pub const DeveloperIdOptions = @import("developer_id.zig").DeveloperIdOptions;
/// One program `DeveloperIdRequest` signs, and where its signed copy goes.
pub const DeveloperIdFile = @import("developer_id_file.zig").DeveloperIdFile;
/// One macOS program `DeveloperId.add` signs, or `Pkg.add` packages.
pub const DeveloperIdProgram = @import("developer_id_program.zig").DeveloperIdProgram;
/// What the signing tool's `developer-id` command line asks for.
pub const DeveloperIdRequest = @import("developer_id_request.zig").DeveloperIdRequest;
/// Installs an app on an iPhone, iPad, Apple TV or Apple Watch.
pub const DeviceInstall = @import("device_install.zig").DeviceInstall;
/// What `DeviceInstall.add` installs, and where.
pub const DeviceInstallOptions = @import("device_install.zig").DeviceInstallOptions;
/// Writes a plain macOS disk image of an `.app`.
pub const Dmg = @import("dmg.zig").Dmg;
/// An entitlements file whose variables stand for the team and the app.
pub const EntitlementsTemplate = @import("entitlements_template.zig").EntitlementsTemplate;
/// A variable an entitlements file may name.
pub const EntitlementsVariable = @import("entitlements_template.zig").EntitlementsVariable;
/// Builds an iOS, tvOS or watchOS app and, signed for an iOS or tvOS device, its `.ipa`.
pub const Ipa = @import("ipa.zig").Ipa;
/// What `Ipa.add` builds.
pub const IpaOptions = @import("ipa.zig").IpaOptions;
/// Where `Ipa.add` puts the app and the `.ipa`.
pub const IpaOutput = @import("ipa.zig").IpaOutput;
/// How `Ipa.add` signs the bundle.
pub const IpaSigning = @import("ipa.zig").IpaSigning;
/// An iOS, tvOS or watchOS platform, device or Simulator, and its names.
pub const IpaPlatform = @import("ipa_platform.zig").IpaPlatform;
/// The host tool's `ipa` command.
pub const IpaRun = @import("ipa_run.zig").IpaRun;
/// What signs a bundle, as `IpaRun` hands it to the signing tool.
pub const IpaSignature = @import("ipa_signature.zig").IpaSignature;
/// What signs and uploads, in the signing tool.
pub const IpaSigner = @import("ipa_signer.zig").IpaSigner;
/// Uploads an `.ipa` to App Store Connect, with Apple's `altool`.
pub const IpaUpload = @import("ipa_upload.zig").IpaUpload;
/// An App Store Connect API key.
pub const IpaUploadKey = @import("ipa_upload.zig").IpaUploadKey;
/// Builds installable packages: `zig build package`.
pub const Package = @import("package.zig").Package;
/// A file a package installs from the build, under `/usr`.
pub const PackageFile = @import("package.zig").PackageFile;
/// A shared library a package installs in `/usr/lib/<name>/`.
pub const PackageLibrary = @import("package.zig").PackageLibrary;
/// What `Package.add` packages.
pub const PackageOptions = @import("package.zig").PackageOptions;
/// What a package says about itself: a project's `package.zon`.
pub const PackageInfo = @import("package_info.zig").PackageInfo;
/// Where a product keeps its files, as `package.zon`'s `.paths` overrides zigbuildx's layout.
pub const PackagePaths = @import("package_paths.zig").PackagePaths;
/// One thing a project installs for one user, from `package.zon`'s `.products`.
pub const PackageProduct = @import("package_product.zig").PackageProduct;
/// The host tool's `package` command.
pub const PackageRun = @import("package_run.zig").PackageRun;
/// What a package installs, sorted, with every directory.
pub const Payload = @import("payload.zig").Payload;
/// One entry a package installs.
pub const PayloadFile = @import("payload_file.zig").PayloadFile;
/// Builds a signed macOS installer package (`.pkg`) of command line programs.
pub const Pkg = @import("pkg.zig").Pkg;
/// What `Pkg.add` packages, and the identities it signs with.
pub const PkgOptions = @import("pkg.zig").PkgOptions;
/// Where a `.pkg` installs, and its install scripts.
pub const PkgLayout = @import("pkg_layout.zig").PkgLayout;
/// Builds an unsigned `.pkg` with Apple's `pkgbuild`.
pub const Pkgbuild = @import("pkgbuild.zig").Pkgbuild;
/// Writes an RPM binary package in process.
pub const Rpm = @import("rpm.zig").Rpm;
/// Runs the signing tool, and makes the module it links from zigcodesign's source beside the package.
pub const Signing = @import("signing.zig").Signing;
/// Runs an app in Apple's Simulator.
pub const Simulator = @import("simulator.zig").Simulator;
/// What `Simulator.addRun` launches.
pub const SimulatorOptions = @import("simulator.zig").SimulatorOptions;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
