const std = @import("std");

/// Special rpaths on a module, added once whoever else adds them.
///
/// A special rpath (`@executable_path/../Frameworks`, `$ORIGIN/../lib/x`) is
/// passed to the linker as written, since normalizing a path would collapse
/// its `..` or mangle its `$ORIGIN`. A consumer may have added the same one.
pub const RPath = struct {
    const Self = @This();

    /// Adds a special rpath to a module unless it already has it.
    ///
    /// - `module`: The module.
    /// - `rpath`: The rpath, as the linker is to see it.
    pub fn addOnce(module: *std.Build.Module, rpath: []const u8) void {
        if (!Self.has(module, rpath)) {
            module.addRPathSpecial(rpath);
        }
    }

    /// Reports whether a module already has a special rpath.
    ///
    /// - `module`: The module.
    /// - `rpath`: The rpath.
    /// - Returns: `true` when one of its rpaths is `rpath`.
    pub fn has(module: *const std.Build.Module, rpath: []const u8) bool {
        for (module.rpaths.items) |existing| {
            switch (existing) {
                .special => |special| if (std.mem.eql(u8, special, rpath)) {
                    return true;
                },
                .lazy_path => {},
            }
        }
        return false;
    }
};
