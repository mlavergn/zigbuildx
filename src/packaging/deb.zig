const std = @import("std");
const mod = @import("module.zig");

/// Writes a Debian binary package in process, with no `dpkg-deb`.
///
/// A `.deb` is an `ar` archive of three members: `debian-binary`, holding
/// `2.0`; `control.tar.gz`, the `control` file and `md5sums`; and
/// `data.tar.gz`, the files to install, relative to `/`. Entries are sorted,
/// owned by root and dated 0, and gzip's header has no time, so the same
/// input packs to the same bytes on every host. Unsigned: debsigs and apt
/// repository signatures are added to the finished package elsewhere.
pub const Deb = struct {
    const Self = @This();
    /// The `debian-binary` member: the format version.
    pub const format_version = "2.0\n";
    /// The `ar` archive's magic.
    pub const ar_magic = "!<arch>\n";
    /// The longest `ar` member name the header holds.
    pub const max_member_name = 16;

    /// Packs a `.deb`.
    ///
    /// - `allocator`: Allocator for the package; use an arena, as nothing is freed individually.
    /// - `info`: What the package says about itself, completed and checked.
    /// - `version`: The version as Debian spells it (`PackageInfo.packageVersion`).
    /// - `package_arch`: The Debian architecture (`arch`).
    /// - `payload`: The files to install.
    /// - Returns: The package; allocation errors.
    pub fn pack(allocator: std.mem.Allocator, info: *const mod.PackageInfo, version: []const u8, package_arch: []const u8, payload: *const mod.Payload) ![]u8 {
        const control_files = [_]mod.PayloadFile{
            .{ .path = "control", .bytes = try Self.control(allocator, info, version, package_arch, payload.installedSize()) },
            .{ .path = "md5sums", .bytes = try Self.md5sums(allocator, payload) },
        };
        const control_tar = try mod.Payload.gzip(allocator, try Self.tar(allocator, &control_files));
        const data_tar = try mod.Payload.gzip(allocator, try Self.tar(allocator, payload.entries));
        var out = std.Io.Writer.Allocating.init(allocator);
        out.writer.writeAll(ar_magic) catch return error.OutOfMemory;
        Self.arMember(&out.writer, "debian-binary", format_version) catch return error.OutOfMemory;
        Self.arMember(&out.writer, "control.tar.gz", control_tar) catch return error.OutOfMemory;
        Self.arMember(&out.writer, "data.tar.gz", data_tar) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    /// Returns the Debian architecture of a target.
    ///
    /// - `target`: The target the programs are built for.
    /// - Returns: `amd64`, `arm64`, `i386`, `armhf`, `armel` or `riscv64`, or null for any other.
    pub fn arch(target: std.Target) ?[]const u8 {
        return switch (target.cpu.arch) {
            .x86_64 => "amd64",
            .aarch64 => "arm64",
            .x86 => "i386",
            .arm => if (target.abi.float() == .hard) "armhf" else "armel",
            .riscv64 => "riscv64",
            else => null,
        };
    }

    /// Returns the package's file name, as Debian names one.
    ///
    /// - `allocator`: Allocator for the name.
    /// - `name`: The package name.
    /// - `version`: The version as Debian spells it.
    /// - `deb_arch`: The Debian architecture.
    /// - Returns: `<name>_<version>_<arch>.deb`; allocation errors.
    pub fn fileName(allocator: std.mem.Allocator, name: []const u8, version: []const u8, deb_arch: []const u8) ![]u8 {
        return allocator.print("{s}_{s}_{s}.deb", .{ name, version, deb_arch });
    }

    /// Writes the `control` file.
    ///
    /// - `allocator`: Allocator for the text.
    /// - `info`: What the package says about itself.
    /// - `version`: The version as Debian spells it.
    /// - `deb_arch`: The Debian architecture.
    /// - `installed`: The size of the files, in bytes.
    /// - Returns: The text; allocation errors.
    fn control(allocator: std.mem.Allocator, info: *const mod.PackageInfo, version: []const u8, deb_arch: []const u8, installed: u64) ![]u8 {
        var text = std.Io.Writer.Allocating.init(allocator);
        const w = &text.writer;
        w.print("Package: {s}\nVersion: {s}\nArchitecture: {s}\nMaintainer: {s}\nInstalled-Size: {d}\n", .{ info.name, version, deb_arch, info.maintainer, (installed + 1023) / 1024 }) catch return error.OutOfMemory;
        if (info.deb_depends.len != 0) {
            w.writeAll("Depends: ") catch return error.OutOfMemory;
            for (info.deb_depends, 0..) |depend, i| {
                const separator = if (i == 0) "" else ", ";
                w.print("{s}{s}", .{ separator, std.mem.trim(u8, depend, " \t") }) catch return error.OutOfMemory;
            }
            w.writeByte('\n') catch return error.OutOfMemory;
        }
        w.writeAll("Section: misc\nPriority: optional\n") catch return error.OutOfMemory;
        if (info.homepage.len != 0) {
            w.print("Homepage: {s}\n", .{info.homepage}) catch return error.OutOfMemory;
        }
        w.print("Description: {s}\n", .{info.summary}) catch return error.OutOfMemory;
        if (!std.mem.eql(u8, info.description, info.summary)) {
            // The extended description: each line indented one space, a blank line as ` .`.
            var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, info.description, "\r\n"), '\n');
            while (lines.next()) |raw| {
                const line = std.mem.trimEnd(u8, raw, "\r \t");
                const written = if (line.len == 0) "." else line;
                w.print(" {s}\n", .{written}) catch return error.OutOfMemory;
            }
        }
        return text.toOwnedSlice();
    }

    /// Writes the `md5sums` file: each file's MD5 and path, as `dpkg --verify` reads it.
    ///
    /// - `allocator`: Allocator for the text.
    /// - `payload`: The files.
    /// - Returns: The text; allocation errors.
    fn md5sums(allocator: std.mem.Allocator, payload: *const mod.Payload) ![]u8 {
        var text = std.Io.Writer.Allocating.init(allocator);
        for (payload.entries) |entry| {
            if (entry.is_directory) {
                continue;
            }
            var digest: [std.crypto.hash.Md5.digest_length]u8 = undefined;
            std.crypto.hash.Md5.hash(entry.bytes, &digest, .{});
            text.writer.print("{x}  {s}\n", .{ &digest, entry.path }) catch return error.OutOfMemory;
        }
        return text.toOwnedSlice();
    }

    /// Writes a tarball rooted at `./`, dated 0 and owned by root.
    ///
    /// - `allocator`: Allocator for the result and the names.
    /// - `entries`: The entries, sorted, each directory before what it holds.
    /// - Returns: The `.tar`; allocation errors.
    fn tar(allocator: std.mem.Allocator, entries: []const mod.PayloadFile) ![]u8 {
        var out = std.Io.Writer.Allocating.init(allocator);
        var writer: std.tar.Writer = .{ .underlying_writer = &out.writer };
        Self.writeTar(&writer, allocator, entries) catch |err| switch (err) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            else => return err,
        };
        return out.toOwnedSlice();
    }

    /// Writes the tarball's entries after its root directory.
    ///
    /// - `writer`: The tar writer.
    /// - `allocator`: Allocator for the names.
    /// - `entries`: The entries.
    /// - Returns: Write errors, or `error.NameTooLong` for a path tar cannot hold.
    fn writeTar(writer: *std.tar.Writer, allocator: std.mem.Allocator, entries: []const mod.PayloadFile) !void {
        try writer.writeDir("./", .{ .mode = mod.PayloadFile.executable_mode });
        for (entries) |entry| {
            const name = try allocator.print("./{s}", .{entry.path});
            if (entry.is_directory) {
                try writer.writeDir(name, .{ .mode = entry.mode });
            } else {
                try writer.writeFileBytes(name, entry.bytes, .{ .mode = entry.mode });
            }
        }
        try writer.finishPedantically();
    }

    /// Writes one `ar` member: a 60-byte header, the data, and a pad byte to an even length.
    ///
    /// - `writer`: The archive.
    /// - `name`: The member name, at most `max_member_name` bytes.
    /// - `data`: The member's contents.
    /// - Returns: Write errors.
    fn arMember(writer: *std.Io.Writer, name: []const u8, data: []const u8) !void {
        std.debug.assert(name.len <= max_member_name);
        try writer.print("{s: <16}{s: <12}{s: <6}{s: <6}{s: <8}{d: <10}`\n", .{ name, "0", "0", "0", "100644", data.len });
        try writer.writeAll(data);
        if (data.len % 2 == 1) {
            try writer.writeByte('\n');
        }
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// An `ar` archive's members, as `TestDeb.members` reads them.
const ArMembers = struct {
    const Self = @This();
    /// Their names, in order.
    names: [][]const u8,
    /// Their contents, in the same order.
    datas: [][]const u8,
};

/// Reads a `.deb` back.
const TestDeb = struct {
    const Self = @This();

    /// Splits an `ar` archive into its members' names and contents.
    ///
    /// - `allocator`: Allocator for the lists.
    /// - `bytes`: The archive.
    /// - Returns: The names and contents, in order; `error.InvalidArchive` when it is not one.
    fn members(allocator: std.mem.Allocator, bytes: []const u8) !ArMembers {
        if (!std.mem.startsWith(u8, bytes, Deb.ar_magic)) {
            return error.InvalidArchive;
        }
        var names: std.ArrayList([]const u8) = .empty;
        var datas: std.ArrayList([]const u8) = .empty;
        var at: usize = Deb.ar_magic.len;
        while (at < bytes.len) {
            const header = bytes[at..][0..60];
            if (!std.mem.eql(u8, header[58..60], "`\n")) {
                return error.InvalidArchive;
            }
            const size = try std.fmt.parseInt(usize, std.mem.trim(u8, header[48..58], " "), 10);
            try names.append(allocator, std.mem.trim(u8, header[0..16], " "));
            try datas.append(allocator, bytes[at + 60 ..][0..size]);
            at += 60 + size + size % 2;
        }
        return ArMembers{ .names = names.items, .datas = datas.items };
    }

    /// Lists a `.tar.gz`'s entries as `<name> <mode octal>` lines, each file followed by its contents.
    ///
    /// - `allocator`: Allocator for the listing.
    /// - `bytes`: The `.tar.gz`.
    /// - Returns: The listing; read errors.
    fn tarListing(allocator: std.mem.Allocator, bytes: []const u8) ![]const u8 {
        var reader = std.Io.Reader.fixed(bytes);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var decompress = std.compress.flate.Decompress.init(&reader, .gzip, &window);
        const raw = try decompress.reader.allocRemaining(allocator, std.Io.Limit.limited(1 << 20));
        var raw_reader = std.Io.Reader.fixed(raw);
        var name_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var link_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var it = std.tar.Iterator.init(&raw_reader, .{ .file_name_buffer = &name_buffer, .link_name_buffer = &link_buffer });
        var out = std.Io.Writer.Allocating.init(allocator);
        while (try it.next()) |entry| {
            try out.writer.print("{s} {o}\n", .{ entry.name, entry.mode });
            if (entry.kind == .file) {
                var content = std.Io.Writer.Allocating.init(allocator);
                try it.streamRemaining(entry, &content.writer);
                try out.writer.writeAll(content.written());
            }
        }
        return out.written();
    }
};

test "arch names Debian's architectures" {
    const linux = std.Target.Query{ .os_tag = .linux };
    const cases = [_]struct { std.Target.Query, ?[]const u8 }{
        .{ .{ .cpu_arch = .x86_64, .os_tag = linux.os_tag, .abi = .gnu }, "amd64" },
        .{ .{ .cpu_arch = .aarch64, .os_tag = linux.os_tag, .abi = .gnu }, "arm64" },
        .{ .{ .cpu_arch = .arm, .os_tag = linux.os_tag, .abi = .gnueabihf }, "armhf" },
        .{ .{ .cpu_arch = .arm, .os_tag = linux.os_tag, .abi = .gnueabi }, "armel" },
        .{ .{ .cpu_arch = .mips, .os_tag = linux.os_tag, .abi = .gnueabi }, null },
    };
    for (cases) |case| {
        const target = try std.zig.system.resolveTargetQuery(std.testing.io, case[0]);
        if (case[1]) |want| {
            try std.testing.expectEqualStrings(want, Deb.arch(target).?);
        } else {
            try std.testing.expectEqual(null, Deb.arch(target));
        }
    }
}

test "pack writes an ar archive whose control and data read back, the same bytes every time" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const info = mod.PackageInfo{
        .name = "hello",
        .version = "1.0.0-rc.1",
        .summary = "Says hello",
        .description = "Says hello.\n\nTwice.",
        .maintainer = "Example <dev@example.com>",
        .license = "MIT",
        .homepage = "https://example.com",
        .deb_depends = &.{ "libc6 (>= 2.31)", "zlib1g" },
    };
    const files = [_]mod.PayloadFile{
        .{ .path = "usr/share/doc/hello/README", .bytes = "hi\n" },
        .{ .path = "usr/bin/hello", .bytes = "ELF", .mode = mod.PayloadFile.executable_mode },
    };
    const payload = try mod.Payload.init(allocator, &files);
    const deb = try Deb.pack(allocator, &info, "1.0.0~rc.1", "amd64", &payload);

    const members = try TestDeb.members(allocator, deb);
    try std.testing.expectEqual(3, members.names.len);
    try std.testing.expectEqualStrings("debian-binary", members.names[0]);
    try std.testing.expectEqualStrings("2.0\n", members.datas[0]);
    try std.testing.expectEqualStrings("control.tar.gz", members.names[1]);
    try std.testing.expectEqualStrings("data.tar.gz", members.names[2]);
    try std.testing.expectEqualStrings(
        \\./ 755
        \\./control 644
        \\Package: hello
        \\Version: 1.0.0~rc.1
        \\Architecture: amd64
        \\Maintainer: Example <dev@example.com>
        \\Installed-Size: 1
        \\Depends: libc6 (>= 2.31), zlib1g
        \\Section: misc
        \\Priority: optional
        \\Homepage: https://example.com
        \\Description: Says hello
        \\ Says hello.
        \\ .
        \\ Twice.
        \\./md5sums 644
        \\b61b2d6c6fa62903b882aaa53452c111  usr/bin/hello
        \\764efa883dda1e11db47671c4a3bbd9e  usr/share/doc/hello/README
        \\
    , try TestDeb.tarListing(allocator, members.datas[1]));
    try std.testing.expectEqualStrings(
        \\./ 755
        \\./usr 755
        \\./usr/bin 755
        \\./usr/bin/hello 755
        \\ELF./usr/share 755
        \\./usr/share/doc 755
        \\./usr/share/doc/hello 755
        \\./usr/share/doc/hello/README 644
        \\hi
        \\
    , try TestDeb.tarListing(allocator, members.datas[2]));

    // The same files pack to the same bytes, whatever order they came in.
    const reversed = try mod.Payload.init(allocator, &.{ files[1], files[0] });
    try std.testing.expectEqualSlices(u8, deb, try Deb.pack(allocator, &info, "1.0.0~rc.1", "amd64", &reversed));
    try std.testing.expectEqualStrings("hello_1.0.0~rc.1_amd64.deb", try Deb.fileName(allocator, "hello", "1.0.0~rc.1", "amd64"));
}
