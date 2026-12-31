const std = @import("std");
const mod = @import("module.zig");

/// What `Simulator.addRun` launches.
pub const SimulatorOptions = struct {
    const Self = @This();
    /// The `.app`, built for a Simulator (`IpaOutput.app`).
    app: std.Build.LazyPath,
    /// Its bundle identifier, which names it to the Simulator.
    identifier: []const u8,
    /// The target it was built for: an iOS, tvOS or watchOS Simulator's.
    target: std.Build.ResolvedTarget,
};

/// Installs and launches an app in the Simulator. It needs a Mac whose Xcode
/// has the platform's Simulator runtime.
pub const Simulator = struct {
    const Self = @This();

    /// Boots a device, opens the app that shows it (Xcode 27's Device Hub,
    /// opened with no device named, or the Simulator of an Xcode without it),
    /// installs the app and launches it, stopping at the first that fails. A
    /// copy already running is stopped first and given time to leave the
    /// screen: launched at once, tvOS's return to its Home screen can cover
    /// the new one. Of several booted devices it takes the newest runtime's
    /// first, as it does when none is. `$1` is the platform as `simctl list` heads its
    /// devices, `$2` the identifier, `$3` the bundle.
    const script =
        \\device=$(xcrun simctl list devices available | awk -v os="$1" '
        \\  /^-- / { section = $2; fresh = 1; idle = 1; next }
        \\  section == os && match($0, /[0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+/) {
        \\    id = substr($0, RSTART, RLENGTH)
        \\    if (idle && /\(Booted\)/) { booted = id; idle = 0 }
        \\    if (fresh) { newest = id; fresh = 0 }
        \\  }
        \\  END { print booted ? booted : newest }')
        \\[ -n "$device" ] || { echo "no $1 Simulator: add one in Xcode > Settings > Components" >&2; exit 1; }
        \\hub=$(xcode-select -p)/../Applications/DeviceHub.app
        \\xcrun simctl bootstatus "$device" -b >/dev/null &&
        \\if [ -d "$hub" ]; then open "$hub"; else open -a Simulator --args -CurrentDeviceUDID "$device"; fi &&
        \\{ xcrun simctl terminate "$device" "$2" 2>/dev/null && sleep 2; xcrun simctl install "$device" "$3"; } &&
        \\xcrun simctl launch "$device" "$2"
    ;

    /// Declares the step that runs the app: in the platform's booted device
    /// (of several, the first of the newest runtime), else in the first of its
    /// newest runtime, which it boots.
    ///
    /// - `b`: The build graph.
    /// - `options`: The app.
    /// - Returns: The step, run every time; it fails for a target that is no Simulator's.
    pub fn addRun(b: *std.Build, options: SimulatorOptions) *std.Build.Step {
        const platform = mod.IpaPlatform.of(options.target.result) orelse return &b.addFail(b.fmt("{s}: the Simulator runs an iOS, tvOS or watchOS app", .{options.identifier})).step;
        if (!platform.isSimulator()) {
            return &b.addFail(b.fmt("{s}: the Simulator runs an app built for it (-Dtarget=aarch64-{s}.26.0-simulator)", .{ options.identifier, platform.osTag() })).step;
        }
        const run = b.addSystemCommand(&.{ "/bin/sh", "-c", Self.script, "sh", platform.osName(), options.identifier });
        run.setName(b.fmt("run {s} in the Simulator", .{options.identifier}));
        run.addDirectoryArg2(options.app, .{});
        run.has_side_effects = true;
        return &run.step;
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(Simulator);
}

test "the script picks a booted device, else the newest runtime's first" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    // Only its awk program, over a list as `simctl` prints one.
    const start = std.mem.find(u8, Simulator.script, "| awk").? + 2;
    const end = std.mem.find(u8, Simulator.script, "}')").? + 2;
    const list =
        \\== Devices ==
        \\-- iOS 27.2 --
        \\    iPhone A (AAAAAAAA-0000-0000-0000-000000000001) (Shutdown)
        \\-- iOS 27.3 --
        \\    iPhone B (BBBBBBBB-0000-0000-0000-000000000002) (Shutdown)
        \\    iPhone C (CCCCCCCC-0000-0000-0000-000000000003) (Shutdown)
        \\-- tvOS 27.3 --
        \\    Apple TV (DDDDDDDD-0000-0000-0000-000000000004) (Booted)
        \\    Apple TV 4K (EEEEEEEE-0000-0000-0000-000000000005) (Shutdown)
        \\-- watchOS 27.2 --
        \\    Watch A (FFFFFFFF-0000-0000-0000-000000000006) (Booted)
        \\-- watchOS 27.3 --
        \\    Watch B (AAAAAAAA-0000-0000-0000-000000000007) (Shutdown)
        \\    Watch C (BBBBBBBB-0000-0000-0000-000000000008) (Booted)
        \\    Watch D (CCCCCCCC-0000-0000-0000-000000000009) (Booted)
    ;
    const cases = [_][2][]const u8{ .{ "iOS", "BBBBBBBB-0000-0000-0000-000000000002" }, .{ "tvOS", "DDDDDDDD-0000-0000-0000-000000000004" }, .{ "watchOS", "BBBBBBBB-0000-0000-0000-000000000008" }, .{ "visionOS", "" } };
    for (cases) |case| {
        const command = try allocator.print("printf '%s\\n' \"$2\" | {s}", .{Simulator.script[start..end]});
        defer allocator.free(command);
        const result = std.process.run(allocator, io, .{ .argv = &.{ "/bin/sh", "-c", command, "sh", case[0], list } }) catch return error.SkipZigTest;
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);
        try std.testing.expectEqualStrings(case[1], std.mem.trim(u8, result.stdout, "\n"));
    }
}

test "the script installs and launches on a device that boots, and stops at one that does not" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    // Functions in place of Apple's tools, so no device is touched; `$4` is what booting exits with.
    // `xcode-select` is no name for one in POSIX `sh`; whatever it answers, `open` is called once.
    const stubs =
        \\boot=$4
        \\open() { echo "open"; }
        \\xcrun() {
        \\  case "$2" in
        \\    list) echo "-- iOS 27.3 --"; echo "    iPhone (AAAAAAAA-0000-0000-0000-000000000001) (Shutdown)" ;;
        \\    bootstatus) return "$boot" ;;
        \\    terminate) return 1 ;;
        \\    *) echo "$2 $3 $4" ;;
        \\  esac
        \\}
        \\
    ;
    const launched = "open\ninstall AAAAAAAA-0000-0000-0000-000000000001 Hello.app\nlaunch AAAAAAAA-0000-0000-0000-000000000001 com.example.hello\n";
    for ([_][2][]const u8{ .{ "0", launched }, .{ "1", "" } }) |case| {
        const result = std.process.run(allocator, io, .{ .argv = &.{ "/bin/sh", "-c", stubs ++ Simulator.script, "sh", "iOS", "com.example.hello", "Hello.app", case[0] } }) catch return error.SkipZigTest;
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);
        try std.testing.expectEqualStrings(case[1], result.stdout);
        try std.testing.expectEqual(std.mem.eql(u8, case[0], "0"), result.term == .exited and result.term.exited == 0);
    }
}
