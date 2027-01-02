const std = @import("std");
const zigbuildx = @import("../module.zig");

/// A variable an entitlements file may name, as Xcode's do.
pub const EntitlementsVariable = enum {
    const Self = @This();
    /// `$(AppIdentifierPrefix)`: the team ID and a dot, `ABCDE12345.`.
    appIdentifierPrefix,
    /// `$(CFBundleIdentifier)`: the app's bundle identifier.
    bundleIdentifier,
    /// `$(TeamIdentifier)`: the team ID.
    teamIdentifier,

    /// Returns the variable of a name.
    ///
    /// - `name`: What stands between `$(` and `)`.
    /// - Returns: The variable, or null for a name there is none for.
    pub fn fromName(name: []const u8) ?Self {
        return std.StaticStringMap(Self).initComptime(.{
            .{ "AppIdentifierPrefix", .appIdentifierPrefix },
            .{ "CFBundleIdentifier", .bundleIdentifier },
            .{ "TeamIdentifier", .teamIdentifier },
        }).get(name);
    }

    /// Reports whether the variable's value comes from the team that signs.
    ///
    /// - `self`: The variable.
    /// - Returns: `true` when it does.
    pub fn needsTeam(self: *const Self) bool {
        return self.* != .bundleIdentifier;
    }
};

/// An entitlements file whose `$(…)` variables stand for the team and the
/// app, so the file names neither.
pub const EntitlementsTemplate = struct {
    const Self = @This();
    /// What a variable starts with.
    const opening = "$(";

    /// The file's text; borrowed.
    text: []const u8,

    /// Makes a template of a file's text.
    ///
    /// - `text`: The text; it outlives the template.
    /// - Returns: The template.
    pub fn init(text: []const u8) Self {
        return Self{ .text = text };
    }

    /// Reports whether the text names any variable, known or not.
    ///
    /// - `self`: The template.
    /// - Returns: `true` when it does.
    pub fn hasVariables(self: *const Self) bool {
        return std.mem.find(u8, self.text, Self.opening) != null;
    }

    /// Returns why the text cannot be expanded.
    ///
    /// - `self`: The template.
    /// - `allocator`: Owns the result.
    /// - `has_team`: Whether the team that signs is, or will be, known.
    /// - Returns: The reason, to follow the file's name, or null for none; allocation errors.
    pub fn problem(self: *const Self, allocator: std.mem.Allocator, has_team: bool) !?[]u8 {
        var rest = self.text;
        while (std.mem.find(u8, rest, Self.opening)) |start| {
            const after = rest[start + Self.opening.len ..];
            const end = std.mem.findAny(u8, after, ")<\n") orelse after.len;
            const name = after[0..end];
            if (end == after.len or after[end] != ')') {
                return try allocator.print("name a variable with no closing parenthesis, $({s}", .{name});
            }
            const variable = EntitlementsVariable.fromName(name) orelse return try allocator.print("name $({s}), which is none of $(AppIdentifierPrefix), $(CFBundleIdentifier) and $(TeamIdentifier)", .{name});
            if (variable.needsTeam() and !has_team) {
                return try allocator.print("name $({s}), and only a store or a provisioning profile says which team signs", .{name});
            }
            rest = after[end + 1 ..];
        }
        return null;
    }

    /// Returns the text with each variable's value in its place, escaped for XML.
    ///
    /// - `self`: The template, in which `problem` found none.
    /// - `allocator`: Owns the result.
    /// - `team`: The team ID; empty when no variable needs it.
    /// - `identifier`: The app's bundle identifier.
    /// - Returns: The text; allocation errors.
    pub fn expanded(self: *const Self, allocator: std.mem.Allocator, team: []const u8, identifier: []const u8) ![]u8 {
        const team_escaped = try zigbuildx.platform.App.xmlEscaped(allocator, team);
        defer allocator.free(team_escaped);
        const identifier_escaped = try zigbuildx.platform.App.xmlEscaped(allocator, identifier);
        defer allocator.free(identifier_escaped);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        var rest = self.text;
        while (std.mem.find(u8, rest, Self.opening)) |start| {
            const after = rest[start + Self.opening.len ..];
            const end = std.mem.findScalar(u8, after, ')').?;
            try out.appendSlice(allocator, rest[0..start]);
            switch (EntitlementsVariable.fromName(after[0..end]).?) {
                .appIdentifierPrefix => {
                    try out.appendSlice(allocator, team_escaped);
                    try out.append(allocator, '.');
                },
                .bundleIdentifier => try out.appendSlice(allocator, identifier_escaped),
                .teamIdentifier => try out.appendSlice(allocator, team_escaped),
            }
            rest = after[end + 1 ..];
        }
        try out.appendSlice(allocator, rest);
        return out.toOwnedSlice(allocator);
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test "expanded puts the team and the app in place of every variable" {
    const allocator = std.testing.allocator;
    const template = EntitlementsTemplate.init("<string>$(AppIdentifierPrefix)$(CFBundleIdentifier)</string><string>$(TeamIdentifier)</string><string>group.$(CFBundleIdentifier)</string>");
    try std.testing.expect(template.hasVariables());
    try std.testing.expectEqual(null, try template.problem(allocator, true));
    const text = try template.expanded(allocator, "ABCDE12345", "com.example.hello");
    defer allocator.free(text);
    try std.testing.expectEqualStrings("<string>ABCDE12345.com.example.hello</string><string>ABCDE12345</string><string>group.com.example.hello</string>", text);
}

test "expanded leaves a text with no variable as it is, and escapes a value" {
    const allocator = std.testing.allocator;
    const plain = EntitlementsTemplate.init("<string>costs $5 (five)</string>");
    try std.testing.expect(!plain.hasVariables());
    try std.testing.expectEqual(null, try plain.problem(allocator, false));
    const same = try plain.expanded(allocator, "", "com.example.hello");
    defer allocator.free(same);
    try std.testing.expectEqualStrings(plain.text, same);
    const escaped = try EntitlementsTemplate.init("<string>$(CFBundleIdentifier)</string>").expanded(allocator, "", "a<b");
    defer allocator.free(escaped);
    try std.testing.expectEqualStrings("<string>a&lt;b</string>", escaped);
}

test "problem names a variable that is unknown, unclosed, or of a team no one named" {
    const allocator = std.testing.allocator;
    const cases = [_]struct { []const u8, bool, []const u8 }{
        .{ "<string>$(CFBundleIdentifier)$(PRODUCT_NAME)</string>", true, "$(PRODUCT_NAME), which is none of" },
        .{ "<string>$()</string>", true, "$(), which is none of" },
        .{ "<string>$(TeamIdentifier</string><string>)</string>", true, "no closing parenthesis, $(TeamIdentifier" },
        .{ "$(", true, "no closing parenthesis" },
        .{ "<string>$(TeamIdentifier)</string>", false, "$(TeamIdentifier), and only a store" },
        .{ "<string>$(AppIdentifierPrefix)x</string>", false, "$(AppIdentifierPrefix), and only a store" },
    };
    for (cases) |case| {
        const reason = (try EntitlementsTemplate.init(case[0]).problem(allocator, case[1])).?;
        defer allocator.free(reason);
        try std.testing.expect(std.mem.find(u8, reason, case[2]) != null);
    }
    // The app is known however it is signed.
    try std.testing.expectEqual(null, try EntitlementsTemplate.init("$(CFBundleIdentifier)").problem(allocator, false));
}
