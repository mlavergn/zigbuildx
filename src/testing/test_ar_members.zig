/// An `ar` archive's members, as `TestDeb.members` reads them.
pub const TestArMembers = struct {
    const Self = @This();
    /// Their names, in order.
    names: [][]const u8,
    /// Their contents, in the same order.
    datas: [][]const u8,
};
