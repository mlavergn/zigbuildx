/// What an expression or a name leads to.
pub const SymbolTarget = union(enum) {
    const Self = @This();
    /// Nothing known: a parameter, a primitive, or an expression that is not a path.
    unknown,
    /// Something outside the source directory: `std`, or a dependency.
    external,
    /// A file that has no symbol of its own.
    file: usize,
    /// A symbol.
    symbol: usize,
};
