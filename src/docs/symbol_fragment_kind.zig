/// What a piece of a signature is, by DocC's own names, which decide its color.
pub const SymbolFragmentKind = enum {
    const Self = @This();
    attribute,
    identifier,
    internalParam,
    keyword,
    number,
    string,
    text,
    typeIdentifier,
};
