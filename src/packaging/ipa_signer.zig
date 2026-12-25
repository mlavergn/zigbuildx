const mod = @import("module.zig");

/// What signs and uploads, in the signing tool: an object there, reached
/// through its functions, since only that tool has zigcodesign.
pub const IpaSigner = struct {
    const Self = @This();
    /// The object.
    context: *anyopaque,
    /// Signs a bundle in place, logging why when it cannot.
    sign: *const fn (context: *anyopaque, signature: mod.IpaSignature) error{IpaFailed}!void,
    /// Uploads the `.ipa` of the bundle signed last, whose signature asked for it; logs why when it cannot.
    upload: *const fn (context: *anyopaque, ipa: []const u8, platform: mod.IpaPlatform) error{IpaFailed}!void,
};
