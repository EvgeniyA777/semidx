//! Python frontend.
//!
//! Level 3 ([ADR 015](../../docs/adr/015_add_minimal_python_frontend.md),
//! [ADR 024](../../docs/adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md),
//! [ADR 025](../../docs/adr/025_python_mro_super_typed_receivers_and_reexports.md)):
//! grows only where the grammar exposes a construct with exact evidence, and
//! keeps every ambiguous, dynamic, or out-of-scope construct fail-closed with
//! an explicit `unresolved` reason.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const python_modules = @import("python_modules.zig");
const python_hierarchy = @import("python_hierarchy.zig");
const python_identifiers = @import("python_identifiers.zig");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .python;
pub const Context = python_modules.Context;

/// CPython release on which the frontend's resolution rules were last checked
/// against what the interpreter runs (ADR 026).
pub const pinned_python_version = "3.15.2";

pub const version = std.fmt.comptimePrint("plan-029+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .python,
    .producer = .{ .name = "frontend.python", .version = version },
    .entity_roles = &.{ "function", "class", "method" },
    .relationship_kinds = &.{ .defines, .calls, .references },
    .coverage_note = "`def`, `async def`, and `class` statements directly in " ++
        "the module, and direct `def`/`async def` methods in top-level " ++
        "classes; `.py` (runtime) and `.pyi` (type evidence) plus PEP 420 " ++
        "namespace packages; module-level and `if TYPE_CHECKING:` imports " ++
        "(including relative imports and explicit `__init__.py` re-exports " ++
        "with static `__all__`) via `python_modules`; C3 MRO for type " ++
        "evidence via `python_hierarchy` (recognizing stdlib `Protocol`, `ABC`, and " ++
        "`Generic[T]`); `TypeAlias` (`type X = ...`), " ++
        "type-annotation, base-class, and decorator `REFERENCES`; module-level " ++
        "`CALLS` (`file`); and unshadowed stdlib decorators. Every ambiguous, " ++
        "shadowed, wildcard-imported, or dynamic target, and every method call, stays " ++
        "unresolved with an explicit reason.",
};

const max_reported_kinds: usize = 16;
const Placement = enum { top_level, class_member, function_body };

const Uncovered = struct {
    const Entry = struct { kind: []const u8, placement: Placement, count: u32 };

    entries: [max_reported_kinds]Entry = undefined,
    len: usize = 0,
    overflow: u32 = 0,

    fn note(self: *Uncovered, kind: []const u8, placement: Placement) void {
        for (self.entries[0..self.len]) |*entry| {
            if (entry.placement == placement and std.mem.eql(u8, entry.kind, kind)) {
                entry.count += 1;
                return;
            }
        }
        if (self.len == max_reported_kinds) {
            self.overflow += 1;
            return;
        }
        self.entries[self.len] = .{ .kind = kind, .placement = placement, .count = 1 };
        self.len += 1;
    }

    fn report(self: *const Uncovered, builder: *contract.BatchBuilder) !void {
        for (self.entries[0..self.len]) |entry| {
            try builder.addDiagnostic(.unsupported_construct, switch (entry.placement) {
                .top_level => try builder.print(
                    "{d} module-level `{s}` outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .class_member => try builder.print(
                    "{d} `{s}` in the body of a top-level class, outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .function_body => try builder.print(
                    "{d} `{s}` inside a function or method body, whose calls were not analyzed",
                    .{ entry.count, entry.kind },
                ),
            });
        }
        if (self.overflow > 0) {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "{d} further constructs of other kinds outside this frontend's coverage",
                .{self.overflow},
            ));
        }
    }
};

const Statement = struct {
    outer: ts.Node,
    definition: ts.Node,
    decorated: bool,
    is_class: bool,
};

const MethodKind = python_hierarchy.MethodKind;
const ClassId = python_hierarchy.ClassId;

/// `x.m()`, `C.m()`, and `super().m()` select a function from the receiver's
/// runtime class and attributes. ADR 025 records why they carry no target.
const dynamic_dispatch = "dynamic dispatch: the target depends on the receiver's runtime class and attributes, which source evidence does not establish";

const contested_member = "a submodule of this package has the same name, so the name is rebound when that submodule is imported";

const star_import = "the unit has a `from ... import *`, which can bind any module-level name";
const changeable_identifier = "the unit has an identifier that Unicode normalization may change, so it may be another spelling of any name";

const LocalClass = struct {
    name: []const u8,
    index: u32,
    statement: Statement,
    inherits_generic: bool,
    bases_closed: bool,
    bases: std.ArrayList(ClassId) = .empty,
    methods: std.ArrayList([]const u8) = .empty,
    shadowed_members: std.ArrayList([]const u8) = .empty,

    fn deinit(self: *LocalClass, gpa: Allocator) void {
        self.bases.deinit(gpa);
        self.methods.deinit(gpa);
        self.shadowed_members.deinit(gpa);
    }
};

const Binding = union(enum) {
    definition: u32,
    decorated,
    imported_module: struct {
        module_name: []const u8,
        dotted_target: ?[]const u8 = null,
    },
    imported_symbol: struct {
        module_name: []const u8,
        symbol_name: []const u8,
    },
    imported_from_package: struct {
        package_name: []const u8,
        member_name: []const u8,
        submodule_name: []const u8,
    },
    invalid_relative_import,
    /// A package initializer binds the name of an indexed submodule.
    contested,
    other,
};

const ModuleBinding = struct {
    name: []const u8,
    binding: Binding,
    type_only: bool = false,
};

const TypeAliasEntry = struct {
    name: []const u8,
    target: ts.Node,
    /// Written `type X = ...` without parameters, so `X[int]` raises.
    is_statement: bool,
};

const DecoratedItem = struct {
    entity_index: u32,
    outer: ts.Node,
    class: ?ts.Node = null,
    class_name: ?[]const u8 = null,
};

const ModuleScope = struct {
    source: []const u8,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    type_aliases: []const TypeAliasEntry,
    /// Why the unit may bind names that `bindings` lacks, or null.
    open_names: ?[]const u8,
    /// The analyzed unit is a `.pyi` stub, so its bases and decorators describe
    /// types and resolve through type evidence.
    is_stub: bool,
    context: Context,
    classes: []const LocalClass,
    local_nodes: []const python_hierarchy.ClassNode,
    declared_providers: *std.ArrayList(model.SourceUnitId),
    gpa: Allocator,
    /// The class whose body lexically contains the analyzed code.
    class_name: ?[]const u8 = null,
    /// Names the scopes between the analyzed code and the module bind, in
    /// runtime spelling. They hide the module-level bindings.
    locals: []const []const u8 = &.{},

    /// The module seen from inside `class_name` (or no class), where `written`
    /// names are bound closer than the module.
    fn within(
        self: ModuleScope,
        builder: *contract.BatchBuilder,
        class_name: ?[]const u8,
        written: []const []const u8,
    ) !ModuleScope {
        var scoped = self;
        scoped.class_name = class_name;
        scoped.locals = try runtimeSpellings(builder.allocator(), class_name, written);
        return scoped;
    }

    fn known(self: ModuleScope) KnownNames {
        return .{
            .source = self.source,
            .bindings = self.bindings,
            .binding_counts = self.binding_counts,
            .open = self.open_names != null,
            .context = self.context,
            .class_name = self.class_name,
            .locals = self.locals,
        };
    }

    fn runtimeName(self: ModuleScope, builder: *contract.BatchBuilder, name: []const u8) ![]const u8 {
        return runtimeSpelling(builder.allocator(), self.class_name, name);
    }

    /// `a.b.c` as CPython reads it, with every segment in runtime spelling.
    fn runtimeDotted(self: ModuleScope, builder: *contract.BatchBuilder, dotted: []const u8) ![]const u8 {
        if (self.class_name == null) return dotted;
        var out: []const u8 = "";
        var segments = std.mem.splitScalar(u8, dotted, '.');
        while (segments.next()) |segment| {
            out = try builder.print("{s}{s}{s}", .{ out, if (out.len == 0) "" else ".", try self.runtimeName(builder, segment) });
        }
        return out;
    }

    fn ensureProviderDependency(
        self: ModuleScope,
        builder: *contract.BatchBuilder,
        provider: model.SourceUnitId,
    ) !void {
        if (provider == builder.unit) return;
        for (self.declared_providers.items) |existing| {
            if (existing == provider) return;
        }
        try self.declared_providers.append(self.gpa, provider);
        try builder.addDependency(provider, "python cross-unit module export inspection");
    }

    fn findLocalClassByIndex(self: ModuleScope, class_index: u32) ?*const LocalClass {
        for (self.classes) |*c| {
            if (c.index == class_index) return c;
        }
        return null;
    }
};

/// Answers whether an expression means a name of the standard library or a
/// builtin, read from one scope. Every construct that gets a meaning of its own
/// from such a name asks here, so each of them sees the bindings closer than the
/// module.
const KnownNames = struct {
    source: []const u8,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    /// The unit may bind names that `bindings` lacks.
    open: bool,
    context: Context,
    class_name: ?[]const u8 = null,
    /// In runtime spelling, as in `ModuleScope.locals`.
    locals: []const []const u8 = &.{},

    /// Whether the scope reads the module's or a builtin `name`. A private name in
    /// a class body is read under another spelling, so it never counts.
    fn readsModule(self: KnownNames, name: []const u8) bool {
        if (self.open or sliceContainsName(self.locals, name) or sliceContainsName(self.context.contested, name)) return false;
        return self.class_name == null or !isPrivateName(name);
    }

    fn uniqueBinding(self: KnownNames, name: []const u8) ?Binding {
        if (!self.readsModule(name) or (self.binding_counts.get(name) orelse 0) != 1) return null;
        for (self.bindings) |b| {
            if (std.mem.eql(u8, b.name, name)) return b.binding;
        }
        return null;
    }

    /// An indexed module of the same name is not the standard library's.
    fn isStdlib(self: KnownNames, module_name: []const u8) bool {
        for ([_]python_modules.LookupMode{ .runtime, .type }) |mode| {
            if (self.context.lookup(mode, module_name)) |found| {
                if (found != .missing) return false;
            }
        }
        return true;
    }

    /// Whether `expr` is `symbol` imported from `module_name`, or an attribute of
    /// that imported module.
    fn isStdlibSymbol(self: KnownNames, expr: ts.Node, module_name: []const u8, symbol: []const u8) bool {
        const kind = expr.kind();
        if (std.mem.eql(u8, kind, "identifier")) {
            const binding = self.uniqueBinding(expr.text(self.source)) orelse return false;
            return switch (binding) {
                .imported_from_package => |imp| std.mem.eql(u8, imp.package_name, module_name) and
                    std.mem.eql(u8, imp.member_name, symbol) and self.isStdlib(module_name),
                else => false,
            };
        }
        if (!std.mem.eql(u8, kind, "attribute")) return false;
        const obj = expr.childByFieldName("object") orelse return false;
        const attr = expr.childByFieldName("attribute") orelse return false;
        if (!std.mem.eql(u8, obj.kind(), "identifier") or !std.mem.eql(u8, attr.text(self.source), symbol)) return false;
        const binding = self.uniqueBinding(obj.text(self.source)) orelse return false;
        return switch (binding) {
            .imported_module => |imp| std.mem.eql(u8, imp.module_name, module_name) and self.isStdlib(module_name),
            else => false,
        };
    }

    fn isBuiltin(self: KnownNames, expr: ts.Node, name: []const u8) bool {
        return std.mem.eql(u8, expr.kind(), "identifier") and std.mem.eql(u8, expr.text(self.source), name) and
            self.readsModule(name) and !self.binding_counts.contains(name);
    }
};

fn isPrivateName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "__") and !std.mem.endsWith(u8, name, "__");
}

/// The name CPython uses for an identifier or attribute written in a class
/// body: a private name (`__f`) inside class `C` is `_C__f`.
fn runtimeSpelling(allocator: Allocator, class_name: ?[]const u8, name: []const u8) Allocator.Error![]const u8 {
    const class = std.mem.trimStart(u8, class_name orelse return name, "_");
    if (class.len == 0 or !isPrivateName(name)) return name;
    return std.fmt.allocPrint(allocator, "_{s}{s}", .{ class, name });
}

fn runtimeSpellings(allocator: Allocator, class_name: ?[]const u8, written: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try allocator.alloc([]const u8, written.len);
    for (written, out) |name, *slot| slot.* = try runtimeSpelling(allocator, class_name, name);
    return out;
}

const Body = struct {
    index: u32,
    definition: ts.Node,
    class: ?ts.Node = null,
    class_name: ?[]const u8 = null,
};

fn resolveRelativeModule(
    allocator: Allocator,
    current_mod: ?python_modules.ModulePath,
    dots: usize,
    tail: ?[]const u8,
) Allocator.Error!?[]u8 {
    const cur = current_mod orelse return null;
    if (dots == 0) return null;

    var pkg_segments: std.ArrayList([]const u8) = .empty;
    defer pkg_segments.deinit(allocator);
    var it = std.mem.splitScalar(u8, cur.name, '.');
    while (it.next()) |seg| {
        try pkg_segments.append(allocator, seg);
    }
    if (!cur.is_package) {
        if (pkg_segments.items.len == 0) return null;
        _ = pkg_segments.pop();
    }

    const ascents = dots - 1;
    if (ascents > pkg_segments.items.len) return null;
    const kept = pkg_segments.items[0 .. pkg_segments.items.len - ascents];

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (kept, 0..) |seg, i| {
        if (i > 0) try out.append(allocator, '.');
        try out.appendSlice(allocator, seg);
    }
    if (tail) |t| {
        if (t.len > 0) {
            if (out.items.len > 0) try out.append(allocator, '.');
            try out.appendSlice(allocator, t);
        }
    }
    if (out.items.len == 0) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

fn parseRelativeImport(
    source: []const u8,
    rel_node: ts.Node,
) struct { dots: usize, tail: ?[]const u8 } {
    var dots: usize = 0;
    var tail: ?[]const u8 = null;
    var children = rel_node.namedChildren();
    while (children.next()) |child| {
        const kind = child.kind();
        if (std.mem.eql(u8, kind, "import_prefix")) {
            dots = child.text(source).len;
        } else if (std.mem.eql(u8, kind, "dotted_name")) {
            tail = child.text(source);
        }
    }
    return .{ .dots = dots, .tail = tail };
}

fn appendUniqueString(
    allocator: Allocator,
    list: *std.ArrayList([]const u8),
    value: []const u8,
) Allocator.Error!void {
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, value)) return;
    }
    const dup = try allocator.dupe(u8, value);
    errdefer allocator.free(dup);
    try list.append(allocator, dup);
}

/// Extracts static `__all__` and explicit `from ... import` re-exports from a
/// parsed `.py` unit for `python_modules.Modules.noteSurface`.
pub fn extractModuleSurface(
    gpa: Allocator,
    root: ts.Node,
    source: []const u8,
    unit_path: []const u8,
) Allocator.Error!python_modules.ModuleSurface {
    if (root.hasError()) return .{ .open_names = true, .unparsed = true };
    const current_mod = try python_modules.moduleNameForPath(gpa, unit_path);
    defer if (current_mod) |m| gpa.free(m.name);

    var spellings = std.heap.ArenaAllocator.init(gpa);
    defer spellings.deinit();
    var unit_wide: std.ArrayList([]const u8) = .empty;
    defer unit_wide.deinit(gpa);
    if (try collectUnitWideBindings(gpa, spellings.allocator(), source, root, &unit_wide) != null) return .{ .open_names = true };

    // Detect `__all__` assignments and mutations.
    var all_assign_count: u32 = 0;
    var all_dynamic = false;
    var static_all: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (static_all.items) |s| gpa.free(s);
        static_all.deinit(gpa);
    }

    var reexports: std.ArrayList(python_modules.Reexport) = .empty;
    errdefer {
        for (reexports.items) |r| {
            gpa.free(r.local_name);
            gpa.free(r.target_module);
            gpa.free(r.target_name);
        }
        reexports.deinit(gpa);
    }

    var explicit_submodules: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (explicit_submodules.items) |es| gpa.free(es);
        explicit_submodules.deinit(gpa);
    }

    // Count all module-level bindings per name so re-exports bound more than
    // once (duplicate imports, reassignments, or definition + import) fail closed.
    var surface_counts: std.StringHashMapUnmanaged(u32) = .empty;
    defer surface_counts.deinit(gpa);
    for (unit_wide.items) |n| {
        const gop = try surface_counts.getOrPut(gpa, n);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
    }
    {
        var tmp_names: std.ArrayList([]const u8) = .empty;
        defer tmp_names.deinit(gpa);
        var count_stmts = root.namedChildren();
        while (count_stmts.next()) |node| {
            if (carriesNothing(node)) continue;
            if (statementOf(node)) |stmt| {
                if (stmt.definition.childByFieldName("name")) |n| {
                    const gop = try surface_counts.getOrPut(gpa, n.text(source));
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            } else {
                tmp_names.clearRetainingCapacity();
                try collectBindings(gpa, source, node, .module, &tmp_names);
                for (tmp_names.items) |n| {
                    const gop = try surface_counts.getOrPut(gpa, n);
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            }
        }
    }

    var stmts = root.namedChildren();
    while (stmts.next()) |node| {
        const kind = node.kind();
        if (std.mem.eql(u8, kind, "expression_statement") and node.namedChildCount() == 1) {
            const expr = node.namedChild(0).?;
            const ekind = expr.kind();
            if (std.mem.eql(u8, ekind, "assignment")) {
                if (expr.childByFieldName("left")) |left| {
                    if (std.mem.eql(u8, left.kind(), "identifier") and std.mem.eql(u8, left.text(source), "__all__")) {
                        all_assign_count += 1;
                        if (all_assign_count > 1) {
                            all_dynamic = true;
                        } else if (expr.childByFieldName("right")) |right| {
                            if (!try extractStaticStringSeq(gpa, source, right, &static_all)) {
                                all_dynamic = true;
                            }
                        } else {
                            all_dynamic = true;
                        }
                    }
                }
            } else if (std.mem.eql(u8, ekind, "augmented_assignment")) {
                if (expr.childByFieldName("left")) |left| {
                    if (std.mem.eql(u8, left.text(source), "__all__")) all_dynamic = true;
                }
            } else if (std.mem.eql(u8, ekind, "call")) {
                if (expr.childByFieldName("function")) |fn_node| {
                    if (std.mem.eql(u8, fn_node.kind(), "attribute")) {
                        if (fn_node.childByFieldName("object")) |obj| {
                            if (std.mem.eql(u8, obj.text(source), "__all__")) all_dynamic = true;
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, kind, "import_from_statement")) {
            const mod_node = node.childByFieldName("module_name") orelse continue;
            const mod_kind = mod_node.kind();
            var resolved_base: ?[]u8 = null;
            defer if (resolved_base) |b| gpa.free(b);
            if (std.mem.eql(u8, mod_kind, "dotted_name")) {
                resolved_base = try gpa.dupe(u8, mod_node.text(source));
            } else if (std.mem.eql(u8, mod_kind, "relative_import")) {
                const rel = parseRelativeImport(source, mod_node);
                resolved_base = try resolveRelativeModule(gpa, current_mod, rel.dots, rel.tail);
            }
            const base = resolved_base orelse continue;

            var children = node.namedChildren();
            while (children.next()) |child| {
                if (child.startByte() == mod_node.startByte() and child.endByte() == mod_node.endByte()) continue;
                const ckind = child.kind();
                var orig: ?[]const u8 = null;
                var local: ?[]const u8 = null;
                if (std.mem.eql(u8, ckind, "dotted_name")) {
                    orig = child.text(source);
                    local = orig;
                } else if (std.mem.eql(u8, ckind, "aliased_import")) {
                    if (child.childByFieldName("name")) |n| orig = n.text(source);
                    if (child.childByFieldName("alias")) |a| local = a.text(source);
                }
                if (orig != null and local != null) {
                    // Fail closed if `local` is bound more than once in this module.
                    if ((surface_counts.get(local.?) orelse 0) != 1) continue;
                    // In a package `__init__.py` / `__init__.pyi`, `from . import sub`
                    // or `from <pkg> import sub` (same local & orig name, single binding)
                    // explicitly binds the submodule rather than shadowing it.
                    if (current_mod != null and current_mod.?.is_package and
                        std.mem.eql(u8, base, current_mod.?.name))
                    {
                        if (std.mem.eql(u8, local.?, orig.?)) {
                            try appendUniqueString(gpa, &explicit_submodules, local.?);
                        }
                        continue;
                    }
                    const ln = try gpa.dupe(u8, local.?);
                    errdefer gpa.free(ln);
                    const tm = try gpa.dupe(u8, base);
                    errdefer gpa.free(tm);
                    const tn = try gpa.dupe(u8, orig.?);
                    errdefer gpa.free(tn);
                    try reexports.append(gpa, .{
                        .local_name = ln,
                        .target_module = tm,
                        .target_name = tn,
                    });
                }
            }
        }
    }

    var bound_names: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (bound_names.items) |bn| gpa.free(bn);
        bound_names.deinit(gpa);
    }
    var kit = surface_counts.keyIterator();
    while (kit.next()) |key| {
        const dup = try gpa.dupe(u8, key.*);
        errdefer gpa.free(dup);
        try bound_names.append(gpa, dup);
    }

    const reexports_slice = try reexports.toOwnedSlice(gpa);
    errdefer {
        for (reexports_slice) |r| {
            gpa.free(r.local_name);
            gpa.free(r.target_module);
            gpa.free(r.target_name);
        }
        gpa.free(reexports_slice);
    }
    const bound_slice = try bound_names.toOwnedSlice(gpa);
    errdefer {
        for (bound_slice) |bn| gpa.free(bn);
        gpa.free(bound_slice);
    }
    const explicit_slice = try explicit_submodules.toOwnedSlice(gpa);
    errdefer {
        for (explicit_slice) |es| gpa.free(es);
        gpa.free(explicit_slice);
    }
    const all_filter: python_modules.AllFilter = if (all_dynamic) blk: {
        for (static_all.items) |s| gpa.free(s);
        static_all.deinit(gpa);
        break :blk .dynamic;
    } else if (all_assign_count == 1)
        .{ .static = try static_all.toOwnedSlice(gpa) }
    else blk: {
        static_all.deinit(gpa);
        break :blk .none;
    };

    return .{
        .all_filter = all_filter,
        .reexports = reexports_slice,
        .bound_names = bound_slice,
        .explicit_submodules = explicit_slice,
    };
}

fn extractStaticStringSeq(
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    out: *std.ArrayList([]const u8),
) Allocator.Error!bool {
    const kind = node.kind();
    if (!std.mem.eql(u8, kind, "list") and !std.mem.eql(u8, kind, "tuple")) return false;
    var children = node.namedChildren();
    while (children.next()) |item| {
        if (!std.mem.eql(u8, item.kind(), "string")) return false;
        const raw = item.text(source);
        if (raw.len < 2) return false;
        const quote = raw[0];
        if ((quote != '"' and quote != '\'') or raw[raw.len - 1] != quote) return false;
        const inner = raw[1 .. raw.len - 1];
        const dup = try gpa.dupe(u8, inner);
        errdefer gpa.free(dup);
        try out.append(gpa, dup);
    }
    return true;
}

fn isTypeCheckingIf(source: []const u8, node: ts.Node) bool {
    if (!std.mem.eql(u8, node.kind(), "if_statement")) return false;
    const cond = node.childByFieldName("condition") orelse return false;
    const text = cond.text(source);
    return std.mem.eql(u8, text, "TYPE_CHECKING") or std.mem.eql(u8, text, "typing.TYPE_CHECKING");
}

fn appendModuleAndAncestors(
    allocator: Allocator,
    out: *std.ArrayList([]const u8),
    dotted_name: []const u8,
) Allocator.Error!void {
    if (dotted_name.len == 0) return;
    var i: usize = 0;
    while (i < dotted_name.len) : (i += 1) {
        if (dotted_name[i] == '.' and i > 0) {
            try appendUniqueString(allocator, out, dotted_name[0..i]);
        }
    }
    try appendUniqueString(allocator, out, dotted_name);
}

fn collectImportsForRef(
    allocator: Allocator,
    node: ts.Node,
    source: []const u8,
    current_mod: ?python_modules.ModulePath,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    const kind = node.kind();
    if (std.mem.eql(u8, kind, "import_statement")) {
        var children = node.namedChildren();
        while (children.next()) |child| {
            const ckind = child.kind();
            if (std.mem.eql(u8, ckind, "dotted_name")) {
                const dotted = child.text(source);
                try appendModuleAndAncestors(allocator, out, dotted);
                if (std.mem.indexOfScalar(u8, dotted, '.') == null) continue;
                const key = try python_modules.memberKey(allocator, dotted);
                defer allocator.free(key);
                try appendUniqueString(allocator, out, key);
            } else if (std.mem.eql(u8, ckind, "aliased_import")) {
                if (child.childByFieldName("name")) |name_node| {
                    try appendModuleAndAncestors(allocator, out, name_node.text(source));
                }
            }
        }
    } else if (std.mem.eql(u8, kind, "import_from_statement")) {
        const mod_node = node.childByFieldName("module_name") orelse return;
        const mod_kind = mod_node.kind();
        var resolved_base: ?[]u8 = null;
        defer if (resolved_base) |b| allocator.free(b);

        if (std.mem.eql(u8, mod_kind, "dotted_name")) {
            resolved_base = try allocator.dupe(u8, mod_node.text(source));
        } else if (std.mem.eql(u8, mod_kind, "relative_import")) {
            const rel = parseRelativeImport(source, mod_node);
            resolved_base = try resolveRelativeModule(allocator, current_mod, rel.dots, rel.tail);
        }
        const base = resolved_base orelse return;
        try appendModuleAndAncestors(allocator, out, base);

        var children = node.namedChildren();
        while (children.next()) |child| {
            if (child.startByte() == mod_node.startByte() and child.endByte() == mod_node.endByte()) continue;
            const ckind = child.kind();
            var imported_name: ?[]const u8 = null;
            if (std.mem.eql(u8, ckind, "dotted_name")) {
                imported_name = child.text(source);
            } else if (std.mem.eql(u8, ckind, "aliased_import")) {
                if (child.childByFieldName("name")) |n| imported_name = n.text(source);
            }
            if (imported_name) |iname| {
                const sub = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ base, iname });
                defer allocator.free(sub);
                try appendUniqueString(allocator, out, sub);
            }
        }
    }
}

/// The module names the unit's imports read, and the member key of each
/// `import a.b`, which binds `a` only if `a.b` is there.
pub fn referencedModules(
    allocator: Allocator,
    root: ts.Node,
    source: []const u8,
    unit_path: []const u8,
) Allocator.Error![]const []const u8 {
    if (root.hasError()) return &.{};
    const current_mod = try python_modules.moduleNameForPath(allocator, unit_path);
    defer if (current_mod) |m| allocator.free(m.name);

    var out: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (out.items) |s| allocator.free(s);
        out.deinit(allocator);
    }
    var statements = root.namedChildren();
    while (statements.next()) |node| {
        if (isTypeCheckingIf(source, node)) {
            if (node.childByFieldName("consequence")) |block| {
                var inner = block.namedChildren();
                while (inner.next()) |stmt| {
                    try collectImportsForRef(allocator, stmt, source, current_mod, &out);
                }
            }
            // Also scan `else:` / `elif:` alternatives for runtime imports.
            var children = node.namedChildren();
            while (children.next()) |child| {
                const ckind = child.kind();
                if (std.mem.eql(u8, ckind, "else_clause") or std.mem.eql(u8, ckind, "elif_clause")) {
                    if (child.childByFieldName("body") orelse child.childByFieldName("consequence")) |alt_block| {
                        var inner = alt_block.namedChildren();
                        while (inner.next()) |stmt| {
                            try collectImportsForRef(allocator, stmt, source, current_mod, &out);
                        }
                    }
                }
            }
            continue;
        }
        try collectImportsForRef(allocator, node, source, current_mod, &out);
    }
    return try out.toOwnedSlice(allocator);
}

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
) !void {
    const source = input.unit.bytes;
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(
            .analysis_failed,
            "the source unit does not parse cleanly, so no Python assertions were derived from it",
        );
        return;
    }

    const scope: model.Scope = .{ .unit = input.unit.id };
    const gpa = builder.gpa;
    var uncovered: Uncovered = .{};
    var definitions: usize = 0;

    const current_mod = try python_modules.moduleNameForPath(gpa, input.unit.path);
    defer if (current_mod) |m| gpa.free(m.name);
    const is_stub = std.mem.endsWith(u8, input.unit.path, ".pyi");

    var bindings: std.ArrayList(ModuleBinding) = .empty;
    defer bindings.deinit(gpa);
    var bodies: std.ArrayList(Body) = .empty;
    defer bodies.deinit(gpa);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var module_exec_nodes: std.ArrayList(ts.Node) = .empty;
    defer module_exec_nodes.deinit(gpa);
    var classes: std.ArrayList(LocalClass) = .empty;
    defer {
        for (classes.items) |*c| c.deinit(gpa);
        classes.deinit(gpa);
    }
    var declared_providers: std.ArrayList(model.SourceUnitId) = .empty;
    defer declared_providers.deinit(gpa);
    var type_aliases: std.ArrayList(TypeAliasEntry) = .empty;
    defer type_aliases.deinit(gpa);
    var decorated_items: std.ArrayList(DecoratedItem) = .empty;
    defer decorated_items.deinit(gpa);

    var unit_wide_names: std.ArrayList([]const u8) = .empty;
    defer unit_wide_names.deinit(gpa);
    const open_names = try collectUnitWideBindings(gpa, builder.allocator(), source, root, &unit_wide_names);

    // Pre-pass 1a: collect top-level imports FIRST so `isVerifiedTypeCheckingIf`
    // can verify whether `TYPE_CHECKING` / `typing` actually comes from `typing`.
    var binding_counts: std.StringHashMapUnmanaged(u32) = .empty;
    defer binding_counts.deinit(gpa);
    for (unit_wide_names.items) |n| {
        const gop = try binding_counts.getOrPut(gpa, n);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
    }
    {
        var stmts = root.namedChildren();
        while (stmts.next()) |node| {
            if (carriesNothing(node)) continue;
            const kind = node.kind();
            if (std.mem.eql(u8, kind, "import_statement")) {
                try recordImportStatement(builder, gpa, source, node, &bindings, false);
                names.clearRetainingCapacity();
                try collectBindings(gpa, source, node, .module, &names);
                for (names.items) |n| {
                    const gop = try binding_counts.getOrPut(gpa, n);
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            } else if (std.mem.eql(u8, kind, "import_from_statement")) {
                try recordImportFromStatement(builder, gpa, source, current_mod, node, &bindings, false);
                names.clearRetainingCapacity();
                try collectBindings(gpa, source, node, .module, &names);
                for (names.items) |n| {
                    const gop = try binding_counts.getOrPut(gpa, n);
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            }
        }
    }
    // Pre-pass 1b: collect non-import top-level bindings (so rebindings of
    // `TYPE_CHECKING` / `typing` anywhere in the module are counted before we
    // verify `if TYPE_CHECKING:`!).
    {
        var stmts = root.namedChildren();
        while (stmts.next()) |node| {
            if (carriesNothing(node)) continue;
            const kind = node.kind();
            if (std.mem.eql(u8, kind, "import_statement") or std.mem.eql(u8, kind, "import_from_statement")) continue;
            if (isTypeCheckingIf(source, node)) continue;
            try maybeCollectTypeAlias(gpa, source, node, &type_aliases);
            if (statementOf(node)) |stmt| {
                if (stmt.definition.childByFieldName("name")) |n| {
                    const gop = try binding_counts.getOrPut(gpa, n.text(source));
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            } else {
                names.clearRetainingCapacity();
                try collectBindings(gpa, source, node, .module, &names);
                for (names.items) |n| {
                    const gop = try binding_counts.getOrPut(gpa, n);
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                }
            }
        }
    }
    // Pre-pass 1c: handle `if TYPE_CHECKING:` blocks, verifying `typing.TYPE_CHECKING`
    // and walking `else:` / `elif:` alternatives as runtime code!
    {
        var stmts = root.namedChildren();
        while (stmts.next()) |node| {
            if (carriesNothing(node)) continue;
            if (!isTypeCheckingIf(source, node)) continue;
            if (isVerifiedTypeCheckingIf(source, node, .{ .source = source, .bindings = bindings.items, .binding_counts = &binding_counts, .open = open_names != null, .context = context })) {
                if (node.childByFieldName("consequence")) |block| {
                    var inner = block.namedChildren();
                    while (inner.next()) |stmt| {
                        const skind = stmt.kind();
                        if (std.mem.eql(u8, skind, "import_statement")) {
                            try recordImportStatement(builder, gpa, source, stmt, &bindings, true);
                        } else if (std.mem.eql(u8, skind, "import_from_statement")) {
                            try recordImportFromStatement(builder, gpa, source, current_mod, stmt, &bindings, true);
                        }
                        names.clearRetainingCapacity();
                        try collectBindings(gpa, source, stmt, .module, &names);
                        for (names.items) |n| {
                            const gop = try binding_counts.getOrPut(gpa, n);
                            if (!gop.found_existing) gop.value_ptr.* = 0;
                            gop.value_ptr.* += 1;
                        }
                    }
                }
                // Check whether any `elif_clause` exists: ONLY an `else_clause`
                // directly following `if typing.TYPE_CHECKING:` (with no `elif`)
                // executes unconditionally at runtime. Any `elif` (and any `else`
                // after an `elif`) is conditional and must NOT publish
                // unconditional runtime imports!
                var has_elif = false;
                {
                    var check_it = node.namedChildren();
                    while (check_it.next()) |ch| {
                        if (std.mem.eql(u8, ch.kind(), "elif_clause")) {
                            has_elif = true;
                            break;
                        }
                    }
                }
                var children = node.namedChildren();
                while (children.next()) |child| {
                    const ckind = child.kind();
                    if (!std.mem.eql(u8, ckind, "else_clause") and !std.mem.eql(u8, ckind, "elif_clause")) continue;
                    const alt_block = child.childByFieldName("body") orelse child.childByFieldName("consequence") orelse continue;
                    const unconditional_else = !has_elif and std.mem.eql(u8, ckind, "else_clause");
                    var inner = alt_block.namedChildren();
                    while (inner.next()) |stmt| {
                        if (carriesNothing(stmt)) continue;
                        const skind = stmt.kind();
                        if (unconditional_else and std.mem.eql(u8, skind, "import_statement")) {
                            try recordImportStatement(builder, gpa, source, stmt, &bindings, false);
                        } else if (unconditional_else and std.mem.eql(u8, skind, "import_from_statement")) {
                            try recordImportFromStatement(builder, gpa, source, current_mod, stmt, &bindings, false);
                        } else {
                            names.clearRetainingCapacity();
                            try collectBindings(gpa, source, stmt, .module, &names);
                            for (names.items) |n| try bindings.append(gpa, .{ .name = n, .binding = .other });
                            try module_exec_nodes.append(gpa, stmt);
                        }
                        names.clearRetainingCapacity();
                        try collectBindings(gpa, source, stmt, .module, &names);
                        for (names.items) |n| {
                            const gop = try binding_counts.getOrPut(gpa, n);
                            if (!gop.found_existing) gop.value_ptr.* = 0;
                            gop.value_ptr.* += 1;
                        }
                    }
                }
            } else {
                // Unverified `if TYPE_CHECKING:` — treat the entire `if` as a
                // normal module-level runtime statement.
                names.clearRetainingCapacity();
                try collectBindings(gpa, source, node, .module, &names);
                for (names.items) |n| {
                    const gop = try binding_counts.getOrPut(gpa, n);
                    if (!gop.found_existing) gop.value_ptr.* = 0;
                    gop.value_ptr.* += 1;
                    try bindings.append(gpa, .{ .name = n, .binding = .other });
                }
                try module_exec_nodes.append(gpa, node);
            }
        }
    }

    // Pre-pass 2: emit top-level definitions and direct methods.
    // Note: for `python.bases_closed`, we first record whether class decorators
    // are allowed and check whether all bases resolve in the base-class pass below.
    // Because `BatchBuilder.addEntity` freezes entity labels on creation, we
    // pre-check base-class closure for each top-level class after registering
    // all top-level bindings!
    // Wait: top-level `class` entity indices are needed for `local` bindings, so
    // we collect top-level statements first, check decorator allowlist, emit
    // definitions, and set `bases_closed = "true"` when decorators are allowed
    // and every base expression in `superclasses` is a simple/qualified name
    // that resolves to a covered class (checked against bindings + context).
    // Even simpler: collect all top-level `def`/`class` names first, then emit!
    var statements = root.namedChildren();
    while (statements.next()) |node| {
        if (carriesNothing(node)) continue;
        const kind = node.kind();
        if (std.mem.eql(u8, kind, "import_statement") or
            std.mem.eql(u8, kind, "import_from_statement") or
            isTypeCheckingIf(source, node))
        {
            continue;
        }

        const statement = statementOf(node) orelse {
            names.clearRetainingCapacity();
            try collectBindings(gpa, source, node, .module, &names);
            for (names.items) |name| try bindings.append(gpa, .{ .name = name, .binding = .other });
            try module_exec_nodes.append(gpa, node);
            continue;
        };
        const name_node = statement.definition.childByFieldName("name") orelse {
            uncovered.note(statement.definition.kind(), .top_level);
            continue;
        };
        const name = try builder.dupe(name_node.text(source));

        const known: KnownNames = .{
            .source = source,
            .bindings = bindings.items,
            .binding_counts = &binding_counts,
            .open = open_names != null,
            .context = context,
        };
        const decs_allowed = if (statement.is_class)
            areClassDecoratorsAllowed(known, statement)
        else
            areFunctionDecoratorsAllowed(known, statement);

        const is_exportable = decs_allowed and open_names == null and (binding_counts.get(name) orelse 0) == 1 and
            !sliceContainsName(context.contested, name);
        // A class keyword (`metaclass=`, `__init_subclass__` arguments) leaves no
        // base claim, so other units learn about it only from this label.
        const bases_closed_label = statement.is_class and decs_allowed and !hasClassKeyword(statement.definition);
        // Bases read the class's type parameters before the module.
        names.clearRetainingCapacity();
        if (statement.is_class) try appendTypeParameters(gpa, source, statement.definition, &names);
        var class_known = known;
        class_known.locals = names.items;
        const inherits_generic = statement.is_class and hasDirectGenericBase(class_known, statement.definition);

        var shadowed_list: std.ArrayList([]const u8) = .empty;
        errdefer shadowed_list.deinit(gpa);
        if (statement.is_class) try collectShadowedMembers(gpa, source, statement.definition, &shadowed_list);
        const shadowed_csv = if (shadowed_list.items.len > 0) try joinComma(builder, shadowed_list.items) else "";

        const index = try addDefinition(
            builder,
            scope,
            statement,
            name,
            if (statement.is_class) "class" else "function",
            &.{},
            if (statement.is_class)
                "`class` statement directly in the module of the analyzed source unit"
            else
                "`def` statement directly in the module of the analyzed source unit",
            is_exportable,
            if (statement.is_class) bases_closed_label else null,
            null,
            inherits_generic,
            shadowed_csv,
        );
        try builder.addRelationship(.{
            .kind = .defines,
            .source = .unit_container,
            .target = .{ .local = index },
            .evidence = evidenceOf(builder, statement.outer, name),
            .resolution = .{ .fact = .{
                .method = "declared directly in the module of this source unit",
            } },
        });
        definitions += 1;
        if (statement.decorated) {
            try decorated_items.append(gpa, .{ .entity_index = index, .outer = statement.outer });
        }
        try bindings.append(gpa, .{
            .name = name,
            .binding = if (decs_allowed) .{ .definition = index } else .decorated,
        });

        if (!statement.is_class) {
            try bodies.append(gpa, .{ .index = index, .definition = statement.definition });
            continue;
        }

        var cls: LocalClass = .{
            .name = name,
            .index = index,
            .statement = statement,
            .inherits_generic = inherits_generic,
            .bases_closed = decs_allowed,
            .shadowed_members = shadowed_list,
        };
        // Transfer sole ownership to `cls` so earlier `errdefer`s cannot double-free on OOM.
        shadowed_list = .empty;
        errdefer cls.deinit(gpa);

        names.clearRetainingCapacity();
        try appendClassScopeNames(gpa, source, statement.definition, &names);
        // The class was appended to `bindings` since `known` was taken.
        class_known = known;
        class_known.bindings = bindings.items;
        class_known.class_name = name;
        class_known.locals = try runtimeSpellings(builder.allocator(), name, names.items);

        const path = try builder.dupeSlice(&.{name});
        if (statement.definition.childByFieldName("body")) |class_body| {
            var members = class_body.namedChildren();
            while (members.next()) |member_node| {
                if (carriesNothing(member_node)) continue;
                const member = statementOf(member_node) orelse {
                    // Class-level annotated attributes are handled in the class-field pass.
                    if (!isAnnotatedClassAttribute(member_node)) {
                        uncovered.note(member_node.kind(), .class_member);
                    }
                    continue;
                };
                if (member.is_class) {
                    uncovered.note(member.definition.kind(), .class_member);
                    continue;
                }
                const member_name_node = member.definition.childByFieldName("name") orelse {
                    uncovered.note(member.definition.kind(), .class_member);
                    continue;
                };
                const member_name = try builder.dupe(member_name_node.text(source));
                const mkind = classifyMethod(class_known, member);
                const member_index = try addDefinition(
                    builder,
                    scope,
                    member,
                    member_name,
                    "method",
                    path,
                    "`def` statement directly in the body of a top-level class in the analyzed source unit",
                    false,
                    null,
                    mkind,
                    false,
                    "",
                );
                try builder.addRelationship(.{
                    .kind = .defines,
                    .source = .{ .entity = index },
                    .target = .{ .local = member_index },
                    .evidence = evidenceOf(builder, member.outer, member_name),
                    .resolution = .{ .fact = .{
                        .method = "declared directly in the body of this top-level class",
                    } },
                });
                definitions += 1;
                if (member.decorated) {
                    try decorated_items.append(gpa, .{ .entity_index = member_index, .outer = member.outer, .class = statement.definition, .class_name = name });
                }
                try cls.methods.append(gpa, member_name);
                try bodies.append(gpa, .{
                    .index = member_index,
                    .definition = member.definition,
                    .class = statement.definition,
                    .class_name = name,
                });
            }
        }
        try classes.append(gpa, cls);
    }

    for (unit_wide_names.items) |name| try bindings.append(gpa, .{ .name = name, .binding = .other });
    for (bindings.items) |*entry| {
        if (sliceContainsName(context.contested, entry.name)) entry.binding = .contested;
    }

    // Resolve base classes for each local class before building `local_nodes`.
    {
        const pre_module: ModuleScope = .{
            .source = source,
            .bindings = bindings.items,
            .binding_counts = &binding_counts,
            .type_aliases = type_aliases.items,
            .open_names = open_names,
            .is_stub = is_stub,
            .context = context,
            .classes = classes.items,
            .local_nodes = &.{},
            .declared_providers = &declared_providers,
            .gpa = gpa,
        };
        for (classes.items) |*cls| {
            if (cls.statement.definition.childByFieldName("superclasses")) |supers| {
                names.clearRetainingCapacity();
                try appendTypeParameters(gpa, source, cls.statement.definition, &names);
                const all_closed = try emitBaseReferences(builder, try pre_module.within(builder, null, names.items), cls.index, supers, &cls.bases);
                if (!all_closed) cls.bases_closed = false;
            }
        }
    }

    // Build `local_nodes` slice for C3 MRO computation.
    var local_nodes: std.ArrayList(python_hierarchy.ClassNode) = .empty;
    defer local_nodes.deinit(gpa);
    for (classes.items) |cls| {
        try local_nodes.append(gpa, .{
            .id = .{ .local = cls.index },
            .name = cls.name,
            .unit = null,
            .bases_closed = cls.bases_closed,
            .inherits_generic = cls.inherits_generic,
            .bases = cls.bases.items,
            .methods = cls.methods.items,
            .shadowed_members = cls.shadowed_members.items,
        });
    }

    const module: ModuleScope = .{
        .source = source,
        .bindings = bindings.items,
        .binding_counts = &binding_counts,
        .type_aliases = type_aliases.items,
        .open_names = open_names,
        .is_stub = is_stub,
        .context = context,
        .classes = classes.items,
        .local_nodes = local_nodes.items,
        .declared_providers = &declared_providers,
        .gpa = gpa,
    };

    // Collect annotated class attributes AFTER `local_nodes` is built so
    // same-file generic fields (`field: Box[int]`) can validate `Box`'s MRO!
    for (classes.items) |*cls| {
        if (cls.statement.definition.childByFieldName("body")) |class_body| {
            names.clearRetainingCapacity();
            try appendClassScopeNames(gpa, source, cls.statement.definition, &names);
            try emitClassFieldRefs(builder, try module.within(builder, cls.name, names.items), cls, class_body);
        }
    }

    // Emit decorator `REFERENCES` for decorated definitions.
    for (decorated_items.items) |item| {
        names.clearRetainingCapacity();
        if (item.class) |class_def| try appendClassScopeNames(gpa, source, class_def, &names);
        try emitDecoratorReferences(builder, try module.within(builder, item.class_name, names.items), item.entity_index, item.outer);
    }

    // Walk calls and type annotations in covered function and method bodies. A
    // signature reads the class scope, and a body does not. Both read the type
    // parameters of the class and the function.
    for (bodies.items) |body| {
        names.clearRetainingCapacity();
        if (body.class) |class_def| try appendClassScopeNames(gpa, source, class_def, &names);
        try appendTypeParameters(gpa, source, body.definition, &names);
        const signature = try module.within(builder, body.class_name, names.items);

        names.clearRetainingCapacity();
        try collectBindings(gpa, source, body.definition, .definition, &names);
        if (body.class) |class_def| {
            try appendTypeParameters(gpa, source, class_def, &names);
            try names.append(gpa, "__class__");
        }
        const inner = try module.within(builder, body.class_name, names.items);
        try emitFunctionTypeRefs(builder, signature, inner, body);
        try walkCalls(builder, inner, body, &uncovered);
    }

    // Walk calls in module-level executable statements, attributed to `file`.
    for (module_exec_nodes.items) |exec_node| {
        try walkModuleCalls(builder, module, exec_node);
    }

    try uncovered.report(builder);
    if (definitions == 0) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no module-level function or class",
        );
    }
}

fn isAnnotatedClassAttribute(node: ts.Node) bool {
    if (!std.mem.eql(u8, node.kind(), "expression_statement")) return false;
    if (node.namedChildCount() != 1) return false;
    const expr = node.namedChild(0).?;
    if (!std.mem.eql(u8, expr.kind(), "assignment")) return false;
    return expr.childByFieldName("type") != null;
}

fn emitClassFieldRefs(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    cls: *const LocalClass,
    class_body: ts.Node,
) !void {
    var members = class_body.namedChildren();
    while (members.next()) |m| {
        if (!isAnnotatedClassAttribute(m)) continue;
        const expr = m.namedChild(0).?;
        const left = expr.childByFieldName("left") orelse continue;
        const type_node = expr.childByFieldName("type") orelse continue;
        if (!std.mem.eql(u8, left.kind(), "identifier")) continue;
        _ = try resolveTypeAnnotation(builder, module, type_node, cls.index);
    }
}

fn decoratorExprOf(dec_node: ts.Node) ?ts.Node {
    if (dec_node.namedChildCount() != 1) return null;
    const expr = dec_node.namedChild(0).?;
    // Allow `@dataclass(...)` or `@lru_cache(...)` call form.
    if (std.mem.eql(u8, expr.kind(), "call")) {
        return expr.childByFieldName("function");
    }
    return expr;
}

fn isStdlibDecorator(known: KnownNames, dec_node: ts.Node, module_name: []const u8, symbol: []const u8) bool {
    return known.isStdlibSymbol(decoratorExprOf(dec_node) orelse return false, module_name, symbol);
}

fn isBuiltinDecorator(known: KnownNames, dec_node: ts.Node, name: []const u8) bool {
    return dec_node.namedChildCount() == 1 and known.isBuiltin(dec_node.namedChild(0).?, name);
}

fn isVerifiedTypeCheckingIf(source: []const u8, node: ts.Node, known: KnownNames) bool {
    return isTypeCheckingIf(source, node) and
        known.isStdlibSymbol(node.childByFieldName("condition").?, "typing", "TYPE_CHECKING");
}

fn hasClassKeyword(class_def: ts.Node) bool {
    const supers = class_def.childByFieldName("superclasses") orelse return false;
    var children = supers.namedChildren();
    while (children.next()) |item| {
        const kind = item.kind();
        if (std.mem.eql(u8, kind, "keyword_argument") or std.mem.eql(u8, kind, "dictionary_splat")) return true;
    }
    return false;
}

fn hasDirectGenericBase(known: KnownNames, class_def: ts.Node) bool {
    const supers = class_def.childByFieldName("superclasses") orelse return false;
    var children = supers.namedChildren();
    while (children.next()) |base| {
        if (known.isStdlibSymbol(withoutSubscript(base), "typing", "Generic")) return true;
    }
    return false;
}

/// `Generic` in `Generic[T]`, or the expression itself.
fn withoutSubscript(node: ts.Node) ts.Node {
    const cur = unwrapSingleType(node);
    const kind = cur.kind();
    if (!std.mem.eql(u8, kind, "subscript") and !std.mem.eql(u8, kind, "generic_type")) return cur;
    return unwrapSingleType(cur.childByFieldName("value") orelse cur.namedChild(0) orelse cur);
}

fn appendUniqueSlice(
    gpa: Allocator,
    list: *std.ArrayList([]const u8),
    value: []const u8,
) Allocator.Error!void {
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, value)) return;
    }
    try list.append(gpa, value);
}

fn joinComma(builder: *contract.BatchBuilder, items: []const []const u8) Allocator.Error![]const u8 {
    if (items.len == 0) return "";
    var total: usize = 0;
    for (items, 0..) |it, i| {
        if (i > 0) total += 1;
        total += it.len;
    }
    const buf = try builder.gpa.alloc(u8, total);
    defer builder.gpa.free(buf);
    var pos: usize = 0;
    for (items, 0..) |it, i| {
        if (i > 0) {
            buf[pos] = ',';
            pos += 1;
        }
        @memcpy(buf[pos .. pos + it.len], it);
        pos += it.len;
    }
    return try builder.dupe(buf);
}

/// Names that a class body binds outside a direct `def`. A bound
/// `__class_getitem__` decides what `C[int]` means in a type.
fn collectShadowedMembers(
    gpa: Allocator,
    source: []const u8,
    class_def: ts.Node,
    out: *std.ArrayList([]const u8),
) !void {
    const body = class_def.childByFieldName("body") orelse return;
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var members = body.namedChildren();
    while (members.next()) |member| {
        if (carriesNothing(member)) continue;
        if (statementOf(member)) |stmt| {
            if (!stmt.is_class) continue;
            if (stmt.definition.childByFieldName("name")) |n| try appendUniqueSlice(gpa, out, n.text(source));
            continue;
        }
        names.clearRetainingCapacity();
        try collectBindings(gpa, source, member, .module, &names);
        for (names.items) |n| try appendUniqueSlice(gpa, out, n);
    }
}

fn areClassDecoratorsAllowed(known: KnownNames, stmt: Statement) bool {
    if (!stmt.decorated) return true;
    var children = stmt.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        const ok = isStdlibDecorator(known, child, "dataclasses", "dataclass") or
            isStdlibDecorator(known, child, "typing", "final");
        if (!ok) return false;
    }
    return true;
}

/// Decorators that leave the name bound to a function with the same body.
fn keepsFunction(known: KnownNames, decorator: ts.Node) bool {
    return isStdlibDecorator(known, decorator, "functools", "cache") or
        isStdlibDecorator(known, decorator, "functools", "lru_cache") or
        isStdlibDecorator(known, decorator, "abc", "abstractmethod") or
        isStdlibDecorator(known, decorator, "typing", "override");
}

fn areFunctionDecoratorsAllowed(known: KnownNames, stmt: Statement) bool {
    if (!stmt.decorated) return true;
    var children = stmt.outer.namedChildren();
    while (children.next()) |child| {
        if (std.mem.eql(u8, child.kind(), "decorator") and !keepsFunction(known, child)) return false;
    }
    return true;
}

fn classifyMethod(known: KnownNames, member: Statement) MethodKind {
    if (!member.decorated) return .instance;
    var kind: MethodKind = .instance;
    var children = member.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        if (isBuiltinDecorator(known, child, "staticmethod")) {
            kind = .staticmethod;
        } else if (isBuiltinDecorator(known, child, "classmethod")) {
            kind = .classmethod;
        } else if (isBuiltinDecorator(known, child, "property")) {
            kind = .property;
        } else if (!keepsFunction(known, child)) {
            return .decorated_other;
        }
    }
    return kind;
}

fn recordImportStatement(
    builder: *contract.BatchBuilder,
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    bindings: *std.ArrayList(ModuleBinding),
    type_only: bool,
) !void {
    var children = node.namedChildren();
    while (children.next()) |child| {
        const ckind = child.kind();
        if (std.mem.eql(u8, ckind, "dotted_name")) {
            const full = try builder.dupe(child.text(source));
            const first = child.namedChild(0) orelse continue;
            const local_name = try builder.dupe(first.text(source));
            try bindings.append(gpa, .{
                .name = local_name,
                .binding = .{ .imported_module = .{
                    .module_name = local_name,
                    .dotted_target = if (std.mem.eql(u8, full, local_name)) null else full,
                } },
                .type_only = type_only,
            });
        } else if (std.mem.eql(u8, ckind, "aliased_import")) {
            const name_node = child.childByFieldName("name") orelse continue;
            const alias_node = child.childByFieldName("alias") orelse continue;
            const mod_name = try builder.dupe(name_node.text(source));
            const alias_name = try builder.dupe(alias_node.text(source));
            try bindings.append(gpa, .{
                .name = alias_name,
                .binding = .{ .imported_module = .{
                    .module_name = mod_name,
                    .dotted_target = null,
                } },
                .type_only = type_only,
            });
        }
    }
}

fn recordImportFromStatement(
    builder: *contract.BatchBuilder,
    gpa: Allocator,
    source: []const u8,
    current_mod: ?python_modules.ModulePath,
    node: ts.Node,
    bindings: *std.ArrayList(ModuleBinding),
    type_only: bool,
) !void {
    const mod_node = node.childByFieldName("module_name") orelse return;
    const mod_kind = mod_node.kind();
    var resolved_base: ?[]u8 = null;
    var is_invalid_relative = false;
    defer if (resolved_base) |b| gpa.free(b);

    if (std.mem.eql(u8, mod_kind, "dotted_name")) {
        resolved_base = try gpa.dupe(u8, mod_node.text(source));
    } else if (std.mem.eql(u8, mod_kind, "relative_import")) {
        const rel = parseRelativeImport(source, mod_node);
        resolved_base = try resolveRelativeModule(gpa, current_mod, rel.dots, rel.tail);
        if (resolved_base == null) is_invalid_relative = true;
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        if (child.startByte() == mod_node.startByte() and child.endByte() == mod_node.endByte()) continue;
        const ckind = child.kind();
        if (std.mem.eql(u8, ckind, "wildcard_import")) continue;

        var orig_name: ?[]const u8 = null;
        var local_name: ?[]const u8 = null;
        if (std.mem.eql(u8, ckind, "dotted_name")) {
            orig_name = child.text(source);
            local_name = child.text(source);
        } else if (std.mem.eql(u8, ckind, "aliased_import")) {
            if (child.childByFieldName("name")) |n| orig_name = n.text(source);
            if (child.childByFieldName("alias")) |a| local_name = a.text(source);
        }
        const local = local_name orelse continue;
        const orig = orig_name orelse continue;

        if (is_invalid_relative or resolved_base == null) {
            try bindings.append(gpa, .{
                .name = try builder.dupe(local),
                .binding = .invalid_relative_import,
                .type_only = type_only,
            });
            continue;
        }
        const base = try builder.dupe(resolved_base.?);
        const orig_duped = try builder.dupe(orig);
        const sub = try builder.print("{s}.{s}", .{ base, orig_duped });
        try bindings.append(gpa, .{
            .name = try builder.dupe(local),
            .binding = .{ .imported_from_package = .{
                .package_name = base,
                .member_name = orig_duped,
                .submodule_name = sub,
            } },
            .type_only = type_only,
        });
    }
}

fn maybeCollectTypeAlias(
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    out: *std.ArrayList(TypeAliasEntry),
) !void {
    const kind = node.kind();
    // PEP 695: `type Alias = Target`
    if (std.mem.eql(u8, kind, "type_alias_statement")) {
        const left = node.childByFieldName("left") orelse return;
        const right = node.childByFieldName("right") orelse return;
        const lname = unwrapSingleType(left);
        if (std.mem.eql(u8, lname.kind(), "identifier")) {
            try out.append(gpa, .{ .name = lname.text(source), .target = right, .is_statement = true });
        }
        return;
    }
    // PEP 613: `Alias: TypeAlias = Target`
    if (std.mem.eql(u8, kind, "expression_statement") and node.namedChildCount() == 1) {
        const expr = node.namedChild(0).?;
        if (!std.mem.eql(u8, expr.kind(), "assignment")) return;
        const left = expr.childByFieldName("left") orelse return;
        const typ = expr.childByFieldName("type") orelse return;
        const right = expr.childByFieldName("right") orelse return;
        if (!std.mem.eql(u8, left.kind(), "identifier")) return;
        const ttext = typ.text(source);
        if (std.mem.eql(u8, ttext, "TypeAlias") or std.mem.eql(u8, ttext, "typing.TypeAlias")) {
            try out.append(gpa, .{ .name = left.text(source), .target = right, .is_statement = false });
        }
    }
}

fn emitDecoratorReferences(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    entity_index: u32,
    outer: ts.Node,
) !void {
    if (!std.mem.eql(u8, outer.kind(), "decorated_definition")) return;
    var children = outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        const expr = decoratorExprOf(child) orelse continue;
        const ekind = expr.kind();
        const written = try builder.dupe(expr.text(module.source));
        if (written.len == 0) continue;

        const decision: CallDecision = if (std.mem.eql(u8, ekind, "identifier"))
            try decideBareName(builder, module, written, false, module.is_stub)
        else if (std.mem.eql(u8, ekind, "attribute"))
            try decideAttribute(builder, module, expr, false, module.is_stub)
        else
            continue;

        switch (decision) {
            .local => |idx| try builder.addRelationship(.{
                .kind = .references,
                .source = .{ .entity = entity_index },
                .target = .{ .local = idx },
                .evidence = evidenceOf(builder, expr, written),
                .resolution = .{ .fact = .{
                    .method = "decorator referencing a covered definition in the analyzed source unit",
                } },
            }),
            .external => |ext| try builder.addRelationship(.{
                .kind = .references,
                .source = .{ .entity = entity_index },
                .target = .{ .external = ext },
                .evidence = evidenceOf(builder, expr, written),
                .resolution = .{ .fact = .{
                    .method = "decorator referencing an exported definition in an imported Python module",
                } },
            }),
            .unresolved => {},
        }
    }
}

fn carriesNothing(node: ts.Node) bool {
    const kind = node.kind();
    if (std.mem.eql(u8, kind, "comment")) return true;
    if (std.mem.eql(u8, kind, "pass_statement")) return true;
    if (!std.mem.eql(u8, kind, "expression_statement")) return false;
    if (node.namedChildCount() != 1) return false;
    const value = node.namedChild(0).?.kind();
    return std.mem.eql(u8, value, "string") or std.mem.eql(u8, value, "concatenated_string");
}

fn statementOf(node: ts.Node) ?Statement {
    var definition = node;
    var decorated = false;
    if (std.mem.eql(u8, node.kind(), "decorated_definition")) {
        definition = node.childByFieldName("definition") orelse return null;
        decorated = true;
    }
    const kind = definition.kind();
    if (std.mem.eql(u8, kind, "function_definition")) {
        return .{ .outer = node, .definition = definition, .decorated = decorated, .is_class = false };
    }
    if (std.mem.eql(u8, kind, "class_definition")) {
        return .{ .outer = node, .definition = definition, .decorated = decorated, .is_class = true };
    }
    return null;
}

const Region = enum { module, definition };

fn collectBindings(
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    region: Region,
    out: *std.ArrayList([]const u8),
) !void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, node);

    while (stack.pop()) |current| {
        const kind = current.kind();
        const is_root = current.startByte() == node.startByte() and current.endByte() == node.endByte();

        if (std.mem.eql(u8, kind, "function_definition") or std.mem.eql(u8, kind, "class_definition")) {
            if (!(region == .definition and is_root)) {
                if (current.childByFieldName("name")) |name| try out.append(gpa, name.text(source));
            }
            if (region == .module) continue;
            if (current.childByFieldName("type_parameters")) |parameters| try collectIdentifiers(gpa, source, parameters, out);
        } else if (std.mem.eql(u8, kind, "lambda")) {
            if (region == .module) continue;
            if (current.childByFieldName("parameters")) |parameters| try collectIdentifiers(gpa, source, parameters, out);
        } else if (std.mem.eql(u8, kind, "parameters")) {
            try appendParameterNames(gpa, source, current, out);
        } else if (std.mem.eql(u8, kind, "assignment") or
            std.mem.eql(u8, kind, "augmented_assignment") or
            std.mem.eql(u8, kind, "for_statement") or
            std.mem.eql(u8, kind, "for_in_clause") or
            std.mem.eql(u8, kind, "type_alias_statement"))
        {
            if (current.childByFieldName("left")) |left| try collectIdentifiers(gpa, source, left, out);
        } else if (std.mem.eql(u8, kind, "as_pattern")) {
            if (current.childByFieldName("alias")) |alias| try collectIdentifiers(gpa, source, alias, out);
        } else if (std.mem.eql(u8, kind, "import_statement") or std.mem.eql(u8, kind, "import_from_statement")) {
            try appendImportNames(gpa, source, current, out);
            continue;
        } else if (std.mem.eql(u8, kind, "future_import_statement") or
            std.mem.eql(u8, kind, "delete_statement") or
            std.mem.eql(u8, kind, "nonlocal_statement") or
            std.mem.eql(u8, kind, "case_pattern"))
        {
            try collectIdentifiers(gpa, source, current, out);
            continue;
        } else if (std.mem.eql(u8, kind, "global_statement")) {
            if (region == .definition) try collectIdentifiers(gpa, source, current, out);
            continue;
        } else if (std.mem.eql(u8, kind, "named_expression")) {
            if (region == .definition) {
                if (current.childByFieldName("name")) |name| try out.append(gpa, name.text(source));
            }
        }

        try pushChildren(gpa, &stack, current);
    }
}

/// Collects the module-level names that `global` and `:=` bind from anywhere in the
/// unit, in runtime spelling (allocated from `names`). Returns why the unit may
/// bind names that no list of its bindings has, or null.
fn collectUnitWideBindings(
    gpa: Allocator,
    names: Allocator,
    source: []const u8,
    root: ts.Node,
    out: *std.ArrayList([]const u8),
) !?[]const u8 {
    const Entry = struct { node: ts.Node, class_name: ?[]const u8 };
    out.clearRetainingCapacity();
    var open: ?[]const u8 = null;
    var stack: std.ArrayList(Entry) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .node = root, .class_name = null });

    while (stack.pop()) |entry| {
        const current = entry.node;
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "wildcard_import")) {
            open = star_import;
            continue;
        }
        if (std.mem.eql(u8, kind, "identifier") and !python_identifiers.keepsSpelling(current.text(source))) {
            if (open == null) open = changeable_identifier;
        }
        const first = out.items.len;
        if (std.mem.eql(u8, kind, "global_statement")) {
            try collectIdentifiers(gpa, source, current, out);
        } else if (std.mem.eql(u8, kind, "named_expression")) {
            if (current.childByFieldName("name")) |name| try out.append(gpa, name.text(source));
        }
        for (out.items[first..]) |*name| name.* = try runtimeSpelling(names, entry.class_name, name.*);

        const class_body = if (std.mem.eql(u8, kind, "class_definition")) current.childByFieldName("body") else null;
        var children = current.namedChildren();
        while (children.next()) |child| {
            const in_body = if (class_body) |body| child.startByte() == body.startByte() else false;
            const class_name = if (in_body)
                (if (current.childByFieldName("name")) |name| name.text(source) else null)
            else
                entry.class_name;
            try stack.append(gpa, .{ .node = child, .class_name = class_name });
        }
    }
    return open;
}

/// Names a class body binds, which its decorators and annotations read before
/// the module's. A field that has only an annotation binds nothing.
fn appendClassScopeNames(gpa: Allocator, source: []const u8, class_def: ts.Node, out: *std.ArrayList([]const u8)) !void {
    try appendTypeParameters(gpa, source, class_def, out);
    const body = class_def.childByFieldName("body") orelse return;
    var members = body.namedChildren();
    while (members.next()) |member| {
        if (isAnnotatedClassAttribute(member) and member.namedChild(0).?.childByFieldName("right") == null) continue;
        try collectBindings(gpa, source, member, .module, out);
    }
}

fn appendTypeParameters(gpa: Allocator, source: []const u8, definition: ts.Node, out: *std.ArrayList([]const u8)) !void {
    if (definition.childByFieldName("type_parameters")) |parameters| try collectIdentifiers(gpa, source, parameters, out);
}

fn appendParameterNames(
    gpa: Allocator,
    source: []const u8,
    parameters: ts.Node,
    out: *std.ArrayList([]const u8),
) !void {
    var children = parameters.namedChildren();
    while (children.next()) |parameter| {
        const kind = parameter.kind();
        if (std.mem.eql(u8, kind, "identifier")) {
            try out.append(gpa, parameter.text(source));
        } else if (std.mem.eql(u8, kind, "default_parameter") or std.mem.eql(u8, kind, "typed_default_parameter")) {
            const name = parameter.childByFieldName("name") orelse parameter;
            try collectIdentifiers(gpa, source, name, out);
        } else if (std.mem.eql(u8, kind, "typed_parameter")) {
            const bound = parameter.namedChild(0) orelse continue;
            try collectIdentifiers(gpa, source, bound, out);
        } else if (std.mem.eql(u8, kind, "keyword_separator") or std.mem.eql(u8, kind, "positional_separator")) {
            continue;
        } else {
            try collectIdentifiers(gpa, source, parameter, out);
        }
    }
}

fn appendImportNames(
    gpa: Allocator,
    source: []const u8,
    statement: ts.Node,
    out: *std.ArrayList([]const u8),
) !void {
    const module_name = statement.childByFieldName("module_name");
    var children = statement.namedChildren();
    while (children.next()) |child| {
        if (module_name) |module| {
            if (child.startByte() == module.startByte() and child.endByte() == module.endByte()) continue;
        }
        const kind = child.kind();
        if (std.mem.eql(u8, kind, "aliased_import")) {
            const alias = child.childByFieldName("alias") orelse child;
            try collectIdentifiers(gpa, source, alias, out);
        } else if (std.mem.eql(u8, kind, "dotted_name")) {
            const first = child.namedChild(0) orelse continue;
            try out.append(gpa, first.text(source));
        } else if (!std.mem.eql(u8, kind, "wildcard_import")) {
            try collectIdentifiers(gpa, source, child, out);
        }
    }
}

fn collectIdentifiers(
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    out: *std.ArrayList([]const u8),
) !void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, node);
    while (stack.pop()) |current| {
        if (std.mem.eql(u8, current.kind(), "identifier")) {
            try out.append(gpa, current.text(source));
            continue;
        }
        try pushChildren(gpa, &stack, current);
    }
}

fn pushChildren(gpa: Allocator, stack: *std.ArrayList(ts.Node), node: ts.Node) !void {
    var index = node.namedChildCount();
    while (index > 0) {
        index -= 1;
        if (node.namedChild(index)) |child| try stack.append(gpa, child);
    }
}

/// Returns true iff `cid` has a closed MRO that inherits stdlib `typing.Generic`
/// and NO class in its MRO defines or shadows `__class_getitem__`.
fn isSafeGenericSpecialization(module: ModuleScope, cid: ClassId) Allocator.Error!bool {
    const mro_res = try python_hierarchy.computeMro(
        module.gpa,
        cid,
        module.local_nodes,
        module.context.external_classes,
    );
    const mro = switch (mro_res) {
        .closed => |list| list,
        else => return false,
    };
    defer module.gpa.free(mro);

    var any_generic = false;
    for (mro) |ancestor_id| {
        const node = python_hierarchy.findClassNode(ancestor_id, module.local_nodes, module.context.external_classes) orelse return false;
        if (node.inherits_generic) any_generic = true;
        for (node.methods) |m| {
            if (std.mem.eql(u8, m, "__class_getitem__")) return false;
        }
        for (node.shadowed_members) |sm| {
            if (std.mem.eql(u8, sm, "__class_getitem__")) return false;
        }
    }
    return any_generic;
}

/// What an annotation applies to the class it names. A class can answer each with
/// an object of its own, through `__class_getitem__` and its metaclass's `__or__`.
const Applied = struct {
    subscript: bool = false,
    with_none: bool = false,

    /// Whether the annotation still means the class `cid`.
    fn keepsClass(self: Applied, module: ModuleScope, cid: ClassId) Allocator.Error!bool {
        if (self.subscript and !(try isSafeGenericSpecialization(module, cid))) return false;
        if (!self.with_none) return true;
        // A closed hierarchy has no `metaclass=` and no unknown base.
        switch (try python_hierarchy.computeMro(module.gpa, cid, module.local_nodes, module.context.external_classes)) {
            .closed => |mro| module.gpa.free(mro),
            else => return false,
        }
        return true;
    }
};

fn resolveTypeAnnotation(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    raw_type: ts.Node,
    emit_ref_from: ?u32,
) Allocator.Error!?ClassId {
    return resolveTypeAnnotationDepth(builder, module, raw_type, emit_ref_from, .{}, 0);
}

fn resolveTypeAnnotationDepth(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    raw_type: ts.Node,
    emit_ref_from: ?u32,
    outer: Applied,
    depth: usize,
) Allocator.Error!?ClassId {
    if (depth >= 8) return null;
    const unwrapped = unwrapTypeNode(module, raw_type) orelse return null;
    // `X[int]` raises when the alias `X` is an optional type.
    if (outer.subscript and (unwrapped.form == .with_none or unwrapped.form == .optional)) return null;
    const applied: Applied = .{
        .subscript = outer.subscript or unwrapped.form == .subscript,
        .with_none = outer.with_none or unwrapped.form == .with_none,
    };
    const inner = unwrapped.node;
    const kind = inner.kind();
    const written = try builder.dupe(inner.text(module.source));
    if (written.len == 0) return null;

    // Follow PEP 695 / PEP 613 `TypeAlias` when uniquely bound at module level.
    if (std.mem.eql(u8, kind, "identifier") and module.open_names == null and
        std.mem.eql(u8, try module.runtimeName(builder, written), written) and !sliceContainsName(module.locals, written))
    {
        if ((module.binding_counts.get(written) orelse 0) == 1) {
            for (module.type_aliases) |ta| {
                if (!std.mem.eql(u8, ta.name, written)) continue;
                if (ta.is_statement and applied.subscript) return null;
                return resolveTypeAnnotationDepth(builder, try module.within(builder, null, &.{}), ta.target, emit_ref_from, applied, depth + 1);
            }
        }
    }

    const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier"))
        try decideBareName(builder, module, written, true, true)
    else if (std.mem.eql(u8, kind, "attribute"))
        try decideAttribute(builder, module, inner, true, true)
    else
        return null;

    switch (decision) {
        .local => |idx| {
            const cid: ClassId = .{ .local = idx };
            if (!try applied.keepsClass(module, cid)) return null;
            if (emit_ref_from) |src_idx| {
                try builder.addRelationship(.{
                    .kind = .references,
                    .source = .{ .entity = src_idx },
                    .target = .{ .local = idx },
                    .evidence = evidenceOf(builder, inner, written),
                    .resolution = .{ .fact = .{
                        .method = "type annotation naming a covered class in the analyzed source unit",
                    } },
                });
            }
            return cid;
        },
        .external => |ext| {
            const cid: ClassId = .{ .external = ext.entity };
            if (!try applied.keepsClass(module, cid)) return null;
            if (emit_ref_from) |src_idx| {
                try builder.addRelationship(.{
                    .kind = .references,
                    .source = .{ .entity = src_idx },
                    .target = .{ .external = ext },
                    .evidence = evidenceOf(builder, inner, written),
                    .resolution = .{ .fact = .{
                        .method = "type annotation naming an exported class in an imported Python module",
                    } },
                });
            }
            return cid;
        },
        .unresolved => return null,
    }
}

const UnwrappedType = struct {
    node: ts.Node,
    form: enum { plain, optional, with_none, subscript } = .plain,
};

/// The class expression inside `Optional[T]`, `T | None`, `None | T`, or `Box[int]`.
fn unwrapTypeNode(module: ModuleScope, node: ts.Node) ?UnwrappedType {
    var cur = node;
    while (std.mem.eql(u8, cur.kind(), "type") and cur.namedChildCount() == 1) {
        cur = cur.namedChild(0).?;
    }
    const kind = cur.kind();
    // `T | None` or `None | T` (`union_type` in tree-sitter-python type grammar)
    if (std.mem.eql(u8, kind, "union_type") and cur.namedChildCount() == 2) {
        const left = unwrapSingleType(cur.namedChild(0).?);
        const right = unwrapSingleType(cur.namedChild(1).?);
        if (std.mem.eql(u8, right.kind(), "none")) return .{ .node = left, .form = .with_none };
        if (std.mem.eql(u8, left.kind(), "none")) return .{ .node = right, .form = .with_none };
        return null;
    }
    // `T | None` or `None | T` (`binary_operator` outside `type` grammar)
    if (std.mem.eql(u8, kind, "binary_operator")) {
        const op = cur.childByFieldName("operator") orelse return null;
        if (!std.mem.eql(u8, op.text(module.source), "|")) return null;
        const left = unwrapSingleType(cur.childByFieldName("left") orelse return null);
        const right = unwrapSingleType(cur.childByFieldName("right") orelse return null);
        if (std.mem.eql(u8, right.kind(), "none")) return .{ .node = left, .form = .with_none };
        if (std.mem.eql(u8, left.kind(), "none")) return .{ .node = right, .form = .with_none };
        return null;
    }
    // `typing.Optional[T]` or `Box[int]` (generic class application)
    if (std.mem.eql(u8, kind, "subscript") or std.mem.eql(u8, kind, "generic_type")) {
        const val = unwrapSingleType(cur.childByFieldName("value") orelse cur.namedChild(0) orelse return null);
        if (module.known().isStdlibSymbol(val, "typing", "Optional")) {
            if (cur.childByFieldName("subscript")) |sub| return .{ .node = unwrapSingleType(sub), .form = .optional };
            if (cur.namedChildCount() >= 2) {
                const tp = cur.namedChild(1).?;
                if (std.mem.eql(u8, tp.kind(), "type_parameter") and tp.namedChildCount() == 1) {
                    return .{ .node = unwrapSingleType(tp.namedChild(0).?), .form = .optional };
                }
                return .{ .node = unwrapSingleType(tp), .form = .optional };
            }
            return null;
        }
        const val_text = val.text(module.source);
        if (std.mem.eql(u8, val_text, "Union") or std.mem.endsWith(u8, val_text, ".Union") or
            std.mem.eql(u8, val_text, "Callable") or std.mem.endsWith(u8, val_text, ".Callable") or
            std.mem.eql(u8, val_text, "Literal") or std.mem.endsWith(u8, val_text, ".Literal") or
            std.mem.eql(u8, val_text, "Annotated") or std.mem.endsWith(u8, val_text, ".Annotated"))
        {
            return null;
        }
        return .{ .node = val, .form = .subscript };
    }
    return .{ .node = cur };
}

fn unwrapSingleType(node: ts.Node) ts.Node {
    var cur = node;
    while (std.mem.eql(u8, cur.kind(), "type") and cur.namedChildCount() == 1) {
        cur = cur.namedChild(0).?;
    }
    return cur;
}

/// Emits `REFERENCES` for the return, parameter, and direct variable annotations
/// of a function body.
fn emitFunctionTypeRefs(builder: *contract.BatchBuilder, signature: ModuleScope, inner: ModuleScope, body: Body) !void {
    const block = body.definition.childByFieldName("body") orelse return;
    if (body.definition.childByFieldName("return_type")) |return_type| {
        _ = try resolveTypeAnnotation(builder, signature, return_type, body.index);
    }
    if (body.definition.childByFieldName("parameters")) |parameters| {
        var children = parameters.namedChildren();
        while (children.next()) |parameter| {
            const kind = parameter.kind();
            if (!std.mem.eql(u8, kind, "typed_parameter") and !std.mem.eql(u8, kind, "typed_default_parameter")) continue;
            const type_node = parameter.childByFieldName("type") orelse continue;
            _ = try resolveTypeAnnotation(builder, signature, type_node, body.index);
        }
    }
    var stmts = block.namedChildren();
    while (stmts.next()) |stmt| {
        if (!std.mem.eql(u8, stmt.kind(), "expression_statement") or stmt.namedChildCount() != 1) continue;
        const expr = stmt.namedChild(0).?;
        if (!std.mem.eql(u8, expr.kind(), "assignment")) continue;
        const left = expr.childByFieldName("left") orelse continue;
        if (!std.mem.eql(u8, left.kind(), "identifier")) continue;
        const type_node = expr.childByFieldName("type") orelse continue;
        _ = try resolveTypeAnnotation(builder, inner, type_node, body.index);
    }
}

fn isKnownStdlibBaseClass(module: ModuleScope, base_expr: ts.Node) bool {
    const base = withoutSubscript(base_expr);
    const known = module.known();
    return known.isStdlibSymbol(base, "typing", "Protocol") or
        known.isStdlibSymbol(base, "typing", "Generic") or
        known.isStdlibSymbol(base, "abc", "ABC");
}

fn emitBaseReferences(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    class_index: u32,
    superclasses: ts.Node,
    out_bases: *std.ArrayList(ClassId),
) !bool {
    var all_closed = true;
    var children = superclasses.namedChildren();
    while (children.next()) |raw_base_expr| {
        const raw_kind = raw_base_expr.kind();
        if (std.mem.eql(u8, raw_kind, "keyword_argument")) {
            all_closed = false;
            continue;
        }
        // Stdlib `Protocol`, `ABC`, and `Generic[T]` keep the class hierarchy closed.
        if (isKnownStdlibBaseClass(module, raw_base_expr)) continue;

        const written = try builder.dupe(raw_base_expr.text(module.source));
        if (written.len == 0) continue;

        // Parameterized non-stdlib base classes (e.g. `class Child(Template[int]):`)
        // invoke `__class_getitem__` at runtime and may return an arbitrary base
        // class; never blindly unwrap them into `Template`.
        if (std.mem.eql(u8, raw_kind, "subscript") or std.mem.eql(u8, raw_kind, "generic_type")) {
            all_closed = false;
            try builder.addRelationship(.{
                .kind = .references,
                .source = .{ .entity = class_index },
                .target = .{ .designator = .{ .name = written } },
                .evidence = evidenceOf(builder, raw_base_expr, written),
                .resolution = .{ .unresolved = .{
                    .missing = .target_entity,
                    .explanation = python_hierarchy.base_class_prefix ++
                        "parameterized base class invokes `__class_getitem__`, which may return a different runtime base",
                } },
            });
            continue;
        }

        var designator: model.Designator = .{ .name = written };
        const decision: CallDecision = if (std.mem.eql(u8, raw_kind, "identifier"))
            try decideBareName(builder, module, written, true, module.is_stub)
        else if (std.mem.eql(u8, raw_kind, "attribute")) blk: {
            if (raw_base_expr.childByFieldName("attribute")) |attr| {
                designator = .{ .name = try builder.dupe(attr.text(module.source)) };
            }
            break :blk try decideAttribute(builder, module, raw_base_expr, true, module.is_stub);
        } else .{ .unresolved = "expression is not a simple or module-qualified name" };

        switch (decision) {
            .local => |idx| try out_bases.append(module.gpa, .{ .local = idx }),
            .external => |ext| try out_bases.append(module.gpa, .{ .external = ext.entity }),
            .unresolved => all_closed = false,
        }

        try builder.addRelationship(.{
            .kind = .references,
            .source = .{ .entity = class_index },
            .target = switch (decision) {
                .local => |idx| .{ .local = idx },
                .external => |ext| .{ .external = ext },
                .unresolved => .{ .designator = designator },
            },
            .evidence = evidenceOf(builder, raw_base_expr, written),
            .resolution = switch (decision) {
                .local => .{ .fact = .{
                    .method = python_hierarchy.base_class_prefix ++ "covered class in the analyzed source unit",
                } },
                .external => .{ .fact = .{
                    .method = python_hierarchy.base_class_prefix ++ "exported class in an imported Python module",
                } },
                .unresolved => |explanation| .{ .unresolved = .{
                    .missing = .target_entity,
                    .explanation = try builder.print("{s}{s}", .{ python_hierarchy.base_class_prefix, explanation }),
                } },
            },
        });
    }
    return all_closed;
}

fn walkCalls(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    body: Body,
    uncovered: *Uncovered,
) !void {
    const gpa = builder.gpa;
    const block = body.definition.childByFieldName("body") orelse return;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, block);

    while (stack.pop()) |current| {
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "class_definition")) {
            uncovered.note(kind, .function_body);
            continue;
        }
        if (std.mem.eql(u8, kind, "call")) {
            if (current.childByFieldName("function")) |callee| {
                try emitCall(builder, module, body.index, current, callee);
            }
        }
        try pushChildren(gpa, &stack, current);
    }
}

fn walkModuleCalls(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    root_stmt: ts.Node,
) !void {
    const gpa = builder.gpa;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root_stmt);

    while (stack.pop()) |current| {
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "function_definition") or
            std.mem.eql(u8, kind, "class_definition") or
            std.mem.eql(u8, kind, "lambda"))
        {
            continue;
        }
        if (std.mem.eql(u8, kind, "call")) {
            if (current.childByFieldName("function")) |callee| {
                try emitCall(builder, module, null, current, callee);
            }
        }
        try pushChildren(gpa, &stack, current);
    }
}

fn emitCall(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    source_entity: ?u32,
    call: ts.Node,
    callee: ts.Node,
) !void {
    const written = try builder.dupe(callee.text(module.source));
    if (written.len == 0) return;

    const kind = callee.kind();
    var designator: model.Designator = .{ .name = "" };
    const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier")) blk: {
        designator = .{ .name = written };
        break :blk try decideBareName(builder, module, written, false, false);
    } else if (std.mem.eql(u8, kind, "attribute")) blk: {
        if (callee.childByFieldName("attribute")) |attribute| {
            designator = .{ .name = try builder.dupe(attribute.text(module.source)) };
        }
        break :blk try decideAttribute(builder, module, callee, false, false);
    } else .{ .unresolved = "the callee is not a name or an attribute access" };

    try builder.addRelationship(.{
        .kind = .calls,
        .source = if (source_entity) |idx| .{ .entity = idx } else .unit_container,
        .target = switch (decision) {
            .local => |index| .{ .local = index },
            .external => |ext| .{ .external = ext },
            .unresolved => .{ .designator = designator },
        },
        .evidence = evidenceOf(builder, call, written),
        .resolution = switch (decision) {
            .local => .{ .fact = .{
                .method = "resolved to a covered definition in the analyzed Python source unit",
            } },
            .external => .{ .fact = .{
                .method = "resolved to an exported definition in an imported Python module",
            } },
            .unresolved => |explanation| .{ .unresolved = .{
                .missing = .target_entity,
                .explanation = explanation,
            } },
        },
    });
}

const CallDecision = union(enum) {
    local: u32,
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

/// Why importing `dotted_mod_name` may fail in a package above it, or null.
/// Every import form runs the initializer of each package above the module first.
fn checkAncestorPackages(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mode: python_modules.LookupMode,
    dotted_mod_name: []const u8,
) !?[]const u8 {
    var i: usize = 0;
    while (i < dotted_mod_name.len) : (i += 1) {
        if (dotted_mod_name[i] != '.' or i == 0) continue;
        const anc = dotted_mod_name[0..i];
        const anc_res = module.context.lookup(mode, anc) orelse continue;
        switch (anc_res) {
            .missing, .stub_only => {},
            .ambiguous => |count| return try builder.print(
                "{d} indexed Python modules establish ancestor `{s}`, so importing `{s}` is ambiguous",
                .{ count, anc, dotted_mod_name },
            ),
            .unique => |au| {
                try module.ensureProviderDependency(builder, au.unit);
                if (!au.is_package) {
                    return try builder.print(
                        "ancestor `{s}` is a module (not a package), blocking import of `{s}`",
                        .{ anc, dotted_mod_name },
                    );
                }
                if (au.unparsed) return try builder.print(
                    "package `{s}` does not parse, so importing `{s}` may raise before it binds anything",
                    .{ anc, dotted_mod_name },
                );
            },
        }
    }
    if (module.context.rootOf(mode, dotted_mod_name) == .mixed) return try builder.print(
        "a package above `{s}` is in another source root (`src/` or not), and a regular package has its submodules in its own directory",
        .{dotted_mod_name},
    );
    return null;
}

/// Why `import a.b.c` may fail before it binds `a`, or null. It binds `a` only
/// after it has loaded every module on the path.
fn checkImportLoads(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mode: python_modules.LookupMode,
    dotted: []const u8,
) !?[]const u8 {
    if (try checkAncestorPackages(builder, module, mode, dotted)) |reason| return reason;
    switch (module.context.lookup(mode, dotted) orelse .missing) {
        .unique => |found| {
            try module.ensureProviderDependency(builder, found.unit);
            if (found.unparsed) return try builder.print(
                "`{s}` does not parse, so `import {s}` may raise before it binds its first name",
                .{ dotted, dotted },
            );
            return null;
        },
        .ambiguous => |count| return try builder.print(
            "{d} indexed Python modules establish `{s}`, so importing it is ambiguous",
            .{ count, dotted },
        ),
        .missing, .stub_only => {
            const in_src: ?bool = switch (module.context.rootOf(mode, dotted)) {
                .one => |in_src| in_src,
                else => null,
            };
            if (module.context.hasMember(dotted, in_src)) return null;
        },
    }
    return try builder.print(
        "`import {s}` binds its first name only after it loads `{s}`, which is not indexed in scope as a runtime module or namespace package",
        .{ dotted, dotted },
    );
}

/// Why the attribute `member` of `package` may not be its submodule, or null.
/// An initializer that binds the name any other way than `from . import member`
/// can leave another object there.
fn checkSubmoduleAttribute(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mode: python_modules.LookupMode,
    package: []const u8,
    member: []const u8,
) !?[]const u8 {
    const pkg = switch (module.context.lookup(mode, package) orelse return null) {
        .missing, .stub_only => return null,
        .ambiguous => |count| return try builder.print(
            "{d} indexed Python modules establish `{s}`, so package attribute vs submodule lookup is ambiguous",
            .{ count, package },
        ),
        .unique => |found| found,
    };
    try module.ensureProviderDependency(builder, pkg.unit);
    if (!pkg.is_package) return try builder.print(
        "`{s}` is a module (not a package), so `{s}` cannot fall back to a submodule",
        .{ package, member },
    );
    if (pkg.open_names) return try builder.print(
        "package `{s}` has `import *`, an identifier that Unicode normalization may change, or a syntax error, so submodule `{s}` may be shadowed by a package attribute",
        .{ package, member },
    );
    if (sliceContainsName(pkg.bound_names, member) and !sliceContainsName(pkg.explicit_submodules, member)) return try builder.print(
        "package `{s}` binds `{s}` directly, shadowing any same-named submodule",
        .{ package, member },
    );
    return null;
}

/// `import a.b.c` and `import a.b.c as x` read `b` from `a` and `c` from `a.b`,
/// while `from a.b import f` takes the module itself.
fn checkSubmodulePath(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mode: python_modules.LookupMode,
    dotted: []const u8,
) !?[]const u8 {
    var dot = std.mem.indexOfScalar(u8, dotted, '.');
    while (dot) |i| {
        dot = std.mem.indexOfScalarPos(u8, dotted, i + 1, '.');
        if (try checkSubmoduleAttribute(builder, module, mode, dotted[0..i], dotted[i + 1 .. dot orelse dotted.len])) |reason| return reason;
    }
    return null;
}

fn resolveExternalSymbol(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mod_name: []const u8,
    sym_name: []const u8,
    require_class: bool,
    allow_type_only: bool,
) !CallDecision {
    const mode: python_modules.LookupMode = if (allow_type_only) .type else .runtime;
    if (try checkAncestorPackages(builder, module, mode, mod_name)) |reason| {
        return .{ .unresolved = reason };
    }
    const res = module.context.lookup(mode, mod_name) orelse {
        return .{ .unresolved = try builder.print(
            "imported Python module `{s}` is not indexed in scope",
            .{mod_name},
        ) };
    };
    return switch (res) {
        .missing => .{ .unresolved = try builder.print(
            "imported Python module `{s}` is not indexed in scope",
            .{mod_name},
        ) },
        .stub_only => .{ .unresolved = try builder.print(
            "module `{s}` has only a `.pyi` stub indexed, which gives type evidence but no runtime target",
            .{mod_name},
        ) },
        .ambiguous => |count| .{ .unresolved = try builder.print(
            "{d} indexed Python modules establish `{s}`, so the target is ambiguous",
            .{ count, mod_name },
        ) },
        .unique => |u| blk: {
            try module.ensureProviderDependency(builder, u.unit);
            if (u.all_dynamic) {
                break :blk .{ .unresolved = try builder.print(
                    "module `{s}` mutates `__all__` dynamically, so its export surface is open",
                    .{mod_name},
                ) };
            }
            for (u.exports) |exp| {
                if (!std.mem.eql(u8, exp.name, sym_name)) continue;
                try module.ensureProviderDependency(builder, exp.provider_unit);
                for (exp.chain_units) |cu| {
                    try module.ensureProviderDependency(builder, cu);
                }
                if (require_class and !std.mem.eql(u8, exp.role, "class")) {
                    break :blk .{ .unresolved = try builder.print(
                        "`{s}.{s}` is a `{s}`, not a class",
                        .{ mod_name, sym_name, exp.role },
                    ) };
                }
                break :blk .{ .external = .{ .entity = exp.entity, .provider = exp.provider_unit } };
            }
            break :blk .{ .unresolved = try builder.print(
                "module `{s}` does not export an undecorated single-binding `{s}`",
                .{ mod_name, sym_name },
            ) };
        },
    };
}

fn decideBareName(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    written: []const u8,
    require_class: bool,
    allow_type_only: bool,
) !CallDecision {
    const name = try module.runtimeName(builder, written);
    if (sliceContainsName(module.locals, name)) {
        return .{ .unresolved = "a parameter or a binding in the enclosing definition has this name" };
    }
    if (module.open_names) |reason| return .{ .unresolved = reason };

    var matches: u32 = 0;
    var binding: Binding = .other;
    var is_type_only = false;
    for (module.bindings) |entry| {
        if (!std.mem.eql(u8, entry.name, name)) continue;
        matches += 1;
        binding = entry.binding;
        is_type_only = entry.type_only;
    }
    if (matches == 1 and is_type_only and !allow_type_only) {
        return .{ .unresolved = "this name is imported only under `if TYPE_CHECKING:`, so it is not available at runtime" };
    }
    return switch (matches) {
        0 => .{ .unresolved = "nothing in the analyzed source unit binds this name at module level; it may be a builtin" },
        1 => switch (binding) {
            .definition => |index| blk: {
                if (require_class and module.findLocalClassByIndex(index) == null) {
                    break :blk .{ .unresolved = "the one module-level binding of this name is not a class" };
                }
                break :blk .{ .local = index };
            },
            .decorated => .{ .unresolved = "the one module-level binding of this name is a decorated definition, whose decorators decide what the name is bound to" },
            .imported_symbol => |imp| try resolveExternalSymbol(builder, module, imp.module_name, imp.symbol_name, require_class, allow_type_only),
            .imported_from_package => |imp| try resolveExternalSymbol(builder, module, imp.package_name, imp.member_name, require_class, allow_type_only),
            .imported_module => .{ .unresolved = "this name is bound to an imported module, which is not directly callable" },
            .invalid_relative_import => .{ .unresolved = "relative import escapes above the import root" },
            .contested => .{ .unresolved = contested_member },
            .other => .{ .unresolved = "the one module-level binding of this name is not a covered definition" },
        },
        else => .{ .unresolved = "the analyzed source unit binds this name more than once at module level, by definition, assignment, import, `global`, or `:=`" },
    };
}

fn sliceContainsName(slice: []const []const u8, target: []const u8) bool {
    for (slice) |s| {
        if (std.mem.eql(u8, s, target)) return true;
    }
    return false;
}

fn decideAttribute(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    attr_node: ts.Node,
    require_class: bool,
    allow_type_only: bool,
) !CallDecision {
    const obj = attr_node.childByFieldName("object") orelse
        return .{ .unresolved = "attribute callee has no receiver object" };
    const attr = attr_node.childByFieldName("attribute") orelse
        return .{ .unresolved = "attribute callee has no attribute name" };
    const attr_name = try module.runtimeName(builder, attr.text(module.source));

    const root_ident = leftmostIdentifier(module.source, obj) orelse
        return .{ .unresolved = dynamic_dispatch };

    const root_name = try module.runtimeName(builder, root_ident);
    if (sliceContainsName(module.locals, root_name)) return .{ .unresolved = dynamic_dispatch };
    if (module.open_names) |reason| return .{ .unresolved = reason };

    var matches: u32 = 0;
    var binding: Binding = .other;
    var is_type_only = false;
    for (module.bindings) |entry| {
        if (!std.mem.eql(u8, entry.name, root_name)) continue;
        matches += 1;
        binding = entry.binding;
        is_type_only = entry.type_only;
    }
    if (matches == 1 and is_type_only and !allow_type_only) {
        return .{ .unresolved = "this name is imported only under `if TYPE_CHECKING:`, so it is not available at runtime" };
    }
    if (matches == 0) {
        return .{ .unresolved = "the callee is an attribute access; receiver is not bound at module level" };
    }
    if (matches > 1) {
        return .{ .unresolved = "the receiver name is bound more than once at module level" };
    }

    switch (binding) {
        .definition => |index| {
            if (module.findLocalClassByIndex(index) != null) return .{ .unresolved = dynamic_dispatch };
            return .{ .unresolved = "attribute access on a local definition that is not a covered class" };
        },
        .imported_module => |imp| {
            const mode: python_modules.LookupMode = if (allow_type_only) .type else .runtime;
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                if (imp.dotted_target) |target| {
                    if (try checkImportLoads(builder, module, mode, target)) |reason| return .{ .unresolved = reason };
                }
                if (try checkSubmodulePath(builder, module, mode, imp.module_name)) |reason| return .{ .unresolved = reason };
                return try resolveExternalSymbol(builder, module, imp.module_name, attr_name, require_class, allow_type_only);
            }
            if (imp.dotted_target) |target| {
                if (std.mem.eql(u8, try module.runtimeDotted(builder, obj.text(module.source)), target)) {
                    if (try checkSubmodulePath(builder, module, mode, target)) |reason| return .{ .unresolved = reason };
                    return try resolveExternalSymbol(builder, module, target, attr_name, require_class, allow_type_only);
                }
            }
            if (std.mem.eql(u8, obj.kind(), "attribute")) {
                const as_cls = try decideAttribute(builder, module, obj, true, allow_type_only);
                if (as_cls == .external) return .{ .unresolved = dynamic_dispatch };
            }
            return .{ .unresolved = "chained attribute access does not match an imported module path" };
        },
        .imported_from_package => |imp| {
            const mode: python_modules.LookupMode = if (allow_type_only) .type else .runtime;
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                if (try checkAncestorPackages(builder, module, mode, imp.package_name)) |reason| {
                    return .{ .unresolved = reason };
                }
                if (!require_class) {
                    const as_cls = try resolveExternalSymbol(builder, module, imp.package_name, imp.member_name, true, allow_type_only);
                    if (as_cls == .external) return .{ .unresolved = dynamic_dispatch };
                }
                // Before falling back to submodule `pkg.sub`, verify that:
                // 1. every ancestor of `pkg` (checked above) and `pkg` itself is a package
                //    (or an implicit PEP 420 namespace directory, `.missing`), never a plain
                //    non-package `pkg.py` module;
                // 2. `pkg/__init__.py` (and any companion `__init__.pyi`) does NOT define
                //    `__getattr__`, dynamic `__all__`, or `import *`;
                // 3. `pkg` does NOT bind `sub` directly to a non-submodule attribute
                //    (whereas explicit `from . import sub` IS allowed to fall back).
                if (try checkSubmoduleAttribute(builder, module, mode, imp.package_name, imp.member_name)) |reason| {
                    return .{ .unresolved = reason };
                }
                // Only `from pkg import sub` asks the hook: `import pkg.sub` loads
                // the submodule first.
                if (module.context.lookup(mode, imp.package_name)) |pkg_res| {
                    if (pkg_res == .unique and pkg_res.unique.all_dynamic) return .{ .unresolved = try builder.print(
                        "package `{s}` has dynamic `__all__`, so submodule `{s}` may be shadowed by a package attribute",
                        .{ imp.package_name, imp.member_name },
                    ) };
                    if (pkg_res == .unique and sliceContainsName(pkg_res.unique.bound_names, "__getattr__")) return .{ .unresolved = try builder.print(
                        "package `{s}` defines `__getattr__`, which intercepts `from {s} import {s}` before submodule loading",
                        .{ imp.package_name, imp.package_name, imp.member_name },
                    ) };
                }
                return try resolveExternalSymbol(builder, module, imp.submodule_name, attr_name, require_class, allow_type_only);
            }
            return .{ .unresolved = "chained attribute access on an imported member is not resolved" };
        },
        .invalid_relative_import => return .{ .unresolved = "relative import escapes above the import root" },
        .contested => return .{ .unresolved = contested_member },
        else => return .{ .unresolved = dynamic_dispatch },
    }
}

fn leftmostIdentifier(source: []const u8, node: ts.Node) ?[]const u8 {
    var cur = node;
    while (std.mem.eql(u8, cur.kind(), "attribute")) {
        cur = cur.childByFieldName("object") orelse return null;
    }
    if (std.mem.eql(u8, cur.kind(), "identifier")) return cur.text(source);
    return null;
}

fn isAsync(definition: ts.Node) bool {
    const first = definition.childAt(0) orelse return false;
    return !first.isNamed() and std.mem.eql(u8, first.kind(), "async");
}

fn addDefinition(
    builder: *contract.BatchBuilder,
    scope: model.Scope,
    statement: Statement,
    name: []const u8,
    role: []const u8,
    container_path: []const []const u8,
    method: []const u8,
    exportable: bool,
    bases_closed: ?bool,
    method_kind: ?MethodKind,
    inherits_generic: bool,
    shadowed_csv: []const u8,
) !u32 {
    var labels: [8]model.ExtensionLabel = undefined;
    var count: usize = 0;
    labels[count] = .{ .key = "python.construct", .value = if (statement.is_class) "class" else "function" };
    count += 1;
    if (!statement.is_class and isAsync(statement.definition)) {
        labels[count] = .{ .key = "python.async", .value = "true" };
        count += 1;
    }
    if (statement.decorated) {
        labels[count] = .{ .key = "python.decorated", .value = "true" };
        count += 1;
    }
    if (exportable) {
        labels[count] = .{ .key = python_modules.exportable_key, .value = "true" };
        count += 1;
    }
    if (bases_closed) |bc| {
        labels[count] = .{ .key = python_hierarchy.bases_closed_key, .value = if (bc) "true" else "false" };
        count += 1;
    }
    if (method_kind) |mk| {
        labels[count] = .{ .key = python_hierarchy.method_kind_key, .value = mk.label() };
        count += 1;
    }
    if (inherits_generic) {
        labels[count] = .{ .key = python_hierarchy.inherits_generic_key, .value = "true" };
        count += 1;
    }
    if (shadowed_csv.len > 0) {
        labels[count] = .{ .key = python_hierarchy.shadowed_members_key, .value = shadowed_csv };
        count += 1;
    }
    return builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = scope,
            .language = .python,
            .role = role,
            .name = name,
            .signature = null,
            .container_path = container_path,
        },
        .evidence = evidenceOf(builder, statement.outer, name),
        .extension = .{
            .namespace = "python",
            .labels = try builder.labels(labels[0..count]),
        },
        .resolution = .{ .fact = .{ .method = method } },
    });
}

fn evidenceOf(
    builder: *contract.BatchBuilder,
    node: ts.Node,
    text: []const u8,
) model.SourceEvidence {
    const range = node.range();
    return .{
        .unit = builder.unit,
        .range = .{
            .start_byte = range.start_byte,
            .end_byte = range.end_byte,
            .start_row = range.start_row,
            .start_column = range.start_column,
            .end_row = range.end_row,
            .end_column = range.end_column,
        },
        .text = text,
    };
}
