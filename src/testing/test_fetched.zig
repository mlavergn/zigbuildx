/// A lazy dependency on disk, shaped as the build runner's package table writes one.
pub const TestFetched = struct {
    const Self = @This();
    /// The package is on disk.
    pub const available = true;
    /// Where it is.
    pub const build_root = "zig-pkg/lazy-0.0.0";
};
