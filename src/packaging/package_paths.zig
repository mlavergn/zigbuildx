const std = @import("std");

/// Where a product keeps its files for one user, as `package.zon`'s `.paths`
/// overrides zigbuildx's layout: each a template under the home, empty for the default.
///
/// ```zig
/// .paths = .{ .config = "~/.config/{product_slug}" },
/// ```
///
/// Supported, but not recommended: the defaults are the layout every product
/// shares. A template starts with `~`, is spelled with `/` on every OS (`\` on
/// Windows, where it is filled in), and may hold `{product_slug}` and `{name}`
/// (the package name).
pub const PackagePaths = struct {
    const Self = @This();
    /// The token for `package.zon`'s `product_slug`.
    pub const slug_token = "{product_slug}";
    /// The token for the package name.
    pub const name_token = "{name}";
    /// `config` when `package.zon` gives none.
    pub const default_config = "~/.config/" ++ slug_token;
    /// `cache` when `package.zon` gives none.
    pub const default_cache = "~/.cache/" ++ slug_token;

    /// Where commands on `PATH` go, and every `.binary` product and Linux's
    /// `.application` (whose `../share` holds its desktop entry, so it ends in
    /// `/bin` there). Default: zigbuildx's `InstallLayout`.
    bin: []const u8 = "",
    /// The product's settings and data. Default: `default_config`.
    config: []const u8 = "",
    /// What the product can make again. Default: `default_cache`.
    cache: []const u8 = "",

    /// Describes the first override that is not a template under the home.
    ///
    /// - `self`: The overrides.
    /// - `allocator`: Owns the message.
    /// - `file_name`: What the message calls the file (`package.zon`).
    /// - Returns: The message, or null when nothing is wrong; allocation errors.
    pub fn problem(self: *const Self, allocator: std.mem.Allocator, file_name: []const u8) !?[]u8 {
        for ([_]struct { []const u8, []const u8 }{ .{ "bin", self.bin }, .{ "config", self.config }, .{ "cache", self.cache } }) |field| {
            if (field[1].len == 0 or Self.isTemplate(field[1])) {
                continue;
            }
            return try allocator.print("{s}: paths.{s} \"{s}\" must start with ~/, use / with no empty, . or .. part, hold no \\ : or control character, and name only {s} and {s}", .{ file_name, field[0], field[1], slug_token, name_token });
        }
        return null;
    }

    /// Fills a template's tokens and spells it for an OS.
    ///
    /// - `allocator`: Owns the path.
    /// - `template`: The template, checked by `problem`.
    /// - `slug`: `package.zon`'s `product_slug`, checked by `PackageInfo.problem`.
    /// - `name`: The package name, checked likewise.
    /// - `windows`: Whether to spell it with `\`.
    /// - Returns: The path, `~` still to fill in where the program runs; allocation errors.
    pub fn fill(allocator: std.mem.Allocator, template: []const u8, slug: []const u8, name: []const u8, windows: bool) ![]u8 {
        var text: std.ArrayList(u8) = .empty;
        errdefer text.deinit(allocator);
        var rest = template;
        // One pass over the template, so a value that holds a token is written as it is.
        while (rest.len != 0) {
            if (Self.tokenAt(rest)) |token| {
                const value = if (std.mem.eql(u8, token, slug_token)) slug else name;
                try text.appendSlice(allocator, value);
                rest = rest[token.len..];
            } else {
                const byte = if (windows and rest[0] == '/') '\\' else rest[0];
                try text.append(allocator, byte);
                rest = rest[1..];
            }
        }
        return try text.toOwnedSlice(allocator);
    }

    /// Finds the token a template continues with.
    ///
    /// - `rest`: The rest of the template.
    /// - Returns: `slug_token` or `name_token` when `rest` starts with it, else null.
    fn tokenAt(rest: []const u8) ?[]const u8 {
        for ([_][]const u8{ slug_token, name_token }) |token| {
            if (std.mem.startsWith(u8, rest, token)) {
                return token;
            }
        }
        return null;
    }

    /// Reports whether `template` is one `fill` takes.
    ///
    /// - `template`: The override.
    /// - Returns: `true` for `~` or `~/` followed by `/`-separated parts, none empty, `.` or `..`, with no `\`, `:` or control character, and braces only in the two tokens.
    fn isTemplate(template: []const u8) bool {
        if (std.mem.eql(u8, template, "~")) {
            return true;
        }
        if (!std.mem.startsWith(u8, template, "~/")) {
            return false;
        }
        var parts = std.mem.splitScalar(u8, template[2..], '/');
        while (parts.next()) |part| {
            if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) {
                return false;
            }
            var rest = part;
            while (rest.len != 0) {
                if (Self.tokenAt(rest)) |token| {
                    rest = rest[token.len..];
                } else {
                    const c = rest[0];
                    // A `:` names an NTFS stream on Windows; a control character (a NUL) cuts a path short.
                    if (c == '\\' or c == ':' or c == '{' or c == '}' or std.ascii.isControl(c)) {
                        return false;
                    }
                    rest = rest[1..];
                }
            }
        }
        return true;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "fill writes the tokens and spells the path for the OS" {
    const allocator = std.testing.allocator;
    const cases = [_]struct { []const u8, bool, []const u8 }{
        .{ "~/.config/{product_slug}", false, "~/.config/acme" },
        .{ "~/.config/{product_slug}", true, "~\\.config\\acme" },
        .{ "~/apps/{name}/{product_slug}", false, "~/apps/acme-cli/acme" },
        .{ "~", true, "~" },
    };
    for (cases) |case| {
        const path = try PackagePaths.fill(allocator, case[0], "acme", "acme-cli", case[1]);
        defer allocator.free(path);
        try std.testing.expectEqualStrings(case[2], path);
    }
    // A value holding a token is written as it is.
    const literal = try PackagePaths.fill(allocator, "~/{name}", "x", "{product_slug}", false);
    defer allocator.free(literal);
    try std.testing.expectEqualStrings("~/{product_slug}", literal);
}

test "problem refuses an override that leaves the home or names an unknown token" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const good = PackagePaths{ .bin = "~/bin", .config = "~/.config/{product_slug}", .cache = "~/.cache/{name}-{product_slug}" };
    try std.testing.expectEqual(null, try good.problem(allocator, "package.zon"));
    try std.testing.expectEqual(null, try (PackagePaths{}).problem(allocator, "package.zon"));
    for ([_][]const u8{ "/opt/acme", "~acme", "~/a/../b", "~/a//b", "~/a/", "~/./a", "~/a\\b", "C:/a", "~/a:b", "~/{slug}", "~/a\x00b" }) |template| {
        const message = (try (PackagePaths{ .config = template }).problem(allocator, "package.zon")).?;
        try std.testing.expect(std.mem.find(u8, message, "paths.config") != null);
    }
    try std.testing.expect(std.mem.find(u8, (try (PackagePaths{ .bin = "bin" }).problem(allocator, "package.zon")).?, "paths.bin") != null);
}
