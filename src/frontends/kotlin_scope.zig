//! Explicit Kotlin/JVM compilation roots, declaration & blocker inventory,
//! closure state, and reader invalidation hints (ADR 023).
//!
//! Pure in-memory analyzer projection: owns no filesystem handles and emits no
//! shared-core entities or relationships. Consumers observe only current graph
//! state; this module tracks scope membership, blocker/eligibility surfaces,
//! and reader wake-up hints.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const model = core.model;
const Graph = core.Graph;

pub const ScopeId = u32;

pub const ConfigError = error{
    EmptyRoot,
    AbsolutePath,
    ParentSegment,
    InvalidPath,
    ExcludedDirectory,
    DuplicateRoot,
    OverlappingRoots,
} || Allocator.Error;

/// Validated, normalized, disjoint explicit JVM compilation roots relative to
/// the scan root (`"."` represents the whole scan root).
pub const Roots = struct {
    items: [][]u8 = &.{},
    excluded_directories: [][]u8 = &.{},

    pub const empty: Roots = .{};

    pub fn init(
        gpa: Allocator,
        raw_roots: []const []const u8,
        excluded_directories: []const []const u8,
    ) ConfigError!Roots {
        if (raw_roots.len == 0) return .empty;

        const items = try gpa.alloc([]u8, raw_roots.len);
        var initialized: usize = 0;
        errdefer {
            for (items[0..initialized]) |item| gpa.free(item);
            gpa.free(items);
        }

        for (raw_roots) |raw| {
            items[initialized] = try normalizeRoot(gpa, raw, excluded_directories);
            initialized += 1;
        }

        std.mem.sort([]u8, items, {}, lessOwnedBytes);

        for (items, 0..) |a, i| {
            for (items[i + 1 ..]) |b| {
                if (std.mem.eql(u8, a, b)) return error.DuplicateRoot;
                if (isAncestorOrEqual(a, b) or isAncestorOrEqual(b, a)) return error.OverlappingRoots;
            }
        }

        const owned_excluded = try gpa.alloc([]u8, excluded_directories.len);
        var ex_count: usize = 0;
        errdefer {
            for (owned_excluded[0..ex_count]) |item| gpa.free(item);
            gpa.free(owned_excluded);
        }
        for (excluded_directories) |dir| {
            owned_excluded[ex_count] = try gpa.dupe(u8, dir);
            ex_count += 1;
        }

        return .{
            .items = items,
            .excluded_directories = owned_excluded,
        };
    }

    pub fn deinit(self: *Roots, gpa: Allocator) void {
        for (self.items) |item| gpa.free(item);
        if (self.items.len > 0) gpa.free(self.items);
        for (self.excluded_directories) |dir| gpa.free(dir);
        if (self.excluded_directories.len > 0) gpa.free(self.excluded_directories);
        self.* = .empty;
    }

    pub fn isEmpty(self: *const Roots) bool {
        return self.items.len == 0;
    }

    /// Returns the configured compilation scope containing root-relative unit
    /// `path`, or `null` when outside all configured roots or under an
    /// excluded directory segment.
    pub fn scopeForPath(self: *const Roots, path: []const u8) ?ScopeId {
        if (self.items.len == 0 or path.len == 0) return null;
        if (path[0] == '/' or path[0] == '\\') return null;

        // Check every directory segment (including parent traversal and
        // filesystem exclusion names) before matching any compilation root.
        var it = std.mem.splitScalar(u8, path, '/');
        while (it.next()) |seg| {
            if (it.peek() == null) break; // file basename itself
            if (std.mem.eql(u8, seg, "..")) return null;
            if (isExcludedSegment(seg, self.excluded_directories)) return null;
        }

        for (self.items, 0..) |root, idx| {
            if (std.mem.eql(u8, root, ".")) return @intCast(idx);
            if (path.len > root.len and
                std.mem.startsWith(u8, path, root) and
                path[root.len] == '/')
            {
                return @intCast(idx);
            }
        }
        return null;
    }
};

fn lessOwnedBytes(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn isExcludedSegment(segment: []const u8, excluded_directories: []const []const u8) bool {
    for (excluded_directories) |excluded| {
        if (std.mem.eql(u8, segment, excluded)) return true;
    }
    return false;
}

fn isAncestorOrEqual(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, ".")) return true;
    if (std.mem.eql(u8, b, ".")) return false;
    if (!std.mem.startsWith(u8, b, a)) return false;
    return b.len == a.len or b[a.len] == '/';
}

fn normalizeRoot(
    gpa: Allocator,
    raw: []const u8,
    excluded_directories: []const []const u8,
) ConfigError![]u8 {
    if (raw.len == 0) return error.EmptyRoot;
    if (raw[0] == '/' or raw[0] == '\\') return error.AbsolutePath;
    if (raw.len >= 2 and std.ascii.isAlphabetic(raw[0]) and raw[1] == ':') return error.AbsolutePath;
    if (std.mem.indexOfAny(u8, raw, "\\\x00") != null) return error.InvalidPath;

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    var segments = std.mem.splitScalar(u8, raw, '/');
    while (segments.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) return error.ParentSegment;
        if (isExcludedSegment(seg, excluded_directories)) return error.ExcludedDirectory;
        if (buf.items.len > 0) try buf.append(gpa, '/');
        try buf.appendSlice(gpa, seg);
    }

    if (buf.items.len == 0) return gpa.dupe(u8, ".");
    return buf.toOwnedSlice(gpa);
}

/// Whether a scan diagnostic at `diag_path` can omit or obscure inputs inside
/// the normalized compilation root `root_rel`.
pub fn pathAffectsRoot(diag_path: []const u8, root_rel: []const u8) bool {
    if (diag_path.len == 0) return true;
    if (std.mem.eql(u8, root_rel, ".")) return true;
    return isAncestorOrEqual(diag_path, root_rel) or isAncestorOrEqual(root_rel, diag_path);
}

pub const Visibility = enum {
    public,
    internal,
    private,
    protected,
};

pub const TypeKind = enum {
    class,
    interface,
    object,
    enum_class,
    annotation_class,
    type_alias,
    unclassified,
};

/// A superclass candidate as its declaring unit writes it, with the explicit
/// import that binds the name there. Without an import the name is looked up
/// in the declaring unit's package (ADR 023 rule 1).
pub const SuperRef = struct {
    name: []u8,
    import_package: ?[]u8 = null,
    import_name: ?[]u8 = null,

    pub fn deinit(self: *SuperRef, gpa: Allocator) void {
        gpa.free(self.name);
        if (self.import_package) |pkg| gpa.free(pkg);
        if (self.import_name) |orig| gpa.free(orig);
        self.* = undefined;
    }
};

pub const TopLevelType = struct {
    name: []u8,
    kind: TypeKind,
    visibility: Visibility = .public,
    annotated: bool = false,
    has_supertypes: bool = false,
    eligible: bool = false,
    ordinary_final_class: bool = false,
    /// Classifiers the type declares directly, its companion object included.
    /// Inside a subclass these take precedence over package and import
    /// lookups, whatever their visibility (ADR 023 rule 1).
    nested_names: [][]u8 = &.{},
    /// False when a nested declaration's name could not be recovered.
    nested_complete: bool = true,
    /// Supertypes that can be a superclass: a constructor invocation, or a bare
    /// type in a class declared with secondary constructors only.
    superclasses: []SuperRef = &.{},
    /// False when a superclass candidate is not a simple name that the
    /// declaring unit binds unambiguously, so the chain cannot be followed.
    superclasses_known: bool = true,

    pub fn deinit(self: *TopLevelType, gpa: Allocator) void {
        gpa.free(self.name);
        for (self.nested_names) |nested| gpa.free(nested);
        if (self.nested_names.len > 0) gpa.free(self.nested_names);
        for (self.superclasses) |*super| super.deinit(gpa);
        if (self.superclasses.len > 0) gpa.free(self.superclasses);
        self.* = undefined;
    }

    pub fn declaresNested(self: *const TopLevelType, name: []const u8) bool {
        for (self.nested_names) |nested| {
            if (std.mem.eql(u8, nested, name)) return true;
        }
        return false;
    }
};

pub const TopLevelCallableKind = enum {
    function,
    property,
    constructor,
    type_alias,
    extension,
    unclassified,
};

pub const TopLevelCallable = struct {
    name: []u8,
    signature: ?[]u8 = null,
    kind: TopLevelCallableKind,
    visibility: Visibility = .public,
    annotated: bool = false,
    has_value_params: bool = false,
    has_type_params: bool = false,
    is_suspend: bool = false,
    eligible: bool = false,

    pub fn deinit(self: *TopLevelCallable, gpa: Allocator) void {
        gpa.free(self.name);
        if (self.signature) |sig| gpa.free(sig);
        self.* = undefined;
    }
};

pub const MemberKind = enum {
    method,
    property,
    extension,
    unclassified,
};

pub const ClassMember = struct {
    name: []u8,
    signature: ?[]u8 = null,
    kind: MemberKind,
    visibility: Visibility = .public,
    annotated: bool = false,
    has_value_params: bool = false,
    has_type_params: bool = false,
    is_suspend: bool = false,
    eligible: bool = false,

    pub fn deinit(self: *ClassMember, gpa: Allocator) void {
        gpa.free(self.name);
        if (self.signature) |sig| gpa.free(sig);
        self.* = undefined;
    }
};

pub const ClassInventory = struct {
    name: []u8,
    ordinary_final_class: bool = false,
    members_complete: bool = true,
    has_companion: bool = false,
    has_nested_type: bool = false,
    has_supertypes: bool = false,
    members: []ClassMember = &.{},

    pub fn deinit(self: *ClassInventory, gpa: Allocator) void {
        gpa.free(self.name);
        for (self.members) |*m| m.deinit(gpa);
        if (self.members.len > 0) gpa.free(self.members);
        self.* = undefined;
    }

    pub fn findMember(self: *const ClassInventory, name: []const u8) ?ClassMember {
        for (self.members) |m| {
            if (std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
};

/// Declaration and blocker inventory extracted from a single Kotlin unit.
pub const UnitInventory = struct {
    parse_clean: bool = false,
    opens_scope: bool = true,
    opens_package: bool = false,
    package: []u8 = &.{},
    types: []TopLevelType = &.{},
    callables: []TopLevelCallable = &.{},
    classes: []ClassInventory = &.{},

    pub fn deinit(self: *UnitInventory, gpa: Allocator) void {
        if (self.package.len > 0) gpa.free(self.package);
        for (self.types) |*t| t.deinit(gpa);
        if (self.types.len > 0) gpa.free(self.types);
        for (self.callables) |*c| c.deinit(gpa);
        if (self.callables.len > 0) gpa.free(self.callables);
        for (self.classes) |*cl| cl.deinit(gpa);
        if (self.classes.len > 0) gpa.free(self.classes);
        self.* = .{};
    }

    pub fn isEmptySurface(self: *const UnitInventory) bool {
        return self.parse_clean and
            !self.opens_scope and
            !self.opens_package and
            self.types.len == 0 and
            self.callables.len == 0 and
            self.classes.len == 0;
    }

    pub fn findType(self: *const UnitInventory, name: []const u8) ?TopLevelType {
        for (self.types) |t| {
            if (std.mem.eql(u8, t.name, name)) return t;
        }
        return null;
    }

    pub fn findClass(self: *const UnitInventory, name: []const u8) ?ClassInventory {
        for (self.classes) |c| {
            if (std.mem.eql(u8, c.name, name)) return c;
        }
        return null;
    }
};

pub const ClosureBlocker = enum {
    closed,
    unconfigured,
    root_unavailable,
    scan_incomplete,
    java_input,
    pending_or_stale_unit,
    unclosed_unit,
};

const TrackedUnit = struct {
    scope: ScopeId,
    language: model.Language,
};

pub const Scope = struct {
    gpa: Allocator,
    roots: Roots = .empty,
    root_unavailable: []bool = &.{},
    scan_blocked: []bool = &.{},
    unit_scopes: std.AutoHashMapUnmanaged(model.SourceUnitId, TrackedUnit) = .empty,
    scope_units: []std.ArrayList(model.SourceUnitId) = &.{},
    inventories: std.AutoHashMapUnmanaged(model.SourceUnitId, UnitInventory) = .empty,
    scope_readers: []std.ArrayList(model.SourceUnitId) = &.{},
    name_readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,
    member_readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)) = .empty,

    pub fn init(gpa: Allocator) Scope {
        return .{ .gpa = gpa };
    }

    pub fn initWithRoots(
        gpa: Allocator,
        raw_roots: []const []const u8,
        excluded_directories: []const []const u8,
    ) ConfigError!Scope {
        var roots = try Roots.init(gpa, raw_roots, excluded_directories);
        errdefer roots.deinit(gpa);

        const n = roots.items.len;
        if (n == 0) return .{ .gpa = gpa, .roots = roots };

        const root_unavailable = try gpa.alloc(bool, n);
        errdefer gpa.free(root_unavailable);
        @memset(root_unavailable, false);

        const scan_blocked = try gpa.alloc(bool, n);
        errdefer gpa.free(scan_blocked);
        @memset(scan_blocked, false);

        const scope_units = try gpa.alloc(std.ArrayList(model.SourceUnitId), n);
        errdefer gpa.free(scope_units);
        @memset(scope_units, .empty);

        const scope_readers = try gpa.alloc(std.ArrayList(model.SourceUnitId), n);
        errdefer gpa.free(scope_readers);
        @memset(scope_readers, .empty);

        return .{
            .gpa = gpa,
            .roots = roots,
            .root_unavailable = root_unavailable,
            .scan_blocked = scan_blocked,
            .scope_units = scope_units,
            .scope_readers = scope_readers,
        };
    }

    pub fn deinit(self: *Scope) void {
        if (self.root_unavailable.len > 0) self.gpa.free(self.root_unavailable);
        if (self.scan_blocked.len > 0) self.gpa.free(self.scan_blocked);
        for (self.scope_units) |*list| list.deinit(self.gpa);
        if (self.scope_units.len > 0) self.gpa.free(self.scope_units);
        for (self.scope_readers) |*list| list.deinit(self.gpa);
        if (self.scope_readers.len > 0) self.gpa.free(self.scope_readers);

        var inv_it = self.inventories.valueIterator();
        while (inv_it.next()) |inv| inv.deinit(self.gpa);
        self.inventories.deinit(self.gpa);

        self.unit_scopes.deinit(self.gpa);

        freeReaderMap(self.gpa, &self.name_readers);
        freeReaderMap(self.gpa, &self.member_readers);

        self.roots.deinit(self.gpa);
        self.* = undefined;
    }

    fn freeReaderMap(
        gpa: Allocator,
        map: *std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
    ) void {
        var it = map.iterator();
        while (it.next()) |entry| {
            gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(gpa);
        }
        map.deinit(gpa);
    }

    pub fn scopeForPath(self: *const Scope, path: []const u8) ?ScopeId {
        return self.roots.scopeForPath(path);
    }

    pub fn rootCount(self: *const Scope) usize {
        return self.roots.items.len;
    }

    pub fn setRootAvailable(self: *Scope, scope_id: ScopeId, available: bool) bool {
        if (scope_id >= self.root_unavailable.len) return false;
        const was_unavailable = self.root_unavailable[scope_id];
        const now_unavailable = !available;
        self.root_unavailable[scope_id] = now_unavailable;
        return was_unavailable != now_unavailable;
    }

    pub fn rootAvailable(self: *const Scope, scope_id: ScopeId) bool {
        if (scope_id >= self.root_unavailable.len) return false;
        return !self.root_unavailable[scope_id];
    }

    pub fn resetScanBlockers(self: *Scope) void {
        @memset(self.scan_blocked, false);
    }

    pub fn noteScanDiagnostic(self: *Scope, path: []const u8, message: []const u8) void {
        if (self.roots.items.len == 0) return;
        const is_unit_budget = std.mem.indexOf(u8, message, "-unit budget") != null;
        if (is_unit_budget) {
            @memset(self.scan_blocked, true);
            return;
        }
        for (self.roots.items, 0..) |root_rel, idx| {
            if (pathAffectsRoot(path, root_rel)) {
                self.scan_blocked[idx] = true;
            }
        }
    }

    pub fn trackUnit(
        self: *Scope,
        unit: model.SourceUnitId,
        language: model.Language,
        path: []const u8,
    ) Allocator.Error!void {
        if (language != .kotlin and language != .java) return;
        const scope_id = self.scopeForPath(path) orelse {
            self.untrackUnit(unit);
            return;
        };

        if (self.unit_scopes.get(unit)) |prev| {
            if (prev.scope == scope_id and prev.language == language) return;
            self.leaveScope(prev.scope, unit);
            self.dropInventory(unit);
        }

        try self.unit_scopes.put(self.gpa, unit, .{ .scope = scope_id, .language = language });
        try appendUniqueUnit(self.gpa, &self.scope_units[scope_id], unit);
    }

    pub fn untrackUnit(self: *Scope, unit: model.SourceUnitId) void {
        if (self.unit_scopes.fetchRemove(unit)) |kv| {
            self.leaveScope(kv.value.scope, unit);
        }
        self.dropInventory(unit);
    }

    pub fn moveUnit(
        self: *Scope,
        unit: model.SourceUnitId,
        language: model.Language,
        new_path: []const u8,
    ) Allocator.Error!void {
        if (language != .kotlin and language != .java) {
            self.untrackUnit(unit);
            return;
        }
        const new_scope = self.scopeForPath(new_path);
        const prev = self.unit_scopes.get(unit);
        if (prev != null and new_scope != null and prev.?.scope == new_scope.? and prev.?.language == language) {
            return;
        }
        if (prev) |p| self.leaveScope(p.scope, unit);
        self.dropInventory(unit);

        if (new_scope) |sid| {
            try self.unit_scopes.put(self.gpa, unit, .{ .scope = sid, .language = language });
            try appendUniqueUnit(self.gpa, &self.scope_units[sid], unit);
        } else {
            _ = self.unit_scopes.remove(unit);
        }
    }

    /// Takes `unit` out of the membership and reader hints of `scope_id`. A
    /// reader that left a root no longer reads that root's providers, so a hint
    /// left behind would reanalyze it for another compilation's edits.
    fn leaveScope(self: *Scope, scope_id: ScopeId, unit: model.SourceUnitId) void {
        if (scope_id < self.scope_units.len) removeUnit(&self.scope_units[scope_id], unit);
        if (scope_id < self.scope_readers.len) removeUnit(&self.scope_readers[scope_id], unit);
        // Large enough for any `ScopeId` in decimal and the separator.
        var prefix_buf: [16]u8 = undefined;
        const prefix = std.fmt.bufPrint(&prefix_buf, "{d}\x00", .{scope_id}) catch unreachable;
        dropReaderHints(&self.name_readers, prefix, unit);
        dropReaderHints(&self.member_readers, prefix, unit);
    }

    /// Removes `unit` from every hint list whose key starts with `prefix`. An
    /// emptied list stays in the map until `deinit`, so no allocation can fail
    /// here.
    fn dropReaderHints(
        map: *std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
        prefix: []const u8,
        unit: model.SourceUnitId,
    ) void {
        var it = map.iterator();
        while (it.next()) |entry| {
            if (std.mem.startsWith(u8, entry.key_ptr.*, prefix)) removeUnit(entry.value_ptr, unit);
        }
    }

    fn dropInventory(self: *Scope, unit: model.SourceUnitId) void {
        if (self.inventories.fetchRemove(unit)) |kv| {
            var inv = kv.value;
            inv.deinit(self.gpa);
        }
    }

    pub fn noteInventory(self: *Scope, unit: model.SourceUnitId, inventory: UnitInventory) Allocator.Error!void {
        var owned = inventory;
        errdefer owned.deinit(self.gpa);
        self.dropInventory(unit);
        try self.inventories.put(self.gpa, unit, owned);
    }

    pub fn noteUnavailable(self: *Scope, unit: model.SourceUnitId) Allocator.Error!void {
        try self.noteInventory(unit, .{
            .parse_clean = false,
            .opens_scope = true,
        });
    }

    pub fn inventoryOf(self: *const Scope, unit: model.SourceUnitId) ?*const UnitInventory {
        return self.inventories.getPtr(unit);
    }

    pub fn scopeOfUnit(self: *const Scope, unit: model.SourceUnitId) ?ScopeId {
        if (self.unit_scopes.get(unit)) |t| return t.scope;
        return null;
    }

    pub fn closureStatus(self: *const Scope, graph: *const Graph, scope_id: ScopeId) ClosureBlocker {
        if (scope_id >= self.roots.items.len) return .unconfigured;
        if (self.root_unavailable[scope_id]) return .root_unavailable;
        if (self.scan_blocked[scope_id]) return .scan_incomplete;

        for (self.scope_units[scope_id].items) |uid| {
            const rec = graph.unit(uid) orelse continue;
            if (!rec.isLive()) continue;
            if (rec.language == .java) return .java_input;
            if (rec.language != .kotlin) continue;
            if (rec.analysis() != .current) return .pending_or_stale_unit;
            const inv = self.inventories.getPtr(uid) orelse return .unclosed_unit;
            if (inv.opens_scope) return .unclosed_unit;
        }
        return .closed;
    }

    pub fn isPackageClosed(
        self: *const Scope,
        graph: *const Graph,
        scope_id: ScopeId,
        package: []const u8,
    ) bool {
        if (self.closureStatus(graph, scope_id) != .closed) return false;
        for (self.scope_units[scope_id].items) |uid| {
            const rec = graph.unit(uid) orelse continue;
            if (!rec.isLive() or rec.language != .kotlin) continue;
            const inv = self.inventories.getPtr(uid) orelse return false;
            if (inv.opens_package and std.mem.eql(u8, inv.package, package)) return false;
        }
        return true;
    }

    /// Root closure as a reader sees it while it is being analyzed: its own
    /// graph freshness is not settled yet, so its fresh inventory stands in
    /// for it. A unit that keeps the root open needs no dependency: its
    /// analysis, removal or repair changes the root's aspects, which wake
    /// every reader of the root.
    pub fn readerClosure(
        self: *const Scope,
        graph: *const Graph,
        scope_id: ScopeId,
        reader: model.SourceUnitId,
    ) ClosureBlocker {
        if (scope_id >= self.roots.items.len) return .unconfigured;
        if (self.root_unavailable[scope_id]) return .root_unavailable;
        if (self.scan_blocked[scope_id]) return .scan_incomplete;

        // The verdict must not depend on membership order, which removals
        // permute, so the blocker listed first in `ClosureBlocker` wins.
        var worst: ClosureBlocker = .closed;
        for (self.scope_units[scope_id].items) |uid| {
            const blocker: ClosureBlocker = blk: {
                if (uid == reader) {
                    const inv = self.inventories.getPtr(uid) orelse break :blk .unclosed_unit;
                    break :blk if (inv.opens_scope) .unclosed_unit else .closed;
                }
                const rec = graph.unit(uid) orelse break :blk .closed;
                if (!rec.isLive()) break :blk .closed;
                if (rec.language == .java) break :blk .java_input;
                if (rec.language != .kotlin) break :blk .closed;
                if (rec.analysis() != .current) break :blk .pending_or_stale_unit;
                const inv = self.inventories.getPtr(uid) orelse break :blk .unclosed_unit;
                break :blk if (inv.opens_scope) .unclosed_unit else .closed;
            };
            if (blocker == .closed) continue;
            if (worst == .closed or @backingInt(blocker) < @backingInt(worst)) worst = blocker;
        }
        return worst;
    }

    pub const TypeMatch = struct {
        unit: model.SourceUnitId,
        type: *const TopLevelType,
        package: []const u8,
    };

    pub const TypeLookup = union(enum) {
        unique: TypeMatch,
        none,
        /// More than one type-namespace declaration of the name.
        competing,
        /// A unit of the package cannot establish all of its declarations.
        package_open: model.SourceUnitId,
    };

    /// The top-level type-namespace declarations of `name` in `package` within
    /// one root. The caller establishes the root's closure first, so every
    /// live Kotlin unit of the root has a current inventory.
    pub fn lookupType(
        self: *const Scope,
        graph: *const Graph,
        scope_id: ScopeId,
        package: []const u8,
        name: []const u8,
    ) TypeLookup {
        if (scope_id >= self.scope_units.len) return .none;
        var found: ?TypeMatch = null;
        var count: usize = 0;
        var opener: ?model.SourceUnitId = null;
        for (self.scope_units[scope_id].items) |uid| {
            const rec = graph.unit(uid) orelse continue;
            if (!rec.isLive() or rec.language != .kotlin) continue;
            const inv = self.inventories.getPtr(uid) orelse continue;
            if (!std.mem.eql(u8, inv.package, package)) continue;
            if (inv.opens_package and lessOptionalUnit(uid, opener)) opener = uid;
            for (inv.types) |*t| {
                if (!std.mem.eql(u8, t.name, name)) continue;
                count += 1;
                found = .{ .unit = uid, .type = t, .package = inv.package };
            }
        }
        if (opener) |uid| return .{ .package_open = uid };
        if (count > 1) return .competing;
        return if (found) |match| .{ .unique = match } else .none;
    }

    pub const CallableMatch = struct {
        unit: model.SourceUnitId,
        callable: *const TopLevelCallable,
        package: []const u8,
    };

    pub const CallableLookup = union(enum) {
        unique: CallableMatch,
        none,
        /// More than one top-level declaration a bare call of the name can
        /// reach: functions, properties, classifiers, type aliases, extensions
        /// or unclassified declarations.
        competing,
        /// A unit of the package cannot establish all of its declarations.
        package_open: model.SourceUnitId,
    };

    /// The top-level declarations of `name` in `package` within one root that
    /// a bare call `name()` can reach (ADR 023 rule 2). Every classifier and
    /// type alias also has an entry here, for its constructor or `invoke`
    /// operator. The caller establishes the root's closure first.
    pub fn lookupCallable(
        self: *const Scope,
        graph: *const Graph,
        scope_id: ScopeId,
        package: []const u8,
        name: []const u8,
    ) CallableLookup {
        if (scope_id >= self.scope_units.len) return .none;
        var found: ?CallableMatch = null;
        var count: usize = 0;
        var opener: ?model.SourceUnitId = null;
        for (self.scope_units[scope_id].items) |uid| {
            const rec = graph.unit(uid) orelse continue;
            if (!rec.isLive() or rec.language != .kotlin) continue;
            const inv = self.inventories.getPtr(uid) orelse continue;
            if (!std.mem.eql(u8, inv.package, package)) continue;
            if (inv.opens_package and lessOptionalUnit(uid, opener)) opener = uid;
            for (inv.callables) |*c| {
                if (!std.mem.eql(u8, c.name, name)) continue;
                count += 1;
                found = .{ .unit = uid, .callable = c, .package = inv.package };
            }
        }
        if (opener) |uid| return .{ .package_open = uid };
        if (count > 1) return .competing;
        return if (found) |match| .{ .unique = match } else .none;
    }

    /// Whether any live Kotlin unit of the root declares `package`.
    pub fn declaresPackage(
        self: *const Scope,
        graph: *const Graph,
        scope_id: ScopeId,
        package: []const u8,
    ) bool {
        if (scope_id >= self.scope_units.len) return false;
        for (self.scope_units[scope_id].items) |uid| {
            const rec = graph.unit(uid) orelse continue;
            if (!rec.isLive() or rec.language != .kotlin) continue;
            const inv = self.inventories.getPtr(uid) orelse continue;
            if (std.mem.eql(u8, inv.package, package)) return true;
        }
        return false;
    }

    pub fn noteScopeReader(self: *Scope, scope_id: ScopeId, unit: model.SourceUnitId) Allocator.Error!void {
        if (scope_id >= self.scope_readers.len) return;
        try appendUniqueUnit(self.gpa, &self.scope_readers[scope_id], unit);
    }

    pub fn readersOfScope(self: *const Scope, scope_id: ScopeId) []const model.SourceUnitId {
        if (scope_id >= self.scope_readers.len) return &.{};
        return self.scope_readers[scope_id].items;
    }

    pub fn noteNameReader(
        self: *Scope,
        scope_id: ScopeId,
        package: []const u8,
        name: []const u8,
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        const key = try std.fmt.allocPrint(self.gpa, "{d}\x00{s}\x00{s}", .{ scope_id, package, name });
        try noteReader(self.gpa, &self.name_readers, key, unit);
    }

    /// Records `unit` under `key`, which this call owns: the map keeps it for
    /// a new entry, and it is freed for an existing one or on failure.
    fn noteReader(
        gpa: Allocator,
        map: *std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
        key: []u8,
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        const gop = map.getOrPut(gpa, key) catch |err| {
            gpa.free(key);
            return err;
        };
        if (gop.found_existing) {
            gpa.free(key);
        } else {
            gop.value_ptr.* = .empty;
        }
        try appendUniqueUnit(gpa, gop.value_ptr, unit);
    }

    pub fn readersOfName(
        self: *const Scope,
        scope_id: ScopeId,
        package: []const u8,
        name: []const u8,
        gpa: Allocator,
    ) Allocator.Error![]const model.SourceUnitId {
        const key = try std.fmt.allocPrint(gpa, "{d}\x00{s}\x00{s}", .{ scope_id, package, name });
        defer gpa.free(key);
        const list = self.name_readers.get(key) orelse return &.{};
        return list.items;
    }

    pub fn noteMemberReader(
        self: *Scope,
        scope_id: ScopeId,
        package: []const u8,
        owner: []const u8,
        member: []const u8,
        unit: model.SourceUnitId,
    ) Allocator.Error!void {
        const key = try std.fmt.allocPrint(self.gpa, "{d}\x00{s}\x00{s}\x00{s}", .{ scope_id, package, owner, member });
        try noteReader(self.gpa, &self.member_readers, key, unit);
    }

    pub fn readersOfMember(
        self: *const Scope,
        scope_id: ScopeId,
        package: []const u8,
        owner: []const u8,
        member: []const u8,
        gpa: Allocator,
    ) Allocator.Error![]const model.SourceUnitId {
        const key = try std.fmt.allocPrint(gpa, "{d}\x00{s}\x00{s}\x00{s}", .{ scope_id, package, owner, member });
        defer gpa.free(key);
        const list = self.member_readers.get(key) orelse return &.{};
        return list.items;
    }
};

fn appendUniqueUnit(
    gpa: Allocator,
    list: *std.ArrayList(model.SourceUnitId),
    unit: model.SourceUnitId,
) Allocator.Error!void {
    if (std.mem.indexOfScalar(model.SourceUnitId, list.items, unit) != null) return;
    try list.append(gpa, unit);
}

fn removeUnit(list: *std.ArrayList(model.SourceUnitId), unit: model.SourceUnitId) void {
    if (std.mem.indexOfScalar(model.SourceUnitId, list.items, unit)) |i| _ = list.swapRemove(i);
}

/// Orders unit ids with `null` last, so a concrete unit replaces none.
fn lessOptionalUnit(a: ?model.SourceUnitId, b: ?model.SourceUnitId) bool {
    const left = a orelse return false;
    const right = b orelse return true;
    return @backingInt(left) < @backingInt(right);
}

/// One exported Kotlin unit-inventory property used by `Upkeep` to compare
/// unit state before and after edits, removals, and moves.
pub const Aspect = struct {
    scope: ScopeId,
    package: []const u8,
    name: []const u8,
    member: []const u8,
    kind: enum { unit_scope, package_surface, top_type, top_callable, class_shape, class_member, type_nested, type_super },
    flag_a: bool = false,
    flag_b: bool = false,
    flag_c: bool = false,
    flag_d: bool = false,
    count: u32 = 1,

    pub fn sameDescriptor(a: Aspect, b: Aspect) bool {
        return a.scope == b.scope and
            a.kind == b.kind and
            a.flag_a == b.flag_a and
            a.flag_b == b.flag_b and
            a.flag_c == b.flag_c and
            a.flag_d == b.flag_d and
            std.mem.eql(u8, a.package, b.package) and
            std.mem.eql(u8, a.name, b.name) and
            std.mem.eql(u8, a.member, b.member);
    }

    pub fn eql(a: Aspect, b: Aspect) bool {
        return a.sameDescriptor(b) and a.count == b.count;
    }
};

pub fn freeAspects(gpa: Allocator, list: *std.ArrayList(Aspect)) void {
    for (list.items) |a| freeAspectStrings(gpa, a);
    list.clearRetainingCapacity();
}

fn freeAspectStrings(gpa: Allocator, aspect: Aspect) void {
    if (aspect.package.len > 0) gpa.free(aspect.package);
    if (aspect.name.len > 0) gpa.free(aspect.name);
    if (aspect.member.len > 0) gpa.free(aspect.member);
}

fn upsertAspect(gpa: Allocator, out: *std.ArrayList(Aspect), candidate: Aspect) Allocator.Error!void {
    for (out.items) |*existing| {
        if (existing.sameDescriptor(candidate)) {
            existing.count += candidate.count;
            return;
        }
    }
    // Each string joins `owned` as soon as it is copied, so a failure on the
    // next copy or on the append frees exactly the copies already made.
    var owned = candidate;
    owned.package = "";
    owned.name = "";
    owned.member = "";
    errdefer freeAspectStrings(gpa, owned);
    if (candidate.package.len > 0) owned.package = try gpa.dupe(u8, candidate.package);
    if (candidate.name.len > 0) owned.name = try gpa.dupe(u8, candidate.name);
    if (candidate.member.len > 0) owned.member = try gpa.dupe(u8, candidate.member);
    try out.append(gpa, owned);
}

/// Captures the scope/package/declaration aspects currently contributed by `unit`.
pub fn aspectsOf(
    graph: *const Graph,
    scope: *const Scope,
    unit: model.SourceUnitId,
    gpa: Allocator,
    out: *std.ArrayList(Aspect),
) Allocator.Error!void {
    freeAspects(gpa, out);
    if (scope.roots.isEmpty()) return;
    const tracked = scope.unit_scopes.get(unit) orelse return;
    const rec = graph.unit(unit) orelse return;
    if (!rec.isLive()) return;

    if (tracked.language == .java) {
        try upsertAspect(gpa, out, .{
            .scope = tracked.scope,
            .package = "",
            .name = "",
            .member = "",
            .kind = .unit_scope,
            .flag_a = true, // java input opens scope
        });
        return;
    }
    if (tracked.language != .kotlin) return;

    const inv = scope.inventories.getPtr(unit) orelse {
        try upsertAspect(gpa, out, .{
            .scope = tracked.scope,
            .package = "",
            .name = "",
            .member = "",
            .kind = .unit_scope,
            .flag_a = true, // unanalyzed / unclosed
        });
        return;
    };

    try upsertAspect(gpa, out, .{
        .scope = tracked.scope,
        .package = "",
        .name = "",
        .member = "",
        .kind = .unit_scope,
        .flag_a = inv.opens_scope or rec.analysis() != .current,
    });

    if (!inv.parse_clean or rec.analysis() != .current) return;

    try upsertAspect(gpa, out, .{
        .scope = tracked.scope,
        .package = inv.package,
        .name = "",
        .member = "",
        .kind = .package_surface,
        .flag_a = inv.opens_package,
    });

    for (inv.types) |t| {
        // The kind decides whether a superclass walk may pass through the
        // type, so it is part of what a reader of the name observed.
        try upsertAspect(gpa, out, .{
            .scope = tracked.scope,
            .package = inv.package,
            .name = t.name,
            .member = @tagName(t.kind),
            .kind = .top_type,
            .flag_a = t.eligible,
            .flag_b = t.ordinary_final_class,
            .flag_c = t.visibility == .public,
            .flag_d = t.superclasses_known and t.nested_complete,
        });
        for (t.nested_names) |nested| {
            try upsertAspect(gpa, out, .{
                .scope = tracked.scope,
                .package = inv.package,
                .name = t.name,
                .member = nested,
                .kind = .type_nested,
            });
        }
        for (t.superclasses) |super| {
            // The binding is part of the descriptor: an import edit that
            // rebinds the superclass name changes the chain behind it.
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(gpa);
            try buf.print(gpa, "{s}\x00{s}\x00{s}", .{
                super.name,
                super.import_package orelse "",
                super.import_name orelse "",
            });
            try upsertAspect(gpa, out, .{
                .scope = tracked.scope,
                .package = inv.package,
                .name = t.name,
                .member = buf.items,
                .kind = .type_super,
                .flag_a = super.import_package != null,
            });
        }
    }

    for (inv.callables) |c| {
        try upsertAspect(gpa, out, .{
            .scope = tracked.scope,
            .package = inv.package,
            .name = c.name,
            .member = "",
            .kind = .top_callable,
            .flag_a = c.eligible,
            .flag_b = c.kind == .function,
            .flag_c = c.visibility == .public,
        });
    }

    for (inv.classes) |cl| {
        try upsertAspect(gpa, out, .{
            .scope = tracked.scope,
            .package = inv.package,
            .name = cl.name,
            .member = "",
            .kind = .class_shape,
            .flag_a = cl.ordinary_final_class,
            .flag_b = cl.members_complete,
        });
        for (cl.members) |m| {
            try upsertAspect(gpa, out, .{
                .scope = tracked.scope,
                .package = inv.package,
                .name = cl.name,
                .member = m.name,
                .kind = .class_member,
                .flag_a = m.eligible,
                .flag_b = m.kind == .method,
                .flag_c = m.visibility == .public,
            });
        }
    }
}

const testing = std.testing;

test "Roots normalizes valid disjoint roots and rejects invalid configurations" {
    const excluded = [_][]const u8{ "build", ".gradle" };

    var empty_roots = try Roots.init(testing.allocator, &.{}, &excluded);
    defer empty_roots.deinit(testing.allocator);
    try testing.expect(empty_roots.isEmpty());
    try testing.expect(empty_roots.scopeForPath("a/Main.kt") == null);

    var disjoint = try Roots.init(
        testing.allocator,
        &.{ "./app2/src/", "app//src", "lib/kotlin" },
        &excluded,
    );
    defer disjoint.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), disjoint.items.len);
    // Segment-prefix twin `app` vs `app2` is allowed and cleanly isolated.
    try testing.expectEqualStrings("app/src", disjoint.items[0]);
    try testing.expectEqualStrings("app2/src", disjoint.items[1]);
    try testing.expectEqualStrings("lib/kotlin", disjoint.items[2]);

    try testing.expectEqual(@as(?ScopeId, 0), disjoint.scopeForPath("app/src/Main.kt"));
    try testing.expectEqual(@as(?ScopeId, 1), disjoint.scopeForPath("app2/src/Main.kt"));
    try testing.expect(disjoint.scopeForPath("app/src_other/Main.kt") == null);
    try testing.expect(disjoint.scopeForPath("app/src/build/Gen.kt") == null);
    try testing.expect(disjoint.scopeForPath("app/src/.gradle/Gen.kt") == null);

    var whole = try Roots.init(testing.allocator, &.{"./"}, &excluded);
    defer whole.deinit(testing.allocator);
    try testing.expectEqualStrings(".", whole.items[0]);
    try testing.expectEqual(@as(?ScopeId, 0), whole.scopeForPath("Main.kt"));
    try testing.expectEqual(@as(?ScopeId, 0), whole.scopeForPath("sub/Main.kt"));
    try testing.expect(whole.scopeForPath("build/Main.kt") == null);

    try testing.expectError(error.EmptyRoot, Roots.init(testing.allocator, &.{""}, &excluded));
    try testing.expectError(error.AbsolutePath, Roots.init(testing.allocator, &.{"/abs/src"}, &excluded));
    try testing.expectError(error.AbsolutePath, Roots.init(testing.allocator, &.{"C:/src"}, &excluded));
    try testing.expectError(error.InvalidPath, Roots.init(testing.allocator, &.{"a\\b"}, &excluded));
    try testing.expectError(error.ParentSegment, Roots.init(testing.allocator, &.{"../out"}, &excluded));
    try testing.expectError(error.ParentSegment, Roots.init(testing.allocator, &.{"app/../b"}, &excluded));
    try testing.expectError(error.ExcludedDirectory, Roots.init(testing.allocator, &.{"app/build/src"}, &excluded));
    try testing.expectError(error.ExcludedDirectory, Roots.init(testing.allocator, &.{".gradle"}, &excluded));
    try testing.expectError(error.DuplicateRoot, Roots.init(testing.allocator, &.{ "app/src", "./app/src/" }, &excluded));
    try testing.expectError(error.OverlappingRoots, Roots.init(testing.allocator, &.{ "app", "app/src" }, &excluded));
    try testing.expectError(error.OverlappingRoots, Roots.init(testing.allocator, &.{ ".", "app/src" }, &excluded));
}

test "Scope tracks membership, closure blockers, and reader hints per root" {
    const excluded = [_][]const u8{ "build", ".gradle" };
    var scope = try Scope.initWithRoots(testing.allocator, &.{ "mod_a", "mod_b" }, &excluded);
    defer scope.deinit();

    var graph = try Graph.init(testing.allocator, "repo");
    defer graph.deinit();

    const a_kt = try graph.addSourceUnit("mod_a/Main.kt", .kotlin, "package demo\n");
    try scope.trackUnit(a_kt, .kotlin, "mod_a/Main.kt");
    // Pending before analysis completes.
    try testing.expectEqual(ClosureBlocker.pending_or_stale_unit, scope.closureStatus(&graph, 0));
    try testing.expectEqual(ClosureBlocker.closed, scope.closureStatus(&graph, 1));

    // Scan blocker inside mod_b affects only mod_b.
    scope.noteScanDiagnostic("mod_b/sub/sym", "symbolic links are not followed");
    try testing.expectEqual(ClosureBlocker.scan_incomplete, scope.closureStatus(&graph, 1));
    try testing.expectEqual(ClosureBlocker.pending_or_stale_unit, scope.closureStatus(&graph, 0));

    scope.resetScanBlockers();
    try testing.expectEqual(ClosureBlocker.closed, scope.closureStatus(&graph, 1));

    // Reader hint storage & deduplication.
    try scope.noteScopeReader(0, a_kt);
    try scope.noteScopeReader(0, a_kt);
    try testing.expectEqual(@as(usize, 1), scope.readersOfScope(0).len);

    try scope.noteNameReader(0, "demo", "Token", a_kt);
    try scope.noteNameReader(0, "demo", "Token", a_kt);
    try testing.expectEqual(@as(usize, 1), (try scope.readersOfName(0, "demo", "Token", testing.allocator)).len);

    try scope.noteMemberReader(0, "demo", "Token", "value", a_kt);
    try testing.expectEqual(@as(usize, 1), (try scope.readersOfMember(0, "demo", "Token", "value", testing.allocator)).len);
}

test "Scope reports a unit's graph freshness before its inventory" {
    var scope = try Scope.initWithRoots(testing.allocator, &.{"mod_a"}, &.{"build"});
    defer scope.deinit();
    var graph = try Graph.init(testing.allocator, "repo");
    defer graph.deinit();

    const unit = try graph.addSourceUnit("mod_a/Broken.kt", .kotlin, "package a\nclass Broken {\n");
    try scope.trackUnit(unit, .kotlin, "mod_a/Broken.kt");
    // What a failed parse records: the inventory opens the root, and the
    // graph never marks the unit analyzed.
    try scope.noteUnavailable(unit);
    try testing.expectEqual(ClosureBlocker.pending_or_stale_unit, scope.closureStatus(&graph, 0));

    // A current unit is judged by its inventory: one that cannot establish
    // closure, or none at all, leaves the root open.
    try graph.markAnalyzed(unit);
    try testing.expectEqual(ClosureBlocker.unclosed_unit, scope.closureStatus(&graph, 0));
    scope.dropInventory(unit);
    try testing.expectEqual(ClosureBlocker.unclosed_unit, scope.closureStatus(&graph, 0));
    try scope.noteInventory(unit, .{ .parse_clean = true, .opens_scope = false });
    try testing.expectEqual(ClosureBlocker.closed, scope.closureStatus(&graph, 0));
}
