const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// A file a package installs from the build, under `/usr`.
pub const PackageFile = struct {
    const Self = @This();
    /// The file.
    path: std.Build.LazyPath,
    /// Where it installs, relative to `/usr`: `share/doc/hello/README.md`.
    dest: []const u8,
    /// Whether it is installed executable (`0755`) rather than `0644`.
    executable: bool = false,
};

/// A shared library a package installs in `/usr/lib/<name>/`, beside nothing else's.
pub const PackageLibrary = struct {
    const Self = @This();
    /// The library.
    path: std.Build.LazyPath,
    /// Its file name there, the soname the programs load: `libfoo.so.1`.
    name: []const u8,
};

/// What `Package.add` packages; what the package says about itself is `package.zon`'s.
pub const PackageOptions = struct {
    const Self = @This();
    /// Programs for `/usr/bin`, each under its artifact's name; Linux only, as
    /// are `libraries` and `files` (a `.dmg` holds the app alone).
    programs: []const *std.Build.Step.Compile = &.{},
    /// Shared libraries for `/usr/lib/<name>/`; any adds the
    /// `$ORIGIN/../lib/<name>` rpath to the programs and the app.
    libraries: []const PackageLibrary = &.{},
    /// Other files, anywhere under `/usr`.
    files: []const PackageFile = &.{},
    /// A GUI app: on Linux its executable, desktop entry and icon, always under
    /// `/usr` (`linux_subdir` is for installs); on macOS the `.app` the `.dmg`
    /// holds. Its executable is not also listed in `programs`.
    app: ?zigbuildx.platform.AppBundle = null,
};

/// A file of a Linux package and the build output it comes from.
const PackageEntry = struct {
    const Self = @This();
    /// The file.
    path: std.Build.LazyPath,
    /// Where it installs, relative to `/`.
    dest: []const u8,
    /// Its permission bits.
    mode: u32,
};

/// Builds installable packages: `zig build package`.
///
/// The formats follow the target of the programs (or the app): a `.deb` and
/// an `.rpm` for Linux, a `.dmg` of the app for macOS, each installed to
/// `zig-out/package/`. Linux packages install under `/usr`, as Debian and
/// Fedora policy require: programs in `bin`, libraries in `lib/<name>`, an
/// app's desktop entry and icon under `share`, where launchers look. Both
/// are written in process on any host; a `.dmg` needs macOS's `hdiutil`.
/// What a package says about itself (name, version, summary, maintainer,
/// license, dependencies) comes from `package.zon` beside `build.zig.zon`,
/// when there is one, and defaults otherwise (`PackageInfo`). Nothing is
/// signed. A problem fails only `zig build package`, as `App`'s do.
pub const Package = struct {
    const Self = @This();
    /// The step `add` declares.
    pub const step_name = "package";
    /// The directory under the prefix the packages are installed in.
    pub const install_subdir = "package";

    /// The `package` step.
    step: *std.Build.Step,
    /// The `.deb`, for a Linux target without a problem.
    deb: ?std.Build.LazyPath = null,
    /// The `.rpm`, for a Linux target without a problem.
    rpm: ?std.Build.LazyPath = null,
    /// The `.dmg`, for a macOS target without a problem.
    dmg: ?std.Build.LazyPath = null,

    /// Declares `zig build package`; call it once per build.
    ///
    /// - `b`: The build graph.
    /// - `options`: What to package.
    /// - Returns: The step and the packages it builds.
    pub fn add(b: *std.Build, options: PackageOptions) Self {
        var self: Self = .{ .step = b.step(step_name, "Build installable packages for -Dtarget's OS into zig-out/package") };
        // SAFETY: loadInfo sets it, or sets the problem that keeps it from being read.
        var info: mod.PackageInfo = undefined;
        const found = (Self.loadInfo(b, &info) catch @panic("OOM")) orelse (Self.problem(b, options, &info) catch @panic("OOM"));
        if (found) |message| {
            self.step.dependOn(&b.addFail(message).step);
            return self;
        }
        const target = Self.targetOf(options).?;
        switch (target.os.tag) {
            .linux => self.addLinux(b, options, &info, target),
            .macos => self.addMacos(b, options.app.?, &info),
            else => unreachable,
        }
        return self;
    }

    /// Reads `package.zon`, completed from `build.zig.zon`, for an `AppBundle` named from its `product_*` fields.
    /// Call `add` even when it is null: its step names the problem.
    ///
    /// - `b`: The build graph.
    /// - Returns: The fields, or null when either file cannot be read or a field is wrong.
    pub fn readInfo(b: *std.Build) ?mod.PackageInfo {
        // SAFETY: loadInfo sets it whenever it returns no problem, the only case that reads it.
        var info: mod.PackageInfo = undefined;
        const found = Self.loadInfo(b, &info) catch @panic("OOM");
        return if (found == null) info else null;
    }

    /// Reads `package.zon` and `build.zig.zon` into `info`, declaring what `build()` read.
    ///
    /// - `b`: The build graph.
    /// - `info`: Receives the completed fields.
    /// - Returns: Why they cannot be read, or null; allocation errors.
    pub fn loadInfo(b: *std.Build, info: *mod.PackageInfo) !?[]const u8 {
        const io = b.graph.io;
        const manifest_path = try b.root.joinString(b.allocator, "build.zig.zon");
        const manifest_source = zigbuildx.core.File.readOptionalZ(b.allocator, io, manifest_path, std.Io.Limit.limited(zigbuildx.deps.Manifest.max_bytes)) catch |err| {
            return try b.allocator.print("cannot read {s} [{any}]", .{ manifest_path, err });
        } orelse return try b.allocator.print("{s} is missing", .{manifest_path});
        const manifest = zigbuildx.deps.Manifest.parse(b.allocator, manifest_source) catch return try b.allocator.print("{s} does not parse", .{manifest_path});

        const path = try b.root.joinString(b.allocator, mod.PackageInfo.file_name);
        const source = zigbuildx.core.File.readOptionalZ(b.allocator, io, path, std.Io.Limit.limited(mod.PackageInfo.max_bytes)) catch |err| {
            return try b.allocator.print("cannot read {s} [{any}]", .{ path, err });
        };
        var given: mod.PackageInfo = .{};
        if (source) |text| {
            b.dependOnFileContents(b.path(mod.PackageInfo.file_name));
            // SAFETY: parse fills it before returning error.ParseZon, the only path that reads it.
            var diagnostics: std.zon.parse.Diagnostics = undefined;
            given = mod.PackageInfo.parse(b.allocator, text, &diagnostics) catch |err| switch (err) {
                error.ParseZon => return try b.allocator.print("{f}", .{diagnostics.fmt(path)}),
                error.OutOfMemory => return err,
            };
        } else {
            // Tracking a missing file fails configuration; the root's entries change when it is created.
            b.dependOnDirectoryContents(b.path("."));
        }
        info.* = try given.withDefaults(b.allocator, manifest.name, manifest.version);
        return try info.problem(b.allocator);
    }

    /// Describes the first thing wrong with the options for their target, as the build's failure message.
    ///
    /// - `b`: The build graph.
    /// - `options`: What to package.
    /// - `info`: What the package says about itself, checked.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn problem(b: *std.Build, options: PackageOptions, info: *const mod.PackageInfo) !?[]const u8 {
        const allocator = b.allocator;
        const target = Self.targetOf(options) orelse return "Package.add needs .programs or .app";
        for (options.programs) |exe| {
            const other = (exe.root_module.resolved_target orelse b.graph.host).result;
            if (other.os.tag != target.os.tag or other.cpu.arch != target.cpu.arch) {
                return try allocator.print("{s}: every program and the app must be built for one target", .{exe.name});
            }
            if (options.app) |app| {
                if (app.exe == exe) {
                    return try allocator.print("{s}: .app installs its own executable; leave it out of .programs", .{exe.name});
                }
            }
        }
        if (options.app) |app| {
            if (try Self.appMismatch(allocator, app, info)) |message| {
                return message;
            }
        }
        switch (target.os.tag) {
            .linux => {
                for ([_]struct { []const u8, ?[]const u8 }{ .{ "deb", mod.Deb.arch(target) }, .{ "rpm", mod.Rpm.arch(target) } }) |format| {
                    if (format[1] == null) {
                        return try allocator.print("{s}: no .{s} architecture for {s}-{s}", .{ info.name, format[0], @tagName(target.cpu.arch), @tagName(target.abi) });
                    }
                }
                for (options.libraries) |library| {
                    if (!zigbuildx.core.File.isContainedPath(library.name) or std.mem.findAny(u8, library.name, "/\\=") != null) {
                        return try allocator.print("{s}: library name \"{s}\" must be a file name", .{ info.name, library.name });
                    }
                }
                for (options.files) |file| {
                    if (!zigbuildx.core.File.isContainedPath(file.dest) or std.mem.findAny(u8, file.dest, "\\=") != null) {
                        return try allocator.print("{s}: file dest \"{s}\" must be a relative path with no . or .. part, '\\' or '='", .{ info.name, file.dest });
                    }
                }
            },
            .macos => {
                if (options.app == null) {
                    return try allocator.print("{s}: a .dmg holds an app; set .app", .{info.name});
                }
                if (b.graph.host.result.os.tag != .macos) {
                    return try allocator.print("{s}: a .dmg needs macOS's hdiutil; build it on a Mac", .{info.name});
                }
            },
            else => return try allocator.print("{s}: zigbuildx makes no package for {s}", .{ info.name, @tagName(target.os.tag) }),
        }
        return null;
    }

    /// Describes how the app differs from what `package.zon` names it, as the build's failure message.
    ///
    /// - `allocator`: Owns the message.
    /// - `app`: The app being packaged.
    /// - `info`: What the package says about itself, checked.
    /// - Returns: The message, or null when `package.zon` names no app or names this one; allocation errors.
    fn appMismatch(allocator: std.mem.Allocator, app: zigbuildx.platform.AppBundle, info: *const mod.PackageInfo) !?[]const u8 {
        if (info.product_name.len != 0 and !std.mem.eql(u8, app.name, info.product_name)) {
            return try allocator.print("{s}: the app is named \"{s}\", but {s}'s product_name is \"{s}\"", .{ info.name, app.name, mod.PackageInfo.file_name, info.product_name });
        }
        if (info.product_bundle_identifier.len != 0 and !std.mem.eql(u8, app.identifier, info.product_bundle_identifier)) {
            return try allocator.print("{s}: the app's identifier is \"{s}\", but {s}'s product_bundle_identifier is \"{s}\"", .{ info.name, app.identifier, mod.PackageInfo.file_name, info.product_bundle_identifier });
        }
        return null;
    }

    /// Declares the `.deb` and `.rpm` builds and their installs.
    ///
    /// - `self`: The package, whose `deb` and `rpm` are set.
    /// - `b`: The build graph.
    /// - `options`: What to package, checked.
    /// - `info`: What the package says about itself, checked.
    /// - `target`: The programs' target.
    fn addLinux(self: *Self, b: *std.Build, options: PackageOptions, info: *const mod.PackageInfo, target: std.Target) void {
        const entries = Self.linuxEntries(b, options, info) catch @panic("OOM");
        // Checked here, not in `problem`: laying the files out declares the app's desktop entry, once.
        for (entries, 0..) |entry, i| {
            for (entries[i + 1 ..]) |other| {
                if (Self.overlaps(entry.dest, other.dest)) {
                    self.step.dependOn(&b.addFail(b.fmt("{s}: two files install at /{s}", .{ info.name, other.dest })).step);
                    return;
                }
            }
        }
        if (options.libraries.len != 0) {
            const rpath = b.fmt("$ORIGIN/../lib/{s}", .{info.name});
            for (options.programs) |exe| {
                zigbuildx.core.RPath.addOnce(exe.root_module, rpath);
            }
            if (options.app) |app| {
                zigbuildx.core.RPath.addOnce(app.exe.root_module, rpath);
            }
        }
        var text = std.Io.Writer.Allocating.init(b.allocator);
        std.zon.stringify.serialize(info.*, .{ .whitespace = false }, &text.writer) catch @panic("OOM");
        const info_file = b.addWriteFiles().add(mod.PackageInfo.file_name, text.written());
        const version = (mod.PackageInfo.packageVersion(b.allocator, info.version) catch @panic("OOM")).?;
        const deb_arch = mod.Deb.arch(target).?;
        const rpm_arch = mod.Rpm.arch(target).?;
        self.deb = self.addFormat(b, "deb", mod.Deb.fileName(b.allocator, info.name, version, deb_arch) catch @panic("OOM"), info_file, deb_arch, entries);
        self.rpm = self.addFormat(b, "rpm", mod.Rpm.fileName(b.allocator, info.name, version, info.release, rpm_arch) catch @panic("OOM"), info_file, rpm_arch, entries);
    }

    /// Declares one Linux format's build by the host tool, and its install.
    ///
    /// - `self`: The package, whose step installs it.
    /// - `b`: The build graph.
    /// - `format`: `deb` or `rpm`.
    /// - `file_name`: The package's file name.
    /// - `info_file`: The completed `package.zon`.
    /// - `arch`: The format's architecture name.
    /// - `entries`: The files.
    /// - Returns: The package file.
    fn addFormat(self: *const Self, b: *std.Build, format: []const u8, file_name: []const u8, info_file: std.Build.LazyPath, arch: []const u8, entries: []const PackageEntry) std.Build.LazyPath {
        const run = b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        run.setName(b.fmt("package {s}", .{file_name}));
        run.addArgs(&.{ "package", format });
        const out = run.addOutputFileArg2(file_name, .{});
        run.addFileArg2(info_file, .{});
        run.addArg(arch);
        // File arguments, so each file's contents are part of the step's inputs.
        for (entries) |entry| {
            run.addFileArg2(entry.path, .{ .prefix = b.fmt("--file={o}:{s}=", .{ entry.mode, entry.dest }) });
        }
        const install = b.addInstallFileWithDir(out, .prefix, b.fmt("{s}/{s}", .{ install_subdir, file_name }));
        self.step.dependOn(&install.step);
        return out;
    }

    /// Declares the `.dmg` build by the host tool, and its install.
    ///
    /// - `self`: The package, whose `dmg` is set.
    /// - `b`: The build graph.
    /// - `app`: The app.
    /// - `info`: What the package says about itself, for the version.
    fn addMacos(self: *Self, b: *std.Build, app: zigbuildx.platform.AppBundle, info: *const mod.PackageInfo) void {
        const bundle = zigbuildx.platform.App.addBundle(b, app).?;
        const file_name = b.fmt("{s}-{s}.dmg", .{ app.name, info.version });
        const run = b.addRunArtifact(zigbuildx.deps.ToolArtifact.add(b));
        run.setName(b.fmt("package {s}", .{file_name}));
        run.addArgs(&.{ "package", "dmg" });
        const out = run.addOutputFileArg2(file_name, .{});
        // A directory argument is hashed by its path; `WriteFile` names the bundle's by its contents.
        run.addDirectoryArg2(bundle, .{});
        run.addArg(app.name);
        const install = b.addInstallFileWithDir(out, .prefix, b.fmt("{s}/{s}", .{ install_subdir, file_name }));
        self.step.dependOn(&install.step);
        self.dmg = out;
    }

    /// Lays out a Linux package's files under `/usr`.
    ///
    /// - `b`: The build graph.
    /// - `options`: What to package.
    /// - `info`: What the package says about itself, for the library directory.
    /// - Returns: The files; allocation errors.
    fn linuxEntries(b: *std.Build, options: PackageOptions, info: *const mod.PackageInfo) ![]const PackageEntry {
        const allocator = b.allocator;
        var entries: std.ArrayList(PackageEntry) = .empty;
        const executable = mod.PayloadFile.executable_mode;
        const plain = mod.PayloadFile.file_mode;
        for (options.programs) |exe| {
            try entries.append(allocator, .{ .path = exe.getEmittedBin(), .dest = try allocator.print("usr/bin/{s}", .{exe.name}), .mode = executable });
        }
        if (options.app) |app| {
            try entries.append(allocator, .{ .path = app.exe.getEmittedBin(), .dest = try allocator.print("usr/bin/{s}", .{try app.linuxName(allocator)}), .mode = executable });
            try entries.append(allocator, .{ .path = zigbuildx.platform.App.addDesktopEntry(b, app), .dest = try allocator.print("usr/{s}", .{try app.linuxDesktopPath(allocator)}), .mode = plain });
            if (app.png) |png| {
                try entries.append(allocator, .{ .path = png, .dest = try allocator.print("usr/{s}", .{try app.linuxIconPath(allocator)}), .mode = plain });
            }
        }
        for (options.libraries) |library| {
            try entries.append(allocator, .{ .path = library.path, .dest = try allocator.print("usr/lib/{s}/{s}", .{ info.name, library.name }), .mode = plain });
        }
        for (options.files) |file| {
            try entries.append(allocator, .{ .path = file.path, .dest = try allocator.print("usr/{s}", .{file.dest}), .mode = if (file.executable) executable else plain });
        }
        return entries.items;
    }

    /// Returns the target the programs or the app are built for.
    ///
    /// - `options`: What to package.
    /// - Returns: The app's executable's target, else the first program's, the host's for a module with none; null with neither.
    fn targetOf(options: PackageOptions) ?std.Target {
        const exe = if (options.app) |app| app.exe else if (options.programs.len != 0) options.programs[0] else return null;
        const resolved = exe.root_module.resolved_target orelse return exe.step.owner.graph.host.result;
        return resolved.result;
    }

    /// Reports whether two install paths collide: the same path, or one a directory above the other.
    ///
    /// - `a`: One path.
    /// - `b`: The other.
    /// - Returns: `true` when they cannot both be installed.
    fn overlaps(a: []const u8, b: []const u8) bool {
        const short, const long = if (a.len <= b.len) .{ a, b } else .{ b, a };
        if (!std.mem.startsWith(u8, long, short)) {
            return false;
        }
        return long.len == short.len or long[short.len] == '/';
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "overlaps catches a repeated path and a file where a directory goes" {
    try std.testing.expect(Package.overlaps("usr/bin/a", "usr/bin/a"));
    try std.testing.expect(Package.overlaps("usr/bin", "usr/bin/a"));
    try std.testing.expect(Package.overlaps("usr/bin/a", "usr/bin"));
    try std.testing.expect(!Package.overlaps("usr/bin/a", "usr/bin/ab"));
    try std.testing.expect(!Package.overlaps("usr/bin/a", "usr/lib/a"));
}

test "appMismatch holds the app to the name and identifier package.zon gives" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // SAFETY: appMismatch reads only the name and identifier, never `exe`.
    const app: zigbuildx.platform.AppBundle = .{
        .name = "Hello",
        .identifier = "com.example.hello",
        .version = "1.2.0",
        .exe = undefined,
    };
    const unnamed = mod.PackageInfo{ .name = "hello", .version = "1.2.0" };
    try std.testing.expectEqual(null, try Package.appMismatch(allocator, app, &unnamed));
    const named = mod.PackageInfo{
        .name = "hello",
        .version = "1.2.0",
        .product_name = "Hello",
        .product_bundle_identifier = "com.example.hello",
    };
    try std.testing.expectEqual(null, try Package.appMismatch(allocator, app, &named));
    const renamed = mod.PackageInfo{ .name = "hello", .version = "1.2.0", .product_name = "Howdy" };
    try std.testing.expect(std.mem.find(u8, (try Package.appMismatch(allocator, app, &renamed)).?, "product_name is \"Howdy\"") != null);
    const moved = mod.PackageInfo{ .name = "hello", .version = "1.2.0", .product_bundle_identifier = "com.example.howdy" };
    try std.testing.expect(std.mem.find(u8, (try Package.appMismatch(allocator, app, &moved)).?, "product_bundle_identifier is \"com.example.howdy\"") != null);
}
