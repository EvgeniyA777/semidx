//! ADR 023 rules 1 and 2: settles the simple written signature types and the
//! bare top-level call names of one Kotlin unit of an explicit closed JVM
//! root against the root's declaration projection and current graph
//! definitions.
//!
//! The frontend settles what its own syntax shadows (type parameters, the
//! classifiers a type and its companion declare, and a caller's local
//! bindings); everything else is answered here, before the frontend runs.
//! Every lookup is recorded as a reader hint first, because the reader that
//! most needs waking is the one whose lookup finds nothing today.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const model = core.model;
const contract = core.contract;
const Graph = core.Graph;

const kotlin = @import("kotlin.zig");
const kotlin_scope = @import("kotlin_scope.zig");
const Scope = kotlin_scope.Scope;

const provider_reason = "Kotlin signature type provider in the explicit closed JVM root (ADR 023 rule 1)";
const call_provider_reason = "Kotlin top-level function provider in the explicit closed JVM root (ADR 023 rule 2)";
const member_provider_reason = "Kotlin class member provider in the explicit closed JVM root (ADR 023 rule 3)";
/// A renaming import `import p.N as M` hides `p.N` from the package level,
/// so whatever the written `N` selects comes from a lower level.
const renamed_reason = "a renaming Kotlin import hides the package's declaration of this name, so a wildcard import or the Kotlin/JVM library may supply it";

/// How many superclass declarations one chain walk reads before giving up.
const max_chain_steps = 32;

pub const Resolver = struct {
    scope: *Scope,
    graph: *Graph,
    scope_id: kotlin_scope.ScopeId,
    reader: model.SourceUnitId,
    reader_inventory: *const kotlin_scope.UnitInventory,
    imports: kotlin.ImportSet,
    closure: kotlin_scope.ClosureBlocker,
    /// Scratch for the answers, their dependencies and graph reads.
    allocator: Allocator,
    dependencies: std.ArrayList(contract.DraftDependency) = .empty,

    /// Builds the context the Kotlin frontend reads for `reader`.
    pub fn context(
        scope: *Scope,
        graph: *Graph,
        scope_id: kotlin_scope.ScopeId,
        reader: model.SourceUnitId,
        root: ts.Node,
        source: []const u8,
        allocator: Allocator,
    ) !kotlin.Context {
        const inventory = scope.inventoryOf(reader) orelse return .empty;
        if (!inventory.parse_clean or root.hasError()) return .empty;
        const queries = try kotlin.signatureTypeQueries(allocator, root, source);
        const call_queries = try kotlin.topLevelCallQueries(allocator, root, source);
        const receiver_queries = try kotlin.receiverCallQueries(allocator, root, source);
        if (queries.len == 0 and call_queries.len == 0 and receiver_queries.len == 0) return .{ .scoped = true };
        // Any change to the root's closure or membership can change an
        // answer, so the reader is woken for every one of them.
        try scope.noteScopeReader(scope_id, reader);

        var resolver: Resolver = .{
            .scope = scope,
            .graph = graph,
            .scope_id = scope_id,
            .reader = reader,
            .reader_inventory = inventory,
            .imports = try kotlin.explicitImports(allocator, root, source),
            .closure = scope.readerClosure(graph, scope_id, reader),
            .allocator = allocator,
        };

        const answers = try allocator.alloc(kotlin.TypeResolution, queries.len);
        for (queries, answers) |query, *answer| {
            answer.* = .{
                .owner = query.owner,
                .name = query.name,
                .answer = try resolver.resolve(query.owner, query.name),
            };
        }
        const call_answers = try allocator.alloc(kotlin.CallResolution, call_queries.len);
        for (call_queries, call_answers) |name, *answer| {
            answer.* = .{ .name = name, .answer = try resolver.resolveCall(name) };
        }
        const receiver_answers = try allocator.alloc(kotlin.ReceiverResolution, receiver_queries.len);
        for (receiver_queries, receiver_answers) |query, *answer| {
            answer.* = .{ .query = query, .answer = try resolver.resolveReceiverCall(query.type_name, query.member) };
        }
        return .{
            .scoped = true,
            .types = answers,
            .calls = call_answers,
            .receiver_calls = receiver_answers,
            .dependencies = resolver.dependencies.items,
        };
    }

    fn depend(self: *Resolver, provider: model.SourceUnitId, reason: []const u8) !void {
        if (provider == self.reader) return;
        for (self.dependencies.items) |existing| {
            if (existing.provider == provider) return;
        }
        try self.dependencies.append(self.allocator, .{ .provider = provider, .reason = reason });
    }

    fn hint(self: *Resolver, package: []const u8, name: []const u8) !void {
        try self.scope.noteNameReader(self.scope_id, package, name, self.reader);
    }

    fn lookup(self: *Resolver, package: []const u8, name: []const u8) !Scope.TypeLookup {
        try self.hint(package, name);
        return self.scope.lookupType(self.graph, self.scope_id, package, name);
    }

    pub fn resolve(self: *Resolver, owner: []const u8, name: []const u8) !kotlin.TypeAnswer {
        return switch (try self.select(owner, name)) {
            .found => |found| self.admit(found),
            .unresolved => |reason| .{ .unresolved = reason },
        };
    }

    /// What the lookup of a written type name selected, before admission.
    const Selected = union(enum) {
        /// Never `.none`.
        found: Scope.TypeLookup,
        unresolved: []const u8,
    };

    fn select(self: *Resolver, owner: []const u8, name: []const u8) !Selected {
        if (self.closure != .closed) return .{ .unresolved = closureReason(self.closure) };

        if (owner.len > 0) {
            if (try self.inheritedShadow(owner, name)) |reason| return .{ .unresolved = reason };
        }

        const bound = self.imports.binding(name) catch
            return .{ .unresolved = "more than one explicit Kotlin import introduces this type name" };
        if (bound) |binding| return self.selectImported(binding);
        if (self.imports.hides(self.reader_inventory.package, name)) return .{ .unresolved = renamed_reason };

        const found = try self.lookup(self.reader_inventory.package, name);
        return switch (found) {
            .none => .{ .unresolved = if (self.imports.wildcard)
                "a Kotlin wildcard import may supply this type name"
            else
                "no top-level Kotlin classifier of this name in the closed root's package; the Kotlin/JVM library or the JDK may supply it" },
            else => .{ .found = found },
        };
    }

    fn selectImported(self: *Resolver, binding: kotlin.ExplicitImport) !Selected {
        const found = try self.lookup(binding.package, binding.original);
        if (!self.scope.declaresPackage(self.graph, self.scope_id, binding.package)) {
            return .{ .unresolved = "the explicit Kotlin import names a declaration outside the closed root" };
        }
        // `a.Outer.Inner` reads as package `a.Outer`, so an import path whose
        // parent is a top-level type of the root may name a nested classifier.
        if (binding.package.len > 0) {
            const dot = std.mem.lastIndexOfScalar(u8, binding.package, '.');
            const parent_package = if (dot) |at| binding.package[0..at] else "";
            const parent_name = if (dot) |at| binding.package[at + 1 ..] else binding.package;
            if (try self.lookup(parent_package, parent_name) != .none) {
                return .{ .unresolved = "the explicit Kotlin import may name a classifier nested in a top-level type" };
            }
        }
        return switch (found) {
            .none => .{ .unresolved = "the explicitly imported Kotlin package declares no top-level classifier of this name in the closed root" },
            else => .{ .found = found },
        };
    }

    fn admit(self: *Resolver, found: Scope.TypeLookup) !kotlin.TypeAnswer {
        switch (found) {
            .none => unreachable,
            .competing => return .{ .unresolved = "more than one top-level Kotlin declaration in the package uses this type name" },
            .package_open => return .{ .unresolved = "a unit of the Kotlin package has a declaration whose name could not be recovered" },
            .unique => |match| {
                if (!match.type.eligible) return .{ .unresolved = ineligibleReason(match.type) };
                // Keep the declaration the lookup selected: the written name
                // may be an alias that another type of the unit also bears.
                if (match.unit == self.reader) return .{ .local = try self.allocator.dupe(u8, match.type.name) };
                const entity = try self.graphDefinition(match.unit, null, @tagName(match.type.kind), match.type.name) orelse
                    return .{ .unresolved = "the Kotlin provider declaration is not a current graph definition" };
                try self.depend(match.unit, provider_reason);
                return .{ .external = .{ .entity = entity, .provider = match.unit } };
            },
        }
    }

    /// ADR 023 rule 2: the top-level function a bare call `name()` in a
    /// top-level function of the reader selects, once the frontend has ruled
    /// out the call's syntax and the caller's local bindings. An explicit
    /// import of the written name is the only level consulted when there is
    /// one; otherwise the reader's package is, unless a renaming import hides
    /// the package's declaration of the name. Lower levels (wildcard imports,
    /// the Kotlin/JVM library and the JDK) are never selected.
    pub fn resolveCall(self: *Resolver, name: []const u8) !kotlin.CallAnswer {
        if (self.closure != .closed) return .{ .unresolved = closureReason(self.closure) };

        const bound = self.imports.binding(name) catch
            return .{ .unresolved = "more than one explicit Kotlin import introduces this name" };
        if (bound) |binding| {
            const found = try self.lookupCallable(binding.package, binding.original);
            if (!self.scope.declaresPackage(self.graph, self.scope_id, binding.package)) {
                return .{ .unresolved = "the explicit Kotlin import names a declaration outside the closed root" };
            }
            // `a.Obj.f` reads as package `a.Obj`, so an import path whose
            // parent is a top-level type of the root may name a member.
            if (binding.package.len > 0) {
                const dot = std.mem.lastIndexOfScalar(u8, binding.package, '.');
                const parent_package = if (dot) |at| binding.package[0..at] else "";
                const parent_name = if (dot) |at| binding.package[at + 1 ..] else binding.package;
                if (try self.lookup(parent_package, parent_name) != .none) {
                    return .{ .unresolved = "the explicit Kotlin import may name a member of a top-level type" };
                }
            }
            return switch (found) {
                .none => .{ .unresolved = "the explicitly imported Kotlin package declares no top-level function of this name in the closed root" },
                else => self.admitCall(found),
            };
        }
        if (self.imports.hides(self.reader_inventory.package, name)) return .{ .unresolved = renamed_reason };

        const found = try self.lookupCallable(self.reader_inventory.package, name);
        return switch (found) {
            .none => .{ .unresolved = if (self.imports.wildcard)
                "a Kotlin wildcard import may supply this name"
            else
                "no top-level Kotlin function of this name in the closed root's package; the Kotlin/JVM library or the JDK may supply it" },
            else => self.admitCall(found),
        };
    }

    fn lookupCallable(self: *Resolver, package: []const u8, name: []const u8) !Scope.CallableLookup {
        try self.hint(package, name);
        return self.scope.lookupCallable(self.graph, self.scope_id, package, name);
    }

    fn admitCall(self: *Resolver, found: Scope.CallableLookup) !kotlin.CallAnswer {
        switch (found) {
            .none => unreachable,
            .competing => return .{ .unresolved = "more than one top-level Kotlin declaration in the package uses this name" },
            .package_open => return .{ .unresolved = "a unit of the Kotlin package has a declaration whose name could not be recovered" },
            .unique => |match| {
                if (!match.callable.eligible) return .{ .unresolved = ineligibleCallReason(match.callable) };
                if (match.unit == self.reader) return .{ .local = try self.allocator.dupe(u8, match.callable.name) };
                const entity = try self.graphDefinition(match.unit, null, "function", match.callable.name) orelse
                    return .{ .unresolved = "the Kotlin provider declaration is not a current graph definition" };
                try self.depend(match.unit, call_provider_reason);
                return .{ .external = .{ .entity = entity, .provider = match.unit } };
            },
        }
    }

    /// ADR 023 rule 3: the member a call `r.m()` selects, where `r` is an
    /// unrefined parameter of a top-level function of the reader whose
    /// written simple type is `type_name`. The type is looked up as rule 1
    /// does; it must be an ordinary final class with a complete member
    /// surface, and exactly one direct member may use the name: an eligible
    /// zero-parameter method. The target is that declaration, with no claim
    /// about runtime dispatch.
    pub fn resolveReceiverCall(self: *Resolver, type_name: []const u8, member: []const u8) !kotlin.ReceiverAnswer {
        const found = switch (try self.select("", type_name)) {
            .found => |found| found,
            .unresolved => |reason| return .{ .unresolved = reason },
        };
        switch (try self.admit(found)) {
            .unresolved => |reason| return .{ .unresolved = reason },
            .local, .external => {},
        }
        const match = found.unique;
        // A change to the member's shape or to the class's member surface
        // wakes the reader even while the class keeps its identity.
        try self.scope.noteMemberReader(self.scope_id, match.package, match.type.name, member, self.reader);
        if (match.type.kind != .class) return .{ .unresolved = "the Kotlin receiver type is not a class; an interface or object is outside rule 3" };
        const inventory = self.scope.inventoryOf(match.unit) orelse
            return .{ .unresolved = "the Kotlin receiver class has no current declaration inventory" };
        const class = inventory.findClass(match.type.name) orelse
            return .{ .unresolved = "the Kotlin receiver class has no member inventory" };
        if (!match.type.ordinary_final_class) return .{ .unresolved = receiverClassReason(&class) };

        var selected: ?kotlin_scope.ClassMember = null;
        var count: usize = 0;
        for (class.members) |declared| {
            if (!std.mem.eql(u8, declared.name, member)) continue;
            count += 1;
            selected = declared;
        }
        const declared = selected orelse
            return .{ .unresolved = "the Kotlin receiver class declares no member of this name; an extension or the Kotlin/JVM library may supply it" };
        if (count > 1) return .{ .unresolved = "more than one member of the Kotlin receiver class uses this name" };
        if (!declared.eligible) return .{ .unresolved = ineligibleMemberReason(&declared) };
        if (match.unit == self.reader) return .{ .local = .{
            .owner = try self.allocator.dupe(u8, match.type.name),
            .member = try self.allocator.dupe(u8, declared.name),
        } };
        const entity = try self.graphDefinition(match.unit, match.type.name, "method", declared.name) orelse
            return .{ .unresolved = "the Kotlin member declaration is not a current graph definition" };
        try self.depend(match.unit, member_provider_reason);
        return .{ .external = .{ .entity = entity, .provider = match.unit } };
    }

    /// The live, current definition the Kotlin frontend recorded with `role`
    /// and `declared` name in `unit`: a top-level one when `container` is
    /// `null`, otherwise one directly inside the top-level type `container`.
    fn graphDefinition(
        self: *Resolver,
        unit: model.SourceUnitId,
        container: ?[]const u8,
        role: []const u8,
        declared: []const u8,
    ) !?model.EntityId {
        var definitions: std.ArrayList(model.EntityId) = .empty;
        try self.graph.definitionsInUnit(unit, &definitions, self.allocator);
        var found: ?model.EntityId = null;
        for (definitions.items) |id| {
            const entity = self.graph.entity(id).?;
            if (entity.identity.language != .kotlin) continue;
            const path = entity.identity.container_path;
            if (container) |owner| {
                if (path.len != 1 or !std.mem.eql(u8, path[0], owner)) continue;
            } else if (path.len != 0) continue;
            if (!std.mem.eql(u8, entity.identity.role, role)) continue;
            const name = entity.identity.name orelse continue;
            if (!std.mem.eql(u8, name, declared)) continue;
            const fact = self.graph.currentDefinitionFact(id) orelse continue;
            if (!std.mem.eql(u8, fact.producer.name, kotlin.capabilities.producer.name)) continue;
            if (found != null) return null;
            found = id;
        }
        return found;
    }

    /// Why a classifier a superclass of `owner` declares may shadow `name`, or
    /// `null` when the whole superclass chain is inside the root and declares
    /// none of that name. Inherited classifiers take precedence over both the
    /// package and explicit imports (ADR 023 rule 1).
    fn inheritedShadow(self: *Resolver, owner: []const u8, name: []const u8) !?[]const u8 {
        const start = uniqueType(self.reader_inventory, owner) orelse
            return "the enclosing Kotlin type's name is declared more than once in its unit";

        const Step = struct { type: *const kotlin_scope.TopLevelType, package: []const u8 };
        var pending: std.ArrayList(Step) = .empty;
        var visited: std.ArrayList(*const kotlin_scope.TopLevelType) = .empty;
        try pending.append(self.allocator, .{ .type = start, .package = self.reader_inventory.package });
        var steps: usize = 0;
        while (pending.pop()) |step| {
            steps += 1;
            if (steps > max_chain_steps) return "the Kotlin superclass chain is too long to settle";
            if (!step.type.nested_complete) {
                return "a Kotlin superclass declares a nested classifier whose name could not be recovered";
            }
            if (step.type != start and step.type.declaresNested(name)) {
                return "a classifier nested in a superclass of the enclosing Kotlin type shadows the written type name";
            }
            if (!step.type.superclasses_known) {
                return "a superclass of the enclosing Kotlin type is not a simple name its unit binds to an explicit import or a package declaration";
            }
            for (step.type.superclasses) |super| {
                const package = super.import_package orelse step.package;
                const declared = super.import_name orelse super.name;
                const found = try self.lookup(package, declared);
                const match = switch (found) {
                    .unique => |match| match,
                    .none => return "a superclass of the enclosing Kotlin type is outside the closed root and may declare a nested classifier of this name",
                    .competing, .package_open => return "a superclass of the enclosing Kotlin type cannot be settled in the closed root",
                };
                // The name binds to this declaration only if nothing can make
                // the compiler pass it over: an annotation such as
                // `@Deprecated(level = HIDDEN)`, or a visibility that hides it,
                // sends the lookup on to another level. Until the binding is
                // proven, neither its classifiers nor its kind are evidence.
                if (!match.type.eligible) {
                    return "a superclass name of the enclosing Kotlin type binds to a declaration that is annotated, not public or internal, or outside the covered shapes, so the binding is not proven";
                }
                switch (match.type.kind) {
                    // An interface contributes no nested classifier.
                    .interface => continue,
                    .class => {},
                    else => return "a superclass of the enclosing Kotlin type is not a class the closed root settles",
                }
                if (std.mem.indexOfScalar(*const kotlin_scope.TopLevelType, visited.items, match.type) != null) continue;
                try visited.append(self.allocator, match.type);
                try pending.append(self.allocator, .{ .type = match.type, .package = match.package });
            }
        }
        return null;
    }
};

fn uniqueType(inventory: *const kotlin_scope.UnitInventory, name: []const u8) ?*const kotlin_scope.TopLevelType {
    var found: ?*const kotlin_scope.TopLevelType = null;
    for (inventory.types) |*declared| {
        if (!std.mem.eql(u8, declared.name, name)) continue;
        if (found != null) return null;
        found = declared;
    }
    return found;
}

fn closureReason(blocker: kotlin_scope.ClosureBlocker) []const u8 {
    return switch (blocker) {
        .closed => unreachable,
        .unconfigured => "the Kotlin unit is outside an explicit closed JVM root",
        .root_unavailable => "the explicit Kotlin closed root is unavailable, so a declaration may be concealed",
        .scan_incomplete => "the scan of the explicit Kotlin closed root is incomplete, so a declaration may be concealed",
        .java_input => "Java source inside the explicit Kotlin closed root may declare this name",
        .pending_or_stale_unit => "a unit of the explicit Kotlin closed root is pending or stale and may conceal a declaration",
        .unclosed_unit => "a unit of the explicit Kotlin closed root has an incomplete declaration inventory",
    };
}

fn ineligibleCallReason(declared: *const kotlin_scope.TopLevelCallable) []const u8 {
    return switch (declared.kind) {
        .property => "a top-level Kotlin property of this name competes, and its value may be invoked",
        .constructor => "the Kotlin name is a classifier, whose constructor or invoke operator rule 2 does not cover",
        .type_alias => "the Kotlin name is a type alias, which rule 2 does not follow",
        .extension => "the Kotlin name is a top-level extension, which rule 2 does not cover",
        .unclassified => "the Kotlin name is declared by a construct outside the covered declaration slice",
        .function => if (declared.has_value_params)
            "the Kotlin top-level function declares value parameters"
        else if (declared.has_type_params)
            "the Kotlin top-level function declares type parameters"
        else if (declared.is_suspend)
            "the Kotlin top-level function is suspend"
        else switch (declared.visibility) {
            .private, .protected => "the Kotlin top-level function is not public or internal",
            .public, .internal => if (declared.annotated)
                "the Kotlin top-level function is annotated"
            else
                "the Kotlin top-level function is outside the covered declaration slice",
        },
    };
}

fn receiverClassReason(class: *const kotlin_scope.ClassInventory) []const u8 {
    if (class.has_supertypes) return "the Kotlin receiver class declares supertypes, so an inherited member may compete";
    if (class.has_companion) return "the Kotlin receiver class declares a companion object";
    if (class.has_nested_type) return "the Kotlin receiver class declares a nested classifier";
    if (!class.members_complete) return "the Kotlin receiver class has a member whose name could not be recovered";
    return "the Kotlin receiver class is not an ordinary final class: it is open, abstract, sealed, data, value, inline, inner, expect, actual or external";
}

fn ineligibleMemberReason(declared: *const kotlin_scope.ClassMember) []const u8 {
    return switch (declared.kind) {
        .property => "a Kotlin member property of this name competes, and its value may be invoked",
        .extension => "the Kotlin member of this name is a member extension, which rule 3 does not cover",
        .unclassified => "the Kotlin member name is declared by a construct outside the covered declaration slice",
        .method => if (declared.has_value_params)
            "the Kotlin member declares value parameters"
        else if (declared.has_type_params)
            "the Kotlin member declares type parameters"
        else if (declared.is_suspend)
            "the Kotlin member is suspend"
        else switch (declared.visibility) {
            .private, .protected => "the Kotlin member is not public or internal, so an extension may be selected instead",
            .public, .internal => if (declared.annotated)
                "the Kotlin member is annotated, and an annotation such as a hiding deprecation can pass it over"
            else
                "the Kotlin member is outside the covered declaration slice",
        },
    };
}

fn ineligibleReason(declared: *const kotlin_scope.TopLevelType) []const u8 {
    return switch (declared.kind) {
        .type_alias => "the Kotlin name is a type alias, which rule 1 does not follow",
        .enum_class, .annotation_class => "the Kotlin name is an enum or annotation class outside rule 1 coverage",
        .unclassified => "the Kotlin name is declared by a construct outside the covered declaration slice",
        .class, .interface, .object => switch (declared.visibility) {
            .private, .protected => "the Kotlin provider is not public or internal",
            .public, .internal => if (declared.annotated)
                "the Kotlin provider is annotated"
            else
                "the Kotlin provider is outside the covered declaration slice",
        },
    };
}
