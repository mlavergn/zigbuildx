//! Barrel for `src/testing/`: fixtures for the tests.

const std = @import("std");

/// A scratch tree of git repositories and a consumer, for the tests.
pub const TestTree = @import("test_tree.zig").TestTree;
/// Builds in-memory zips for the tests.
pub const ZipBuilder = @import("zip_builder.zig").ZipBuilder;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
