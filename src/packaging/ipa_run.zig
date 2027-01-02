const std = @import("std");
const log = std.log.scoped(.zigbuildx_ipa_run);
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What the `ipa` command was asked to build, read from its command line.
const IpaRequest = struct {
    const Self = @This();
    /// The folder the `.app` and the `.ipa` land in.
    out: []const u8,
    /// `--name`.
    name: []const u8 = "",
    /// `--identifier`.
    identifier: []const u8 = "",
    /// `--version`: `CFBundleShortVersionString`.
    version: []const u8 = "",
    /// `--build`: `CFBundleVersion`.
    build: []const u8 = "",
    /// `--platform`, by its SDK name; null until read.
    platform: ?mod.IpaPlatform = null,
    /// `--min`: `MinimumOSVersion`.
    min: []const u8 = "",
    /// `--exe`: the executable.
    exe: []const u8 = "",
    /// `--file=<name>=<path>`, each as given after `--file=`.
    files: std.ArrayList([]const u8) = .empty,
    /// `--plist-extra`: a file of raw `<key>` lines; empty for none.
    plist_extra: []const u8 = "",
    /// `--assets`: the asset catalog; empty for none.
    assets: []const u8 = "",
    /// `--app-icon`: the catalog's app icon set; empty for none.
    app_icon: []const u8 = "",
    /// `--sign`: sign the bundle; without it the bundle is left unsigned.
    sign: bool = false,
    /// `--certificate`: the identity's certificate; empty for ad hoc.
    certificate: []const u8 = "",
    /// `--key`: the identity's key; empty for ad hoc.
    key: []const u8 = "",
    /// `--profile`: the provisioning profile; empty for none.
    profile: []const u8 = "",
    /// `--entitlements`: entitlements signed in instead of the profile's; empty for those.
    entitlements: []const u8 = "",
    /// `--ipa`: zip the signed bundle into `<name>.ipa`.
    ipa: bool = false,
    /// `--store`: the zigsecrets store the identity and profile are read from, with the token this Mac keeps for `identifier`; empty for none.
    store: []const u8 = "",
    /// `--development`: with `--store`, the development identity and profile.
    development: bool = false,
    /// `--upload`: with `--store` and `--ipa`, upload the `.ipa` to App Store Connect.
    upload: bool = false,
};

/// The SDK's and Xcode's versions, which a bundle's `Info.plist` records as Xcode writes them.
const IpaToolchain = struct {
    const Self = @This();
    /// `xcrun --show-sdk-version` (`26.2`): `DTPlatformVersion`, and `DTSDKName`'s suffix.
    sdk_version: []const u8,
    /// `xcrun --show-sdk-build-version`: `DTSDKBuild` and `DTPlatformBuild`.
    sdk_build: []const u8,
    /// Xcode's version as `DTXcode` writes it (`27.0` gives `2700`).
    xcode: []const u8,
    /// Xcode's build (`27A5218d`): `DTXcodeBuild`.
    xcode_build: []const u8,
    /// The Mac's build (`sw_vers -buildVersion`): `BuildMachineOSBuild`.
    machine_build: []const u8,
};

/// The host tool's `ipa` command: builds the app (and the `.ipa`) `Ipa.add` declared.
///
/// `zigbuildx ipa <out> --name= --identifier= --version= --build= --platform=
/// --min= --exe= [--file=<name>=<path>]... [--plist-extra=] [--assets=
/// [--app-icon=]] [--sign [--certificate= --key=] [--profile=]
/// [--entitlements=] [--store= [--development]]] [--ipa [--upload]]` writes `<out>/<name>.app` and, with `--ipa`,
/// `<out>/<name>.ipa`. Apple's tools do what only they can: `actool`,
/// `security cms` (a profile's contents), `PlistBuddy` and `ditto`.
/// zigcodesign signs in process, in the signing tool (`src/signing_tool.zig`),
/// which hands its signer to `commandWith`; the plain tool has none.
pub const IpaRun = struct {
    const Self = @This();
    /// The tool runner for Xcode's tools.
    pub const xcrun = "/usr/bin/xcrun";
    /// Reads a provisioning profile's signed contents.
    pub const security = "/usr/bin/security";
    /// Reads and merges plists.
    pub const plist_buddy = "/usr/libexec/PlistBuddy";
    /// Copies keeping modes, and zips the payload.
    pub const ditto = "/usr/bin/ditto";
    /// Reports the Mac's build.
    pub const sw_vers = "/usr/bin/sw_vers";
    /// `DTCompiler`, as Xcode's clang names itself.
    pub const compiler = "com.apple.compilers.llvm.clang.1_0";
    /// The most `--plist-extra` may hold.
    pub const max_plist_extra_bytes = 1 << 20;
    /// The usage line.
    const usage = "usage: zigbuildx ipa <out> --name= --identifier= --version= --build= --platform= --min= --exe= [--file=<name>=<path>]... [--plist-extra=] [--assets= [--app-icon=]] [--sign [--certificate= --key=] [--profile=] [--entitlements=] [--store= [--development]]] [--ipa [--upload]]";

    /// Runs `zigbuildx ipa` without a signer: an app left unsigned.
    ///
    /// - `process_init`: The process's allocator and IO.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: The errors of `commandWith`.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        return Self.commandWith(process_init, args, null);
    }

    /// Runs `zigbuildx ipa`.
    ///
    /// - `process_init`: The process's allocator, IO and environment.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - `signer`: What signs the bundle; null in the plain tool.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.IpaFailed` with the reason logged, `error.ToolFailed` from Apple's tools; IO errors.
    pub fn commandWith(process_init: std.process.Init, args: []const [:0]const u8, signer: ?mod.IpaSigner) !void {
        const allocator = process_init.arena.allocator();
        const io = process_init.io;
        if (builtin.os.tag != .macos) {
            return Self.fail("an .ipa is built on a Mac with Xcode", .{});
        }
        const request = Self.parse(allocator, args) catch |err| switch (err) {
            error.InvalidArguments => {
                log.err("{s}", .{Self.usage});
                return err;
            },
            else => return err,
        };
        try Self.build(allocator, io, request, signer);
    }

    /// Builds the app, signs it and packs the `.ipa`, as `request` says.
    ///
    /// - `allocator`: Allocator for paths and the tools' output.
    /// - `io`: IO for the filesystem and the tools.
    /// - `request`: What to build.
    /// - `signing`: The signer; null in the plain tool, which refuses to sign.
    /// - Returns: `error.IpaFailed` with the reason logged, `error.ToolFailed` from Apple's tools; IO errors.
    fn build(allocator: std.mem.Allocator, io: std.Io, request: IpaRequest, signing: ?mod.IpaSigner) !void {
        if (request.sign and signing == null) {
            return Self.fail("this tool was built without zigcodesign, so it cannot sign", .{});
        }
        const platform = request.platform.?;
        // Before anything is built: an upload asked for and refused late would have cost a signature.
        if (Self.signingProblem(request)) |message| {
            return Self.fail("{s}", .{message});
        }
        const cwd = std.Io.Dir.cwd();
        const app = try std.Io.Dir.path.join(allocator, &.{ request.out, try allocator.print("{s}.app", .{request.name}) });
        const work = try std.Io.Dir.path.join(allocator, &.{ request.out, ".ipa-work" });
        try cwd.deleteTree(io, app);
        try cwd.deleteTree(io, work);
        try cwd.createDirPath(io, app);
        try cwd.createDirPath(io, work);
        defer cwd.deleteTree(io, work) catch |err| log.warn("cannot remove {s} [{any}]", .{ work, err });

        try zigbuildx.core.Process.run(allocator, io, &.{ ditto, request.exe, try std.Io.Dir.path.join(allocator, &.{ app, request.name }) });
        for (request.files.items) |file| {
            const split = std.mem.findScalar(u8, file, '=') orelse return Self.fail("--file={s} names no path", .{file});
            try zigbuildx.core.Process.run(allocator, io, &.{ ditto, file[split + 1 ..], try std.Io.Dir.path.join(allocator, &.{ app, file[0..split] }) });
        }
        const extra = if (request.plist_extra.len == 0) "" else try cwd.readFileAlloc(io, request.plist_extra, allocator, std.Io.Limit.limited(Self.max_plist_extra_bytes));
        const toolchain = try Self.readToolchain(allocator, io, platform);
        const plist = try std.Io.Dir.path.join(allocator, &.{ app, "Info.plist" });
        try cwd.writeFile(io, .{ .sub_path = plist, .data = try Self.plistText(allocator, request, toolchain, extra) });
        if (request.assets.len != 0) {
            try Self.compileAssets(allocator, io, request, app, plist, work);
        }
        if (request.sign) {
            try Self.sign(allocator, io, request, app, work, signing.?);
        }
        if (!request.ipa) {
            return;
        }
        const ipa = try Self.pack(allocator, io, request, app, work);
        if (request.upload) {
            try signing.?.upload(signing.?.context, ipa, platform);
        }
    }

    /// Reads the command line.
    ///
    /// - `allocator`: Allocator for the request's lists.
    /// - `args`: The command line after the program's path.
    /// - Returns: The request; `error.InvalidArguments` when an argument is unknown or a required one missing; allocation errors.
    fn parse(allocator: std.mem.Allocator, args: []const [:0]const u8) !IpaRequest {
        if (args.len < 2) {
            return error.InvalidArguments;
        }
        var request: IpaRequest = .{ .out = args[1] };
        for (args[2..]) |arg| {
            if (std.mem.eql(u8, arg, "--ipa")) {
                request.ipa = true;
                continue;
            }
            if (std.mem.eql(u8, arg, "--sign")) {
                request.sign = true;
                continue;
            }
            if (std.mem.eql(u8, arg, "--upload")) {
                request.upload = true;
                continue;
            }
            if (std.mem.eql(u8, arg, "--development")) {
                request.development = true;
                continue;
            }
            const split = std.mem.findScalar(u8, arg, '=') orelse return error.InvalidArguments;
            const key = arg[0..split];
            const value = arg[split + 1 ..];
            if (std.mem.eql(u8, key, "--file")) {
                try request.files.append(allocator, value);
            } else if (std.mem.eql(u8, key, "--platform")) {
                request.platform = std.meta.stringToEnum(mod.IpaPlatform, value) orelse return error.InvalidArguments;
            } else {
                const slot = Self.field(&request, key) orelse return error.InvalidArguments;
                slot.* = value;
            }
        }
        if (request.name.len == 0 or request.identifier.len == 0 or request.version.len == 0 or request.build.len == 0 or request.platform == null or request.min.len == 0 or request.exe.len == 0) {
            return error.InvalidArguments;
        }
        return request;
    }

    /// Returns the request's field an option sets.
    ///
    /// - `request`: The request.
    /// - `key`: The option, `--name` and the like.
    /// - Returns: The field, or null for an unknown option.
    fn field(request: *IpaRequest, key: []const u8) ?*[]const u8 {
        if (std.mem.eql(u8, key, "--name")) {
            return &request.name;
        }
        if (std.mem.eql(u8, key, "--identifier")) {
            return &request.identifier;
        }
        if (std.mem.eql(u8, key, "--version")) {
            return &request.version;
        }
        if (std.mem.eql(u8, key, "--build")) {
            return &request.build;
        }
        if (std.mem.eql(u8, key, "--min")) {
            return &request.min;
        }
        if (std.mem.eql(u8, key, "--exe")) {
            return &request.exe;
        }
        if (std.mem.eql(u8, key, "--plist-extra")) {
            return &request.plist_extra;
        }
        if (std.mem.eql(u8, key, "--assets")) {
            return &request.assets;
        }
        if (std.mem.eql(u8, key, "--app-icon")) {
            return &request.app_icon;
        }
        if (std.mem.eql(u8, key, "--certificate")) {
            return &request.certificate;
        }
        if (std.mem.eql(u8, key, "--key")) {
            return &request.key;
        }
        if (std.mem.eql(u8, key, "--profile")) {
            return &request.profile;
        }
        if (std.mem.eql(u8, key, "--entitlements")) {
            return &request.entitlements;
        }
        if (std.mem.eql(u8, key, "--store")) {
            return &request.store;
        }
        return null;
    }

    /// Reads the SDK's, Xcode's and the Mac's versions from their tools.
    ///
    /// - `allocator`: Allocator for the tools' output.
    /// - `io`: IO for the tools.
    /// - `platform`: The platform whose SDK is read.
    /// - Returns: The versions; `error.ToolFailed` from a tool, `error.IpaFailed` when Xcode's version does not read.
    fn readToolchain(allocator: std.mem.Allocator, io: std.Io, platform: mod.IpaPlatform) !IpaToolchain {
        const sdk = platform.sdkName();
        const xcode_text = try zigbuildx.core.Process.output(allocator, io, &.{ xcrun, "xcodebuild", "-version" });
        const xcode = Self.xcodeVersions(allocator, xcode_text) catch return Self.fail("xcodebuild -version did not read: {s}", .{xcode_text});
        return IpaToolchain{
            .sdk_version = try zigbuildx.core.Process.output(allocator, io, &.{ xcrun, "--sdk", sdk, "--show-sdk-version" }),
            .sdk_build = try zigbuildx.core.Process.output(allocator, io, &.{ xcrun, "--sdk", sdk, "--show-sdk-build-version" }),
            .xcode = xcode[0],
            .xcode_build = xcode[1],
            .machine_build = try zigbuildx.core.Process.output(allocator, io, &.{ sw_vers, "-buildVersion" }),
        };
    }

    /// Reads `xcodebuild -version`'s output into `DTXcode` and `DTXcodeBuild`.
    ///
    /// - `allocator`: Owns `DTXcode`.
    /// - `text`: The output (`Xcode 27.0\nBuild version 27A5218d`).
    /// - Returns: `DTXcode` (`2700`) and the build; `error.InvalidXcodeVersion` when it does not read.
    fn xcodeVersions(allocator: std.mem.Allocator, text: []const u8) ![2][]const u8 {
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        const first = lines.next() orelse return error.InvalidXcodeVersion;
        const second = lines.next() orelse return error.InvalidXcodeVersion;
        const version_prefix = "Xcode ";
        const build_prefix = "Build version ";
        if (!std.mem.startsWith(u8, first, version_prefix) or !std.mem.startsWith(u8, second, build_prefix)) {
            return error.InvalidXcodeVersion;
        }
        var numbers = std.mem.splitScalar(u8, std.mem.trim(u8, first[version_prefix.len..], " "), '.');
        var parts = [3]u32{ 0, 0, 0 };
        var count: usize = 0;
        while (numbers.next()) |number| : (count += 1) {
            if (count == parts.len) {
                return error.InvalidXcodeVersion;
            }
            parts[count] = std.fmt.parseInt(u32, number, 10) catch return error.InvalidXcodeVersion;
        }
        // Xcode's own form: major, then one digit each for minor and patch (`16.4` gives `1640`).
        const code = try allocator.print("{d}{d}{d}", .{ parts[0], @min(parts[1], 9), @min(parts[2], 9) });
        return .{ code, std.mem.trim(u8, second[build_prefix.len..], " ") };
    }

    /// Returns the bundle's `Info.plist`, with the keys Xcode writes for the platform and its toolchain.
    ///
    /// - `allocator`: Owns the text.
    /// - `request`: The app.
    /// - `toolchain`: The SDK's and Xcode's versions.
    /// - `extra`: Raw `<key>` lines for the end of the dictionary.
    /// - Returns: The plist's XML; allocation errors.
    fn plistText(allocator: std.mem.Allocator, request: IpaRequest, toolchain: IpaToolchain, extra: []const u8) ![]u8 {
        const platform = request.platform.?;
        const name = try zigbuildx.platform.App.xmlEscaped(allocator, request.name);
        return allocator.print(
            \\<?xml version="1.0" encoding="UTF-8"?>
            \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            \\<plist version="1.0">
            \\<dict>
            \\    <key>BuildMachineOSBuild</key><string>{[machine]s}</string>
            \\    <key>CFBundleDevelopmentRegion</key><string>en</string>
            \\    <key>CFBundleDisplayName</key><string>{[name]s}</string>
            \\    <key>CFBundleExecutable</key><string>{[name]s}</string>
            \\    <key>CFBundleIdentifier</key><string>{[identifier]s}</string>
            \\    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
            \\    <key>CFBundleName</key><string>{[name]s}</string>
            \\    <key>CFBundlePackageType</key><string>APPL</string>
            \\    <key>CFBundleShortVersionString</key><string>{[version]s}</string>
            \\    <key>CFBundleSupportedPlatforms</key><array><string>{[bundle_platform]s}</string></array>
            \\    <key>CFBundleVersion</key><string>{[build]s}</string>
            \\    <key>DTCompiler</key><string>{[compiler]s}</string>
            \\    <key>DTPlatformBuild</key><string>{[sdk_build]s}</string>
            \\    <key>DTPlatformName</key><string>{[sdk]s}</string>
            \\    <key>DTPlatformVersion</key><string>{[sdk_version]s}</string>
            \\    <key>DTSDKBuild</key><string>{[sdk_build]s}</string>
            \\    <key>DTSDKName</key><string>{[sdk]s}{[sdk_version]s}</string>
            \\    <key>DTXcode</key><string>{[xcode]s}</string>
            \\    <key>DTXcodeBuild</key><string>{[xcode_build]s}</string>
            \\    <key>MinimumOSVersion</key><string>{[min]s}</string>
            \\    <key>UIDeviceFamily</key><array>{[families]s}</array>
            \\{[platform_keys]s}{[extra]s}</dict>
            \\</plist>
            \\
        , .{
            .machine = toolchain.machine_build,
            .name = name,
            .identifier = try zigbuildx.platform.App.xmlEscaped(allocator, request.identifier),
            .version = request.version,
            .bundle_platform = platform.bundlePlatform(),
            .build = request.build,
            .compiler = compiler,
            .sdk_build = toolchain.sdk_build,
            .sdk = platform.sdkName(),
            .sdk_version = toolchain.sdk_version,
            .xcode = toolchain.xcode,
            .xcode_build = toolchain.xcode_build,
            .min = request.min,
            .families = platform.deviceFamilies(),
            .platform_keys = platform.plistKeys(),
            .extra = try zigbuildx.platform.App.lineTerminated(allocator, extra),
        });
    }

    /// Compiles the asset catalog into the bundle and merges its icon keys into `Info.plist`.
    ///
    /// - `allocator`: Allocator for paths and the tools' output.
    /// - `io`: IO for the tools.
    /// - `request`: The app.
    /// - `app`: The bundle.
    /// - `plist`: Its `Info.plist`.
    /// - `work`: A scratch folder.
    /// - Returns: `error.ToolFailed` from `actool` or `PlistBuddy`; allocation errors.
    fn compileAssets(allocator: std.mem.Allocator, io: std.Io, request: IpaRequest, app: []const u8, plist: []const u8, work: []const u8) !void {
        const platform = request.platform.?;
        const partial = try std.Io.Dir.path.join(allocator, &.{ work, "assets.plist" });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(allocator, &.{ xcrun, "actool", request.assets, "--compile", app, "--platform", platform.sdkName(), "--minimum-deployment-target", request.min, "--output-partial-info-plist", partial, "--errors", "--warnings" });
        if (request.app_icon.len != 0) {
            try argv.appendSlice(allocator, &.{ "--app-icon", request.app_icon });
        }
        for (platform.assetDevices()) |device| {
            try argv.appendSlice(allocator, &.{ "--target-device", device });
        }
        try zigbuildx.core.Process.run(allocator, io, argv.items);
        try zigbuildx.core.Process.run(allocator, io, &.{ plist_buddy, "-c", try allocator.print("Merge {s}", .{try Self.plistBuddyEscaped(allocator, partial)}), plist });
    }

    /// Embeds the profile and signs the bundle: with the identity, else ad hoc.
    ///
    /// - `allocator`: Allocator for paths and the tools' output.
    /// - `io`: IO for the filesystem and the tools.
    /// - `request`: The app and how to sign it.
    /// - `app`: The bundle.
    /// - `work`: A scratch folder.
    /// - `signing`: The signer.
    /// - Returns: `error.IpaFailed` when the profile is for another app or the signer fails, `error.ToolFailed` from a tool; IO errors.
    fn sign(allocator: std.mem.Allocator, io: std.Io, request: IpaRequest, app: []const u8, work: []const u8, signing: mod.IpaSigner) !void {
        var entitlements = request.entitlements;
        var team: []const u8 = "";
        if (request.profile.len != 0) {
            const decoded = try std.Io.Dir.path.join(allocator, &.{ work, "profile.plist" });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = decoded, .data = try zigbuildx.core.Process.output(allocator, io, &.{ security, "cms", "-D", "-i", request.profile }) });
            const app_id = try zigbuildx.core.Process.output(allocator, io, &.{ plist_buddy, "-c", "Print :Entitlements:application-identifier", decoded });
            team = try zigbuildx.core.Process.output(allocator, io, &.{ plist_buddy, "-c", "Print :TeamIdentifier:0", decoded });
            if (!Self.profileCovers(app_id, team, request.identifier)) {
                return Self.fail("{s}: the profile is for {s}, not {s}.{s}", .{ request.profile, app_id, team, request.identifier });
            }
            try zigbuildx.core.Process.run(allocator, io, &.{ ditto, request.profile, try std.Io.Dir.path.join(allocator, &.{ app, "embedded.mobileprovision" }) });
            if (entitlements.len == 0) {
                entitlements = try std.Io.Dir.path.join(allocator, &.{ work, "entitlements.plist" });
                const profile_entitlements = try zigbuildx.core.Process.output(allocator, io, &.{ plist_buddy, "-x", "-c", "Print :Entitlements", decoded });
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = entitlements, .data = try Self.boundEntitlements(allocator, profile_entitlements, app_id, team, request.identifier) });
            }
        }
        // From the store, zigcodesign reads the identity and embeds the app's profile, or fails:
        // a build that needs an identity is never signed ad hoc. Ad hoc reads neither store nor token.
        try signing.sign(signing.context, .{
            .app = app,
            .identifier = request.identifier,
            .certificate = request.certificate,
            .key = request.key,
            .profile = request.profile,
            .entitlements = entitlements,
            .team = team,
            .work = work,
            .store = request.store,
            .development = request.development,
            .upload = request.upload,
        });
    }

    /// Zips `Payload/<name>.app` into `<name>.ipa`.
    ///
    /// - `allocator`: Allocator for paths and the tools' output.
    /// - `io`: IO for the filesystem and the tools.
    /// - `request`: The app.
    /// - `app`: The signed bundle.
    /// - `work`: A scratch folder.
    /// - Returns: The `.ipa`; `error.ToolFailed` from `ditto`; IO errors.
    fn pack(allocator: std.mem.Allocator, io: std.Io, request: IpaRequest, app: []const u8, work: []const u8) ![]const u8 {
        const payload = try std.Io.Dir.path.join(allocator, &.{ work, "Payload" });
        try zigbuildx.core.Process.run(allocator, io, &.{ ditto, app, try std.Io.Dir.path.join(allocator, &.{ payload, std.Io.Dir.path.basename(app) }) });
        const ipa = try std.Io.Dir.path.join(allocator, &.{ request.out, try allocator.print("{s}.ipa", .{request.name}) });
        std.Io.Dir.cwd().deleteFile(io, ipa) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        // No resource forks or `__MACOSX`: an `.ipa` is the payload alone.
        try zigbuildx.core.Process.run(allocator, io, &.{ ditto, "-c", "-k", "--norsrc", "--keepParent", payload, ipa });
        return ipa;
    }

    /// Describes what is wrong with a tool run's signing options, as `Ipa.problem` does for the build API.
    ///
    /// - `request`: The app.
    /// - Returns: The message, or null when the options agree.
    fn signingProblem(request: IpaRequest) ?[]const u8 {
        if ((request.certificate.len == 0) != (request.key.len == 0)) {
            return "an identity needs both --certificate and --key";
        }
        const identified = request.certificate.len != 0 or request.store.len != 0;
        if (identified and request.platform.?.isSimulator()) {
            return "a Simulator build is signed ad hoc, never with an identity";
        }
        if (request.profile.len != 0 and !identified) {
            return "--profile needs the identity it was made for, --certificate and --key";
        }
        if (request.development and request.store.len == 0) {
            return "--development names the store's development identity, so it needs --store";
        }
        if (request.ipa and !(request.sign and identified)) {
            return "--ipa packs an app signed with an identity (--sign), never one unsigned or signed ad hoc";
        }
        if (request.ipa and !request.platform.?.packsIpa()) {
            return "--ipa packs an iOS or tvOS app; a watch installs the .app";
        }
        if (request.upload and (!request.sign or !request.ipa or request.store.len == 0)) {
            return "--upload needs --sign, --ipa and --store, whose App Store Connect key it uploads with";
        }
        if (request.upload and request.development) {
            return "--upload takes an app signed for the App Store, never --development";
        }
        if (request.store.len == 0) {
            return null;
        }
        if (request.certificate.len != 0 or request.key.len != 0 or request.profile.len != 0) {
            return "--store takes no --certificate, --key or --profile; they are read from it";
        }
        if (request.entitlements.len == 0) {
            return "--store needs --entitlements; the profile's are never signed in from the store";
        }
        if (request.platform.? == .watchos and !request.development) {
            return "--store signs a watch's app with --development alone: a watch installs none signed for the App Store";
        }
        return null;
    }

    /// Reports whether a profile's application identifier covers the app.
    ///
    /// - `app_id`: The profile's `application-identifier` (`TEAM.com.example.app`, or a wildcard `TEAM.*`).
    /// - `team`: The profile's team.
    /// - `identifier`: The app's bundle identifier.
    /// - Returns: `true` when the profile signs this app.
    fn profileCovers(app_id: []const u8, team: []const u8, identifier: []const u8) bool {
        if (!std.mem.startsWith(u8, app_id, team) or app_id.len <= team.len or app_id[team.len] != '.') {
            return false;
        }
        const pattern = app_id[team.len + 1 ..];
        if (std.mem.endsWith(u8, pattern, "*")) {
            return std.mem.startsWith(u8, identifier, pattern[0 .. pattern.len - 1]);
        }
        return std.mem.eql(u8, pattern, identifier);
    }

    /// Returns a profile's entitlements with a wildcard application identifier (`TEAM.*`) made the app's own, wherever it appears.
    ///
    /// - `allocator`: Owns the result.
    /// - `xml`: The profile's `Entitlements`, as a plist.
    /// - `app_id`: The profile's `application-identifier`.
    /// - `team`: The profile's team.
    /// - `identifier`: The app's bundle identifier.
    /// - Returns: The entitlements; allocation errors.
    fn boundEntitlements(allocator: std.mem.Allocator, xml: []const u8, app_id: []const u8, team: []const u8, identifier: []const u8) ![]const u8 {
        if (!std.mem.endsWith(u8, app_id, "*")) {
            return xml;
        }
        const wildcard = try allocator.print("<string>{s}</string>", .{try zigbuildx.platform.App.xmlEscaped(allocator, app_id)});
        const bound = try allocator.print("<string>{s}.{s}</string>", .{ try zigbuildx.platform.App.xmlEscaped(allocator, team), try zigbuildx.platform.App.xmlEscaped(allocator, identifier) });
        return std.mem.replaceOwned(u8, allocator, xml, wildcard, bound);
    }

    /// Returns a path as one `PlistBuddy` command argument: white space, quotes and backslashes escaped.
    ///
    /// - `allocator`: Owns the result.
    /// - `path`: The path.
    /// - Returns: The escaped path; allocation errors.
    fn plistBuddyEscaped(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
        var escaped: std.ArrayList(u8) = .empty;
        errdefer escaped.deinit(allocator);
        for (path) |c| {
            if (std.mem.findScalar(u8, " \t\"'\\", c) != null) {
                try escaped.append(allocator, '\\');
            }
            try escaped.append(allocator, c);
        }
        return escaped.toOwnedSlice(allocator);
    }

    /// Logs why the `.ipa` cannot be built.
    ///
    /// - `format`: The message's format.
    /// - `args`: Its arguments.
    /// - Returns: `error.IpaFailed`.
    fn fail(comptime format: []const u8, args: anytype) error{IpaFailed} {
        log.err(format, args);
        return error.IpaFailed;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// The toolchain the plist tests write.
const TestToolchain = struct {
    const Self = @This();

    /// Returns the versions the plist tests write, as if read from the tools.
    ///
    /// - Returns: The versions.
    fn init() IpaToolchain {
        return IpaToolchain{
            .sdk_version = "26.2",
            .sdk_build = "23K50",
            .xcode = "2700",
            .xcode_build = "27A5218d",
            .machine_build = "25C56",
        };
    }
};

test "parse reads every option and refuses an unknown one or a missing one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const request = try IpaRun.parse(allocator, &.{ "ipa", "out", "--name=Hello", "--identifier=com.example.hello", "--version=1.2.0", "--build=202612031200", "--platform=appletvos", "--min=26.0", "--exe=bin/Hello", "--file=a.m3u=x/a.m3u", "--file=b.txt=y/b.txt", "--sign", "--ipa" });
    try std.testing.expectEqualStrings("Hello", request.name);
    try std.testing.expectEqual(mod.IpaPlatform.appletvos, request.platform.?);
    try std.testing.expectEqual(@as(usize, 2), request.files.items.len);
    try std.testing.expectEqualStrings("a.m3u=x/a.m3u", request.files.items[0]);
    try std.testing.expect(request.ipa);
    try std.testing.expect(request.sign and request.store.len == 0 and !request.development);
    const stored = try IpaRun.parse(allocator, &.{ "ipa", "out", "--name=Hello", "--identifier=com.example.hello", "--version=1.2.0", "--build=1", "--platform=appletvos", "--min=26.0", "--exe=bin/Hello", "--sign", "--store=../a=b/team.zsec", "--development" });
    try std.testing.expectEqualStrings("../a=b/team.zsec", stored.store);
    try std.testing.expect(stored.development);
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(stored).?, "needs --entitlements") != null);
    var checked = stored;
    checked.entitlements = "app.entitlements";
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked.platform = .watchos;
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked.development = false;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "--development alone") != null);
    checked.platform = stored.platform;
    checked.development = stored.development;
    checked.profile = "a.mobileprovision";
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "takes no") != null);
    checked = stored;
    checked.store = "";
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "needs --store") != null);
    checked.development = false;
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked.upload = true;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "--upload needs") != null);
    checked = stored;
    checked.entitlements = "app.entitlements";
    checked.ipa = true;
    checked.upload = true;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "never --development") != null);
    checked.development = false;
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked = stored;
    checked.store = "";
    checked.development = false;
    checked.ipa = true;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "never one unsigned or signed ad hoc") != null);
    checked.ipa = false;
    checked.profile = "a.mobileprovision";
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "needs the identity") != null);
    checked.certificate = "cert.cer";
    checked.key = "key.pem";
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked.platform = .watchos;
    try std.testing.expectEqual(null, IpaRun.signingProblem(checked));
    checked.ipa = true;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "a watch installs the .app") != null);
    // Without `--sign` the identity is never used, so nothing is packed for any platform.
    checked.sign = false;
    for (std.enums.values(mod.IpaPlatform)) |platform| {
        checked.platform = platform;
        try std.testing.expect(IpaRun.signingProblem(checked) != null);
    }
    checked.sign = true;
    checked.ipa = false;
    checked.platform = .appletvsimulator;
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "Simulator build is signed ad hoc") != null);
    checked.key = "";
    try std.testing.expect(std.mem.find(u8, IpaRun.signingProblem(checked).?, "both --certificate and --key") != null);
    try std.testing.expectError(error.InvalidArguments, IpaRun.parse(allocator, &.{ "ipa", "out", "--colour=red" }));
    try std.testing.expectError(error.InvalidArguments, IpaRun.parse(allocator, &.{ "ipa", "out", "--name=Hello" }));
    try std.testing.expectError(error.InvalidArguments, IpaRun.parse(allocator, &.{ "ipa", "out", "--name=Hello", "--identifier=a.b", "--version=1", "--build=1", "--platform=xros", "--min=1.0", "--exe=x" }));
}

test "xcodeVersions writes DTXcode as Xcode does" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const versions = try IpaRun.xcodeVersions(allocator, "Xcode 27.0\nBuild version 27A5218d\n");
    try std.testing.expectEqualStrings("2700", versions[0]);
    try std.testing.expectEqualStrings("27A5218d", versions[1]);
    try std.testing.expectEqualStrings("1641", (try IpaRun.xcodeVersions(allocator, "Xcode 16.4.1\nBuild version 16F7\n"))[0]);
    try std.testing.expectError(error.InvalidXcodeVersion, IpaRun.xcodeVersions(allocator, "nothing"));
}

test "plistText writes Xcode's keys, the platform's, and the extra lines inside the dictionary" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const request: IpaRequest = .{
        .out = "out",
        .name = "Hi & Bye",
        .identifier = "com.example.hello",
        .version = "1.2.0",
        .build = "202612031200",
        .platform = .appletvos,
        .min = "26.0",
        .exe = "x",
    };
    const text = try IpaRun.plistText(allocator, request, TestToolchain.init(), "    <key>NSAppTransportSecurity</key><dict/>");
    for ([_][]const u8{
        "<key>CFBundleExecutable</key><string>Hi &amp; Bye</string>",
        "<key>CFBundleSupportedPlatforms</key><array><string>AppleTVOS</string></array>",
        "<key>CFBundleVersion</key><string>202612031200</string>",
        "<key>DTSDKName</key><string>appletvos26.2</string>",
        "<key>DTXcode</key><string>2700</string>",
        "<key>MinimumOSVersion</key><string>26.0</string>",
        "<key>UIDeviceFamily</key><array><integer>3</integer></array>",
        "<key>UILaunchScreen</key><dict/>\n    <key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>\n    <key>NSAppTransportSecurity",
    }) |line| {
        try std.testing.expect(std.mem.find(u8, text, line) != null);
    }
    try std.testing.expect(std.mem.endsWith(u8, text, "    <key>NSAppTransportSecurity</key><dict/>\n</dict>\n</plist>\n"));

    // A watch's app says it is one of its own, and has no launch screen.
    var watch = request;
    watch.platform = .watchsimulator;
    const watch_text = try IpaRun.plistText(allocator, watch, TestToolchain.init(), "");
    try std.testing.expect(std.mem.endsWith(u8, watch_text, "<array><integer>4</integer></array>\n    <key>WKApplication</key><true/>\n    <key>WKWatchOnly</key><true/>\n</dict>\n</plist>\n"));
    try std.testing.expect(std.mem.find(u8, watch_text, "UILaunchScreen") == null);
}

test "profileCovers matches the app's identifier, or a wildcard, for the profile's team" {
    try std.testing.expect(IpaRun.profileCovers("ABCDE12345.com.example.hello", "ABCDE12345", "com.example.hello"));
    try std.testing.expect(IpaRun.profileCovers("ABCDE12345.*", "ABCDE12345", "com.example.hello"));
    try std.testing.expect(IpaRun.profileCovers("ABCDE12345.com.example.*", "ABCDE12345", "com.example.hello"));
    try std.testing.expect(!IpaRun.profileCovers("ABCDE12345.com.example.other", "ABCDE12345", "com.example.hello"));
    try std.testing.expect(!IpaRun.profileCovers("ZZZZZ99999.com.example.hello", "ABCDE12345", "com.example.hello"));
}

test "build lays out an unsigned bundle with its Info.plist and files" {
    if (builtin.os.tag != .macos) {
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    // Needs Xcode's tvOS SDK; a Mac without it skips.
    // Spawned directly: a failure through `Process` logs an error, which fails the test.
    const sdk = std.process.run(allocator, io, .{ .argv = &.{ IpaRun.xcrun, "--sdk", "appletvsimulator", "--show-sdk-version" } }) catch return error.SkipZigTest;
    if (sdk.term != .exited or sdk.term.exited != 0) {
        return error.SkipZigTest;
    }
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    try tmp.dir.writeFile(io, .{ .sub_path = "Hello", .data = "#!/bin/sh\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "public.m3u", .data = "#EXTM3U\n" });
    var request: IpaRequest = .{
        .out = try std.Io.Dir.path.join(allocator, &.{ root, "out" }),
        .name = "Hello",
        .identifier = "com.example.hello",
        .version = "1.2.0",
        .build = "1",
        .platform = .appletvsimulator,
        .min = "26.0",
        .exe = try std.Io.Dir.path.join(allocator, &.{ root, "Hello" }),
    };
    try request.files.append(allocator, try allocator.print("public.m3u={s}", .{try std.Io.Dir.path.join(allocator, &.{ root, "public.m3u" })}));
    try IpaRun.build(allocator, io, request, null);
    const plist = try tmp.dir.readFileAlloc(io, "out/Hello.app/Info.plist", allocator, std.Io.Limit.limited(1 << 16));
    try std.testing.expect(std.mem.find(u8, plist, "<key>DTPlatformName</key><string>appletvsimulator</string>") != null);
    _ = try tmp.dir.statFile(io, "out/Hello.app/Hello", .{});
    _ = try tmp.dir.statFile(io, "out/Hello.app/public.m3u", .{});
    // The scratch folder goes once the bundle is built.
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "out/.ipa-work", .{}));
}

test "boundEntitlements binds a wildcard profile's identifier to the app" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const xml = "<key>application-identifier</key>\n\t<string>ABCDE12345.*</string>\n\t<key>keychain-access-groups</key>\n\t<array>\n\t\t<string>ABCDE12345.*</string>\n\t</array>";
    const bound = try IpaRun.boundEntitlements(allocator, xml, "ABCDE12345.*", "ABCDE12345", "com.example.hello");
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bound, "<string>ABCDE12345.com.example.hello</string>"));
    try std.testing.expect(std.mem.find(u8, bound, "*") == null);
    const exact = "<string>ABCDE12345.com.example.hello</string>";
    try std.testing.expectEqualStrings(exact, try IpaRun.boundEntitlements(allocator, exact, "ABCDE12345.com.example.hello", "ABCDE12345", "com.example.hello"));
}

test "plistBuddyEscaped keeps a path with spaces and quotes one argument" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("/Volumes/Macintosh\\ HD/a\\\"b\\'c\\\\d", try IpaRun.plistBuddyEscaped(arena.allocator(), "/Volumes/Macintosh HD/a\"b'c\\d"));
}
