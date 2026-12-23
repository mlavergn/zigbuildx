const std = @import("std");
const mod = @import("module.zig");

/// How `Ipa.add` signs the bundle, through zigcodesign: an identity's
/// certificate and key from files (never a keychain), the provisioning
/// profile it embeds, and the entitlements; or, with `store`, the identity
/// and profile zigcodesign reads from the zigsecrets store `zigcodesign
/// configure` set up. With neither the bundle is signed ad hoc, as a
/// Simulator runs it, with the entitlements still applied.
pub const IpaSigning = struct {
    const Self = @This();
    /// The `zigcodesign` program: a name on `PATH`, or a path from the package root.
    zigcodesign: []const u8,
    /// The identity's certificate, DER (as Apple issues it) or PEM; null with `key` for ad hoc.
    /// This and the other paths here are absolute or from the package root.
    certificate: ?[]const u8 = null,
    /// The identity's private key, PKCS#8 PEM; null with `certificate` for ad hoc.
    key: ?[]const u8 = null,
    /// The provisioning profile, embedded as `embedded.mobileprovision`, whose
    /// entitlements are signed in unless `entitlements` names others; null for none.
    profile: ?[]const u8 = null,
    /// An entitlements plist signed in instead of the profile's; null for the profile's, or none.
    entitlements: ?[]const u8 = null,
    /// Sign with the identity and profile from zigcodesign's configured
    /// zigsecrets store (`~/.config/codesign/config.zon`) instead of files:
    /// the App Store identity for a device, and the profile of the store's app
    /// whose bundle ID is `IpaOptions.identifier`, which zigcodesign embeds.
    /// `certificate`, `key` and `profile` stay null, and `entitlements` is
    /// required: the profile's are never signed in from the store. A missing
    /// store fails the build (`zigcodesign sign --from-store`), never signing ad hoc.
    store: bool = false,
    /// With `store`: the development identity and profile instead (`zigcodesign sign --development`).
    development: bool = false,
};

/// What `Ipa.add` builds: an iOS or tvOS app, laid out flat as those
/// platforms run it, and, signed with an identity for a device, its `.ipa`.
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
    /// The executable, built for an iOS or tvOS target (device or Simulator),
    /// whose stated minimum (`aarch64-tvos.26.0`) is `MinimumOSVersion`.
    exe: *std.Build.Step.Compile,
    /// Files placed in the bundle under their names (a bundle is flat: no `Resources/`).
    files: []const mod.platform.AppFile = &.{},
    /// Raw `<key>…</key>` lines added at the end of `Info.plist`'s dictionary.
    plist_extra: []const u8 = "",
    /// An asset catalog (`.xcassets`) compiled into `Assets.car` by `actool`, its icon keys merged into `Info.plist`; null for none.
    assets: ?std.Build.LazyPath = null,
    /// The catalog's app icon set (`AppIcon`; on tvOS the brand assets, `App Icon & Top Shelf Image`); empty for none.
    app_icon: []const u8 = "",
    /// How the bundle is signed; null leaves it unsigned (a Simulator `.app` to sign later).
    signing: ?IpaSigning = null,
};

/// Where `Ipa.add` puts what it builds.
pub const IpaOutput = struct {
    const Self = @This();
    /// The `<name>.app`, signed as `IpaOptions.signing` says.
    app: std.Build.LazyPath,
    /// The `<name>.ipa`, for a device build signed with an identity; null otherwise.
    ipa: ?std.Build.LazyPath,
};

/// Builds an iOS or tvOS app bundle and, signed for a device, its `.ipa`.
///
/// The host tool's `ipa` command does the work while the build runs: it lays
/// out `<name>.app`, writes `Info.plist` with the keys Xcode adds (the SDK's
/// and Xcode's versions, read from `xcrun` and `xcodebuild`), compiles the
/// asset catalog with `actool`, embeds the provisioning profile, signs with
/// zigcodesign, and zips `Payload/<name>.app` into the `.ipa`. It needs a Mac
/// with Xcode; elsewhere the step fails saying so.
pub const Ipa = struct {
    const Self = @This();
    /// The command the host tool runs.
    pub const command_name = "ipa";
    /// What the bundle holds of its own, which no file of `IpaOptions.files` may replace (nor the executable).
    pub const reserved_names = [_][]const u8{ "Info.plist", "embedded.mobileprovision", "_CodeSignature", "Assets.car" };
    /// `reserved_names`, for messages.
    const reserved_list = list: {
        var text: []const u8 = reserved_names[0];
        for (reserved_names[1..]) |name| text = text ++ ", " ++ name;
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
        const run = b.addRunArtifact(mod.deps.ToolArtifact.add(b));
        run.setName(b.fmt("ipa {s}", .{options.name}));
        // The signing paths are plain arguments, resolved by the tool: from the package root, wherever `zig build` runs.
        run.setCwd(b.path("."));
        // The asset catalog is a directory argument, hashed by its path, Xcode's versions are read as the step runs,
        // and the identity's files sit outside the build: run every time (about a tenth of a second without signing).
        run.has_side_effects = true;
        if (Self.problem(b.allocator, options, platform, target.query) catch @panic("OOM")) |message| run.step.dependOn(&b.addFail(message).step);
        // The command, then where it writes: `zigbuildx ipa <out> …`.
        run.addArg(Self.command_name);
        const out = run.addOutputDirectoryArg2(b.fmt("{s}-bundle", .{options.name}), .{});
        const version = mod.platform.App.bundleVersion(options.version) orelse options.version;
        const build_number = if (options.build_number.len != 0) options.build_number else version;
        run.addArgs(&.{
            b.fmt("--name={s}", .{options.name}),
            b.fmt("--identifier={s}", .{options.identifier}),
            b.fmt("--version={s}", .{version}),
            b.fmt("--build={s}", .{build_number}),
            b.fmt("--platform={s}", .{if (platform) |known| known.sdkName() else "none"}),
            b.fmt("--min={s}", .{mod.platform.App.osVersionMin(b.allocator, target.query) catch @panic("OOM") orelse ""}),
        });
        run.addFileArg2(options.exe.getEmittedBin(), .{ .prefix = "--exe=" });
        for (options.files) |file| run.addFileArg2(file.path, .{ .prefix = b.fmt("--file={s}=", .{file.name}) });
        if (options.plist_extra.len != 0) run.addFileArg2(b.addWriteFiles().add("plist-extra.xml", options.plist_extra), .{ .prefix = "--plist-extra=" });
        if (options.assets) |assets| {
            run.addDirectoryArg2(assets, .{ .prefix = "--assets=" });
            if (options.app_icon.len != 0) run.addArg(b.fmt("--app-icon={s}", .{options.app_icon}));
        }
        const device = if (platform) |known| !known.isSimulator() else false;
        const packs_ipa = if (options.signing) |signing| Self.signs(signing) and device else false;
        if (options.signing) |signing| {
            run.addArg(b.fmt("--zigcodesign={s}", .{signing.zigcodesign}));
            if (signing.certificate) |path| run.addArg(b.fmt("--certificate={s}", .{path}));
            if (signing.key) |path| run.addArg(b.fmt("--key={s}", .{path}));
            if (signing.profile) |path| run.addArg(b.fmt("--profile={s}", .{path}));
            if (signing.entitlements) |path| run.addArg(b.fmt("--entitlements={s}", .{path}));
            if (signing.store) run.addArg("--store");
            if (signing.development) run.addArg("--development");
        }
        if (packs_ipa) run.addArg("--ipa");
        return .{
            .app = out.path(b, b.fmt("{s}.app", .{options.name})),
            .ipa = if (packs_ipa) out.path(b, b.fmt("{s}.ipa", .{options.name})) else null,
        };
    }

    /// Reports whether signing uses an identity, rather than signing ad hoc.
    ///
    /// - `signing`: How the bundle is signed.
    /// - Returns: `true` when it names a certificate and a key, or signs from the store.
    fn signs(signing: IpaSigning) bool {
        return signing.store or (signing.certificate != null and signing.key != null);
    }

    /// Describes the first thing wrong with `options`, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `options`: The app.
    /// - `platform`: The executable's platform, or null when it is not iOS or tvOS.
    /// - `query`: The target as asked for.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(allocator: std.mem.Allocator, options: IpaOptions, platform: ?mod.IpaPlatform, query: std.Target.Query) !?[]u8 {
        if (try mod.platform.App.bundleProblem(allocator, options.name, options.identifier, options.version)) |message| return message;
        if (options.build_number.len != 0 and !Self.isPlainVersion(options.build_number)) return try allocator.print("{s}: build_number \"{s}\" must be one to three numbers", .{ options.name, options.build_number });
        const known = platform orelse return try allocator.print("{s}: an .ipa needs an iOS or tvOS target (aarch64-tvos.26.0, aarch64-ios.18.0-simulator)", .{options.name});
        if (try mod.platform.App.osVersionMin(allocator, query) == null) return try allocator.print("{s}: the target states no minimum {s} (-Dtarget=aarch64-{s}.26.0)", .{ options.name, if (known.isTv()) "tvOS" else "iOS", if (known.isTv()) "tvos" else "ios" });
        for (options.files) |file| {
            if (try mod.platform.App.bundleFileProblem(allocator, options.name, file.name)) |message| return message;
            // `--file=<name>=<path>` ends the name at its first `=`.
            if (std.mem.findScalar(u8, file.name, '=') != null) return try allocator.print("{s}: bundle file name \"{s}\" must not hold '='", .{ options.name, file.name });
            if (Self.isReservedName(options.name, file.name)) return try allocator.print("{s}: bundle file name \"{s}\" is the bundle's own (the executable, {s})", .{ options.name, file.name, Self.reserved_list });
        }
        if (options.app_icon.len != 0 and options.assets == null) return try allocator.print("{s}: app_icon names a set in assets, which is null", .{options.name});
        const signing = options.signing orelse return null;
        if (signing.zigcodesign.len == 0) return try allocator.print("{s}: signing names no zigcodesign program", .{options.name});
        if ((signing.certificate == null) != (signing.key == null)) return try allocator.print("{s}: an identity needs both its certificate and its key", .{options.name});
        if (known.isSimulator() and Self.signs(signing)) return try allocator.print("{s}: a Simulator build is signed ad hoc, never with an identity", .{options.name});
        if (signing.profile != null and !Self.signs(signing)) return try allocator.print("{s}: a provisioning profile needs the identity it was made for", .{options.name});
        if (signing.store and (signing.certificate != null or signing.key != null or signing.profile != null)) return try allocator.print("{s}: signing from the store takes no certificate, key or profile; zigcodesign reads them", .{options.name});
        if (signing.store and signing.entitlements == null) return try allocator.print("{s}: signing from the store needs entitlements; the profile's are never signed in from it", .{options.name});
        if (signing.development and !signing.store) return try allocator.print("{s}: development names the store's development identity, so it needs store", .{options.name});
        return null;
    }

    /// Reports whether a bundle file would replace what the bundle holds of its own.
    /// The comparison ignores case, as a Mac's file system does.
    ///
    /// - `app_name`: The app's name, which names its executable.
    /// - `file_name`: The file's path in the bundle.
    /// - Returns: `true` when its first part is the executable or one of `reserved_names`.
    fn isReservedName(app_name: []const u8, file_name: []const u8) bool {
        const first = file_name[0 .. std.mem.findAny(u8, file_name, "/\\") orelse file_name.len];
        if (std.ascii.eqlIgnoreCase(first, app_name)) return true;
        for (Self.reserved_names) |reserved| if (std.ascii.eqlIgnoreCase(first, reserved)) return true;
        return false;
    }

    /// Reports whether `text` is one to three dot-separated numbers, with no suffix.
    ///
    /// - `text`: The text.
    /// - Returns: `true` when it is.
    fn isPlainVersion(text: []const u8) bool {
        const numbers = mod.platform.App.bundleVersion(text) orelse return false;
        return numbers.len == text.len;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Returns options for the checks, which never read the executable.
///
/// - Returns: The options.
fn testOptions() IpaOptions {
    // SAFETY: the checks under test never read `exe`.
    return .{ .name = "Hello", .identifier = "com.example.hello", .version = "1.2.0", .exe = undefined };
}

test "problem names the first bad option" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const tv: std.Target.Query = .{ .os_tag = .tvos, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, testOptions(), .appletvos, tv));

    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, testOptions(), null, tv)).?, "iOS or tvOS target") != null);
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, testOptions(), .appletvos, .{ .os_tag = .tvos })).?, "no minimum tvOS") != null);

    var options = testOptions();
    options.build_number = "202612031200+1";
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "build_number") != null);
    options.build_number = "202612031200";
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));

    options = testOptions();
    options.app_icon = "AppIcon";
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "app_icon") != null);

    options = testOptions();
    options.signing = .{ .zigcodesign = "zigcodesign", .certificate = "cert.cer" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "both its certificate and its key") != null);
    options.signing = .{ .zigcodesign = "zigcodesign", .certificate = "cert.cer", .key = "key.pem", .profile = "a.mobileprovision" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvsimulator, tv)).?, "Simulator build is signed ad hoc") != null);
    options.signing = .{ .zigcodesign = "zigcodesign", .profile = "a.mobileprovision" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs the identity") != null);
    options.signing = .{ .zigcodesign = "" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvsimulator, tv)).?, "no zigcodesign") != null);
    // Ad hoc with entitlements, as a Simulator build with an app group is signed.
    options.signing = .{ .zigcodesign = "zigcodesign", .entitlements = "app.entitlements" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvsimulator, tv));
    // From the store: an identity, so a device's alone, with nothing else named.
    options.signing = .{ .zigcodesign = "zigcodesign", .store = true, .development = true, .entitlements = "app.entitlements" };
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvsimulator, tv)).?, "Simulator build is signed ad hoc") != null);
    options.signing = .{ .zigcodesign = "zigcodesign", .store = true };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs entitlements") != null);
    options.signing = .{ .zigcodesign = "zigcodesign", .store = true, .profile = "a.mobileprovision" };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "takes no certificate, key or profile") != null);
    options.signing = .{ .zigcodesign = "zigcodesign", .development = true };
    try std.testing.expect(std.mem.find(u8, (try Ipa.problem(allocator, options, .appletvos, tv)).?, "needs store") != null);
}

test "problem refuses a bundle file the tool cannot pass or the bundle already holds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const tv: std.Target.Query = .{ .os_tag = .tvos, .os_version_min = .{ .semver = .{ .major = 26, .minor = 0, .patch = 0 } } };
    var options = testOptions();
    for ([_][]const u8{ "a=b.txt", "Info.plist", "info.PLIST", "Hello", "_CodeSignature/CodeResources", "../escape" }) |name| {
        options.files = &.{.{ .path = std.Build.LazyPath.zig_lib, .name = name }};
        try std.testing.expect(try Ipa.problem(allocator, options, .appletvos, tv) != null);
    }
    options.files = &.{.{ .path = std.Build.LazyPath.zig_lib, .name = "en.lproj/Main.strings" }};
    try std.testing.expectEqual(null, try Ipa.problem(allocator, options, .appletvos, tv));
}
