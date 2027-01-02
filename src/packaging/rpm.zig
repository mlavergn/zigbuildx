const std = @import("std");
const mod = @import("module.zig");

/// A tag of an `.rpm`'s main header (`rpmtag.h`).
const RpmTag = enum(u32) {
    const Self = @This();
    /// The region holding every other tag (`RPMTAG_HEADERIMMUTABLE`).
    headerImmutable = 63,
    /// The locales translated strings are given in.
    headerI18nTable = 100,
    /// The package name.
    name = 1000,
    /// The version.
    version = 1001,
    /// The release.
    release = 1002,
    /// The one-line summary.
    summary = 1004,
    /// The longer description.
    description = 1005,
    /// When it was built, Unix seconds.
    buildTime = 1006,
    /// Where it was built.
    buildHost = 1007,
    /// The size of its files, in bytes.
    size = 1009,
    /// The license.
    license = 1014,
    /// Who packaged it.
    packager = 1015,
    /// Its group, a category rpm no longer uses.
    group = 1016,
    /// The project's web page.
    url = 1020,
    /// The operating system.
    os = 1021,
    /// The architecture.
    arch = 1022,
    /// Each file's size.
    fileSizes = 1028,
    /// Each file's type and permission bits.
    fileModes = 1030,
    /// Each device file's device number.
    fileRdevs = 1033,
    /// Each file's modification time.
    fileMtimes = 1034,
    /// Each file's digest, hex.
    fileDigests = 1035,
    /// Each symbolic link's target.
    fileLinkTos = 1036,
    /// Each file's flags (configuration, documentation).
    fileFlags = 1037,
    /// Each file's owner.
    fileUserName = 1039,
    /// Each file's group.
    fileGroupName = 1040,
    /// The source package it was built from; its presence marks a binary package.
    sourceRpm = 1044,
    /// What `rpm -V` checks of each file.
    fileVerifyFlags = 1045,
    /// The capabilities it provides.
    provideName = 1047,
    /// Each requirement's comparison.
    requireFlags = 1048,
    /// The capabilities it requires.
    requireName = 1049,
    /// Each requirement's version.
    requireVersion = 1050,
    /// Each file's device, for hard links.
    fileDevices = 1095,
    /// Each file's inode, for hard links.
    fileInodes = 1096,
    /// Each file's language.
    fileLangs = 1097,
    /// Each capability's comparison.
    provideFlags = 1112,
    /// Each capability's version.
    provideVersion = 1113,
    /// Each file's directory, as an index into `dirNames`.
    dirIndexes = 1116,
    /// Each file's name.
    baseNames = 1117,
    /// The files' directories, each ending in `/`.
    dirNames = 1118,
    /// The payload's archive format.
    payloadFormat = 1124,
    /// The payload's compression.
    payloadCompressor = 1125,
    /// The payload's compression level.
    payloadFlags = 1126,
    /// The algorithm of `fileDigests`.
    fileDigestAlgo = 5011,
    /// The strings' encoding.
    encoding = 5062,
    /// The compressed payload's digest, hex.
    payloadDigest = 5092,
    /// The algorithm of `payloadDigest`.
    payloadDigestAlgo = 5093,
};

/// A tag of an `.rpm`'s signature header, whose numbers overlap the main header's.
const RpmSigTag = enum(u32) {
    const Self = @This();
    /// The region holding every other tag (`RPMTAG_HEADERSIGNATURES`).
    headerSignatures = 62,
    /// The main header's SHA-1, hex.
    sha1 = 269,
    /// The main header's SHA-256, hex.
    sha256 = 273,
    /// The size of the main header and the payload.
    size = 1000,
    /// The MD5 of the main header and the payload.
    md5 = 1004,
    /// The size of the payload uncompressed.
    payloadSize = 1007,
};

/// The type of a header entry's data.
const RpmType = enum(u32) {
    const Self = @This();
    /// Big-endian 16-bit integers.
    int16 = 3,
    /// Big-endian 32-bit integers.
    int32 = 4,
    /// One NUL-terminated string.
    string = 6,
    /// Raw bytes.
    bin = 7,
    /// NUL-terminated strings.
    stringArray = 8,
    /// A NUL-terminated string per locale.
    i18nString = 9,

    /// Returns the alignment the entry's data needs in the header's store.
    ///
    /// - `self`: The type.
    /// - Returns: 2 for `int16`, 4 for `int32`, 1 otherwise.
    fn alignment(self: *const Self) usize {
        return switch (self.*) {
            .int16 => 2,
            .int32 => 4,
            else => 1,
        };
    }
};

/// One entry of an `.rpm` header, its data already in big-endian bytes.
const RpmEntry = struct {
    const Self = @This();
    /// The tag.
    tag: u32,
    /// The data's type.
    kind: RpmType,
    /// How many values the data holds.
    count: u32,
    /// The data.
    data: []const u8,
};

/// An `.rpm` header being built: entries added in any order, encoded sorted by tag behind a region tag.
const RpmHeader = struct {
    const Self = @This();
    /// The bytes every header starts with: its magic, version 1, and four reserved bytes.
    const magic = [_]u8{ 0x8e, 0xad, 0xe8, 0x01, 0, 0, 0, 0 };
    /// The size of an index entry, and the count of a region tag's data.
    const entry_size = 16;

    /// Allocator for the entries' data; an arena.
    allocator: std.mem.Allocator,
    /// The entries, in the order added.
    entries: std.ArrayList(RpmEntry) = .empty,

    /// Adds a string.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `text`: The string.
    /// - Returns: Allocation errors.
    fn addString(self: *Self, tag: u32, text: []const u8) !void {
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .string,
            .count = 1,
            .data = try std.mem.concat(self.allocator, u8, &.{ text, "\x00" }),
        });
    }

    /// Adds a string translated into the header's one locale, `C`.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `text`: The string.
    /// - Returns: Allocation errors.
    fn addI18n(self: *Self, tag: u32, text: []const u8) !void {
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .i18nString,
            .count = 1,
            .data = try std.mem.concat(self.allocator, u8, &.{ text, "\x00" }),
        });
    }

    /// Adds a list of strings.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `texts`: The strings.
    /// - Returns: Allocation errors.
    fn addStrings(self: *Self, tag: u32, texts: []const []const u8) !void {
        var data: std.ArrayList(u8) = .empty;
        for (texts) |text| {
            try data.appendSlice(self.allocator, text);
            try data.append(self.allocator, 0);
        }
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .stringArray,
            .count = @intCast(texts.len),
            .data = data.items,
        });
    }

    /// Adds 32-bit integers.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `values`: The integers.
    /// - Returns: Allocation errors.
    fn addInt32s(self: *Self, tag: u32, values: []const u32) !void {
        const data = try self.allocator.alloc(u8, values.len * 4);
        for (values, 0..) |value, i| {
            std.mem.writeInt(u32, data[i * 4 ..][0..4], value, .big);
        }
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .int32,
            .count = @intCast(values.len),
            .data = data,
        });
    }

    /// Adds 16-bit integers.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `values`: The integers.
    /// - Returns: Allocation errors.
    fn addInt16s(self: *Self, tag: u32, values: []const u16) !void {
        const data = try self.allocator.alloc(u8, values.len * 2);
        for (values, 0..) |value, i| {
            std.mem.writeInt(u16, data[i * 2 ..][0..2], value, .big);
        }
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .int16,
            .count = @intCast(values.len),
            .data = data,
        });
    }

    /// Adds raw bytes.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag's number.
    /// - `bytes`: The bytes.
    /// - Returns: Allocation errors.
    fn addBin(self: *Self, tag: u32, bytes: []const u8) !void {
        try self.entries.append(self.allocator, RpmEntry{
            .tag = tag,
            .kind = .bin,
            .count = @intCast(bytes.len),
            .data = try self.allocator.dupe(u8, bytes),
        });
    }

    /// Encodes the header: magic, counts, the region entry and the sorted index, then the data store.
    ///
    /// - `self`: The header; its entries are sorted in place.
    /// - `region_tag`: `62` for the signature header, `63` for the main one.
    /// - Returns: The header's bytes; allocation errors.
    fn encode(self: *Self, region_tag: u32) ![]u8 {
        // rpm checks that the data is in index order, each value aligned for its type, and that
        // the store ends with the region's trailer, whose negative offset spans the whole index.
        std.mem.sort(RpmEntry, self.entries.items, {}, Self.lessThan);
        const count: u32 = @intCast(self.entries.items.len + 1);
        var index: std.ArrayList(u8) = .empty;
        var store: std.ArrayList(u8) = .empty;
        for (self.entries.items) |entry| {
            const alignment = entry.kind.alignment();
            while (store.items.len % alignment != 0) try store.append(self.allocator, 0);
            try Self.appendEntry(self.allocator, &index, entry.tag, @backingInt(entry.kind), @intCast(store.items.len), entry.count);
            try store.appendSlice(self.allocator, entry.data);
        }
        const trailer_at: u32 = @intCast(store.items.len);
        try Self.appendEntry(self.allocator, &store, region_tag, @backingInt(RpmType.bin), @bitCast(-@as(i32, @intCast(count * entry_size))), entry_size);
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(self.allocator, &magic);
        try Self.appendInt(self.allocator, &out, count);
        try Self.appendInt(self.allocator, &out, @intCast(store.items.len));
        try Self.appendEntry(self.allocator, &out, region_tag, @backingInt(RpmType.bin), trailer_at, entry_size);
        try out.appendSlice(self.allocator, index.items);
        try out.appendSlice(self.allocator, store.items);
        return out.items;
    }

    /// Appends a 16-byte index entry: tag, type, offset and count, big-endian.
    ///
    /// - `allocator`: Allocator for the list.
    /// - `list`: Where it goes.
    /// - `tag`: The tag.
    /// - `kind`: The type's number.
    /// - `offset`: Where its data starts in the store.
    /// - `count`: How many values it holds.
    /// - Returns: Allocation errors.
    fn appendEntry(allocator: std.mem.Allocator, list: *std.ArrayList(u8), tag: u32, kind: u32, offset: u32, count: u32) !void {
        for ([_]u32{ tag, kind, offset, count }) |value| {
            try Self.appendInt(allocator, list, value);
        }
    }

    /// Appends a big-endian 32-bit integer.
    ///
    /// - `allocator`: Allocator for the list.
    /// - `list`: Where it goes.
    /// - `value`: The integer.
    /// - Returns: Allocation errors.
    fn appendInt(allocator: std.mem.Allocator, list: *std.ArrayList(u8), value: u32) !void {
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, value, .big);
        try list.appendSlice(allocator, &bytes);
    }

    /// Orders entries by tag, for `std.mem.sort`.
    ///
    /// - `context`: Unused.
    /// - `a`: The left entry.
    /// - `b`: The right entry.
    /// - Returns: Whether `a` sorts first.
    fn lessThan(context: void, a: RpmEntry, b: RpmEntry) bool {
        _ = context;
        return a.tag < b.tag;
    }
};

/// Writes an RPM binary package in process, with no `rpmbuild`.
///
/// The v4 format `rpm` 4.x installs: a 96-byte lead, a signature header
/// (sizes and the header's SHA-1, SHA-256 and the MD5 of header and payload),
/// padded to 8 bytes, the main header, and a gzipped `newc` cpio payload whose
/// names start `./`. File digests are SHA-256; the payload's is recorded too.
/// Every file is owned by root and dated 0, so the same input packs to the
/// same bytes. The package owns its files and each directory named after
/// it (`usr/lib/<name>`, `usr/share/doc/<name>`), not shared ones like
/// `usr/bin`. Unsigned: `rpmsign` adds a signature to the finished package.
pub const Rpm = struct {
    const Self = @This();
    /// The lead's size.
    pub const lead_size = 96;
    /// The lead's magic.
    pub const lead_magic = [_]u8{ 0xed, 0xab, 0xee, 0xdb };
    /// The lead's signature type: a header-style signature.
    pub const signature_type = 5;
    /// The cpio `newc` magic.
    pub const cpio_magic = "070701";
    /// The last cpio entry's name.
    pub const cpio_trailer = "TRAILER!!!";
    /// The size of a cpio `newc` header.
    pub const cpio_header_size = 110;
    /// What a cpio entry's name and data are each padded to a multiple of.
    pub const cpio_alignment = 4;
    /// What the signature header is padded to a multiple of, before the main header.
    pub const signature_alignment = 8;
    /// The digest algorithm number for SHA-256 (`PGPHASHALGO_SHA256`).
    pub const sha256_algo = 8;
    /// `RPMSENSE_LESS`: the version must be lower.
    pub const sense_less = 1 << 1;
    /// `RPMSENSE_GREATER`: the version must be higher.
    pub const sense_greater = 1 << 2;
    /// `RPMSENSE_EQUAL`: the version may be equal.
    pub const sense_equal = 1 << 3;
    /// `RPMSENSE_RPMLIB`: a feature of rpm itself.
    pub const sense_rpmlib = 1 << 24;
    /// Verify every attribute of a file (`RPMVERIFY_ALL`).
    pub const verify_all: u32 = 0xffff_ffff;
    /// What `rpm -qi` shows as the build host; fixed, so builds match.
    pub const build_host = "zigbuildx";
    /// The rpm features the package needs, each `<=` the version that added it.
    pub const rpmlib_features = [_][2][]const u8{
        .{ "rpmlib(CompressedFileNames)", "3.0.4-1" },
        .{ "rpmlib(FileDigests)", "4.6.0-1" },
        .{ "rpmlib(PayloadFilesHavePrefix)", "4.0-1" },
    };
    /// The feature a version with `~` needs.
    pub const tilde_feature = [2][]const u8{ "rpmlib(TildeInVersions)", "4.10.0-1" };

    /// Packs an `.rpm`.
    ///
    /// - `allocator`: Allocator for the package; use an arena, as nothing is freed individually.
    /// - `info`: What the package says about itself, completed and checked.
    /// - `version`: The version as rpm spells it (`PackageInfo.packageVersion`).
    /// - `package_arch`: The rpm architecture (`arch`).
    /// - `payload`: The files to install.
    /// - Returns: The package; `error.PackageTooLarge` past 4 GiB, `error.InvalidRequire` for an `rpm_requires` entry that does not parse; allocation errors.
    pub fn pack(allocator: std.mem.Allocator, info: *const mod.PackageInfo, version: []const u8, package_arch: []const u8, payload: *const mod.Payload) ![]u8 {
        var owned: std.ArrayList(mod.PayloadFile) = .empty;
        for (payload.entries) |entry| {
            if (!entry.is_directory or std.mem.eql(u8, std.Io.Dir.path.basenamePosix(entry.path), info.name)) {
                try owned.append(allocator, entry);
            }
        }
        const archive = try Self.cpio(allocator, owned.items);
        const compressed = try mod.Payload.gzip(allocator, archive);
        const header = try Self.mainHeader(allocator, info, version, package_arch, owned.items, compressed);

        var signature: RpmHeader = .{ .allocator = allocator };
        var sha1: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
        std.crypto.hash.Sha1.hash(header, &sha1, .{});
        var sha256: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(header, &sha256, .{});
        var md5_state = std.crypto.hash.Md5.init(.{});
        md5_state.update(header);
        md5_state.update(compressed);
        var md5: [std.crypto.hash.Md5.digest_length]u8 = undefined;
        md5_state.final(&md5);
        try signature.addString(@backingInt(RpmSigTag.sha1), &std.fmt.bytesToHex(sha1, .lower));
        try signature.addString(@backingInt(RpmSigTag.sha256), &std.fmt.bytesToHex(sha256, .lower));
        try signature.addInt32s(@backingInt(RpmSigTag.size), &.{try Self.size32(header.len + compressed.len)});
        try signature.addBin(@backingInt(RpmSigTag.md5), &md5);
        try signature.addInt32s(@backingInt(RpmSigTag.payloadSize), &.{try Self.size32(archive.len)});
        const signature_bytes = try signature.encode(@backingInt(RpmSigTag.headerSignatures));

        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(allocator, &Self.lead(info.name, version, info.release, package_arch));
        try out.appendSlice(allocator, signature_bytes);
        try out.appendNTimes(allocator, 0, std.mem.alignForward(usize, signature_bytes.len, signature_alignment) - signature_bytes.len);
        try out.appendSlice(allocator, header);
        try out.appendSlice(allocator, compressed);
        return out.items;
    }

    /// Returns the rpm architecture of a target.
    ///
    /// - `target`: The target the programs are built for.
    /// - Returns: `x86_64`, `aarch64`, `i686`, `armv7hl` or `riscv64`, or null for any other (soft-float ARM included).
    pub fn arch(target: std.Target) ?[]const u8 {
        return switch (target.cpu.arch) {
            .x86_64 => "x86_64",
            .aarch64 => "aarch64",
            .x86 => "i686",
            .arm => if (target.abi.float() == .hard) "armv7hl" else null,
            .riscv64 => "riscv64",
            else => null,
        };
    }

    /// Returns the package's file name, as rpm names one.
    ///
    /// - `allocator`: Allocator for the name.
    /// - `name`: The package name.
    /// - `version`: The version as rpm spells it.
    /// - `release`: The release.
    /// - `rpm_arch`: The rpm architecture.
    /// - Returns: `<name>-<version>-<release>.<arch>.rpm`; allocation errors.
    pub fn fileName(allocator: std.mem.Allocator, name: []const u8, version: []const u8, release: []const u8, rpm_arch: []const u8) ![]u8 {
        return allocator.print("{s}-{s}-{s}.{s}.rpm", .{ name, version, release, rpm_arch });
    }

    /// Writes the main header.
    ///
    /// - `allocator`: Allocator for the header.
    /// - `info`: What the package says about itself.
    /// - `version`: The version as rpm spells it.
    /// - `rpm_arch`: The rpm architecture.
    /// - `files`: The entries the package owns, sorted by path.
    /// - `compressed`: The gzipped payload, whose digest the header records.
    /// - Returns: The header's bytes; `error.PackageTooLarge` past 4 GiB, `error.InvalidRequire` for an `rpm_requires` entry that does not parse; allocation errors.
    fn mainHeader(allocator: std.mem.Allocator, info: *const mod.PackageInfo, version: []const u8, rpm_arch: []const u8, files: []const mod.PayloadFile, compressed: []const u8) ![]u8 {
        var header: RpmHeader = .{ .allocator = allocator };
        try header.addStrings(@backingInt(RpmTag.headerI18nTable), &.{"C"});
        try header.addString(@backingInt(RpmTag.name), info.name);
        try header.addString(@backingInt(RpmTag.version), version);
        try header.addString(@backingInt(RpmTag.release), info.release);
        try header.addI18n(@backingInt(RpmTag.summary), info.summary);
        try header.addI18n(@backingInt(RpmTag.description), info.description);
        try header.addInt32s(@backingInt(RpmTag.buildTime), &.{0});
        try header.addString(@backingInt(RpmTag.buildHost), build_host);
        try header.addString(@backingInt(RpmTag.license), info.license);
        try header.addString(@backingInt(RpmTag.packager), info.maintainer);
        try header.addI18n(@backingInt(RpmTag.group), "Unspecified");
        if (info.homepage.len != 0) {
            try header.addString(@backingInt(RpmTag.url), info.homepage);
        }
        try header.addString(@backingInt(RpmTag.os), "linux");
        try header.addString(@backingInt(RpmTag.arch), rpm_arch);
        // Its presence is what marks a binary package; rpm treats one without it as a source package.
        try header.addString(@backingInt(RpmTag.sourceRpm), try allocator.print("{s}-{s}-{s}.src.rpm", .{ info.name, version, info.release }));

        const count = files.len;
        const sizes = try allocator.alloc(u32, count);
        const modes = try allocator.alloc(u16, count);
        const digests = try allocator.alloc([]const u8, count);
        const inodes = try allocator.alloc(u32, count);
        const dir_indexes = try allocator.alloc(u32, count);
        const base_names = try allocator.alloc([]const u8, count);
        var dir_names: std.ArrayList([]const u8) = .empty;
        var dir_index: std.StringHashMapUnmanaged(u32) = .empty;
        var total: u64 = 0;
        for (files, 0..) |file, i| {
            sizes[i] = try Self.size32(file.bytes.len);
            total += file.bytes.len;
            modes[i] = @intCast(Self.cpioMode(file));
            inodes[i] = @intCast(i + 1);
            if (file.is_directory) {
                digests[i] = "";
            } else {
                var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(file.bytes, &digest, .{});
                digests[i] = try allocator.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
            }
            const slash = std.mem.findScalarLast(u8, file.path, '/');
            const parent = if (slash) |at| file.path[0 .. at + 1] else "";
            const dir = try allocator.print("/{s}", .{parent});
            base_names[i] = if (slash) |at| file.path[at + 1 ..] else file.path;
            const slot = try dir_index.getOrPut(allocator, dir);
            if (!slot.found_existing) {
                slot.value_ptr.* = @intCast(dir_names.items.len);
                try dir_names.append(allocator, dir);
            }
            dir_indexes[i] = slot.value_ptr.*;
        }
        try header.addInt32s(@backingInt(RpmTag.size), &.{try Self.size32(total)});
        if (count != 0) {
            try header.addInt32s(@backingInt(RpmTag.fileSizes), sizes);
            try header.addInt16s(@backingInt(RpmTag.fileModes), modes);
            try header.addInt16s(@backingInt(RpmTag.fileRdevs), try Self.filled(u16, allocator, count, 0));
            try header.addInt32s(@backingInt(RpmTag.fileMtimes), try Self.filled(u32, allocator, count, 0));
            try header.addStrings(@backingInt(RpmTag.fileDigests), digests);
            try header.addStrings(@backingInt(RpmTag.fileLinkTos), try Self.filled([]const u8, allocator, count, ""));
            try header.addInt32s(@backingInt(RpmTag.fileFlags), try Self.filled(u32, allocator, count, 0));
            try header.addStrings(@backingInt(RpmTag.fileUserName), try Self.filled([]const u8, allocator, count, "root"));
            try header.addStrings(@backingInt(RpmTag.fileGroupName), try Self.filled([]const u8, allocator, count, "root"));
            try header.addInt32s(@backingInt(RpmTag.fileVerifyFlags), try Self.filled(u32, allocator, count, verify_all));
            try header.addInt32s(@backingInt(RpmTag.fileDevices), try Self.filled(u32, allocator, count, 1));
            try header.addInt32s(@backingInt(RpmTag.fileInodes), inodes);
            try header.addStrings(@backingInt(RpmTag.fileLangs), try Self.filled([]const u8, allocator, count, ""));
            try header.addInt32s(@backingInt(RpmTag.dirIndexes), dir_indexes);
            try header.addStrings(@backingInt(RpmTag.baseNames), base_names);
            try header.addStrings(@backingInt(RpmTag.dirNames), dir_names.items);
            try header.addInt32s(@backingInt(RpmTag.fileDigestAlgo), &.{sha256_algo});
        }

        try header.addStrings(@backingInt(RpmTag.provideName), &.{info.name});
        try header.addInt32s(@backingInt(RpmTag.provideFlags), &.{sense_equal});
        try header.addStrings(@backingInt(RpmTag.provideVersion), &.{try allocator.print("{s}-{s}", .{ version, info.release })});

        var require_names: std.ArrayList([]const u8) = .empty;
        var require_flags: std.ArrayList(u32) = .empty;
        var require_versions: std.ArrayList([]const u8) = .empty;
        for (rpmlib_features ++ [_][2][]const u8{tilde_feature}, 0..) |feature, i| {
            // The tilde feature, last, only when the version uses one.
            if (i == rpmlib_features.len and std.mem.findScalar(u8, version, '~') == null) {
                break;
            }
            try require_names.append(allocator, feature[0]);
            try require_flags.append(allocator, sense_rpmlib | sense_less | sense_equal);
            try require_versions.append(allocator, feature[1]);
        }
        for (info.rpm_requires) |require| {
            const parts = mod.PackageInfo.splitRequire(require) orelse return error.InvalidRequire;
            try require_names.append(allocator, parts[0]);
            try require_flags.append(allocator, Self.senseOf(parts[1]));
            try require_versions.append(allocator, parts[2]);
        }
        try header.addInt32s(@backingInt(RpmTag.requireFlags), require_flags.items);
        try header.addStrings(@backingInt(RpmTag.requireName), require_names.items);
        try header.addStrings(@backingInt(RpmTag.requireVersion), require_versions.items);

        try header.addString(@backingInt(RpmTag.payloadFormat), "cpio");
        try header.addString(@backingInt(RpmTag.payloadCompressor), "gzip");
        try header.addString(@backingInt(RpmTag.payloadFlags), "9");
        try header.addString(@backingInt(RpmTag.encoding), "utf-8");
        var payload_digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(compressed, &payload_digest, .{});
        try header.addStrings(@backingInt(RpmTag.payloadDigest), &.{&std.fmt.bytesToHex(payload_digest, .lower)});
        try header.addInt32s(@backingInt(RpmTag.payloadDigestAlgo), &.{sha256_algo});
        return header.encode(@backingInt(RpmTag.headerImmutable));
    }

    /// Writes the 96-byte lead, which rpm reads only for its magic and signature type.
    ///
    /// - `name`: The package name.
    /// - `version`: The version as rpm spells it.
    /// - `release`: The release.
    /// - `rpm_arch`: The rpm architecture, for the lead's architecture number.
    /// - Returns: The lead.
    fn lead(name: []const u8, version: []const u8, release: []const u8, rpm_arch: []const u8) [lead_size]u8 {
        var bytes: [lead_size]u8 = @splat(0);
        @memcpy(bytes[0..4], &lead_magic);
        // Format 3.0.
        bytes[4] = 3;
        // Type 0, a binary package; then rpmrc's architecture number.
        std.mem.writeInt(u16, bytes[8..10], Self.archNumber(rpm_arch), .big);
        var writer = std.Io.Writer.fixed(bytes[10..75]);
        // Truncated to fit, as rpmbuild does; rpm never reads it.
        writer.print("{s}-{s}-{s}", .{ name, version, release }) catch {};
        // The OS, 1 for Linux, and the signature type.
        std.mem.writeInt(u16, bytes[76..78], 1, .big);
        std.mem.writeInt(u16, bytes[78..80], signature_type, .big);
        return bytes;
    }

    /// Returns rpmrc's number for an architecture, which only the lead records.
    ///
    /// - `rpm_arch`: The rpm architecture.
    /// - Returns: Its number: 1 for the x86 family, 12 for ARM, 19 for AArch64, 22 for RISC-V.
    fn archNumber(rpm_arch: []const u8) u16 {
        if (std.mem.eql(u8, rpm_arch, "aarch64")) {
            return 19;
        }
        if (std.mem.eql(u8, rpm_arch, "armv7hl")) {
            return 12;
        }
        if (std.mem.eql(u8, rpm_arch, "riscv64")) {
            return 22;
        }
        return 1;
    }

    /// Writes the cpio `newc` archive of the owned entries, names starting `./`.
    ///
    /// - `allocator`: Allocator for the archive.
    /// - `files`: The entries, in header order; each entry's inode is its position plus one.
    /// - Returns: The archive; `error.PackageTooLarge` for a file past 4 GiB; allocation errors.
    fn cpio(allocator: std.mem.Allocator, files: []const mod.PayloadFile) ![]u8 {
        var out = std.Io.Writer.Allocating.init(allocator);
        for (files, 0..) |file, i| {
            const name = try allocator.print("./{s}", .{file.path});
            const link_count: u32 = if (file.is_directory) 2 else 1;
            Self.cpioEntry(&out.writer, @intCast(i + 1), Self.cpioMode(file), link_count, name, file.bytes) catch return error.OutOfMemory;
        }
        Self.cpioEntry(&out.writer, 0, 0, 1, cpio_trailer, "") catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    /// Writes one cpio `newc` entry: the 110-byte header, the name and the data, each padded to 4 bytes.
    ///
    /// - `writer`: The archive.
    /// - `inode`: The entry's inode.
    /// - `mode`: Its type and permission bits.
    /// - `links`: Its link count.
    /// - `name`: Its name.
    /// - `data`: Its contents.
    /// - Returns: Write errors.
    fn cpioEntry(writer: *std.Io.Writer, inode: u32, mode: u32, links: u32, name: []const u8, data: []const u8) !void {
        const name_size: u32 = @intCast(name.len + 1);
        try writer.print("{s}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}", .{
            cpio_magic, inode, mode, 0, 0, links, 0, @as(u32, @intCast(data.len)), 0, 0, 0, 0, name_size, 0,
        });
        try writer.writeAll(name);
        try writer.writeByte(0);
        const header_end = cpio_header_size + name_size;
        try writer.splatByteAll(0, std.mem.alignForward(usize, header_end, cpio_alignment) - header_end);
        try writer.writeAll(data);
        try writer.splatByteAll(0, std.mem.alignForward(usize, data.len, cpio_alignment) - data.len);
    }

    /// Returns an entry's mode with its type bits, as cpio and `FILEMODES` record it.
    ///
    /// - `file`: The entry.
    /// - Returns: `0o040000` or `0o100000` with the permission bits.
    fn cpioMode(file: mod.PayloadFile) u32 {
        const kind: u32 = if (file.is_directory) 0o040000 else 0o100000;
        return kind | file.mode;
    }

    /// Returns a requirement's comparison as rpm's sense flags.
    ///
    /// - `operator`: `>=`, `<=`, `=`, `>`, `<`, or empty for none.
    /// - Returns: The flags; 0 for none.
    fn senseOf(operator: []const u8) u32 {
        var flags: u32 = 0;
        if (std.mem.findScalar(u8, operator, '<') != null) {
            flags |= sense_less;
        }
        if (std.mem.findScalar(u8, operator, '>') != null) {
            flags |= sense_greater;
        }
        if (std.mem.findScalar(u8, operator, '=') != null) {
            flags |= sense_equal;
        }
        return flags;
    }

    /// Narrows a size to the 32 bits rpm's header stores.
    ///
    /// - `size`: The size.
    /// - Returns: The size; `error.PackageTooLarge` past 4 GiB.
    fn size32(size: u64) !u32 {
        return std.math.cast(u32, size) orelse error.PackageTooLarge;
    }

    /// Returns `count` copies of a value.
    ///
    /// - `T`: The value's type.
    /// - `allocator`: Allocator for the list.
    /// - `count`: How many.
    /// - `value`: The value.
    /// - Returns: The list; allocation errors.
    fn filled(comptime T: type, allocator: std.mem.Allocator, count: usize, value: T) ![]T {
        const list = try allocator.alloc(T, count);
        @memset(list, value);
        return list;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// A header read back for the tests: each tag's type, count and data.
const TestHeader = struct {
    const Self = @This();
    /// The index, by tag.
    entries: std.AutoHashMapUnmanaged(u32, RpmEntry) = .empty,
    /// The header's size, magic to the end of its store.
    size: usize,

    /// Reads a header, checking its region trailer.
    ///
    /// - `allocator`: Allocator for the index.
    /// - `bytes`: The bytes starting at the header.
    /// - `region_tag`: The tag its region must have.
    /// - Returns: The header; `error.InvalidHeader` when it does not read as one.
    fn read(allocator: std.mem.Allocator, bytes: []const u8, region_tag: u32) !Self {
        if (!std.mem.eql(u8, bytes[0..8], &RpmHeader.magic)) {
            return error.InvalidHeader;
        }
        const count = std.mem.readInt(u32, bytes[8..12], .big);
        const store_size = std.mem.readInt(u32, bytes[12..16], .big);
        const store = bytes[16 + count * 16 ..][0..store_size];
        var self: Self = .{ .size = 16 + count * 16 + store_size };
        var previous_end: usize = 0;
        for (0..count) |i| {
            const at = bytes[16 + i * 16 ..][0..16];
            const tag = std.mem.readInt(u32, at[0..4], .big);
            const kind = std.mem.readInt(u32, at[4..8], .big);
            const offset = std.mem.readInt(u32, at[8..12], .big);
            const entry_count = std.mem.readInt(u32, at[12..16], .big);
            if (i == 0) {
                if (tag != region_tag or kind != 7 or entry_count != 16 or offset + 16 != store_size) {
                    return error.InvalidHeader;
                }
                const trailer = store[offset..][0..16];
                if (std.mem.readInt(u32, trailer[0..4], .big) != region_tag) {
                    return error.InvalidHeader;
                }
                if (std.mem.readInt(i32, trailer[8..12], .big) != -@as(i32, @intCast(count * 16))) {
                    return error.InvalidHeader;
                }
                continue;
            }
            const rpm_type: RpmType = @fromBackingInt(@intCast(kind));
            if (offset % rpm_type.alignment() != 0 or offset < previous_end) {
                return error.InvalidHeader;
            }
            const end = switch (rpm_type) {
                .int16 => offset + entry_count * 2,
                .int32 => offset + entry_count * 4,
                .bin => offset + entry_count,
                .string, .i18nString, .stringArray => end: {
                    var at_end: usize = offset;
                    for (0..entry_count) |_| {
                        at_end = std.mem.findScalarPos(u8, store, at_end, 0).? + 1;
                    }
                    break :end @as(u32, @intCast(at_end));
                },
            };
            previous_end = end;
            try self.entries.put(allocator, tag, .{
                .tag = tag,
                .kind = rpm_type,
                .count = entry_count,
                .data = store[offset..end],
            });
        }
        return self;
    }

    /// Returns a string entry's text.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag.
    /// - Returns: The text without its terminator; `error.MissingTag`.
    fn string(self: *const Self, tag: u32) ![]const u8 {
        const entry = self.entries.get(tag) orelse return error.MissingTag;
        return entry.data[0 .. entry.data.len - 1];
    }

    /// Returns a 32-bit integer entry's value at `i`.
    ///
    /// - `self`: The header.
    /// - `tag`: The tag.
    /// - `i`: The index.
    /// - Returns: The value; `error.MissingTag`.
    fn int32(self: *const Self, tag: u32, i: usize) !u32 {
        const entry = self.entries.get(tag) orelse return error.MissingTag;
        return std.mem.readInt(u32, entry.data[i * 4 ..][0..4], .big);
    }
};

test "pack writes a lead, signature and header that read back, with digests that match" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const info = mod.PackageInfo{
        .name = "hello",
        .version = "1.2.0-rc.1",
        .release = "1",
        .summary = "Says hello",
        .description = "Says hello.",
        .maintainer = "Example <dev@example.com>",
        .license = "MIT",
        .rpm_requires = &.{ "glibc >= 2.31", "zlib" },
    };
    const payload = try mod.Payload.init(allocator, &.{
        .{ .path = "usr/bin/hello", .bytes = "ELF!", .mode = mod.PayloadFile.executable_mode },
        .{ .path = "usr/lib/hello/libfoo.so.1", .bytes = "lib" },
    });
    const rpm = try Rpm.pack(allocator, &info, "1.2.0~rc.1", "x86_64", &payload);

    try std.testing.expectEqualSlices(u8, &Rpm.lead_magic, rpm[0..4]);
    try std.testing.expectEqualStrings("hello-1.2.0~rc.1-1", std.mem.sliceTo(rpm[10..76], 0));
    try std.testing.expectEqual(Rpm.signature_type, std.mem.readInt(u16, rpm[78..80], .big));

    const signature = try TestHeader.read(allocator, rpm[Rpm.lead_size..], @backingInt(RpmSigTag.headerSignatures));
    const header_at = Rpm.lead_size + std.mem.alignForward(usize, signature.size, Rpm.signature_alignment);
    const main = try TestHeader.read(allocator, rpm[header_at..], @backingInt(RpmTag.headerImmutable));
    const header_bytes = rpm[header_at..][0..main.size];
    const compressed = rpm[header_at + main.size ..];

    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(header_bytes, &sha256, .{});
    try std.testing.expectEqualStrings(&std.fmt.bytesToHex(sha256, .lower), try signature.string(@backingInt(RpmSigTag.sha256)));
    try std.testing.expectEqual(header_bytes.len + compressed.len, try signature.int32(@backingInt(RpmSigTag.size), 0));

    try std.testing.expectEqualStrings("hello", try main.string(@backingInt(RpmTag.name)));
    try std.testing.expectEqualStrings("1.2.0~rc.1", try main.string(@backingInt(RpmTag.version)));
    try std.testing.expectEqualStrings("x86_64", try main.string(@backingInt(RpmTag.arch)));
    try std.testing.expectEqualStrings("hello-1.2.0~rc.1-1.src.rpm", try main.string(@backingInt(RpmTag.sourceRpm)));
    // The files and `usr/lib/hello`, which is named after the package; not `usr`, `usr/bin` or `usr/lib`.
    try std.testing.expectEqualStrings("hello\x00hello\x00libfoo.so.1\x00", main.entries.get(@backingInt(RpmTag.baseNames)).?.data);
    try std.testing.expectEqualStrings("/usr/bin/\x00/usr/lib/\x00/usr/lib/hello/\x00", main.entries.get(@backingInt(RpmTag.dirNames)).?.data);
    try std.testing.expectEqual(0o100755, std.mem.readInt(u16, main.entries.get(@backingInt(RpmTag.fileModes)).?.data[0..2], .big));
    try std.testing.expectEqual(0o040755, std.mem.readInt(u16, main.entries.get(@backingInt(RpmTag.fileModes)).?.data[2..4], .big));
    const requires = main.entries.get(@backingInt(RpmTag.requireName)).?;
    try std.testing.expectEqual(6, requires.count);
    try std.testing.expect(std.mem.find(u8, requires.data, "rpmlib(TildeInVersions)\x00glibc\x00zlib\x00") != null);
    try std.testing.expectEqual(Rpm.sense_greater | Rpm.sense_equal, try main.int32(@backingInt(RpmTag.requireFlags), 4));

    var payload_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(compressed, &payload_digest, .{});
    try std.testing.expectEqualStrings(&std.fmt.bytesToHex(payload_digest, .lower), (try main.string(@backingInt(RpmTag.payloadDigest))));

    var reader = std.Io.Reader.fixed(compressed);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&reader, .gzip, &window);
    const archive = try decompress.reader.allocRemaining(allocator, std.Io.Limit.limited(1 << 20));
    try std.testing.expectEqual(try signature.int32(@backingInt(RpmSigTag.payloadSize), 0), archive.len);
    try std.testing.expectEqualStrings("070701", archive[0..6]);
    try std.testing.expectEqualStrings("./usr/bin/hello", archive[Rpm.cpio_header_size..][0.."./usr/bin/hello".len]);
    try std.testing.expect(std.mem.endsWith(u8, std.mem.trimEnd(u8, archive, "\x00"), Rpm.cpio_trailer));
    try std.testing.expect(archive.len % Rpm.cpio_alignment == 0);

    try std.testing.expectEqualSlices(u8, rpm, try Rpm.pack(allocator, &info, "1.2.0~rc.1", "x86_64", &payload));
    try std.testing.expectEqualStrings("hello-1.2.0~rc.1-1.x86_64.rpm", try Rpm.fileName(allocator, "hello", "1.2.0~rc.1", "1", "x86_64"));
}

test "senseOf maps each comparison to rpm's flags" {
    try std.testing.expectEqual(0, Rpm.senseOf(""));
    try std.testing.expectEqual(Rpm.sense_less | Rpm.sense_equal, Rpm.senseOf("<="));
    try std.testing.expectEqual(Rpm.sense_greater, Rpm.senseOf(">"));
    try std.testing.expectEqual(Rpm.sense_equal, Rpm.senseOf("="));
}
