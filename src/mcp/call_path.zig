//! One shortest chain of established calls from one definition to another
//! ([ADR 027](../../docs/adr/027_explain_impact_with_bounded_call_paths.md),
//! [Plan 032](../../docs/plans/032_bounded_call_paths_for_impact_analysis.md)).
//!
//! A breadth-first search over one published snapshot. Every step is a recorded
//! `CALLS` assertion that is a current fact naming a live, current definition
//! whose unit's analysis is current, so a returned path is static declaration
//! reachability that the graph established hop by hop. Nothing here resolves a
//! name: an unresolved, approximate, stale, or non-call claim never becomes a
//! step, and a written name that matches the target links nothing.
//!
//! The search is bounded by raw candidates, not by matches: every outgoing
//! relationship it reads is charged before any eligibility check, so a bucket
//! full of claims that turn out to be ineligible costs what it holds. It reads
//! only the outgoing buckets of definitions it reached and looks endpoints and
//! evidence up by id, so its cost is independent of how much of the graph it
//! never reaches.
//!
//! This module knows nothing of JSON, the filesystem, the server, or any
//! frontend. `tools.zig` validates arguments and renders the result.

const std = @import("std");
const Allocator = std.mem.Allocator;

const semidx = @import("semidx");

const model = semidx.model;
const Snapshot = semidx.Snapshot;
const EntityId = model.EntityId;

pub const Bounds = struct {
    /// Most calls a path may have. Definitions at that depth are not
    /// expanded. Null searches without a hop bound, within `max_candidates`.
    max_hops: ?u32 = null,
    /// Raw outgoing relationship candidates the search may inspect. At least
    /// one.
    max_candidates: u64,
};

/// A proven route: `definitions[i]` calls `definitions[i + 1]` through
/// `steps[i]`.
pub const Path = struct {
    definitions: []const model.Entity,
    steps: []const model.Assertion,

    pub fn hops(self: Path) usize {
        return self.steps.len;
    }

    fn deinit(self: Path, gpa: Allocator) void {
        gpa.free(self.definitions);
        gpa.free(self.steps);
    }
};

/// An unresolved call the search read from a definition it reached, with the
/// proven route to that definition. It names no target and says nothing about
/// the requested endpoint, whatever name it wrote.
pub const UnresolvedExample = struct {
    prefix: Path,
    call: model.Assertion,
};

pub const NoPath = struct {
    example: ?UnresolvedExample,
    /// A definition at the hop bound has outgoing candidates the search did
    /// not read. Says only that deeper candidates exist, not that any of them
    /// is an eligible call.
    unexamined_at_boundary: bool,
};

pub const Outcome = union(enum) {
    found: Path,
    /// The search finished within its scope and found no route.
    no_path: NoPath,
    /// The candidate budget stopped the search before a further candidate in
    /// scope could be read. Reachability is undetermined.
    search_limit_reached,
};

pub const Result = struct {
    outcome: Outcome,
    /// Raw candidates read, including every one discarded by eligibility or
    /// deduplication.
    inspected: u64,

    pub fn deinit(self: *Result, gpa: Allocator) void {
        switch (self.outcome) {
            .found => |path| path.deinit(gpa),
            .no_path => |none| if (none.example) |example| example.prefix.deinit(gpa),
            .search_limit_reached => {},
        }
        self.* = undefined;
    }
};

/// Why an id cannot be a path endpoint or step.
pub const Ineligible = error{
    /// No live entity has this id in the snapshot.
    Absent,
    NotADefinition,
    NoSourceEvidence,
    /// Its existence was established against contents its unit no longer has.
    Stale,
    /// The unit that introduced it is not currently analyzed.
    UnitNotCurrent,
};

/// The entity at `id` when it is a live definition with source evidence that
/// is current in a unit whose analysis is current. Reads by id only.
pub fn eligibleDefinition(snapshot: *const Snapshot, id: EntityId) Ineligible!model.Entity {
    const entity = snapshot.entityById(id) orelse return error.Absent;
    if (!entity.isLive()) return error.Absent;
    if (entity.kind != .definition) return error.NotADefinition;
    const evidence = entity.evidence orelse return error.NoSourceEvidence;
    if (snapshot.entityFreshness(entity) != .current) return error.Stale;
    if (!unitIsCurrent(snapshot, evidence.unit)) return error.UnitNotCurrent;
    return entity;
}

fn unitIsCurrent(snapshot: *const Snapshot, id: model.SourceUnitId) bool {
    const view = snapshot.unit(id) orelse return false;
    return view.analysis() == .current;
}

/// A claim about its unit's current contents, read by a current analysis.
fn evidenceIsCurrent(snapshot: *const Snapshot, assertion: model.Assertion) bool {
    if (snapshot.assertionFreshness(assertion) != .current) return false;
    const evidence = assertion.evidence orelse return false;
    return unitIsCurrent(snapshot, evidence.unit);
}

/// The target of a candidate that may be a path step, or null.
fn stepTarget(snapshot: *const Snapshot, assertion: model.Assertion) ?EntityId {
    const relationship = assertion.relationship() orelse return null;
    if (relationship.kind != .calls) return null;
    if (!assertion.resolution.isFact()) return null;
    const target = switch (relationship.target) {
        .entity => |id| id,
        .designator => return null,
    };
    if (!evidenceIsCurrent(snapshot, assertion)) return null;
    _ = eligibleDefinition(snapshot, target) catch return null;
    return target;
}

/// Whether a candidate can be the unresolved example of a negative answer.
fn isExampleCall(snapshot: *const Snapshot, assertion: model.Assertion) bool {
    const relationship = assertion.relationship() orelse return false;
    if (relationship.kind != .calls) return false;
    if (assertion.resolution.category() != .unresolved) return false;
    if (relationship.target != .designator) return false;
    return evidenceIsCurrent(snapshot, assertion);
}

/// Marks the start in the predecessor map, which otherwise holds the snapshot
/// position of the call that first reached each definition.
const start_marker: u32 = std.math.maxInt(u32);

const Reached = std.AutoHashMapUnmanaged(EntityId, u32);

/// Searches from `from` to `to`. Both must already be distinct eligible
/// definitions (`eligibleDefinition`); the caller validates them. The result's
/// slices are allocated with `gpa` and released by `Result.deinit`.
pub fn search(
    gpa: Allocator,
    snapshot: *const Snapshot,
    from: EntityId,
    to: EntityId,
    bounds: Bounds,
) Allocator.Error!Result {
    std.debug.assert(from != to);
    std.debug.assert(bounds.max_candidates > 0);

    // Both proportional to the definitions reached, never to the id space.
    var reached: Reached = .empty;
    defer reached.deinit(gpa);
    var queue: std.ArrayList(EntityId) = .empty;
    defer queue.deinit(gpa);
    try reached.put(gpa, from, start_marker);
    try queue.append(gpa, from);

    var inspected: u64 = 0;
    // The first eligible unresolved call read, by snapshot position. Selecting
    // it reads nothing the search would not read anyway.
    var example: ?u32 = null;
    var unexamined_at_boundary = false;

    var head: usize = 0;
    // Queue positions before `level_end` are at `depth`; FIFO order keeps the
    // levels contiguous.
    var level_end: usize = 1;
    var depth: u32 = 0;
    while (head < queue.items.len) {
        if (head == level_end) {
            depth += 1;
            level_end = queue.items.len;
        }
        const node = queue.items[head];
        head += 1;

        // Freshness filtering is off: the outgoing bucket holds only this
        // definition's relationships, so every one comes back to be charged,
        // and eligibility is decided here after the charge.
        var candidates = snapshot.relationships(.{ .source = node, .freshness = null });
        if (bounds.max_hops) |max_hops| {
            if (depth >= max_hops) {
                if (candidates.remainingCandidates() != 0) unexamined_at_boundary = true;
                continue;
            }
        }
        while (candidates.remainingCandidates() != 0) {
            if (inspected >= bounds.max_candidates) {
                return .{ .outcome = .search_limit_reached, .inspected = inspected };
            }
            const before = candidates.remainingCandidates();
            const next = candidates.next();
            inspected += before - candidates.remainingCandidates();
            const assertion = next orelse break;
            const position = candidates.lastPosition().?;

            if (stepTarget(snapshot, assertion)) |target| {
                const slot = try reached.getOrPut(gpa, target);
                // The first discovery wins, which makes ties and duplicate
                // call sites deterministic for one snapshot.
                if (slot.found_existing) continue;
                slot.value_ptr.* = position;
                if (target == to) {
                    const path = try reconstruct(gpa, snapshot, &reached, to);
                    return .{ .outcome = .{ .found = path }, .inspected = inspected };
                }
                try queue.append(gpa, target);
            } else if (example == null and isExampleCall(snapshot, assertion)) {
                example = position;
            }
        }
    }

    var none: NoPath = .{ .example = null, .unexamined_at_boundary = unexamined_at_boundary };
    if (example) |position| {
        const call = snapshot.assertions[position];
        const owner = call.relationship().?.source;
        none.example = .{ .prefix = try reconstruct(gpa, snapshot, &reached, owner), .call = call };
    }
    return .{ .outcome = .{ .no_path = none }, .inspected = inspected };
}

/// The route the predecessor map records from the start to `end`.
fn reconstruct(gpa: Allocator, snapshot: *const Snapshot, reached: *const Reached, end: EntityId) Allocator.Error!Path {
    var hops: usize = 0;
    var current = end;
    while (true) {
        const position = reached.get(current).?;
        if (position == start_marker) break;
        current = snapshot.assertions[position].relationship().?.source;
        hops += 1;
    }

    const definitions = try gpa.alloc(model.Entity, hops + 1);
    errdefer gpa.free(definitions);
    const steps = try gpa.alloc(model.Assertion, hops);

    // Filled from the end, so the route comes out in call order without a
    // separate reversal.
    current = end;
    var index = hops;
    while (index > 0) {
        index -= 1;
        const step = snapshot.assertions[reached.get(current).?];
        steps[index] = step;
        definitions[index + 1] = snapshot.entityById(current).?;
        current = step.relationship().?.source;
    }
    definitions[0] = snapshot.entityById(current).?;
    return .{ .definitions = definitions, .steps = steps };
}

// -- tests ------------------------------------------------------------------

const testing = std.testing;
const work = semidx.core.graph.work;

const test_producer: model.Producer = .{ .name = "frontend.call-path-test", .version = "plan-032" };
const fact: model.Resolution = .{ .fact = .{ .method = "synthetic call" } };

/// A synthetic graph: units, definitions, and claims with distinct ranges.
const Fixture = struct {
    graph: semidx.Graph,
    unit: model.SourceUnitId,
    next_byte: u32 = 0,

    fn init() !Fixture {
        var graph = try semidx.Graph.init(testing.allocator, "root");
        errdefer graph.deinit();
        const unit = try graph.addSourceUnit("a.zig", .zig, "synthetic");
        try graph.markAnalyzed(unit);
        return .{ .graph = graph, .unit = unit };
    }

    fn deinit(self: *Fixture) void {
        self.graph.deinit();
    }

    fn evidence(self: *Fixture, unit: model.SourceUnitId, text: []const u8) model.SourceEvidence {
        const start = self.next_byte;
        self.next_byte += 10;
        return .{ .unit = unit, .text = text, .range = .{
            .start_byte = start,
            .end_byte = start + 5,
            .start_row = start / 10,
            .start_column = 0,
            .end_row = start / 10,
            .end_column = 5,
        } };
    }

    fn addUnit(self: *Fixture, path: []const u8, analyzed: bool) !model.SourceUnitId {
        const unit = try self.graph.addSourceUnit(path, .zig, path);
        if (analyzed) try self.graph.markAnalyzed(unit);
        return unit;
    }

    fn definition(self: *Fixture, name: []const u8) !EntityId {
        return self.definitionIn(self.unit, name);
    }

    fn definitionIn(self: *Fixture, unit: model.SourceUnitId, name: []const u8) !EntityId {
        const observed = self.evidence(unit, name);
        const id = try self.graph.addEntity(.{
            .kind = .definition,
            .identity = .{
                .scope = .{ .unit = unit },
                .language = .zig,
                .role = "function",
                .name = name,
                .signature = null,
                .container_path = &.{},
            },
            .evidence = observed,
            .extension = model.ExtensionPayload.empty,
        });
        _ = try self.graph.addAssertion(.{ .entity_exists = id }, test_producer, observed, fact);
        return id;
    }

    fn claim(
        self: *Fixture,
        unit: model.SourceUnitId,
        kind: model.RelationshipKind,
        source: EntityId,
        target: model.Target,
        resolution: model.Resolution,
    ) !model.AssertionId {
        return self.graph.addRelationship(
            .{ .kind = kind, .source = source, .target = target },
            test_producer,
            self.evidence(unit, "call()"),
            resolution,
        );
    }

    fn call(self: *Fixture, source: EntityId, target: EntityId) !model.AssertionId {
        return self.claim(self.unit, .calls, source, .{ .entity = target }, fact);
    }

    fn unresolvedCall(self: *Fixture, source: EntityId, name: []const u8) !model.AssertionId {
        return self.claim(self.unit, .calls, source, .{ .designator = .{ .name = name } }, .{
            .unresolved = .{ .missing = .target_entity, .explanation = "synthetic unresolved call" },
        });
    }

    fn reference(self: *Fixture, source: EntityId, target: EntityId) !model.AssertionId {
        return self.claim(self.unit, .references, source, .{ .entity = target }, fact);
    }

    fn publish(self: *Fixture) !Snapshot {
        return self.graph.publish();
    }
};

fn run(snapshot: *const Snapshot, from: EntityId, to: EntityId, bounds: Bounds) !Result {
    work.reset();
    const result = try search(testing.allocator, snapshot, from, to, bounds);
    // The work charged is the work done: every raw candidate the snapshot's
    // iterator examined, and nothing it did not.
    try testing.expectEqual(result.inspected, @as(u64, work.candidates));
    return result;
}

const unbounded: Bounds = .{ .max_candidates = 1_000_000 };

fn expectRoute(path: Path, definitions: []const EntityId, steps: []const model.AssertionId) !void {
    try testing.expectEqual(definitions.len, path.definitions.len);
    try testing.expectEqual(steps.len, path.steps.len);
    for (definitions, path.definitions) |expected, actual| try testing.expectEqual(expected, actual.id);
    for (steps, path.steps) |expected, actual| try testing.expectEqual(expected, actual.id);
    for (path.steps, 0..) |step, i| {
        const relationship = step.relationship().?;
        try testing.expectEqual(path.definitions[i].id, relationship.source);
        try testing.expectEqual(path.definitions[i + 1].id, relationship.target.entity);
    }
}

test "the route with fewest calls wins over a longer one read first" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const x = try f.definition("x");
    const y = try f.definition("y");
    const b = try f.definition("b");
    const c = try f.definition("c");
    const a_x = try f.call(a, x);
    const a_b = try f.call(a, b);
    _ = try f.call(x, y);
    _ = try f.call(y, c);
    const b_c = try f.call(b, c);

    var snapshot = try f.publish();
    defer snapshot.deinit();
    _ = a_x;

    var result = try run(&snapshot, a, c, unbounded);
    defer result.deinit(testing.allocator);
    try expectRoute(result.outcome.found, &.{ a, b, c }, &.{ a_b, b_c });
    // a's two calls, x's one call, then b's call to c.
    try testing.expectEqual(@as(u64, 4), result.inspected);
}

test "the first discovery wins among equal routes and duplicate call sites, deterministically" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const c = try f.definition("c");
    const d = try f.definition("d");
    const first_site = try f.call(a, b);
    _ = try f.call(a, b);
    _ = try f.call(a, c);
    const b_d = try f.call(b, d);
    _ = try f.call(c, d);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    for (0..2) |_| {
        var result = try run(&snapshot, a, d, unbounded);
        defer result.deinit(testing.allocator);
        try expectRoute(result.outcome.found, &.{ a, b, d }, &.{ first_site, b_d });
        try testing.expectEqual(@as(u64, 4), result.inspected);
    }
}

test "a cycle is expanded once and the reverse direction has no path" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const c = try f.definition("c");
    const unreachable_d = try f.definition("d");
    const a_b = try f.call(a, b);
    _ = try f.call(b, a);
    const b_c = try f.call(b, c);
    _ = try f.call(c, b);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var forward = try run(&snapshot, a, c, unbounded);
    defer forward.deinit(testing.allocator);
    try expectRoute(forward.outcome.found, &.{ a, b, c }, &.{ a_b, b_c });

    // Every reached bucket read once: a (1), b (2), c (1).
    var nowhere = try run(&snapshot, a, unreachable_d, unbounded);
    defer nowhere.deinit(testing.allocator);
    try testing.expect(nowhere.outcome == .no_path);
    try testing.expectEqual(@as(u64, 4), nowhere.inspected);

    // Calls are directed: d calls nothing, so nothing is read.
    var reverse = try run(&snapshot, unreachable_d, a, unbounded);
    defer reverse.deinit(testing.allocator);
    try testing.expect(reverse.outcome == .no_path);
    try testing.expectEqual(@as(u64, 0), reverse.inspected);
}

test "only current fact calls between current definitions become steps" {
    var f = try Fixture.init();
    defer f.deinit();
    const target = try f.definition("target");

    // The positive control.
    const ok = try f.definition("ok");
    const ok_call = try f.call(ok, target);

    // A reference that is not a call.
    const referencing = try f.definition("referencing");
    _ = try f.reference(referencing, target);
    // An approximate call to the right entity.
    const approximate = try f.definition("approximate");
    _ = try f.claim(f.unit, .calls, approximate, .{ .entity = target }, .{
        .approximate = .{ .basis = "same name", .confidence = 0.9 },
    });
    // A partially resolved call that still names the entity.
    const partial = try f.definition("partial");
    _ = try f.claim(f.unit, .calls, partial, .{ .entity = target }, .{
        .unresolved = .{ .missing = .container_entity, .explanation = "container not established" },
    });
    // An unresolved call whose written name is the target's.
    const by_name = try f.definition("by_name");
    _ = try f.unresolvedCall(by_name, "target");

    // A call observed in a unit whose contents changed since: stale, although
    // that unit has been analyzed again and both endpoints are current.
    const edited = try f.addUnit("edited.zig", true);
    const stale_caller = try f.definition("stale_caller");
    _ = try f.claim(edited, .calls, stale_caller, .{ .entity = target }, fact);
    // A current call observed in a unit that was never analyzed.
    const pending_evidence = try f.addUnit("pending_evidence.zig", false);
    const pending_caller = try f.definition("pending_caller");
    _ = try f.claim(pending_evidence, .calls, pending_caller, .{ .entity = target }, fact);

    // Unchanged call evidence into a definition whose unit went stale.
    const stale_unit = try f.addUnit("stale_target.zig", true);
    const stale_hop = try f.definitionIn(stale_unit, "stale_hop");
    const via_stale = try f.definition("via_stale");
    _ = try f.call(via_stale, stale_hop);
    _ = try f.call(stale_hop, target);
    // Unchanged call evidence into a definition whose unit is pending.
    const pending_unit = try f.addUnit("pending_target.zig", false);
    const pending_hop = try f.definitionIn(pending_unit, "pending_hop");
    const via_pending = try f.definition("via_pending");
    _ = try f.call(via_pending, pending_hop);
    _ = try f.call(pending_hop, target);

    // A stale call whose target has since been removed.
    const removed_unit = try f.addUnit("removed.zig", true);
    const removed = try f.definitionIn(removed_unit, "removed");
    const via_removed = try f.definition("via_removed");
    _ = try f.claim(edited, .calls, via_removed, .{ .entity = removed }, fact);

    _ = try f.graph.setSourceUnitBytes(edited, "edited again");
    try f.graph.markAnalyzed(edited);
    _ = try f.graph.setSourceUnitBytes(stale_unit, "changed, not analyzed");
    _ = f.graph.beginRevision();
    f.graph.dropAssertionsForUnit(removed_unit);
    try f.graph.removeEntity(removed);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var found = try run(&snapshot, ok, target, unbounded);
    defer found.deinit(testing.allocator);
    try expectRoute(found.outcome.found, &.{ ok, target }, &.{ok_call});

    for ([_]EntityId{
        referencing,    approximate, partial,     by_name,     stale_caller,
        pending_caller, via_stale,   via_pending, via_removed,
    }) |start| {
        var result = try run(&snapshot, start, target, unbounded);
        defer result.deinit(testing.allocator);
        try testing.expect(result.outcome == .no_path);
        try testing.expectEqual(@as(u64, 1), result.inspected);
    }

    try testing.expectError(error.Stale, eligibleDefinition(&snapshot, stale_hop));
    try testing.expectError(error.UnitNotCurrent, eligibleDefinition(&snapshot, pending_hop));
    try testing.expectError(error.Absent, eligibleDefinition(&snapshot, removed));
    try testing.expectError(error.NotADefinition, eligibleDefinition(&snapshot, f.graph.repository));
}

test "a negative answer cites the first current unresolved call read, with its proven prefix" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const target = try f.definition("target");
    const unvisited = try f.definition("unvisited");
    const edited = try f.addUnit("edited.zig", true);

    // a's bucket (call to b, stale unresolved call) is read before b's.
    _ = try f.claim(edited, .calls, a, .{ .designator = .{ .name = "target" } }, .{
        .unresolved = .{ .missing = .target_entity, .explanation = "stale unresolved call" },
    });
    const a_b = try f.call(a, b);
    const first = try f.unresolvedCall(b, "target");
    _ = try f.unresolvedCall(b, "other");
    _ = try f.unresolvedCall(unvisited, "target");
    _ = try f.graph.setSourceUnitBytes(edited, "edited");
    try f.graph.markAnalyzed(edited);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    for (0..2) |_| {
        var result = try run(&snapshot, a, target, unbounded);
        defer result.deinit(testing.allocator);
        const none = result.outcome.no_path;
        const example = none.example.?;
        // The example is a call encountered from `a`, in `b`. It names the
        // requested target and still links nothing to it.
        try expectRoute(example.prefix, &.{ a, b }, &.{a_b});
        try testing.expectEqual(first, example.call.id);
        try testing.expect(example.call.relationship().?.target == .designator);
        try testing.expect(!none.unexamined_at_boundary);
        // Every bucket reached, read once and no more: a (2), b (2).
        try testing.expectEqual(@as(u64, 4), result.inspected);
    }
}

test "an unresolved call in the start itself has a one-definition prefix" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const target = try f.definition("target");
    const direct = try f.unresolvedCall(a, "x");

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var result = try run(&snapshot, a, target, unbounded);
    defer result.deinit(testing.allocator);
    const example = result.outcome.no_path.example.?;
    try expectRoute(example.prefix, &.{a}, &.{});
    try testing.expectEqual(direct, example.call.id);
}

test "a found path and a work-limit stop carry no unresolved example" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const target = try f.definition("target");
    _ = try f.unresolvedCall(a, "x");
    _ = try f.call(a, b);
    _ = try f.call(b, target);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var found = try run(&snapshot, a, target, unbounded);
    defer found.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), found.outcome.found.hops());

    var stopped = try run(&snapshot, a, target, .{ .max_candidates = 2 });
    defer stopped.deinit(testing.allocator);
    try testing.expect(stopped.outcome == .search_limit_reached);
    try testing.expectEqual(@as(u64, 2), stopped.inspected);
}

test "the hop bound includes its boundary and reports whether deeper candidates exist" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const c = try f.definition("c");
    const leaf = try f.definition("leaf");
    const only_references = try f.definition("only_references");
    const elsewhere = try f.definition("elsewhere");
    const a_b = try f.call(a, b);
    const b_c = try f.call(b, c);
    _ = try f.call(leaf, only_references);
    _ = try f.reference(only_references, c);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var at_bound = try run(&snapshot, a, c, .{ .max_hops = 2, .max_candidates = 100 });
    defer at_bound.deinit(testing.allocator);
    try expectRoute(at_bound.outcome.found, &.{ a, b, c }, &.{ a_b, b_c });

    // Past the bound: b's bucket is not read, only seen to be nonempty.
    var past = try run(&snapshot, a, c, .{ .max_hops = 1, .max_candidates = 100 });
    defer past.deinit(testing.allocator);
    try testing.expect(past.outcome.no_path.unexamined_at_boundary);
    try testing.expectEqual(@as(u64, 1), past.inspected);

    // An empty bucket at the bound: the negative is complete.
    var empty = try run(&snapshot, b, elsewhere, .{ .max_hops = 1, .max_candidates = 100 });
    defer empty.deinit(testing.allocator);
    try testing.expect(!empty.outcome.no_path.unexamined_at_boundary);

    // A bucket holding only ineligible claims still has candidates to read.
    var ineligible = try run(&snapshot, leaf, elsewhere, .{ .max_hops = 1, .max_candidates = 100 });
    defer ineligible.deinit(testing.allocator);
    try testing.expect(ineligible.outcome.no_path.unexamined_at_boundary);
    try testing.expectEqual(@as(u64, 1), ineligible.inspected);

    // Without a bound the same search reads that bucket and is complete.
    var unbound = try run(&snapshot, leaf, elsewhere, unbounded);
    defer unbound.deinit(testing.allocator);
    try testing.expect(!unbound.outcome.no_path.unexamined_at_boundary);
    try testing.expectEqual(@as(u64, 2), unbound.inspected);
}

test "the candidate budget is exact: the last allowed candidate can find the target" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const noise = try f.definition("noise");
    const target = try f.definition("target");
    for (0..3) |_| _ = try f.reference(a, noise);
    const a_target = try f.call(a, target);

    var snapshot = try f.publish();
    defer snapshot.deinit();

    var exact = try run(&snapshot, a, target, .{ .max_candidates = 4 });
    defer exact.deinit(testing.allocator);
    try expectRoute(exact.outcome.found, &.{ a, target }, &.{a_target});
    try testing.expectEqual(@as(u64, 4), exact.inspected);

    var short = try run(&snapshot, a, target, .{ .max_candidates = 3 });
    defer short.deinit(testing.allocator);
    try testing.expect(short.outcome == .search_limit_reached);
    try testing.expectEqual(@as(u64, 3), short.inspected);
}

test "an exactly drained frontier is a completed search, and one more candidate is not" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const target = try f.definition("target");
    _ = try f.call(a, b);

    var drained_snapshot = try f.publish();
    defer drained_snapshot.deinit();
    var drained = try run(&drained_snapshot, a, target, .{ .max_candidates = 1 });
    defer drained.deinit(testing.allocator);
    try testing.expect(drained.outcome == .no_path);
    try testing.expectEqual(@as(u64, 1), drained.inspected);

    const z = try f.definition("z");
    _ = try f.call(b, z);
    var more_snapshot = try f.publish();
    defer more_snapshot.deinit();
    var more = try run(&more_snapshot, a, target, .{ .max_candidates = 1 });
    defer more.deinit(testing.allocator);
    try testing.expect(more.outcome == .search_limit_reached);
    try testing.expectEqual(@as(u64, 1), more.inspected);
}

/// a -> b -> target behind `filtered` ineligible claims in a's bucket, and
/// optionally a disconnected component of `component` definitions in a
/// calling chain with references between them.
fn noisyGraph(f: *Fixture, filtered: usize, component: usize) !struct { a: EntityId, target: EntityId } {
    const a = try f.definition("a");
    const b = try f.definition("b");
    const target = try f.definition("target");
    for (0..filtered) |_| _ = try f.reference(a, b);
    _ = try f.call(a, b);
    _ = try f.call(b, target);

    var previous: ?EntityId = null;
    for (0..component) |_| {
        const node = try f.definition("island");
        if (previous) |prior| {
            _ = try f.call(prior, node);
            _ = try f.call(node, prior);
            _ = try f.reference(prior, target);
        }
        previous = node;
    }
    return .{ .a = a, .target = target };
}

test "filtered candidates are charged and a disconnected component costs nothing" {
    var small = try Fixture.init();
    defer small.deinit();
    const small_ends = try noisyGraph(&small, 50, 0);
    var small_snapshot = try small.publish();
    defer small_snapshot.deinit();

    var large = try Fixture.init();
    defer large.deinit();
    const large_ends = try noisyGraph(&large, 50, 2_000);
    var large_snapshot = try large.publish();
    defer large_snapshot.deinit();

    var without = try run(&small_snapshot, small_ends.a, small_ends.target, unbounded);
    defer without.deinit(testing.allocator);
    var with = try run(&large_snapshot, large_ends.a, large_ends.target, unbounded);
    defer with.deinit(testing.allocator);

    // 50 references and one call from a, then b's call.
    try testing.expectEqual(@as(u64, 52), without.inspected);
    try testing.expectEqual(without.inspected, with.inspected);
    try testing.expectEqual(@as(usize, 2), with.outcome.found.hops());

    // A budget that cannot cover the filtered claims stops inside them.
    var stopped = try run(&large_snapshot, large_ends.a, large_ends.target, .{ .max_candidates = 50 });
    defer stopped.deinit(testing.allocator);
    try testing.expect(stopped.outcome == .search_limit_reached);
    try testing.expectEqual(@as(u64, 50), stopped.inspected);
}

fn searchUnderFailures(gpa: Allocator, snapshot: *const Snapshot, from: EntityId, to: EntityId) !void {
    var result = try search(gpa, snapshot, from, to, unbounded);
    result.deinit(gpa);
}

test "search releases everything when any allocation fails" {
    var f = try Fixture.init();
    defer f.deinit();
    const a = try f.definition("a");
    const b = try f.definition("b");
    const c = try f.definition("c");
    const target = try f.definition("target");
    _ = try f.call(a, b);
    _ = try f.call(b, c);
    _ = try f.unresolvedCall(c, "target");
    var snapshot = try f.publish();
    defer snapshot.deinit();

    // A found path and a negative answer with an example both reconstruct.
    try testing.checkAllAllocationFailures(testing.allocator, searchUnderFailures, .{ &snapshot, a, c });
    try testing.checkAllAllocationFailures(testing.allocator, searchUnderFailures, .{ &snapshot, a, target });
}
