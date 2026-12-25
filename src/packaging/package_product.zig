const zigbuildx = @import("../module.zig");

/// One thing a project installs for one user, from `package.zon`'s `.products`:
/// `.{ .name = "hello-agent", .type = .daemon }`.
pub const PackageProduct = struct {
    const Self = @This();
    /// Its name: the `.app` or executable it installs, and `{name}` in `InstallLayout`.
    name: []const u8,
    /// What it is, which decides where it installs (`InstallLayout`).
    type: zigbuildx.install.InstallType,
};
