const std = @import("std");
const mod = @import("module.zig");

/// What the signing tool's `developer-id` command line asks for: the programs, and the identity that signs them; `pkg`'s too.
pub const DeveloperIdRequest = struct {
    const Self = @This();
    /// The zigsecrets store; empty for an identity from files.
    store: []const u8 = "",
    /// The team's ID, whose Mac programs the store's token is kept for.
    team: []const u8 = "",
    /// The certificate's file, DER or PEM; empty for a store's.
    certificate: []const u8 = "",
    /// The key's file, PEM.
    key: []const u8 = "",
    /// The programs.
    files: std.ArrayList(mod.DeveloperIdFile) = .empty,
};
