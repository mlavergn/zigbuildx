const std = @import("std");
const log = std.log.scoped(.zigbuildx_symbol_collector);
const mod = @import("module.zig");

/// One parsed source file.
pub const SymbolFile = struct {
    const Self = @This();
    /// Its path under the source directory, with `/` on every host.
    path: []const u8,
    /// Its syntax tree, which holds its source.
    tree: std.zig.Ast,
    /// The scope of its top-level declarations.
    scope: usize,
    /// The symbol its declarations are listed under: its module, itself when it is a struct, or null for the project.
    owner: ?usize = null,
    /// Where its tests start; nothing declared after that is documented.
    tests_start: usize,
};

/// A file's or a type's names.
pub const SymbolScope = struct {
    const Self = @This();
    /// The scope around it; null for a file's.
    parent: ?usize,
    /// The file it is in.
    file: usize,
    /// The type it belongs to; null for a file that is not a struct.
    owner: ?usize,
    /// Every name declared in it, and its symbol.
    names: std.StringHashMapUnmanaged(usize) = .empty,
};

/// Finds every declaration in a source directory, the modules they belong to, and what each name refers to.
///
/// It reads syntax alone: an `@import`, an alias and a path of names are
/// followed, while a type a function computes is not. Everything it allocates
/// is its caller's arena's, so it has no `deinit`.
pub const SymbolCollector = struct {
    const Self = @This();

    /// The most one source file may hold.
    const max_bytes = 16 * 1024 * 1024;
    /// How many aliases of aliases are followed before giving up, as a loop would never end.
    const max_depth = 32;
    /// The file that makes its directory a module.
    const barrel = "module.zig";
    /// The comment the styleguide puts above a file's tests.
    const tests_marker = "\n// Unit Tests";

    /// The caller's arena, which owns everything collected.
    arena: std.mem.Allocator,
    /// The project's name, which every link's path starts with.
    project: []const u8,
    /// Every file, by path.
    files: std.ArrayList(SymbolFile) = .empty,
    /// Every scope.
    scopes: std.ArrayList(SymbolScope) = .empty,
    /// Every declaration, listed or not.
    symbols: std.ArrayList(mod.Symbol) = .empty,
    /// Files by path.
    paths: std.StringHashMapUnmanaged(usize) = .empty,
    /// Listed types by name; null for a name several have.
    types: std.StringHashMapUnmanaged(?usize) = .empty,

    /// Returns a collector with nothing in it yet.
    ///
    /// - `arena`: Owns everything collected.
    /// - `project`: The project's name.
    /// - Returns: The collector; call `readTree` or `addSource`, then `finish`.
    pub fn init(arena: std.mem.Allocator, project: []const u8) Self {
        return Self{ .arena = arena, .project = project };
    }

    /// Parses every `.zig` file under a directory.
    ///
    /// - `self`: The collector.
    /// - `io`: IO for the filesystem.
    /// - `root`: The source directory.
    /// - `exclude`: Directories left out, relative to `root`.
    /// - Returns: Null, or the first of `exclude` that names no directory, before anything is parsed; IO errors; `error.StreamTooLong` for a file past the limit.
    pub fn readTree(self: *Self, io: std.Io, root: []const u8, exclude: []const []const u8) !?[]const u8 {
        const unwanted = try self.arena.alloc([]const u8, exclude.len);
        for (exclude, unwanted) |entry, *path| {
            // `./fixtures/` is `fixtures`.
            path.* = try std.Io.Dir.path.resolveAllocPosix(self.arena, &.{entry});
        }
        var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walkSelectively(self.arena);
        defer walker.deinit();

        var found: std.ArrayList([]const u8) = .empty;
        var skipped: std.ArrayList([]const u8) = .empty;
        while (try walker.next(io)) |entry| {
            const path = try self.arena.dupe(u8, entry.path);
            std.mem.replaceScalar(u8, path, '\\', '/');
            switch (entry.kind) {
                .directory => if (Self.isExcluded(path, entry.basename, unwanted)) {
                    try skipped.append(self.arena, path);
                } else {
                    try walker.enter(io, entry);
                },
                // Never followed, so one that leads to a directory is left out already.
                .sym_link => try skipped.append(self.arena, path),
                .file => if (std.mem.endsWith(u8, path, ".zig")) {
                    try found.append(self.arena, path);
                },
                else => {},
            }
        }
        // Ignoring a mistyped name would publish the directory it was meant to hide.
        for (exclude, unwanted) |entry, path| {
            if (!Self.isSkipped(path, skipped.items)) {
                return entry;
            }
        }
        // A directory lists its entries in no order; the site must not depend on it.
        std.mem.sort([]const u8, found.items, {}, Self.isBefore);
        for (found.items) |path| {
            const source = try dir.readFileAllocOptions(io, path, self.arena, std.Io.Limit.limited(max_bytes), std.mem.Alignment.of(u8), 0);
            try self.addSource(path, source);
        }
        return null;
    }

    /// Parses one file; one with a syntax error is left out with a warning.
    ///
    /// - `self`: The collector.
    /// - `path`: Its path under the source directory, with `/`.
    /// - `source`: Its contents, which must outlive the collector.
    /// - Returns: `error.OutOfMemory`.
    pub fn addSource(self: *Self, path: []const u8, source: [:0]const u8) !void {
        const tree = try std.zig.Ast.parse(self.arena, source, .{});
        if (tree.errors.len > 0) {
            log.warn("{s} has syntax errors, and is left out of the docs", .{path});
            return;
        }
        const index = self.files.items.len;
        try self.files.append(self.arena, SymbolFile{
            .path = path,
            .tree = tree,
            .scope = try self.addScope(null, index, null),
            .tests_start = std.mem.find(u8, source, tests_marker) orelse source.len,
        });
        try self.paths.put(self.arena, path, index);
    }

    /// Finds the modules, the declarations and the re-exports among the files added; call it once, after the last of them.
    ///
    /// - `self`: The collector.
    /// - `public_only`: Whether to list public declarations alone.
    /// - Returns: `error.OutOfMemory`.
    pub fn finish(self: *Self, public_only: bool) !void {
        try self.addModules();
        for (0..self.files.items.len) |index| {
            try self.addFile(index);
        }
        for (0..self.symbols.items.len) |index| {
            self.settleAlias(index, public_only);
        }
        if (public_only) {
            self.hidePrivate();
        }
        try self.addLinks();
    }

    /// Returns what a path of names means where it is written.
    ///
    /// - `self`: The collector.
    /// - `scope`: The scope it is written in.
    /// - `path`: The names, separated by `.`.
    /// - Returns: What it leads to, through every alias.
    pub fn resolvePath(self: *const Self, scope: usize, path: []const u8) mod.SymbolTarget {
        var names = std.mem.splitScalar(u8, path, '.');
        return self.resolveRest(self.resolveName(scope, names.first(), 0), &names);
    }

    /// Returns what a name means in a scope or one around it.
    ///
    /// - `self`: The collector.
    /// - `scope`: The innermost scope.
    /// - `name`: The name.
    /// - `depth`: How many aliases led here.
    /// - Returns: What it leads to, through every alias.
    pub fn resolveName(self: *const Self, scope: usize, name: []const u8, depth: usize) mod.SymbolTarget {
        var at: ?usize = scope;
        while (at) |index| {
            const here = self.scopes.items[index];
            if (here.names.get(name)) |symbol| {
                return self.follow(symbol, depth);
            }
            at = here.parent;
        }
        return .unknown;
    }

    /// Returns what a name means in a file, module or type.
    ///
    /// - `self`: The collector.
    /// - `target`: What holds the name.
    /// - `name`: The name.
    /// - `depth`: How many aliases led here.
    /// - Returns: What it leads to, through every alias; anything in something external is external.
    pub fn resolveMember(self: *const Self, target: mod.SymbolTarget, name: []const u8, depth: usize) mod.SymbolTarget {
        const scope = switch (target) {
            .unknown, .external => return target,
            .file => |file| self.files.items[file].scope,
            .symbol => |symbol| self.symbols.items[symbol].members orelse return .unknown,
        };
        const symbol = self.scopes.items[scope].names.get(name) orelse return .unknown;
        return self.follow(symbol, depth);
    }

    /// Returns the one listed type with a name.
    ///
    /// - `self`: The collector.
    /// - `name`: The type's name.
    /// - Returns: Its symbol, or null when none or several have it.
    pub fn findType(self: *const Self, name: []const u8) ?usize {
        return self.types.get(name) orelse null;
    }

    /// Returns what a path of names means, falling back to the one listed type its first name has.
    ///
    /// - `self`: The collector.
    /// - `scope`: The scope it is written in.
    /// - `path`: The names, separated by `.`.
    /// - Returns: A listed symbol, or null.
    pub fn findListed(self: *const Self, scope: usize, path: []const u8) ?usize {
        var target = self.resolvePath(scope, path);
        if (target == .unknown) {
            var names = std.mem.splitScalar(u8, path, '.');
            const first = self.findType(names.first()) orelse return null;
            target = self.resolveRest(mod.SymbolTarget{ .symbol = first }, &names);
        }
        return switch (target) {
            .symbol => |index| if (self.symbols.items[index].is_listed) index else null,
            else => null,
        };
    }

    /// Returns the path a DocC link to a symbol has.
    ///
    /// - `self`: The collector.
    /// - `index`: The symbol.
    /// - Returns: The path from the project's name down; null when no link can name the symbol alone; `error.OutOfMemory`.
    pub fn linkPath(self: *const Self, index: usize) !?[]const u8 {
        const symbol = self.symbols.items[index];
        const link = symbol.link orelse return null;
        const parent = symbol.parent orelse return try self.arena.print("{s}/{s}", .{ self.project, link });
        const above = try self.linkPath(parent) orelse return null;
        return try self.arena.print("{s}/{s}", .{ above, link });
    }

    /// Returns the symbol's identifier, unique in the project.
    ///
    /// - `self`: The collector.
    /// - `index`: The symbol.
    /// - Returns: `zig:<project>:<file>:<names>`; `error.OutOfMemory`.
    pub fn identifier(self: *const Self, index: usize) ![]const u8 {
        const symbol = self.symbols.items[index];
        const path = self.files.items[symbol.file].path;
        if (symbol.kind == .module) {
            return self.arena.print("zig:{s}:{s}", .{ self.project, path });
        }
        var name = symbol.name;
        var parent = symbol.parent;
        while (parent) |above| {
            const owner = self.symbols.items[above];
            if (owner.kind == .module) {
                break;
            }
            name = try self.arena.print("{s}.{s}", .{ owner.name, name });
            parent = owner.parent;
        }
        return self.arena.print("zig:{s}:{s}:{s}", .{ self.project, path, name });
    }

    /// Returns DocC's identifier for a symbol's kind, where the symbol is.
    ///
    /// - `self`: The collector.
    /// - `symbol`: The symbol.
    /// - Returns: The identifier, without a language prefix.
    pub fn kindIdentifier(self: *const Self, symbol: mod.Symbol) []const u8 {
        const in_type = if (symbol.parent) |parent| self.symbols.items[parent].kind != .module else false;
        return symbol.kind.identifier(in_type);
    }

    /// Returns a symbol's doc comment, or the one of a re-export when it has none.
    ///
    /// - `self`: The collector.
    /// - `index`: The symbol.
    /// - Returns: The comment's lines, without their slashes; empty when there is none; `error.OutOfMemory`.
    pub fn comment(self: *const Self, index: usize) ![]const []const u8 {
        const symbol = self.symbols.items[index];
        const lines = if (symbol.kind == .module or (symbol.node == null and symbol.token == 0))
            try self.fileComment(symbol.file)
        else
            try self.commentAbove(symbol.file, symbol.token);
        if (lines.len > 0) {
            return lines;
        }
        const other = self.symbols.items[symbol.comment_from orelse return lines];
        return self.commentAbove(other.file, other.token);
    }

    /// Returns a file's `//!` comment.
    ///
    /// - `self`: The collector.
    /// - `file`: The file.
    /// - Returns: The comment's lines, without their slashes; `error.OutOfMemory`.
    pub fn fileComment(self: *const Self, file: usize) ![]const []const u8 {
        const tree = &self.files.items[file].tree;
        var lines: std.ArrayList([]const u8) = .empty;
        var token: std.zig.Ast.TokenIndex = 0;
        while (tree.tokenTag(token) == .container_doc_comment) : (token += 1) {
            try lines.append(self.arena, Self.stripSlashes(tree.tokenSlice(token)));
        }
        return lines.items;
    }

    /// Returns the names of a function's parameters.
    ///
    /// - `self`: The collector.
    /// - `index`: The symbol.
    /// - Returns: The names in order; empty for anything but a function; `error.OutOfMemory`.
    pub fn parameters(self: *const Self, index: usize) ![]const []const u8 {
        const symbol = self.symbols.items[index];
        const tree = &self.files.items[symbol.file].tree;
        var names: std.ArrayList([]const u8) = .empty;
        var buffer: [1]std.zig.Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, symbol.node orelse return names.items) orelse return names.items;
        var params = proto.iterate(tree);
        while (params.next()) |param| {
            if (param.name_token) |token| {
                try names.append(self.arena, Self.nameOf(tree, token));
            }
        }
        return names.items;
    }

    /// Returns a name token's text, without the `@"…"` a name that is not an identifier needs.
    ///
    /// - `tree`: The file's tree.
    /// - `token`: The name.
    /// - Returns: The name, borrowed from the source.
    pub fn nameOf(tree: *const std.zig.Ast, token: std.zig.Ast.TokenIndex) []const u8 {
        const text = tree.tokenSlice(token);
        return if (std.mem.startsWith(u8, text, "@\"")) text[2 .. text.len - 1] else text;
    }

    /// Orders paths.
    ///
    /// - `context`: Unused.
    /// - `a`: One path.
    /// - `b`: Another.
    /// - Returns: `true` when `a` comes first.
    pub fn isBefore(context: void, a: []const u8, b: []const u8) bool {
        _ = context;
        return std.mem.lessThan(u8, a, b);
    }

    /// Returns the container a function that returns a type declares.
    ///
    /// - `tree`: The file's tree.
    /// - `node`: The function.
    /// - Returns: The container's node; null when it returns no type, or one declared elsewhere.
    pub fn returnedContainer(tree: *const std.zig.Ast, node: std.zig.Ast.Node.Index) ?std.zig.Ast.Node.Index {
        if (tree.nodeTag(node) != .fn_decl) {
            return null;
        }
        var proto_buffer: [1]std.zig.Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&proto_buffer, node) orelse return null;
        const return_type = proto.ast.return_type.unwrap() orelse return null;
        if (!std.mem.eql(u8, tree.getNodeSource(return_type), "type")) {
            return null;
        }
        _, const body = tree.nodeData(node).node_and_node;
        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        for (tree.blockStatements(&buffer, body) orelse return null) |statement| {
            if (tree.nodeTag(statement) != .@"return") {
                continue;
            }
            const value = tree.nodeData(statement).opt_node.unwrap() orelse return null;
            var container: [2]std.zig.Ast.Node.Index = undefined;
            return if (tree.fullContainerDecl(&container, value) == null) null else value;
        }
        return null;
    }

    /// Reports whether a directory is left out.
    ///
    /// - `path`: Its path under the source directory.
    /// - `name`: Its own name.
    /// - `exclude`: The directories the caller leaves out, without `./` or a trailing `/`.
    /// - Returns: `true` for those, hidden ones and Zig's own.
    fn isExcluded(path: []const u8, name: []const u8, exclude: []const []const u8) bool {
        if (name[0] == '.' or std.mem.eql(u8, name, "zig-out") or std.mem.eql(u8, name, "zig-pkg")) {
            return true;
        }
        for (exclude) |entry| {
            if (std.mem.eql(u8, path, entry)) {
                return true;
            }
        }
        return false;
    }

    /// Reports whether a directory was left out, by itself or with one around it.
    ///
    /// - `path`: Its path under the source directory.
    /// - `skipped`: The directories left out.
    /// - Returns: `true` when it was.
    fn isSkipped(path: []const u8, skipped: []const []const u8) bool {
        for (skipped) |dir| {
            const rest = std.mem.cutPrefix(u8, path, dir) orelse continue;
            if (rest.len == 0 or rest[0] == '/') {
                return true;
            }
        }
        return false;
    }

    /// Adds an empty scope.
    ///
    /// - `self`: The collector.
    /// - `parent`: The scope around it.
    /// - `file`: The file it is in.
    /// - `owner`: The type it belongs to.
    /// - Returns: Its index; `error.OutOfMemory`.
    fn addScope(self: *Self, parent: ?usize, file: usize, owner: ?usize) !usize {
        try self.scopes.append(self.arena, SymbolScope{ .parent = parent, .file = file, .owner = owner });
        return self.scopes.items.len - 1;
    }

    /// Adds a symbol, and its name to its scope.
    ///
    /// - `self`: The collector.
    /// - `symbol`: The symbol.
    /// - Returns: Its index; `error.OutOfMemory`.
    fn addSymbol(self: *Self, symbol: mod.Symbol) !usize {
        const index = self.symbols.items.len;
        try self.symbols.append(self.arena, symbol);
        // A module and a file that is a struct are reached by import, not by a name in a scope.
        if (symbol.node != null or symbol.token != 0) {
            const entry = try self.scopes.items[symbol.scope].names.getOrPut(self.arena, symbol.name);
            if (!entry.found_existing) {
                entry.value_ptr.* = index;
            }
        }
        return index;
    }

    /// Adds a symbol for each directory with a barrel, and gives each file the module it is in.
    ///
    /// - `self`: The collector.
    /// - Returns: `error.OutOfMemory`.
    fn addModules(self: *Self) !void {
        var modules: std.StringHashMapUnmanaged(usize) = .empty;
        var barrels: std.ArrayList(usize) = .empty;
        for (self.files.items, 0..) |file, index| {
            if (std.mem.endsWith(u8, file.path, "/" ++ barrel)) {
                try barrels.append(self.arena, index);
            }
        }
        // By path length, so a module comes before the ones inside it.
        std.mem.sort(usize, barrels.items, @as(*const Self, self), Self.isShorter);
        for (barrels.items) |index| {
            const file = self.files.items[index];
            const dir = file.path[0 .. file.path.len - barrel.len - 1];
            const start = if (std.mem.findScalarLast(u8, dir, '/')) |slash| slash + 1 else 0;
            const symbol = try self.addSymbol(mod.Symbol{
                .kind = .module,
                .name = dir[start..],
                .file = index,
                .scope = file.scope,
                .members = file.scope,
                .parent = Self.moduleAbove(&modules, dir),
                .is_pub = true,
            });
            try modules.put(self.arena, dir, symbol);
        }
        for (self.files.items) |*file| {
            file.owner = Self.moduleAbove(&modules, file.path);
        }
    }

    /// Orders files by the length of their paths, then by path.
    ///
    /// - `self`: The collector.
    /// - `a`: One file.
    /// - `b`: Another.
    /// - Returns: `true` when `a` comes first.
    fn isShorter(self: *const Self, a: usize, b: usize) bool {
        const left = self.files.items[a].path;
        const right = self.files.items[b].path;
        return if (left.len == right.len) std.mem.lessThan(u8, left, right) else left.len < right.len;
    }

    /// Returns the nearest module around a path.
    ///
    /// - `modules`: The modules by directory.
    /// - `path`: A file or directory.
    /// - Returns: The module's symbol, or null for the project.
    fn moduleAbove(modules: *const std.StringHashMapUnmanaged(usize), path: []const u8) ?usize {
        var rest = path;
        while (std.mem.findScalarLast(u8, rest, '/')) |slash| {
            rest = rest[0..slash];
            if (modules.get(rest)) |symbol| {
                return symbol;
            }
        }
        return null;
    }

    /// Adds a file's declarations, under a symbol for the file itself when it is a struct.
    ///
    /// - `self`: The collector.
    /// - `index`: The file.
    /// - Returns: `error.OutOfMemory`.
    fn addFile(self: *Self, index: usize) !void {
        const file = &self.files.items[index];
        const members = file.tree.rootDecls();
        for (members) |node| {
            if (file.tree.fullContainerField(node) == null) {
                continue;
            }
            const name = std.Io.Dir.path.stem(file.path);
            file.owner = try self.addSymbol(mod.Symbol{
                .kind = .structure,
                .name = name,
                .file = index,
                .scope = file.scope,
                .members = file.scope,
                .parent = file.owner,
                .is_pub = true,
            });
            self.scopes.items[file.scope].owner = file.owner;
            break;
        }
        try self.addMembers(index, members, .structure, file.scope, file.owner, true);
    }

    /// Adds the declarations and fields of a file or a type.
    ///
    /// - `self`: The collector.
    /// - `file`: The file.
    /// - `members`: Their nodes.
    /// - `container`: What holds them: a struct, for a file.
    /// - `scope`: The scope they are declared in.
    /// - `parent`: The symbol they are listed under.
    /// - `is_pub`: Whether what holds them is public.
    /// - Returns: `error.OutOfMemory`.
    fn addMembers(self: *Self, file: usize, members: []const std.zig.Ast.Node.Index, container: mod.SymbolKind, scope: usize, parent: ?usize, is_pub: bool) std.mem.Allocator.Error!void {
        const tree = &self.files.items[file].tree;
        for (members) |node| {
            const token = tree.firstToken(node);
            if (tree.tokenStart(token) > self.files.items[file].tests_start) {
                continue;
            }
            var symbol = mod.Symbol{
                .kind = .field,
                .name = "",
                .file = file,
                .node = node,
                .token = token,
                .scope = scope,
                .parent = parent,
                .is_pub = is_pub,
            };
            var buffer: [1]std.zig.Ast.Node.Index = undefined;
            if (tree.fullFnProto(&buffer, node)) |proto| {
                symbol.name = Self.nameOf(tree, proto.name_token orelse continue);
                symbol.is_pub = is_pub and proto.visib_token != null;
                symbol.kind = self.functionKind(tree, proto, scope);
                const returned = Self.returnedContainer(tree, node);
                if (returned != null) {
                    symbol.kind = .typeFunction;
                }
                try self.addWithMembers(symbol, returned);
            } else if (tree.fullVarDecl(node)) |declaration| {
                symbol.name = Self.nameOf(tree, declaration.ast.mut_token + 1);
                symbol.is_pub = is_pub and declaration.visib_token != null;
                const value = declaration.ast.init_node.unwrap();
                symbol.kind = if (tree.tokenTag(declaration.ast.mut_token) == .keyword_var) .variable else Self.valueKind(tree, value, symbol.name);
                try self.addWithMembers(symbol, value);
            } else if (tree.fullContainerField(node)) |field| {
                symbol.name = Self.nameOf(tree, field.ast.main_token);
                if (container == .enumeration) {
                    symbol.kind = .enumCase;
                }
                // A tuple's fields have no names, and `_` only says that an enum has other values.
                // Zig parses a union's `idle` as a tuple's `u8`, so only a struct's are left out.
                if (std.mem.eql(u8, symbol.name, "_") or (container == .structure and field.ast.tuple_like)) {
                    continue;
                }
                _ = try self.addSymbol(symbol);
            }
        }
    }

    /// Adds a symbol, and what the container it declares holds.
    ///
    /// - `self`: The collector.
    /// - `symbol`: The symbol.
    /// - `value`: The container, or any other value, which holds nothing.
    /// - Returns: `error.OutOfMemory`.
    fn addWithMembers(self: *Self, symbol: mod.Symbol, value: ?std.zig.Ast.Node.Index) !void {
        const index = try self.addSymbol(symbol);
        const node = value orelse return;
        const tree = &self.files.items[symbol.file].tree;
        if (tree.nodeTag(node) == .error_set_decl) {
            return self.addErrors(index, node);
        }
        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        const container = tree.fullContainerDecl(&buffer, node) orelse return;
        const members = try self.addScope(symbol.scope, symbol.file, index);
        self.symbols.items[index].members = members;
        try self.addMembers(symbol.file, container.ast.members, Self.containerKind(tree, container), members, index, symbol.is_pub);
    }

    /// Adds the errors of an error set.
    ///
    /// - `self`: The collector.
    /// - `owner`: The error set.
    /// - `node`: The `error{…}`.
    /// - Returns: `error.OutOfMemory`.
    fn addErrors(self: *Self, owner: usize, node: std.zig.Ast.Node.Index) !void {
        const set = self.symbols.items[owner];
        const tree = &self.files.items[set.file].tree;
        const members = try self.addScope(set.scope, set.file, owner);
        self.symbols.items[owner].members = members;
        for (tree.firstToken(node) + 1..tree.lastToken(node)) |token| {
            if (tree.tokenTag(@intCast(token)) != .identifier) {
                continue;
            }
            _ = try self.addSymbol(mod.Symbol{
                .kind = .errorCase,
                .name = Self.nameOf(tree, @intCast(token)),
                .file = set.file,
                .token = @intCast(token),
                .scope = members,
                .parent = owner,
                .is_pub = set.is_pub,
            });
        }
    }

    /// Returns what a function is, from where it is and its first parameter.
    ///
    /// - `self`: The collector.
    /// - `tree`: The file's tree.
    /// - `proto`: The function.
    /// - `scope`: The scope it is declared in.
    /// - Returns: A function, or an instance or static method.
    fn functionKind(self: *const Self, tree: *const std.zig.Ast, proto: std.zig.Ast.full.FnProto, scope: usize) mod.SymbolKind {
        const owner = self.scopes.items[scope].owner orelse return .function;
        var params = proto.iterate(tree);
        const first = params.next() orelse return .staticMethod;
        if (first.name_token) |token| {
            if (std.mem.eql(u8, tree.tokenSlice(token), "self")) {
                return .instanceMethod;
            }
        }
        const source = tree.getNodeSource(first.type_expr orelse return .staticMethod);
        // Past a pointer's `const`.
        const start = if (std.mem.findScalarLast(u8, source, ' ')) |at| at + 1 else 0;
        const type_name = std.mem.trimStart(u8, source[start..], "*?");
        const is_own = std.mem.eql(u8, type_name, "Self") or std.mem.eql(u8, type_name, self.symbols.items[owner].name);
        return if (is_own) .instanceMethod else .staticMethod;
    }

    /// Returns what a `const` is, from its value.
    ///
    /// - `tree`: The file's tree.
    /// - `value`: The value; null for an `extern`.
    /// - `name`: The constant's name.
    /// - Returns: The kind of type it declares; an alias when only its name says it is a type.
    fn valueKind(tree: *const std.zig.Ast, value: ?std.zig.Ast.Node.Index, name: []const u8) mod.SymbolKind {
        const node = value orelse return .constant;
        switch (tree.nodeTag(node)) {
            .error_set_decl, .merge_error_sets => return .errorSet,
            else => {},
        }
        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        if (tree.fullContainerDecl(&buffer, node)) |container| {
            return Self.containerKind(tree, container);
        }
        // A type's name is PascalCase (C.2), which is all syntax tells of `std.ArrayList(u8)`.
        const is_pascal = name.len > 0 and std.ascii.isUpper(name[0]) and std.mem.findScalar(u8, name, '_') == null;
        return if (is_pascal) .typeAlias else .constant;
    }

    /// Returns what a container is, from its keyword.
    ///
    /// - `tree`: The file's tree.
    /// - `container`: The container.
    /// - Returns: An enum, union, opaque type or struct.
    fn containerKind(tree: *const std.zig.Ast, container: std.zig.Ast.full.ContainerDecl) mod.SymbolKind {
        return switch (tree.tokenTag(container.ast.main_token)) {
            .keyword_enum => .enumeration,
            .keyword_union => .unionType,
            .keyword_opaque => .opaqueType,
            else => .structure,
        };
    }

    /// Takes the page from a declaration that only names another: an import, `Self`, a re-export, or a file's logger.
    ///
    /// - `self`: The collector.
    /// - `index`: The symbol.
    /// - `public_only`: Whether a private declaration's comment must stay its own.
    fn settleAlias(self: *Self, index: usize, public_only: bool) void {
        const symbol = &self.symbols.items[index];
        const tree = &self.files.items[symbol.file].tree;
        const declaration = tree.fullVarDecl(symbol.node orelse return) orelse return;
        const value = declaration.ast.init_node.unwrap() orelse return;
        if (std.mem.startsWith(u8, tree.getNodeSource(value), "std.log.scoped(")) {
            symbol.is_listed = false;
            return;
        }
        const target = self.resolveNode(symbol.scope, value, 0);
        const is_call = Self.isBuiltin(tree, value, "@import") or Self.isBuiltin(tree, value, "@This");
        if (is_call or target == .file) {
            symbol.is_listed = false;
        }
        const other = switch (target) {
            .symbol => |found| found,
            else => return,
        };
        const original = &self.symbols.items[other];
        switch (original.kind) {
            .field, .enumCase, .errorCase => return,
            .module => symbol.is_listed = false,
            else => if (std.mem.eql(u8, original.name, symbol.name)) {
                symbol.is_listed = false;
            } else if (symbol.is_listed and original.kind.isType()) {
                symbol.kind = .typeAlias;
            },
        }
        // The first re-export with a comment stands in; `settleAlias` runs in file order, so which one is stable.
        const has_comment = symbol.token > 0 and tree.tokenTag(symbol.token - 1) == .doc_comment;
        const may_lend = has_comment and (symbol.is_pub or !public_only);
        if (!symbol.is_listed and may_lend and original.comment_from == null and other != index) {
            original.comment_from = index;
        }
    }

    /// Unlists every declaration that is not public, and the modules left with none.
    ///
    /// - `self`: The collector.
    fn hidePrivate(self: *Self) void {
        for (self.symbols.items) |*symbol| {
            symbol.is_listed = symbol.is_listed and symbol.is_pub and symbol.kind != .module;
        }
        for (0..self.symbols.items.len) |index| {
            if (!self.symbols.items[index].is_listed) {
                continue;
            }
            var parent = self.symbols.items[index].parent;
            while (parent) |above| {
                const owner = &self.symbols.items[above];
                if (owner.kind == .module) {
                    owner.is_listed = true;
                }
                parent = owner.parent;
            }
        }
    }

    /// Gives each listed symbol its part of a link's path, and indexes the types by name.
    ///
    /// - `self`: The collector.
    /// - Returns: `error.OutOfMemory`.
    fn addLinks(self: *Self) !void {
        var names: std.StringHashMapUnmanaged(usize) = .empty;
        var kinds: std.StringHashMapUnmanaged(usize) = .empty;
        for (self.symbols.items) |symbol| {
            if (!symbol.is_listed) {
                continue;
            }
            const by_name = try names.getOrPutValue(self.arena, try self.siblingKey(symbol, ""), 0);
            by_name.value_ptr.* += 1;
            const by_kind = try kinds.getOrPutValue(self.arena, try self.siblingKey(symbol, self.kindIdentifier(symbol)), 0);
            by_kind.value_ptr.* += 1;
        }
        for (self.symbols.items, 0..) |*symbol, index| {
            if (!symbol.is_listed) {
                continue;
            }
            const kind = self.kindIdentifier(symbol.*);
            if (names.get(try self.siblingKey(symbol.*, "")).? == 1) {
                symbol.link = if (std.zig.isValidId(symbol.name)) symbol.name else null;
            } else if (kinds.get(try self.siblingKey(symbol.*, kind)).? == 1 and std.zig.isValidId(symbol.name)) {
                symbol.link = try self.arena.print("{s}-{s}", .{ symbol.name, kind });
            }
            if (symbol.kind.isType()) {
                const entry = try self.types.getOrPut(self.arena, symbol.name);
                entry.value_ptr.* = if (entry.found_existing) null else index;
            }
        }
    }

    /// Returns a key that symbols with one parent, name and kind share.
    ///
    /// - `self`: The collector.
    /// - `symbol`: The symbol.
    /// - `kind`: Its kind, or empty for any.
    /// - Returns: The key; `error.OutOfMemory`.
    fn siblingKey(self: *const Self, symbol: mod.Symbol, kind: []const u8) ![]const u8 {
        // One past the last index stands for the project.
        return self.arena.print("{d}/{s}/{s}", .{ symbol.parent orelse self.symbols.items.len, symbol.name, kind });
    }

    /// Returns what the rest of a path leads to.
    ///
    /// - `self`: The collector.
    /// - `start`: What the names already taken lead to.
    /// - `names`: The names still to follow.
    /// - Returns: What the last one leads to, through every alias.
    fn resolveRest(self: *const Self, start: mod.SymbolTarget, names: *std.mem.SplitIterator(u8, .scalar)) mod.SymbolTarget {
        var target = start;
        while (names.next()) |name| {
            target = self.resolveMember(target, name, 0);
        }
        return target;
    }

    /// Returns what an expression leads to.
    ///
    /// - `self`: The collector.
    /// - `scope`: The scope it is written in.
    /// - `node`: The expression.
    /// - `depth`: How many aliases led here.
    /// - Returns: What it leads to, through every alias.
    fn resolveNode(self: *const Self, scope: usize, node: std.zig.Ast.Node.Index, depth: usize) mod.SymbolTarget {
        const file = self.scopes.items[scope].file;
        const tree = &self.files.items[file].tree;
        switch (tree.nodeTag(node)) {
            .identifier => return self.resolveName(scope, Self.nameOf(tree, tree.nodeMainToken(node)), depth),
            .field_access => {
                const left, const name = tree.nodeData(node).node_and_token;
                return self.resolveMember(self.resolveNode(scope, left, depth), Self.nameOf(tree, name), depth);
            },
            else => {},
        }
        if (Self.isBuiltin(tree, node, "@This")) {
            return if (self.scopes.items[scope].owner) |owner| mod.SymbolTarget{ .symbol = owner } else mod.SymbolTarget{ .file = file };
        }
        if (Self.isBuiltin(tree, node, "@import")) {
            var buffer: [2]std.zig.Ast.Node.Index = undefined;
            const args = tree.builtinCallParams(&buffer, node) orelse return .unknown;
            if (args.len == 1 and tree.nodeTag(args[0]) == .string_literal) {
                return self.resolveImport(file, std.mem.trim(u8, tree.tokenSlice(tree.nodeMainToken(args[0])), "\""));
            }
        }
        return .unknown;
    }

    /// Returns what a declaration leads to: itself, or what it is an alias of.
    ///
    /// - `self`: The collector.
    /// - `index`: The declaration.
    /// - `depth`: How many aliases led here.
    /// - Returns: What it leads to; an alias of something external leads to itself, unless it is an import.
    fn follow(self: *const Self, index: usize, depth: usize) mod.SymbolTarget {
        const symbol = self.symbols.items[index];
        const itself = mod.SymbolTarget{ .symbol = index };
        const tree = &self.files.items[symbol.file].tree;
        const declaration = tree.fullVarDecl(symbol.node orelse return itself) orelse return itself;
        const value = declaration.ast.init_node.unwrap() orelse return itself;
        if (depth >= max_depth) {
            return itself;
        }
        const target = self.resolveNode(symbol.scope, value, depth + 1);
        return switch (target) {
            .unknown => itself,
            .external => if (Self.isBuiltin(tree, value, "@import")) target else itself,
            .file => target,
            .symbol => |other| switch (self.symbols.items[other].kind) {
                // `const fallback = Mode.fast` is a constant of its own.
                .field, .enumCase, .errorCase => itself,
                // An alias under another name has a page, which its readers look for.
                else => if (std.mem.eql(u8, self.symbols.items[other].name, symbol.name) or !self.keepsPage(tree, value, other)) target else itself,
            },
        };
    }

    /// Reports whether an alias under another name has a page of its own.
    ///
    /// - `self`: The collector.
    /// - `tree`: The alias's file's tree.
    /// - `value`: The alias's value.
    /// - `other`: What it is an alias of.
    /// - Returns: `false` for an import, `Self` and a module's name.
    fn keepsPage(self: *const Self, tree: *const std.zig.Ast, value: std.zig.Ast.Node.Index, other: usize) bool {
        return !Self.isBuiltin(tree, value, "@This") and !Self.isBuiltin(tree, value, "@import") and self.symbols.items[other].kind != .module;
    }

    /// Returns what an `@import` names.
    ///
    /// - `self`: The collector.
    /// - `file`: The file it is in.
    /// - `name`: The import's argument.
    /// - Returns: The module or file; external for a package, and a file outside the source directory.
    fn resolveImport(self: *const Self, file: usize, name: []const u8) mod.SymbolTarget {
        if (!std.mem.endsWith(u8, name, ".zig")) {
            return .external;
        }
        const from = self.files.items[file].path;
        const dir = from[0 .. std.mem.findScalarLast(u8, from, '/') orelse 0];
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        // One that leaves the source directory keeps its `..`, which no file there has.
        const path = std.Io.Dir.path.resolveAllocPosix(fixed.allocator(), &.{ dir, name }) catch return .external;
        const found = self.paths.get(path) orelse return .external;
        if (self.scopes.items[self.files.items[found].scope].owner) |owner| {
            return mod.SymbolTarget{ .symbol = owner };
        }
        // Only a barrel stands for its module; any other file there is just a file.
        if (self.files.items[found].owner) |owner| {
            if (self.symbols.items[owner].file == found) {
                return mod.SymbolTarget{ .symbol = owner };
            }
        }
        return mod.SymbolTarget{ .file = found };
    }

    /// Returns the `///` lines above a token.
    ///
    /// - `self`: The collector.
    /// - `file`: The file.
    /// - `token`: The declaration's first token.
    /// - Returns: The lines, without their slashes; `error.OutOfMemory`.
    fn commentAbove(self: *const Self, file: usize, token: std.zig.Ast.TokenIndex) ![]const []const u8 {
        const tree = &self.files.items[file].tree;
        var first = token;
        while (first > 0 and tree.tokenTag(first - 1) == .doc_comment) {
            first -= 1;
        }
        var lines: std.ArrayList([]const u8) = .empty;
        for (first..token) |at| {
            try lines.append(self.arena, Self.stripSlashes(tree.tokenSlice(@intCast(at))));
        }
        return lines.items;
    }

    /// Returns a comment line's text.
    ///
    /// - `line`: The line, from its slashes.
    /// - Returns: What follows `///` or `//!` and one space.
    fn stripSlashes(line: []const u8) []const u8 {
        const text = std.mem.trimEnd(u8, line["///".len..], " \t\r");
        return if (std.mem.startsWith(u8, text, " ")) text[1..] else text;
    }

    /// Reports whether an expression is a call of a builtin.
    ///
    /// - `tree`: The file's tree.
    /// - `node`: The expression.
    /// - `name`: The builtin, with its `@`.
    /// - Returns: `true` when it is.
    fn isBuiltin(tree: *const std.zig.Ast, node: std.zig.Ast.Node.Index, name: []const u8) bool {
        return switch (tree.nodeTag(node)) {
            .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), name),
            else => false,
        };
    }
};

// -----------------------------------------------------------------------------
// Unit Tests

/// Collectors over sources given as text, for the tests.
const TestCollector = struct {
    const Self = @This();

    /// A project with a module, a module inside it, a re-export at each level, and private and test-only code.
    const nested = [_][2][:0]const u8{
        .{ "module.zig", "//! The project.\npub const net = @import(\"net/module.zig\");\npub const Client = net.Client;\npub const Renamed = net.Client;\n" },
        .{ "net/module.zig", "pub const Client = @import(\"client.zig\").Client;\n/// The wire format.\npub const wire = @import(\"wire/module.zig\");\n" },
        .{
            "net/client.zig",
            \\const std = @import("std");
            \\const log = std.log.scoped(.client);
            \\const mod = @import("module.zig");
            \\const Buffer = std.ArrayList(u8);
            \\const Hidden = struct {
            \\    pub fn inside() void {}
            \\};
            \\/// Talks.
            \\pub const Client = struct {
            \\    const Self = @This();
            \\    frame: mod.wire.Frame,
            \\    pub fn init() Self {}
            \\    fn send(self: *Self) void {}
            \\};
            \\// Unit Tests
            \\const TestThing = struct {};
        },
        .{ "net/wire/module.zig", "pub const Frame = @import(\"frame.zig\").Frame;\npub const Failure = error{ Short, Long };\npub fn Ring(comptime T: type) type {\n    return struct {\n        items: []T,\n    };\n}\n" },
        .{ "net/wire/frame.zig", "pub const Frame = enum(u8) { data, close = 8, _ };\n" },
    };

    /// Returns a finished collector over sources.
    ///
    /// - `arena`: Owns it.
    /// - `sources`: Each file's path and contents.
    /// - `public_only`: Whether to list public declarations alone.
    /// - Returns: The collector; `error.OutOfMemory`.
    fn collect(arena: std.mem.Allocator, sources: []const [2][:0]const u8, public_only: bool) !SymbolCollector {
        var collector = SymbolCollector.init(arena, "proj");
        for (sources) |source| {
            try collector.addSource(source[0], source[1]);
        }
        try collector.finish(public_only);
        return collector;
    }

    /// Returns every listed symbol's link path and kind, sorted, one to a line.
    ///
    /// - `collector`: The collector.
    /// - Returns: The text; `error.OutOfMemory`.
    fn listing(collector: *const SymbolCollector) ![]const u8 {
        var lines: std.ArrayList([]const u8) = .empty;
        for (collector.symbols.items, 0..) |symbol, index| {
            if (symbol.is_listed) {
                const path = try collector.linkPath(index) orelse "(none)";
                try lines.append(collector.arena, try collector.arena.print("{s} {t}", .{ path, symbol.kind }));
            }
        }
        std.mem.sort([]const u8, lines.items, {}, SymbolCollector.isBefore);
        return std.mem.join(collector.arena, "\n", lines.items);
    }
};

test "each declaration is listed once, in the module that defines it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &TestCollector.nested, false);
    try std.testing.expectEqualStrings(
        \\proj/Renamed typeAlias
        \\proj/net module
        \\proj/net/Buffer typeAlias
        \\proj/net/Client structure
        \\proj/net/Client/frame field
        \\proj/net/Client/init staticMethod
        \\proj/net/Client/send instanceMethod
        \\proj/net/Hidden structure
        \\proj/net/Hidden/inside staticMethod
        \\proj/net/wire module
        \\proj/net/wire/Failure errorSet
        \\proj/net/wire/Failure/Long errorCase
        \\proj/net/wire/Failure/Short errorCase
        \\proj/net/wire/Frame enumeration
        \\proj/net/wire/Frame/close enumCase
        \\proj/net/wire/Frame/data enumCase
        \\proj/net/wire/Ring typeFunction
        \\proj/net/wire/Ring/items field
    , try TestCollector.listing(&collector));
}

test "a public listing leaves out what is private, and public members of private types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &TestCollector.nested, true);
    const listing = try TestCollector.listing(&collector);
    for ([_][]const u8{ "Hidden", "inside", "send", "Buffer" }) |name| {
        try std.testing.expect(std.mem.find(u8, listing, name) == null);
    }
    try std.testing.expect(std.mem.find(u8, listing, "proj/net/Client/init") != null);
}

test "names resolve through barrels, and a module without a header takes its re-export's comment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &TestCollector.nested, false);
    const client = collector.findType("Client").?;
    const scope = collector.symbols.items[client].members.?;
    try std.testing.expectEqualStrings("proj/net/wire/Frame", (try collector.linkPath(collector.findListed(scope, "mod.wire.Frame").?)).?);
    try std.testing.expectEqual(client, collector.findListed(scope, "Self").?);
    try std.testing.expectEqual(mod.SymbolTarget.external, collector.resolvePath(scope, "std.mem.Allocator"));
    try std.testing.expect(collector.findListed(scope, "Nothing") == null);
    const wire = collector.resolvePath(scope, "mod.wire").symbol;
    try std.testing.expectEqualStrings("The wire format.", (try collector.comment(wire))[0]);
    try std.testing.expectEqualStrings("zig:proj:net/client.zig:Client.init", try collector.identifier(collector.findListed(scope, "init").?));
}

test "siblings that share a name are told apart by kind, and not linked when that is shared too" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &.{
        .{ "a.zig", "fn net() void {}\nconst limit = 1;\n" },
        .{ "b.zig", "const limit = 2;\n" },
        .{ "net/module.zig", "" },
    }, false);
    try std.testing.expectEqualStrings("(none) constant\n(none) constant\nproj/net-func function\nproj/net-namespace module", try TestCollector.listing(&collector));
}

test "a loop of aliases ends, and a file with fields is a struct" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &.{
        .{ "a.zig", "const A = B;\nconst B = A;\npub const Point = @import(\"Point.zig\");\n" },
        .{ "Point.zig", "//! A place.\nx: u8,\n" },
    }, false);
    const point = collector.findType("Point").?;
    try std.testing.expectEqualStrings("A place.", (try collector.comment(point))[0]);
    try std.testing.expect(std.mem.find(u8, try TestCollector.listing(&collector), "proj/Point/x field") != null);
}

test "a union's bare fields and the cases of a type function's enum are listed, and a tuple's types are not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &.{
        .{ "a.zig", "const State = union(enum) { idle, busy: u8 };\nconst Pair = struct { u8, State };\nfn Kind(comptime T: type) type {\n    return enum { first, second, _ };\n}\n" },
    }, false);
    try std.testing.expectEqualStrings(
        \\proj/Kind typeFunction
        \\proj/Kind/first enumCase
        \\proj/Kind/second enumCase
        \\proj/Pair structure
        \\proj/State unionType
        \\proj/State/busy field
        \\proj/State/idle field
    , try TestCollector.listing(&collector));
}

test "a public listing takes a missing comment from a public re-export alone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sources = [_][2][:0]const u8{
        .{ "a.zig", "/// Private.\nconst Client = @import(\"client.zig\").Client;\n/// Private.\nconst Server = @import(\"client.zig\").Server;\n" },
        .{ "b.zig", "/// Public.\npub const Client = @import(\"client.zig\").Client;\n" },
        .{ "client.zig", "pub const Client = struct {};\npub const Server = struct {};\n" },
    };
    const public = try TestCollector.collect(arena.allocator(), &sources, true);
    try std.testing.expectEqualStrings("Public.", (try public.comment(public.findType("Client").?))[0]);
    try std.testing.expectEqual(0, (try public.comment(public.findType("Server").?)).len);
    const all = try TestCollector.collect(arena.allocator(), &sources, false);
    try std.testing.expectEqualStrings("Private.", (try all.comment(all.findType("Client").?))[0]);
}

test "an import's path may hold dots, and one that leaves the source is external" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const collector = try TestCollector.collect(arena.allocator(), &.{
        .{ "a.zig", "pub const Thing = struct {};\n" },
        .{ "net/b.zig", "const same = @import(\"./c.zig\");\nconst above = @import(\"../net/.././a.zig\");\nconst outside = @import(\"../../a.zig\");\n" },
        .{ "net/c.zig", "pub const Other = struct {};\n" },
    }, false);
    const scope = collector.files.items[1].scope;
    try std.testing.expectEqual(collector.findType("Other").?, collector.findListed(scope, "same.Other").?);
    try std.testing.expectEqual(collector.findType("Thing").?, collector.findListed(scope, "above.Thing").?);
    try std.testing.expectEqual(mod.SymbolTarget.external, collector.resolvePath(scope, "outside.Thing"));
}

test "an excluded directory is left out however it is spelled, and one that is not there is reported" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "net/fixtures");
    for ([_][]const u8{ "a.zig", "net/b.zig", "net/fixtures/c.zig" }) |path| {
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "const limit = 1;\n" });
    }
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    for ([_][]const u8{ "net/fixtures", "./net/fixtures/", "net//fixtures" }) |entry| {
        var collector = SymbolCollector.init(arena, "proj");
        try std.testing.expectEqual(null, try collector.readTree(io, root, &.{entry}));
        try std.testing.expectEqual(2, collector.files.items.len);
    }
    // One inside another is out with it.
    var nested = SymbolCollector.init(arena, "proj");
    try std.testing.expectEqual(null, try nested.readTree(io, root, &.{ "net/fixtures", "net" }));
    try std.testing.expectEqual(1, nested.files.items.len);
    for ([_][]const u8{ "fixtures", "net/fixture", "a.zig", "" }) |entry| {
        var collector = SymbolCollector.init(arena, "proj");
        try std.testing.expectEqualStrings(entry, (try collector.readTree(io, root, &.{ "net/fixtures", entry })) orelse "(none)");
        try std.testing.expectEqual(0, collector.files.items.len);
    }
}
