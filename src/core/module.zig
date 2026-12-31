//! Barrel for `src/core/`: generic helpers the extensions share, knowing nothing of manifests.

const std = @import("std");

/// Packages checked out beside the one being built, whose modules a host tool links.
pub const Checkouts = @import("checkouts.zig").Checkouts;
/// File-system primitives the extensions share.
pub const File = @import("file.zig").File;
/// Runs `git` for the build.
pub const Git = @import("git.zig").Git;
/// Where a new worktree's HEAD goes.
pub const WorktreeHead = @import("git.zig").WorktreeHead;
/// Runs a program the host tool hands work to, failing when it fails.
pub const Process = @import("process.zig").Process;
/// Special rpaths on a module, added once.
pub const RPath = @import("rpath.zig").RPath;
/// A secret another program reads from a file, removed however the process ends.
pub const SecretFile = @import("secret_file.zig").SecretFile;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
