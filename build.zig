const std = @import("std");
const builtin = @import("builtin");
const mod = @import("src/module.zig");

// zigbuildx targets one Zig release: std.Build moves between releases, and
// several extensions work around defects in this one. A clear error here beats
// an API mismatch reported from deep inside an extension.
comptime {
    const zig = builtin.zig_version;
    if (zig.major != 0 or zig.minor != 17 or zig.patch < 1) {
        @compileError(std.fmt.comptimePrint("zigbuildx is for Zig 0.17.1 or a later 0.17; this is Zig {d}.{d}.{d}", .{ zig.major, zig.minor, zig.patch }));
    }
}

/// Clones sibling checkouts and keeps worktree dependencies pinned; see `src/deps/deps.zig`.
pub const Deps = mod.deps.Deps;
/// Runs `git` for the build; see `src/core/git.zig`.
pub const Git = mod.core.Git;
/// Locates an Apple platform's SDK and pins the macOS deployment floor; see `src/platform/xcode.zig`.
pub const Xcode = mod.platform.Xcode;
/// Builds Swift dylibs and links modules against them; see `src/platform/swift.zig`.
pub const Swift = mod.platform.Swift;
/// Installs a GUI executable as its platform expects (a macOS `.app`, a Linux desktop entry); see `src/platform/app.zig`.
pub const App = mod.platform.App;
/// What `App.addBundle` assembles and `App.addInstall` installs; named, as both take the same one.
pub const AppBundle = mod.platform.AppBundle;
/// A file `AppBundle` places in the bundle; named, for a list built outside the literal.
pub const AppFile = mod.platform.AppFile;
/// What a Linux desktop entry's launcher may hand the app (`AppBundle.opens`); named, for a value chosen outside the literal.
pub const AppOpens = mod.platform.AppOpens;
/// Builds Android native libraries; see `src/platform/android.zig`.
pub const Android = mod.platform.Android;
/// An Android ABI and its Zig target; see `src/platform/android_abi.zig`.
pub const AndroidAbi = mod.platform.AndroidAbi;
/// `package.zon`'s fields and the user's directories, as a module the program imports; see `src/platform/platform.zig`.
pub const Platform = mod.platform.Platform;
/// Builds installable packages (`.deb`, `.rpm`, `.dmg`) from `package.zon` and the build's artifacts; see `src/packaging/package.zig`.
pub const Package = mod.packaging.Package;
/// What `Package.add` packages; named, for a value built outside the literal.
pub const PackageOptions = mod.packaging.PackageOptions;
/// A file `PackageOptions` installs under `/usr`; named, for a list built outside the literal.
pub const PackageFile = mod.packaging.PackageFile;
/// A shared library `PackageOptions` installs; named, for a list built outside the literal.
pub const PackageLibrary = mod.packaging.PackageLibrary;
/// What a project's `package.zon` says, as `Package.readInfo` hands it to `build()`.
pub const PackageInfo = mod.packaging.PackageInfo;
/// One thing a project installs for one user, from `package.zon`'s `.products`; named, for a list built outside the literal.
pub const PackageProduct = mod.packaging.PackageProduct;
/// What a product is (an application, a binary, a login program, a daemon), which decides where it installs; see `src/install/install_type.zig`.
pub const InstallType = mod.install.InstallType;
/// Where a product installs for one user on the target's OS, from `package.zon` and zigbuildx's `install_layout.zon`; see `src/install/install.zig`.
pub const Install = mod.install.Install;
/// What `Install.resolve` looks up; named, for a value built outside the literal.
pub const InstallOptions = mod.install.InstallOptions;
/// Installs a `package.zon` product for the user running the build, where `Install` says; see `src/install/user_install.zig`.
pub const UserInstall = mod.install.UserInstall;
/// What `UserInstall.add` installs; named, for a value built outside the literal.
pub const UserInstallOptions = mod.install.UserInstallOptions;
/// Builds an iOS, tvOS or watchOS app and, signed for an iOS or tvOS device with zigcodesign's module, its `.ipa`.
pub const Ipa = mod.packaging.Ipa;
/// What `Ipa.add` builds.
pub const IpaOptions = mod.packaging.IpaOptions;
/// How `Ipa.add` signs the bundle: an identity's files or a secrets store, a provisioning profile, entitlements.
pub const IpaSigning = mod.packaging.IpaSigning;
/// Where `Ipa.add` puts the app and the `.ipa`.
pub const IpaOutput = mod.packaging.IpaOutput;
/// Installs and launches an app in Apple's Simulator, as a build step; see `src/packaging/simulator.zig`.
pub const Simulator = mod.packaging.Simulator;
/// What `Simulator.addRun` launches; named, for a value built outside the literal.
pub const SimulatorOptions = mod.packaging.SimulatorOptions;
/// Installs an app on a paired iPhone, iPad, Apple TV or Apple Watch, as a build step; see `src/packaging/device_install.zig`.
pub const DeviceInstall = mod.packaging.DeviceInstall;
/// What `DeviceInstall.add` installs, and on which device; named, for a value built outside the literal.
pub const DeviceInstallOptions = mod.packaging.DeviceInstallOptions;
/// Signs Windows programs with Azure Artifact Signing, once the Mac's owner approves; see `src/packaging/authenticode.zig`.
pub const Authenticode = mod.packaging.Authenticode;
/// What `Authenticode.add` signs, and the account it signs with; named, for a value built outside the literal.
pub const AuthenticodeOptions = mod.packaging.AuthenticodeOptions;
/// Signs macOS programs with a Developer ID Application certificate; see `src/packaging/developer_id.zig`.
pub const DeveloperId = mod.packaging.DeveloperId;
/// What `DeveloperId.add` signs, and the identity it signs with; named, for a value built outside the literal.
pub const DeveloperIdOptions = mod.packaging.DeveloperIdOptions;
/// One macOS program `DeveloperId.add` signs: the executable, its identifier and its entitlements.
pub const DeveloperIdProgram = mod.packaging.DeveloperIdProgram;
/// Builds a signed macOS installer package (`.pkg`) of command line programs; see `src/packaging/pkg.zig`.
pub const Pkg = mod.packaging.Pkg;
/// What `Pkg.add` packages, and the identities it signs with; named, for a value built outside the literal.
pub const PkgOptions = mod.packaging.PkgOptions;
/// Extends Zig's generated documentation; see `src/docs/docs.zig`.
pub const Docs = mod.docs.Docs;
/// What `Docs.addSite` documents, and how; named, for a value built outside the literal.
pub const DocsSiteOptions = mod.docs.DocsSiteOptions;

/// Declares zigbuildx's host tool and its own test step; a consumer never calls it.
///
/// - `b`: The build graph.
/// - Returns: Errors from finding the Mac's SDK, for the signing tool alone.
pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Run unit tests that match filter");
    // An option, not an environment variable: Zig 0.17 reuses a cached configure, whose Run steps keep the environment, `PATH` included, they were configured with.
    const vendor_check = b.option(bool, "vendor-check", "Also run the slow end-to-end test of zig build vendor (make vendor)") orelse false;
    const signing_checkouts = b.option([]const u8, mod.deps.ToolArtifact.signing_checkouts_option, "The folder holding the zigcodesign, zigcrypto, zigsecrets and zigstorage checkouts: also declare the signing tool, and test it");
    const device_checkouts = b.option([]const u8, mod.deps.ToolArtifact.device_checkouts_option, "The folder holding the zigcoredevice checkout: also declare the device tool, and test it");

    // Installed, because an installed artifact is what `Dependency.artifact` finds
    // when an extension asks for the host tool (`src/deps/tool_artifact.zig`).
    const tool = b.addExecutable(.{ .name = mod.deps.ToolArtifact.name, .root_module = b.createModule(.{
        .root_source_file = b.path("src/tool.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    }) });
    b.installArtifact(tool);

    // zigbuildx's own docs; a consumer declares its own.
    if (b.isRoot()) {
        const site = Docs.addSiteWith(b, tool, .{
            .name = "zigbuildx",
            .source = b.path("src"),
            .readme = b.path("README.md"),
            .exclude = &.{"testing"},
        });
        const install_site = b.addInstallDirectory(.{ .source_dir = site, .install_dir = .prefix, .install_subdir = "site" });
        b.step("site", "Build the DocC site of zigbuildx's source into zig-out/site (needs docc)").dependOn(&install_site.step);
        b.step("site-serve", "Serve the DocC site on loopback").dependOn(Docs.addServeWith(b, tool, site, 0));
    }

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/module.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (test_filter) |filter| &.{filter} else &.{},
    });
    const run_tests = b.addRunArtifact(tests);
    run_tests.has_side_effects = true;
    // `Stage`'s tests hash packages with this `zig`; they skip without it, as under `make cross`.
    run_tests.setEnvironmentVariable("ZIGBUILDX_ZIG", b.graph.zig_exe);
    // Set either way, so a value in the configuring shell never decides it.
    const vendor_check_value = if (vendor_check) "1" else "0";
    run_tests.setEnvironmentVariable("ZIGBUILDX_VENDOR_CHECK", vendor_check_value);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    // Only for a build that installs on a device (`DeviceInstall`), so no other needs the checkout or compiles it.
    if (device_checkouts) |folder| {
        b.installArtifact(b.addExecutable(.{ .name = mod.deps.ToolArtifact.device_name, .root_module = mod.packaging.DeviceInstall.addToolModule(b, folder, .safe) }));
        const device_tests = b.addTest(.{
            .name = "device",
            .root_module = mod.packaging.DeviceInstall.addToolModule(b, folder, .debug),
            .filters = if (test_filter) |filter| &.{filter} else &.{"device."},
        });
        b.step("test-device", "Run the device tool's tests, which touch no device (-Ddevice-checkouts)").dependOn(&b.addRunArtifact(device_tests).step);
    }

    // Only for a build that signs (`Ipa`, `Authenticode`, `DeveloperId`, `Pkg`), so no other needs the checkouts or compiles them.
    const folder = signing_checkouts orelse return;
    b.installArtifact(b.addExecutable(.{ .name = mod.deps.ToolArtifact.signing_name, .root_module = try mod.packaging.Signing.addToolModule(b, folder, .safe) }));
    const signing_tests = b.addTest(.{
        .name = "signing",
        .root_module = try mod.packaging.Signing.addToolModule(b, folder, .debug),
        .filters = if (test_filter) |filter| &.{filter} else &.{"signing"},
    });
    const signing_step = b.step("test-signing", "Run the signing tool's tests (-Dsigning-checkouts)");
    signing_step.dependOn(&b.addRunArtifact(signing_tests).step);
}
