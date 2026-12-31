const std = @import("std");
const zigcoredevice = @import("zigcoredevice");

/// Runs `devicectl` for zigcoredevice, and stops it when it takes too long.
///
/// `devicectl` sets itself no limit, and a build that waits for one that hangs
/// never ends.
pub const TimedRunner = struct {
    const Self = @This();
    /// How long one install or launch may take: enough for a few gigabytes over Wi-Fi.
    pub const default_limit = std.Io.Duration.fromSeconds(600);

    /// How long one run may take.
    limit: std.Io.Duration = Self.default_limit,

    /// Returns the runner zigcoredevice calls.
    ///
    /// - `self`: The limit; it outlives the runner.
    /// - Returns: The runner.
    pub fn runner(self: *Self) zigcoredevice.Runner {
        return zigcoredevice.Runner{ .context = self, .runFn = Self.run };
    }

    /// Runs a command to its end, or stops it at the limit.
    ///
    /// - `context`: The `TimedRunner`.
    /// - `io`: IO for the process.
    /// - `allocator`: Owns what it wrote.
    /// - `argv`: The command.
    /// - `flags`: Unused, as the device tool raises none.
    /// - Returns: What it wrote; at the limit a failed run whose error output says so, which zigcoredevice reports as the reason; the process's errors.
    fn run(context: ?*anyopaque, io: std.Io, allocator: std.mem.Allocator, argv: []const []const u8, flags: zigcoredevice.RunnerFlags) zigcoredevice.Runner.Error!zigcoredevice.RunOutput {
        _ = flags;
        const self: *const Self = @ptrCast(@alignCast(context.?));
        // A deadline, as a duration would start again whenever the command wrote something.
        const deadline = std.Io.Clock.Timestamp.fromNow(io, .{ .raw = self.limit, .clock = .awake });
        const result = std.process.run(allocator, io, .{ .argv = argv, .timeout = .{ .deadline = deadline } }) catch |err| switch (err) {
            error.Timeout => {
                const message = try allocator.print("devicectl was stopped: it had not finished in {d} s", .{self.limit.toSeconds()});
                errdefer allocator.free(message);
                return zigcoredevice.RunOutput{ .term = .{ .exited = 1 }, .stdout = try allocator.dupe(u8, ""), .stderr = message };
            },
            else => return err,
        };
        return zigcoredevice.RunOutput{ .term = result.term, .stdout = result.stdout, .stderr = result.stderr };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "a run that finishes gives what it wrote" {
    const allocator = std.testing.allocator;
    var timed: TimedRunner = .{};
    const runner = timed.runner();
    const output = try runner.runFn(runner.context, std.testing.io, allocator, &.{ "/bin/sh", "-c", "echo out; echo err >&2; exit 3" }, .{});
    defer allocator.free(output.stdout);
    defer allocator.free(output.stderr);
    try std.testing.expectEqualStrings("out\n", output.stdout);
    try std.testing.expectEqualStrings("err\n", output.stderr);
    try std.testing.expectEqual(3, output.term.exited);
}

test "a run is stopped at the limit, however much it writes, and the reason says so" {
    const allocator = std.testing.allocator;
    var timed = TimedRunner{ .limit = std.Io.Duration.fromSeconds(1) };
    const started = std.Io.Timestamp.now(std.testing.io, .awake);
    const runner = timed.runner();
    // Writes more often than the limit, for far longer.
    const output = try runner.runFn(runner.context, std.testing.io, allocator, &.{ "/bin/sh", "-c", "i=0; while [ $i -lt 100 ]; do echo $i; i=$((i+1)); sleep 0.2; done" }, .{});
    defer allocator.free(output.stdout);
    defer allocator.free(output.stderr);
    try std.testing.expect(started.durationTo(std.Io.Timestamp.now(std.testing.io, .awake)).toSeconds() < 10);
    try std.testing.expectEqualStrings("devicectl was stopped: it had not finished in 1 s", output.stderr);

    // The same output, as zigcoredevice reads it.
    var fake = zigcoredevice.FakeRunner.init(&.{.{ .stdout = output.stdout, .stderr = output.stderr, .exit_code = 1 }});
    defer fake.deinit();
    var devicectl = zigcoredevice.Devicectl.init(allocator, std.testing.io, .{ .runner = fake.runner() });
    defer devicectl.deinit();
    var diagnostic = zigcoredevice.Diagnostic.init(allocator);
    defer diagnostic.deinit();
    var service = zigcoredevice.AppService.init(&devicectl);
    defer service.deinit();
    try std.testing.expectError(error.MalformedOutput, service.launch("X", "com.example.hello", .{}, &diagnostic));
    const reason = try allocator.print("{f}", .{diagnostic});
    defer allocator.free(reason);
    try std.testing.expectEqualStrings(output.stderr, reason);
}
