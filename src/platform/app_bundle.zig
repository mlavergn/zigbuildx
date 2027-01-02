const std = @import("std");
const mod = @import("module.zig");

/// What a Linux desktop entry's launcher may hand the app on its command line:
/// the `Exec` field code (`%f`, `%F`, `%u`, `%U`).
pub const AppOpens = enum {
    const Self = @This();
    /// Nothing: the app opens no files (no field code).
    nothing,
    /// One local file or folder (`%f`).
    file,
    /// Any number of local files or folders (`%F`).
    files,
    /// One file or URL (`%u`).
    url,
    /// Any number of files or URLs (`%U`).
    urls,

    /// Returns the `Exec` field code, with the space before it.
    ///
    /// - `self`: What the app opens.
    /// - Returns: ` %f`, ` %F`, ` %u` or ` %U`, or empty for `nothing`.
    pub fn execSuffix(self: *const Self) []const u8 {
        return switch (self.*) {
            .nothing => "",
            .file => " %f",
            .files => " %F",
            .url => " %u",
            .urls => " %U",
        };
    }
};

/// What `App.addBundle` assembles and `App.addInstall` installs.
pub const AppBundle = struct {
    const Self = @This();
    /// The app's name, as people see it: `Hello` builds `Hello.app/Contents/MacOS/Hello`,
    /// and the desktop entry's `Name`; the Linux files' name comes from it too, unless `linux_name` is set.
    name: []const u8,
    /// The bundle identifier, reverse DNS (`com.example.hello`): `CFBundleIdentifier`.
    identifier: []const u8,
    /// The version, such as `build.zig.zon`'s: `CFBundleShortVersionString` and
    /// `CFBundleVersion`, without a pre-release or build suffix (`1.2.0-rc1` gives `1.2.0`).
    version: []const u8,
    /// The executable; its target picks the layout.
    exe: *std.Build.Step.Compile,
    /// The macOS icon, installed as `Contents/Resources/<name>.icns`; null for none.
    icns: ?std.Build.LazyPath = null,
    /// The Linux icon, a 256×256 PNG under `share/icons/hicolor`; null for none.
    png: ?std.Build.LazyPath = null,
    /// Dynamic libraries for `Contents/Frameworks`; any adds the
    /// `@executable_path/../Frameworks` rpath to `exe`.
    frameworks: []const mod.AppFile = &.{},
    /// Files for `Contents/Resources`.
    resources: []const mod.AppFile = &.{},
    /// Raw `<key>…</key>` lines added at the end of `Info.plist`'s dictionary;
    /// never `CFBundleDocumentTypes`, which every bundle has (`App.document_types`).
    plist_extra: []const u8 = "",
    /// The desktop entry's `Comment`; empty for none.
    comment: []const u8 = "",
    /// The desktop entry's `Categories`.
    categories: []const u8 = "Development;",
    /// What the desktop entry's launcher hands the app: `.file` passes one
    /// file (`Exec=<name> %f`).
    opens: AppOpens = .nothing,
    /// The desktop entry's `MimeType`, the types a file manager offers the app
    /// for (`text/plain;inode/directory;`); empty for none. Needs `opens`.
    mime_types: []const u8 = "",
    /// A directory under the prefix the Linux layout goes in (`Hello` gives
    /// `Hello/bin`, `Hello/share/…`); empty for the prefix itself.
    linux_subdir: []const u8 = "",
    /// The name the Linux layout's files take, as Linux names them (`hello`
    /// gives `bin/hello`, `hello.desktop`, the icon `hello.png`, and the
    /// window class `StartupWMClass` expects, the executable's name); empty for
    /// `name` in lowercase with hyphens for spaces (`Hello World` gives `hello-world`).
    linux_name: []const u8 = "",

    /// The name the Linux layout's files take.
    ///
    /// - `self`: The app.
    /// - `allocator`: Owns the name.
    /// - Returns: `linux_name`, or when it is empty `name` with ASCII letters in lowercase and a hyphen for each space; allocation errors.
    pub fn linuxName(self: *const Self, allocator: std.mem.Allocator) ![]u8 {
        if (self.linux_name.len != 0) {
            return allocator.dupe(u8, self.linux_name);
        }
        const file_name = try allocator.alloc(u8, self.name.len);
        for (self.name, file_name) |from, *to| {
            to.* = if (std.ascii.isWhitespace(from)) '-' else std.ascii.toLower(from);
        }
        return file_name;
    }

    /// The desktop entry's path under a Linux prefix.
    ///
    /// - `self`: The app.
    /// - `allocator`: Owns the path.
    /// - Returns: `share/applications/<linux name>.desktop`; allocation errors.
    pub fn linuxDesktopPath(self: *const Self, allocator: std.mem.Allocator) ![]u8 {
        const file_name = try self.linuxName(allocator);
        defer allocator.free(file_name);
        return allocator.print("{s}/{s}.desktop", .{ mod.App.linux_applications, file_name });
    }

    /// The icon's path under a Linux prefix.
    ///
    /// - `self`: The app.
    /// - `allocator`: Owns the path.
    /// - Returns: `share/icons/hicolor/256x256/apps/<linux name>.png`; allocation errors.
    pub fn linuxIconPath(self: *const Self, allocator: std.mem.Allocator) ![]u8 {
        const file_name = try self.linuxName(allocator);
        defer allocator.free(file_name);
        return allocator.print("{s}/{s}/apps/{s}.png", .{ mod.App.linux_icon_theme, mod.App.linux_icon_size, file_name });
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// The app the tests name.
const TestBundle = struct {
    const Self = @This();

    /// Returns an app of a name, for tests which never read its executable.
    ///
    /// - `name`: The name.
    /// - `linux_name`: The Linux files' name, or empty.
    /// - Returns: The app.
    fn named(name: []const u8, linux_name: []const u8) AppBundle {
        // SAFETY: the names under test never read `exe`.
        return AppBundle{
            .name = name,
            .linux_name = linux_name,
            .identifier = "com.example.hello",
            .version = "1.2.0",
            .exe = undefined,
        };
    }
};

test "linuxName takes linux_name as given, else name in lowercase with hyphens" {
    const allocator = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "Hello", "", "hello" },
        .{ "Zig App", "", "zig-app" },
        .{ "Zig  App\t2", "", "zig--app-2" },
        .{ "Café Noir", "", "café-noir" },
        .{ "Zig App", "ZigApp", "ZigApp" },
    };
    for (cases) |case| {
        const bundle = TestBundle.named(case[0], case[1]);
        const file_name = try bundle.linuxName(allocator);
        defer allocator.free(file_name);
        try std.testing.expectEqualStrings(case[2], file_name);
        try std.testing.expect(mod.App.isValidName(file_name));
    }
}

test "the desktop entry's and icon's paths take the Linux name" {
    const allocator = std.testing.allocator;
    const bundle = TestBundle.named("Zig App", "");
    const desktop = try bundle.linuxDesktopPath(allocator);
    defer allocator.free(desktop);
    try std.testing.expectEqualStrings("share/applications/zig-app.desktop", desktop);
    const icon = try bundle.linuxIconPath(allocator);
    defer allocator.free(icon);
    try std.testing.expectEqualStrings("share/icons/hicolor/256x256/apps/zig-app.png", icon);
}
