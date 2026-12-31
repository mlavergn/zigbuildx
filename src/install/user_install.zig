const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What `UserInstall.add` installs.
pub const UserInstallOptions = struct {
    const Self = @This();
    /// The product's name in `package.zon`'s `.products`; its install type picks the directory.
    name: []const u8,
    /// The app, for an `.application`: its `.app` on macOS, its executable,
    /// desktop entry and icon on Linux, its executable elsewhere.
    app: ?zigbuildx.platform.AppBundle = null,
    /// The executable, for a `.binary`, `.login` or `.daemon`; installed under the product's name.
    exe: ?*std.Build.Step.Compile = null,

    /// Returns the executable whose target the install is for.
    ///
    /// - `self`: The options.
    /// - Returns: The app's executable, else `exe`, else null.
    fn executable(self: *const Self) ?*std.Build.Step.Compile {
        if (self.app) |app| {
            return app.exe;
        }
        return self.exe;
    }
};

/// Installs a `package.zon` product for the user running the build, in the
/// directory `Install.resolve` names, with `~`, `%LOCALAPPDATA%` and
/// `%USERPROFILE%` filled in from that user's environment.
///
/// Files are written fresh (new timestamps, each replaced atomically, so a
/// running program's file is never written over; on Windows, which refuses to
/// replace a running program's file, that file is renamed aside first), an
/// `.app` is copied beside the one there and swapped in whole, and on Linux `share/icons/hicolor` is touched, so a running
/// desktop shows a new entry and icon without restarting. Nothing is signed:
/// sign the installed copy afterwards when the platform needs it.
pub const UserInstall = struct {
    const Self = @This();
    /// The host tool's command.
    pub const command_name = "install-user";
    /// What a Linux application's entry and icon paths start with: the prefix above its `bin`.
    const linux_prefix = "../";

    /// Creates a step installing the product for this user, when it runs.
    ///
    /// - `b`: The build graph.
    /// - `options`: The product and what to install.
    /// - Returns: The step, not yet attached to any step; one that fails with the problem when there is one.
    pub fn add(b: *std.Build, options: UserInstallOptions) *std.Build.Step {
        if (options.app != null and options.exe != null) {
            return Self.failure(b, b.fmt("UserInstall: {s}: give the app or the executable, not both", .{options.name}));
        }
        const exe = options.executable() orelse return Self.failure(b, b.fmt("UserInstall: {s}: give the app or the executable to install", .{options.name}));
        const target = exe.root_module.resolved_target orelse b.graph.host;
        const found = mod.InstallLookup.find(b, .{ .name = options.name, .target = target });
        const directory = found.directory orelse return Self.failure(b, found.problem orelse "no install directory");
        const product = found.product.?;
        const os = target.result.os.tag;
        const arch = target.result.cpu.arch;
        const host = b.graph.host.result;
        // `~` is this machine's user, so the product must run on this machine.
        if (os != host.os.tag or arch != host.cpu.arch) {
            return Self.failure(b, b.fmt("{s}: installs for this user only, so build it for this machine ({t}-{t}), not {t}-{t}", .{ product.name, host.cpu.arch, host.os.tag, arch, os }));
        }
        if (product.type == .application and options.app == null) {
            return Self.failure(b, b.fmt("{s}: package.zon makes it an application, so give its app", .{product.name}));
        }
        if (product.type != .application and options.app != null) {
            return Self.failure(b, b.fmt("{s}: package.zon makes it a {t}, so give its exe, not an app", .{ product.name, product.type }));
        }
        // The layout's Linux application directory is a `bin` the entry and icon sit beside.
        if (product.type == .application and os == .linux and !std.mem.eql(u8, std.Io.Dir.path.basename(directory), "bin")) {
            return Self.failure(b, b.fmt("{s}: a Linux application installs in a bin directory, not {s}", .{ product.name, directory }));
        }
        const run = b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        run.setName(b.fmt("install {s} for this user", .{product.name}));
        // It writes outside the cache, so it runs every time it is asked for.
        run.has_side_effects = true;
        run.addArgs(&.{ Self.command_name, directory });
        const app = options.app orelse {
            Self.addExe(b, run, exe, product.name, target);
            return &run.step;
        };
        switch (os) {
            .macos => run.addDirectoryArg2(zigbuildx.platform.App.addBundle(b, app).?, .{ .prefix = b.fmt("--tree={s}.app=", .{app.name}) }),
            .linux => {
                run.addFileArg2(exe.getEmittedBin(), .{ .prefix = b.fmt("--file={s}=", .{app.linuxName(b.allocator) catch @panic("OOM")}) });
                const desktop = app.linuxDesktopPath(b.allocator) catch @panic("OOM");
                run.addFileArg2(zigbuildx.platform.App.addDesktopEntry(b, app), .{ .prefix = b.fmt("--file={s}{s}=", .{ linux_prefix, desktop }) });
                if (app.png) |png| {
                    run.addFileArg2(png, .{ .prefix = b.fmt("--file={s}{s}=", .{ linux_prefix, app.linuxIconPath(b.allocator) catch @panic("OOM") }) });
                }
                // GTK looks at its icons again only when the theme's own folder changes.
                run.addArg(b.fmt("--touch={s}{s}", .{ linux_prefix, zigbuildx.platform.App.linux_icon_theme }));
            },
            else => Self.addExe(b, run, exe, product.name, target),
        }
        return &run.step;
    }

    /// Adds the executable to the run, under the product's name, whatever the artifact is called.
    ///
    /// - `b`: The build graph.
    /// - `run`: The host tool's run.
    /// - `exe`: The executable.
    /// - `name`: The product's name.
    /// - `target`: The executable's target, for its file extension.
    fn addExe(b: *std.Build, run: *std.Build.Step.Run, exe: *std.Build.Step.Compile, name: []const u8, target: std.Build.ResolvedTarget) void {
        run.addFileArg2(exe.getEmittedBin(), .{ .prefix = b.fmt("--file={s}{s}=", .{ name, target.result.exeFileExt() }) });
    }

    /// Creates a step that fails with `message`.
    ///
    /// - `b`: The build graph.
    /// - `message`: Why nothing can be installed.
    /// - Returns: The step.
    fn failure(b: *std.Build, message: []const u8) *std.Build.Step {
        return &b.addFail(message).step;
    }
};
