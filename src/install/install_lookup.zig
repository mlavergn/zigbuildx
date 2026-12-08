const std = @import("std");
const mod = @import("module.zig");

/// A product's entry in `package.zon` and its install directory for the
/// target's OS, or why there is none: what `Install.resolve` and
/// `UserInstall.add` both look up.
pub const InstallLookup = struct {
    const Self = @This();

    /// The product, from `package.zon`; null with `problem`.
    product: ?mod.packaging.PackageProduct = null,
    /// Its directory for the target's OS, `~`, `%LOCALAPPDATA%` and
    /// `%USERPROFILE%` still to fill in; null with `problem`.
    directory: ?[]const u8 = null,
    /// Why there is no directory: `package.zon`'s problem, no such product, or
    /// a target OS other than macOS, Windows and Linux.
    problem: ?[]const u8 = null,

    /// Looks up where a product installs for the target.
    ///
    /// - `b`: The build graph.
    /// - `options`: The product and its target.
    /// - Returns: The product and its directory, or the problem.
    pub fn find(b: *std.Build, options: mod.InstallOptions) Self {
        // SAFETY: loadInfo sets it whenever it returns no problem, the only case that reads it.
        var info: mod.packaging.PackageInfo = undefined;
        if (mod.packaging.Package.loadInfo(b, &info) catch @panic("OOM")) |message| return .{ .problem = message };
        const product = info.product(options.name) orelse {
            return .{ .problem = b.fmt("{s}: no products entry is named \"{s}\"", .{ mod.packaging.PackageInfo.file_name, options.name }) };
        };
        const os = options.target.result.os.tag;
        const directory = (mod.InstallLayout.default.directory(b.allocator, product.type, os, product.name, info.productFolder()) catch @panic("OOM")) orelse {
            return .{ .problem = b.fmt("{s}: no install directory for {s}; Install covers macOS, Windows and Linux", .{ product.name, @tagName(os) }) };
        };
        return .{ .product = product, .directory = directory };
    }
};
