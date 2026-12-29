/// One program the signing tool signs, and where its signed copy goes.
pub const DeveloperIdFile = struct {
    const Self = @This();
    /// The program.
    in: []const u8,
    /// The signature's identifier.
    identifier: []const u8 = "",
    /// An entitlements plist; empty for none.
    entitlements: []const u8 = "",
    /// The signed copy.
    out: []const u8 = "",
};
