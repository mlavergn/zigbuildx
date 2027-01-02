const std = @import("std");
const log = std.log.scoped(.zigbuildx_device_install_run);
const zigcoredevice = @import("zigcoredevice");
const zigbuildx = @import("../module.zig");
const mod = @import("module.zig");

/// What the command line asks for.
const DeviceInstallRequest = struct {
    const Self = @This();
    /// The platform the app was built for, a device's.
    platform: zigbuildx.packaging.IpaPlatform,
    /// The device, as `devicectl` takes it; empty for the only one in reach.
    device: []const u8,
    /// The `.ipa`, or a watch's `.app`.
    package: []const u8,
    /// Whether the app is launched once installed.
    launch: bool,
};

/// The device an app goes to.
const DeviceChoice = struct {
    const Self = @This();
    /// What `devicectl` finds it by.
    identifier: []const u8,
    /// What a person calls it.
    name: []const u8,
};

/// Installs an app on a device, with zigcoredevice's module.
///
/// Compiled into the device tool alone (`src/device_tool.zig`). With no device
/// named it takes the only one in reach of the app's platform, and never
/// picks among several.
pub const DeviceInstallRun = struct {
    const Self = @This();
    /// The command line.
    const usage = "usage: zigbuildx-device install --platform=<iphoneos|appletvos|watchos> [--device=<name, UDID or identifier>] --package=<file.ipa|folder.app> [--launch]";

    /// Runs `zigbuildx-device install`.
    ///
    /// - `process_init`: The process's allocator and IO.
    /// - `args`: The command line after the program's path; `args[0]` is the command.
    /// - Returns: `error.InvalidArguments` on a bad command line, `error.DeviceFailed` with the reason logged; allocation errors.
    pub fn command(process_init: std.process.Init, args: []const [:0]const u8) !void {
        const request = Self.parse(args) catch |err| {
            log.err("{s}", .{Self.usage});
            return err;
        };
        var timed: mod.TimedRunner = .{};
        var devicectl = zigcoredevice.Devicectl.init(process_init.arena.allocator(), process_init.io, .{ .on_wait = .{ .waitFn = Self.onWait }, .runner = timed.runner() });
        defer devicectl.deinit();
        if (try Self.run(&devicectl, &request)) |failure| {
            log.err("{s}", .{failure});
            return error.DeviceFailed;
        }
    }

    /// Installs the app, and launches it when asked.
    ///
    /// - `devicectl`: What reaches the device; its allocator, an arena, holds everything made here.
    /// - `request`: The command line's.
    /// - Returns: Why it failed, or null when all was done; allocation errors.
    fn run(devicectl: *zigcoredevice.Devicectl, request: *const DeviceInstallRequest) !?[]const u8 {
        const arena = devicectl.allocator;
        var diagnostic = zigcoredevice.Diagnostic.init(arena);
        defer diagnostic.deinit();
        const device = Self.choose(devicectl, request, &diagnostic) catch |err| return try arena.print("cannot install the app: {s}", .{try Self.reason(arena, err, &diagnostic)});
        var service = zigcoredevice.AppService.init(devicectl);
        defer service.deinit();
        const identifier = service.install(device.identifier, request.package, &diagnostic) catch |err| return try arena.print("cannot install the app on {s}: {s}", .{ device.name, try Self.reason(arena, err, &diagnostic) });
        log.info("installed {s} on {s}", .{ identifier, device.name });
        if (!request.launch) {
            return null;
        }
        _ = service.launch(device.identifier, identifier, .{ .terminate_existing = true }, &diagnostic) catch |err| return try arena.print("installed {s} on {s}, but cannot launch it: {s}", .{ identifier, device.name, try Self.reason(arena, err, &diagnostic) });
        log.info("launched {s}", .{identifier});
        return null;
    }

    /// Finds the device to install on: the one named, else the only one in reach of the app's platform.
    ///
    /// - `devicectl`: What lists the devices; its allocator holds the result.
    /// - `request`: The command line's.
    /// - `diagnostic`: Receives the reason for a failure.
    /// - Returns: The device; `error.DeviceNotFound` when none is in reach, `error.DeviceAmbiguous` when several are; zigcoredevice's errors.
    fn choose(devicectl: *zigcoredevice.Devicectl, request: *const DeviceInstallRequest, diagnostic: *zigcoredevice.Diagnostic) !DeviceChoice {
        if (request.device.len != 0) {
            return DeviceChoice{ .identifier = request.device, .name = request.device };
        }
        const allocator = devicectl.allocator;
        const devices = try zigcoredevice.Device.list(devicectl, .{}, diagnostic);
        defer devices.deinit();
        var names = std.Io.Writer.Allocating.init(allocator);
        defer names.deinit();
        var found: ?*const zigcoredevice.Device = null;
        var count: usize = 0;
        for (devices.value) |*device| {
            // A physical one, reachable now; what files need is what an install needs.
            if (!device.supportsFiles() or !Self.runsApp(device.device_type, request.platform)) {
                continue;
            }
            found = device;
            count += 1;
            const separator = if (count == 1) "" else ", ";
            names.writer.print("{s}\"{s}\" ({s}, {s})", .{ separator, device.name, device.model, device.reachLabel() }) catch return error.OutOfMemory;
        }
        const only = found orelse {
            try diagnostic.recordPrint("no {s} device paired with this Mac is in reach; connect one, or pair it in Xcode", .{request.platform.osName()});
            return error.DeviceNotFound;
        };
        if (count > 1) {
            try diagnostic.recordPrint("{d} {s} devices are in reach; name one in DeviceInstallOptions.device: {s}", .{ count, request.platform.osName(), names.written() });
            return error.DeviceAmbiguous;
        }
        const identifier = try allocator.dupe(u8, only.identifier);
        errdefer allocator.free(identifier);
        return DeviceChoice{ .identifier = identifier, .name = try allocator.dupe(u8, only.name) };
    }

    /// Reports whether a device is one of the app's platform.
    ///
    /// - `device_type`: `zigcoredevice.Device.device_type`.
    /// - `platform`: The app's platform, a device's.
    /// - Returns: `true` when it runs the app.
    fn runsApp(device_type: []const u8, platform: zigbuildx.packaging.IpaPlatform) bool {
        // Each kind by name, so one zigcoredevice comes to list is never taken for an iPhone.
        const types: []const []const u8 = switch (platform) {
            .iphoneos => &.{ "iPhone", "iPad" },
            .appletvos => &.{"appleTV"},
            .watchos => &.{"appleWatch"},
            .iphonesimulator, .appletvsimulator, .watchsimulator => &.{},
        };
        for (types) |known| {
            if (std.mem.eql(u8, known, device_type)) {
                return true;
            }
        }
        return false;
    }

    /// Returns why a call failed, for a person.
    ///
    /// - `allocator`: Owns the text.
    /// - `err`: The call's error.
    /// - `diagnostic`: What the call recorded.
    /// - Returns: What it recorded, else the error's name; allocation errors.
    fn reason(allocator: std.mem.Allocator, err: anyerror, diagnostic: *const zigcoredevice.Diagnostic) ![]const u8 {
        if (!diagnostic.isSet()) {
            return @errorName(err);
        }
        return allocator.print("{f}", .{diagnostic});
    }

    /// Says that a locked device is being waited for.
    ///
    /// - `context`: Unused.
    /// - `device`: The device, as it was named to `devicectl`.
    fn onWait(context: ?*anyopaque, device: []const u8) void {
        _ = context;
        log.info("waiting for {s} to be unlocked", .{device});
    }

    /// Reads the command line.
    ///
    /// - `args`: The command line after the program's path.
    /// - Returns: The request, borrowing `args`; `error.InvalidArguments` when an argument is unknown, or the platform or the app missing.
    fn parse(args: []const [:0]const u8) error{InvalidArguments}!DeviceInstallRequest {
        var platform: ?zigbuildx.packaging.IpaPlatform = null;
        var device: []const u8 = "";
        var package: []const u8 = "";
        var launch = false;
        for (args[1..]) |arg| {
            if (std.mem.eql(u8, arg, "--launch")) {
                launch = true;
                continue;
            }
            const split = std.mem.findScalar(u8, arg, '=') orelse return error.InvalidArguments;
            const name = arg[0..split];
            const value = arg[split + 1 ..];
            if (std.mem.eql(u8, name, "--platform")) {
                platform = std.meta.stringToEnum(zigbuildx.packaging.IpaPlatform, value);
            } else if (std.mem.eql(u8, name, "--device")) {
                device = value;
            } else if (std.mem.eql(u8, name, "--package")) {
                package = value;
            } else {
                return error.InvalidArguments;
            }
        }
        const known = platform orelse return error.InvalidArguments;
        if (known.isSimulator() or package.len == 0) {
            return error.InvalidArguments;
        }
        return DeviceInstallRequest{
            .platform = known,
            .device = device,
            .package = package,
            .launch = launch,
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Chooses a device from a recorded `devicectl list devices`.
const TestChoice = struct {
    const Self = @This();
    /// Holds the choice and the reason.
    arena: std.heap.ArenaAllocator,
    /// The reason for the last failure.
    diagnostic: zigcoredevice.Diagnostic,
    /// How many times `devicectl` ran.
    calls: usize = 0,

    /// Makes one, with nothing chosen.
    ///
    /// - Returns: It, released with `deinit`.
    fn init() Self {
        return Self{ .arena = std.heap.ArenaAllocator.init(std.testing.allocator), .diagnostic = zigcoredevice.Diagnostic.init(std.testing.allocator) };
    }

    /// Releases everything chosen.
    ///
    /// - `self`: The choice.
    fn deinit(self: *Self) void {
        self.diagnostic.deinit();
        self.arena.deinit();
    }

    /// Chooses a device.
    ///
    /// - `self`: The choice.
    /// - `list`: What `devicectl` answers.
    /// - `platform`: The app's platform.
    /// - `device`: The device named, or empty.
    /// - Returns: The device; `choose`'s errors.
    fn choose(self: *Self, list: []const u8, platform: zigbuildx.packaging.IpaPlatform, device: []const u8) !DeviceChoice {
        var fake = zigcoredevice.FakeRunner.init(&.{.{ .stdout = list }});
        defer fake.deinit();
        var devicectl = zigcoredevice.Devicectl.init(self.arena.allocator(), std.testing.io, .{ .runner = fake.runner() });
        defer devicectl.deinit();
        defer self.calls = fake.calls;
        const request = DeviceInstallRequest{
            .platform = platform,
            .device = device,
            .package = "Hello.ipa",
            .launch = false,
        };
        return DeviceInstallRun.choose(&devicectl, &request, &self.diagnostic);
    }

    /// Expects the last failure's reason to hold a text.
    ///
    /// - `self`: The choice.
    /// - `text`: The text.
    /// - Returns: The expectation's failure; allocation errors.
    fn expectReason(self: *Self, text: []const u8) !void {
        const reason = try DeviceInstallRun.reason(self.arena.allocator(), error.DeviceFailed, &self.diagnostic);
        try std.testing.expect(std.mem.find(u8, reason, text) != null);
    }
};

/// Installs an app through recorded answers from `devicectl`, a real iPhone's.
const TestInstall = struct {
    const Self = @This();
    /// Holds what the run makes.
    arena: std.heap.ArenaAllocator,
    /// The folder of the `.ipa`, which is looked for before `devicectl` runs.
    tmp: std.testing.TmpDir,
    /// The app's platform.
    platform: zigbuildx.packaging.IpaPlatform = .iphoneos,
    /// The app's name in the folder.
    package: []const u8 = "Hello.ipa",
    /// What `devicectl` was last run with.
    last: []const u8 = "",
    /// How many times it ran.
    calls: usize = 0,

    /// Makes the `.ipa`, empty, as only a device reads it.
    ///
    /// - Returns: It, released with `deinit`; IO errors.
    fn init() !Self {
        var self = Self{ .arena = std.heap.ArenaAllocator.init(std.testing.allocator), .tmp = std.testing.tmpDir(.{}) };
        errdefer self.deinit();
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Hello.ipa", .data = "" });
        return self;
    }

    /// Removes the folder and everything made.
    ///
    /// - `self`: The install.
    fn deinit(self: *Self) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }

    /// Installs the app on `My iPhone`.
    ///
    /// - `self`: The install.
    /// - `replies`: What `devicectl` answers, a run each.
    /// - `launch`: Whether the app is launched too.
    /// - Returns: `run`'s message, or null when all was done; its errors, and IO's.
    fn run(self: *Self, replies: []const zigcoredevice.FakeReply, launch: bool) !?[]const u8 {
        const allocator = self.arena.allocator();
        var fake = zigcoredevice.FakeRunner.init(replies);
        defer fake.deinit();
        var devicectl = zigcoredevice.Devicectl.init(allocator, std.testing.io, .{ .runner = fake.runner(), .unlock_poll_interval = std.Io.Duration.fromMilliseconds(1) });
        defer devicectl.deinit();
        const request = DeviceInstallRequest{
            .platform = self.platform,
            .device = "My iPhone",
            .package = try self.tmp.dir.realPathFileAlloc(std.testing.io, self.package, allocator),
            .launch = launch,
        };
        const failure = try DeviceInstallRun.run(&devicectl, &request);
        self.last = try allocator.dupe(u8, fake.lastArgv());
        self.calls = fake.calls;
        return failure;
    }

    /// Expects what `devicectl` was last run with to hold each text.
    ///
    /// - `self`: The install.
    /// - `texts`: The texts.
    /// - Returns: The expectation's failure.
    fn expectLast(self: *const Self, texts: []const []const u8) !void {
        for (texts) |text| {
            try std.testing.expect(std.mem.find(u8, self.last, text) != null);
        }
    }
};

test "run installs the .ipa on the device, and launches nothing unasked" {
    var install = try TestInstall.init();
    defer install.deinit();
    try std.testing.expectEqual(null, try install.run(&.{.{ .stdout = zigcoredevice.fixtures.install_app_v6 }}, false));
    try std.testing.expectEqual(1, install.calls);
    try install.expectLast(&.{ "device install app --device My iPhone", "/Hello.ipa" });
}

test "run installs a watch's .app on the watch named" {
    var install = try TestInstall.init();
    defer install.deinit();
    install.platform = .watchos;
    install.package = "Hello.app";
    try install.tmp.dir.createDirPath(std.testing.io, "Hello.app");
    try std.testing.expectEqual(null, try install.run(&.{.{ .stdout = zigcoredevice.fixtures.install_app_v6 }}, false));
    try std.testing.expectEqual(1, install.calls);
    try install.expectLast(&.{ "device install app --device My iPhone", "/Hello.app" });
}

test "run launches the app the device says it installed, ending a running copy" {
    var install = try TestInstall.init();
    defer install.deinit();
    try std.testing.expectEqual(null, try install.run(&.{ .{ .stdout = zigcoredevice.fixtures.install_app_v6 }, .{ .stdout = zigcoredevice.fixtures.launch_app_v6 } }, true));
    try std.testing.expectEqual(2, install.calls);
    try install.expectLast(&.{ "device process launch --device My iPhone --terminate-existing", "-- com.example.zigbase" });
}

test "run launches nothing when the device refuses the app, and says why" {
    var install = try TestInstall.init();
    defer install.deinit();
    const failure = (try install.run(&.{.{ .stdout = zigcoredevice.fixtures.error_install_signature_v6, .exit_code = 1 }}, true)).?;
    try std.testing.expect(std.mem.startsWith(u8, failure, "cannot install the app on My iPhone: "));
    try std.testing.expect(std.mem.find(u8, failure, "No code signature found") != null);
    try std.testing.expectEqual(1, install.calls);
}

test "run says an app it cannot launch is installed" {
    var install = try TestInstall.init();
    defer install.deinit();
    const failure = (try install.run(&.{ .{ .stdout = zigcoredevice.fixtures.install_app_v6 }, .{ .stdout = zigcoredevice.fixtures.error_launch_not_installed_v6, .exit_code = 1 } }, true)).?;
    try std.testing.expect(std.mem.startsWith(u8, failure, "installed com.example.zigbase on My iPhone, but cannot launch it: "));
}

test "run waits for a locked device, to install and to launch" {
    var install = try TestInstall.init();
    defer install.deinit();
    const replies = [_]zigcoredevice.FakeReply{
        .{ .stdout = zigcoredevice.fixtures.error_locked, .exit_code = 1 },
        .{ .stdout = zigcoredevice.fixtures.install_app_v6 },
        .{ .stdout = zigcoredevice.fixtures.error_launch_locked_v6, .exit_code = 1 },
        .{ .stdout = zigcoredevice.fixtures.launch_app_v6 },
    };
    try std.testing.expectEqual(null, try install.run(&replies, true));
    try std.testing.expectEqual(4, install.calls);
}

test "choose takes the device named, without listing any" {
    var choice = TestChoice.init();
    defer choice.deinit();
    const device = try choice.choose(zigcoredevice.fixtures.list_devices_v6, .iphoneos, "My iPhone");
    try std.testing.expectEqualStrings("My iPhone", device.identifier);
    try std.testing.expectEqual(0, choice.calls);
}

test "choose never picks among several devices, and names them" {
    var choice = TestChoice.init();
    defer choice.deinit();
    // Two iPhones in reach; an iPad that is not, a watch and Simulators beside them.
    try std.testing.expectError(error.DeviceAmbiguous, choice.choose(zigcoredevice.fixtures.list_devices_v6, .iphoneos, ""));
    try choice.expectReason("2 iOS devices");
    try choice.expectReason("\"Test iPhone Wired\"");
    try choice.expectReason("\"Test iPhone WiFi\"");
}

test "choose takes a watch for a watch's app alone" {
    var choice = TestChoice.init();
    defer choice.deinit();
    const watch = try choice.choose(zigcoredevice.fixtures.list_devices_v6, .watchos, "");
    try std.testing.expectEqualStrings("Test Watch", watch.name);
    try std.testing.expectError(error.DeviceNotFound, choice.choose(zigcoredevice.fixtures.list_devices_tv_v6, .watchos, ""));
    try choice.expectReason("no watchOS device");
}

test "choose takes the only device of the app's platform, and fails with none" {
    var choice = TestChoice.init();
    defer choice.deinit();
    // The recorded Apple TVs, the second made an iPad, so each platform has one.
    const allocator = choice.arena.allocator();
    const list = zigcoredevice.fixtures.list_devices_tv_v6;
    const last = std.mem.findLast(u8, list, "\"appleTV\"").?;
    const mixed = try std.mem.concat(allocator, u8, &.{ list[0..last], "\"iPad\"", list[last + "\"appleTV\"".len ..] });
    const tv = try choice.choose(mixed, .appletvos, "");
    const pad = try choice.choose(mixed, .iphoneos, "");
    try std.testing.expect(!std.mem.eql(u8, tv.identifier, pad.identifier));
    try std.testing.expectEqualStrings("Test Apple TV", tv.name);
    try std.testing.expectEqualStrings("Test Apple TV New", pad.name);

    try std.testing.expectError(error.DeviceNotFound, choice.choose(list, .iphoneos, ""));
    try choice.expectReason("no iOS device");
    try std.testing.expectError(error.DeviceNotFound, choice.choose(zigcoredevice.fixtures.list_devices_v6, .appletvos, ""));
    try choice.expectReason("no tvOS device");
}

test "parse reads a device's platform, the .ipa and what is optional" {
    const request = try DeviceInstallRun.parse(&.{ "install", "--platform=appletvos", "--device=Living = Room", "--package=a=b.ipa", "--launch" });
    try std.testing.expectEqual(zigbuildx.packaging.IpaPlatform.appletvos, request.platform);
    try std.testing.expectEqualStrings("Living = Room", request.device);
    try std.testing.expectEqualStrings("a=b.ipa", request.package);
    try std.testing.expect(request.launch);
    const watch = try DeviceInstallRun.parse(&.{ "install", "--platform=watchos", "--device=My Watch", "--package=Hello.app" });
    try std.testing.expectEqual(zigbuildx.packaging.IpaPlatform.watchos, watch.platform);
    try std.testing.expectEqualStrings("Hello.app", watch.package);
    try std.testing.expect(!(try DeviceInstallRun.parse(&.{ "install", "--platform=iphoneos", "--device=", "--package=a.ipa" })).launch);

    const refused = [_][]const [:0]const u8{
        &.{"install"},
        &.{ "install", "--package=a.ipa" },
        &.{ "install", "--platform=iphoneos" },
        &.{ "install", "--platform=macosx", "--package=a.ipa" },
        &.{ "install", "--platform=iphonesimulator", "--package=a.ipa" },
        &.{ "install", "--platform=watchsimulator", "--package=a.app" },
        &.{ "install", "--platform=iphoneos", "--package=a.ipa", "--remove" },
        &.{ "install", "--platform=iphoneos", "--package=a.ipa", "--force=1" },
    };
    for (refused) |args| {
        try std.testing.expectError(error.InvalidArguments, DeviceInstallRun.parse(args));
    }
}
