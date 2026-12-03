//! Python module projection: which `.py` unit establishes a dotted Python
//! module name under the repository root (or `src/` layout), which single
//! undecorated top-level `def`/`class` symbols (and explicit re-exports) it
//! exports, static `__all__` filtering, external class hierarchy descriptors,
//! and which units read each module name.
//!
//! Like `elixir_modules` and `java_packages`, this is an analyzer projection,
//! not a shared-core entity or import edge.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const python = @import("python.zig");
const python_hierarchy = @import("python_hierarchy.zig");

const model = core.model;
const Graph = core.Graph;

pub const exportable_key = "python.exportable";

pub fn isPyProviderPath(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".py") or std.mem.endsWith(u8, path, ".pyi");
}

pub const ModulePath = struct {
    name: []u8,
    is_package: bool,
    is_stub: bool = false,
};

fn isPythonIdentifier(segment: []const u8) bool {
    if (segment.len == 0) return false;
    const first = segment[0];
    if (!std.ascii.isAlphabetic(first) and first != '_') return false;
    for (segment[1..]) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    }
    return true;
}

pub fn moduleNameForPath(allocator: Allocator, path: []const u8) Allocator.Error!?ModulePath {
    const is_stub = std.mem.endsWith(u8, path, ".pyi");
    if (!is_stub and !std.mem.endsWith(u8, path, ".py")) return null;
    const ext_len: usize = if (is_stub) ".pyi".len else ".py".len;
    const stripped_src = if (std.mem.startsWith(u8, path, "src/"))
        path["src/".len..]
    else
        path;
    if (stripped_src.len <= ext_len) return null;
    var stem = stripped_src[0 .. stripped_src.len - ext_len];
    var is_package = false;
    if (std.mem.eql(u8, stem, "__init__")) return null;
    if (std.mem.endsWith(u8, stem, "/__init__")) {
        stem = stem[0 .. stem.len - "/__init__".len];
        is_package = true;
    }
    if (stem.len == 0) return null;

    var iter = std.mem.splitScalar(u8, stem, '/');
    while (iter.next()) |seg| {
        if (!isPythonIdentifier(seg)) return null;
    }

    const dotted = try allocator.dupe(u8, stem);
    for (dotted) |*ch| {
        if (ch.* == '/') ch.* = '.';
    }
    return .{ .name = dotted, .is_package = is_package, .is_stub = is_stub };
}

fn isPythonFact(graph: *Graph, id: model.EntityId) bool {
    const fact = graph.currentDefinitionFact(id) orelse return false;
    return std.mem.eql(u8, fact.producer.name, python.capabilities.producer.name);
}

/// One explicit re-export (`from .sub import Foo [as Bar]`) declared at module level.
pub const Reexport = struct {
    local_name: []const u8,
    target_module: []const u8,
    target_name: []const u8,
};

pub const AllFilter = union(enum) {
    none,
    static: []const []const u8,
    dynamic,
};

/// Per-unit export metadata (static `__all__` and explicit re-exports) stored
/// by `Modules.noteSurface` when a `.py` unit is analyzed.
pub const ModuleSurface = struct {
    all_filter: AllFilter = .none,
    reexports: []const Reexport = &.{},
    /// Every module-level name bound in this unit (including non-def assignments
    /// such as `sub = Other()` in `pkg/__init__.py` that shadow submodules).
    bound_names: []const []const u8 = &.{},
    /// Package-level single-binding explicit imports of same-named submodules
    /// (e.g. `from . import sub` in `pkg/__init__.py`).
    explicit_submodules: []const []const u8 = &.{},
    /// True if the unit contains `from ... import *`.
    has_wildcard: bool = false,

    pub fn deinit(self: *ModuleSurface, gpa: Allocator) void {
        switch (self.all_filter) {
            .static => |items| {
                for (items) |s| gpa.free(s);
                gpa.free(items);
            },
            else => {},
        }
        for (self.reexports) |r| {
            gpa.free(r.local_name);
            gpa.free(r.target_module);
            gpa.free(r.target_name);
        }
        if (self.reexports.len > 0) gpa.free(self.reexports);
        for (self.bound_names) |bn| gpa.free(bn);
        if (self.bound_names.len > 0) gpa.free(self.bound_names);
        for (self.explicit_submodules) |es| gpa.free(es);
        if (self.explicit_submodules.len > 0) gpa.free(self.explicit_submodules);
        self.* = .{};
    }

    pub fn bindsName(self: *const ModuleSurface, name: []const u8) bool {
        for (self.bound_names) |bn| {
            if (std.mem.eql(u8, bn, name)) return true;
        }
        return false;
    }

    pub fn allowsName(self: *const ModuleSurface, name: []const u8) bool {
        return switch (self.all_filter) {
            .none => true,
            .dynamic => false,
            .static => |items| blk: {
                for (items) |allowed| {
                    if (std.mem.eql(u8, allowed, name)) break :blk true;
                }
                break :blk false;
            },
        };
    }
};

pub const ExportedSymbol = struct {
    name: []const u8,
    entity: model.EntityId,
    /// Unit that defines `entity` (may differ from the importing module when re-exported).
    provider_unit: model.SourceUnitId,
    /// All intermediate & leaf units traversed along a re-export chain, so consumers
    /// declare `DraftDependency` on every hop.
    chain_units: []const model.SourceUnitId = &.{},
    role: []const u8,
    /// False when `unit` is a `.pyi` stub whose companion `.py` runtime file does
    /// not confirm a matching single-binding export of the same role (e.g. `sub = Other()`).
    /// Type-only lookups (`REFERENCES`) may still use the stub; runtime `CALLS` must not.
    runtime_confirmed: bool = true,
};

pub const ModuleResolution = union(enum) {
    missing,
    ambiguous: u32,
    unique: struct {
        unit: model.SourceUnitId,
        /// Companion `.py` runtime unit when `unit` is a `.pyi` stub.
        runtime_unit: ?model.SourceUnitId = null,
        is_package: bool,
        all_dynamic: bool,
        has_wildcard: bool,
        bound_names: []const []const u8,
        explicit_submodules: []const []const u8,
        exports: []const ExportedSymbol,
    },
};

pub const ContextEntry = struct {
    module_name: []const u8,
    resolution: ModuleResolution,
};

pub const Context = struct {
    entries: []const ContextEntry = &.{},
    external_classes: []const python_hierarchy.ClassNode = &.{},
    /// Every dotted module name inspected (including intermediate and leaf
    /// re-export targets) so `Analyzer` registers reader hints for all of them.
    traversed_modules: []const []const u8 = &.{},

    pub fn lookup(self: *const Context, module_name: []const u8) ?ModuleResolution {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.module_name, module_name)) return entry.resolution;
        }
        return null;
    }
};

pub const Aspect = struct {
    module_name: []const u8,
    /// Empty for module-presence, `"name"` for top-level symbols, `"Cls.m"` for methods.
    symbol_name: []const u8,
    role: []const u8,
    /// Extra detail (e.g. `bases_closed`, `method_kind`, `reexport`).
    detail: []const u8,
    exportable: bool,

    pub fn eql(a: Aspect, b: Aspect) bool {
        return a.exportable == b.exportable and
            std.mem.eql(u8, a.module_name, b.module_name) and
            std.mem.eql(u8, a.symbol_name, b.symbol_name) and
            std.mem.eql(u8, a.role, b.role) and
            std.mem.eql(u8, a.detail, b.detail);
    }
};

fn appendAspect(
    gpa: Allocator,
    out: *std.ArrayList(Aspect),
    module_name: []const u8,
    symbol_name: []const u8,
    role: []const u8,
    detail: []const u8,
    exportable: bool,
) Allocator.Error!void {
    const mod_dup = try gpa.dupe(u8, module_name);
    errdefer gpa.free(mod_dup);
    const sym_dup: []const u8 = if (symbol_name.len > 0) try gpa.dupe(u8, symbol_name) else "";
    errdefer if (sym_dup.len > 0) gpa.free(sym_dup);
    const det_dup: []const u8 = if (detail.len > 0) try gpa.dupe(u8, detail) else "";
    errdefer if (det_dup.len > 0) gpa.free(det_dup);
    try out.append(gpa, .{
        .module_name = mod_dup,
        .symbol_name = sym_dup,
        .role = role,
        .detail = det_dup,
        .exportable = exportable,
    });
}

pub fn aspectsOf(
    graph: *Graph,
    modules: *const Modules,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList(Aspect),
) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .python) return;
    const mod = (try moduleNameForPath(gpa, record.path)) orelse return;
    defer gpa.free(mod.name);

    try appendAspect(
        gpa,
        out,
        mod.name,
        "",
        if (mod.is_package) "package" else "module",
        if (mod.is_stub) "stub" else "",
        true,
    );

    // Include `ModuleSurface` (`__all__`, re-exports, wildcard, bound names, and
    // explicit submodule imports) so edits invalidate transitive readers in `Upkeep`.
    if (modules.surfaces.getPtr(unit)) |surf| {
        switch (surf.all_filter) {
            .none => {},
            .dynamic => try appendAspect(gpa, out, mod.name, "__all__", "all", "dynamic", false),
            .static => |items| {
                for (items) |item| {
                    try appendAspect(gpa, out, mod.name, "__all__", "all", item, true);
                }
            },
        }
        for (surf.reexports) |r| {
            const target = try std.fmt.allocPrint(gpa, "{s}.{s}", .{ r.target_module, r.target_name });
            defer gpa.free(target);
            try appendAspect(gpa, out, mod.name, r.local_name, "reexport", target, true);
        }
        if (surf.has_wildcard) {
            try appendAspect(gpa, out, mod.name, "*", "wildcard", "", false);
        }
        for (surf.bound_names) |bn| {
            try appendAspect(gpa, out, mod.name, bn, "bound", "", false);
        }
        for (surf.explicit_submodules) |es| {
            try appendAspect(gpa, out, mod.name, es, "explicit_submodule", "", true);
        }
    }

    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .python) continue;
        if (!isPythonFact(graph, id)) continue;
        const sym_name = entity.identity.name orelse continue;

        if (entity.identity.container_path.len == 0) {
            const exp_val = entity.extension.get(exportable_key) orelse "false";
            const is_exp = std.mem.eql(u8, exp_val, "true");
            const bc = entity.extension.get(python_hierarchy.bases_closed_key) orelse "";
            const sh = entity.extension.get(python_hierarchy.shadowed_members_key) orelse "";
            const ia = entity.extension.get(python_hierarchy.instance_assigned_key) orelse "";
            const da = entity.extension.get(python_hierarchy.dynamic_instance_attrs_key) orelse "";
            const mc = entity.extension.get(python_hierarchy.mutates_class_key) orelse "";
            const ig = entity.extension.get(python_hierarchy.inherits_generic_key) orelse "";
            const detail = try std.fmt.allocPrint(gpa, "{s}|{s}|{s}|{s}|{s}|{s}", .{ bc, sh, ia, da, mc, ig });
            defer gpa.free(detail);
            try appendAspect(gpa, out, mod.name, sym_name, entity.identity.role, detail, is_exp);
        } else if (entity.identity.container_path.len == 1 and std.mem.eql(u8, entity.identity.role, "method")) {
            const mkind = entity.extension.get(python_hierarchy.method_kind_key) orelse "instance";
            const qualified = try std.fmt.allocPrint(gpa, "{s}.{s}", .{ entity.identity.container_path[0], sym_name });
            defer gpa.free(qualified);
            try appendAspect(gpa, out, mod.name, qualified, "method", mkind, true);
        }
    }
}

pub fn freeAspects(gpa: Allocator, list: *std.ArrayList(Aspect)) void {
    for (list.items) |a| {
        gpa.free(a.module_name);
        if (a.symbol_name.len > 0) gpa.free(a.symbol_name);
        if (a.detail.len > 0) gpa.free(a.detail);
    }
    list.clearRetainingCapacity();
}

pub fn anyModuleNameOf(
    graph: *Graph,
    unit: model.SourceUnitId,
    gpa: Allocator,
) Allocator.Error!?[]u8 {
    const record = graph.unit(unit) orelse return null;
    if (!record.isLive() or record.language != .python) return null;
    const mod = (try moduleNameForPath(gpa, record.path)) orelse return null;
    return mod.name;
}

pub const Modules = struct {
    gpa: Allocator,
    providers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,
    surfaces: std.AutoHashMapUnmanaged(model.SourceUnitId, ModuleSurface) = .empty,

    pub fn init(gpa: Allocator) Modules {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Modules) void {
        var pit = self.providers.iterator();
        while (pit.next()) |entry| {
            self.gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.gpa);
        }
        self.providers.deinit(self.gpa);

        var rit = self.readers.iterator();
        while (rit.next()) |entry| {
            self.gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.gpa);
        }
        self.readers.deinit(self.gpa);

        var sit = self.surfaces.valueIterator();
        while (sit.next()) |surf| {
            surf.deinit(self.gpa);
        }
        self.surfaces.deinit(self.gpa);
    }

    fn addUnit(
        self: *Modules,
        map: *std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
        module_name: []const u8,
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        const gop = try map.getOrPut(self.gpa, module_name);
        if (!gop.found_existing) {
            errdefer _ = map.remove(module_name);
            gop.key_ptr.* = try self.gpa.dupe(u8, module_name);
            gop.value_ptr.* = .empty;
        }
        for (gop.value_ptr.items) |existing| {
            if (existing == unit) return;
        }
        try gop.value_ptr.append(self.gpa, unit);
    }

    pub fn note(self: *Modules, graph: *Graph, unit: model.SourceUnitId) Allocator.Error!void {
        const record = graph.unit(unit) orelse return;
        if (!record.isLive() or record.language != .python) return;
        const mod = (try moduleNameForPath(self.gpa, record.path)) orelse return;
        defer self.gpa.free(mod.name);
        try self.addUnit(&self.providers, mod.name, unit);
    }

    pub fn noteSurface(
        self: *Modules,
        unit: model.SourceUnitId,
        surface: ModuleSurface,
    ) Allocator.Error!void {
        const gop = try self.surfaces.getOrPut(self.gpa, unit);
        if (gop.found_existing) {
            gop.value_ptr.deinit(self.gpa);
        }
        gop.value_ptr.* = surface;
    }

    pub fn noteReader(self: *Modules, reader: model.SourceUnitId, module_name: []const u8) Allocator.Error!void {
        try self.addUnit(&self.readers, module_name, reader);
    }

    pub fn readersOf(
        self: *const Modules,
        module_name: []const u8,
        gpa: Allocator,
        out: *std.ArrayList(model.SourceUnitId),
    ) Allocator.Error!void {
        const list = self.readers.get(module_name) orelse return;
        for (list.items) |u| {
            var seen = false;
            for (out.items) |existing| {
                if (existing == u) {
                    seen = true;
                    break;
                }
            }
            if (!seen) try out.append(gpa, u);
        }
    }

    const SingleProvider = struct {
        unit: model.SourceUnitId,
        runtime_unit: ?model.SourceUnitId = null,
        is_package: bool,
    };

    fn lookupUniqueProvider(
        self: *const Modules,
        graph: *Graph,
        mod_name: []const u8,
        allocator: Allocator,
    ) Allocator.Error!union(enum) { missing, ambiguous: u32, unique: SingleProvider } {
        var stub_count: u32 = 0;
        var impl_count: u32 = 0;
        var chosen_stub: SingleProvider = undefined;
        var chosen_impl: SingleProvider = undefined;
        if (self.providers.get(mod_name)) |unit_list| {
            for (unit_list.items) |u| {
                const record = graph.unit(u) orelse continue;
                if (!record.isLive() or record.language != .python) continue;
                const actual = (try moduleNameForPath(allocator, record.path)) orelse continue;
                if (!std.mem.eql(u8, actual.name, mod_name)) continue;
                if (actual.is_stub) {
                    stub_count += 1;
                    chosen_stub = .{ .unit = u, .is_package = actual.is_package };
                } else {
                    impl_count += 1;
                    chosen_impl = .{ .unit = u, .is_package = actual.is_package };
                }
            }
        }
        // PEP 484 stub precedence: 1 `.pyi` stub pairs with at most 1 matching `.py`
        // file (must agree on `is_package`); attach `runtime_unit` so runtime bindings
        // in `.py` (like `sub = Other()` or `__getattr__`) are never hidden by `.pyi`!
        if (stub_count == 1 and impl_count == 0) return .{ .unique = chosen_stub };
        if (stub_count == 1 and impl_count == 1) {
            if (chosen_stub.is_package != chosen_impl.is_package) {
                return .{ .ambiguous = 2 };
            }
            var paired = chosen_stub;
            paired.runtime_unit = chosen_impl.unit;
            return .{ .unique = paired };
        }
        if (stub_count == 0 and impl_count == 1) return .{ .unique = chosen_impl };
        if (stub_count + impl_count == 0) return .missing;
        return .{ .ambiguous = stub_count + impl_count };
    }

    fn appendUniqueMod(
        allocator: Allocator,
        list: *std.ArrayList([]const u8),
        mod_name: []const u8,
    ) Allocator.Error!void {
        for (list.items) |existing| {
            if (std.mem.eql(u8, existing, mod_name)) return;
        }
        try list.append(allocator, try allocator.dupe(u8, mod_name));
    }

    fn appendUniqueUnit(
        allocator: Allocator,
        list: *std.ArrayList(model.SourceUnitId),
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        for (list.items) |existing| {
            if (existing == unit) return;
        }
        try list.append(allocator, unit);
    }

    fn countReexportsNamed(reexports: []const Reexport, local_name: []const u8) u32 {
        var count: u32 = 0;
        for (reexports) |r| {
            if (std.mem.eql(u8, r.local_name, local_name)) count += 1;
        }
        return count;
    }

    fn checkAncestorsPermitted(
        self: *const Modules,
        graph: *Graph,
        mod_name: []const u8,
        chain_units: *std.ArrayList(model.SourceUnitId),
        traversed_modules: *std.ArrayList([]const u8),
        allocator: Allocator,
    ) Allocator.Error!bool {
        var i: usize = 0;
        while (i < mod_name.len) : (i += 1) {
            if (mod_name[i] != '.') continue;
            const anc = mod_name[0..i];
            try appendUniqueMod(allocator, traversed_modules, anc);
            switch (try self.lookupUniqueProvider(graph, anc, allocator)) {
                .missing => {},
                .ambiguous => return false,
                .unique => |au| {
                    try appendUniqueUnit(allocator, chain_units, au.unit);
                    if (au.runtime_unit) |aru| try appendUniqueUnit(allocator, chain_units, aru);
                    if (!au.is_package) return false;
                },
            }
        }
        return true;
    }

    /// `visited` is the module path of the whole resolution and already ends in
    /// the module `runtime_unit` implements. Confirmation extends that path
    /// instead of starting its own, so a companion `.py` that re-exports back
    /// into it is a cycle and leaves the export unconfirmed.
    fn runtimeConfirmsExport(
        self: *const Modules,
        graph: *Graph,
        runtime_unit: model.SourceUnitId,
        sym_name: []const u8,
        expected_role: []const u8,
        visited: *std.ArrayList([]const u8),
        chain_units: *std.ArrayList(model.SourceUnitId),
        traversed_modules: *std.ArrayList([]const u8),
        allocator: Allocator,
    ) Allocator.Error!bool {
        try appendUniqueUnit(allocator, chain_units, runtime_unit);
        const rt_surf = self.surfaces.getPtr(runtime_unit);
        if (rt_surf) |rs| {
            if (rs.has_wildcard or rs.all_filter == .dynamic) return false;
            if (!rs.allowsName(sym_name)) return false;
        }

        // 1. Direct exportable definition of matching role in companion `.py`.
        var defs: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(runtime_unit, &defs, allocator);
        for (defs.items) |id| {
            const entity = graph.entity(id) orelse continue;
            if (!entity.isLive() or entity.kind != .definition) continue;
            if (entity.identity.language != .python) continue;
            if (entity.identity.container_path.len != 0) continue;
            if (!isPythonFact(graph, id)) continue;
            const ename = entity.identity.name orelse continue;
            if (!std.mem.eql(u8, ename, sym_name)) continue;
            const exp_val = entity.extension.get(exportable_key) orelse "false";
            if (!std.mem.eql(u8, exp_val, "true")) continue;
            if (rt_surf) |rs| {
                if (countReexportsNamed(rs.reexports, sym_name) > 0) return false;
            }
            return std.mem.eql(u8, entity.identity.role, expected_role);
        }

        // 2. Single-binding explicit re-export in companion `.py`.
        if (rt_surf) |rs| {
            if (countReexportsNamed(rs.reexports, sym_name) != 1) return false;
            for (rs.reexports) |r| {
                if (!std.mem.eql(u8, r.local_name, sym_name)) continue;
                if (try self.resolveExportedSymbol(
                    graph,
                    r.target_module,
                    r.target_name,
                    visited,
                    chain_units,
                    traversed_modules,
                    allocator,
                )) |resolved| {
                    return resolved.runtime_confirmed and std.mem.eql(u8, resolved.role, expected_role);
                }
            }
        }
        return false;
    }

    fn resolveExportedSymbol(
        self: *const Modules,
        graph: *Graph,
        mod_name: []const u8,
        sym_name: []const u8,
        visited: *std.ArrayList([]const u8),
        chain_units: *std.ArrayList(model.SourceUnitId),
        traversed_modules: *std.ArrayList([]const u8),
        allocator: Allocator,
    ) Allocator.Error!?ExportedSymbol {
        if (visited.items.len >= 16) return null;
        for (visited.items) |v| {
            if (std.mem.eql(u8, v, mod_name)) return null;
        }
        try visited.append(allocator, mod_name);
        defer _ = visited.pop();
        try appendUniqueMod(allocator, traversed_modules, mod_name);

        if (!(try self.checkAncestorsPermitted(graph, mod_name, chain_units, traversed_modules, allocator))) {
            return null;
        }

        const prov = switch (try self.lookupUniqueProvider(graph, mod_name, allocator)) {
            .unique => |u| u,
            else => return null,
        };
        try appendUniqueUnit(allocator, chain_units, prov.unit);
        if (prov.runtime_unit) |ru| try appendUniqueUnit(allocator, chain_units, ru);

        const surf = self.surfaces.getPtr(prov.unit);
        if (surf) |s| {
            if (!s.allowsName(sym_name)) return null;
        }

        // Direct definition in `prov.unit`.
        var defs: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(prov.unit, &defs, allocator);
        for (defs.items) |id| {
            const entity = graph.entity(id) orelse continue;
            if (!entity.isLive() or entity.kind != .definition) continue;
            if (entity.identity.language != .python) continue;
            if (entity.identity.container_path.len != 0) continue;
            if (!isPythonFact(graph, id)) continue;
            const ename = entity.identity.name orelse continue;
            if (!std.mem.eql(u8, ename, sym_name)) continue;
            const exp_val = entity.extension.get(exportable_key) orelse "false";
            if (!std.mem.eql(u8, exp_val, "true")) continue;
            const rt_ok = if (prov.runtime_unit) |ru|
                try self.runtimeConfirmsExport(graph, ru, ename, entity.identity.role, visited, chain_units, traversed_modules, allocator)
            else
                true;
            return .{
                .name = ename,
                .entity = id,
                .provider_unit = prov.unit,
                .role = entity.identity.role,
                .runtime_confirmed = rt_ok,
            };
        }

        // Explicit re-export in `prov.unit` (fail-closed if bound more than once).
        if (surf) |s| {
            if (countReexportsNamed(s.reexports, sym_name) != 1) return null;
            for (s.reexports) |r| {
                if (!std.mem.eql(u8, r.local_name, sym_name)) continue;
                if (try self.resolveExportedSymbol(
                    graph,
                    r.target_module,
                    r.target_name,
                    visited,
                    chain_units,
                    traversed_modules,
                    allocator,
                )) |resolved| {
                    const rt_ok = if (prov.runtime_unit) |ru|
                        resolved.runtime_confirmed and try self.runtimeConfirmsExport(graph, ru, r.local_name, resolved.role, visited, chain_units, traversed_modules, allocator)
                    else
                        resolved.runtime_confirmed;
                    return .{
                        .name = try allocator.dupe(u8, r.local_name),
                        .entity = resolved.entity,
                        .provider_unit = resolved.provider_unit,
                        .role = resolved.role,
                        .runtime_confirmed = rt_ok,
                    };
                }
            }
        }
        return null;
    }

    pub fn contextFor(
        self: *const Modules,
        graph: *Graph,
        requested_modules: []const []const u8,
        allocator: Allocator,
    ) Allocator.Error!Context {
        if (requested_modules.len == 0) return .{};
        var entries: std.ArrayList(ContextEntry) = .empty;
        var seed_classes: std.ArrayList(model.EntityId) = .empty;
        var traversed_modules: std.ArrayList([]const u8) = .empty;

        for (requested_modules) |mod_name| {
            try appendUniqueMod(allocator, &traversed_modules, mod_name);
            const res: ModuleResolution = switch (try self.lookupUniqueProvider(graph, mod_name, allocator)) {
                .missing => .missing,
                .ambiguous => |n| .{ .ambiguous = n },
                .unique => |prov| blk: {
                    const surf = self.surfaces.getPtr(prov.unit);
                    const all_dynamic = if (surf) |s| s.all_filter == .dynamic else false;

                    var exports: std.ArrayList(ExportedSymbol) = .empty;
                    if (!all_dynamic) {
                        var visited: std.ArrayList([]const u8) = .empty;
                        try visited.append(allocator, mod_name);
                        var defs: std.ArrayList(model.EntityId) = .empty;
                        try graph.definitionsInUnit(prov.unit, &defs, allocator);
                        for (defs.items) |id| {
                            const entity = graph.entity(id) orelse continue;
                            if (!entity.isLive() or entity.kind != .definition) continue;
                            if (entity.identity.language != .python) continue;
                            if (entity.identity.container_path.len != 0) continue;
                            if (!isPythonFact(graph, id)) continue;
                            const sym_name = entity.identity.name orelse continue;
                            const exp_val = entity.extension.get(exportable_key) orelse "false";
                            if (!std.mem.eql(u8, exp_val, "true")) continue;
                            if (surf) |s| {
                                if (!s.allowsName(sym_name)) continue;
                                // If also re-exported with the same name, fail closed.
                                if (countReexportsNamed(s.reexports, sym_name) > 0) continue;
                            }
                            var chain_units: std.ArrayList(model.SourceUnitId) = .empty;
                            const rt_ok = if (prov.runtime_unit) |ru|
                                try self.runtimeConfirmsExport(graph, ru, sym_name, entity.identity.role, &visited, &chain_units, &traversed_modules, allocator)
                            else
                                true;
                            try exports.append(allocator, .{
                                .name = sym_name,
                                .entity = id,
                                .provider_unit = prov.unit,
                                .chain_units = try chain_units.toOwnedSlice(allocator),
                                .role = entity.identity.role,
                                .runtime_confirmed = rt_ok,
                            });
                            if (std.mem.eql(u8, entity.identity.role, "class")) {
                                try seed_classes.append(allocator, id);
                            }
                        }

                        // Follow explicit re-exports (e.g. from `__init__.py`), fail-closed
                        // when a name is re-exported more than once.
                        if (surf) |s| {
                            for (s.reexports) |r| {
                                if (!s.allowsName(r.local_name)) continue;
                                if (countReexportsNamed(s.reexports, r.local_name) != 1) continue;
                                var dup = false;
                                for (exports.items) |ex| {
                                    if (std.mem.eql(u8, ex.name, r.local_name)) {
                                        dup = true;
                                        break;
                                    }
                                }
                                if (dup) continue;
                                var chain_units: std.ArrayList(model.SourceUnitId) = .empty;
                                try appendUniqueUnit(allocator, &chain_units, prov.unit);
                                if (try self.resolveExportedSymbol(
                                    graph,
                                    r.target_module,
                                    r.target_name,
                                    &visited,
                                    &chain_units,
                                    &traversed_modules,
                                    allocator,
                                )) |resolved| {
                                    const rt_ok = if (prov.runtime_unit) |ru|
                                        resolved.runtime_confirmed and try self.runtimeConfirmsExport(graph, ru, r.local_name, resolved.role, &visited, &chain_units, &traversed_modules, allocator)
                                    else
                                        resolved.runtime_confirmed;
                                    try exports.append(allocator, .{
                                        .name = try allocator.dupe(u8, r.local_name),
                                        .entity = resolved.entity,
                                        .provider_unit = resolved.provider_unit,
                                        .chain_units = try chain_units.toOwnedSlice(allocator),
                                        .role = resolved.role,
                                        .runtime_confirmed = rt_ok,
                                    });
                                    if (std.mem.eql(u8, resolved.role, "class")) {
                                        try seed_classes.append(allocator, resolved.entity);
                                    }
                                }
                            }
                        }
                    }

                    const rt_surf = if (prov.runtime_unit) |ru| self.surfaces.getPtr(ru) else null;
                    const merged_all_dynamic = all_dynamic or (if (rt_surf) |rs| rs.all_filter == .dynamic else false);
                    const has_wildcard = (if (surf) |s| s.has_wildcard else false) or
                        (if (rt_surf) |rs| rs.has_wildcard else false);

                    var bound_copy: std.ArrayList([]const u8) = .empty;
                    if (surf) |s| {
                        for (s.bound_names) |bn| try appendUniqueMod(allocator, &bound_copy, bn);
                    }
                    if (rt_surf) |rs| {
                        for (rs.bound_names) |bn| try appendUniqueMod(allocator, &bound_copy, bn);
                    }

                    // A name is a confirmed explicit submodule import when at least one
                    // surface explicitly imports it via `from . import sub` and neither
                    // surface binds it to a competing non-submodule attribute.
                    var explicit_subs: std.ArrayList([]const u8) = .empty;
                    const surfaces = [_]?*const ModuleSurface{ surf, rt_surf };
                    for (surfaces) |maybe_s| {
                        const s = maybe_s orelse continue;
                        for (s.explicit_submodules) |es| {
                            var conflict = false;
                            for (surfaces) |other_maybe| {
                                const other = other_maybe orelse continue;
                                if (!other.bindsName(es)) continue;
                                var other_explicit = false;
                                for (other.explicit_submodules) |oes| {
                                    if (std.mem.eql(u8, oes, es)) {
                                        other_explicit = true;
                                        break;
                                    }
                                }
                                if (!other_explicit) {
                                    conflict = true;
                                    break;
                                }
                            }
                            if (!conflict) try appendUniqueMod(allocator, &explicit_subs, es);
                        }
                    }

                    break :blk .{ .unique = .{
                        .unit = prov.unit,
                        .runtime_unit = prov.runtime_unit,
                        .is_package = prov.is_package,
                        .all_dynamic = merged_all_dynamic,
                        .has_wildcard = has_wildcard,
                        .bound_names = try bound_copy.toOwnedSlice(allocator),
                        .explicit_submodules = try explicit_subs.toOwnedSlice(allocator),
                        .exports = try exports.toOwnedSlice(allocator),
                    } };
                },
            };

            try entries.append(allocator, .{
                .module_name = try allocator.dupe(u8, mod_name),
                .resolution = res,
            });
        }

        const ext_classes = try python_hierarchy.loadExternalClasses(graph, seed_classes.items, allocator);
        return .{
            .entries = try entries.toOwnedSlice(allocator),
            .external_classes = ext_classes,
            .traversed_modules = try traversed_modules.toOwnedSlice(allocator),
        };
    }
};
