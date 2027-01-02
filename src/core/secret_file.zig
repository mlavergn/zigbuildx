const std = @import("std");
const log = std.log.scoped(.zigbuildx_secret_file);
const builtin = @import("builtin");

/// What a signal removes, as null-terminated paths: a handler may not allocate.
const SecretPaths = struct {
    const Self = @This();
    /// The secret's file.
    path: [:0]const u8,
    /// The lock beside it.
    lock: [:0]const u8,
    /// Their folder.
    folder: [:0]const u8,
};

/// A secret another program can only read from a file: the owner's alone, in
/// a folder of its own, for as long as it is needed.
///
/// `deinit` removes it, and so does a signal that ends the process (Ctrl-C).
/// What nothing can catch (a kill, a crash) leaves it, and the next `init`
/// under the same parent and prefix removes it: a folder whose lock is free is
/// abandoned, while a live one's is held. A process has one at a time.
pub const SecretFile = struct {
    const Self = @This();
    /// The file, in the secret's folder, locked while the secret is in use.
    const lock_name = "lock";
    /// The signals that end a process from its terminal, its session or its parent.
    const signals = if (builtin.os.tag == .windows) [_]std.posix.SIG{} else [_]std.posix.SIG{ .INT, .TERM, .HUP };
    /// What `onSignal` removes; null when there is no secret.
    var watched: ?SecretPaths = null;

    /// Owns the paths.
    allocator: std.mem.Allocator,
    /// IO for the files.
    io: std.Io,
    /// The secret's paths.
    paths: SecretPaths,
    /// The held lock.
    lock: std.Io.File,

    /// Removes what earlier processes abandoned, then writes the secret.
    ///
    /// - `allocator`: Allocator for paths; stored.
    /// - `io`: IO for the files; stored.
    /// - `parent`: The folder the secret's own is made in.
    /// - `prefix`: Starts that folder's name, and names whose abandoned ones are removed.
    /// - `name`: The secret's file name.
    /// - `secret`: The secret; borrowed.
    /// - Returns: The file, removed by `deinit`; IO errors.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, parent: []const u8, prefix: []const u8, name: []const u8, secret: []const u8) !Self {
        std.debug.assert(Self.watched == null);
        Self.sweep(allocator, io, parent, prefix) catch |err| log.warn("cannot look for abandoned files in {s} [{any}]", .{ parent, err });
        const cwd = std.Io.Dir.cwd();
        // SAFETY: random fills it before it is read.
        var unique: [8]u8 = undefined;
        io.random(&unique);
        const folder = try allocator.printSentinel("{s}{c}{s}{x}", .{ std.mem.trimEnd(u8, parent, std.Io.Dir.path.sep_str), std.Io.Dir.path.sep, prefix, &unique }, 0);
        errdefer allocator.free(folder);
        const path = try allocator.printSentinel("{s}{c}{s}", .{ folder, std.Io.Dir.path.sep, name }, 0);
        errdefer allocator.free(path);
        const lock_path = try allocator.printSentinel("{s}{c}{s}", .{ folder, std.Io.Dir.path.sep, Self.lock_name }, 0);
        errdefer allocator.free(lock_path);

        // Not `createDirPath`: a folder already there is someone else's.
        try cwd.createDir(io, folder, Self.permissions(0o700));
        errdefer cwd.deleteTree(io, folder) catch |err| log.err("remove {s} by hand: it may hold a secret [{any}]", .{ folder, err });
        const lock = try cwd.createFile(io, lock_path, .{ .exclusive = true, .lock = .exclusive, .permissions = Self.permissions(0o600) });
        errdefer lock.close(io);
        const paths: SecretPaths = .{ .path = path, .lock = lock_path, .folder = folder };
        // Before the secret is written, so there is no moment a signal would leave it.
        Self.watch(paths);
        errdefer Self.unwatch();
        try cwd.writeFile(io, .{ .sub_path = path, .data = secret, .flags = .{ .exclusive = true, .permissions = Self.permissions(0o600) } });
        return Self{
            .allocator = allocator,
            .io = io,
            .paths = paths,
            .lock = lock,
        };
    }

    /// Removes the secret and its folder.
    ///
    /// - `self`: The file.
    pub fn deinit(self: *Self) void {
        std.Io.Dir.cwd().deleteTree(self.io, self.paths.folder) catch |err| log.err("remove {s} by hand: it holds a secret [{any}]", .{ self.paths.folder, err });
        Self.unwatch();
        self.lock.close(self.io);
        self.allocator.free(self.paths.lock);
        self.allocator.free(self.paths.path);
        self.allocator.free(self.paths.folder);
    }

    /// Removes the folders whose process is gone.
    ///
    /// - `allocator`: Allocator for their names.
    /// - `io`: IO for the files.
    /// - `parent`: Where they are.
    /// - `prefix`: Starts their names.
    /// - Returns: IO errors.
    fn sweep(allocator: std.mem.Allocator, io: std.Io, parent: []const u8, prefix: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const scratch = arena.allocator();
        var dir = try std.Io.Dir.cwd().openDir(io, parent, .{ .iterate = true });
        defer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind == .directory and std.mem.startsWith(u8, entry.name, prefix)) {
                try names.append(scratch, try scratch.dupe(u8, entry.name));
            }
        }
        for (names.items) |name| {
            const lock_path = try std.Io.Dir.path.join(scratch, &.{ name, Self.lock_name });
            // Another user's, one just being made, or no file at all, which opening could wait on.
            const stat = dir.statFile(io, lock_path, .{ .follow_symlinks = false }) catch continue;
            if (stat.kind != .file) {
                continue;
            }
            const lock = dir.openFile(io, lock_path, .{ .lock = .exclusive, .lock_nonblocking = true }) catch continue;
            defer lock.close(io);
            dir.deleteTree(io, name) catch |err| {
                log.warn("remove {s}{c}{s} by hand: an interrupted run left a secret in it [{any}]", .{ parent, std.Io.Dir.path.sep, name, err });
                continue;
            };
            log.info("removed {s}, which an interrupted run left", .{name});
        }
    }

    /// Has a signal that ends the process remove the secret first.
    ///
    /// - `paths`: What it removes; they outlive `unwatch`.
    fn watch(paths: SecretPaths) void {
        Self.watched = paths;
        if (builtin.os.tag == .windows) {
            return;
        }
        for (Self.signals) |signal| {
            // One ignored by whoever started the process (`nohup`) stays so.
            if (Self.handlerOf(signal) != std.posix.SIG.IGN) {
                Self.handle(signal, Self.onSignal);
            }
        }
    }

    /// Gives the signals back their default action, which `watch` took.
    fn unwatch() void {
        if (builtin.os.tag != .windows) {
            for (Self.signals) |signal| {
                if (Self.handlerOf(signal) != std.posix.SIG.IGN) {
                    Self.handle(signal, std.posix.SIG.DFL);
                }
            }
        }
        Self.watched = null;
    }

    /// Returns what a signal calls.
    ///
    /// - `signal`: The signal.
    /// - Returns: The function, or `SIG.DFL` or `SIG.IGN`.
    fn handlerOf(signal: std.posix.SIG) ?std.posix.Sigaction.handler_fn {
        // SAFETY: sigaction writes it before it is read.
        var action: std.posix.Sigaction = undefined;
        std.posix.sigaction(signal, null, &action);
        return action.handler.handler;
    }

    /// Sets what a signal calls.
    ///
    /// - `signal`: The signal.
    /// - `handler`: The function, or `SIG.DFL` to end the process.
    fn handle(signal: std.posix.SIG, handler: ?std.posix.Sigaction.handler_fn) void {
        std.posix.sigaction(signal, &.{ .handler = .{ .handler = handler }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
    }

    /// Removes the secret, then lets the signal end the process.
    ///
    /// - `signal`: The signal.
    fn onSignal(signal: std.posix.SIG) callconv(.c) void {
        Self.removeWatched();
        Self.handle(signal, std.posix.SIG.DFL);
        // Held until this returns, as a signal is while its handler runs. Nothing can be logged from here.
        std.posix.raise(signal) catch return;
    }

    /// Removes the secret with system calls alone, all a signal handler may use.
    fn removeWatched() void {
        const paths = Self.watched orelse return;
        _ = std.posix.system.unlink(paths.path);
        _ = std.posix.system.unlink(paths.lock);
        _ = std.posix.system.rmdir(paths.folder);
    }

    /// Returns a mode's permissions, or the platform's own where there are no modes.
    ///
    /// - `mode`: The POSIX mode.
    /// - Returns: The permissions.
    fn permissions(comptime mode: comptime_int) std.Io.File.Permissions {
        return if (builtin.os.tag == .windows) .default_file else std.Io.File.Permissions.fromMode(mode);
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// A scratch folder the tests keep secrets in.
const TestFolder = struct {
    const Self = @This();
    /// The folder.
    tmp: std.testing.TmpDir,
    /// Its absolute path.
    path: [:0]const u8,

    /// Makes the folder.
    ///
    /// - Returns: The folder, removed by `deinit`; IO errors.
    fn init() !Self {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        return Self{ .tmp = tmp, .path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator) };
    }

    /// Removes the folder.
    ///
    /// - `self`: The folder.
    fn deinit(self: *Self) void {
        std.testing.allocator.free(self.path);
        self.tmp.cleanup();
    }

    /// Counts what the folder holds.
    ///
    /// - `self`: The folder.
    /// - Returns: The count; IO errors.
    fn count(self: *const Self) !usize {
        var found: usize = 0;
        var entries = self.tmp.dir.iterate();
        while (try entries.next(std.testing.io)) |_| found += 1;
        return found;
    }

    /// Makes a secret's folder as a process that was killed leaves it.
    ///
    /// - `self`: The folder.
    /// - `name`: The secret's folder.
    /// - Returns: Its lock, held; IO errors.
    fn abandon(self: *const Self, name: []const u8) !std.Io.File {
        const io = std.testing.io;
        const allocator = std.testing.allocator;
        try self.tmp.dir.createDirPath(io, name);
        const secret = try std.Io.Dir.path.join(allocator, &.{ name, "key" });
        defer allocator.free(secret);
        try self.tmp.dir.writeFile(io, .{ .sub_path = secret, .data = "old" });
        const lock = try std.Io.Dir.path.join(allocator, &.{ name, SecretFile.lock_name });
        defer allocator.free(lock);
        return self.tmp.dir.createFile(io, lock, .{ .lock = .exclusive });
    }
};

test "a secret is the owner's file in the owner's folder, and gone after" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var folder = try TestFolder.init();
    defer folder.deinit();
    var file = try SecretFile.init(allocator, io, folder.path, "secret-", "key", "PRIVATE");
    {
        defer file.deinit();
        const text = try std.Io.Dir.cwd().readFileAlloc(io, file.paths.path, allocator, std.Io.Limit.limited(64));
        defer allocator.free(text);
        try std.testing.expectEqualStrings("PRIVATE", text);
        if (builtin.os.tag != .windows) {
            try std.testing.expectEqual(0o600, (try std.Io.Dir.cwd().statFile(io, file.paths.path, .{})).permissions.toMode() & 0o777);
            try std.testing.expectEqual(0o700, (try std.Io.Dir.cwd().statFile(io, file.paths.folder, .{})).permissions.toMode() & 0o777);
        }
        try std.testing.expectEqual(1, try folder.count());
    }
    try std.testing.expectEqual(0, try folder.count());
    try std.testing.expectEqual(null, SecretFile.watched);
}

test "what a signal does removes the secret and its folder" {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var folder = try TestFolder.init();
    defer folder.deinit();
    var file = try SecretFile.init(std.testing.allocator, std.testing.io, folder.path, "secret-", "key", "PRIVATE");
    defer file.deinit();
    SecretFile.removeWatched();
    try std.testing.expectEqual(0, try folder.count());
}

test "a new secret removes an abandoned one, and leaves one in use and other folders" {
    const io = std.testing.io;
    var folder = try TestFolder.init();
    defer folder.deinit();
    const abandoned = try folder.abandon("secret-abandoned");
    abandoned.close(io);
    const live = try folder.abandon("secret-live");
    defer live.close(io);
    const other = try folder.abandon("other");
    other.close(io);
    var file = try SecretFile.init(std.testing.allocator, io, folder.path, "secret-", "key", "PRIVATE");
    file.deinit();
    try std.testing.expectError(error.FileNotFound, folder.tmp.dir.access(io, "secret-abandoned", .{}));
    try folder.tmp.dir.access(io, "secret-live/key", .{});
    try folder.tmp.dir.access(io, "other/key", .{});
}
