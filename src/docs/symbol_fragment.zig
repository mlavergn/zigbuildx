const mod = @import("module.zig");

/// A piece of a signature.
pub const SymbolFragment = struct {
    const Self = @This();
    /// What it is.
    kind: mod.SymbolFragmentKind,
    /// Its text.
    spelling: []const u8,
    /// The identifier of the symbol it links to, if any.
    target: ?[]const u8 = null,
};
