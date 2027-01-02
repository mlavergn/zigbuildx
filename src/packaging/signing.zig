const std = @import("std");
const zigbuildx = @import("../module.zig");

/// The checkouts, each a sibling of the package (`../zigcodesign`), named as
/// the module it holds is imported: zigcodesign, then the packages it imports.
const SigningCheckout = enum {
    const Self = @This();

    /// What signs: the module the signing tool links.
    zigcodesign,
    /// Keys, certificates and their encodings.
    zigcrypto,
    /// The stores identities and tokens are kept in.
    zigsecrets,
    /// Where a store's bytes are kept.
    zigstorage,
};

/// Runs zigbuildx's signing tool, and makes the module it links: zigcodesign's,
/// from its source and what it imports, checked out beside the package being
/// built. Each module gets what its own `build.zig` gives it.
pub const Signing = struct {
    const Self = @This();
    /// The version the modules report, which only their own command lines show.
    const version = "linked by zigbuildx";

    /// Runs the signing tool, compiled from the checkouts beside the package that signs.
    ///
    /// - `b`: The build graph of the package that signs.
    /// - `name`: What is signed, to start the failure's message with.
    /// - Returns: The step, with no arguments yet; it fails, naming the checkout, while one is missing.
    pub fn addRun(b: *std.Build, name: []const u8) *std.Build.Step.Run {
        const parent = zigbuildx.core.Checkouts.folder(b) catch |err| std.process.fatal("cannot resolve the package root [{any}]", .{err});
        const need = b.fmt("{s}: signing links zigcodesign from its checkout", .{name});
        const message = zigbuildx.core.Checkouts.problem(b, parent, @typeInfo(SigningCheckout).@"enum".field_names, need) catch @panic("OOM") orelse return zigbuildx.deps.ToolArtifact.addSigning(b, parent);
        // The plain tool stands in, never run, so the caller declares its arguments and outputs either way.
        const run = b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        run.step.dependOn(&b.addFail(message).step);
        return run;
    }

    /// Makes the signing tool's root module for the build host, with zigcodesign to import.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `optimize`: How it is compiled; anything but `.debug` is stripped.
    /// - Returns: The module; errors from finding the Mac's SDK.
    pub fn addToolModule(b: *std.Build, parent: []const u8, optimize: std.lang.Optimize) !*std.Build.Module {
        const module = b.createModule(.{
            .root_source_file = b.path("src/signing_tool.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            // Debug information names the project it was built in. Without it every project's tool is the same
            // file, so the keychain, which trusts a program by its contents, asks its owner once for them all.
            .strip = if (optimize == .debug) null else true,
        });
        Self.import(module, .zigcodesign, try Self.addModule(b, parent, optimize));
        return module;
    }

    /// Makes zigcodesign's module for the build host, from the checkouts.
    ///
    /// - `b`: zigbuildx's own build graph.
    /// - `parent`: The folder the checkouts are in, absolute.
    /// - `optimize`: How it is compiled.
    /// - Returns: The module; errors from finding the Mac's SDK.
    fn addModule(b: *std.Build, parent: []const u8, optimize: std.lang.Optimize) !*std.Build.Module {
        var xcode = try zigbuildx.platform.Xcode.initFor(b, b.graph.host);
        const apple = b.graph.host.result.os.tag == .macos;
        const zigcrypto = zigbuildx.core.Checkouts.addModule(b, parent, @tagName(SigningCheckout.zigcrypto), optimize);

        const zigstorage = zigbuildx.core.Checkouts.addModule(b, parent, @tagName(SigningCheckout.zigstorage), optimize);
        const storage_options = b.addOptions();
        storage_options.addOption([]const u8, "version", Self.version);
        // Where its own tests find their fixtures; nothing else reads it.
        storage_options.addOption([]const u8, "source_root", "");
        zigstorage.addOptions("build_options", storage_options);
        if (b.graph.host.result.os.tag != .windows) {
            zigstorage.link_libc = true;
        }
        if (apple) {
            xcode.linkFramework(zigstorage, "CoreFoundation");
        }

        const zigsecrets = zigbuildx.core.Checkouts.addModule(b, parent, @tagName(SigningCheckout.zigsecrets), optimize);
        Self.import(zigsecrets, .zigcrypto, zigcrypto);
        if (apple) {
            xcode.linkFramework(zigsecrets, "Security");
            xcode.linkFramework(zigsecrets, "CoreFoundation");
            // Its `TouchId`.
            xcode.linkFramework(zigsecrets, "LocalAuthentication");
            xcode.linkFramework(zigsecrets, "Foundation");
        }

        const zigcodesign = zigbuildx.core.Checkouts.addModule(b, parent, @tagName(SigningCheckout.zigcodesign), optimize);
        const codesign_options = b.addOptions();
        codesign_options.addOption([]const u8, "version", Self.version);
        zigcodesign.addOptions("config", codesign_options);
        Self.import(zigcodesign, .zigcrypto, zigcrypto);
        Self.import(zigcodesign, .zigstorage, zigstorage);
        Self.import(zigcodesign, .zigsecrets, zigsecrets);
        return zigcodesign;
    }

    /// Lets a module import a checkout's, under its name.
    ///
    /// - `module`: The module that imports it.
    /// - `checkout`: The checkout.
    /// - `imported`: The checkout's module.
    fn import(module: *std.Build.Module, checkout: SigningCheckout, imported: *std.Build.Module) void {
        module.addImport(@tagName(checkout), imported);
    }
};
