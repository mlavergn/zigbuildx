const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// Writes what `docc convert` reads: a symbol graph, and a catalog with the project's own page.
///
/// The symbol graph is the JSON a compiler hands DocC: each declaration, its
/// signature and comment, and which one it is a member of. The catalog is
/// Markdown that adds to it: the project's introduction, and the "Modules"
/// heading over a list DocC would call "Namespaces".
pub const SymbolGraph = struct {
    const Self = @This();

    /// The version of the symbol graph format written.
    const format_version = .{ .major = 0, .minor = 6, .patch = 0 };

    /// The finished collector.
    collector: *const mod.SymbolCollector,

    /// Writes the symbol graph.
    ///
    /// - `self`: The graph.
    /// - `writer`: Where the JSON goes.
    /// - Returns: `writer`'s errors; `error.OutOfMemory`.
    pub fn writeGraph(self: *const Self, writer: *std.Io.Writer) !void {
        var json = std.json.Stringify{ .writer = writer, .options = .{} };
        try json.beginObject();
        try json.objectField("metadata");
        try json.write(.{ .formatVersion = format_version, .generator = "zigbuildx" });
        try json.objectField("module");
        try json.beginObject();
        try json.objectField("name");
        try json.write(self.collector.project);
        try json.objectField("platform");
        try json.beginObject();
        try json.endObject();
        try json.endObject();
        try json.objectField("symbols");
        try json.beginArray();
        for (self.collector.symbols.items, 0..) |symbol, index| {
            if (symbol.is_listed) {
                try self.writeSymbol(&json, index);
            }
        }
        try json.endArray();
        try json.objectField("relationships");
        try json.beginArray();
        for (self.collector.symbols.items, 0..) |symbol, index| {
            const parent = symbol.parent orelse continue;
            if (symbol.is_listed) {
                try json.write(.{
                    .kind = "memberOf",
                    .source = try self.collector.identifier(index),
                    .target = try self.collector.identifier(parent),
                });
            }
        }
        try json.endArray();
        try json.endObject();
    }

    /// Returns the project's page.
    ///
    /// - `self`: The graph.
    /// - `readme`: The project's README; the root file's `//!` comment introduces it when null.
    /// - Returns: The Markdown; `error.OutOfMemory`.
    pub fn projectPage(self: *const Self, readme: ?[]const u8) ![]const u8 {
        const arena = self.collector.arena;
        const root = self.rootFile();
        const text = if (readme) |source|
            try self.introduction(source)
        else if (root) |file|
            try self.collector.fileComment(file)
        else
            &.{};
        const scope = if (root) |file| self.collector.files.items[file].scope else 0;
        const lines = if (self.collector.scopes.items.len == 0) text else try mod.SymbolComment.buildText(self.collector, scope, text, readme != null);
        return arena.print("# ``{s}``\n\n@Metadata {{\n  @TitleHeading(\"Package\")\n}}\n\n{s}\n{s}", .{
            self.collector.project,
            try std.mem.join(arena, "\n", lines),
            try self.moduleTopics(null) orelse "",
        });
    }

    /// Returns what the catalog adds to a module's page.
    ///
    /// - `self`: The graph.
    /// - `index`: The module.
    /// - Returns: The Markdown; null when the module holds no others; `error.OutOfMemory`.
    pub fn modulePage(self: *const Self, index: usize) !?[]const u8 {
        const topics = try self.moduleTopics(index) orelse return null;
        const path = try self.collector.linkPath(index) orelse return null;
        return try self.collector.arena.print("# ``{s}``\n{s}", .{ path, topics });
    }

    /// Writes one symbol.
    ///
    /// - `self`: The graph.
    /// - `json`: Where it goes.
    /// - `index`: The symbol.
    /// - Returns: The writer's errors; `error.OutOfMemory`.
    fn writeSymbol(self: *const Self, json: *std.json.Stringify, index: usize) !void {
        const symbol = self.collector.symbols.items[index];
        const arena = self.collector.arena;
        const fragments = try mod.SymbolFragments.build(self.collector, index);
        const lines = try mod.SymbolComment.build(self.collector, index);

        try json.beginObject();
        try json.objectField("identifier");
        try json.write(.{ .precise = try self.collector.identifier(index), .interfaceLanguage = "zig" });
        try json.objectField("kind");
        try json.write(.{
            .identifier = try arena.print("zig.{s}", .{self.collector.kindIdentifier(symbol)}),
            .displayName = symbol.kind.label(),
        });
        try json.objectField("names");
        try json.beginObject();
        try json.objectField("title");
        try json.write(symbol.name);
        // The sidebar shows names alone; whole signatures are cut off there.
        try json.objectField("navigator");
        try Self.writeFragments(json, &.{mod.SymbolFragment{ .kind = .identifier, .spelling = symbol.name }});
        if (fragments.len > 0) {
            try json.objectField("subHeading");
            try Self.writeFragments(json, fragments);
        }
        try json.endObject();
        try json.objectField("pathComponents");
        try json.write(try self.pathOf(index));
        try json.objectField("accessLevel");
        const access = if (symbol.is_pub) "public" else "private";
        try json.write(access);
        if (fragments.len > 0) {
            try json.objectField("declarationFragments");
            try Self.writeFragments(json, fragments);
        }
        if (lines.len > 0) {
            try json.objectField("docComment");
            try json.beginObject();
            try json.objectField("lines");
            try json.beginArray();
            for (lines) |line| {
                try json.write(.{ .text = line });
            }
            try json.endArray();
            try json.endObject();
        }
        try json.endObject();
    }

    /// Writes a signature.
    ///
    /// - `json`: Where it goes.
    /// - `fragments`: Its pieces.
    /// - Returns: The writer's errors.
    fn writeFragments(json: *std.json.Stringify, fragments: []const mod.SymbolFragment) !void {
        try json.beginArray();
        for (fragments) |fragment| {
            try json.beginObject();
            try json.objectField("kind");
            try json.write(@tagName(fragment.kind));
            try json.objectField("spelling");
            try json.write(fragment.spelling);
            if (fragment.target) |target| {
                try json.objectField("preciseIdentifier");
                try json.write(target);
            }
            try json.endObject();
        }
        try json.endArray();
    }

    /// Returns the names from the project down to a symbol.
    ///
    /// - `self`: The graph.
    /// - `index`: The symbol.
    /// - Returns: The names, the project's left out; `error.OutOfMemory`.
    fn pathOf(self: *const Self, index: usize) ![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        var at: ?usize = index;
        while (at) |here| {
            const symbol = self.collector.symbols.items[here];
            try names.append(self.collector.arena, symbol.name);
            at = symbol.parent;
        }
        std.mem.reverse([]const u8, names.items);
        return names.items;
    }

    /// Returns the list of modules on a page.
    ///
    /// - `self`: The graph.
    /// - `parent`: The module whose page it is, or null for the project's.
    /// - Returns: The Markdown; null when there are none; `error.OutOfMemory`.
    fn moduleTopics(self: *const Self, parent: ?usize) !?[]const u8 {
        const arena = self.collector.arena;
        var paths: std.ArrayList([]const u8) = .empty;
        for (self.collector.symbols.items, 0..) |symbol, index| {
            if (symbol.kind == .module and symbol.is_listed and std.meta.eql(symbol.parent, parent)) {
                try paths.append(arena, try self.collector.linkPath(index) orelse continue);
            }
        }
        if (paths.items.len == 0) {
            return null;
        }
        std.mem.sort([]const u8, paths.items, {}, mod.SymbolCollector.isBefore);
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(arena, "\n## Topics\n\n### Modules\n\n");
        for (paths.items) |path| {
            try out.appendSlice(arena, try arena.print("- ``{s}``\n", .{path}));
        }
        return out.items;
    }

    /// Returns the project's root file.
    ///
    /// - `self`: The graph.
    /// - Returns: `module.zig`, else `root.zig`; null when it has neither.
    fn rootFile(self: *const Self) ?usize {
        return self.collector.paths.get("module.zig") orelse self.collector.paths.get("root.zig");
    }

    /// Returns what of a README introduces the project: its tagline and its Overview, or all of it without an Overview.
    ///
    /// - `self`: The graph.
    /// - `source`: The README.
    /// - Returns: The lines, without the title; `error.OutOfMemory`.
    fn introduction(self: *const Self, source: []const u8) ![]const []const u8 {
        const arena = self.collector.arena;
        var tagline: std.ArrayList([]const u8) = .empty;
        var overview: std.ArrayList([]const u8) = .empty;
        var all: std.ArrayList([]const u8) = .empty;
        var fence = false;
        var in_overview = false;
        var has_section = false;
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, " \r");
            fence = fence != mod.SymbolComment.isFence(line);
            if (!fence and std.mem.startsWith(u8, line, "# ")) {
                continue;
            }
            if (!fence and std.mem.startsWith(u8, line, "## ")) {
                has_section = true;
                in_overview = std.mem.eql(u8, line, "## Overview");
            }
            // DocC takes the first paragraph as the summary, but not a quotation.
            const is_quote = !has_section and std.mem.startsWith(u8, line, "> ");
            const text = if (is_quote) line[2..] else line;
            if (!has_section) {
                try tagline.append(arena, text);
            }
            if (in_overview) {
                try overview.append(arena, text);
            }
            try all.append(arena, text);
        }
        // The rest would push the lists of modules and types far down the page.
        if (overview.items.len == 0) {
            return all.items;
        }
        try tagline.appendSlice(arena, overview.items);
        return tagline.items;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Graphs over sources given as text, for the tests.
const TestGraph = struct {
    const Self = @This();

    /// Returns a finished collector over a project with one module.
    ///
    /// - `arena`: Owns it.
    /// - Returns: The collector; `error.OutOfMemory`.
    fn collect(arena: std.mem.Allocator) !mod.SymbolCollector {
        var collector = mod.SymbolCollector.init(arena, "proj");
        try collector.addSource("module.zig", "//! The project.\n//!\n//! It has a `Client` for a <name>.\n");
        try collector.addSource("net/module.zig", "/// Says \"hi\" \\ bye.\npub const Client = struct { fn go() void {} };\n");
        try collector.finish(false);
        return collector;
    }
};

test "the graph is JSON with a symbol and a parent for each declaration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestGraph.collect(arena.allocator());
    var out = std.Io.Writer.Allocating.init(arena.allocator());
    try (SymbolGraph{ .collector = &collector }).writeGraph(&out.writer);

    const parsed = try std.json.parseFromSliceLeaky(zigbuildx.testing.TestSymbolGraph, arena.allocator(), out.written(), .{ .ignore_unknown_fields = true });
    try std.testing.expectEqual(3, parsed.symbols.len);
    try std.testing.expectEqualStrings("zig:proj:net/module.zig", parsed.symbols[0].identifier.precise);
    try std.testing.expectEqualStrings("Says \"hi\" \\ bye.", parsed.symbols[1].docComment.lines[0].text);
    try std.testing.expectEqualStrings("private", parsed.symbols[2].accessLevel);
    try std.testing.expectEqual(3, parsed.symbols[2].pathComponents.len);
    try std.testing.expectEqual(2, parsed.relationships.len);
    try std.testing.expectEqualStrings("zig:proj:net/module.zig:Client", parsed.relationships[1].target);
}

test "the project's page is the README's tagline and Overview, all of it without one, or the root file's comment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestGraph.collect(arena.allocator());
    const graph = SymbolGraph{ .collector = &collector };
    const head = "# ``proj``\n\n@Metadata {\n  @TitleHeading(\"Package\")\n}\n\n";
    const topics = "\n## Topics\n\n### Modules\n\n- ``proj/net``\n";
    try std.testing.expectEqualStrings(head ++ "\nA tool.\n\n## Overview\n\n```\n## Setup\n```\n\n" ++ topics, try graph.projectPage("# proj\n\n> A tool.\n\n## Overview\n\n```\n## Setup\n```\n\n## Setup\n\nMore.\n"));
    try std.testing.expectEqualStrings(head ++ "\nA tool.\n\n## Setup\n\n<b>More.\n" ++ topics, try graph.projectPage("# proj\n\nA tool.\n\n## Setup\n\n<b>More."));
    try std.testing.expectEqualStrings(head ++ "The project.\n\nIt has a [`Client`](doc:proj/net/Client) for a \\<name>.\n" ++ topics, try graph.projectPage(null));
}
