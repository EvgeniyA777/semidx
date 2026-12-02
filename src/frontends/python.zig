//! Python frontend.
//!
//! Level 2 ([ADR 015](../../docs/adr/015_add_minimal_python_frontend.md),
//! [ADR 024](../../docs/adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md)):
//! grows only where the grammar exposes a construct with exact evidence, and
//! keeps every ambiguous, dynamic, or out-of-scope construct fail-closed with
//! an explicit `unresolved` reason. Python's own vocabulary stays in extension
//! payloads.
//!
//! Covered today:
//!
//! - top-level `def` / `async def` (`function`), top-level `class` (`class`),
//!   and direct `def` / `async def` methods (`method`, `container_path = class`);
//! - module-level `import`, `from ... import`, and relative imports resolved
//!   through `python_modules.Context` for cross-unit `CALLS` and base-class
//!   `REFERENCES`;
//! - inside covered function/method bodies and module-level executable code
//!   (`file` container): bare calls, imported module/symbol calls, and closed-
//!   class `self.m(...)` / `cls.m(...)` / `ClassName.m(...)` calls (including
//!   unshadowed bare `@staticmethod` and `@classmethod`);
//! - base-class `REFERENCES` on top-level `class` definitions.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const python_modules = @import("python_modules.zig");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .python;
pub const Context = python_modules.Context;

pub const version = std.fmt.comptimePrint("plan-027+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .python,
    .producer = .{ .name = "frontend.python", .version = version },
    .entity_roles = &.{ "function", "class", "method" },
    .relationship_kinds = &.{ .defines, .calls, .references },
    .coverage_note = "`def`, `async def`, and `class` statements directly in " ++
        "the module, and direct `def`/`async def` methods in top-level " ++
        "classes; module-level `import` / `from ... import` (including " ++
        "relative imports) resolved via `python_modules`; bare, imported, " ++
        "module-level (`file`), and closed-class `self.m()`/`cls.m()`/" ++
        "`ClassName.m()` calls (including unshadowed `@staticmethod`/" ++
        "`@classmethod`); and base-class `REFERENCES`. Every ambiguous, " ++
        "shadowed, wildcard-imported, decorated, or inherited target stays " ++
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

const MethodKind = enum {
    instance,
    classmethod,
    staticmethod,
    decorated_other,
};

const ClassMethod = struct {
    name: []const u8,
    index: u32,
    kind: MethodKind,
};

const ClosedClass = struct {
    name: []const u8,
    index: u32,
    /// True iff undecorated and has no base classes.
    is_closed: bool,
    methods: std.ArrayList(ClassMethod) = .empty,

    fn deinit(self: *ClosedClass, gpa: Allocator) void {
        self.methods.deinit(gpa);
    }
};

const Binding = union(enum) {
    definition: u32,
    decorated,
    imported_module: struct {
        module_name: []const u8,
        /// True for `import a.b` (no alias), where `a.b.fn()` is valid.
        dotted_target: ?[]const u8 = null,
    },
    imported_symbol: struct {
        module_name: []const u8,
        symbol_name: []const u8,
    },
    /// `from . import mod` may refer to symbol `mod` in the package `__init__.py`
    /// OR to submodule `<pkg>.mod`.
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
};

const ModuleScope = struct {
    source: []const u8,
    bindings: []const ModuleBinding,
    wildcard: bool,
    context: Context,
    classes: []const ClosedClass,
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

    fn findClassByIndex(self: ModuleScope, class_index: u32) ?*const ClosedClass {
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

/// Resolves a relative import (e.g. `..pkg.sub` with `dots = 2`, `tail = "pkg.sub"`)
/// against the current unit's dotted module path. Returns `null` if the relative
/// import escapes above the import root or the current unit has no valid module path.
fn resolveRelativeModule(
    allocator: Allocator,
    current_mod: ?python_modules.ModulePath,
    dots: usize,
    tail: ?[]const u8,
) Allocator.Error!?[]u8 {
    const cur = current_mod orelse return null;
    if (dots == 0) return null;

    // Package segments for the current unit:
    // - `pkg/__init__.py` (`is_package = true`, name = "pkg") -> ["pkg"]
    // - `pkg/sub.py` (`is_package = false`, name = "pkg.sub") -> ["pkg"]
    // - `app.py` (`is_package = false`, name = "app") -> []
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
    try list.append(allocator, try allocator.dupe(u8, value));
}

/// Collects every dotted Python module name referenced by top-level `import`
/// and `from ... import` statements in `root`. Used by `Analyzer` to build
/// `python_modules.Context` and register reader hints.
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
    var statements = root.namedChildren();
    while (statements.next()) |node| {
        const kind = node.kind();
        if (std.mem.eql(u8, kind, "import_statement")) {
            var children = node.namedChildren();
            while (children.next()) |child| {
                const ckind = child.kind();
                if (std.mem.eql(u8, ckind, "dotted_name")) {
                    const mod_name = child.text(source);
                    try appendUniqueString(allocator, &out, mod_name);
                    if (child.namedChild(0)) |first| {
                        try appendUniqueString(allocator, &out, first.text(source));
                    }
                } else if (std.mem.eql(u8, ckind, "aliased_import")) {
                    if (child.childByFieldName("name")) |name_node| {
                        try appendUniqueString(allocator, &out, name_node.text(source));
                    }
                }
            }
        } else if (std.mem.eql(u8, kind, "import_from_statement")) {
            const mod_node = node.childByFieldName("module_name") orelse continue;
            const mod_kind = mod_node.kind();
            var resolved_base: ?[]u8 = null;
            defer if (resolved_base) |b| allocator.free(b);

            if (std.mem.eql(u8, mod_kind, "dotted_name")) {
                resolved_base = try allocator.dupe(u8, mod_node.text(source));
            } else if (std.mem.eql(u8, mod_kind, "relative_import")) {
                const rel = parseRelativeImport(source, mod_node);
                resolved_base = try resolveRelativeModule(allocator, current_mod, rel.dots, rel.tail);
            }
            const base = resolved_base orelse continue;
            try appendUniqueString(allocator, &out, base);

            // Also request `<base>.<name>` in case `from pkg import sub` imports a submodule.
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
                    try appendUniqueString(allocator, &out, sub);
                }
            }
        }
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

    var bindings: std.ArrayList(ModuleBinding) = .empty;
    defer bindings.deinit(gpa);
    var bodies: std.ArrayList(Body) = .empty;
    defer bodies.deinit(gpa);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var module_exec_nodes: std.ArrayList(ts.Node) = .empty;
    defer module_exec_nodes.deinit(gpa);
    var classes: std.ArrayList(ClosedClass) = .empty;
    defer {
        for (classes.items) |*c| c.deinit(gpa);
        classes.deinit(gpa);
    }
    var declared_providers: std.ArrayList(model.SourceUnitId) = .empty;
    defer declared_providers.deinit(gpa);

    // Pre-pass: collect unit-wide `global`, `:=`, and `import *` so we know
    // `wildcard` and binding counts when emitting `python.exportable`.
    var unit_wide_names: std.ArrayList([]const u8) = .empty;
    defer unit_wide_names.deinit(gpa);
    const wildcard = try collectUnitWideBindings(gpa, source, root, &unit_wide_names);

    // Count module-level bindings per name so top-level definitions know if
    // they are uniquely bound and therefore exportable.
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

    const staticmethod_shadowed = wildcard or binding_counts.contains("staticmethod");
    const classmethod_shadowed = wildcard or binding_counts.contains("classmethod");

    // Main pass over top-level statements.
    var statements = root.namedChildren();
    while (statements.next()) |node| {
        if (carriesNothing(node)) continue;
        const kind = node.kind();

        if (std.mem.eql(u8, kind, "import_statement")) {
            try recordImportStatement(builder, gpa, source, node, &bindings);
            continue;
        }
        if (std.mem.eql(u8, kind, "import_from_statement")) {
            try recordImportFromStatement(builder, gpa, source, current_mod, node, &bindings);
            continue;
        }

        const statement = statementOf(node) orelse {
            // Other top-level statements: still collect module bindings, and
            // walk their calls attributed to `file` (unit container).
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
        const is_exportable = !statement.decorated and !wildcard and (binding_counts.get(name) orelse 0) == 1;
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
        try bindings.append(gpa, .{
            .name = name,
            .binding = if (statement.decorated) .decorated else .{ .definition = index },
        });

        if (!statement.is_class) {
            try bodies.append(gpa, .{ .index = index, .definition = statement.definition });
            continue;
        }

        const has_bases = statement.definition.childByFieldName("superclasses") != null;
        var cls: ClosedClass = .{
            .name = name,
            .index = index,
            .is_closed = !statement.decorated and !has_bases,
        };
        errdefer cls.deinit(gpa);

        const path = try builder.dupeSlice(&.{name});
        const body = statement.definition.childByFieldName("body");
        if (body) |class_body| {
            var members = class_body.namedChildren();
            while (members.next()) |member_node| {
                if (carriesNothing(member_node)) continue;
                const member = statementOf(member_node) orelse {
                    uncovered.note(member_node.kind(), .class_member);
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
                const member_index = try addDefinition(
                    builder,
                    scope,
                    member,
                    member_name,
                    "method",
                    path,
                    "`def` statement directly in the body of a top-level class in the analyzed source unit",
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
                const mkind = classifyMethod(source, member, staticmethod_shadowed, classmethod_shadowed);
                try cls.methods.append(gpa, .{
                    .name = member_name,
                    .index = member_index,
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

    const module: ModuleScope = .{
        .source = source,
        .bindings = bindings.items,
        .wildcard = wildcard,
        .context = context,
        .classes = classes.items,
        .declared_providers = &declared_providers,
        .gpa = gpa,
    };

    // Emit base-class `REFERENCES` for top-level classes that have `superclasses`.
    {
        var stmts = root.namedChildren();
        var cls_idx: usize = 0;
        while (stmts.next()) |node| {
            if (carriesNothing(node)) continue;
            const stmt = statementOf(node) orelse continue;
            if (!stmt.is_class) continue;
            if (stmt.definition.childByFieldName("name") == null) continue;
            if (cls_idx >= classes.items.len) break;
            const cls = classes.items[cls_idx];
            cls_idx += 1;
            if (stmt.definition.childByFieldName("superclasses")) |supers| {
                try emitBaseReferences(builder, module, cls.index, supers);
            }
        }
    }

    // Walk calls in covered function and method bodies.
    var locals: std.ArrayList([]const u8) = .empty;
    defer locals.deinit(gpa);
    for (bodies.items) |body| {
        locals.clearRetainingCapacity();
        try collectBindings(gpa, source, body.definition, .definition, &locals);
        try walkCalls(builder, module, body, locals.items, &uncovered);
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

fn classifyMethod(
    source: []const u8,
    member: Statement,
    staticmethod_shadowed: bool,
    classmethod_shadowed: bool,
) MethodKind {
    if (!member.decorated) return .instance;
    // Check if `member.outer` (`decorated_definition`) has exactly one decorator
    // and that decorator is a bare `staticmethod` or `classmethod` identifier.
    var dec_count: usize = 0;
    var sole_dec: ?[]const u8 = null;
    var children = member.outer.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "decorator")) continue;
        dec_count += 1;
        if (child.namedChildCount() == 1) {
            const expr = child.namedChild(0).?;
            if (std.mem.eql(u8, expr.kind(), "identifier")) {
                sole_dec = expr.text(source);
            }
        }
    }
    if (dec_count != 1) return .decorated_other;
    const dec = sole_dec orelse return .decorated_other;
    if (std.mem.eql(u8, dec, "staticmethod") and !staticmethod_shadowed) return .staticmethod;
    if (std.mem.eql(u8, dec, "classmethod") and !classmethod_shadowed) return .classmethod;
    return .decorated_other;
}

fn recordImportStatement(
    builder: *contract.BatchBuilder,
    gpa: Allocator,
    source: []const u8,
    node: ts.Node,
    bindings: *std.ArrayList(ModuleBinding),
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
        });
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

fn isNameReboundInBody(
    gpa: Allocator,
    source: []const u8,
    body_block: ts.Node,
    target_name: []const u8,
) !bool {
    var body_bindings: std.ArrayList([]const u8) = .empty;
    defer body_bindings.deinit(gpa);
    try collectBindings(gpa, source, body_block, .definition, &body_bindings);
    for (body_bindings.items) |b| {
        if (std.mem.eql(u8, b, target_name)) return true;
    }
    return false;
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

fn emitBaseReferences(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    class_index: u32,
    superclasses: ts.Node,
) !void {
    var children = superclasses.namedChildren();
    while (children.next()) |base_expr| {
        const kind = base_expr.kind();
        // Skip keyword arguments like `metaclass=ABCMeta`.
        if (std.mem.eql(u8, kind, "keyword_argument")) continue;

        const written = try builder.dupe(base_expr.text(module.source));
        if (written.len == 0) continue;

        var designator: model.Designator = .{ .name = written };
        const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier"))
            try decideBareName(builder, module, &.{}, written, true)
        else if (std.mem.eql(u8, kind, "attribute")) blk: {
            if (base_expr.childByFieldName("attribute")) |attr| {
                designator = .{ .name = try builder.dupe(attr.text(module.source)) };
            }
            break :blk try decideAttribute(builder, module, null, &.{}, base_expr, true);
        } else .{ .unresolved = "base class expression is not a simple or module-qualified name" };

        try builder.addRelationship(.{
            .kind = .references,
            .source = .{ .entity = class_index },
            .target = switch (decision) {
                .local => |idx| .{ .local = idx },
                .external => |ext| .{ .external = ext },
                .unresolved => .{ .designator = designator },
            },
            .evidence = evidenceOf(builder, base_expr, written),
            .resolution = switch (decision) {
                .local => .{ .fact = .{
                    .method = "base class naming a covered class in the analyzed source unit",
                } },
                .external => .{ .fact = .{
                    .method = "base class naming an exported class in an imported Python module",
                } },
                .unresolved => |explanation| .{ .unresolved = .{
                    .missing = .target_entity,
                    .explanation = explanation,
                } },
            },
        });
    }
}

fn walkCalls(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    body: Body,
    locals: []const []const u8,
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
                try emitCall(builder, module, body.index, body, locals, current, callee);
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
                try emitCall(builder, module, null, null, &.{}, current, callee);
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
    call: ts.Node,
    callee: ts.Node,
) !void {
    const written = try builder.dupe(callee.text(module.source));
    if (written.len == 0) return;

    const kind = callee.kind();
    var designator: model.Designator = .{ .name = "" };
    const decision: CallDecision = if (std.mem.eql(u8, kind, "identifier")) blk: {
        designator = .{ .name = written };
        break :blk try decideBareName(builder, module, locals, written, false);
    } else if (std.mem.eql(u8, kind, "attribute")) blk: {
        if (callee.childByFieldName("attribute")) |attribute| {
            designator = .{ .name = try builder.dupe(attribute.text(module.source)) };
        }
        break :blk try decideAttribute(builder, module, body, locals, callee, false);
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

fn resolveExternalSymbol(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    mod_name: []const u8,
    sym_name: []const u8,
    require_class: bool,
) !CallDecision {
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
            for (u.exports) |exp| {
                if (!std.mem.eql(u8, exp.name, sym_name)) continue;
                if (require_class and !std.mem.eql(u8, exp.role, "class")) {
                    break :blk .{ .unresolved = try builder.print(
                        "`{s}.{s}` is a `{s}`, not a class",
                        .{ mod_name, sym_name, exp.role },
                    ) };
                }
                break :blk .{ .external = .{ .entity = exp.entity, .provider = u.unit } };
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
    for (module.bindings) |entry| {
        if (!std.mem.eql(u8, entry.name, name)) continue;
        matches += 1;
        binding = entry.binding;
    }
    return switch (matches) {
        0 => .{ .unresolved = "nothing in the analyzed source unit binds this name at module level; it may be a builtin" },
        1 => switch (binding) {
            .definition => |index| blk: {
                if (require_class and module.findClassByIndex(index) == null) {
                    break :blk .{ .unresolved = "the one module-level binding of this name is not a class" };
                }
                break :blk .{ .local = index };
            },
            .decorated => .{ .unresolved = "the one module-level binding of this name is a decorated definition, whose decorators decide what the name is bound to" },
            .imported_symbol => |imp| try resolveExternalSymbol(builder, module, imp.module_name, imp.symbol_name, require_class),
            .imported_from_package => |imp| try resolveExternalSymbol(builder, module, imp.package_name, imp.member_name, require_class),
            .imported_module => .{ .unresolved = "this name is bound to an imported module, which is not directly callable" },
            .invalid_relative_import => .{ .unresolved = "relative import escapes above the import root" },
            .other => .{ .unresolved = "the one module-level binding of this name is not a covered definition" },
        },
        else => .{ .unresolved = "the analyzed source unit binds this name more than once at module level, by definition, assignment, import, `global`, or `:=`" },
    };
}

fn decideAttribute(
    builder: *contract.BatchBuilder,
    module: ModuleScope,
    body: ?Body,
    locals: []const []const u8,
    attr_node: ts.Node,
    require_class: bool,
) !CallDecision {
    const obj = attr_node.childByFieldName("object") orelse
        return .{ .unresolved = "attribute callee has no receiver object" };
    const attr = attr_node.childByFieldName("attribute") orelse
        return .{ .unresolved = "attribute callee has no attribute name" };
    const attr_name = attr.text(module.source);

    // 1. Check `self.m(...)` / `cls.m(...)` inside a covered method.
    if (!require_class) {
        if (body) |b| {
            if (b.enclosing_class_index) |cls_idx| {
                if (std.mem.eql(u8, obj.kind(), "identifier")) {
                    const obj_name = obj.text(module.source);
                    if (b.method_kind == .instance or b.method_kind == .classmethod) {
                        if (firstParameterName(module.source, b.definition)) |first_param| {
                            if (std.mem.eql(u8, obj_name, first_param)) {
                                const block = b.definition.childByFieldName("body") orelse
                                    return .{ .unresolved = "method has no body" };
                                if (try isNameReboundInBody(module.gpa, module.source, block, first_param)) {
                                    return .{ .unresolved = "the receiver parameter is rebound in the method body" };
                                }
                                const cls = module.findClassByIndex(cls_idx) orelse
                                    return .{ .unresolved = "enclosing class not found" };
                                return decideClosedClassMethod(cls, attr_name, b.method_kind == .classmethod);
                            }
                        }
                    }
                }
            }
        }
    }

    // 2. Check `<root>.<attr>` where `<root>` is a bare identifier or dotted chain
    //    matching an imported module or a closed local class.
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
    for (module.bindings) |entry| {
        if (!std.mem.eql(u8, entry.name, root_ident)) continue;
        matches += 1;
        binding = entry.binding;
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
                if (module.findClassByIndex(index)) |cls| {
                    return decideClosedClassMethod(cls, attr_name, false);
                }
            }
            return .{ .unresolved = "attribute access on a local definition that is not a closed class" };
        },
        .imported_module => |imp| {
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                return try resolveExternalSymbol(builder, module, imp.module_name, attr_name, require_class);
            }
            if (imp.dotted_target) |target| {
                if (std.mem.eql(u8, obj_text, target)) {
                    return try resolveExternalSymbol(builder, module, target, attr_name, require_class);
                }
            }
            return .{ .unresolved = "chained attribute access does not match an imported module path" };
        },
        .imported_from_package => |imp| {
            if (std.mem.eql(u8, obj.kind(), "identifier")) {
                // `from pkg import sub; sub.fn()` -> resolve `fn` in `pkg.sub`.
                return try resolveExternalSymbol(builder, module, imp.submodule_name, attr_name, require_class);
            }
            return .{ .unresolved = "chained attribute access on an imported member is not resolved" };
        },
        .invalid_relative_import => return .{ .unresolved = "relative import escapes above the import root" },
        else => return .{ .unresolved = "the callee is an attribute access; receiver is not an imported module or closed class" },
    }
}

fn decideClosedClassMethod(
    cls: *const ClosedClass,
    method_name: []const u8,
    cls_receiver_only: bool,
) CallDecision {
    if (!cls.is_closed) {
        return .{ .unresolved = "enclosing or target class has base classes or decorators, so method lookup requires MRO (not resolved in Level 2)" };
    }
    var count: u32 = 0;
    var chosen: ClassMethod = undefined;
    for (cls.methods.items) |m| {
        if (!std.mem.eql(u8, m.name, method_name)) continue;
        count += 1;
        chosen = m;
    }
    if (count == 0) {
        return .{ .unresolved = "closed class declares no direct method with this name" };
    }
    if (count > 1) {
        return .{ .unresolved = "closed class declares more than one method with this name" };
    }
    if (chosen.kind == .decorated_other) {
        return .{ .unresolved = "target method carries a decorator outside the `@staticmethod`/`@classmethod` allowlist" };
    }
    if (cls_receiver_only and chosen.kind == .instance) {
        return .{ .unresolved = "cannot resolve instance method through `cls` without an explicit instance" };
    }
    return .{ .local = chosen.index };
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
) !u32 {
    var labels: [4]model.ExtensionLabel = undefined;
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
