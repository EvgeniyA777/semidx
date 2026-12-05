//! Elixir module projection: which compiled `.ex` unit establishes a canonical
//! Elixir module name within Mix visibility boundaries, what public callables
//! it currently declares, and which `(module, callable)` pairs readers asked
//! about.
//!
//! Like `java_packages` and `java_members`, this is an analyzer projection, not
//! a shared-core entity or import edge. Everything returned in `elixir.Context`
//! is re-read from current graph facts (`defmodule`, `function`, and `macro`
//! definitions plus their `elixir.*` extension labels) without re-parsing
//! provider files. Between analyses it keeps only superset hints: which units
//! have declared a module name, and which units have read a `(module, callable)`
//! pair or module shape.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const elixir = @import("elixir.zig");

const model = core.model;
const Graph = core.Graph;

/// Only compiled `.ex` source units export modules across units (`ADR 019 §7`).
/// `.exs` scripts may read visible `.ex` providers, never act as providers.
pub fn isExProviderPath(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".ex");
}

/// Mix umbrella application prefix (`"apps/<app>"`) when `path` sits inside an
/// umbrella child directory, or `""` for a standalone Mix root.
pub fn appPrefix(path: []const u8) []const u8 {
    if (std.mem.startsWith(u8, path, "apps/")) {
        const rest = path["apps/".len..];
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
            if (slash > 0 and slash + 1 < rest.len) {
                return path[0 .. "apps/".len + slash];
            }
        }
    }
    return "";
}

/// Whether `path` sits in the `test` tree of its Mix application (`test/...`).
pub fn isTestTree(path: []const u8) bool {
    const prefix = appPrefix(path);
    const subpath = if (prefix.len > 0) path[prefix.len + 1 ..] else path;
    return std.mem.eql(u8, subpath, "test") or std.mem.startsWith(u8, subpath, "test/");
}

/// Mix visibility rule (`ADR 019 §7`): `provider_path` must be a `.ex` unit in
/// the same Mix application (`appPrefix`), and `main` units cannot see `test`
/// providers while `test` units can see both `main` and `test` providers.
pub fn isVisibleFrom(referring_path: []const u8, provider_path: []const u8) bool {
    if (!isExProviderPath(provider_path)) return false;
    if (!std.mem.eql(u8, appPrefix(referring_path), appPrefix(provider_path))) return false;
    return !isTestTree(provider_path) or isTestTree(referring_path);
}

fn isElixirFact(graph: *Graph, id: model.EntityId) bool {
    const fact = graph.currentDefinitionFact(id) orelse return false;
    return std.mem.eql(u8, fact.producer.name, elixir.capabilities.producer.name);
}

/// One current `defmodule` or `defprotocol` fact established by a compiled
/// `.ex` unit.
pub const DeclaredModule = struct {
    canonical_name: []const u8,
    entity: model.EntityId,
    role: []const u8,
    unit: model.SourceUnitId,
    exports_closed: bool,
    has_struct: bool,
    ambiguous_arities_raw: []const u8,
};

/// Current `defmodule` and `defprotocol` facts established by `unit` when
/// `unit` is a live `.ex` Elixir source unit. Stale, failed, or `.exs` units
/// yield nothing.
pub fn providerModulesOf(
    graph: *Graph,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList(DeclaredModule),
) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .elixir) return;
    if (!isExProviderPath(record.path)) return;

    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .elixir) continue;
        const is_container = std.mem.eql(u8, entity.identity.role, "defmodule") or
            std.mem.eql(u8, entity.identity.role, "defprotocol");
        if (!is_container) continue;
        if (!std.mem.eql(u8, entity.extension.namespace, "elixir")) continue;
        const canonical = entity.extension.get("elixir.module") orelse continue;
        if (canonical.len == 0) continue;
        if (!isElixirFact(graph, id)) continue;

        const exports_val = entity.extension.get(elixir.exports_label_key) orelse "open";
        const struct_val = entity.extension.get(elixir.struct_label_key) orelse "false";
        const ambig_raw = entity.extension.get(elixir.ambiguous_arities_key) orelse "";
        try out.append(gpa, .{
            .canonical_name = canonical,
            .entity = id,
            .role = entity.identity.role,
            .unit = unit,
            .exports_closed = std.mem.eql(u8, exports_val, "closed"),
            .has_struct = std.mem.eql(u8, struct_val, "true"),
            .ambiguous_arities_raw = ambig_raw,
        });
    }
}

/// Canonical Elixir module names attached to any container definition in `unit`,
/// used on path relocation (`recordRenames`) so moving a file across `lib/`,
/// `test/`, `apps/<app>/`, or `.ex`/`.exs` notifies every reader of its modules.
pub fn anyModuleNamesOf(
    graph: *Graph,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .elixir) return;

    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (entity.kind != .definition or entity.identity.language != .elixir) continue;
        const is_container = std.mem.eql(u8, entity.identity.role, "defmodule") or
            std.mem.eql(u8, entity.identity.role, "defprotocol");
        if (!is_container) continue;
        const canonical = entity.extension.get("elixir.module") orelse continue;
        if (canonical.len == 0) continue;
        var seen = false;
        for (out.items) |existing| {
            if (std.mem.eql(u8, existing, canonical)) {
                seen = true;
                break;
            }
        }
        if (!seen) try out.append(gpa, canonical);
    }
}

fn parseSignatureArity(signature: ?[]const u8) ?u32 {
    const sig = signature orelse return null;
    const slash = std.mem.lastIndexOfScalar(u8, sig, '/') orelse return null;
    if (slash + 1 >= sig.len) return null;
    return std.fmt.parseInt(u32, sig[slash + 1 ..], 10) catch null;
}

pub fn parseAritySpans(
    allocator: Allocator,
    raw: []const u8,
) Allocator.Error![]const elixir.AritySpan {
    if (raw.len == 0) return &.{};
    var spans: std.ArrayList(elixir.AritySpan) = .empty;
    var parts = std.mem.splitScalar(u8, raw, ',');
    while (parts.next()) |piece| {
        if (piece.len == 0) continue;
        const slash = std.mem.lastIndexOfScalar(u8, piece, '/') orelse continue;
        const name = piece[0..slash];
        const range_str = piece[slash + 1 ..];
        const dots = std.mem.indexOf(u8, range_str, "..") orelse continue;
        const min_arity = std.fmt.parseInt(u32, range_str[0..dots], 10) catch continue;
        const max_arity = std.fmt.parseInt(u32, range_str[dots + 2 ..], 10) catch continue;
        try spans.append(allocator, .{
            .name = name,
            .min_arity = min_arity,
            .arity = max_arity,
        });
    }
    return spans.items;
}

fn invokedHere(pairs: []const elixir.ModulePair, module_name: []const u8, callable_name: []const u8) bool {
    for (pairs) |pair| {
        if (std.mem.eql(u8, pair.module, module_name) and
            std.mem.eql(u8, pair.callable, callable_name))
        {
            return true;
        }
    }
    return false;
}

fn callablesOfModule(
    graph: *Graph,
    unit: model.SourceUnitId,
    canonical_module: []const u8,
    pairs: []const elixir.ModulePair,
    allocator: Allocator,
) Allocator.Error![]const elixir.ExternalCallable {
    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(allocator);
    try graph.definitionsInUnit(unit, &definitions, allocator);

    var callables: std.ArrayList(elixir.ExternalCallable) = .empty;
    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .elixir) continue;
        const is_function = if (std.mem.eql(u8, entity.identity.role, "function"))
            true
        else if (std.mem.eql(u8, entity.identity.role, "macro"))
            false
        else
            continue;
        const name = entity.identity.name orelse continue;
        if (!invokedHere(pairs, canonical_module, name)) continue;
        if (!std.mem.eql(u8, entity.extension.namespace, "elixir")) continue;
        const owner = entity.extension.get("elixir.module") orelse continue;
        if (!std.mem.eql(u8, owner, canonical_module)) continue;
        if (!isElixirFact(graph, id)) continue;

        const arity = parseSignatureArity(entity.identity.signature) orelse continue;
        const min_arity = if (entity.extension.get("elixir.min_arity")) |min_str|
            std.fmt.parseInt(u32, min_str, 10) catch arity
        else
            arity;
        const vis = entity.extension.get(elixir.visibility_key) orelse "private";
        const split_val = entity.extension.get(elixir.split_key) orelse "false";
        const construct_val = entity.extension.get("elixir.construct") orelse "";

        try callables.append(allocator, .{
            .name = name,
            .arity = arity,
            .min_arity = min_arity,
            .is_public = std.mem.eql(u8, vis, "public"),
            .is_function = is_function,
            .is_guard = std.mem.eql(u8, construct_val, "defguard") or std.mem.eql(u8, construct_val, "defguardp"),
            .split = std.mem.eql(u8, split_val, "true"),
            .target = .{ .entity = id, .provider = unit },
        });
    }
    return callables.items;
}

/// One exported property of a `.ex` unit that cross-unit Elixir call resolution
/// can depend on.
///
/// Module-level aspects have `callable = ""` and capture module presence/count,
/// `exports_closed`, and `ambiguous_arities` so readers of any callable in that
/// module wake when the module appears, disappears, duplicates, or changes its
/// export closedness. Callable-level aspects capture one `(name, arity,
/// min_arity, visibility, kind, split)` entry so adding, removing, or changing
/// `foo/2` wakes readers of `Mod.foo` without waking readers of `Mod.bar`.
pub const Aspect = struct {
    module: []const u8,
    callable: []const u8,
    role: []const u8 = "",
    count: u32,
    arity: u32 = 0,
    min_arity: u32 = 0,
    exports_closed: bool = false,
    has_struct: bool = false,
    ambiguous_arities: []const u8 = "",
    is_public: bool = false,
    is_function: bool = false,
    is_guard: bool = false,
    split: bool = false,

    pub fn sameDescriptor(a: Aspect, b: Aspect) bool {
        return std.mem.eql(u8, a.module, b.module) and
            std.mem.eql(u8, a.callable, b.callable) and
            std.mem.eql(u8, a.role, b.role) and
            a.arity == b.arity and
            a.min_arity == b.min_arity and
            a.exports_closed == b.exports_closed and
            a.has_struct == b.has_struct and
            std.mem.eql(u8, a.ambiguous_arities, b.ambiguous_arities) and
            a.is_public == b.is_public and
            a.is_function == b.is_function and
            a.is_guard == b.is_guard and
            a.split == b.split;
    }

    pub fn eql(a: Aspect, b: Aspect) bool {
        return a.sameDescriptor(b) and a.count == b.count;
    }
};

fn upsertAspect(gpa: Allocator, out: *std.ArrayList(Aspect), candidate: Aspect) Allocator.Error!void {
    for (out.items) |*existing| {
        if (existing.sameDescriptor(candidate)) {
            existing.count += candidate.count;
            return;
        }
    }
    try out.append(gpa, candidate);
}

/// Everything `unit` currently exposes to cross-unit Elixir call readers.
/// Strings are borrowed from `Graph`'s interned string pool.
pub fn aspectsOf(
    graph: *Graph,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList(Aspect),
) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .elixir) return;
    if (!isExProviderPath(record.path)) return;

    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .elixir) continue;
        if (!std.mem.eql(u8, entity.extension.namespace, "elixir")) continue;
        const canonical = entity.extension.get("elixir.module") orelse continue;
        if (canonical.len == 0) continue;
        if (!isElixirFact(graph, id)) continue;

        if (std.mem.eql(u8, entity.identity.role, "defmodule") or
            std.mem.eql(u8, entity.identity.role, "defprotocol"))
        {
            const exports_val = entity.extension.get(elixir.exports_label_key) orelse "open";
            const struct_val = entity.extension.get(elixir.struct_label_key) orelse "false";
            const ambig_raw = entity.extension.get(elixir.ambiguous_arities_key) orelse "";
            try upsertAspect(gpa, out, .{
                .module = canonical,
                .callable = "",
                .role = entity.identity.role,
                .count = 1,
                .exports_closed = std.mem.eql(u8, exports_val, "closed"),
                .has_struct = std.mem.eql(u8, struct_val, "true"),
                .ambiguous_arities = ambig_raw,
            });
            continue;
        }

        const is_function = if (std.mem.eql(u8, entity.identity.role, "function"))
            true
        else if (std.mem.eql(u8, entity.identity.role, "macro"))
            false
        else
            continue;
        const name = entity.identity.name orelse continue;
        const arity = parseSignatureArity(entity.identity.signature) orelse continue;
        const min_arity = if (entity.extension.get("elixir.min_arity")) |min_str|
            std.fmt.parseInt(u32, min_str, 10) catch arity
        else
            arity;
        const vis = entity.extension.get(elixir.visibility_key) orelse "private";
        const split_val = entity.extension.get(elixir.split_key) orelse "false";
        const construct_val = entity.extension.get("elixir.construct") orelse "";

        try upsertAspect(gpa, out, .{
            .module = canonical,
            .callable = name,
            .count = 1,
            .arity = arity,
            .min_arity = min_arity,
            .is_public = std.mem.eql(u8, vis, "public"),
            .is_function = is_function,
            .is_guard = std.mem.eql(u8, construct_val, "defguard") or std.mem.eql(u8, construct_val, "defguardp"),
            .split = std.mem.eql(u8, split_val, "true"),
        });
    }
}

/// Superset hints for cross-unit Elixir module declarers and `(module, callable)`
/// readers. Every hinted unit is re-read from `Graph` before use.
pub const Modules = struct {
    gpa: Allocator,
    names: std.heap.ArenaAllocator,
    declarers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
    pairs: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
    module_readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),

    pub fn init(gpa: Allocator) Modules {
        return .{
            .gpa = gpa,
            .names = std.heap.ArenaAllocator.init(gpa),
            .declarers = .empty,
            .pairs = .empty,
            .module_readers = .empty,
        };
    }

    pub fn deinit(self: *Modules) void {
        var decls = self.declarers.valueIterator();
        while (decls.next()) |list| list.deinit(self.gpa);
        self.declarers.deinit(self.gpa);

        var pair_lists = self.pairs.valueIterator();
        while (pair_lists.next()) |list| list.deinit(self.gpa);
        self.pairs.deinit(self.gpa);

        var mod_lists = self.module_readers.valueIterator();
        while (mod_lists.next()) |list| list.deinit(self.gpa);
        self.module_readers.deinit(self.gpa);

        self.names.deinit();
        self.* = undefined;
    }

    fn add(
        self: *Modules,
        table: *std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
        key: []const u8,
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        const slot = try table.getOrPut(self.gpa, key);
        if (!slot.found_existing) {
            slot.key_ptr.* = try self.names.allocator().dupe(u8, key);
            slot.value_ptr.* = .empty;
        }
        if (std.mem.indexOfScalar(model.SourceUnitId, slot.value_ptr.items, unit) == null) {
            try slot.value_ptr.append(self.gpa, unit);
        }
    }

    /// Remembers the canonical module names a just-indexed Elixir unit declared.
    pub fn note(self: *Modules, graph: *Graph, unit: model.SourceUnitId) Allocator.Error!void {
        var mod_names: std.ArrayList([]const u8) = .empty;
        defer mod_names.deinit(self.gpa);
        try anyModuleNamesOf(graph, unit, self.gpa, &mod_names);
        for (mod_names.items) |mod_name| {
            try self.add(&self.declarers, mod_name, unit);
        }
    }

    /// Remembers that `unit` asked about `module` (when `callable_name` is
    /// empty) or `module.callable`, at module and optional callable
    /// granularities.
    pub fn noteReader(
        self: *Modules,
        unit: model.SourceUnitId,
        module_name: []const u8,
        callable_name: []const u8,
    ) Allocator.Error!void {
        if (module_name.len == 0) return;
        try self.add(&self.module_readers, module_name, unit);
        if (callable_name.len == 0) return;
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(self.gpa);
        try buffer.appendSlice(self.gpa, module_name);
        try buffer.append(self.gpa, 0);
        try buffer.appendSlice(self.gpa, callable_name);
        try self.add(&self.pairs, buffer.items, unit);
    }

    /// Units that may read `module.callable` (or any callable of `module` when
    /// `callable` is empty).
    pub fn readersOf(
        self: *const Modules,
        module_name: []const u8,
        callable_name: []const u8,
        gpa: Allocator,
    ) Allocator.Error![]const model.SourceUnitId {
        if (callable_name.len == 0) {
            const list = self.module_readers.getPtr(module_name) orelse return &.{};
            return list.items;
        }
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(gpa);
        try buffer.appendSlice(gpa, module_name);
        try buffer.append(gpa, 0);
        try buffer.appendSlice(gpa, callable_name);
        const list = self.pairs.getPtr(buffer.items) orelse return &.{};
        return list.items;
    }

    pub fn candidates(self: *const Modules, module_name: []const u8) []const model.SourceUnitId {
        const list = self.declarers.getPtr(module_name) orelse return &.{};
        return list.items;
    }

    /// Assembles the cross-unit `elixir.Context` for `analyzed_unit` at
    /// `analyzed_path` over the `(module, callable)` pairs its source mentions.
    /// Same-unit modules (`candidate == analyzed_unit`) are omitted because
    /// `elixir.analyze` resolves them locally within the unit.
    pub fn contextFor(
        self: *const Modules,
        graph: *Graph,
        analyzed_unit: model.SourceUnitId,
        analyzed_path: []const u8,
        pairs: []const elixir.ModulePair,
        allocator: Allocator,
    ) Allocator.Error!elixir.Context {
        if (pairs.len == 0) return .empty;

        var entries: std.ArrayList(elixir.NamedExternalModule) = .empty;
        var decls: std.ArrayList(DeclaredModule) = .empty;
        defer decls.deinit(allocator);

        for (pairs) |pair| {
            const mod_name = pair.module;
            var already = false;
            for (entries.items) |existing| {
                if (std.mem.eql(u8, existing.name, mod_name)) {
                    already = true;
                    break;
                }
            }
            if (already) continue;

            var visible_count: u32 = 0;
            var hidden_count: u32 = 0;
            var unique_decl: ?DeclaredModule = null;

            for (self.candidates(mod_name)) |candidate_unit| {
                if (candidate_unit == analyzed_unit) continue;
                const cand_record = graph.unit(candidate_unit) orelse continue;

                decls.clearRetainingCapacity();
                try providerModulesOf(graph, candidate_unit, allocator, &decls);
                const in_scope = isVisibleFrom(analyzed_path, cand_record.path);

                for (decls.items) |decl| {
                    if (!std.mem.eql(u8, decl.canonical_name, mod_name)) continue;
                    if (in_scope) {
                        visible_count += 1;
                        if (visible_count == 1) unique_decl = decl;
                    } else {
                        hidden_count += 1;
                    }
                }
            }

            if (visible_count == 1) {
                const chosen = unique_decl.?;
                const ambig_spans = try parseAritySpans(allocator, chosen.ambiguous_arities_raw);
                const callables = try callablesOfModule(graph, chosen.unit, mod_name, pairs, allocator);
                try entries.append(allocator, .{
                    .name = mod_name,
                    .resolution = .{ .unique = .{
                        .entity = chosen.entity,
                        .role = chosen.role,
                        .unit = chosen.unit,
                        .exports_closed = chosen.exports_closed,
                        .has_struct = chosen.has_struct,
                        .ambiguous_arities = ambig_spans,
                        .callables = callables,
                    } },
                });
            } else if (visible_count > 1) {
                try entries.append(allocator, .{
                    .name = mod_name,
                    .resolution = .{ .ambiguous = visible_count },
                });
            } else if (hidden_count > 0) {
                try entries.append(allocator, .{
                    .name = mod_name,
                    .resolution = .{ .out_of_scope = hidden_count },
                });
            }
        }

        return .{ .modules = entries.items };
    }
};
