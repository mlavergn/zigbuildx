const std = @import("std");
const log = std.log.scoped(.zigbuildx_user_install_run);
const builtin = @import("builtin");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What an `install-user` argument does.
const UserInstallKind = enum {
    const Self = @This();
    /// Copy a file, replacing one there.
    file,
    /// Copy a directory, replacing one there whole.
    tree,
    /// Set a directory's timestamps to now, when it exists.
    touch,
};

/// One `install-user` argument: what to do, where, from what.
const UserInstallItem = struct {
    const Self = @This();
    /// What the item does.
    kind: UserInstallKind,
    /// Where, relative to the install directory.
    dest: []const u8,
    /// The file or directory copied; empty for a touch.
    source: []const u8,

    /// Reads one argument.
    ///
    /// - `arg`: `--file=<dest>=<path>`, `--tree=<dest>=<dir>` or `--touch=<dest>`.
    /// - Returns: The item, or null when it is not one of those or its destination leaves the install's place.
    fn parse(arg: []const u8) ?Self {
        inline for (.{ UserInstallKind.file, UserInstallKind.tree }) |kind| {
            const prefix = "--" ++ @tagName(kind) ++ "=";
            if (std.mem.startsWith(u8, arg, prefix)) {
                const rest = arg[prefix.len..];
                const equals = std.mem.findScalar(u8, rest, '=') orelse return null;
                if (equals + 1 == rest.len or !Self.isDest(rest[0..equals])) {
                    return null;
                }
                return Self{ .kind = kind, .dest = rest[0..equals], .source = rest[equals + 1 ..] };
            }
        }
        const touch = "--touch=";
        if (!std.mem.startsWith(u8, arg, touch) or !Self.isDest(arg[touch.len..])) {
            return null;
        }
        return Self{ .kind = .touch, .dest = arg[touch.len..], .source = "" };
    }

    /// Reports whether `dest` stays in the install directory, or the one above it (Linux's `../share`).
    ///
    /// - `dest`: The destination.
    /// - Returns: `true` when it is a contained path, with at most one leading `../`.
    fn isDest(dest: []const u8) bool {
        const up = "../";
        const inside = if (std.mem.startsWith(u8, dest, up)) dest[up.len..] else dest;
        return zigbuildx.core.File.isContainedPath(inside);
    }
};

/// The host tool's `install-user` command: installs what `UserInstall` declared.
///
/// `zigbuildx install-user <directory> [--file=<dest>=<path>]... [--tree=<dest>=<dir>]... [--touch=<dest>]...`
/// fills in `<directory>` for the user running it (`InstallPath`), then
/// copies each file and tree to its destination under it and touches each
/// `--touch` directory that exists. Copies are new files, so they carry the
/// time they are made, not the cache's. A tree is copied beside the one it
/// replaces and swapped in, so a failed copy leaves the old one in place.
pub const UserInstallRun = struct {
    const Self = @This();
    /// The usage line.
    const usage = "usage: zigbuildx install-user <directory> [--file=<dest>=<path>]... [--tree=<dest>=<dir>]... [--touch=<dest>]...";
    /// What a replaced file or tree is renamed to, beside its place, until it can be removed.
    const old_suffix = ".zigbuildx-old";
    /// Where a tree is copied, beside its place, before it is swapped in.
    const new_suffix = ".zigbuildx-new";

    /// Runs `zigbuildx install-user`.
    ///
    /// - `process_init`: The process's allocator, IO and environment.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.InstallFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const allocator = process_init.arena.allocator();
        const io = process_init.io;
        if (args.len < 3) {
            return Self.badArguments();
        }
        var items: std.ArrayList(UserInstallItem) = .empty;
        for (args[2..]) |arg| {
            try items.append(allocator, UserInstallItem.parse(arg) orelse return Self.badArguments());
        }
        const directory = try mod.InstallPath.resolve(allocator, builtin.os.tag, process_init.environ_map, args[1]) orelse {
            log.err("cannot install in {s}: the environment names no home", .{args[1]});
            return error.InstallFailed;
        };
        for (items.items) |item| {
            const dest = try std.Io.Dir.path.resolveAlloc(allocator, &.{ directory, item.dest });
            Self.install(allocator, io, item, dest) catch |err| {
                log.err("cannot install {s}: {t}", .{ dest, err });
                return error.InstallFailed;
            };
            if (item.kind != .touch) {
                log.info("installed {s}", .{dest});
            }
        }
    }

    /// Carries out one item.
    ///
    /// - `allocator`: Allocator for paths, from the process's arena.
    /// - `io`: IO for the filesystem.
    /// - `item`: What to do.
    /// - `dest`: The item's destination, resolved.
    /// - Returns: IO and allocation errors.
    fn install(allocator: std.mem.Allocator, io: std.Io, item: UserInstallItem, dest: []const u8) !void {
        switch (item.kind) {
            // Windows refuses to replace a running program's file, but lets it be renamed.
            .file => try Self.installFile(allocator, io, item.source, dest, builtin.os.tag == .windows),
            .tree => try Self.installTree(allocator, io, item.source, dest),
            // A layout with no icons yet has nothing to touch.
            .touch => if (try zigbuildx.core.File.exists(io, dest)) {
                try std.Io.Dir.cwd().setTimestampsNow(io, dest, .{});
            },
        }
    }

    /// Copies a file into place as a new file, replacing the one there.
    ///
    /// - `allocator`: Allocator for paths, from the process's arena.
    /// - `io`: IO for the filesystem.
    /// - `source`: The file copied.
    /// - `dest`: Its place.
    /// - `rename_busy`: Whether a file that cannot be replaced, being open, is renamed aside and the copy tried again.
    /// - Returns: IO and allocation errors.
    fn installFile(allocator: std.mem.Allocator, io: std.Io, source: []const u8, dest: []const u8, rename_busy: bool) !void {
        const cwd = std.Io.Dir.cwd();
        try zigbuildx.core.File.createParentDir(io, dest);
        cwd.copyFile(source, cwd, dest, io, .{}) catch |err| switch (err) {
            error.AccessDenied, error.FileBusy => {
                if (!rename_busy or !try zigbuildx.core.File.exists(io, dest)) {
                    return err;
                }
                const aside = try Self.renameAside(allocator, io, dest);
                cwd.copyFile(source, cwd, dest, io, .{}) catch |retry_err| {
                    // Put the old file back, so the program is still installed.
                    cwd.rename(aside, cwd, dest, io) catch |restore_err| log.warn("the old {s} stays at {s}: {t}", .{ dest, aside, restore_err });
                    return retry_err;
                };
                // A program still running keeps its file until it exits; the next install removes it.
                cwd.deleteFile(io, aside) catch |delete_err| log.info("{s} stays until the next install: {t}", .{ aside, delete_err });
            },
            else => return err,
        };
    }

    /// Renames a file to its `old_suffix` name, removing one left there before.
    ///
    /// - `allocator`: Allocator for the new path.
    /// - `io`: IO for the filesystem.
    /// - `path`: The file.
    /// - Returns: Its new path; IO and allocation errors.
    fn renameAside(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
        const cwd = std.Io.Dir.cwd();
        const aside = try allocator.print("{s}{s}", .{ path, old_suffix });
        cwd.deleteFile(io, aside) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        try cwd.rename(path, cwd, aside, io);
        return aside;
    }

    /// Copies a directory beside its place, then swaps it in for the one there.
    ///
    /// - `allocator`: Allocator for paths and the copy's walk, from the process's arena.
    /// - `io`: IO for the filesystem.
    /// - `source`: The directory copied.
    /// - `dest`: Its place.
    /// - Returns: IO and allocation errors; the one there stays when the copy or swap fails.
    fn installTree(allocator: std.mem.Allocator, io: std.Io, source: []const u8, dest: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        const fresh = try allocator.print("{s}{s}", .{ dest, new_suffix });
        const old = try allocator.print("{s}{s}", .{ dest, old_suffix });
        // What an install that stopped partway left.
        try cwd.deleteTree(io, fresh);
        try cwd.deleteTree(io, old);
        try zigbuildx.core.File.copyTree(allocator, io, source, fresh, &.{});
        const replacing = try zigbuildx.core.File.exists(io, dest);
        if (replacing) {
            try cwd.rename(dest, cwd, old, io);
        }
        cwd.rename(fresh, cwd, dest, io) catch |err| {
            if (replacing) {
                cwd.rename(old, cwd, dest, io) catch |restore_err| log.warn("the old {s} stays at {s}: {t}", .{ dest, old, restore_err });
            }
            return err;
        };
        try cwd.deleteTree(io, old);
    }

    /// Logs the usage line.
    ///
    /// - Returns: Always `error.InvalidArguments`.
    fn badArguments() error{InvalidArguments} {
        log.err("{s}", .{usage});
        return error.InvalidArguments;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "an install-user argument reads its kind, destination and source" {
    const file = UserInstallItem.parse("--file=../share/applications/Hello.desktop=/cache/o/abc/Hello.desktop").?;
    try std.testing.expectEqual(.file, file.kind);
    try std.testing.expectEqualStrings("../share/applications/Hello.desktop", file.dest);
    try std.testing.expectEqualStrings("/cache/o/abc/Hello.desktop", file.source);
    const tree = UserInstallItem.parse("--tree=Hello.app=/cache/o/abc/Hello.app").?;
    try std.testing.expectEqual(.tree, tree.kind);
    try std.testing.expectEqualStrings("Hello.app", tree.dest);
    // A Windows source keeps its drive's colon: only the first `=` ends the destination.
    try std.testing.expectEqualStrings("C:\\cache\\hello.exe", UserInstallItem.parse("--file=hello.exe=C:\\cache\\hello.exe").?.source);
    try std.testing.expectEqual(.touch, UserInstallItem.parse("--touch=../share/icons/hicolor").?.kind);
    for ([_][]const u8{ "--file=hello", "--file==/a", "--file=hello=", "--file=../../etc/x=/a", "--file=/etc/x=/a", "--file=a/../../x=/a", "--touch=", "--touch=../..", "--tre=a=b", "hello" }) |arg| {
        try std.testing.expectEqual(null, UserInstallItem.parse(arg));
    }
}

test "install-user copies files fresh, replaces a tree whole and touches what exists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "source/Hello.app/Contents");
    try tmp.dir.writeFile(io, .{ .sub_path = "source/Hello.app/Contents/Info.plist", .data = "plist" });
    try tmp.dir.writeFile(io, .{ .sub_path = "source/hello", .data = "program" });
    // An older copy: the tree's stale file must go, the file must be replaced.
    try tmp.dir.createDirPath(io, "home/bin/Hello.app/Contents");
    try tmp.dir.writeFile(io, .{ .sub_path = "home/bin/Hello.app/Contents/Stale", .data = "old" });
    try tmp.dir.writeFile(io, .{ .sub_path = "home/bin/hello", .data = "old program" });
    try tmp.dir.createDirPath(io, "home/share/icons/hicolor");
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    var environ_map = std.process.Environ.Map.init(allocator);
    const home_variable = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
    try environ_map.put(home_variable, try std.Io.Dir.path.join(allocator, &.{ root, "home" }));
    const source = try std.Io.Dir.path.join(allocator, &.{ root, "source" });
    const directory = if (builtin.os.tag == .windows) "%USERPROFILE%\\bin" else "~/bin";
    const args = [_][:0]const u8{
        "install-user",
        directory,
        try std.mem.concatWithSentinel(allocator, u8, &.{ "--file=hello=", source, "/hello" }, 0),
        try std.mem.concatWithSentinel(allocator, u8, &.{ "--file=../share/applications/hello.desktop=", source, "/hello" }, 0),
        try std.mem.concatWithSentinel(allocator, u8, &.{ "--tree=Hello.app=", source, "/Hello.app" }, 0),
        "--touch=../share/icons/hicolor",
        "--touch=../share/icons/missing",
    };
    // An old time, so the touch shows.
    const long_ago: std.Io.Timestamp = .{ .nanoseconds = std.time.ns_per_s * 1_000_000 };
    try tmp.dir.setTimestamps(io, "home/share/icons/hicolor", .{ .modify_timestamp = .{ .new = long_ago } });
    // SAFETY: only `arena`, `io` and `environ_map` are read by the command.
    var process_init: std.process.Init = undefined;
    process_init.arena = &arena;
    process_init.io = io;
    process_init.environ_map = &environ_map;
    try UserInstallRun.command(process_init, &args);
    try std.testing.expectEqualStrings("program", try tmp.dir.readFileAlloc(io, "home/bin/hello", allocator, std.Io.Limit.limited(64)));
    try std.testing.expectEqualStrings("program", try tmp.dir.readFileAlloc(io, "home/share/applications/hello.desktop", allocator, std.Io.Limit.limited(64)));
    try std.testing.expectEqualStrings("plist", try tmp.dir.readFileAlloc(io, "home/bin/Hello.app/Contents/Info.plist", allocator, std.Io.Limit.limited(64)));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "home/bin/Hello.app/Contents/Stale", .{}));
    const after = try tmp.dir.statFile(io, "home/share/icons/hicolor", .{});
    try std.testing.expect(after.mtime.nanoseconds > long_ago.nanoseconds);
    // A touch creates nothing, and the swap leaves nothing beside the tree.
    for ([_][]const u8{ "home/share/icons/missing", "home/bin/Hello.app.zigbuildx-new", "home/bin/Hello.app.zigbuildx-old" }) |path| {
        try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, path, .{}));
    }
}

test "install-user renames a file aside, replacing an earlier one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "hello", .data = "running" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hello.zigbuildx-old", .data = "ran before" });
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    const aside = try UserInstallRun.renameAside(allocator, io, try std.Io.Dir.path.join(allocator, &.{ root, "hello" }));
    try std.testing.expect(std.mem.endsWith(u8, aside, "hello.zigbuildx-old"));
    try std.testing.expectEqualStrings("running", try tmp.dir.readFileAlloc(io, "hello.zigbuildx-old", allocator, std.Io.Limit.limited(64)));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "hello", .{}));
}

test "install-user leaves the tree there when the new one cannot be copied" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "Hello.app/Contents");
    try tmp.dir.writeFile(io, .{ .sub_path = "Hello.app/Contents/Info.plist", .data = "installed" });
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    const missing = try std.Io.Dir.path.join(allocator, &.{ root, "missing" });
    try std.testing.expectError(error.FileNotFound, UserInstallRun.installTree(allocator, io, missing, try std.Io.Dir.path.join(allocator, &.{ root, "Hello.app" })));
    try std.testing.expectEqualStrings("installed", try tmp.dir.readFileAlloc(io, "Hello.app/Contents/Info.plist", allocator, std.Io.Limit.limited(64)));
}
