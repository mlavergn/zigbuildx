//! Barrel for `src/core/`: generic helpers the extensions share, knowing nothing of manifests.

const std = @import("std");

/// File-system primitives the extensions share.
pub const File = @import("file.zig").File;
/// Special rpaths on a module, added once.
pub const RPath = @import("rpath.zig").RPath;
/// Runs a program the host tool hands work to, failing when it fails.
pub const Process = @import("process.zig").Process;
/// A secret another program reads from a file, removed however the process ends.
pub const SecretFile = @import("secret_file.zig").SecretFile;
/// Runs `git` for the build.
pub const Git = @import("git.zig").Git;
/// Where a new worktree's HEAD goes.
pub const WorktreeHead = @import("git.zig").WorktreeHead;

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
}
