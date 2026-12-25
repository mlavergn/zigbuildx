const std = @import("std");
const mod = @import("module.zig");
const zigbuildx = @import("../module.zig");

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
    /// The file `module` is made of, `InstallPath`, std only; `Platform.module` embeds it too.
    pub const path_file_name = "install_path.zig";
    /// Its text, embedded so a consumer gets it without naming zigbuildx's package.
    pub const path_source = @embedFile(path_file_name);

    /// The product, from `package.zon`; null with `problem`.
    product: ?zigbuildx.packaging.PackageProduct = null,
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
        const module = b.createModule(.{ .root_source_file = files.add(path_file_name, path_source) });
        const found = mod.InstallLookup.find(b, options);
        return .{ .product = found.product, .directory = found.directory, .problem = found.problem, .module = module };
    }
};
