//! Barrel for `src/signing/`: the signing tool's commands, over zigcodesign's module.
//!
//! Only `signing_tool.zig` may use a type from here: nothing else has a
//! zigcodesign to import. Naming the folder is free, as Zig analyzes only what
//! is used, so the root barrel does. A `refAllDecls` here would use them all,
//! in the unit tests too, so `signing_tool.zig`'s test block has it instead.

/// Signs Windows programs: the `authenticode` command.
pub const AuthenticodeSign = @import("authenticode_sign.zig").AuthenticodeSign;
/// Signs macOS programs with a Developer ID: the `developer-id` command.
pub const DeveloperIdSign = @import("developer_id_sign.zig").DeveloperIdSign;
/// Signs an iOS, tvOS or watchOS Simulator app: what the `ipa` command signs with.
pub const IpaSign = @import("ipa_sign.zig").IpaSign;
/// Builds a signed `.pkg`: the `pkg` command.
pub const PkgSign = @import("pkg_sign.zig").PkgSign;
/// A macOS program and identities to sign it with, for the tests.
pub const TestMacPlace = @import("test_mac_place.zig").TestMacPlace;
