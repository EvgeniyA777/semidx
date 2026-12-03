//! Python class hierarchy & C3 MRO projection ([ADR 025](../../docs/adr/025_python_mro_super_typed_receivers_and_reexports.md)).
//!
//! Reads already-indexed `class` and `method` definitions and base-class
//! `REFERENCES` claims from `core.Graph`, combines them with the in-progress
//! local classes of the unit currently being analyzed, and computes Python's
//! exact C3 linearization (MRO) fail-closed.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const model = core.model;
const contract = core.contract;
const Graph = core.Graph;

/// Prefix placed on base-class `REFERENCES` resolution explanations so
/// `python_hierarchy` distinguishes base-class edges from type-annotation
/// references emitted out of the same class entity.
pub const base_class_prefix = "base class: ";

pub const bases_closed_key = "python.bases_closed";
pub const method_kind_key = "python.method_kind";
pub const shadowed_members_key = "python.shadowed_members";
pub const instance_assigned_key = "python.instance_assigned";
pub const dynamic_instance_attrs_key = "python.dynamic_instance_attrs";
pub const mutates_class_key = "python.mutates_class";
pub const inherits_generic_key = "python.inherits_generic";

pub const max_depth: usize = 16;

pub const MethodKind = enum {
    instance,
    classmethod,
    staticmethod,
    property,
    decorated_other,

    pub fn label(self: MethodKind) []const u8 {
        return @tagName(self);
    }

    pub fn fromLabel(raw: ?[]const u8) MethodKind {
        const s = raw orelse return .instance;
        if (std.mem.eql(u8, s, "classmethod")) return .classmethod;
        if (std.mem.eql(u8, s, "staticmethod")) return .staticmethod;
        if (std.mem.eql(u8, s, "property")) return .property;
        if (std.mem.eql(u8, s, "decorated_other")) return .decorated_other;
        return .instance;
    }
};

pub const ClassId = union(enum) {
    local: u32,
    external: model.EntityId,

    pub fn eql(a: ClassId, b: ClassId) bool {
        return switch (a) {
            .local => |la| switch (b) {
                .local => |lb| la == lb,
                .external => false,
            },
            .external => |ea| switch (b) {
                .local => false,
                .external => |eb| std.meta.eql(ea, eb),
            },
        };
    }
};

pub const MethodTarget = union(enum) {
    local: u32,
    external: contract.ExternalTarget,
};

pub const MethodEntry = struct {
    name: []const u8,
    target: MethodTarget,
    kind: MethodKind,
};

pub const ClassNode = struct {
    id: ClassId,
    name: []const u8,
    /// Provider unit for external classes (null for local classes).
    unit: ?model.SourceUnitId = null,
    /// True iff class has no disallowed class decorators and all base classes
    /// resolved to covered `class` definitions.
    bases_closed: bool,
    /// True iff class directly lists stdlib `typing.Generic` as a base.
    inherits_generic: bool = false,
    bases: []const ClassId,
    methods: []const MethodEntry,
    /// Non-`def` class-body bindings and synthesized `@dataclass` dunders
    /// (shadow inherited methods if no direct `def` exists on this class).
    shadowed_members: []const []const u8 = &.{},
    /// Attributes assigned on `self.<attr>` (or alias of `self`) in methods of
    /// this class (shadow both direct and inherited methods on instances).
    instance_assigned_members: []const []const u8 = &.{},
    /// True iff any method mutates instance attributes dynamically (`setattr`,
    /// `delattr`, `self.__dict__`, `vars(self)` mutation/escape).
    has_dynamic_instance_attrs: bool = false,
    /// True iff any method can mutate `self.__class__` (breaking exact
    /// constructor-class guarantees for both `x.m()` and `super(Anchor, x).m()`).
    has_class_mutation: bool = false,
};

pub const MroResult = union(enum) {
    closed: []const ClassId,
    open_base,
    cycle,
    inconsistent_mro,
    depth_cap,
    unknown_class,

    pub fn reason(self: MroResult) []const u8 {
        return switch (self) {
            .closed => "",
            .open_base => "class hierarchy is open (a base class is unresolved, external, ambiguous, or carries a disallowed decorator)",
            .cycle => "class hierarchy contains an inheritance cycle",
            .inconsistent_mro => "class hierarchy has no consistent Python C3 method resolution order",
            .depth_cap => "class hierarchy exceeds the MRO depth cap",
            .unknown_class => "target class is not indexed in scope",
        };
    }
};

/// Loads transitive `ClassNode` descriptors from `graph` starting from
/// `seed_classes` (all allocated from `allocator`, typically an arena).
pub fn loadExternalClasses(
    graph: *Graph,
    seed_classes: []const model.EntityId,
    allocator: Allocator,
) Allocator.Error![]const ClassNode {
    if (seed_classes.len == 0) return &.{};

    var nodes: std.ArrayList(ClassNode) = .empty;
    var queue: std.ArrayList(model.EntityId) = .empty;
    for (seed_classes) |id| {
        if (!containsEntity(queue.items, id)) try queue.append(allocator, id);
    }

    var cursor: usize = 0;
    while (cursor < queue.items.len) : (cursor += 1) {
        const cls_id = queue.items[cursor];
        const entity = graph.entity(cls_id) orelse continue;
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .python) continue;
        if (!std.mem.eql(u8, entity.identity.role, "class")) continue;
        const cls_name = entity.identity.name orelse continue;
        const unit_id = switch (entity.identity.scope) {
            .unit => |u| u,
            else => continue,
        };
        const unit_rec = graph.unit(unit_id) orelse continue;
        if (!unit_rec.isLive()) continue;

        var bases_closed = std.mem.eql(u8, entity.extension.get(bases_closed_key) orelse "false", "true");

        var claims: std.ArrayList(model.Assertion) = .empty;
        try graph.currentRelationshipsFrom(cls_id, &claims, allocator);
        var bases: std.ArrayList(ClassId) = .empty;
        for (claims.items) |claim| {
            const rel = claim.claim.relationship;
            if (rel.kind != .references) continue;
            switch (claim.resolution) {
                .fact => |f| {
                    if (!std.mem.startsWith(u8, f.method, base_class_prefix)) continue;
                    switch (rel.target) {
                        .entity => |target_id| {
                            try bases.append(allocator, .{ .external = target_id });
                            if (!containsEntity(queue.items, target_id)) {
                                try queue.append(allocator, target_id);
                            }
                        },
                        else => bases_closed = false,
                    }
                },
                .unresolved => |u| {
                    if (std.mem.startsWith(u8, u.explanation, base_class_prefix)) {
                        bases_closed = false;
                    }
                },
                else => {},
            }
        }

        // Collect direct methods of this class from the provider unit.
        var defs: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(unit_id, &defs, allocator);
        var methods: std.ArrayList(MethodEntry) = .empty;
        for (defs.items) |def_id| {
            const m = graph.entity(def_id) orelse continue;
            if (!m.isLive() or m.kind != .definition) continue;
            if (m.identity.language != .python) continue;
            if (!std.mem.eql(u8, m.identity.role, "method")) continue;
            if (m.identity.container_path.len != 1) continue;
            if (!std.mem.eql(u8, m.identity.container_path[0], cls_name)) continue;
            const mname = m.identity.name orelse continue;
            try methods.append(allocator, .{
                .name = mname,
                .target = .{ .external = .{ .entity = def_id, .provider = unit_id } },
                .kind = MethodKind.fromLabel(m.extension.get(method_kind_key)),
            });
        }

        const inherits_generic = std.mem.eql(u8, entity.extension.get(inherits_generic_key) orelse "false", "true");
        const has_dynamic_inst = std.mem.eql(u8, entity.extension.get(dynamic_instance_attrs_key) orelse "false", "true");
        const has_class_mut = std.mem.eql(u8, entity.extension.get(mutates_class_key) orelse "false", "true");
        const shadowed = try splitCommaList(allocator, entity.extension.get(shadowed_members_key) orelse "");
        const inst_assigned = try splitCommaList(allocator, entity.extension.get(instance_assigned_key) orelse "");

        try nodes.append(allocator, .{
            .id = .{ .external = cls_id },
            .name = cls_name,
            .unit = unit_id,
            .bases_closed = bases_closed,
            .inherits_generic = inherits_generic,
            .bases = try bases.toOwnedSlice(allocator),
            .methods = try methods.toOwnedSlice(allocator),
            .shadowed_members = shadowed,
            .instance_assigned_members = inst_assigned,
            .has_dynamic_instance_attrs = has_dynamic_inst,
            .has_class_mutation = has_class_mut,
        });
    }

    return try nodes.toOwnedSlice(allocator);
}

fn splitCommaList(allocator: Allocator, raw: []const u8) Allocator.Error![]const []const u8 {
    if (raw.len == 0) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |item| {
        if (item.len > 0) try out.append(allocator, item);
    }
    return try out.toOwnedSlice(allocator);
}

fn containsEntity(slice: []const model.EntityId, target: model.EntityId) bool {
    for (slice) |item| {
        if (std.meta.eql(item, target)) return true;
    }
    return false;
}

pub fn findClassNode(
    id: ClassId,
    local_nodes: []const ClassNode,
    external_nodes: []const ClassNode,
) ?*const ClassNode {
    switch (id) {
        .local => {
            for (local_nodes) |*n| {
                if (ClassId.eql(n.id, id)) return n;
            }
        },
        .external => {
            for (external_nodes) |*n| {
                if (ClassId.eql(n.id, id)) return n;
            }
        },
    }
    return null;
}

/// Computes Python's exact C3 linearization (MRO) for `start`.
pub fn computeMro(
    allocator: Allocator,
    start: ClassId,
    local_nodes: []const ClassNode,
    external_nodes: []const ClassNode,
) Allocator.Error!MroResult {
    var stack: std.ArrayList(ClassId) = .empty;
    defer stack.deinit(allocator);
    return computeMroRec(allocator, start, local_nodes, external_nodes, &stack, 0);
}

fn computeMroRec(
    allocator: Allocator,
    current: ClassId,
    local_nodes: []const ClassNode,
    external_nodes: []const ClassNode,
    visiting: *std.ArrayList(ClassId),
    depth: usize,
) Allocator.Error!MroResult {
    if (depth >= max_depth) return .depth_cap;
    for (visiting.items) |v| {
        if (ClassId.eql(v, current)) return .cycle;
    }
    const node = findClassNode(current, local_nodes, external_nodes) orelse return .unknown_class;
    if (!node.bases_closed) return .open_base;

    if (node.bases.len == 0) {
        const single = try allocator.alloc(ClassId, 1);
        single[0] = current;
        return .{ .closed = single };
    }

    try visiting.append(allocator, current);
    defer _ = visiting.pop();

    // Build C3 merge sequences: [L(B1), ..., L(Bn), [B1, ..., Bn]].
    var seqs: std.ArrayList(std.ArrayList(ClassId)) = .empty;
    defer {
        for (seqs.items) |*s| s.deinit(allocator);
        seqs.deinit(allocator);
    }

    for (node.bases) |base_id| {
        const base_res = try computeMroRec(allocator, base_id, local_nodes, external_nodes, visiting, depth + 1);
        switch (base_res) {
            .closed => |base_mro| {
                defer allocator.free(base_mro);
                var copy: std.ArrayList(ClassId) = .empty;
                errdefer copy.deinit(allocator);
                try copy.appendSlice(allocator, base_mro);
                try seqs.append(allocator, copy);
            },
            else => return base_res,
        }
    }

    var direct_bases: std.ArrayList(ClassId) = .empty;
    errdefer direct_bases.deinit(allocator);
    try direct_bases.appendSlice(allocator, node.bases);
    try seqs.append(allocator, direct_bases);

    var result: std.ArrayList(ClassId) = .empty;
    errdefer result.deinit(allocator);
    try result.append(allocator, current);

    while (true) {
        var any_non_empty = false;
        var chosen: ?ClassId = null;

        for (seqs.items) |seq| {
            if (seq.items.len == 0) continue;
            any_non_empty = true;
            const head = seq.items[0];
            var in_any_tail = false;
            for (seqs.items) |other| {
                if (other.items.len <= 1) continue;
                for (other.items[1..]) |tail_item| {
                    if (ClassId.eql(tail_item, head)) {
                        in_any_tail = true;
                        break;
                    }
                }
                if (in_any_tail) break;
            }
            if (!in_any_tail) {
                chosen = head;
                break;
            }
        }

        if (!any_non_empty) break;
        const candidate = chosen orelse {
            result.deinit(allocator);
            return .inconsistent_mro;
        };
        try result.append(allocator, candidate);
        for (seqs.items) |*seq| {
            if (seq.items.len > 0 and ClassId.eql(seq.items[0], candidate)) {
                _ = seq.orderedRemove(0);
            }
        }
    }

    return .{ .closed = try result.toOwnedSlice(allocator) };
}
