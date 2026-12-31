const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// A product's entry in `package.zon` and its install directory for the
/// target's OS, or why there is none: what `Install.resolve` and
/// `UserInstall.add` both look up.
pub const InstallLookup = struct {
    const Self = @This();

    /// The product, from `package.zon`; null with `problem`.
    product: ?zigbuildx.packaging.PackageProduct = null,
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
        var info: zigbuildx.packaging.PackageInfo = undefined;
        if (zigbuildx.packaging.Package.loadInfo(b, &info) catch @panic("OOM")) |message| {
            return Self{ .problem = message };
        }
        const product = info.product(options.name) orelse {
            return Self{ .problem = b.fmt("{s}: no products entry is named \"{s}\"", .{ zigbuildx.packaging.PackageInfo.file_name, options.name }) };
        };
        const os = options.target.result.os.tag;
        const directory = (Self.directoryFor(b.allocator, &info, product, os) catch @panic("OOM")) orelse {
            return Self{ .problem = b.fmt("{s}: no install directory for {s}; Install covers macOS, Windows and Linux", .{ product.name, @tagName(os) }) };
        };
        return Self{ .product = product, .directory = directory };
    }

    /// Returns a product's install directory on one OS, from `package.zon`'s `.paths.bin` or zigbuildx's layout.
    ///
    /// - `allocator`: Owns the directory.
    /// - `info`: `package.zon`, completed and checked.
    /// - `product`: The product.
    /// - `os`: The target's OS.
    /// - Returns: The directory, `~`, `%LOCALAPPDATA%` and `%USERPROFILE%` still to fill in, or null for an OS the layout does not cover; allocation errors.
    pub fn directoryFor(allocator: std.mem.Allocator, info: *const zigbuildx.packaging.PackageInfo, product: zigbuildx.packaging.PackageProduct, os: std.Target.Os.Tag) !?[]u8 {
        const layout = mod.InstallLayout.default;
        // Linux's applications share `bin` with commands; macOS's and Windows' have places of their own.
        const moved = info.paths.bin.len != 0 and (product.type == .binary or (product.type == .application and os == .linux));
        if (moved and layout.template(product.type, os) != null) {
            return try zigbuildx.packaging.PackagePaths.fill(allocator, info.paths.bin, info.product_slug, info.name, os == .windows);
        }
        return layout.directory(allocator, product.type, os, product.name, info.productFolder());
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "directoryFor moves binaries and Linux's applications to package.zon's bin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const moved = zigbuildx.packaging.PackageInfo{ .name = "acme", .product_slug = "acme", .paths = .{ .bin = "~/tools/{product_slug}/bin" } };
    const plain = zigbuildx.packaging.PackageInfo{ .name = "acme", .product_slug = "acme" };
    const app = zigbuildx.packaging.PackageProduct{ .name = "Acme", .type = .application };
    const cli = zigbuildx.packaging.PackageProduct{ .name = "acmectl", .type = .binary };
    const daemon = zigbuildx.packaging.PackageProduct{ .name = "acmed", .type = .daemon };
    const cases = [_]struct { *const zigbuildx.packaging.PackageInfo, zigbuildx.packaging.PackageProduct, std.Target.Os.Tag, []const u8 }{
        .{ &moved, cli, .linux, "~/tools/acme/bin" },
        .{ &moved, cli, .windows, "~\\tools\\acme\\bin" },
        .{ &moved, app, .linux, "~/tools/acme/bin" },
        .{ &moved, app, .macos, "~/Applications" },
        .{ &moved, daemon, .linux, "~/.local/share/acme" },
        .{ &plain, cli, .macos, "~/.local/bin" },
    };
    for (cases) |case| {
        try std.testing.expectEqualStrings(case[3], (try InstallLookup.directoryFor(allocator, case[0], case[1], case[2])).?);
    }
    try std.testing.expectEqual(null, try InstallLookup.directoryFor(allocator, &moved, cli, .freebsd));
}
