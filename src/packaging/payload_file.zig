/// One entry a package installs: a file or a directory, where it goes and its mode.
pub const PayloadFile = struct {
    const Self = @This();
    /// The mode of a directory or a program.
    pub const executable_mode: u32 = 0o755;
    /// The mode of any other file.
    pub const file_mode: u32 = 0o644;

    /// Where it installs, relative to `/`, with `/` separators and no leading `./`: `usr/bin/hello`.
    path: []const u8,
    /// The contents, borrowed; empty for a directory.
    bytes: []const u8 = "",
    /// Its permission bits: `executable_mode` or `file_mode`.
    mode: u32 = file_mode,
    /// Whether it is a directory rather than a file.
    is_directory: bool = false,
};
