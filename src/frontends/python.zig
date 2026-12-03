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

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .python;
pub const Context = python_modules.Context;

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
        "with static `__all__`) via `python_modules`; C3 MRO and `super()` " ++
        "via `python_hierarchy` (recognizing stdlib `Protocol`, `ABC`, and " ++
        "`Generic[T]`); typed receivers, `TypeAlias` (`type X = ...`), " ++
        "type-annotation, base-class, and decorator `REFERENCES`; module-level " ++
        "`CALLS` (`file`); and unshadowed stdlib decorators. Every ambiguous, " ++
        "shadowed, wildcard-imported, open-hierarchy, or dynamic target stays " ++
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
const MethodEntry = python_hierarchy.MethodEntry;

const ClassField = struct {
    name: []const u8,
    class_id: ClassId,
};

const LocalClass = struct {
    name: []const u8,
    index: u32,
    statement: Statement,
    decorators_allowed: bool,
    is_final: bool = false,
    is_dataclass: bool = false,
    inherits_generic: bool = false,
    bases_closed: bool = true,
    has_dynamic_instance_attrs: bool = false,
    has_class_mutation: bool = false,
    bases: std.ArrayList(ClassId) = .empty,
    methods: std.ArrayList(MethodEntry) = .empty,
    fields: std.ArrayList(ClassField) = .empty,
    shadowed_members: std.ArrayList([]const u8) = .empty,
    instance_assigned_members: std.ArrayList([]const u8) = .empty,

    fn deinit(self: *LocalClass, gpa: Allocator) void {
        self.bases.deinit(gpa);
        self.methods.deinit(gpa);
        self.fields.deinit(gpa);
        self.shadowed_members.deinit(gpa);
        self.instance_assigned_members.deinit(gpa);
    }
};

const LocalVarType = struct {
    name: []const u8,
    class_id: ClassId,
    assigned_after_byte: u32,
    shadowed_attrs: []const []const u8 = &.{},
    has_dynamic_attrs: bool = false,

    fn deinit(self: *LocalVarType, gpa: Allocator) void {
        if (self.shadowed_attrs.len > 0) gpa.free(self.shadowed_attrs);
        self.shadowed_attrs = &.{};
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
};

const DecoratedItem = struct {
    entity_index: u32,
    outer: ts.Node,
};

const ModuleScope = struct {
    source: []const u8,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    type_aliases: []const TypeAliasEntry,
    wildcard: bool,
    /// The analyzed unit is a `.pyi` stub, so its bases and decorators describe
    /// types and resolve through type evidence.
    is_stub: bool,
    context: Context,
    classes: []const LocalClass,
    local_nodes: []const python_hierarchy.ClassNode,
    declared_providers: *std.ArrayList(model.SourceUnitId),
    gpa: Allocator,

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

const Body = struct {
    index: u32,
    definition: ts.Node,
    enclosing_class_index: ?u32 = null,
    method_kind: MethodKind = .instance,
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
    if (root.hasError()) return .{};
    const current_mod = try python_modules.moduleNameForPath(gpa, unit_path);
    defer if (current_mod) |m| gpa.free(m.name);

    var unit_wide: std.ArrayList([]const u8) = .empty;
    defer unit_wide.deinit(gpa);
    const wildcard = try collectUnitWideBindings(gpa, source, root, &unit_wide);
    if (wildcard) return .{ .has_wildcard = true };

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
        .has_wildcard = false,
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
                try appendModuleAndAncestors(allocator, out, child.text(source));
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
    const wildcard = try collectUnitWideBindings(gpa, source, root, &unit_wide_names);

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
            if (isVerifiedTypeCheckingIf(source, node, bindings.items, &binding_counts, wildcard)) {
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

        const decs_allowed = if (statement.is_class)
            areClassDecoratorsAllowed(source, statement, bindings.items, &binding_counts, wildcard)
        else
            areFunctionDecoratorsAllowed(source, statement, bindings.items, &binding_counts, wildcard);

        const is_exportable = decs_allowed and !wildcard and (binding_counts.get(name) orelse 0) == 1;
        // A class keyword (`metaclass=`, `__init_subclass__` arguments) leaves no
        // base claim, so other units learn about it only from this label.
        const bases_closed_label = statement.is_class and decs_allowed and !hasClassKeyword(statement.definition);
        const is_final = statement.is_class and hasClassDecorator(source, statement, bindings.items, &binding_counts, wildcard, "typing", "final");
        const is_dataclass = statement.is_class and hasClassDecorator(source, statement, bindings.items, &binding_counts, wildcard, "dataclasses", "dataclass");
        const inherits_generic = statement.is_class and hasDirectGenericBase(source, statement.definition, bindings.items, &binding_counts, wildcard);

        var shadowed_list: std.ArrayList([]const u8) = .empty;
        errdefer shadowed_list.deinit(gpa);
        var inst_assigned_list: std.ArrayList([]const u8) = .empty;
        errdefer inst_assigned_list.deinit(gpa);
        var has_dynamic_inst = false;
        var has_class_mut = false;
        if (statement.is_class) {
            try collectClassShadowedAndInstanceAttrs(
                gpa,
                source,
                statement.definition,
                is_dataclass,
                &shadowed_list,
                &inst_assigned_list,
                &has_dynamic_inst,
                &has_class_mut,
            );
        }
        const shadowed_csv = if (shadowed_list.items.len > 0) try joinComma(builder, shadowed_list.items) else "";
        const inst_csv = if (inst_assigned_list.items.len > 0) try joinComma(builder, inst_assigned_list.items) else "";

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
            inst_csv,
            has_dynamic_inst,
            has_class_mut,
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
            shadowed_list.deinit(gpa);
            inst_assigned_list.deinit(gpa);
            try bodies.append(gpa, .{ .index = index, .definition = statement.definition });
            continue;
        }

        var cls: LocalClass = .{
            .name = name,
            .index = index,
            .statement = statement,
            .decorators_allowed = decs_allowed,
            .is_final = is_final,
            .is_dataclass = is_dataclass,
            .inherits_generic = inherits_generic,
            .bases_closed = decs_allowed,
            .has_dynamic_instance_attrs = has_dynamic_inst,
            .has_class_mutation = has_class_mut,
            .shadowed_members = shadowed_list,
            .instance_assigned_members = inst_assigned_list,
        };
        // Transfer sole ownership to `cls` so earlier `errdefer`s cannot double-free on OOM.
        shadowed_list = .empty;
        inst_assigned_list = .empty;
        errdefer cls.deinit(gpa);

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
                const mkind = classifyMethod(source, member, bindings.items, &binding_counts, wildcard);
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
                    "",
                    false,
                    false,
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
                    try decorated_items.append(gpa, .{ .entity_index = member_index, .outer = member.outer });
                }
                try cls.methods.append(gpa, .{
                    .name = member_name,
                    .target = .{ .local = member_index },
                    .kind = mkind,
                });
                try bodies.append(gpa, .{
                    .index = member_index,
                    .definition = member.definition,
                    .enclosing_class_index = index,
                    .method_kind = mkind,
                });
            }
        }
        try classes.append(gpa, cls);
    }

    for (unit_wide_names.items) |name| try bindings.append(gpa, .{ .name = name, .binding = .other });

    // Resolve base classes for each local class before building `local_nodes`.
    {
        const pre_module: ModuleScope = .{
            .source = source,
            .bindings = bindings.items,
            .binding_counts = &binding_counts,
            .type_aliases = type_aliases.items,
            .wildcard = wildcard,
            .is_stub = is_stub,
            .context = context,
            .classes = classes.items,
            .local_nodes = &.{},
            .declared_providers = &declared_providers,
            .gpa = gpa,
        };
        for (classes.items) |*cls| {
            if (cls.statement.definition.childByFieldName("superclasses")) |supers| {
                const all_closed = try emitBaseReferences(builder, pre_module, cls.index, supers, &cls.bases);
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
            .has_dynamic_instance_attrs = cls.has_dynamic_instance_attrs,
            .has_class_mutation = cls.has_class_mutation,
            .bases = cls.bases.items,
            .methods = cls.methods.items,
            .shadowed_members = cls.shadowed_members.items,
            .instance_assigned_members = cls.instance_assigned_members.items,
        });
    }

    const module: ModuleScope = .{
        .source = source,
        .bindings = bindings.items,
        .binding_counts = &binding_counts,
        .type_aliases = type_aliases.items,
        .wildcard = wildcard,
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
            try collectClassFields(builder, module, cls, class_body);
        }
    }

    // Emit decorator `REFERENCES` for decorated definitions.
    for (decorated_items.items) |item| {
        try emitDecoratorReferences(builder, module, item.entity_index, item.outer);
    }

    // Walk calls and type annotations in covered function and method bodies.
    var locals: std.ArrayList([]const u8) = .empty;
    defer locals.deinit(gpa);
    var local_types: std.ArrayList(LocalVarType) = .empty;
    defer {
        for (local_types.items) |*lt| lt.deinit(gpa);
        local_types.deinit(gpa);
    }
    for (bodies.items) |body| {
        locals.clearRetainingCapacity();
        for (local_types.items) |*lt| lt.deinit(gpa);
        local_types.clearRetainingCapacity();
        try collectBindings(gpa, source, body.definition, .definition, &locals);
        try emitFunctionTypeRefsAndCollectLocalTypes(builder, module, body, locals.items, &local_types);
        try walkCalls(builder, module, body, locals.items, local_types.items, &uncovered);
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

fn collectClassFields(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    cls: *LocalClass,
    class_body: ts.Node,
) !void {
    // Count how many times each attribute name is assigned in the class body.
    var attr_counts: std.StringHashMapUnmanaged(u32) = .empty;
    defer attr_counts.deinit(module.gpa);
    {
        var members = class_body.namedChildren();
        while (members.next()) |m| {
            if (!std.mem.eql(u8, m.kind(), "expression_statement") or m.namedChildCount() != 1) continue;
            const expr = m.namedChild(0).?;
            if (!std.mem.eql(u8, expr.kind(), "assignment")) continue;
            const left = expr.childByFieldName("left") orelse continue;
            if (!std.mem.eql(u8, left.kind(), "identifier")) continue;
            const gop = try attr_counts.getOrPut(module.gpa, left.text(module.source));
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
    }

    var members = class_body.namedChildren();
    while (members.next()) |m| {
        if (!isAnnotatedClassAttribute(m)) continue;
        const expr = m.namedChild(0).?;
        const left = expr.childByFieldName("left") orelse continue;
        const type_node = expr.childByFieldName("type") orelse continue;
        if (!std.mem.eql(u8, left.kind(), "identifier")) continue;
        const attr_name = left.text(module.source);
        const resolved = try resolveTypeAnnotation(builder, module, type_node, cls.index);
        if ((attr_counts.get(attr_name) orelse 0) == 1) {
            if (resolved) |cid| {
                try cls.fields.append(module.gpa, .{
                    .name = try builder.dupe(attr_name),
                    .class_id = cid,
                });
            }
        }
    }
}

fn isStdlibSymbol(
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    local_name: []const u8,
    expected_mod: []const u8,
    expected_sym: []const u8,
) bool {
    if (wildcard) return false;
    if ((binding_counts.get(local_name) orelse 0) != 1) return false;
    for (bindings) |b| {
        if (!std.mem.eql(u8, b.name, local_name)) continue;
        switch (b.binding) {
            .imported_symbol => |imp| return std.mem.eql(u8, imp.module_name, expected_mod) and
                std.mem.eql(u8, imp.symbol_name, expected_sym),
            .imported_from_package => |imp| return std.mem.eql(u8, imp.package_name, expected_mod) and
                std.mem.eql(u8, imp.member_name, expected_sym),
            else => return false,
        }
    }
    return false;
}

fn isStdlibModule(
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    local_name: []const u8,
    expected_mod: []const u8,
) bool {
    if (wildcard) return false;
    if ((binding_counts.get(local_name) orelse 0) != 1) return false;
    for (bindings) |b| {
        if (!std.mem.eql(u8, b.name, local_name)) continue;
        switch (b.binding) {
            .imported_module => |imp| return std.mem.eql(u8, imp.module_name, expected_mod),
            else => return false,
        }
    }
    return false;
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

fn isAllowlistedStdlibDecorator(
    source: []const u8,
    dec_node: ts.Node,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    expected_mod: []const u8,
    expected_sym: []const u8,
) bool {
    const expr = decoratorExprOf(dec_node) orelse return false;
    const kind = expr.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        return isStdlibSymbol(bindings, binding_counts, wildcard, expr.text(source), expected_mod, expected_sym);
    }
    if (std.mem.eql(u8, kind, "attribute")) {
        const obj = expr.childByFieldName("object") orelse return false;
        const attr = expr.childByFieldName("attribute") orelse return false;
        if (!std.mem.eql(u8, obj.kind(), "identifier")) return false;
        if (!std.mem.eql(u8, attr.text(source), expected_sym)) return false;
        return isStdlibModule(bindings, binding_counts, wildcard, obj.text(source), expected_mod);
    }
    return false;
}

fn isUnshadowedBuiltinDecorator(
    source: []const u8,
    dec_node: ts.Node,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    name: []const u8,
) bool {
    if (wildcard) return false;
    if (dec_node.namedChildCount() != 1) return false;
    const expr = dec_node.namedChild(0).?;
    if (!std.mem.eql(u8, expr.kind(), "identifier")) return false;
    if (!std.mem.eql(u8, expr.text(source), name)) return false;
    return !binding_counts.contains(name);
}

fn isVerifiedTypeCheckingIf(
    source: []const u8,
    node: ts.Node,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
) bool {
    if (!std.mem.eql(u8, node.kind(), "if_statement")) return false;
    const cond = node.childByFieldName("condition") orelse return false;
    const text = cond.text(source);
    if (std.mem.eql(u8, text, "TYPE_CHECKING")) {
        return isStdlibSymbol(bindings, binding_counts, wildcard, "TYPE_CHECKING", "typing", "TYPE_CHECKING");
    }
    if (std.mem.eql(u8, text, "typing.TYPE_CHECKING")) {
        return isStdlibModule(bindings, binding_counts, wildcard, "typing", "typing");
    }
    return false;
}

fn hasClassDecorator(
    source: []const u8,
    stmt: Statement,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    expected_mod: []const u8,
    expected_sym: []const u8,
) bool {
    if (!stmt.decorated) return false;
    var children = stmt.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        if (isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, expected_mod, expected_sym)) {
            return true;
        }
    }
    return false;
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

fn hasDirectGenericBase(
    source: []const u8,
    class_def: ts.Node,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
) bool {
    const supers = class_def.childByFieldName("superclasses") orelse return false;
    var children = supers.namedChildren();
    while (children.next()) |raw_base| {
        var cur = unwrapSingleType(raw_base);
        const k = cur.kind();
        if (std.mem.eql(u8, k, "subscript") or std.mem.eql(u8, k, "generic_type")) {
            cur = unwrapSingleType(cur.childByFieldName("value") orelse cur.namedChild(0) orelse continue);
        }
        const ck = cur.kind();
        if (std.mem.eql(u8, ck, "identifier")) {
            if (isStdlibSymbol(bindings, binding_counts, wildcard, cur.text(source), "typing", "Generic")) return true;
        } else if (std.mem.eql(u8, ck, "attribute")) {
            const obj = cur.childByFieldName("object") orelse continue;
            const attr = cur.childByFieldName("attribute") orelse continue;
            if (std.mem.eql(u8, obj.kind(), "identifier") and
                std.mem.eql(u8, attr.text(source), "Generic") and
                isStdlibModule(bindings, binding_counts, wildcard, obj.text(source), "typing"))
            {
                return true;
            }
        }
    }
    return false;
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

/// Collects non-`def` class-body attribute bindings (plus `@dataclass` synthesized
/// dunders not directly `def`'d in the class) and `self.<attr> = ...` / `del self.<attr>`
/// assignments (including through aliases of `self` and dynamic `setattr`/`__dict__`
/// writes) inside direct methods so MRO lookup never skips overrides.
fn collectClassShadowedAndInstanceAttrs(
    gpa: Allocator,
    source: []const u8,
    class_def: ts.Node,
    is_dataclass: bool,
    out_shadowed: *std.ArrayList([]const u8),
    out_inst_assigned: *std.ArrayList([]const u8),
    out_dynamic_inst: *bool,
    out_mutates_class: *bool,
) !void {
    const body = class_def.childByFieldName("body") orelse return;
    var direct_def_names: std.ArrayList([]const u8) = .empty;
    defer direct_def_names.deinit(gpa);
    var tmp_bindings: std.ArrayList([]const u8) = .empty;
    defer tmp_bindings.deinit(gpa);

    var members = body.namedChildren();
    while (members.next()) |m| {
        if (carriesNothing(m)) continue;
        if (statementOf(m)) |stmt| {
            if (!stmt.is_class) {
                if (stmt.definition.childByFieldName("name")) |n| {
                    try appendUniqueSlice(gpa, &direct_def_names, n.text(source));
                }
                // Walk direct method body for `self.<attr> = ...` / `alias.<attr> = ...` / dynamic writes.
                if (stmt.definition.childByFieldName("body")) |mbody| {
                    const first_param = firstParameterName(source, stmt.definition);
                    try collectInstanceAttrWrites(gpa, source, mbody, first_param, out_inst_assigned, out_dynamic_inst, out_mutates_class);
                }
                continue;
            }
            // Nested class binds its name in the class namespace.
            if (stmt.definition.childByFieldName("name")) |n| {
                try appendUniqueSlice(gpa, out_shadowed, n.text(source));
            }
            continue;
        }
        // Any non-`def` class-body statement that binds names shadows inherited methods.
        tmp_bindings.clearRetainingCapacity();
        try collectBindings(gpa, source, m, .module, &tmp_bindings);
        for (tmp_bindings.items) |bname| {
            try appendUniqueSlice(gpa, out_shadowed, bname);
        }
    }

    // `@dataclass` synthesizes dunder methods when not explicitly `def`'d on the class.
    if (is_dataclass) {
        for ([_][]const u8{
            "__init__",       "__repr__", "__eq__", "__hash__",
            "__lt__",         "__le__",   "__gt__", "__ge__",
            "__match_args__",
        }) |dunder| {
            var defined_here = false;
            for (direct_def_names.items) |dn| {
                if (std.mem.eql(u8, dn, dunder)) {
                    defined_here = true;
                    break;
                }
            }
            if (!defined_here) try appendUniqueSlice(gpa, out_shadowed, dunder);
        }
    }
}

fn unwrapParens(node: ts.Node) ts.Node {
    var cur = node;
    while (std.mem.eql(u8, cur.kind(), "parenthesized_expression") and cur.namedChildCount() == 1) {
        cur = cur.namedChild(0).?;
    }
    return cur;
}

fn exprMayYieldAlias(source: []const u8, node: ts.Node, aliases: []const []const u8) bool {
    const cur = unwrapParens(node);
    const kind = cur.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        return sliceContainsName(aliases, cur.text(source));
    }
    if (std.mem.eql(u8, kind, "assignment")) {
        const rhs = cur.childByFieldName("right") orelse return false;
        return exprMayYieldAlias(source, rhs, aliases);
    }
    if (std.mem.eql(u8, kind, "named_expression")) {
        const val = cur.childByFieldName("value") orelse return false;
        return exprMayYieldAlias(source, val, aliases);
    }
    if (std.mem.eql(u8, kind, "boolean_operator")) {
        if (cur.childByFieldName("left")) |l| {
            if (exprMayYieldAlias(source, l, aliases)) return true;
        }
        if (cur.childByFieldName("right")) |r| {
            if (exprMayYieldAlias(source, r, aliases)) return true;
        }
        return false;
    }
    if (std.mem.eql(u8, kind, "conditional_expression")) {
        if (cur.namedChild(0)) |then_e| {
            if (exprMayYieldAlias(source, then_e, aliases)) return true;
        }
        if (cur.namedChild(2)) |else_e| {
            if (exprMayYieldAlias(source, else_e, aliases)) return true;
        }
        return false;
    }
    if (std.mem.eql(u8, kind, "expression_list") or
        std.mem.eql(u8, kind, "tuple") or
        std.mem.eql(u8, kind, "list") or
        std.mem.eql(u8, kind, "set"))
    {
        var ch = cur.namedChildren();
        while (ch.next()) |item| {
            if (exprMayYieldAlias(source, item, aliases)) return true;
        }
        return false;
    }
    if (std.mem.eql(u8, kind, "dictionary")) {
        var ch = cur.namedChildren();
        while (ch.next()) |item| {
            if (std.mem.eql(u8, item.kind(), "pair")) {
                if (item.childByFieldName("value")) |v| {
                    if (exprMayYieldAlias(source, v, aliases)) return true;
                }
            }
        }
        return false;
    }
    if (std.mem.eql(u8, kind, "subscript")) {
        if (cur.childByFieldName("value")) |val| {
            return exprMayYieldAlias(source, val, aliases);
        }
        return false;
    }
    if (std.mem.eql(u8, kind, "call")) {
        if (cur.childByFieldName("function")) |fn_node| {
            const fk = fn_node.kind();
            if (std.mem.eql(u8, fk, "identifier")) {
                const fname = fn_node.text(source);
                if (std.mem.eql(u8, fname, "list") or
                    std.mem.eql(u8, fname, "tuple") or
                    std.mem.eql(u8, fname, "set") or
                    std.mem.eql(u8, fname, "iter") or
                    std.mem.eql(u8, fname, "reversed") or
                    std.mem.eql(u8, fname, "enumerate") or
                    std.mem.eql(u8, fname, "zip"))
                {
                    if (cur.childByFieldName("arguments")) |args| {
                        var ach = args.namedChildren();
                        while (ach.next()) |a| {
                            if (exprMayYieldAlias(source, a, aliases)) return true;
                        }
                    }
                }
            } else if (std.mem.eql(u8, fk, "attribute")) {
                if (fn_node.childByFieldName("attribute")) |attr| {
                    const aname = attr.text(source);
                    if (std.mem.eql(u8, aname, "values") or std.mem.eql(u8, aname, "items")) {
                        if (fn_node.childByFieldName("object")) |obj| {
                            return exprMayYieldAlias(source, obj, aliases);
                        }
                    }
                }
            }
        }
    }
    return false;
}

fn collectAliasLhsIdentifiers(
    gpa: Allocator,
    source: []const u8,
    lhs: ts.Node,
    aliases: *std.ArrayList([]const u8),
    changed: *bool,
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, lhs);
    while (stack.pop()) |cur| {
        const kind = cur.kind();
        if (std.mem.eql(u8, kind, "attribute") or std.mem.eql(u8, kind, "subscript")) continue;
        if (std.mem.eql(u8, kind, "identifier")) {
            const name = cur.text(source);
            if (!std.mem.eql(u8, name, "_") and !sliceContainsName(aliases.items, name)) {
                try aliases.append(gpa, name);
                changed.* = true;
            }
            continue;
        }
        try pushChildren(gpa, &stack, cur);
    }
}

fn collectMatchPatternAliases(
    gpa: Allocator,
    source: []const u8,
    pattern: ts.Node,
    aliases: *std.ArrayList([]const u8),
    changed: *bool,
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, pattern);
    while (stack.pop()) |cur| {
        const kind = cur.kind();
        if (std.mem.eql(u8, kind, "dotted_name")) {
            // Single-segment `dotted_name` inside a `case_pattern` is a capture variable
            // (`case alias:`), while multi-segment (`case Mod.VAL:`) is a value pattern.
            if (cur.namedChildCount() == 1) {
                const ident = cur.namedChild(0).?;
                if (std.mem.eql(u8, ident.kind(), "identifier")) {
                    const name = ident.text(source);
                    if (!std.mem.eql(u8, name, "_") and !sliceContainsName(aliases.items, name)) {
                        try aliases.append(gpa, name);
                        changed.* = true;
                    }
                }
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "class_pattern")) {
            // Child 0 is the class `dotted_name` (not a capture); subsequent children are subpatterns.
            var idx = cur.namedChildCount();
            while (idx > 1) {
                idx -= 1;
                if (cur.namedChild(idx)) |ch| try stack.append(gpa, ch);
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "keyword_pattern")) {
            // Child 0 is the keyword attribute name (not a capture); child 1 is the subpattern.
            if (cur.namedChild(1)) |sub| try stack.append(gpa, sub);
            continue;
        }
        if (std.mem.eql(u8, kind, "identifier")) {
            const name = cur.text(source);
            if (!std.mem.eql(u8, name, "_") and !sliceContainsName(aliases.items, name)) {
                try aliases.append(gpa, name);
                changed.* = true;
            }
            continue;
        }
        try pushChildren(gpa, &stack, cur);
    }
}

fn isAliasDictAttr(source: []const u8, node: ts.Node, aliases: []const []const u8) bool {
    const cur = unwrapParens(node);
    if (!std.mem.eql(u8, cur.kind(), "attribute")) return false;
    const obj = cur.childByFieldName("object") orelse return false;
    const attr = cur.childByFieldName("attribute") orelse return false;
    return std.mem.eql(u8, obj.kind(), "identifier") and
        sliceContainsName(aliases, obj.text(source)) and
        std.mem.eql(u8, attr.text(source), "__dict__");
}

fn isAliasVarsCall(source: []const u8, node: ts.Node, aliases: []const []const u8) bool {
    const cur = unwrapParens(node);
    if (!std.mem.eql(u8, cur.kind(), "call")) return false;
    const callee = cur.childByFieldName("function") orelse return false;
    if (!std.mem.eql(u8, callee.kind(), "identifier") or !std.mem.eql(u8, callee.text(source), "vars")) return false;
    const args = cur.childByFieldName("arguments") orelse return false;
    if (args.namedChildCount() != 1) return false;
    const arg0 = args.namedChild(0).?;
    return exprMayYieldAlias(source, arg0, aliases);
}

fn isAliasDictExpr(source: []const u8, node: ts.Node, aliases: []const []const u8) bool {
    return isAliasDictAttr(source, node, aliases) or isAliasVarsCall(source, node, aliases);
}

fn isSuperCallExpr(source: []const u8, node: ts.Node) bool {
    const cur = unwrapParens(node);
    if (!std.mem.eql(u8, cur.kind(), "call")) return false;
    const callee = cur.childByFieldName("function") orelse return false;
    return std.mem.eql(u8, callee.kind(), "identifier") and std.mem.eql(u8, callee.text(source), "super");
}

fn extractPlainStringLiteral(source: []const u8, node: ts.Node) ?[]const u8 {
    const cur = unwrapParens(node);
    if (!std.mem.eql(u8, cur.kind(), "string")) return null;
    var ch = cur.namedChildren();
    while (ch.next()) |child| {
        if (std.mem.eql(u8, child.kind(), "interpolation")) return null;
    }
    const raw = cur.text(source);
    if (raw.len < 2) return null;
    const quote = raw[0];
    if ((quote != '"' and quote != '\'') or raw[raw.len - 1] != quote) return null;
    const inner = raw[1 .. raw.len - 1];
    if (inner.len >= 2 and inner[0] == quote and inner[1] == quote) return null;
    if (std.mem.indexOfScalar(u8, inner, '\\') != null) return null;
    return inner;
}

fn recordDynamicAttrWrite(
    gpa: Allocator,
    source: []const u8,
    maybe_attr_arg: ?ts.Node,
    out: *std.ArrayList([]const u8),
    out_dynamic: *bool,
    out_mutates_class: *bool,
) Allocator.Error!void {
    if (maybe_attr_arg) |arg| {
        if (extractPlainStringLiteral(source, arg)) |lit| {
            if (std.mem.eql(u8, lit, "__class__")) {
                out_mutates_class.* = true;
                out_dynamic.* = true;
                return;
            }
            if (std.mem.eql(u8, lit, "__dict__")) {
                out_dynamic.* = true;
                return;
            }
            try appendUniqueSlice(gpa, out, lit);
            return;
        }
    }
    out_mutates_class.* = true;
    out_dynamic.* = true;
}

fn isSameNode(a: ts.Node, b: ts.Node) bool {
    return a.startByte() == b.startByte() and a.endByte() == b.endByte();
}

/// Returns true iff `dict_node` (`vars(self)` or `self.__dict__`) is used in a
/// strictly read-only position (e.g. `vars(self).get("k")`, `self.__dict__["k"]`
/// read, `"k" in vars(self)`, `len(vars(self))`). Any mutation or escape
/// (`d = vars(self)`, `.update(...)`, `vars(self)["k"] = ...`, passing to an
/// unknown function) returns false so the caller fails closed.
fn isReadOnlyDictUse(
    source: []const u8,
    dict_node: ts.Node,
    parent: ?ts.Node,
    grandparent: ?ts.Node,
    in_write_target: bool,
) bool {
    if (in_write_target) return false;
    const p = parent orelse return true;
    const pkind = p.kind();
    if (std.mem.eql(u8, pkind, "expression_statement")) return true;
    if (std.mem.eql(u8, pkind, "attribute")) {
        const obj = p.childByFieldName("object") orelse return false;
        if (!isSameNode(unwrapParens(obj), dict_node)) return false;
        const attr = p.childByFieldName("attribute") orelse return false;
        const aname = attr.text(source);
        return std.mem.eql(u8, aname, "get") or
            std.mem.eql(u8, aname, "keys") or
            std.mem.eql(u8, aname, "values") or
            std.mem.eql(u8, aname, "items") or
            std.mem.eql(u8, aname, "copy") or
            std.mem.eql(u8, aname, "__contains__") or
            std.mem.eql(u8, aname, "__len__") or
            std.mem.eql(u8, aname, "__getitem__");
    }
    if (std.mem.eql(u8, pkind, "subscript")) {
        const val = p.childByFieldName("value") orelse return false;
        return isSameNode(unwrapParens(val), dict_node);
    }
    if (std.mem.eql(u8, pkind, "comparison_operator") or
        std.mem.eql(u8, pkind, "not_operator"))
    {
        return true;
    }
    if (std.mem.eql(u8, pkind, "if_statement") or std.mem.eql(u8, pkind, "elif_clause")) {
        if (p.childByFieldName("condition")) |cond| {
            return isSameNode(unwrapParens(cond), dict_node);
        }
        return false;
    }
    if (std.mem.eql(u8, pkind, "argument_list")) {
        const gp = grandparent orelse return false;
        if (!std.mem.eql(u8, gp.kind(), "call")) return false;
        const fn_node = gp.childByFieldName("function") orelse return false;
        if (!std.mem.eql(u8, fn_node.kind(), "identifier")) return false;
        const fname = fn_node.text(source);
        return std.mem.eql(u8, fname, "len") or
            std.mem.eql(u8, fname, "bool") or
            std.mem.eql(u8, fname, "list") or
            std.mem.eql(u8, fname, "tuple") or
            std.mem.eql(u8, fname, "set") or
            std.mem.eql(u8, fname, "dict");
    }
    return false;
}

fn collectInstanceAttrWrites(
    gpa: Allocator,
    source: []const u8,
    body_block: ts.Node,
    first_param: ?[]const u8,
    out: *std.ArrayList([]const u8),
    out_dynamic: *bool,
    out_mutates_class: *bool,
) !void {
    var self_aliases: std.ArrayList([]const u8) = .empty;
    defer self_aliases.deinit(gpa);
    if (first_param) |fp| try self_aliases.append(gpa, fp);
    if (self_aliases.items.len == 0) return;

    // Pass 1: fixed-point collection of local aliases of `self` across
    // assignments, walrus (`:=`), `for` loops/comprehensions, `match`/`case`
    // patterns, and `with ... as` clauses.
    var iter: usize = 0;
    var changed = true;
    while (changed and iter < 16) : (iter += 1) {
        changed = false;
        var stack: std.ArrayList(ts.Node) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, body_block);
        while (stack.pop()) |current| {
            const kind = current.kind();
            if (std.mem.eql(u8, kind, "class_definition")) continue;
            if (std.mem.eql(u8, kind, "assignment")) {
                if (current.childByFieldName("left")) |left| {
                    if (current.childByFieldName("right")) |right| {
                        if (exprMayYieldAlias(source, right, self_aliases.items)) {
                            try collectAliasLhsIdentifiers(gpa, source, left, &self_aliases, &changed);
                        }
                    }
                }
            } else if (std.mem.eql(u8, kind, "named_expression")) {
                if (current.childByFieldName("name")) |name_node| {
                    if (current.childByFieldName("value")) |val| {
                        if (exprMayYieldAlias(source, val, self_aliases.items)) {
                            try collectAliasLhsIdentifiers(gpa, source, name_node, &self_aliases, &changed);
                        }
                    }
                }
            } else if (std.mem.eql(u8, kind, "for_statement") or std.mem.eql(u8, kind, "for_in_clause")) {
                if (current.childByFieldName("left")) |left| {
                    if (current.childByFieldName("right")) |right| {
                        if (exprMayYieldAlias(source, right, self_aliases.items)) {
                            try collectAliasLhsIdentifiers(gpa, source, left, &self_aliases, &changed);
                        }
                    }
                }
            } else if (std.mem.eql(u8, kind, "match_statement")) {
                const mbody = current.childByFieldName("body");
                var subject_has_alias = false;
                var mch = current.namedChildren();
                while (mch.next()) |ch| {
                    if (mbody != null and isSameNode(ch, mbody.?)) continue;
                    if (exprMayYieldAlias(source, ch, self_aliases.items)) {
                        subject_has_alias = true;
                        break;
                    }
                }
                if (subject_has_alias) {
                    if (mbody) |blk| {
                        var bch = blk.namedChildren();
                        while (bch.next()) |clause| {
                            if (!std.mem.eql(u8, clause.kind(), "case_clause")) continue;
                            var cch = clause.namedChildren();
                            while (cch.next()) |pat| {
                                if (!std.mem.eql(u8, pat.kind(), "case_pattern")) continue;
                                try collectMatchPatternAliases(gpa, source, pat, &self_aliases, &changed);
                            }
                        }
                    }
                }
            } else if (std.mem.eql(u8, kind, "as_pattern")) {
                if (current.childByFieldName("alias")) |alias_target| {
                    if (current.namedChild(0)) |val_expr| {
                        if (exprMayYieldAlias(source, val_expr, self_aliases.items)) {
                            try collectAliasLhsIdentifiers(gpa, source, alias_target, &self_aliases, &changed);
                        }
                    }
                }
            }
            try pushChildren(gpa, &stack, current);
        }
    }

    // Pass 2: parent-aware walk to record attribute writes through any `self`
    // alias, target-checked `setattr`/`delattr`/`__setattr__`/`__delattr__`,
    // and mutating/escaping uses of `vars(alias)` / `<alias>.__dict__`.
    const WalkItem = struct {
        node: ts.Node,
        parent: ?ts.Node,
        grandparent: ?ts.Node,
        in_write_target: bool,
    };
    var stack: std.ArrayList(WalkItem) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .node = body_block, .parent = null, .grandparent = null, .in_write_target = false });

    while (stack.pop()) |item| {
        const current = item.node;
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "class_definition")) continue;

        if (isAliasDictExpr(source, current, self_aliases.items)) {
            if (!isReadOnlyDictUse(source, current, item.parent, item.grandparent, item.in_write_target)) {
                out_dynamic.* = true;
            }
        }

        if (std.mem.eql(u8, kind, "assignment") or std.mem.eql(u8, kind, "augmented_assignment")) {
            if (current.childByFieldName("left")) |left| {
                try recordSelfAttrTargets(gpa, source, left, self_aliases.items, out, out_dynamic, out_mutates_class);
            }
        } else if (std.mem.eql(u8, kind, "delete_statement")) {
            try recordSelfAttrTargets(gpa, source, current, self_aliases.items, out, out_dynamic, out_mutates_class);
        } else if (std.mem.eql(u8, kind, "call")) {
            if (current.childByFieldName("function")) |callee| {
                const ckind = callee.kind();
                const args = current.childByFieldName("arguments");
                if (std.mem.eql(u8, ckind, "identifier")) {
                    const cname = callee.text(source);
                    if (std.mem.eql(u8, cname, "setattr") or std.mem.eql(u8, cname, "delattr")) {
                        if (args) |a| {
                            if (a.namedChild(0)) |target_arg| {
                                if (exprMayYieldAlias(source, target_arg, self_aliases.items)) {
                                    try recordDynamicAttrWrite(gpa, source, a.namedChild(1), out, out_dynamic, out_mutates_class);
                                }
                            }
                        }
                    }
                } else if (std.mem.eql(u8, ckind, "attribute")) {
                    if (callee.childByFieldName("attribute")) |attr| {
                        const aname = attr.text(source);
                        if (std.mem.eql(u8, aname, "__setattr__") or std.mem.eql(u8, aname, "__delattr__")) {
                            const obj = callee.childByFieldName("object");
                            if (obj != null and (exprMayYieldAlias(source, obj.?, self_aliases.items) or isSuperCallExpr(source, obj.?))) {
                                const attr_arg = if (args) |a| a.namedChild(0) else null;
                                try recordDynamicAttrWrite(gpa, source, attr_arg, out, out_dynamic, out_mutates_class);
                            } else if (args) |a| {
                                if (a.namedChild(0)) |target_arg| {
                                    if (exprMayYieldAlias(source, target_arg, self_aliases.items)) {
                                        try recordDynamicAttrWrite(gpa, source, a.namedChild(1), out, out_dynamic, out_mutates_class);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        const is_assign = std.mem.eql(u8, kind, "assignment") or std.mem.eql(u8, kind, "augmented_assignment");
        const is_del = std.mem.eql(u8, kind, "delete_statement");
        const is_sub = std.mem.eql(u8, kind, "subscript");
        const assign_left = if (is_assign) current.childByFieldName("left") else null;
        const sub_val = if (is_sub) current.childByFieldName("value") else null;
        const next_parent = if (std.mem.eql(u8, kind, "parenthesized_expression")) item.parent else current;
        const next_gp = if (std.mem.eql(u8, kind, "parenthesized_expression")) item.grandparent else item.parent;

        var idx = current.namedChildCount();
        while (idx > 0) {
            idx -= 1;
            const child = current.namedChild(idx) orelse continue;
            const child_write = if (is_del)
                true
            else if (is_assign and assign_left != null and isSameNode(child, assign_left.?))
                true
            else if (is_sub)
                item.in_write_target and sub_val != null and isSameNode(child, sub_val.?)
            else
                item.in_write_target;
            try stack.append(gpa, .{
                .node = child,
                .parent = next_parent,
                .grandparent = next_gp,
                .in_write_target = child_write,
            });
        }
    }
}

fn recordSelfAttrTargets(
    gpa: Allocator,
    source: []const u8,
    target: ts.Node,
    self_aliases: []const []const u8,
    out: *std.ArrayList([]const u8),
    out_dynamic: *bool,
    out_mutates_class: *bool,
) !void {
    if (self_aliases.len == 0) return;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, target);

    while (stack.pop()) |cur| {
        const kind = cur.kind();
        if (std.mem.eql(u8, kind, "attribute")) {
            const obj = cur.childByFieldName("object") orelse continue;
            const attr = cur.childByFieldName("attribute") orelse continue;
            if (std.mem.eql(u8, obj.kind(), "identifier") and sliceContainsName(self_aliases, obj.text(source))) {
                const attr_name = attr.text(source);
                if (std.mem.eql(u8, attr_name, "__class__")) {
                    out_mutates_class.* = true;
                    out_dynamic.* = true;
                } else if (std.mem.eql(u8, attr_name, "__dict__")) {
                    out_dynamic.* = true;
                } else {
                    try appendUniqueSlice(gpa, out, attr_name);
                }
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "subscript")) {
            if (cur.childByFieldName("value")) |val| {
                if (isAliasDictExpr(source, val, self_aliases)) {
                    out_dynamic.* = true;
                }
            }
            continue;
        }
        try pushChildren(gpa, &stack, cur);
    }
}

fn areClassDecoratorsAllowed(
    source: []const u8,
    stmt: Statement,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
) bool {
    if (!stmt.decorated) return true;
    var children = stmt.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        const ok = isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "dataclasses", "dataclass") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "typing", "final");
        if (!ok) return false;
    }
    return true;
}

fn areFunctionDecoratorsAllowed(
    source: []const u8,
    stmt: Statement,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
) bool {
    if (!stmt.decorated) return true;
    var children = stmt.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        const ok = isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "functools", "cache") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "functools", "lru_cache") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "abc", "abstractmethod") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "typing", "override");
        if (!ok) return false;
    }
    return true;
}

fn classifyMethod(
    source: []const u8,
    member: Statement,
    bindings: []const ModuleBinding,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
) MethodKind {
    if (!member.decorated) return .instance;
    var kind: MethodKind = .instance;
    var children = member.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        if (isUnshadowedBuiltinDecorator(source, child, binding_counts, wildcard, "staticmethod")) {
            kind = .staticmethod;
        } else if (isUnshadowedBuiltinDecorator(source, child, binding_counts, wildcard, "classmethod")) {
            kind = .classmethod;
        } else if (isUnshadowedBuiltinDecorator(source, child, binding_counts, wildcard, "property")) {
            kind = .property;
        } else if (isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "abc", "abstractmethod") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "functools", "cache") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "functools", "lru_cache") or
            isAllowlistedStdlibDecorator(source, child, bindings, binding_counts, wildcard, "typing", "override"))
        {
            // Identity-preserving decorator; keeps current `kind`.
        } else {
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
            try out.append(gpa, .{ .name = lname.text(source), .target = right });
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
            try out.append(gpa, .{ .name = left.text(source), .target = right });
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
            try decideBareName(builder, module, &.{}, written, false, module.is_stub)
        else if (std.mem.eql(u8, ekind, "attribute"))
            try decideAttribute(builder, module, null, &.{}, &.{}, expr, false, module.is_stub, false)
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

fn collectUnitWideBindings(
    gpa: Allocator,
    source: []const u8,
    root: ts.Node,
    out: *std.ArrayList([]const u8),
) !bool {
    out.clearRetainingCapacity();
    var wildcard = false;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);

    while (stack.pop()) |current| {
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "wildcard_import")) {
            wildcard = true;
            continue;
        }
        if (std.mem.eql(u8, kind, "global_statement")) {
            try collectIdentifiers(gpa, source, current, out);
            continue;
        }
        if (std.mem.eql(u8, kind, "named_expression")) {
            if (current.childByFieldName("name")) |name| try out.append(gpa, name.text(source));
        }
        try pushChildren(gpa, &stack, current);
    }
    return wildcard;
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

fn firstParameterName(source: []const u8, definition: ts.Node) ?[]const u8 {
    const params = definition.childByFieldName("parameters") orelse return null;
    var children = params.namedChildren();
    while (children.next()) |param| {
        const kind = param.kind();
        if (std.mem.eql(u8, kind, "identifier")) return param.text(source);
        if (std.mem.eql(u8, kind, "typed_parameter")) {
            const bound = param.namedChild(0) orelse return null;
            if (std.mem.eql(u8, bound.kind(), "identifier")) return bound.text(source);
            return null;
        }
        if (std.mem.eql(u8, kind, "default_parameter") or std.mem.eql(u8, kind, "typed_default_parameter")) {
            const name = param.childByFieldName("name") orelse return null;
            if (std.mem.eql(u8, name.kind(), "identifier")) return name.text(source);
            return null;
        }
        return null;
    }
    return null;
}

fn countBodyBindings(
    gpa: Allocator,
    source: []const u8,
    body_block: ts.Node,
    target_name: []const u8,
) !u32 {
    var body_bindings: std.ArrayList([]const u8) = .empty;
    defer body_bindings.deinit(gpa);
    try collectBindings(gpa, source, body_block, .definition, &body_bindings);
    var count: u32 = 0;
    for (body_bindings.items) |b| {
        if (std.mem.eql(u8, b, target_name)) count += 1;
    }
    return count;
}

fn isNameReboundInBody(
    gpa: Allocator,
    source: []const u8,
    body_block: ts.Node,
    target_name: []const u8,
) !bool {
    return (try countBodyBindings(gpa, source, body_block, target_name)) > 0;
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

/// Unwraps `type` node (`Optional[T]`, `T | None`, `None | T`) and resolves the
/// inner class name. Emits a `REFERENCES` fact from `emit_ref_from` when resolved.
fn isTypingOptional(module: ModuleScope, node: ts.Node) bool {
    const kind = node.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        return isStdlibSymbol(module.bindings, module.binding_counts, module.wildcard, node.text(module.source), "typing", "Optional");
    }
    if (std.mem.eql(u8, kind, "attribute")) {
        const obj = node.childByFieldName("object") orelse return false;
        const attr = node.childByFieldName("attribute") orelse return false;
        return std.mem.eql(u8, obj.kind(), "identifier") and
            std.mem.eql(u8, attr.text(module.source), "Optional") and
            isStdlibModule(module.bindings, module.binding_counts, module.wildcard, obj.text(module.source), "typing");
    }
    return false;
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
            if (std.mem.eql(u8, m.name, "__class_getitem__")) return false;
        }
        for (node.shadowed_members) |sm| {
            if (std.mem.eql(u8, sm, "__class_getitem__")) return false;
        }
    }
    return any_generic;
}

fn resolveTypeAnnotation(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    raw_type: ts.Node,
    emit_ref_from: ?u32,
) Allocator.Error!?ClassId {
    return resolveTypeAnnotationDepth(builder, module, raw_type, emit_ref_from, 0);
}

fn resolveTypeAnnotationDepth(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    raw_type: ts.Node,
    emit_ref_from: ?u32,
    depth: usize,
) Allocator.Error!?ClassId {
    if (depth >= 8) return null;
    const unwrapped = unwrapTypeNode(module, raw_type) orelse return null;
    const inner = unwrapped.node;
    const kind = inner.kind();
    const written = try builder.dupe(inner.text(module.source));
    if (written.len == 0) return null;

    // Follow PEP 695 / PEP 613 `TypeAlias` when uniquely bound at module level.
    if (std.mem.eql(u8, kind, "identifier") and !module.wildcard) {
        if ((module.binding_counts.get(written) orelse 0) == 1) {
            for (module.type_aliases) |ta| {
                if (std.mem.eql(u8, ta.name, written)) {
                    const alias_cid = (try resolveTypeAnnotationDepth(builder, module, ta.target, emit_ref_from, depth + 1)) orelse return null;
                    if (unwrapped.was_generic_subscript and !(try isSafeGenericSpecialization(module, alias_cid))) {
                        return null;
                    }
                    return alias_cid;
                }
            }
        }
    }

    const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier"))
        try decideBareName(builder, module, &.{}, written, true, true)
    else if (std.mem.eql(u8, kind, "attribute"))
        try decideAttribute(builder, module, null, &.{}, &.{}, inner, true, true, false)
    else
        return null;

    switch (decision) {
        .local => |idx| {
            const cid: ClassId = .{ .local = idx };
            if (unwrapped.was_generic_subscript and !(try isSafeGenericSpecialization(module, cid))) {
                return null;
            }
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
            if (unwrapped.was_generic_subscript and !(try isSafeGenericSpecialization(module, cid))) {
                return null;
            }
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
    was_generic_subscript: bool = false,
};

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
        if (std.mem.eql(u8, right.kind(), "none")) return .{ .node = left };
        if (std.mem.eql(u8, left.kind(), "none")) return .{ .node = right };
        return null;
    }
    // `T | None` or `None | T` (`binary_operator` outside `type` grammar)
    if (std.mem.eql(u8, kind, "binary_operator")) {
        const op = cur.childByFieldName("operator") orelse return null;
        if (!std.mem.eql(u8, op.text(module.source), "|")) return null;
        const left = unwrapSingleType(cur.childByFieldName("left") orelse return null);
        const right = unwrapSingleType(cur.childByFieldName("right") orelse return null);
        if (std.mem.eql(u8, right.kind(), "none")) return .{ .node = left };
        if (std.mem.eql(u8, left.kind(), "none")) return .{ .node = right };
        return null;
    }
    // `typing.Optional[T]` or `Box[int]` (generic class application)
    if (std.mem.eql(u8, kind, "subscript") or std.mem.eql(u8, kind, "generic_type")) {
        const val = unwrapSingleType(cur.childByFieldName("value") orelse cur.namedChild(0) orelse return null);
        if (isTypingOptional(module, val)) {
            if (cur.childByFieldName("subscript")) |sub| return .{ .node = unwrapSingleType(sub) };
            if (cur.namedChildCount() >= 2) {
                const tp = cur.namedChild(1).?;
                if (std.mem.eql(u8, tp.kind(), "type_parameter") and tp.namedChildCount() == 1) {
                    return .{ .node = unwrapSingleType(tp.namedChild(0).?) };
                }
                return .{ .node = unwrapSingleType(tp) };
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
        return .{ .node = val, .was_generic_subscript = true };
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

/// Returns true iff `cid` has a closed MRO where NO class defines or shadows
/// `__new__` and NO class mutates `self.__class__` (so `Cls(...)` guarantees
/// in CPython that the returned object's exact runtime class stays `Cls`).
fn isExactConstructorClass(module: ModuleScope, cid: ClassId) Allocator.Error!bool {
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

    for (mro) |ancestor_id| {
        const node = python_hierarchy.findClassNode(ancestor_id, module.local_nodes, module.context.external_classes) orelse return false;
        if (node.has_class_mutation) return false;
        for (node.methods) |m| {
            if (std.mem.eql(u8, m.name, "__new__")) return false;
        }
        for (node.shadowed_members) |sm| {
            if (std.mem.eql(u8, sm, "__new__")) return false;
        }
    }
    return true;
}

fn emitFunctionTypeRefsAndCollectLocalTypes(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    body: Body,
    locals: []const []const u8,
    out: *std.ArrayList(LocalVarType),
) !void {
    const block = body.definition.childByFieldName("body") orelse return;

    // 1. Return type annotation -> `REFERENCES`
    if (body.definition.childByFieldName("return_type")) |ret_type| {
        _ = try resolveTypeAnnotation(builder, module, ret_type, body.index);
    }

    // 2. Parameter annotations -> `REFERENCES` only. A parameter typed `p: Base`
    //    may receive a runtime subclass `Child(Base)`, so it never proves an
    //    exact runtime class for method dispatch. Collect parameter names so a
    //    later assignment `p = Cls()` in the body cannot retroactively claim an
    //    exact class for `p` before the assignment.
    var param_names: std.ArrayList([]const u8) = .empty;
    defer param_names.deinit(module.gpa);
    if (body.definition.childByFieldName("parameters")) |params| {
        try appendParameterNames(module.gpa, module.source, params, &param_names);
        var children = params.namedChildren();
        while (children.next()) |param| {
            const pkind = param.kind();
            var ptype_node: ?ts.Node = null;
            if (std.mem.eql(u8, pkind, "typed_parameter") or std.mem.eql(u8, pkind, "typed_default_parameter")) {
                ptype_node = param.childByFieldName("type");
            }
            if (ptype_node) |tn| {
                _ = try resolveTypeAnnotation(builder, module, tn, body.index);
            }
        }
    }

    // 3. Direct body assignments: emit `REFERENCES` for variable annotations,
    //    and record exact runtime class ONLY for a non-parameter single-binding
    //    direct constructor call `x = Cls(...)` whose class has no custom `__new__`,
    //    valid strictly AFTER `stmt.endByte()`.
    var stmts = block.namedChildren();
    while (stmts.next()) |stmt| {
        if (!std.mem.eql(u8, stmt.kind(), "expression_statement") or stmt.namedChildCount() != 1) continue;
        const expr = stmt.namedChild(0).?;
        if (!std.mem.eql(u8, expr.kind(), "assignment")) continue;
        const left = expr.childByFieldName("left") orelse continue;
        if (!std.mem.eql(u8, left.kind(), "identifier")) continue;
        const var_name = left.text(module.source);

        if (expr.childByFieldName("type")) |tn| {
            _ = try resolveTypeAnnotation(builder, module, tn, body.index);
        }

        if (sliceContainsName(param_names.items, var_name)) continue;

        if (expr.childByFieldName("right")) |rhs| {
            if (std.mem.eql(u8, rhs.kind(), "call")) {
                if (rhs.childByFieldName("function")) |callee| {
                    // Use the EXACT same scoping (`locals`, `allow_type_only = false`)
                    // as the runtime call itself so local shadowing is never bypassed!
                    const ckind = callee.kind();
                    const ctext = callee.text(module.source);
                    const cdec: CallDecision = if (std.mem.eql(u8, ckind, "identifier"))
                        try decideBareName(builder, module, locals, ctext, true, false)
                    else if (std.mem.eql(u8, ckind, "attribute"))
                        try decideAttribute(builder, module, body, locals, out.items, callee, true, false, false)
                    else
                        .{ .unresolved = "" };
                    const ctor_cid: ?ClassId = switch (cdec) {
                        .local => |idx| .{ .local = idx },
                        .external => |ext| .{ .external = ext.entity },
                        .unresolved => null,
                    };
                    if (ctor_cid) |cid| {
                        if ((try countBodyBindings(module.gpa, module.source, block, var_name)) == 1 and
                            try isExactConstructorClass(module, cid))
                        {
                            var local_assigned: std.ArrayList([]const u8) = .empty;
                            defer local_assigned.deinit(module.gpa);
                            var local_dynamic = false;
                            var local_mutates_class = false;
                            try collectInstanceAttrWrites(
                                module.gpa,
                                module.source,
                                block,
                                var_name,
                                &local_assigned,
                                &local_dynamic,
                                &local_mutates_class,
                            );
                            if (!local_mutates_class) {
                                const shadowed_slice = try local_assigned.toOwnedSlice(module.gpa);
                                errdefer if (shadowed_slice.len > 0) module.gpa.free(shadowed_slice);
                                try out.append(module.gpa, .{
                                    .name = var_name,
                                    .class_id = cid,
                                    .assigned_after_byte = stmt.endByte(),
                                    .shadowed_attrs = shadowed_slice,
                                    .has_dynamic_attrs = local_dynamic,
                                });
                            }
                        }
                    }
                }
            }
        }
    }
}

fn isKnownStdlibBaseClass(module: ModuleScope, base_expr: ts.Node) bool {
    var unwrapped = unwrapSingleType(base_expr);
    const rk = unwrapped.kind();
    if (std.mem.eql(u8, rk, "subscript") or std.mem.eql(u8, rk, "generic_type")) {
        unwrapped = unwrapSingleType(unwrapped.childByFieldName("value") orelse unwrapped.namedChild(0) orelse unwrapped);
    }
    const kind = unwrapped.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        const name = unwrapped.text(module.source);
        return isStdlibSymbol(module.bindings, module.binding_counts, module.wildcard, name, "typing", "Protocol") or
            isStdlibSymbol(module.bindings, module.binding_counts, module.wildcard, name, "typing", "Generic") or
            isStdlibSymbol(module.bindings, module.binding_counts, module.wildcard, name, "abc", "ABC");
    }
    if (std.mem.eql(u8, kind, "attribute")) {
        const obj = unwrapped.childByFieldName("object") orelse return false;
        const attr = unwrapped.childByFieldName("attribute") orelse return false;
        if (!std.mem.eql(u8, obj.kind(), "identifier")) return false;
        const aname = attr.text(module.source);
        if (std.mem.eql(u8, aname, "Protocol") or std.mem.eql(u8, aname, "Generic")) {
            return isStdlibModule(module.bindings, module.binding_counts, module.wildcard, obj.text(module.source), "typing");
        }
        if (std.mem.eql(u8, aname, "ABC")) {
            return isStdlibModule(module.bindings, module.binding_counts, module.wildcard, obj.text(module.source), "abc");
        }
    }
    return false;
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
            try decideBareName(builder, module, &.{}, written, true, module.is_stub)
        else if (std.mem.eql(u8, raw_kind, "attribute")) blk: {
            if (raw_base_expr.childByFieldName("attribute")) |attr| {
                designator = .{ .name = try builder.dupe(attr.text(module.source)) };
            }
            break :blk try decideAttribute(builder, module, null, &.{}, &.{}, raw_base_expr, true, module.is_stub, false);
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
    locals: []const []const u8,
    local_types: []const LocalVarType,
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
                try emitCall(builder, module, body.index, body, locals, local_types, current, callee);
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
                try emitCall(builder, module, null, null, &.{}, &.{}, current, callee);
            }
        }
        try pushChildren(gpa, &stack, current);
    }
}

fn emitCall(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    source_entity: ?u32,
    body: ?Body,
    locals: []const []const u8,
    local_types: []const LocalVarType,
    call: ts.Node,
    callee: ts.Node,
) !void {
    const written = try builder.dupe(callee.text(module.source));
    if (written.len == 0) return;

    const kind = callee.kind();
    var designator: model.Designator = .{ .name = "" };
    const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier")) blk: {
        designator = .{ .name = written };
        break :blk try decideBareName(builder, module, locals, written, false, false);
    } else if (std.mem.eql(u8, kind, "attribute")) blk: {
        if (callee.childByFieldName("attribute")) |attribute| {
            designator = .{ .name = try builder.dupe(attribute.text(module.source)) };
        }
        const call_has_args = if (call.childByFieldName("arguments")) |args_node|
            args_node.namedChildCount() > 0
        else
            false;
        break :blk try decideAttribute(builder, module, body, locals, local_types, callee, false, false, call_has_args);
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

fn checkAncestorPackages(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    dotted_mod_name: []const u8,
) !?[]const u8 {
    var i: usize = 0;
    while (i < dotted_mod_name.len) : (i += 1) {
        if (dotted_mod_name[i] != '.' or i == 0) continue;
        const anc = dotted_mod_name[0..i];
        const anc_res = module.context.lookup(anc) orelse continue;
        switch (anc_res) {
            .missing => {},
            .ambiguous => |count| return try builder.print(
                "{d} indexed Python modules establish ancestor `{s}`, so importing `{s}` is ambiguous",
                .{ count, anc, dotted_mod_name },
            ),
            .unique => |au| {
                try module.ensureProviderDependency(builder, au.unit);
                if (au.runtime_unit) |aru| try module.ensureProviderDependency(builder, aru);
                if (!au.is_package) {
                    return try builder.print(
                        "ancestor `{s}` is a module (not a package), blocking import of `{s}`",
                        .{ anc, dotted_mod_name },
                    );
                }
            },
        }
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
    if (try checkAncestorPackages(builder, module, mod_name)) |reason| {
        return .{ .unresolved = reason };
    }
    const res = module.context.lookup(mod_name) orelse {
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
        .ambiguous => |count| .{ .unresolved = try builder.print(
            "{d} indexed Python modules establish `{s}`, so the target is ambiguous",
            .{ count, mod_name },
        ) },
        .unique => |u| blk: {
            try module.ensureProviderDependency(builder, u.unit);
            if (u.runtime_unit) |ru| try module.ensureProviderDependency(builder, ru);
            const mode: python_modules.LookupMode = if (allow_type_only) .type else .runtime;
            if (mode == .runtime and u.runtime_unit == null) {
                break :blk .{ .unresolved = try builder.print(
                    "module `{s}` has only a `.pyi` stub indexed, which gives type evidence but no runtime target",
                    .{mod_name},
                ) };
            }
            const all_dynamic = switch (mode) {
                .type => u.type_all_dynamic,
                .runtime => u.runtime_all_dynamic,
            };
            const exports = switch (mode) {
                .type => u.type_exports,
                .runtime => u.runtime_exports,
            };
            if (all_dynamic) {
                break :blk .{ .unresolved = try builder.print(
                    "module `{s}` mutates `__all__` dynamically, so its export surface is open",
                    .{mod_name},
                ) };
            }
            for (exports) |exp| {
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
    locals: []const []const u8,
    name: []const u8,
    require_class: bool,
    allow_type_only: bool,
) !CallDecision {
    for (locals) |local| {
        if (std.mem.eql(u8, local, name)) {
            return .{ .unresolved = "a parameter or a binding in the enclosing definition has this name" };
        }
    }
    if (module.wildcard) {
        return .{ .unresolved = "the unit has a `from ... import *`, which can bind any module-level name" };
    }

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

fn resolveMethodViaMro(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    start_class: ClassId,
    skip_until_after: ?ClassId,
    method_name: []const u8,
    cls_receiver_only: bool,
    is_instance_receiver: bool,
) !CallDecision {
    const mro_res = try python_hierarchy.computeMro(
        module.gpa,
        start_class,
        module.local_nodes,
        module.context.external_classes,
    );
    const mro = switch (mro_res) {
        .closed => |list| list,
        else => return .{ .unresolved = mro_res.reason() },
    };
    defer module.gpa.free(mro);

    // Declare dependencies on every external provider unit in the MRO.
    for (mro) |cid| {
        if (python_hierarchy.findClassNode(cid, module.local_nodes, module.context.external_classes)) |node| {
            if (node.unit) |u| try module.ensureProviderDependency(builder, u);
        }
    }

    // For instance receivers (`obj.m()`), check the entire MRO for:
    // 1. custom `__getattribute__` (which intercepts ALL instance attribute lookups);
    // 2. dynamic instance attribute writes (`setattr`/`delattr`/`__dict__`/`__class__`);
    // 3. any `self.<method_name> = ...` (or alias) assignment shadowing class methods at runtime.
    if (is_instance_receiver and skip_until_after == null) {
        for (mro) |cid| {
            const node = python_hierarchy.findClassNode(cid, module.local_nodes, module.context.external_classes) orelse
                return .{ .unresolved = "ancestor class is not indexed in scope" };
            for (node.methods) |m| {
                if (std.mem.eql(u8, m.name, "__getattribute__")) {
                    return .{ .unresolved = "class hierarchy defines `__getattribute__`, which intercepts instance attribute lookup at runtime" };
                }
            }
            if (sliceContainsName(node.shadowed_members, "__getattribute__")) {
                return .{ .unresolved = "class hierarchy binds `__getattribute__`, which intercepts instance attribute lookup at runtime" };
            }
            if (node.has_dynamic_instance_attrs) {
                return .{ .unresolved = "class hierarchy mutates instance attributes dynamically (`setattr`/`delattr`/`__dict__`), which can shadow methods at runtime" };
            }
            if (sliceContainsName(node.instance_assigned_members, method_name)) {
                return .{ .unresolved = "an attribute assignment on `self` in the class hierarchy shadows this method at runtime" };
            }
        }
    }

    var start_idx: usize = 0;
    if (skip_until_after) |after_cls| {
        var found_pos: ?usize = null;
        for (mro, 0..) |cid, idx| {
            if (ClassId.eql(cid, after_cls)) {
                found_pos = idx;
                break;
            }
        }
        const pos = found_pos orelse
            return .{ .unresolved = "`super()` start class is not present in the enclosing class MRO" };
        start_idx = pos + 1;
    }

    for (mro[start_idx..]) |cid| {
        const node = python_hierarchy.findClassNode(cid, module.local_nodes, module.context.external_classes) orelse
            return .{ .unresolved = "ancestor class is not indexed in scope" };
        var count: u32 = 0;
        var chosen: MethodEntry = undefined;
        for (node.methods) |m| {
            if (!std.mem.eql(u8, m.name, method_name)) continue;
            count += 1;
            chosen = m;
        }
        const is_shadowed = sliceContainsName(node.shadowed_members, method_name);
        if (count == 0) {
            if (is_shadowed) {
                return .{ .unresolved = "class assigns or synthesizes this attribute (class assignment or `@dataclass`), shadowing inherited MRO lookup" };
            }
            continue;
        }
        if (is_shadowed) {
            return .{ .unresolved = "class body binds this attribute outside `def`, shadowing the method" };
        }
        if (count > 1) {
            return .{ .unresolved = "class declares more than one method with this name" };
        }
        if (chosen.kind == .decorated_other) {
            return .{ .unresolved = "target method carries a decorator outside the stdlib allowlist" };
        }
        if (chosen.kind == .property) {
            return .{ .unresolved = "target attribute is a `@property`, so calling it invokes the returned value rather than the getter directly" };
        }
        if (cls_receiver_only and chosen.kind == .instance) {
            return .{ .unresolved = "cannot resolve instance method through a class receiver without an explicit instance argument" };
        }
        return switch (chosen.target) {
            .local => |idx| .{ .local = idx },
            .external => |ext| .{ .external = ext },
        };
    }

    return .{ .unresolved = "no class in the closed MRO declares a method with this name" };
}

fn decideAttribute(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    body: ?Body,
    locals: []const []const u8,
    local_types: []const LocalVarType,
    attr_node: ts.Node,
    require_class: bool,
    allow_type_only: bool,
    call_has_args: bool,
) !CallDecision {
    const obj = attr_node.childByFieldName("object") orelse
        return .{ .unresolved = "attribute callee has no receiver object" };
    const attr = attr_node.childByFieldName("attribute") orelse
        return .{ .unresolved = "attribute callee has no attribute name" };
    const attr_name = attr.text(module.source);

    // 1. `super(Anchor, exact_receiver).m(...)`:
    //    In CPython, `super()` (0-arg) and `super(Anchor, self)` dispatch on the
    //    dynamic runtime MRO of `type(self)`, which can be any subclass even when
    //    a class is decorated with `@typing.final` (a static-only hint in CPython).
    //    Only 2-arg `super(Anchor, exact_receiver)` where `exact_receiver` is an
    //    exact class object or a direct constructor local (`x = Cls()`) has a
    //    statically established runtime MRO.
    if (!require_class and std.mem.eql(u8, obj.kind(), "call")) {
        if (obj.childByFieldName("function")) |super_fn| {
            if (std.mem.eql(u8, super_fn.kind(), "identifier") and std.mem.eql(u8, super_fn.text(module.source), "super")) {
                var super_shadowed = module.wildcard;
                for (locals) |l| {
                    if (std.mem.eql(u8, l, "super")) super_shadowed = true;
                }
                for (module.bindings) |mb| {
                    if (std.mem.eql(u8, mb.name, "super")) super_shadowed = true;
                }
                if (super_shadowed) {
                    return .{ .unresolved = "`super` is shadowed in scope" };
                }
                const args = obj.childByFieldName("arguments") orelse
                    return .{ .unresolved = "`super()` dispatches on the dynamic runtime MRO of the receiver, which may be a subclass in CPython" };
                if (args.namedChildCount() == 0) {
                    return .{ .unresolved = "`super()` dispatches on the dynamic runtime MRO of `self`, which may be a subclass in CPython (even under `@typing.final`)" };
                }
                if (args.namedChildCount() != 2) {
                    return .{ .unresolved = "`super(...)` call form is not supported" };
                }
                const first_arg = args.namedChild(0).?;
                const second_arg = args.namedChild(1).?;

                // Resolve anchor class (`first_arg`) using runtime scoping (`locals`, `allow_type_only = false`).
                const anchor_dec: CallDecision = if (std.mem.eql(u8, first_arg.kind(), "identifier"))
                    try decideBareName(builder, module, locals, first_arg.text(module.source), true, false)
                else if (std.mem.eql(u8, first_arg.kind(), "attribute"))
                    try decideAttribute(builder, module, body, locals, local_types, first_arg, true, false, false)
                else
                    .{ .unresolved = "" };
                const anchor_cid: ClassId = switch (anchor_dec) {
                    .local => |idx| .{ .local = idx },
                    .external => |ext| .{ .external = ext.entity },
                    .unresolved => return .{ .unresolved = "first argument to `super(Anchor, receiver)` does not resolve to a covered class" },
                };

                // Determine exact runtime MRO owner from `second_arg`:
                // either an exact-constructed local (`d = Diamond()`, assigned strictly
                // before this attribute access) or an exact class (`Diamond`).
                var receiver_cid: ?ClassId = null;
                var receiver_is_class = false;
                if (std.mem.eql(u8, second_arg.kind(), "identifier")) {
                    const rname = second_arg.text(module.source);
                    for (local_types) |lt| {
                        if (std.mem.eql(u8, lt.name, rname) and attr_node.startByte() > lt.assigned_after_byte) {
                            receiver_cid = lt.class_id;
                            break;
                        }
                    }
                    if (receiver_cid == null) {
                        const rdec = try decideBareName(builder, module, locals, rname, true, false);
                        switch (rdec) {
                            .local => |idx| {
                                receiver_cid = .{ .local = idx };
                                receiver_is_class = true;
                            },
                            .external => |ext| {
                                receiver_cid = .{ .external = ext.entity };
                                receiver_is_class = true;
                            },
                            .unresolved => {},
                        }
                    }
                } else if (std.mem.eql(u8, second_arg.kind(), "attribute")) {
                    const rdec = try decideAttribute(builder, module, body, locals, local_types, second_arg, true, false, false);
                    switch (rdec) {
                        .local => |idx| {
                            receiver_cid = .{ .local = idx };
                            receiver_is_class = true;
                        },
                        .external => |ext| {
                            receiver_cid = .{ .external = ext.entity };
                            receiver_is_class = true;
                        },
                        .unresolved => {},
                    }
                }
                const target_mro_cls = receiver_cid orelse
                    return .{ .unresolved = "`super(Anchor, receiver)` dispatches on the dynamic runtime MRO of `receiver`, which is not statically established (even under `@typing.final`)" };

                return try resolveMethodViaMro(
                    builder,
                    module,
                    target_mro_cls,
                    anchor_cid,
                    attr_name,
                    receiver_is_class and !call_has_args,
                    false,
                );
            }
        }
    }

    // 2. `self.m(...)` / `cls.m(...)` and `self.attr.m(...)` inside a covered method:
    //    In CPython, `self` / `cls` / `self.attr` may be a runtime subclass overriding
    //    the method, so dynamic dispatch stays unresolved rather than a false fact.
    if (!require_class) {
        if (body) |b| {
            if (b.enclosing_class_index != null and (b.method_kind == .instance or b.method_kind == .classmethod)) {
                if (firstParameterName(module.source, b.definition)) |first_param| {
                    if (std.mem.eql(u8, obj.kind(), "identifier") and std.mem.eql(u8, obj.text(module.source), first_param)) {
                        return .{ .unresolved = "receiver `self`/`cls` may be a runtime subclass overriding this method in CPython; dynamic dispatch is not resolved as a fact" };
                    }
                    if (std.mem.eql(u8, obj.kind(), "attribute")) {
                        const inner_obj = obj.childByFieldName("object");
                        if (inner_obj != null and std.mem.eql(u8, inner_obj.?.kind(), "identifier") and
                            std.mem.eql(u8, inner_obj.?.text(module.source), first_param))
                        {
                            return .{ .unresolved = "instance attribute receiver may hold a runtime subclass overriding this method in CPython; dynamic dispatch is not resolved as a fact" };
                        }
                    }
                }
            }
        }
    }

    // 3. Exact-constructed local variable receiver (`x = Cls(); x.m(...)` with no
    //    custom `__new__` or `__class__` mutation, assigned strictly before this attribute access):
    if (!require_class and std.mem.eql(u8, obj.kind(), "identifier")) {
        const obj_name = obj.text(module.source);
        for (local_types) |lt| {
            if (std.mem.eql(u8, lt.name, obj_name) and attr_node.startByte() > lt.assigned_after_byte) {
                if (lt.has_dynamic_attrs) {
                    return .{ .unresolved = "local instance has dynamic attribute mutations (`setattr`/`__dict__`), which can shadow methods at runtime" };
                }
                if (sliceContainsName(lt.shadowed_attrs, attr_name)) {
                    return .{ .unresolved = "local instance assigns this attribute directly, shadowing class method lookup at runtime" };
                }
                return try resolveMethodViaMro(builder, module, lt.class_id, null, attr_name, false, true);
            }
        }
    }

    // 4. Module-level binding: imported module or local/imported class (`ClassName.m()`).
    const obj_text = obj.text(module.source);
    const root_ident = leftmostIdentifier(module.source, obj) orelse
        return .{ .unresolved = "the callee is an attribute access on a non-name receiver" };

    for (locals) |local| {
        if (std.mem.eql(u8, local, root_ident)) {
            return .{ .unresolved = "the receiver name is bound locally in the enclosing definition" };
        }
    }
    if (module.wildcard) {
        return .{ .unresolved = "the unit has a `from ... import *`, which can bind any module-level name" };
    }

    var matches: u32 = 0;
    var binding: Binding = .other;
    var is_type_only = false;
    for (module.bindings) |entry| {
        if (!std.mem.eql(u8, entry.name, root_ident)) continue;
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
            if (!require_class and std.mem.eql(u8, obj.kind(), "identifier")) {
                if (module.findLocalClassByIndex(index) != null) {
                    return try resolveMethodViaMro(builder, module, .{ .local = index }, null, attr_name, false, false);
                }
            }
            return .{ .unresolved = "attribute access on a local definition that is not a covered class" };
        },
        .imported_module => |imp| {
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                return try resolveExternalSymbol(builder, module, imp.module_name, attr_name, require_class, allow_type_only);
            }
            if (imp.dotted_target) |target| {
                if (std.mem.eql(u8, obj_text, target)) {
                    return try resolveExternalSymbol(builder, module, target, attr_name, require_class, allow_type_only);
                }
            }
            return .{ .unresolved = "chained attribute access does not match an imported module path" };
        },
        .imported_from_package => |imp| {
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                if (try checkAncestorPackages(builder, module, imp.package_name)) |reason| {
                    return .{ .unresolved = reason };
                }
                if (!require_class) {
                    const as_cls = try resolveExternalSymbol(builder, module, imp.package_name, imp.member_name, true, allow_type_only);
                    switch (as_cls) {
                        .external => |ext| {
                            return try resolveMethodViaMro(builder, module, .{ .external = ext.entity }, null, attr_name, false, false);
                        },
                        else => {},
                    }
                }
                // Before falling back to submodule `pkg.sub`, verify that:
                // 1. every ancestor of `pkg` (checked above) and `pkg` itself is a package
                //    (or an implicit PEP 420 namespace directory, `.missing`), never a plain
                //    non-package `pkg.py` module;
                // 2. `pkg/__init__.py` (and any companion `__init__.pyi`) does NOT define
                //    `__getattr__`, dynamic `__all__`, or `import *`;
                // 3. `pkg` does NOT bind `sub` directly to a non-submodule attribute
                //    (whereas explicit `from . import sub` IS allowed to fall back).
                if (module.context.lookup(imp.package_name)) |pkg_res| {
                    switch (pkg_res) {
                        .ambiguous => |count| return .{ .unresolved = try builder.print(
                            "{d} indexed Python modules establish `{s}`, so package attribute vs submodule lookup is ambiguous",
                            .{ count, imp.package_name },
                        ) },
                        .unique => |pkg| {
                            try module.ensureProviderDependency(builder, pkg.unit);
                            if (pkg.runtime_unit) |ru| try module.ensureProviderDependency(builder, ru);
                            if (!pkg.is_package) {
                                return .{ .unresolved = try builder.print(
                                    "`{s}` is a module (not a package), so `{s}` cannot fall back to a submodule",
                                    .{ imp.package_name, imp.member_name },
                                ) };
                            }
                            if (pkg.all_dynamic or pkg.has_wildcard) {
                                return .{ .unresolved = try builder.print(
                                    "package `{s}` has dynamic `__all__` or `import *`, so submodule `{s}` may be shadowed by a package attribute",
                                    .{ imp.package_name, imp.member_name },
                                ) };
                            }
                            if (sliceContainsName(pkg.bound_names, "__getattr__")) {
                                return .{ .unresolved = try builder.print(
                                    "package `{s}` defines `__getattr__`, which intercepts `from {s} import {s}` before submodule loading",
                                    .{ imp.package_name, imp.package_name, imp.member_name },
                                ) };
                            }
                            if (sliceContainsName(pkg.bound_names, imp.member_name) and
                                !sliceContainsName(pkg.explicit_submodules, imp.member_name))
                            {
                                return .{ .unresolved = try builder.print(
                                    "package `{s}` binds `{s}` directly, shadowing any same-named submodule",
                                    .{ imp.package_name, imp.member_name },
                                ) };
                            }
                        },
                        .missing => {},
                    }
                }
                return try resolveExternalSymbol(builder, module, imp.submodule_name, attr_name, require_class, allow_type_only);
            }
            return .{ .unresolved = "chained attribute access on an imported member is not resolved" };
        },
        .invalid_relative_import => return .{ .unresolved = "relative import escapes above the import root" },
        else => return .{ .unresolved = "the callee is an attribute access; receiver is not an imported module or covered class" },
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
    inst_assigned_csv: []const u8,
    has_dynamic_inst: bool,
    has_class_mut: bool,
) !u32 {
    var labels: [11]model.ExtensionLabel = undefined;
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
    if (inst_assigned_csv.len > 0) {
        labels[count] = .{ .key = python_hierarchy.instance_assigned_key, .value = inst_assigned_csv };
        count += 1;
    }
    if (has_dynamic_inst) {
        labels[count] = .{ .key = python_hierarchy.dynamic_instance_attrs_key, .value = "true" };
        count += 1;
    }
    if (has_class_mut) {
        labels[count] = .{ .key = python_hierarchy.mutates_class_key, .value = "true" };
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
