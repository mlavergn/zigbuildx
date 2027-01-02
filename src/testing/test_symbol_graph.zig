/// A symbol graph's JSON, as `SymbolGraph`'s tests read it back.
pub const TestSymbolGraph = struct {
    const Self = @This();
    /// Its symbols.
    symbols: []const struct {
        identifier: struct { precise: []const u8 },
        accessLevel: []const u8,
        pathComponents: []const []const u8,
        docComment: struct { lines: []const struct { text: []const u8 } } = .{ .lines = &.{} },
    },
    /// Which symbol each one is a member of.
    relationships: []const struct { source: []const u8, target: []const u8 },
};
