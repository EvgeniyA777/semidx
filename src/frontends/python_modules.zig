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
const python_identifiers = @import("python_identifiers.zig");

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
    /// The path starts with `src/`, which is left out of `name`. A regular package
    /// looks for its submodules in its own directory, so it shares this with them.
    in_src: bool = false,

    /// Whether this unit shows a `.py` file or a directory at the dotted module
    /// `path`. `pkg/sub.pyi` shows neither, and `pkg/sub/x.pyi` shows the directory.
    fn occupies(self: ModulePath, path: []const u8) bool {
        if (!isAtOrBelow(self.name, path)) return false;
        return !self.isStubFile() or self.name.len > path.len;
    }

    fn isStubFile(self: ModulePath) bool {
        return self.is_stub and !self.is_package;
    }
};

/// Whether an import can name this path segment. CPython looks for a file whose
/// name is the normalized identifier, so a segment that normalization changes is
/// never found.
fn isPythonIdentifier(segment: []const u8) bool {
    if (segment.len == 0 or std.ascii.isDigit(segment[0])) return false;
    for (segment) |ch| {
        if (ch < 0x80 and !std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    }
    return python_identifiers.keepsSpelling(segment);
}

pub fn moduleNameForPath(allocator: Allocator, path: []const u8) Allocator.Error!?ModulePath {
    const is_stub = std.mem.endsWith(u8, path, ".pyi");
    if (!is_stub and !std.mem.endsWith(u8, path, ".py")) return null;
    const ext_len: usize = if (is_stub) ".pyi".len else ".py".len;
    const in_src = std.mem.startsWith(u8, path, "src/");
    const stripped_src = if (in_src) path["src/".len..] else path;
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
    return .{ .name = dotted, .is_package = is_package, .is_stub = is_stub, .in_src = in_src };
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
    /// The unit has `from ... import *`, an identifier that NFKC may change, or a
    /// syntax error, so it may bind names that `bound_names` lacks.
    open_names: bool = false,
    /// The unit does not parse, so importing it raises unless this parser is behind
    /// the language.
    unparsed: bool = false,
    /// Names this package's `.py` initializer binds although the package has an
    /// indexed submodule or subdirectory with the same name. Importing that submodule rebinds the attribute, so the
    /// name has no single runtime object. Set by `Modules.noteSurface`.
    contested: []const []const u8 = &.{},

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
        for (self.contested) |name| gpa.free(name);
        if (self.contested.len > 0) gpa.free(self.contested);
        self.* = .{};
    }

    pub fn bindsName(self: *const ModuleSurface, name: []const u8) bool {
        for (self.bound_names) |bn| {
            if (std.mem.eql(u8, bn, name)) return true;
        }
        return false;
    }

    fn isContested(self: *const ModuleSurface, name: []const u8) bool {
        for (self.contested) |contested| {
            if (std.mem.eql(u8, contested, name)) return true;
        }
        return false;
    }

    /// Whether the package initializer binds `name` by importing from the submodule
    /// `path` of that name, which loads it first and leaves the binding in place.
    /// `__lazy_modules__` (CPython 3.15) may defer that import past the load.
    fn loadsSubmodule(self: *const ModuleSurface, path: []const u8, name: []const u8) bool {
        if (self.bindsName("__lazy_modules__")) return false;
        for (self.explicit_submodules) |explicit| {
            if (std.mem.eql(u8, explicit, name)) return true;
        }
        for (self.reexports) |r| {
            if (!std.mem.eql(u8, r.local_name, name)) continue;
            return isAtOrBelow(r.target_module, path);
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
};

/// Whether `module_name` is the dotted `path` or lies below it.
fn isAtOrBelow(module_name: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, module_name, path)) return false;
    return module_name.len == path.len or module_name[path.len] == '.';
}

/// The reader key of one package member, `pkg.member/`. No module name ends in a
/// slash, so it never meets a module key. The units that occupy the member carry
/// it. An initializer that binds the name reads it, and so does a unit
/// whose `import pkg.member` needs the member to exist.
pub fn memberKey(allocator: Allocator, path: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/", .{path});
}

/// Calls `visit(key)` with the member key of each package member on the path of
/// `module_name`.
pub fn eachMemberKey(
    allocator: Allocator,
    module_name: []const u8,
    context: anytype,
    comptime visit: fn (@TypeOf(context), []const u8) Allocator.Error!void,
) Allocator.Error!void {
    var dot = std.mem.indexOfScalar(u8, module_name, '.');
    while (dot) |i| {
        dot = std.mem.indexOfScalarPos(u8, module_name, i + 1, '.');
        const key = try memberKey(allocator, module_name[0 .. dot orelse module_name.len]);
        defer allocator.free(key);
        try visit(context, key);
    }
}

/// Which evidence an import lookup may use. The two never authorize each other:
/// an annotation reads `.pyi` stubs first (PEP 484), while a call, constructor,
/// base class, or decorator reads only the `.py` bindings CPython executes.
pub const LookupMode = enum { type, runtime };

/// What one lookup mode finds for a dotted module name.
pub const ModuleResolution = union(enum) {
    missing,
    /// Runtime mode only: a `.pyi` stub exists and no `.py` implements it.
    stub_only,
    ambiguous: u32,
    unique: struct {
        unit: model.SourceUnitId,
        is_package: bool,
        in_src: bool,
        all_dynamic: bool,
        open_names: bool,
        unparsed: bool,
        bound_names: []const []const u8,
        explicit_submodules: []const []const u8,
        exports: []const ExportedSymbol,
    },
};

pub const ContextEntry = struct {
    module_name: []const u8,
    type: ModuleResolution,
    runtime: ModuleResolution,
};

pub const Member = struct { key: []const u8, in_src: bool };

pub const Context = struct {
    entries: []const ContextEntry = &.{},
    /// The requested member keys that an indexed `.py` unit establishes, once for
    /// each source root that has one.
    members: []const Member = &.{},
    external_classes: []const python_hierarchy.ClassNode = &.{},
    /// Every module name and member key inspected (including intermediate and leaf
    /// re-export targets) so `Analyzer` registers reader hints for all of them.
    traversed_modules: []const []const u8 = &.{},
    /// `ModuleSurface.contested` of the analyzed unit.
    contested: []const []const u8 = &.{},

    pub fn lookup(self: *const Context, mode: LookupMode, module_name: []const u8) ?ModuleResolution {
        for (self.entries) |entry| {
            if (!std.mem.eql(u8, entry.module_name, module_name)) continue;
            return switch (mode) {
                .type => entry.type,
                .runtime => entry.runtime,
            };
        }
        return null;
    }

    /// Whether a `.py` unit stands at or below the dotted `path` in the source root
    /// `in_src`, or in any when null. For a path `referencedModules` asked about.
    pub fn hasMember(self: *const Context, path: []const u8, in_src: ?bool) bool {
        for (self.members) |member| {
            if (in_src != null and in_src.? != member.in_src) continue;
            if (std.mem.eql(u8, member.key[0 .. member.key.len - 1], path)) return true;
        }
        return false;
    }

    /// The source root of the regular packages above `dotted`, or null without one.
    /// `.mixed` when they, and the module `dotted` itself, do not share a root.
    pub fn rootOf(self: *const Context, mode: LookupMode, dotted: []const u8) union(enum) { any, one: bool, mixed } {
        var package_root: ?bool = null;
        var end: ?usize = 0;
        while (end) |start| {
            end = std.mem.indexOfScalarPos(u8, dotted, start + 1, '.');
            switch (self.lookup(mode, dotted[0 .. end orelse dotted.len]) orelse .missing) {
                .unique => |found| {
                    if (package_root != null and package_root.? != found.in_src) return .mixed;
                    if (end != null) package_root = found.in_src;
                },
                else => {},
            }
        }
        return if (package_root) |in_src| .{ .one = in_src } else .any;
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

    const Sink = struct {
        gpa: Allocator,
        out: *std.ArrayList(Aspect),
        mod: ModulePath,
        fn add(self: @This(), key: []const u8) Allocator.Error!void {
            if (self.mod.occupies(key[0 .. key.len - 1])) try appendAspect(self.gpa, self.out, key, "", "member", "", false);
        }
    };
    try eachMemberKey(gpa, mod.name, Sink{ .gpa = gpa, .out = out, .mod = mod }, Sink.add);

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
        if (surf.open_names) {
            try appendAspect(gpa, out, mod.name, "*", "open", if (surf.unparsed) "unparsed" else "", false);
        }
        for (surf.bound_names) |bn| {
            try appendAspect(gpa, out, mod.name, bn, "bound", "", false);
        }
        for (surf.contested) |name| {
            try appendAspect(gpa, out, mod.name, name, "contested", "", false);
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
            const ig = entity.extension.get(python_hierarchy.inherits_generic_key) orelse "";
            const detail = try std.fmt.allocPrint(gpa, "{s}|{s}|{s}", .{ bc, sh, ig });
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
    /// The units that may occupy each package member, by `memberKey`.
    members: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,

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

        var mit = self.members.iterator();
        while (mit.next()) |entry| {
            self.gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.gpa);
        }
        self.members.deinit(self.gpa);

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
        const Sink = struct {
            modules: *Modules,
            unit: model.SourceUnitId,
            fn add(sink: @This(), key: []const u8) Allocator.Error!void {
                try sink.modules.addUnit(&sink.modules.members, key, sink.unit);
            }
        };
        try eachMemberKey(self.gpa, mod.name, Sink{ .modules = self, .unit = unit }, Sink.add);
    }

    /// Takes ownership of `surface`, completes its `contested` names, and records
    /// the unit as a reader of every member name a package initializer binds.
    pub fn noteSurface(
        self: *Modules,
        graph: *Graph,
        unit: model.SourceUnitId,
        surface: ModuleSurface,
    ) Allocator.Error!void {
        var owned = surface;
        errdefer owned.deinit(self.gpa);
        owned.contested = try self.contestedNames(graph, unit, &owned);
        const gop = try self.surfaces.getOrPut(self.gpa, unit);
        if (gop.found_existing) {
            gop.value_ptr.deinit(self.gpa);
        }
        gop.value_ptr.* = owned;
    }

    fn contestedNames(
        self: *Modules,
        graph: *Graph,
        unit: model.SourceUnitId,
        surface: *const ModuleSurface,
    ) Allocator.Error![]const []const u8 {
        const record = graph.unit(unit) orelse return &.{};
        const mod = (try moduleNameForPath(self.gpa, record.path)) orelse return &.{};
        defer self.gpa.free(mod.name);
        if (!mod.is_package or mod.is_stub) return &.{};
        var out: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (out.items) |name| self.gpa.free(name);
            out.deinit(self.gpa);
        }
        for (surface.bound_names) |name| {
            const key = try std.fmt.allocPrint(self.gpa, "{s}.{s}/", .{ mod.name, name });
            defer self.gpa.free(key);
            try self.noteReader(unit, key);
            if (surface.loadsSubmodule(key[0 .. key.len - 1], name)) continue;
            if (!try self.hasMember(graph, key, .any_unit)) continue;
            const owned = try self.gpa.dupe(u8, name);
            errdefer self.gpa.free(owned);
            try out.append(self.gpa, owned);
        }
        return try out.toOwnedSlice(self.gpa);
    }

    /// Whether a live unit occupies the member of `key`. A stub is enough to contest
    /// a name there, because its directory is importable. Only a `.py` unit is
    /// evidence that a runtime import finds something (ADR 026).
    fn hasMember(self: *const Modules, graph: *Graph, key: []const u8, evidence: union(enum) { any_unit, runtime_in_src: bool }) Allocator.Error!bool {
        const units = self.members.get(key) orelse return false;
        for (units.items) |unit| {
            const record = graph.unit(unit) orelse continue;
            if (!record.isLive() or record.language != .python) continue;
            const actual = (try moduleNameForPath(self.gpa, record.path)) orelse continue;
            defer self.gpa.free(actual.name);
            switch (evidence) {
                .any_unit => {},
                .runtime_in_src => |in_src| if (actual.is_stub or actual.in_src != in_src) continue,
            }
            if (actual.occupies(key[0 .. key.len - 1])) return true;
        }
        return false;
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

    const Provider = union(enum) {
        missing,
        stub_only,
        ambiguous: u32,
        unique: struct { unit: model.SourceUnitId, is_package: bool, in_src: bool },
    };

    /// The one unit that `mode` reads for `mod_name`. Runtime lookups see only
    /// `.py` units, so a stub can neither provide nor block a runtime module.
    /// Type lookups prefer a stub that pairs with at most one `.py` of the same
    /// shape (PEP 484).
    fn lookupUniqueProvider(
        self: *const Modules,
        graph: *Graph,
        mode: LookupMode,
        mod_name: []const u8,
        allocator: Allocator,
    ) Allocator.Error!Provider {
        var stubs: u32 = 0;
        var impls: u32 = 0;
        var stub: Provider = .missing;
        var impl: Provider = .missing;
        const unit_list = self.providers.get(mod_name) orelse return .missing;
        for (unit_list.items) |u| {
            const record = graph.unit(u) orelse continue;
            if (!record.isLive() or record.language != .python) continue;
            const actual = (try moduleNameForPath(allocator, record.path)) orelse continue;
            if (!std.mem.eql(u8, actual.name, mod_name)) continue;
            const found: Provider = .{ .unique = .{ .unit = u, .is_package = actual.is_package, .in_src = actual.in_src } };
            if (actual.is_stub) {
                stubs += 1;
                stub = found;
            } else {
                impls += 1;
                impl = found;
            }
        }
        switch (mode) {
            .runtime => {
                if (impls > 1) return .{ .ambiguous = impls };
                if (impls == 1) return impl;
                return if (stubs > 0) .stub_only else .missing;
            },
            .type => {
                if (stubs > 1 or impls > 1) return .{ .ambiguous = stubs + impls };
                if (stubs == 0) return impl;
                if (impls == 1 and stub.unique.is_package != impl.unique.is_package) return .{ .ambiguous = 2 };
                return stub;
            },
        }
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
        mode: LookupMode,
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
            switch (try self.lookupUniqueProvider(graph, mode, anc, allocator)) {
                .missing, .stub_only => {},
                .ambiguous => return false,
                .unique => |au| {
                    try appendUniqueUnit(allocator, chain_units, au.unit);
                    if (!au.is_package) return false;
                    // Importing the module runs this initializer first.
                    if (self.surfaces.getPtr(au.unit)) |surface| {
                        if (surface.unparsed) return false;
                    }
                },
            }
        }
        return true;
    }

    /// The exportable definition of `sym_name` written directly in `unit`.
    fn directExport(
        graph: *Graph,
        unit: model.SourceUnitId,
        sym_name: []const u8,
        allocator: Allocator,
    ) Allocator.Error!?model.EntityId {
        var defs: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(unit, &defs, allocator);
        for (defs.items) |id| {
            if (exportableName(graph, id)) |ename| {
                if (std.mem.eql(u8, ename, sym_name)) return id;
            }
        }
        return null;
    }

    fn exportableName(graph: *Graph, id: model.EntityId) ?[]const u8 {
        const entity = graph.entity(id) orelse return null;
        if (!entity.isLive() or entity.kind != .definition) return null;
        if (entity.identity.language != .python) return null;
        if (entity.identity.container_path.len != 0) return null;
        if (!isPythonFact(graph, id)) return null;
        const exp_val = entity.extension.get(exportable_key) orelse "false";
        if (!std.mem.eql(u8, exp_val, "true")) return null;
        return entity.identity.name;
    }

    /// Follows `mod_name.sym_name` to its definition, reading only the surfaces
    /// `mode` allows. `visited` is the one module path of the resolution, so a
    /// path that returns to a module is withheld: whether the second binding is
    /// available depends on module initialization order, which is not proved here.
    fn resolveExportedSymbol(
        self: *const Modules,
        graph: *Graph,
        mode: LookupMode,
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

        if (!(try self.checkAncestorsPermitted(graph, mode, mod_name, chain_units, traversed_modules, allocator))) {
            return null;
        }

        const provider = switch (try self.lookupUniqueProvider(graph, mode, mod_name, allocator)) {
            .unique => |u| u,
            else => return null,
        };
        const unit = provider.unit;
        try appendUniqueUnit(allocator, chain_units, unit);
        // Every ancestor is a package here, and a regular one has its submodules in
        // its own directory.
        for (mod_name, 0..) |ch, i| {
            if (ch != '.') continue;
            switch (try self.lookupUniqueProvider(graph, mode, mod_name[0..i], allocator)) {
                .unique => |ancestor| if (ancestor.in_src != provider.in_src) return null,
                else => {},
            }
        }

        const surf = self.surfaces.getPtr(unit);
        if (surf) |s| {
            if (!s.allowsName(sym_name)) return null;
        }

        if (try directExport(graph, unit, sym_name, allocator)) |id| {
            const entity = graph.entity(id).?;
            return .{
                .name = entity.identity.name.?,
                .entity = id,
                .provider_unit = unit,
                .role = entity.identity.role,
            };
        }

        // Explicit re-export (fail-closed if bound more than once).
        const s = surf orelse return null;
        if (s.isContested(sym_name) or countReexportsNamed(s.reexports, sym_name) != 1) return null;
        for (s.reexports) |r| {
            if (!std.mem.eql(u8, r.local_name, sym_name)) continue;
            const resolved = (try self.resolveExportedSymbol(
                graph,
                mode,
                r.target_module,
                r.target_name,
                visited,
                chain_units,
                traversed_modules,
                allocator,
            )) orelse return null;
            return .{
                .name = try allocator.dupe(u8, r.local_name),
                .entity = resolved.entity,
                .provider_unit = resolved.provider_unit,
                .role = resolved.role,
            };
        }
        return null;
    }

    /// Every name `mod_name` exports through `unit`, its surface for `mode`.
    fn exportsOf(
        self: *const Modules,
        graph: *Graph,
        mode: LookupMode,
        unit: model.SourceUnitId,
        mod_name: []const u8,
        seed_classes: *std.ArrayList(model.EntityId),
        traversed_modules: *std.ArrayList([]const u8),
        allocator: Allocator,
    ) Allocator.Error![]const ExportedSymbol {
        const surf = self.surfaces.getPtr(unit);
        if (surf) |s| {
            if (s.all_filter == .dynamic) return &.{};
        }
        var exports: std.ArrayList(ExportedSymbol) = .empty;
        var defs: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(unit, &defs, allocator);
        for (defs.items) |id| {
            const sym_name = exportableName(graph, id) orelse continue;
            if (surf) |s| {
                if (!s.allowsName(sym_name)) continue;
                // If also re-exported with the same name, fail closed.
                if (countReexportsNamed(s.reexports, sym_name) > 0) continue;
            }
            const role = graph.entity(id).?.identity.role;
            try exports.append(allocator, .{
                .name = sym_name,
                .entity = id,
                .provider_unit = unit,
                .role = role,
            });
            if (std.mem.eql(u8, role, "class")) try seed_classes.append(allocator, id);
        }

        const s = surf orelse return try exports.toOwnedSlice(allocator);
        var visited: std.ArrayList([]const u8) = .empty;
        try visited.append(allocator, mod_name);
        for (s.reexports) |r| {
            if (!s.allowsName(r.local_name)) continue;
            if (s.isContested(r.local_name) or countReexportsNamed(s.reexports, r.local_name) != 1) continue;
            var dup = false;
            for (exports.items) |ex| {
                if (std.mem.eql(u8, ex.name, r.local_name)) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;
            var chain_units: std.ArrayList(model.SourceUnitId) = .empty;
            try appendUniqueUnit(allocator, &chain_units, unit);
            const resolved = (try self.resolveExportedSymbol(
                graph,
                mode,
                r.target_module,
                r.target_name,
                &visited,
                &chain_units,
                traversed_modules,
                allocator,
            )) orelse continue;
            try exports.append(allocator, .{
                .name = try allocator.dupe(u8, r.local_name),
                .entity = resolved.entity,
                .provider_unit = resolved.provider_unit,
                .chain_units = try chain_units.toOwnedSlice(allocator),
                .role = resolved.role,
            });
            if (std.mem.eql(u8, resolved.role, "class")) try seed_classes.append(allocator, resolved.entity);
        }
        return try exports.toOwnedSlice(allocator);
    }

    fn resolveModule(
        self: *const Modules,
        graph: *Graph,
        mode: LookupMode,
        mod_name: []const u8,
        seed_classes: *std.ArrayList(model.EntityId),
        traversed_modules: *std.ArrayList([]const u8),
        allocator: Allocator,
    ) Allocator.Error!ModuleResolution {
        const provider = switch (try self.lookupUniqueProvider(graph, mode, mod_name, allocator)) {
            .missing => return .missing,
            .stub_only => return .stub_only,
            .ambiguous => |count| return .{ .ambiguous = count },
            .unique => |found| found,
        };
        const empty: ModuleSurface = .{};
        const surface = self.surfaces.getPtr(provider.unit) orelse &empty;
        return .{ .unique = .{
            .unit = provider.unit,
            .is_package = provider.is_package,
            .in_src = provider.in_src,
            .all_dynamic = surface.all_filter == .dynamic,
            .open_names = surface.open_names,
            .unparsed = surface.unparsed,
            .bound_names = try dupeNames(allocator, surface.bound_names),
            .explicit_submodules = try dupeNames(allocator, surface.explicit_submodules),
            .exports = try self.exportsOf(graph, mode, provider.unit, mod_name, seed_classes, traversed_modules, allocator),
        } };
    }

    fn dupeNames(allocator: Allocator, names: []const []const u8) Allocator.Error![]const []const u8 {
        const out = try allocator.alloc([]const u8, names.len);
        for (names, out) |name, *slot| slot.* = try allocator.dupe(u8, name);
        return out;
    }

    /// Answers each requested module name and member key.
    pub fn contextFor(
        self: *const Modules,
        graph: *Graph,
        requested_modules: []const []const u8,
        allocator: Allocator,
    ) Allocator.Error!Context {
        if (requested_modules.len == 0) return .{};
        var entries: std.ArrayList(ContextEntry) = .empty;
        var members: std.ArrayList(Member) = .empty;
        var seed_classes: std.ArrayList(model.EntityId) = .empty;
        var traversed_modules: std.ArrayList([]const u8) = .empty;

        for (requested_modules) |mod_name| {
            try appendUniqueMod(allocator, &traversed_modules, mod_name);
            if (std.mem.endsWith(u8, mod_name, "/")) {
                for ([_]bool{ false, true }) |in_src| {
                    if (try self.hasMember(graph, mod_name, .{ .runtime_in_src = in_src }))
                        try members.append(allocator, .{ .key = try allocator.dupe(u8, mod_name), .in_src = in_src });
                }
                continue;
            }
            try entries.append(allocator, .{
                .module_name = try allocator.dupe(u8, mod_name),
                .type = try self.resolveModule(graph, .type, mod_name, &seed_classes, &traversed_modules, allocator),
                .runtime = try self.resolveModule(graph, .runtime, mod_name, &seed_classes, &traversed_modules, allocator),
            });
        }

        const ext_classes = try python_hierarchy.loadExternalClasses(graph, seed_classes.items, allocator);
        return .{
            .entries = try entries.toOwnedSlice(allocator),
            .members = try members.toOwnedSlice(allocator),
            .external_classes = ext_classes,
            .traversed_modules = try traversed_modules.toOwnedSlice(allocator),
        };
    }
};
