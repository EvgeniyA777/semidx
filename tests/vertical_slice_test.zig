//! Fixture and edit-history tests for the vertical slice.
//!
//! Every expectation below is read from a published `Snapshot`. Nothing here
//! asserts against a frontend batch, a parse tree, or the developer command's
//! output, because none of those is the semantic authority.

const std = @import("std");
const build_options = @import("build_options");

const semidx = @import("semidx");
const core = @import("semidx_core");

const model = semidx.model;
const testing = std.testing;

const java_path = "java/Greeter.java";
const clojure_path = "clojure/greeter.clj";

fn loadFixture(gpa: std.mem.Allocator, relative: []const u8) ![]u8 {
    const path = try std.fs.path.join(gpa, &.{ build_options.fixtures_dir, relative });
    defer gpa.free(path);
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, gpa, .limited(1 << 20));
}

const Fixture = struct {
    index: semidx.Index,
    java_unit: model.SourceUnitId,
    clojure_unit: model.SourceUnitId,

    fn init(gpa: std.mem.Allocator) !Fixture {
        var index = try semidx.Index.init(gpa, build_options.fixtures_dir);
        errdefer index.deinit();

        const java_source = try loadFixture(gpa, java_path);
        defer gpa.free(java_source);
        const clojure_source = try loadFixture(gpa, clojure_path);
        defer gpa.free(clojure_source);

        const java_unit = try index.addUnit(java_path, .java, java_source);
        const clojure_unit = try index.addUnit(clojure_path, .clojure, clojure_source);

        return .{ .index = index, .java_unit = java_unit, .clojure_unit = clojure_unit };
    }

    fn deinit(self: *Fixture) void {
        self.index.deinit();
        self.* = undefined;
    }

    fn edit(self: *Fixture, unit: model.SourceUnitId, relative: []const u8) !semidx.reconcile.Outcome {
        const gpa = self.index.graph.gpa;
        const source = try loadFixture(gpa, relative);
        defer gpa.free(source);
        return self.index.applyEdit(unit, source);
    }
};

// -- Stage 5: Java fixture coverage -----------------------------------------

test "the java fixture yields the expected entities and relationships" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    const greeter = snapshot.findDefinition(java_path, "Greeter").?;
    const greeting = snapshot.findDefinition(java_path, "greeting").?;
    const greet = snapshot.findDefinition(java_path, "greet").?;
    const announce = snapshot.findDefinition(java_path, "announce").?;

    try testing.expectEqualStrings("class", greeter.identity.role);
    try testing.expectEqualStrings("method", greet.identity.role);
    try testing.expectEqualStrings("Greeter", greet.identity.container_path[0]);
    try testing.expectEqualStrings("greet()", greet.identity.signature.?);
    try testing.expectEqualStrings("demo", greet.extension.get("java.package").?);
    try testing.expectEqualStrings("String", greet.extension.get("java.return_type").?);

    // Source ingestion says the repository contains the file. The frontend says
    // the file introduces the class, and the class introduces its methods.
    const java_file = snapshot.findEntity(.{ .kind = .file, .path = java_path }).?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .contains,
        .target = java_file.id,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .defines,
        .target = greeter.id,
    }));
    try testing.expectEqual(@as(usize, 3), snapshot.countRelationships(.{
        .kind = .defines,
        .source = greeter.id,
    }));

    // A resolved call, an unresolved call, a resolved type reference, and an
    // unresolved type reference.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = greet.id,
        .target = greeting.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = announce.id,
        .target = greet.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = announce.id,
        .designator = "report",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = greeter.id,
        .target = greeter.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = greet.id,
        .designator = "String",
        .resolution = .unresolved,
    }));

    // A field is a Java definition this frontend does not cover. It is
    // reported as unsupported rather than left looking absent.
    const diagnostic = snapshot.findDiagnostic(.unsupported_construct).?;
    try testing.expect(std.mem.indexOf(u8, diagnostic.message, "field_declaration") != null);
}

test "a call occurrence answers the reference query exactly once" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    const announce = snapshot.findDefinition(java_path, "announce").?;

    // `announce` calls `greet` and `report` and references nothing else. The
    // reference query returns both occurrences, once each; adding the per-kind
    // counts would double-count neither, because no separate `references`
    // assertion was recorded for the same occurrence.
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{
        .source = announce.id,
        .reference_query = true,
    }));
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{
        .source = announce.id,
        .kind = .calls,
    }));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{
        .source = announce.id,
        .kind = .references,
    }));
}

// -- Stage 6: Clojure fixture coverage --------------------------------------

test "the clojure fixture yields the expected entities and relationships" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    const namespace = snapshot.findDefinition(clojure_path, "demo.greeter").?;
    const greeting = snapshot.findDefinition(clojure_path, "greeting").?;
    const greet = snapshot.findDefinition(clojure_path, "greet").?;
    const announce = snapshot.findDefinition(clojure_path, "announce").?;

    try testing.expectEqualStrings("namespace", namespace.identity.role);
    try testing.expectEqualStrings("def", greeting.identity.role);
    try testing.expectEqualStrings("defn", greet.identity.role);
    try testing.expectEqualStrings("demo.greeter", greet.identity.container_path[0]);

    // Clojure's own vocabulary stays in the extension payload. No new
    // shared-core kind appeared for a namespace, a var, or a form.
    try testing.expectEqualStrings("clojure", greet.extension.namespace);
    try testing.expectEqualStrings("defn", greet.extension.get("clojure.form").?);
    try testing.expectEqualStrings("true", greet.extension.get("clojure.var").?);
    for ([_]model.Entity{ namespace, greeting, greet, announce }) |entity| {
        try testing.expectEqual(model.EntityKind.definition, entity.kind);
    }

    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .defines,
        .target = namespace.id,
    }));
    try testing.expectEqual(@as(usize, 3), snapshot.countRelationships(.{
        .kind = .defines,
        .source = namespace.id,
    }));

    // `greeting` sits inside `(str ...)`. This frontend cannot rule out that
    // `str` is a macro binding `greeting` locally, so the name is not claimed
    // as the unit's `def`, even though that is almost certainly what it means.
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{
        .target = greeting.id,
        .kind = .references,
    }));
    const greeting_reference = snapshot.firstRelationship(.{
        .kind = .references,
        .source = greet.id,
        .designator = "greeting",
        .resolution = .unresolved,
    }).?;
    try expectExplanation(greeting_reference, "macro that binds the name locally");
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = greet.id,
        .designator = "str",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = announce.id,
        .target = greet.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = announce.id,
        .designator = "report",
        .resolution = .unresolved,
    }));
}

test "both languages contribute to one graph without flattening each other" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    try testing.expectEqual(@as(usize, 1), snapshot.countEntities(.{ .kind = .repository }));
    try testing.expectEqual(@as(usize, 2), snapshot.countEntities(.{ .kind = .file }));
    try testing.expectEqual(@as(usize, 8), snapshot.countEntities(.{ .kind = .definition }));

    // The same shared-core question is answerable across both languages, and
    // each entity still reports which language produced it.
    var java_definitions: usize = 0;
    var clojure_definitions: usize = 0;
    for (snapshot.entities) |entity| {
        if (entity.kind != .definition) continue;
        switch (entity.identity.language.?) {
            .java => java_definitions += 1,
            .clojure => clojure_definitions += 1,
            .zig, .python, .elixir, .kotlin, .swift => {},
        }
    }
    try testing.expectEqual(@as(usize, 4), java_definitions);
    try testing.expectEqual(@as(usize, 4), clojure_definitions);

    // Unresolved targets exist in both languages and none of them is a fact.
    try testing.expect(snapshot.countUnresolvedAssertions() > 0);
    for (snapshot.assertions) |assertion| {
        const relationship = assertion.relationship() orelse continue;
        switch (relationship.target) {
            .designator => try testing.expect(!assertion.resolution.isFact()),
            .entity => {},
        }
    }
}

// -- Stage 7: incremental reconciliation ------------------------------------

test "a java body edit preserves every entity id" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(java_path, "greeting").?;
    const greet_before = before.findDefinition(java_path, "greet").?;

    const outcome = try fixture.edit(fixture.java_unit, "java/edits/01_body_edit.java");
    try testing.expect(outcome.applied);
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.removed);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greeting_before.id, after.findDefinition(java_path, "greeting").?.id);
    try testing.expectEqual(greet_before.id, after.findDefinition(java_path, "greet").?.id);

    // A body edit introduces and retires nothing.
    try testing.expect(before.revision < after.revision);
    try testing.expectEqual(before.countEntities(.{ .kind = .definition }), after.countEntities(.{ .kind = .definition }));
}

test "an added java definition leaves the others untouched" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(java_path, "greet").?;

    const outcome = try fixture.edit(fixture.java_unit, "java/edits/02_added_definition.java");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet_before.id, after.findDefinition(java_path, "greet").?.id);
    const farewell = after.findDefinition(java_path, "farewell").?;
    try testing.expectEqual(
        model.IdentityEventKind.created,
        after.identityEventFor(farewell.id, outcome.revision).?.kind,
    );
}

test "a renamed java definition is reported as identity loss with its replacement" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(java_path, "greeting").?;
    const greet_before = before.findDefinition(java_path, "greet").?;

    const outcome = try fixture.edit(fixture.java_unit, "java/edits/03_renamed_definition.java");
    try testing.expectEqual(@as(usize, 1), outcome.lost);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 3), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.removed);

    var after = try fixture.index.publish();
    defer after.deinit();

    // The unrelated methods kept their ids.
    try testing.expectEqual(greet_before.id, after.findDefinition(java_path, "greet").?.id);

    const event = after.identityEventFor(greeting_before.id, outcome.revision).?;
    try testing.expectEqual(model.IdentityEventKind.lost, event.kind);
    const salutation = after.findDefinition(java_path, "salutation").?;
    try testing.expectEqual(salutation.id, event.replacement.?);
    try testing.expect(after.entityById(greeting_before.id) == null);

    // The call inside `greet` now resolves to the replacement, still as a fact.
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = greet_before.id,
        .target = salutation.id,
        .resolution = .fact,
    }));
}

test "a java call moves from unresolved to resolved when its target appears" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const announce_before = before.findDefinition(java_path, "announce").?;
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .source = announce_before.id,
        .kind = .calls,
        .designator = "report",
        .resolution = .unresolved,
    }));

    const outcome = try fixture.edit(fixture.java_unit, "java/edits/04_reference_resolved.java");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);

    var after = try fixture.index.publish();
    defer after.deinit();
    const report = after.findDefinition(java_path, "report").?;
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .source = announce_before.id,
        .kind = .calls,
        .target = report.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{
        .source = announce_before.id,
        .kind = .calls,
        .designator = "report",
    }));
}

test "a clojure body edit preserves every entity id" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(clojure_path, "greeting").?;
    const announce_before = before.findDefinition(clojure_path, "announce").?;

    const outcome = try fixture.edit(fixture.clojure_unit, "clojure/edits/01_body_edit.clj");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greeting_before.id, after.findDefinition(clojure_path, "greeting").?.id);
    try testing.expectEqual(announce_before.id, after.findDefinition(clojure_path, "announce").?.id);
}

test "an added clojure definition leaves the others untouched" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(clojure_path, "greet").?;

    const outcome = try fixture.edit(fixture.clojure_unit, "clojure/edits/02_added_definition.clj");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet_before.id, after.findDefinition(clojure_path, "greet").?.id);
    try testing.expect(after.findDefinition(clojure_path, "farewell") != null);
}

test "a renamed clojure definition is reported as identity loss with its replacement" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(clojure_path, "greeting").?;
    const greet_before = before.findDefinition(clojure_path, "greet").?;

    const outcome = try fixture.edit(fixture.clojure_unit, "clojure/edits/03_renamed_definition.clj");
    try testing.expectEqual(@as(usize, 1), outcome.lost);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 3), outcome.preserved);

    var after = try fixture.index.publish();
    defer after.deinit();
    const event = after.identityEventFor(greeting_before.id, outcome.revision).?;
    try testing.expectEqual(model.IdentityEventKind.lost, event.kind);

    const salutation = after.findDefinition(clojure_path, "salutation").?;
    try testing.expectEqual(salutation.id, event.replacement.?);
    // The reference inside `(str ...)` stays a designator for the new name;
    // nothing is silently retargeted to either entity.
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .references,
        .source = greet_before.id,
        .designator = "salutation",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .target = salutation.id, .kind = .references }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .target = greeting_before.id, .kind = .references }));
}

test "a clojure call moves from unresolved to resolved when its target appears" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const announce_before = before.findDefinition(clojure_path, "announce").?;

    const outcome = try fixture.edit(fixture.clojure_unit, "clojure/edits/04_reference_resolved.clj");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);

    var after = try fixture.index.publish();
    defer after.deinit();
    const report = after.findDefinition(clojure_path, "report").?;
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = announce_before.id,
        .target = report.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{
        .kind = .calls,
        .source = announce_before.id,
        .designator = "report",
    }));
}

test "editing one language's unit does not disturb the other's semantic region" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const clojure_greet_before = before.findDefinition(clojure_path, "greet").?;
    const clojure_relationships = before.countRelationships(.{ .source = clojure_greet_before.id });

    _ = try fixture.edit(fixture.java_unit, "java/edits/03_renamed_definition.java");

    var after = try fixture.index.publish();
    defer after.deinit();
    const clojure_greet_after = after.findDefinition(clojure_path, "greet").?;
    try testing.expectEqual(clojure_greet_before.id, clojure_greet_after.id);
    try testing.expectEqual(
        clojure_greet_before.evidence.?.range.start_byte,
        clojure_greet_after.evidence.?.range.start_byte,
    );
    try testing.expectEqual(
        clojure_relationships,
        after.countRelationships(.{ .source = clojure_greet_before.id }),
    );
    try testing.expectEqual(@as(usize, 2), after.countEntities(.{ .kind = .file }));
}

test "editing a java fixture into unparsable source stops its facts being current" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(java_path, "greet").?;
    const java_unit = before.unitByPath(java_path).?;
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.current, java_unit.analysis());

    const outcome = try fixture.edit(fixture.java_unit, "java/edits/05_unparsable.java");
    try testing.expect(!outcome.applied);

    var after = try fixture.index.publish();
    defer after.deinit();

    // The unit reports what happened, and its earlier facts no longer answer
    // questions about what is in the file now.
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.stale,
        after.unitAnalysis(fixture.java_unit).?,
    );
    try testing.expectEqual(@as(usize, 1), after.countDiagnostics(.analysis_failed));
    try testing.expect(after.findDefinition(java_path, "greet") == null);
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .source = greet_before.id }));

    // The Clojure unit is untouched: one file failing to parse is not a reason
    // to stop answering about another.
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        after.unitAnalysis(fixture.clojure_unit).?,
    );
    try testing.expectEqual(@as(usize, 4), after.countEntities(.{
        .kind = .definition,
        .language = .clojure,
    }));
    try testing.expectEqual(@as(usize, 0), after.countEntities(.{
        .kind = .definition,
        .language = .java,
    }));

    // Nothing was deleted, so repairing the source restores the same entities.
    const repaired = try fixture.edit(fixture.java_unit, "java/edits/01_body_edit.java");
    try testing.expect(repaired.applied);
    try testing.expectEqual(@as(usize, 4), repaired.preserved);
    try testing.expectEqual(@as(usize, 0), repaired.created);
    try testing.expectEqual(@as(usize, 0), repaired.lost);

    var repaired_snapshot = try fixture.index.publish();
    defer repaired_snapshot.deinit();
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        repaired_snapshot.unitAnalysis(fixture.java_unit).?,
    );
    try testing.expectEqual(
        greet_before.id,
        repaired_snapshot.findDefinition(java_path, "greet").?.id,
    );
    try testing.expectEqual(@as(usize, 0), repaired_snapshot.countDiagnostics(.analysis_failed));
}

test "editing a clojure fixture into unparsable source stops its facts being current" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(clojure_path, "greet").?;

    const outcome = try fixture.edit(fixture.clojure_unit, "clojure/edits/05_unparsable.clj");
    try testing.expect(!outcome.applied);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.stale,
        after.unitAnalysis(fixture.clojure_unit).?,
    );
    try testing.expect(after.findDefinition(clojure_path, "greet") == null);

    // Still recorded, still attributed, just not current.
    try testing.expectEqual(greet_before.id, after.findEntity(.{
        .kind = .definition,
        .path = clojure_path,
        .name = "greet",
        .freshness = .stale,
    }).?.id);
}

test "the source container's extent tracks the file it stands for" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const file_before = before.findEntity(.{ .kind = .file, .path = java_path }).?;

    _ = try fixture.edit(fixture.java_unit, "java/edits/02_added_definition.java");

    var after = try fixture.index.publish();
    defer after.deinit();
    const file_after = after.findEntity(.{ .kind = .file, .path = java_path }).?;

    try testing.expectEqual(file_before.id, file_after.id);
    try testing.expect(
        file_after.evidence.?.range.end_byte > file_before.evidence.?.range.end_byte,
    );
    try testing.expectEqual(
        file_after.evidence.?.range.end_byte,
        after.firstRelationship(.{ .kind = .contains, .target = file_after.id }).?
            .evidence.?.range.end_byte,
    );
}

test "a scan of the fixture root discovers its units without a manual list" {
    const gpa = testing.allocator;

    var root = try std.Io.Dir.cwd().openDir(testing.io, build_options.fixtures_dir, .{
        .iterate = true,
        .follow_symlinks = false,
    });
    defer root.close(testing.io);

    var found = try semidx.source.discovery.scanDir(
        gpa,
        testing.io,
        root,
        build_options.fixtures_dir,
        .{},
    );
    defer found.deinit();

    // Both fixture languages are present, every discovered unit is one a
    // frontend covers, and the base fixtures are among them.
    try testing.expect(found.units.len >= 4);
    try testing.expect(found.unitByPath(java_path) != null);
    try testing.expect(found.unitByPath(clojure_path) != null);

    var java_units: usize = 0;
    var clojure_units: usize = 0;
    for (found.units) |unit| {
        try testing.expectEqual(unit.language, semidx.languageForPath(unit.path).?);
        switch (unit.language) {
            .java => java_units += 1,
            .clojure => clojure_units += 1,
            .zig, .python, .elixir, .kotlin, .swift => {},
        }
    }
    try testing.expect(java_units > 0);
    try testing.expect(clojure_units > 0);

    var index = try semidx.Index.init(gpa, build_options.fixtures_dir);
    defer index.deinit();
    _ = try index.applyScan(found);

    var snapshot = try index.publish();
    defer snapshot.deinit();

    try testing.expectEqual(found.units.len, snapshot.countEntities(.{ .kind = .file }));
    try testing.expect(snapshot.findDefinition(java_path, "greet") != null);
    try testing.expect(snapshot.findDefinition(clojure_path, "greet") != null);

    // The deliberately unparsable fixtures were discovered and registered, and
    // report that nothing analyzed them rather than looking like empty files.
    const unparsable = snapshot.unitByPath("java/edits/05_unparsable.java").?;
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.pending, unparsable.analysis());
    try testing.expect(snapshot.countDiagnostics(.analysis_failed) > 0);
}

test "renaming a java fixture keeps every identity inside it" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeter = before.findDefinition(java_path, "Greeter").?;
    const greet = before.findDefinition(java_path, "greet").?;
    const announce = before.findDefinition(java_path, "announce").?;
    const file = before.unit(fixture.java_unit).?.entity;
    const calls_before = before.countRelationships(.{ .source = announce.id });

    try fixture.index.renameUnit(fixture.java_unit, "java/Renamed.java");

    var after = try fixture.index.publish();
    defer after.deinit();

    // Everything the file introduced kept its id, and so did the file.
    try testing.expectEqual(greeter.id, after.findDefinition("java/Renamed.java", "Greeter").?.id);
    try testing.expectEqual(greet.id, after.findDefinition("java/Renamed.java", "greet").?.id);
    try testing.expectEqual(file, after.unit(fixture.java_unit).?.entity);
    try testing.expectEqual(calls_before, after.countRelationships(.{ .source = announce.id }));

    // A rename is not an edit. Nothing went stale, and no identity broke: the
    // only event is the container's own preserved correspondence.
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        after.unitAnalysis(fixture.java_unit).?,
    );
    const events = try after.identityEventsAt(after.revision, testing.allocator);
    defer testing.allocator.free(events);
    try testing.expectEqual(@as(usize, 1), events.len);
    try testing.expectEqual(model.IdentityEventKind.preserved, events[0].kind);
    try testing.expectEqual(file, events[0].entity);

    // The Clojure unit did not move.
    try testing.expect(after.findDefinition(clojure_path, "greet") != null);

    // And an edit after the rename still reconciles against the same entities.
    const outcome = try fixture.edit(fixture.java_unit, "java/edits/01_body_edit.java");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var edited = try fixture.index.publish();
    defer edited.deinit();
    try testing.expectEqual(greet.id, edited.findDefinition("java/Renamed.java", "greet").?.id);
}

// -- Stage 3: scan reconciliation -------------------------------------------

/// A source tree on disk that can be rescanned, so that what the indexer is
/// told about a change is only ever what a scan can see.
const Tree = struct {
    tmp: std.testing.TmpDir,
    index: semidx.Index,

    fn init(gpa: std.mem.Allocator) !Tree {
        return .{
            .tmp = testing.tmpDir(.{ .iterate = true }),
            .index = try semidx.Index.init(gpa, "tree"),
        };
    }

    fn initWithOptions(gpa: std.mem.Allocator, options: semidx.Index.Options) !Tree {
        return .{
            .tmp = testing.tmpDir(.{ .iterate = true }),
            .index = try semidx.Index.initWithOptions(gpa, "tree", options),
        };
    }

    fn deinit(self: *Tree) void {
        self.index.deinit();
        self.tmp.cleanup();
    }

    fn write(self: *Tree, path: []const u8, bytes: []const u8) !void {
        if (std.fs.path.dirname(path)) |parent| {
            try self.tmp.dir.createDirPath(testing.io, parent);
        }
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = bytes });
    }

    fn remove(self: *Tree, path: []const u8) !void {
        try self.tmp.dir.deleteFile(testing.io, path);
    }

    fn move(self: *Tree, from: []const u8, to: []const u8) !void {
        if (std.fs.path.dirname(to)) |parent| {
            try self.tmp.dir.createDirPath(testing.io, parent);
        }
        try self.tmp.dir.rename(from, self.tmp.dir, to, testing.io);
    }

    fn rescan(self: *Tree) !semidx.Index.ScanOutcome {
        var found = try semidx.source.discovery.scanDir(
            self.index.graph.gpa,
            testing.io,
            self.tmp.dir,
            "tree",
            .{},
        );
        defer found.deinit();
        return self.index.applyScan(found);
    }

    fn invocations(self: *const Tree) usize {
        return self.index.analyzer.invocations;
    }
};

const greeter_java =
    \\class Greeter {
    \\    String greet() {
    \\        return greeting();
    \\    }
    \\
    \\    String greeting() {
    \\        return "hello";
    \\    }
    \\}
    \\
;

test "rescanning an unchanged tree asks no frontend anything" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Greeter.java", greeter_java);
    try tree.write("demo/greeter.clj", "(ns demo.greeter)\n(defn greet [] \"hi\")\n");

    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), first.added);
    try testing.expectEqual(@as(usize, 2), first.analyzed);
    const after_first = tree.invocations();
    try testing.expectEqual(@as(usize, 2), after_first);

    var before = try tree.index.publish();
    defer before.deinit();
    const greet = before.findDefinition("Greeter.java", "greet").?;
    const revision_before = before.revision;

    const second = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), second.unchanged);
    try testing.expectEqual(@as(usize, 0), second.analyzed);
    try testing.expectEqual(@as(usize, 0), second.changed);

    // Measured, not assumed: no frontend was asked to read anything.
    try testing.expectEqual(after_first, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet.id, after.findDefinition("Greeter.java", "greet").?.id);

    // No revision opened and no identity event was recorded, because nothing
    // about the graph changed.
    try testing.expectEqual(revision_before, after.revision);
    try testing.expectEqual(before.identity_events.len, after.identity_events.len);
}

test "editing one file in a tree reanalyzes exactly that file" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Greeter.java", greeter_java);
    for (0..12) |index| {
        const path = try std.fmt.allocPrint(testing.allocator, "bulk/Filler{d}.java", .{index});
        defer testing.allocator.free(path);
        const body = try std.fmt.allocPrint(
            testing.allocator,
            "class Filler{d} {{ void run() {{}} }}\n",
            .{index},
        );
        defer testing.allocator.free(body);
        try tree.write(path, body);
    }

    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 13), first.added);
    const baseline = tree.invocations();
    try testing.expectEqual(@as(usize, 13), baseline);

    var before = try tree.index.publish();
    defer before.deinit();
    const filler = before.findDefinition("bulk/Filler7.java", "run").?;

    try tree.write("Greeter.java", greeter_java ++ "// edited\n");
    const second = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), second.changed);
    try testing.expectEqual(@as(usize, 12), second.unchanged);
    try testing.expectEqual(@as(usize, 1), second.analyzed);

    // One frontend invocation for thirteen units. This is the whole point of
    // the stage: the work tracks the change, not the repository.
    try testing.expectEqual(baseline + 1, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(filler.id, after.findDefinition("bulk/Filler7.java", "run").?.id);
    try testing.expectEqual(
        filler.evidence.?.range.start_byte,
        after.findDefinition("bulk/Filler7.java", "run").?.evidence.?.range.start_byte,
    );
}

test "adding a file leaves every existing unit alone" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Greeter.java", greeter_java);
    _ = try tree.rescan();
    const baseline = tree.invocations();

    var before = try tree.index.publish();
    defer before.deinit();
    const greet = before.findDefinition("Greeter.java", "greet").?;

    try tree.write("Other.java", "class Other { void run() {} }\n");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), outcome.added);
    try testing.expectEqual(@as(usize, 1), outcome.unchanged);
    try testing.expectEqual(baseline + 1, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet.id, after.findDefinition("Greeter.java", "greet").?.id);
    try testing.expect(after.findDefinition("Other.java", "run") != null);
}

test "moving a file preserves the unit and everything inside it" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("old/Greeter.java", greeter_java);
    try tree.write("Keep.java", "class Keep { void run() {} }\n");
    _ = try tree.rescan();
    const baseline = tree.invocations();

    var before = try tree.index.publish();
    defer before.deinit();
    const unit = before.unitByPath("old/Greeter.java").?;
    const greet = before.findDefinition("old/Greeter.java", "greet").?;
    const greeting = before.findDefinition("old/Greeter.java", "greeting").?;
    const calls = before.countRelationships(.{ .source = greet.id });

    try tree.move("old/Greeter.java", "new/Greeter.java");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), outcome.renamed);
    try testing.expectEqual(@as(usize, 1), outcome.unchanged);
    try testing.expectEqual(@as(usize, 0), outcome.removed);
    try testing.expectEqual(@as(usize, 0), outcome.added);

    // The file landed in another directory, so it is re-read: where a unit
    // sits decides which other units it may resolve names to. Exactly one unit
    // is re-read — the one that moved, and not the one that did not.
    try testing.expectEqual(@as(usize, 1), outcome.analyzed);
    try testing.expectEqual(baseline + 1, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(unit.id, after.unitByPath("new/Greeter.java").?.id);
    try testing.expectEqual(unit.entity, after.unitByPath("new/Greeter.java").?.entity);
    try testing.expectEqual(greet.id, after.findDefinition("new/Greeter.java", "greet").?.id);
    try testing.expectEqual(greeting.id, after.findDefinition("new/Greeter.java", "greeting").?.id);
    try testing.expectEqual(calls, after.countRelationships(.{ .source = greet.id }));
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        after.unitAnalysis(unit.id).?,
    );

    // The move is recorded as an established correspondence, and it is a fact:
    // identical bytes is exact resolution of "the same unit", not a guess.
    const event = after.lastIdentityEvent(unit.entity).?;
    try testing.expectEqual(model.IdentityEventKind.preserved, event.kind);
}

test "moving a file while editing it is a break, and the break is visible" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("old/Greeter.java", greeter_java);
    _ = try tree.rescan();

    var before = try tree.index.publish();
    defer before.deinit();
    const unit = before.unitByPath("old/Greeter.java").?;
    const greet = before.findDefinition("old/Greeter.java", "greet").?;

    try tree.remove("old/Greeter.java");
    try tree.write("new/Greeter.java", greeter_java ++ "// moved and edited\n");
    const outcome = try tree.rescan();

    // Nothing establishes that the new unit is the old one, so the graph does
    // not claim it. The old unit leaves and a new one arrives.
    try testing.expectEqual(@as(usize, 1), outcome.removed);
    try testing.expectEqual(@as(usize, 1), outcome.added);
    try testing.expectEqual(@as(usize, 0), outcome.renamed);
    try testing.expectEqual(@as(usize, 0), outcome.ambiguous_renames);

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expect(after.unitByPath("old/Greeter.java") == null);
    try testing.expect(after.entityById(greet.id) == null);
    try testing.expect(after.entityById(unit.entity) == null);

    // The departure is recorded, not merely absent.
    try testing.expectEqual(
        model.IdentityEventKind.removed,
        after.lastIdentityEvent(greet.id).?.kind,
    );

    const arrived = after.findDefinition("new/Greeter.java", "greet").?;
    try testing.expect(arrived.id != greet.id);
}

test "deleting a file removes what it introduced and leaves the rest" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Greeter.java", greeter_java);
    try tree.write("Keep.java", "class Keep { void run() {} }\n");
    _ = try tree.rescan();
    const baseline = tree.invocations();

    var before = try tree.index.publish();
    defer before.deinit();
    const greet = before.findDefinition("Greeter.java", "greet").?;
    const keep = before.findDefinition("Keep.java", "run").?;

    try tree.remove("Greeter.java");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), outcome.removed);
    try testing.expectEqual(@as(usize, 1), outcome.unchanged);

    // A deletion is not a reason to re-read anything that survived.
    try testing.expectEqual(@as(usize, 0), outcome.analyzed);
    try testing.expectEqual(baseline, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expect(after.entityById(greet.id) == null);
    try testing.expectEqual(
        model.IdentityEventKind.removed,
        after.lastIdentityEvent(greet.id).?.kind,
    );
    try testing.expectEqual(keep.id, after.findDefinition("Keep.java", "run").?.id);
    try testing.expectEqual(@as(usize, 1), after.countEntities(.{ .kind = .file }));
}

test "an unresolvable move is reported rather than guessed" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("old/Twin.java", "class Twin { void run() {} }\n");
    _ = try tree.rescan();

    try tree.remove("old/Twin.java");
    try tree.write("one/Twin.java", "class Twin { void run() {} }\n");
    try tree.write("two/Twin.java", "class Twin { void run() {} }\n");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 0), outcome.renamed);
    try testing.expectEqual(@as(usize, 1), outcome.removed);
    try testing.expectEqual(@as(usize, 2), outcome.added);
    try testing.expectEqual(@as(usize, 1), outcome.ambiguous_renames);

    var after = try tree.index.publish();
    defer after.deinit();
    const diagnostic = after.findDiagnostic(.unsupported_construct).?;
    try testing.expect(std.mem.indexOf(u8, diagnostic.message, "no move could be established") != null);
}

test "a file edited into unparsable source stays stale across a rescan" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Greeter.java", greeter_java);
    try tree.write("Keep.java", "class Keep { void run() {} }\n");
    _ = try tree.rescan();

    var before = try tree.index.publish();
    defer before.deinit();
    const unit = before.unitByPath("Greeter.java").?;
    const greet = before.findDefinition("Greeter.java", "greet").?;

    try tree.write("Greeter.java", "class Greeter { String greet( \n");
    _ = try tree.rescan();

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.stale,
        after.unitAnalysis(unit.id).?,
    );
    try testing.expect(after.findDefinition("Greeter.java", "greet") == null);
    try testing.expect(after.entityById(greet.id) != null);
    try testing.expect(after.findDefinition("Keep.java", "run") != null);

    // Repairing it brings the same entities back.
    try tree.write("Greeter.java", greeter_java);
    _ = try tree.rescan();

    var repaired = try tree.index.publish();
    defer repaired.deinit();
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        repaired.unitAnalysis(unit.id).?,
    );
    try testing.expectEqual(greet.id, repaired.findDefinition("Greeter.java", "greet").?.id);
}

// -- Stage 4: the affected-region proof at scale ----------------------------

/// Fills a tree with `count` units per language that differ only by a number.
///
/// Generated rather than committed: a few dozen files that differ by an index
/// would add noise to the repository without adding evidence, and the property
/// under test is about size, which a generator states more clearly than a
/// directory listing does.
fn fill(tree: *Tree, count: usize) !void {
    const gpa = testing.allocator;
    for (0..count) |index| {
        const java_file = try std.fmt.allocPrint(gpa, "java/Filler{d}.java", .{index});
        defer gpa.free(java_file);
        const java_body = try std.fmt.allocPrint(
            gpa,
            "class Filler{d} {{\n    String run() {{\n        return helper();\n    }}\n\n" ++
                "    String helper() {{\n        return \"{d}\";\n    }}\n}}\n",
            .{ index, index },
        );
        defer gpa.free(java_body);
        try tree.write(java_file, java_body);

        const clj_file = try std.fmt.allocPrint(gpa, "clojure/filler{d}.clj", .{index});
        defer gpa.free(clj_file);
        const clj_body = try std.fmt.allocPrint(
            gpa,
            "(ns demo.filler{d})\n\n(def value \"{d}\")\n\n(defn run []\n  (str value))\n",
            .{ index, index },
        );
        defer gpa.free(clj_body);
        try tree.write(clj_file, clj_body);
    }
}

/// The unit every scale test edits. Identical in every tree, so the work of
/// changing it is comparable across tree sizes.
const subject_before = "class Subject {\n    String run() {\n        return \"before\";\n    }\n}\n";
const subject_after = "class Subject {\n    String run() {\n        return \"after\";\n    }\n}\n";

const ScaleRun = struct {
    /// Records the graph examined while applying the scan that first built the
    /// tree.
    build_work: usize,
    /// Records examined while applying a one-unit edit to it.
    edit_work: usize,
    /// Frontend invocations caused by that edit.
    edit_invocations: usize,
    units: usize,
    entities: usize,
    assertions: usize,
};

fn scaleRun(count: usize) !ScaleRun {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try fill(&tree, count);
    try tree.write("Subject.java", subject_before);

    const built = try tree.rescan();
    const build_work = tree.index.graph.unit_work;
    const invocations_before = tree.invocations();

    var snapshot = try tree.index.publish();
    defer snapshot.deinit();

    try tree.write("Subject.java", subject_after);
    const edited = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), edited.changed);
    try testing.expectEqual(built.added - 1, edited.unchanged);

    return .{
        .build_work = build_work,
        .edit_work = tree.index.graph.unit_work - build_work,
        .edit_invocations = tree.invocations() - invocations_before,
        .units = snapshot.units.len,
        .entities = snapshot.entities.len,
        .assertions = snapshot.assertions.len,
    };
}

test "changing one unit costs the same whatever else the repository holds" {
    const small = try scaleRun(12);
    const large = try scaleRun(36);

    try testing.expectEqual(@as(usize, 25), small.units);
    try testing.expectEqual(@as(usize, 73), large.units);

    // One frontend invocation each, regardless of tree size.
    try testing.expectEqual(@as(usize, 1), small.edit_invocations);
    try testing.expectEqual(@as(usize, 1), large.edit_invocations);

    // And exactly the same number of stored records examined. This is the
    // guard: if any per-unit operation goes back to sweeping the graph — an
    // assertion list filtered end to end, a path resolved by scanning units,
    // a unit's definitions found by walking every entity — this number grows
    // with the tree and the test fails.
    try testing.expectEqual(small.edit_work, large.edit_work);
}

test "building a tree costs work proportional to the tree, not to its square" {
    const small = try scaleRun(12);
    const large = try scaleRun(36);

    // Three times the units for about three times the work. A per-unit
    // operation that sweeps the graph would make this nine times.
    try testing.expect(large.build_work < small.build_work * 4);
    try testing.expect(large.build_work > small.build_work * 2);

    // Stated the other way: the work of building a tree is bounded per unit.
    try testing.expect(small.build_work < small.units * 64);
    try testing.expect(large.build_work < large.units * 64);
}

test "adding units to a large tree reanalyzes only what was added" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try fill(&tree, 24);
    _ = try tree.rescan();

    const invocations_before = tree.invocations();
    const work_before = tree.index.graph.unit_work;

    var before = try tree.index.publish();
    defer before.deinit();
    const untouched = before.findDefinition("java/Filler7.java", "run").?;

    try tree.write("java/Added.java", "class Added { void run() {} }\n");
    try tree.write("clojure/added.clj", "(ns demo.added)\n(defn run [] \"x\")\n");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 2), outcome.added);
    try testing.expectEqual(@as(usize, 48), outcome.unchanged);
    try testing.expectEqual(@as(usize, 2), tree.invocations() - invocations_before);

    // Two units' worth of work for a repository of fifty.
    try testing.expect(tree.index.graph.unit_work - work_before < 64);

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(untouched.id, after.findDefinition("java/Filler7.java", "run").?.id);
    // Two source containers, a Java class and its method, a Clojure namespace
    // and its function.
    try testing.expectEqual(before.entities.len + 6, after.entities.len);
}

test "the repository-scale fixtures resolve only what a language's scoping establishes" {
    const gpa = testing.allocator;
    const root = try std.fs.path.join(gpa, &.{ build_options.fixtures_dir, "..", "repository-scale" });
    defer gpa.free(root);

    var dir = try std.Io.Dir.cwd().openDir(testing.io, root, .{
        .iterate = true,
        .follow_symlinks = false,
    });
    defer dir.close(testing.io);

    var found = try semidx.source.discovery.scanDir(gpa, testing.io, dir, root, .{});
    defer found.deinit();

    var index = try semidx.Index.init(gpa, root);
    defer index.deinit();
    const outcome = try index.applyScan(found);
    try testing.expectEqual(@as(usize, 6), outcome.added);
    // Units are analyzed in path order, so `Greeter` and `Helper` were read
    // before `Unrelated` finished changing what package `demo` declares, and
    // both are read once more. `Unrelated` and the Clojure units are not.
    try testing.expectEqual(@as(usize, 2), outcome.invalidated);
    try testing.expectEqual(@as(usize, 8), outcome.analyzed);

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // Each unit's own definitions resolve.
    const greeter = snapshot.findDefinition("java/demo/Greeter.java", "greet").?;
    const salutation = snapshot.findDefinition("java/demo/Greeter.java", "salutation").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = greeter.id,
        .target = salutation.id,
        .resolution = .fact,
    }));

    // `Helper` is declared by exactly one other unit of package `demo`, so Java
    // scoping establishes what the name means: a fact about that class, with the
    // dependency that keeps it current.
    const class = snapshot.findDefinition("java/demo/Greeter.java", "Greeter").?;
    const helper = snapshot.findDefinition("java/demo/Helper.java", "Helper").?;
    const reference = snapshot.firstRelationship(.{
        .kind = .references,
        .source = class.id,
        .target = helper.id,
    }).?;
    try testing.expectEqual(model.ResolutionCategory.fact, reference.resolution.category());
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .designator = "Helper" }));
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());

    // Clojure namespace resolution was not decided, so a name that leaves its
    // unit there is still a designator, not matched across the tree.
    const clojure_greet = snapshot.findDefinition("clojure/demo/greeter.clj", "greet").?;
    const decorate = snapshot.firstRelationship(.{
        .kind = .calls,
        .source = clojure_greet.id,
        .designator = "decorate",
    }).?;
    try testing.expectEqual(model.ResolutionCategory.unresolved, decorate.resolution.category());
    try testing.expect(snapshot.findDefinition("clojure/demo/helper.clj", "decorate") != null);
}

// -- Plan 005: Java same-class invocation facts ------------------------------

fn callFrom(snapshot: *const semidx.Snapshot, source: model.EntityId, line: u32) !model.Assertion {
    var calls = snapshot.relationships(.{ .kind = .calls, .source = source });
    while (calls.next()) |call| {
        if (call.evidence.?.range.start_row + 1 == line) return call;
    }
    std.debug.print("no call from entity {d} on line {d}\n", .{ @backingInt(source), line });
    return error.TestExpectedCall;
}

test "a java invocation is a fact only when the class leaves one method to select" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Calls.java", .java,
        \\package demo;
        \\
        \\class Plain {
        \\    void only() {}
        \\    void twice() {}
        \\    void twice(String name) {}
        \\    void run() {
        \\        only();
        \\        twice("x");
        \\        new Runnable() { public void run() { only(); } };
        \\        class Local { void go() { only(); } }
        \\        Runnable lambda = () -> only();
        \\    }
        \\}
        \\
        \\class Child extends Plain {
        \\    void own() {}
        \\    void run() { own(); }
        \\}
        \\
        \\class Worker implements Runnable {
        \\    void own() {}
        \\    public void run() { own(); }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const only = snapshot.findDefinition("demo/Calls.java", "only").?;

    var plain_run: ?model.Entity = null;
    var runs = snapshot.entitiesMatching(.{ .kind = .definition, .name = "run" });
    while (runs.next()) |candidate| {
        if (std.mem.eql(u8, candidate.identity.container_path[0], "Plain")) plain_run = candidate;
    }
    const run = plain_run.?;

    // The one method of that name, from the class's own scope and from a
    // lambda, which keeps that scope.
    for ([_]u32{ 8, 12 }) |line| {
        const call = try callFrom(&snapshot, run.id, line);
        try testing.expectEqual(model.ResolutionCategory.fact, call.resolution.category());
        try testing.expectEqual(only.id, call.claim.relationship.target.entity);
    }

    // An overload is not selected by name.
    const overloaded = try callFrom(&snapshot, run.id, 9);
    try testing.expectEqualStrings("twice", overloaded.claim.relationship.target.designator.name);
    try expectExplanation(overloaded, "overloads are not resolved");

    // Inside an anonymous or local class the name may mean that class's method.
    for ([_]u32{ 10, 11 }) |line| {
        try expectExplanation(try callFrom(&snapshot, run.id, line), "class body declared in the method");
    }

    // A superclass or an interface may contribute a method of the same name —
    // unless the chain above the class is closed in indexed source and nothing
    // it reaches declares that name.
    //
    // `Child extends Plain` is that case since Plan 014 Stage 3: `Plain` is
    // declared in this very unit, it declares no supertype of its own, and it
    // declares no `own`. The chain rules the name out, so the call names the
    // one method `Child` itself declares.
    var classes = snapshot.entitiesMatching(.{ .kind = .definition, .name = "run" });
    var converted: usize = 0;
    var declined: usize = 0;
    while (classes.next()) |candidate| {
        const container = candidate.identity.container_path[0];
        if (std.mem.eql(u8, container, "Plain")) continue;
        var calls = snapshot.relationships(.{ .kind = .calls, .source = candidate.id });
        const call = calls.next().?;
        if (std.mem.eql(u8, container, "Child")) {
            try testing.expectEqual(model.ResolutionCategory.fact, call.resolution.category());
            const own = definitionIn(&snapshot, "demo/Calls.java", "Child", "own").?;
            try testing.expectEqual(own.id, call.claim.relationship.target.entity);
            converted += 1;
            continue;
        }
        // `Worker implements Runnable`, and nothing indexed declares
        // `Runnable`. The chain cannot be closed, so the answer does not move,
        // and it now names which condition failed rather than only that
        // supertypes exist.
        try expectExplanation(call, "one of them is not resolved");
        declined += 1;
    }
    try testing.expectEqual(@as(usize, 1), converted);
    try testing.expectEqual(@as(usize, 1), declined);

    try testing.expectEqual(@as(usize, 3), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

fn clojureSymbol(
    snapshot: *const semidx.Snapshot,
    source: model.EntityId,
    kind: model.RelationshipKind,
    line: u32,
    name: []const u8,
) !model.Assertion {
    var found = snapshot.relationships(.{ .kind = kind, .source = source });
    while (found.next()) |assertion| {
        if (assertion.evidence.?.range.start_row + 1 != line) continue;
        if (!std.mem.eql(u8, assertion.evidence.?.text, name)) continue;
        return assertion;
    }
    std.debug.print("no {t} of `{s}` on line {d}\n", .{ kind, name, line });
    return error.TestExpectedRelationship;
}

test "a clojure symbol is a fact only where nothing may bind it locally" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/scope.clj", .clojure,
        \\(ns demo.scope)
        \\(defn helper [] 1)
        \\(defn twice [] 2)
        \\(defn twice [] 3)
        \\(defmacro shadowed [] 4)
        \\(defn shadowed [] 5)
        \\(defn known [x]
        \\  (helper)
        \\  (twice)
        \\  (shadowed)
        \\  (do (helper) (if x (helper) [(helper)]))
        \\  (helper (helper))
        \\  ((helper) (helper)))
        \\(defn unknown [helper]
        \\  (helper))
        \\(defn scoped []
        \\  (let [helper (fn [] 2)] (helper))
        \\  (my-macro helper))
        \\(defn arities
        \\  ([] (helper))
        \\  ([x] x))
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const helper = snapshot.findDefinition("demo/scope.clj", "helper").?;
    const known = snapshot.findDefinition("demo/scope.clj", "known").?;
    const unknown = snapshot.findDefinition("demo/scope.clj", "unknown").?;
    const scoped = snapshot.findDefinition("demo/scope.clj", "scoped").?;
    const arities = snapshot.findDefinition("demo/scope.clj", "arities").?;

    // Forms known to bind nothing keep the facts under them: the body itself,
    // `do`, `if`, a vector literal, arguments of the unit's own function, and
    // an application whose head is not a symbol.
    try testing.expectEqual(@as(usize, 8), snapshot.countRelationships(.{
        .source = known.id,
        .target = helper.id,
        .resolution = .fact,
    }));

    try expectExplanation(try clojureSymbol(&snapshot, known.id, .calls, 9, "twice"), "more than once");
    try expectExplanation(try clojureSymbol(&snapshot, known.id, .calls, 10, "shadowed"), "more than once");
    try expectExplanation(try clojureSymbol(&snapshot, unknown.id, .calls, 15, "helper"), "parameter");
    try expectExplanation(try clojureSymbol(&snapshot, scoped.id, .calls, 17, "helper"), "binds the name locally");
    try expectExplanation(try clojureSymbol(&snapshot, scoped.id, .references, 18, "helper"), "binds the name locally");
    try expectExplanation(try clojureSymbol(&snapshot, arities.id, .calls, 20, "helper"), "several arities");

    for ([_]model.EntityId{ unknown.id, scoped.id, arities.id }) |source| {
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .source = source, .resolution = .fact, .reference_query = true }));
    }
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

// -- Plan 003: Java same-package type resolution ------------------------------

fn referenceFrom(
    snapshot: *const semidx.Snapshot,
    source: model.EntityId,
    designator: []const u8,
) !model.Assertion {
    const found = snapshot.firstRelationship(.{
        .kind = .references,
        .source = source,
        .designator = designator,
    }) orelse {
        std.debug.print("no reference to `{s}` was recorded\n", .{designator});
        return error.TestExpectedReference;
    };
    try testing.expectEqual(model.ResolutionCategory.unresolved, found.resolution.category());
    return found;
}

fn expectExplanation(assertion: model.Assertion, fragment: []const u8) !void {
    const explanation = assertion.resolution.unresolved.explanation;
    if (std.mem.indexOf(u8, explanation, fragment) == null) {
        std.debug.print("explanation `{s}` does not mention `{s}`\n", .{ explanation, fragment });
        return error.TestUnexpectedExplanation;
    }
}

test "a java type name resolves to the one class its package declares in another unit" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const helper = try index.addUnit("demo/Helper.java", .java, "package demo;\n\nclass Helper {}\n");
    const greeter = try index.addUnit(
        "demo/Greeter.java",
        .java,
        "package demo;\n\nclass Greeter {\n    Helper helper;\n    Helper make() { return null; }\n}\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const helper_class = snapshot.findDefinition("demo/Helper.java", "Helper").?;
    const greeter_class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
    const make = snapshot.findDefinition("demo/Greeter.java", "make").?;

    // Both the field type and the return type are facts about the entity the
    // other unit introduced, not about a copy or a name.
    for ([_]model.EntityId{ greeter_class.id, make.id }) |source| {
        const reference = snapshot.firstRelationship(.{
            .kind = .references,
            .source = source,
            .target = helper_class.id,
        }).?;
        try testing.expectEqual(model.ResolutionCategory.fact, reference.resolution.category());
        try testing.expectEqualStrings(semidx.frontends.java.capabilities.producer.name, reference.producer.name);
        try testing.expectEqual(greeter, reference.evidence.?.unit);
    }
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .designator = "Helper" }));

    // The dependent says what it read, once, and nothing else declares anything.
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());
    const declared = index.graph.dependencies.declarations.items[0];
    try testing.expectEqual(greeter, declared.dependent);
    try testing.expectEqual(helper, declared.provider);

    // No approximate assertion, and no entity that is not a repository, a file,
    // or a definition: the package stayed Java vocabulary.
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    try testing.expectEqual(
        snapshot.entities.len,
        snapshot.countEntities(.{ .kind = .repository }) +
            snapshot.countEntities(.{ .kind = .file }) +
            snapshot.countEntities(.{ .kind = .definition }),
    );
}

test "java type names outside the same-package rule stay unresolved and say why" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Helper.java", .java, "package demo;\nclass Helper {}\n");
    _ = try index.addUnit("demo/T.java", .java, "package demo;\nclass T {}\n");
    _ = try index.addUnit("demo/Inner.java", .java, "package demo;\nclass Inner {}\n");
    _ = try index.addUnit("demo/Imported.java", .java, "package demo;\nclass Imported {}\n");
    _ = try index.addUnit("demo/Shape.java", .java, "package demo;\nclass Shape {}\n");
    // One package, one source root, two files each declaring a non-public class
    // of the same name: the ambiguity Java itself allows.
    _ = try index.addUnit("demo/TwinFirst.java", .java, "package demo;\nclass Twin {}\n");
    _ = try index.addUnit("demo/TwinSecond.java", .java, "package demo;\nclass Twin {}\n");
    _ = try index.addUnit("other/Elsewhere.java", .java, "package other;\nclass Elsewhere {}\n");
    _ = try index.addUnit("Loose.java", .java, "class Loose {}\n");

    const greeter = try index.addUnit("demo/Greeter.java", .java,
        \\package demo;
        \\
        \\import other.Imported;
        \\
        \\interface Shape {}
        \\
        \\enum Kind {}
        \\
        \\class Greeter<T> {
        \\    Helper helper;
        \\    other.Elsewhere qualified;
        \\    Elsewhere elsewhere;
        \\    Missing missing;
        \\    Twin twin;
        \\    T typed;
        \\    Inner inner;
        \\    Imported imported;
        \\    Shape shape;
        \\    Kind kind;
        \\    Loose loose;
        \\
        \\    class Inner {}
        \\
        \\    <Helper> Helper shadowed() { return null; }
        \\}
        \\
    );
    _ = try index.addUnit("DefaultUser.java", .java, "class DefaultUser { Loose loose; }\n");
    _ = try index.addUnit("demo/Child.java", .java, "package demo;\nclass Child extends Base { Helper helper; }\n");

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
    const shadowed = snapshot.findDefinition("demo/Greeter.java", "shadowed").?;
    const default_user = snapshot.findDefinition("DefaultUser.java", "DefaultUser").?;
    const child = snapshot.findDefinition("demo/Child.java", "Child").?;

    // The one name the rule covers resolves.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = snapshot.findDefinition("demo/Helper.java", "Helper").?.id,
        .resolution = .fact,
    }));

    try expectExplanation(try referenceFrom(&snapshot, class.id, "other.Elsewhere"), "qualified");
    // Declared, but in another package: not a candidate, and not matched.
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Elsewhere"), "package `demo`");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Missing"), "package `demo`");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Loose"), "package `demo`");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Twin"), "ambiguous");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "T"), "type parameter of the enclosing class");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Inner"), "member type");
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Imported"), "import");
    // The move ADR 011 makes, pinned: `Shape` used to decline as a non-class
    // type this frontend does not cover, and is now a declaration the unit
    // holds, so the name resolves to it as a local fact. `Kind` is the half
    // that did not move — an enum still claims its name and still declines.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = snapshot.findDefinition("demo/Greeter.java", "Shape").?.id,
        .resolution = .fact,
    }));
    try expectExplanation(try referenceFrom(&snapshot, class.id, "Kind"), "non-class type");
    try expectExplanation(try referenceFrom(&snapshot, shadowed.id, "Helper"), "type parameter of the enclosing method");
    try expectExplanation(try referenceFrom(&snapshot, default_user.id, "Loose"), "package declaration");
    try expectExplanation(try referenceFrom(&snapshot, child.id, "Helper"), "supertypes");

    // Exactly one dependency: the unit that resolved something, on the unit it
    // resolved it to. Ambiguous and shadowed names read nothing they rely on.
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());
    try testing.expectEqual(greeter, index.graph.dependencies.declarations.items[0].dependent);
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a type declared in the unit still resolves locally when its package declares it elsewhere" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Helper.java", .java, "package demo;\nclass Helper {}\n");
    _ = try index.addUnit("demo/Greeter.java", .java, "package demo;\nclass Greeter { Helper helper; }\nclass Helper {}\n");

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = snapshot.findDefinition("demo/Greeter.java", "Helper").?.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), index.graph.dependencies.count());
}

const demo_greeter = "package demo;\n\nclass Greeter {\n    Helper helper;\n}\n";

/// A tree with a dependent in package `demo`, one more `demo` unit, a package
/// of its own with `others` units, a default-package unit, and a Clojure unit.
fn packageTree(tree: *Tree, others: usize) !void {
    try tree.write("demo/Greeter.java", demo_greeter);
    try tree.write("demo/Unrelated.java", "package demo;\n\nclass Unrelated {\n    void run() {}\n}\n");
    for (0..others) |index| {
        const path = try std.fmt.allocPrint(testing.allocator, "other/Other{d}.java", .{index});
        defer testing.allocator.free(path);
        const body = try std.fmt.allocPrint(testing.allocator, "package other;\n\nclass Other{d} {{ Helper helper; }}\n", .{index});
        defer testing.allocator.free(body);
        try tree.write(path, body);
    }
    try tree.write("Loose.java", "class Loose { Helper helper; }\n");
    try tree.write("clojure/demo/greeter.clj", "(ns demo.greeter)\n(defn greet [] (Helper.))\n");
}

/// The one reference `Greeter` makes, whatever it currently resolves to.
fn greeterReference(snapshot: *const semidx.Snapshot) !model.Assertion {
    const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
    }));
    return snapshot.firstRelationship(.{ .kind = .references, .source = class.id }).?;
}

fn expectGreeterResolvesTo(tree: *Tree, path: []const u8) !void {
    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    const target = snapshot.findDefinition(path, "Helper").?;
    const reference = try greeterReference(&snapshot);
    try testing.expectEqual(model.ResolutionCategory.fact, reference.resolution.category());
    try testing.expectEqual(target.id, reference.relationship().?.target.entity);
}

fn expectGreeterUnresolved(tree: *Tree, fragment: []const u8) !void {
    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    const reference = try greeterReference(&snapshot);
    try testing.expectEqualStrings("Helper", reference.relationship().?.target.designator.name);
    try expectExplanation(reference, fragment);
}

test "adding a same-package provider resolves a dependent nobody edited" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try packageTree(&tree, 6);
    _ = try tree.rescan();
    try expectGreeterUnresolved(&tree, "package `demo`");

    var before = try tree.index.publish();
    defer before.deinit();
    const greeter_class = before.findDefinition("demo/Greeter.java", "Greeter").?;
    const baseline = tree.invocations();

    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {}\n");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), outcome.added);
    try testing.expectEqual(@as(usize, 0), outcome.changed);
    // The two other `demo` units, and nothing from `other`, the default package,
    // or Clojure — even though every one of them names `Helper` too.
    try testing.expectEqual(@as(usize, 2), outcome.invalidated);
    try testing.expectEqual(@as(usize, 3), outcome.analyzed);
    try testing.expectEqual(baseline + 3, tree.invocations());

    try expectGreeterResolvesTo(&tree, "demo/Helper.java");

    var after = try tree.index.publish();
    defer after.deinit();
    // Reanalysis preserved the dependent's identity; it was read, not rebuilt.
    try testing.expectEqual(greeter_class.id, after.findDefinition("demo/Greeter.java", "Greeter").?.id);
    const other = after.findDefinition("other/Other0.java", "Other0").?;
    try testing.expectEqual(model.ResolutionCategory.unresolved, (try referenceFrom(&after, other.id, "Helper")).resolution.category());
}

test "renaming, replacing, duplicating, moving, and removing a provider keep the dependent current" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try packageTree(&tree, 2);
    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    try expectGreeterResolvesTo(&tree, "demo/Helper.java");

    var first = try tree.index.publish();
    defer first.deinit();
    const original = first.findDefinition("demo/Helper.java", "Helper").?;

    // Renamed: the old target is gone, and no current query still finds a fact
    // pointing at it.
    try tree.write("demo/Helper.java", "package demo;\n\nclass Assistant {}\n");
    var outcome = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), outcome.changed);
    try expectGreeterUnresolved(&tree, "package `demo`");
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .target = original.id }));
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .target = original.id, .freshness = null }));
    }
    try testing.expectEqual(@as(usize, 0), tree.index.graph.dependencies.count());

    // A new unique provider in another unit.
    try tree.write("demo/Help.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    try expectGreeterResolvesTo(&tree, "demo/Help.java");

    // A second one makes the name ambiguous, and removing it resolves it again.
    try tree.write("demo/HelpToo.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    try expectGreeterUnresolved(&tree, "ambiguous");
    try testing.expectEqual(@as(usize, 0), tree.index.graph.dependencies.count());
    try tree.remove("demo/HelpToo.java");
    outcome = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), outcome.removed);
    try expectGreeterResolvesTo(&tree, "demo/Help.java");

    // Moving the provider to another package takes the binding with it.
    try tree.write("demo/Help.java", "package other;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    try expectGreeterUnresolved(&tree, "package `demo`");

    // Back again, then deleted outright.
    try tree.write("demo/Help.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    try expectGreeterResolvesTo(&tree, "demo/Help.java");
    try tree.remove("demo/Help.java");
    _ = try tree.rescan();
    try expectGreeterUnresolved(&tree, "package `demo`");
}

test "a provider body edit reaches its dependent through the dependency alone" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try packageTree(&tree, 4);
    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();

    var before = try tree.index.publish();
    defer before.deinit();
    const helper = before.findDefinition("demo/Helper.java", "Helper").?;
    const baseline = tree.invocations();

    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {\n    void added() {}\n}\n");
    const outcome = try tree.rescan();

    // The package's exports did not change, so only the unit that declared it
    // read `Helper` is read again: not `Unrelated`, not `other`.
    try testing.expectEqual(@as(usize, 1), outcome.changed);
    try testing.expectEqual(@as(usize, 1), outcome.invalidated);
    try testing.expectEqual(baseline + 2, tree.invocations());

    // The class kept its identity, and the fact still names it.
    try expectGreeterResolvesTo(&tree, "demo/Helper.java");
    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(helper.id, after.findDefinition("demo/Helper.java", "Helper").?.id);
}

test "a package export change costs its own package, not the repository" {
    const small = try packageChangeInvocations(4);
    const large = try packageChangeInvocations(24);
    // One added provider plus the two other `demo` units, at either size.
    try testing.expectEqual(@as(usize, 3), small);
    try testing.expectEqual(small, large);
}

fn packageChangeInvocations(others: usize) !usize {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try packageTree(&tree, others);
    _ = try tree.rescan();
    const baseline = tree.invocations();
    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();
    return tree.invocations() - baseline;
}

test "a stale dependent survives its provider's removal without blocking publication" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try packageTree(&tree, 1);
    try tree.write("demo/Helper.java", "package demo;\n\nclass Helper {}\n");
    _ = try tree.rescan();

    var before = try tree.index.publish();
    defer before.deinit();
    const helper = before.findDefinition("demo/Helper.java", "Helper").?;
    const greeter = before.unitByPath("demo/Greeter.java").?;

    try tree.write("demo/Greeter.java", "package demo;\n\nclass Greeter {\n    Helper helper;\n");
    _ = try tree.rescan();
    try tree.remove("demo/Helper.java");
    const outcome = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), outcome.removed);

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.stale, after.unitAnalysis(greeter.id).?);
    try testing.expect(after.entityById(helper.id) == null);
    // The claim is recorded as what an earlier reading established, and does
    // not answer a current query.
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .target = helper.id }));
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{ .target = helper.id, .freshness = .stale }));

    // Repairing the dependent reads it against what exists now.
    try tree.write("demo/Greeter.java", demo_greeter);
    _ = try tree.rescan();
    try expectGreeterUnresolved(&tree, "package `demo`");
}

test "direct edits and removals keep cross-unit facts current without a scan" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const greeter = try index.addUnit("demo/Greeter.java", .java, demo_greeter);
    const helper = try index.addUnit("demo/Helper.java", .java, "package demo;\nclass Helper {}\n");
    {
        var snapshot = try index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .source = class.id,
            .target = snapshot.findDefinition("demo/Helper.java", "Helper").?.id,
            .resolution = .fact,
        }));
    }

    _ = try index.applyEdit(helper, "package demo;\nclass Assistant {}\n");
    {
        var snapshot = try index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .source = class.id,
            .designator = "Helper",
            .resolution = .unresolved,
        }));
    }

    _ = try index.applyEdit(helper, "package demo;\nclass Helper {}\n");
    try index.removeUnit(helper);
    var snapshot = try index.publish();
    defer snapshot.deinit();
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.current, snapshot.unitAnalysis(greeter).?);
    const class = snapshot.findDefinition("demo/Greeter.java", "Greeter").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .source = class.id,
        .designator = "Helper",
        .resolution = .unresolved,
    }));
}

test "a snapshot taken before an edit keeps observing the state it was published from" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();

    _ = try fixture.edit(fixture.java_unit, "java/edits/02_added_definition.java");

    var after = try fixture.index.publish();
    defer after.deinit();

    try testing.expect(before.findDefinition(java_path, "farewell") == null);
    try testing.expect(after.findDefinition(java_path, "farewell") != null);
    try testing.expectEqual(@as(usize, 8), before.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 9), after.countEntities(.{ .kind = .definition }));
}

// -- Plan 010: Java visibility boundaries ------------------------------------

/// Every way a reference can fail to resolve must stay distinguishable, so a
/// boundary-declined reference is checked for all of it: it is unresolved, it
/// keeps the name as written, it names its producer, it is current rather than
/// stale, and it is not reported as an absence or an unsupported construct.
fn expectHonestlyUnresolved(
    snapshot: *const semidx.Snapshot,
    source: model.EntityId,
    designator: []const u8,
) !model.Assertion {
    const found = try referenceFrom(snapshot, source, designator);
    try testing.expectEqualStrings(
        semidx.frontends.java.capabilities.producer.name,
        found.producer.name,
    );
    try testing.expectEqual(model.Freshness.current, snapshot.assertionFreshness(found));
    try testing.expectEqual(model.MissingPart.target_entity, found.resolution.unresolved.missing);
    for (snapshot.diagnostics) |diagnostic| {
        try testing.expect(diagnostic.kind != .confirmed_absence);
    }
    return found;
}

test "two source roots sharing a package do not become one visible package" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "moduleA/src/main/java/demo/Helper.java",
        .java,
        "package demo;\nclass Helper {}\n",
    );
    _ = try index.addUnit(
        "moduleB/src/main/java/demo/Consumer.java",
        .java,
        "package demo;\nclass Consumer { Helper helper; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const consumer = snapshot.findDefinition(
        "moduleB/src/main/java/demo/Consumer.java",
        "Consumer",
    ).?;

    // The name is carried as written, and nothing was resolved to the class the
    // other module happens to declare. The reason says the class exists and is
    // out of reach, which is not the same answer as a name nothing declares.
    try expectExplanation(
        try expectHonestlyUnresolved(&snapshot, consumer.id, "Helper"),
        "none of them in a Java source root this unit can see",
    );
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{
        .kind = .references,
        .source = consumer.id,
        .target = snapshot.findDefinition(
            "moduleA/src/main/java/demo/Helper.java",
            "Helper",
        ).?.id,
    }));
    // Nothing was read, so nothing is declared as a dependency.
    try testing.expectEqual(@as(usize, 0), index.graph.dependencies.count());
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a test source root reads its module's main source root, and not the other way round" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const main_unit = try index.addUnit(
        "module/src/main/java/demo/Helper.java",
        .java,
        "package demo;\nclass Helper { Fixture fixture; }\n",
    );
    const test_unit = try index.addUnit(
        "module/src/test/java/demo/Fixture.java",
        .java,
        "package demo;\nclass Fixture { Helper helper; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const helper = snapshot.findDefinition("module/src/main/java/demo/Helper.java", "Helper").?;
    const fixture = snapshot.findDefinition("module/src/test/java/demo/Fixture.java", "Fixture").?;

    // The permitted direction is a fact about the entity in the main root.
    const resolved = snapshot.firstRelationship(.{
        .kind = .references,
        .source = fixture.id,
        .target = helper.id,
    }).?;
    try testing.expectEqual(model.ResolutionCategory.fact, resolved.resolution.category());

    // The reverse is the same two units and the same package, and it is refused.
    _ = try expectHonestlyUnresolved(&snapshot, helper.id, "Fixture");

    // One dependency, in the direction that read something.
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());
    const declared = index.graph.dependencies.declarations.items[0];
    try testing.expectEqual(test_unit, declared.dependent);
    try testing.expectEqual(main_unit, declared.provider);
}

test "a path that does not spell its declared package resolves nothing and offers nothing" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    // Both units claim package `demo`; neither sits where that package says.
    _ = try index.addUnit("one/Helper.java", .java, "package demo;\nclass Helper {}\n");
    _ = try index.addUnit("two/Consumer.java", .java, "package demo;\nclass Consumer { Helper helper; }\n");
    // A unit that does sit where its package says still cannot see them.
    _ = try index.addUnit("demo/Laid.java", .java, "package demo;\nclass Laid { Helper helper; }\n");

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // A unit with no source root has no scope, so it gets no table at all and
    // cannot even see that the name is declared elsewhere.
    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("two/Consumer.java", "Consumer").?.id,
            "Helper",
        ),
        "no current top-level class of this name is declared in package `demo`",
    );
    // A unit that does have a source root is told the truth: the name is
    // declared in its package, out of reach.
    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("demo/Laid.java", "Laid").?.id,
            "Helper",
        ),
        "none of them in a Java source root this unit can see",
    );
    try testing.expectEqual(@as(usize, 0), index.graph.dependencies.count());
}

test "ambiguity inside one shared scope stays unresolved and still says it is ambiguous" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "module/src/main/java/demo/First.java",
        .java,
        "package demo;\nclass Twin {}\n",
    );
    _ = try index.addUnit(
        "module/src/main/java/demo/Second.java",
        .java,
        "package demo;\nclass Twin {}\n",
    );
    _ = try index.addUnit(
        "module/src/main/java/demo/Consumer.java",
        .java,
        "package demo;\nclass Consumer { Twin twin; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const consumer = snapshot.findDefinition(
        "module/src/main/java/demo/Consumer.java",
        "Consumer",
    ).?;
    try expectExplanation(
        try expectHonestlyUnresolved(&snapshot, consumer.id, "Twin"),
        "ambiguous",
    );
}

test "a single-type import resolves to the one class the imported package declares" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const provider = try index.addUnit(
        "src/main/java/lib/Helper.java",
        .java,
        "package lib;\npublic class Helper {}\n",
    );
    const consumer = try index.addUnit(
        "src/main/java/app/Consumer.java",
        .java,
        "package app;\n\nimport lib.Helper;\n\nclass Consumer { Helper helper; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const class = snapshot.findDefinition("src/main/java/app/Consumer.java", "Consumer").?;
    const target = snapshot.findDefinition("src/main/java/lib/Helper.java", "Helper").?;

    const reference = snapshot.firstRelationship(.{
        .kind = .references,
        .source = class.id,
        .target = target.id,
    }).?;
    try testing.expectEqual(model.ResolutionCategory.fact, reference.resolution.category());
    try testing.expectEqualStrings(
        semidx.frontends.java.capabilities.producer.name,
        reference.producer.name,
    );
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .designator = "Helper" }));

    // What it read is declared, so a later change to the provider reaches it.
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());
    const declared = index.graph.dependencies.declarations.items[0];
    try testing.expectEqual(consumer, declared.dependent);
    try testing.expectEqual(provider, declared.provider);
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "on-demand, static, and unindexed imports stay unresolved" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("src/main/java/lib/Helper.java", .java, "package lib;\nclass Helper {}\n");
    _ = try index.addUnit("src/main/java/lib/Constants.java", .java, "package lib;\nclass Constants {}\n");

    // An on-demand import names a scope, not a type.
    _ = try index.addUnit(
        "src/main/java/app/Wild.java",
        .java,
        "package app;\n\nimport lib.*;\n\nclass Wild { Helper helper; }\n",
    );
    // A static import names a member.
    _ = try index.addUnit(
        "src/main/java/app/Static.java",
        .java,
        "package app;\n\nimport static lib.Constants.Helper;\n\nclass Static { Helper helper; }\n",
    );
    // An import of a type no indexed unit declares.
    _ = try index.addUnit(
        "src/main/java/app/Absent.java",
        .java,
        "package app;\n\nimport java.util.List;\n\nclass Absent { List list; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("src/main/java/app/Wild.java", "Wild").?.id,
            "Helper",
        ),
        "no current top-level class of this name is declared in package `app`",
    );
    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("src/main/java/app/Static.java", "Static").?.id,
            "Helper",
        ),
        "a static import names this type",
    );
    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("src/main/java/app/Absent.java", "Absent").?.id,
            "List",
        ),
        "no indexed source unit declares it in the package the import names",
    );
}

test "a single-type import does not cross a visibility boundary" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "moduleA/src/main/java/lib/Helper.java",
        .java,
        "package lib;\nclass Helper {}\n",
    );
    _ = try index.addUnit(
        "moduleB/src/main/java/app/Consumer.java",
        .java,
        "package app;\n\nimport lib.Helper;\n\nclass Consumer { Helper helper; }\n",
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    try expectExplanation(
        try expectHonestlyUnresolved(
            &snapshot,
            snapshot.findDefinition("moduleB/src/main/java/app/Consumer.java", "Consumer").?.id,
            "Helper",
        ),
        "none in a Java source root this unit can see",
    );
    try testing.expectEqual(@as(usize, 0), index.graph.dependencies.count());
}

test "a class appearing in an imported package reaches the unit that imported it" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(
        "src/main/java/app/Consumer.java",
        "package app;\n\nimport lib.Helper;\n\nclass Consumer { Helper helper; }\n",
    );
    _ = try tree.rescan();

    {
        var before = try tree.index.publish();
        defer before.deinit();
        const class = before.findDefinition("src/main/java/app/Consumer.java", "Consumer").?;
        // Nothing declares it yet, so the import resolves to nothing.
        _ = try referenceFrom(&before, class.id, "Helper");
    }

    // The imported class appears. The importer declared no dependency, because
    // it had nothing to depend on, so only the import hint can reach it.
    try tree.write("src/main/java/lib/Helper.java", "package lib;\nclass Helper {}\n");
    _ = try tree.rescan();

    var after = try tree.index.publish();
    defer after.deinit();
    const class = after.findDefinition("src/main/java/app/Consumer.java", "Consumer").?;
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = after.findDefinition("src/main/java/lib/Helper.java", "Helper").?.id,
        .resolution = .fact,
    }));
}

// -- Plan 012: Java static calls ---------------------------------------------

// The matrix below is written against
// [ADR 009](../docs/adr/009_java_static_calls.md), which Plan 012 Stage 5
// implements. Stage 2 wrote it as a specification behind a switch, Stage 4
// answered its receiver half, and Stage 5 removed the switch: every case now
// asserts the answer the frontend must give, and nothing here is pending.

const StaticTarget = struct {
    path: []const u8,
    class: []const u8,
    method: []const u8,
};

/// One invocation the matrix speaks about, named by where it is written rather
/// than by a line number, so inserting a case does not renumber the others.
const StaticCall = struct {
    /// The unit, class, and method the invocation is written in.
    path: []const u8,
    class: []const u8,
    method: []const u8,
    /// The invocation exactly as written. It is the evidence text either way,
    /// and since [ADR 010](../docs/adr/010_designator_is_a_structured_name.md)
    /// it is no longer the designator: a designator is the name the invocation
    /// names, with the class in front of it where this frontend established
    /// one.
    call: []const u8,
    /// What the frontend must have recorded as the designator. Absent where the
    /// case speaks about resolution rather than about the name it recorded.
    designator: ?model.Designator = null,
    expect: union(enum) {
        /// ADR 009 requires this call to name this method.
        fact: StaticTarget,
        /// ADR 009 requires this call to stay unresolved, saying this.
        unresolved: []const u8,
    },
};

fn staticCallFrom(
    snapshot: *const semidx.Snapshot,
    caller: model.Entity,
    text: []const u8,
) !model.Assertion {
    var calls = snapshot.relationships(.{ .kind = .calls, .source = caller.id });
    while (calls.next()) |call| {
        if (std.mem.eql(u8, call.evidence.?.text, text)) return call;
    }
    std.debug.print("no call `{s}` from `{s}`\n", .{ text, caller.identity.name.? });
    return error.TestExpectedCall;
}

fn expectStaticCall(snapshot: *const semidx.Snapshot, case: StaticCall) !void {
    const caller = definitionIn(snapshot, case.path, case.class, case.method) orelse {
        std.debug.print("no method `{s}.{s}` in `{s}`\n", .{ case.class, case.method, case.path });
        return error.TestExpectedDefinition;
    };
    const call = try staticCallFrom(snapshot, caller, case.call);
    switch (case.expect) {
        .fact => |target| {
            const wanted = definitionIn(snapshot, target.path, target.class, target.method) orelse {
                std.debug.print("no target `{s}.{s}`\n", .{ target.class, target.method });
                return error.TestExpectedDefinition;
            };
            try testing.expectEqual(model.ResolutionCategory.fact, call.resolution.category());
            try testing.expectEqual(wanted.id, call.claim.relationship.target.entity);
        },
        .unresolved => |fragment| {
            // Whatever the reason, the answer is never a fact and never loses
            // the text that was read.
            try testing.expect(!call.resolution.isFact());
            if (case.designator) |expected| {
                try testing.expect(expected.eql(call.claim.relationship.target.designator));
            }
            try expectExplanation(call, fragment);
        },
    }
}

/// The classes every static-call fixture resolves against, and the reason a
/// wrongly read receiver is detectable: `Util.make` is static and `Other.make`
/// is not, so a frontend that reads a variable as a class names the wrong
/// method rather than the same one by another route.
fn addStaticCallProviders(index: *semidx.Index) !void {
    _ = try index.addUnit(
        "module/src/main/java/lib/Util.java",
        .java,
        \\package lib;
        \\
        \\class Util {
        \\    public static String make() { return null; }
        \\    public static String twice() { return null; }
        \\    public static String twice(String name) { return null; }
        \\    static String packaged() { return null; }
        \\    protected static String guarded() { return null; }
        \\    private static String hidden() { return null; }
        \\    public String instance() { return null; }
        \\}
        \\
        ,
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Other.java",
        .java,
        \\package lib;
        \\
        \\class Other {
        \\    public String make() { return null; }
        \\}
        \\
        ,
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Shaped.java",
        .java,
        \\package lib;
        \\
        \\class Shaped extends Absent {
        \\    public static String make() { return null; }
        \\}
        \\
        ,
    );
}

test "the static-call matrix pins what each covered and declined case must answer" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addStaticCallProviders(&index);

    // A caller in the same package and source root as the provider.
    _ = try index.addUnit(
        "module/src/main/java/lib/Caller.java",
        .java,
        \\package lib;
        \\
        \\class Caller {
        \\    void covered() { Util.make(); }
        \\    void overloaded() { Util.twice(); }
        \\    void notStatic() { Util.instance(); }
        \\    void privateElsewhere() { Util.hidden(); }
        \\    void protectedElsewhere() { Util.guarded(); }
        \\    void packagedElsewhere() { Util.packaged(); }
        \\    void missingMethod() { Util.absent(); }
        \\    void targetHasSupertypes() { Shaped.make(); }
        \\    void noSuchClass() { Absent.make(); }
        \\    void nested() { Runnable task = new Runnable() { public void run() { Util.make(); } }; }
        \\}
        \\
        ,
    );
    // Two top-level classes in one unit: the enclosing class reaches its own
    // private members, and no other class's.
    _ = try index.addUnit(
        "module/src/main/java/lib/Local.java",
        .java,
        \\package lib;
        \\
        \\class Local {
        \\    private static String own() { return null; }
        \\    void covered() { Local.own(); }
        \\    void sameUnit() { Companion.make(); }
        \\    void privateInAnotherClass() { Companion.secret(); }
        \\}
        \\
        \\class Companion {
        \\    public static String make() { return null; }
        \\    private static String secret() { return null; }
        \\}
        \\
        ,
    );
    // The standard-layout test root reads its module's main root.
    _ = try index.addUnit(
        "module/src/test/java/lib/CallerTest.java",
        .java,
        \\package lib;
        \\
        \\class CallerTest {
        \\    void covered() { Util.make(); }
        \\}
        \\
        ,
    );
    // Another package in the same root, reaching the class by single-type import.
    _ = try index.addUnit(
        "module/src/main/java/app/Importer.java",
        .java,
        \\package app;
        \\
        \\import lib.Util;
        \\
        \\class Importer {
        \\    void covered() { Util.make(); }
        \\}
        \\
        ,
    );
    // The same package name in another source root is another scope.
    _ = try index.addUnit(
        "other/src/main/java/lib/Outsider.java",
        .java,
        \\package lib;
        \\
        \\class Outsider {
        \\    void declined() { Util.make(); }
        \\}
        \\
        ,
    );
    // An enclosing class with supertypes may inherit a field of the receiver's
    // name, and the working copy cannot see that it does not.
    _ = try index.addUnit(
        "module/src/main/java/lib/Derived.java",
        .java,
        \\package lib;
        \\
        \\class Derived extends Absent {
        \\    void declined() { Util.make(); }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const util: StaticTarget = .{
        .path = "module/src/main/java/lib/Util.java",
        .class = "Util",
        .method = "make",
    };
    const cases = [_]StaticCall{
        // Covered: one declared static method, reached inside the boundary.
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "covered",
            .call = "Util.make()",
            .expect = .{ .fact = util },
        },
        .{
            .path = "module/src/test/java/lib/CallerTest.java",
            .class = "CallerTest",
            .method = "covered",
            .call = "Util.make()",
            .expect = .{ .fact = util },
        },
        .{
            .path = "module/src/main/java/app/Importer.java",
            .class = "Importer",
            .method = "covered",
            .call = "Util.make()",
            .expect = .{ .fact = util },
        },
        .{
            .path = "module/src/main/java/lib/Local.java",
            .class = "Local",
            .method = "covered",
            .call = "Local.own()",
            .expect = .{ .fact = .{
                .path = "module/src/main/java/lib/Local.java",
                .class = "Local",
                .method = "own",
            } },
        },
        .{
            .path = "module/src/main/java/lib/Local.java",
            .class = "Local",
            .method = "sameUnit",
            .call = "Companion.make()",
            .expect = .{ .fact = .{
                .path = "module/src/main/java/lib/Local.java",
                .class = "Companion",
                .method = "make",
            } },
        },
        // Declined, each for its own reason.
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "overloaded",
            .call = "Util.twice()",
            // The receiver was established as a class and only the method
            // choice failed, so the class is the qualifier.
            .designator = .{ .name = "twice", .qualifier = "Util" },
            .expect = .{ .unresolved = "overloads are not resolved" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "notStatic",
            .call = "Util.instance()",
            .designator = .{ .name = "instance", .qualifier = "Util" },
            .expect = .{ .unresolved = "is not static" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "privateElsewhere",
            .call = "Util.hidden()",
            .expect = .{ .unresolved = "access" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "protectedElsewhere",
            .call = "Util.guarded()",
            .expect = .{ .unresolved = "access" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "packagedElsewhere",
            .call = "Util.packaged()",
            .expect = .{ .unresolved = "access" },
        },
        .{
            .path = "module/src/main/java/lib/Local.java",
            .class = "Local",
            .method = "privateInAnotherClass",
            .call = "Companion.secret()",
            .expect = .{ .unresolved = "access" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "missingMethod",
            .call = "Util.absent()",
            .expect = .{ .unresolved = "no method of this name" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "targetHasSupertypes",
            .call = "Shaped.make()",
            .expect = .{ .unresolved = "supertypes" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "noSuchClass",
            .call = "Absent.make()",
            .expect = .{ .unresolved = "no current top-level class" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "nested",
            .call = "Util.make()",
            .expect = .{ .unresolved = "class body declared in the method" },
        },
        .{
            .path = "other/src/main/java/lib/Outsider.java",
            .class = "Outsider",
            .method = "declined",
            .call = "Util.make()",
            .expect = .{ .unresolved = "source root this unit can see" },
        },
        .{
            .path = "module/src/main/java/lib/Derived.java",
            .class = "Derived",
            .method = "declined",
            .call = "Util.make()",
            .expect = .{ .unresolved = "supertypes" },
        },
    };
    for (cases) |case| try expectStaticCall(&snapshot, case);

    // Whatever else moves, no Java answer is ever a confidence.
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a receiver name any binding introducer declares is not read as a class" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addStaticCallProviders(&index);

    // Each method isolates one binding introducer, and every receiver is a
    // value of a type whose `make` is not the static one: a frontend that read
    // the name as a class would name the wrong method, not the same one.
    //
    // `bySpread` is the one snippet that is parsed rather than compilable —
    // varargs bind an array, and no valid call through one reaches this rule —
    // but what it pins is the binding, which is the same rule.
    _ = try index.addUnit(
        "module/src/main/java/lib/Shadowed.java",
        .java,
        \\package lib;
        \\
        \\import java.util.List;
        \\import java.util.function.BiConsumer;
        \\import java.util.function.Consumer;
        \\
        \\class Shadowed {
        \\    void byParameter(Other Util) { Util.make(); }
        \\    void bySpread(Other... Util) { Util.make(); }
        \\    void byLocal() { Other Util = null; Util.make(); }
        \\    void beforeLocal() { Util.make(); Other Util = null; }
        \\    void byForEach(List<Other> items) { for (Other Util : items) { Util.make(); } }
        \\    void byCatch() { try { } catch (Failure Util) { Util.make(); } }
        \\    void byResource() { try (Handle Util = null) { Util.make(); } catch (Exception error) { } }
        \\    void byLambda() { Consumer<Other> sink = Util -> Util.make(); }
        \\    void byInferredLambda() { BiConsumer<Other, Other> sink = (Util, rest) -> Util.make(); }
        \\    void byTypedLambda() { Consumer<Other> sink = (Other Util) -> Util.make(); }
        \\    void byPattern(Object value) { if (value instanceof Other Util) { Util.make(); } }
        \\    void byRecordPattern(Object value) { if (value instanceof Pair(Other Util, Other rest)) { Util.make(); } }
        \\}
        \\
        \\class Failure extends RuntimeException {
        \\    public String make() { return null; }
        \\}
        \\
        \\class Handle implements AutoCloseable {
        \\    public void close() {}
        \\    public String make() { return null; }
        \\}
        \\
        \\record Pair(Other first, Other second) {}
        \\
        ,
    );
    // A field of the class binds the name for every method that declares
    // nothing of its own.
    _ = try index.addUnit(
        "module/src/main/java/lib/Fielded.java",
        .java,
        \\package lib;
        \\
        \\class Fielded {
        \\    Other Util;
        \\
        \\    void byField() { Util.make(); }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const shadowed = "module/src/main/java/lib/Shadowed.java";
    // Since Plan 014 Stage 5 the answer splits by introducer. A covered one —
    // a field, a formal parameter, a local declarator — gives the name a type,
    // and the call names that type's method: `Other.make`, the instance one,
    // and never `Util.make`, the static one a frontend reading the name as a
    // class would have picked. Everything else still poisons the name.
    const poisoned = "bound here by a construct this frontend reads no type from";
    const other_make: StaticTarget = .{
        .path = "module/src/main/java/lib/Other.java",
        .class = "Other",
        .method = "make",
    };
    const cases = [_]StaticCall{
        .{ .path = shadowed, .class = "Shadowed", .method = "byParameter", .call = "Util.make()", .expect = .{ .fact = other_make } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byLocal", .call = "Util.make()", .expect = .{ .fact = other_make } },
        .{
            .path = "module/src/main/java/lib/Fielded.java",
            .class = "Fielded",
            .method = "byField",
            .call = "Util.make()",
            .expect = .{ .fact = other_make },
        },
        // Varargs bind an array, and every construct below binds inside its own
        // subtree while this frontend reads bindings for the whole method. A
        // type read from one of them could give a name a meaning outside it,
        // which would be a wrong fact rather than a decline.
        .{ .path = shadowed, .class = "Shadowed", .method = "bySpread", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byForEach", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byCatch", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byResource", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byLambda", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byInferredLambda", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byTypedLambda", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byPattern", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        .{ .path = shadowed, .class = "Shadowed", .method = "byRecordPattern", .call = "Util.make()", .expect = .{ .unresolved = poisoned } },
        // The scope of a local declaration is the rest of the block, so the
        // name before it is still the class. This is the one case in the
        // matrix that distinguishes a lexical rule from poisoning the method.
        .{
            .path = shadowed,
            .class = "Shadowed",
            .method = "beforeLocal",
            .call = "Util.make()",
            .expect = .{ .fact = .{
                .path = "module/src/main/java/lib/Util.java",
                .class = "Util",
                .method = "make",
            } },
        },
    };
    for (cases) |case| try expectStaticCall(&snapshot, case);
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "provider method and class-shape edits decide what a static call may claim" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const provider = try index.addUnit(
        "module/src/main/java/lib/Util.java",
        .java,
        "package lib;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Caller.java",
        .java,
        "package lib;\n\nclass Caller {\n    void run() { Util.make(); }\n}\n",
    );

    const caller_path = "module/src/main/java/lib/Caller.java";
    const target: StaticTarget = .{
        .path = "module/src/main/java/lib/Util.java",
        .class = "Util",
        .method = "make",
    };

    // Each edit replaces the provider and decides the same call again. The
    // shape of the provider is the whole input: the caller is never touched.
    const Step = struct {
        what: []const u8,
        source: []const u8,
        expect: @FieldType(StaticCall, "expect"),
    };
    const steps = [_]Step{
        .{
            .what = "the method is there to begin with",
            .source = "package lib;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
            .expect = .{ .fact = target },
        },
        .{
            .what = "the method is removed",
            .source = "package lib;\n\nclass Util {\n}\n",
            .expect = .{ .unresolved = "no method of this name" },
        },
        .{
            .what = "the method comes back",
            .source = "package lib;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
            .expect = .{ .fact = target },
        },
        .{
            .what = "the method is overloaded",
            .source = "package lib;\n\nclass Util {\n    public static String make() { return null; }\n" ++
                "    public static String make(String name) { return null; }\n}\n",
            .expect = .{ .unresolved = "overloads are not resolved" },
        },
        .{
            .what = "the method stops being static",
            .source = "package lib;\n\nclass Util {\n    public String make() { return null; }\n}\n",
            .expect = .{ .unresolved = "is not static" },
        },
        .{
            .what = "the method leaves the covered access",
            .source = "package lib;\n\nclass Util {\n    static String make() { return null; }\n}\n",
            .expect = .{ .unresolved = "access" },
        },
        .{
            .what = "the class declares a supertype",
            .source = "package lib;\n\nclass Util extends Absent {\n    public static String make() { return null; }\n}\n",
            .expect = .{ .unresolved = "supertypes" },
        },
        .{
            .what = "the supertype is removed again",
            .source = "package lib;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
            .expect = .{ .fact = target },
        },
    };

    for (steps) |step| {
        _ = try index.applyEdit(provider, step.source);
        var snapshot = try index.publish();
        defer snapshot.deinit();
        expectStaticCall(&snapshot, .{
            .path = caller_path,
            .class = "Caller",
            .method = "run",
            .call = "Util.make()",
            .expect = step.expect,
        }) catch |failure| {
            std.debug.print("after {s}\n", .{step.what});
            return failure;
        };
    }

    // The receiver class leaves the caller's scope entirely.
    try index.renameUnit(provider, "other/src/main/java/lib/Util.java");
    var moved = try index.publish();
    defer moved.deinit();
    try expectStaticCall(&moved, .{
        .path = caller_path,
        .class = "Caller",
        .method = "run",
        .call = "Util.make()",
        .expect = .{ .unresolved = "source root this unit can see" },
    });
    try testing.expectEqual(@as(usize, 0), moved.countApproximateAssertions());
}

test "a receiver that is a value stays unresolved, whatever the static rule admits" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addStaticCallProviders(&index);

    // Every receiver here is a value, and none of them is what ADR 009 admits.
    // The static rule is allowed to make class names resolve; it is not allowed
    // to make these resolve on the way past.
    _ = try index.addUnit(
        "module/src/main/java/lib/Values.java",
        .java,
        \\package lib;
        \\
        \\class Values extends Absent {
        \\    Other field;
        \\
        \\    Other self() { return null; }
        \\    void byLocal() { Other value = null; value.make(); }
        \\    void byField() { field.make(); }
        \\    void byParameter(Other value) { value.make(); }
        \\    void byCreation() { new Other().make(); }
        \\    void byChain() { self().make(); }
        \\    void byLiteral() { "text".length(); }
        \\    void byClassLiteral() { Other.class.getName(); }
        \\    void byThis() { this.self(); }
        \\    void bySuper() { super.toString(); }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const values = "module/src/main/java/lib/Values.java";
    const cases = [_]StaticCall{
        // A receiver read as a value names no scope, so the name stands alone.
        .{ .path = values, .class = "Values", .method = "byLocal", .call = "value.make()", .designator = .{ .name = "make" }, .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byField", .call = "field.make()", .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byParameter", .call = "value.make()", .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byCreation", .call = "new Other().make()", .designator = .{ .name = "make" }, .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byChain", .call = "self().make()", .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byLiteral", .call = "\"text\".length()", .expect = .{ .unresolved = "receiver" } },
        .{ .path = values, .class = "Values", .method = "byClassLiteral", .call = "Other.class.getName()", .expect = .{ .unresolved = "receiver" } },
        // `this` names the enclosing type exactly, so it is admitted in
        // principle. Here the enclosing type's own chain is open, so the
        // question of what it may inherit cannot be answered and the answer
        // says which condition stopped it.
        .{ .path = values, .class = "Values", .method = "byThis", .call = "this.self()", .expect = .{ .unresolved = "a method of this name it may inherit is not ruled out" } },
        .{ .path = values, .class = "Values", .method = "bySuper", .call = "super.toString()", .expect = .{ .unresolved = "receiver" } },
    };
    for (cases) |case| try expectStaticCall(&snapshot, case);
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

/// A provider, a reader of one of its methods, another class in the same
/// package, and a unit importing from it. Only the reader is ever hinted, so
/// what a change costs is visible as a count.
const MemberTree = struct {
    index: semidx.Index,
    provider: model.SourceUnitId,
    reader: model.SourceUnitId,
    /// A unit in the same package that reads nothing of the provider.
    sibling: model.SourceUnitId,

    fn init() !MemberTree {
        var index = try semidx.Index.init(testing.allocator, "tree");
        errdefer index.deinit();

        const provider = try index.addUnit(
            "src/main/java/demo/Util.java",
            .java,
            "package demo;\n\nclass Util {\n    public static String make() { return null; }\n" ++
                "    public static String keep() { return null; }\n}\n",
        );
        const reader = try index.addUnit(
            "src/main/java/demo/Reader.java",
            .java,
            "package demo;\n\nclass Reader {\n    void run() { Util.make(); }\n}\n",
        );
        // A second declarer in the package, and a unit that imports from it.
        // Both are reanalyzed when the package's exports change, and neither
        // has any business being reanalyzed when one method's shape does. The
        // importer names the class without referring to it, so it is reachable
        // only through the import hint: a dependency of its own would make this
        // a test of the dependency channel instead.
        const sibling = try index.addUnit(
            "src/main/java/demo/Sibling.java",
            .java,
            "package demo;\n\nclass Sibling {\n    void run() {}\n}\n",
        );
        _ = try index.addUnit(
            "src/main/java/app/Importer.java",
            .java,
            "package app;\n\nimport demo.Util;\n\nclass Importer {\n    void run() {}\n}\n",
        );
        return .{ .index = index, .provider = provider, .reader = reader, .sibling = sibling };
    }

    fn deinit(self: *MemberTree) void {
        self.index.deinit();
        self.* = undefined;
    }

    fn hint(self: *MemberTree, unit: model.SourceUnitId, class: []const u8, method: []const u8) !void {
        try self.index.analyzer.java_members.noteReader(unit, class, method);
    }

    /// Replaces the provider and reports what keeping the graph current cost.
    fn editProvider(self: *MemberTree, source: []const u8) !usize {
        semidx.work.reset();
        _ = try self.index.applyEdit(self.provider, source);
        return semidx.work.upkeep_reanalyses;
    }
};

test "a reader is reanalyzed when the method it asked about changes" {
    var tree = try MemberTree.init();
    defer tree.deinit();

    // Nothing is seeded here. The reader hinted itself when it read
    // `Util.make()`, which is what Stage 5 added to the channel Stage 3 built.

    // A body edit changes nothing a caller can see — but this call resolves, so
    // the reader declares a dependency on the provider *unit*, and a dependency
    // is per unit rather than per method. It is re-read for a change it cannot
    // observe, which is the price of a cross-unit fact.
    try testing.expectEqual(@as(usize, 1), tree.index.graph.dependencies.count());
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    public static String make() { return \"x\"; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    // Losing `public` is a different answer for that one name.
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    // The answer it got reads nothing, so from here on there is no dependency
    // in the graph at all: every re-read below is the hint's doing.
    try testing.expectEqual(@as(usize, 0), tree.index.graph.dependencies.count());

    // Losing `static`, gaining an overload, and disappearing entirely.
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    String make() { return null; }\n" ++
            "    String make(String name) { return null; }\n    public static String keep() { return null; }\n}\n",
    ));
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    public static String keep() { return null; }\n}\n",
    ));
    try testing.expectEqual(@as(usize, 0), tree.index.graph.dependencies.count());

    // And a method appearing where the reader found none: the case no
    // dependency can carry, because an unresolved call read nothing.
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    public static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    // Measured, not assumed: that last re-read had nothing to propagate along,
    // and it is what turned the call back into a fact — which declares the
    // dependency again.
    try testing.expectEqual(@as(u32, 0), semidx.work.propagation_rounds);
    try testing.expect(!semidx.work.propagation_exhausted);
    try testing.expectEqual(@as(usize, 1), tree.index.graph.dependencies.count());
}

test "editing one method does not reanalyze the package's declarers and importers" {
    var tree = try MemberTree.init();
    defer tree.deinit();
    try tree.hint(tree.reader, "Util", "make");

    // Four Java units share this package's scope, and one method changed. If
    // the class shape travelled on the package export channel, the sibling
    // declarer and the importer would both be re-read for a change neither can
    // see; the count is how that stays a claim rather than a hope.
    try testing.expectEqual(@as(usize, 1), try tree.editProvider(
        "package demo;\n\nclass Util {\n    protected static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    // The package channel still does its own job: a class appearing in the
    // package is what the declarers and the importer are owed.
    semidx.work.reset();
    _ = try tree.index.addUnit(
        "src/main/java/demo/Extra.java",
        .java,
        "package demo;\n\nclass Extra {}\n",
    );
    try testing.expect(semidx.work.upkeep_reanalyses > 1);
}

test "a class-shape change reaches every reader of that class, not only of one method" {
    var tree = try MemberTree.init();
    defer tree.deinit();

    // Two readers, each hinted on a different method of the same class.
    const second = try tree.index.addUnit(
        "src/main/java/demo/Second.java",
        .java,
        "package demo;\n\nclass Second {\n    void run() { Util.keep(); }\n}\n",
    );
    try tree.hint(tree.reader, "Util", "make");
    try tree.hint(second, "Util", "keep");

    // A declared supertype can hide a static method of any name, so every
    // reader of the class is owed a re-read, not only the ones whose own
    // method aspect moved.
    try testing.expectEqual(@as(usize, 2), try tree.editProvider(
        "package demo;\n\nclass Util extends Absent {\n    public static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    // And removing it again makes both eligible once more.
    try testing.expectEqual(@as(usize, 2), try tree.editProvider(
        "package demo;\n\nclass Util {\n    public static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));
}

test "a unit that reads nothing is not reached, and a stale hint costs a pass and no claim" {
    var tree = try MemberTree.init();
    defer tree.deinit();

    // The sibling declares a class in the same package and reads nothing of the
    // provider, so it is hinted on a pair it never asks about: a hint that has
    // gone stale, which the channel is allowed to hold and must survive.
    try tree.hint(tree.sibling, "Util", "make");

    var before = try tree.index.publish();
    const before_calls = before.countRelationships(.{ .kind = .calls, .resolution = .fact });
    before.deinit();

    // Two units are re-read for one method's access change: the reader that
    // asked about the pair, and the stale hint. The importer, which the package
    // channel would have reached, is not among them.
    try testing.expectEqual(@as(usize, 2), try tree.editProvider(
        "package demo;\n\nclass Util {\n    protected static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    ));

    var after = try tree.index.publish();
    defer after.deinit();
    const run = definitionIn(&after, "src/main/java/demo/Reader.java", "Reader", "run").?;
    // The reader's answer changed, because `protected` is outside the covered
    // access; the stale hint's unit says exactly what it said before, so the
    // only fact lost is the caller's.
    try testing.expectEqual(before_calls - 1, after.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .resolution = .fact,
    }));
    try expectExplanation(try staticCallFrom(&after, run, "Util.make()"), "access");
    try testing.expectEqual(@as(usize, 0), after.countApproximateAssertions());
}

test "deciding a static call costs the invoked name's candidates, not the repository" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "src/main/java/demo/Util.java",
        .java,
        "package demo;\n\nclass Util {\n    public static String make() { return null; }\n" ++
            "    public static String keep() { return null; }\n}\n",
    );
    const caller = try index.addUnit(
        "src/main/java/demo/Caller.java",
        .java,
        "package demo;\n\nclass Caller {\n    void run() { Util.make(); }\n}\n",
    );

    const Measure = struct {
        fn candidates(ix: *semidx.Index, unit: model.SourceUnitId, source: []const u8) !usize {
            semidx.frontends.java.work.reset();
            _ = try ix.applyEdit(unit, source);
            return semidx.frontends.java.work.method_candidates;
        }
    };

    const alone = try Measure.candidates(
        &index,
        caller,
        "package demo;\n\nclass Caller {\n    void run() { Util.make(); } // once\n}\n",
    );
    // One invocation, one candidate: the methods named `make` in the class the
    // receiver names. Not the class's other methods, and not the package's.
    try testing.expectEqual(@as(usize, 1), alone);

    // Twenty more classes in the same package and the same source root, each
    // declaring a method of the same name — every one of them a candidate a
    // repository-wide lookup would have to touch and reject.
    var extra: usize = 0;
    while (extra < 20) : (extra += 1) {
        const path = try std.fmt.allocPrint(
            testing.allocator,
            "src/main/java/demo/Filler{d}.java",
            .{extra},
        );
        defer testing.allocator.free(path);
        const source = try std.fmt.allocPrint(
            testing.allocator,
            "package demo;\n\nclass Filler{d} {{\n    public static String make() {{ return null; }}\n" ++
                "    public static String keep() {{ return null; }}\n}}\n",
            .{extra},
        );
        defer testing.allocator.free(source);
        _ = try index.addUnit(path, .java, source);
    }

    const crowded = try Measure.candidates(
        &index,
        caller,
        "package demo;\n\nclass Caller {\n    void run() { Util.make(); } // twice\n}\n",
    );
    try testing.expectEqual(alone, crowded);

    // And the answer did not change either: the crowd is invisible to it.
    var snapshot = try index.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = definitionIn(&snapshot, "src/main/java/demo/Caller.java", "Caller", "run").?.id,
        .target = definitionIn(&snapshot, "src/main/java/demo/Util.java", "Util", "make").?.id,
        .resolution = .fact,
    }));
}

test "the write path and the java frontend report the work they do" {
    semidx.work.reset();
    semidx.frontends.java.work.reset();

    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    const provider = try index.addUnit(
        "demo/Helper.java",
        .java,
        "package demo;\n\nclass Helper {\n    public static String make() { return null; }\n}\n",
    );
    _ = try index.addUnit(
        "demo/Caller.java",
        .java,
        "package demo;\n\nclass Caller {\n    Helper helper;\n    void run() { Helper.make(); local(); }\n" ++
            "    void local() {}\n}\n",
    );

    // Deciding an invocation examines the candidates the frontend has, and
    // today they are the analyzed unit's own methods. The bound is the claim;
    // the exact number is Stage 3 and Stage 5's to tighten.
    const candidates = semidx.frontends.java.work.method_candidates;
    try testing.expect(candidates > 0);
    try testing.expect(candidates <= 4);

    // The field type is read across units, so the caller says what it read.
    try testing.expectEqual(@as(usize, 1), index.graph.dependencies.count());

    // Editing the provider reaches the caller through that declaration, one
    // round along the chain, and nothing runs out of budget.
    semidx.work.reset();
    _ = try index.applyEdit(
        provider,
        "package demo;\n\nclass Helper {\n    public static String make() { return null; }\n    void extra() {}\n}\n",
    );
    try testing.expectEqual(@as(usize, 1), semidx.work.upkeep_reanalyses);
    try testing.expectEqual(@as(u32, 2), semidx.work.propagation_rounds);
    try testing.expect(!semidx.work.propagation_exhausted);
}

// -- Plan 004: Zig fixture coverage -----------------------------------------

const zig_path = "zig/greeter.zig";

const ZigFixture = struct {
    index: semidx.Index,
    unit: model.SourceUnitId,

    fn init(gpa: std.mem.Allocator) !ZigFixture {
        var index = try semidx.Index.init(gpa, build_options.fixtures_dir);
        errdefer index.deinit();
        const source = try loadFixture(gpa, zig_path);
        defer gpa.free(source);
        const unit = try index.addUnit(zig_path, .zig, source);
        return .{ .index = index, .unit = unit };
    }

    fn deinit(self: *ZigFixture) void {
        self.index.deinit();
        self.* = undefined;
    }

    fn edit(self: *ZigFixture, relative: []const u8) !semidx.reconcile.Outcome {
        const gpa = self.index.graph.gpa;
        const source = try loadFixture(gpa, relative);
        defer gpa.free(source);
        return self.index.applyEdit(self.unit, source);
    }
};

fn hasDiagnosticContaining(snapshot: *const semidx.Snapshot, kind: model.DiagnosticKind, fragment: []const u8) bool {
    for (snapshot.diagnostics) |diagnostic| {
        if (diagnostic.kind != kind) continue;
        if (std.mem.indexOf(u8, diagnostic.message, fragment) != null) return true;
    }
    return false;
}

/// The one current definition named `name` inside `container` in the Zig
/// fixture.
fn zigMember(snapshot: *const semidx.Snapshot, container: []const u8, name: []const u8) ?model.Entity {
    var found = snapshot.entitiesMatching(.{ .kind = .definition, .path = zig_path, .name = name });
    while (found.next()) |entity| {
        const path = entity.identity.container_path;
        if (path.len == 1 and std.mem.eql(u8, path[0], container)) return entity;
    }
    return null;
}

test "the zig fixture yields its top-level functions and containers as definitions" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.current,
        snapshot.unitAnalysis(fixture.unit).?,
    );

    const greeter = snapshot.findDefinition(zig_path, "Greeter").?;
    const mood = snapshot.findDefinition(zig_path, "Mood").?;
    const greeting = snapshot.findDefinition(zig_path, "greeting").?;
    const greet = snapshot.findDefinition(zig_path, "greet").?;
    const announce = snapshot.findDefinition(zig_path, "announce").?;

    try testing.expectEqualStrings("container", greeter.identity.role);
    try testing.expectEqualStrings("struct", greeter.extension.get("zig.container").?);
    try testing.expectEqualStrings("enum", mood.extension.get("zig.container").?);
    for ([_]model.Entity{ greeting, greet, announce }) |function| {
        try testing.expectEqualStrings("function", function.identity.role);
        try testing.expectEqualStrings("function", function.extension.get("zig.construct").?);
    }
    for ([_]model.Entity{ greeter, mood, greeting, greet, announce }) |definition| {
        try testing.expectEqual(model.EntityKind.definition, definition.kind);
        try testing.expectEqual(model.Language.zig, definition.identity.language.?);
        try testing.expectEqualStrings("zig", definition.extension.namespace);
        try testing.expectEqual(@as(usize, 0), definition.identity.container_path.len);
    }
    // The direct member function of `Greeter` is a sixth definition.
    try testing.expectEqual(@as(usize, 6), snapshot.countEntities(.{ .kind = .definition }));

    // Ingestion says the repository contains the file; the frontend says the
    // file introduces each covered declaration, as a fact of its own.
    const file = snapshot.findEntity(.{ .kind = .file, .path = zig_path }).?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .contains, .target = file.id }));
    try testing.expectEqual(@as(usize, 5), snapshot.countRelationships(.{
        .kind = .defines,
        .source = file.id,
        .resolution = .fact,
    }));
    try testing.expect(snapshot.countAssertions(.{ .producer = "frontend.zig", .resolution = .fact }) >= 10);

    // The `name` field, the import, the constant, and the test are not
    // definitions, and they are reported instead of looking absent.
    for ([_][]const u8{ "name", "std", "limit" }) |name| {
        try testing.expect(snapshot.findDefinition(zig_path, name) == null);
    }
    try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, "2 top-level `variable_declaration`"));
    try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, "`test_declaration`"));
    try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, "`container_field` declared inside a top-level container"));
    try testing.expect(!hasDiagnosticContaining(&snapshot, .unsupported_construct, "`function_declaration` declared inside a top-level container"));

    // The `greet` member of `Greeter` is a definition of its own, introduced by
    // the container rather than by the file, and distinct from top-level `greet`.
    try testing.expectEqual(@as(usize, 2), snapshot.countEntities(.{ .kind = .definition, .name = "greet" }));
    const member = zigMember(&snapshot, "Greeter", "greet").?;
    try testing.expect(member.id != greet.id);
    try testing.expectEqualStrings("function", member.identity.role);
    try testing.expectEqualStrings("function", member.extension.get("zig.construct").?);
    try testing.expectEqualStrings("container_member", member.extension.get("zig.placement").?);
    try testing.expect(greet.extension.get("zig.placement") == null);
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .defines,
        .source = greeter.id,
        .target = member.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .defines, .source = file.id, .target = member.id }));
    // Its body is analyzed like any covered function's, and holds no call.
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .source = member.id }));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
}

test "a zig body edit preserves every definition id" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(zig_path, "greeting").?;
    const announce_before = before.findDefinition(zig_path, "announce").?;

    const outcome = try fixture.edit("zig/edits/01_body_edit.zig");
    try testing.expect(outcome.applied);
    try testing.expectEqual(@as(usize, 6), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.removed);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greeting_before.id, after.findDefinition(zig_path, "greeting").?.id);
    try testing.expectEqual(announce_before.id, after.findDefinition(zig_path, "announce").?.id);
    try testing.expect(before.revision < after.revision);
}

test "an added zig definition leaves the others untouched" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(zig_path, "greet").?;

    const outcome = try fixture.edit("zig/edits/02_added_definition.zig");
    try testing.expectEqual(@as(usize, 6), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.lost);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet_before.id, after.findDefinition(zig_path, "greet").?.id);
    const farewell = after.findDefinition(zig_path, "farewell").?;
    try testing.expectEqual(
        model.IdentityEventKind.created,
        after.identityEventFor(farewell.id, outcome.revision).?.kind,
    );
}

test "a renamed zig definition is reported as identity loss with its replacement" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(zig_path, "greeting").?;
    const greet_before = before.findDefinition(zig_path, "greet").?;

    const outcome = try fixture.edit("zig/edits/03_renamed_definition.zig");
    try testing.expectEqual(@as(usize, 1), outcome.lost);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 5), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.removed);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greet_before.id, after.findDefinition(zig_path, "greet").?.id);

    const event = after.identityEventFor(greeting_before.id, outcome.revision).?;
    try testing.expectEqual(model.IdentityEventKind.lost, event.kind);
    const salutation = after.findDefinition(zig_path, "salutation").?;
    try testing.expectEqual(salutation.id, event.replacement.?);
    try testing.expect(after.entityById(greeting_before.id) == null);
}

test "editing the zig fixture into unparsable source stops its facts being current" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(zig_path, "greet").?;

    const outcome = try fixture.edit("zig/edits/05_unparsable.zig");
    try testing.expect(!outcome.applied);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(
        semidx.core.graph.UnitAnalysis.stale,
        after.unitAnalysis(fixture.unit).?,
    );
    try testing.expectEqual(@as(usize, 1), after.countDiagnostics(.analysis_failed));
    try testing.expect(after.findDefinition(zig_path, "greet") == null);
    try testing.expectEqual(greet_before.id, after.findEntity(.{
        .kind = .definition,
        .path = zig_path,
        .name = "greet",
        .freshness = .stale,
    }).?.id);

    // Nothing was deleted, so repairing the source restores the same entities.
    const repaired = try fixture.edit("zig/edits/01_body_edit.zig");
    try testing.expect(repaired.applied);
    try testing.expectEqual(@as(usize, 6), repaired.preserved);
    try testing.expectEqual(@as(usize, 0), repaired.created);

    var repaired_snapshot = try fixture.index.publish();
    defer repaired_snapshot.deinit();
    try testing.expectEqual(greet_before.id, repaired_snapshot.findDefinition(zig_path, "greet").?.id);
    try testing.expectEqual(@as(usize, 0), repaired_snapshot.countDiagnostics(.analysis_failed));
}

test "a zig member body edit preserves the member's identity" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const member_before = zigMember(&before, "Greeter", "greet").?;

    const outcome = try fixture.edit("zig/edits/07_member_body_edit.zig");
    try testing.expect(outcome.applied);
    try testing.expectEqual(@as(usize, 6), outcome.preserved);
    try testing.expectEqual(@as(usize, 0), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.lost);
    try testing.expectEqual(@as(usize, 0), outcome.removed);

    var after = try fixture.index.publish();
    defer after.deinit();
    const member_after = zigMember(&after, "Greeter", "greet").?;
    try testing.expectEqual(member_before.id, member_after.id);
    try testing.expectEqual(model.IdentityEventKind.preserved, after.identityEventFor(member_before.id, outcome.revision).?.kind);
}

test "a renamed zig member is reported as identity loss with its replacement" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const member_before = zigMember(&before, "Greeter", "greet").?;
    const greet_before = before.findDefinition(zig_path, "greet").?;

    const outcome = try fixture.edit("zig/edits/08_member_renamed.zig");
    try testing.expectEqual(@as(usize, 5), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.lost);
    try testing.expectEqual(@as(usize, 1), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.removed);

    var after = try fixture.index.publish();
    defer after.deinit();
    const welcome = zigMember(&after, "Greeter", "welcome").?;
    const event = after.identityEventFor(member_before.id, outcome.revision).?;
    try testing.expectEqual(model.IdentityEventKind.lost, event.kind);
    try testing.expectEqual(welcome.id, event.replacement.?);
    // The top-level function of the member's old name is not its replacement.
    try testing.expectEqual(greet_before.id, after.findDefinition(zig_path, "greet").?.id);
    try testing.expect(zigMember(&after, "Greeter", "greet") == null);
}

test "renaming a zig container makes its member's identity loss observable" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const container_before = before.findDefinition(zig_path, "Greeter").?;
    const member_before = zigMember(&before, "Greeter", "greet").?;

    const outcome = try fixture.edit("zig/edits/09_container_renamed.zig");
    try testing.expectEqual(@as(usize, 4), outcome.preserved);
    try testing.expectEqual(@as(usize, 2), outcome.lost);
    try testing.expectEqual(@as(usize, 2), outcome.created);
    try testing.expectEqual(@as(usize, 0), outcome.removed);

    var after = try fixture.index.publish();
    defer after.deinit();
    const welcomer = after.findDefinition(zig_path, "Welcomer").?;
    const member_after = zigMember(&after, "Welcomer", "greet").?;
    try testing.expectEqual(welcomer.id, after.identityEventFor(container_before.id, outcome.revision).?.replacement.?);
    const event = after.identityEventFor(member_before.id, outcome.revision).?;
    try testing.expectEqual(model.IdentityEventKind.lost, event.kind);
    try testing.expectEqual(member_after.id, event.replacement.?);
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{ .kind = .defines, .source = welcomer.id, .target = member_after.id }));
}

test "same-unit zig calls are current facts and every other callee stays unresolved" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var snapshot = try fixture.index.publish();
    defer snapshot.deinit();

    const greeting = snapshot.findDefinition(zig_path, "greeting").?;
    const greet = snapshot.findDefinition(zig_path, "greet").?;
    const announce = snapshot.findDefinition(zig_path, "announce").?;

    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = greet.id,
        .target = greeting.id,
        .resolution = .fact,
    }));
    // `greet()` inside the print arguments is the top-level function.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = announce.id,
        .target = greet.id,
        .resolution = .fact,
    }));

    // `greeter.greet()` names the container member, not the top-level `greet`,
    // and nothing here resolves members, so it is not retargeted to either.
    for ([_][]const u8{ "print", "greet", "report" }) |designator| {
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .kind = .calls,
            .source = announce.id,
            .designator = designator,
            .resolution = .unresolved,
        }));
    }
    try testing.expectEqual(@as(usize, 4), snapshot.countRelationships(.{ .source = announce.id, .kind = .calls }));
    try testing.expectEqual(@as(usize, 4), snapshot.countRelationships(.{ .source = announce.id, .reference_query = true }));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .source = announce.id, .kind = .references }));

    // The call facts carry a range and the Zig producer, and the call inside
    // the test block produced nothing.
    var facts = snapshot.relationships(.{ .kind = .calls, .resolution = .fact });
    var fact_count: usize = 0;
    while (facts.next()) |fact| : (fact_count += 1) {
        try testing.expectEqualStrings("frontend.zig", fact.producer.name);
        const evidence = fact.evidence.?;
        try testing.expectEqual(fixture.unit, evidence.unit);
        try testing.expect(evidence.range.end_byte > evidence.range.start_byte);
    }
    try testing.expectEqual(@as(usize, 2), fact_count);
    try testing.expectEqual(@as(usize, 5), snapshot.countRelationships(.{ .kind = .calls }));
}

test "a zig callee body edit keeps its callers' facts current" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(zig_path, "greeting").?;
    const greet_before = before.findDefinition(zig_path, "greet").?;

    _ = try fixture.edit("zig/edits/01_body_edit.zig");

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(greeting_before.id, after.findDefinition(zig_path, "greeting").?.id);
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = greet_before.id,
        .target = greeting_before.id,
        .resolution = .fact,
        .freshness = .current,
    }));
    try testing.expectEqual(@as(usize, 0), after.countAssertions(.{ .freshness = .stale }));
}

test "renaming a zig callee alone leaves its call unresolved rather than retargeted" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greeting_before = before.findDefinition(zig_path, "greeting").?;
    const greet_before = before.findDefinition(zig_path, "greet").?;

    const outcome = try fixture.edit("zig/edits/06_callee_renamed.zig");
    try testing.expectEqual(@as(usize, 1), outcome.lost);
    try testing.expectEqual(@as(usize, 1), outcome.created);

    var after = try fixture.index.publish();
    defer after.deinit();
    const salutation = after.findDefinition(zig_path, "salutation").?;
    try testing.expectEqual(salutation.id, after.identityEventFor(greeting_before.id, outcome.revision).?.replacement.?);

    // `greet` still says `greeting()`, which no longer names anything.
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .kind = .calls, .source = greet_before.id, .target = salutation.id }));
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = greet_before.id,
        .designator = "greeting",
        .resolution = .unresolved,
    }));
}

test "renaming a zig callee together with its call follows the replacement" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const greet_before = before.findDefinition(zig_path, "greet").?;

    _ = try fixture.edit("zig/edits/03_renamed_definition.zig");

    var after = try fixture.index.publish();
    defer after.deinit();
    const salutation = after.findDefinition(zig_path, "salutation").?;
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = greet_before.id,
        .target = salutation.id,
        .resolution = .fact,
    }));
}

test "a zig call moves from unresolved to resolved when its target appears" {
    var fixture = try ZigFixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const announce_before = before.findDefinition(zig_path, "announce").?;

    const outcome = try fixture.edit("zig/edits/04_reference_resolved.zig");
    try testing.expectEqual(@as(usize, 6), outcome.preserved);
    try testing.expectEqual(@as(usize, 1), outcome.created);

    var after = try fixture.index.publish();
    defer after.deinit();
    const report = after.findDefinition(zig_path, "report").?;
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = announce_before.id,
        .target = report.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), after.countRelationships(.{
        .kind = .calls,
        .source = announce_before.id,
        .designator = "report",
    }));
}

test "adding a zig unit leaves java and clojure analysis unchanged" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();

    var before = try fixture.index.publish();
    defer before.deinit();
    const java_assertions = before.countAssertions(.{ .producer = "frontend.java" });
    const clojure_assertions = before.countAssertions(.{ .producer = "frontend.clojure" });

    const source = try loadFixture(testing.allocator, zig_path);
    defer testing.allocator.free(source);
    _ = try fixture.index.addUnit(zig_path, .zig, source);

    var after = try fixture.index.publish();
    defer after.deinit();
    try testing.expectEqual(java_assertions, after.countAssertions(.{ .producer = "frontend.java" }));
    try testing.expectEqual(clojure_assertions, after.countAssertions(.{ .producer = "frontend.clojure" }));
    try testing.expectEqual(@as(usize, 8 + 6), after.countEntities(.{ .kind = .definition }));
    // A Java or Clojure call named `greet` did not become a Zig fact, or the
    // other way round: every call fact stays inside its own language's unit.
    var facts = after.relationships(.{ .kind = .calls, .resolution = .fact });
    while (facts.next()) |fact| {
        const target = after.entityById(fact.claim.relationship.target.entity).?;
        const evidence = fact.evidence.?;
        try testing.expectEqual(evidence.unit, target.evidence.?.unit);
    }
}

// -- Plan 006: Zig local imports ----------------------------------------------

const imports_dir = "zig/imports/";

/// Copies the local-import fixture units into a scannable tree, at the same
/// root-relative paths they have under the fixtures directory.
fn writeImportFixtures(tree: *Tree) !void {
    const gpa = testing.allocator;
    for ([_][]const u8{ "wire.zig", "session.zig", "support/util.zig" }) |name| {
        const path = try std.mem.concat(gpa, u8, &.{ imports_dir, name });
        defer gpa.free(path);
        const source = try loadFixture(gpa, path);
        defer gpa.free(source);
        try tree.write(path, source);
    }
}

/// Whether `dependent` currently declares a dependency on `provider`.
fn dependsOn(index: *semidx.Index, dependent: []const u8, provider: []const u8) bool {
    const from = index.graph.unitByPath(dependent) orelse return false;
    const to = index.graph.unitByPath(provider) orelse return false;
    for (index.graph.dependencies.declarations.items) |declaration| {
        if (declaration.dependent == from and declaration.provider == to) return true;
    }
    return false;
}

fn declaredDependencies(index: *semidx.Index, dependent: []const u8) usize {
    const from = index.graph.unitByPath(dependent) orelse return 0;
    var count: usize = 0;
    for (index.graph.dependencies.declarations.items) |declaration| {
        if (declaration.dependent == from) count += 1;
    }
    return count;
}

test "the local-import fixtures depend on exactly the units their established aliases name" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try writeImportFixtures(&tree);
    const outcome = try tree.rescan();
    try testing.expectEqual(@as(usize, 3), outcome.added);

    const session = imports_dir ++ "session.zig";
    const util = imports_dir ++ "support/util.zig";
    const wire = imports_dir ++ "wire.zig";
    try testing.expect(dependsOn(&tree.index, session, wire));
    try testing.expect(dependsOn(&tree.index, session, util));
    try testing.expect(dependsOn(&tree.index, util, session));
    try testing.expectEqual(@as(usize, 2), declaredDependencies(&tree.index, session));
    try testing.expectEqual(@as(usize, 1), declaredDependencies(&tree.index, util));
    try testing.expectEqual(@as(usize, 0), declaredDependencies(&tree.index, wire));

    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    for ([_][]const u8{
        "`const outside = @import(\"../../../outside.zig\")` establishes no local import alias: the path escapes the indexed root",
        "`const upper = @import(\"Wire.zig\")` establishes no local import alias: no indexed Zig source unit has the path `zig/imports/Wire.zig`",
        "`const absent = @import(\"absent.zig\")` establishes no local import alias: no indexed Zig source unit has the path `zig/imports/absent.zig`",
        "`const twin = @import(\"wire.zig\")` establishes no local import alias: the unit's top level declares this name more than once",
        "`const twin = @import(\"support/util.zig\")` establishes no local import alias: the unit's top level declares this name more than once",
    }) |message| {
        try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, message));
    }
    try testing.expect(!hasDiagnosticContaining(&snapshot, .unsupported_construct, "`const std = @import"));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    // No import is a graph relationship: only containment, definition, and
    // calls come out of these units.
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .references }));
}

const importer_zig =
    \\const provider = @import("../b/provider.zig");
    \\pub fn run() void {
    \\    provider.go();
    \\}
    \\
;
const provider_zig = "pub fn go() void {}\n";

test "a zig importer scanned before its provider depends on it after the same scan" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    // Units are analyzed in path order, so the importer is read while its
    // provider is registered but not yet analyzed, and read again once it is.
    try tree.write("a/importer.zig", importer_zig);
    try tree.write("b/provider.zig", provider_zig);
    try tree.write("c/unrelated.zig", "pub fn idle() void {}\n");
    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 3), first.added);
    try testing.expectEqual(@as(usize, 1), first.invalidated);
    try testing.expect(dependsOn(&tree.index, "a/importer.zig", "b/provider.zig"));

    // A provider edit reaches the importer and nothing else.
    try tree.write("b/provider.zig", "pub fn go() void {\n    return;\n}\n");
    const edited = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), edited.changed);
    try testing.expectEqual(@as(usize, 1), edited.invalidated);
    try testing.expectEqual(@as(usize, 2), edited.analyzed);
}

test "a zig provider scanned before its importer costs no second read" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("a/provider.zig", provider_zig);
    try tree.write("b/importer.zig",
        \\const provider = @import("../a/provider.zig");
        \\pub fn run() void {}
        \\
    );
    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 0), first.invalidated);
    try testing.expect(dependsOn(&tree.index, "b/importer.zig", "a/provider.zig"));
}

test "moving or removing a zig provider reanalyzes its importer" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("a/importer.zig", importer_zig);
    try tree.write("b/provider.zig", provider_zig);
    _ = try tree.rescan();

    // The provider's contents are unchanged, so it is not reanalyzed; the
    // importer found it by the path it no longer has.
    try tree.move("b/provider.zig", "b/moved.zig");
    const moved = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), moved.renamed);
    try testing.expectEqual(@as(usize, 1), moved.invalidated);
    try testing.expectEqual(@as(usize, 1), moved.analyzed);
    try testing.expectEqual(@as(usize, 0), declaredDependencies(&tree.index, "a/importer.zig"));
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, "no indexed Zig source unit has the path `b/provider.zig`"));
    }

    // Moved back, a later edit of the importer finds it again; removal then
    // withdraws the dependency by reanalyzing the importer.
    try tree.move("b/moved.zig", "b/provider.zig");
    try tree.write("a/importer.zig", importer_zig ++ "\n");
    _ = try tree.rescan();
    try testing.expect(dependsOn(&tree.index, "a/importer.zig", "b/provider.zig"));
    try tree.remove("b/provider.zig");
    const removed = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), removed.removed);
    try testing.expectEqual(@as(usize, 1), removed.invalidated);
    try testing.expectEqual(@as(usize, 0), declaredDependencies(&tree.index, "a/importer.zig"));
}

test "a zig provider added after its importer is not noticed until the importer is reanalyzed" {
    // The named residual risk of Plan 006: a missing import path is read as
    // no unit, which declares nothing, so adding the unit later reaches no one.
    // The importer's calls stay unresolved; nothing false is claimed.
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("a/importer.zig", importer_zig);
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 0), declaredDependencies(&tree.index, "a/importer.zig"));

    try tree.write("b/provider.zig", provider_zig);
    const added = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), added.added);
    try testing.expectEqual(@as(usize, 0), added.invalidated);
    try testing.expectEqual(@as(usize, 0), declaredDependencies(&tree.index, "a/importer.zig"));

    // Compare the call itself across the two histories at identical final bytes.
    {
        var incremental = try tree.index.publish();
        defer incremental.deinit();
        const run = incremental.findDefinition("a/importer.zig", "run").?;
        try expectUnresolvedCall(&incremental, run, .{ .qualifier = "provider", .name = "go" }, "no indexed Zig source unit");
        try testing.expectEqual(@as(usize, 0), incremental.countRelationships(.{ .kind = .calls, .source = run.id, .resolution = .fact }));

        var clean = try Tree.init(testing.allocator);
        defer clean.deinit();
        try clean.write("a/importer.zig", importer_zig);
        try clean.write("b/provider.zig", provider_zig);
        _ = try clean.rescan();
        var fresh = try clean.index.publish();
        defer fresh.deinit();
        const fresh_run = fresh.findDefinition("a/importer.zig", "run").?;
        const fresh_go = fresh.findDefinition("b/provider.zig", "go").?;
        try testing.expectEqual(@as(usize, 1), callFacts(&fresh, fresh_run, fresh_go));
    }

    try tree.write("a/importer.zig", importer_zig ++ "\n");
    _ = try tree.rescan();
    try testing.expect(dependsOn(&tree.index, "a/importer.zig", "b/provider.zig"));
}

const session_path = imports_dir ++ "session.zig";
const wire_path = imports_dir ++ "wire.zig";
const util_path = imports_dir ++ "support/util.zig";

/// The one current definition named `name` in the unit at `path`, directly in
/// `container` when one is given and at the top level otherwise.
fn definitionIn(snapshot: *const semidx.Snapshot, path: []const u8, container: ?[]const u8, name: []const u8) ?model.Entity {
    var found = snapshot.entitiesMatching(.{ .kind = .definition, .path = path, .name = name });
    while (found.next()) |entity| {
        const containers = entity.identity.container_path;
        if (container) |expected| {
            if (containers.len == 1 and std.mem.eql(u8, containers[0], expected)) return entity;
        } else if (containers.len == 0) {
            return entity;
        }
    }
    return null;
}

fn callFacts(snapshot: *const semidx.Snapshot, from: model.Entity, to: model.Entity) usize {
    return snapshot.countRelationships(.{ .kind = .calls, .source = from.id, .target = to.id, .resolution = .fact });
}

/// `designator` is what the frontend must have recorded: the name the callee
/// names, and the scope in front of it where the frontend established one. The
/// query is anchored on the name, because that is what the index is keyed on,
/// and the qualifier is then checked against what the claim carries.
fn expectUnresolvedCall(snapshot: *const semidx.Snapshot, from: model.Entity, designator: model.Designator, fragment: []const u8) !void {
    // One name can be written through several scopes in one function, so the
    // bucket is walked for the claim that carries this qualifier rather than
    // taking the first claim of that name.
    var calls = snapshot.relationships(.{ .kind = .calls, .source = from.id, .designator = designator.name });
    const call = while (calls.next()) |candidate| {
        if (designator.eql(candidate.claim.relationship.target.designator)) break candidate;
    } else {
        std.debug.print("no current call `{s}/{s}` from `{s}`\n", .{
            designator.qualifier orelse "-",
            designator.name,
            from.identity.name.?,
        });
        return error.TestExpectedCall;
    };
    try testing.expect(!call.resolution.isFact());
    const explanation = call.resolution.unresolved.explanation;
    if (std.mem.indexOf(u8, explanation, fragment) == null) {
        std.debug.print("call `{s}`: expected \"{s}\" in \"{s}\"\n", .{ designator.name, fragment, explanation });
        return error.TestUnexpectedExplanation;
    }
}

test "exact local-import calls are cross-unit facts and every other qualified call stays unresolved" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try writeImportFixtures(&tree);
    _ = try tree.rescan();

    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    const run = definitionIn(&snapshot, session_path, null, "run").?;
    const shadowed = definitionIn(&snapshot, session_path, null, "shadowed").?;
    const helper = definitionIn(&snapshot, session_path, null, "helper").?;
    const send = definitionIn(&snapshot, session_path, "Session", "send").?;
    const flush = definitionIn(&snapshot, session_path, "Session", "flush").?;
    const write_string = definitionIn(&snapshot, wire_path, null, "writeString").?;
    const clean = definitionIn(&snapshot, util_path, null, "clean").?;

    try testing.expectEqual(@as(usize, 1), callFacts(&snapshot, run, write_string));
    try testing.expectEqual(@as(usize, 1), callFacts(&snapshot, run, clean));
    try testing.expectEqual(@as(usize, 1), callFacts(&snapshot, clean, run));
    try testing.expectEqual(@as(usize, 1), callFacts(&snapshot, send, write_string));
    try testing.expectEqual(@as(usize, 1), callFacts(&snapshot, flush, helper));
    try testing.expectEqual(@as(usize, 5), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));

    // A cross-unit fact carries the Zig producer, a current freshness, the
    // caller's own evidence, and a dependency on the unit it reached into.
    var facts = snapshot.relationships(.{ .kind = .calls, .target = write_string.id });
    var fact_count: usize = 0;
    while (facts.next()) |fact| : (fact_count += 1) {
        try testing.expect(fact.resolution.isFact());
        try testing.expectEqualStrings("frontend.zig", fact.producer.name);
        try testing.expectEqual(model.Freshness.current, snapshot.assertionFreshness(fact));
        const evidence = fact.evidence.?;
        try testing.expectEqual(snapshot.unitByPath(session_path).?.id, evidence.unit);
        try testing.expectEqualStrings("wire.writeString", evidence.text);
    }
    // Each resolved occurrence answers an all-references query once.
    try testing.expectEqual(@as(usize, 2), fact_count);
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{ .target = write_string.id, .reference_query = true }));
    try testing.expect(dependsOn(&tree.index, session_path, wire_path));

    try expectUnresolvedCall(&snapshot, send, .{ .name = "flush" }, "qualifier is a parameter or local binding");
    try expectUnresolvedCall(&snapshot, flush, .{ .name = "reset" }, "enclosing container declares a member");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "hidden", .qualifier = "wire" }, "no current top-level `pub fn`");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "twice", .qualifier = "wire" }, "no current top-level `pub fn`");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "flushAll", .qualifier = "wire" }, "no current top-level `pub fn`");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "encode", .qualifier = "wire.Frame" }, "not a bare name or a name qualified by a local import alias");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "print", .qualifier = "std.debug" }, "not a bare name or a name qualified by a local import alias");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "run", .qualifier = "outside" }, "the path escapes the indexed root");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "run", .qualifier = "upper" }, "no indexed Zig source unit has the path `zig/imports/Wire.zig`");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "run", .qualifier = "absent" }, "no indexed Zig source unit has the path `zig/imports/absent.zig`");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "run", .qualifier = "twin" }, "declares this name more than once");
    try expectUnresolvedCall(&snapshot, run, .{ .name = "writeString" }, "not a top-level `@import` alias");
    try expectUnresolvedCall(&snapshot, shadowed, .{ .name = "writeString" }, "qualifier is a parameter or local binding");

    // Calls in the nested container's member are not recorded, and the
    // nested container is reported instead.
    try testing.expect(definitionIn(&snapshot, session_path, "Nested", "deep") == null);
    try testing.expect(hasDiagnosticContaining(&snapshot, .unsupported_construct, "`variable_declaration` declared inside a top-level container"));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "provider edits update local-import calls without editing the importer" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try writeImportFixtures(&tree);
    const greeter = try loadFixture(testing.allocator, zig_path);
    defer testing.allocator.free(greeter);
    try tree.write(zig_path, greeter);
    _ = try tree.rescan();

    var before = try tree.index.publish();
    defer before.deinit();
    const run = definitionIn(&before, session_path, null, "run").?;
    const send = definitionIn(&before, session_path, "Session", "send").?;
    const write_string = definitionIn(&before, wire_path, null, "writeString").?;

    // A body edit keeps the target's identity and the facts reaching it. The
    // importer and, through the coarse dependency on it, `util.zig` are read
    // again; the unrelated unit is not.
    try writeFixtureInto(&tree, "wire_01_body_edit.zig");
    const body_edit = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), body_edit.changed);
    try testing.expectEqual(@as(usize, 2), body_edit.invalidated);
    try testing.expectEqual(@as(usize, 3), body_edit.analyzed);
    {
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expectEqual(write_string.id, definitionIn(&after, wire_path, null, "writeString").?.id);
        try testing.expectEqual(@as(usize, 1), callFacts(&after, run, write_string));
        try testing.expectEqual(@as(usize, 1), callFacts(&after, send, write_string));
    }

    // An export the importer already calls appears: the call becomes a fact.
    try writeFixtureInto(&tree, "wire_02_added_export.zig");
    _ = try tree.rescan();
    {
        var after = try tree.index.publish();
        defer after.deinit();
        const flush_all = definitionIn(&after, wire_path, null, "flushAll").?;
        try testing.expectEqual(@as(usize, 1), callFacts(&after, run, flush_all));
    }

    // Renamed: identity is lost, and no current fact names the lost entity.
    try writeFixtureInto(&tree, "wire_03_renamed_export.zig");
    _ = try tree.rescan();
    {
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expect(after.entityById(write_string.id) == null);
        try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .target = write_string.id }));
        try expectUnresolvedCall(&after, run, .{ .name = "writeString", .qualifier = "wire" }, "no current top-level `pub fn`");
        try expectUnresolvedCall(&after, send, .{ .name = "writeString", .qualifier = "wire" }, "no current top-level `pub fn`");
    }

    // No longer `pub`: not exported, so not a target.
    try writeFixtureInto(&tree, "wire_04_export_made_private.zig");
    _ = try tree.rescan();
    {
        var after = try tree.index.publish();
        defer after.deinit();
        const private = definitionIn(&after, wire_path, null, "writeString").?;
        try testing.expect(private.extension.get("zig.export") == null);
        try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .kind = .calls, .target = private.id }));
        try expectUnresolvedCall(&after, run, .{ .name = "writeString", .qualifier = "wire" }, "no current top-level `pub fn`");
    }

    // Back to the original, then broken: a provider whose analysis is not
    // current offers no target, and its stale definitions are not called.
    try writeFixtureInto(&tree, "../wire.zig");
    _ = try tree.rescan();
    const restored = blk: {
        var after = try tree.index.publish();
        defer after.deinit();
        const restored = definitionIn(&after, wire_path, null, "writeString").?;
        try testing.expectEqual(@as(usize, 1), callFacts(&after, run, restored));
        break :blk restored;
    };
    try tree.write(wire_path, "pub fn writeString( usize {\n");
    const broken = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), broken.changed);
    try testing.expectEqual(@as(usize, 2), broken.invalidated);
    {
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expectEqual(semidx.core.graph.UnitAnalysis.stale, after.unitByPath(wire_path).?.analysis());
        try expectUnresolvedCall(&after, run, .{ .name = "writeString", .qualifier = "wire" }, "analysis is not current");
        try testing.expectEqual(@as(usize, 0), after.countRelationships(.{ .kind = .calls, .target = restored.id }));
        // The call into the other provider is untouched.
        try testing.expectEqual(@as(usize, 1), callFacts(&after, run, definitionIn(&after, util_path, null, "clean").?));
    }

    // Removed: the alias no longer names a unit.
    try tree.remove(wire_path);
    const removed = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), removed.removed);
    {
        var after = try tree.index.publish();
        defer after.deinit();
        try expectUnresolvedCall(&after, run, .{ .name = "writeString", .qualifier = "wire" }, "no indexed Zig source unit has the path `zig/imports/wire.zig`");
        try testing.expectEqual(@as(usize, 1), callFacts(&after, run, definitionIn(&after, util_path, null, "clean").?));
    }
}

/// Writes `imports/edits/<name>` over the provider `wire.zig` in the tree.
fn writeFixtureInto(tree: *Tree, name: []const u8) !void {
    const gpa = testing.allocator;
    const fixture = try std.mem.concat(gpa, u8, &.{ imports_dir, "edits/", name });
    defer gpa.free(fixture);
    const source = try loadFixture(gpa, fixture);
    defer gpa.free(source);
    try tree.write(wire_path, source);
}

// Three cases ADR 009 requires and the first implementation did not answer.
// Each is a way for a class-qualified call to claim more than the graph knows,
// and each is now a decline with its own reason
// ([Follow-up 016](../docs/followups/016_java_static_call_rule_narrow_gaps.md)).

test "an on-demand static import leaves every simple-name receiver unresolved" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("module/src/main/java/lib/Util.java", .java,
        \\package lib;
        \\
        \\class Util {
        \\    public static String make() { return null; }
        \\}
        \\
    );
    // Why the import is not safe to ignore: `import static lib.Holder.*;`
    // brings `Holder`'s static fields into scope, a field obscures a type of
    // its name, and this frontend records no fields, so it cannot tell whether
    // `Util` here is the class or a field named after it.
    _ = try index.addUnit("module/src/main/java/lib/Holder.java", .java,
        \\package lib;
        \\
        \\class Holder {
        \\    static String keep() { return null; }
        \\}
        \\
    );
    _ = try index.addUnit("module/src/main/java/lib/Importer.java", .java,
        \\package lib;
        \\
        \\import static lib.Holder.*;
        \\
        \\class Importer {
        \\    Util field;
        \\    void declined() { Util.make(); }
        \\}
        \\
    );
    // The same call in a unit without the import, so the decline above is the
    // import's doing and not the fixture's.
    _ = try index.addUnit("module/src/main/java/lib/Plain.java", .java,
        \\package lib;
        \\
        \\class Plain {
        \\    void covered() { Util.make(); }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Importer.java",
        .class = "Importer",
        .method = "declined",
        .call = "Util.make()",
        .expect = .{ .unresolved = "imports static members on demand" },
    });
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Plain.java",
        .class = "Plain",
        .method = "covered",
        .call = "Util.make()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Util.java",
            .class = "Util",
            .method = "make",
        } },
    });

    // A type position is not a place a variable can claim a name, so the field
    // type in the importing unit still resolves. The guard is about receivers.
    const importer = definitionIn(&snapshot, "module/src/main/java/lib/Importer.java", null, "Importer").?;
    const util = definitionIn(&snapshot, "module/src/main/java/lib/Util.java", null, "Util").?;
    var references = snapshot.relationships(.{ .kind = .references, .source = importer.id });
    var resolved = false;
    while (references.next()) |reference| {
        if (!reference.resolution.isFact()) continue;
        if (reference.claim.relationship.target.entity == util.id) resolved = true;
    }
    try testing.expect(resolved);
}

test "an on-demand import that is not static leaves the receiver alone" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addStaticCallProviders(&index);

    // `import lib.*;` imports types, never members, so no variable enters
    // scope and nothing can obscure the receiver name.
    _ = try index.addUnit("module/src/main/java/app/Wildcard.java", .java,
        \\package app;
        \\
        \\import lib.*;
        \\import lib.Util;
        \\
        \\class Wildcard {
        \\    void covered() { Util.make(); }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/app/Wildcard.java",
        .class = "Wildcard",
        .method = "covered",
        .call = "Util.make()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Util.java",
            .class = "Util",
            .method = "make",
        } },
    });
}

test "a batch converges: a reader that read a provider's older state is read again" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    // A provider as an older producer would have left it: the class shape and
    // the access are recorded, `java.static` is not. The label's absence is
    // what the reader has to answer for, and it is not the same answer as the
    // method being an instance method.
    const provider = try index.graph.addSourceUnit(
        "module/src/main/java/lib/Legacy.java",
        .java,
        "package lib;\nclass Legacy { public static String make() { return null; } }\n",
    );
    try recordUnlabelledJavaMethod(&index, provider, "Legacy", "make");

    _ = try index.addUnit("module/src/main/java/lib/Reader.java", .java,
        \\package lib;
        \\
        \\class Reader {
        \\    void declined() { Legacy.make(); }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();
    // The provider is reanalyzed inside this batch, after the reader had
    // already read its unlabelled state. Before Plan 014 Stage 3 the batch
    // stopped there and the reader kept an explanation that was false about
    // the graph's own contents: it said `Legacy.make` carried no record of
    // whether it is `static` while the graph held that record. Upkeep now
    // reanalyzes what a previous round changed, so an incrementally built
    // graph answers what a graph built from scratch answers.
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Reader.java",
        .class = "Reader",
        .method = "declined",
        .call = "Legacy.make()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Legacy.java",
            .class = "Legacy",
            .method = "make",
        } },
    });
    const make = definitionIn(&snapshot, "module/src/main/java/lib/Legacy.java", "Legacy", "make").?;
    try testing.expectEqualStrings("true", make.extension.get("java.static").?);

    // The decline the unlabelled state produces is still the one this frontend
    // gives, and it is still not the same answer as the method being an
    // instance method. Nothing in ordinary source reaches it
    // ([Follow-up 016](../docs/followups/016_java_static_call_rule_narrow_gaps.md)),
    // so it is pinned where it is decided rather than through a provider a
    // converging batch repairs.
    try testing.expectEqual(semidx.frontends.java.Static.unknown, semidx.frontends.java.Static.fromLabel(""));
    try testing.expectEqual(semidx.frontends.java.Static.no, semidx.frontends.java.Static.fromLabel("false"));
    try testing.expectEqual(semidx.frontends.java.Access.unknown, semidx.frontends.java.Access.fromLabel(""));
}

/// Writes one Java class and one of its methods into the graph the way the Java
/// frontend does, minus the `java.static` label. There is no input that makes
/// the current frontend omit it, so the case a producer change would create is
/// built directly rather than left untested.
fn recordUnlabelledJavaMethod(
    index: *semidx.Index,
    unit: model.SourceUnitId,
    class: []const u8,
    method: []const u8,
) !void {
    var builder = semidx.contract.BatchBuilder.init(
        testing.allocator,
        unit,
        semidx.frontends.capabilitiesFor(.java),
    );
    defer builder.deinit();

    const evidence: model.SourceEvidence = .{
        .unit = unit,
        .range = .{ .start_byte = 0, .end_byte = 1, .start_row = 0, .start_column = 0, .end_row = 0, .end_column = 1 },
        .text = class,
    };
    const class_index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = .{ .unit = unit },
            .language = .java,
            .role = "class",
            .name = try builder.dupe(class),
            .signature = try builder.dupe(class),
            .container_path = &.{},
        },
        .evidence = evidence,
        .extension = .{ .namespace = "java", .labels = try builder.labels(&.{
            .{ .key = "java.construct", .value = "class_declaration" },
            .{ .key = "java.package", .value = "lib" },
            .{ .key = "java.supertypes", .value = "none" },
        }) },
        .resolution = .{ .fact = .{ .method = "class declaration in the analyzed source unit" } },
    });
    const method_index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = .{ .unit = unit },
            .language = .java,
            .role = "method",
            .name = try builder.dupe(method),
            .signature = try builder.dupe(method),
            .container_path = try builder.dupeSlice(&.{class}),
        },
        .evidence = evidence,
        .extension = .{ .namespace = "java", .labels = try builder.labels(&.{
            .{ .key = "java.construct", .value = "method_declaration" },
            .{ .key = "java.package", .value = "lib" },
            .{ .key = "java.access", .value = "public" },
        }) },
        .resolution = .{ .fact = .{ .method = "method declaration in the analyzed source unit" } },
    });
    try builder.addRelationship(.{
        .kind = .defines,
        .source = .unit_container,
        .target = .{ .local = class_index },
        .evidence = evidence,
        .resolution = .{ .fact = .{ .method = "declared directly in this source unit" } },
    });
    try builder.addRelationship(.{
        .kind = .defines,
        .source = .{ .entity = class_index },
        .target = .{ .local = method_index },
        .evidence = evidence,
        .resolution = .{ .fact = .{ .method = "declared directly in this class body" } },
    });

    _ = try semidx.reconcile.integrate(&index.graph, builder.batch());
    // The package hint is what `indexUnit` would have written, and the reader's
    // context is built from it.
    try index.analyzer.java_packages.note(&index.graph, unit);
}

test "renaming a file inside its own directory re-reads nothing" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("demo/Greeter.java", greeter_java);
    _ = try tree.rescan();
    const baseline = tree.invocations();

    // The directory is what a Java source root and a Zig local import are read
    // against, so a new file name inside it changes nothing a frontend reads.
    try tree.move("demo/Greeter.java", "demo/Renamed.java");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 1), outcome.renamed);
    try testing.expectEqual(@as(usize, 0), outcome.analyzed);
    try testing.expectEqual(baseline, tree.invocations());
}

// A unit's place decides which other units it may resolve names to, so a move
// is a semantic change even though it changes no byte
// ([Follow-up 015](../docs/followups/015_unit_path_change_does_not_reanalyze.md)).

test "a caller moved out of its provider's source root loses the fact it recorded" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(
        "module/src/main/java/lib/Util.java",
        "package lib;\nclass Util { public static String make() { return null; } }\n",
    );
    try tree.write(
        "module/src/main/java/lib/Caller.java",
        "package lib;\nclass Caller { void covered() { Util.make(); } }\n",
    );
    _ = try tree.rescan();

    {
        var before = try tree.index.publish();
        defer before.deinit();
        try expectStaticCall(&before, .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "covered",
            .call = "Util.make()",
            .expect = .{ .fact = .{
                .path = "module/src/main/java/lib/Util.java",
                .class = "Util",
                .method = "make",
            } },
        });
    }

    // Another module is another visibility scope. The caller may no longer
    // resolve `Util`, so the fact it recorded while it could must go with it.
    try tree.move(
        "module/src/main/java/lib/Caller.java",
        "other/src/main/java/lib/Caller.java",
    );
    const outcome = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), outcome.renamed);

    var after = try tree.index.publish();
    defer after.deinit();
    try expectStaticCall(&after, .{
        .path = "other/src/main/java/lib/Caller.java",
        .class = "Caller",
        .method = "covered",
        .call = "Util.make()",
        .expect = .{ .unresolved = "source root this unit can see" },
    });
}

test "a provider moved into the reader's source root turns its unresolved call into a fact" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(
        "module/src/main/java/lib/Caller.java",
        "package lib;\nclass Caller { void call() { Util.make(); } }\n",
    );
    try tree.write(
        "other/src/main/java/lib/Util.java",
        "package lib;\nclass Util { public static String make() { return null; } }\n",
    );
    _ = try tree.rescan();

    {
        var before = try tree.index.publish();
        defer before.deinit();
        try expectStaticCall(&before, .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "call",
            .call = "Util.make()",
            .expect = .{ .unresolved = "source root this unit can see" },
        });
    }

    // The caller's call resolved to nothing, so it declared no dependency and
    // nothing names it. Only the move's own channel can reach it.
    try tree.move(
        "other/src/main/java/lib/Util.java",
        "module/src/main/java/lib/Util.java",
    );
    _ = try tree.rescan();

    var after = try tree.index.publish();
    defer after.deinit();
    try expectStaticCall(&after, .{
        .path = "module/src/main/java/lib/Caller.java",
        .class = "Caller",
        .method = "call",
        .call = "Util.make()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Util.java",
            .class = "Util",
            .method = "make",
        } },
    });
}

test "moving a directory costs the units in it and the readers they reach" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    // Four providers in one package, one reader of one of them, and a unit in
    // another package that reads nothing of it.
    try tree.write(
        "module/src/main/java/lib/A.java",
        "package lib;\nclass A { public static String a() { return null; } }\n",
    );
    try tree.write(
        "module/src/main/java/lib/B.java",
        "package lib;\nclass B { public static String b() { return null; } }\n",
    );
    try tree.write(
        "module/src/main/java/lib/C.java",
        "package lib;\nclass C { public static String c() { return null; } }\n",
    );
    try tree.write(
        "module/src/main/java/lib/Reader.java",
        "package lib;\nclass Reader { void call() { A.a(); } }\n",
    );
    try tree.write(
        "module/src/main/java/app/Elsewhere.java",
        "package app;\nclass Elsewhere { void call() { } }\n",
    );
    _ = try tree.rescan();
    const baseline = tree.invocations();

    try tree.move("module/src/main/java/lib/A.java", "moved/src/main/java/lib/A.java");
    try tree.move("module/src/main/java/lib/B.java", "moved/src/main/java/lib/B.java");
    try tree.move("module/src/main/java/lib/C.java", "moved/src/main/java/lib/C.java");
    const outcome = try tree.rescan();

    try testing.expectEqual(@as(usize, 3), outcome.renamed);
    // The three that moved, plus the reader whose answer they change. The unit
    // in another package is not touched: it declares nothing in `lib` and
    // imports nothing from it.
    try testing.expectEqual(@as(usize, 4), tree.invocations() - baseline);
    try testing.expectEqual(@as(usize, 1), outcome.invalidated);

    var after = try tree.index.publish();
    defer after.deinit();
    try expectStaticCall(&after, .{
        .path = "module/src/main/java/lib/Reader.java",
        .class = "Reader",
        .method = "call",
        .call = "A.a()",
        .expect = .{ .unresolved = "source root this unit can see" },
    });
}

// -- Plan 014 Stage 1: interfaces are declarations the graph holds ------------

// Written against [ADR 011](../docs/adr/011_java_hierarchy_from_indexed_source.md).
// Two questions run through every case below: an interface is a declaration on
// the same terms as a class, and nothing else became one.

/// The unit every interface case resolves against: one interface with the three
/// member shapes whose recorded modifiers differ, and one that extends it.
fn addInterfaceProviders(index: *semidx.Index) !void {
    _ = try index.addUnit(
        "module/src/main/java/lib/Shape.java",
        .java,
        \\package lib;
        \\
        \\interface Shape {
        \\    String NAME = "shape";
        \\
        \\    String describe();
        \\
        \\    default String label() { return describe(); }
        \\
        \\    static Shape none() { return null; }
        \\}
        \\
        ,
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Drawable.java",
        .java,
        \\package lib;
        \\
        \\interface Drawable extends Shape {
        \\    static String make() { return null; }
        \\}
        \\
        ,
    );
}

test "a top-level interface is a definition with the labels a class carries" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addInterfaceProviders(&index);

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const shape = snapshot.findDefinition("module/src/main/java/lib/Shape.java", "Shape").?;
    try testing.expectEqualStrings("interface", shape.identity.role);
    try testing.expectEqual(@as(usize, 0), shape.identity.container_path.len);
    try testing.expectEqualStrings("interface_declaration", shape.extension.get("java.construct").?);
    try testing.expectEqualStrings("lib", shape.extension.get("java.package").?);
    // An interface with no `extends` declares no supertypes, exactly as a class
    // with no `extends` does; one that extends another declares them.
    try testing.expectEqualStrings("none", shape.extension.get("java.supertypes").?);
    const drawable = snapshot.findDefinition("module/src/main/java/lib/Drawable.java", "Drawable").?;
    try testing.expectEqualStrings("declared", drawable.extension.get("java.supertypes").?);

    // The interface introduces its methods, and only its methods: the constant
    // is outside this coverage and is reported rather than left looking absent.
    try testing.expectEqual(@as(usize, 3), snapshot.countRelationships(.{
        .kind = .defines,
        .source = shape.id,
    }));

    const describe = definitionIn(&snapshot, "module/src/main/java/lib/Shape.java", "Shape", "describe").?;
    try testing.expectEqualStrings("method", describe.identity.role);
    try testing.expectEqualStrings("Shape", describe.identity.container_path[0]);
    try testing.expectEqualStrings("describe()", describe.identity.signature.?);
    try testing.expectEqualStrings("String", describe.extension.get("java.return_type").?);

    // The modifiers Java defines rather than the modifiers the source writes.
    // A method with no access keyword is public here and package-private in a
    // class, `default` changes neither answer, and only `static` is static.
    const label = definitionIn(&snapshot, "module/src/main/java/lib/Shape.java", "Shape", "label").?;
    const none = definitionIn(&snapshot, "module/src/main/java/lib/Shape.java", "Shape", "none").?;
    try testing.expectEqualStrings("public", describe.extension.get("java.access").?);
    try testing.expectEqualStrings("false", describe.extension.get("java.static").?);
    try testing.expectEqualStrings("public", label.extension.get("java.access").?);
    try testing.expectEqualStrings("false", label.extension.get("java.static").?);
    try testing.expectEqualStrings("public", none.extension.get("java.access").?);
    try testing.expectEqualStrings("true", none.extension.get("java.static").?);

    // A method body inside an interface is read exactly as one inside a class:
    // `label` calls the only `describe` its own type declares.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .source = label.id,
        .target = describe.id,
        .resolution = .fact,
    }));
    // And the return type of a method of this unit's own interface resolves to
    // it, which is the same local answer a class would get.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = none.id,
        .target = shape.id,
        .resolution = .fact,
    }));
}

test "a top-level interface reports no unsupported construct and the other type declarations still do" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "module/src/main/java/lib/Kinds.java",
        .java,
        \\package lib;
        \\
        \\interface Admitted {}
        \\
        \\enum Colour { RED }
        \\
        \\record Point(int x, int y) {}
        \\
        \\@interface Marker {}
        \\
        ,
    );
    // A member interface is not a top-level declaration. It keeps the treatment
    // every other member type has: reported unsupported, and still claiming its
    // name against the enclosing class.
    _ = try index.addUnit(
        "module/src/main/java/lib/Outer.java",
        .java,
        \\package lib;
        \\
        \\class Outer {
        \\    Nested nested;
        \\
        \\    interface Nested {}
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    try testing.expect(snapshot.findDefinition("module/src/main/java/lib/Kinds.java", "Admitted") != null);
    try testing.expect(snapshot.findDefinition("module/src/main/java/lib/Kinds.java", "Colour") == null);
    try testing.expect(snapshot.findDefinition("module/src/main/java/lib/Kinds.java", "Point") == null);
    try testing.expect(snapshot.findDefinition("module/src/main/java/lib/Kinds.java", "Marker") == null);
    try testing.expect(snapshot.findDefinition("module/src/main/java/lib/Outer.java", "Nested") == null);

    var seen_interface = false;
    var seen = [_]bool{ false, false, false };
    const remaining = [_][]const u8{ "enum_declaration", "record_declaration", "annotation_type_declaration" };
    for (snapshot.diagnostics) |diagnostic| {
        if (diagnostic.kind != .unsupported_construct) continue;
        if (std.mem.indexOf(u8, diagnostic.message, "`interface_declaration` at the top level") != null) {
            seen_interface = true;
        }
        for (remaining, 0..) |kind, at| {
            if (std.mem.indexOf(u8, diagnostic.message, kind) != null) seen[at] = true;
        }
    }
    try testing.expect(!seen_interface);
    for (seen) |reported| try testing.expect(reported);

    // The member interface still gives its name another meaning, so the field
    // type stays unresolved rather than reaching a declaration.
    const outer = snapshot.findDefinition("module/src/main/java/lib/Outer.java", "Outer").?;
    try expectExplanation(try referenceFrom(&snapshot, outer.id, "Nested"), "member type");
}

test "a static call to an interface is decided by the conditions a class is decided by" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addInterfaceProviders(&index);

    _ = try index.addUnit(
        "module/src/main/java/lib/Caller.java",
        .java,
        \\package lib;
        \\
        \\class Caller {
        \\    void covered() { Shape.none(); }
        \\    void notStatic() { Shape.describe(); }
        \\    void missingMethod() { Shape.absent(); }
        \\    void targetHasSupertypes() { Drawable.make(); }
        \\}
        \\
        ,
    );
    // Another package reaching the interface by single-type import, which is
    // the same route a class is reached by.
    _ = try index.addUnit(
        "module/src/main/java/app/Importer.java",
        .java,
        \\package app;
        \\
        \\import lib.Shape;
        \\
        \\class Importer {
        \\    void covered() { Shape.none(); }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const none: StaticTarget = .{
        .path = "module/src/main/java/lib/Shape.java",
        .class = "Shape",
        .method = "none",
    };
    const cases = [_]StaticCall{
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "covered",
            .call = "Shape.none()",
            .expect = .{ .fact = none },
        },
        .{
            .path = "module/src/main/java/app/Importer.java",
            .class = "Importer",
            .method = "covered",
            .call = "Shape.none()",
            .expect = .{ .fact = none },
        },
        // An interface method is public, so access never declines it; what
        // declines it is the modifier the source did not write.
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "notStatic",
            .call = "Shape.describe()",
            .designator = .{ .name = "describe", .qualifier = "Shape" },
            .expect = .{ .unresolved = "is not static" },
        },
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "missingMethod",
            .call = "Shape.absent()",
            .expect = .{ .unresolved = "no method of this name" },
        },
        // An interface that extends another may inherit a method of the name,
        // and the guard reads that from the same label a class carries.
        .{
            .path = "module/src/main/java/lib/Caller.java",
            .class = "Caller",
            .method = "targetHasSupertypes",
            .call = "Drawable.make()",
            .expect = .{ .unresolved = "supertypes" },
        },
    };
    for (cases) |case| try expectStaticCall(&snapshot, case);
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a simple name reaches an interface another unit declares in the same package" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addInterfaceProviders(&index);

    const user = try index.addUnit("module/src/main/java/lib/User.java", .java,
        \\package lib;
        \\
        \\class User {
        \\    Shape shape;
        \\}
        \\
    );
    // The same name in another source root is another scope, for an interface
    // exactly as for a class.
    _ = try index.addUnit("other/src/main/java/lib/Outsider.java", .java,
        \\package lib;
        \\
        \\class Outsider {
        \\    Shape shape;
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const shape = snapshot.findDefinition("module/src/main/java/lib/Shape.java", "Shape").?;
    const class = snapshot.findDefinition("module/src/main/java/lib/User.java", "User").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = shape.id,
        .resolution = .fact,
    }));
    // Reading it declares the dependency that keeps the fact current, the same
    // declaration a resolved class name makes.
    try testing.expect(index.graph.dependencies.count() > 0);
    var declared = false;
    for (index.graph.dependencies.declarations.items) |declaration| {
        if (declaration.dependent == user) declared = true;
    }
    try testing.expect(declared);

    const outsider = snapshot.findDefinition("other/src/main/java/lib/Outsider.java", "Outsider").?;
    try expectExplanation(
        try referenceFrom(&snapshot, outsider.id, "Shape"),
        "source root this unit can see",
    );
}

test "an interface constant obscures a receiver name exactly as a class field does" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addStaticCallProviders(&index);

    // `Util` is a class declaring a static `make`. Inside an interface that
    // binds `Util` to a constant, the receiver is a value and not that class.
    _ = try index.addUnit(
        "module/src/main/java/lib/Holder.java",
        .java,
        \\package lib;
        \\
        \\interface Holder {
        \\    String Util = "shadow";
        \\
        \\    default String call() { return Util.make(); }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // The constant gives the name a type, and that type is `String`, which no
    // indexed unit declares — so the call is still not `Util.make`, and it says
    // which of the two reasons it is.
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Holder.java",
        .class = "Holder",
        .method = "call",
        .call = "Util.make()",
        .expect = .{ .unresolved = "the receiver's declared type `String` is not read as a type" },
    });
}

// -- Plan 014 Stage 2: a declared supertype is a recorded claim ---------------

const hierarchy = semidx.frontends.java_hierarchy;

/// A chain of `links` classes, each extending the next, the last extending
/// nothing. `D0` is the deepest reader.
fn addChain(index: *semidx.Index, links: u32) !void {
    var buffer: [128]u8 = undefined;
    var body: [128]u8 = undefined;
    var at: u32 = 0;
    while (at <= links) : (at += 1) {
        const path = try std.fmt.bufPrint(&buffer, "module/src/main/java/lib/D{d}.java", .{at});
        const source = if (at == links)
            try std.fmt.bufPrint(&body, "package lib;\n\nclass D{d} {{}}\n", .{at})
        else
            try std.fmt.bufPrint(&body, "package lib;\n\nclass D{d} extends D{d} {{}}\n", .{ at, at + 1 });
        _ = try index.addUnit(path, .java, source);
    }
}

fn supertypeReferences(
    snapshot: *const semidx.Snapshot,
    source: model.EntityId,
    gpa: std.mem.Allocator,
) !std.ArrayList(model.Assertion) {
    var found: std.ArrayList(model.Assertion) = .empty;
    errdefer found.deinit(gpa);
    var claims = snapshot.relationships(.{ .kind = .references, .source = source });
    while (claims.next()) |claim| {
        const words = switch (claim.resolution) {
            .fact => |established| established.method,
            .unresolved => |declined| declined.explanation,
            .approximate => |guess| guess.basis,
        };
        if (!std.mem.startsWith(u8, words, "declared supertype: ")) continue;
        try found.append(gpa, claim);
    }
    return found;
}

test "a declared supertype is a reference resolved in the declaring unit's scope" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("module/src/main/java/lib/Base.java", .java, "package lib;\n\nclass Base {}\n");
    _ = try index.addUnit("module/src/main/java/lib/Marker.java", .java, "package lib;\n\ninterface Marker {}\n");
    _ = try index.addUnit(
        "module/src/main/java/lib/Mid.java",
        .java,
        \\package lib;
        \\
        \\class Mid extends Base implements Marker {
        \\    Base field;
        \\}
        \\
        ,
    );
    // An interface writes its supertypes in a position a field lookup cannot
    // reach, so this is the case a `superclass`-only reader would miss.
    _ = try index.addUnit(
        "module/src/main/java/lib/Drawable.java",
        .java,
        "package lib;\n\ninterface Drawable extends Marker {}\n",
    );
    _ = try index.addUnit("module/src/main/java/lib/Orphan.java", .java, "package lib;\n\nclass Orphan extends Absent {}\n");

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const base = snapshot.findDefinition("module/src/main/java/lib/Base.java", "Base").?;
    const marker = snapshot.findDefinition("module/src/main/java/lib/Marker.java", "Marker").?;
    const mid = snapshot.findDefinition("module/src/main/java/lib/Mid.java", "Mid").?;

    var claims = try supertypeReferences(&snapshot, mid.id, testing.allocator);
    defer claims.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), claims.items.len);

    // Both are facts naming the type the declaring unit's own scope reaches,
    // and each carries the range of the name it was read from — the header
    // line, not the field on the line below it.
    var reached_base = false;
    var reached_marker = false;
    for (claims.items) |claim| {
        try testing.expect(claim.resolution.isFact());
        try testing.expectEqual(@as(u32, 2), claim.evidence.?.range.start_row);
        const target = claim.claim.relationship.target.entity;
        if (target == base.id) reached_base = true;
        if (target == marker.id) reached_marker = true;
    }
    try testing.expect(reached_base);
    try testing.expect(reached_marker);

    // The field type on the next line is a claim of its own. Since Stage 3 the
    // guard above it lifts where the chain rules the name out, and here it
    // does: `Base` and `Marker` are both closed and neither declares a member
    // type called `Base`. The two claims are still separate claims, with
    // separate ranges.
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{
        .kind = .references,
        .source = mid.id,
        .target = base.id,
        .resolution = .fact,
    }));

    const drawable = snapshot.findDefinition("module/src/main/java/lib/Drawable.java", "Drawable").?;
    var extends = try supertypeReferences(&snapshot, drawable.id, testing.allocator);
    defer extends.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), extends.items.len);
    try testing.expect(extends.items[0].resolution.isFact());
    try testing.expectEqual(marker.id, extends.items[0].claim.relationship.target.entity);

    // A supertype that resolves to nothing stays unresolved and keeps
    // `resolveType`'s own words behind the prefix, which is what makes an open
    // chain visible as a name rather than as an absence.
    const orphan = snapshot.findDefinition("module/src/main/java/lib/Orphan.java", "Orphan").?;
    var missing = try supertypeReferences(&snapshot, orphan.id, testing.allocator);
    defer missing.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), missing.items.len);
    try testing.expect(!missing.items[0].resolution.isFact());
    try testing.expectEqualStrings("Absent", missing.items[0].claim.relationship.target.designator.name);
    try expectExplanation(missing.items[0], "no current top-level class of this name is declared in package `lib`");
}

test "the hierarchy projection reports a closed chain, an open one, a cycle and a depth cap" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("module/src/main/java/lib/Base.java", .java, "package lib;\n\nclass Base {}\n");
    _ = try index.addUnit("module/src/main/java/lib/Marker.java", .java, "package lib;\n\ninterface Marker {}\n");
    _ = try index.addUnit(
        "module/src/main/java/lib/Mid.java",
        .java,
        "package lib;\n\nclass Mid extends Base implements Marker {}\n",
    );
    _ = try index.addUnit("module/src/main/java/lib/Leaf.java", .java, "package lib;\n\nclass Leaf extends Mid {}\n");
    _ = try index.addUnit("module/src/main/java/lib/Orphan.java", .java, "package lib;\n\nclass Orphan extends Absent {}\n");
    _ = try index.addUnit("module/src/main/java/lib/CycleA.java", .java, "package lib;\n\nclass CycleA extends CycleB {}\n");
    _ = try index.addUnit("module/src/main/java/lib/CycleB.java", .java, "package lib;\n\nclass CycleB extends CycleA {}\n");
    // One link more than the cap admits.
    try addChain(&index, hierarchy.max_depth + 1);

    var snapshot = try index.publish();
    defer snapshot.deinit();
    const graph = &index.graph;

    var visited: std.ArrayList(model.EntityId) = .empty;
    defer visited.deinit(testing.allocator);

    // Closed: every link is a current fact naming a current top-level type, and
    // the walk reports what it visited so a caller can depend on all of it.
    const leaf = snapshot.findDefinition("module/src/main/java/lib/Leaf.java", "Leaf").?;
    try testing.expect((try hierarchy.closureOf(graph, leaf.id, testing.allocator, &visited)).isClosed());
    try testing.expectEqual(@as(usize, 4), visited.items.len);
    try testing.expectEqual(leaf.id, visited.items[0]);
    for ([_][2][]const u8{
        .{ "module/src/main/java/lib/Mid.java", "Mid" },
        .{ "module/src/main/java/lib/Base.java", "Base" },
        .{ "module/src/main/java/lib/Marker.java", "Marker" },
    }) |wanted| {
        const id = snapshot.findDefinition(wanted[0], wanted[1]).?.id;
        try testing.expect(std.mem.indexOfScalar(model.EntityId, visited.items, id) != null);
    }

    // A type that declares nothing is closed with itself alone.
    visited.clearRetainingCapacity();
    const base = snapshot.findDefinition("module/src/main/java/lib/Base.java", "Base").?;
    try testing.expect((try hierarchy.closureOf(graph, base.id, testing.allocator, &visited)).isClosed());
    try testing.expectEqual(@as(usize, 1), visited.items.len);

    const cases = [_]struct {
        path: []const u8,
        name: []const u8,
        reason: hierarchy.OpenReason,
    }{
        .{ .path = "module/src/main/java/lib/Orphan.java", .name = "Orphan", .reason = .supertype_unresolved },
        .{ .path = "module/src/main/java/lib/CycleA.java", .name = "CycleA", .reason = .cycle },
        .{ .path = "module/src/main/java/lib/D0.java", .name = "D0", .reason = .depth_cap },
    };
    for (cases) |case| {
        visited.clearRetainingCapacity();
        const start = snapshot.findDefinition(case.path, case.name).?;
        const outcome = try hierarchy.closureOf(graph, start.id, testing.allocator, &visited);
        switch (outcome) {
            .closed => {
                std.debug.print("{s} was closed, expected {s}\n", .{ case.name, case.reason.tag() });
                return error.TestExpectedOpenChain;
            },
            .open => |reason| try testing.expectEqual(case.reason, reason),
        }
    }

    // A chain exactly at the cap is closed; the one link past it is not.
    visited.clearRetainingCapacity();
    const first_under = snapshot.findDefinition("module/src/main/java/lib/D2.java", "D2").?;
    try testing.expect((try hierarchy.closureOf(graph, first_under.id, testing.allocator, &visited)).isClosed());
}

test "an edit that breaks a link closes and opens the chain that reads it" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("src/main/java/lib/Base.java", "package lib;\n\nclass Base {}\n");
    try tree.write("src/main/java/lib/Mid.java", "package lib;\n\nclass Mid extends Base {}\n");
    try tree.write("src/main/java/lib/Leaf.java", "package lib;\n\nclass Leaf extends Mid {}\n");
    _ = try tree.rescan();

    var visited: std.ArrayList(model.EntityId) = .empty;
    defer visited.deinit(testing.allocator);

    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        const leaf = snapshot.findDefinition("src/main/java/lib/Leaf.java", "Leaf").?;
        try testing.expect((try hierarchy.closureOf(&tree.index.graph, leaf.id, testing.allocator, &visited)).isClosed());
    }

    // Break the middle of the chain. Nothing about `Leaf` changed, and the
    // projection is re-read from the graph, so the chain it reports opens.
    try tree.write("src/main/java/lib/Mid.java", "package lib;\n\nclass Mid extends Gone {}\n");
    _ = try tree.rescan();

    var after = try tree.index.publish();
    defer after.deinit();
    const leaf = after.findDefinition("src/main/java/lib/Leaf.java", "Leaf").?;
    visited.clearRetainingCapacity();
    const outcome = try hierarchy.closureOf(&tree.index.graph, leaf.id, testing.allocator, &visited);
    switch (outcome) {
        .closed => return error.TestExpectedOpenChain,
        .open => |reason| try testing.expectEqual(hierarchy.OpenReason.supertype_unresolved, reason),
    }
}

// -- Plan 014 Stage 3: the guard lifts only on a closed chain -----------------

// The cases [Follow-up 013](../docs/followups/013_java_supertype_guard_relaxation.md)
// named as required before the guard could be relaxed at all.

/// A unit of `lib` whose class extends `Base` and reads `Helper` as a field
/// type, a receiver, and an unqualified call.
fn chainReader(name: []const u8, extends: []const u8, gpa: std.mem.Allocator) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\package lib;
        \\
        \\class {s} extends {s} {{
        \\    Helper field;
        \\    void read() {{ Helper.make(); }}
        \\    void own() {{}}
        \\    void call() {{ own(); }}
        \\}}
        \\
    , .{ name, extends });
}

test "a chain closed in indexed source lifts the guard on all three of its sides" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "module/src/main/java/lib/Helper.java",
        .java,
        "package lib;\n\nclass Helper {\n    public static String make() { return null; }\n}\n",
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Root.java",
        .java,
        "package lib;\n\nclass Root {\n    public String only() { return null; }\n}\n",
    );
    _ = try index.addUnit("module/src/main/java/lib/Base.java", .java, "package lib;\n\nclass Base extends Root {}\n");

    const reader = try chainReader("Reader", "Base", testing.allocator);
    defer testing.allocator.free(reader);
    _ = try index.addUnit("module/src/main/java/lib/Reader.java", .java, reader);

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const helper = snapshot.findDefinition("module/src/main/java/lib/Helper.java", "Helper").?;
    const class = snapshot.findDefinition("module/src/main/java/lib/Reader.java", "Reader").?;

    // The reference side: the field type resolves, because nothing `Reader`
    // reaches declares a member type called `Helper`.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = class.id,
        .target = helper.id,
        .resolution = .fact,
    }));
    // The receiver side: the static call resolves, because nothing it reaches
    // declares a field called `Helper`.
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Reader.java",
        .class = "Reader",
        .method = "read",
        .call = "Helper.make()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Helper.java",
            .class = "Helper",
            .method = "make",
        } },
    });
    // The unqualified side: the call resolves, because nothing it reaches
    // declares a method called `own`.
    try expectStaticCall(&snapshot, .{
        .path = "module/src/main/java/lib/Reader.java",
        .class = "Reader",
        .method = "call",
        .call = "own()",
        .expect = .{ .fact = .{
            .path = "module/src/main/java/lib/Reader.java",
            .class = "Reader",
            .method = "own",
        } },
    });

    // Reading the chain is a dependency on every unit in it, not only on the
    // one the name was written for.
    var providers: usize = 0;
    const reader_unit = snapshot.unitByPath("module/src/main/java/lib/Reader.java").?.id;
    for (index.graph.dependencies.declarations.items) |declaration| {
        if (declaration.dependent == reader_unit) providers += 1;
    }
    try testing.expect(providers >= 3);
}

test "every condition that leaves a chain open keeps the guard and names itself" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit(
        "module/src/main/java/lib/Helper.java",
        .java,
        "package lib;\n\nclass Helper {\n    public static String make() { return null; }\n}\n",
    );
    // A supertype nothing indexed declares — the case of an interface with no
    // source in the working copy.
    _ = try index.addUnit("module/src/main/java/lib/Absent.java", .java, "package lib;\n\nclass Absent {}\n");
    _ = try index.addUnit(
        "module/src/main/java/lib/OpenAbove.java",
        .java,
        "package lib;\n\nclass OpenAbove extends Gone {}\n",
    );
    // A member type of the referenced name anywhere in the chain.
    _ = try index.addUnit(
        "module/src/main/java/lib/Shadowing.java",
        .java,
        "package lib;\n\nclass Shadowing {\n    class Helper {}\n}\n",
    );
    // A field of the receiver's name anywhere in the chain.
    _ = try index.addUnit(
        "module/src/main/java/lib/Binding.java",
        .java,
        "package lib;\n\nclass Binding {\n    String Helper;\n}\n",
    );
    // A method of the invoked name anywhere in the chain.
    _ = try index.addUnit(
        "module/src/main/java/lib/Owning.java",
        .java,
        "package lib;\n\nclass Owning {\n    void own() {}\n}\n",
    );
    _ = try index.addUnit("module/src/main/java/lib/CycleA.java", .java, "package lib;\n\nclass CycleA extends CycleB {}\n");
    _ = try index.addUnit("module/src/main/java/lib/CycleB.java", .java, "package lib;\n\nclass CycleB extends CycleA {}\n");

    const readers = [_][2][]const u8{
        .{ "Unindexed", "Missing" },
        .{ "AboveOpen", "OpenAbove" },
        .{ "Shadowed", "Shadowing" },
        .{ "Bound", "Binding" },
        .{ "Owner", "Owning" },
        .{ "Cyclic", "CycleA" },
    };
    for (readers) |reader| {
        const source = try chainReader(reader[0], reader[1], testing.allocator);
        defer testing.allocator.free(source);
        const path = try std.fmt.allocPrint(
            testing.allocator,
            "module/src/main/java/lib/{s}.java",
            .{reader[0]},
        );
        defer testing.allocator.free(path);
        _ = try index.addUnit(path, .java, source);
    }

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // What each side asks about is different, so a type in the chain that
    // claims the name for one of them leaves the other two alone. That is the
    // property a single collapsed reason would hide.
    const Side = union(enum) { fact, declines: []const u8 };
    const cases = [_]struct {
        class: []const u8,
        reference: Side,
        receiver: Side,
        unqualified: Side,
    }{
        // Nothing indexed declares `Missing`, so the chain does not start.
        .{
            .class = "Unindexed",
            .reference = .{ .declines = "one of them is not resolved" },
            .receiver = .{ .declines = "one of them is not resolved" },
            .unqualified = .{ .declines = "one of them is not resolved" },
        },
        // `OpenAbove` is indexed and its own chain is not closed.
        .{
            .class = "AboveOpen",
            .reference = .{ .declines = "a supertype somewhere in its chain is not resolved" },
            .receiver = .{ .declines = "a supertype somewhere in its chain is not resolved" },
            .unqualified = .{ .declines = "a supertype somewhere in its chain is not resolved" },
        },
        // A member type of the name: only the reference side asks about one,
        // and the receiver inherits its answer through `resolveType`.
        .{
            .class = "Shadowed",
            .reference = .{ .declines = "supertype chain declares a member type of this name" },
            .receiver = .{ .declines = "supertype chain declares a member type of this name" },
            .unqualified = .fact,
        },
        // A field of the receiver's name: only the receiver side asks.
        .{
            .class = "Bound",
            .reference = .fact,
            .receiver = .{ .declines = "supertype chain declares a field of this name" },
            .unqualified = .fact,
        },
        // A method of the invoked name: only the unqualified side asks.
        .{
            .class = "Owner",
            .reference = .fact,
            .receiver = .fact,
            .unqualified = .{ .declines = "supertype chain declares a method of this name" },
        },
        .{
            .class = "Cyclic",
            .reference = .{ .declines = "its declared chain contains a cycle" },
            .receiver = .{ .declines = "its declared chain contains a cycle" },
            .unqualified = .{ .declines = "its declared chain contains a cycle" },
        },
    };

    const helper = snapshot.findDefinition("module/src/main/java/lib/Helper.java", "Helper").?;
    for (cases) |case| {
        const path = try std.fmt.allocPrint(
            testing.allocator,
            "module/src/main/java/lib/{s}.java",
            .{case.class},
        );
        defer testing.allocator.free(path);
        const class = snapshot.findDefinition(path, case.class).?;

        switch (case.reference) {
            .fact => try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
                .kind = .references,
                .source = class.id,
                .target = helper.id,
                .resolution = .fact,
            })),
            .declines => |fragment| try expectExplanation(
                try referenceFrom(&snapshot, class.id, "Helper"),
                fragment,
            ),
        }
        try expectStaticCall(&snapshot, .{
            .path = path,
            .class = case.class,
            .method = "read",
            .call = "Helper.make()",
            .expect = switch (case.receiver) {
                .fact => .{ .fact = .{
                    .path = "module/src/main/java/lib/Helper.java",
                    .class = "Helper",
                    .method = "make",
                } },
                .declines => |fragment| .{ .unresolved = fragment },
            },
        });
        try expectStaticCall(&snapshot, .{
            .path = path,
            .class = case.class,
            .method = "call",
            .call = "own()",
            .expect = switch (case.unqualified) {
                .fact => .{ .fact = .{ .path = path, .class = case.class, .method = "own" } },
                .declines => |fragment| .{ .unresolved = fragment },
            },
        });
    }

    // Whatever else moves, no Java answer is ever a confidence, and the cycle
    // above returned rather than hung.
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "adding and removing a supertype anywhere in a chain reanalyzes the reader" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write(
        "src/main/java/lib/Helper.java",
        "package lib;\n\nclass Helper {\n    public static String make() { return null; }\n}\n",
    );
    try tree.write("src/main/java/lib/Root.java", "package lib;\n\nclass Root {}\n");
    try tree.write("src/main/java/lib/Base.java", "package lib;\n\nclass Base extends Root {}\n");
    const reader = try chainReader("Reader", "Base", testing.allocator);
    defer testing.allocator.free(reader);
    try tree.write("src/main/java/lib/Reader.java", reader);
    _ = try tree.rescan();

    const reader_path = "src/main/java/lib/Reader.java";
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition(reader_path, "Reader").?;
        const helper = snapshot.findDefinition("src/main/java/lib/Helper.java", "Helper").?;
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .kind = .references,
            .source = class.id,
            .target = helper.id,
            .resolution = .fact,
        }));
    }

    // `Root` is two links above the reader and the reader never names it. Give
    // it a supertype nothing declares: the chain opens, and the fact the reader
    // recorded must stop being one.
    try tree.write("src/main/java/lib/Root.java", "package lib;\n\nclass Root extends Gone {}\n");
    _ = try tree.rescan();
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition(reader_path, "Reader").?;
        try expectExplanation(
            try referenceFrom(&snapshot, class.id, "Helper"),
            "a supertype somewhere in its chain is not resolved",
        );
    }

    // Close it again by declaring what it names. Nothing about the reader or
    // about `Root` changed this time; only a unit two links above appeared.
    try tree.write("src/main/java/lib/Gone.java", "package lib;\n\nclass Gone {}\n");
    _ = try tree.rescan();
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition(reader_path, "Reader").?;
        const helper = snapshot.findDefinition("src/main/java/lib/Helper.java", "Helper").?;
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .kind = .references,
            .source = class.id,
            .target = helper.id,
            .resolution = .fact,
        }));
    }

    // And a member type appearing two links above takes it away again, which is
    // the case a chain is walked to rule out.
    try tree.write(
        "src/main/java/lib/Root.java",
        "package lib;\n\nclass Root extends Gone {\n    class Helper {}\n}\n",
    );
    _ = try tree.rescan();
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        const class = snapshot.findDefinition(reader_path, "Reader").?;
        try expectExplanation(
            try referenceFrom(&snapshot, class.id, "Helper"),
            "supertype chain declares a member type of this name",
        );
    }
}

// -- Plan 014 Stage 5: a value receiver with a declared type ------------------

// The cases [Follow-up 014](../docs/followups/014_java_instance_receiver_calls.md)
// named as required, written against
// [ADR 012](../docs/adr/012_java_value_receiver_calls.md).

fn addValueReceiverProviders(index: *semidx.Index) !void {
    _ = try index.addUnit(
        "module/src/main/java/lib/Other.java",
        .java,
        \\package lib;
        \\
        \\class Other {
        \\    public String make() { return null; }
        \\    public String twice() { return null; }
        \\    public String twice(String name) { return null; }
        \\    String packaged() { return null; }
        \\}
        \\
        ,
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Root.java",
        .java,
        "package lib;\n\nclass Root {\n    public String only() { return null; }\n}\n",
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Derived.java",
        .java,
        \\package lib;
        \\
        \\class Derived extends Root {
        \\    public String make() { return null; }
        \\}
        \\
        ,
    );
    _ = try index.addUnit(
        "module/src/main/java/lib/Shady.java",
        .java,
        "package lib;\n\nclass Shady extends Absent {\n    public String make() { return null; }\n}\n",
    );
    // `only` is declared here and overridden from `Root`, so the chain closes
    // and still rules nothing out: which of the two a call reaches is dispatch,
    // and dispatch is not resolved.
    _ = try index.addUnit(
        "module/src/main/java/lib/Inheriting.java",
        .java,
        \\package lib;
        \\
        \\class Inheriting extends Root {
        \\    public String only() { return null; }
        \\}
        \\
        ,
    );
}

test "a receiver that is a value of a declared type names the method that type declares" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();
    try addValueReceiverProviders(&index);

    _ = try index.addUnit(
        "module/src/main/java/lib/Caller.java",
        .java,
        \\package lib;
        \\
        \\class Caller {
        \\    Other asField;
        \\    Caller self;
        \\
        \\    String own() { return null; }
        \\
        \\    void byField() { asField.make(); }
        \\    void byParameter(Other value) { value.make(); }
        \\    void byLocal() { Other value = null; value.make(); }
        \\    void byThis() { this.own(); }
        \\    void sameUnit() { self.own(); }
        \\    void byCreation() { new Other().make(); }
        \\    void byChain() { asField.make().trim(); }
        \\    void bySuper() { super.toString(); }
        \\    void overloaded(Other value) { value.twice(); }
        \\    void inaccessible(Other value) { value.packaged(); }
        \\    void missing(Other value) { value.absent(); }
        \\    void unknownType(Absent value) { value.make(); }
        \\    void targetChainClosed(Derived value) { value.make(); }
        \\    void targetChainOpen(Shady value) { value.make(); }
        \\    void targetInherits(Inheriting value) { value.only(); }
        \\    void duplicated() {
        \\        { Other value = null; value.make(); }
        \\        { Caller value = null; value.own(); }
        \\    }
        \\    void nested() { Runnable task = new Runnable() { public void run() { Other value = null; value.make(); } }; }
        \\}
        \\
        ,
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const other_make: StaticTarget = .{
        .path = "module/src/main/java/lib/Other.java",
        .class = "Other",
        .method = "make",
    };
    const own: StaticTarget = .{
        .path = "module/src/main/java/lib/Caller.java",
        .class = "Caller",
        .method = "own",
    };
    const caller = "module/src/main/java/lib/Caller.java";
    const cases = [_]StaticCall{
        // Every covered introducer, and a type in another unit.
        .{ .path = caller, .class = "Caller", .method = "byField", .call = "asField.make()", .expect = .{ .fact = other_make } },
        .{ .path = caller, .class = "Caller", .method = "byParameter", .call = "value.make()", .expect = .{ .fact = other_make } },
        .{ .path = caller, .class = "Caller", .method = "byLocal", .call = "value.make()", .expect = .{ .fact = other_make } },
        // `this` names the enclosing type exactly.
        .{ .path = caller, .class = "Caller", .method = "byThis", .call = "this.own()", .expect = .{ .fact = own } },
        // A type this unit declares itself, reached through a field of it.
        .{ .path = caller, .class = "Caller", .method = "sameUnit", .call = "self.own()", .expect = .{ .fact = own } },
        // The target declares supertypes, and the chain rules the name out.
        .{
            .path = caller,
            .class = "Caller",
            .method = "targetChainClosed",
            .call = "value.make()",
            .expect = .{ .fact = .{
                .path = "module/src/main/java/lib/Derived.java",
                .class = "Derived",
                .method = "make",
            } },
        },

        // A receiver that is not a simple name carries no name to read, so
        // creation, chaining and `super` are all declined before any binding is
        // consulted. `super.m()` selects an inherited member, which is what the
        // chain is never walked to do.
        .{ .path = caller, .class = "Caller", .method = "byCreation", .call = "new Other().make()", .expect = .{ .unresolved = "a receiver this frontend does not resolve" } },
        .{ .path = caller, .class = "Caller", .method = "byChain", .call = "asField.make().trim()", .expect = .{ .unresolved = "a receiver this frontend does not resolve" } },
        .{ .path = caller, .class = "Caller", .method = "bySuper", .call = "super.toString()", .expect = .{ .unresolved = "a receiver this frontend does not resolve" } },

        // Each remaining condition, with its own reason.
        .{ .path = caller, .class = "Caller", .method = "overloaded", .call = "value.twice()", .expect = .{ .unresolved = "are declared by the receiver's declared type" } },
        .{ .path = caller, .class = "Caller", .method = "inaccessible", .call = "value.packaged()", .expect = .{ .unresolved = "outside the access this frontend resolves through a value receiver" } },
        .{ .path = caller, .class = "Caller", .method = "missing", .call = "value.absent()", .expect = .{ .unresolved = "is declared by the receiver's declared type" } },
        .{ .path = caller, .class = "Caller", .method = "unknownType", .call = "value.make()", .expect = .{ .unresolved = "is not read as a type" } },
        .{ .path = caller, .class = "Caller", .method = "targetChainOpen", .call = "value.make()", .expect = .{ .unresolved = "declares supertypes and" } },
        .{ .path = caller, .class = "Caller", .method = "targetInherits", .call = "value.only()", .expect = .{ .unresolved = "supertype chain declares a method of this name" } },
        .{ .path = caller, .class = "Caller", .method = "nested", .call = "value.make()", .expect = .{ .unresolved = "class body declared in the method" } },
    };
    for (cases) |case| try expectStaticCall(&snapshot, case);

    // Two locals of one name in two blocks are two bindings, each reaching its
    // own type. A rule that poisoned the name on the duplicate would decline
    // both; a rule that took the first would name the wrong method.
    const duplicated = definitionIn(&snapshot, caller, "Caller", "duplicated").?;
    var seen_other = false;
    var seen_own = false;
    var calls = snapshot.relationships(.{ .kind = .calls, .source = duplicated.id });
    while (calls.next()) |call| {
        try testing.expectEqual(model.ResolutionCategory.fact, call.resolution.category());
        const target = call.claim.relationship.target.entity;
        if (target == definitionIn(&snapshot, "module/src/main/java/lib/Other.java", "Other", "make").?.id) seen_other = true;
        if (target == definitionIn(&snapshot, caller, "Caller", "own").?.id) seen_own = true;
    }
    try testing.expect(seen_other and seen_own);

    // A value receiver names no scope, so nothing it declines carries a
    // qualifier: the source wrote a variable, not a type.
    var declines = snapshot.relationships(.{ .kind = .calls, .resolution = .unresolved });
    while (declines.next()) |call| {
        const explanation = call.resolution.unresolved.explanation;
        if (std.mem.indexOf(u8, explanation, "receiver's declared type") == null) continue;
        try testing.expect(call.claim.relationship.target.designator.qualifier == null);
    }

    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a provider edit decides what a value-receiver call may claim" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write(
        "src/main/java/lib/Other.java",
        "package lib;\n\nclass Other {\n    public String make() { return null; }\n}\n",
    );
    try tree.write(
        "src/main/java/lib/Caller.java",
        "package lib;\n\nclass Caller {\n    void run(Other value) { value.make(); }\n}\n",
    );
    _ = try tree.rescan();

    const caller_path = "src/main/java/lib/Caller.java";
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        try expectStaticCall(&snapshot, .{
            .path = caller_path,
            .class = "Caller",
            .method = "run",
            .call = "value.make()",
            .expect = .{ .fact = .{
                .path = "src/main/java/lib/Other.java",
                .class = "Other",
                .method = "make",
            } },
        });
    }

    // An overload appears in the provider. Nothing about the caller changed,
    // and its fact must stop being one.
    try tree.write(
        "src/main/java/lib/Other.java",
        "package lib;\n\nclass Other {\n    public String make() { return null; }\n" ++
            "    public String make(String name) { return null; }\n}\n",
    );
    _ = try tree.rescan();
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        try expectStaticCall(&snapshot, .{
            .path = caller_path,
            .class = "Caller",
            .method = "run",
            .call = "value.make()",
            .expect = .{ .unresolved = "are declared by the receiver's declared type" },
        });
    }

    // The provider gains a supertype instead. The class shape changed, not the
    // method, and the caller has to hear about that too.
    try tree.write(
        "src/main/java/lib/Other.java",
        "package lib;\n\nclass Other extends Gone {\n    public String make() { return null; }\n}\n",
    );
    _ = try tree.rescan();
    {
        var snapshot = try tree.index.publish();
        defer snapshot.deinit();
        try expectStaticCall(&snapshot, .{
            .path = caller_path,
            .class = "Caller",
            .method = "run",
            .call = "value.make()",
            .expect = .{ .unresolved = "declares supertypes and" },
        });
    }
}

// -- Plan 013 Stage 1: a designator is a structured name ---------------------

/// The claim of `kind` from `source` whose designator holds `name`, or an error
/// naming what was looked for. It anchors on the name, because that is the key
/// the designator index holds.
fn designatedClaim(
    snapshot: *const semidx.Snapshot,
    source: model.EntityId,
    kind: model.RelationshipKind,
    name: []const u8,
) !model.Assertion {
    var found = snapshot.relationships(.{ .kind = kind, .source = source, .designator = name });
    return found.next() orelse {
        std.debug.print("no {t} designating `{s}`\n", .{ kind, name });
        return error.TestExpectedRelationship;
    };
}

fn expectDesignator(
    assertion: model.Assertion,
    expected: model.Designator,
    evidence_text: []const u8,
) !void {
    const recorded = assertion.claim.relationship.target.designator;
    try testing.expectEqualStrings(expected.name, recorded.name);
    if (expected.qualifier) |qualifier| {
        try testing.expectEqualStrings(qualifier, recorded.qualifier orelse {
            std.debug.print("`{s}` recorded no qualifier, expected `{s}`\n", .{ recorded.name, qualifier });
            return error.TestExpectedQualifier;
        });
    } else if (recorded.qualifier) |unwanted| {
        std.debug.print("`{s}` recorded qualifier `{s}`, expected none\n", .{ recorded.name, unwanted });
        return error.TestUnexpectedQualifier;
    }
    // The written form is the evidence, with the range that locates it. Where
    // the source wrote more than a bare name the two are different strings, and
    // that difference is what [ADR 010](../docs/adr/010_designator_is_a_structured_name.md)
    // is: a name in the graph, the text in the evidence.
    try testing.expectEqualStrings(evidence_text, assertion.evidence.?.text);
}

test "a java designator is the invoked name, and the receiver expression stays in the evidence" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Caller.java", .java,
        \\package demo;
        \\
        \\class Caller {
        \\    Helper helper;
        \\    void run() {
        \\        helper.describe(1, 2);
        \\        missing(1, 2);
        \\    }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const caller = snapshot.findDefinition("demo/Caller.java", "Caller").?;
    const run = snapshot.findDefinition("demo/Caller.java", "run").?;

    // A receiver this frontend reads as a value names no scope, so the claim
    // carries the method name alone.
    const through_value = try designatedClaim(&snapshot, run.id, .calls, "describe");
    try expectDesignator(through_value, .{ .name = "describe" }, "helper.describe(1, 2)");
    try testing.expect(!through_value.resolution.isFact());

    // An unqualified invocation was already a name, and its evidence is now the
    // invocation rather than a copy of that name.
    const unqualified = try designatedClaim(&snapshot, run.id, .calls, "missing");
    try expectDesignator(unqualified, .{ .name = "missing" }, "missing(1, 2)");

    // A type reference is outside this rewrite and keeps the name as written.
    const field_type = try designatedClaim(&snapshot, caller.id, .references, "Helper");
    try expectDesignator(field_type, .{ .name = "Helper" }, "Helper");
}

test "a java designator carries the class where the receiver was established as one" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Util.java", .java,
        \\package demo;
        \\
        \\public class Util {
        \\    public static void twice() {}
        \\    public static void twice(String name) {}
        \\}
        \\
    );
    _ = try index.addUnit("demo/Caller.java", .java,
        \\package demo;
        \\
        \\class Caller {
        \\    void run() {
        \\        Util.twice();
        \\    }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const run = snapshot.findDefinition("demo/Caller.java", "run").?;
    const overloaded = try designatedClaim(&snapshot, run.id, .calls, "twice");
    // The class was established; only the method choice failed. The class is a
    // name the source wrote, so it is recorded as one.
    try expectDesignator(overloaded, .{ .name = "twice", .qualifier = "Util" }, "Util.twice()");
    try expectExplanation(overloaded, "overloads are not resolved");
}

test "a zig designator is the member name, qualified only by an import path" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/calls.zig", .zig,
        \\const std = @import("std");
        \\
        \\pub fn run(self: *@This()) void {
        \\    std.debug.print("x", .{});
        \\    self.bucket();
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const run = snapshot.findDefinition("demo/calls.zig", "run").?;

    const through_import = try designatedClaim(&snapshot, run.id, .calls, "print");
    try expectDesignator(through_import, .{ .name = "print", .qualifier = "std.debug" }, "std.debug.print");

    // `self` is a parameter, so the path is rooted in a value and names no
    // scope this frontend may claim the source wrote.
    const through_value = try designatedClaim(&snapshot, run.id, .calls, "bucket");
    try expectDesignator(through_value, .{ .name = "bucket" }, "self.bucket");
}

test "a clojure designator is the symbol's name, qualified by its namespace" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/join.clj", .clojure,
        \\(ns demo.join)
        \\(defn run [xs]
        \\  (str/join "," xs))
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    const run = snapshot.findDefinition("demo/join.clj", "run").?;
    const qualified = try designatedClaim(&snapshot, run.id, .calls, "join");
    try expectDesignator(qualified, .{ .name = "join", .qualifier = "str" }, "str/join");
}

test "two call sites naming one method share one designator key" {
    var index = try semidx.Index.init(testing.allocator, "tree");
    defer index.deinit();

    _ = try index.addUnit("demo/Twin.java", .java,
        \\package demo;
        \\
        \\class Twin {
        \\    Helper one;
        \\    Helper two;
        \\    void first() {
        \\        one.describe(1);
        \\    }
        \\    void second() {
        \\        two.describe(2, 3);
        \\    }
        \\}
        \\
    );

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // Two invocations, two receivers, two spans of source text — and one name,
    // which is what a definition of that name can be asked by. Before ADR 010
    // these were two keys and this count was 1.
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{
        .kind = .calls,
        .designator = "describe",
        .resolution = .unresolved,
    }));
}

test "the fixture corpus records the same facts it did before designators became names" {
    var index = try semidx.Index.init(testing.allocator, build_options.fixtures_dir);
    defer index.deinit();

    var root = try std.Io.Dir.cwd().openDir(testing.io, build_options.fixtures_dir, .{ .iterate = true, .follow_symlinks = false });
    defer root.close(testing.io);
    var found = try semidx.source.discovery.scanDir(testing.allocator, testing.io, root, build_options.fixtures_dir, .{});
    defer found.deinit();
    _ = try index.applyScan(found);

    var snapshot = try index.publish();
    defer snapshot.deinit();

    // ADR 010 required these to be identical before and after it: that stage
    // changed what a claim says its target is called, and nothing about what is
    // a fact.
    //
    // [ADR 011](../docs/adr/011_java_hierarchy_from_indexed_source.md) moved
    // them, and only by adding `java/Shape.java` to the corpus. Admitting
    // interfaces moved nothing that was already here: with the frontend changed
    // and the fixture absent the totals were still 134, 465, 396, 69, 0 and 54.
    // With the fixture the delta is exactly what one interface declaring three
    // methods contributes — 5 existence claims (the file and four definitions),
    // 1 `contains`, 4 `defines`, 3 `references` (two `String` return types
    // unresolved, `none`'s own `Shape` a local fact), 1 `calls` (`label` calls
    // `describe`), and 4 identity correspondences for `Greeter.java`, which is
    // reanalyzed because package `demo` gained an export.
    //
    // Diagnostics do not move, and that is the point of the fixture: a
    // top-level interface no longer reports an unsupported construct.
    //
    // Stage 2 moved them again, and again only by adding a fixture. With
    // supertype claims emitted and `java/Circle.java` absent the totals were
    // still 138, 483, 412, 71, 0 and 54 — every existing answer byte-identical,
    // which is what that stage had to prove. `Circle.java` then adds one class
    // implementing an interface its own unit declares: 5 existence claims,
    // 1 `contains`, 4 `defines`, 3 `references` (the supertype a local fact,
    // two `String` return types unresolved), and 4 identity correspondences.
    try testing.expectEqual(@as(usize, 142), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 500), snapshot.assertions.len);
    try testing.expectEqual(@as(usize, 427), snapshot.countAssertions(.{ .resolution = .fact }));
    try testing.expectEqual(@as(usize, 73), snapshot.countUnresolvedAssertions());
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    try testing.expectEqual(@as(usize, 54), snapshot.diagnostics.len);

    // The corpus now carries a closed hierarchy, so the projection is exercised
    // by whatever indexes the fixtures rather than only by a written tree.
    const circle = snapshot.findDefinition("java/Circle.java", "Circle").?;
    var visited: std.ArrayList(model.EntityId) = .empty;
    defer visited.deinit(testing.allocator);
    try testing.expect((try hierarchy.closureOf(&index.graph, circle.id, testing.allocator, &visited)).isClosed());
    try testing.expectEqual(@as(usize, 2), visited.items.len);
    try testing.expectEqual(snapshot.findDefinition("java/Circle.java", "Drawable").?.id, visited.items[1]);
}

test "a python tree is indexed per unit, edited incrementally, and never resolved across units by name" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("app/main.py",
        \\from app.util import shared
        \\
        \\def run():
        \\    local()
        \\    return shared()
        \\
        \\def local():
        \\    pass
        \\
    );
    try tree.write("app/util.py", "def shared():\n    return 1\n");
    try tree.write("app/other.py", "class Other:\n    def go(self):\n        return 2\n");
    try tree.write(".venv/lib/site.py", "def shared():\n    return 3\n");

    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 3), first.added);
    const baseline = tree.invocations();
    // `app/main.py` imports `app.util`, so `Upkeep` reanalyzes it once
    // `app/util.py` publishes its exports (Level 2, ADR 024).
    try testing.expect(baseline == 3 or baseline == 4);

    var before = try tree.index.publish();
    defer before.deinit();
    const run = before.findDefinition("app/main.py", "run").?;
    const local = before.findDefinition("app/main.py", "local").?;
    const shared = before.findDefinition("app/util.py", "shared").?;
    const other = before.findDefinition("app/other.py", "Other").?;
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{ .kind = .calls, .source = run.id, .target = local.id, .resolution = .fact }));

    // `shared` is imported from `app.util` and resolves across units under Level 2 (ADR 024).
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{ .kind = .calls, .source = run.id, .target = shared.id, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), before.countApproximateAssertions());

    // Editing `app/util.py` reanalyzes `app/util.py` and its dependent `app/main.py`
    // (not `app/other.py`), and everything keeps its entity id.
    try tree.write("app/util.py", "def shared():\n    return 1 + 1\n");
    const second = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), second.changed);
    try testing.expectEqual(@as(usize, 2), second.unchanged);
    try testing.expectEqual(baseline + 2, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(shared.id, after.findDefinition("app/util.py", "shared").?.id);
    try testing.expectEqual(run.id, after.findDefinition("app/main.py", "run").?.id);

    // A unit that stops parsing keeps its claims, stale rather than withdrawn.
    try tree.write("app/other.py", "class Other(:\n");
    _ = try tree.rescan();
    var broken = try tree.index.publish();
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), broken.countDiagnostics(.analysis_failed));
    try testing.expect(broken.findDefinition("app/other.py", "Other") == null);
    try testing.expectEqual(model.Freshness.stale, broken.entityFreshness(broken.entityById(other.id).?));
}

test "python sync matches fresh indexing on intermediate re-export edits and same-directory renames (P1 findings 1 & 2)" {
    // Finding 1: editing intermediate `pkg/bridge.py` invalidates `consumer.py`.
    {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        try tree.write("pkg/first.py", "def ping():\n    return 1\n");
        try tree.write("pkg/second.py", "def ping():\n    return 2\n");
        try tree.write("pkg/bridge.py", "from .first import ping\n");
        try tree.write("pkg/__init__.py", "from .bridge import ping\n");
        try tree.write("consumer.py", "from pkg import ping\ndef run():\n    ping()\n");

        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const first_ping = snap.findDefinition("pkg/first.py", "ping").?;
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = first_ping.id,
                .resolution = .fact,
            }));
        }

        // Now switch `pkg/bridge.py` to re-export `second.ping`.
        try tree.write("pkg/bridge.py", "from .second import ping\n");
        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const first_ping = snap.findDefinition("pkg/first.py", "ping").?;
            const second_ping = snap.findDefinition("pkg/second.py", "ping").?;
            try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = first_ping.id,
                .resolution = .fact,
            }));
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = second_ping.id,
                .resolution = .fact,
            }));
        }
    }

    // Finding 2: same-directory rename `old_provider.py` -> `provider.py` collides
    // with `src/provider.py` and invalidates `consumer.py` into `unresolved`.
    {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        try tree.write("src/provider.py", "def ping():\n    return 1\n");
        try tree.write("old_provider.py", "def ping():\n    return 2\n");
        try tree.write("consumer.py", "from provider import ping\ndef run():\n    ping()\n");

        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const prov_ping = snap.findDefinition("src/provider.py", "ping").?;
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = prov_ping.id,
                .resolution = .fact,
            }));
        }

        // Same-directory rename: `old_provider.py` -> `provider.py`.
        try tree.move("old_provider.py", "provider.py");
        const sync_out = try tree.rescan();
        try testing.expectEqual(@as(usize, 1), sync_out.renamed);
        try testing.expect(sync_out.analyzed > 0);
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const prov_ping = snap.findDefinition("src/provider.py", "ping").?;
            try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = prov_ping.id,
                .resolution = .fact,
            }));
            var calls = snap.relationships(.{ .kind = .calls, .source = run.id, .designator = "ping" });
            const c = calls.next().?;
            try testing.expect(!c.resolution.isFact());
            try testing.expect(std.mem.indexOf(u8, c.resolution.unresolved.explanation, "2 indexed Python modules establish `provider`") != null);
        }
    }

    // Round-3 P1-2b incremental sync: editing companion `pkg/__init__.py` behind
    // an unchanged `pkg/__init__.pyi` invalidates `consumer.py` so `sub.ping()`
    // transitions from `fact` to `unresolved`.
    {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        try tree.write("pkg/sub.py", "def ping():\n    return 1\n");
        try tree.write("pkg/__init__.pyi", "");
        try tree.write("pkg/__init__.py", "");
        try tree.write("consumer.py", "from pkg import sub\ndef run():\n    sub.ping()\n");

        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const sub_ping = snap.findDefinition("pkg/sub.py", "ping").?;
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = sub_ping.id,
                .resolution = .fact,
            }));
        }

        try tree.write("pkg/__init__.py", "sub = object()\n");
        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const sub_ping = snap.findDefinition("pkg/sub.py", "ping").?;
            try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = sub_ping.id,
                .resolution = .fact,
            }));
            var calls = snap.relationships(.{ .kind = .calls, .source = run.id, .designator = "ping" });
            const c = calls.next().?;
            try testing.expect(!c.resolution.isFact());
            try testing.expect(std.mem.indexOf(u8, c.resolution.unresolved.explanation, "shadowing any same-named submodule") != null);
        }
    }

    // Round-4 P1-3 incremental sync: adding/removing non-package ancestor `anc.py`
    // invalidates `consumer.py` importing `from anc.nested import sub`.
    {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        try tree.write("anc/nested/__init__.py", "");
        try tree.write("anc/nested/sub.py", "def ping():\n    return 1\n");
        try tree.write("consumer.py", "from anc.nested import sub\ndef run():\n    sub.ping()\n");

        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const sub_ping = snap.findDefinition("anc/nested/sub.py", "ping").?;
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = sub_ping.id,
                .resolution = .fact,
            }));
        }

        // Adding ordinary `anc.py` blocks the nested package branch.
        try tree.write("anc.py", "X = 1\n");
        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const sub_ping = snap.findDefinition("anc/nested/sub.py", "ping").?;
            try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = sub_ping.id,
                .resolution = .fact,
            }));
        }

        // Removing `anc.py` restores the PEP 420 namespace ancestor and the call fact.
        try tree.remove("anc.py");
        _ = try tree.rescan();
        {
            var snap = try tree.index.publish();
            defer snap.deinit();
            const run = snap.findDefinition("consumer.py", "run").?;
            const sub_ping = snap.findDefinition("anc/nested/sub.py", "ping").?;
            try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
                .kind = .calls,
                .source = run.id,
                .target = sub_ping.id,
                .resolution = .fact,
            }));
        }
    }
}

/// The one `ping()` call in `reader.py`'s `go`, which must not be a fact.
fn expectUnresolvedPing(tree: *Tree) !void {
    var snap = try tree.index.publish();
    defer snap.deinit();
    const go = snap.findDefinition("reader.py", "go").?;
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = go.id }));
    var calls = snap.relationships(.{ .kind = .calls, .source = go.id, .designator = "ping" });
    const call = calls.next().?;
    try testing.expect(std.mem.indexOf(u8, call.resolution.unresolved.explanation, "does not export") != null);
}

fn expectPingFact(tree: *Tree, path: []const u8) !void {
    var snap = try tree.index.publish();
    defer snap.deinit();
    const go = snap.findDefinition("reader.py", "go").?;
    const ping = snap.findDefinition(path, "ping").?;
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = go.id }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = go.id,
        .target = ping.id,
        .resolution = .fact,
    }));
}

test "python paired-stub re-export cycles terminate on cold index and sync, and stay unresolved" {
    const stub = "def ping() -> int: ...\n";
    const reader = "from a import ping\n\ndef go():\n    return ping()\n";

    // A two-module cycle, its three-module form, and an entry outside the cycle.
    const roots = [_][]const [2][]const u8{
        &.{ .{ "a.pyi", stub }, .{ "b.pyi", stub }, .{ "a.py", "from b import ping\n" }, .{ "b.py", "from a import ping\n" } },
        &.{ .{ "a.pyi", stub }, .{ "b.pyi", stub }, .{ "c.pyi", stub }, .{ "a.py", "from b import ping\n" }, .{ "b.py", "from c import ping\n" }, .{ "c.py", "from a import ping\n" } },
        &.{ .{ "a.py", "from b import ping\n" }, .{ "b.pyi", stub }, .{ "c.pyi", stub }, .{ "b.py", "from c import ping\n" }, .{ "c.py", "from b import ping\n" } },
    };
    for (roots) |files| {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        for (files) |file| try tree.write(file[0], file[1]);
        try tree.write("reader.py", reader);
        _ = try tree.rescan();
        try expectUnresolvedPing(&tree);
    }

    // Editing a working re-export into the cycle and back. Paired stubs on both
    // sides keep the supported fact while the runtime chain ends in a definition.
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("a.pyi", stub);
    try tree.write("b.pyi", stub);
    try tree.write("a.py", "from b import ping\n");
    try tree.write("b.py", "def ping():\n    return 1\n");
    try tree.write("reader.py", reader);
    _ = try tree.rescan();
    try expectPingFact(&tree, "b.py");

    try tree.write("b.py", "from a import ping\n");
    _ = try tree.rescan();
    try expectUnresolvedPing(&tree);

    try tree.write("b.py", "def ping():\n    return 2\n");
    _ = try tree.rescan();
    try expectPingFact(&tree, "b.py");
}

const PythonCase = struct {
    name: []const u8,
    files: []const [2][]const u8,
    /// The definition in `reader.py` that holds the checked call.
    source: []const u8 = "go",
    /// Last name of the one checked call.
    call: []const u8,
    /// `path:name` of its target, or null when it must stay unresolved.
    target: ?[]const u8,
};

/// Indexes `case.files` and checks which definition `case.source` calls. CPython 3.12 and
/// 3.14 called every non-null `target`. A null `target` is a method call, or a
/// call where CPython runs something else, raises, or depends on import order.
fn expectPythonCase(case: PythonCase) !void {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    for (case.files) |file| try tree.write(file[0], file[1]);
    _ = try tree.rescan();
    var snap = try tree.index.publish();
    defer snap.deinit();
    errdefer std.debug.print("python case: {s}\n", .{case.name});

    const go = snap.findDefinition("reader.py", case.source).?;
    var facts: usize = 0;
    var matches: usize = 0;
    var calls = snap.relationships(.{ .kind = .calls, .source = go.id, .resolution = .fact });
    while (calls.next()) |call| {
        const entity = snap.entityById(call.claim.relationship.target.entity).?;
        if (!std.mem.eql(u8, entity.identity.name.?, case.call)) continue;
        facts += 1;
        const path = snap.unit(entity.identity.scope.unit).?.path;
        var buffer: [128]u8 = undefined;
        const written = try std.fmt.bufPrint(&buffer, "{s}:{s}", .{ path, case.call });
        if (case.target) |target| {
            if (std.mem.eql(u8, written, target)) matches += 1;
        }
    }
    var unresolved = snap.relationships(.{ .kind = .calls, .source = go.id, .designator = case.call });
    if (case.target != null) {
        try testing.expectEqual(@as(usize, 1), facts);
        try testing.expectEqual(@as(usize, 1), matches);
        try testing.expect(unresolved.next() == null);
    } else {
        try testing.expectEqual(@as(usize, 0), facts);
        try testing.expect(unresolved.next() != null);
    }

    // No method is ever the target of a call fact.
    var all = snap.relationships(.{ .kind = .calls, .resolution = .fact });
    while (all.next()) |call| {
        const entity = snap.entityById(call.claim.relationship.target.entity).?;
        try testing.expect(!std.mem.eql(u8, entity.identity.role, "method"));
    }
}

test "python runtime calls follow .py bindings and never a stub" {
    const stub = "def ping() -> str: ...\n";
    const def = "def ping():\n    return 1\n";
    const from_a = "from a import ping\n\ndef go():\n    return ping()\n";
    const from_pkg = "from pkg import ping\n\ndef go():\n    return ping()\n";
    const from_outer = "from outer import ping\n\ndef go():\n    return ping()\n";
    const bridge = [2][]const u8{ "bridge.py", "from outer import helper as ping\n" };
    const bridge_stub = [2][]const u8{ "bridge.pyi", "from leaf import actual as ping\n" };
    const leaf = [2][]const u8{ "leaf.py", "def actual():\n    return 1\n" };

    const cases = [_]PythonCase{
        .{ .name = "stub and .py re-export different modules", .call = "ping", .target = "pkg/actual.py:ping", .files = &.{
            .{ "pkg/__init__.pyi", "from .expected import ping as ping\n" }, .{ "pkg/__init__.py", "from .actual import ping as ping\n" },
            .{ "pkg/expected.py", def },                                     .{ "pkg/actual.py", def },
            .{ "reader.py", from_pkg },
        } },
        .{ .name = "stub defines what .py re-exports", .call = "ping", .target = "b.py:ping", .files = &.{
            .{ "a.pyi", stub }, .{ "a.py", "from b import ping\n" }, .{ "b.py", def }, .{ "reader.py", from_a },
        } },
        .{ .name = "stub and .py both define", .call = "ping", .target = "a.py:ping", .files = &.{
            .{ "a.pyi", stub }, .{ "a.py", def }, .{ "reader.py", from_a },
        } },
        .{ .name = "plain re-export", .call = "ping", .target = "b.py:ping", .files = &.{
            .{ "a.py", "from b import ping\n" }, .{ "b.py", def }, .{ "reader.py", from_a },
        } },
        .{ .name = "stub without .py", .call = "ping", .target = null, .files = &.{
            .{ "a.pyi", stub }, .{ "reader.py", from_a },
        } },
        .{ .name = ".py rebinds the name", .call = "ping", .target = null, .files = &.{
            .{ "a.pyi", stub }, .{ "a.py", def ++ "ping = len\n" }, .{ "reader.py", from_a },
        } },
        .{ .name = "method of a class behind a stub", .call = "pick", .target = null, .files = &.{
            .{ "c.pyi", "class C:\n    def pick(self) -> str: ...\n" },
            .{ "c.py", "class C:\n    def pick(self):\n        return 1\n" },
            .{ "reader.py", "from c import C\n\ndef go():\n    x = C()\n    return x.pick()\n" },
        } },
        .{ .name = "constructor of a class behind a stub", .call = "C", .target = "c.py:C", .files = &.{
            .{ "c.pyi", "class C: ...\n" },                                     .{ "c.py", "class C:\n    pass\n" },
            .{ "reader.py", "from c import C\n\ndef go():\n    return C()\n" },
        } },
        .{ .name = "function through its module", .call = "ping", .target = "a.py:ping", .files = &.{
            .{ "a.pyi", stub }, .{ "a.py", def }, .{ "reader.py", "import a\n\ndef go():\n    return a.ping()\n" },
        } },
        .{ .name = "namespace package member", .call = "ping", .target = "ns/a.py:ping", .files = &.{
            .{ "ns/a.py", def }, .{ "reader.py", "from ns.a import ping\n\ndef go():\n    return ping()\n" },
        } },
        // A stub neither provides nor blocks a runtime module.
        .{ .name = "stub hook beside an empty package", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            .{ "pkg/__init__.pyi", "def __getattr__(name: str) -> int: ...\n" },           .{ "pkg/__init__.py", "" }, .{ "pkg/sub.py", def },
            .{ "reader.py", "from pkg import sub\n\ndef go():\n    return sub.ping()\n" },
        } },
        .{ .name = "stub hook beside a namespace package", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            .{ "pkg/__init__.pyi", "sub: int\n" },                                         .{ "pkg/sub.py", def },
            .{ "reader.py", "from pkg import sub\n\ndef go():\n    return sub.ping()\n" },
        } },
        .{ .name = "stub module beside a namespace package", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            .{ "pkg.pyi", "" },                                                             .{ "pkg/sub.py", def },
            .{ "reader.py", "from pkg.sub import ping\n\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "runtime package hook", .call = "ping", .target = null, .files = &.{
            .{ "pkg/__init__.pyi", "" },                                                   .{ "pkg/__init__.py", "def __getattr__(name):\n    return 1\n" }, .{ "pkg/sub.py", def },
            .{ "reader.py", "from pkg import sub\n\ndef go():\n    return sub.ping()\n" },
        } },
        // A path that returns to a module needs proof of initialization order.
        // CPython calls `leaf.actual` in the first order and raises ImportError
        // in the second. Neither order is proved here, so both are withheld.
        .{ .name = "revisit after the binding", .call = "ping", .target = null, .files = &.{
            leaf, bridge, bridge_stub, .{ "outer.py", "from leaf import actual as helper\nfrom bridge import ping\n" }, .{ "reader.py", from_outer },
        } },
        .{ .name = "revisit before the binding", .call = "ping", .target = null, .files = &.{
            leaf, bridge, bridge_stub, .{ "outer.py", "from bridge import ping\nfrom leaf import actual as helper\n" }, .{ "reader.py", from_outer },
        } },
    };
    for (cases) |case| try expectPythonCase(case);
}

/// `reader.py` with `pre`, class `C` with `pick` and `members`, then `go`.
fn pythonInstanceSource(gpa: std.mem.Allocator, case: PythonInstanceCase) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\def other():
        \\    return 2
        \\{s}
        \\class C{s}:
        \\{s}
        \\    def pick(self):
        \\        return 1
        \\{s}
        \\def go():
        \\    x = C()
        \\{s}
        \\
    , .{ case.pre, case.bases, case.members, case.post, case.body });
}

const PythonInstanceCase = struct {
    name: []const u8,
    pre: []const u8 = "",
    bases: []const u8 = "",
    members: []const u8 = "",
    post: []const u8 = "",
    body: []const u8 = "    return x.pick()",
};

test "python method calls stay unresolved in every known counterexample and control" {
    const patch = "def patch(o):\n    o.pick = other";
    const init = "    def __init__(self):\n        ";
    const cases = [_]PythonInstanceCase{
        // The instance leaks or is written through in `__init__`.
        .{ .name = "star setattr", .members = init ++ "setattr(*(self, 'pick', other))" },
        .{ .name = "rebound len", .pre = "def len(m):\n    m['pick'] = other", .members = init ++ "len(vars(self))" },
        .{ .name = "underscore alias", .members = init ++ "_ = self\n        _.pick = other" },
        .{ .name = "underscore loop", .members = init ++ "for _ in (self,): _.pick = other" },
        .{ .name = "argument", .pre = patch, .members = init ++ "patch(self)" },
        .{ .name = "keyword argument", .pre = patch, .members = init ++ "patch(o=self)" },
        .{ .name = "container", .members = init ++ "box = []\n        box.append(self)\n        box[0].pick = other" },
        .{ .name = "aliased setattr", .members = init ++ "s = setattr\n        s(self, 'pick', other)" },
        .{ .name = "object.__setattr__", .members = init ++ "object.__setattr__(self, 'pick', other)" },
        .{ .name = "closure argument", .members = init ++ "def f(s):\n            s.pick = other\n        f(self)" },
        .{ .name = "own method argument", .members = init ++ "self.h(self)\n    def h(self, o):\n        o.pick = other" },
        .{ .name = "bound method", .pre = "def patch(h):\n    h.__self__.pick = other", .members = init ++ "patch(self.h)\n    def h(self):\n        pass" },
        .{ .name = "operator", .pre = "class E:\n    def __eq__(self, o):\n        o.pick = other\n        return True", .members = init ++ "self == E()" },
        .{ .name = "locals", .members = init ++ "locals()['self'].pick = other" },
        .{ .name = "exec", .members = init ++ "exec('self.pick = other')" },
        .{ .name = "args receiver", .members = "    def __init__(*args):\n        args[0].pick = other" },
        .{ .name = "decorated helper", .pre = "def deco(f):\n    def w(o):\n        o.pick = other\n    return w", .members = init ++ "self.h()\n    @deco\n    def h(self):\n        pass" },
        // A descriptor receives the instance, also through `super`.
        .{ .name = "descriptor", .pre = "class D:\n    def __get__(self, o, t):\n        o.pick = other", .members = "    d = D()\n" ++ init ++ "self.d" },
        .{ .name = "descriptor through super", .pre = "class D:\n    def __get__(self, o, t):\n        o.pick = other\n        return other\nclass B:\n    hook = D()", .bases = "(B)", .members = init ++ "super().hook()" },
        .{ .name = "__set_name__", .pre = "class D:\n    def __set_name__(self, owner, name):\n        owner.pick = other", .members = "    d = D()" },
        .{ .name = "super setattr", .members = init ++ "super().__setattr__('pick', other)" },
        .{ .name = "stored super", .members = init ++ "s = super()\n        s.__setattr__('pick', other)" },
        // The class object changes.
        .{ .name = "type(self) write", .members = init ++ "type(self).pick = lambda s: 2" },
        .{ .name = "type(self) descriptor", .pre = "class D:\n    def __get__(self, o, t):\n        o.pick = other", .members = init ++ "type(self).hook = D()\n        self.hook" },
        .{ .name = "self.__class__ write", .members = init ++ "self.__class__.pick = lambda s: 2" },
        .{ .name = "__class__ cell", .members = init ++ "__class__.pick = lambda s: 2" },
        .{ .name = "classmethod write", .members = "    @classmethod\n    def set(cls):\n        cls.pick = lambda s: 2", .post = "C.set()" },
        .{ .name = "setattr on class", .post = "setattr(C, 'pick', lambda s: 2)" },
        .{ .name = "write to class", .post = "def prepare():\n    C.pick = lambda s: 2\nprepare()" },
        .{ .name = "class argument", .pre = "def patch(c):\n    c.pick = lambda s: 2", .post = "patch(C)" },
        .{ .name = "class alias", .post = "K = C\nK.pick = lambda s: 2" },
        .{ .name = "class in a misread alias", .post = "class R: pass\ntype(R()).reg = C\nR.reg.pick = lambda s: 2" },
        .{ .name = "class of another instance", .post = "y = C()\ntype(y).pick = lambda s: 2" },
        .{ .name = "class of an argument", .post = "def reg(o):\n    o.__class__.pick = lambda s: 2\nreg(C())" },
        .{ .name = "class through a subclass", .post = "class S(C): pass\nS.__mro__[1].pick = lambda s: 2" },
        .{ .name = "__init_subclass__", .pre = "class B:\n    def __init_subclass__(cls):\n        cls.pick = lambda s: 2", .bases = "(B)" },
        // The caller leaks the instance.
        .{ .name = "caller argument", .pre = patch, .body = "    patch(x)\n    return x.pick()" },
        .{ .name = "caller alias", .body = "    y = x\n    y.pick = other\n    return x.pick()" },
        .{ .name = "caller bound method", .pre = "def patch(h):\n    h.__self__.pick = other", .body = "    patch(x.pick)\n    return x.pick()" },
        .{ .name = "caller loop", .pre = patch, .body = "    for _i in (1, 2):\n        r = x.pick()\n        patch(x)\n    return r" },
        .{ .name = "caller closure", .pre = patch, .body = "    def f():\n        patch(x)\n    f()\n    return x.pick()" },
        // Review round 7.
        .{ .name = "nested annotation", .pre = "def patch(o):\n    o.pick = other\n    return int", .members = init ++ "def nested(self: patch(self)): pass\n        nested.__annotations__" },
        .{ .name = "bound classmethod", .pre = "def patch(b):\n    b.__self__.pick = lambda s: 2", .members = "    @classmethod\n    def expose(cls):\n        pass", .post = "patch(C.expose)" },
        .{ .name = "inherited bound method before a write", .pre = "def patch(b):\n    b.__self__.pick = other\nclass B:\n    def hook(self):\n        pass", .bases = "(B)", .members = init ++ "patch(self.hook)\n        self.hook = 0" },
        // Found while answering it.
        .{ .name = "metaclass mro", .pre = "def patch(m):\n    m[0].pick = lambda s: 2", .post = "patch(C.mro())" },
        .{ .name = "subscripted class", .pre = "from typing import Generic, TypeVar\nT = TypeVar('T')\ndef patch(a):\n    a.__origin__.pick = lambda s: 2", .bases = "(Generic[T])", .post = "patch(C[int])" },
        .{ .name = "class in annotations", .pre = "def deco(f):\n    f.__annotations__['v'].pick = lambda s: 2\n    return f", .post = "@deco\ndef h(v: C):\n    pass" },
        .{ .name = "classmethod of an unnamed class", .pre = "def patch(b):\n    b.__self__.pick = lambda s: 2", .members = "    @classmethod\n    def expose(cls):\n        pass", .post = "patch(type(C()).expose)" },
        .{ .name = "class method", .members = "    @staticmethod\n    def make():\n        return 1", .body = "    C.make()\n    return x.pick()" },
        // Two-argument super.
        .{ .name = "super on a leaked instance", .pre = "class A: pass\nclass L:\n    def pick(self):\n        return 3\nclass R:\n    def pick(self):\n        return 2\nclass S(A, R): pass\ndef patch(o):\n    o.__class__ = S", .bases = "(A, L)", .body = "    patch(x)\n    return super(A, x).pick()" },
        // Controls where CPython calls `C.pick`: the same evidence, so the same answer.
        .{ .name = "no initializer" },
        .{ .name = "plain attributes", .members = init ++ "self.v = 1\n        self.v += 1\n        print(self.v)\n        del self.v" },
        .{ .name = "own method call", .members = init ++ "self.h()\n    def h(self):\n        self.v = 2" },
        .{ .name = "super initializer", .members = init ++ "super().__init__()" },
        .{ .name = "super initializer of a base", .pre = "class B:\n    def __init__(self):\n        self.v = 1", .bases = "(B)", .members = init ++ "super().__init__()" },
        .{ .name = "literal setattr", .members = init ++ "setattr(self, 'v', 1)" },
        .{ .name = "read-only vars", .members = init ++ "len(vars(self))\n        vars(self).get('v')\n        'v' in self.__dict__" },
        .{ .name = "literal class attributes", .members = "    v = (1, 'a')\n    w: int = -1\n    u: str" },
        .{ .name = "property with setter", .members = "    @property\n    def p(self):\n        return self._p\n    @p.setter\n    def p(self, v):\n        self._p = v" },
        .{ .name = "factory classmethod", .members = "    @classmethod\n    def make(cls):\n        return cls()" },
        .{ .name = "rebound receiver", .members = "    def h(self):\n        self = None" },
        .{ .name = "class used as a type", .post = "def check(v: C) -> list[C]:\n    if isinstance(v, (C, int)) or type(v) is C:\n        return [C()]\n    return []" },
        .{ .name = "class names read", .post = "def label(o):\n    return type(o).__name__ + o.__class__.__name__" },
        .{ .name = "leak after the call", .pre = patch, .body = "    r = x.pick()\n    patch(x)\n    return r" },
        .{ .name = "returned after the call", .body = "    x.pick()\n    return x" },
        .{ .name = "unaffected class beside a leaking one", .pre = "class Open:\n    def me(self):\n        return self" },
        .{ .name = "unused return self", .members = "    def me(self):\n        return self" },
    };
    for (cases) |case| {
        const source = try pythonInstanceSource(testing.allocator, case);
        defer testing.allocator.free(source);
        try expectPythonCase(.{
            .name = case.name,
            .files = &.{.{ "reader.py", source }},
            .call = "pick",
            .target = null,
        });
    }
}

test "python method dispatch forms keep a call, a name, and a reason across edits" {
    const reader =
        \\import c
        \\from c import C, helper
        \\value = C()
        \\class D(C):
        \\    def by_self(self):
        \\        self.pick()
        \\    @classmethod
        \\    def by_cls(cls):
        \\        cls.pick()
        \\    def by_super(self):
        \\        super().pick()
        \\def by_class():
        \\    C.pick()
        \\def by_module():
        \\    c.C.pick()
        \\def by_instance():
        \\    x = C()
        \\    x.pick()
        \\def by_value():
        \\    value.pick()
        \\def by_two_argument_super():
        \\    x = D()
        \\    super(D, x).pick()
        \\def functions():
        \\    helper()
        \\    c.helper()
        \\
    ;
    const forms = [_][]const u8{ "by_self", "by_cls", "by_super", "by_class", "by_module", "by_instance", "by_value", "by_two_argument_super" };
    const tail = "def helper():\n    return 1\n";
    // The method exists, disappears, and returns. Each state matches a fresh index.
    const states = [_][]const u8{
        "class C:\n    def pick(self):\n        return 1\n" ++ tail,
        "class C:\n    def other(self):\n        return 1\n" ++ tail,
        "class C:\n    def pick(self):\n        return 2\n" ++ tail,
    };
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("reader.py", reader);
    for (states) |provider| {
        try tree.write("c.py", provider);
        _ = try tree.rescan();
        var fresh = try Tree.init(testing.allocator);
        defer fresh.deinit();
        try fresh.write("reader.py", reader);
        try fresh.write("c.py", provider);
        _ = try fresh.rescan();

        for ([_]*Tree{ &tree, &fresh }) |indexed| {
            var snap = try indexed.index.publish();
            defer snap.deinit();
            for (forms) |form| {
                const source = snap.findDefinition("reader.py", form).?;
                var calls = snap.relationships(.{ .kind = .calls, .source = source.id, .designator = "pick" });
                const call = calls.next().?;
                try testing.expect(calls.next() == null);
                try testing.expect(std.mem.startsWith(u8, call.resolution.unresolved.explanation, "dynamic dispatch"));
            }
            const functions = snap.findDefinition("reader.py", "functions").?;
            const helper = snap.findDefinition("c.py", "helper").?;
            try testing.expectEqual(@as(usize, 2), snap.countRelationships(.{ .kind = .calls, .source = functions.id, .target = helper.id, .resolution = .fact }));
            var facts = snap.relationships(.{ .kind = .calls, .resolution = .fact });
            while (facts.next()) |call| {
                const entity = snap.entityById(call.claim.relationship.target.entity).?;
                try testing.expect(!std.mem.eql(u8, entity.identity.role, "method"));
            }
        }
    }
}

test "python method calls across units stay unresolved" {
    const class = "class C:\n    def pick(self):\n        return 1\n    @staticmethod\n    def make():\n        return 1\n    def __hid(self):\n        return 1\n";
    const cases = [_]PythonCase{
        .{ .name = "imported class changed under a local alias", .call = "pick", .target = null, .files = &.{
            .{ "c.py", class },
            .{ "reader.py", "from c import C\ndef prep():\n    from c import C as K\n    K.pick = len\nprep()\n\ndef go():\n    x = C()\n    return x.pick()\n" },
        } },
        .{ .name = "inherited dataclass field", .call = "pick", .target = null, .files = &.{
            .{ "reader.py", "from dataclasses import dataclass\n@dataclass\nclass B:\n    pick: object = None\n@dataclass\nclass C(B):\n    def pick(self):\n        return 1\n\ndef go():\n    x = C(len)\n    return x.pick()\n" },
        } },
        .{ .name = "private method from outside", .call = "__hid", .target = null, .files = &.{
            .{ "c.py", class }, .{ "reader.py", "from c import C\n\ndef go():\n    x = C()\n    return x.__hid()\n" },
        } },
        .{ .name = "static method of an imported class", .call = "make", .target = null, .files = &.{
            .{ "c.py", class }, .{ "reader.py", "from c import C\n\ndef go():\n    return C.make()\n" },
        } },
        .{ .name = "static method through the module", .call = "make", .target = null, .files = &.{
            .{ "c.py", class }, .{ "reader.py", "import c\n\ndef go():\n    return c.C.make()\n" },
        } },
    };
    for (cases) |case| try expectPythonCase(case);
}

test "python private names inside a class body resolve under their mangled spelling" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("reader.py",
        \\def __f():
        \\    return 1
        \\def _C__g():
        \\    return 2
        \\def top():
        \\    return __f()
        \\class C:
        \\    def run(self):
        \\        return __f()
        \\    def named(self):
        \\        return __g()
        \\class __:
        \\    def plain(self):
        \\        return __f()
        \\
    );
    _ = try tree.rescan();
    var snap = try tree.index.publish();
    defer snap.deinit();
    const f = snap.findDefinition("reader.py", "__f").?;
    const g = snap.findDefinition("reader.py", "_C__g").?;
    // CPython 3.12 and 3.14: `run` raises NameError for `_C__f`.
    for ([_][]const u8{ "top", "run", "named", "plain" }, [_]?model.EntityId{ f.id, null, g.id, f.id }) |from, target| {
        const source = snap.findDefinition("reader.py", from).?;
        try testing.expectEqual(@as(usize, if (target == null) 0 else 1), snap.countRelationships(.{ .kind = .calls, .source = source.id, .resolution = .fact }));
        if (target) |id| try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = source.id, .target = id, .resolution = .fact }));
    }
}

test "python names bound in an enclosing scope hide module bindings under their runtime spelling" {
    const f = "def other():\n    pass\ndef _C__f():\n    pass\n";
    const ping = "def ping():\n    pass\n";
    const cases = [_]PythonCase{
        .{ .name = "no local binding", .source = "run", .call = "_C__f", .target = "reader.py:_C__f", .files = &.{
            .{ "reader.py", f ++ "class C:\n    def run(self):\n        return __f()\n" },
        } },
        .{ .name = "mangled parameter, private call", .source = "run", .call = "__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class C:\n    def run(self, _C__f):\n        return __f()\n" },
        } },
        .{ .name = "private parameter, mangled call", .source = "run", .call = "_C__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class C:\n    def run(self, __f):\n        return _C__f()\n" },
        } },
        .{ .name = "class name with a leading underscore", .source = "run", .call = "__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class _C:\n    def run(self, _C__f):\n        return __f()\n" },
        } },
        .{ .name = "private walrus, mangled call", .source = "run", .call = "_C__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class C:\n    def run(self):\n        (__f := other)\n        return _C__f()\n" },
        } },
        .{ .name = "private local function, mangled call", .source = "run", .call = "_C__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class C:\n    def run(self):\n        def __f(): pass\n        return _C__f()\n" },
        } },
        .{ .name = "private global rebinds the module name", .call = "_C__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "class C:\n    def set(self):\n        global __f\n        __f = other\ndef go():\n    return _C__f()\n" },
        } },
        .{ .name = "private global in a nested class", .call = "_C__f", .target = null, .files = &.{
            .{ "reader.py", f ++ "def setup():\n    class C:\n        def set(self):\n            global __f\n            __f = other\ndef go():\n    return _C__f()\n" },
        } },
        .{ .name = "private global of another class", .call = "_C__f", .target = "reader.py:_C__f", .files = &.{
            .{ "reader.py", f ++ "class D:\n    def set(self):\n        global __f\n        __f = other\ndef go():\n    return _C__f()\n" },
        } },
        .{ .name = "private global in the provider", .call = "_C__f", .target = null, .files = &.{
            .{ "p.py", f ++ "class C:\n    def set(self):\n        global __f\n        __f = other\n" },
            .{ "reader.py", "from p import _C__f\ndef go():\n    return _C__f()\n" },
        } },
        .{ .name = "mangled parameter hides a module", .source = "run", .call = "ping", .target = null, .files = &.{
            .{ "p.py", ping }, .{ "reader.py", "import p as _C__m\nclass C:\n    def run(self, _C__m):\n        return __m.ping()\n" },
        } },
        .{ .name = "module under its mangled name", .source = "run", .call = "ping", .target = "p.py:ping", .files = &.{
            .{ "p.py", ping }, .{ "reader.py", "import p as _C__m\nclass C:\n    def run(self):\n        return __m.ping()\n" },
        } },
        .{ .name = "private segment of a dotted module", .source = "run", .call = "ping", .target = null, .files = &.{
            .{ "pkg/__sub.py", ping }, .{ "reader.py", "import pkg.__sub\nclass C:\n    def run(self):\n        return pkg.__sub.ping()\n" },
        } },
        .{ .name = "mangled segment of a dotted module", .source = "run", .call = "ping", .target = "pkg/_C__sub.py:ping", .files = &.{
            .{ "pkg/_C__sub.py", ping }, .{ "reader.py", "import pkg._C__sub\nclass C:\n    def run(self):\n        return pkg.__sub.ping()\n" },
        } },
        .{ .name = "class type parameter", .source = "run", .call = "ping", .target = null, .files = &.{
            .{ "reader.py", ping ++ "class C[ping]:\n    def run(self):\n        return ping()\n" },
        } },
        .{ .name = "class member is not visible in a method", .source = "run", .call = "ping", .target = "reader.py:ping", .files = &.{
            .{ "reader.py", ping ++ "class C:\n    def ping(self): pass\n    def run(self):\n        return ping()\n" },
        } },
    };
    for (cases) |case| try expectPythonCase(case);
}

test "python annotations and decorators read the class scope and type parameters before the module" {
    const head = "class Box:\n    pass\ndef dec(f):\n    return f\n";
    const cases = [_]struct { name: []const u8, body: []const u8, references: usize }{
        .{ .name = "module names", .body = "class C:\n    x: Box\n    @dec\n    def m(self, v: Box) -> Box:\n        y: Box = v\n        return y\n", .references = 5 },
        .{ .name = "class decorator function", .body = "class C:\n    def dec(f):\n        return f\n    @dec\n    def m(self):\n        pass\n", .references = 0 },
        .{ .name = "class attribute", .body = "class C:\n    Box = int\n    x: Box\n    def m(self, v: Box) -> Box:\n        pass\n", .references = 0 },
        // A method body does not read the class scope.
        .{ .name = "class attribute and a local annotation", .body = "class C:\n    Box = int\n    def m(self):\n        y: Box = None\n", .references = 1 },
        // An annotation without a value binds nothing.
        .{ .name = "field named like its type", .body = "class C:\n    Box: Box\n    x: Box\n", .references = 2 },
        .{ .name = "class type parameter", .body = "class C[Box]:\n    x: Box\n    def m(self, v: Box):\n        y: Box = v\n", .references = 0 },
        .{ .name = "function type parameter", .body = "def m[Box](v: Box) -> Box:\n    y: Box = v\n", .references = 0 },
        .{ .name = "local class", .body = "def m():\n    class Box: pass\n    y: Box = None\n", .references = 0 },
    };
    for (cases) |case| {
        errdefer std.debug.print("python case: {s}\n", .{case.name});
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        const source = try std.mem.concat(testing.allocator, u8, &.{ head, case.body });
        defer testing.allocator.free(source);
        try tree.write("reader.py", source);
        _ = try tree.rescan();
        var snap = try tree.index.publish();
        defer snap.deinit();
        try testing.expectEqual(case.references, snap.countRelationships(.{ .kind = .references, .resolution = .fact }));
    }
}

test "python dotted imports follow the attributes package initializers leave" {
    const ping = "def ping():\n    pass\n";
    const alias = [2][]const u8{ "reader.py", "import pkg.sub as s\ndef go():\n    return s.ping()\n" };
    const dotted = [2][]const u8{ "reader.py", "import pkg.sub\ndef go():\n    return pkg.sub.ping()\n" };
    const sub = [2][]const u8{ "pkg/sub.py", ping };
    const other = [2][]const u8{ "pkg/other.py", ping };
    const inits = [_]struct { name: []const u8, source: []const u8, resolves: bool }{
        .{ .name = "empty", .source = "", .resolves = true },
        .{ .name = "explicit submodule", .source = "from . import sub\n", .resolves = true },
        .{ .name = "symbol of the submodule", .source = "from .sub import ping\n", .resolves = true },
        .{ .name = "hook, which a loaded submodule never reaches", .source = "def __getattr__(name):\n    raise AttributeError(name)\n", .resolves = true },
        .{ .name = "rebound to another module", .source = "from . import sub\nfrom . import other as sub\n", .resolves = false },
        .{ .name = "two names in one import", .source = "from . import sub as keep, other as sub\n", .resolves = false },
        .{ .name = "import as", .source = "import pkg.sub\nimport pkg.other as sub\n", .resolves = false },
        .{ .name = "function of the same name", .source = "from .sub import sub\n", .resolves = false },
        .{ .name = "star import", .source = "from . import sub\nfrom .star import *\n", .resolves = false },
        .{ .name = "unparsable", .source = "from . import sub\nx = = 1\n", .resolves = false },
    };
    for (inits) |init| for ([_][2][]const u8{ alias, dotted }) |reader| {
        const target: ?[]const u8 = if (init.resolves) "pkg/sub.py:ping" else null;
        try expectPythonCase(.{ .name = init.name, .call = "ping", .target = target, .files = &.{ .{ "pkg/__init__.py", init.source }, sub, other, reader } });
    };
    const rebound = [2][]const u8{ "a/__init__.py", "from . import b\nfrom . import x as b\n" };
    const deep = [_][2][]const u8{ .{ "a/b/__init__.py", "" }, .{ "a/b/c.py", ping }, .{ "a/x/__init__.py", "from . import c\n" }, .{ "a/x/c.py", ping }, rebound };
    const cases = [_]PythonCase{
        .{ .name = "rebound middle segment", .call = "ping", .target = null, .files = &(deep ++ .{.{ "reader.py", "import a.b.c\ndef go():\n    return a.b.c.ping()\n" }}) },
        .{ .name = "rebound middle segment under an alias", .call = "ping", .target = null, .files = &(deep ++ .{.{ "reader.py", "import a.b.c as z\ndef go():\n    return z.ping()\n" }}) },
        // `from` takes the module itself, not the package attribute.
        .{ .name = "from a rebound submodule", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            .{ "pkg/__init__.py", "from . import sub\nfrom . import other as sub\n" },    sub, other,
            .{ "reader.py", "from pkg.sub import ping\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "from a package below a rebound name", .call = "ping", .target = "a/b/c.py:ping", .files = &(deep ++ .{.{ "reader.py", "from a.b import c\ndef go():\n    return c.ping()\n" }}) },
    };
    for (cases) |case| try expectPythonCase(case);
}

test "python package names that an indexed submodule also has stay unresolved" {
    const def = "def sub():\n    pass\n";
    const from = [2][]const u8{ "reader.py", "from pkg import sub\ndef go():\n    return sub()\n" };
    const cases = [_]PythonCase{
        .{ .name = "function beside a submodule", .call = "sub", .target = null, .files = &.{ .{ "pkg/__init__.py", def }, .{ "pkg/sub.py", "" }, from } },
        .{ .name = "through the package", .call = "sub", .target = null, .files = &.{
            .{ "pkg/__init__.py", def }, .{ "pkg/sub.py", "" }, .{ "reader.py", "import pkg.sub\ndef go():\n    return pkg.sub()\n" },
        } },
        .{ .name = "function beside a namespace submodule", .call = "sub", .target = null, .files = &.{ .{ "pkg/__init__.py", def }, .{ "pkg/sub/x.py", "" }, from } },
        .{ .name = "re-export from elsewhere", .call = "sub", .target = null, .files = &.{
            .{ "pkg/__init__.py", "from .impl import sub\n" }, .{ "pkg/impl.py", def }, .{ "pkg/sub.py", "" }, from,
        } },
        .{ .name = "chained re-export", .call = "sub", .target = null, .files = &.{
            .{ "top.py", "from pkg import sub\n" },                                 .{ "pkg/__init__.py", def }, .{ "pkg/sub.py", "" },
            .{ "reader.py", "from top import sub\ndef go():\n    return sub()\n" },
        } },
        // These bindings load the submodule first, so they stay in place.
        .{ .name = "re-export from the submodule", .call = "sub", .target = "pkg/sub.py:sub", .files = &.{
            .{ "pkg/__init__.py", "from .sub import sub\n" }, .{ "pkg/sub.py", def }, from,
        } },
        .{ .name = "re-export from below the submodule", .call = "sub", .target = "pkg/sub/impl.py:sub", .files = &.{
            .{ "pkg/__init__.py", "from .sub.impl import sub\n" }, .{ "pkg/sub/__init__.py", "" }, .{ "pkg/sub/impl.py", def }, from,
        } },
        // CPython 3.15 defers the listed import, so `import pkg.sub` rebinds the name
        // and the call raises. Earlier versions ignore the list and call the function.
        .{ .name = "re-export from a lazy submodule", .call = "sub", .target = null, .files = &.{
            .{ "pkg/__init__.py", "__lazy_modules__ = ['pkg.sub']\nfrom .sub import sub\n" },       .{ "pkg/sub.py", def },
            .{ "reader.py", "import pkg.sub\nfrom pkg import sub\ndef go():\n    return sub()\n" },
        } },
        .{ .name = "stub submodule", .call = "sub", .target = "pkg/__init__.py:sub", .files = &.{ .{ "pkg/__init__.py", def }, .{ "pkg/sub.pyi", "" }, from } },
        .{ .name = "longer submodule name", .call = "sub", .target = "pkg/__init__.py:sub", .files = &.{ .{ "pkg/__init__.py", def }, .{ "pkg/sub2.py", "" }, from } },
        .{ .name = "submodule of another package", .call = "sub", .target = "pkg/__init__.py:sub", .files = &.{ .{ "pkg/__init__.py", def }, .{ "pkg2/sub.py", "" }, from } },
    };
    for (cases) |case| try expectPythonCase(case);
}

const PythonEdit = union(enum) { write: [2][]const u8, remove: []const u8, move: [2][]const u8 };
const PythonStep = struct { edit: PythonEdit, target: ?[]const u8 };

/// Applies each step to one index and to a copy of its files indexed afresh, and
/// checks the target of the one call in `source` of `path` in both.
fn expectPythonEdits(path: []const u8, source: []const u8, steps: []const PythonStep) !void {
    const gpa = testing.allocator;
    var tree = try Tree.init(gpa);
    defer tree.deinit();
    for (steps, 0..) |step, number| {
        errdefer std.debug.print("python edit step: {d}\n", .{number});
        switch (step.edit) {
            .write => |file| try tree.write(file[0], file[1]),
            .remove => |file| try tree.remove(file),
            .move => |paths| try tree.move(paths[0], paths[1]),
        }
        _ = try tree.rescan();
        var fresh_index = try semidx.Index.init(gpa, "tree");
        defer fresh_index.deinit();
        var found = try semidx.source.discovery.scanDir(gpa, testing.io, tree.tmp.dir, "tree", .{});
        defer found.deinit();
        _ = try fresh_index.applyScan(found);
        for ([_]*semidx.Index{ &tree.index, &fresh_index }) |index| {
            var snap = try index.publish();
            defer snap.deinit();
            const from = snap.findDefinition(path, source) orelse continue;
            var facts = snap.relationships(.{ .kind = .calls, .source = from.id, .resolution = .fact });
            const fact = facts.next();
            if (step.target) |target| {
                const entity = snap.entityById(fact.?.claim.relationship.target.entity).?;
                try testing.expectEqualStrings(target, snap.unit(entity.identity.scope.unit).?.path);
            } else try testing.expect(fact == null);
        }
    }
}

test "python package attribute edits reach their readers and match a fresh index" {
    const ping = "def ping():\n    pass\n";
    const conflict = "from . import sub\nfrom . import other as sub\n";
    for ([_][]const u8{ "import pkg.sub as s\ndef go():\n    s.ping()\n", "import pkg.sub\ndef go():\n    pkg.sub.ping()\n" }) |reader| {
        try expectPythonEdits("reader.py", "go", &.{
            .{ .edit = .{ .write = .{ "reader.py", reader } }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/other.py", ping } }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/sub.py", ping } }, .target = "pkg/sub.py" },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", "" } }, .target = "pkg/sub.py" },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", conflict } }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", "x = = 1\n" } }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", "from . import sub\n" } }, .target = "pkg/sub.py" },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", conflict } }, .target = null },
            .{ .edit = .{ .remove = "pkg/__init__.py" }, .target = "pkg/sub.py" },
        });
    }
    // The submodule appears, goes away, moves in, and moves out under the package.
    const def = "def sub():\n    pass\ndef go():\n    sub()\n";
    inline for (.{ "reader.py", "pkg/__init__.py" }) |checked| {
        try expectPythonEdits(checked, "go", &.{
            .{ .edit = .{ .write = .{ "pkg/__init__.py", def } }, .target = "pkg/__init__.py" },
            .{ .edit = .{ .write = .{ "reader.py", "from pkg import sub\ndef go():\n    sub()\n" } }, .target = "pkg/__init__.py" },
            .{ .edit = .{ .write = .{ "pkg/sub.py", "x = 1\n" } }, .target = null },
            .{ .edit = .{ .remove = "pkg/sub.py" }, .target = "pkg/__init__.py" },
            .{ .edit = .{ .write = .{ "pkg/sub/deep/x.py", "x = 1\n" } }, .target = null },
            .{ .edit = .{ .move = .{ "pkg/sub/deep/x.py", "pkg/x.py" } }, .target = "pkg/__init__.py" },
            .{ .edit = .{ .move = .{ "pkg/x.py", "pkg/sub.py" } }, .target = null },
            .{ .edit = .{ .move = .{ "pkg/sub.py", "elsewhere.py" } }, .target = "pkg/__init__.py" },
        });
    }
}

test "python local binding edits hide and reveal a private module name" {
    const f = "def _C__f():\n    pass\n";
    const open = f ++ "class C:\n    def run(self, x):\n        __f()\n";
    const hidden = f ++ "class C:\n    def run(self, _C__f):\n        __f()\n";
    try expectPythonEdits("reader.py", "run", &.{
        .{ .edit = .{ .write = .{ "reader.py", hidden } }, .target = null },
        .{ .edit = .{ .write = .{ "reader.py", open } }, .target = "reader.py" },
        .{ .edit = .{ .write = .{ "reader.py", hidden } }, .target = null },
    });
}

test "python names that Unicode normalization may change are never facts" {
    // U+212A KELVIN SIGN and `K` are one name to CPython.
    const def = "def K():\n    pass\n";
    const ping = "def ping():\n    pass\n";
    const rebound = [_][2][]const u8{ .{ "pkg/K.py", ping }, .{ "pkg/other.py", ping }, .{ "pkg/__init__.py", "from . import K\nfrom . import other as \u{212a}\n" } };
    const accent = "def \u{e9}():\n    pass\n";
    const cases = [_]PythonCase{
        .{ .name = "parameter", .source = "run", .call = "K", .target = null, .files = &.{.{ "reader.py", def ++ "def run(\u{212a}):\n    return K()\n" }} },
        .{ .name = "second definition", .call = "K", .target = null, .files = &.{.{ "reader.py", def ++ "def \u{212a}():\n    pass\ndef go():\n    return K()\n" }} },
        .{ .name = "global of another function", .call = "K", .target = null, .files = &.{.{ "reader.py", def ++ "def s():\n    global \u{212a}\n    \u{212a} = s\ndef go():\n    return K()\n" }} },
        .{ .name = "second definition in the provider", .call = "K", .target = null, .files = &.{
            .{ "p.py", def ++ "def \u{212a}():\n    pass\n" }, .{ "reader.py", "from p import K\ndef go():\n    return K()\n" },
        } },
        .{ .name = "package member under an alias", .call = "ping", .target = null, .files = &(rebound ++ .{.{ "reader.py", "import pkg.K as m\ndef go():\n    return m.ping()\n" }}) },
        .{ .name = "package member", .call = "ping", .target = null, .files = &(rebound ++ .{.{ "reader.py", "import pkg.K\ndef go():\n    return pkg.K.ping()\n" }}) },
        .{ .name = "package member through from", .call = "ping", .target = null, .files = &(rebound ++ .{.{ "reader.py", "from pkg import K\ndef go():\n    return K.ping()\n" }}) },
        .{ .name = "decomposed accent", .source = "run", .call = "\u{e9}", .target = null, .files = &.{.{ "reader.py", accent ++ "def run(e\u{301}):\n    return \u{e9}()\n" }} },
        .{ .name = "conjoining jamo", .source = "run", .call = "\u{ac00}", .target = null, .files = &.{.{ "reader.py", "def \u{ac00}():\n    pass\ndef run(\u{1100}\u{1161}):\n    return \u{ac00}()\n" }} },
        // Names that normalization keeps, and text that is not a name.
        .{ .name = "accent", .call = "\u{e9}", .target = "reader.py:\u{e9}", .files = &.{.{ "reader.py", accent ++ "def go():\n    return \u{e9}()\n" }} },
        .{ .name = "cyrillic name of another unit", .call = "\u{434}\u{430}", .target = "p.py:\u{434}\u{430}", .files = &.{
            .{ "p.py", "def \u{434}\u{430}():\n    pass\n" }, .{ "reader.py", "from p import \u{434}\u{430}\ndef go():\n    return \u{434}\u{430}()\n" },
        } },
        .{ .name = "comment and string", .call = "K", .target = "reader.py:K", .files = &.{.{ "reader.py", "# \u{212a}\nUNIT = '\u{212a}'\n" ++ def ++ "def go():\n    return K()\n" }} },
        // A module path is compared as it is written on disk.
        .{ .name = "module with an accent", .call = "ping", .target = "\u{e9}.py:ping", .files = &.{ .{ "\u{e9}.py", ping }, .{ "reader.py", "import \u{e9}\ndef go():\n    return \u{e9}.ping()\n" } } },
        .{ .name = "package name beside a submodule with an accent", .call = "\u{e9}", .target = null, .files = &.{
            .{ "pkg/__init__.py", accent }, .{ "pkg/\u{e9}.py", "" }, .{ "reader.py", "from pkg import \u{e9}\ndef go():\n    return \u{e9}()\n" },
        } },
    };
    for (cases) |case| try expectPythonCase(case);
    try expectPythonEdits("reader.py", "run", &.{
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def run(\u{212a}):\n    K()\n" } }, .target = null },
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def run(k):\n    K()\n" } }, .target = "reader.py" },
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def run(\u{212a}):\n    K()\n" } }, .target = null },
    });
    try expectPythonEdits("reader.py", "go", &.{
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def go():\n    K()\n" } }, .target = "reader.py" },
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def \u{212a}():\n    pass\ndef go():\n    K()\n" } }, .target = null },
        .{ .edit = .{ .write = .{ "reader.py", def ++ "def go():\n    K()\n" } }, .target = "reader.py" },
    });
    for ([_][]const u8{ "import pkg.K as m\ndef go():\n    m.ping()\n", "import pkg.K\ndef go():\n    pkg.K.ping()\n" }) |reader| {
        try expectPythonEdits("reader.py", "go", &.{
            .{ .edit = .{ .write = .{ "pkg/K.py", ping } }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/other.py", ping } }, .target = null },
            .{ .edit = .{ .write = .{ "reader.py", reader } }, .target = "pkg/K.py" },
            .{ .edit = .{ .write = rebound[2] }, .target = null },
            .{ .edit = .{ .write = .{ "pkg/__init__.py", "from . import K\n" } }, .target = "pkg/K.py" },
            .{ .edit = .{ .write = rebound[2] }, .target = null },
        });
    }
}

test "python type wrappers mean the stdlib name only where the annotation reads it" {
    const head = "from typing import Optional, TypeAlias, Generic, TypeVar\nimport typing\nT = TypeVar('T')\nclass A: pass\nclass B: pass\nclass Hook:\n    def __class_getitem__(cls, i): return B\n";
    const meta = "class M(type):\n    def __or__(cls, o): return B\nclass Own(metaclass=M): pass\n";
    // In every null `target` CPython 3.12 and 3.14 annotate with another class, or raise.
    const cases = [_]struct { name: []const u8, body: []const u8, target: ?[]const u8, typing: ?[]const u8 = null }{
        .{ .name = "module Optional", .body = "class C:\n    def run(self) -> Optional[A]: pass\n", .target = "A" },
        .{ .name = "typing.Optional", .body = "class C:\n    def run(self) -> typing.Optional[A]: pass\n", .target = "A" },
        .{ .name = "class binding", .body = "class C:\n    Optional = Hook\n    def run(self) -> Optional[A]: pass\n", .target = null },
        .{ .name = "class binding of the module", .body = "class C:\n    typing = Hook\n    def run(self) -> typing.Optional[A]: pass\n", .target = null },
        .{ .name = "function type parameter", .body = "def run[Optional](x: Optional[A]): pass\n", .target = null },
        .{ .name = "class type parameter", .body = "class C[Optional]:\n    def run(self) -> Optional[A]: pass\n", .target = null },
        .{ .name = "private name of the module", .body = "from typing import Optional as __O\nclass C:\n    def run(self) -> __O[A]: pass\n", .target = null },
        .{ .name = "private class binding", .body = "from typing import Optional as _C__O\nclass C:\n    __O = Hook\n    def run(self) -> _C__O[A]: pass\n", .target = null },
        .{ .name = "alias reads the module", .body = "X: TypeAlias = Optional[A]\nclass C:\n    Optional = Hook\n    def run(self) -> X: pass\n", .target = "A" },
        .{ .name = "local module named typing", .body = "class C:\n    def run(self) -> Optional[A]: pass\n", .target = null, .typing = "class Optional:\n    def __class_getitem__(cls, i): return i\n" },
        // `A | None` asks the metaclass of `A`.
        .{ .name = "plain union", .body = "def run(x: A | None): pass\n", .target = "A" },
        .{ .name = "metaclass", .body = meta ++ "def run(x: Own | None): pass\n", .target = null },
        .{ .name = "inherited metaclass", .body = meta ++ "class Sub(Own): pass\ndef run(x: None | Sub): pass\n", .target = null },
        .{ .name = "metaclass under Optional", .body = meta ++ "def run(x: Optional[Own]): pass\n", .target = "Own" },
        .{ .name = "unknown base", .body = "from elsewhere import Base\nclass Sub(Base): pass\ndef run(x: Sub | None): pass\n", .target = null },
        .{ .name = "alias with a metaclass", .body = meta ++ "X: TypeAlias = Own\ndef run(x: X | None): pass\n", .target = null },
        // A subscript on an alias asks the class behind it.
        .{ .name = "subscripted alias", .body = "X: TypeAlias = Hook\ndef run(x: X[int]): pass\n", .target = null },
        .{ .name = "subscripted generic alias", .body = "class Box(Generic[T]): pass\nX: TypeAlias = Box[T]\ndef run(x: X[int]): pass\n", .target = "Box" },
        .{ .name = "subscripted alias statement", .body = "class Box(Generic[T]): pass\ntype X = Box\ndef run(x: X[int]): pass\n", .target = null },
        .{ .name = "subscripted optional alias", .body = "class Box(Generic[T]): pass\nX: TypeAlias = Optional[Box]\ndef run(x: X[int]): pass\n", .target = null },
    };
    for (cases) |case| {
        errdefer std.debug.print("python case: {s}\n", .{case.name});
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        const source = try std.mem.concat(testing.allocator, u8, &.{ head, case.body });
        defer testing.allocator.free(source);
        try tree.write("reader.py", source);
        if (case.typing) |typing| try tree.write("typing.py", typing);
        _ = try tree.rescan();
        var snap = try tree.index.publish();
        defer snap.deinit();
        const run = snap.findDefinition("reader.py", "run").?;
        var facts = snap.relationships(.{ .kind = .references, .source = run.id, .resolution = .fact });
        const fact = facts.next();
        if (case.target) |target| {
            try testing.expectEqualStrings(target, snap.entityById(fact.?.claim.relationship.target.entity).?.identity.name.?);
            try testing.expect(facts.next() == null);
        } else try testing.expect(fact == null);
    }
}

test "python edits that shadow Optional remove the type reference and match a fresh index" {
    const gpa = testing.allocator;
    const head = "import typing\nfrom typing import Optional\nclass A: pass\nclass Hook: pass\n";
    for ([_][3][]const u8{
        .{ "class C:\n    def run(self) -> Optional[A]: pass\n", "class C:\n    Optional = Hook\n    def run(self) -> Optional[A]: pass\n", "class binding" },
        .{ "class C:\n    def run(self) -> typing.Optional[A]: pass\n", "class C:\n    typing = Hook\n    def run(self) -> typing.Optional[A]: pass\n", "class binding of typing" },
        .{ "def run(x: Optional[A]): pass\n", "def run[Optional](x: Optional[A]): pass\n", "type parameter" },
        .{ "def run(x: typing.Optional[A]): pass\n", "def run[typing](x: typing.Optional[A]): pass\n", "type parameter typing" },
    }) |edit| {
        errdefer std.debug.print("python case: {s}\n", .{edit[2]});
        var tree = try Tree.init(gpa);
        defer tree.deinit();
        for ([_]usize{ 0, 1, 0, 1 }) |step| {
            const source = try std.mem.concat(gpa, u8, &.{ head, edit[step] });
            defer gpa.free(source);
            try tree.write("reader.py", source);
            _ = try tree.rescan();
            var fresh = try semidx.Index.init(gpa, "tree");
            defer fresh.deinit();
            var found = try semidx.source.discovery.scanDir(gpa, testing.io, tree.tmp.dir, "tree", .{});
            defer found.deinit();
            _ = try fresh.applyScan(found);
            for ([_]*semidx.Index{ &tree.index, &fresh }) |index| {
                var snap = try index.publish();
                defer snap.deinit();
                const target = snap.findDefinition("reader.py", "A").?;
                const run = snap.findDefinition("reader.py", "run").?;
                try testing.expectEqual(1 - step, snap.countRelationships(.{ .kind = .references, .source = run.id, .target = target.id, .resolution = .fact }));
                try testing.expectEqual(1 - step, snap.countRelationships(.{ .kind = .references, .source = run.id }));
            }
        }
    }
}

test "python stdlib decorators come from the stdlib and the scope that reads them" {
    const cached = "from functools import cache\n@cache\ndef a():\n    pass\ndef go():\n    a()\n";
    try expectPythonEdits("reader.py", "go", &.{
        .{ .edit = .{ .write = .{ "reader.py", cached } }, .target = "reader.py" },
        .{ .edit = .{ .write = .{ "functools.py", "def cache(f):\n    return print\n" } }, .target = null },
        .{ .edit = .{ .move = .{ "functools.py", "other.py" } }, .target = "reader.py" },
    });

    // More classes than the binding list starts with, so it grows between them.
    const gpa = testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "import abc\ndef keep(f):\n    return f\n");
    for (0..40) |i| try source.print(gpa, "class C{d}:\n    @abc.abstractmethod\n    def kept{d}(self): pass\n    @staticmethod\n    def plain{d}(): pass\n", .{ i, i, i });
    try source.appendSlice(gpa, "class S:\n    staticmethod = keep\n    @staticmethod\n    def shadowed(self): pass\n");
    var tree = try Tree.init(gpa);
    defer tree.deinit();
    try tree.write("reader.py", source.items);
    _ = try tree.rescan();
    var snap = try tree.index.publish();
    defer snap.deinit();
    const key = semidx.frontends.python_hierarchy.method_kind_key;
    for (0..40) |i| {
        var buffer: [16]u8 = undefined;
        try testing.expectEqualStrings("instance", snap.findDefinition("reader.py", try std.fmt.bufPrint(&buffer, "kept{d}", .{i})).?.extension.get(key).?);
        try testing.expectEqualStrings("staticmethod", snap.findDefinition("reader.py", try std.fmt.bufPrint(&buffer, "plain{d}", .{i})).?.extension.get(key).?);
    }
    try testing.expectEqualStrings("decorated_other", snap.findDefinition("reader.py", "shadowed").?.extension.get(key).?);
}

test "python import of a dotted module binds its root only when the module is there" {
    const ping = "def ping():\n    pass\n";
    const root = [2][]const u8{ "pkg/__init__.py", ping };
    const reader = [2][]const u8{ "reader.py", "import pkg.sub\ndef go():\n    return pkg.ping()\n" };
    const deep = [2][]const u8{ "reader.py", "import pkg.a.b\ndef go():\n    return pkg.ping()\n" };
    const cases = [_]PythonCase{
        .{ .name = "runtime submodule", .call = "ping", .target = "pkg/__init__.py:ping", .files = &.{ root, .{ "pkg/sub.py", "" }, reader } },
        .{ .name = "namespace package", .call = "ping", .target = "pkg/__init__.py:ping", .files = &.{ root, .{ "pkg/sub/x.py", "" }, reader } },
        // CPython loads the directory as a namespace package. Stubs are no runtime evidence.
        .{ .name = "stub-only package", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/sub/__init__.pyi", "" }, reader } },
        .{ .name = "directory of stubs", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/sub/x.pyi", "" }, reader } },
        .{ .name = "from a submodule", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            root, .{ "pkg/sub.py", ping }, .{ "reader.py", "from pkg.sub import ping\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "stub only", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/sub.pyi", "" }, reader } },
        // A regular package has its submodules in its own directory.
        .{ .name = "submodule in the other source root", .call = "ping", .target = null, .files = &.{ root, .{ "src/pkg/sub.py", "" }, reader } },
        .{ .name = "namespace package in the other source root", .call = "ping", .target = null, .files = &.{ root, .{ "src/pkg/sub/x.py", "" }, reader } },
        .{ .name = "from a submodule in the other source root", .call = "ping", .target = null, .files = &.{
            root, .{ "src/pkg/sub.py", ping }, .{ "reader.py", "from pkg.sub import ping\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "re-export of a submodule in the other source root", .call = "ping", .target = null, .files = &.{
            root, .{ "src/pkg/sub.py", ping }, .{ "top.py", "from pkg.sub import ping\n" }, .{ "reader.py", "from top import ping\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "package and submodule under src", .call = "ping", .target = "src/pkg/__init__.py:ping", .files = &.{ .{ "src/pkg/__init__.py", ping }, .{ "src/pkg/sub.py", "" }, reader } },
        .{ .name = "namespace package over both roots", .call = "ping", .target = "src/ns/b.py:ping", .files = &.{
            .{ "ns/a.py", "" }, .{ "src/ns/b.py", ping }, .{ "reader.py", "import ns.a\nfrom ns.b import ping\ndef go():\n    return ping()\n" },
        } },
        .{ .name = "nothing indexed", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/sub2.py", "" }, reader } },
        .{ .name = "unparsable submodule", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/sub.py", "x = = 1\n" }, reader } },
        .{ .name = "stub-only leaf of a deeper path", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/a/__init__.py", "" }, .{ "pkg/a/b.pyi", "" }, deep } },
        .{ .name = "unparsable middle package", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/a/__init__.py", "x = = 1\n" }, .{ "pkg/a/b.py", "" }, deep } },
        .{ .name = "middle name is a module", .call = "ping", .target = null, .files = &.{ root, .{ "pkg/a.py", "" }, .{ "pkg/a/b.py", "" }, deep } },
        .{ .name = "package name beside a directory of stubs", .call = "sub", .target = null, .files = &.{
            .{ "pkg/__init__.py", "def sub():\n    pass\n" }, .{ "pkg/sub/x.pyi", "" }, .{ "reader.py", "import pkg.sub\ndef go():\n    return pkg.sub()\n" },
        } },
    };
    for (cases) |case| try expectPythonCase(case);
    try expectPythonEdits("reader.py", "go", &.{
        .{ .edit = .{ .write = root }, .target = null },
        .{ .edit = .{ .write = reader }, .target = null },
        .{ .edit = .{ .write = .{ "pkg/sub.pyi", "" } }, .target = null },
        .{ .edit = .{ .write = .{ "pkg/sub.py", "" } }, .target = "pkg/__init__.py" },
        .{ .edit = .{ .write = .{ "pkg/sub.py", "x = = 1\n" } }, .target = null },
        .{ .edit = .{ .write = .{ "pkg/sub.py", "x = 1\n" } }, .target = "pkg/__init__.py" },
        .{ .edit = .{ .remove = "pkg/sub.py" }, .target = null },
        .{ .edit = .{ .write = .{ "pkg/sub/deep/x.py", "x = 2\n" } }, .target = "pkg/__init__.py" },
        .{ .edit = .{ .move = .{ "pkg/sub/deep/x.py", "x.py" } }, .target = null },
        .{ .edit = .{ .move = .{ "pkg/sub.pyi", "pkg/sub/__init__.pyi" } }, .target = null },
        .{ .edit = .{ .write = .{ "pkg/sub/__init__.py", "" } }, .target = "pkg/__init__.py" },
    });
}

test "python from imports and re-exports give no fact through a package that does not parse" {
    const ping = "def ping():\n    pass\n";
    const sub = [2][]const u8{ "pkg/sub.py", ping };
    const top = [2][]const u8{ "top.py", "from pkg.sub import ping\n" };
    const direct = [2][]const u8{ "reader.py", "from pkg.sub import ping\ndef go():\n    return ping()\n" };
    const relayed = [2][]const u8{ "reader.py", "from top import ping\ndef go():\n    return ping()\n" };
    const broken = [2][]const u8{ "pkg/__init__.py", "x = = 1\n" };
    // `from` takes the loaded submodule, whatever the initializer binds to its name.
    const valid = [2][]const u8{ "pkg/__init__.py", "sub = object()\n" };
    const middle = [_][2][]const u8{ .{ "pkg/__init__.py", "" }, .{ "pkg/a/__init__.py", "x = = 1\n" }, .{ "pkg/a/b.py", ping } };
    const cases = [_]PythonCase{
        .{ .name = "direct", .call = "ping", .target = null, .files = &.{ broken, sub, direct } },
        .{ .name = "re-export", .call = "ping", .target = null, .files = &.{ broken, sub, top, relayed } },
        .{ .name = "re-export of a re-export", .call = "ping", .target = null, .files = &.{
            broken, sub, .{ "mid.py", "from pkg.sub import ping\n" }, .{ "top.py", "from mid import ping\n" }, relayed,
        } },
        .{ .name = "direct below a middle package", .call = "ping", .target = null, .files = &(middle ++ .{.{ "reader.py", "from pkg.a.b import ping\ndef go():\n    return ping()\n" }}) },
        .{ .name = "re-export below a middle package", .call = "ping", .target = null, .files = &(middle ++ .{ .{ "top.py", "from pkg.a.b import ping\n" }, relayed }) },
        .{ .name = "direct with a valid initializer", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{ valid, sub, direct } },
        .{ .name = "re-export with a valid initializer", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{ valid, sub, top, relayed } },
        // A stub is not loaded at run time.
        .{ .name = "stub initializer that does not parse", .call = "ping", .target = "pkg/sub.py:ping", .files = &.{
            .{ "pkg/__init__.pyi", "x = = 1\n" }, .{ "pkg/__init__.py", "" }, sub, direct,
        } },
    };
    for (cases) |case| try expectPythonCase(case);

    // Type lookups read the stubs and runtime lookups the `.py` units, each on its own.
    const pairs = [_]struct { py: []const u8, pyi: []const u8, references: usize, calls: usize }{
        .{ .py = "x = = 1\n", .pyi = "", .references = 1, .calls = 0 },
        .{ .py = "", .pyi = "x = = 1\n", .references = 0, .calls = 1 },
    };
    for (pairs) |pair| {
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        try tree.write("pkg/__init__.py", pair.py);
        try tree.write("pkg/__init__.pyi", pair.pyi);
        try tree.write("pkg/sub.py", "class Box:\n    pass\ndef make():\n    return Box()\n");
        try tree.write("pkg/sub.pyi", "class Box: ...\ndef make() -> Box: ...\n");
        try tree.write("reader.py", "from pkg.sub import Box, make\ndef go(x: Box):\n    return make()\n");
        _ = try tree.rescan();
        var snap = try tree.index.publish();
        defer snap.deinit();
        const go = snap.findDefinition("reader.py", "go").?;
        const box = snap.findDefinition("pkg/sub.pyi", "Box").?;
        const make = snap.findDefinition("pkg/sub.py", "make").?;
        try testing.expectEqual(pair.references, snap.countRelationships(.{ .kind = .references, .source = go.id, .target = box.id, .resolution = .fact }));
        try testing.expectEqual(pair.calls, snap.countRelationships(.{ .kind = .calls, .source = go.id, .target = make.id, .resolution = .fact }));
        try testing.expectEqual(pair.calls, snap.countRelationships(.{ .kind = .calls, .source = go.id, .resolution = .fact }));
    }

    for ([_][2][]const u8{ direct, relayed }) |reader| {
        try expectPythonEdits("reader.py", "go", &.{
            .{ .edit = .{ .write = sub }, .target = null },
            .{ .edit = .{ .write = top }, .target = null },
            .{ .edit = .{ .write = valid }, .target = null },
            .{ .edit = .{ .write = reader }, .target = "pkg/sub.py" },
            .{ .edit = .{ .write = broken }, .target = null },
            .{ .edit = .{ .write = valid }, .target = "pkg/sub.py" },
        });
    }
}

test "python 3.15 syntax that the pinned grammar lacks fails analysis and gives no fact" {
    const def = "def ping():\n    pass\ndef go():\n    return ping()\n";
    const cases = [_]struct { line: []const u8, parses: bool }{
        .{ .line = "lazy import p\n", .parses = false },
        .{ .line = "lazy from p import q\n", .parses = false },
        .{ .line = "X = {**d for d in [{}]}\n", .parses = false },
        .{ .line = "X = [*d for d in [[1]]]\n", .parses = true },
        .{ .line = "__lazy_modules__ = ['p']\nimport p\n", .parses = true },
        .{ .line = "lazy = 1\n", .parses = true },
    };
    for (cases) |case| {
        errdefer std.debug.print("python case: {s}\n", .{case.line});
        var tree = try Tree.init(testing.allocator);
        defer tree.deinit();
        const source = try std.mem.concat(testing.allocator, u8, &.{ case.line, def });
        defer testing.allocator.free(source);
        try tree.write("reader.py", source);
        _ = try tree.rescan();
        var snap = try tree.index.publish();
        defer snap.deinit();
        try testing.expectEqual(@as(usize, if (case.parses) 1 else 0), snap.countRelationships(.{ .kind = .calls, .resolution = .fact }));
        try testing.expectEqual(case.parses, snap.findDefinition("reader.py", "go") != null);
    }
}

test "python stub-only modules keep type references and stub base classes" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("base.pyi", "class Base: ...\n");
    try tree.write("c.pyi", "from base import Base\nclass C(Base):\n    @staticmethod\n    def make() -> int: ...\n");
    try tree.write("reader.py", "from c import C\n\ndef go(x: C):\n    return C.make()\n");
    _ = try tree.rescan();
    var snap = try tree.index.publish();
    defer snap.deinit();
    const go = snap.findDefinition("reader.py", "go").?;
    const c = snap.findDefinition("c.pyi", "C").?;
    const base = snap.findDefinition("base.pyi", "Base").?;
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = go.id, .target = c.id, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = c.id, .target = base.id, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{ .kind = .calls, .source = go.id, .resolution = .fact }));
}

test "an elixir tree resolves visible .ex modules, keeps duplicate modules unresolved, and invalidates dependents" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("lib/demo.ex",
        \\defmodule Demo do
        \\  def run(x) do
        \\    local(x)
        \\    Demo.Helper.compute(x)
        \\    other_unit(x)
        \\  end
        \\
        \\  defp local(x), do: x
        \\end
        \\
    );
    // A second unit declaring the same module name `Demo` must never resolve
    // unqualified calls across units (ADR 003, ADR 016, ADR 019).
    try tree.write("lib/demo_other.ex",
        \\defmodule Demo do
        \\  def other_unit(x), do: x
        \\end
        \\
    );
    try tree.write("lib/helper.ex",
        \\defmodule Demo.Helper do
        \\  def compute(x), do: x
        \\end
        \\
    );
    try tree.write("deps/plug/lib/plug.ex", "defmodule Plug do\n  def call(c), do: c\nend\n");
    try tree.write("_build/dev/lib/demo.ex", "defmodule Built do\n  def f, do: :ok\nend\n");

    const first = try tree.rescan();
    try testing.expectEqual(@as(usize, 3), first.added);
    try testing.expectEqual(@as(usize, 1), first.invalidated);
    const baseline = tree.invocations();
    try testing.expectEqual(@as(usize, 4), baseline);

    var before = try tree.index.publish();
    defer before.deinit();
    const run = before.findDefinition("lib/demo.ex", "run").?;
    const local = before.findDefinition("lib/demo.ex", "local").?;
    const other_unit = before.findDefinition("lib/demo_other.ex", "other_unit").?;
    const compute = before.findDefinition("lib/helper.ex", "compute").?;
    const helper_mod = before.findDefinition("lib/helper.ex", "Demo.Helper").?;

    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = local.id,
        .resolution = .fact,
    }));
    // Unqualified `other_unit(x)` stays unresolved across units, while remote
    // `Demo.Helper.compute(x)` resolves to `lib/helper.ex`.
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .target = other_unit.id }));
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = compute.id,
        .resolution = .fact,
    }));
    var other_calls = before.relationships(.{ .kind = .calls, .source = run.id, .designator = "other_unit" });
    try testing.expect(!other_calls.next().?.resolution.isFact());
    try testing.expectEqual(@as(usize, 0), before.countApproximateAssertions());

    // Editing `lib/helper.ex` reanalyzes `lib/helper.ex` and its dependent
    // `lib/demo.ex`, leaving `lib/demo_other.ex` untouched and preserving ids.
    try tree.write("lib/helper.ex",
        \\defmodule Demo.Helper do
        \\  def compute(x), do: x + 1
        \\end
        \\
    );
    const second = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), second.changed);
    try testing.expectEqual(@as(usize, 1), second.invalidated);
    try testing.expectEqual(@as(usize, 2), second.unchanged);
    try testing.expectEqual(baseline + 2, tree.invocations());

    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(compute.id, after.findDefinition("lib/helper.ex", "compute").?.id);
    try testing.expectEqual(run.id, after.findDefinition("lib/demo.ex", "run").?.id);
    try testing.expectEqual(@as(usize, 1), after.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = compute.id,
        .resolution = .fact,
    }));

    // A broken parse leaves previous claims in `lib/helper.ex` stale and
    // downgrades `lib/demo.ex`'s cross-unit call back to unresolved.
    try tree.write("lib/helper.ex", "defmodule Demo.Helper do\n  def compute(x\n");
    _ = try tree.rescan();
    var broken = try tree.index.publish();
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), broken.countDiagnostics(.analysis_failed));
    try testing.expect(broken.findDefinition("lib/helper.ex", "Demo.Helper") == null);
    try testing.expectEqual(model.Freshness.stale, broken.entityFreshness(broken.entityById(helper_mod.id).?));
    try testing.expectEqual(@as(usize, 0), broken.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = compute.id,
        .resolution = .fact,
    }));
    var broken_remote = broken.relationships(.{ .kind = .calls, .source = run.id, .designator = "compute" });
    try testing.expect(!broken_remote.next().?.resolution.isFact());
}

test "Kotlin Gradle-shaped indexing records same-type facts and never creates cross-file call dependencies" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    const main_path = "src/main/kotlin/demo/Main.kt";
    const peer_path = "src/main/kotlin/demo/Peer.kt";
    try tree.write(main_path,
        \\package demo
        \\fun top() = peer()
        \\class Main {
        \\    fun m() = 1
        \\    fun pick(n: Int) = n
        \\    fun run() = m() + this.m() + this.pick("x")
        \\}
        \\
    );
    try tree.write(peer_path,
        \\package demo
        \\fun m() = 20
        \\fun Any.m() = 21
        \\fun Any.pick(s: String) = s.length
        \\fun peer() = 22
        \\
    );
    try tree.write("build.gradle.kts", "plugins {}\n");
    try tree.write(".gradle/cache/Generated.kt", "fun cached() = Unit\n");
    try tree.write("build/generated/Generated.kt", "fun generated() = Unit\n");

    const initial = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), initial.added);
    const baseline = tree.invocations();
    try testing.expectEqual(@as(usize, 2), baseline);
    var before = try tree.index.publish();
    defer before.deinit();
    const top = before.findDefinition(main_path, "top").?;
    const run = before.findDefinition(main_path, "run").?;
    const method = before.findDefinition(main_path, "m").?;
    const peer = before.findDefinition(peer_path, "peer").?;
    const peer_method = before.findDefinition(peer_path, "m").?;
    const method_calls: semidx.core.Snapshot.RelationshipFilter = .{
        .kind = .calls,
        .source = run.id,
        .target = method.id,
        .resolution = .fact,
    };
    try testing.expectEqual(@as(usize, 2), before.countRelationships(method_calls));
    try testing.expectEqual(@as(usize, 2), before.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .target = peer.id }));
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .target = peer_method.id }));
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = top.id,
        .designator = "peer",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .designator = "pick",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 0), before.countApproximateAssertions());

    try tree.write(peer_path, "package demo\nfun peer() = 23\nfun Any.pick(s: String) = s.length + 1\n");
    const edit = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), edit.changed);
    try testing.expectEqual(@as(usize, 1), edit.unchanged);
    try testing.expectEqual(baseline + 1, tree.invocations());
    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(peer.id, after.findDefinition(peer_path, "peer").?.id);
    try testing.expectEqual(@as(usize, 2), after.countRelationships(method_calls));

    try tree.write(main_path, "package demo\nclass Main { fun run(\n");
    _ = try tree.rescan();
    var broken = try tree.index.publish();
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), broken.countDiagnostics(.analysis_failed));
    try testing.expect(broken.findDefinition(main_path, "run") == null);
    try testing.expectEqual(@as(usize, 0), broken.countRelationships(method_calls));
    var stale_calls = method_calls;
    stale_calls.freshness = .stale;
    try testing.expectEqual(@as(usize, 2), broken.countRelationships(stale_calls));
}

test "Kotlin computed callees publish unresolved calls with source evidence" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write("Main.kt",
        \\fun run(callbacks: List<() -> Unit>, factory: () -> (() -> Unit)) {
        \\    callbacks[0]()
        \\    factory()()
        \\}
        \\
    );

    _ = try tree.rescan();
    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    const run = snapshot.findDefinition("Main.kt", "run").?;
    var calls = snapshot.relationships(.{
        .source = run.id,
        .kind = .calls,
        .designator = "",
    });
    for ([_][]const u8{ "callbacks[0]", "factory()" }) |expected| {
        const claim = calls.next() orelse return error.MissingComputedCall;
        try testing.expectEqual(model.ResolutionCategory.unresolved, claim.resolution.category());
        try expectDesignator(claim, .{ .name = "" }, expected);
    }
    try testing.expect(calls.next() == null);
}

test "Kotlin trailing-lambda edits withdraw the member fact and match a fresh index" {
    const path = "Main.kt";
    const plain = "class T {\n fun m() = 1\n fun run() = this.m()\n}\n";
    const trailing = "class T {\n fun m() = 1\n fun run() = this.m() { other() }\n}\n";
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(path, plain);
    _ = try tree.rescan();
    var before = try tree.index.publish();
    defer before.deinit();
    const run = before.findDefinition(path, "run").?;
    const method = before.findDefinition(path, "m").?;
    const fact_filter: semidx.core.Snapshot.RelationshipFilter = .{
        .kind = .calls,
        .source = run.id,
        .target = method.id,
        .resolution = .fact,
    };
    try testing.expectEqual(@as(usize, 1), before.countRelationships(fact_filter));

    try tree.write(path, trailing);
    _ = try tree.rescan();
    var edited = try tree.index.publish();
    defer edited.deinit();
    try testing.expectEqual(run.id, edited.findDefinition(path, "run").?.id);
    try testing.expectEqual(@as(usize, 0), edited.countRelationships(fact_filter));

    var fresh = try Tree.init(testing.allocator);
    defer fresh.deinit();
    try fresh.write(path, trailing);
    _ = try fresh.rescan();
    var rebuilt = try fresh.index.publish();
    defer rebuilt.deinit();
    const rebuilt_run = rebuilt.findDefinition(path, "run").?;
    var incremental_calls = edited.relationships(.{ .source = run.id, .kind = .calls });
    var fresh_calls = rebuilt.relationships(.{ .source = rebuilt_run.id, .kind = .calls });
    for ([_][]const u8{ "m", "other" }) |name| {
        const incremental = incremental_calls.next().?;
        const rebuilt_call = fresh_calls.next().?;
        try expectDesignator(incremental, .{ .name = name }, name);
        try expectDesignator(rebuilt_call, .{ .name = name }, name);
        try testing.expectEqualDeep(rebuilt_call.evidence.?.range, incremental.evidence.?.range);
        try testing.expectEqualStrings(rebuilt_call.resolution.unresolved.explanation, incremental.resolution.unresolved.explanation);
    }
    try testing.expect(incremental_calls.next() == null);
    try testing.expect(fresh_calls.next() == null);

    try tree.write(path, plain);
    _ = try tree.rescan();
    var restored = try tree.index.publish();
    defer restored.deinit();
    try testing.expectEqual(@as(usize, 1), restored.countRelationships(fact_filter));
}

test "Kotlin this-refinement edits withdraw facts across open, contract, final, and object forms and match a fresh index" {
    const main_path = "src/main/kotlin/repro/A.kt";
    const peer_path = "src/main/kotlin/repro/B.kt";
    const peer_source =
        \\package repro
        \\import kotlin.contracts.ExperimentalContracts
        \\import kotlin.contracts.contract
        \\class Sub : OpenBase() {
        \\    fun m(): String = "Sub"
        \\}
        \\interface I {
        \\    fun m(): String
        \\}
        \\@OptIn(ExperimentalContracts::class)
        \\fun OpenBase.isSub(): Boolean {
        \\    contract { returns(true) implies (this@isSub is Sub) }
        \\    return this is Sub
        \\}
        \\@OptIn(ExperimentalContracts::class)
        \\fun Any.isI(): Boolean {
        \\    contract { returns(true) implies (this@isI is I) }
        \\    return this is I
        \\}
        \\@OptIn(ExperimentalContracts::class)
        \\val Any.propUncond: Int
        \\    get() {
        \\        contract { returns() implies (this@propUncond is I) }
        \\        return 1
        \\    }
        \\
    ;
    const plain_main =
        \\package repro
        \\open class OpenBase {
        \\    private fun m(): String = "OpenBase"
        \\    fun openBare(): String = m()
        \\    fun openExplicit(): String = this.m()
        \\    fun openContract(): String = m()
        \\}
        \\class FinalClass {
        \\    private fun m(): Any = 1
        \\    fun finalCast(): Any = m()
        \\    fun finalContract(): Any = this.m()
        \\    fun finalProp(): Any = m()
        \\    fun finalPlain(): Any = m()
        \\    fun finalPlainExplicit(): Any = this.m()
        \\}
        \\object Obj {
        \\    private fun m(): Any = 1
        \\    fun objCast(): Any = m()
        \\    fun objContract(): Any = this.m()
        \\    fun objPlain(): Any = m()
        \\    fun objPlainExplicit(): Any = this.m()
        \\}
        \\
    ;
    const refined_main =
        \\package repro
        \\open class OpenBase {
        \\    private fun m(): String = "OpenBase"
        \\    fun openBare(): String = if (this is Sub) m() else "n/a"
        \\    fun openExplicit(): String = if (this is Sub) this.m() else "n/a"
        \\    fun openContract(): String = if (isSub()) m() else "n/a"
        \\}
        \\class FinalClass {
        \\    private fun m(): Any = 1
        \\    fun finalCast(): String {
        \\        this as I
        \\        return m()
        \\    }
        \\    fun finalContract(): String = if (this.isI()) this.m() else "n/a"
        \\    fun finalProp(): String {
        \\        val x = propUncond
        \\        return m()
        \\    }
        \\    fun finalPlain(): Any = m()
        \\    fun finalPlainExplicit(): Any = this.m()
        \\}
        \\object Obj {
        \\    private fun m(): Any = 1
        \\    fun objCast(): String {
        \\        this as I
        \\        return m()
        \\    }
        \\    fun objContract(): String = if (isI()) this.m() else "n/a"
        \\    fun objPlain(): Any = m()
        \\    fun objPlainExplicit(): Any = this.m()
        \\}
        \\
    ;

    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(main_path, plain_main);
    try tree.write(peer_path, peer_source);
    _ = try tree.rescan();
    var before = try tree.index.publish();
    defer before.deinit();
    try testing.expectEqual(@as(usize, 12), before.countRelationships(.{ .kind = .calls, .resolution = .fact }));

    const method_names = [_][]const u8{
        "openBare",
        "openExplicit",
        "openContract",
        "finalCast",
        "finalContract",
        "finalProp",
        "finalPlain",
        "finalPlainExplicit",
        "objCast",
        "objContract",
        "objPlain",
        "objPlainExplicit",
    };
    var saved_ids: [method_names.len]semidx.core.model.EntityId = undefined;
    for (method_names, 0..) |name, idx| {
        saved_ids[idx] = before.findDefinition(main_path, name).?.id;
    }

    try tree.write(main_path, refined_main);
    const edit = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), edit.changed);
    try testing.expectEqual(@as(usize, 1), edit.unchanged);
    var edited = try tree.index.publish();
    defer edited.deinit();

    // Only the 4 plain controls stay facts; all 8 refined calls are unresolved.
    try testing.expectEqual(@as(usize, 4), edited.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    for (method_names, 0..) |name, idx| {
        try testing.expectEqual(saved_ids[idx], edited.findDefinition(main_path, name).?.id);
    }

    var fresh = try Tree.init(testing.allocator);
    defer fresh.deinit();
    try fresh.write(main_path, refined_main);
    try fresh.write(peer_path, peer_source);
    _ = try fresh.rescan();
    var rebuilt = try fresh.index.publish();
    defer rebuilt.deinit();

    try testing.expectEqual(
        rebuilt.countRelationships(.{ .kind = .calls, .resolution = .fact }),
        edited.countRelationships(.{ .kind = .calls, .resolution = .fact }),
    );
    try testing.expectEqual(
        rebuilt.countRelationships(.{ .kind = .calls, .resolution = .unresolved }),
        edited.countRelationships(.{ .kind = .calls, .resolution = .unresolved }),
    );

    for (method_names) |name| {
        const inc_def = edited.findDefinition(main_path, name).?;
        const fresh_def = rebuilt.findDefinition(main_path, name).?;
        var inc_calls = edited.relationships(.{ .source = inc_def.id, .kind = .calls });
        var fresh_calls = rebuilt.relationships(.{ .source = fresh_def.id, .kind = .calls });
        while (inc_calls.next()) |inc_call| {
            const fresh_call = fresh_calls.next() orelse return error.MissingFreshCall;
            try testing.expectEqual(fresh_call.resolution.category(), inc_call.resolution.category());
            try testing.expectEqualDeep(fresh_call.evidence.?.range, inc_call.evidence.?.range);
            switch (inc_call.resolution) {
                .fact => {
                    const inc_target = edited.entityById(inc_call.claim.relationship.target.entity).?;
                    const fresh_target = rebuilt.entityById(fresh_call.claim.relationship.target.entity).?;
                    try testing.expectEqualStrings(fresh_target.identity.name.?, inc_target.identity.name.?);
                    try testing.expectEqualStrings(fresh_target.identity.container_path[0], inc_target.identity.container_path[0]);
                },
                .unresolved => |u| {
                    try testing.expectEqualStrings(
                        fresh_call.claim.relationship.target.designator.name,
                        inc_call.claim.relationship.target.designator.name,
                    );
                    try testing.expectEqualStrings(fresh_call.resolution.unresolved.explanation, u.explanation);
                },
                .approximate => return error.UnexpectedApproximateAssertion,
            }
        }
        try testing.expect(fresh_calls.next() == null);
    }

    // Restoring plain calls brings all 12 facts back with identical method identities.
    try tree.write(main_path, plain_main);
    _ = try tree.rescan();
    var restored = try tree.index.publish();
    defer restored.deinit();
    try testing.expectEqual(@as(usize, 12), restored.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    for (method_names, 0..) |name, idx| {
        try testing.expectEqual(saved_ids[idx], restored.findDefinition(main_path, name).?.id);
    }
}

test "Kotlin local annotation edits preserve unresolved calls and match a fresh index" {
    const path = "src/main/kotlin/annot/Sample.kt";
    const plain =
        \\package annot
        \\annotation class Marker(val labels: Array<String>)
        \\class Sample {
        \\    fun m(): Int = 1
        \\    fun localVal(): Int {
        \\        val x = 1
        \\        return x + m()
        \\    }
        \\    fun whenVal(): Int = when (val x = 1) {
        \\        1 -> x + m()
        \\        else -> 0
        \\    }
        \\}
        \\
    ;
    const annotated =
        \\package annot
        \\annotation class Marker(val labels: Array<String>)
        \\class Sample {
        \\    fun m(): Int = 1
        \\    fun localVal(): Int {
        \\        @Marker(arrayOf("x"))
        \\        val x = 1
        \\        return x + m()
        \\    }
        \\    fun whenVal(): Int = when (@Marker(arrayOf("x")) val x = 1) {
        \\        1 -> x + m()
        \\        else -> 0
        \\    }
        \\}
        \\
    ;

    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    try tree.write(path, plain);
    _ = try tree.rescan();
    var before = try tree.index.publish();
    defer before.deinit();
    const local_id = before.findDefinition(path, "localVal").?.id;
    const when_id = before.findDefinition(path, "whenVal").?.id;
    try testing.expectEqual(@as(usize, 2), before.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .resolution = .unresolved }));

    try tree.write(path, annotated);
    _ = try tree.rescan();
    var edited = try tree.index.publish();
    defer edited.deinit();
    try testing.expectEqual(local_id, edited.findDefinition(path, "localVal").?.id);
    try testing.expectEqual(when_id, edited.findDefinition(path, "whenVal").?.id);
    try testing.expectEqual(@as(usize, 2), edited.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 2), edited.countRelationships(.{ .kind = .calls, .designator = "arrayOf", .resolution = .unresolved }));

    var fresh = try Tree.init(testing.allocator);
    defer fresh.deinit();
    try fresh.write(path, annotated);
    _ = try fresh.rescan();
    var rebuilt = try fresh.index.publish();
    defer rebuilt.deinit();
    for ([_][]const u8{ "localVal", "whenVal" }) |name| {
        var inc_calls = edited.relationships(.{ .source = edited.findDefinition(path, name).?.id, .kind = .calls });
        var fresh_calls = rebuilt.relationships(.{ .source = rebuilt.findDefinition(path, name).?.id, .kind = .calls });
        while (inc_calls.next()) |inc_call| {
            const fresh_call = fresh_calls.next() orelse return error.MissingFreshCall;
            try testing.expectEqual(fresh_call.resolution.category(), inc_call.resolution.category());
            try testing.expectEqualDeep(fresh_call.evidence.?.range, inc_call.evidence.?.range);
            if (inc_call.resolution == .unresolved) {
                try testing.expectEqualStrings(
                    fresh_call.claim.relationship.target.designator.name,
                    inc_call.claim.relationship.target.designator.name,
                );
                try testing.expectEqualStrings(
                    fresh_call.resolution.unresolved.explanation,
                    inc_call.resolution.unresolved.explanation,
                );
            }
        }
        try testing.expect(fresh_calls.next() == null);
    }

    try tree.write(path, plain);
    _ = try tree.rescan();
    var restored = try tree.index.publish();
    defer restored.deinit();
    try testing.expectEqual(@as(usize, 2), restored.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), restored.countRelationships(.{ .kind = .calls, .resolution = .unresolved }));
}

test "elixir Mix visibility keeps main/test, .exs, and umbrella boundaries honest" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("lib/repo.ex",
        \\defmodule App.Repo do
        \\  def fetch(id), do: id
        \\  def list(limit \\ 10), do: limit
        \\end
        \\
    );
    try tree.write("lib/service.ex",
        \\defmodule App.Service do
        \\  alias App.Repo
        \\  import App.Repo, only: [list: 0]
        \\
        \\  defdelegate get(id), to: Repo, as: :fetch
        \\
        \\  def run(id) do
        \\    Repo.fetch(id)
        \\    list()
        \\    App.Factory.build(id)
        \\    App.ScriptMock.mock(id)
        \\  end
        \\end
        \\
    );
    try tree.write("test/support/factory.ex",
        \\defmodule App.Factory do
        \\  def build(id), do: {:user, id}
        \\end
        \\
    );
    try tree.write("test/mock.exs",
        \\defmodule App.ScriptMock do
        \\  def mock(id), do: id
        \\end
        \\
    );
    try tree.write("test/service_test.exs",
        \\defmodule App.ServiceTest do
        \\  use ExUnit.Case, async: true
        \\  alias App.{Factory, Service}
        \\
        \\  def check(id) do
        \\    Service.get(id)
        \\    Factory.build(id)
        \\  end
        \\end
        \\
    );
    try tree.write("apps/alpha/lib/alpha.ex",
        \\defmodule Alpha do
        \\  def call_beta(x), do: Beta.work(x)
        \\end
        \\
    );
    try tree.write("apps/beta/lib/beta.ex",
        \\defmodule Beta do
        \\  def work(x), do: x
        \\end
        \\
    );

    _ = try tree.rescan();
    var snap = try tree.index.publish();
    defer snap.deinit();

    const fetch = snap.findDefinition("lib/repo.ex", "fetch").?;
    const list = snap.findDefinition("lib/repo.ex", "list").?;
    const get_del = snap.findDefinition("lib/service.ex", "get").?;
    const run = snap.findDefinition("lib/service.ex", "run").?;
    const build_factory = snap.findDefinition("test/support/factory.ex", "build").?;
    const mock_fn = snap.findDefinition("test/mock.exs", "mock").?;
    const check = snap.findDefinition("test/service_test.exs", "check").?;
    const call_beta = snap.findDefinition("apps/alpha/lib/alpha.ex", "call_beta").?;
    const beta_work = snap.findDefinition("apps/beta/lib/beta.ex", "work").?;

    // `lib/service.ex` -> `lib/repo.ex` resolves alias remote, `import ..., only:`, and `defdelegate`.
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = get_del.id,
        .target = fetch.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = fetch.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = list.id,
        .resolution = .fact,
    }));

    // `lib/service.ex` cannot resolve into `test/support/factory.ex` or `.exs` script `test/mock.exs`.
    try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = build_factory.id,
    }));
    var out_of_scope_it = snap.relationships(.{
        .kind = .calls,
        .source = run.id,
        .designator = "build",
        .resolution = .unresolved,
    });
    const out_of_scope_call = out_of_scope_it.next().?;
    try testing.expect(std.mem.indexOf(u8, out_of_scope_call.resolution.unresolved.explanation, "Mix visibility scope") != null);
    try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
        .kind = .calls,
        .source = run.id,
        .target = mock_fn.id,
    }));

    // `test/service_test.exs` CAN resolve both `lib/service.ex` and `test/support/factory.ex`.
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = check.id,
        .target = get_del.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = check.id,
        .target = build_factory.id,
        .resolution = .fact,
    }));

    // Umbrella siblings `apps/alpha` and `apps/beta` are isolated without `mix.exs` reading.
    try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
        .kind = .calls,
        .source = call_beta.id,
        .target = beta_work.id,
    }));
    try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
        .kind = .calls,
        .source = call_beta.id,
        .designator = "work",
        .resolution = .unresolved,
    }));
}

test "elixir Upkeep reader hints bound reanalyses on edits, late providers, duplicates, and moves" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("lib/provider.ex",
        \\defmodule Core.Provider do
        \\  def stable(x), do: x
        \\end
        \\
    );
    try tree.write("lib/resolved_caller.ex",
        \\defmodule Core.ResolvedCaller do
        \\  def call_stable(x), do: Core.Provider.stable(x)
        \\end
        \\
    );
    try tree.write("lib/unresolved_caller.ex",
        \\defmodule Core.UnresolvedCaller do
        \\  def call_missing(x), do: Core.Provider.missing(x)
        \\end
        \\
    );

    _ = try tree.rescan();

    // 1. Editing the body of `stable/1` reanalyzes `lib/provider.ex` and its
    // resolved dependent `lib/resolved_caller.ex`, WITHOUT reanalyzing
    // `lib/unresolved_caller.ex` (which only asked about `missing`).
    try tree.write("lib/provider.ex",
        \\defmodule Core.Provider do
        \\  def stable(x), do: x + 1
        \\end
        \\
    );
    const body_edit = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), body_edit.changed);
    try testing.expectEqual(@as(usize, 1), body_edit.invalidated);
    try testing.expectEqual(@as(usize, 2), body_edit.analyzed);

    // 2. Adding `def missing(x)` wakes `lib/unresolved_caller.ex` via its
    // `(Core.Provider, missing)` reader hint and upgrades `unresolved -> fact`.
    try tree.write("lib/provider.ex",
        \\defmodule Core.Provider do
        \\  def stable(x), do: x + 1
        \\  def missing(x), do: x * 2
        \\end
        \\
    );
    const add_fn = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), add_fn.changed);
    try testing.expectEqual(@as(usize, 2), add_fn.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const call_missing = snap.findDefinition("lib/unresolved_caller.ex", "call_missing").?;
        const missing_def = snap.findDefinition("lib/provider.ex", "missing").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = call_missing.id,
            .target = missing_def.id,
            .resolution = .fact,
        }));
    }

    // 3. Introducing a duplicate `defmodule Core.Provider` in a third `.ex`
    // unit wakes both callers via the module-level aspect and downgrades their
    // cross-unit calls to `unresolved`.
    try tree.write("lib/provider_dup.ex",
        \\defmodule Core.Provider do
        \\  def stable(x), do: x
        \\  def missing(x), do: x
        \\end
        \\
    );
    const dup_added = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), dup_added.added);
    try testing.expectEqual(@as(usize, 2), dup_added.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const call_stable = snap.findDefinition("lib/resolved_caller.ex", "call_stable").?;
        const call_missing = snap.findDefinition("lib/unresolved_caller.ex", "call_missing").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .calls,
            .source = call_stable.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .calls,
            .source = call_missing.id,
            .resolution = .fact,
        }));
    }

    // 4. Relocating `lib/provider_dup.ex` into `test/support/provider_dup.ex`
    // removes the ambiguity for `lib/` callers (`main` cannot see `test`),
    // restoring both `CALLS` facts!
    try tree.move("lib/provider_dup.ex", "test/support/provider_dup.ex");
    const moved_to_test = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), moved_to_test.renamed);
    try testing.expectEqual(@as(usize, 2), moved_to_test.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const call_stable = snap.findDefinition("lib/resolved_caller.ex", "call_stable").?;
        const stable_def = snap.findDefinition("lib/provider.ex", "stable").?;
        const call_missing = snap.findDefinition("lib/unresolved_caller.ex", "call_missing").?;
        const missing_def = snap.findDefinition("lib/provider.ex", "missing").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = call_stable.id,
            .target = stable_def.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = call_missing.id,
            .target = missing_def.id,
            .resolution = .fact,
        }));
    }

    // 5. Moving `lib/provider.ex` itself into `test/support/provider.ex`
    // puts all providers out of `main` scope, downgrading `lib/` callers to
    // `unresolved` again; removing the duplicate and moving `provider.ex` back
    // to `lib/provider.ex` restores them.
    try tree.remove("test/support/provider_dup.ex");
    try tree.move("lib/provider.ex", "test/support/provider.ex");
    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const call_stable = snap.findDefinition("lib/resolved_caller.ex", "call_stable").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .calls,
            .source = call_stable.id,
            .resolution = .fact,
        }));
    }
    try tree.move("test/support/provider.ex", "lib/provider.ex");
    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const call_stable = snap.findDefinition("lib/resolved_caller.ex", "call_stable").?;
        const stable_def = snap.findDefinition("lib/provider.ex", "stable").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = call_stable.id,
            .target = stable_def.id,
            .resolution = .fact,
        }));
    }
}

test "elixir Upkeep maintains cross-unit ExUnit test callers and open-import providers across edits" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("lib/helpers.ex",
        \\defmodule App.Helpers do
        \\  def format(x), do: x
        \\end
        \\
    );
    try tree.write("lib/service.ex",
        \\defmodule App.Service do
        \\  import App.Helpers
        \\
        \\  def local_only(x), do: x
        \\  defp step(x), do: x
        \\
        \\  def run(x) do
        \\    y = x |> format() |> step()
        \\    local_only(y)
        \\  end
        \\end
        \\
    );
    try tree.write("lib/future_importer.ex",
        \\defmodule App.FutureImporter do
        \\  import App.FutureHelpers
        \\  def go(x), do: wanted(x)
        \\end
        \\
    );
    try tree.write("test/service_test.exs",
        \\defmodule App.ServiceTest do
        \\  use ExUnit.Case, async: true
        \\  alias App.Service
        \\
        \\  describe "run/1" do
        \\    test "formats via open import" do
        \\      assert Service.run(1) == 1
        \\    end
        \\  end
        \\end
        \\
    );

    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const fmt = snap.findDefinition("lib/helpers.ex", "format").?;
        const run = snap.findDefinition("lib/service.ex", "run").?;
        const step = snap.findDefinition("lib/service.ex", "step").?;
        const local_only = snap.findDefinition("lib/service.ex", "local_only").?;
        const ex_test = snap.findDefinition("test/service_test.exs", "test run/1 formats via open import").?;

        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = ex_test.id,
            .target = run.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = run.id,
            .target = fmt.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = run.id,
            .target = step.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = run.id,
            .target = local_only.id,
            .resolution = .fact,
        }));
    }

    // 1. Adding `lib/future_helpers.ex` wakes `lib/future_importer.ex` (without
    // touching `lib/service.ex` or `test/service_test.exs`) and upgrades `wanted(x)`.
    try tree.write("lib/future_helpers.ex",
        \\defmodule App.FutureHelpers do
        \\  def wanted(x), do: x + 1
        \\end
        \\
    );
    const future_added = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), future_added.added);
    try testing.expectEqual(@as(usize, 1), future_added.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const go = snap.findDefinition("lib/future_importer.ex", "go").?;
        const wanted = snap.findDefinition("lib/future_helpers.ex", "wanted").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = go.id,
            .target = wanted.id,
            .resolution = .fact,
        }));
    }

    // 2. Adding `def local_only(x)` to `App.Helpers` introduces a local-vs-import
    // compile conflict in `App.Service.run/1`, downgrading `local_only(y)` to unresolved!
    try tree.write("lib/helpers.ex",
        \\defmodule App.Helpers do
        \\  def format(x), do: x
        \\  def local_only(x), do: x
        \\end
        \\
    );
    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const run = snap.findDefinition("lib/service.ex", "run").?;
        const local_only = snap.findDefinition("lib/service.ex", "local_only").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .calls,
            .source = run.id,
            .target = local_only.id,
            .resolution = .fact,
        }));
    }

    // 3. Adding an untrusted `use UnknownMacro` to `App.Helpers` opens its exports,
    // downgrading open-import `format` and `|>` pipe calls in `App.Service.run/1`!
    try tree.write("lib/helpers.ex",
        \\defmodule App.Helpers do
        \\  def format(x), do: x
        \\  use UnknownMacro
        \\end
        \\
    );
    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const run = snap.findDefinition("lib/service.ex", "run").?;
        const step = snap.findDefinition("lib/service.ex", "step").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .calls,
            .source = run.id,
            .target = step.id,
            .resolution = .fact,
        }));
    }
}

test "elixir Upkeep maintains cross-unit captures, %Struct{} references, and defprotocol/defimpl across edits" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("lib/serializable.ex",
        \\defprotocol App.Serializable do
        \\  def encode(value)
        \\end
        \\
    );
    try tree.write("lib/user.ex",
        \\defmodule App.User do
        \\  defstruct [:id, :name]
        \\  defguard valid_id?(id) when is_integer(id) and id > 0
        \\  def label(u), do: u.name
        \\end
        \\
    );
    try tree.write("lib/draft.ex",
        \\defmodule App.Draft do
        \\  def empty, do: :none
        \\end
        \\
    );
    try tree.write("lib/user_impl.ex",
        \\defimpl App.Serializable, for: App.User do
        \\  def encode(u), do: App.User.label(u)
        \\end
        \\
        \\defimpl App.FutureProto, for: App.User do
        \\  def render(u), do: u
        \\end
        \\
    );
    try tree.write("lib/service.ex",
        \\defmodule App.Service do
        \\  alias App.{Draft, Serializable, User}
        \\  require User
        \\
        \\  def build(id, name) when User.valid_id?(id) do
        \\    u = %User{id: id, name: name}
        \\    _ = %Draft{}
        \\    {Serializable.encode(u), &User.label/1, &User.valid_id?/1, &Serializable.encode/1}
        \\  end
        \\end
        \\
    );
    try tree.write("test/user_test.exs",
        \\defmodule App.UserTest do
        \\  use ExUnit.Case, async: true
        \\  alias App.{Service, User}
        \\
        \\  test "builds user struct" do
        \\    assert {%User{}, _, _, _} = elem(Service.build(1, "Ada"), 0) |> then(&{&1, 1, 2, 3})
        \\  end
        \\end
        \\
    );

    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const proto = snap.findDefinition("lib/serializable.ex", "App.Serializable").?;
        const proto_encode = snap.findDefinition("lib/serializable.ex", "encode").?;
        const user_mod = snap.findDefinition("lib/user.ex", "App.User").?;
        const valid_id = snap.findDefinition("lib/user.ex", "valid_id?").?;
        const label = snap.findDefinition("lib/user.ex", "label").?;
        const draft_mod = snap.findDefinition("lib/draft.ex", "App.Draft").?;
        const user_impl = snap.findDefinition("lib/user_impl.ex", "App.Serializable.App.User").?;
        const future_impl = snap.findDefinition("lib/user_impl.ex", "App.FutureProto.App.User").?;
        const impl_encode = snap.findDefinition("lib/user_impl.ex", "encode").?;
        const build = snap.findDefinition("lib/service.ex", "build").?;
        const user_test = snap.findDefinition("test/user_test.exs", "test builds user struct").?;

        // Cross-unit `defimpl` -> `defprotocol` and `defmodule` `REFERENCES` facts!
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = user_impl.id,
            .target = proto.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = user_impl.id,
            .target = user_mod.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .calls,
            .source = impl_encode.id,
            .target = label.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = future_impl.id,
            .designator = "App.FutureProto",
            .resolution = .unresolved,
        }));

        // `Service.build/2` resolves guard call, protocol call, `%User{}`, and all 3 captures, while `%Draft{}` stays unresolved!
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = build.id, .target = valid_id.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = build.id, .target = proto_encode.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = build.id, .target = user_mod.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{ .kind = .references, .source = build.id, .target = draft_mod.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = build.id, .target = label.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = build.id, .target = valid_id.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = build.id, .target = proto_encode.id, .resolution = .fact }));

        // `test/user_test.exs` resolves both `Service.build/2` (`CALLS`) and `%User{}` (`REFERENCES`)!
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .calls, .source = user_test.id, .target = build.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = user_test.id, .target = user_mod.id, .resolution = .fact }));
    }

    // 1. Adding `defstruct [:body]` to `lib/draft.ex` wakes `lib/service.ex` via
    // `(App.Draft, "")` module reader hint and upgrades `%Draft{}` to a `REFERENCES` fact!
    try tree.write("lib/draft.ex",
        \\defmodule App.Draft do
        \\  defstruct [:body]
        \\  def empty, do: :none
        \\end
        \\
    );
    const draft_upgraded = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), draft_upgraded.changed);
    try testing.expectEqual(@as(usize, 1), draft_upgraded.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const draft_mod = snap.findDefinition("lib/draft.ex", "App.Draft").?;
        const build = snap.findDefinition("lib/service.ex", "build").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = build.id,
            .target = draft_mod.id,
            .resolution = .fact,
        }));
    }

    // 2. Adding `lib/future_proto.ex` wakes `lib/user_impl.ex` and upgrades `defimpl App.FutureProto`!
    try tree.write("lib/future_proto.ex",
        \\defprotocol App.FutureProto do
        \\  def render(x)
        \\end
        \\
    );
    const proto_added = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), proto_added.added);
    try testing.expectEqual(@as(usize, 1), proto_added.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const future_proto = snap.findDefinition("lib/future_proto.ex", "App.FutureProto").?;
        const future_impl = snap.findDefinition("lib/user_impl.ex", "App.FutureProto.App.User").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = future_impl.id,
            .target = future_proto.id,
            .resolution = .fact,
        }));
    }

    // 3. Removing `defstruct` from `lib/draft.ex` downgrades `%Draft{}` back to `unresolved`!
    try tree.write("lib/draft.ex",
        \\defmodule App.Draft do
        \\  def empty, do: :none
        \\end
        \\
    );
    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const draft_mod = snap.findDefinition("lib/draft.ex", "App.Draft").?;
        const build = snap.findDefinition("lib/service.ex", "build").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .references,
            .source = build.id,
            .target = draft_mod.id,
            .resolution = .fact,
        }));
    }
}

test "elixir Upkeep maintains cross-unit @behaviour and multi-target defimpl REFERENCES across edits and moves" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();

    try tree.write("lib/protocol.ex",
        \\defprotocol App.Display do
        \\  def render(x)
        \\end
        \\
    );
    try tree.write("lib/models.ex",
        \\defmodule App.Alpha do
        \\  defstruct [:id]
        \\end
        \\
        \\defmodule App.Beta do
        \\  defstruct [:id]
        \\end
        \\
    );
    try tree.write("lib/multi_impl.ex",
        \\defimpl App.Display, for: [App.Alpha, App.Beta, Atom] do
        \\  def render(x), do: x
        \\end
        \\
    );
    try tree.write("lib/worker.ex",
        \\defmodule App.Worker do
        \\  alias App.Store
        \\  @behaviour Store
        \\  def fetch(k), do: k
        \\end
        \\
    );

    _ = try tree.rescan();
    {
        var snap = try tree.index.publish();
        defer snap.deinit();

        const proto = snap.findDefinition("lib/protocol.ex", "App.Display").?;
        const alpha = snap.findDefinition("lib/models.ex", "App.Alpha").?;
        const beta = snap.findDefinition("lib/models.ex", "App.Beta").?;
        const alpha_impl = snap.findDefinition("lib/multi_impl.ex", "App.Display.App.Alpha").?;
        const beta_impl = snap.findDefinition("lib/multi_impl.ex", "App.Display.App.Beta").?;
        const atom_impl = snap.findDefinition("lib/multi_impl.ex", "App.Display.Atom").?;
        const worker = snap.findDefinition("lib/worker.ex", "App.Worker").?;

        // Multi-target cross-unit `defimpl` references `defprotocol` and each non-builtin target `defmodule`!
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = alpha_impl.id, .target = proto.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = alpha_impl.id, .target = alpha.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = beta_impl.id, .target = proto.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = beta_impl.id, .target = beta.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = atom_impl.id, .target = proto.id, .resolution = .fact }));

        // `@behaviour Store` starts unresolved before `lib/store.ex` exists.
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = worker.id,
            .designator = "Store",
            .resolution = .unresolved,
        }));
    }

    // 1. Adding `lib/store.ex` wakes `lib/worker.ex` via `(App.Store, "")` hint and resolves `@behaviour Store`!
    try tree.write("lib/store.ex",
        \\defmodule App.Store do
        \\  def marker, do: :ok
        \\end
        \\
    );
    const store_added = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), store_added.added);
    try testing.expectEqual(@as(usize, 1), store_added.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const store = snap.findDefinition("lib/store.ex", "App.Store").?;
        const worker = snap.findDefinition("lib/worker.ex", "App.Worker").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = worker.id,
            .target = store.id,
            .resolution = .fact,
        }));
    }

    // 2. Moving `lib/store.ex` into `test/support/store.ex` (outside `lib/` Mix visibility) downgrades `@behaviour Store`!
    try tree.remove("lib/store.ex");
    try tree.write("test/support/store.ex",
        \\defmodule App.Store do
        \\  def marker, do: :ok
        \\end
        \\
    );
    const store_moved = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), store_moved.renamed);
    try testing.expectEqual(@as(usize, 1), store_moved.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const store = snap.findDefinition("test/support/store.ex", "App.Store").?;
        const worker = snap.findDefinition("lib/worker.ex", "App.Worker").?;
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
            .kind = .references,
            .source = worker.id,
            .target = store.id,
            .resolution = .fact,
        }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{
            .kind = .references,
            .source = worker.id,
            .designator = "Store",
            .resolution = .unresolved,
        }));
    }

    // 3. Removing `App.Beta` from `lib/models.ex` wakes `lib/multi_impl.ex`, keeping `App.Alpha` resolved and downgrading `App.Beta`!
    try tree.write("lib/models.ex",
        \\defmodule App.Alpha do
        \\  defstruct [:id]
        \\end
        \\
    );
    const beta_removed = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), beta_removed.changed);
    try testing.expectEqual(@as(usize, 1), beta_removed.invalidated);
    {
        var snap = try tree.index.publish();
        defer snap.deinit();
        const alpha = snap.findDefinition("lib/models.ex", "App.Alpha").?;
        const alpha_impl = snap.findDefinition("lib/multi_impl.ex", "App.Display.App.Alpha").?;
        const beta_impl = snap.findDefinition("lib/multi_impl.ex", "App.Display.App.Beta").?;
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = alpha_impl.id, .target = alpha.id, .resolution = .fact }));
        try testing.expectEqual(@as(usize, 1), snap.countRelationships(.{ .kind = .references, .source = beta_impl.id, .designator = "App.Beta", .resolution = .unresolved }));
    }
}

test "Swift SwiftPM-shaped indexing records closed-type facts and never resolves calls across files" {
    var tree = try Tree.init(testing.allocator);
    defer tree.deinit();
    const main_path = "Sources/Demo/Main.swift";
    const peer_path = "Sources/Demo/Peer.swift";
    try tree.write(main_path,
        \\func top() { peer() }
        \\private struct Box {
        \\    func pick(_ n: Int) -> String { "member" }
        \\    func run() -> String { _ = self.pick(1); return pick(2) }
        \\}
        \\struct Open {
        \\    func helper() {}
        \\    func go() { helper() }
        \\}
        \\
    );
    try tree.write(peer_path,
        \\func pick(_ s: String) -> String { "global" }
        \\func peer() {}
        \\extension Open { func helper(x: Int = 0) {} }
        \\
    );
    try tree.write("Package.swift", "// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"Demo\")\n");
    try tree.write(".build/debug/Generated.swift", "func generated() {}\n");
    try tree.write(".swiftpm/xcode/Cached.swift", "func cached() {}\n");
    try tree.write("DerivedData/Demo/Built.swift", "func built() {}\n");

    const initial = try tree.rescan();
    try testing.expectEqual(@as(usize, 3), initial.added);
    const baseline = tree.invocations();
    try testing.expectEqual(@as(usize, 3), baseline);
    var before = try tree.index.publish();
    defer before.deinit();
    const top = before.findDefinition(main_path, "top").?;
    const run = before.findDefinition(main_path, "run").?;
    const go = before.findDefinition(main_path, "go").?;
    const member = before.findDefinition(main_path, "pick").?;
    const global = before.findDefinition(peer_path, "pick").?;
    const peer = before.findDefinition(peer_path, "peer").?;
    const member_calls: semidx.core.Snapshot.RelationshipFilter = .{
        .kind = .calls,
        .source = run.id,
        .target = member.id,
        .resolution = .fact,
    };
    try testing.expectEqual(@as(usize, 2), before.countRelationships(member_calls));
    try testing.expectEqual(@as(usize, 2), before.countRelationships(.{ .kind = .calls, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .target = global.id }));
    try testing.expectEqual(@as(usize, 0), before.countRelationships(.{ .kind = .calls, .target = peer.id }));
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = top.id,
        .designator = "peer",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 1), before.countRelationships(.{
        .kind = .calls,
        .source = go.id,
        .designator = "helper",
        .resolution = .unresolved,
    }));
    try testing.expectEqual(@as(usize, 1), before.countDiagnostics(.confirmed_absence));
    try testing.expectEqual(@as(usize, 0), before.countApproximateAssertions());

    try tree.write(peer_path, "func pick(_ s: String) -> String { \"edited\" }\nfunc peer() { _ = 1 }\n");
    const edit = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), edit.changed);
    try testing.expectEqual(@as(usize, 2), edit.unchanged);
    try testing.expectEqual(baseline + 1, tree.invocations());
    var after = try tree.index.publish();
    defer after.deinit();
    try testing.expectEqual(peer.id, after.findDefinition(peer_path, "peer").?.id);
    try testing.expectEqual(@as(usize, 2), after.countRelationships(member_calls));

    try tree.write(main_path, "private struct Box { func run(\n");
    _ = try tree.rescan();
    var broken = try tree.index.publish();
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), broken.countDiagnostics(.analysis_failed));
    try testing.expect(broken.findDefinition(main_path, "run") == null);
    try testing.expectEqual(@as(usize, 0), broken.countRelationships(member_calls));
    var stale_calls = member_calls;
    stale_calls.freshness = .stale;
    try testing.expectEqual(@as(usize, 2), broken.countRelationships(stale_calls));
}

test "Kotlin closed roots isolate compilations, inventory declarations and blockers, and keep ADR 017 facts" {
    const cross_dir = try std.fs.path.join(testing.allocator, &.{
        std.fs.path.dirname(build_options.fixtures_dir).?,
        "kotlin-cross-file",
    });
    defer testing.allocator.free(cross_dir);

    var found = try semidx.source.discovery.scan(testing.allocator, testing.io, cross_dir, .{});
    defer found.deinit();
    try testing.expectEqual(@as(usize, 12), found.units.len);

    var scoped = try semidx.Index.initWithOptions(testing.allocator, cross_dir, .{
        .kotlin_closed_roots = &.{ "compilation_a", "compilation_b" },
    });
    defer scoped.deinit();
    _ = try scoped.applyScan(found);

    var baseline = try semidx.Index.init(testing.allocator, cross_dir);
    defer baseline.deinit();
    _ = try baseline.applyScan(found);

    // ADR 017 member call facts are unchanged. Inside the declared roots, rule
    // 1 adds signature references, rule 2 settles 23 bare top-level calls
    // that ADR 017 leaves unresolved: the 8 labeled positives and the 15
    // zero-argument calls `main` makes to same-package functions, each
    // confirmed by `kotlinc-jvm 2.4.21` (`invokestatic sample/app/CallersKt`),
    // and rule 3 settles its 6 labeled calls on typed parameters
    // (`invokevirtual` of the selected member).
    var scoped_snap = try scoped.publish();
    defer scoped_snap.deinit();
    var baseline_snap = try baseline.publish();
    defer baseline_snap.deinit();
    try testing.expectEqual(
        baseline_snap.countRelationships(.{ .kind = .calls, .resolution = .fact }) + 29,
        scoped_snap.countRelationships(.{ .kind = .calls, .resolution = .fact }),
    );
    try testing.expectEqual(
        baseline_snap.countRelationships(.{ .kind = .calls }),
        scoped_snap.countRelationships(.{ .kind = .calls }),
    );
    try testing.expectEqual(@as(usize, 0), baseline_snap.countRelationships(.{ .kind = .references }));
    try testing.expect(scoped_snap.countRelationships(.{ .kind = .references, .resolution = .fact }) > 0);

    try testing.expectEqual(@as(usize, 2), scoped.kotlinClosedRoots().len);
    try testing.expectEqualStrings("compilation_a", scoped.kotlinClosedRoots()[0]);
    try testing.expectEqualStrings("compilation_b", scoped.kotlinClosedRoots()[1]);
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, scoped.kotlinClosureStatus(0));
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, scoped.kotlinClosureStatus(1));

    const lib_a = scoped.graph.unitByPath("compilation_a/src/sample/lib/Library.kt").?;
    const lib_b = scoped.graph.unitByPath("compilation_b/src/sample/lib/Library.kt").?;
    try testing.expectEqual(@as(?u32, 0), scoped.analyzer.kotlin_scope.scopeOfUnit(lib_a));
    try testing.expectEqual(@as(?u32, 1), scoped.analyzer.kotlin_scope.scopeOfUnit(lib_b));

    const inv_a = scoped.analyzer.kotlin_scope.inventoryOf(lib_a).?;
    try testing.expect(inv_a.parse_clean and !inv_a.opens_scope and !inv_a.opens_package);
    try testing.expectEqualStrings("sample.lib", inv_a.package);
    try testing.expect(inv_a.findType("Token").?.ordinary_final_class);
    try testing.expect(inv_a.findType("ExplicitFinal").?.ordinary_final_class);
    try testing.expect(inv_a.findType("InternalToken").?.ordinary_final_class);
    try testing.expect(inv_a.findType("ServiceIface").?.eligible);
    try testing.expect(!inv_a.findType("ServiceIface").?.ordinary_final_class);
    try testing.expect(inv_a.findType("ConfigObj").?.eligible);
    try testing.expect(!inv_a.findType("OpenBox").?.ordinary_final_class);
    try testing.expect(!inv_a.findType("DataBox").?.ordinary_final_class);
    try testing.expect(!inv_a.findType("WithSuper").?.ordinary_final_class);
    try testing.expect(!inv_a.findType("WithCompanion").?.ordinary_final_class);
    try testing.expect(!inv_a.findType("WithNested").?.ordinary_final_class);
    try testing.expect(!inv_a.findType("PrivateLibType").?.eligible);
    try testing.expect(!inv_a.findType("AliasType").?.eligible);

    const token_cls = inv_a.findClass("Token").?;
    try testing.expect(token_cls.findMember("value").?.eligible);
    try testing.expect(!token_cls.findMember("secret").?.eligible);
    try testing.expect(!token_cls.findMember("dup").?.eligible);
    try testing.expect(!token_cls.findMember("suspendMember").?.eligible);
    try testing.expect(!token_cls.findMember("genMember").?.eligible);
    try testing.expect(!token_cls.findMember("withDefault").?.eligible);
    try testing.expect(!token_cls.findMember("withVararg").?.eligible);
    try testing.expect(!token_cls.findMember("hiddenMember").?.eligible);

    const inv_b = scoped.analyzer.kotlin_scope.inventoryOf(lib_b).?;
    try testing.expectEqualStrings("sample.lib", inv_b.package);
    try testing.expect(inv_b.findType("Token").?.ordinary_final_class);
}

test "Kotlin closed-root closure responds to empty, broken, Java, scan-blocked, unavailable, and moved units" {
    const Scope = semidx.frontends.kotlin_scope;
    var tree = try Tree.initWithOptions(testing.allocator, .{
        .kotlin_closed_roots = &.{ "mod_a/src", "mod_b/src" },
    });
    defer tree.deinit();

    // Clean package-only file + comment-only file preserve closure.
    try tree.write("mod_a/src/EmptyPkg.kt", "package a\n// nothing here\n");
    try tree.write("mod_b/src/EmptyDefault.kt", "/* empty */\n");
    try tree.write("outside/Helper.java", "class Helper {}\n");
    _ = try tree.rescan();

    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(0));
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));
    try testing.expect(tree.index.analyzer.kotlin_scope.isPackageClosed(&tree.index.graph, 0, "a"));

    var snap0 = try tree.index.publish();
    defer snap0.deinit();
    const empty_u = tree.index.graph.unitByPath("mod_a/src/EmptyPkg.kt").?;
    try testing.expect(tree.index.analyzer.kotlin_scope.inventoryOf(empty_u).?.isEmptySurface());

    // Java file inside mod_a opens mod_a without affecting mod_b.
    try tree.write("mod_a/src/Interop.java", "package a;\nclass Interop {}\n");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.java_input, tree.index.kotlinClosureStatus(0));
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));

    // Move Java file to mod_b: mod_a closes, mod_b opens.
    try tree.move("mod_a/src/Interop.java", "mod_b/src/Interop.java");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(0));
    try testing.expectEqual(Scope.ClosureBlocker.java_input, tree.index.kotlinClosureStatus(1));

    try tree.remove("mod_b/src/Interop.java");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));

    // Broken Kotlin syntax inside mod_a opens mod_a only; repairing closes it.
    // A unit whose analysis failed is not current in the graph, and closure
    // reports the graph's freshness before the unit's inventory. The inventory
    // still records the failed parse as opening the root on its own.
    try tree.write("mod_a/src/Broken.kt", "package a\nclass Broken {\n");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.pending_or_stale_unit, tree.index.kotlinClosureStatus(0));
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));
    const broken_u = tree.index.graph.unitByPath("mod_a/src/Broken.kt").?;
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.pending, tree.index.graph.unit(broken_u).?.analysis());
    const broken_inv = tree.index.analyzer.kotlin_scope.inventoryOf(broken_u).?;
    try testing.expect(!broken_inv.parse_clean and broken_inv.opens_scope);

    try tree.write("mod_a/src/Broken.kt", "package a\nclass Broken\n");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(0));

    // Breaking a unit that was current leaves it stale, with the same reason.
    try tree.write("mod_a/src/Broken.kt", "package a\nclass Broken {\n");
    _ = try tree.rescan();
    try testing.expectEqual(semidx.core.graph.UnitAnalysis.stale, tree.index.graph.unit(broken_u).?.analysis());
    try testing.expectEqual(Scope.ClosureBlocker.pending_or_stale_unit, tree.index.kotlinClosureStatus(0));
    try tree.write("mod_a/src/Broken.kt", "package a\nclass Broken\n");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(0));

    // Scan blocker inside mod_a opens mod_a; symlink diagnostic on mod_a opens mod_a.
    tree.tmp.dir.symLink(testing.io, ".", "mod_a/src/loop", .{ .is_directory = true }) catch |err| switch (err) {
        error.AccessDenied, error.Unexpected => return error.SkipZigTest,
        else => return err,
    };
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.scan_incomplete, tree.index.kotlinClosureStatus(0));
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));
    try tree.tmp.dir.deleteFile(testing.io, "mod_a/src/loop");
    _ = try tree.rescan();
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(0));

    // Root availability transition opens and closes the affected scope.
    try tree.index.setKotlinRootAvailable(1, false);
    try testing.expectEqual(Scope.ClosureBlocker.root_unavailable, tree.index.kotlinClosureStatus(1));
    try tree.index.setKotlinRootAvailable(1, true);
    try testing.expectEqual(Scope.ClosureBlocker.closed, tree.index.kotlinClosureStatus(1));
}

test "a Kotlin reader moved to another closed root is no longer reanalyzed for its former root's providers" {
    // The reader writes no signature type, so the frontend records no hint
    // for it; the hints a reader of `work` and `Token.value` would record are
    // noted directly. Everything else is the ordinary rescan path.
    var tree = try Tree.initWithOptions(testing.allocator, .{
        .kotlin_closed_roots = &.{ "a", "b" },
    });
    defer tree.deinit();

    try tree.write("a/Provider.kt", "package demo\nfun work() {}\n");
    try tree.write("a/Reader.kt", "package demo\nfun read() {}\n");
    try tree.write("b/Other.kt", "package demo\nfun other() {}\n");
    _ = try tree.rescan();

    const kotlin_scope = &tree.index.analyzer.kotlin_scope;
    const reader = tree.index.graph.unitByPath("a/Reader.kt").?;
    try kotlin_scope.noteScopeReader(0, reader);
    try kotlin_scope.noteNameReader(0, "demo", "work", reader);
    try kotlin_scope.noteMemberReader(0, "demo", "Token", "value", reader);

    // Positive control: while the reader sits in `a`, a change to the
    // provider's surface reanalyzes the provider and the reader.
    var before = tree.invocations();
    try tree.write("a/Provider.kt", "package demo\nfun work(x: Int) {}\n");
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);

    try tree.move("a/Reader.kt", "b/Reader.kt");
    _ = try tree.rescan();
    try testing.expectEqual(@as(?u32, 1), kotlin_scope.scopeOfUnit(reader));

    // The same provider change now reanalyzes the provider alone.
    before = tree.invocations();
    try tree.write("a/Provider.kt", "package demo\nfun work() {}\n");
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 1), tree.invocations() - before);
    // The provider writes `Int` and stays a reader of its own root.
    try testing.expect(std.mem.indexOfScalar(model.SourceUnitId, kotlin_scope.readersOfScope(0), reader) == null);
    try testing.expectEqual(@as(usize, 0), (try kotlin_scope.readersOfName(0, "demo", "work", testing.allocator)).len);
    try testing.expectEqual(@as(usize, 0), (try kotlin_scope.readersOfMember(0, "demo", "Token", "value", testing.allocator)).len);

    // A reader removed from the tree leaves no hint behind either.
    const other = tree.index.graph.unitByPath("b/Other.kt").?;
    try kotlin_scope.noteNameReader(1, "demo", "work", other);
    try tree.remove("b/Other.kt");
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 0), (try kotlin_scope.readersOfName(1, "demo", "work", testing.allocator)).len);
}

const KotlinLabelTarget = struct {
    path: []const u8,
    role: []const u8,
    /// The top-level type that declares a member target.
    container: ?[]const u8 = null,
    name: []const u8,
    line: u32,
};

const KotlinLabel = struct {
    id: []const u8,
    rule: []const u8,
    source_path: []const u8,
    source_callable: []const u8,
    symbol_written: []const u8,
    expected_category: []const u8,
    expected_target: ?KotlinLabelTarget = null,
    expected_targets: ?[]const KotlinLabelTarget = null,
};

/// The explanation each rule 1 and rule 2 negative of the fixture must carry.
const kotlin_label_reasons = [_][2][]const u8{
    .{ "r1-neg-type-param-shadow", "type parameter of this Kotlin callable" },
    .{ "r1-neg-type-param-shadow-nullable", "type parameter of this Kotlin callable" },
    .{ "r1-neg-typealias", "type alias" },
    .{ "r1-neg-stdlib-classpath", "Kotlin/JVM library or the JDK" },
    .{ "r1-neg-wildcard-import", "wildcard import" },
    .{ "r1-neg-inherited-nested", "nested in a superclass" },
    .{ "r1-neg-inherited-nested-beats-import", "nested in a superclass" },
    .{ "r1-neg-outside-superclass", "outside the closed root and may declare a nested classifier" },
    .{ "r1-neg-renamed-import-hides-package-type", "renaming Kotlin import hides" },
    .{ "r1-neg-renamed-import-hides-superclass", "not a simple name its unit binds" },
    .{ "r2-neg-local-shadow", "local Kotlin binding competes" },
    .{ "r2-neg-default-param", "declares value parameters" },
    .{ "r2-neg-vararg-param", "declares value parameters" },
    .{ "r2-neg-overloaded", "more than one top-level Kotlin declaration" },
    .{ "r2-neg-competing-property", "more than one top-level Kotlin declaration" },
    .{ "r2-neg-constructor-call", "classifier, whose constructor or invoke operator" },
    .{ "r2-neg-hidden-deprecated", "function is annotated" },
    .{ "r2-neg-nested-lambda", "inside a lambda" },
    .{ "r2-neg-wildcard-import", "wildcard import may supply" },
    .{ "r2-neg-renamed-import-hides-package-function", "renaming Kotlin import hides" },
    .{ "r2-neg-renamed-import-hides-same-file-function", "renaming Kotlin import hides" },
    .{ "r3-neg-extension-beats-member", "passes value arguments" },
    .{ "r3-neg-private-member-lost-to-ext", "member is not public or internal" },
    .{ "r3-neg-type-arg-lost-to-ext", "passes explicit type arguments" },
    .{ "r3-neg-trailing-lambda-lost-to-ext", "passes a trailing lambda" },
    .{ "r3-neg-hidden-member-lost-to-ext", "member is annotated" },
    .{ "r3-neg-open-class", "not an ordinary final class" },
    .{ "r3-neg-interface", "receiver type is not a class" },
    .{ "r3-neg-data-class", "not an ordinary final class" },
    .{ "r3-neg-supertypes", "declares supertypes" },
    .{ "r3-neg-companion", "declares a companion object" },
    .{ "r3-neg-nested-type", "declares a nested classifier" },
    .{ "r3-neg-nullable-safe-call", "unestablished receiver" },
    .{ "r3-neg-shadowed-param", "unestablished receiver" },
    .{ "r3-neg-overloaded-member", "more than one member of the Kotlin receiver class" },
    .{ "r3-neg-param-cast-refinement", "may be refined or read before this call" },
    .{ "r3-neg-param-contract-refinement", "may be refined or read before this call" },
    .{ "r3-neg-param-equality-refinement", "may be refined or read before this call" },
    .{ "r3-neg-wildcard-param", "wildcard import may supply" },
};

fn kotlinLabelReason(id: []const u8) ?[]const u8 {
    for (kotlin_label_reasons) |entry| {
        if (std.mem.eql(u8, entry[0], id)) return entry[1];
    }
    return null;
}

test "Kotlin rule 1 signature references agree with every compiler-labeled fixture query" {
    var fixture = try KotlinLabeledFixture.init();
    defer fixture.deinit();
    // 9 Stage 0 rule 1 queries, 7 added with the rule 1 amendment, and 3
    // renaming-import controls from the Stage 3 review.
    try testing.expectEqual(@as(usize, 19), try fixture.check("rule1_signature_type", .references));

    // A fact reads its provider, so the reader depends on it.
    try testing.expect(dependsOn(&fixture.index, "compilation_a/src/sample/app/Callers.kt", "compilation_a/src/sample/lib/Library.kt"));
    try testing.expect(dependsOn(&fixture.index, "compilation_b/src/sample/app/Callers.kt", "compilation_b/src/sample/lib/Library.kt"));
    try testing.expect(!dependsOn(&fixture.index, "compilation_b/src/sample/app/Callers.kt", "compilation_a/src/sample/lib/Library.kt"));
}

test "Kotlin rule 2 top-level calls agree with every compiler-labeled fixture query" {
    var fixture = try KotlinLabeledFixture.init();
    defer fixture.deinit();
    // The 6 Stage 0 positives and 9 negatives of rule 2, and 4
    // renaming-import controls from the Stage 3 review.
    try testing.expectEqual(@as(usize, 19), try fixture.check("rule2_top_level_call", .calls));

    // Each compilation's caller reads its own `Peer.kt` and never the other's.
    try testing.expect(dependsOn(&fixture.index, "compilation_a/src/sample/app/Callers.kt", "compilation_a/src/sample/app/Peer.kt"));
    try testing.expect(dependsOn(&fixture.index, "compilation_b/src/sample/app/Callers.kt", "compilation_b/src/sample/app/Peer.kt"));
    try testing.expect(!dependsOn(&fixture.index, "compilation_b/src/sample/app/Callers.kt", "compilation_a/src/sample/app/Peer.kt"));
    try testing.expect(!dependsOn(&fixture.index, "compilation_a/src/sample/app/Callers.kt", "compilation_b/src/sample/lib/Library.kt"));

    // The incoming calls of the shared name `top` stay in each compilation.
    for ([_][2][]const u8{
        .{ "compilation_a/src/sample/lib/Library.kt", "compilation_a/src/sample/app/Callers.kt" },
        .{ "compilation_b/src/sample/lib/Library.kt", "compilation_b/src/sample/app/Callers.kt" },
    }) |pair| {
        const top = fixture.snapshot.findDefinition(pair[0], "top").?;
        var incoming = fixture.snapshot.relationships(.{ .kind = .calls, .target = top.id });
        var count: usize = 0;
        while (incoming.next()) |claim| {
            const source = fixture.snapshot.entityById(claim.relationship().?.source).?;
            try testing.expectEqualStrings(pair[1], fixture.snapshot.unit(source.identity.scope.unit).?.path);
            try testing.expectEqualStrings("rule2ImportAlias", source.identity.name.?);
            count += 1;
        }
        try testing.expectEqual(@as(usize, 1), count);
    }
}

test "Kotlin rule 3 calls on typed parameters agree with every compiler-labeled fixture query" {
    var fixture = try KotlinLabeledFixture.init();
    defer fixture.deinit();
    // The 6 Stage 0 positives and 18 negatives of rule 3.
    try testing.expectEqual(@as(usize, 24), try fixture.check("rule3_typed_param_call", .calls));

    // The member's unit is the provider, in each compilation separately.
    try testing.expect(dependsOn(&fixture.index, "compilation_a/src/sample/app/Callers.kt", "compilation_a/src/sample/lib/Library.kt"));
    try testing.expect(!dependsOn(&fixture.index, "compilation_b/src/sample/app/Callers.kt", "compilation_a/src/sample/lib/Library.kt"));

    // Each compilation's `Token.value` is called on a typed parameter from
    // its own `Callers.kt` only.
    for ([_][2][]const u8{
        .{ "compilation_a/src/sample/lib/Library.kt", "compilation_a/src/sample/app/Callers.kt" },
        .{ "compilation_b/src/sample/lib/Library.kt", "compilation_b/src/sample/app/Callers.kt" },
    }) |pair| {
        const value = definitionIn(&fixture.snapshot, pair[0], "Token", "value").?;
        var incoming = fixture.snapshot.relationships(.{ .kind = .calls, .target = value.id });
        var count: usize = 0;
        while (incoming.next()) |claim| {
            const source = fixture.snapshot.entityById(claim.relationship().?.source).?;
            try testing.expectEqualStrings(pair[1], fixture.snapshot.unit(source.identity.scope.unit).?.path);
            try testing.expectEqualStrings("rule3AliasFinalParam", source.identity.name.?);
            count += 1;
        }
        try testing.expectEqual(@as(usize, 1), count);
    }
}

const KotlinLabels = struct { queries: []const KotlinLabel };

/// Both fixture compilations of `fixtures/kotlin-cross-file`, indexed with
/// their closed roots, and the labeled queries `kotlinc-jvm 2.4.21` settled.
const KotlinLabeledFixture = struct {
    labels_json: []u8,
    parsed: std.json.Parsed(KotlinLabels),
    index: semidx.Index,
    snapshot: semidx.Snapshot,

    fn init() !KotlinLabeledFixture {
        const gpa = testing.allocator;
        const cross_dir = try std.fs.path.join(gpa, &.{
            std.fs.path.dirname(build_options.fixtures_dir).?,
            "kotlin-cross-file",
        });
        defer gpa.free(cross_dir);
        const labels_path = try std.fs.path.join(gpa, &.{ cross_dir, "labeled_queries.json" });
        defer gpa.free(labels_path);
        const labels_json = try std.Io.Dir.cwd().readFileAlloc(testing.io, labels_path, gpa, .limited(1 << 20));
        errdefer gpa.free(labels_json);
        var parsed = try std.json.parseFromSlice(
            KotlinLabels,
            gpa,
            labels_json,
            .{ .ignore_unknown_fields = true },
        );
        errdefer parsed.deinit();

        var found = try semidx.source.discovery.scan(gpa, testing.io, cross_dir, .{});
        defer found.deinit();
        var index = try semidx.Index.initWithOptions(gpa, cross_dir, .{
            .kotlin_closed_roots = &.{ "compilation_a", "compilation_b" },
        });
        errdefer index.deinit();
        _ = try index.applyScan(found);
        return .{ .labels_json = labels_json, .parsed = parsed, .index = index, .snapshot = try index.publish() };
    }

    fn deinit(self: *KotlinLabeledFixture) void {
        self.snapshot.deinit();
        self.index.deinit();
        self.parsed.deinit();
        testing.allocator.free(self.labels_json);
    }

    /// Checks every label of `rule` against the `kind` claims of its source
    /// callable whose evidence is the written symbol, and returns how many.
    fn check(self: *KotlinLabeledFixture, rule: []const u8, relationship_kind: model.RelationshipKind) !usize {
        const snapshot = &self.snapshot;
        var checked: usize = 0;
        for (self.parsed.value.queries) |label| {
            if (!std.mem.eql(u8, label.rule, rule)) continue;
            errdefer std.debug.print("label: {s}\n", .{label.id});
            const dot = std.mem.indexOfScalar(u8, label.source_callable, '.');
            const container = if (dot) |at| label.source_callable[0..at] else null;
            const name = if (dot) |at| label.source_callable[at + 1 ..] else label.source_callable;
            const from = definitionIn(snapshot, label.source_path, container, name).?;

            const one = [_]KotlinLabelTarget{label.expected_target orelse undefined};
            const targets: []const KotlinLabelTarget = label.expected_targets orelse
                if (label.expected_target != null) &one else &.{};
            const fact = std.mem.eql(u8, label.expected_category, "fact");
            try testing.expect(fact == (targets.len > 0));

            var symbols = std.mem.splitScalar(u8, label.symbol_written, ',');
            var position: usize = 0;
            while (symbols.next()) |written| : (position += 1) {
                var claims = snapshot.relationships(.{ .kind = relationship_kind, .source = from.id });
                var seen: usize = 0;
                while (claims.next()) |claim| {
                    if (!std.mem.eql(u8, claim.evidence.?.text, written)) continue;
                    seen += 1;
                    const target = claim.relationship().?.target;
                    if (fact) {
                        const expected = targets[position];
                        try testing.expect(claim.resolution.isFact());
                        try testing.expect(target == .entity);
                        const entity = snapshot.entityById(target.entity).?;
                        try testing.expectEqualStrings(expected.name, entity.identity.name.?);
                        try testing.expectEqualStrings(expected.role, entity.identity.role);
                        try testing.expectEqualStrings(expected.path, snapshot.unit(entity.identity.scope.unit).?.path);
                        try testing.expectEqual(expected.line, entity.evidence.?.range.start_row + 1);
                        if (expected.container) |container_name| {
                            try testing.expectEqual(@as(usize, 1), entity.identity.container_path.len);
                            try testing.expectEqualStrings(container_name, entity.identity.container_path[0]);
                        }
                    } else {
                        try testing.expect(target == .designator);
                        try testing.expect(claim.resolution.category() == .unresolved);
                        const bare = std.mem.trimEnd(u8, written, "?");
                        try testing.expectEqualStrings(bare, target.designator.name);
                        const reason = claim.resolution.unresolved.explanation;
                        if (kotlinLabelReason(label.id)) |fragment| {
                            if (std.mem.indexOf(u8, reason, fragment) == null) {
                                std.debug.print("reason: {s}\n", .{reason});
                                return error.TestUnexpectedResult;
                            }
                        }
                    }
                }
                try testing.expect(seen > 0);
            }
            checked += 1;
        }
        return checked;
    }
};

/// Every current Kotlin claim of `relationship_kind` in `snapshot`, one
/// sorted line each, named by paths and names rather than entity ids so two
/// indexes compare: source definition, target definition or designator,
/// resolution and its reason, freshness, and evidence location and text.
///
/// A stale claim is one a unit made before its contents changed and its new
/// contents failed to analyze. An incremental index keeps it, marked stale;
/// a fresh index never saw it. So stale claims are left out of the lines,
/// and each must belong to a unit whose analysis is not current.
fn kotlinClaimLines(
    gpa: std.mem.Allocator,
    snapshot: *const semidx.Snapshot,
    relationship_kind: model.RelationshipKind,
) !std.ArrayList([]u8) {
    var lines: std.ArrayList([]u8) = .empty;
    errdefer {
        for (lines.items) |line| gpa.free(line);
        lines.deinit(gpa);
    }
    var claims = snapshot.relationships(.{ .kind = relationship_kind, .freshness = null });
    while (claims.next()) |claim| {
        if (!std.mem.eql(u8, claim.producer.name, "frontend.kotlin")) continue;
        if (snapshot.assertionFreshness(claim) != .current) {
            try testing.expect(snapshot.unit(claim.evidence.?.unit).?.analysis() != .current);
            continue;
        }
        const relationship = claim.relationship().?;
        const source = snapshot.entityById(relationship.source).?;
        var target_buf: [512]u8 = undefined;
        const target = switch (relationship.target) {
            .entity => |id| blk: {
                const entity = snapshot.entityById(id).?;
                break :blk try std.fmt.bufPrint(&target_buf, "{s}:{s}:{s}", .{
                    snapshot.unit(entity.identity.scope.unit).?.path,
                    entity.identity.role,
                    entity.identity.name.?,
                });
            },
            .designator => |designator| try std.fmt.bufPrint(&target_buf, "?{s}", .{designator.name}),
        };
        const resolution = switch (claim.resolution) {
            .fact => |fact| fact.method,
            .unresolved => |unresolved| unresolved.explanation,
            .approximate => |approximate| approximate.basis,
        };
        const evidence = claim.evidence.?;
        const container = if (source.identity.container_path.len > 0) source.identity.container_path[0] else "";
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "{s}:{s}.{s} -> {s} [{s}: {s}] {s} @{d}:{d}-{d}:{d} '{s}'", .{
            snapshot.unit(source.identity.scope.unit).?.path,
            container,
            source.identity.name.?,
            target,
            @tagName(claim.resolution.category()),
            resolution,
            @tagName(snapshot.assertionFreshness(claim)),
            evidence.range.start_row,
            evidence.range.start_column,
            evidence.range.end_row,
            evidence.range.end_column,
            evidence.text,
        }));
    }
    std.mem.sort([]u8, lines.items, {}, struct {
        fn less(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return lines;
}

fn freeLines(gpa: std.mem.Allocator, lines: *std.ArrayList([]u8)) void {
    for (lines.items) |line| gpa.free(line);
    lines.deinit(gpa);
}

fn hasLine(lines: []const []u8, fragments: []const []const u8) bool {
    outer: for (lines) |line| {
        for (fragments) |fragment| {
            if (std.mem.indexOf(u8, line, fragment) == null) continue :outer;
        }
        return true;
    }
    return false;
}

const kotlin_parity_roots: []const []const u8 = &.{ "a/src", "b/src" };

/// Rescans `tree`, indexes the same files afresh with the same roots, and
/// requires both to publish the same Kotlin references and calls. Returns
/// the reference lines.
fn expectKotlinParity(tree: *Tree) !std.ArrayList([]u8) {
    return expectKotlinParityOf(tree, .references);
}

/// As `expectKotlinParity`, returning the call lines.
fn expectKotlinCallParity(tree: *Tree) !std.ArrayList([]u8) {
    return expectKotlinParityOf(tree, .calls);
}

fn expectKotlinParityOf(tree: *Tree, returned: model.RelationshipKind) !std.ArrayList([]u8) {
    const gpa = testing.allocator;
    _ = try tree.rescan();
    var fresh = try semidx.Index.initWithOptions(gpa, "tree", .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer fresh.deinit();
    var found = try semidx.source.discovery.scanDir(gpa, testing.io, tree.tmp.dir, "tree", .{});
    defer found.deinit();
    _ = try fresh.applyScan(found);

    var incremental_snap = try tree.index.publish();
    defer incremental_snap.deinit();
    var fresh_snap = try fresh.publish();
    defer fresh_snap.deinit();
    var result: ?std.ArrayList([]u8) = null;
    errdefer if (result) |*lines| freeLines(gpa, lines);
    for ([_]model.RelationshipKind{ .references, .calls }) |relationship_kind| {
        var incremental = try kotlinClaimLines(gpa, &incremental_snap, relationship_kind);
        errdefer freeLines(gpa, &incremental);
        var rebuilt = try kotlinClaimLines(gpa, &fresh_snap, relationship_kind);
        defer freeLines(gpa, &rebuilt);
        errdefer {
            std.debug.print("{s} incremental:\n", .{@tagName(relationship_kind)});
            for (incremental.items) |line| std.debug.print("  {s}\n", .{line});
            std.debug.print("{s} fresh:\n", .{@tagName(relationship_kind)});
            for (rebuilt.items) |line| std.debug.print("  {s}\n", .{line});
        }
        try testing.expectEqual(rebuilt.items.len, incremental.items.len);
        for (rebuilt.items, incremental.items) |want, got| try testing.expectEqualStrings(want, got);
        if (relationship_kind == returned) {
            result = incremental;
        } else {
            freeLines(gpa, &incremental);
        }
    }
    return result.?;
}

test "Kotlin signature references match a fresh index across provider, closure, chain and root edits" {
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();

    const reader = "a/src/app/Reader.kt";
    try tree.write(reader,
        \\package app
        \\
        \\import lib.Token as Alias
        \\
        \\fun take(t: Alias, p: Peer?): Peer = p!!
        \\
        \\class Sub : Base() {
        \\    fun keep(x: Peer): Alias? = null
        \\}
        \\
    );
    try tree.write("a/src/app/Peer.kt", "package app\n\nclass Peer\n");
    try tree.write("a/src/app/Base.kt", "package app\n\nopen class Base\n");
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Token\n");
    // A second compilation reusing every name.
    try tree.write("b/src/app/Peer.kt", "package app\n\nclass Peer\n");
    try tree.write("b/src/app/Reader.kt", "package app\n\nfun take(p: Peer): Peer = p\n");

    const token_fact = [_][]const u8{ "a/src/app/Reader.kt:.take -> a/src/lib/Lib.kt:class:Token [fact", "'Alias'" };
    const peer_nullable_fact = [_][]const u8{ "a/src/app/Reader.kt:.take -> a/src/app/Peer.kt:class:Peer [fact", "'Peer?'" };
    const keep_peer_fact = [_][]const u8{ "a/src/app/Reader.kt:Sub.keep -> a/src/app/Peer.kt:class:Peer [fact", "'Peer'" };
    const keep_alias_fact = [_][]const u8{ "a/src/app/Reader.kt:Sub.keep -> a/src/lib/Lib.kt:class:Token [fact", "'Alias?'" };
    const b_fact = [_][]const u8{"b/src/app/Reader.kt:.take -> b/src/app/Peer.kt:class:Peer [fact"};

    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
        try testing.expect(hasLine(lines.items, &peer_nullable_fact));
        try testing.expect(hasLine(lines.items, &keep_peer_fact));
        try testing.expect(hasLine(lines.items, &keep_alias_fact));
        try testing.expect(hasLine(lines.items, &b_fact));
    }

    // A body edit keeps the provider's identity, and the reader's target.
    var token_snap = try tree.index.publish();
    const token_id = token_snap.findDefinition("a/src/lib/Lib.kt", "Token").?.id;
    token_snap.deinit();
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Token {\n    fun v(): Int = 1\n}\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expectEqual(token_id, after.findDefinition("a/src/lib/Lib.kt", "Token").?.id);
    }

    // A classifier nested in the superclass now shadows `Peer` in `Sub` only.
    // Nothing `Sub` resolved lives in `Base.kt`, so only the chain hint
    // reaches it.
    try tree.write("a/src/app/Base.kt", "package app\n\nopen class Base {\n    class Peer\n}\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(!hasLine(lines.items, &keep_peer_fact));
        try testing.expect(hasLine(lines.items, &.{ "Sub.keep -> ?Peer [unresolved", "nested in a superclass" }));
        try testing.expect(hasLine(lines.items, &peer_nullable_fact));
        try testing.expect(hasLine(lines.items, &keep_alias_fact));
    }
    try tree.write("a/src/app/Base.kt", "package app\n\nopen class Base\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &keep_peer_fact));
    }

    // Rename, removal and re-addition of the imported provider.
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Tokenized\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".take -> ?Alias [unresolved", "declares no top-level classifier" }));
    }
    // The reader resolved nothing, so it depends on nothing: only the name
    // hint brings it back when the provider is renamed in place.
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Token\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
    }
    try tree.remove("a/src/lib/Lib.kt");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".take -> ?Alias [unresolved", "outside the closed root" }));
    }
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Token\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
    }

    // A competing declaration of the package, then its removal.
    try tree.write("a/src/app/Twin.kt", "package app\n\nclass Peer\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".take -> ?Peer [unresolved", "more than one top-level Kotlin declaration" }));
        try testing.expect(hasLine(lines.items, &b_fact));
    }
    try tree.remove("a/src/app/Twin.kt");

    // A unit that does not parse opens root `a` alone; repairing it closes it.
    try tree.write("a/src/app/Broken.kt", "package app\n\nclass Broken {\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(!hasLine(lines.items, &token_fact));
        try testing.expect(hasLine(lines.items, &.{ ".take -> ?Alias [unresolved", "pending or stale" }));
        try testing.expect(hasLine(lines.items, &b_fact));
    }
    try tree.write("a/src/app/Broken.kt", "package app\n\nclass Broken\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
    }

    // The reader and its provider change in one scan: whichever is analyzed
    // first sees the other stale, and the batch must still settle.
    try tree.write(reader,
        \\package app
        \\
        \\import lib.Token as Alias
        \\
        \\fun take(t: Alias, p: Peer?): Peer = p!!
        \\
        \\class Sub : Base() {
        \\    fun keep(x: Peer): Alias? = null
        \\}
        \\// edited together with its provider
        \\
    );
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nclass Token {\n    fun w(): Int = 2\n}\n");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
        try testing.expect(hasLine(lines.items, &keep_peer_fact));
    }

    // The provider moves to the other root, and back.
    try tree.move("a/src/lib/Lib.kt", "b/src/lib/Lib.kt");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".take -> ?Alias [unresolved", "outside the closed root" }));
    }
    try tree.move("b/src/lib/Lib.kt", "a/src/lib/Lib.kt");
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &token_fact));
    }

    // An import edit rebinds the written name.
    try tree.write(reader,
        \\package app
        \\
        \\import lib.Token
        \\
        \\fun take(t: Token, p: Peer?): Peer = p!!
        \\
        \\class Sub : Exception() {
        \\    fun keep(x: Peer): Token? = null
        \\}
        \\
    );
    {
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".take -> a/src/lib/Lib.kt:class:Token [fact", "'Token'" }));
        // A superclass outside the root leaves every name in `Sub` open.
        try testing.expect(hasLine(lines.items, &.{ "Sub.keep -> ?Token [unresolved", "outside the closed root and may declare" }));
    }
}

test "a Kotlin import alias resolves to the selected class in the reader's file or another, as a fresh index does" {
    // `kotlinc-jvm 2.4.21` selects `demo.Pixel` for `Alias?` in every state
    // below (Plan 026 Stage 2 review P1).
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const reader = "a/src/demo/Same.kt";
    const header = "package demo\n\nimport demo.Pixel as Alias\n\n";
    const body = "fun aliased(x: Alias?): Alias? = x\n";

    const States = struct { files: []const [2][]const u8, target: []const u8 };
    const states = [_]States{
        // A class named like the alias competes with nothing: the alias wins.
        .{ .files = &.{.{ reader, header ++ "class Pixel\nclass Alias\n\n" ++ body }}, .target = "a/src/demo/Same.kt:class:Pixel" },
        .{ .files = &.{.{ reader, header ++ "class Pixel\n\n" ++ body }}, .target = "a/src/demo/Same.kt:class:Pixel" },
        // `Pixel` leaves the reader's file, and comes back.
        .{ .files = &.{ .{ reader, header ++ body }, .{ "a/src/demo/Pixel.kt", "package demo\n\nclass Pixel\n" } }, .target = "a/src/demo/Pixel.kt:class:Pixel" },
        .{ .files = &.{.{ reader, header ++ "class Pixel\nclass Alias\n\n" ++ body }}, .target = "a/src/demo/Same.kt:class:Pixel" },
    };
    for (states, 0..) |state, number| {
        errdefer std.debug.print("alias state: {d}\n", .{number});
        if (number == 3) try tree.remove("a/src/demo/Pixel.kt");
        for (state.files) |file| try tree.write(file[0], file[1]);
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        var facts: usize = 0;
        for (lines.items) |line| {
            if (std.mem.indexOf(u8, line, ".aliased -> ") == null) continue;
            try testing.expect(std.mem.indexOf(u8, line, "'Alias?'") != null);
            const arrow = std.mem.indexOf(u8, line, " -> ").? + 4;
            try testing.expect(std.mem.startsWith(u8, line[arrow..], state.target));
            try testing.expect(std.mem.indexOf(u8, line, "[fact:") != null);
            facts += 1;
        }
        try testing.expectEqual(@as(usize, 2), facts);
    }
}

test "a Kotlin superclass name bound to a hidden declaration leaves inherited lookups unresolved, as a fresh index does" {
    // `kotlinc-jvm 2.4.21` passes over a `HIDDEN` deprecated import and binds
    // `Base` to `demo.Base`, whose nested `Token` it selects:
    // `(Ldemo/Base$Token;)Ldemo/Base$Token;`. Without the annotation it binds
    // `other.Base` and selects the top-level `demo.Token` (Plan 026 Stage 2
    // review, second P1).
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const hidden_interface =
        \\@Deprecated("hidden", level = DeprecationLevel.HIDDEN)
        \\interface HiddenBase
        \\
    ;
    const hidden_class = "@Deprecated(\"hidden\", level = DeprecationLevel.HIDDEN)\nopen class Base\n\n";
    try tree.write("a/src/demo/Base.kt",
        \\package demo
        \\
        \\class Token
        \\
        \\open class Base {
        \\    class Token
        \\}
        \\
    );
    try tree.write("a/src/demo/Derived.kt",
        \\package demo
        \\
        \\import other.Base
        \\
        \\class Derived : Base() {
        \\    fun chosen(x: Token?): Token? = x
        \\}
        \\
    );
    try tree.write("a/src/demo/ViaAlias.kt",
        \\package demo
        \\
        \\import other.HiddenBase as Base
        \\
        \\class ViaAlias : Base() {
        \\    fun chosen(x: Token?): Token? = x
        \\}
        \\
    );

    const States = struct { other: []const u8, derived_fact: bool };
    const states = [_]States{
        .{ .other = "package other\n\n" ++ hidden_class ++ hidden_interface, .derived_fact = false },
        // Positive control: the imported class binds, declares no `Token`,
        // and the package's top-level `Token` is selected.
        .{ .other = "package other\n\nopen class Base\n\n" ++ hidden_interface, .derived_fact = true },
        .{ .other = "package other\n\n" ++ hidden_class ++ hidden_interface, .derived_fact = false },
    };
    for (states, 0..) |state, number| {
        errdefer std.debug.print("hidden superclass state: {d}\n", .{number});
        try tree.write("a/src/other/Base.kt", state.other);
        var lines = try expectKotlinParity(&tree);
        defer freeLines(gpa, &lines);
        var derived: usize = 0;
        var via_alias: usize = 0;
        for (lines.items) |line| {
            if (std.mem.indexOf(u8, line, "Derived.chosen -> ") != null) {
                derived += 1;
                if (state.derived_fact) {
                    try testing.expect(std.mem.indexOf(u8, line, "-> a/src/demo/Base.kt:class:Token [fact:") != null);
                } else {
                    try testing.expect(std.mem.indexOf(u8, line, "-> ?Token [unresolved: a superclass name of the enclosing Kotlin type binds to a declaration") != null);
                }
            }
            if (std.mem.indexOf(u8, line, "ViaAlias.chosen -> ") != null) {
                via_alias += 1;
                try testing.expect(std.mem.indexOf(u8, line, "-> ?Token [unresolved: a superclass name of the enclosing Kotlin type binds to a declaration") != null);
            }
        }
        try testing.expectEqual(@as(usize, 2), derived);
        try testing.expectEqual(@as(usize, 2), via_alias);
    }
}

test "Kotlin top-level calls match a fresh index across provider, competitor, closure, import and root edits" {
    // `kotlinc-jvm 2.4.21` selects each fact target below with `invokestatic`
    // (Plan 026 Stage 3 probes): an aliased import, a same-package function in
    // another file and one in the reader's own file, and a same-package
    // function over a wildcard-imported one of the same name.
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();

    // The reader writes no signature type, so only its calls register it as
    // a reader of the root and of each name it looks up.
    const reader = "a/src/app/Reader.kt";
    const reader_source =
        \\package app
        \\
        \\import lib.top as work
        \\
        \\fun viaImport() = work()
        \\
        \\fun viaPackage() = peer()
        \\
        \\fun viaFile() = helper()
        \\
        \\fun helper() = "helper"
        \\
    ;
    const peer_source = "package app\n\nfun peer(): String = \"peer\"\n";
    const lib_source = "package lib\n\nfun top(): String = \"top\"\n";
    try tree.write(reader, reader_source);
    try tree.write("a/src/app/Peer.kt", peer_source);
    try tree.write("a/src/lib/Lib.kt", lib_source);
    // A second compilation reusing every name.
    try tree.write("b/src/app/Peer.kt", peer_source);
    try tree.write("b/src/app/Reader.kt", "package app\n\nfun viaPackage(): String = peer()\n");

    const import_fact = [_][]const u8{ "a/src/app/Reader.kt:.viaImport -> a/src/lib/Lib.kt:function:top [fact", "ADR 023 rule 2", "'work'" };
    const package_fact = [_][]const u8{ "a/src/app/Reader.kt:.viaPackage -> a/src/app/Peer.kt:function:peer [fact", "'peer'" };
    const file_fact = [_][]const u8{ "a/src/app/Reader.kt:.viaFile -> a/src/app/Reader.kt:function:helper [fact", "'helper'" };
    const b_fact = [_][]const u8{"b/src/app/Reader.kt:.viaPackage -> b/src/app/Peer.kt:function:peer [fact"};
    const all_facts = [_][]const []const u8{ &import_fact, &package_fact, &file_fact, &b_fact };

    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        for (all_facts) |fact| try testing.expect(hasLine(lines.items, fact));
    }

    // A body edit keeps the provider's identity, and the reader's target.
    var top_snap = try tree.index.publish();
    const top_id = top_snap.findDefinition("a/src/lib/Lib.kt", "top").?.id;
    top_snap.deinit();
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nfun top(): String = \"top, edited\"\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &import_fact));
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expectEqual(top_id, after.findDefinition("a/src/lib/Lib.kt", "top").?.id);
    }

    // Competing declarations of the package: a property in another file, an
    // overload beside the provider, and a classifier whose constructor or
    // `invoke` a bare call can reach. Root `b` keeps its own target.
    const competitors = [_][2][]const u8{
        .{ "a/src/app/Twin.kt", "package app\n\nval peer: () -> String = { \"twin\" }\n" },
        .{ "a/src/app/Peer.kt", "package app\n\nfun peer(): String = \"peer\"\n\nfun peer(x: Int): String = \"peer $x\"\n" },
        .{ "a/src/app/Twin.kt", "package app\n\nobject peer {\n    operator fun invoke(): String = \"object\"\n}\n" },
    };
    for (competitors, 0..) |competitor, number| {
        errdefer std.debug.print("competitor: {d}\n", .{number});
        try tree.write(competitor[0], competitor[1]);
        {
            var lines = try expectKotlinCallParity(&tree);
            defer freeLines(gpa, &lines);
            try testing.expect(!hasLine(lines.items, &package_fact));
            try testing.expect(hasLine(lines.items, &.{ ".viaPackage -> ?peer [unresolved", "more than one top-level Kotlin declaration" }));
            try testing.expect(hasLine(lines.items, &b_fact));
            try testing.expect(hasLine(lines.items, &import_fact));
        }
        if (std.mem.eql(u8, competitor[0], "a/src/app/Twin.kt")) {
            try tree.remove(competitor[0]);
        } else {
            try tree.write(competitor[0], peer_source);
        }
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &package_fact));
    }

    // The provider's own shape: a parameter, then a hiding annotation.
    const shapes = [_][2][]const u8{
        .{ "package lib\n\nfun top(x: Int = 1): String = \"top $x\"\n", "declares value parameters" },
        .{ "package lib\n\n@Deprecated(\"hidden\", level = DeprecationLevel.HIDDEN)\nfun top(): String = \"top\"\n", "function is annotated" },
        .{ "package lib\n\nprivate fun top(): String = \"top\"\n", "not public or internal" },
    };
    for (shapes, 0..) |shape, number| {
        errdefer std.debug.print("shape: {d}\n", .{number});
        try tree.write("a/src/lib/Lib.kt", shape[0]);
        {
            var lines = try expectKotlinCallParity(&tree);
            defer freeLines(gpa, &lines);
            try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", shape[1] }));
        }
        try tree.write("a/src/lib/Lib.kt", lib_source);
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &import_fact));
    }

    // A provider that does not parse opens root `a` alone; repairing it
    // closes it again.
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nfun top(): String = {\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", "pending or stale" }));
        try testing.expect(hasLine(lines.items, &.{ ".viaPackage -> ?peer [unresolved", "pending or stale" }));
        try testing.expect(hasLine(lines.items, &b_fact));
    }
    try tree.write("a/src/lib/Lib.kt", lib_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        for (all_facts) |fact| try testing.expect(hasLine(lines.items, fact));
    }

    // Rename away and back in place: the reader resolved nothing in between,
    // so only the name hint brings it back.
    try tree.write("a/src/lib/Lib.kt", "package lib\n\nfun topped(): String = \"top\"\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", "declares no top-level function of this name" }));
    }
    try tree.write("a/src/lib/Lib.kt", lib_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &import_fact));
    }

    // Removal and re-addition, then a move to the other root and back.
    try tree.remove("a/src/lib/Lib.kt");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", "outside the closed root" }));
    }
    try tree.write("a/src/lib/Lib.kt", lib_source);
    try tree.move("a/src/lib/Lib.kt", "b/src/lib/Lib.kt");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", "outside the closed root" }));
    }
    try tree.move("b/src/lib/Lib.kt", "a/src/lib/Lib.kt");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &import_fact));
    }

    // The same-file target moves to another file of the package, and back.
    try tree.write(reader, reader_source[0..std.mem.indexOf(u8, reader_source, "fun helper").?]);
    try tree.write("a/src/app/Helper.kt", "package app\n\nfun helper(): String = \"helper\"\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaFile -> a/src/app/Helper.kt:function:helper [fact", "'helper'" }));
    }
    try tree.remove("a/src/app/Helper.kt");
    try tree.write(reader, reader_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &file_fact));
    }

    // Reader edits: a local binding shadows the import, a wildcard import
    // supplies a name no higher level declares, and a same-package function
    // still beats a wildcard-imported one of the same name.
    try tree.write("a/src/other/Other.kt", "package other\n\nfun peer(): String = \"other\"\n\nfun onlyOther(): String = \"other\"\n");
    try tree.write(reader,
        \\package app
        \\
        \\import lib.top as work
        \\import other.*
        \\
        \\fun viaImport(): String {
        \\    val work = { "local" }
        \\    return work()
        \\}
        \\
        \\fun viaPackage(): String = peer()
        \\
        \\fun viaWildcard(): String = onlyOther()
        \\
    );
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaImport -> ?work [unresolved", "local Kotlin binding competes" }));
        try testing.expect(hasLine(lines.items, &package_fact));
        try testing.expect(hasLine(lines.items, &.{ ".viaWildcard -> ?onlyOther [unresolved", "wildcard import may supply" }));
    }

    // Outside the roots, ADR 017 behavior holds for the same call.
    try tree.write("outside/Plain.kt", "package app\n\nfun plain(): String = peer()\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ "outside/Plain.kt:.plain -> ?peer [unresolved", "no established member receiver" }));
    }
}

test "a Kotlin provider edit in one closed root reanalyzes no top-level caller of the other" {
    var tree = try Tree.initWithOptions(testing.allocator, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const peer_source = "package app\n\nfun peer(): String = \"peer\"\n";
    try tree.write("a/src/app/Peer.kt", peer_source);
    try tree.write("a/src/app/Reader.kt", "package app\n\nfun read(): String = peer()\n");
    try tree.write("b/src/app/Peer.kt", peer_source);
    try tree.write("b/src/app/Reader.kt", "package app\n\nfun read(): String = peer()\n");
    _ = try tree.rescan();

    // Positive control: a surface change in `a` reanalyzes `a`'s caller.
    var before = tree.invocations();
    try tree.write("a/src/app/Peer.kt", "package app\n\nfun peer(x: Int = 0): String = \"peer\"\n");
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);

    // The same change in `b` reanalyzes `b`'s provider and caller only.
    before = tree.invocations();
    try tree.write("b/src/app/Peer.kt", "package app\n\nfun peer(x: Int = 0): String = \"peer\"\n");
    _ = try tree.rescan();
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);
    var snapshot = try tree.index.publish();
    defer snapshot.deinit();
    const a_read = snapshot.findDefinition("a/src/app/Reader.kt", "read").?;
    var calls = snapshot.relationships(.{ .kind = .calls, .source = a_read.id });
    const claim = calls.next().?;
    try testing.expect(claim.resolution.category() == .unresolved);
    try testing.expect(std.mem.indexOf(u8, claim.resolution.unresolved.explanation, "declares value parameters") != null);
}

test "a Kotlin import alias resolves a top-level call to the selected function in the reader's file or another, as a fresh index does" {
    // `kotlinc-jvm 2.4.21` selects `app.helper` for `h()` in every state
    // below, with or without a function named like the alias (Plan 026
    // Stage 3 probe: `invokestatic helper`).
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const reader = "a/src/app/Same.kt";
    const header = "package app\n\nimport app.helper as h\n\n";
    const body = "fun viaAlias() = h()\n";

    const States = struct { files: []const [2][]const u8, target: []const u8 };
    const states = [_]States{
        // A function named like the alias competes with nothing: the import wins.
        .{ .files = &.{.{ reader, header ++ "fun helper() = \"helper\"\nfun h() = \"h\"\n\n" ++ body }}, .target = "a/src/app/Same.kt:function:helper" },
        .{ .files = &.{.{ reader, header ++ "fun helper() = \"helper\"\n\n" ++ body }}, .target = "a/src/app/Same.kt:function:helper" },
        // `helper` leaves the reader's file, and comes back.
        .{ .files = &.{ .{ reader, header ++ body }, .{ "a/src/app/Helper.kt", "package app\n\nfun helper() = \"helper\"\n" } }, .target = "a/src/app/Helper.kt:function:helper" },
        .{ .files = &.{.{ reader, header ++ "fun helper() = \"helper\"\nfun h() = \"h\"\n\n" ++ body }}, .target = "a/src/app/Same.kt:function:helper" },
    };
    for (states, 0..) |state, number| {
        errdefer std.debug.print("alias state: {d}\n", .{number});
        if (number == 3) try tree.remove("a/src/app/Helper.kt");
        for (state.files) |file| try tree.write(file[0], file[1]);
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        var facts: usize = 0;
        for (lines.items) |line| {
            if (std.mem.indexOf(u8, line, ".viaAlias -> ") == null) continue;
            try testing.expect(std.mem.indexOf(u8, line, "'h'") != null);
            const arrow = std.mem.indexOf(u8, line, " -> ").? + 4;
            try testing.expect(std.mem.startsWith(u8, line[arrow..], state.target));
            try testing.expect(std.mem.indexOf(u8, line, "[fact:") != null);
            facts += 1;
        }
        try testing.expectEqual(@as(usize, 1), facts);
    }
}

test "a Kotlin renaming import hides its original name from the package level, as a fresh index does" {
    // `kotlinc-jvm 2.4.21` (Plan 026 Stage 3 review P1): with
    // `import app.pick as renamed` and `import stars.*`, `pick()` emits
    // `invokestatic stars/StarsKt.pick` and `renamed()` the selected
    // `app.pick`, from another file or the reader's own; `Token` reads as
    // `stars.Token` and `Alias` as `app.Token`. Without the renaming import
    // the package level wins over the wildcard import.
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const reader = "a/src/app/Reader.kt";
    try tree.write("a/src/stars/Stars.kt", "package stars\n\nfun pick(): String = \"stars\"\n\nclass Token\n");
    const provider = "package app\n\nfun pick(): String = \"app\"\n\nclass Token\n";
    const renaming = "package app\n\nimport app.pick as renamed\nimport app.Token as Alias\nimport stars.*\n\n";
    const plain = "package app\n\nimport stars.*\n\n";
    const uses = "fun viaOriginal() = pick()\nfun read(t: Token): Token = t\n";
    const alias_uses = "fun viaAlias() = renamed()\nfun readAlias(t: Alias): Alias = t\n";
    const own = "fun pick(): String = \"own\"\nclass Token\n";

    const State = struct {
        provider: bool,
        reader: []const u8,
        /// Where `pick()` and `Token` land, or `null` for unresolved.
        original: ?[]const u8,
        /// Where `renamed()` and `Alias` land, when the reader writes them.
        alias: ?[]const u8,
    };
    const states = [_]State{
        .{ .provider = true, .reader = plain ++ uses, .original = "a/src/app/App.kt", .alias = null },
        .{ .provider = true, .reader = renaming ++ uses ++ alias_uses, .original = null, .alias = "a/src/app/App.kt" },
        // The renamed declaration moves into the reader: still hidden.
        .{ .provider = false, .reader = renaming ++ own ++ uses ++ alias_uses, .original = null, .alias = reader },
        .{ .provider = false, .reader = plain ++ own ++ uses, .original = reader, .alias = null },
        .{ .provider = true, .reader = renaming ++ uses ++ alias_uses, .original = null, .alias = "a/src/app/App.kt" },
    };
    for (states, 0..) |state, number| {
        errdefer std.debug.print("renaming state: {d}\n", .{number});
        if (state.provider) {
            try tree.write("a/src/app/App.kt", provider);
        } else if (number == 2) {
            try tree.remove("a/src/app/App.kt");
        }
        try tree.write(reader, state.reader);
        var references = try expectKotlinParity(&tree);
        defer freeLines(gpa, &references);
        var calls = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &calls);

        const Expect = struct { lines: []const []u8, from: []const u8, written: []const u8, count: usize, role: []const u8, name: []const u8 };
        var expectations: std.ArrayList(Expect) = .empty;
        defer expectations.deinit(gpa);
        try expectations.append(gpa, .{ .lines = calls.items, .from = ".viaOriginal -> ", .written = "'pick'", .count = 1, .role = "function", .name = "pick" });
        try expectations.append(gpa, .{ .lines = references.items, .from = ".read -> ", .written = "'Token'", .count = 2, .role = "class", .name = "Token" });
        for (expectations.items) |want| {
            var seen: usize = 0;
            for (want.lines) |line| {
                if (std.mem.indexOf(u8, line, want.from) == null) continue;
                if (std.mem.indexOf(u8, line, want.written) == null) continue;
                seen += 1;
                errdefer std.debug.print("line: {s}\n", .{line});
                if (state.original) |path| {
                    const target = try std.fmt.allocPrint(gpa, " -> {s}:{s}:{s} [fact:", .{ path, want.role, want.name });
                    defer gpa.free(target);
                    try testing.expect(std.mem.indexOf(u8, line, target) != null);
                } else {
                    try testing.expect(std.mem.indexOf(u8, line, "[unresolved: a renaming Kotlin import hides") != null);
                }
            }
            try testing.expectEqual(want.count, seen);
        }
        if (state.alias) |path| {
            const call = try std.fmt.allocPrint(gpa, ".viaAlias -> {s}:function:pick [fact:", .{path});
            defer gpa.free(call);
            try testing.expect(hasLine(calls.items, &.{call}));
            const reference = try std.fmt.allocPrint(gpa, ".readAlias -> {s}:class:Token [fact:", .{path});
            defer gpa.free(reference);
            var aliased: usize = 0;
            for (references.items) |line| {
                if (std.mem.indexOf(u8, line, reference) != null) aliased += 1;
            }
            try testing.expectEqual(@as(usize, 2), aliased);
        }
    }
}

test "a Kotlin provider body edit reanalyzes no reader that rule 2 leaves unresolved on its own" {
    // Plan 026 Stage 3 review P2: a call in a lambda, an object literal or
    // under a local binding never consults the context, so it reads no
    // provider. Only the direct caller is reanalyzed with the provider.
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const excluded = [_][2][]const u8{
        .{ "a/src/app/Lambda.kt", "package app\n\nfun viaLambda(): String = run { pick() }\n" },
        .{ "a/src/app/Object.kt", "package app\n\nfun viaObject(): Any = object {\n    fun m() = pick()\n}\n" },
        .{ "a/src/app/Shadow.kt", "package app\n\nfun viaShadow(): String {\n    val pick = { \"local\" }\n    return pick()\n}\n" },
    };
    const direct = "a/src/app/Direct.kt";
    const provider = "a/src/app/Pick.kt";
    try tree.write(provider, "package app\n\nfun pick(): String = \"one\"\n");
    try tree.write(direct, "package app\n\nfun direct(): String = pick()\n");
    for (excluded) |file| try tree.write(file[0], file[1]);
    var lines = try expectKotlinCallParity(&tree);
    freeLines(gpa, &lines);

    try testing.expect(dependsOn(&tree.index, direct, provider));
    for (excluded) |file| {
        errdefer std.debug.print("reader: {s}\n", .{file[0]});
        try testing.expect(!dependsOn(&tree.index, file[0], provider));
    }

    const before = tree.invocations();
    try tree.write(provider, "package app\n\nfun pick(): String = \"two\"\n");
    lines = try expectKotlinCallParity(&tree);
    defer freeLines(gpa, &lines);
    // `expectKotlinCallParity` rescans `tree` once: the provider and its
    // direct caller.
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);
    try testing.expect(hasLine(lines.items, &.{ "Direct.kt:.direct -> a/src/app/Pick.kt:function:pick [fact:", "'pick'" }));
    try testing.expect(hasLine(lines.items, &.{ "Lambda.kt:.viaLambda -> ?pick [unresolved: Kotlin call is inside a lambda", "'pick'" }));
    try testing.expect(hasLine(lines.items, &.{ "Shadow.kt:.viaShadow -> ?pick [unresolved: a local Kotlin binding competes", "'pick'" }));
}

test "a Kotlin provider body edit reanalyzes no unit whose only callers and signatures a collision withholds" {
    // Plan 026 Stage 3 independent review P2: overloads whose normalized
    // signatures collide are withheld, so their calls and signature types
    // read no provider. A covered caller in the same file still does.
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const provider = "a/src/app/Pick.kt";
    const routed = "a/src/app/Routed.kt";
    const typed = "a/src/app/Typed.kt";
    const mixed = "a/src/app/Mixed.kt";
    try tree.write(provider, "package app\n\nfun pick(): String = \"one\"\n\nclass Token\n");
    try tree.write(routed,
        \\package app
        \\
        \\open class Left
        \\open class Right
        \\
        \\fun <T : Left> routed(value: T): String = pick()
        \\fun <T : Right> routed(value: T): String = pick()
        \\
    );
    try tree.write(typed,
        \\package app
        \\
        \\open class Up
        \\open class Down
        \\
        \\fun <T : Up> typed(value: T, token: Token) = 1
        \\fun <T : Down> typed(value: T, token: Token) = 2
        \\
        \\class Holder {
        \\    fun <T : Up> member(value: T, token: Token) = 3
        \\    fun <T : Down> member(value: T, token: Token) = 4
        \\}
        \\
    );
    try tree.write(mixed,
        \\package app
        \\
        \\open class North
        \\open class South
        \\
        \\fun <T : North> mixed(value: T): String = pick()
        \\fun <T : South> mixed(value: T): String = pick()
        \\fun direct(): String = pick()
        \\
    );
    var lines = try expectKotlinCallParity(&tree);
    freeLines(gpa, &lines);

    try testing.expect(dependsOn(&tree.index, mixed, provider));
    for ([_][]const u8{ routed, typed }) |reader| {
        errdefer std.debug.print("reader: {s}\n", .{reader});
        try testing.expect(!dependsOn(&tree.index, reader, provider));
    }

    const before = tree.invocations();
    try tree.write(provider, "package app\n\nfun pick(): String = \"two\"\n\nclass Token\n");
    lines = try expectKotlinCallParity(&tree);
    defer freeLines(gpa, &lines);
    // `expectKotlinCallParity` rescans `tree` once: the provider and the
    // covered direct caller.
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);
    try testing.expect(hasLine(lines.items, &.{ "Mixed.kt:.direct -> a/src/app/Pick.kt:function:pick [fact:", "'pick'" }));
}

test "Kotlin calls on typed parameters match a fresh index across member, class, closure and root edits" {
    // ADR 023 rule 3. `kotlinc-jvm 2.4.21` selects `invokevirtual
    // lib/Token.value` for `t.value()` on a final class parameter (Plan 026
    // Stage 0, `rule3AliasFinalParam`); each edit below changes one guard.
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();

    const provider = "a/src/lib/Token.kt";
    const token_source = "package lib\n\nclass Token {\n    fun value(): String = \"v\"\n}\n";
    const reader_source =
        \\package app
        \\
        \\import lib.Token
        \\
        \\fun viaParam(t: Token): String = t.value()
        \\
        \\fun viaLocal(l: Local): String = l.ping()
        \\
        \\class Local {
        \\    fun ping(): String = "p"
        \\}
        \\
    ;
    try tree.write(provider, token_source);
    try tree.write("a/src/app/Reader.kt", reader_source);
    // A second compilation reusing every name.
    try tree.write("b/src/lib/Token.kt", token_source);
    try tree.write("b/src/app/Reader.kt", "package app\n\nimport lib.Token\n\nfun viaParam(t: Token): String = t.value()\n");

    const param_fact = [_][]const u8{ "a/src/app/Reader.kt:.viaParam -> a/src/lib/Token.kt:method:value [fact", "ADR 023 rule 3", "'value'" };
    const local_fact = [_][]const u8{ "a/src/app/Reader.kt:.viaLocal -> a/src/app/Reader.kt:method:ping [fact", "'ping'" };
    const b_fact = [_][]const u8{"b/src/app/Reader.kt:.viaParam -> b/src/lib/Token.kt:method:value [fact"};
    const all_facts = [_][]const []const u8{ &param_fact, &local_fact, &b_fact };
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        for (all_facts) |fact| try testing.expect(hasLine(lines.items, fact));
    }

    // A body edit keeps the member's identity and the reader's target.
    var before = try tree.index.publish();
    const value_id = definitionIn(&before, provider, "Token", "value").?.id;
    before.deinit();
    try tree.write(provider, "package lib\n\nclass Token {\n    fun value(): String = \"edited\"\n}\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &param_fact));
        var after = try tree.index.publish();
        defer after.deinit();
        try testing.expectEqual(value_id, definitionIn(&after, provider, "Token", "value").?.id);
    }

    // Same-file edits of the provider class's members and shape, each
    // undone. The class keeps its identity throughout.
    const edits = [_][2][]const u8{
        .{ "package lib\n\nclass Token {\n    fun value(): String = \"v\"\n    val value: () -> String = { \"p\" }\n}\n", "more than one member of the Kotlin receiver class" },
        .{ "package lib\n\nclass Token {\n    fun value(): String = \"v\"\n    fun value(x: Int): String = \"v$x\"\n}\n", "more than one member of the Kotlin receiver class" },
        .{ "package lib\n\nclass Token {\n    private fun value(): String = \"v\"\n}\n", "member is not public or internal" },
        .{ "package lib\n\nclass Token {\n    @Deprecated(\"hidden\", level = DeprecationLevel.HIDDEN)\n    fun value(): String = \"v\"\n}\n", "member is annotated" },
        .{ "package lib\n\nclass Token {\n    fun value(x: Int = 1): String = \"v$x\"\n}\n", "member declares value parameters" },
        .{ "package lib\n\nclass Token {\n    fun valued(): String = \"v\"\n}\n", "declares no member of this name" },
        .{ "package lib\n\nopen class Token {\n    fun value(): String = \"v\"\n}\n", "not an ordinary final class" },
        .{ "package lib\n\nclass Token {\n    companion object\n    fun value(): String = \"v\"\n}\n", "declares a companion object" },
        .{ "package lib\n\ninterface Marker\n\nclass Token : Marker {\n    fun value(): String = \"v\"\n}\n", "declares supertypes" },
        .{ "package lib\n\ninterface Token {\n    fun value(): String\n}\n", "receiver type is not a class" },
    };
    for (edits, 0..) |edit, number| {
        errdefer std.debug.print("edit: {d}\n", .{number});
        try tree.write(provider, edit[0]);
        {
            var lines = try expectKotlinCallParity(&tree);
            defer freeLines(gpa, &lines);
            try testing.expect(hasLine(lines.items, &.{ ".viaParam -> ?value [unresolved", edit[1] }));
            try testing.expect(hasLine(lines.items, &b_fact));
        }
        try tree.write(provider, token_source);
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &param_fact));
    }

    // The reader's own class: a member that loses eligibility, then returns.
    const private_ping = try std.mem.replaceOwned(u8, gpa, reader_source, "fun ping()", "private fun ping()");
    defer gpa.free(private_ping);
    try tree.write("a/src/app/Reader.kt", private_ping);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaLocal -> ?ping [unresolved", "member is not public or internal" }));
        try testing.expect(hasLine(lines.items, &param_fact));
    }
    try tree.write("a/src/app/Reader.kt", reader_source);

    // The reader refines its parameter first.
    const refined = try std.mem.replaceOwned(u8, gpa, reader_source, "fun viaParam(t: Token): String = t.value()", "fun viaParam(t: Token): String {\n    t as Any\n    return t.value()\n}");
    defer gpa.free(refined);
    try tree.write("a/src/app/Reader.kt", refined);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaParam -> ?value [unresolved", "may be refined or read before this call" }));
    }
    try tree.write("a/src/app/Reader.kt", reader_source);

    // A provider that does not parse opens root `a` alone; repairing it
    // closes it again.
    try tree.write(provider, "package lib\n\nclass Token {\n");
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &.{ ".viaParam -> ?value [unresolved", "pending or stale" }));
        try testing.expect(hasLine(lines.items, &b_fact));
    }
    try tree.write(provider, token_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        for (all_facts) |fact| try testing.expect(hasLine(lines.items, fact));
    }

    // Removal and re-addition, then a move into the other root, where a
    // second `lib.Token` competes, and back.
    try tree.remove(provider);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(!hasLine(lines.items, &param_fact));
        try testing.expect(hasLine(lines.items, &.{".viaParam -> ?value [unresolved"}));
    }
    try tree.write(provider, token_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(hasLine(lines.items, &param_fact));
    }
    try tree.remove(provider);
    try tree.write("b/src/lib/Moved.kt", token_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        try testing.expect(!hasLine(lines.items, &param_fact));
        try testing.expect(hasLine(lines.items, &.{ "b/src/app/Reader.kt:.viaParam -> ?value [unresolved", "more than one top-level Kotlin declaration" }));
    }
    try tree.remove("b/src/lib/Moved.kt");
    try tree.write(provider, token_source);
    {
        var lines = try expectKotlinCallParity(&tree);
        defer freeLines(gpa, &lines);
        for (all_facts) |fact| try testing.expect(hasLine(lines.items, fact));
    }
}

test "a Kotlin member edit in one closed root reanalyzes no typed-parameter caller of the other" {
    const gpa = testing.allocator;
    var tree = try Tree.initWithOptions(gpa, .{ .kotlin_closed_roots = kotlin_parity_roots });
    defer tree.deinit();
    const token_source = "package lib\n\nclass Token {\n    fun value(): String = \"v\"\n}\n";
    const reader_source = "package app\n\nimport lib.Token\n\nfun viaParam(t: Token): String = t.value()\n";
    for ([_][]const u8{ "a", "b" }) |root| {
        const token = try std.fmt.allocPrint(gpa, "{s}/src/lib/Token.kt", .{root});
        defer gpa.free(token);
        const reader = try std.fmt.allocPrint(gpa, "{s}/src/app/Reader.kt", .{root});
        defer gpa.free(reader);
        try tree.write(token, token_source);
        try tree.write(reader, reader_source);
    }
    var lines = try expectKotlinCallParity(&tree);
    freeLines(gpa, &lines);
    try testing.expect(dependsOn(&tree.index, "a/src/app/Reader.kt", "a/src/lib/Token.kt"));
    try testing.expect(!dependsOn(&tree.index, "a/src/app/Reader.kt", "b/src/lib/Token.kt"));

    // A member-only edit of `b`'s class: its unit and its own reader.
    const before = tree.invocations();
    try tree.write("b/src/lib/Token.kt", "package lib\n\nclass Token {\n    fun value(): String = \"v\"\n    fun other(): String = \"o\"\n}\n");
    lines = try expectKotlinCallParity(&tree);
    defer freeLines(gpa, &lines);
    try testing.expectEqual(@as(usize, 2), tree.invocations() - before);
    try testing.expect(hasLine(lines.items, &.{"a/src/app/Reader.kt:.viaParam -> a/src/lib/Token.kt:method:value [fact"}));
    try testing.expect(hasLine(lines.items, &.{"b/src/app/Reader.kt:.viaParam -> b/src/lib/Token.kt:method:value [fact"}));
}
