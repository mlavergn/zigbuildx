const std = @import("std");
const log = std.log.scoped(.zigbuildx_docs_site);
const builtin = @import("builtin");
const mod = @import("module.zig");

/// The host tool's `docs-site` command: builds the DocC site `Docs.addSite` declared.
///
/// `zigbuildx docs-site <src> <work> <site> <name> [--readme=<path>]
/// [--exclude=<dir>]... [--public-only]` reads the Zig source under `<src>`,
/// writes what DocC reads to `<work>`, and has `docc` render it to `<site>`.
pub const DocsSite = struct {
    const Self = @This();

    /// The prefix of the README argument.
    pub const readme_prefix = "--readme=";
    /// The prefix of an argument naming a directory to leave out.
    pub const exclude_prefix = "--exclude=";
    /// The argument that leaves out what is not public.
    pub const public_only_flag = "--public-only";
    /// The usage line.
    const usage = "usage: zigbuildx docs-site <src> <work> <site> <name> [--readme=<path>] [--exclude=<dir>]... [--public-only]";
    /// The most a README may hold.
    const max_readme_bytes = 4 * 1024 * 1024;

    /// The process's arena, which everything is allocated from.
    arena: std.mem.Allocator,
    /// IO for the filesystem and `docc`.
    io: std.Io,
    /// Where the symbol graph and the catalog go.
    work: []const u8,
    /// Where the site goes.
    site: []const u8,

    /// Runs `zigbuildx docs-site`.
    ///
    /// - `process_init`: The process's allocator and IO.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line or an `--exclude` that names no directory, `error.ToolFailed` when `docc` is missing or fails; IO errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const arena = process_init.arena.allocator();
        const io = process_init.io;
        if (args.len < 5) {
            log.err("{s}", .{usage});
            return error.InvalidArguments;
        }
        var readme: ?[]const u8 = null;
        var exclude: std.ArrayList([]const u8) = .empty;
        var public_only = false;
        for (args[5..]) |arg| {
            if (std.mem.cutPrefix(u8, arg, readme_prefix)) |path| {
                readme = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, std.Io.Limit.limited(max_readme_bytes));
            } else if (std.mem.cutPrefix(u8, arg, exclude_prefix)) |dir| {
                try exclude.append(arena, dir);
            } else if (std.mem.eql(u8, arg, public_only_flag)) {
                public_only = true;
            } else {
                log.err("docs-site: unknown argument '{s}'\n{s}", .{ arg, usage });
                return error.InvalidArguments;
            }
        }
        // The name is a path and a Markdown link as well as a title.
        if (!std.zig.isValidId(args[4])) {
            log.err("docs-site: the name '{s}' is not a Zig identifier", .{args[4]});
            return error.InvalidArguments;
        }

        var collector = mod.SymbolCollector.init(arena, args[4]);
        if (try collector.readTree(io, args[1], exclude.items)) |entry| {
            log.err("docs-site: no directory '{s}' to exclude in {s}", .{ entry, args[1] });
            return error.InvalidArguments;
        }
        try collector.finish(public_only);

        const self = Self{
            .arena = arena,
            .io = io,
            .work = args[2],
            .site = args[3],
        };
        const report = try self.build(&collector, readme);
        if (report.len > 0) {
            log.warn("docc reported:\n{s}", .{report});
        }
    }

    /// Builds the site.
    ///
    /// - `self`: The site.
    /// - `collector`: The finished collector.
    /// - `readme`: The project's README.
    /// - Returns: What `docc` reported, empty when nothing; `error.ToolFailed` when it is missing or fails; IO errors.
    fn build(self: *const Self, collector: *const mod.SymbolCollector, readme: ?[]const u8) ![]const u8 {
        try self.writeInput(collector, readme);
        const report = try self.convert(collector.project);
        try self.writeIndex();
        return report;
    }

    /// Writes the symbol graph and the catalog.
    ///
    /// - `self`: The site.
    /// - `collector`: The finished collector.
    /// - `readme`: The project's README.
    /// - Returns: IO errors.
    fn writeInput(self: *const Self, collector: *const mod.SymbolCollector, readme: ?[]const u8) !void {
        // Zig reuses the directory from run to run, and `docc` would read a page left for a module since removed.
        try std.Io.Dir.cwd().deleteTree(self.io, try std.Io.Dir.path.join(self.arena, &.{ self.work, "catalog.docc" }));
        const graph = mod.SymbolGraph{ .collector = collector };
        var json = std.Io.Writer.Allocating.init(self.arena);
        try graph.writeGraph(&json.writer);
        try self.writeWork("graph", try self.arena.print("{s}.symbols.json", .{collector.project}), json.written());
        try self.writeWork("catalog.docc", "project.md", try graph.projectPage(readme));
        for (collector.symbols.items, 0..) |symbol, index| {
            if (symbol.kind != .module or !symbol.is_listed) {
                continue;
            }
            if (try graph.modulePage(index)) |page| {
                try self.writeWork("catalog.docc", try self.arena.print("module-{d}.md", .{index}), page);
            }
        }
    }

    /// Writes a file in the work directory.
    ///
    /// - `self`: The site.
    /// - `dir`: The directory under it, created when missing.
    /// - `name`: The file.
    /// - `data`: Its contents.
    /// - Returns: IO errors.
    fn writeWork(self: *const Self, dir: []const u8, name: []const u8, data: []const u8) !void {
        const path = try std.Io.Dir.path.join(self.arena, &.{ self.work, dir });
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(self.io, path);
        try cwd.writeFile(self.io, .{ .sub_path = try std.Io.Dir.path.join(self.arena, &.{ path, name }), .data = data });
    }

    /// Renders the site with `docc`.
    ///
    /// - `self`: The site.
    /// - `name`: The project's name.
    /// - Returns: What it reported; `error.ToolFailed` when it is missing or fails; spawn errors.
    fn convert(self: *const Self, name: []const u8) ![]const u8 {
        const argv = [_][]const u8{
            try self.findDocc(),
            "convert",
            try std.Io.Dir.path.join(self.arena, &.{ self.work, "catalog.docc" }),
            "--additional-symbol-graph-dir",
            try std.Io.Dir.path.join(self.arena, &.{ self.work, "graph" }),
            "--fallback-display-name",
            name,
            "--fallback-bundle-identifier",
            name,
            "--transform-for-static-hosting",
            "--output-path",
            self.site,
        };
        const result = std.process.run(self.arena, self.io, .{ .argv = &argv }) catch |err| switch (err) {
            error.FileNotFound => return Self.failMissing(),
            else => return err,
        };
        const report = std.mem.trim(u8, try std.mem.concat(self.arena, u8, &.{ result.stdout, result.stderr }), " \r\n");
        const is_success = switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!is_success) {
            log.err("docc failed [{any}]:\n{s}", .{ result.term, report });
            return error.ToolFailed;
        }
        return report;
    }

    /// Returns the `docc` to run: the selected Xcode's on a Mac, else the one on `PATH`.
    ///
    /// - `self`: The site.
    /// - Returns: Its path or name; spawn errors.
    fn findDocc(self: *const Self) ![]const u8 {
        if (builtin.os.tag == .macos) {
            const result = std.process.run(self.arena, self.io, .{ .argv = &.{ "xcrun", "--find", "docc" } }) catch |err| switch (err) {
                error.FileNotFound => return "docc",
                else => return err,
            };
            const path = std.mem.trim(u8, result.stdout, " \r\n");
            if (path.len > 0) {
                return path;
            }
        }
        return "docc";
    }

    /// Says how to install `docc`.
    ///
    /// - Returns: `error.ToolFailed`.
    fn failMissing() error{ToolFailed} {
        log.err("docs-site needs Apple's docc, and found none: install Xcode, or a Swift toolchain (https://www.swift.org/install) with its bin directory on PATH", .{});
        return error.ToolFailed;
    }

    /// Makes the site's first page lead to the project's, as DocC leaves an empty one there.
    ///
    /// - `self`: The site.
    /// - Returns: `error.ToolFailed` when `docc` wrote no page; IO errors.
    fn writeIndex(self: *const Self) !void {
        var dir = try std.Io.Dir.cwd().openDir(self.io, self.site, .{});
        defer dir.close(self.io);
        // DocC decides how the name is spelled in a URL, so the page is found, not guessed.
        var pages = dir.openDir(self.io, "documentation", .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => {
                log.err("docc wrote no pages to {s}", .{self.site});
                return error.ToolFailed;
            },
            else => return err,
        };
        defer pages.close(self.io);
        var entries = pages.iterate();
        while (try entries.next(self.io)) |entry| {
            if (entry.kind == .directory) {
                return dir.writeFile(self.io, .{ .sub_path = "index.html", .data = try self.arena.print(
                    \\<!doctype html>
                    \\<meta charset="utf-8">
                    \\<meta http-equiv="refresh" content="0; url=documentation/{s}/">
                    \\<a href="documentation/{s}/">Documentation</a>
                    \\
                , .{ entry.name, entry.name }) });
            }
        }
        log.err("docc wrote no pages to {s}", .{self.site});
        return error.ToolFailed;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "docc renders one page for each symbol, and reports nothing" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const self = DocsSite{
        .arena = arena,
        .io = io,
        .work = try std.Io.Dir.path.join(arena, &.{ root, "work" }),
        .site = try std.Io.Dir.path.join(arena, &.{ root, "site" }),
    };
    // Only a host with Xcode or a Swift toolchain has it.
    const probe = std.process.run(arena, io, .{ .argv = &.{ try self.findDocc(), "--help" } }) catch return error.SkipZigTest;
    if (!std.meta.eql(probe.term, .{ .exited = 0 })) {
        return error.SkipZigTest;
    }

    var collector = mod.SymbolCollector.init(arena, "proj");
    try collector.addSource("module.zig", "pub const net = @import(\"net/module.zig\");\npub const Client = net.Client;\nconst limit = 1;\n");
    try collector.addSource("other.zig", "const limit = 2;\nfn net() void {}\n");
    try collector.addSource("net/module.zig",
        \\//! Talks, with a `Client`.
        \\/// See `Client.send`, `wire` and `limit`; takes a <name>.
        \\pub const Client = struct {
        \\    const Self = @This();
        \\    /// How.
        \\    mode: Mode = .fast,
        \\    /// Sends.
        \\    ///
        \\    /// - `self`: The client.
        \\    /// - Returns: `true`, or a `Failure`.
        \\    pub fn send(self: *Self) Failure!bool {}
        \\};
        \\pub const Mode = enum { fast, slow };
        \\pub const Failure = error{ Short, Long };
        \\pub const State = union(enum) { idle, busy: u8 };
        \\pub const Handle = opaque {};
        \\pub const Bytes = std.ArrayList(u8);
        \\pub var count: usize = 0;
        \\pub fn Ring(comptime T: type) type {
        \\    return struct { items: []T };
        \\}
        \\pub fn Kind(comptime T: type) type {
        \\    return enum { first, second };
        \\}
    );
    try collector.addSource("net/wire/module.zig", "//! The wire format.\npub const size = 4;\n");
    try collector.finish(false);
    // Left by an earlier run; `docc` would report it.
    try tmp.dir.createDirPath(io, "work/catalog.docc");
    try tmp.dir.writeFile(io, .{ .sub_path = "work/catalog.docc/module-99.md", .data = "# ``proj/gone``\n" });
    try std.testing.expectEqualStrings("", try self.build(&collector, "# proj\n\n> A tool.\n\n## Overview\n\nSee `Client` and [the guide](GUIDE.md).\n"));

    // A kind DocC does not know has no page, and DocC does not say so.
    var site = try tmp.dir.openDir(io, "site/data/documentation", .{ .iterate = true });
    defer site.close(io);
    var walker = try site.walk(arena);
    defer walker.deinit();
    var pages: usize = 0;
    // The pages of a union's field without a type, and of a case of a type function's enum.
    var bare: usize = 0;
    while (try walker.next(io)) |entry| {
        pages += @intFromBool(entry.kind == .file);
        bare += @intFromBool(std.mem.eql(u8, entry.basename, "idle.json") or std.mem.eql(u8, entry.basename, "first.json"));
    }
    var listed: usize = 0;
    for (collector.symbols.items) |symbol| {
        listed += @intFromBool(symbol.is_listed);
    }
    // And the project's own.
    try std.testing.expectEqual(listed + 1, pages);
    try std.testing.expectEqual(2, bare);
    const index = try tmp.dir.readFileAlloc(io, "site/index.html", arena, .unlimited);
    try std.testing.expect(std.mem.find(u8, index, "url=documentation/proj/") != null);
}
