const std = @import("std");
const mod = @import("module.zig");

/// Finds the build artifact of zigbuildx's own program, `Tool`, for a consumer's build graph.
///
/// `Tool` is the program, run by `Run` steps while the build runs; this is
/// what a consumer's `build()` asks for it with, while the graph is declared.
/// Since Zig 0.17 a step cannot run code of its own, so work that must happen
/// while the build runs (listing worktrees, pinning zigbuildx, patching docs) is
/// done by the program, which also behaves the same on every host and needs
/// no shell tools. It is built for the build host, never the target:
/// zigbuildx's `build.zig` declares it, and a consumer's build compiles and
/// caches it like any other artifact.
pub const ToolArtifact = struct {
    const Self = @This();

    /// The executable's name, and the artifact name `build.zig` installs it under.
    pub const name = "zigbuildx";
    /// The signing tool's name and artifact name: the `ipa`, `authenticode`, `developer-id` and `pkg` commands with zigcodesign linked in.
    pub const signing_name = "zigbuildx-signing";
    /// The signing tool's command that signs a copy of itself with the hardened runtime.
    pub const harden_command = "harden";
    /// The option of zigbuildx's own `build.zig` naming the folder zigcodesign's checkouts are in, which declares the signing tool.
    pub const signing_checkouts_option = "signing-checkouts";
    /// The device tool's name and artifact name: the `install` command with zigcoredevice linked in.
    pub const device_name = "zigbuildx-device";
    /// The option of zigbuildx's own `build.zig` naming the folder zigcoredevice's checkout is in, which declares the device tool.
    pub const device_checkouts_option = "device-checkouts";

    /// Returns the host tool of the zigbuildx package this code belongs to, whatever the consumer named it.
    ///
    /// - `b`: The build graph of a package that depends on zigbuildx.
    /// - Returns: The executable; panics when `b`'s package does not depend on this zigbuildx.
    pub fn add(b: *std.Build) *std.Build.Step.Compile {
        return Self.artifact(b, Self.name, .{});
    }

    /// Runs the signing tool of the zigbuildx package this code belongs to, with zigcodesign linked in.
    ///
    /// - `b`: The build graph of a package that depends on zigbuildx.
    /// - `checkouts`: The folder zigcodesign and what it imports are checked out in, absolute.
    /// - Returns: The step, with no arguments yet; panics as `add` does.
    pub fn addSigning(b: *std.Build, checkouts: []const u8) *std.Build.Step.Run {
        const tool = Self.artifact(b, Self.signing_name, .{ .@"signing-checkouts" = checkouts });
        if (b.graph.host.result.os.tag != .macos) {
            return b.addRunArtifact(tool);
        }
        // On a Mac what runs is a copy the tool signed itself, with the hardened runtime: the keychain hands it a token, and
        // without that runtime any program could load code into it (`DYLD_INSERT_LIBRARIES`) and be taken for it. The copy is
        // the same file in every project, as the tool is.
        const harden = b.addRunArtifact(tool);
        harden.setName("harden " ++ Self.signing_name);
        harden.addArg(Self.harden_command);
        harden.addArtifactArg2(tool, .{});
        // The file's name is what Touch ID's prompt and the keychain's dialog call it.
        const hardened = harden.addOutputFileArg2(Self.signing_name, .{});
        const run = std.Build.Step.Run.create(b, Self.signing_name);
        run.addFileArg2(hardened, .{});
        return run;
    }

    /// Runs the device tool of the zigbuildx package this code belongs to, with zigcoredevice linked in.
    ///
    /// - `b`: The build graph of a package that depends on zigbuildx.
    /// - `checkouts`: The folder zigcoredevice is checked out in, absolute.
    /// - Returns: The step, with no arguments yet; panics as `add` does.
    pub fn addDevice(b: *std.Build, checkouts: []const u8) *std.Build.Step.Run {
        return b.addRunArtifact(Self.artifact(b, Self.device_name, .{ .@"device-checkouts" = checkouts }));
    }

    /// Names this zigbuildx among the root package's own dependencies.
    ///
    /// - Returns: The field `build.zig.zon` gives it, or null when the root does not list it itself.
    pub fn dependencyName() ?[]const u8 {
        const root = @import("root");
        if (comptime !@hasDecl(root, "dependencies")) {
            return null;
        }
        inline for (root.dependencies.root_deps) |dep| {
            if (comptime Self.isSelf(@field(root.dependencies.packages, dep[1]))) {
                return dep[0];
            }
        }
        return null;
    }

    /// Returns an artifact of this zigbuildx, built with `options`.
    ///
    /// - `b`: The build graph of a package that depends on zigbuildx.
    /// - `artifact_name`: The artifact.
    /// - `options`: zigbuildx's own build options.
    /// - Returns: The executable; panics when `b`'s package does not depend on this zigbuildx.
    fn artifact(b: *std.Build, artifact_name: []const u8, options: anytype) *std.Build.Step.Compile {
        const root = @import("root");
        if (comptime !@hasDecl(root, "dependencies")) {
            @panic("ToolArtifact.add runs only in a build runner");
        }
        // By identity, not name: two packages in one build may each depend on a different zigbuildx.
        inline for (@typeInfo(root.dependencies.packages).@"struct".decl_names) |decl_name| {
            const package = @field(root.dependencies.packages, decl_name);
            if (comptime Self.isSelf(package)) {
                return b.dependencyFromBuildZig(package.build_zig, options).artifact(artifact_name);
            }
        }
        @panic("zigbuildx is not among the build's packages");
    }

    /// Reports whether `package`, an entry of the build runner's package table, is this zigbuildx.
    ///
    /// - `package`: The entry.
    /// - Returns: `true` when its `build.zig` re-exports this module's `Deps`.
    fn isSelf(comptime package: type) bool {
        if (!@hasDecl(package, "build_zig")) {
            return false;
        }
        const build_zig = package.build_zig;
        return @hasDecl(build_zig, "Deps") and @TypeOf(build_zig.Deps) == type and build_zig.Deps == mod.Deps;
    }
};
