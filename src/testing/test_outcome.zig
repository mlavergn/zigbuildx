/// What a child process did: whether it exited 0, and its output.
pub const TestOutcome = struct {
    const Self = @This();
    /// Whether it exited 0.
    ok: bool,
    /// Its stderr, then its stdout.
    output: []const u8,
};
