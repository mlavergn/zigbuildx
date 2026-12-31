const std = @import("std");
const log = std.log.scoped(.zigbuildx_process);
const builtin = @import("builtin");

/// Runs a program the host tool hands work to (`ditto`, `hdiutil`, `xcrun`), failing when it fails.
pub const Process = struct {
    const Self = @This();

    /// Runs a program and returns its output, trimmed.
    ///
    /// - `allocator`: Allocator for the output.
    /// - `io`: IO for the process.
    /// - `argv`: The command.
    /// - Returns: Its standard output without trailing white space; `error.ToolFailed` with its output logged; spawn errors.
    pub fn output(allocator: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]const u8 {
        const result = try std.process.run(allocator, io, .{ .argv = argv });
        switch (result.term) {
            .exited => |code| if (code == 0) {
                return std.mem.trimEnd(u8, result.stdout, " \t\r\n");
            },
            else => {},
        }
        log.err("{s} failed [{any}]:\n{s}{s}", .{ argv[0], result.term, result.stdout, result.stderr });
        return error.ToolFailed;
    }

    /// Runs a program and fails when it fails.
    ///
    /// - `allocator`: Allocator for its output.
    /// - `io`: IO for the process.
    /// - `argv`: The command.
    /// - Returns: `error.ToolFailed` with its output logged; spawn errors.
    pub fn run(allocator: std.mem.Allocator, io: std.Io, argv: []const []const u8) !void {
        _ = try Self.output(allocator, io, argv);
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "output returns a program's standard output, trimmed" {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("hello", try Process.output(arena.allocator(), std.testing.io, &.{ "/bin/sh", "-c", "echo hello" }));
    try Process.run(arena.allocator(), std.testing.io, &.{ "/bin/sh", "-c", "true" });
}
