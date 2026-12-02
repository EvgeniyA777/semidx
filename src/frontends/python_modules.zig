//! Python module projection: which `.py` unit establishes a dotted Python
//! module name under the repository root (or `src/` layout), which single
//! undecorated top-level `def`/`class` symbols it exports, and which units
//! read each module name.
//!
//! Like `elixir_modules` and `java_packages`, this is an analyzer projection,
//! not a shared-core entity or import edge. Everything returned in
//! `python.Context` is re-read from current graph facts (`function` and `class`
//! definitions plus their `python.*` extension labels) without re-parsing
//! provider files.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const python = @import("python.zig");

const model = core.model;
const Graph = core.Graph;

/// Extension key set to `"true"` on a top-level Python `function` or `class`
/// when it is undecorated, the unit has no `from ... import *`, and no other
/// module-level binding of that name exists in the unit.
pub const exportable_key = "python.exportable";

pub fn isPyProviderPath(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".py");
}

pub const ModulePath = struct {
    /// Allocated dotted module name (e.g. `"pkg.sub"` or `"pkg"`).
    name: []u8,
    /// True when the unit is `<pkg>/__init__.py`.
    is_package: bool,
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

/// Deterministic mapping from an indexed `.py` path to its dotted Python module
/// name (`ADR 024`):
/// - strips a leading `"src/"` segment when present;
/// - strips the `".py"` suffix;
/// - maps `"<pkg>/__init__"` to `"<pkg>"` (`is_package = true`);
/// - rejects `"__init__.py"` at the root and any path with non-identifier
///   segments (e.g. hyphenated directory names).
pub fn moduleNameForPath(allocator: Allocator, path: []const u8) Allocator.Error!?ModulePath {
    if (!isPyProviderPath(path)) return null;
    const stripped_src = if (std.mem.startsWith(u8, path, "src/"))
        path["src/".len..]
    else
        path;
    if (stripped_src.len <= ".py".len) return null;
    var stem = stripped_src[0 .. stripped_src.len - ".py".len];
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
    return .{ .name = dotted, .is_package = is_package };
}

fn isPythonFact(graph: *Graph, id: model.EntityId) bool {
    const fact = graph.currentDefinitionFact(id) orelse return false;
    return std.mem.eql(u8, fact.producer.name, python.capabilities.producer.name);
}

/// One exported top-level symbol of a Python module.
pub const ExportedSymbol = struct {
    name: []const u8,
    entity: model.EntityId,
    role: []const u8,
};

/// Resolution result for one requested dotted Python module name.
pub const ModuleResolution = union(enum) {
    missing,
    ambiguous: u32,
    unique: struct {
        unit: model.SourceUnitId,
        is_package: bool,
        exports: []const ExportedSymbol,
    },
};

pub const ContextEntry = struct {
    module_name: []const u8,
    resolution: ModuleResolution,
};

/// Read-only view of visible Python modules passed into `python.analyze`.
pub const Context = struct {
    entries: []const ContextEntry = &.{},

    pub fn lookup(self: *const Context, module_name: []const u8) ?ModuleResolution {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.module_name, module_name)) return entry.resolution;
        }
        return null;
    }
};

/// Snapshot of one unit's exported Python module surface for `Upkeep` diffing.
pub const Aspect = struct {
    module_name: []const u8,
    /// Empty for the module-presence aspect; otherwise the symbol name.
    symbol_name: []const u8,
    role: []const u8,
    exportable: bool,

    pub fn eql(a: Aspect, b: Aspect) bool {
        return a.exportable == b.exportable and
            std.mem.eql(u8, a.module_name, b.module_name) and
            std.mem.eql(u8, a.symbol_name, b.symbol_name) and
            std.mem.eql(u8, a.role, b.role);
    }
};

pub fn aspectsOf(
    graph: *Graph,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList(Aspect),
) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .python) return;
    const mod = (try moduleNameForPath(gpa, record.path)) orelse return;
    // Note: callers free `out` strings or use an arena; here we store owned
    // strings in `out` — see `freeAspects`.
    try out.append(gpa, .{
        .module_name = mod.name,
        .symbol_name = "",
        .role = if (mod.is_package) "package" else "module",
        .exportable = true,
    });

    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .python) continue;
        if (entity.identity.container_path.len != 0) continue;
        if (!isPythonFact(graph, id)) continue;
        const sym_name = entity.identity.name orelse continue;
        const exp_val = entity.extension.get(exportable_key) orelse "false";
        const is_exp = std.mem.eql(u8, exp_val, "true");
        try out.append(gpa, .{
            .module_name = try gpa.dupe(u8, mod.name),
            .symbol_name = try gpa.dupe(u8, sym_name),
            .role = entity.identity.role,
            .exportable = is_exp,
        });
    }
}

pub fn freeAspects(gpa: Allocator, list: *std.ArrayList(Aspect)) void {
    for (list.items) |a| {
        gpa.free(a.module_name);
        if (a.symbol_name.len > 0) gpa.free(a.symbol_name);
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

/// Analyzer projection for Python modules.
pub const Modules = struct {
    gpa: Allocator,
    /// `module_name` -> list of `SourceUnitId`s that have mapped to it.
    providers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,
    /// `module_name` -> list of `SourceUnitId`s that have queried it.
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,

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

    pub fn contextFor(
        self: *const Modules,
        graph: *Graph,
        requested_modules: []const []const u8,
        allocator: Allocator,
    ) Allocator.Error!Context {
        if (requested_modules.len == 0) return .{};
        var entries: std.ArrayList(ContextEntry) = .empty;
        for (requested_modules) |mod_name| {
            var visible_count: u32 = 0;
            var chosen_unit: model.SourceUnitId = undefined;
            var chosen_is_package = false;

            if (self.providers.get(mod_name)) |unit_list| {
                for (unit_list.items) |u| {
                    const record = graph.unit(u) orelse continue;
                    if (!record.isLive() or record.language != .python) continue;
                    const actual = (try moduleNameForPath(allocator, record.path)) orelse continue;
                    if (!std.mem.eql(u8, actual.name, mod_name)) continue;
                    visible_count += 1;
                    chosen_unit = u;
                    chosen_is_package = actual.is_package;
                }
            }

            const res: ModuleResolution = if (visible_count == 0)
                .missing
            else if (visible_count > 1)
                .{ .ambiguous = visible_count }
            else blk: {
                var exports: std.ArrayList(ExportedSymbol) = .empty;
                var defs: std.ArrayList(model.EntityId) = .empty;
                try graph.definitionsInUnit(chosen_unit, &defs, allocator);
                for (defs.items) |id| {
                    const entity = graph.entity(id) orelse continue;
                    if (!entity.isLive() or entity.kind != .definition) continue;
                    if (entity.identity.language != .python) continue;
                    if (entity.identity.container_path.len != 0) continue;
                    if (!isPythonFact(graph, id)) continue;
                    const sym_name = entity.identity.name orelse continue;
                    const exp_val = entity.extension.get(exportable_key) orelse "false";
                    if (!std.mem.eql(u8, exp_val, "true")) continue;
                    try exports.append(allocator, .{
                        .name = sym_name,
                        .entity = id,
                        .role = entity.identity.role,
                    });
                }
                break :blk .{ .unique = .{
                    .unit = chosen_unit,
                    .is_package = chosen_is_package,
                    .exports = try exports.toOwnedSlice(allocator),
                } };
            };

            try entries.append(allocator, .{
                .module_name = try allocator.dupe(u8, mod_name),
                .resolution = res,
            });
        }
        return .{ .entries = try entries.toOwnedSlice(allocator) };
    }
};
