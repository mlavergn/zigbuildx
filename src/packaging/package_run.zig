const std = @import("std");
const log = std.log.scoped(.zigbuildx_package_run);
const mod = @import("module.zig");

/// One `--file=<mode>:<dest>=<path>` argument, as `PackageRun` splits it.
const FileArgument = struct {
    const Self = @This();
    /// The mode it installs with.
    mode: u32,
    /// Where it installs, relative to `/`.
    dest: []const u8,
    /// The file to read.
    source: []const u8,
};

/// The host tool's `package` command: builds one package `Package` declared.
///
/// `zigbuildx package <deb|rpm> <out> <package.zon> <arch> [--file=<mode>:<dest>=<path>]...`
/// packs the files, each read from `<path>` and installed at `/<dest>` with
/// the octal `<mode>`; `zigbuildx package dmg <out> <app> <volume>` images an
/// `.app`. Modes come from the command line, not the files, so a package
/// built on Windows, which keeps no executable bit, matches one built elsewhere.
pub const PackageRun = struct {
    const Self = @This();
    /// The largest file read into a package: an `.rpm` header records sizes in 32 bits.
    pub const max_file_bytes = std.math.maxInt(u32);
    /// The prefix of a file argument.
    pub const file_prefix = "--file=";
    /// The usage line.
    const usage = "usage: zigbuildx package <deb|rpm> <out> <package.zon> <arch> [--file=<mode>:<dest>=<path>]... | package dmg <out> <app> <volume>";

    /// Runs `zigbuildx package`.
    ///
    /// - `process_init`: The process's allocator and IO.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.PackageFailed` with the reason logged, `error.ToolFailed` from `hdiutil`; IO errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const allocator = process_init.arena.allocator();
        const io = process_init.io;
        if (args.len < 3) {
            return Self.badArguments();
        }
        const format = args[1];
        const out = args[2];
        if (std.mem.eql(u8, format, "dmg")) {
            if (args.len != 5) {
                return Self.badArguments();
            }
            return mod.Dmg.create(allocator, io, args[3], args[4], out);
        }
        const is_deb = std.mem.eql(u8, format, "deb");
        if (!is_deb and !std.mem.eql(u8, format, "rpm")) {
            return Self.badArguments();
        }
        if (args.len < 5) {
            return Self.badArguments();
        }

        const info_path = args[3];
        const source = try std.Io.Dir.cwd().readFileAllocOptions(io, info_path, allocator, std.Io.Limit.limited(mod.PackageInfo.max_serialized_bytes), std.mem.Alignment.of(u8), 0);
        // SAFETY: parse fills it before returning error.ParseZon, the only path that reads it.
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        const info = mod.PackageInfo.parse(allocator, source, &diagnostics) catch |err| switch (err) {
            error.ParseZon => return Self.fail("{f}", .{diagnostics.fmt(info_path)}),
            error.OutOfMemory => return err,
        };
        const version = try mod.PackageInfo.packageVersion(allocator, info.version) orelse return Self.fail("{s}: version \"{s}\" is not one a package takes", .{ info_path, info.version });
        var files: std.ArrayList(mod.PayloadFile) = .empty;
        for (args[5..]) |arg| {
            try files.append(allocator, try Self.readFile(allocator, io, arg));
        }
        const payload = mod.Payload.init(allocator, files.items) catch |err| switch (err) {
            error.InvalidPath, error.DuplicatePath => return Self.fail("{s}: the files do not lay out as a package [{any}]", .{ out, err }),
            error.OutOfMemory => return err,
        };
        const packed_bytes = if (is_deb) mod.Deb.pack(allocator, &info, version, args[4], &payload) else mod.Rpm.pack(allocator, &info, version, args[4], &payload);
        const bytes = packed_bytes catch |err| switch (err) {
            error.PackageTooLarge => return Self.fail("{s}: an .rpm holds at most 4 GiB", .{out}),
            error.InvalidRequire => return Self.fail("{s}: an rpm_requires entry does not parse", .{info_path}),
            else => return err,
        };
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out, .data = bytes });
    }

    /// Reads one `--file=<mode>:<dest>=<path>` argument's file.
    ///
    /// - `allocator`: Allocator for the contents.
    /// - `io`: IO for the read.
    /// - `arg`: The argument.
    /// - Returns: The file at its destination; `error.InvalidArguments` when the argument does not parse, `error.PackageFailed` for a file past 4 GiB; IO errors.
    fn readFile(allocator: std.mem.Allocator, io: std.Io, arg: []const u8) !mod.PayloadFile {
        const parsed = Self.parseFileArg(arg) orelse {
            log.err("bad file argument {s}; {s}", .{ arg, usage });
            return error.InvalidArguments;
        };
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, parsed.source, allocator, std.Io.Limit.limited(max_file_bytes)) catch |err| switch (err) {
            error.StreamTooLong => return Self.fail("{s}: a packaged file holds at most 4 GiB", .{parsed.source}),
            else => return err,
        };
        return mod.PayloadFile{ .path = parsed.dest, .bytes = bytes, .mode = parsed.mode };
    }

    /// Splits a file argument into its mode, destination and source.
    ///
    /// - `arg`: `--file=<octal mode>:<dest>=<path>`.
    /// - Returns: The parts, or null when it is not of that form.
    fn parseFileArg(arg: []const u8) ?FileArgument {
        if (!std.mem.startsWith(u8, arg, file_prefix)) {
            return null;
        }
        const rest = arg[file_prefix.len..];
        const colon = std.mem.findScalar(u8, rest, ':') orelse return null;
        const equals = std.mem.findScalarPos(u8, rest, colon, '=') orelse return null;
        const mode = std.fmt.parseInt(u32, rest[0..colon], 8) catch return null;
        if (mode > 0o777 or equals == colon + 1 or equals + 1 == rest.len) {
            return null;
        }
        return FileArgument{ .mode = mode, .dest = rest[colon + 1 .. equals], .source = rest[equals + 1 ..] };
    }

    /// Logs the usage line.
    ///
    /// - Returns: Always `error.InvalidArguments`.
    fn badArguments() error{InvalidArguments} {
        log.err("{s}", .{usage});
        return error.InvalidArguments;
    }

    /// Logs why the package cannot be built.
    ///
    /// - `fmt`: The message format.
    /// - `args`: Its arguments.
    /// - Returns: Always `error.PackageFailed`.
    fn fail(comptime fmt: []const u8, args: anytype) error{PackageFailed} {
        log.err(fmt, args);
        return error.PackageFailed;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "parseFileArg reads a mode, a destination and a source" {
    const parsed = PackageRun.parseFileArg("--file=755:usr/bin/hello=/cache/o/abc/hello").?;
    try std.testing.expectEqual(0o755, parsed.mode);
    try std.testing.expectEqualStrings("usr/bin/hello", parsed.dest);
    try std.testing.expectEqualStrings("/cache/o/abc/hello", parsed.source);
    // A Windows source keeps its drive's colon: only the first colon ends the mode.
    try std.testing.expectEqualStrings("C:\\cache\\hello", PackageRun.parseFileArg("--file=644:usr/a=C:\\cache\\hello").?.source);
    for ([_][]const u8{ "--file=usr/a=b", "--file=9:usr/a=b", "--file=1755:usr/a=b", "--file=644:=b", "--file=644:usr/a=", "--fil=644:a=b" }) |arg| {
        try std.testing.expectEqual(null, PackageRun.parseFileArg(arg));
    }
}
