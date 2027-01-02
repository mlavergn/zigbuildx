//! Barrel for `src/docs/`: Zig's generated documentation, extended and served, and a DocC site of its own.

const std = @import("std");

/// Extends Zig's generated documentation.
pub const Docs = @import("docs.zig").Docs;
/// What `Docs.addSite` documents, and how.
pub const DocsSiteOptions = @import("docs.zig").DocsSiteOptions;
/// Serves a docs site on loopback for `Docs.addServe`.
pub const DocsServer = @import("docs_server.zig").DocsServer;
/// The host tool's `docs-site` command.
pub const DocsSite = @import("docs_site.zig").DocsSite;
/// One declaration, and its place among the others.
pub const Symbol = @import("symbol.zig").Symbol;
/// Finds every declaration in a source directory, and what each name refers to.
pub const SymbolCollector = @import("symbol_collector.zig").SymbolCollector;
/// One parsed source file.
pub const SymbolFile = @import("symbol_collector.zig").SymbolFile;
/// A file's or a type's names.
pub const SymbolScope = @import("symbol_collector.zig").SymbolScope;
/// Turns a doc comment into the Markdown DocC reads.
pub const SymbolComment = @import("symbol_comment.zig").SymbolComment;
/// A piece of a signature.
pub const SymbolFragment = @import("symbol_fragment.zig").SymbolFragment;
/// What a piece of a signature is.
pub const SymbolFragmentKind = @import("symbol_fragment_kind.zig").SymbolFragmentKind;
/// Splits a signature into the pieces DocC colors and links.
pub const SymbolFragments = @import("symbol_fragments.zig").SymbolFragments;
/// Writes the symbol graph and the catalog `docc` reads.
pub const SymbolGraph = @import("symbol_graph.zig").SymbolGraph;
/// What a declaration is.
pub const SymbolKind = @import("symbol_kind.zig").SymbolKind;
/// What an expression or a name leads to.
pub const SymbolTarget = @import("symbol_target.zig").SymbolTarget;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
