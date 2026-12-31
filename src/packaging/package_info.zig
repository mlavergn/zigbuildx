const std = @import("std");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What a package says about itself: a project's `package.zon`, every field optional.
///
/// ```zig
/// .{
///     .name = "hello",
///     .summary = "Says hello",
///     .maintainer = "Example <dev@example.com>",
///     .license = "MIT",
///     .homepage = "https://example.com",
///     .product_name = "Hello",
///     .product_bundle_identifier = "com.example.hello",
///     .product_slug = "hello", // the default here: product_bundle_identifier's last part
///     .products = .{ .{ .name = "Hello", .type = .application }, .{ .name = "hello-agent", .type = .daemon } },
///     .mdns_service = "_hello._tcp",
///     .mdns_service_migrate = .{"_oldhello._tcp"},
///     .deb_depends = .{"libc6 (>= 2.31)"},
///     .rpm_requires = .{"glibc >= 2.31"},
/// }
/// ```
///
/// An empty `name`, `version`, `summary` or `description` is filled in by
/// `withDefaults` from `build.zig.zon`, and an empty `product_slug` from
/// `product_bundle_identifier`, else `name`; the rest have defaults of their own.
pub const PackageInfo = struct {
    const Self = @This();
    /// The file read from the project root.
    pub const file_name = "package.zon";
    /// The largest `package.zon` read; one is a few hundred bytes.
    pub const max_bytes = 1 << 16;
    /// The largest completed `package.zon` the host tool reads back: escaping at most doubles
    /// a string, and the defaults and field names add a little.
    pub const max_serialized_bytes = 2 * max_bytes + 4096;
    /// `maintainer` and `license` when the file gives none.
    pub const unknown = "Unknown";
    /// The comparisons an `rpm_requires` entry may use, longest first.
    pub const rpm_operators = [_][]const u8{ ">=", "<=", "=", ">", "<" };

    /// The package name: lower-case letters, digits, `+`, `-` and `.`, starting
    /// with a letter or digit. Default: `build.zig.zon`'s `.name`, lower-cased, `_` as `-`.
    name: []const u8 = "",
    /// The version, such as `1.2.0` or `1.2.0-rc.1`. Default: `build.zig.zon`'s `.version`.
    version: []const u8 = "",
    /// The `.rpm` release: letters, digits and `.`.
    release: []const u8 = "1",
    /// One line saying what the package is. Default: the name.
    summary: []const u8 = "",
    /// Paragraphs saying more; line breaks are kept. Default: the summary.
    description: []const u8 = "",
    /// Who maintains the package, `Name <email>` (`.deb` `Maintainer`, `.rpm` `Packager`).
    maintainer: []const u8 = unknown,
    /// The license, an SPDX expression such as `MIT` (`.rpm` `License`).
    license: []const u8 = unknown,
    /// The project's web page; empty for none.
    homepage: []const u8 = "",
    /// The app's name as people see it, Xcode's `PRODUCT_NAME`, for a `build()`
    /// that names its `AppBundle` from it (`Package.readInfo`): the `.app` and
    /// its executable, the desktop entry's `Name`. `Package.add` refuses an app
    /// named otherwise. Empty for none.
    product_name: []const u8 = "",
    /// The app's bundle identifier, reverse DNS (`com.example.hello`), Xcode's
    /// `PRODUCT_BUNDLE_IDENTIFIER`, for the `AppBundle`'s `identifier` likewise.
    /// Empty for none.
    product_bundle_identifier: []const u8 = "",
    /// The product's short, path-safe name, for `Platform.module`: one directory
    /// name, under `~/.config` and `~/.cache` (`zagent` gives `~/.config/zagent`);
    /// packages may share one. Default: `product_bundle_identifier`'s last part,
    /// lower-cased (`com.example.hello` gives `hello`), else `name`.
    product_slug: []const u8 = "",
    /// Where the product keeps its files, overriding zigbuildx's layout.
    /// Supported, but not recommended: the defaults are what every product shares.
    paths: mod.PackagePaths = .{},
    /// What the project installs for one user, each with its install type,
    /// for `Install.resolve`. Empty for none.
    products: []const mod.PackageProduct = &.{},
    /// The DNS-SD service type the product advertises over mDNS (`_hello._tcp`), for a
    /// `build()` that hands it to its programs (`Package.readInfo`). Empty for none.
    mdns_service: []const u8 = "",
    /// Service types the product used before `mdns_service`, which it may go on
    /// advertising so programs built before the change still find it. Empty for none.
    mdns_service_migrate: []const []const u8 = &.{},
    /// `.deb` dependencies, each as `Depends` spells one (`libc6 (>= 2.31)`).
    deb_depends: []const []const u8 = &.{},
    /// `.rpm` requirements, each a name with an optional comparison (`glibc >= 2.31`).
    rpm_requires: []const []const u8 = &.{},

    /// Parses `package.zon`'s text; an unknown field is an error.
    ///
    /// - `allocator`: Allocator for the result; use an arena, as nothing is freed individually.
    /// - `source`: The text.
    /// - `diagnostics`: Receives the reason when it does not parse.
    /// - Returns: The fields it sets, defaults elsewhere; `error.ParseZon` with `diagnostics` filled; allocation errors.
    pub fn parse(allocator: std.mem.Allocator, source: [:0]const u8, diagnostics: *std.zon.parse.Diagnostics) !Self {
        return std.zon.parse.fromSlice(Self, .{
            .gpa = allocator,
            .arena = allocator,
            .source = source,
            .diagnostics = diagnostics,
        });
    }

    /// Fills the empty name, version, summary and description from `build.zig.zon`, and the slug from the bundle identifier or the name.
    ///
    /// - `self`: The fields `package.zon` set.
    /// - `allocator`: Allocator for a derived name.
    /// - `manifest_name`: `build.zig.zon`'s `.name`.
    /// - `manifest_version`: `build.zig.zon`'s `.version`; empty when it has none.
    /// - Returns: The completed fields; allocation errors.
    pub fn withDefaults(self: *const Self, allocator: std.mem.Allocator, manifest_name: []const u8, manifest_version: []const u8) !Self {
        var filled = self.*;
        if (filled.name.len == 0) {
            const name = try allocator.alloc(u8, manifest_name.len);
            for (manifest_name, name) |c, *slot| {
                slot.* = if (c == '_') '-' else std.ascii.toLower(c);
            }
            filled.name = name;
        }
        if (filled.version.len == 0) {
            filled.version = manifest_version;
        }
        if (filled.summary.len == 0) {
            filled.summary = filled.name;
        }
        if (filled.description.len == 0) {
            filled.description = filled.summary;
        }
        if (filled.product_slug.len == 0) {
            // The identifier's last part, unless it ends in a `.` and has none.
            const last = if (std.mem.findScalarLast(u8, filled.product_bundle_identifier, '.')) |dot| filled.product_bundle_identifier[dot + 1 ..] else filled.product_bundle_identifier;
            if (last.len == 0) {
                filled.product_slug = filled.name;
            } else {
                const slug = try allocator.alloc(u8, last.len);
                _ = std.ascii.lowerString(slug, last);
                filled.product_slug = slug;
            }
        }
        return filled;
    }

    /// Describes the first thing wrong with the fields, as the build's failure message.
    ///
    /// - `self`: The completed fields, from `withDefaults`.
    /// - `allocator`: Owns the message.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    pub fn problem(self: *const Self, allocator: std.mem.Allocator) !?[]u8 {
        if (!Self.isValidName(self.name)) {
            return try allocator.print("{s}: name \"{s}\" must be at least two lower-case letters, digits, '+', '-' or '.', starting with a letter or digit", .{ file_name, self.name });
        }
        if (!Self.isValidVersion(self.version)) {
            return try allocator.print("{s}: version \"{s}\" must start with a digit and hold only letters, digits, '.', '+' and '-'", .{ file_name, self.version });
        }
        if (self.release.len == 0 or !Self.isMadeOf(self.release, ".")) {
            return try allocator.print("{s}: release \"{s}\" must be letters, digits and '.'", .{ file_name, self.release });
        }
        const lines = [_]struct { []const u8, []const u8 }{
            .{ "summary", self.summary },
            .{ "maintainer", self.maintainer },
            .{ "license", self.license },
            .{ "homepage", self.homepage },
        };
        for (lines) |line| {
            if (Self.hasControl(line[1], "")) {
                return try allocator.print("{s}: {s} holds a line break or another control character", .{ file_name, line[0] });
            }
        }
        // A NUL would end an `.rpm` header string early; a line break is the description's own.
        if (Self.hasControl(self.description, "\n\t")) {
            return try allocator.print("{s}: description holds a control character other than a line break or tab", .{file_name});
        }
        for ([_]struct { []const u8, []const u8 }{ .{ "maintainer", self.maintainer }, .{ "license", self.license } }) |field| {
            if (std.mem.trim(u8, field[1], " \t").len == 0) {
                return try allocator.print("{s}: {s} is empty", .{ file_name, field[0] });
            }
        }
        if (self.product_name.len != 0) {
            if (try Self.productNameProblem(allocator, "product_name", self.product_name)) |message| {
                return message;
            }
        }
        if (self.product_bundle_identifier.len != 0 and !zigbuildx.platform.App.isValidIdentifier(self.product_bundle_identifier)) {
            return try allocator.print("{s}: product_bundle_identifier \"{s}\" must be reverse DNS of letters, digits, '.' and '-' (com.example.app)", .{ file_name, self.product_bundle_identifier });
        }
        // Empty only before `withDefaults`, which `Package.loadInfo` always applies; after the
        // identifier, so a slug taken from a bad one is reported as the identifier.
        if (self.product_slug.len != 0) {
            if (try Self.productNameProblem(allocator, "product_slug", self.product_slug)) |message| {
                return message;
            }
        }
        if (try self.paths.problem(allocator, file_name)) |message| {
            return message;
        }
        for (self.products, 0..) |entry, index| {
            if (try Self.productNameProblem(allocator, "products entry", entry.name)) |message| {
                return message;
            }
            for (self.products[index + 1 ..]) |other| {
                // macOS and Windows ignore case, so `Acme` and `acme` would be one file there.
                if (std.ascii.eqlIgnoreCase(entry.name, other.name)) {
                    return try allocator.print("{s}: products names \"{s}\" twice, ignoring case as macOS and Windows do", .{ file_name, entry.name });
                }
            }
        }
        if (self.mdns_service.len != 0 and !Self.isServiceType(self.mdns_service)) {
            return try Self.serviceTypeProblem(allocator, "mdns_service", self.mdns_service);
        }
        for (self.mdns_service_migrate, 0..) |service, index| {
            if (!Self.isServiceType(service)) {
                return try Self.serviceTypeProblem(allocator, "mdns_service_migrate entry", service);
            }
            // Names in DNS ignore case, so a program would advertise itself twice.
            var twice = std.ascii.eqlIgnoreCase(service, self.mdns_service);
            for (self.mdns_service_migrate[index + 1 ..]) |other| {
                twice = twice or std.ascii.eqlIgnoreCase(service, other);
            }
            if (twice) {
                return try allocator.print("{s}: mdns_service_migrate entry \"{s}\" is named twice, or is mdns_service, ignoring case as DNS does", .{ file_name, service });
            }
        }
        for (self.deb_depends) |depend| {
            if (std.mem.trim(u8, depend, " \t").len == 0 or std.mem.findScalar(u8, depend, ',') != null or Self.hasControl(depend, "")) {
                return try allocator.print("{s}: deb_depends entry \"{s}\" must be one non-empty dependency, with no ',' or control character", .{ file_name, depend });
            }
        }
        for (self.rpm_requires) |require| {
            if (Self.hasControl(require, "")) {
                return try allocator.print("{s}: rpm_requires entry \"{s}\" holds a control character", .{ file_name, require });
            }
            _ = Self.splitRequire(require) orelse {
                return try allocator.print("{s}: rpm_requires entry \"{s}\" must be a name, optionally with {s}, {s}, {s}, {s} or {s} and a version", .{ file_name, require, rpm_operators[0], rpm_operators[1], rpm_operators[2], rpm_operators[3], rpm_operators[4] });
            };
        }
        return null;
    }

    /// Finds a product by name.
    ///
    /// - `self`: The fields.
    /// - `name`: The product's name.
    /// - Returns: The product, or null when `products` lists none by that name.
    pub fn product(self: *const Self, name: []const u8) ?mod.PackageProduct {
        for (self.products) |entry| {
            if (std.mem.eql(u8, entry.name, name)) {
                return entry;
            }
        }
        return null;
    }

    /// Returns the name of the folder login programs and daemons install in: `product_name`, else the package's name.
    ///
    /// - `self`: The completed fields, from `withDefaults`.
    /// - Returns: The folder's name.
    pub fn productFolder(self: *const Self) []const u8 {
        return if (self.product_name.len != 0) self.product_name else self.name;
    }

    /// Spells a version as both `.deb` and `.rpm` sort it: each `-` as `~` (`1.2.0-rc.1` as `1.2.0~rc.1`).
    ///
    /// - `allocator`: Allocator for the result.
    /// - `version`: The version.
    /// - Returns: The spelling, or null when it does not start with a digit or holds anything but letters, digits, `.`, `+` and `-`; allocation errors.
    pub fn packageVersion(allocator: std.mem.Allocator, version: []const u8) !?[]u8 {
        if (!Self.isValidVersion(version)) {
            return null;
        }
        // dpkg and rpm sort `~` before anything, so a pre-release comes before its release, as
        // semantic versioning has it; a `+build` suffix is kept.
        const spelled = try allocator.dupe(u8, version);
        std.mem.replaceScalar(u8, spelled, '-', '~');
        return spelled;
    }

    /// Splits an `rpm_requires` entry into its name, comparison and version.
    ///
    /// - `require`: The entry (`glibc >= 2.31`, or `glibc`).
    /// - Returns: The three parts, the last two empty for a bare name; null when the name is empty or holds a space, or a comparison has no single-word version.
    pub fn splitRequire(require: []const u8) ?[3][]const u8 {
        const text = std.mem.trim(u8, require, " \t");
        const name_end = std.mem.findAny(u8, text, " \t<>=") orelse text.len;
        const name = text[0..name_end];
        if (name.len == 0 or std.mem.findAny(u8, text, "\r\n") != null) {
            return null;
        }
        const rest = std.mem.trimStart(u8, text[name_end..], " \t");
        if (rest.len == 0) {
            return .{ name, "", "" };
        }
        for (rpm_operators) |operator| {
            if (!std.mem.startsWith(u8, rest, operator)) {
                continue;
            }
            const version = std.mem.trim(u8, rest[operator.len..], " \t");
            if (version.len == 0 or std.mem.findAny(u8, version, " \t<>=") != null) {
                return null;
            }
            return .{ name, operator, version };
        }
        return null;
    }

    /// Reports whether `version` is one `packageVersion` can spell.
    ///
    /// - `version`: The version.
    /// - Returns: `true` when it starts with a digit and holds only letters, digits, `.`, `+` and `-`.
    fn isValidVersion(version: []const u8) bool {
        return version.len != 0 and std.ascii.isDigit(version[0]) and Self.isMadeOf(version, ".+-");
    }

    /// Describes what is wrong with a name used as one path segment: `product_name`, `product_slug` or a `products` entry.
    ///
    /// - `allocator`: Owns the message.
    /// - `label`: What the message calls it (`product_name`, `product_slug`, `products entry`).
    /// - `name`: The name.
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    fn productNameProblem(allocator: std.mem.Allocator, label: []const u8, name: []const u8) !?[]u8 {
        // A `:` names an NTFS stream on Windows; a control character (a NUL) cuts a path short.
        if (zigbuildx.platform.App.isValidName(name) and std.mem.findScalar(u8, name, ':') == null and !Self.hasControl(name, "")) {
            return null;
        }
        return try allocator.print("{s}: {s} \"{s}\" must not be . or .., with no / \\ \" ` $ % : or control character", .{ file_name, label, name });
    }

    /// Describes a service type `isServiceType` refuses.
    ///
    /// - `allocator`: Owns the message.
    /// - `label`: What the message calls it (`mdns_service`, `mdns_service_migrate entry`).
    /// - `service`: The service type.
    /// - Returns: The message; allocation errors.
    fn serviceTypeProblem(allocator: std.mem.Allocator, label: []const u8, service: []const u8) ![]u8 {
        return try allocator.print("{s}: {s} \"{s}\" must be _name._tcp or _name._udp, the name 1 to 15 letters, digits and single '-' between them, with a letter (_hello._tcp)", .{ file_name, label, service });
    }

    /// Reports whether `service` is a DNS-SD service type (RFC 6763, 7), its name as RFC 6335, 5.1 has it.
    ///
    /// - `service`: The service type.
    /// - Returns: `true` for `_name._tcp` or `_name._udp`, the name 1 to 15 letters, digits and `-`, with a letter, and no `-` at either end or beside another.
    fn isServiceType(service: []const u8) bool {
        const protocol_len = "._tcp".len;
        if (service.len <= protocol_len + 1 or service[0] != '_') {
            return false;
        }
        const protocol = service[service.len - protocol_len ..];
        if (!std.mem.eql(u8, protocol, "._tcp") and !std.mem.eql(u8, protocol, "._udp")) {
            return false;
        }
        const name = service[1 .. service.len - protocol_len];
        if (name.len > 15 or !Self.isMadeOf(name, "-")) {
            return false;
        }
        if (name[0] == '-' or name[name.len - 1] == '-' or std.mem.find(u8, name, "--") != null) {
            return false;
        }
        for (name) |c| {
            if (std.ascii.isAlphabetic(c)) {
                return true;
            }
        }
        return false;
    }

    /// Reports whether `text` holds a control character other than those in `allowed`.
    ///
    /// - `text`: The text.
    /// - `allowed`: The control characters it may hold.
    /// - Returns: `true` when another appears.
    fn hasControl(text: []const u8, allowed: []const u8) bool {
        for (text) |c| {
            if (std.ascii.isControl(c) and std.mem.findScalar(u8, allowed, c) == null) {
                return true;
            }
        }
        return false;
    }

    /// Reports whether `name` is a package name both `.deb` and `.rpm` take.
    ///
    /// - `name`: The name.
    /// - Returns: `true` for two or more lower-case letters, digits, `+`, `-` and `.`, starting with a letter or digit.
    fn isValidName(name: []const u8) bool {
        if (name.len < 2 or !std.ascii.isAlphanumeric(name[0])) {
            return false;
        }
        for (name) |c| {
            if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '+' or c == '-' or c == '.')) {
                return false;
            }
        }
        return true;
    }

    /// Reports whether `text` holds only letters, digits and the characters of `extra`.
    ///
    /// - `text`: The text.
    /// - `extra`: The other characters allowed.
    /// - Returns: `true` when nothing else appears.
    fn isMadeOf(text: []const u8, extra: []const u8) bool {
        for (text) |c| {
            if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, extra, c) == null) {
                return false;
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "parse reads the fields given and refuses an unknown one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // SAFETY: parse fills it before returning error.ParseZon, the only path that reads it.
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const info = try PackageInfo.parse(allocator, ".{ .summary = \"Says hello\", .product_name = \"Hello\", .product_bundle_identifier = \"com.example.hello\", .product_slug = \"shared\", .paths = .{ .cache = \"~/.cache/{name}\" }, .deb_depends = .{\"libc6\"} }", &diagnostics);
    try std.testing.expectEqualStrings("Says hello", info.summary);
    try std.testing.expectEqualStrings("shared", info.product_slug);
    try std.testing.expectEqualStrings("~/.cache/{name}", info.paths.cache);
    try std.testing.expectEqualStrings("", info.paths.config);
    try std.testing.expectEqualStrings("Hello", info.product_name);
    try std.testing.expectEqualStrings("com.example.hello", info.product_bundle_identifier);
    try std.testing.expectEqualStrings("libc6", info.deb_depends[0]);
    try std.testing.expectEqualStrings(PackageInfo.unknown, info.license);
    try std.testing.expectEqualStrings("1", info.release);
    try std.testing.expectError(error.ParseZon, PackageInfo.parse(allocator, ".{ .nmae = \"x\" }", &diagnostics));
    const message = try allocator.print("{f}", .{diagnostics.fmt(PackageInfo.file_name)});
    try std.testing.expect(std.mem.find(u8, message, "nmae") != null);
    const products = try PackageInfo.parse(allocator, ".{ .products = .{ .{ .name = \"Hello\", .type = .application }, .{ .name = \"hello-agent\", .type = .daemon } } }", &diagnostics);
    try std.testing.expectEqual(zigbuildx.install.InstallType.daemon, products.product("hello-agent").?.type);
    try std.testing.expectEqual(null, products.product("hello"));
    try std.testing.expectError(error.ParseZon, PackageInfo.parse(allocator, ".{ .products = .{ .{ .name = \"x\", .type = .service } } }", &diagnostics));
}

test "withDefaults fills the empty fields from build.zig.zon" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const empty: PackageInfo = .{};
    const filled = try empty.withDefaults(allocator, "My_Tool", "1.2.0");
    try std.testing.expectEqualStrings("my-tool", filled.name);
    try std.testing.expectEqualStrings("1.2.0", filled.version);
    try std.testing.expectEqualStrings("my-tool", filled.summary);
    try std.testing.expectEqualStrings("my-tool", filled.description);
    try std.testing.expectEqualStrings("my-tool", filled.product_slug);
    const given: PackageInfo = .{
        .name = "hello",
        .version = "2.0.0",
        .summary = "Hi",
        .product_slug = "shared",
    };
    const kept = try given.withDefaults(allocator, "other", "1.0.0");
    try std.testing.expectEqualStrings("hello", kept.name);
    try std.testing.expectEqualStrings("shared", kept.product_slug);
    // Else the bundle identifier's last part, lower-cased; one ending in `.` gives the name.
    const identified: PackageInfo = .{ .product_bundle_identifier = "com.example.MyApp" };
    try std.testing.expectEqualStrings("myapp", (try identified.withDefaults(allocator, "hello", "1.0.0")).product_slug);
    const dotted: PackageInfo = .{ .product_bundle_identifier = "com.example." };
    try std.testing.expectEqualStrings("hello", (try dotted.withDefaults(allocator, "hello", "1.0.0")).product_slug);
    try std.testing.expectEqualStrings("2.0.0", kept.version);
    try std.testing.expectEqualStrings("Hi", kept.description);
    try std.testing.expectEqual(null, try kept.problem(allocator));
}

test "packageVersion spells a pre-release with ~ and refuses anything else odd" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try std.testing.expectEqualStrings("1.2.0", (try PackageInfo.packageVersion(allocator, "1.2.0")).?);
    try std.testing.expectEqualStrings("1.2.0~rc.1", (try PackageInfo.packageVersion(allocator, "1.2.0-rc.1")).?);
    try std.testing.expectEqualStrings("1.2.0~rc.1+b7", (try PackageInfo.packageVersion(allocator, "1.2.0-rc.1+b7")).?);
    for ([_][]const u8{ "", "v1.2.0", "1.2 0", "1.2_0", "1:2.0" }) |version| {
        try std.testing.expectEqual(null, try PackageInfo.packageVersion(allocator, version));
    }
}

test "splitRequire reads a name and an optional comparison" {
    const cases = [_]struct { []const u8, [3][]const u8 }{
        .{ "glibc", .{ "glibc", "", "" } },
        .{ " glibc >= 2.31 ", .{ "glibc", ">=", "2.31" } },
        .{ "libfoo.so.1()(64bit)", .{ "libfoo.so.1()(64bit)", "", "" } },
        .{ "bar<2", .{ "bar", "<", "2" } },
        .{ "baz = 1.0-3", .{ "baz", "=", "1.0-3" } },
    };
    for (cases) |case| {
        const parts = PackageInfo.splitRequire(case[0]).?;
        for (case[1], parts) |want, got| {
            try std.testing.expectEqualStrings(want, got);
        }
    }
    for ([_][]const u8{ "", ">= 2", "glibc >=", "glibc 2.31", "glibc >= 2 3", "glibc ~> 2" }) |require| {
        try std.testing.expectEqual(null, PackageInfo.splitRequire(require));
    }
}

test "problem names the first bad field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const good = PackageInfo{
        .name = "hello",
        .version = "1.0.0",
        .summary = "Hi",
        .description = "Hi.\n\n\tIndented.",
    };
    try std.testing.expectEqual(null, try good.problem(allocator));
    const cases = [_]struct { PackageInfo, []const u8 }{
        .{ .{ .name = "Hello", .version = "1.0.0" }, "name \"Hello\"" },
        .{ .{ .name = "h", .version = "1.0.0" }, "name \"h\"" },
        .{ .{ .name = "hello", .version = "" }, "version \"\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .release = "1-2" }, "release \"1-2\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .summary = "a\nb" }, "summary holds a line break" },
        .{ .{ .name = "hello", .version = "1.0.0", .maintainer = "a\x00b" }, "maintainer holds a line break or another control character" },
        .{ .{ .name = "hello", .version = "1.0.0", .description = "a\x00b" }, "description holds a control character" },
        .{ .{ .name = "hello", .version = "1.0.0", .rpm_requires = &.{"glibc\x00"} }, "rpm_requires entry" },
        .{ .{ .name = "hello", .version = "1.0.0", .license = " " }, "license is empty" },
        .{ .{ .name = "hello", .version = "1.0.0", .deb_depends = &.{"a, b"} }, "deb_depends entry \"a, b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .rpm_requires = &.{"glibc 2"} }, "rpm_requires entry \"glibc 2\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_name = "a/b" }, "product_name \"a/b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_bundle_identifier = "com example" }, "product_bundle_identifier \"com example\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .products = &.{.{ .name = "a/b", .type = .binary }} }, "products entry \"a/b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .products = &.{ .{ .name = "hi", .type = .binary }, .{ .name = "hi", .type = .daemon } } }, "products names \"hi\" twice" },
        .{ .{ .name = "hello", .version = "1.0.0", .products = &.{ .{ .name = "hi", .type = .binary }, .{ .name = "Hi", .type = .daemon } } }, "products names \"hi\" twice" },
        .{ .{ .name = "hello", .version = "1.0.0", .products = &.{.{ .name = "a:b", .type = .binary }} }, "products entry \"a:b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .products = &.{.{ .name = "a\tb", .type = .binary }} }, "products entry \"a\tb\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_name = "a\x00b" }, "product_name \"a\x00b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_slug = "a/b" }, "product_slug \"a/b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_slug = ".." }, "product_slug \"..\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .product_slug = "a:b" }, "product_slug \"a:b\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .paths = .{ .config = "/etc/hello" } }, "paths.config \"/etc/hello\"" },
        .{ .{ .name = "hello", .version = "1.0.0", .mdns_service = "hello" }, "mdns_service \"hello\"" },
        .{ .{
            .name = "hello",
            .version = "1.0.0",
            .mdns_service = "_hello._tcp",
            .mdns_service_migrate = &.{ "_old._udp", "" },
        }, "mdns_service_migrate entry \"\"" },
        .{ .{
            .name = "hello",
            .version = "1.0.0",
            .mdns_service = "_hello._tcp",
            .mdns_service_migrate = &.{"_Hello._tcp"},
        }, "mdns_service_migrate entry \"_Hello._tcp\" is named twice" },
        .{ .{ .name = "hello", .version = "1.0.0", .mdns_service_migrate = &.{ "_a._tcp", "_b._tcp", "_a._tcp" } }, "mdns_service_migrate entry \"_a._tcp\" is named twice" },
    };
    for (cases) |case| {
        const message = (try case[0].problem(allocator)).?;
        if (std.mem.find(u8, message, case[1]) == null) {
            std.debug.print("expected \"{s}\" in \"{s}\"\n", .{ case[1], message });
            return error.TestUnexpectedResult;
        }
    }
}

test "isServiceType takes a DNS-SD service type and nothing else" {
    for ([_][]const u8{ "_hello._tcp", "_hello._udp", "_a._tcp", "_my-app2._tcp", "_abcdefghijklmno._tcp" }) |service| {
        try std.testing.expect(PackageInfo.isServiceType(service));
    }
    for ([_][]const u8{ "", "hello", "_hello", "_._tcp", "._tcp", "hello._tcp", "_hello._sctp", "_hello._tcp.", "_hello._tcp.local", "_a.b._tcp", "_a_b._tcp", "_-a._tcp", "_a-._tcp", "_a--b._tcp", "_123._tcp", "_abcdefghijklmnop._tcp", "_a\x00._tcp" }) |service| {
        try std.testing.expect(!PackageInfo.isServiceType(service));
    }
}

test "a completed package.zon reads back from the form the host tool is handed, within its limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // A description of quotes and line breaks at the file's limit: each one is written escaped, twice its size.
    const description = try allocator.alloc(u8, PackageInfo.max_bytes);
    for (description, 0..) |*c, i| {
        c.* = if (i % 2 == 0) '"' else '\n';
    }
    const info = PackageInfo{
        .name = "hello",
        .version = "1.2.0-rc.1",
        .summary = "Says \"hi\"",
        .description = description,
        .mdns_service = "_hello._tcp",
        .mdns_service_migrate = &.{"_old._tcp"},
        .deb_depends = &.{ "a", "b (>= 1)" },
    };
    var text = std.Io.Writer.Allocating.init(allocator);
    try std.zon.stringify.serialize(info, .{ .whitespace = false }, &text.writer);
    try std.testing.expect(text.written().len <= PackageInfo.max_serialized_bytes);
    // SAFETY: parse fills it before returning error.ParseZon, the only path that reads it.
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const back = try PackageInfo.parse(allocator, try allocator.dupeSentinel(u8, text.written(), 0), &diagnostics);
    try std.testing.expectEqualStrings(info.summary, back.summary);
    try std.testing.expectEqualStrings(info.description, back.description);
    try std.testing.expectEqualStrings("b (>= 1)", back.deb_depends[1]);
    try std.testing.expectEqualStrings("_hello._tcp", back.mdns_service);
    try std.testing.expectEqualStrings("_old._tcp", back.mdns_service_migrate[0]);
}
