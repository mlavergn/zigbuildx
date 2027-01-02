//! Barrel for `src/testing/`: fixtures for the tests.

const std = @import("std");

/// An `ar` archive's members, as the `Deb` tests read them back.
pub const TestArMembers = @import("test_ar_members.zig").TestArMembers;
/// A lazy dependency on disk, as the build runner's package table writes one.
pub const TestFetched = @import("test_fetched.zig").TestFetched;
/// What a child process did, for the end-to-end `Vendor` test.
pub const TestOutcome = @import("test_outcome.zig").TestOutcome;
/// A symbol graph's JSON, as the `SymbolGraph` tests read it back.
pub const TestSymbolGraph = @import("test_symbol_graph.zig").TestSymbolGraph;
/// A scratch tree of git repositories and a consumer, for the tests.
pub const TestTree = @import("test_tree.zig").TestTree;
/// A lazy dependency not fetched yet, as the build runner's package table writes one.
pub const TestUnfetched = @import("test_unfetched.zig").TestUnfetched;
/// Builds in-memory zips for the tests.
pub const ZipBuilder = @import("zip_builder.zig").ZipBuilder;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
