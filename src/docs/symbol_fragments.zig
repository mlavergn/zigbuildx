const std = @import("std");
const mod = @import("module.zig");

/// Splits a symbol's signature into the pieces DocC colors and links.
///
/// A signature is one line: a container ends before its `{`, and a value
/// written over several lines is left out.
pub const SymbolFragments = struct {
    const Self = @This();

    /// Where the symbol is, and what names in its signature mean.
    collector: *const mod.SymbolCollector,
    /// The symbol.
    symbol: mod.Symbol,
    /// The file's tree.
    tree: *const std.zig.Ast,
    /// The names of its parameters, which hide any type of the same name.
    params: []const []const u8,
    /// The pieces so far.
    fragments: std.ArrayList(mod.SymbolFragment) = .empty,

    /// Returns a symbol's signature.
    ///
    /// - `collector`: The finished collector.
    /// - `index`: The symbol.
    /// - Returns: The pieces, the collector's arena's; empty for a module or a file; `error.OutOfMemory`.
    pub fn build(collector: *const mod.SymbolCollector, index: usize) ![]const mod.SymbolFragment {
        const symbol = collector.symbols.items[index];
        var self = Self{
            .collector = collector,
            .symbol = symbol,
            .tree = &collector.files.items[symbol.file].tree,
            .params = try collector.parameters(index),
        };
        if (symbol.kind == .errorCase) {
            try self.append(.identifier, symbol.name, null);
            return self.fragments.items;
        }
        const node = symbol.node orelse return self.fragments.items;
        var buffer: [1]std.zig.Ast.Node.Index = undefined;
        if (self.tree.fullFnProto(&buffer, node)) |proto| {
            try self.appendTokens(symbol.token, self.tree.lastToken(proto.ast.proto_node));
        } else if (self.tree.fullVarDecl(node)) |declaration| {
            try self.appendValued(declaration.ast.init_node.unwrap(), self.tree.lastToken(node));
        } else if (self.tree.fullContainerField(node)) |field| {
            try self.appendValued(field.ast.value_expr.unwrap(), self.tree.lastToken(node));
        }
        return self.fragments.items;
    }

    /// Appends a declaration that may have a value, without the body or the several lines of one.
    ///
    /// - `self`: The signature.
    /// - `value`: The value.
    /// - `last`: The declaration's last token.
    /// - Returns: `error.OutOfMemory`.
    fn appendValued(self: *Self, value: ?std.zig.Ast.Node.Index, last: std.zig.Ast.TokenIndex) !void {
        const node = value orelse return self.appendTokens(self.symbol.token, last);
        const first = self.tree.firstToken(node);
        if (self.tree.nodeTag(node) == .error_set_decl) {
            return self.appendTokens(self.symbol.token, first);
        }
        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        if (self.tree.fullContainerDecl(&buffer, node)) |container| {
            var brace = container.ast.main_token;
            while (self.tree.tokenTag(brace) != .l_brace) {
                brace += 1;
            }
            return self.appendTokens(self.symbol.token, brace - 1);
        }
        if (self.tree.tokensOnSameLine(first, self.tree.lastToken(node))) {
            return self.appendTokens(self.symbol.token, last);
        }
        try self.appendTokens(self.symbol.token, first - 1);
        try self.append(.text, " …", null);
    }

    /// Appends a run of tokens, with one space wherever the source has any, but none for a line break inside brackets.
    ///
    /// - `self`: The signature.
    /// - `first`: The first token.
    /// - `last`: The last.
    /// - Returns: `error.OutOfMemory`.
    fn appendTokens(self: *Self, first: std.zig.Ast.TokenIndex, last: std.zig.Ast.TokenIndex) !void {
        var previous: ?std.zig.Ast.TokenIndex = null;
        // What the names before this one lead to, in a path such as `mod.Client`.
        var path: mod.SymbolTarget = .unknown;
        var token = first;
        while (token <= last) : (token += 1) {
            const tag = self.tree.tokenTag(token);
            const closes = token < last and tag == .comma and self.tree.tokenTag(token + 1) == .r_paren;
            if (tag == .doc_comment or closes) {
                continue;
            }
            if (previous) |before| {
                const before_tag = self.tree.tokenTag(before);
                const end = self.tree.tokenStart(before) + self.tree.tokenSlice(before).len;
                const gap = self.tree.source[end..self.tree.tokenStart(token)];
                const is_broken = std.mem.findScalar(u8, gap, '\n') != null;
                const hugs = before_tag == .l_paren or tag == .r_paren;
                if (gap.len > 0 and !(is_broken and hugs)) {
                    try self.append(.text, " ", null);
                }
            }
            if (tag == .identifier) {
                const is_member = previous != null and self.tree.tokenTag(previous.?) == .period;
                const above: ?mod.SymbolTarget = if (is_member) path else null;
                path = try self.appendName(token, above);
            } else {
                try self.append(Self.tokenKind(tag), self.tree.tokenSlice(token), null);
                if (tag != .period) {
                    path = .unknown;
                }
            }
            previous = token;
        }
    }

    /// Appends a name: the symbol's own, a parameter's, or one that may link to a type.
    ///
    /// - `self`: The signature.
    /// - `token`: The name.
    /// - `path`: What the names before it lead to, when it follows a `.`.
    /// - Returns: What the names up to this one lead to; `error.OutOfMemory`.
    fn appendName(self: *Self, token: std.zig.Ast.TokenIndex, path: ?mod.SymbolTarget) !mod.SymbolTarget {
        const spelling = self.tree.tokenSlice(token);
        const name = mod.SymbolCollector.nameOf(self.tree, token);
        if (path) |above| {
            const target = self.collector.resolveMember(above, name, 0);
            try self.appendType(spelling, target, .text);
            return target;
        }
        const is_own = self.fragments.items.len == 0 or !self.hasName();
        if (is_own and std.mem.eql(u8, name, self.symbol.name)) {
            try self.append(.identifier, spelling, null);
            return .unknown;
        }
        for (self.params) |param| {
            if (std.mem.eql(u8, param, name)) {
                const is_declared = self.tree.tokenTag(token + 1) == .colon;
                const kind: mod.SymbolFragmentKind = if (is_declared) .internalParam else .text;
                try self.append(kind, spelling, null);
                return .unknown;
            }
        }
        if (std.zig.primitives.isPrimitive(name)) {
            try self.append(.typeIdentifier, spelling, null);
            return .unknown;
        }
        const target = self.collector.resolveName(self.symbol.scope, name, 0);
        try self.appendType(spelling, target, .text);
        return target;
    }

    /// Appends a name, linked when it leads to a listed type.
    ///
    /// - `self`: The signature.
    /// - `spelling`: The name as written.
    /// - `target`: What it leads to.
    /// - `otherwise`: What the name is when it leads to no type.
    /// - Returns: `error.OutOfMemory`.
    fn appendType(self: *Self, spelling: []const u8, target: mod.SymbolTarget, otherwise: mod.SymbolFragmentKind) !void {
        switch (target) {
            .symbol => |index| {
                const symbol = self.collector.symbols.items[index];
                if (symbol.kind.isType()) {
                    const id = if (symbol.is_listed) try self.collector.identifier(index) else null;
                    return self.append(.typeIdentifier, spelling, id);
                }
            },
            else => {},
        }
        try self.append(otherwise, spelling, null);
    }

    /// Reports whether the symbol's own name has been appended.
    ///
    /// - `self`: The signature.
    /// - Returns: `true` once it has.
    fn hasName(self: *const Self) bool {
        for (self.fragments.items) |fragment| {
            if (fragment.kind == .identifier) {
                return true;
            }
        }
        return false;
    }

    /// Appends a piece, joining it to the one before when both are plain text.
    ///
    /// - `self`: The signature.
    /// - `kind`: What it is.
    /// - `spelling`: Its text.
    /// - `target`: The identifier of the symbol it links to.
    /// - Returns: `error.OutOfMemory`.
    fn append(self: *Self, kind: mod.SymbolFragmentKind, spelling: []const u8, target: ?[]const u8) !void {
        const arena = self.collector.arena;
        if (kind == .text and self.fragments.items.len > 0) {
            const last = &self.fragments.items[self.fragments.items.len - 1];
            if (last.kind == .text) {
                last.spelling = try std.mem.concat(arena, u8, &.{ last.spelling, spelling });
                return;
            }
        }
        try self.fragments.append(arena, mod.SymbolFragment{ .kind = kind, .spelling = spelling, .target = target });
    }

    /// Returns what a token that is not a name is.
    ///
    /// - `tag`: The token's tag.
    /// - Returns: Its kind; text for an operator or a bracket.
    fn tokenKind(tag: std.zig.Token.Tag) mod.SymbolFragmentKind {
        return switch (tag) {
            .builtin => .attribute,
            .number_literal => .number,
            .string_literal, .char_literal, .multiline_string_literal_line => .string,
            else => if (std.mem.startsWith(u8, @tagName(tag), "keyword_")) .keyword else .text,
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Signatures of symbols in a source given as text, for the tests.
const TestFragments = struct {
    const Self = @This();

    /// Expects a symbol's signature, with each link in `[…]`.
    ///
    /// - `source`: A file's contents.
    /// - `path`: The symbol's path in it.
    /// - `expected`: The signature.
    /// - Returns: `error.TestExpectedEqual` when it differs; `error.OutOfMemory`.
    fn expect(source: [:0]const u8, path: []const u8, expected: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var collector = mod.SymbolCollector.init(arena.allocator(), "proj");
        try collector.addSource("a.zig", source);
        try collector.finish(false);
        var text: std.ArrayList(u8) = .empty;
        for (try SymbolFragments.build(&collector, collector.findListed(collector.files.items[0].scope, path).?)) |fragment| {
            const format = if (fragment.target == null) fragment.spelling else try arena.allocator().print("[{s}]", .{fragment.spelling});
            try text.appendSlice(arena.allocator(), format);
        }
        try std.testing.expectEqualStrings(expected, text.items);
    }
};

test "a signature is one line, and its types link" {
    const source =
        \\const Mode = enum { fast };
        \\pub const Thing = struct {
        \\    const Self = @This();
        \\    mode: Mode = .fast,
        \\    table: [2]u8 = .{
        \\        1,
        \\        2,
        \\    },
        \\    pub fn run(
        \\        self: *Self,
        \\        /// How.
        \\        mode: Mode,
        \\    ) !Thing {}
        \\};
        \\const limit: u32 = 4;
        \\const Bits = packed struct(u8) { a: u8 };
        \\const Failure = error{ A, B };
        \\pub fn List(comptime Mode2: type, mode: Mode2) type { return struct {}; }
    ;
    try TestFragments.expect(source, "Thing", "pub const Thing = struct");
    try TestFragments.expect(source, "Thing.mode", "mode: [Mode] = .fast");
    try TestFragments.expect(source, "Thing.table", "table: [2]u8 = …");
    try TestFragments.expect(source, "Thing.run", "pub fn run(self: *[Self], mode: [Mode]) ![Thing]");
    try TestFragments.expect(source, "limit", "const limit: u32 = 4");
    try TestFragments.expect(source, "Bits", "const Bits = packed struct(u8)");
    try TestFragments.expect(source, "Failure", "const Failure = error");
    try TestFragments.expect(source, "Failure.B", "B");
    try TestFragments.expect(source, "List", "pub fn List(comptime Mode2: type, mode: Mode2) type");
}
