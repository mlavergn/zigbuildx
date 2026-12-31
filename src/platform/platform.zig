const std = @import("std");
const zigbuildx = @import("../module.zig");

/// One directory `Platform.module` writes: a constant and the function that fills it in.
const PlatformPath = struct {
    const Self = @This();
    /// The constant's name in the module (`config_path`).
    constant: []const u8,
    /// The function's name in the module (`configPath`).
    function: []const u8,
    /// The constant's doc comment.
    doc: []const u8,
    /// On macOS.
    macos: []const u8,
    /// On Windows.
    windows: []const u8,
    /// On every other OS.
    other: []const u8,
};

/// `package.zon`'s fields and the directories a program keeps its files in,
/// for the user running it, as a module the program imports.
///
/// ```zig
/// exe.root_module.addImport(zigbuildx.Platform.module_name, zigbuildx.Platform.module(b));
/// ```
///
/// The program reads constants (`package.config_file_path`, `~/.config/<product_slug>/config.zon`)
/// and fills in the home where it runs (`package.configFilePath(allocator, environ_map)`):
/// nothing about the building user is baked in. One module serves every target, choosing
/// its separator by `builtin.os.tag`.
pub const Platform = struct {
    const Self = @This();
    /// The name to import `module` as.
    pub const module_name = "package";
    /// The generated root file of `module`.
    pub const root_file_name = "package.zig";
    /// The settings file's name in the program's `config_path`.
    pub const config_file_name = "config.zon";

    /// Makes the module holding `package.zon`'s fields and the user's directories.
    /// Call it once; import the module wherever it is needed.
    ///
    /// - `b`: The build graph.
    /// - Returns: The module; a `package.zon` problem is its compile error, so only what imports it fails.
    pub fn module(b: *std.Build) *std.Build.Module {
        // SAFETY: loadInfo sets it whenever it returns no problem, the only case that reads it.
        var info: zigbuildx.packaging.PackageInfo = undefined;
        const problem = zigbuildx.packaging.Package.loadInfo(b, &info) catch @panic("OOM");
        const written = if (problem) |message| Self.failedSource(b.allocator, message) else Self.source(b.allocator, &info);
        const text = written catch @panic("OOM");
        const files = b.addWriteFiles();
        // Beside the root file, which imports it by this name.
        _ = files.add(zigbuildx.install.Install.path_file_name, zigbuildx.install.Install.path_source);
        return b.createModule(.{ .root_source_file = files.add(root_file_name, text) });
    }

    /// Writes the module's root file.
    ///
    /// - `allocator`: Owns the text.
    /// - `info`: `package.zon`, completed and checked.
    /// - Returns: The Zig source; allocation errors.
    pub fn source(allocator: std.mem.Allocator, info: *const zigbuildx.packaging.PackageInfo) ![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const scratch = arena.allocator();
        var text = std.Io.Writer.Allocating.init(allocator);
        errdefer text.deinit();
        const out = &text.writer;
        try out.print(
            \\//! `package.zon`'s fields and the directories this program keeps its files
            \\//! in, made by zigbuildx's `Platform.module`; do not edit.
            \\//!
            \\//! Each path starts at the home of the user running the program (`~`, or
            \\//! Windows' `%USERPROFILE%`), which the functions fill in where it runs.
            \\
            \\const std = @import("std");
            \\const builtin = @import("builtin");
            \\const install_path = @import("{f}");
            \\
            \\
        , .{std.zig.fmtString(zigbuildx.install.Install.path_file_name)});
        const fields = [_]struct { []const u8, []const u8, []const u8 }{
            .{ "name", "The package's name.", info.name },
            .{ "version", "The package's version.", info.version },
            .{ "product_name", "The app's name as people see it; empty for none.", info.product_name },
            .{ "product_bundle_identifier", "The app's bundle identifier, reverse DNS; empty for none.", info.product_bundle_identifier },
            .{ "product_slug", "The product's short, path-safe name: its directory under `~/.config` and `~/.cache`.", info.product_slug },
        };
        for (fields) |field| {
            try out.print("/// {s}\npub const {s} = \"{f}\";\n", .{ field[1], field[0], std.zig.fmtString(field[2]) });
        }

        const layout = zigbuildx.install.InstallLayout.default.binary;
        const bin_doc = "Where commands on `PATH` go.";
        const bin: PlatformPath = if (info.paths.bin.len != 0) try Self.homePath(scratch, info, "bin_path", "binPath", bin_doc, info.paths.bin) else .{
            .constant = "bin_path",
            .function = "binPath",
            .doc = bin_doc,
            .macos = layout.macos,
            .windows = layout.windows,
            .other = layout.linux,
        };
        const config = if (info.paths.config.len != 0) info.paths.config else zigbuildx.packaging.PackagePaths.default_config;
        const cache = if (info.paths.cache.len != 0) info.paths.cache else zigbuildx.packaging.PackagePaths.default_cache;
        const paths = [_]PlatformPath{
            bin,
            try Self.homePath(scratch, info, "config_path", "configPath", "The program's settings and data.", config),
            try Self.homePath(scratch, info, "config_file_path", "configFilePath", "The program's settings file.", try scratch.print("{s}/{s}", .{ config, config_file_name })),
            try Self.homePath(scratch, info, "cache_path", "cachePath", "What the program can make again.", cache),
        };
        for (paths) |path| {
            try out.print(
                \\
                \\/// {s} `~` is filled in by `{s}`.
                \\pub const {s} = switch (builtin.os.tag) {{
                \\    .macos => "{f}",
                \\    .windows => "{f}",
                \\    else => "{f}",
                \\}};
                \\
            , .{ path.doc, path.function, path.constant, std.zig.fmtString(path.macos), std.zig.fmtString(path.windows), std.zig.fmtString(path.other) });
        }
        try out.writeAll(
            \\
            \\/// The user's home: `USERPROFILE` on Windows, `HOME` elsewhere.
            \\///
            \\/// - `environ_map`: The process environment.
            \\/// - Returns: The home, borrowed from `environ_map`, or null when the environment names none.
            \\pub fn home(environ_map: *const std.process.Environ.Map) ?[]const u8 {
            \\    return install_path.InstallPath.home(builtin.os.tag, environ_map);
            \\}
            \\
            \\/// Fills in `~` in a path under one of the directories (`config_path ++ "/logs"`) under a home the caller already holds.
            \\///
            \\/// - `allocator`: Owns the path.
            \\/// - `home_dir`: The user's home.
            \\/// - `path`: The path.
            \\/// - Returns: The path; allocation errors.
            \\pub fn resolveFrom(allocator: std.mem.Allocator, home_dir: []const u8, path: []const u8) ![]u8 {
            \\    return install_path.InstallPath.resolveFrom(allocator, home_dir, path);
            \\}
            \\
        );
        for (paths) |path| {
            try out.print(
                \\
                \\/// Fills in `{s}` for the user running the program.
                \\///
                \\/// - `allocator`: Owns the path.
                \\/// - `environ_map`: The process environment.
                \\/// - Returns: The path, or null when the environment names no home; allocation errors.
                \\pub fn {s}(allocator: std.mem.Allocator, environ_map: *const std.process.Environ.Map) !?[]u8 {{
                \\    return install_path.InstallPath.resolve(allocator, builtin.os.tag, environ_map, {s});
                \\}}
                \\
                \\/// Fills in `{s}` under a home the caller already holds.
                \\///
                \\/// - `allocator`: Owns the path.
                \\/// - `home_dir`: The user's home.
                \\/// - Returns: The path; allocation errors.
                \\pub fn {s}From(allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {{
                \\    return install_path.InstallPath.resolveFrom(allocator, home_dir, {s});
                \\}}
                \\
            , .{ path.constant, path.function, path.constant, path.constant, path.function, path.constant });
        }
        return text.toOwnedSlice();
    }

    /// Writes a root file that fails to compile with `package.zon`'s problem.
    ///
    /// - `allocator`: Owns the text.
    /// - `message`: The problem.
    /// - Returns: The Zig source; allocation errors.
    pub fn failedSource(allocator: std.mem.Allocator, message: []const u8) ![]u8 {
        return allocator.print(
            \\//! zigbuildx's `Platform.module` could not read `package.zon`.
            \\
            \\comptime {{
            \\    @compileError("{f}");
            \\}}
            \\
        , .{std.zig.fmtString(message)});
    }

    /// Spells a template under the home on each OS, its tokens filled.
    ///
    /// - `allocator`: Owns the paths.
    /// - `info`: `package.zon`, for the tokens.
    /// - `constant`: The constant's name.
    /// - `function`: The function's name.
    /// - `doc`: The constant's doc comment.
    /// - `template`: The path, checked by `PackageInfo.problem`.
    /// - Returns: The directory; allocation errors.
    fn homePath(allocator: std.mem.Allocator, info: *const zigbuildx.packaging.PackageInfo, constant: []const u8, function: []const u8, doc: []const u8, template: []const u8) !PlatformPath {
        const unix = try zigbuildx.packaging.PackagePaths.fill(allocator, template, info.product_slug, info.name, false);
        const windows = try zigbuildx.packaging.PackagePaths.fill(allocator, template, info.product_slug, info.name, true);
        return PlatformPath{
            .constant = constant,
            .function = function,
            .doc = doc,
            .macos = unix,
            .windows = windows,
            .other = unix,
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Checks generated source.
const TestSource = struct {
    const Self = @This();

    /// Reports whether `text` parses as Zig.
    ///
    /// - `text`: The source.
    /// - Returns: `true` with no parse error; allocation errors.
    fn parses(text: []const u8) !bool {
        const allocator = std.testing.allocator;
        const terminated = try allocator.dupeSentinel(u8, text, 0);
        defer allocator.free(terminated);
        var tree = try std.zig.Ast.parse(allocator, terminated, .{});
        defer tree.deinit(allocator);
        return tree.errors.len == 0;
    }
};

test "source spells package.zon's fields and each directory on each OS" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const given = zigbuildx.packaging.PackageInfo{
        .name = "hello",
        .product_name = "Hello",
        .product_bundle_identifier = "com.example.hello",
        .product_slug = "shared",
    };
    const info = try given.withDefaults(allocator, "hello", "1.2.0");
    try std.testing.expectEqual(null, try info.problem(allocator));
    const text = try Platform.source(allocator, &info);
    try std.testing.expect(try TestSource.parses(text));
    const wanted = [_][]const u8{
        "pub const name = \"hello\";",
        "pub const version = \"1.2.0\";",
        "pub const product_name = \"Hello\";",
        "pub const product_bundle_identifier = \"com.example.hello\";",
        "pub const product_slug = \"shared\";",
        "@import(\"install_path.zig\")",
        "    .macos => \"~/.local/bin\",\n    .windows => \"%USERPROFILE%\\\\.local\\\\bin\",\n    else => \"~/.local/bin\",",
        "pub const config_path = switch (builtin.os.tag) {\n    .macos => \"~/.config/shared\",\n    .windows => \"~\\\\.config\\\\shared\",\n    else => \"~/.config/shared\",",
        "    .macos => \"~/.config/shared/config.zon\",\n    .windows => \"~\\\\.config\\\\shared\\\\config.zon\",",
        "    .macos => \"~/.cache/shared\",\n    .windows => \"~\\\\.cache\\\\shared\",",
        "pub fn configFilePath(allocator: std.mem.Allocator, environ_map: *const std.process.Environ.Map) !?[]u8 {\n    return install_path.InstallPath.resolve(allocator, builtin.os.tag, environ_map, config_file_path);",
        "pub fn binPath(",
        "pub fn cachePath(",
        "pub fn configPathFrom(allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {\n    return install_path.InstallPath.resolveFrom(allocator, home_dir, config_path);",
        "pub fn resolveFrom(allocator: std.mem.Allocator, home_dir: []const u8, path: []const u8) ![]u8 {",
        "pub fn home(environ_map: *const std.process.Environ.Map) ?[]const u8 {",
    };
    for (wanted) |piece| {
        if (std.mem.find(u8, text, piece) == null) {
            std.debug.print("expected \"{s}\" in:\n{s}\n", .{ piece, text });
            return error.TestUnexpectedResult;
        }
    }
}

test "the slug defaults to the package's name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const given: zigbuildx.packaging.PackageInfo = .{};
    const info = try given.withDefaults(allocator, "My_Tool", "0.1.0");
    const text = try Platform.source(allocator, &info);
    try std.testing.expect(std.mem.find(u8, text, "pub const product_slug = \"my-tool\";") != null);
    try std.testing.expect(std.mem.find(u8, text, ".macos => \"~/.config/my-tool\",") != null);
}

test "source follows package.zon's paths, tokens filled and spelled for each OS" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const given = zigbuildx.packaging.PackageInfo{ .name = "hello", .product_bundle_identifier = "com.example.Hi", .paths = .{ .bin = "~/tools/bin", .config = "~/etc/{name}/{product_slug}" } };
    const info = try given.withDefaults(allocator, "hello", "1.2.0");
    try std.testing.expectEqual(null, try info.problem(allocator));
    const text = try Platform.source(allocator, &info);
    try std.testing.expect(try TestSource.parses(text));
    const wanted = [_][]const u8{
        "pub const product_slug = \"hi\";",
        "pub const bin_path = switch (builtin.os.tag) {\n    .macos => \"~/tools/bin\",\n    .windows => \"~\\\\tools\\\\bin\",\n    else => \"~/tools/bin\",",
        "    .macos => \"~/etc/hello/hi\",\n    .windows => \"~\\\\etc\\\\hello\\\\hi\",",
        "    .macos => \"~/etc/hello/hi/config.zon\",",
        "    .macos => \"~/.cache/hi\",",
    };
    for (wanted) |piece| {
        if (std.mem.find(u8, text, piece) == null) {
            std.debug.print("expected \"{s}\" in:\n{s}\n", .{ piece, text });
            return error.TestUnexpectedResult;
        }
    }
}

test "failedSource fails to compile with the problem, escaped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const text = try Platform.failedSource(allocator, "package.zon: product_slug \"a/b\" must not be . or ..");
    try std.testing.expect(try TestSource.parses(text));
    try std.testing.expect(std.mem.find(u8, text, "@compileError(\"package.zon: product_slug \\\"a/b\\\" must not be . or ..\");") != null);
}
