const std = @import("std");

/// What a documented symbol is, as its page's label says.
pub const SymbolKind = enum {
    const Self = @This();

    /// A directory with a `module.zig`.
    module,
    /// A struct, or a file that is one.
    structure,
    /// An `opaque` type.
    opaqueType,
    /// An enum.
    enumeration,
    /// A field of an enum.
    enumCase,
    /// A union, tagged or not.
    unionType,
    /// An `error{…}` declaration, or several merged.
    errorSet,
    /// One error of an error set.
    errorCase,
    /// A function at the top of a file.
    function,
    /// A function that returns a type.
    typeFunction,
    /// A function in a type, called on a value.
    instanceMethod,
    /// A function in a type, called on the type.
    staticMethod,
    /// A field of a struct or union.
    field,
    /// A `const` that is not a type.
    constant,
    /// A `var`.
    variable,
    /// A `const` that names a type declared elsewhere.
    typeAlias,

    /// Returns the label above the symbol's title.
    ///
    /// - `self`: The kind.
    /// - Returns: The label, in title case.
    pub fn label(self: *const Self) []const u8 {
        return switch (self.*) {
            .module => "Module",
            .structure => "Structure",
            .opaqueType => "Opaque Type",
            .enumeration => "Enumeration",
            .enumCase => "Case",
            .unionType => "Union",
            .errorSet => "Error Set",
            .errorCase => "Error",
            .function => "Function",
            .typeFunction => "Type Function",
            .instanceMethod => "Instance Method",
            .staticMethod => "Static Method",
            .field => "Field",
            .constant => "Constant",
            .variable => "Variable",
            .typeAlias => "Type Alias",
        };
    }

    /// Returns DocC's identifier for the kind, which groups it in lists; DocC leaves out a symbol whose kind it does not know.
    ///
    /// - `self`: The kind.
    /// - `in_type`: Whether the symbol is a member of a type.
    /// - Returns: The identifier, without a language prefix.
    pub fn identifier(self: *const Self, in_type: bool) []const u8 {
        return switch (self.*) {
            .module => "namespace",
            .structure, .opaqueType, .typeFunction => "struct",
            .enumeration, .errorSet => "enum",
            .enumCase, .errorCase => "enum.case",
            .unionType => "union",
            .function => "func",
            .instanceMethod => "method",
            .staticMethod => "type.method",
            .field => "property",
            .constant, .variable => if (in_type) "type.property" else "var",
            .typeAlias => "typealias",
        };
    }

    /// Reports whether the symbol names a type.
    ///
    /// - `self`: The kind.
    /// - Returns: `true` for types, functions returning one, and aliases of one.
    pub fn isType(self: *const Self) bool {
        return switch (self.*) {
            .structure, .opaqueType, .enumeration, .unionType, .errorSet, .typeFunction, .typeAlias => true,
            else => false,
        };
    }

    /// Reports whether the symbol is a function.
    ///
    /// - `self`: The kind.
    /// - Returns: `true` for functions and methods.
    pub fn isFunction(self: *const Self) bool {
        return switch (self.*) {
            .function, .typeFunction, .instanceMethod, .staticMethod => true,
            else => false,
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "a constant's identifier depends on where it is, and every kind has a label" {
    try std.testing.expectEqualStrings("var", SymbolKind.constant.identifier(false));
    try std.testing.expectEqualStrings("type.property", SymbolKind.constant.identifier(true));
    try std.testing.expect(SymbolKind.typeFunction.isType() and SymbolKind.typeFunction.isFunction());
    for (std.enums.values(SymbolKind)) |kind| {
        try std.testing.expect(kind.label().len > 0);
    }
}
