const std = @import("std");
const mod = @import("module.zig");

/// One declaration `SymbolCollector` found, and its place among the others.
///
/// Every index is into the collector's own lists.
pub const Symbol = struct {
    const Self = @This();

    /// What it is.
    kind: mod.SymbolKind,
    /// Its own name, without `@"…"`.
    name: []const u8,
    /// The file it is in.
    file: usize,
    /// The declaration's node; null for a module, a file that is a struct, and an error.
    node: ?std.zig.Ast.Node.Index = null,
    /// The declaration's first token, after its doc comment.
    token: std.zig.Ast.TokenIndex = 0,
    /// The scope it is declared in.
    scope: usize,
    /// The scope of its own members, when it has any.
    members: ?usize = null,
    /// The symbol its page is under; null for the project itself.
    parent: ?usize = null,
    /// Whether it and every type around it are `pub`.
    is_pub: bool,
    /// Whether it has a page; an import or a re-export has none.
    is_listed: bool = true,
    /// A re-export whose doc comment stands in for a missing one.
    comment_from: ?usize = null,
    /// Its part of a link's path; null when a link cannot tell it from a sibling.
    link: ?[]const u8 = null,
};
