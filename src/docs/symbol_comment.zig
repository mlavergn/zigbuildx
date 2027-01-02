const std = @import("std");
const mod = @import("module.zig");

/// A Markdown link, `[text](url)`.
const Link = struct {
    const Self = @This();
    /// What it shows.
    text: []const u8,
    /// Where it goes.
    url: []const u8,
    /// Its whole length in the source.
    len: usize,

    /// Reports whether it goes to another site, the only links that still work in this one.
    ///
    /// - `self`: The link.
    /// - Returns: `true` for a URL with a scheme.
    fn isExternal(self: *const Self) bool {
        return std.mem.find(u8, self.url, "://") != null or std.mem.startsWith(u8, self.url, "mailto:");
    }
};

/// Turns a doc comment, or a README's text, into the Markdown DocC reads.
///
/// DocC has forms of its own for parameters and return values, gives `<`, `@`
/// and double backticks a meaning Zig's comments do not intend, and reports
/// every link it cannot follow.
pub const SymbolComment = struct {
    const Self = @This();

    /// What names in the text mean.
    collector: *const mod.SymbolCollector,
    /// The scope the text is written in.
    scope: usize,
    /// The symbol it documents, which it does not link to; null for the project.
    symbol: ?usize,
    /// Whether it is a README's, where `<name>` is HTML.
    is_readme: bool,
    /// The function's parameters; empty for anything else.
    params: []const []const u8,

    /// Returns a symbol's comment as DocC reads it.
    ///
    /// - `collector`: The finished collector.
    /// - `index`: The symbol.
    /// - Returns: The comment's lines, the collector's arena's; empty when it has none; `error.OutOfMemory`.
    pub fn build(collector: *const mod.SymbolCollector, index: usize) ![]const []const u8 {
        const symbol = collector.symbols.items[index];
        const self = Self{
            .collector = collector,
            // Inside a type, so its comment may name its members.
            .scope = symbol.members orelse symbol.scope,
            .symbol = index,
            .is_readme = false,
            .params = try collector.parameters(index),
        };
        const lines = try collector.comment(index);
        if (symbol.kind.isFunction()) {
            return self.convert(try self.convertSections(lines));
        }
        return self.convert(lines);
    }

    /// Returns a README's or a file header's text as DocC reads it.
    ///
    /// - `collector`: The finished collector.
    /// - `scope`: The scope whose names the text uses.
    /// - `lines`: The text.
    /// - `is_readme`: Whether it is a README's.
    /// - Returns: The lines, the collector's arena's; `error.OutOfMemory`.
    pub fn buildText(collector: *const mod.SymbolCollector, scope: usize, lines: []const []const u8, is_readme: bool) ![]const []const u8 {
        const self = Self{
            .collector = collector,
            .scope = scope,
            .symbol = null,
            .is_readme = is_readme,
            .params = &.{},
        };
        return self.convert(lines);
    }

    /// Reports whether a line starts or ends a code block.
    ///
    /// - `line`: The line.
    /// - Returns: `true` for a line that starts with three backticks.
    pub fn isFence(line: []const u8) bool {
        return std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "```");
    }

    /// Gives parameters and the return value the form DocC makes sections of.
    ///
    /// - `self`: The comment.
    /// - `lines`: A function's comment.
    /// - Returns: The lines; a summary that starts with "Returns" stays the summary; `error.OutOfMemory`.
    fn convertSections(self: *const Self, lines: []const []const u8) ![]const []const u8 {
        const arena = self.collector.arena;
        var out: std.ArrayList([]const u8) = .empty;
        var fence = false;
        for (lines, 0..) |line, at| {
            fence = fence != Self.isFence(line);
            if (!fence) {
                if (self.parameterOf(line)) |parameter| {
                    try out.append(arena, try arena.print("- Parameter {s}: {s}", .{ parameter[0], parameter[1] }));
                    continue;
                }
                const opens = at > 0 and (lines[at - 1].len == 0 or std.mem.startsWith(u8, lines[at - 1], "- "));
                if (opens and std.mem.startsWith(u8, line, "Returns ")) {
                    try out.append(arena, try arena.print("- Returns: {s}", .{line["Returns ".len..]}));
                    continue;
                }
            }
            try out.append(arena, line);
        }
        return out.items;
    }

    /// Returns the parameter a line describes.
    ///
    /// - `self`: The comment.
    /// - `line`: The line.
    /// - Returns: Its name and description; null for any other line, and a name that is no parameter.
    fn parameterOf(self: *const Self, line: []const u8) ?[2][]const u8 {
        const rest = std.mem.cutPrefix(u8, line, "- `") orelse return null;
        const end = std.mem.find(u8, rest, "`:") orelse return null;
        if (!self.isParameter(rest[0..end])) {
            return null;
        }
        return .{ rest[0..end], std.mem.trim(u8, rest[end + 2 ..], " ") };
    }

    /// Reports whether a name is one of the function's parameters.
    ///
    /// - `self`: The comment.
    /// - `name`: The name.
    /// - Returns: `true` when it is.
    fn isParameter(self: *const Self, name: []const u8) bool {
        for (self.params) |param| {
            if (std.mem.eql(u8, param, name)) {
                return true;
            }
        }
        return false;
    }

    /// Converts every paragraph, leaving code blocks alone.
    ///
    /// - `self`: The comment.
    /// - `lines`: The text.
    /// - Returns: The lines; `error.OutOfMemory`.
    fn convert(self: *const Self, lines: []const []const u8) ![]const []const u8 {
        const arena = self.collector.arena;
        var out: std.ArrayList([]const u8) = .empty;
        var paragraph: std.ArrayList([]const u8) = .empty;
        var fence = false;
        for (lines, 0..) |line, at| {
            const marks = Self.isFence(line);
            const after_blank = at == 0 or std.mem.trim(u8, lines[at - 1], " ").len == 0;
            const is_indented = after_blank and paragraph.items.len == 0 and std.mem.startsWith(u8, line, "    ");
            if (!fence and !marks and !is_indented and line.len > 0) {
                try paragraph.append(arena, line);
                continue;
            }
            // A code span may run over a line's end, so a paragraph is converted whole.
            try self.flush(&out, &paragraph);
            try out.append(arena, line);
            fence = fence != marks;
        }
        try self.flush(&out, &paragraph);
        return out.items;
    }

    /// Converts the paragraph gathered so far, and empties it.
    ///
    /// - `self`: The comment.
    /// - `out`: Where its lines go.
    /// - `paragraph`: The paragraph's lines.
    /// - Returns: `error.OutOfMemory`.
    fn flush(self: *const Self, out: *std.ArrayList([]const u8), paragraph: *std.ArrayList([]const u8)) !void {
        if (paragraph.items.len == 0) {
            return;
        }
        const arena = self.collector.arena;
        const text = try self.convertText(try std.mem.join(arena, "\n", paragraph.items));
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            try out.append(arena, line);
        }
        paragraph.clearRetainingCapacity();
    }

    /// Converts a paragraph: names become links, links out of the site become text, and what DocC would misread is escaped.
    ///
    /// - `self`: The comment.
    /// - `text`: The paragraph.
    /// - Returns: The converted text; `error.OutOfMemory`.
    fn convertText(self: *const Self, text: []const u8) std.mem.Allocator.Error![]const u8 {
        const arena = self.collector.arena;
        var out: std.ArrayList(u8) = .empty;
        var at: usize = 0;
        while (at < text.len) {
            const rest = text[at..];
            switch (text[at]) {
                '\\' => {
                    const len = @min(2, rest.len);
                    try out.appendSlice(arena, rest[0..len]);
                    at += len;
                },
                '`' => {
                    const len = Self.codeLength(rest);
                    try out.appendSlice(arena, try self.convertCode(rest[0..len]));
                    at += len;
                },
                '!', '[' => {
                    const is_image = text[at] == '!';
                    const link = Self.linkAt(rest[@intFromBool(is_image)..]) orelse {
                        try out.append(arena, text[at]);
                        at += 1;
                        continue;
                    };
                    const len = link.len + @intFromBool(is_image);
                    if (link.isExternal()) {
                        try out.appendSlice(arena, rest[0..len]);
                    } else if (!is_image) {
                        try out.appendSlice(arena, try self.convertText(link.text));
                    }
                    at += len;
                },
                '<' => {
                    // In a README it is HTML, which DocC drops; in a comment, a placeholder.
                    const is_link = std.mem.startsWith(u8, rest, "<http");
                    const is_tag = rest.len > 1 and (std.ascii.isAlphabetic(rest[1]) or rest[1] == '/');
                    if (!self.is_readme and is_tag and !is_link) {
                        try out.append(arena, '\\');
                    }
                    try out.append(arena, '<');
                    at += 1;
                },
                '@' => {
                    // At a line's start, `@Name` is one of DocC's directives.
                    const start = if (std.mem.findScalarLast(u8, text[0..at], '\n')) |end| end + 1 else 0;
                    const line = text[start..at];
                    if (std.mem.trim(u8, line, " ").len == 0) {
                        try out.append(arena, '\\');
                    }
                    try out.append(arena, '@');
                    at += 1;
                },
                else => |c| {
                    try out.append(arena, c);
                    at += 1;
                },
            }
        }
        return out.items;
    }

    /// Converts a code span: a link when it names a listed symbol, else the same code.
    ///
    /// - `self`: The comment.
    /// - `span`: The span, with its backticks.
    /// - Returns: The Markdown; `error.OutOfMemory`.
    fn convertCode(self: *const Self, span: []const u8) ![]const u8 {
        const arena = self.collector.arena;
        const ticks = span.len - std.mem.trimStart(u8, span, "`").len;
        if (ticks > 2 or ticks * 2 >= span.len) {
            return span;
        }
        const code = span[ticks .. span.len - ticks];
        if (std.mem.findScalar(u8, code, '`') != null) {
            return span;
        }
        if (try self.linkOf(code)) |path| {
            return arena.print("[`{s}`](doc:{s})", .{ code, path });
        }
        // Two backticks would be a link to DocC.
        return arena.print("`{s}`", .{code});
    }

    /// Returns the link path of the symbol a code span names.
    ///
    /// - `self`: The comment.
    /// - `code`: The span's text.
    /// - Returns: The path; null for a parameter, the symbol itself, a lone name that is no type or function, and anything unknown; `error.OutOfMemory`.
    fn linkOf(self: *const Self, code: []const u8) !?[]const u8 {
        const path = std.mem.cutSuffix(u8, code, "()") orelse code;
        var names = std.mem.splitScalar(u8, path, '.');
        while (names.next()) |name| {
            if (!std.zig.isValidId(name)) {
                return null;
            }
        }
        if (self.isParameter(path)) {
            return null;
        }
        const index = self.collector.findListed(self.scope, path) orelse return null;
        const kind = self.collector.symbols.items[index].kind;
        const is_lone = std.mem.findScalar(u8, path, '.') == null;
        if (index == self.symbol or (is_lone and !kind.isType() and !kind.isFunction())) {
            return null;
        }
        return self.collector.linkPath(index);
    }

    /// Returns the length of the code span a text starts with.
    ///
    /// - `text`: The text, from its first backtick.
    /// - Returns: The span's length; the backticks' own when nothing closes them.
    fn codeLength(text: []const u8) usize {
        const ticks = text.len - std.mem.trimStart(u8, text, "`").len;
        var at = ticks;
        while (std.mem.findScalarPos(u8, text, at, '`')) |start| {
            const run = text[start..].len - std.mem.trimStart(u8, text[start..], "`").len;
            if (run == ticks) {
                return start + run;
            }
            at = start + run;
        }
        return ticks;
    }

    /// Returns the Markdown link a text starts with.
    ///
    /// - `text`: The text, from its `[`.
    /// - Returns: The link; null when it is not one.
    fn linkAt(text: []const u8) ?Link {
        if (text.len == 0 or text[0] != '[') {
            return null;
        }
        var depth: usize = 0;
        for (text, 0..) |c, at| {
            switch (c) {
                '[' => depth += 1,
                ']' => depth -= 1,
                else => {},
            }
            if (depth > 0) {
                continue;
            }
            if (!std.mem.startsWith(u8, text[at + 1 ..], "(")) {
                return null;
            }
            const end = std.mem.findScalarPos(u8, text, at, ')') orelse return null;
            return Link{ .text = text[1..at], .url = text[at + 2 .. end], .len = end + 1 };
        }
        return null;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Comments of symbols in a source given as text, for the tests.
const TestComment = struct {
    const Self = @This();

    /// Expects the comment of the function `f`, or of a type `T` without one, as DocC reads it.
    ///
    /// - `source`: The comment and its declaration.
    /// - `name`: The declaration's name.
    /// - `expected`: The comment.
    /// - Returns: `error.TestExpectedEqual` when it differs; `error.OutOfMemory`.
    fn expect(source: [:0]const u8, name: []const u8, expected: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var collector = mod.SymbolCollector.init(arena.allocator(), "proj");
        try collector.addSource("a.zig", source);
        try collector.addSource("b.zig", "pub const Other = struct { size: u8, pub fn go() void {} };");
        try collector.finish(false);
        const lines = try SymbolComment.build(&collector, collector.findListed(collector.files.items[0].scope, name).?);
        try std.testing.expectEqualStrings(expected, try std.mem.join(arena.allocator(), "\n", lines));
    }
};

test "both forms of a return value become DocC's, and a summary that starts with Returns stays" {
    try TestComment.expect(
        \\/// Returns the sum.
        \\///
        \\/// - `a`: One
        \\///   number.
        \\/// - `c`: Not a parameter.
        \\/// - Returns: The sum.
        \\fn f(a: u8) u8 {}
    , "f",
        \\Returns the sum.
        \\
        \\- Parameter a: One
        \\  number.
        \\- `c`: Not a parameter.
        \\- Returns: The sum.
    );
    try TestComment.expect(
        \\/// Adds.
        \\///
        \\/// Returns the sum; `a` alone
        \\/// otherwise.
        \\fn f(a: u8) u8 {}
    , "f",
        \\Adds.
        \\
        \\- Returns: the sum; `a` alone
        \\otherwise.
    );
}

test "names become links, and what DocC would misread is escaped" {
    try TestComment.expect(
        \\/// Uses `Other`, `Other.go()`, ``Other.size``, `T`, `size`, and `std.mem`.
        \\///
        \\/// See [the `Other` guide](GUIDE.md), [Zig](https://ziglang.org) and a <name>, or `<name>
        \\/// Other`.
        \\/// @import is a builtin.
        \\///
        \\/// ```
        \\/// `Other` <x>
        \\/// ```
        \\const T = struct {};
    , "T",
        \\Uses [`Other`](doc:proj/Other), [`Other.go()`](doc:proj/Other/go), [`Other.size`](doc:proj/Other/size), `T`, `size`, and `std.mem`.
        \\
        \\See the [`Other`](doc:proj/Other) guide, [Zig](https://ziglang.org) and a \<name>, or `<name>
        \\Other`.
        \\\@import is a builtin.
        \\
        \\```
        \\`Other` <x>
        \\```
    );
}
