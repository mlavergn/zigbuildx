const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// How `Ipa.add` signs the bundle: an identity's certificate and key from
/// files, the provisioning profile it embeds, and the
/// entitlements; or, with `store`, the identity and profile read from a
/// zigsecrets store. With neither (`.{}`) the bundle is signed ad hoc, as a
/// Simulator runs it, with the entitlements still applied.
///
/// zigcodesign signs, linked into the host tool from its checkout beside the
/// package (`../zigcodesign`, with `../zigcrypto`, `../zigsecrets` and
/// `../zigstorage`): no program is run and none need be installed.
pub const IpaSigning = struct {
    const Self = @This();
    /// The identity's certificate, DER (as Apple issues it) or PEM; null with `key` for ad hoc.
    /// This and the other paths here are absolute or from the package root.
    certificate: ?[]const u8 = null,
    /// The identity's private key, unencrypted PKCS#8 PEM; the same file when one PEM holds both; null with `certificate` for ad hoc.
    key: ?[]const u8 = null,
    /// The provisioning profile, embedded as `embedded.mobileprovision`, whose
    /// entitlements are signed in unless `entitlements` names others; null for none.
    profile: ?[]const u8 = null,
    /// An entitlements plist signed in instead of the profile's; null for the profile's, or none.
    /// `$(AppIdentifierPrefix)`, `$(TeamIdentifier)` and `$(CFBundleIdentifier)` in it take the
    /// team that signs (the store's, or the profile's) and `IpaOptions.identifier`; any other `$(…)` fails.
    entitlements: ?[]const u8 = null,
    /// A zigsecrets store (`.zsec`) to sign from instead of files: the App
    /// Store identity, and the profile of the store's app whose bundle ID is
    /// `IpaOptions.identifier`, which is embedded. The access token that reads
    /// it is the one this Mac's login keychain keeps for that bundle ID
    /// (ZigSecrets' Use with Touch ID), read once the Mac's owner approves by
    /// Touch ID or their login password; the team is the one it covers.
    /// `certificate`, `key` and `profile` stay null, and `entitlements` is
    /// required: the profile's are never signed in from the store. With no
    /// token kept, one revoked, or an owner who declines, the build fails, never signing ad hoc.
    store: ?[]const u8 = null,
    /// With `store`: the development identity and profile instead.
    development: bool = false,
};

/// What `Ipa.add` builds: an iOS, tvOS or watchOS app, laid out flat as those
/// platforms run it, and, signed with an identity for an iOS or tvOS device,
/// its `.ipa`. A watch's app is the bundle alone, one of the watch's own.
pub const IpaOptions = struct {
    const Self = @This();
    /// The app's name: `<name>.app`, its executable, `CFBundleName` and `CFBundleDisplayName`.
    name: []const u8,
    /// The bundle identifier, reverse DNS (`com.example.hello`): `CFBundleIdentifier`.
    identifier: []const u8,
    /// `CFBundleShortVersionString`: one to three numbers, a `-pre-release` or `+build` suffix dropped.
    version: []const u8,
    /// `CFBundleVersion`, one to three numbers; empty for `version`'s.
    build_number: []const u8 = "",
    /// The executable, built for an iOS, tvOS or watchOS target (device or
    /// Simulator), whose stated minimum (`aarch64-tvos.26.0`) is
    /// `MinimumOSVersion`.
    exe: *std.Build.Step.Compile,
    /// The program to bundle in place of what `exe` emits, for one another
    /// linker finished: `swiftc`, which alone links SwiftUI, so a watchOS
    /// app's Zig is the library `exe` and this the executable made of it.
    /// Null for `exe`'s own, which must then be a program.
    linked: ?std.Build.LazyPath = null,
    /// Files placed in the bundle under their names (a bundle is flat: no `Resources/`).
    files: []const zigbuildx.platform.AppFile = &.{},
    /// Raw `<key>…</key>` lines added at the end of `Info.plist`'s dictionary.
    plist_extra: []const u8 = "",
    /// An asset catalog (`.xcassets`) compiled into `Assets.car` by `actool`, its icon keys merged into `Info.plist`; null for none.
    assets: ?std.Build.LazyPath = null,
    /// The catalog's app icon set (`AppIcon`; on tvOS the brand assets, `App Icon & Top Shelf Image`); empty for none.
    app_icon: []const u8 = "",
    /// How the bundle is signed; null leaves it unsigned (a Simulator `.app` to sign later).
    signing: ?IpaSigning = null,
    /// Upload the `.ipa` to App Store Connect, for TestFlight, once it is
    /// signed: validated first, with the App Store Connect key of the store
    /// `signing` names, under the same approval, which is then always asked for.
    /// Every build with this set uploads, so give it an option of its own (`-Dupload`).
    upload: bool = false,
};

/// Where `Ipa.add` puts what it builds.
pub const IpaOutput = struct {
    const Self = @This();
    /// The `<name>.app`, signed as `IpaOptions.signing` says.
    app: std.Build.LazyPath,
    /// The `<name>.ipa`, for an iOS or tvOS device build signed with an identity; null otherwise.
    ipa: ?std.Build.LazyPath,
    /// What a device installs (`DeviceInstallOptions.ipa`): the `.ipa`, or for a
    /// watch the `.app`; null unless it is signed with an identity for a device.
    installable: ?std.Build.LazyPath,
};

/// Builds an iOS, tvOS or watchOS app bundle and, signed for an iOS or tvOS device, its `.ipa`.
///
/// The host tool's `ipa` command does the work while the build runs: it lays
/// out `<name>.app`, writes `Info.plist` with the keys Xcode adds (the SDK's
/// and Xcode's versions, read from `xcrun` and `xcodebuild`), compiles the
/// asset catalog with `actool`, embeds the provisioning profile, signs in
/// process with zigcodesign's module, and zips `Payload/<name>.app` into the `.ipa`,
/// which it uploads when asked. It needs a Mac
/// with Xcode; elsewhere the step fails saying so.
pub const Ipa = struct {
    const Self = @This();
    /// The command the host tool runs.
    pub const command_name = "ipa";
    /// What the bundle holds of its own, which no file of `IpaOptions.files` may replace (nor the executable).
    pub const reserved_names = [_][]const u8{ "Info.plist", "embedded.mobileprovision", "_CodeSignature", "Assets.car" };
    /// The first watchOS that runs an arm64 app on a watch; an earlier one takes only `arm64_32`, which is not built.
    const min_watchos_major = 26;
    /// `reserved_names`, for messages.
    const reserved_list = list: {
        var text: []const u8 = reserved_names[0];
        for (reserved_names[1..]) |name| {
            text = text ++ ", " ++ name;
        }
        break :list text;
    };

    /// Declares the step that builds the app (and the `.ipa`) for the executable's target.
    ///
    /// - `b`: The build graph.
    /// - `options`: The app.
    /// - Returns: Where the app and the `.ipa` land; the step fails while the options have a problem.
    pub fn add(b: *std.Build, options: IpaOptions) IpaOutput {
        const target = options.exe.root_module.resolved_target orelse b.graph.host;
        const platform = mod.IpaPlatform.of(target.result);
        // Only a build that signs compiles the tool zigcodesign is linked into, and needs its checkout.
        const run = if (options.signing != null) mod.Signing.addRun(b, options.name) else b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        run.setName(b.fmt("ipa {s}", .{options.name}));
        // The signing paths are plain arguments, resolved by the tool: from the package root, wherever `zig build` runs.
        run.setCwd(b.path("."));
        // The asset catalog is a directory argument, hashed by its path, Xcode's versions are read as the step runs,
        // and the identity's files sit outside the build: run every time (about a tenth of a second without signing).
        run.has_side_effects = true;
        const found = Self.problem(b.allocator, options, platform, target.query) catch @panic("OOM") orelse
            Self.architectureProblem(b.allocator, options.name, target.result) catch @panic("OOM");
        if (found) |message| {
            run.step.dependOn(&b.addFail(message).step);
        }
        // The command, then where it writes: `zigbuildx ipa <out> …`.
        run.addArg(Self.command_name);
        const out = run.addOutputDirectoryArg2(b.fmt("{s}-bundle", .{options.name}), .{});
        const version = zigbuildx.platform.App.bundleVersion(options.version) orelse options.version;
        const build_number = if (options.build_number.len != 0) options.build_number else version;
        const sdk_name = if (platform) |known| known.sdkName() else "none";
        run.addArgs(&.{
            b.fmt("--name={s}", .{options.name}),
            b.fmt("--identifier={s}", .{options.identifier}),
            b.fmt("--version={s}", .{version}),
            b.fmt("--build={s}", .{build_number}),
            b.fmt("--platform={s}", .{sdk_name}),
            b.fmt("--min={s}", .{zigbuildx.platform.App.osVersionMin(b.allocator, target.query) catch @panic("OOM") orelse ""}),
        });
        run.addFileArg2(options.linked orelse options.exe.getEmittedBin(), .{ .prefix = "--exe=" });
        for (options.files) |file| {
            run.addFileArg2(file.path, .{ .prefix = b.fmt("--file={s}=", .{file.name}) });
        }
        if (options.plist_extra.len != 0) {
            run.addFileArg2(b.addWriteFiles().add("plist-extra.xml", options.plist_extra), .{ .prefix = "--plist-extra=" });
        }
        if (options.assets) |assets| {
            run.addDirectoryArg2(assets, .{ .prefix = "--assets=" });
            if (options.app_icon.len != 0) {
                run.addArg(b.fmt("--app-icon={s}", .{options.app_icon}));
            }
        }
        const device = if (platform) |known| !known.isSimulator() else false;
        const signed_for_device = if (options.signing) |signing| Self.signs(signing) and device else false;
        const packs_ipa = signed_for_device and platform.?.packsIpa();
        if (options.signing) |signing| {
            run.addArg("--sign");
            if (signing.certificate) |path| {
                run.addArg(b.fmt("--certificate={s}", .{path}));
            }
            if (signing.key) |path| {
                run.addArg(b.fmt("--key={s}", .{path}));
            }
            if (signing.profile) |path| {
                run.addArg(b.fmt("--profile={s}", .{path}));
            }
            if (signing.entitlements) |path| {
                run.addArg(b.fmt("--entitlements={s}", .{path}));
            }
            if (signing.store) |path| {
                run.addArg(b.fmt("--store={s}", .{path}));
            }
            if (signing.development) {
                run.addArg("--development");
            }
        }
        if (packs_ipa) {
            run.addArg("--ipa");
        }
        if (options.upload) {
            run.addArg("--upload");
        }
        const app = out.path(b, b.fmt("{s}.app", .{options.name}));
        const ipa = if (packs_ipa) out.path(b, b.fmt("{s}.ipa", .{options.name})) else null;
        const watch_app = if (signed_for_device) app else null;
        return IpaOutput{ .app = app, .ipa = ipa, .installable = ipa orelse watch_app };
    }

    /// Reports whether signing uses an identity, rather than signing ad hoc.
    ///
    /// - `signing`: How the bundle is signed.
    /// - Returns: `true` when it names a certificate and a key, or signs from the store.
    fn signs(signing: IpaSigning) bool {
        return signing.store != null or (signing.certificate != null and signing.key != null);
    }

    /// Describes the first thing wrong with `options`, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `options`: The app.
    /// - `platform`: The executable's platform, or null when it is not iOS, tvOS or watchOS.
    /// - `query`: The target as asked for.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, options: IpaOptions, platform: ?mod.IpaPlatform, query: std.Target.Query) !?[]u8 {
        if (try zigbuildx.platform.App.bundleProblem(allocator, options.name, options.identifier, options.version)) |message| {
            return message;
        }
        if (options.build_number.len != 0 and !Self.isPlainVersion(options.build_number)) {
            return try allocator.print("{s}: build_number \"{s}\" must be one to three numbers", .{ options.name, options.build_number });
        }
        const known = platform orelse return try allocator.print("{s}: an app needs an iOS, tvOS or watchOS target (aarch64-tvos.26.0, aarch64-ios.18.0-simulator)", .{options.name});
        if (try zigbuildx.platform.App.osVersionMin(allocator, query) == null) {
            return try allocator.print("{s}: the target states no minimum {s} (-Dtarget=aarch64-{s}.26.0)", .{ options.name, known.osName(), known.osTag() });
        }
        // A Simulator runs arm64 whatever its version.
        if (known == .watchos and query.os_version_min.?.semver.major < Self.min_watchos_major) {
            return try allocator.print("{s}: a watch runs an arm64 app from watchOS {d}.0; state that minimum or later (-Dtarget=aarch64-watchos.{d}.0)", .{ options.name, Self.min_watchos_major, Self.min_watchos_major });
        }
        if (options.linked == null and !Self.isProgram(options.exe.kind)) {
            return try allocator.print("{s}: exe is a library, not a program; set linked to the executable made of it", .{options.name});
        }
        for (options.files) |file| {
            if (try zigbuildx.platform.App.bundleFileProblem(allocator, options.name, file.name)) |message| {
                return message;
            }
            // `--file=<name>=<path>` ends the name at its first `=`.
            if (std.mem.findScalar(u8, file.name, '=') != null) {
                return try allocator.print("{s}: bundle file name \"{s}\" must not hold '='", .{ options.name, file.name });
            }
            if (Self.isReservedName(options.name, file.name)) {
                return try allocator.print("{s}: bundle file name \"{s}\" is the bundle's own (the executable, {s})", .{ options.name, file.name, Self.reserved_list });
            }
        }
        if (options.app_icon.len != 0 and options.assets == null) {
            return try allocator.print("{s}: app_icon names a set in assets, which is null", .{options.name});
        }
        if (options.upload and !known.packsIpa()) {
            return try allocator.print("{s}: only an iOS or tvOS device's .ipa is uploaded", .{options.name});
        }
        if (options.upload and (options.signing == null or options.signing.?.store == null)) {
            return try allocator.print("{s}: an upload needs signing from a store, whose App Store Connect key it uploads with", .{options.name});
        }
        if (options.upload and options.signing.?.development) {
            return try allocator.print("{s}: an upload takes an app signed for the App Store, never for development", .{options.name});
        }
        const signing = options.signing orelse return null;
        // An empty path (an option left unset) reads as none in the tool, which would sign ad hoc.
        const paths = [_]struct { []const u8, ?[]const u8 }{ .{ "certificate", signing.certificate }, .{ "key", signing.key }, .{ "profile", signing.profile }, .{ "entitlements", signing.entitlements }, .{ "store", signing.store } };
        for (paths) |named| {
            if (named[1]) |path| {
                if (path.len == 0) {
                    return try allocator.print("{s}: signing names an empty {s} path; leave it null for none", .{ options.name, named[0] });
                }
            }
        }
        if ((signing.certificate == null) != (signing.key == null)) {
            return try allocator.print("{s}: an identity needs both its certificate and its key", .{options.name});
        }
        if (known.isSimulator() and Self.signs(signing)) {
            return try allocator.print("{s}: a Simulator build is signed ad hoc, never with an identity", .{options.name});
        }
        if (signing.profile != null and !Self.signs(signing)) {
            return try allocator.print("{s}: a provisioning profile needs the identity it was made for", .{options.name});
        }
        if (signing.store != null and (signing.certificate != null or signing.key != null or signing.profile != null)) {
            return try allocator.print("{s}: signing from the store takes no certificate, key or profile; they are read from it", .{options.name});
        }
        if (signing.store != null and signing.entitlements == null) {
            return try allocator.print("{s}: signing from the store needs entitlements; the profile's are never signed in from it", .{options.name});
        }
        if (signing.development and signing.store == null) {
            return try allocator.print("{s}: development names the store's development identity, so it needs store", .{options.name});
        }
        // Else the owner is asked to approve an app with nowhere to go.
        if (known == .watchos and signing.store != null and !signing.development) {
            return try allocator.print("{s}: a watch installs no app signed for the App Store, and it is not uploaded on its own; set development", .{options.name});
        }
        return null;
    }

    /// Describes a processor that no device of the target's platform has, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `name`: The app's name.
    /// - `target`: The executable's target.
    /// - Returns: The message, or null for an arm64 device's target, a Simulator's or another platform's; allocation errors.
    fn architectureProblem(allocator: std.mem.Allocator, name: []const u8, target: std.Target) !?[]u8 {
        const known = mod.IpaPlatform.of(target) orelse return null;
        // A Simulator runs what its Mac does. `aarch64` with 32-bit pointers is a watch's `arm64_32`.
        if (known.isSimulator() or (target.cpu.arch == .aarch64 and target.ptrBitWidth() == 64)) {
            return null;
        }
        return try allocator.print("{s}: a device runs an arm64 app, not a {d}-bit {t} one (-Dtarget=aarch64-{s}.26.0)", .{ name, target.ptrBitWidth(), target.cpu.arch, known.osTag() });
    }

    /// Reports whether an artifact is a program an app can run.
    ///
    /// - `kind`: The artifact's kind.
    /// - Returns: `true` for an executable, a test's included.
    fn isProgram(kind: std.Build.Step.Compile.Kind) bool {
        return switch (kind) {
            .exe, .@"test" => true,
            .lib, .obj, .test_obj => false,
        };
    }

    /// Reports whether a bundle file would replace what the bundle holds of its own.
    /// The comparison ignores case, as a Mac's file system does.
    ///
    /// - `app_name`: The app's name, which names its executable.
    /// - `file_name`: The file's path in the bundle.
    /// - Returns: `true` when its first part is the executable or one of `reserved_names`.
    fn isReservedName(app_name: []const u8, file_name: []const u8) bool {
        const first = file_name[0 .. std.mem.findAny(u8, file_name, "/\\") orelse file_name.len];
        if (std.ascii.eqlIgnoreCase(first, app_name)) {
            return true;
        }
        for (Self.reserved_names) |reserved| {
            if (std.ascii.eqlIgnoreCase(first, reserved)) {
                return true;
            }
        }
        return false;
    }

    /// Reports whether `text` is one to three dot-separated numbers, with no suffix.
    ///
    /// - `text`: The text.
    /// - Returns: `true` when it is.
    fn isPlainVersion(text: []const u8) bool {
        const numbers = zigbuildx.platform.App.bundleVersion(text) orelse return false;
        return numbers.len == text.len;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// What the checks are given.
const TestIpa = struct {
    const Self = @This();

    /// Returns options for the checks, with the program in `linked`, so `exe` is never read.
    ///
    /// - Returns: The options.
    fn options() IpaOptions {
        // SAFETY: with `linked` set, the checks never read `exe`.
        return IpaOptions{
            .name = "Hello",
            .identifier = "com.example.hello",
            .version = "1.2.0",
            .exe = undefined,
            .linked = std.Build.LazyPath.zig_lib,
        };
    }
};

test "problem names the first bad option" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const tv: std.Target.Query = .{ .os_tag = .tvos, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, TestIpa.options(), .appletvos, tv));

    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, TestIpa.options(), null, tv)).?, "iOS, tvOS or watchOS target") != null);
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, TestIpa.options(), .appletvos, .{ .os_tag = .tvos })).?, "no minimum tvOS") != null);
    const watch: std.Target.Query = .{ .os_tag = .watchos, .abi = .simulator, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, TestIpa.options(), .watchsimulator, watch));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, TestIpa.options(), .watchsimulator, .{ .os_tag = .watchos, .abi = .simulator })).?, "no minimum watchOS") != null);
    try std.testing.expectEqual(null, try Ipa.problem(allocator, TestIpa.options(), .watchos, watch));
    // A watch before watchOS 26 runs no arm64 app; its Simulator does.
    const old_watch: std.Target.Query = .{ .os_tag = .watchos, .os_version_min = .{ .semver = .{ .major = 25, .minor = 9, .patch = 0 } } };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, TestIpa.options(), .watchos, old_watch)).?, "from watchOS 26.0") != null);
    try std.testing.expectEqual(null, try Ipa.problem(allocator, TestIpa.options(), .watchsimulator, old_watch));

    var options = TestIpa.options();
    options.build_number = "202612031200+1";
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "build_number") != null);
    options.build_number = "202612031200";
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));

    options = TestIpa.options();
    options.app_icon = "AppIcon";
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "app_icon") != null);

    options = TestIpa.options();
    options.signing = .{ .certificate = "cert.cer" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "both its certificate and its key") != null);
    options.signing = .{ .certificate = "cert.cer", .key = "key.pem", .profile = "a.mobileprovision" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvsimulator, tv)).?, "Simulator build is signed ad hoc") != null);
    options.signing = .{ .profile = "a.mobileprovision" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs the identity") != null);
    // Ad hoc, with nothing named.
    options.signing = .{};
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvsimulator, tv));
    options.signing = .{ .store = "", .entitlements = "app.entitlements" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "empty store path") != null);
    // Never taken for an identity, then signed ad hoc.
    options.signing = .{ .certificate = "", .key = "" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "empty certificate path") != null);
    options.signing = .{ .certificate = "cert.cer", .key = "" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "empty key path") != null);
    options.signing = .{ .certificate = "cert.cer", .key = "key.pem", .profile = "" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "empty profile path") != null);
    options.signing = .{ .entitlements = "" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "empty entitlements path") != null);
    // Ad hoc with entitlements, as a Simulator build with an app group is signed.
    options.signing = .{ .entitlements = "app.entitlements" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvsimulator, tv));
    // From the store: an identity, so a device's alone, with nothing else named.
    options.signing = .{ .store = "../team.zsec", .development = true, .entitlements = "app.entitlements" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvsimulator, tv)).?, "Simulator build is signed ad hoc") != null);
    options.signing = .{ .store = "../team.zsec" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs entitlements") != null);
    options.signing = .{ .store = "../team.zsec", .profile = "a.mobileprovision" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "takes no certificate, key or profile") != null);
    options.signing = .{ .development = true };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs store") != null);
    // A watch's app goes to no store on its own, so only the development identity is of use.
    options.signing = .{ .store = "../team.zsec", .entitlements = "app.entitlements" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .watchos, watch)).?, "set development") != null);
    options.signing.?.development = true;
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .watchos, watch));
    // An upload takes the store's App Store Connect key, and an App Store identity.
    options = TestIpa.options();
    options.upload = true;
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs signing from a store") != null);
    options.signing = .{ .store = "../team.zsec", .entitlements = "app.entitlements", .development = true };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "never for development") != null);
    options.signing.?.development = false;
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
}

test "architectureProblem refuses a device's target that is not arm64" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // The target, and whether it is refused.
    const cases = [_]struct { std.Target.Query, bool }{
        .{ .{ .cpu_arch = .aarch64, .os_tag = .watchos }, false },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .ios }, false },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .tvos }, false },
        .{ .{ .cpu_arch = .arm, .os_tag = .watchos }, true },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .watchos, .abi = .ilp32 }, true },
        .{ .{ .cpu_arch = .arm, .os_tag = .ios }, true },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .tvos }, true },
        // An Intel Mac's Simulator.
        .{ .{ .cpu_arch = .x86_64, .os_tag = .ios, .abi = .simulator }, false },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux }, false },
    };
    for (cases) |case| {
        const message = try Ipa.architectureProblem(arena.allocator(), "Hello", try std.zig.system.resolveTargetQuery(std.testing.io, case[0]));
        try std.testing.expectEqual(case[1], message != null);
        if (message) |text| {
            try std.testing.expect(std.mem.find(u8, text, "a device runs an arm64 app") != null);
        }
    }
}

test "problem refuses a library with no program made of it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const tv: std.Target.Query = .{ .os_tag = .tvos, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    // SAFETY: the checks read only its kind, set below.
    var exe: std.Build.Step.Compile = undefined;
    var options = TestIpa.options();
    options.exe = &exe;
    exe.kind = .lib;
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    options.linked = null;
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "exe is a library") != null);
    exe.kind = .exe;
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
}

test "problem refuses a bundle file the tool cannot pass or the bundle already holds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const tv: std.Target.Query = .{ .os_tag = .tvos, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    var options = TestIpa.options();
    for ([_][]const u8{ "a=b.txt", "Info.plist", "info.PLIST", "Hello", "_CodeSignature/CodeResources", "../escape" }) |name| {
        options.files = &.{.{ .path = std.Build.LazyPath.zig_lib, .name = name }};
        try std.testing.expect(try Ipa.problem(allocator, options, .appletvos, tv) != null);
    }
    options.files = &.{.{ .path = std.Build.LazyPath.zig_lib, .name = "en.lproj/Main.strings" }};
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
}
