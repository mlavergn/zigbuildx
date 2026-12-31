/// A lazy dependency not fetched yet, shaped as the build runner's package table writes one.
pub const TestUnfetched = struct {
    const Self = @This();
    /// The runner knows the package but has not fetched it.
    pub const available = false;
};
