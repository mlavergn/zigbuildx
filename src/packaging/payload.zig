const std = @import("std");
const mod = @import("module.zig");

/// What a package installs, in the order its archive lists it.
///
/// Built from the files alone: every directory above a file is added, and the
/// whole is sorted by path, so the same files pack to the same bytes whatever
/// order they were given in. `Deb` and `Rpm` both pack from it.
pub const Payload = struct {
    const Self = @This();

    /// The files and every directory above them, sorted by path.
    entries: []const mod.PayloadFile,

    /// Lists `files` with every directory above them, sorted by path.
    ///
    /// - `allocator`: Allocator for the entries; use an arena, as nothing is freed individually.
    /// - `files`: The files, each with a path relative to `/`.
    /// - Returns: The payload; `error.InvalidPath` for an empty, absolute or `..` path, `error.DuplicatePath` when two files or a file and a directory share one; allocation errors.
    pub fn init(allocator: std.mem.Allocator, files: []const mod.PayloadFile) !Self {
        var seen: std.StringHashMapUnmanaged(bool) = .empty;
        var list: std.ArrayList(mod.PayloadFile) = .empty;
        for (files) |file| {
            if (!Self.isRelative(file.path)) {
                return error.InvalidPath;
            }
            var at: usize = 0;
            while (std.mem.findScalarPos(u8, file.path, at, '/')) |slash| : (at = slash + 1) {
                const dir = file.path[0..slash];
                const slot = try seen.getOrPut(allocator, dir);
                if (slot.found_existing) {
                    if (!slot.value_ptr.*) {
                        return error.DuplicatePath;
                    }
                    continue;
                }
                slot.value_ptr.* = true;
                try list.append(allocator, .{ .path = dir, .mode = mod.PayloadFile.executable_mode, .is_directory = true });
            }
            const slot = try seen.getOrPut(allocator, file.path);
            if (slot.found_existing) {
                return error.DuplicatePath;
            }
            slot.value_ptr.* = false;
            try list.append(allocator, file);
        }
        std.mem.sort(mod.PayloadFile, list.items, {}, Self.lessThan);
        return Self{ .entries = list.items };
    }

    /// Returns the size of the files' contents.
    ///
    /// - `self`: The payload.
    /// - Returns: The bytes the files hold, directories counting none.
    pub fn installedSize(self: *const Self) u64 {
        var size: u64 = 0;
        for (self.entries) |entry| {
            size += entry.bytes.len;
        }
        return size;
    }

    /// Compresses bytes as one gzip member, with no file name or time in its header.
    ///
    /// - `allocator`: Allocator for the result and the compressor.
    /// - `bytes`: The data.
    /// - Returns: The `.gz` bytes, owned by the caller; allocation errors.
    pub fn gzip(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
        var out = try std.Io.Writer.Allocating.initCapacity(allocator, bytes.len / 2 + 64);
        errdefer out.deinit();
        const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
        defer allocator.free(window);
        // Large: its match tables do not belong on the stack.
        const compress = try allocator.create(std.compress.flate.Compress);
        defer allocator.destroy(compress);
        compress.* = std.compress.flate.Compress.init(&out.writer, window, .gzip, .default) catch return error.OutOfMemory;
        compress.writer.writeAll(bytes) catch return error.OutOfMemory;
        compress.finish() catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    /// Reports whether `path` is a usable payload path.
    ///
    /// - `path`: The path.
    /// - Returns: `true` when it is non-empty and relative, with no empty, `.` or `..` part.
    fn isRelative(path: []const u8) bool {
        var parts = std.mem.splitScalar(u8, path, '/');
        while (parts.next()) |part| {
            if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) {
                return false;
            }
        }
        return true;
    }

    /// Orders entries by path, for `std.mem.sort`.
    ///
    /// - `context`: Unused.
    /// - `a`: The left entry.
    /// - `b`: The right entry.
    /// - Returns: Whether `a` sorts first.
    fn lessThan(context: void, a: mod.PayloadFile, b: mod.PayloadFile) bool {
        _ = context;
        return std.mem.lessThan(u8, a.path, b.path);
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "init adds each directory once, sorts by path and refuses a path that leaves the root" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const payload = try Payload.init(allocator, &.{
        .{ .path = "usr/share/doc/hello/README", .bytes = "read me" },
        .{ .path = "usr/bin/hello", .bytes = "ELF", .mode = mod.PayloadFile.executable_mode },
    });
    const expected = [_][]const u8{ "usr", "usr/bin", "usr/bin/hello", "usr/share", "usr/share/doc", "usr/share/doc/hello", "usr/share/doc/hello/README" };
    try std.testing.expectEqual(expected.len, payload.entries.len);
    for (expected, payload.entries) |path, entry| {
        try std.testing.expectEqualStrings(path, entry.path);
    }
    try std.testing.expect(payload.entries[1].is_directory);
    try std.testing.expect(!payload.entries[2].is_directory);
    try std.testing.expectEqual(10, payload.installedSize());

    for ([_][]const u8{ "", "/etc/passwd", "usr/../etc", "usr//bin", "./usr" }) |path| {
        try std.testing.expectError(error.InvalidPath, Payload.init(allocator, &.{.{ .path = path }}));
    }
    try std.testing.expectError(error.DuplicatePath, Payload.init(allocator, &.{ .{ .path = "usr/bin/a" }, .{ .path = "usr/bin/a" } }));
    try std.testing.expectError(error.DuplicatePath, Payload.init(allocator, &.{ .{ .path = "usr/bin" }, .{ .path = "usr/bin/a" } }));
    try std.testing.expectError(error.DuplicatePath, Payload.init(allocator, &.{ .{ .path = "usr/bin/a" }, .{ .path = "usr/bin" } }));
}

test "gzip writes a member that reads back" {
    const allocator = std.testing.allocator;
    const packed_bytes = try Payload.gzip(allocator, "hello hello hello");
    defer allocator.free(packed_bytes);
    try std.testing.expectEqualSlices(u8, &.{ 0x1f, 0x8b }, packed_bytes[0..2]);
    var reader = std.Io.Reader.fixed(packed_bytes);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&reader, .gzip, &window);
    const text = try decompress.reader.allocRemaining(allocator, std.Io.Limit.limited(64));
    defer allocator.free(text);
    try std.testing.expectEqualStrings("hello hello hello", text);
}
