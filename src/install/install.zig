const std = @import("std");
const mod = @import("module.zig");

/// What `Install.resolve` looks up.
pub const InstallOptions = struct {
    const Self = @This();
    /// The product's name in `package.zon`'s `.products`.
    name: []const u8,
    /// The target the product is built for; its OS picks the directory.
    target: std.Build.ResolvedTarget,
};

/// Where a product installs for one user: its install type from
/// `package.zon`'s `.products`, its directory from zigbuildx's `InstallLayout`.
///
/// The directory is fixed at build time for the target's OS, with `~`,
/// `%LOCALAPPDATA%` and `%USERPROFILE%` left in: only the machine the program
/// runs on knows its user. The program fills them in with `InstallPath`,
/// which `module` hands it, so a program that installs itself (or its
/// service) and the build agree on one place. Nothing is copied here.
pub const Install = struct {
    const Self = @This();
    /// The name to import `module` as.
    pub const module_name = "install_path";

    /// The product, from `package.zon`; null with `problem`.
    product: ?mod.packaging.PackageProduct = null,
    /// Its directory for the target's OS, `~`, `%LOCALAPPDATA%` and
    /// `%USERPROFILE%` still to fill in; null with `problem`.
    directory: ?[]const u8 = null,
    /// Why there is no directory: `package.zon`'s problem, no such product, or
    /// a target OS other than macOS, Windows and Linux.
    problem: ?[]const u8 = null,
    /// `InstallPath`, std only, for the program to fill in `directory` where it runs.
    module: *std.Build.Module,

    /// Looks up where a product installs for the target.
    ///
    /// - `b`: The build graph.
    /// - `options`: The product and its target.
    /// - Returns: The product, its directory and the module, or the problem.
    pub fn resolve(b: *std.Build, options: InstallOptions) Self {
        const files = b.addWriteFiles();
        // Embedded, so a consumer gets the file without naming zigbuildx's package.
        const module = b.createModule(.{ .root_source_file = files.add("install_path.zig", @embedFile("install_path.zig")) });
        // SAFETY: loadInfo sets it whenever it returns no problem, the only case that reads it.
        var info: mod.packaging.PackageInfo = undefined;
        if (mod.packaging.Package.loadInfo(b, &info) catch @panic("OOM")) |message| return .{ .problem = message, .module = module };
        const product = info.product(options.name) orelse {
            return .{ .problem = b.fmt("{s}: no products entry is named \"{s}\"", .{ mod.packaging.PackageInfo.file_name, options.name }), .module = module };
        };
        const os = options.target.result.os.tag;
        const directory = (mod.InstallLayout.default.directory(b.allocator, product.type, os, product.name, info.productFolder()) catch @panic("OOM")) orelse {
            return .{ .problem = b.fmt("{s}: no install directory for {s}; Install covers macOS, Windows and Linux", .{ product.name, @tagName(os) }), .module = module };
        };
        return .{ .product = product, .directory = directory, .module = module };
    }
};
