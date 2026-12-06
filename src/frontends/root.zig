//! Language frontends and the parser lifecycle around them.
//!
//! A frontend is chosen by the language a source unit is presented as. Which
//! frontend ran, and whether it could run at all, is always visible to the
//! consumer: a parser that cannot produce a tree yields an unavailable-analysis
//! diagnostic, never an empty batch that reads as confirmed absence.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

pub const java = @import("java.zig");
pub const java_packages = @import("java_packages.zig");
pub const java_members = @import("java_members.zig");
pub const java_hierarchy = @import("java_hierarchy.zig");
pub const clojure = @import("clojure.zig");
pub const zig = @import("zig.zig");
pub const python = @import("python.zig");
pub const python_modules = @import("python_modules.zig");
pub const python_hierarchy = @import("python_hierarchy.zig");
pub const python_identifiers = @import("python_identifiers.zig");
pub const elixir = @import("elixir.zig");
pub const elixir_modules = @import("elixir_modules.zig");
pub const kotlin = @import("kotlin.zig");
pub const kotlin_scope = @import("kotlin_scope.zig");
pub const kotlin_types = @import("kotlin_types.zig");
pub const swift = @import("swift.zig");

const model = core.model;
const contract = core.contract;

pub fn capabilitiesFor(language: model.Language) contract.Capabilities {
    return switch (language) {
        .java => java.capabilities,
        .clojure => clojure.capabilities,
        .zig => zig.capabilities,
        .python => python.capabilities,
        .elixir => elixir.capabilities,
        .kotlin => kotlin.capabilities,
        .swift => swift.capabilities,
    };
}

fn grammarFor(language: model.Language) ts.Grammar {
    return switch (language) {
        .java => java.grammar,
        .clojure => clojure.grammar,
        .zig => zig.grammar,
        .python => python.grammar,
        .elixir => elixir.grammar,
        .kotlin => kotlin.grammar,
        .swift => swift.grammar,
    };
}

pub const Analyzer = struct {
    gpa: Allocator,
    parsers: [std.enums.values(model.Language).len]?ts.Parser,
    /// A local guard against pathological input. Exceeding it is reported as
    /// failed analysis of that unit and leaves the rest of the graph alone.
    budget: ?ts.Budget,
    /// How many times a frontend has been asked to read a source unit.
    ///
    /// This is what makes "only the affected region was reanalyzed" a measured
    /// claim rather than an assumed one: a rescan of a repository with one
    /// changed file must move this by exactly one, whatever the repository's
    /// size.
    invocations: usize,
    /// Which units have declared classes in which Java package, so a Java
    /// unit's context is built from its own package rather than from the whole
    /// repository. Meaningful for the one graph this analyzer indexes into.
    java_packages: java_packages.Packages,
    /// Which units have read which `Class.method` pair, so a provider edit
    /// reaches the callers it can change without reanalyzing a package.
    /// Populated by the Java frontend's readers; a superset, never an answer.
    java_members: java_members.Members,
    /// Superset hints of Elixir module declarers and `(module, callable)`
    /// readers, re-read from the graph on every cross-unit lookup.
    elixir_modules: elixir_modules.Modules,
    /// Superset hints of Python module providers and readers, re-read from the
    /// graph on every cross-unit lookup.
    python_modules: python_modules.Modules,
    /// Explicit Kotlin/JVM compilation roots, declaration & blocker
    /// inventories, closure state, and reader invalidation hints (ADR 023).
    kotlin_scope: kotlin_scope.Scope,

    pub const default_budget: ts.Budget = .{ .max_bytes = 8 << 20 };

    pub fn init(gpa: Allocator, budget: ?ts.Budget) Analyzer {
        return .{
            .gpa = gpa,
            .parsers = @splat(null),
            .budget = budget,
            .invocations = 0,
            .java_packages = java_packages.Packages.init(gpa),
            .java_members = java_members.Members.init(gpa),
            .elixir_modules = elixir_modules.Modules.init(gpa),
            .python_modules = python_modules.Modules.init(gpa),
            .kotlin_scope = kotlin_scope.Scope.init(gpa),
        };
    }

    pub fn initWithKotlinRoots(
        gpa: Allocator,
        budget: ?ts.Budget,
        kotlin_closed_roots: []const []const u8,
        excluded_directories: []const []const u8,
    ) kotlin_scope.ConfigError!Analyzer {
        var scope = try kotlin_scope.Scope.initWithRoots(gpa, kotlin_closed_roots, excluded_directories);
        errdefer scope.deinit();
        return .{
            .gpa = gpa,
            .parsers = @splat(null),
            .budget = budget,
            .invocations = 0,
            .java_packages = java_packages.Packages.init(gpa),
            .java_members = java_members.Members.init(gpa),
            .elixir_modules = elixir_modules.Modules.init(gpa),
            .python_modules = python_modules.Modules.init(gpa),
            .kotlin_scope = scope,
        };
    }

    pub fn deinit(self: *Analyzer) void {
        for (&self.parsers) |*slot| {
            if (slot.*) |*parser| parser.deinit();
            slot.* = null;
        }
        self.java_packages.deinit();
        self.java_members.deinit();
        self.elixir_modules.deinit();
        self.python_modules.deinit();
        self.kotlin_scope.deinit();
        self.* = undefined;
    }

    fn parserFor(self: *Analyzer, language: model.Language) ts.Error!*ts.Parser {
        const slot = &self.parsers[@backingInt(language)];
        if (slot.* == null) slot.* = try ts.Parser.init(grammarFor(language));
        return &slot.*.?;
    }

    /// Whether a parser for `language` can be created in this build, without
    /// analyzing anything. A consumer reporting parser availability asks here
    /// rather than reaching past the frontends to the parser adapter.
    pub fn probeParser(self: *Analyzer, language: model.Language) ts.Error!void {
        _ = try self.parserFor(language);
    }

    /// Runs the frontend for one source unit into `builder`.
    ///
    /// A changed unit is reparsed in full. Incrementality here is graph-level:
    /// only the changed unit is reanalyzed, and its entities keep their
    /// identities. Parser-level reuse would need the edit ranges this pipeline
    /// does not receive; see `tree_sitter.Parser.parse`.
    ///
    /// `graph` is where repository context is read from. Without one, the unit
    /// is analyzed on its own and every name that leaves it stays unresolved.
    pub fn analyze(
        self: *Analyzer,
        graph: ?*core.Graph,
        input: contract.FrontendInput,
        builder: *contract.BatchBuilder,
    ) !void {
        const language = input.unit.language;
        self.invocations += 1;

        const parser = self.parserFor(language) catch {
            if (graph != null and language == .kotlin and self.kotlin_scope.scopeOfUnit(input.unit.id) != null) {
                try self.kotlin_scope.noteUnavailable(input.unit.id);
            }
            try builder.addDiagnostic(.analysis_unavailable, try builder.print(
                "no {s} parser is available in this build, so the unit was not analyzed",
                .{language.tag()},
            ));
            return;
        };

        var tree = parser.parse(input.unit.bytes, self.budget) catch {
            if (graph != null and language == .kotlin and self.kotlin_scope.scopeOfUnit(input.unit.id) != null) {
                try self.kotlin_scope.noteUnavailable(input.unit.id);
            }
            try builder.addDiagnostic(.analysis_unavailable, try builder.print(
                "the {s} parser produced no tree for this source unit, so it was not analyzed",
                .{language.tag()},
            ));
            return;
        };
        defer tree.deinit();

        switch (language) {
            .java => {
                var scratch = std.heap.ArenaAllocator.init(self.gpa);
                defer scratch.deinit();
                const context = if (graph) |repository|
                    try self.javaContext(repository, input.unit.id, tree.root(), input.unit.bytes, scratch.allocator())
                else
                    java.Context.empty;
                try java.analyze(builder, input, tree, context);
            },
            .clojure => try clojure.analyze(builder, input, tree),
            .zig => {
                var scratch = std.heap.ArenaAllocator.init(self.gpa);
                defer scratch.deinit();
                const context = if (graph) |repository|
                    try zigContext(repository, input.unit, tree.root(), scratch.allocator())
                else
                    zig.Context.empty;
                try zig.analyze(builder, input, tree, context);
            },
            .python => {
                var scratch = std.heap.ArenaAllocator.init(self.gpa);
                defer scratch.deinit();
                if (graph != null) {
                    const surf = try python.extractModuleSurface(self.gpa, tree.root(), input.unit.bytes, input.unit.path);
                    try self.python_modules.noteSurface(graph.?, input.unit.id, surf);
                }
                const context = if (graph) |repository|
                    try self.pythonContext(repository, input.unit, tree.root(), scratch.allocator())
                else
                    python.Context{};
                try python.analyze(builder, input, tree, context);
            },
            .elixir => {
                var scratch = std.heap.ArenaAllocator.init(self.gpa);
                defer scratch.deinit();
                const context = if (graph) |repository|
                    try self.elixirContext(repository, input.unit, tree.root(), scratch.allocator())
                else
                    elixir.Context.empty;
                try elixir.analyze(builder, input, tree, context);
            },
            .kotlin => {
                var scratch = std.heap.ArenaAllocator.init(self.gpa);
                defer scratch.deinit();
                var context = kotlin.Context.empty;
                if (graph) |repository| {
                    if (self.kotlin_scope.scopeOfUnit(input.unit.id)) |scope_id| {
                        const inv = try kotlin.extractUnitInventory(self.gpa, tree.root(), input.unit.bytes);
                        try self.kotlin_scope.noteInventory(input.unit.id, inv);
                        context = try kotlin_types.Resolver.context(
                            &self.kotlin_scope,
                            repository,
                            scope_id,
                            input.unit.id,
                            tree.root(),
                            input.unit.bytes,
                            scratch.allocator(),
                        );
                    }
                }
                try kotlin.analyze(builder, input, tree, context);
            },
            .swift => try swift.analyze(builder, input, tree),
        }
    }

    /// The indexed Zig units the unit's top-level imports name, read from the
    /// graph by exact root-relative path. A path no live Zig unit has is left
    /// out, and the frontend reports it.
    fn zigContext(
        graph: *core.Graph,
        unit: contract.SourceUnit,
        root: ts.Node,
        allocator: Allocator,
    ) !zig.Context {
        // A unit that does not parse yields no assertions, so it needs no
        // providers either.
        if (root.hasError()) return .{ .repository = true, .providers = &.{} };
        var providers: std.ArrayList(zig.Provider) = .empty;
        for (try zig.localImportPaths(allocator, root, unit.bytes, unit.path)) |path| {
            const id = graph.unitByPath(path) orelse continue;
            const record = graph.unit(id) orelse continue;
            if (!record.isLive() or record.language != .zig) continue;
            const current = record.analysis() == .current;
            try providers.append(allocator, .{
                .path = path,
                .unit = id,
                .current = current,
                .exports = if (current) try zigExports(graph, id, allocator) else &.{},
            });
        }
        return .{ .repository = true, .providers = providers.items };
    }

    /// The functions a Zig unit currently exports: live top-level function
    /// definitions it labels exported, whose existence the Zig frontend
    /// recorded as a current fact.
    fn zigExports(
        graph: *core.Graph,
        unit: model.SourceUnitId,
        allocator: Allocator,
    ) ![]const zig.Export {
        var definitions: std.ArrayList(model.EntityId) = .empty;
        try graph.definitionsInUnit(unit, &definitions, allocator);

        var exports: std.ArrayList(zig.Export) = .empty;
        for (definitions.items) |id| {
            const entity = graph.entity(id).?;
            if (entity.identity.language != .zig) continue;
            if (!std.mem.eql(u8, entity.identity.role, "function")) continue;
            if (entity.identity.container_path.len != 0) continue;
            const name = entity.identity.name orelse continue;
            if (!std.mem.eql(u8, entity.extension.namespace, "zig")) continue;
            const label = entity.extension.get(zig.export_label.key) orelse continue;
            if (!std.mem.eql(u8, label, zig.export_label.value)) continue;
            const fact = graph.currentDefinitionFact(id) orelse continue;
            if (!std.mem.eql(u8, fact.producer.name, zig.capabilities.producer.name)) continue;
            try exports.append(allocator, .{ .name = name, .entity = id });
        }
        return exports.items;
    }

    fn javaContext(
        self: *Analyzer,
        graph: *core.Graph,
        unit: model.SourceUnitId,
        root: ts.Node,
        bytes: []const u8,
        allocator: Allocator,
    ) !java.Context {
        // A unit that does not parse yields no assertions, so it needs no
        // context either.
        if (root.hasError()) return java.Context.empty;
        const package = (try java.declaredPackage(allocator, root, bytes)) orelse
            return java.Context.empty;
        const record = graph.unit(unit) orelse return java.Context.empty;
        const source_root = java.sourceRoot(record.path, package);
        const imports = try java.singleTypeImports(allocator, root, bytes);
        // Remember where this unit reads from even when nothing resolves, so a
        // class appearing in an imported package later reaches the importer.
        try self.java_packages.noteImports(unit, imports);
        var context = try self.java_packages.context(
            graph,
            package,
            unit,
            source_root,
            imports,
            allocator,
        );

        // What the unit writes after a `.` is both what it must be able to
        // answer and what it must be reached for later. The pairs are recorded
        // as read before anything is resolved, because the reader that most
        // needs reaching is the one whose call resolves to nothing today.
        // What the unit writes after a `.`, from both sides: the name itself
        // where it may be a type, and the declared type of the binding where it
        // is a value. Both are recorded as read before anything is resolved,
        // because the reader that most needs reaching is the one whose call
        // resolves to nothing today.
        const named = try java.staticCallReceivers(allocator, root, bytes);
        const valued = try java.valueReceiverPairs(allocator, root, bytes);
        const receivers = try std.mem.concat(allocator, java.Receiver, &.{ named, valued });
        for (receivers) |receiver| {
            try self.java_members.noteReader(unit, receiver.class, receiver.method);
        }
        context.members = try java_members.membersFor(graph, context, receivers, allocator);

        // The same shape, for the types this unit names as supertypes: the
        // names are recorded as read before anything is resolved, so a unit
        // whose chain is open today is reached when the type that closes it
        // appears ([ADR 011](../../docs/adr/011_java_hierarchy_from_indexed_source.md), D7).
        // A receiver's declared type needs its own chain answered too, so the
        // names asked about are the supertypes this unit writes and the types
        // its value receivers are declared with.
        var asked: std.ArrayList([]const u8) = .empty;
        try asked.appendSlice(allocator, try java.supertypeNames(allocator, root, bytes));
        for (valued) |pair| {
            if (std.mem.indexOfScalar(u8, pair.class, 0) != null) continue;
            var seen = false;
            for (asked.items) |name| {
                if (std.mem.eql(u8, name, pair.class)) seen = true;
            }
            if (!seen) try asked.append(allocator, pair.class);
        }
        for (asked.items) |name| try self.java_members.noteTypeReader(unit, name);
        context.hierarchies = try java_hierarchy.hierarchiesFor(graph, context, asked.items, allocator);
        // A reader depends on every type its walk can reach, not only on the
        // one it named, so the whole closure is hinted too.
        for (context.hierarchies) |reached| {
            for (reached.types) |type_name| try self.java_members.noteTypeReader(unit, type_name);
        }
        return context;
    }

    fn pythonContext(
        self: *Analyzer,
        graph: *core.Graph,
        unit: contract.SourceUnit,
        root: ts.Node,
        allocator: Allocator,
    ) !python.Context {
        if (root.hasError()) return .{};
        const mods = try python.referencedModules(allocator, root, unit.bytes, unit.path);
        var ctx = try self.python_modules.contextFor(graph, mods, allocator);
        if (self.python_modules.surfaces.getPtr(unit.id)) |surface| ctx.contested = surface.contested;
        for (mods) |mod_name| {
            try self.python_modules.noteReader(unit.id, mod_name);
        }
        for (ctx.traversed_modules) |mod_name| {
            try self.python_modules.noteReader(unit.id, mod_name);
        }
        return ctx;
    }

    fn elixirContext(
        self: *Analyzer,
        graph: *core.Graph,
        unit: contract.SourceUnit,
        root: ts.Node,
        allocator: Allocator,
    ) !elixir.Context {
        if (root.hasError()) return elixir.Context.empty;
        const pairs = try elixir.referencedPairs(allocator, root, unit.bytes);
        for (pairs) |pair| {
            try self.elixir_modules.noteReader(unit.id, pair.module, pair.callable);
        }
        return self.elixir_modules.contextFor(graph, unit.id, unit.path, pairs, allocator);
    }

    /// Reanalyzes one source unit and applies the result to the graph.
    pub fn indexUnit(
        self: *Analyzer,
        graph: *core.Graph,
        unit: model.SourceUnitId,
    ) !core.reconcile.Outcome {
        const input = graph.frontendInput(unit) orelse return error.UnknownSourceUnit;
        var builder = contract.BatchBuilder.init(
            self.gpa,
            unit,
            capabilitiesFor(input.unit.language),
        );
        defer builder.deinit();
        try self.analyze(graph, input, &builder);
        const outcome = try core.reconcile.integrate(graph, builder.batch());
        switch (input.unit.language) {
            .java => try self.java_packages.note(graph, unit),
            .elixir => try self.elixir_modules.note(graph, unit),
            .python => try self.python_modules.note(graph, unit),
            else => {},
        }
        return outcome;
    }
};

const testing = std.testing;

test "the java frontend keeps parse node types out of the shared core" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit(
        "Greeter.java",
        .java,
        "class Greeter { String greet() { return greeting(); } String greeting() { return \"hi\"; } }",
    );
    _ = try analyzer.indexUnit(&graph, unit);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const greet = snapshot.findDefinition("Greeter.java", "greet").?;
    try testing.expectEqualStrings("method", greet.identity.role);
    try testing.expectEqualStrings("java", greet.extension.namespace);
    // The parse node type is retained as a language extension label, not as a
    // shared-core kind.
    try testing.expectEqualStrings("method_declaration", greet.extension.get("java.construct").?);
    try testing.expectEqual(model.EntityKind.definition, greet.kind);
}

fn addJava(
    analyzer: *Analyzer,
    graph: *core.Graph,
    path: []const u8,
    source: []const u8,
) !model.SourceUnitId {
    const unit = try graph.addSourceUnit(path, .java, source);
    _ = try analyzer.indexUnit(graph, unit);
    return unit;
}

/// The context `unit` would be analyzed with, as `declaredPackage` reads it.
fn contextFor(
    analyzer: *Analyzer,
    graph: *core.Graph,
    unit: model.SourceUnitId,
    allocator: Allocator,
) !java.Context {
    const input = graph.frontendInput(unit).?;
    var parser = try ts.Parser.init(.java);
    defer parser.deinit();
    var tree = try parser.parse(input.unit.bytes, null);
    defer tree.deinit();
    return analyzer.javaContext(graph, unit, tree.root(), input.unit.bytes, allocator);
}

test "a java unit alone receives an empty context" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try addJava(&analyzer, &graph, "demo/Greeter.java", "package demo;\nclass Greeter { Helper helper; }\n");
    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, unit, scratch.allocator());
    try testing.expectEqualStrings("demo", context.package);
    try testing.expectEqual(@as(usize, 0), context.types.len);
    try testing.expect(context.lookup("demo", "Greeter") == null);
}

test "a java unit's context names the one class of that name its package declares elsewhere" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const helper = try addJava(&analyzer, &graph, "demo/Helper.java", "package demo;\nclass Helper {}\n");
    const greeter = try addJava(&analyzer, &graph, "demo/Greeter.java", "package demo;\nclass Greeter {}\n");

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const helper_class = snapshot.findDefinition("demo/Helper.java", "Helper").?;

    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, greeter, scratch.allocator());
    const binding = context.lookup("demo", "Helper").?;
    try testing.expectEqual(helper_class.id, binding.unique.entity);
    try testing.expectEqual(helper, binding.unique.provider);

    // A binding answers only for the package it was read for.
    try testing.expect(context.lookup("other", "Helper") == null);
}

test "a class name declared twice in a package reaches the context as ambiguous" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // Two files of one package may each declare a non-public class of the same
    // name, so ambiguity is expressed the way Java allows it: one source root,
    // one package, two file names.
    _ = try addJava(&analyzer, &graph, "demo/First.java", "package demo;\nclass Helper {}\n");
    _ = try addJava(&analyzer, &graph, "demo/Second.java", "package demo;\nclass Helper {}\n");
    const greeter = try addJava(&analyzer, &graph, "demo/Greeter.java", "package demo;\nclass Greeter {}\n");

    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, greeter, scratch.allocator());
    try testing.expectEqual(@as(u32, 2), context.lookup("demo", "Helper").?.ambiguous);
}

test "a java context leaves out other packages, the default package, the unit itself, and stale classes" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try addJava(&analyzer, &graph, "other/Helper.java", "package other;\nclass Helper {}\n");
    _ = try addJava(&analyzer, &graph, "Loose.java", "class Loose {}\n");
    _ = try addJava(&analyzer, &graph, "demo/sub/Deep.java", "package demo.sub;\nclass Deep {}\n");
    const edited = try addJava(&analyzer, &graph, "demo/Edited.java", "package demo;\nclass Edited {}\n");
    const greeter = try addJava(
        &analyzer,
        &graph,
        "demo/Greeter.java",
        "@Deprecated package demo;\nclass Greeter {}\nclass Second {}\n",
    );

    // Edited into source that does not parse: its class is still recorded, but
    // it is no longer a current fact anything may be resolved to.
    _ = try graph.setSourceUnitBytes(edited, "package demo;\nclass Edited {\n");
    const failed = try analyzer.indexUnit(&graph, edited);
    try testing.expect(!failed.applied);

    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, greeter, scratch.allocator());
    // The annotation is not part of the package name.
    try testing.expectEqualStrings("demo", context.package);
    try testing.expect(context.lookup("demo", "Helper") == null);
    try testing.expect(context.lookup("demo", "Loose") == null);
    try testing.expect(context.lookup("demo", "Deep") == null);
    try testing.expect(context.lookup("demo", "Edited") == null);
    try testing.expect(context.lookup("demo", "Greeter") == null);
    try testing.expect(context.lookup("demo", "Second") == null);
    try testing.expectEqual(@as(usize, 0), context.types.len);

    // Repaired, it is current again and back in the context.
    _ = try graph.setSourceUnitBytes(edited, "package   demo ;\nclass Edited {}\n");
    _ = try analyzer.indexUnit(&graph, edited);
    const repaired = try contextFor(&analyzer, &graph, greeter, scratch.allocator());
    try testing.expect(repaired.lookup("demo", "Edited") != null);
}

test "the clojure frontend keeps its own vocabulary in extension payloads" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit(
        "greeter.clj",
        .clojure,
        "(ns demo.greeter)\n(defn greet [] (str \"hi\"))\n",
    );
    _ = try analyzer.indexUnit(&graph, unit);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const namespace = snapshot.findDefinition("greeter.clj", "demo.greeter").?;
    try testing.expectEqual(model.EntityKind.definition, namespace.kind);
    try testing.expectEqualStrings("namespace", namespace.identity.role);
    try testing.expectEqualStrings("ns", namespace.extension.get("clojure.form").?);

    const greet = snapshot.findDefinition("greeter.clj", "greet").?;
    try testing.expectEqualStrings("defn", greet.extension.get("clojure.form").?);
    try testing.expectEqualStrings("true", greet.extension.get("clojure.var").?);
    try testing.expectEqualStrings("greet/0", greet.identity.signature.?);
}

test "the java and clojure frontends describe the same core kinds" {
    // Coverage differs; the core meaning does not. Both frontends produce
    // definitions and the same three relationship kinds.
    for ([_]model.Language{ .java, .clojure }) |language| {
        const capabilities = capabilitiesFor(language);
        try testing.expectEqual(language, capabilities.language);
        try testing.expectEqual(@as(usize, 3), capabilities.relationship_kinds.len);
        try testing.expect(capabilities.coverage_note.len > 0);
    }
    try testing.expect(!std.mem.eql(
        u8,
        capabilitiesFor(.java).producer.name,
        capabilitiesFor(.clojure).producer.name,
    ));
}

test "a parse failure is reported as unavailable analysis, not as no entities" {
    // A zero byte budget cancels the parse, which is the same path a missing
    // or failing parser takes.
    var analyzer = Analyzer.init(testing.allocator, .{ .max_bytes = 0 });
    defer analyzer.deinit();

    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "class Greeter {\n");
    for (0..4000) |index| {
        try source.print(testing.allocator, "  String m{d}() {{ return \"x\"; }}\n", .{index});
    }
    try source.appendSlice(testing.allocator, "}\n");

    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("Greeter.java", .java, source.items);
    const outcome = try analyzer.indexUnit(&graph, unit);
    try testing.expect(!outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_unavailable));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
}

test "a source unit with no definitions reports confirmed absence" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("Empty.java", .java, "package demo;\n");
    const outcome = try analyzer.indexUnit(&graph, unit);
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.confirmed_absence));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.analysis_unavailable));
}

fn indexZig(analyzer: *Analyzer, graph: *core.Graph, source: []const u8) !core.reconcile.Outcome {
    const unit = try graph.addSourceUnit("probe.zig", .zig, source);
    return analyzer.indexUnit(graph, unit);
}

test "a zig unit with only uncovered declarations yields no invented facts" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph, "const std = @import(\"std\");\nconst io = @import(\"io\");\ntest \"t\" {}\n");
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 0), snapshot.countAssertions(.{ .resolution = .fact, .producer = "frontend.zig" }));
    // Two uncovered kinds, each reported once with its count, beside the
    // narrower claim that no covered declaration is there.
    try testing.expectEqual(@as(usize, 2), snapshot.countDiagnostics(.unsupported_construct));
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.confirmed_absence));
}

test "only exact zig declaration shapes become definitions" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph,
        \\const Plain = struct { a: u8 };
        \\pub const Packed = packed struct { bits: u8 };
        \\const Typed: type = enum { a };
        \\const Tagged = union(enum) { x: u8 };
        \\const Handle = opaque { const size = 1; };
        \\extern fn external() void;
        \\pub inline fn inlined() void {}
        \\var Mutable = struct { a: u8 };
        \\const Alias = Plain;
        \\const Chosen = if (true) struct { a: u8 } else struct { b: u8 };
        \\const Made = Make(u8);
        \\const Failure = error{Bad};
        \\threadlocal var counter: u32 = 0;
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    for ([_][]const u8{ "Plain", "Packed", "Typed", "Tagged", "Handle" }) |name| {
        const container = snapshot.findDefinition("probe.zig", name).?;
        try testing.expectEqualStrings("container", container.identity.role);
        try testing.expectEqualStrings("container", container.extension.get("zig.construct").?);
    }
    try testing.expectEqualStrings("struct", snapshot.findDefinition("probe.zig", "Packed").?.extension.get("zig.container").?);
    try testing.expectEqualStrings("enum", snapshot.findDefinition("probe.zig", "Typed").?.extension.get("zig.container").?);
    try testing.expectEqualStrings("union", snapshot.findDefinition("probe.zig", "Tagged").?.extension.get("zig.container").?);
    try testing.expectEqualStrings("opaque", snapshot.findDefinition("probe.zig", "Handle").?.extension.get("zig.container").?);

    for ([_][]const u8{ "external", "inlined" }) |name| {
        const function = snapshot.findDefinition("probe.zig", name).?;
        try testing.expectEqualStrings("function", function.identity.role);
        try testing.expect(function.identity.signature == null);
    }

    // A `var`, an alias, a conditional, a call, an error set, and a plain
    // variable are not container declarations, however they evaluate.
    for ([_][]const u8{ "Mutable", "Alias", "Chosen", "Made", "Failure", "counter" }) |name| {
        try testing.expect(snapshot.findDefinition("probe.zig", name) == null);
    }
    try testing.expectEqual(@as(usize, 7), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 7), snapshot.countRelationships(.{ .kind = .defines }));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));

    // Six uncovered top-level declarations of one kind, and the members of
    // the covered containers: fields and one nested declaration.
    var top_level_reported = false;
    for (snapshot.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, "6 top-level `variable_declaration`") != null) top_level_reported = true;
    }
    try testing.expect(top_level_reported);
    try testing.expectEqual(@as(usize, 3), snapshot.countDiagnostics(.unsupported_construct));
}

fn zigCall(snapshot: *const core.Snapshot, from: []const u8, designator: []const u8) ?model.Assertion {
    const source = snapshot.findDefinition("probe.zig", from) orelse return null;
    var calls = snapshot.relationships(.{ .kind = .calls, .source = source.id, .designator = designator });
    return calls.next();
}

fn expectZigCallUnresolved(snapshot: *const core.Snapshot, from: []const u8, designator: []const u8, fragment: []const u8) !void {
    const call = zigCall(snapshot, from, designator) orelse return error.TestExpectedCall;
    try testing.expect(!call.resolution.isFact());
    try testing.expect(std.mem.indexOf(u8, call.resolution.unresolved.explanation, fragment) != null);
}

test "a bare zig call resolves only to the unit's one top-level function of that name" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph,
        \\const std = @import("std");
        \\const Shape = struct { size: u8 };
        \\const alias = helper;
        \\fn helper() u8 { return 1; }
        \\fn twice() void {}
        \\fn twice() void {}
        \\fn main(param: u8) void {
        \\    _ = helper();
        \\    _ = @as(u8, helper());
        \\    std.debug.print("", .{});
        \\    _ = Shape.make();
        \\    _ = param();
        \\    _ = missing();
        \\    twice();
        \\    _ = alias();
        \\    _ = Shape();
        \\    _ = std();
        \\    const local = 1;
        \\    _ = local();
        \\    for (items) |capture| _ = capture();
        \\    const Inner = struct { fn run() void { helper(); } };
        \\    _ = Inner;
        \\}
        \\test "calls in tests are not analyzed" { _ = helper(); }
        \\comptime { _ = helper(); }
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const main = snapshot.findDefinition("probe.zig", "main").?;
    const helper = snapshot.findDefinition("probe.zig", "helper").?;

    // Both bare calls to `helper`, one inside a builtin's arguments, are facts;
    // the builtin itself records nothing.
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{
        .kind = .calls,
        .source = main.id,
        .target = helper.id,
        .resolution = .fact,
    }));
    var facts = snapshot.relationships(.{ .kind = .calls, .resolution = .fact });
    while (facts.next()) |fact| {
        try testing.expectEqualStrings("frontend.zig", fact.producer.name);
        try testing.expect(fact.evidence != null);
    }
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));

    try expectZigCallUnresolved(&snapshot, "main", "print", "not a bare name");
    try expectZigCallUnresolved(&snapshot, "main", "make", "not a top-level `@import` alias");
    try expectZigCallUnresolved(&snapshot, "main", "param", "local binding");
    try expectZigCallUnresolved(&snapshot, "main", "local", "local binding");
    try expectZigCallUnresolved(&snapshot, "main", "capture", "local binding");
    try expectZigCallUnresolved(&snapshot, "main", "missing", "no top-level declaration");
    try expectZigCallUnresolved(&snapshot, "main", "twice", "more than one");
    try expectZigCallUnresolved(&snapshot, "main", "alias", "not a covered function");
    try expectZigCallUnresolved(&snapshot, "main", "Shape", "not a covered function");
    try expectZigCallUnresolved(&snapshot, "main", "std", "not a covered function");

    // Two resolved and ten unresolved occurrences, each answered once by the
    // reference query and never as a separate reference.
    try testing.expectEqual(@as(usize, 12), snapshot.countRelationships(.{ .source = main.id, .kind = .calls }));
    try testing.expectEqual(@as(usize, 12), snapshot.countRelationships(.{ .source = main.id, .reference_query = true }));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .references }));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());

    // The call inside the container in `main`'s body, and the calls in the test
    // and the comptime block, were not recorded; the container is reported.
    try testing.expectEqual(@as(usize, 12), snapshot.countRelationships(.{ .kind = .calls }));
    var reported = false;
    for (snapshot.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, "`struct_declaration` inside a function body") != null) reported = true;
    }
    try testing.expect(reported);
}

test "usingnamespace leaves every bare zig call unresolved" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexZig(&analyzer, &graph,
        \\usingnamespace @import("other.zig");
        \\fn helper() void {}
        \\fn main() void { helper(); }
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try expectZigCallUnresolved(&snapshot, "main", "helper", "usingnamespace");
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));
}

test "a destructuring binding shadows a zig call of the same name" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexZig(&analyzer, &graph,
        \\fn first() void {}
        \\fn second() void {}
        \\fn pair() void {}
        \\fn main() void {
        \\    const first, var second = pair();
        \\    first();
        \\    second();
        \\    const F = fn (pair: u8) void;
        \\    _ = F;
        \\    pair();
        \\}
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try expectZigCallUnresolved(&snapshot, "main", "first", "local binding");
    try expectZigCallUnresolved(&snapshot, "main", "second", "local binding");
    // A parameter name inside a nested function type counts as a binding too:
    // over-counting bindings can only leave calls unresolved.
    try expectZigCallUnresolved(&snapshot, "main", "pair", "local binding");
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));
}

test "an empty zig container fails the unit's analysis rather than yielding a guess" {
    // The pinned grammar reads `struct {}` as a container field with a missing
    // name. That is a parse error, so the whole unit is reported as failed;
    // nothing here repairs the tree by assuming what was meant.
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph, "const Empty = struct {};\nfn greet() void {}\n");
    try testing.expect(!outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
}

test "only direct member functions of a covered zig container become member definitions" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexZig(&analyzer, &graph,
        \\const Outer = struct {
        \\    field: u8,
        \\    pub const Inner = struct { a: u8, fn deep() void {} };
        \\    fn method() void {}
        \\    pub fn other() void {}
        \\    extern fn declared() void;
        \\    test "t" {}
        \\};
        \\fn run() void {
        \\    const Local = struct { a: u8, fn hidden() void {} };
        \\    _ = Local;
        \\}
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const outer = snapshot.findDefinition("probe.zig", "Outer").?;
    try testing.expectEqual(@as(usize, 0), outer.identity.container_path.len);
    for ([_][]const u8{ "method", "other", "declared" }) |name| {
        const member = snapshot.findDefinition("probe.zig", name).?;
        try testing.expectEqualStrings("function", member.identity.role);
        try testing.expect(member.identity.signature == null);
        try testing.expectEqual(@as(usize, 1), member.identity.container_path.len);
        try testing.expectEqualStrings("Outer", member.identity.container_path[0]);
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .kind = .defines,
            .source = outer.id,
            .target = member.id,
            .resolution = .fact,
        }));
    }
    // The nested container, its member, a field, a test, and a container in a
    // function body are not definitions.
    for ([_][]const u8{ "Inner", "deep", "field", "Local", "hidden" }) |name| {
        try testing.expect(snapshot.findDefinition("probe.zig", name) == null);
    }
    try testing.expectEqual(@as(usize, 5), snapshot.countEntities(.{ .kind = .definition }));
    // Members are reported per kind: a field, a nested declaration, a test;
    // and the container in `run`'s body.
    try testing.expectEqual(@as(usize, 4), snapshot.countDiagnostics(.unsupported_construct));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls }));
}

test "an empty zig unit reports confirmed absence" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph, "// nothing but a comment\n");
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.confirmed_absence));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.unsupported_construct));
}

test "zig source that does not parse is reported as failed analysis" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexZig(&analyzer, &graph, "fn greet( void {\n");
    try testing.expect(!outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
}

test "source that does not parse is reported as failed analysis" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("Broken.java", .java, "class Greeter { String greet( \n");
    const outcome = try analyzer.indexUnit(&graph, unit);
    try testing.expect(!outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
}

test "a zig import path resolves lexically against the importer and never leaves the root" {
    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const allocator = scratch.allocator();

    const files = [_]struct { importer: []const u8, literal: []const u8, path: []const u8 }{
        .{ .importer = "src/mcp/tools.zig", .literal = "protocol.zig", .path = "src/mcp/protocol.zig" },
        .{ .importer = "src/mcp/tools.zig", .literal = "../root.zig", .path = "src/root.zig" },
        .{ .importer = "probe.zig", .literal = "./a/../b.zig", .path = "b.zig" },
        .{ .importer = "zig/imports/session.zig", .literal = "./support/../support/util.zig", .path = "zig/imports/support/util.zig" },
        // Case is kept byte for byte, so only an exact path can ever match.
        .{ .importer = "zig/imports/session.zig", .literal = "Wire.zig", .path = "zig/imports/Wire.zig" },
    };
    for (files) |case| {
        const resolved = try zig.resolveImportPath(allocator, case.importer, case.literal);
        try testing.expectEqualStrings(case.path, resolved.file);
    }

    const rejected = [_]struct { importer: []const u8, literal: []const u8, reason: []const u8 }{
        .{ .importer = "zig/imports/session.zig", .literal = "../../../outside.zig", .reason = "escapes" },
        .{ .importer = "probe.zig", .literal = "../probe.zig", .reason = "escapes" },
        .{ .importer = "a/b.zig", .literal = "/abs.zig", .reason = "absolute" },
        .{ .importer = "a/b.zig", .literal = "x//y.zig", .reason = "empty segment" },
        .{ .importer = "a/b.zig", .literal = "x\\y.zig", .reason = "backslash" },
    };
    for (rejected) |case| {
        const resolved = try zig.resolveImportPath(allocator, case.importer, case.literal);
        try testing.expect(std.mem.indexOf(u8, resolved.rejected, case.reason) != null);
    }

    for ([_][]const u8{ "std", "builtin", "root", "", "wire.zig.bak" }) |literal| {
        try testing.expectEqual(zig.ImportPath.package, try zig.resolveImportPath(allocator, "a/b.zig", literal));
    }
}

fn dependenciesOf(graph: *const core.Graph, dependent: model.SourceUnitId, out: []model.SourceUnitId) usize {
    var count: usize = 0;
    for (graph.dependencies.declarations.items) |declaration| {
        if (declaration.dependent != dependent) continue;
        if (count < out.len) out[count] = declaration.provider;
        count += 1;
    }
    return count;
}

fn hasZigDiagnostic(snapshot: *const core.Snapshot, fragment: []const u8) bool {
    for (snapshot.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, fragment) != null) return true;
    }
    return false;
}

test "only an exact top-level zig import declaration naming an indexed unit declares a dependency" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const wire = try graph.addSourceUnit("lib/wire.zig", .zig, "pub fn writeString() void {}\n");
    _ = try analyzer.indexUnit(&graph, wire);
    // Registered but never analyzed: the alias is still established.
    const other = try graph.addSourceUnit("lib/other.zig", .zig, "pub fn go() void {}\n");
    const main = try graph.addSourceUnit("app/main.zig", .zig,
        \\const std = @import("std");
        \\const wire = @import("../lib/wire.zig");
        \\pub const other = @import("../lib/other.zig");
        \\var mutable = @import("../lib/wire.zig");
        \\const typed: type = @import("../lib/wire.zig");
        \\const member = @import("../lib/wire.zig").Frame;
        \\const escaped = @import("..\x2flib/wire.zig");
        \\const missing = @import("../lib/missing.zig");
        \\const upper = @import("../lib/Wire.zig");
        \\const itself = @import("main.zig");
        \\const outside = @import("../../outside.zig");
        \\fn run() void {}
        \\
    );
    const outcome = try analyzer.indexUnit(&graph, main);
    try testing.expect(outcome.applied);

    var providers: [4]model.SourceUnitId = undefined;
    try testing.expectEqual(@as(usize, 2), dependenciesOf(&graph, main, &providers));
    try testing.expectEqual(wire, providers[0]);
    try testing.expectEqual(other, providers[1]);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expect(hasZigDiagnostic(&snapshot, "`const missing = @import(\"../lib/missing.zig\")` establishes no local import alias: no indexed Zig source unit has the path `lib/missing.zig`"));
    try testing.expect(hasZigDiagnostic(&snapshot, "no indexed Zig source unit has the path `lib/Wire.zig`"));
    try testing.expect(hasZigDiagnostic(&snapshot, "`const itself = @import(\"main.zig\")` establishes no local import alias: the path names the analyzed unit itself"));
    try testing.expect(hasZigDiagnostic(&snapshot, "`const outside = @import(\"../../outside.zig\")` establishes no local import alias: the path escapes the indexed root"));
    // `std` is a package import, and the `var`, typed, member, and escaped
    // shapes are not import declarations: none of them is reported as one.
    for ([_][]const u8{ "const std =", "mutable", "typed", "member", "escaped" }) |fragment| {
        try testing.expect(!hasZigDiagnostic(&snapshot, fragment));
    }
    // An alias is analysis context, not graph content.
    try testing.expectEqual(@as(usize, 1), snapshot.countEntities(.{ .kind = .definition, .path = "app/main.zig" }));
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .references }));
}

test "a duplicated or usingnamespace-shadowed zig import alias declares no dependency" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const wire = try graph.addSourceUnit("wire.zig", .zig, "pub fn go() void {}\n");
    _ = try analyzer.indexUnit(&graph, wire);
    const twin = try graph.addSourceUnit("twin.zig", .zig,
        \\const wire = @import("wire.zig");
        \\fn wire() void {}
        \\
    );
    _ = try analyzer.indexUnit(&graph, twin);
    const using = try graph.addSourceUnit("using.zig", .zig,
        \\usingnamespace @import("other.zig");
        \\const wire = @import("wire.zig");
        \\
    );
    _ = try analyzer.indexUnit(&graph, using);

    var providers: [2]model.SourceUnitId = undefined;
    try testing.expectEqual(@as(usize, 0), dependenciesOf(&graph, twin, &providers));
    try testing.expectEqual(@as(usize, 0), dependenciesOf(&graph, using, &providers));

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expect(hasZigDiagnostic(&snapshot, "declares this name more than once"));
    try testing.expect(hasZigDiagnostic(&snapshot, "`usingnamespace` declaration"));
}

test "a zig unit analyzed without a graph establishes no import alias" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    const input: contract.FrontendInput = .{ .unit = .{
        .id = @fromBackingInt(@intCast(0)),
        .path = "main.zig",
        .language = .zig,
        .bytes = "const wire = @import(\"wire.zig\");\nfn run() void {}\n",
    } };
    var builder = contract.BatchBuilder.init(testing.allocator, input.unit.id, zig.capabilities);
    defer builder.deinit();
    try analyzer.analyze(null, input, &builder);

    const batch = builder.batch();
    try testing.expectEqual(@as(usize, 0), batch.dependencies.len);
    var reported = false;
    for (batch.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, "without repository context") != null) reported = true;
    }
    try testing.expect(reported);
}

test "a zig unit exports only a top-level pub fn whose name it declares once" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexZig(&analyzer, &graph,
        \\pub fn open() void {}
        \\fn closed() void {}
        \\pub fn twice() void {}
        \\pub const twice = 1;
        \\pub extern fn external() void;
        \\pub const Shape = struct {
        \\    size: u8,
        \\    pub fn member() void {}
        \\};
        \\
    );
    const using = try graph.addSourceUnit("using.zig", .zig,
        \\pub usingnamespace @import("other.zig");
        \\pub fn open() void {}
        \\
    );
    _ = try analyzer.indexUnit(&graph, using);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    for ([_][]const u8{ "open", "external" }) |name| {
        try testing.expectEqualStrings("callable", snapshot.findDefinition("probe.zig", name).?.extension.get("zig.export").?);
    }
    for ([_][]const u8{ "closed", "twice", "member", "Shape" }) |name| {
        try testing.expect(snapshot.findDefinition("probe.zig", name).?.extension.get("zig.export") == null);
    }
    try testing.expect(snapshot.findDefinition("using.zig", "open").?.extension.get("zig.export") == null);
}

test "calls in a zig member body follow the same narrow rules, with the container's names in scope" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const wire = try graph.addSourceUnit("wire.zig", .zig, "pub fn send() void {}\npub fn reset() void {}\n");
    _ = try analyzer.indexUnit(&graph, wire);
    const main = try graph.addSourceUnit("probe.zig", .zig,
        \\const wire = @import("wire.zig");
        \\fn helper() void {}
        \\fn size() void {}
        \\const Server = struct {
        \\    size: u8,
        \\    const reset = 0;
        \\    fn run(self: Server) void {
        \\        helper();
        \\        size();
        \\        wire.send();
        \\        self.stop();
        \\        const local = wire;
        \\        local.send();
        \\    }
        \\    fn stop(wire: u8) void {
        \\        wire.send();
        \\    }
        \\};
        \\const Mixed = struct {
        \\    usingnamespace @import("other.zig");
        \\    fn go() void {
        \\        helper();
        \\        wire.send();
        \\    }
        \\};
        \\const Shadow = struct {
        \\    const wire = 1;
        \\    fn go() void {
        \\        wire.send();
        \\    }
        \\};
        \\
    );
    _ = try analyzer.indexUnit(&graph, main);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const send = snapshot.findDefinition("wire.zig", "send").?;
    const helper = snapshot.findDefinition("probe.zig", "helper").?;
    const run = snapshot.findDefinition("probe.zig", "run").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .calls, .source = run.id, .target = helper.id, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .calls, .source = run.id, .target = send.id, .resolution = .fact }));
    try expectZigCallUnresolved(&snapshot, "run", "size", "enclosing container declares a member");
    try expectZigCallUnresolved(&snapshot, "run", "stop", "qualifier is a parameter or local binding");
    try expectZigCallUnresolved(&snapshot, "run", "send", "qualifier is a parameter or local binding");
    try expectZigCallUnresolved(&snapshot, "stop", "send", "qualifier is a parameter or local binding");

    // The two `go` members are told apart by their container.
    var goes = snapshot.entitiesMatching(.{ .kind = .definition, .path = "probe.zig", .name = "go" });
    var checked: usize = 0;
    while (goes.next()) |go| : (checked += 1) {
        const container = go.identity.container_path[0];
        var calls = snapshot.relationships(.{ .kind = .calls, .source = go.id });
        while (calls.next()) |call| {
            try testing.expect(!call.resolution.isFact());
            const fragment = if (std.mem.eql(u8, container, "Mixed")) "container has a `usingnamespace`" else "declares a member with the qualifier's name";
            try testing.expect(std.mem.indexOf(u8, call.resolution.unresolved.explanation, fragment) != null);
        }
    }
    try testing.expectEqual(@as(usize, 2), checked);
    try testing.expectEqual(@as(usize, 2), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));
}

// -- Plan 012: the Java member projection -------------------------------------

/// The shape of the one class named `name` in `unit`, as the graph holds it.
fn shapeOf(
    graph: *core.Graph,
    unit: model.SourceUnitId,
    name: []const u8,
    gpa: Allocator,
) !?java_members.ClassShape {
    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(gpa);
    try graph.definitionsInUnit(unit, &definitions, gpa);
    for (definitions.items) |id| {
        const shape = java_members.classShapeOf(graph, id) orelse continue;
        if (std.mem.eql(u8, shape.name, name)) return shape;
    }
    return null;
}

test "a java class carries the modifiers and supertype shape a static call must check" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try addJava(&analyzer, &graph, "demo/Util.java",
        \\package demo;
        \\
        \\class Util {
        \\    public static String make() { return null; }
        \\    public static String twice() { return null; }
        \\    public static String twice(String name) { return null; }
        \\    protected static String guarded() { return null; }
        \\    static String packaged() { return null; }
        \\    private static String hidden() { return null; }
        \\    public String instance() { return null; }
        \\}
        \\
        \\class Shaped extends Absent {
        \\    public static String make() { return null; }
        \\}
        \\
    );

    const util = (try shapeOf(&graph, unit, "Util", testing.allocator)).?;
    try testing.expectEqual(java_members.Supertypes.none, util.supertypes);
    try testing.expectEqualStrings("demo", util.package);

    var methods: std.ArrayList(java_members.Method) = .empty;
    defer methods.deinit(testing.allocator);
    try java_members.methodsOf(&graph, util, testing.allocator, &methods);
    try testing.expectEqual(@as(usize, 7), methods.items.len);

    // One name, one method: the only selection a static call may act on.
    const make = java_members.select(methods.items, "make").unique;
    try testing.expectEqual(java_members.Access.public, make.access);
    try testing.expectEqual(java_members.Static.yes, make.static);

    // Overloads are reported as what they are, not resolved to the first.
    try testing.expectEqual(@as(u32, 2), java_members.select(methods.items, "twice").overloaded);
    try testing.expectEqual(java_members.Selection.missing, java_members.select(methods.items, "absent"));

    // Every access the frontend distinguishes, including the one Java gives a
    // member that names none.
    try testing.expectEqual(
        java_members.Access.protected,
        java_members.select(methods.items, "guarded").unique.access,
    );
    try testing.expectEqual(
        java_members.Access.package_private,
        java_members.select(methods.items, "packaged").unique.access,
    );
    try testing.expectEqual(
        java_members.Access.private,
        java_members.select(methods.items, "hidden").unique.access,
    );
    try testing.expectEqual(
        java_members.Static.no,
        java_members.select(methods.items, "instance").unique.static,
    );

    // A class that declares a supertype says so, because what it may inherit is
    // what a caller cannot see.
    const shaped = (try shapeOf(&graph, unit, "Shaped", testing.allocator)).?;
    try testing.expectEqual(java_members.Supertypes.declared, shaped.supertypes);
}

test "a provider whose analysis failed exposes no class shape at all" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try addJava(
        &analyzer,
        &graph,
        "demo/Util.java",
        "package demo;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
    );
    try testing.expect((try shapeOf(&graph, unit, "Util", testing.allocator)) != null);

    // The unit no longer parses, so nothing it once declared is current, and a
    // call must not select against what the working copy may not contain.
    _ = try graph.setSourceUnitBytes(unit, "package demo;\n\nclass Util {\n");
    _ = try analyzer.indexUnit(&graph, unit);
    try testing.expect((try shapeOf(&graph, unit, "Util", testing.allocator)) == null);

    var aspects: std.ArrayList(java_members.Aspect) = .empty;
    defer aspects.deinit(testing.allocator);
    try java_members.aspectsOf(&graph, unit, testing.allocator, &aspects);
    try testing.expectEqual(@as(usize, 0), aspects.items.len);
}

test "one method edit changes one aspect, and leaves the class's others alone" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try addJava(&analyzer, &graph, "demo/Util.java",
        \\package demo;
        \\
        \\class Util {
        \\    public static String make() { return null; }
        \\    public static String keep() { return null; }
        \\}
        \\
    );

    var before: std.ArrayList(java_members.Aspect) = .empty;
    defer before.deinit(testing.allocator);
    try java_members.aspectsOf(&graph, unit, testing.allocator, &before);
    // The class itself, and one aspect per method name.
    try testing.expectEqual(@as(usize, 3), before.items.len);

    _ = try graph.setSourceUnitBytes(unit,
        \\package demo;
        \\
        \\class Util {
        \\    static String make() { return null; }
        \\    public static String keep() { return null; }
        \\}
        \\
    );
    _ = try analyzer.indexUnit(&graph, unit);

    var after: std.ArrayList(java_members.Aspect) = .empty;
    defer after.deinit(testing.allocator);
    try java_members.aspectsOf(&graph, unit, testing.allocator, &after);

    var changed: usize = 0;
    for (before.items) |candidate| {
        var same = false;
        for (after.items) |other| {
            if (candidate.eql(other)) same = true;
        }
        if (!same) changed += 1;
    }
    // Only `make` moved: losing `public` is a different answer for that name
    // and the same answer for every other.
    try testing.expectEqual(@as(usize, 1), changed);
    for (after.items) |aspect| {
        if (!std.mem.eql(u8, aspect.method, "make")) continue;
        try testing.expectEqual(java_members.Access.package_private, aspect.access);
    }
}

test "a class outside the visibility boundary is never a candidate to select a member from" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try addJava(
        &analyzer,
        &graph,
        "moduleA/src/main/java/demo/Util.java",
        "package demo;\n\nclass Util {\n    public static String make() { return null; }\n}\n",
    );
    const reader = try addJava(
        &analyzer,
        &graph,
        "moduleB/src/main/java/demo/Caller.java",
        "package demo;\n\nclass Caller {\n    void run() { Util.make(); }\n}\n",
    );

    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, reader, scratch.allocator());

    // The member projection is only ever reached through a class the type rule
    // already selected, and across source roots there is none to hand it.
    const binding = context.lookup("demo", "Util").?;
    try testing.expectEqual(@as(u32, 1), binding.out_of_scope);
}

test "reader hints remember the pair and the class, and answer for both" {
    var members = java_members.Members.init(testing.allocator);
    defer members.deinit();

    const caller: model.SourceUnitId = @fromBackingInt(@intCast(1));
    const other: model.SourceUnitId = @fromBackingInt(@intCast(2));
    try members.noteReader(caller, "Util", "make");
    try members.noteReader(other, "Util", "keep");
    // Noting the same pair twice does not make two readers of one unit.
    try members.noteReader(caller, "Util", "make");

    const make_readers = try members.readersOf("Util", "make", testing.allocator);
    try testing.expectEqual(@as(usize, 1), make_readers.len);
    try testing.expectEqual(caller, make_readers[0]);

    // A class-level change reaches every reader of any of its methods.
    const class_readers = try members.readersOf("Util", "", testing.allocator);
    try testing.expectEqual(@as(usize, 2), class_readers.len);

    // A pair nobody read has no readers, rather than falling back to the class.
    try testing.expectEqual(
        @as(usize, 0),
        (try members.readersOf("Util", "absent", testing.allocator)).len,
    );
    try testing.expectEqual(
        @as(usize, 0),
        (try members.readersOf("Absent", "make", testing.allocator)).len,
    );
}

test "the member projection resolves a receiver name in the same order resolveType does" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // Two classes of one name: one in the caller's own package, one reached by
    // a single-type import. Java prefers the import, and both `resolveType` and
    // this projection must prefer it too. Their agreement is what makes the two
    // "shape not read" and "supertypes unknown" declines in the frontend
    // unreachable, so it is pinned here rather than assumed
    // ([Follow-up 016](../../docs/followups/016_java_static_call_rule_narrow_gaps.md)).
    const imported = try addJava(
        &analyzer,
        &graph,
        "module/src/main/java/lib/Util.java",
        "package lib;\nclass Util { public static String make() { return null; } }\n",
    );
    _ = try addJava(
        &analyzer,
        &graph,
        "module/src/main/java/app/Util.java",
        "package app;\nclass Util { public static String make() { return null; } }\n",
    );
    const caller = try addJava(
        &analyzer,
        &graph,
        "module/src/main/java/app/Caller.java",
        "package app;\n\nimport lib.Util;\n\nclass Caller { void call() { Util.make(); } }\n",
    );

    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const context = try contextFor(&analyzer, &graph, caller, scratch.allocator());
    const members = context.memberLookup("Util").?;
    try testing.expectEqual(@as(usize, 1), members.methods.len);
    try testing.expectEqualStrings("make", members.methods[0].name);
    try testing.expectEqual(imported, members.methods[0].target.provider);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const make = snapshot.findDefinition("module/src/main/java/lib/Util.java", "make").?;
    const call_site = snapshot.findDefinition("module/src/main/java/app/Caller.java", "call").?;
    var calls = snapshot.relationships(.{ .kind = .calls, .source = call_site.id });
    var named: ?model.EntityId = null;
    while (calls.next()) |call| {
        if (!call.resolution.isFact()) continue;
        named = call.claim.relationship.target.entity;
    }
    try testing.expectEqual(make.id, named.?);
}

fn indexPython(analyzer: *Analyzer, graph: *core.Graph, source: []const u8) !core.reconcile.Outcome {
    const unit = try graph.addSourceUnit("probe.py", .python, source);
    return analyzer.indexUnit(graph, unit);
}

/// The one Python definition with this name and role, so a method and a
/// module-level function of the same name are told apart.
fn pythonDefinition(snapshot: *const core.Snapshot, name: []const u8, role: []const u8) ?model.Entity {
    var found: ?model.Entity = null;
    for (snapshot.entities) |entity| {
        if (entity.kind != .definition) continue;
        if (entity.identity.language != .python) continue;
        if (!std.mem.eql(u8, entity.identity.role, role)) continue;
        if (!std.mem.eql(u8, entity.identity.name orelse continue, name)) continue;
        if (found != null) return null;
        found = entity;
    }
    return found;
}

fn hasDiagnostic(snapshot: *const core.Snapshot, fragment: []const u8) bool {
    for (snapshot.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, fragment) != null) return true;
    }
    return false;
}

test "python module-level functions, classes, and their direct methods become definitions" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexPython(&analyzer, &graph,
        \\"""Module docstring."""
        \\import os
        \\from pkg import thing
        \\
        \\LIMIT = 3
        \\
        \\def plain(a, b=1):
        \\    return a
        \\
        \\async def fetch():
        \\    pass
        \\
        \\@decorator
        \\def wrapped():
        \\    pass
        \\
        \\@dataclass
        \\class Point:
        \\    """Class docstring."""
        \\    x: int = 0
        \\    def norm(self):
        \\        return self.x
        \\    @property
        \\    def size(self):
        \\        return 1
        \\    async def load(self):
        \\        pass
        \\    class Inner:
        \\        def hidden(self):
        \\            pass
        \\
        \\if LIMIT:
        \\    def conditional():
        \\        pass
        \\
        \\if __name__ == "__main__":
        \\    plain(1)
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const plain = pythonDefinition(&snapshot, "plain", "function").?;
    try testing.expectEqualStrings("python", plain.extension.namespace);
    try testing.expectEqualStrings("function", plain.extension.get("python.construct").?);
    try testing.expect(plain.extension.get("python.async") == null);
    try testing.expect(plain.extension.get("python.decorated") == null);
    try testing.expect(plain.identity.signature == null);
    try testing.expectEqual(@as(usize, 0), plain.identity.container_path.len);

    try testing.expectEqualStrings("true", pythonDefinition(&snapshot, "fetch", "function").?.extension.get("python.async").?);
    const wrapped = pythonDefinition(&snapshot, "wrapped", "function").?;
    try testing.expectEqualStrings("true", wrapped.extension.get("python.decorated").?);
    // The decorators are part of the statement the claim was read from.
    try testing.expectEqual(@as(u32, 12), wrapped.evidence.?.range.start_row);

    const point = pythonDefinition(&snapshot, "Point", "class").?;
    try testing.expectEqualStrings("class", point.extension.get("python.construct").?);
    try testing.expectEqualStrings("true", point.extension.get("python.decorated").?);

    for ([_][]const u8{ "norm", "size", "load" }) |name| {
        const method = pythonDefinition(&snapshot, name, "method").?;
        try testing.expectEqual(@as(usize, 1), method.identity.container_path.len);
        try testing.expectEqualStrings("Point", method.identity.container_path[0]);
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
            .kind = .defines,
            .source = point.id,
            .target = method.id,
            .resolution = .fact,
        }));
    }
    try testing.expectEqualStrings("true", pythonDefinition(&snapshot, "size", "method").?.extension.get("python.decorated").?);
    try testing.expectEqualStrings("true", pythonDefinition(&snapshot, "load", "method").?.extension.get("python.async").?);

    // A nested class, its methods, and a definition inside a module-level block
    // are outside the slice: reported, not recorded.
    for ([_][]const u8{ "Inner", "hidden", "conditional" }) |name| {
        for (snapshot.entities) |entity| {
            if (entity.identity.name) |entity_name| try testing.expect(!std.mem.eql(u8, entity_name, name));
        }
    }

    // Four module-level definitions and three methods.
    try testing.expectEqual(@as(usize, 7), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 7), snapshot.countRelationships(.{ .kind = .defines }));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));

    // The nested class is reported by kind; imports, module-level statements,
    // and annotated class attributes are now covered under Level 2/3 (ADR 024/025).
    try testing.expect(hasDiagnostic(&snapshot, "1 `class_definition` in the body of a top-level class"));
}

test "a python unit that parses with no covered definition reports confirmed absence" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexPython(&analyzer, &graph, "import os\nVALUE = os.getcwd()\n");
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 0), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 0), snapshot.countAssertions(.{ .resolution = .fact, .producer = "frontend.python" }));
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.confirmed_absence));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.unsupported_construct));
}

test "a python unit that does not parse fails analysis and leaves its previous claims stale" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try graph.addSourceUnit("probe.py", .python, "def keep():\n    pass\n");
    _ = try analyzer.indexUnit(&graph, unit);

    _ = try graph.setSourceUnitBytes(unit, "def keep(:\n    pass\n");
    const outcome = try analyzer.indexUnit(&graph, unit);
    try testing.expect(!outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
    const keep = pythonDefinition(&snapshot, "keep", "function").?;
    try testing.expectEqual(model.Freshness.stale, snapshot.entityFreshness(keep));
}

test "python body and parameter edits keep identity, and renames lose it" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try graph.addSourceUnit("probe.py", .python,
        \\def run(a):
        \\    return a
        \\
        \\class Box:
        \\    def open(self):
        \\        pass
        \\
    );
    _ = try analyzer.indexUnit(&graph, unit);

    _ = try graph.setSourceUnitBytes(unit,
        \\# moved down and edited
        \\
        \\def run(a, b, c=3):
        \\    return a + b
        \\
        \\class Box:
        \\    def open(self, mode):
        \\        return mode
        \\
    );
    const edited = try analyzer.indexUnit(&graph, unit);
    try testing.expectEqual(@as(usize, 3), edited.preserved);
    try testing.expectEqual(@as(usize, 0), edited.lost);

    _ = try graph.setSourceUnitBytes(unit,
        \\def run(a, b, c=3):
        \\    return a + b
        \\
        \\class Crate:
        \\    def open(self, mode):
        \\        return mode
        \\
    );
    const renamed = try analyzer.indexUnit(&graph, unit);
    // `run` is untouched; the class and its member each lost identity, with a
    // replacement rather than an unrelated removal.
    try testing.expectEqual(@as(usize, 1), renamed.preserved);
    try testing.expectEqual(@as(usize, 2), renamed.lost);
    try testing.expectEqual(@as(usize, 0), renamed.removed);
}

fn pythonCall(snapshot: *const core.Snapshot, from: []const u8, role: []const u8, designator: []const u8) ?model.Assertion {
    const source = pythonDefinition(snapshot, from, role) orelse return null;
    var calls = snapshot.relationships(.{ .kind = .calls, .source = source.id, .designator = designator });
    return calls.next();
}

fn expectPythonCallUnresolved(snapshot: *const core.Snapshot, from: []const u8, designator: []const u8, fragment: []const u8) !void {
    const call = pythonCall(snapshot, from, "function", designator) orelse return error.TestExpectedCall;
    try testing.expect(!call.resolution.isFact());
    if (std.mem.indexOf(u8, call.resolution.unresolved.explanation, fragment) == null) {
        std.debug.print("call {s}: unexpected explanation: {s}\n", .{ designator, call.resolution.unresolved.explanation });
        return error.TestUnexpectedExplanation;
    }
}

fn countPythonCallFacts(snapshot: *const core.Snapshot, from: model.Entity, to: model.Entity) usize {
    return snapshot.countRelationships(.{ .kind = .calls, .source = from.id, .target = to.id, .resolution = .fact });
}

test "a bare python call resolves only when scoping leaves one covered definition" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexPython(&analyzer, &graph,
        \\import os
        \\from pkg import imported
        \\from other import twice_imported
        \\
        \\def helper():
        \\    return 1
        \\
        \\@cache
        \\def cached():
        \\    return 2
        \\
        \\class Widget:
        \\    def helper(self):
        \\        return helper()
        \\    def build(self):
        \\        return Widget()
        \\
        \\def twice():
        \\    pass
        \\
        \\twice = wrap(twice)
        \\
        \\def twice_imported():
        \\    pass
        \\
        \\def rebound_global():
        \\    pass
        \\
        \\def setter():
        \\    global rebound_global
        \\    rebound_global = None
        \\
        \\def walrus_target():
        \\    pass
        \\
        \\def uses_walrus():
        \\    if (walrus_target := 3):
        \\        pass
        \\
        \\def recurse(n):
        \\    return recurse(n - 1)
        \\
        \\def main(param, *rest, key=helper(), **kw):
        \\    helper()
        \\    cached()
        \\    twice()
        \\    twice_imported()
        \\    rebound_global()
        \\    walrus_target()
        \\    imported()
        \\    print()
        \\    param()
        \\    rest()
        \\    kw()
        \\    os.path.join()
        \\    make()()
        \\    local_assigned = 1
        \\    local_assigned()
        \\    for loop_var in []:
        \\        loop_var()
        \\    with ctx() as managed:
        \\        managed()
        \\    try:
        \\        pass
        \\    except Exception as caught:
        \\        caught()
        \\    import inner_import
        \\    inner_import()
        \\    del deleted
        \\    deleted()
        \\    [comp() for comp in []]
        \\    sorted([], key=lambda lam: lam())
        \\    def nested():
        \\        return nested_target()
        \\    nested()
        \\    class Local:
        \\        def m(self):
        \\            return ignored_in_nested_class()
        \\    match param:
        \\        case [captured]:
        \\            captured()
        \\    if (walrus_local := 1):
        \\        walrus_local()
        \\    return Widget()
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const main = pythonDefinition(&snapshot, "main", "function").?;
    const helper = pythonDefinition(&snapshot, "helper", "function").?;
    const widget = pythonDefinition(&snapshot, "Widget", "class").?;

    // Rule 4: the one undecorated covered definition. The default
    // `key=helper()` runs at module level and is not this body's call.
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, main, helper));
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, main, widget));

    // A class's own names are invisible to its methods: `helper()` in
    // `Widget.helper` is the module's `helper`, and `Widget()` the class.
    const method = pythonDefinition(&snapshot, "helper", "method").?;
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, method, helper));
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, pythonDefinition(&snapshot, "build", "method").?, widget));

    // A recursive call means the module's binding, not a local of the body.
    const recurse = pythonDefinition(&snapshot, "recurse", "function").?;
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, recurse, recurse));

    try expectPythonCallUnresolved(&snapshot, "main", "cached", "decorated definition");
    // Rule 3: a second module-level binding of any kind.
    try expectPythonCallUnresolved(&snapshot, "main", "twice", "more than once");
    try expectPythonCallUnresolved(&snapshot, "main", "twice_imported", "more than once");
    try expectPythonCallUnresolved(&snapshot, "main", "rebound_global", "more than once");
    try expectPythonCallUnresolved(&snapshot, "main", "walrus_target", "more than once");
    try expectPythonCallUnresolved(&snapshot, "main", "imported", "not indexed in scope");
    try expectPythonCallUnresolved(&snapshot, "main", "print", "may be a builtin");
    try expectPythonCallUnresolved(&snapshot, "main", "make", "may be a builtin");
    try expectPythonCallUnresolved(&snapshot, "main", "nested_target", "may be a builtin");

    // Rule 1: every binding form in the enclosing definition, nested scopes
    // included.
    for ([_][]const u8{
        "param",        "rest",    "kw",   "local_assigned", "loop_var", "managed",  "caught",
        "inner_import", "deleted", "comp", "lam",            "nested",   "captured", "walrus_local",
    }) |name| {
        try expectPythonCallUnresolved(&snapshot, "main", name, "binding in the enclosing definition");
    }

    // An attribute callee keeps the name it calls and no qualifier.
    const join = pythonCall(&snapshot, "main", "function", "join").?;
    try testing.expect(std.mem.indexOf(u8, join.resolution.unresolved.explanation, "attribute access") != null);
    try testing.expect(join.claim.relationship.target.designator.qualifier == null);

    // The nested class is reported, and nothing inside it is recorded.
    try testing.expect(pythonCall(&snapshot, "main", "function", "ignored_in_nested_class") == null);
    try testing.expect(hasDiagnostic(&snapshot, "1 `class_definition` inside a function or method body"));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "a python call's other module-level binding forms all count against it" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexPython(&analyzer, &graph,
        \\def a(): pass
        \\def b(): pass
        \\def c(): pass
        \\def d(): pass
        \\def e(): pass
        \\def f(): pass
        \\def g(): pass
        \\if FLAG:
        \\    def a(): pass
        \\for b in []:
        \\    pass
        \\try:
        \\    import c
        \\except ImportError:
        \\    c = None
        \\with open() as d:
        \\    pass
        \\type e = int
        \\match x:
        \\    case f:
        \\        pass
        \\def caller():
        \\    a(); b(); c(); d(); e(); f(); g()
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    for ([_][]const u8{ "a", "b", "c", "d", "e", "f" }) |name| {
        try expectPythonCallUnresolved(&snapshot, "caller", name, "more than once");
    }
    const caller = pythonDefinition(&snapshot, "caller", "function").?;
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, caller, pythonDefinition(&snapshot, "g", "function").?));
}

test "a python unit with import star resolves no bare call" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexPython(&analyzer, &graph,
        \\def helper():
        \\    pass
        \\
        \\def main():
        \\    helper()
        \\
        \\from tools import *
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try expectPythonCallUnresolved(&snapshot, "main", "helper", "import *");
    try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .resolution = .fact }));
}

fn indexPythonAt(analyzer: *Analyzer, graph: *core.Graph, path: []const u8, source: []const u8) !core.reconcile.Outcome {
    const unit = try graph.addSourceUnit(path, .python, source);
    return analyzer.indexUnit(graph, unit);
}

test "python Level 2 resolves cross-unit imports, relative imports, and reports ambiguous providers with count" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexPythonAt(&analyzer, &graph, "src/pkg/__init__.py", "def init_fn():\n    pass\n");
    _ = try indexPythonAt(&analyzer, &graph, "src/pkg/math_ops.py", "def add(a, b):\n    return a + b\nclass Base:\n    pass\n");
    // Ambiguous provider: both `dup.py` and `dup/__init__.py` map to `dup`.
    _ = try indexPythonAt(&analyzer, &graph, "dup.py", "def clash():\n    pass\n");
    _ = try indexPythonAt(&analyzer, &graph, "dup/__init__.py", "def clash():\n    pass\n");

    _ = try indexPythonAt(&analyzer, &graph, "src/pkg/app.py",
        \\import pkg.math_ops as m
        \\from .math_ops import add as rel_add, Base
        \\from . import init_fn
        \\from dup import clash
        \\from ...outside import nope
        \\
        \\class Sub(Base):
        \\    pass
        \\
        \\def run():
        \\    m.add(1, 2)
        \\    rel_add(3, 4)
        \\    init_fn()
        \\    clash()
        \\    nope()
        \\
        \\if __name__ == "__main__":
        \\    run()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const run = pythonDefinition(&snapshot, "run", "function").?;
    const add = pythonDefinition(&snapshot, "add", "function").?;
    const init_fn = pythonDefinition(&snapshot, "init_fn", "function").?;
    const base = pythonDefinition(&snapshot, "Base", "class").?;
    const sub = pythonDefinition(&snapshot, "Sub", "class").?;

    // `m.add` and `rel_add` both resolve to `pkg.math_ops.add`.
    try testing.expectEqual(@as(usize, 2), countPythonCallFacts(&snapshot, run, add));
    // Relative `from . import init_fn` resolves to `pkg.__init__.init_fn`.
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, run, init_fn));
    // Ambiguous provider reports count in explanation.
    try expectPythonCallUnresolved(&snapshot, "run", "clash", "2 indexed Python modules establish `dup`");
    // Relative import escaping above root reports explicit reason.
    try expectPythonCallUnresolved(&snapshot, "run", "nope", "escapes above the import root");
    // Base-class `REFERENCES` resolves `Sub -> Base`.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = sub.id,
        .target = base.id,
        .resolution = .fact,
    }));
    // Module-level `if __name__ == "__main__": run()` attributes `CALLS` to `file`.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .calls,
        .target = run.id,
        .resolution = .fact,
    }));
}

test "python method calls through a class, a constructed local, self, and cls stay unresolved" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexPythonAt(&analyzer, &graph, "closed.py",
        \\class Box:
        \\    def helper(self):
        \\        pass
        \\    @staticmethod
        \\    def util():
        \\        pass
        \\    @classmethod
        \\    def make(cls):
        \\        cls.util()
        \\    def work(self):
        \\        self.helper()
        \\        self.util()
        \\        Box.make()
        \\        Box.util()
        \\        b = Box()
        \\        b.helper()
        \\    def rebound(self):
        \\        self = None
        \\        self.helper()
        \\
        \\class Base:
        \\    def helper(self):
        \\        pass
        \\
        \\class Child(Base):
        \\    def work(self):
        \\        c = Child()
        \\        c.helper()
        \\        self.helper()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const box_work = snapshot.findDefinition("closed.py", "work").?;
    var box_helper: ?model.Entity = null;
    var box_util: ?model.Entity = null;
    var box_make: ?model.Entity = null;
    var box_rebound: ?model.Entity = null;
    var child_work: ?model.Entity = null;
    var base_helper: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition) continue;
        const ename = e.identity.name orelse continue;
        if (e.identity.container_path.len == 1 and std.mem.eql(u8, e.identity.container_path[0], "Box")) {
            if (std.mem.eql(u8, ename, "helper")) box_helper = e;
            if (std.mem.eql(u8, ename, "util")) box_util = e;
            if (std.mem.eql(u8, ename, "make")) box_make = e;
            if (std.mem.eql(u8, ename, "rebound")) box_rebound = e;
        }
        if (e.identity.container_path.len == 1 and std.mem.eql(u8, e.identity.container_path[0], "Child")) {
            if (std.mem.eql(u8, ename, "work")) child_work = e;
        }
        if (e.identity.container_path.len == 1 and std.mem.eql(u8, e.identity.container_path[0], "Base")) {
            if (std.mem.eql(u8, ename, "helper")) base_helper = e;
        }
    }

    // `Box.make()`, `Box.util()`, and `b = Box(); b.helper()` depend on runtime dispatch.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, box_work, box_make.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, box_work, box_util.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, box_work, box_helper.?));
    // Dynamic `cls.util()` and `self.helper()` stay unresolved (runtime subclass may override in CPython).
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, box_make.?, box_util.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, box_rebound.?, box_helper.?));
    // `c = Child(); c.helper()` does too.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, child_work.?, base_helper.?));
}

test "python method calls through super and diamond hierarchies stay unresolved" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexPythonAt(&analyzer, &graph, "base_mod.py",
        \\class Root:
        \\    def ping(self):
        \\        pass
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "diamond.py",
        \\from base_mod import Root
        \\
        \\class Left(Root):
        \\    def ping(self):
        \\        super().ping()
        \\
        \\class Right(Root):
        \\    def ping(self):
        \\        pass
        \\
        \\class Diamond(Left, Right):
        \\    pass
        \\
        \\def run_diamond():
        \\    d = Diamond()
        \\    d.ping()
        \\    super(Diamond, d).ping()
        \\    super(Left, d).ping()
        \\    super(Right, d).ping()
        \\
        \\class X:
        \\    pass
        \\class Y:
        \\    pass
        \\class A(X, Y):
        \\    pass
        \\class B(Y, X):
        \\    pass
        \\class Bad(A, B):
        \\    pass
        \\
        \\def run_bad():
        \\    Bad.ping()
        \\
        \\class OpenSub(UnknownExternal):
        \\    pass
        \\
        \\def run_open():
        \\    OpenSub.ping()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    var root_ping: ?model.Entity = null;
    var left_ping: ?model.Entity = null;
    var right_ping: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition) continue;
        const ename = e.identity.name orelse continue;
        if (e.identity.container_path.len != 1) continue;
        const cls = e.identity.container_path[0];
        if (std.mem.eql(u8, cls, "Root") and std.mem.eql(u8, ename, "ping")) root_ping = e;
        if (std.mem.eql(u8, cls, "Left") and std.mem.eql(u8, ename, "ping")) left_ping = e;
        if (std.mem.eql(u8, cls, "Right") and std.mem.eql(u8, ename, "ping")) right_ping = e;
    }
    const run_diamond = pythonDefinition(&snapshot, "run_diamond", "function").?;
    const run_bad = pythonDefinition(&snapshot, "run_bad", "function").?;
    const run_open = pythonDefinition(&snapshot, "run_open", "function").?;

    // `Left.ping` -> `super().ping()` stays unresolved (dynamic MRO).
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, left_ping.?, root_ping.?));
    // `d = Diamond()`: neither `d.ping()` nor `super(..., d).ping()` selects a method.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, run_diamond, left_ping.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, run_diamond, right_ping.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, run_diamond, root_ping.?));

    // Inconsistent and open hierarchies give the same reason.
    var bad_calls = snapshot.relationships(.{ .kind = .calls, .source = run_bad.id, .designator = "ping" });
    const bad_call = bad_calls.next().?;
    try testing.expect(!bad_call.resolution.isFact());
    try testing.expect(std.mem.indexOf(u8, bad_call.resolution.unresolved.explanation, "dynamic dispatch") != null);

    var open_calls = snapshot.relationships(.{ .kind = .calls, .source = run_open.id, .designator = "ping" });
    const open_call = open_calls.next().?;
    try testing.expect(!open_call.resolution.isFact());
    try testing.expect(std.mem.indexOf(u8, open_call.resolution.unresolved.explanation, "dynamic dispatch") != null);
}

test "python Level 3 resolves exact constructor calls, type REFERENCES, __init__.py re-exports, __all__, and stdlib decorators" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    _ = try indexPythonAt(&analyzer, &graph, "pkg/impl.py",
        \\from functools import lru_cache
        \\
        \\class Client:
        \\    @lru_cache(maxsize=8)
        \\    def send(self):
        \\        pass
        \\
        \\def secret():
        \\    pass
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "pkg/__init__.py",
        \\from .impl import Client, secret
        \\__all__ = ["Client"]
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "dyn/__init__.py",
        \\__all__ = ["foo"]
        \\__all__.append("bar")
        \\def foo():
        \\    pass
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "consumer.py",
        \\from dataclasses import dataclass
        \\from typing import Optional
        \\from pkg import Client, secret
        \\from dyn import foo
        \\
        \\@dataclass(frozen=True)
        \\class Service:
        \\    client: Client
        \\    def dispatch(self):
        \\        self.client.send()
        \\
        \\def handle(c: Optional[Client], d: Client | None) -> Client:
        \\    c.send()
        \\    d.send()
        \\    local = Client()
        \\    local.send()
        \\    secret()
        \\    foo()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const client_cls = pythonDefinition(&snapshot, "Client", "class").?;
    const service_cls = pythonDefinition(&snapshot, "Service", "class").?;
    const handle_fn = pythonDefinition(&snapshot, "handle", "function").?;
    var client_send: ?model.Entity = null;
    var service_dispatch: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition) continue;
        const ename = e.identity.name orelse continue;
        if (e.identity.container_path.len != 1) continue;
        if (std.mem.eql(u8, e.identity.container_path[0], "Client") and std.mem.eql(u8, ename, "send")) client_send = e;
        if (std.mem.eql(u8, e.identity.container_path[0], "Service") and std.mem.eql(u8, ename, "dispatch")) service_dispatch = e;
    }

    // `self.client.send()`, `c.send()`, `d.send()`, and `local = Client(); local.send()` stay unresolved.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, service_dispatch.?, client_send.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, handle_fn, client_send.?));
    // Type-annotation `REFERENCES`: `Service -> Client` (1) and `handle -> Client` (3: `c`, `d`, return).
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = service_cls.id,
        .target = client_cls.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 3), snapshot.countRelationships(.{
        .kind = .references,
        .source = handle_fn.id,
        .target = client_cls.id,
        .resolution = .fact,
    }));
    // `secret()` is filtered out by static `__all__ = ["Client"]`.
    try expectPythonCallUnresolved(&snapshot, "handle", "secret", "does not export");
    // `foo()` is blocked because `dyn` mutates `__all__` dynamically.
    try expectPythonCallUnresolved(&snapshot, "handle", "foo", "mutates `__all__` dynamically");
}

test "python Level 4 supports .pyi stub precedence, PEP 420 namespaces, TYPE_CHECKING, Protocol/ABC/Generic/TypeAlias, and decorator REFERENCES" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // 1. `.pyi` stub + `.py` implementation: not ambiguous. The stub is type
    //    evidence, and the `.py` definition is the runtime call target.
    _ = try indexPythonAt(&analyzer, &graph, "stubbed/api.py", "def fetch():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "stubbed/api.pyi", "def fetch() -> int: ...\n");

    // 2. PEP 420 implicit namespace package (no `__init__.py` in `ns/`).
    _ = try indexPythonAt(&analyzer, &graph, "ns/a.py",
        \\from typing import Protocol, Generic, TypeVar
        \\T = TypeVar("T")
        \\class Store(Protocol):
        \\    def save(self):
        \\        pass
        \\class Box(Generic[T]):
        \\    def open(self):
        \\        pass
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "ns/b.py",
        \\from typing import TYPE_CHECKING, TypeAlias
        \\from abc import ABC
        \\from stubbed.api import fetch
        \\
        \\if TYPE_CHECKING:
        \\    from .a import Store, Box
        \\
        \\MyBox: TypeAlias = Box
        \\type StoreAlias = Store
        \\
        \\def wrap(fn):
        \\    return fn
        \\
        \\class Impl(ABC):
        \\    def run(self, b: MyBox[int], s: StoreAlias):
        \\        b.open()
        \\        s.save()
        \\        fetch()
        \\        Store()
        \\
        \\@wrap
        \\def decorated_fn():
        \\    pass
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const stub_fetch = snapshot.findDefinition("stubbed/api.pyi", "fetch").?;
    const impl_fetch = snapshot.findDefinition("stubbed/api.py", "fetch").?;
    const wrap_fn = pythonDefinition(&snapshot, "wrap", "function").?;
    const decorated_fn = pythonDefinition(&snapshot, "decorated_fn", "function").?;
    const box_cls = pythonDefinition(&snapshot, "Box", "class").?;
    const store_cls = pythonDefinition(&snapshot, "Store", "class").?;

    var impl_run: ?model.Entity = null;
    var box_open: ?model.Entity = null;
    var store_save: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition) continue;
        const ename = e.identity.name orelse continue;
        if (e.identity.container_path.len != 1) continue;
        if (std.mem.eql(u8, e.identity.container_path[0], "Impl") and std.mem.eql(u8, ename, "run")) impl_run = e;
        if (std.mem.eql(u8, e.identity.container_path[0], "Box") and std.mem.eql(u8, ename, "open")) box_open = e;
        if (std.mem.eql(u8, e.identity.container_path[0], "Store") and std.mem.eql(u8, ename, "save")) store_save = e;
    }

    // `fetch()` -> `stubbed/api.py::fetch`, the definition CPython executes.
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, impl_run.?, impl_fetch));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, impl_run.?, stub_fetch));
    // Annotated parameter calls `b.open()` and `s.save()` stay unresolved (subclass may override in CPython).
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, impl_run.?, box_open.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, impl_run.?, store_save.?));
    // Runtime call `Store()` is rejected because `Store` is imported only under `if TYPE_CHECKING:`.
    var tc_calls = snapshot.relationships(.{ .kind = .calls, .source = impl_run.?.id, .designator = "Store" });
    const tc_call = tc_calls.next().?;
    try testing.expect(!tc_call.resolution.isFact());
    try testing.expect(std.mem.indexOf(u8, tc_call.resolution.unresolved.explanation, "TYPE_CHECKING") != null);

    // Type-annotation `REFERENCES` resolved through `TypeAlias` (`impl_run -> Box` and `impl_run -> Store`).
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = impl_run.?.id,
        .target = box_cls.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = impl_run.?.id,
        .target = store_cls.id,
        .resolution = .fact,
    }));

    // Decorator `REFERENCES`: `@wrap` on `decorated_fn` emits `decorated_fn REFERENCES wrap`.
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = decorated_fn.id,
        .target = wrap_fn.id,
        .resolution = .fact,
    }));
}

test "python P1 soundness regressions: duplicate re-exports, MRO overrides, super receiver, TYPE_CHECKING else, ctor shadowing, custom Optional, generic base" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // Finding 3: duplicate re-export (`from .first import ping; from .second import ping`).
    _ = try indexPythonAt(&analyzer, &graph, "reexp/first.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "reexp/second.py", "def ping():\n    return 2\n");
    _ = try indexPythonAt(&analyzer, &graph, "reexp/__init__.py",
        \\from .first import ping
        \\from .second import ping
        \\
    );

    // Finding 6: `TYPE_CHECKING` `else:` branch rebinds `ping`.
    _ = try indexPythonAt(&analyzer, &graph, "tc_origin.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "tc_repl.py", "def ping():\n    return 2\n");

    _ = try indexPythonAt(&analyzer, &graph, "regressions.py",
        \\from dataclasses import dataclass
        \\from typing import TYPE_CHECKING, final
        \\from reexp import ping as dup_ping
        \\from tc_origin import ping as tc_ping
        \\
        \\if TYPE_CHECKING:
        \\    pass
        \\else:
        \\    from tc_repl import ping as tc_ping
        \\
        \\def replacement():
        \\    pass
        \\
        \\class Base:
        \\    def __init__(self):
        \\        pass
        \\    def pick(self):
        \\        pass
        \\
        \\class AttrOverride(Base):
        \\    pick = replacement
        \\    def call_pick(self):
        \\        self.pick()
        \\
        \\class InstOverride(Base):
        \\    def __init__(self):
        \\        self.pick = replacement
        \\    def call_pick(self):
        \\        self.pick()
        \\
        \\@dataclass
        \\class DataChild(Base):
        \\    x: int = 0
        \\    def call_init(self):
        \\        DataChild.__init__(self)
        \\
        \\@final
        \\class SuperCheck(Base):
        \\    def call_other(self, other):
        \\        super(SuperCheck, other).pick()
        \\
        \\class Factory:
        \\    def pick(self):
        \\        pass
        \\
        \\def shadowed_ctor(Factory):
        \\    obj = Factory()
        \\    obj.pick()
        \\
        \\class Item:
        \\    def ping(self):
        \\        pass
        \\
        \\class Optional:
        \\    def __class_getitem__(cls, t):
        \\        return cls
        \\
        \\def custom_opt(x: Optional[Item]):
        \\    x.ping()
        \\
        \\class Template:
        \\    def __class_getitem__(cls, t):
        \\        return Base
        \\    def pick(self):
        \\        pass
        \\
        \\class ParamBaseChild(Template[int]):
        \\    def call_pick(self):
        \\        self.pick()
        \\
        \\def check_imports():
        \\    dup_ping()
        \\    tc_ping()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const base_pick = blk: {
        for (snapshot.entities) |e| {
            if (e.kind == .definition and e.identity.container_path.len == 1 and
                std.mem.eql(u8, e.identity.container_path[0], "Base") and
                std.mem.eql(u8, e.identity.name orelse "", "pick")) break :blk e;
        }
        unreachable;
    };
    const base_init = blk: {
        for (snapshot.entities) |e| {
            if (e.kind == .definition and e.identity.container_path.len == 1 and
                std.mem.eql(u8, e.identity.container_path[0], "Base") and
                std.mem.eql(u8, e.identity.name orelse "", "__init__")) break :blk e;
        }
        unreachable;
    };
    const factory_pick = blk: {
        for (snapshot.entities) |e| {
            if (e.kind == .definition and e.identity.container_path.len == 1 and
                std.mem.eql(u8, e.identity.container_path[0], "Factory") and
                std.mem.eql(u8, e.identity.name orelse "", "pick")) break :blk e;
        }
        unreachable;
    };
    const item_ping = blk: {
        for (snapshot.entities) |e| {
            if (e.kind == .definition and e.identity.container_path.len == 1 and
                std.mem.eql(u8, e.identity.container_path[0], "Item") and
                std.mem.eql(u8, e.identity.name orelse "", "ping")) break :blk e;
        }
        unreachable;
    };
    const template_pick = blk: {
        for (snapshot.entities) |e| {
            if (e.kind == .definition and e.identity.container_path.len == 1 and
                std.mem.eql(u8, e.identity.container_path[0], "Template") and
                std.mem.eql(u8, e.identity.name orelse "", "pick")) break :blk e;
        }
        unreachable;
    };

    // Finding 3: duplicate re-export does NOT falsely resolve to `first.ping`.
    try expectPythonCallUnresolved(&snapshot, "check_imports", "dup_ping", "does not export");
    // Finding 6: `TYPE_CHECKING` `else:` rebinding does NOT falsely resolve to `tc_origin.ping`.
    try expectPythonCallUnresolved(&snapshot, "check_imports", "tc_ping", "more than once");

    // Finding 4: class-body override, `self.pick = ...`, and `@dataclass` `__init__` do NOT resolve to `Base`.
    for (snapshot.entities) |e| {
        if (e.kind != .definition or e.identity.container_path.len != 1) continue;
        const cls = e.identity.container_path[0];
        const ename = e.identity.name orelse continue;
        if (std.mem.eql(u8, cls, "AttrOverride") and std.mem.eql(u8, ename, "call_pick")) {
            try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, e, base_pick));
        }
        if (std.mem.eql(u8, cls, "InstOverride") and std.mem.eql(u8, ename, "call_pick")) {
            try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, e, base_pick));
        }
        if (std.mem.eql(u8, cls, "DataChild") and std.mem.eql(u8, ename, "call_init")) {
            try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, e, base_init));
        }
        // Finding 5: `super(SuperCheck, other).pick()` does NOT ignore `other`.
        if (std.mem.eql(u8, cls, "SuperCheck") and std.mem.eql(u8, ename, "call_other")) {
            try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, e, base_pick));
        }
        // Finding 8: `ParamBaseChild(Template[int])` does NOT resolve `self.pick()` to `Template.pick`.
        if (std.mem.eql(u8, cls, "ParamBaseChild") and std.mem.eql(u8, ename, "call_pick")) {
            try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, e, template_pick));
        }
    }

    // Finding 7: `def shadowed_ctor(Factory): obj = Factory(); obj.pick()` stays unresolved.
    const shadowed_fn = pythonDefinition(&snapshot, "shadowed_ctor", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, shadowed_fn, factory_pick));

    // Finding 8: custom `Optional[Item]` is NOT unwrapped to `Item`.
    const custom_opt_fn = pythonDefinition(&snapshot, "custom_opt", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, custom_opt_fn, item_ping));
}

test "python round-2 regressions: staticmethod/final super, dynamic dispatch, __getattribute__, pkg attr vs submodule, elif False, same-file generic field, and OOM" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // P1-4: package attribute `sub = Other()` in `pkg/__init__.py` shadows `pkg/sub.py`.
    _ = try indexPythonAt(&analyzer, &graph, "pkg/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "pkg/__init__.py",
        \\class Other:
        \\    def ping(self):
        \\        return 2
        \\sub = Other()
        \\
    );
    // P1-5: inactive `elif False:` after `if TYPE_CHECKING:`.
    _ = try indexPythonAt(&analyzer, &graph, "prov.py", "def ping():\n    return 1\n");

    _ = try indexPythonAt(&analyzer, &graph, "round2.py",
        \\from typing import TYPE_CHECKING, Generic, TypeVar, final
        \\from pkg import sub
        \\
        \\if TYPE_CHECKING:
        \\    pass
        \\elif False:
        \\    from prov import ping as elif_ping
        \\
        \\class Anchor:
        \\    pass
        \\class Left:
        \\    def pick(self):
        \\        return 1
        \\@final
        \\class Owner(Anchor, Left):
        \\    @staticmethod
        \\    def static_super(receiver):
        \\        super(Anchor, receiver).pick()
        \\    def final_super(self):
        \\        super().pick()
        \\
        \\class Base:
        \\    def pick(self):
        \\        return 1
        \\    def run_self(self):
        \\        self.pick()
        \\class Sub(Base):
        \\    def pick(self):
        \\        return 2
        \\
        \\def call_param(p: Base):
        \\    p.pick()
        \\
        \\class Intercepted:
        \\    def __getattribute__(self, name):
        \\        return lambda: 99
        \\    def pick(self):
        \\        return 1
        \\
        \\def call_intercepted():
        \\    b = Intercepted()
        \\    b.pick()
        \\
        \\def call_pkg_and_elif():
        \\    sub.ping()
        \\    elif_ping()
        \\
        \\T = TypeVar("T")
        \\class LocalBox(Generic[T]):
        \\    def open(self):
        \\        pass
        \\class Holder:
        \\    field: LocalBox[int]
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    var left_pick: ?model.Entity = null;
    var owner_static: ?model.Entity = null;
    var owner_final: ?model.Entity = null;
    var base_pick: ?model.Entity = null;
    var base_run_self: ?model.Entity = null;
    var intercepted_pick: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition or e.identity.container_path.len != 1) continue;
        const cls = e.identity.container_path[0];
        const ename = e.identity.name orelse continue;
        if (std.mem.eql(u8, cls, "Left") and std.mem.eql(u8, ename, "pick")) left_pick = e;
        if (std.mem.eql(u8, cls, "Owner") and std.mem.eql(u8, ename, "static_super")) owner_static = e;
        if (std.mem.eql(u8, cls, "Owner") and std.mem.eql(u8, ename, "final_super")) owner_final = e;
        if (std.mem.eql(u8, cls, "Base") and std.mem.eql(u8, ename, "pick")) base_pick = e;
        if (std.mem.eql(u8, cls, "Base") and std.mem.eql(u8, ename, "run_self")) base_run_self = e;
        if (std.mem.eql(u8, cls, "Intercepted") and std.mem.eql(u8, ename, "pick")) intercepted_pick = e;
    }

    // P1-1: neither `@final` `staticmethod` `super(Anchor, receiver)` nor `@final` `super()` resolves as fact.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, owner_static.?, left_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, owner_final.?, left_pick.?));

    // P1-2: `call_param(p: Base)` keeps `REFERENCES` to `Base`, but `p.pick()` and `Base.run_self` `self.pick()` stay unresolved.
    const base_cls = pythonDefinition(&snapshot, "Base", "class").?;
    const call_param = pythonDefinition(&snapshot, "call_param", "function").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = call_param.id,
        .target = base_cls.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_param, base_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, base_run_self.?, base_pick.?));

    // P1-3: `__getattribute__` blocks `b = Intercepted(); b.pick()`.
    const call_intercepted = pythonDefinition(&snapshot, "call_intercepted", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_intercepted, intercepted_pick.?));
    try expectPythonCallUnresolved(&snapshot, "call_intercepted", "pick", "dynamic dispatch");

    // P1-4: `from pkg import sub; sub.ping()` stays unresolved (not `pkg/sub.py::ping`).
    const sub_ping = snapshot.findDefinition("pkg/sub.py", "ping").?;
    const call_pkg_and_elif = pythonDefinition(&snapshot, "call_pkg_and_elif", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_pkg_and_elif, sub_ping));
    try expectPythonCallUnresolved(&snapshot, "call_pkg_and_elif", "ping", "shadowing any same-named submodule");

    // P1-5: `elif False: from prov import ping as elif_ping` stays unresolved (not `prov.py::ping`).
    const prov_ping = snapshot.findDefinition("prov.py", "ping").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_pkg_and_elif, prov_ping));
    try expectPythonCallUnresolved(&snapshot, "call_pkg_and_elif", "elif_ping", "not a covered definition");

    // P2-2: same-file generic field `field: LocalBox[int]` emits `Holder REFERENCES LocalBox`!
    const holder_cls = pythonDefinition(&snapshot, "Holder", "class").?;
    const local_box_cls = pythonDefinition(&snapshot, "LocalBox", "class").?;
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = holder_cls.id,
        .target = local_box_cls.id,
        .resolution = .fact,
    }));
}

test "python identifiers that NFKC may change are recognized" {
    for ([_][]const u8{ "", "ping", "_C__f", "caf\u{e9}", "\u{434}\u{435}\u{43b}\u{43e}", "\u{8bf4}\u{660e}", "\u{ac00}", "\u{3b1}_1" }) |name| {
        try testing.expect(python_identifiers.keepsSpelling(name));
    }
    const changeable = [_][]const u8{
        "\u{212a}", "\u{b5}", "\u{fb01}le", "\u{ff21}", "\u{1d431}", "\u{17f}elf", "\u{2c7c}", // compatibility forms
        "e\u{301}", "x\u{302}\u{323}", "\u{1100}\u{1161}", // sequences that compose or reorder
        "\xe2\x84", "\xff", // not UTF-8
    };
    for (changeable) |name| try testing.expect(!python_identifiers.keepsSpelling(name));
}

fn pythonOomProbe(allocator: std.mem.Allocator, input: contract.FrontendInput, tree: ts.Tree) !void {
    var surf = try python.extractModuleSurface(allocator, tree.root(), input.unit.bytes, input.unit.path);
    defer surf.deinit(allocator);
    const refs = try python.referencedModules(allocator, tree.root(), input.unit.bytes, input.unit.path);
    defer {
        for (refs) |r| allocator.free(r);
        allocator.free(refs);
    }
    var builder = contract.BatchBuilder.init(allocator, input.unit.id, python.capabilities);
    defer builder.deinit();
    try python.analyze(&builder, input, tree, .{});
}

test "python P2-1: allocation failure during class member indexing has no double-free or leak" {
    const src =
        \\from dataclasses import dataclass
        \\from pkg import helper
        \\import deep.sub
        \\from typing import Optional, TypeAlias
        \\Maybe: TypeAlias = Optional[Widget]
        \\__all__ = ["Widget"]
        \\@dataclass
        \\class Widget:
        \\    flag = True
        \\    def __init__(self):
        \\        for alias in (self,):
        \\            alias.item = 1
        \\        match self:
        \\            case cur:
        \\                _ = vars(cur).get("item")
        \\    def work(self):
        \\        return self.item
        \\
        \\class Plain:
        \\    def __init__(self):
        \\        self.v = self.w
        \\    def pick(self):
        \\        return self.v
        \\
        \\def wrapped(x: Widget | None, y: Maybe):
        \\    deep.f()
        \\
        \\def run():
        \\    w = Widget()
        \\    w.work()
        \\    p = Plain()
        \\    p.a = 1
        \\    p.pick()
        \\    f = lambda: print(p, p.pick)
        \\    for _i in (1, 2):
        \\        super(Plain, p).pick()
        \\    return f
        \\
        \\print(Widget, helper.Other)
        \\
    ;
    const input: contract.FrontendInput = .{ .unit = .{
        .id = @fromBackingInt(@intCast(1)),
        .path = "oom.py",
        .language = .python,
        .bytes = src,
    } };
    var parser = try ts.Parser.init(.python);
    defer parser.deinit();
    var tree = try parser.parse(src, null);
    defer tree.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, pythonOomProbe, .{ input, tree });
}

test "python round-3 regressions: ctor assignment ordering, submodule fallback, self alias/dynamic writes, and class-form super" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // P1-2a: package defining `__getattr__` intercepts `from pkg_ga import sub`.
    _ = try indexPythonAt(&analyzer, &graph, "pkg_ga/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "pkg_ga/__init__.py",
        \\def __getattr__(name):
        \\    return object()
        \\
    );

    // P1-2b: companion `pkg_stub/__init__.py` binds `sub = Other()` behind empty `pkg_stub/__init__.pyi`.
    _ = try indexPythonAt(&analyzer, &graph, "pkg_stub/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "pkg_stub/__init__.pyi", "");
    _ = try indexPythonAt(&analyzer, &graph, "pkg_stub/__init__.py",
        \\class Other:
        \\    def ping(self):
        \\        return 2
        \\sub = Other()
        \\
    );

    // P1-2c: non-package module `plain_mod.py` cannot fall back to `plain_mod/sub.py`.
    _ = try indexPythonAt(&analyzer, &graph, "plain_mod/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "plain_mod.py", "VALUE = 1\n");

    // P2-2 positive control: `from . import sub` in `pkg_exp/__init__.py` permits submodule fallback.
    _ = try indexPythonAt(&analyzer, &graph, "pkg_exp/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "pkg_exp/__init__.py", "from . import sub\n");

    // P2-2 counterexample: `from . import sub` later overwritten by `sub = 1` blocks fallback.
    _ = try indexPythonAt(&analyzer, &graph, "pkg_exp_shadow/sub.py", "def ping():\n    return 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "pkg_exp_shadow/__init__.py", "from . import sub\nsub = 1\n");

    _ = try indexPythonAt(&analyzer, &graph, "round3.py",
        \\from pkg_ga import sub as ga_sub
        \\from pkg_stub import sub as stub_sub
        \\from plain_mod import sub as pm_sub
        \\from pkg_exp import sub as exp_sub
        \\from pkg_exp_shadow import sub as es_sub
        \\
        \\class Anchor:
        \\    pass
        \\class Left:
        \\    def pick(self):
        \\        return 1
        \\class First(Anchor, Left):
        \\    def pick(self):
        \\        return 2
        \\
        \\def probe_super_param(x):
        \\    r = super(Anchor, x).pick()
        \\    x = First()
        \\    return r
        \\
        \\def probe_call_param(x):
        \\    r = x.pick()
        \\    x = First()
        \\    return r
        \\
        \\def probe_before_assign():
        \\    r = x.pick()
        \\    x = First()
        \\    return r
        \\
        \\def probe_after_assign():
        \\    x = First()
        \\    a = x.pick()
        \\    b = super(Anchor, x).pick()
        \\    return (a, b)
        \\
        \\def probe_super_class_with_arg():
        \\    return super(Anchor, First).pick(First())
        \\
        \\def probe_super_class_no_arg():
        \\    return super(Anchor, First).pick()
        \\
        \\class Aliased:
        \\    def __init__(self):
        \\        alias = self
        \\        alias.pick = lambda: 99
        \\    def pick(self):
        \\        return 1
        \\    def keep(self):
        \\        return 2
        \\
        \\class DynamicSetattr:
        \\    def __init__(self, name):
        \\        setattr(self, name, lambda: 99)
        \\    def keep(self):
        \\        return 2
        \\
        \\class DynamicDict:
        \\    def __init__(self):
        \\        alias = self
        \\        alias.__dict__["pick"] = lambda: 99
        \\    def keep(self):
        \\        return 2
        \\
        \\def call_aliased():
        \\    a = Aliased()
        \\    a.pick()
        \\    a.keep()
        \\
        \\def call_dynamic_setattr():
        \\    d = DynamicSetattr("pick")
        \\    d.keep()
        \\
        \\def call_dynamic_dict():
        \\    dd = DynamicDict()
        \\    dd.keep()
        \\
        \\def call_ga():
        \\    ga_sub.ping()
        \\
        \\def call_stub():
        \\    stub_sub.ping()
        \\
        \\def call_plain_mod():
        \\    pm_sub.ping()
        \\
        \\def call_exp():
        \\    exp_sub.ping()
        \\
        \\def call_exp_shadow():
        \\    es_sub.ping()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    var left_pick: ?model.Entity = null;
    var first_pick: ?model.Entity = null;
    var aliased_pick: ?model.Entity = null;
    var aliased_keep: ?model.Entity = null;
    var dyn_setattr_keep: ?model.Entity = null;
    var dyn_dict_keep: ?model.Entity = null;
    for (snapshot.entities) |e| {
        if (e.kind != .definition or e.identity.container_path.len != 1) continue;
        const cls = e.identity.container_path[0];
        const ename = e.identity.name orelse continue;
        if (std.mem.eql(u8, cls, "Left") and std.mem.eql(u8, ename, "pick")) left_pick = e;
        if (std.mem.eql(u8, cls, "First") and std.mem.eql(u8, ename, "pick")) first_pick = e;
        if (std.mem.eql(u8, cls, "Aliased") and std.mem.eql(u8, ename, "pick")) aliased_pick = e;
        if (std.mem.eql(u8, cls, "Aliased") and std.mem.eql(u8, ename, "keep")) aliased_keep = e;
        if (std.mem.eql(u8, cls, "DynamicSetattr") and std.mem.eql(u8, ename, "keep")) dyn_setattr_keep = e;
        if (std.mem.eql(u8, cls, "DynamicDict") and std.mem.eql(u8, ename, "keep")) dyn_dict_keep = e;
    }

    // P1-1: parameter or pre-assignment use must NOT resolve using a later `x = First()`.
    const probe_super_param = pythonDefinition(&snapshot, "probe_super_param", "function").?;
    const probe_call_param = pythonDefinition(&snapshot, "probe_call_param", "function").?;
    const probe_before_assign = pythonDefinition(&snapshot, "probe_before_assign", "function").?;
    const probe_after_assign = pythonDefinition(&snapshot, "probe_after_assign", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_super_param, left_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_call_param, first_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_before_assign, first_pick.?));
    // A call after `x = First()` is dynamic dispatch too.
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_after_assign, first_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_after_assign, left_pick.?));

    // Both class forms of two-argument `super` stay unresolved.
    const probe_super_with_arg = pythonDefinition(&snapshot, "probe_super_class_with_arg", "function").?;
    const probe_super_no_arg = pythonDefinition(&snapshot, "probe_super_class_no_arg", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_super_with_arg, left_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_super_no_arg, left_pick.?));
    try expectPythonCallUnresolved(&snapshot, "probe_super_class_no_arg", "pick", "dynamic dispatch");

    // P1-3: aliases of `self`, `setattr`, and `__dict__` writes never give a method fact.
    const call_aliased = pythonDefinition(&snapshot, "call_aliased", "function").?;
    const call_dyn_setattr = pythonDefinition(&snapshot, "call_dynamic_setattr", "function").?;
    const call_dyn_dict = pythonDefinition(&snapshot, "call_dynamic_dict", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_aliased, aliased_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_aliased, aliased_keep.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_dyn_setattr, dyn_setattr_keep.?));
    try expectPythonCallUnresolved(&snapshot, "call_dynamic_setattr", "keep", "dynamic dispatch");
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_dyn_dict, dyn_dict_keep.?));
    try expectPythonCallUnresolved(&snapshot, "call_dynamic_dict", "keep", "dynamic dispatch");

    // P1-2 & P2-2: submodule fallback soundness + `from . import sub` support.
    const ga_ping = snapshot.findDefinition("pkg_ga/sub.py", "ping").?;
    const stub_ping = snapshot.findDefinition("pkg_stub/sub.py", "ping").?;
    const pm_ping = snapshot.findDefinition("plain_mod/sub.py", "ping").?;
    const exp_ping = snapshot.findDefinition("pkg_exp/sub.py", "ping").?;
    const es_ping = snapshot.findDefinition("pkg_exp_shadow/sub.py", "ping").?;

    const call_ga = pythonDefinition(&snapshot, "call_ga", "function").?;
    const call_stub = pythonDefinition(&snapshot, "call_stub", "function").?;
    const call_plain_mod = pythonDefinition(&snapshot, "call_plain_mod", "function").?;
    const call_exp = pythonDefinition(&snapshot, "call_exp", "function").?;
    const call_exp_shadow = pythonDefinition(&snapshot, "call_exp_shadow", "function").?;

    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_ga, ga_ping));
    try expectPythonCallUnresolved(&snapshot, "call_ga", "ping", "__getattr__");
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_stub, stub_ping));
    try expectPythonCallUnresolved(&snapshot, "call_stub", "ping", "shadowing any same-named submodule");
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_plain_mod, pm_ping));
    try expectPythonCallUnresolved(&snapshot, "call_plain_mod", "ping", "not a package");
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, call_exp, exp_ping));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_exp_shadow, es_ping));
}

fn pythonAspectsOomProbe(
    allocator: std.mem.Allocator,
    graph: *core.Graph,
    modules: *const python_modules.Modules,
    unit: model.SourceUnitId,
) !void {
    var list: std.ArrayList(python_modules.Aspect) = .empty;
    defer {
        python_modules.freeAspects(allocator, &list);
        list.deinit(allocator);
    }
    try python_modules.aspectsOf(graph, modules, unit, allocator, &list);
}

test "python round-3 P2-1: allocation failure in python_modules.aspectsOf has no leaks" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try graph.addSourceUnit("pkg/__init__.py", .python,
        \\from . import sub
        \\from .other import helper
        \\__all__ = ["sub", "helper", "Widget"]
        \\TAG = 1
        \\class Widget:
        \\    def __init__(self):
        \\        setattr(self, "x", 1)
        \\    def run(self):
        \\        return 1
        \\
    );
    try testing.expect((try analyzer.indexUnit(&graph, unit)).applied);

    try testing.checkAllAllocationFailures(
        testing.allocator,
        pythonAspectsOomProbe,
        .{ &graph, &analyzer.python_modules, unit },
    );
}

fn pythonSurfaceOomProbe(allocator: std.mem.Allocator, graph: *core.Graph, unit: model.SourceUnitId, member: model.SourceUnitId) !void {
    var modules = python_modules.Modules.init(allocator);
    defer modules.deinit();
    try modules.note(graph, member);
    const names = try allocator.alloc([]const u8, 1);
    names[0] = allocator.dupe(u8, "sub") catch |err| {
        allocator.free(names);
        return err;
    };
    try modules.noteSurface(graph, unit, .{ .bound_names = names });
    const contested = modules.surfaces.getPtr(unit).?.contested;
    try testing.expectEqual(@as(usize, 1), contested.len);
    try testing.expectEqualStrings("sub", contested[0]);
}

test "python allocation failure while noting a contested package name has no leaks" {
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("pkg/__init__.py", .python, "def sub():\n    pass\n");
    const member = try graph.addSourceUnit("pkg/sub/deep.py", .python, "x = 1\n");
    try testing.checkAllAllocationFailures(testing.allocator, pythonSurfaceOomProbe, .{ &graph, unit, member });
}

test "python round-4 regressions: __class__ super, stub class vs runtime, ancestor module, for/match aliases, and unrelated setattr/read-only vars" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // P1-2: stub exports `class sub`, while companion runtime binds `sub = Other()`.
    _ = try indexPythonAt(&analyzer, &graph, "stub_cls_pkg/__init__.pyi",
        \\class sub:
        \\    @staticmethod
        \\    def ping() -> int: ...
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "stub_cls_pkg/__init__.py",
        \\class Other:
        \\    def ping(self):
        \\        return 2
        \\sub = Other()
        \\
    );
    // P1-2 positive control: companion runtime confirms matching `class sub`.
    _ = try indexPythonAt(&analyzer, &graph, "stub_ok_pkg/__init__.pyi",
        \\class sub:
        \\    @staticmethod
        \\    def ping() -> int: ...
        \\
    );
    _ = try indexPythonAt(&analyzer, &graph, "stub_ok_pkg/__init__.py",
        \\class sub:
        \\    @staticmethod
        \\    def ping():
        \\        return 1
        \\
    );

    // P1-3: ordinary `anc.py` blocks nested package `anc.nested.sub`.
    _ = try indexPythonAt(&analyzer, &graph, "anc.py", "X = 1\n");
    _ = try indexPythonAt(&analyzer, &graph, "anc/nested/__init__.py", "");
    _ = try indexPythonAt(&analyzer, &graph, "anc/nested/sub.py", "def ping():\n    return 1\n");

    // P1-3 positive control: real package hierarchy `ok_pkg.nested.sub`.
    _ = try indexPythonAt(&analyzer, &graph, "ok_pkg/__init__.py", "");
    _ = try indexPythonAt(&analyzer, &graph, "ok_pkg/nested/__init__.py", "");
    _ = try indexPythonAt(&analyzer, &graph, "ok_pkg/nested/sub.py", "def ping():\n    return 1\n");

    _ = try indexPythonAt(&analyzer, &graph, "round4.py",
        \\from stub_cls_pkg import sub as bad_stub_sub
        \\from stub_ok_pkg import sub as ok_stub_sub
        \\from anc.nested import sub as anc_sub
        \\from anc.nested.sub import ping as anc_ping
        \\import anc.nested.sub
        \\from ok_pkg.nested import sub as ok_sub
        \\
        \\def other():
        \\    return 99
        \\
        \\class Anchor:
        \\    pass
        \\class Left:
        \\    def pick(self):
        \\        return 1
        \\class Right:
        \\    def pick(self):
        \\        return 2
        \\class Second(Anchor, Right):
        \\    pass
        \\class MutatingFirst(Anchor, Left):
        \\    def __init__(self):
        \\        self.__class__ = Second
        \\    def pick(self):
        \\        return 3
        \\class CleanFirst(Anchor, Left):
        \\    def pick(self):
        \\        return 4
        \\
        \\def probe_mutating_super():
        \\    x = MutatingFirst()
        \\    a = x.pick()
        \\    b = super(Anchor, x).pick()
        \\    return (a, b)
        \\
        \\def probe_caller_mutates_class():
        \\    x = CleanFirst()
        \\    x.__class__ = Second
        \\    return super(Anchor, x).pick()
        \\
        \\def probe_clean_super():
        \\    x = CleanFirst()
        \\    a = x.pick()
        \\    b = super(Anchor, x).pick()
        \\    return (a, b)
        \\
        \\def probe_stub_mismatch(v: bad_stub_sub):
        \\    bad_stub_sub.ping()
        \\
        \\def probe_stub_match():
        \\    ok_stub_sub.ping()
        \\
        \\def probe_blocked_ancestors():
        \\    anc_sub.ping()
        \\    anc_ping()
        \\    anc.nested.sub.ping()
        \\
        \\def probe_ok_nested():
        \\    ok_sub.ping()
        \\
        \\class ForAliased:
        \\    def __init__(self):
        \\        for alias in (self,):
        \\            alias.pick = other
        \\    def pick(self):
        \\        return 1
        \\    def keep(self):
        \\        return 2
        \\
        \\class MatchAliased:
        \\    def __init__(self):
        \\        match self:
        \\            case alias:
        \\                alias.pick = other
        \\    def pick(self):
        \\        return 1
        \\    def keep(self):
        \\        return 2
        \\
        \\class MatchClassAliased:
        \\    def __init__(self):
        \\        match self:
        \\            case MatchClassAliased() as alias:
        \\                alias.pick = other
        \\    def pick(self):
        \\        return 1
        \\    def keep(self):
        \\        return 2
        \\
        \\class Target:
        \\    pass
        \\
        \\class UnrelatedSetattr:
        \\    def __init__(self):
        \\        target = Target()
        \\        setattr(target, "seen", True)
        \\    def pick(self):
        \\        return 1
        \\
        \\class ReadOnlyVars:
        \\    def __init__(self):
        \\        _ = vars(self).get("seen")
        \\        _ = self.__dict__.get("seen")
        \\    def pick(self):
        \\        return 1
        \\
        \\class EscapedVars:
        \\    def __init__(self):
        \\        d = vars(self)
        \\        d["pick"] = other
        \\    def pick(self):
        \\        return 1
        \\
        \\class MutatedVars:
        \\    def __init__(self):
        \\        vars(self).update({"pick": other})
        \\    def pick(self):
        \\        return 1
        \\
        \\class StaticSetattrSelf:
        \\    def __init__(self):
        \\        setattr(self, "pick", other)
        \\    def pick(self):
        \\        return 1
        \\    def keep(self):
        \\        return 2
        \\
        \\def call_for_alias():
        \\    a = ForAliased()
        \\    a.pick()
        \\    a.keep()
        \\
        \\def call_match_alias():
        \\    a = MatchAliased()
        \\    a.pick()
        \\    a.keep()
        \\
        \\def call_match_class_alias():
        \\    a = MatchClassAliased()
        \\    a.pick()
        \\    a.keep()
        \\
        \\def call_unrelated_setattr():
        \\    u = UnrelatedSetattr()
        \\    u.pick()
        \\
        \\def call_readonly_vars():
        \\    r = ReadOnlyVars()
        \\    r.pick()
        \\
        \\def call_escaped_vars():
        \\    e = EscapedVars()
        \\    e.pick()
        \\
        \\def call_mutated_vars():
        \\    m = MutatedVars()
        \\    m.pick()
        \\
        \\def call_static_setattr_self():
        \\    s = StaticSetattrSelf()
        \\    s.pick()
        \\    s.keep()
        \\
    );

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    var left_pick: ?model.Entity = null;
    var mut_pick: ?model.Entity = null;
    var clean_pick: ?model.Entity = null;
    var for_pick: ?model.Entity = null;
    var for_keep: ?model.Entity = null;
    var match_pick: ?model.Entity = null;
    var match_keep: ?model.Entity = null;
    var match_cls_pick: ?model.Entity = null;
    var match_cls_keep: ?model.Entity = null;
    var unrel_pick: ?model.Entity = null;
    var ro_vars_pick: ?model.Entity = null;
    var esc_vars_pick: ?model.Entity = null;
    var mut_vars_pick: ?model.Entity = null;
    var stat_self_pick: ?model.Entity = null;
    var stat_self_keep: ?model.Entity = null;
    var bad_stub_ping: ?model.Entity = null;
    var ok_runtime_ping: ?model.Entity = null;

    for (snapshot.entities) |e| {
        if (e.kind != .definition or e.identity.container_path.len != 1) continue;
        const cls = e.identity.container_path[0];
        const ename = e.identity.name orelse continue;
        const path = switch (e.identity.scope) {
            .unit => |uid| if (snapshot.unit(uid)) |u| u.path else "",
            else => "",
        };
        if (std.mem.eql(u8, cls, "Left") and std.mem.eql(u8, ename, "pick")) left_pick = e;
        if (std.mem.eql(u8, cls, "MutatingFirst") and std.mem.eql(u8, ename, "pick")) mut_pick = e;
        if (std.mem.eql(u8, cls, "CleanFirst") and std.mem.eql(u8, ename, "pick")) clean_pick = e;
        if (std.mem.eql(u8, cls, "ForAliased") and std.mem.eql(u8, ename, "pick")) for_pick = e;
        if (std.mem.eql(u8, cls, "ForAliased") and std.mem.eql(u8, ename, "keep")) for_keep = e;
        if (std.mem.eql(u8, cls, "MatchAliased") and std.mem.eql(u8, ename, "pick")) match_pick = e;
        if (std.mem.eql(u8, cls, "MatchAliased") and std.mem.eql(u8, ename, "keep")) match_keep = e;
        if (std.mem.eql(u8, cls, "MatchClassAliased") and std.mem.eql(u8, ename, "pick")) match_cls_pick = e;
        if (std.mem.eql(u8, cls, "MatchClassAliased") and std.mem.eql(u8, ename, "keep")) match_cls_keep = e;
        if (std.mem.eql(u8, cls, "UnrelatedSetattr") and std.mem.eql(u8, ename, "pick")) unrel_pick = e;
        if (std.mem.eql(u8, cls, "ReadOnlyVars") and std.mem.eql(u8, ename, "pick")) ro_vars_pick = e;
        if (std.mem.eql(u8, cls, "EscapedVars") and std.mem.eql(u8, ename, "pick")) esc_vars_pick = e;
        if (std.mem.eql(u8, cls, "MutatedVars") and std.mem.eql(u8, ename, "pick")) mut_vars_pick = e;
        if (std.mem.eql(u8, cls, "StaticSetattrSelf") and std.mem.eql(u8, ename, "pick")) stat_self_pick = e;
        if (std.mem.eql(u8, cls, "StaticSetattrSelf") and std.mem.eql(u8, ename, "keep")) stat_self_keep = e;
        if (std.mem.eql(u8, path, "stub_cls_pkg/__init__.pyi") and std.mem.eql(u8, cls, "sub") and std.mem.eql(u8, ename, "ping")) bad_stub_ping = e;
        if (std.mem.eql(u8, path, "stub_ok_pkg/__init__.py") and std.mem.eql(u8, cls, "sub") and std.mem.eql(u8, ename, "ping")) ok_runtime_ping = e;
    }

    // P1-1: neither `x.pick()` nor `super(Anchor, x).pick()` selects a method, with or without a `__class__` write.
    const probe_mut_super = pythonDefinition(&snapshot, "probe_mutating_super", "function").?;
    const probe_caller_mut = pythonDefinition(&snapshot, "probe_caller_mutates_class", "function").?;
    const probe_clean_super = pythonDefinition(&snapshot, "probe_clean_super", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_mut_super, mut_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_mut_super, left_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_caller_mut, left_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_clean_super, clean_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_clean_super, left_pick.?));

    // P1-2: stub-exported `class sub` with competing `sub = Other()` in `.py` blocks runtime `CALLS`
    // while keeping type-annotation `REFERENCES`. A matching class is dynamic dispatch as well.
    const bad_stub_cls = snapshot.findDefinition("stub_cls_pkg/__init__.pyi", "sub").?;
    const probe_stub_mismatch = pythonDefinition(&snapshot, "probe_stub_mismatch", "function").?;
    const probe_stub_match = pythonDefinition(&snapshot, "probe_stub_match", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_stub_mismatch, bad_stub_ping.?));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = probe_stub_mismatch.id,
        .target = bad_stub_cls.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_stub_match, ok_runtime_ping.?));

    // P1-3: ordinary `anc.py` blocks `from anc.nested import sub`, `from anc.nested.sub import ping`,
    // and `import anc.nested.sub`, while real package hierarchy `ok_pkg.nested.sub` resolves.
    const anc_sub_ping = snapshot.findDefinition("anc/nested/sub.py", "ping").?;
    const ok_sub_ping = snapshot.findDefinition("ok_pkg/nested/sub.py", "ping").?;
    const probe_blocked_anc = pythonDefinition(&snapshot, "probe_blocked_ancestors", "function").?;
    const probe_ok_nested = pythonDefinition(&snapshot, "probe_ok_nested", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, probe_blocked_anc, anc_sub_ping));
    try testing.expectEqual(@as(usize, 1), countPythonCallFacts(&snapshot, probe_ok_nested, ok_sub_ping));

    // P1-4: neither do `for` and `match` aliases of `self`.
    const call_for = pythonDefinition(&snapshot, "call_for_alias", "function").?;
    const call_match = pythonDefinition(&snapshot, "call_match_alias", "function").?;
    const call_match_cls = pythonDefinition(&snapshot, "call_match_class_alias", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_for, for_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_for, for_keep.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_match, match_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_match, match_keep.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_match_cls, match_cls_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_match_cls, match_cls_keep.?));

    // P2-5: attribute writes and reads on the instance make no difference.
    const call_unrel = pythonDefinition(&snapshot, "call_unrelated_setattr", "function").?;
    const call_ro_vars = pythonDefinition(&snapshot, "call_readonly_vars", "function").?;
    const call_esc_vars = pythonDefinition(&snapshot, "call_escaped_vars", "function").?;
    const call_mut_vars = pythonDefinition(&snapshot, "call_mutated_vars", "function").?;
    const call_stat_self = pythonDefinition(&snapshot, "call_static_setattr_self", "function").?;
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_unrel, unrel_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_ro_vars, ro_vars_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_esc_vars, esc_vars_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_mut_vars, mut_vars_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_stat_self, stat_self_pick.?));
    try testing.expectEqual(@as(usize, 0), countPythonCallFacts(&snapshot, call_stat_self, stat_self_keep.?));
}

fn indexElixir(analyzer: *Analyzer, graph: *core.Graph, path: []const u8, source: []const u8) !core.reconcile.Outcome {
    const unit = try graph.addSourceUnit(path, .elixir, source);
    return analyzer.indexUnit(graph, unit);
}

fn elixirDefinition(
    snapshot: *const core.Snapshot,
    name: []const u8,
    role: []const u8,
    signature: ?[]const u8,
) ?model.Entity {
    for (snapshot.entities) |entity| {
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .elixir) continue;
        if (!std.mem.eql(u8, entity.identity.role, role)) continue;
        const entity_name = entity.identity.name orelse continue;
        if (!std.mem.eql(u8, entity_name, name)) continue;
        if (signature) |want| {
            const got = entity.identity.signature orelse continue;
            if (!std.mem.eql(u8, got, want)) continue;
        } else if (entity.identity.signature != null) continue;
        return entity;
    }
    return null;
}

test "elixir records covered modules, clause runs, defaults, labels, and DEFINES" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const source =
        \\defmodule Outer do
        \\  @moduledoc "module doc"
        \\  @doc "multi-clause doc"
        \\  def greet(name, greeting \\ "hi")
        \\  # comment inside run
        \\  @spec greet(String.t(), String.t()) :: String.t()
        \\  def greet(name, greeting) when is_binary(name), do: {greeting, name}
        \\  def greet(name, greeting) do
        \\    {greeting, name}
        \\  end
        \\
        \\  defp helper a, b do
        \\    {a, b}
        \\  end
        \\
        \\  def ping do :pong end
        \\  defmacro wrap(ast), do: ast
        \\  defmacrop hidden(ast), do: ast
        \\
        \\  defmodule Inner do
        \\    @typedoc "type doc"
        \\    def run, do: :ok
        \\  end
        \\
        \\  defmodule Elixir.Absolute do
        \\    def run(x), do: x
        \\  end
        \\end
        \\
    ;
    const outcome = try indexElixir(&analyzer, &graph, "lib/outer.ex", source);
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const outer = elixirDefinition(&snapshot, "Outer", "defmodule", null).?;
    try testing.expectEqualStrings("defmodule", outer.extension.get("elixir.construct").?);
    try testing.expectEqualStrings("Outer", outer.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 0), outer.identity.container_path.len);

    const inner = elixirDefinition(&snapshot, "Inner", "defmodule", null).?;
    try testing.expectEqualStrings("Outer.Inner", inner.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), inner.identity.container_path.len);
    try testing.expectEqualStrings("Outer", inner.identity.container_path[0]);

    const absolute = elixirDefinition(&snapshot, "Elixir.Absolute", "defmodule", null).?;
    try testing.expectEqualStrings("Absolute", absolute.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), absolute.identity.container_path.len);
    try testing.expectEqualStrings("Outer", absolute.identity.container_path[0]);

    // Multi-clause run is one entity spanning from its first clause to its last.
    const greet = elixirDefinition(&snapshot, "greet", "function", "greet/2").?;
    try testing.expectEqualStrings("def", greet.extension.get("elixir.construct").?);
    try testing.expectEqualStrings("Outer", greet.extension.get("elixir.module").?);
    try testing.expectEqualStrings("1", greet.extension.get("elixir.min_arity").?);
    try testing.expectEqual(@as(u32, 3), greet.evidence.?.range.start_row);
    try testing.expectEqual(@as(u32, 9), greet.evidence.?.range.end_row);

    const helper = elixirDefinition(&snapshot, "helper", "function", "helper/2").?;
    try testing.expectEqualStrings("defp", helper.extension.get("elixir.construct").?);
    try testing.expect(helper.extension.get("elixir.min_arity") == null);

    const ping = elixirDefinition(&snapshot, "ping", "function", "ping/0").?;
    try testing.expectEqualStrings("def", ping.extension.get("elixir.construct").?);

    const wrap = elixirDefinition(&snapshot, "wrap", "macro", "wrap/1").?;
    try testing.expectEqualStrings("defmacro", wrap.extension.get("elixir.construct").?);

    const hidden = elixirDefinition(&snapshot, "hidden", "macro", "hidden/1").?;
    try testing.expectEqualStrings("defmacrop", hidden.extension.get("elixir.construct").?);

    const inner_run = elixirDefinition(&snapshot, "run", "function", "run/0").?;
    try testing.expectEqualStrings("Outer.Inner", inner_run.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 2), inner_run.identity.container_path.len);
    try testing.expectEqualStrings("Outer", inner_run.identity.container_path[0]);
    try testing.expectEqualStrings("Inner", inner_run.identity.container_path[1]);

    const abs_run = elixirDefinition(&snapshot, "run", "function", "run/1").?;
    try testing.expectEqualStrings("Absolute", abs_run.extension.get("elixir.module").?);

    // Three modules + seven functions/macros = 10 definitions and 10 DEFINES facts.
    try testing.expectEqual(@as(usize, 10), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 10), snapshot.countRelationships(.{ .kind = .defines, .resolution = .fact }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .defines,
        .source = outer.id,
        .target = inner.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .defines,
        .source = outer.id,
        .target = greet.id,
        .resolution = .fact,
    }));
    // `@moduledoc`, `@doc`, and `@typedoc` are silent; `@spec` is reported once.
    try testing.expect(hasDiagnostic(&snapshot, "1 module-body `module_attribute`"));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

test "elixir top-level deterministic alias resolves elixir.module while unreadable alias leaves it absent" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/aliased.ex",
        \\alias Some.Thing
        \\defmodule Thing.Child do
        \\  defmodule Nested do
        \\    def f, do: :ok
        \\  end
        \\  defmodule Elixir.Rooted do
        \\    def g, do: :ok
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const child = elixirDefinition(&snapshot, "Thing.Child", "defmodule", null).?;
    try testing.expectEqualStrings("Some.Thing.Child", child.extension.get("elixir.module").?);
    const nested = elixirDefinition(&snapshot, "Nested", "defmodule", null).?;
    try testing.expectEqualStrings("Some.Thing.Child.Nested", nested.extension.get("elixir.module").?);
    const f = elixirDefinition(&snapshot, "f", "function", "f/0").?;
    try testing.expectEqualStrings("Some.Thing.Child.Nested", f.extension.get("elixir.module").?);

    const rooted = elixirDefinition(&snapshot, "Elixir.Rooted", "defmodule", null).?;
    try testing.expectEqualStrings("Rooted", rooted.extension.get("elixir.module").?);
    const g = elixirDefinition(&snapshot, "g", "function", "g/0").?;
    try testing.expectEqualStrings("Rooted", g.extension.get("elixir.module").?);

    // An unreadable top-level alias leaves `elixir.module` absent except for `Elixir.`-prefixed modules.
    var graph2 = try core.Graph.init(testing.allocator, "fixtures");
    defer graph2.deinit();
    _ = try indexElixir(&analyzer, &graph2, "lib/dyn_aliased.ex",
        \\alias @dynamic
        \\defmodule Thing.Child do
        \\  defmodule Elixir.Rooted do
        \\    def g, do: :ok
        \\  end
        \\end
        \\
    );
    var snap2 = try graph2.publish();
    defer snap2.deinit();
    const dyn_child = elixirDefinition(&snap2, "Thing.Child", "defmodule", null).?;
    try testing.expect(dyn_child.extension.get("elixir.module") == null);
    const dyn_rooted = elixirDefinition(&snap2, "Elixir.Rooted", "defmodule", null).?;
    try testing.expectEqualStrings("Rooted", dyn_rooted.extension.get("elixir.module").?);
}

test "elixir reports split runs, operator and unquote heads, and no-module scripts honestly" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/edge.ex",
        \\defmodule Edge do
        \\  def a(1), do: :one
        \\  def b, do: :ok
        \\  def a(2), do: :two
        \\  defp b, do: :conflict
        \\  def x + y, do: {x, y}
        \\  def unquote(name)(), do: :ok
        \\  def unquote(name) do :ok end
        \\  @timeout 5000
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    // First runs of `a/1` and `b/0` stay as definitions; split/conflicting,
    // operator, and unquote heads are rejected and reported.
    try testing.expect(elixirDefinition(&snapshot, "a", "function", "a/1") != null);
    try testing.expect(elixirDefinition(&snapshot, "b", "function", "b/0") != null);
    try testing.expectEqual(@as(usize, 3), snapshot.countEntities(.{ .kind = .definition }));
    try testing.expect(hasDiagnostic(&snapshot, "split or conflicting `def` clause for `a/1`"));
    try testing.expect(hasDiagnostic(&snapshot, "split or conflicting `defp` clause for `b/0`"));
    try testing.expect(hasDiagnostic(&snapshot, "3 module-body `def`"));
    try testing.expect(hasDiagnostic(&snapshot, "1 module-body `module_attribute`"));

    // A script with no `defmodule` reports confirmed absence beside its
    // uncovered top-level forms (`import Config` is a covered directive, while
    // `import @dyn` and `config :demo` are uncovered).
    var graph2 = try core.Graph.init(testing.allocator, "fixtures");
    defer graph2.deinit();
    const cfg_outcome = try indexElixir(&analyzer, &graph2, "config/config.exs",
        \\import Config
        \\import @dyn
        \\config :demo, key: :value
        \\
    );
    try testing.expect(cfg_outcome.applied);
    var cfg_snap = try graph2.publish();
    defer cfg_snap.deinit();
    try testing.expectEqual(@as(usize, 0), cfg_snap.countEntities(.{ .kind = .definition }));
    try testing.expectEqual(@as(usize, 1), cfg_snap.countDiagnostics(.confirmed_absence));
    try testing.expect(hasDiagnostic(&cfg_snap, "1 top-level `import`"));
    try testing.expect(hasDiagnostic(&cfg_snap, "1 top-level `config`"));
}

test "elixir broken parse leaves previous claims stale, and identity tracks edits, def/defp, arity, and renames" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const unit = try graph.addSourceUnit("lib/keep.ex", .elixir,
        \\defmodule Keep do
        \\  def run(a) do
        \\    a
        \\  end
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, unit);

    // Body edit, clause addition, and `def` -> `defp` switch all preserve identity.
    _ = try graph.setSourceUnitBytes(unit,
        \\defmodule Keep do
        \\  defp run(0), do: :zero
        \\  defp run(a) do
        \\    a + 1
        \\  end
        \\end
        \\
    );
    const edited = try analyzer.indexUnit(&graph, unit);
    try testing.expect(edited.applied);
    try testing.expectEqual(@as(usize, 2), edited.preserved);
    try testing.expectEqual(@as(usize, 0), edited.lost);

    // Changing arity loses identity for `run` while preserving `Keep`.
    _ = try graph.setSourceUnitBytes(unit,
        \\defmodule Keep do
        \\  defp run(a, b) do
        \\    a + b
        \\  end
        \\end
        \\
    );
    const arity_changed = try analyzer.indexUnit(&graph, unit);
    try testing.expect(arity_changed.applied);
    try testing.expectEqual(@as(usize, 1), arity_changed.preserved);
    try testing.expectEqual(@as(usize, 1), arity_changed.lost);

    // Renaming the module loses identity for both the module and its member.
    _ = try graph.setSourceUnitBytes(unit,
        \\defmodule Renamed do
        \\  defp run(a, b) do
        \\    a + b
        \\  end
        \\end
        \\
    );
    const renamed = try analyzer.indexUnit(&graph, unit);
    try testing.expect(renamed.applied);
    try testing.expectEqual(@as(usize, 0), renamed.preserved);
    try testing.expectEqual(@as(usize, 2), renamed.lost);
    try testing.expectEqual(@as(usize, 0), renamed.removed);

    // A syntax error leaves prior entities stale rather than withdrawing them.
    _ = try graph.setSourceUnitBytes(unit, "defmodule Renamed do\n  defp run(a, b\n");
    const broken = try analyzer.indexUnit(&graph, unit);
    try testing.expect(!broken.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expectEqual(@as(usize, 0), snapshot.countDiagnostics(.confirmed_absence));
    const mod = elixirDefinition(&snapshot, "Renamed", "defmodule", null).?;
    try testing.expectEqual(model.Freshness.stale, snapshot.entityFreshness(mod));
}

fn elixirDefinitionInContainer(
    snapshot: *const core.Snapshot,
    container: []const u8,
    name: []const u8,
    role: []const u8,
    signature: []const u8,
) ?model.Entity {
    for (snapshot.entities) |entity| {
        if (!entity.isLive() or entity.kind != .definition) continue;
        if (entity.identity.language != .elixir) continue;
        if (!std.mem.eql(u8, entity.identity.role, role)) continue;
        const entity_name = entity.identity.name orelse continue;
        if (!std.mem.eql(u8, entity_name, name)) continue;
        const got_sig = entity.identity.signature orelse continue;
        if (!std.mem.eql(u8, got_sig, signature)) continue;
        if (entity.identity.container_path.len == 0) continue;
        const last = entity.identity.container_path[entity.identity.container_path.len - 1];
        if (!std.mem.eql(u8, last, container)) continue;
        return entity;
    }
    return null;
}

fn countElixirCallFacts(snapshot: *const core.Snapshot, from: model.Entity, to: model.Entity) usize {
    return snapshot.countRelationships(.{ .kind = .calls, .source = from.id, .target = to.id, .resolution = .fact });
}

fn elixirUnresolvedCall(snapshot: *const core.Snapshot, from: model.Entity, designator: []const u8) ?model.Assertion {
    var calls = snapshot.relationships(.{ .kind = .calls, .source = from.id, .designator = designator });
    while (calls.next()) |call| {
        if (!call.resolution.isFact()) return call;
    }
    return null;
}

fn expectElixirCallUnresolved(snapshot: *const core.Snapshot, from: model.Entity, designator: []const u8, fragment: []const u8) !void {
    const call = elixirUnresolvedCall(snapshot, from, designator) orelse {
        std.debug.print("expected unresolved call `{s}` from `{s}`\n", .{ designator, from.identity.name orelse "?" });
        return error.TestExpectedCall;
    };
    if (std.mem.indexOf(u8, call.resolution.unresolved.explanation, fragment) == null) {
        std.debug.print("call {s}: unexpected explanation: {s}\n", .{ designator, call.resolution.unresolved.explanation });
        return error.TestUnexpectedExplanation;
    }
}

test "elixir walks arguments only in established code positions (negative and positive twins)" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    // Positive twins + local-macro, unknown-callee, and custom-operator negatives.
    {
        var graph = try core.Graph.init(testing.allocator, "fixtures");
        defer graph.deinit();
        const outcome = try indexElixir(&analyzer, &graph, "lib/twins.ex",
            \\defmodule Twins do
            \\  defp helper, do: 1
            \\  defp apply_fn(x), do: x
            \\  defmacro render(ast), do: ast
            \\
            \\  def macro_arg, do: render(helper())
            \\  def fn_arg, do: apply_fn(helper())
            \\  def unknown_arg, do: unknown(helper())
            \\  def kernel_if_arg, do: if(helper(), do: :ok)
            \\  def custom_op_arg, do: 1 ~> helper()
            \\  def kernel_and_arg, do: true && helper()
            \\  def unrequired_remote_arg, do: External.run(helper())
            \\  def unrequired_atom_arg, do: :erlang.abs(helper())
            \\end
            \\
        );
        try testing.expect(outcome.applied);

        var snapshot = try graph.publish();
        defer snapshot.deinit();

        const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;
        const apply_fn = elixirDefinition(&snapshot, "apply_fn", "function", "apply_fn/1").?;
        const render = elixirDefinition(&snapshot, "render", "macro", "render/1").?;

        // Calls to `defmacro` and `defp` both resolve; only `defp` walks its args.
        const macro_arg = elixirDefinition(&snapshot, "macro_arg", "function", "macro_arg/0").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, macro_arg, render));
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, macro_arg, helper));
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .calls, .source = macro_arg.id }));

        const fn_arg = elixirDefinition(&snapshot, "fn_arg", "function", "fn_arg/0").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, fn_arg, apply_fn));
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, fn_arg, helper));

        // Unknown local callee does not walk args; `if` does.
        const unknown_arg = elixirDefinition(&snapshot, "unknown_arg", "function", "unknown_arg/0").?;
        try expectElixirCallUnresolved(&snapshot, unknown_arg, "unknown", "no covered clause run");
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, unknown_arg, helper));
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .calls, .source = unknown_arg.id }));

        const kernel_if_arg = elixirDefinition(&snapshot, "kernel_if_arg", "function", "kernel_if_arg/0").?;
        try expectElixirCallUnresolved(&snapshot, kernel_if_arg, "if", "no covered clause run");
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, kernel_if_arg, helper));

        // Custom operator `~>` does not walk operands; `&&` does.
        const custom_op_arg = elixirDefinition(&snapshot, "custom_op_arg", "function", "custom_op_arg/0").?;
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .source = custom_op_arg.id }));

        const kernel_and_arg = elixirDefinition(&snapshot, "kernel_and_arg", "function", "kernel_and_arg/0").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, kernel_and_arg, helper));

        // Unrequired remote call through an alias walks its args.
        const unreq = elixirDefinition(&snapshot, "unrequired_remote_arg", "function", "unrequired_remote_arg/0").?;
        try expectElixirCallUnresolved(&snapshot, unreq, "run", "remote call through an alias");
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, unreq, helper));
        const atom = snapshot.findDefinition("lib/twins.ex", "unrequired_atom_arg").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, atom, helper));
    }

    // Narrowed Rule 5 (ADR 019 §2): `require` and `import` guard only the
    // modules or atoms they actually make macro-callable, unless the target of
    // `require`/`import` is an unreadable module expression.
    {
        var graph = try core.Graph.init(testing.allocator, "fixtures");
        defer graph.deinit();
        const outcome = try indexElixir(&analyzer, &graph, "lib/guarded.ex",
            \\defmodule Guarded do
            \\  require :drop_ast
            \\  import Other, only: [z: 0]
            \\  defp helper, do: 1
            \\  def required_alias_remote, do: Other.run(helper())
            \\  def unrequired_alias_remote, do: External.run(helper())
            \\  def required_atom_remote, do: :drop_ast.discard(helper())
            \\  def unrequired_atom_remote, do: :erlang.abs(helper())
            \\  def var_remote(mod), do: mod.run(helper())
            \\  def self_remote, do: __MODULE__.run(helper())
            \\end
            \\defmodule QuotedGuarded do
            \\  require :"Elixir.External"
            \\  defp helper, do: 1
            \\  def alias_remote, do: External.run(helper())
            \\  def atom_remote, do: :drop_ast.discard(helper())
            \\end
            \\
        );
        try testing.expect(outcome.applied);

        var snapshot = try graph.publish();
        defer snapshot.deinit();
        const helper = elixirDefinitionInContainer(&snapshot, "Guarded", "helper", "function", "helper/0").?;
        const req_alias = elixirDefinitionInContainer(&snapshot, "Guarded", "required_alias_remote", "function", "required_alias_remote/0").?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, req_alias, helper));
        try expectElixirCallUnresolved(&snapshot, req_alias, "run", "remote call through an alias");

        const unreq_alias = elixirDefinitionInContainer(&snapshot, "Guarded", "unrequired_alias_remote", "function", "unrequired_alias_remote/0").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, unreq_alias, helper));

        const req_atom = elixirDefinitionInContainer(&snapshot, "Guarded", "required_atom_remote", "function", "required_atom_remote/0").?;
        try expectElixirCallUnresolved(&snapshot, req_atom, "discard", "remote call");
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, req_atom, helper));

        const unreq_atom = elixirDefinitionInContainer(&snapshot, "Guarded", "unrequired_atom_remote", "function", "unrequired_atom_remote/0").?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, unreq_atom, helper));

        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, elixirDefinitionInContainer(&snapshot, "Guarded", "var_remote", "function", "var_remote/1").?, helper));
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, elixirDefinitionInContainer(&snapshot, "Guarded", "self_remote", "function", "self_remote/0").?, helper));

        const q_helper = elixirDefinitionInContainer(&snapshot, "QuotedGuarded", "helper", "function", "helper/0").?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, elixirDefinitionInContainer(&snapshot, "QuotedGuarded", "alias_remote", "function", "alias_remote/0").?, q_helper));
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, elixirDefinitionInContainer(&snapshot, "QuotedGuarded", "atom_remote", "function", "atom_remote/0").?, q_helper));
    }
}

test "elixir treats bitstring type specifiers as non-calls and walks only size and unit arguments" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    // Elixir 1.20.5 never calls a local `size/1` or `unit/1` for a segment
    // modifier, but it does evaluate the expression inside `size(...)`.
    const outcome = try indexElixir(&analyzer, &graph, "lib/bits.ex",
        \\defmodule Bits do
        \\  def size(x), do: x
        \\  def unit(x), do: x
        \\  defp helper, do: 8
        \\  def sized(b), do: <<b::size(8)>>
        \\  def chained(b), do: <<b::integer-size(16)-unit(1)>>
        \\  def sized_expr(b), do: <<b::size(helper())>>
        \\  def chained_expr(b), do: <<b::binary-size(helper())>>
        \\  def value_call(b), do: <<helper()::size(8), b>>
        \\  def matched(bin), do: (<<x::size(8), _::binary>> = bin; x)
        \\  def plain(b), do: size(b)
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const size = elixirDefinition(&snapshot, "size", "function", "size/1").?;
    const unit = elixirDefinition(&snapshot, "unit", "function", "unit/1").?;
    const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;

    // Negative: modifier names are type specifiers, so no CALLS at all.
    for ([_][]const u8{ "sized/1", "chained/1", "matched/1" }) |label| {
        const name = label[0..std.mem.indexOfScalar(u8, label, '/').?];
        const caller = elixirDefinition(&snapshot, name, "function", label).?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, caller, size));
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, caller, unit));
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls, .source = caller.id }));
    }

    // Positive: the size expression and the segment value are code positions.
    for ([_][]const u8{ "sized_expr/1", "chained_expr/1", "value_call/1" }) |label| {
        const name = label[0..std.mem.indexOfScalar(u8, label, '/').?];
        const caller = elixirDefinition(&snapshot, name, "function", label).?;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, caller, helper));
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, caller, size));
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .calls, .source = caller.id }));
    }

    // Twin: an ordinary call to the same local `size/1` is still a fact.
    const plain = elixirDefinition(&snapshot, "plain", "function", "plain/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, plain, size));
}

test "elixir withdraws call analysis when Kernel meaning is not established and honors import scoping" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();

    const cases = [_]struct { form: []const u8, expected: []const u8 }{
        .{ .form = "import Kernel, except: [def: 2]\n  import OtherDef, only: [def: 2]", .expected = "`import Kernel, except:`" },
        .{ .form = "use Phoenix.Router", .expected = "`use`" },
        .{ .form = "alias Custom, as: GenServer\n  use GenServer", .expected = "`use`" },
        .{ .form = "import Kernel, only: [if: 2]", .expected = "`import Kernel`" },
        .{ .form = "@before_compile Hooks", .expected = "`@before_compile`" },
        .{ .form = "plug :auth", .expected = "`plug`" },
    };
    for (cases) |case| {
        var graph = try core.Graph.init(testing.allocator, "fixtures");
        defer graph.deinit();
        const source = try std.fmt.allocPrint(testing.allocator,
            \\defmodule Untrusted do
            \\  {s}
            \\  def helper, do: :ok
            \\  def run, do: helper()
            \\  defmodule Nested do
            \\    def inner, do: :ok
            \\    def go, do: inner()
            \\  end
            \\end
            \\
        , .{case.form});
        defer testing.allocator.free(source);
        const outcome = try indexElixir(&analyzer, &graph, "lib/untrusted.ex", source);
        try testing.expect(outcome.applied);

        var snapshot = try graph.publish();
        defer snapshot.deinit();
        try testing.expectEqual(@as(usize, 1), snapshot.countEntities(.{ .kind = .definition }));
        try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .defines }));
        try testing.expectEqual(@as(usize, 0), snapshot.countRelationships(.{ .kind = .calls }));
        try testing.expect(hasDiagnostic(&snapshot, case.expected));
        try testing.expect(snapshot.findDefinition("lib/untrusted.ex", "Untrusted") != null);
    }

    // Open import disables rule 4 completely; `only:` import disables rule 4
    // only for the named functions/arities.
    {
        var graph = try core.Graph.init(testing.allocator, "fixtures");
        defer graph.deinit();
        _ = try indexElixir(&analyzer, &graph, "lib/open_import.ex",
            \\defmodule OpenImp do
            \\  import Helpers
            \\  def helper, do: 1
            \\  def run, do: if(helper(), do: :ok)
            \\end
            \\
        );
        var snapshot = try graph.publish();
        defer snapshot.deinit();
        const run = elixirDefinition(&snapshot, "run", "function", "run/0").?;
        const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, run, helper));
        try expectElixirCallUnresolved(&snapshot, run, "if", "no covered clause run");
    }

    {
        var graph = try core.Graph.init(testing.allocator, "fixtures");
        defer graph.deinit();
        _ = try indexElixir(&analyzer, &graph, "lib/only_import.ex",
            \\defmodule OnlyImp do
            \\  import Helpers, only: [if: 2]
            \\  def helper, do: 1
            \\  def blocked, do: if(helper(), do: :ok)
            \\  def allowed, do: unless(helper(), do: :ok)
            \\end
            \\
        );
        var snapshot = try graph.publish();
        defer snapshot.deinit();
        const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, elixirDefinition(&snapshot, "blocked", "function", "blocked/0").?, helper));
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, elixirDefinition(&snapshot, "allowed", "function", "allowed/0").?, helper));
    }
}

test "elixir resolves every arity form and special form by name and arity" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/arities.ex",
        \\defmodule Arities do
        \\  def f(a), do: a
        \\  def f(a, b), do: {a, b}
        \\  def inc(x), do: x
        \\  def guard_fn(x), do: x
        \\  def default_fn, do: 1
        \\  def greet(name, greeting \\ "hi"), do: {greeting, name}
        \\  def case(x), do: x
        \\  def case(x, y), do: {x, y}
        \\
        \\  def caller(x \\ default_fn()) when guard_fn(x) do
        \\    f(x)
        \\    f x
        \\    f(x, k: 1)
        \\    f x do
        \\      :ok
        \\    end
        \\    x |> f(2)
        \\    x |> inc
        \\    _ = fn -> inc(x) end
        \\    _ = &f(&1, 2)
        \\    greet("world")
        \\    case(123)
        \\    case(x, do: (1 -> inc(x)))
        \\    with {:ok, v} <- f(x), do: inc(v)
        \\    for y <- [1], do: inc(y)
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const caller = elixirDefinition(&snapshot, "caller", "function", "caller/1").?;
    const f1 = elixirDefinition(&snapshot, "f", "function", "f/1").?;
    const f2 = elixirDefinition(&snapshot, "f", "function", "f/2").?;
    const inc = elixirDefinition(&snapshot, "inc", "function", "inc/1").?;
    const guard_fn = elixirDefinition(&snapshot, "guard_fn", "function", "guard_fn/1").?;
    const default_fn = elixirDefinition(&snapshot, "default_fn", "function", "default_fn/0").?;
    const greet = elixirDefinition(&snapshot, "greet", "function", "greet/2").?;
    const case1 = elixirDefinition(&snapshot, "case", "function", "case/1").?;
    const case2 = elixirDefinition(&snapshot, "case", "function", "case/2").?;

    // f(x), f x, and `with` generator f(x) => 3 calls to f/1.
    try testing.expectEqual(@as(usize, 3), countElixirCallFacts(&snapshot, caller, f1));
    // f(x, k: 1), f x do :ok end, x |> f(2), &f(&1, 2) => 4 calls to f/2.
    try testing.expectEqual(@as(usize, 4), countElixirCallFacts(&snapshot, caller, f2));
    // x |> inc, fn -> inc(x), case branch inc(x), with do inc(v), for do inc(y) => 5 calls to inc/1.
    try testing.expectEqual(@as(usize, 5), countElixirCallFacts(&snapshot, caller, inc));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, caller, guard_fn));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, caller, default_fn));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, caller, greet));
    // `case(123)` resolves to `case/1`, while `case(x, do: ...)` is the special form.
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, caller, case1));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, caller, case2));
    // None of `case/2`, `with`, or `for` were recorded as unresolved calls.
    try testing.expectEqual(@as(usize, 0), snapshot.countUnresolvedAssertions());
}

test "elixir records unresolved reasons, designators, nested scoping, and non-call exclusions" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/unresolved.ex",
        \\defmodule Outer do
        \\  def outer_only, do: :ok
        \\  def same, do: :outer
        \\  def split(1), do: :a
        \\  def overlap(a, b \\ 1), do: {a, b}
        \\  def overlap(a), do: a
        \\  def split(2), do: :b
        \\
        \\  def exercise(state, mod, f, opts) do
        \\    _ = is_nil(state)
        \\    _ = split(1)
        \\    _ = overlap(1)
        \\    _ = super(1)
        \\    _ = Mod.fun(1)
        \\    _ = Mod.bare
        \\    _ = mod.dyn()
        \\    _ = :erlang.term_to_binary(state)
        \\    _ = __MODULE__.self_call()
        \\    _ = f.(state)
        \\    _ = Mod."quoted"()
        \\    _ = state.field
        \\    _ = opts[:key]
        \\    _ = ~c"abc"
        \\    _ = &outer_only/0
        \\    _ = outer_only
        \\    _ = quote do outer_only() end
        \\  end
        \\
        \\  defmodule Inner do
        \\    def same, do: :inner
        \\    def call_both do
        \\      same()
        \\      outer_only()
        \\    end
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snapshot = try graph.publish();
    defer snapshot.deinit();

    const exercise = elixirDefinitionInContainer(&snapshot, "Outer", "exercise", "function", "exercise/4").?;
    try expectElixirCallUnresolved(&snapshot, exercise, "is_nil", "no covered clause run");
    try expectElixirCallUnresolved(&snapshot, exercise, "split", "split or conflicting");
    try expectElixirCallUnresolved(&snapshot, exercise, "overlap", "more than one clause run");
    try expectElixirCallUnresolved(&snapshot, exercise, "super", "special form `super`");

    const mod_fun = elixirUnresolvedCall(&snapshot, exercise, "fun").?;
    try testing.expectEqualStrings("Mod", mod_fun.claim.relationship.target.designator.qualifier.?);
    const mod_bare = elixirUnresolvedCall(&snapshot, exercise, "bare").?;
    try testing.expectEqualStrings("Mod", mod_bare.claim.relationship.target.designator.qualifier.?);

    for ([_][]const u8{ "dyn", "term_to_binary", "self_call" }) |name| {
        const call = elixirUnresolvedCall(&snapshot, exercise, name).?;
        try testing.expect(call.claim.relationship.target.designator.qualifier == null);
    }

    // Anonymous `f.(state)` and non-identifier `Mod."quoted"()` record empty designator names.
    var empty_name_calls: usize = 0;
    var all_ex_calls = snapshot.relationships(.{ .kind = .calls, .source = exercise.id });
    while (all_ex_calls.next()) |call| {
        switch (call.claim.relationship.target) {
            .designator => |d| if (d.name.len == 0) {
                empty_name_calls += 1;
            },
            .entity => {},
        }
    }
    try testing.expectEqual(@as(usize, 2), empty_name_calls);

    // Non-calls (`state.field`, `opts[:key]`, `~c"abc"`, bare `outer_only`, and
    // `quote do outer_only() end`) produce no call, while `&outer_only/0`
    // resolves as a `REFERENCES` fact (ADR 020 §3) rather than a `CALLS` claim.
    try testing.expect(elixirUnresolvedCall(&snapshot, exercise, "field") == null);
    const outer_only = elixirDefinitionInContainer(&snapshot, "Outer", "outer_only", "function", "outer_only/0").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, exercise, outer_only));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{
        .kind = .references,
        .source = exercise.id,
        .target = outer_only.id,
        .resolution = .fact,
    }));
    try testing.expectEqual(@as(usize, 1), snapshot.countRelationships(.{ .kind = .references }));
    try testing.expect(hasDiagnostic(&snapshot, "1 `quote` inside a clause body"));

    // Nested module resolves `same()` to `Inner.same/0` and leaves `outer_only()` unresolved.
    const inner_same = elixirDefinitionInContainer(&snapshot, "Inner", "same", "function", "same/0").?;
    const outer_same = elixirDefinitionInContainer(&snapshot, "Outer", "same", "function", "same/0").?;
    const call_both = elixirDefinitionInContainer(&snapshot, "Inner", "call_both", "function", "call_both/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, call_both, inner_same));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, call_both, outer_same));
    try expectElixirCallUnresolved(&snapshot, call_both, "outer_only", "no covered clause run");
    try testing.expectEqual(@as(usize, 0), snapshot.countApproximateAssertions());
}

fn analyzeElixirWithAllocator(gpa: std.mem.Allocator, input: contract.FrontendInput, tree: ts.Tree) !void {
    var builder = contract.BatchBuilder.init(gpa, input.unit.id, elixir.capabilities);
    defer builder.deinit();
    try elixir.analyze(&builder, input, tree, elixir.Context.empty);
}

test "elixir releases partially collected clause runs on allocation failure" {
    const input: contract.FrontendInput = .{ .unit = .{
        .id = @fromBackingInt(@intCast(0)),
        .language = .elixir,
        .path = "probe.ex",
        .bytes =
        \\defprotocol ProbeProto do
        \\  def fmt(x)
        \\end
        \\defmodule Probe do
        \\  defstruct [v: 1]
        \\  defguard ok(x) when is_integer(x)
        \\  def run(x) when ok(x), do: {%Probe{v: x}, &run/1}
        \\  defimpl ProbeProto do
        \\    def fmt(s), do: s.v
        \\  end
        \\end
        \\
        ,
    } };
    var parser = try ts.Parser.init(.elixir);
    defer parser.deinit();
    var tree = try parser.parse(input.unit.bytes, null);
    defer tree.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, analyzeElixirWithAllocator, .{ input, tree });
}

test "elixir distinguishes cond predicates from case and fn patterns" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    _ = try indexElixir(&analyzer, &graph, "cond.ex",
        \\defmodule Probe do
        \\  def helper(), do: true
        \\  defmacrop pat(), do: quote(do: _)
        \\  def run(x) do
        \\    cond do
        \\      helper() -> case x do
        \\        pat() -> fn pat() -> :ok end
        \\      end
        \\    end
        \\  end
        \\  def short(), do: cond(do: (helper() -> :ok))
        \\end
    );
    var snap = try graph.publish();
    defer snap.deinit();
    const helper = snap.findDefinition("cond.ex", "helper").?;
    const run = snap.findDefinition("cond.ex", "run").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, run, helper));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, run, snap.findDefinition("cond.ex", "pat").?));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, snap.findDefinition("cond.ex", "short").?, helper));
}

test "elixir withholds declarations after the defining form loses its meaning" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    _ = try indexElixir(&analyzer, &graph, "rebound.ex",
        \\defmodule Probe do
        \\  def real(), do: :ok
        \\  defmodule Early do
        \\    def early(), do: :ok
        \\  end
        \\  import Kernel, except: [def: 2]
        \\  import Replacement, only: [def: 2]
        \\  def ghost(), do: :ok
        \\end
    );
    _ = try indexElixir(&analyzer, &graph, "rebound_module.ex",
        \\import Kernel, except: [defmodule: 2]
        \\import Replacement, only: [defmodule: 2]
        \\defmodule Phantom do
        \\  def ghost(), do: :ok
        \\end
    );
    var snap = try graph.publish();
    defer snap.deinit();
    try testing.expect(snap.findDefinition("rebound.ex", "real") != null);
    try testing.expect(snap.findDefinition("rebound.ex", "early") != null);
    try testing.expect(snap.findDefinition("rebound.ex", "ghost") == null);
    try testing.expect(snap.findDefinition("rebound_module.ex", "Phantom") == null);
    try testing.expectEqual(@as(usize, 4), snap.countRelationships(.{ .kind = .defines }));
    try testing.expectEqual(@as(usize, 0), snap.countDiagnostics(.confirmed_absence));
    try testing.expect(hasDiagnostic(&snap, "module declaration withheld"));
}

test "elixir withholds declarations after Kernel is imported with options through an atom or alias" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    // Elixir 1.20.5 compiles each `ghost` module with no exported functions
    // when a replacement `def/2` is imported after these forms.
    _ = try indexElixir(&analyzer, &graph, "kernel_import.ex",
        \\defmodule AtomKernel do
        \\  import :"Elixir.Kernel", except: [def: 2]
        \\  def ghost_atom(), do: :ok
        \\end
        \\defmodule AliasKernel do
        \\  alias Kernel, as: K
        \\  import K, except: [def: 2]
        \\  def ghost_alias(), do: :ok
        \\end
        \\defmodule ChainKernel do
        \\  require Elixir.Kernel, as: K
        \\  alias K, as: J
        \\  import J, except: [def: 2]
        \\  def ghost_chain(), do: :ok
        \\end
        \\defmodule OuterKernel do
        \\  alias Kernel, as: K
        \\  defmodule Inner do
        \\    import K, except: [def: 2]
        \\    def ghost_nested(), do: :ok
        \\  end
        \\end
        \\defmodule SafeAlias do
        \\  alias Some.Helpers, as: H
        \\  import H, only: [x: 1]
        \\  def kept(), do: :ok
        \\end
        \\
    );
    var snap = try graph.publish();
    defer snap.deinit();
    for ([_][]const u8{ "ghost_atom", "ghost_alias", "ghost_chain", "ghost_nested" }) |name| {
        try testing.expect(snap.findDefinition("kernel_import.ex", name) == null);
    }
    try testing.expect(snap.findDefinition("kernel_import.ex", "Inner") != null);
    try testing.expect(snap.findDefinition("kernel_import.ex", "kept") != null);
    try testing.expect(hasDiagnostic(&snap, "calls in module `AtomKernel` were not analyzed"));
    try testing.expect(hasDiagnostic(&snap, "calls in module `Inner` were not analyzed"));
}

test "elixir withdraws rules 4 and 5 in a clause whose calls may expand into directives" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    // On Elixir 1.20.5, `use Provider` and a local macro whose expansion adds
    // `require DropMacro`, `import Kernel, except: [if: 2]`, and
    // `import DropMacro, only: [if: 2]` made `if(helper(), ...)` and
    // `DropMacro.discard(helper())` discard `helper()` unevaluated.
    const outcome = try indexElixir(&analyzer, &graph, "lib/lexical.ex",
        \\defmodule Lexical do
        \\  alias Kernel, as: K
        \\  defp helper, do: 1
        \\  defp apply_fn(x), do: x
        \\  defmacrop install, do: nil
        \\
        \\  def via_use do
        \\    use Provider
        \\    {if(helper(), do: :ok), :drop.discard(helper())}
        \\  end
        \\  def via_qualified_use do
        \\    Kernel.use(Provider)
        \\    DropMacro.discard(helper())
        \\  end
        \\  def via_atom_use do
        \\    :"Elixir.Kernel".use(Provider)
        \\    DropMacro.discard(helper())
        \\  end
        \\  def via_alias_use do
        \\    K.use(Provider)
        \\    DropMacro.discard(helper())
        \\  end
        \\  def via_clause_alias_use do
        \\    alias Kernel, as: J
        \\    J.use(Provider)
        \\    DropMacro.discard(helper())
        \\  end
        \\  def with_kernel_function, do: Kernel.inspect(helper())
        \\  def with_kernel_if, do: Kernel.if(helper(), do: :ok)
        \\  def via_local_macro do
        \\    install()
        \\    if(helper(), do: :ok)
        \\  end
        \\  def via_unknown_callee do
        \\    setup()
        \\    if(helper(), do: :ok)
        \\  end
        \\  def via_remote_macro do
        \\    require Provider
        \\    Provider.setup()
        \\    if(helper(), do: :ok)
        \\  end
        \\
        \\  def plain, do: if(helper(), do: :ok)
        \\  def with_local do
        \\    helper()
        \\    if(helper(), do: :ok)
        \\  end
        \\  def with_var_remote(mod) do
        \\    mod.setup()
        \\    if(helper(), do: :ok)
        \\  end
        \\  def with_pipe(x) do
        \\    x |> apply_fn()
        \\    if(helper(), do: :ok)
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);
    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;

    // Qualified `Kernel.use` needs no `require`: Elixir 1.20.5 dropped
    // `helper()` for the alias, atom, and alias-bound spellings too.
    for ([_][]const u8{
        "via_use/0",            "via_local_macro/0",
        "via_unknown_callee/0", "via_remote_macro/0",
        "via_qualified_use/0",  "via_atom_use/0",
        "via_alias_use/0",      "via_clause_alias_use/0",
    }) |label| {
        const name = label[0..std.mem.indexOfScalar(u8, label, '/').?];
        const caller = elixirDefinition(&snapshot, name, "function", label).?;
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snapshot, caller, helper));
    }

    const plain = elixirDefinition(&snapshot, "plain", "function", "plain/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, plain, helper));
    const with_local = elixirDefinition(&snapshot, "with_local", "function", "with_local/0").?;
    try testing.expectEqual(@as(usize, 2), countElixirCallFacts(&snapshot, with_local, helper));
    const with_var = elixirDefinition(&snapshot, "with_var_remote", "function", "with_var_remote/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, with_var, helper));
    const with_pipe = elixirDefinition(&snapshot, "with_pipe", "function", "with_pipe/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, with_pipe, helper));
    // Qualified `Kernel` functions and allowlisted macros still evaluate their arguments.
    const kernel_fn = elixirDefinition(&snapshot, "with_kernel_function", "function", "with_kernel_function/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, kernel_fn, helper));
    const kernel_if = elixirDefinition(&snapshot, "with_kernel_if", "function", "with_kernel_if/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snapshot, kernel_if, helper));
}

test "elixir receiver trust agrees with executable macro fixture" {
    const path = "fixtures/elixir/receiver_trust.exs";
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(source);
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const outcome = try indexElixir(&analyzer, &graph, path, source);
    try testing.expect(outcome.applied);
    var snapshot = try graph.publish();
    defer snapshot.deinit();
    const helper = elixirDefinition(&snapshot, "helper", "function", "helper/0").?;
    for ([_][]const u8{ "direct", "attribute", "ordinary" }, [_]usize{ 0, 0, 1 }) |name, expected| {
        const signature = try std.fmt.allocPrint(testing.allocator, "{s}/0", .{name});
        defer testing.allocator.free(signature);
        const caller = elixirDefinition(&snapshot, name, "function", signature).?;
        try testing.expectEqual(expected, countElixirCallFacts(&snapshot, caller, helper));
    }
}

test "Kotlin signatures preserve overload identities and account for changed declaration slots" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("Sample.kt", .kotlin,
        \\class Sample {
        \\    fun f(x: Int = 0) = x
        \\    fun f(vararg x: Int) = x.size
        \\}
        \\
    );
    const first = try analyzer.indexUnit(&graph, unit);
    try testing.expect(first.applied);
    try testing.expectEqual(@as(usize, 3), first.created);

    const edits = [_]struct { source: []const u8, preserved: usize, lost: usize }{
        .{ .source = "class Sample {\n fun f(y: Int = 1) = y + 1\n fun f(vararg y: Int) = y.size + 1\n}\n", .preserved = 3, .lost = 0 },
        .{ .source = "class Sample {\n fun f(y: Long = 1) = y\n fun f(vararg y: Int) = y.size\n}\n", .preserved = 2, .lost = 1 },
        .{ .source = "class Sample {\n fun f(y: Long = 1, z: Int = 2) = y\n fun f(vararg y: Int) = y.size\n}\n", .preserved = 2, .lost = 1 },
        .{ .source = "class Sample {\n fun f(y: Long = 1, z: Int = 2) = y\n fun f(y: Int) = y\n}\n", .preserved = 2, .lost = 1 },
        .{ .source = "class Renamed {\n fun f(y: Long = 1, z: Int = 2) = y\n fun f(y: Int) = y\n}\n", .preserved = 0, .lost = 3 },
    };
    for (edits) |edit| {
        _ = try graph.setSourceUnitBytes(unit, edit.source);
        const outcome = try analyzer.indexUnit(&graph, unit);
        try testing.expect(outcome.applied);
        try testing.expectEqual(edit.preserved, outcome.preserved);
        try testing.expectEqual(edit.lost, outcome.lost);
    }

    _ = try graph.setSourceUnitBytes(unit, "class Renamed { fun f(");
    try testing.expect(!(try analyzer.indexUnit(&graph, unit)).applied);
    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expect(snapshot.findDefinition("Sample.kt", "Renamed") == null);
}

test "elixir resolves lexical aliases, nested auto-aliases, __MODULE__, defdelegate, and sequential only imports in one unit" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/stage1.ex",
        \\defmodule TargetA do
        \\  def greet(x, y \\ :a), do: {x, y}
        \\  def only_one(x), do: x
        \\  def only_one(x, y), do: {x, y}
        \\  defp secret(x), do: x
        \\  defmacro mac(ast), do: ast
        \\end
        \\
        \\defmodule TargetB do
        \\  def greet(x), do: x
        \\end
        \\
        \\defmodule Alpha.Beta do
        \\  def fb(x), do: x
        \\end
        \\
        \\defmodule Alpha.Gamma.Delta do
        \\  def fd(x), do: x
        \\end
        \\
        \\defmodule Caller do
        \\  def before_alias, do: TargetA.greet(1)
        \\  alias TargetB, as: TargetA
        \\  def after_alias, do: TargetA.greet(1)
        \\
        \\  alias Alpha.{Beta, Gamma.Delta}
        \\  def multi_call(x), do: {Beta.fb(x), Delta.fd(x)}
        \\
        \\  def default_helper, do: :d
        \\  defdelegate del(x, y \\ default_helper()), to: Elixir.TargetA, as: :only_one
        \\  defdelegate bad_mac(x), to: Elixir.TargetA, as: :mac
        \\  defdelegate bad_priv(x), to: Elixir.TargetA, as: :secret
        \\  def call_del, do: del(10)
        \\
        \\  def pub_self(x), do: x
        \\  defp priv_self(x), do: x
        \\  def self_calls(x), do: {__MODULE__.pub_self(x), __MODULE__.priv_self(x)}
        \\
        \\  defmodule Sub.Leaf do
        \\    def leaf(x), do: x
        \\  end
        \\  defmodule Elixir.Detached do
        \\    def go(x), do: x
        \\  end
        \\  def call_nested(x), do: {Sub.Leaf.leaf(x), Detached.go(x)}
        \\
        \\  def branch_rebound(flag, x) do
        \\    if flag do
        \\      alias Elixir.TargetA, as: TargetA
        \\      TargetA.greet(x)
        \\    else
        \\      TargetA.greet(x)
        \\    end
        \\  end
        \\
        \\  import Elixir.TargetA, only: [greet: 1, only_one: 1]
        \\  import Elixir.TargetA, only: [greet: 1]
        \\  def kept_import, do: greet(default_helper())
        \\  def dropped_import(x), do: only_one(x)
        \\
        \\  import Elixir.TargetA, only: [mac: 1]
        \\  def imp_macro, do: mac(default_helper())
        \\  def pipe_into_macro, do: default_helper() |> mac()
        \\  def post_macro_seq do
        \\    mac(:x)
        \\    TargetB.greet(1)
        \\  end
        \\  def nested_macro_arg, do: TargetB.greet(mac(:x))
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const greet_a = elixirDefinitionInContainer(&snap, "TargetA", "greet", "function", "greet/2").?;
    const only_one_1 = elixirDefinitionInContainer(&snap, "TargetA", "only_one", "function", "only_one/1").?;
    const only_one_2 = elixirDefinitionInContainer(&snap, "TargetA", "only_one", "function", "only_one/2").?;
    const mac_a = elixirDefinitionInContainer(&snap, "TargetA", "mac", "macro", "mac/1").?;
    const greet_b = elixirDefinitionInContainer(&snap, "TargetB", "greet", "function", "greet/1").?;
    const fb = elixirDefinitionInContainer(&snap, "Alpha.Beta", "fb", "function", "fb/1").?;
    const fd = elixirDefinitionInContainer(&snap, "Alpha.Gamma.Delta", "fd", "function", "fd/1").?;
    const leaf = elixirDefinitionInContainer(&snap, "Sub.Leaf", "leaf", "function", "leaf/1").?;
    const detached_go = elixirDefinitionInContainer(&snap, "Elixir.Detached", "go", "function", "go/1").?;

    // Lexical alias order: `before_alias` hits `TargetA.greet/2`, `after_alias` hits `TargetB.greet/1`.
    const before_alias = elixirDefinitionInContainer(&snap, "Caller", "before_alias", "function", "before_alias/0").?;
    const after_alias = elixirDefinitionInContainer(&snap, "Caller", "after_alias", "function", "after_alias/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, before_alias, greet_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, before_alias, greet_b));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, after_alias, greet_b));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, after_alias, greet_a));

    // Multi-alias `Alpha.{Beta, Gamma.Delta}` resolves both.
    const multi_call = elixirDefinitionInContainer(&snap, "Caller", "multi_call", "function", "multi_call/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, multi_call, fb));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, multi_call, fd));

    // `defdelegate` evaluates default helper, resolves local callers at `min_arity`,
    // delegates to `only_one/2` (full arity, NOT `only_one/1`), and rejects macros and `defp`.
    const default_helper = elixirDefinitionInContainer(&snap, "Caller", "default_helper", "function", "default_helper/0").?;
    const del = elixirDefinitionInContainer(&snap, "Caller", "del", "function", "del/2").?;
    try testing.expectEqualStrings("defdelegate", del.extension.get("elixir.construct").?);
    try testing.expectEqualStrings("1", del.extension.get("elixir.min_arity").?);
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, del, default_helper));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, del, only_one_2));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, del, only_one_1));

    const call_del = elixirDefinitionInContainer(&snap, "Caller", "call_del", "function", "call_del/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, call_del, del));

    const bad_mac = elixirDefinitionInContainer(&snap, "Caller", "bad_mac", "function", "bad_mac/1").?;
    try expectElixirCallUnresolved(&snap, bad_mac, "mac", "cannot target a `defmacro`");
    const bad_priv = elixirDefinitionInContainer(&snap, "Caller", "bad_priv", "function", "bad_priv/1").?;
    try expectElixirCallUnresolved(&snap, bad_priv, "secret", "private");

    // `__MODULE__.pub_self` resolves; `__MODULE__.priv_self` stays unresolved without qualifier.
    const pub_self = elixirDefinitionInContainer(&snap, "Caller", "pub_self", "function", "pub_self/1").?;
    const priv_self = elixirDefinitionInContainer(&snap, "Caller", "priv_self", "function", "priv_self/1").?;
    const self_calls = elixirDefinitionInContainer(&snap, "Caller", "self_calls", "function", "self_calls/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, self_calls, pub_self));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, self_calls, priv_self));
    const unres_priv = elixirUnresolvedCall(&snap, self_calls, "priv_self").?;
    try testing.expect(unres_priv.claim.relationship.target.designator.qualifier == null);

    // Nested `defmodule Sub.Leaf` auto-aliases `Sub -> Caller.Sub`; `Elixir.Detached` stays top-level `Detached`.
    const call_nested = elixirDefinitionInContainer(&snap, "Caller", "call_nested", "function", "call_nested/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, call_nested, leaf));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, call_nested, detached_go));

    // In-clause rebinding of `TargetA` stays conservatively unresolved across branches.
    const branch_rebound = elixirDefinitionInContainer(&snap, "Caller", "branch_rebound", "function", "branch_rebound/2").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, branch_rebound, greet_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, branch_rebound, greet_b));

    // Sequential `import TargetA, only: [greet: 1]` replaced `[greet: 1, only_one: 1]`:
    // `greet(default_helper())` resolves to `TargetA.greet/2` and walks `default_helper()`,
    // while `only_one(x)` is no longer imported and stays unresolved.
    const kept_import = elixirDefinitionInContainer(&snap, "Caller", "kept_import", "function", "kept_import/0").?;
    const dropped_import = elixirDefinitionInContainer(&snap, "Caller", "dropped_import", "function", "dropped_import/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, kept_import, greet_a));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, kept_import, default_helper));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, dropped_import, only_one_1));
    try expectElixirCallUnresolved(&snap, dropped_import, "only_one", "no covered clause run");

    // Imported `defmacro mac/1` resolves to `TargetA.mac/1` without walking `default_helper()`.
    const imp_macro = elixirDefinitionInContainer(&snap, "Caller", "imp_macro", "function", "imp_macro/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, imp_macro, mac_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, imp_macro, default_helper));

    // Pipe into macro (`default_helper() |> mac()`) does not walk `default_helper()` (Rule 4 disabled in clause; piped arg is macro syntax).
    const pipe_into_macro = elixirDefinitionInContainer(&snap, "Caller", "pipe_into_macro", "function", "pipe_into_macro/0").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, pipe_into_macro, default_helper));

    // Sequential call after a macro (`mac(:x); TargetB.greet(1)`) withholds non-`Elixir.` alias resolution,
    // while outer call before argument macro (`TargetB.greet(mac(:x))`) resolves both.
    const post_macro_seq = elixirDefinitionInContainer(&snap, "Caller", "post_macro_seq", "function", "post_macro_seq/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, post_macro_seq, mac_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, post_macro_seq, greet_b));

    const nested_macro_arg = elixirDefinitionInContainer(&snap, "Caller", "nested_macro_arg", "function", "nested_macro_arg/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, nested_macro_arg, greet_b));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, nested_macro_arg, mac_a));
}

test "elixir preserves calls around isolated module-level if/unless/for regions and OTP/ExUnit use allowlist" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/otp_and_regions.ex",
        \\defmodule FormatterLike do
        \\  defp helper(x), do: x
        \\  for depth <- 1..4 do
        \\    defp tab(data, unquote(depth)), do: {data, unquote(depth)}
        \\  end
        \\  defp tab(data, _depth), do: data
        \\  if true do
        \\    defp cond_fn(x), do: x
        \\  else
        \\    defp cond_fn(x), do: x
        \\  end
        \\  def format(x), do: {helper(x), tab(x, 1), cond_fn(x)}
        \\end
        \\
        \\defmodule OpenImportBlocksIfRegion do
        \\  import Mystery
        \\  if true do
        \\    defp f(x), do: x
        \\  end
        \\  def g(x), do: g_helper(x)
        \\  defp g_helper(x), do: x
        \\end
        \\
        \\defmodule MyWorker do
        \\  def child_spec(arg), do: arg
        \\  use GenServer, restart: :transient
        \\  def start_link(arg), do: init(arg)
        \\  def init(arg), do: {:ok, arg}
        \\  def check_pre(arg), do: child_spec(arg)
        \\end
        \\
        \\defmodule MySuiteTest do
        \\  use ExUnit.Case, async: true
        \\  setup do
        \\    :ok
        \\  end
        \\  describe "helpers" do
        \\    @tag :unit
        \\    test "runs" do
        \\      :ok
        \\    end
        \\  end
        \\  defp fixture, do: :data
        \\  def build, do: fixture()
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    // `FormatterLike`: `format -> helper` is a fact, while `tab/2` and `cond_fn/1` stay withheld/unresolved.
    const fmt = elixirDefinitionInContainer(&snap, "FormatterLike", "format", "function", "format/1").?;
    const fmt_helper = elixirDefinitionInContainer(&snap, "FormatterLike", "helper", "function", "helper/1").?;
    const fmt_tab = elixirDefinitionInContainer(&snap, "FormatterLike", "tab", "function", "tab/2").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, fmt, fmt_helper));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, fmt, fmt_tab));
    try testing.expect(elixirDefinitionInContainer(&snap, "FormatterLike", "cond_fn", "function", "cond_fn/1") == null);
    try expectElixirCallUnresolved(&snap, fmt, "tab", "conditionally or dynamically defines");
    try expectElixirCallUnresolved(&snap, fmt, "cond_fn", "conditionally or dynamically defines");

    // `OpenImportBlocksIfRegion`: `if` under an open import withdraws `Kernel` meaning.
    try testing.expect(elixirDefinitionInContainer(&snap, "OpenImportBlocksIfRegion", "g", "function", "g/1") == null);

    // `MyWorker`: `init/1` after `use GenServer` resolves cleanly, while pre-`use` `child_spec/1` is marked split.
    const start_link = elixirDefinitionInContainer(&snap, "MyWorker", "start_link", "function", "start_link/1").?;
    const init_fn = elixirDefinitionInContainer(&snap, "MyWorker", "init", "function", "init/1").?;
    const pre_cs = elixirDefinitionInContainer(&snap, "MyWorker", "child_spec", "function", "child_spec/1").?;
    const check_pre = elixirDefinitionInContainer(&snap, "MyWorker", "check_pre", "function", "check_pre/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, start_link, init_fn));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, check_pre, pre_cs));
    try expectElixirCallUnresolved(&snap, check_pre, "child_spec", "split or conflicting");

    // `MySuiteTest`: `use ExUnit.Case` + `setup` + `describe`/`test` keep `build -> fixture` intact.
    const build = elixirDefinitionInContainer(&snap, "MySuiteTest", "build", "function", "build/0").?;
    const fixture = elixirDefinitionInContainer(&snap, "MySuiteTest", "fixture", "function", "fixture/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, build, fixture));

    // Replacing `defdelegate` with `def` of the same name and arity preserves `EntityId`.
    var id_graph = try core.Graph.init(testing.allocator, "fixtures");
    defer id_graph.deinit();
    const id_unit = try id_graph.addSourceUnit("lib/del_id.ex", .elixir,
        \\defmodule DelId do
        \\  defdelegate run(x), to: Other
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&id_graph, id_unit);
    _ = try id_graph.setSourceUnitBytes(id_unit,
        \\defmodule DelId do
        \\  def run(x), do: x
        \\end
        \\
    );
    const id_out = try analyzer.indexUnit(&id_graph, id_unit);
    try testing.expectEqual(@as(usize, 2), id_out.preserved);
    try testing.expectEqual(@as(usize, 0), id_out.lost);
}

test "the elixir module projection enforces Mix visibility, .ex provider rules, and require-gated cross-unit macros" {
    try testing.expect(elixir_modules.isVisibleFrom("lib/app.ex", "lib/helper.ex"));
    try testing.expect(elixir_modules.isVisibleFrom("test/app_test.exs", "lib/helper.ex"));
    try testing.expect(elixir_modules.isVisibleFrom("test/app_test.exs", "test/support/case.ex"));
    try testing.expect(!elixir_modules.isVisibleFrom("lib/app.ex", "test/support/case.ex"));
    try testing.expect(!elixir_modules.isVisibleFrom("lib/app.ex", "lib/script.exs"));
    try testing.expect(!elixir_modules.isVisibleFrom("test/app_test.exs", "test/helper.exs"));
    try testing.expect(elixir_modules.isVisibleFrom("apps/alpha/lib/a.ex", "apps/alpha/lib/b.ex"));
    try testing.expect(!elixir_modules.isVisibleFrom("apps/alpha/lib/a.ex", "apps/beta/lib/b.ex"));

    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const provider = try graph.addSourceUnit("lib/macros.ex", .elixir,
        \\defmodule MyApp.Macros do
        \\  def pub_fn(x), do: x
        \\  defp priv_fn(x), do: x
        \\  defmacro trace(expr), do: expr
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, provider);

    const untrusted = try graph.addSourceUnit("lib/open_mod.ex", .elixir,
        \\defmodule MyApp.OpenMod do
        \\  def maybe_overridden(x), do: x
        \\  use UnknownDsl
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, untrusted);

    const script_dup = try graph.addSourceUnit("test/macros_script.exs", .elixir,
        \\defmodule MyApp.Macros do
        \\  def pub_fn(x), do: x
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, script_dup);

    const caller = try graph.addSourceUnit("lib/caller.ex", .elixir,
        \\defmodule MyApp.Caller do
        \\  alias MyApp.Macros
        \\
        \\  def without_require(x) do
        \\    Macros.pub_fn(x)
        \\    Macros.priv_fn(x)
        \\    Macros.trace(local_helper(x))
        \\    MyApp.OpenMod.maybe_overridden(x)
        \\  end
        \\
        \\  require Macros
        \\  def with_require(x) do
        \\    Macros.trace(local_helper(x))
        \\  end
        \\
        \\  defp local_helper(x), do: x
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, caller);

    var snap = try graph.publish();
    defer snap.deinit();

    const pub_fn = snap.findDefinition("lib/macros.ex", "pub_fn").?;
    const priv_fn = snap.findDefinition("lib/macros.ex", "priv_fn").?;
    const trace = snap.findDefinition("lib/macros.ex", "trace").?;
    const open_fn = snap.findDefinition("lib/open_mod.ex", "maybe_overridden").?;
    const without_req = snap.findDefinition("lib/caller.ex", "without_require").?;
    const with_req = snap.findDefinition("lib/caller.ex", "with_require").?;
    const local_helper = snap.findDefinition("lib/caller.ex", "local_helper").?;

    // `.exs` duplicate does not shadow or ambiguate `lib/macros.ex`.
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, without_req, pub_fn));
    // Private `defp` and untrusted `exports = open` stay unresolved.
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, without_req, priv_fn));
    try expectElixirCallUnresolved(&snap, without_req, "priv_fn", "private");
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, without_req, open_fn));
    try expectElixirCallUnresolved(&snap, without_req, "maybe_overridden", "untrusted macro");
    // Unrequired `defmacro` stays unresolved (though since `Macros` is not required, `local_helper(x)` IS walked as runtime arg).
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, without_req, trace));
    try expectElixirCallUnresolved(&snap, without_req, "trace", "not required");
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, without_req, local_helper));
    // Required `defmacro` resolves as a `CALLS` fact and does NOT walk its quoted argument `local_helper(x)`.
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, with_req, trace));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, with_req, local_helper));

    // Regression check: >6 defaulted parameters plus an in-body alias rebind
    // must not overflow any fixed root buffer or drop cross-unit default pairs.
    const many_defaults = try graph.addSourceUnit("lib/many_defaults.ex", .elixir,
        \\defmodule MyApp.ManyDefaults do
        \\  alias MyApp.Macros
        \\  def run(
        \\    a \\ Macros.pub_fn(1),
        \\    b \\ 2,
        \\    c \\ 3,
        \\    d \\ 4,
        \\    e \\ 5,
        \\    f \\ 6,
        \\    g \\ 7
        \\  ) when is_integer(a) do
        \\    alias Other.Mod, as: Macros
        \\    {a, b, c, d, e, f, g}
        \\  end
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, many_defaults);
    var snap2 = try graph.publish();
    defer snap2.deinit();
    const many_run = snap2.findDefinition("lib/many_defaults.ex", "run").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap2, many_run, pub_fn));
}

test "elixir indexes ExUnit.Case test, setup, setup_all, describe scopes, and ExUnit.Assertions argument walking" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const target_a = try graph.addSourceUnit("lib/target_a.ex", .elixir,
        \\defmodule App.TargetA do
        \\  def go(x), do: x + 1
        \\  def ext_cb(ctx), do: ctx
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, target_a);

    const target_b = try graph.addSourceUnit("lib/target_b.ex", .elixir,
        \\defmodule App.TargetB do
        \\  def go(x), do: x + 2
        \\  def inner_helper(x), do: x
        \\end
        \\
    );
    _ = try analyzer.indexUnit(&graph, target_b);

    const suite_unit = try graph.addSourceUnit("test/suite_test.exs", .elixir,
        \\defmodule App.SuiteTest do
        \\  use ExUnit.Case, async: true
        \\  alias App.TargetA, as: T
        \\
        \\  defp local_cb(ctx), do: ctx
        \\  defp helper(x), do: x
        \\  defp pat_fn(), do: :unused_pattern
        \\  defp guard_fn(x), do: x > 0
        \\  defp timeout_fn(), do: 100
        \\  defp msg_fn(), do: "timeout"
        \\
        \\  setup_all do
        \\    T.go(0)
        \\    :ok
        \\  end
        \\
        \\  setup [:local_cb, {T, :ext_cb}]
        \\
        \\  test "pending stub"
        \\
        \\  test "assertions and receive patterns", %{x: x} when guard_fn(x) do
        \\    assert T.go(x) == 2
        \\    refute helper(1) == 0
        \\    assert_raise RuntimeError, fn -> helper(2) end
        \\    catch_error(helper(3))
        \\    on_exit(fn -> helper(4) end)
        \\    assert_receive {:event, pat_fn()} when guard_fn(x), timeout_fn(), msg_fn()
        \\    refute_received {:event, pat_fn()}, msg_fn()
        \\  end
        \\
        \\  describe "group \"a\"" do
        \\    alias App.TargetB, as: T
        \\    import App.TargetB, only: [inner_helper: 1]
        \\
        \\    setup do
        \\      {:ok, v: T.go(10)}
        \\    end
        \\
        \\    @tag :focused
        \\    test "isolated scope", %{v: v} do
        \\      assert inner_helper(v) == T.go(v)
        \\    end
        \\  end
        \\
        \\  test "after describe" do
        \\    assert T.go(1) == inner_helper(1)
        \\  end
        \\
        \\  test "dup" do
        \\    :ok
        \\  end
        \\  test "dup" do
        \\    :again
        \\  end
        \\
        \\  test "interp #{1}" do
        \\    :skip
        \\  end
        \\end
        \\
    );
    const out = try analyzer.indexUnit(&graph, suite_unit);
    try testing.expect(out.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const go_a = snap.findDefinition("lib/target_a.ex", "go").?;
    const ext_cb = snap.findDefinition("lib/target_a.ex", "ext_cb").?;
    const go_b = snap.findDefinition("lib/target_b.ex", "go").?;
    const inner_helper = snap.findDefinition("lib/target_b.ex", "inner_helper").?;
    const local_cb = elixirDefinitionInContainer(&snap, "App.SuiteTest", "local_cb", "function", "local_cb/1").?;
    const helper = elixirDefinitionInContainer(&snap, "App.SuiteTest", "helper", "function", "helper/1").?;
    const pat_fn = elixirDefinitionInContainer(&snap, "App.SuiteTest", "pat_fn", "function", "pat_fn/0").?;
    const guard_fn = elixirDefinitionInContainer(&snap, "App.SuiteTest", "guard_fn", "function", "guard_fn/1").?;
    const timeout_fn = elixirDefinitionInContainer(&snap, "App.SuiteTest", "timeout_fn", "function", "timeout_fn/0").?;
    const msg_fn = elixirDefinitionInContainer(&snap, "App.SuiteTest", "msg_fn", "function", "msg_fn/0").?;

    const setup_all_def = elixirDefinitionInContainer(&snap, "App.SuiteTest", "setup_all", "callback", "setup_all/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, setup_all_def, go_a));

    const setup_mod = elixirDefinitionInContainer(&snap, "App.SuiteTest", "setup", "callback", "setup/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, setup_mod, local_cb));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, setup_mod, ext_cb));

    const stub = elixirDefinitionInContainer(&snap, "App.SuiteTest", "test pending stub", "test", "test pending stub/1").?;
    try testing.expectEqualStrings("public", stub.extension.get("elixir.visibility").?);

    const assertions_test = elixirDefinitionInContainer(
        &snap,
        "App.SuiteTest",
        "test assertions and receive patterns",
        "test",
        "test assertions and receive patterns/1",
    ).?;
    // `T.go(x)` inside `assert ... == 2` resolved, and subsequent `helper(1..4)` all resolved.
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, assertions_test, go_a));
    try testing.expectEqual(@as(usize, 4), countElixirCallFacts(&snap, assertions_test, helper));
    // `pat_fn()` inside `assert_receive` / `refute_received` patterns is NOT walked!
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, assertions_test, pat_fn));
    // `guard_fn(x)` walked in test head guard + `assert_receive` `when` guard => 2 calls!
    try testing.expectEqual(@as(usize, 2), countElixirCallFacts(&snap, assertions_test, guard_fn));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, assertions_test, timeout_fn));
    try testing.expectEqual(@as(usize, 2), countElixirCallFacts(&snap, assertions_test, msg_fn));

    // `describe "group \"a\""` decoded escapes and isolated inner `alias` + `import`.
    const setup_desc = elixirDefinitionInContainer(&snap, "App.SuiteTest", "setup", "callback", "setup (group \"a\")/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, setup_desc, go_b));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, setup_desc, go_a));

    const desc_test = elixirDefinitionInContainer(
        &snap,
        "App.SuiteTest",
        "test group \"a\" isolated scope",
        "test",
        "test group \"a\" isolated scope/1",
    ).?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, desc_test, inner_helper));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, desc_test, go_b));

    // `after describe` reverts to module-level `T -> App.TargetA` and has no `inner_helper` import.
    const after_desc = elixirDefinitionInContainer(&snap, "App.SuiteTest", "test after describe", "test", "test after describe/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, after_desc, go_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, after_desc, go_b));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, after_desc, inner_helper));

    // Duplicate `test "dup"` marks `elixir.split = "true"` and reports diagnostic; interpolated `test` withheld.
    const dup_test = elixirDefinitionInContainer(&snap, "App.SuiteTest", "test dup", "test", "test dup/1").?;
    try testing.expectEqualStrings("true", dup_test.extension.get("elixir.split").?);
    try testing.expect(hasDiagnostic(&snap, "duplicate ExUnit `test` `test dup`"));
    try testing.expect(hasDiagnostic(&snap, "1 module-body `test`"));
}

test "elixir resolves closed open and filtered imports while rejecting leading underscores and Kernel or local conflicts" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/open_imports_closed.ex",
        \\defmodule HelpersA do
        \\  def alpha(x), do: x
        \\  def excluded(x), do: x
        \\  def shared(x), do: x
        \\  def clash(x), do: x
        \\  def _hidden(x), do: x
        \\  def to_string(x), do: x
        \\  defmacro mac_a(ast), do: ast
        \\  def sigil_x(term, _mods), do: term
        \\end
        \\
        \\defmodule HelpersB do
        \\  def beta(x), do: x
        \\  def shared(x), do: x
        \\  defmacro mac_b(ast), do: ast
        \\end
        \\
        \\defmodule OpenConsumer do
        \\  import HelpersA, except: [excluded: 1]
        \\  import HelpersB, only: :functions
        \\
        \\  def clash(x), do: x
        \\  def local_clean(x), do: x
        \\
        \\  def exercise(x) do
        \\    y = x |> alpha() |> beta()
        \\    if y > 0 do
        \\      local_clean(y)
        \\    end
        \\    mac_a(local_clean(x))
        \\  end
        \\  def neg_excluded(x), do: excluded(x)
        \\  def neg_shared(x), do: shared(x)
        \\  def neg_clash(x), do: clash(x)
        \\  def neg_hidden(x), do: _hidden(x)
        \\  def neg_kernel(x), do: to_string(x)
        \\  def neg_mac_b(x), do: mac_b(local_clean(x))
        \\end
        \\
        \\defmodule FilteredModes do
        \\  import HelpersB, only: :macros
        \\  import HelpersA, only: :sigils
        \\  def pos(x) do
        \\    _ = sigil_x(x, [])
        \\    mac_b(x)
        \\  end
        \\  def neg_fn(x), do: beta(x)
        \\end
        \\
        \\defmodule ExplicitUnderscore do
        \\  import HelpersA, only: [_hidden: 1, to_string: 1]
        \\  def run(x), do: {_hidden(x), to_string(x)}
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const alpha = elixirDefinitionInContainer(&snap, "HelpersA", "alpha", "function", "alpha/1").?;
    const excluded = elixirDefinitionInContainer(&snap, "HelpersA", "excluded", "function", "excluded/1").?;
    const hidden = elixirDefinitionInContainer(&snap, "HelpersA", "_hidden", "function", "_hidden/1").?;
    const h_to_string = elixirDefinitionInContainer(&snap, "HelpersA", "to_string", "function", "to_string/1").?;
    const mac_a = elixirDefinitionInContainer(&snap, "HelpersA", "mac_a", "macro", "mac_a/1").?;
    const sigil_x = elixirDefinitionInContainer(&snap, "HelpersA", "sigil_x", "function", "sigil_x/2").?;
    const beta = elixirDefinitionInContainer(&snap, "HelpersB", "beta", "function", "beta/1").?;
    const mac_b = elixirDefinitionInContainer(&snap, "HelpersB", "mac_b", "macro", "mac_b/1").?;
    const local_clash = elixirDefinitionInContainer(&snap, "OpenConsumer", "clash", "function", "clash/1").?;
    const local_clean = elixirDefinitionInContainer(&snap, "OpenConsumer", "local_clean", "function", "local_clean/1").?;
    const exercise = elixirDefinitionInContainer(&snap, "OpenConsumer", "exercise", "function", "exercise/1").?;

    // Closed open imports keep `|>` and `if` (`Rule 4`) active!
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, exercise, alpha));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, exercise, beta));
    // `local_clean` walked inside `if`, and NOT walked inside `mac_a(...)`!
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, exercise, local_clean));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, exercise, mac_a));

    // `HelpersB` was imported with `only: :functions`, so `mac_b` was NOT imported!
    const neg_mac_b = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_mac_b", "function", "neg_mac_b/1").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_mac_b, mac_b));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_mac_b, local_clean));

    // Negatives: `except:`, multi-import ambiguity (`shared`), local conflict (`clash`), leading `_` (`_hidden`), and `Kernel` collision (`to_string`).
    const neg_excluded = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_excluded", "function", "neg_excluded/1").?;
    const neg_shared = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_shared", "function", "neg_shared/1").?;
    const neg_clash = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_clash", "function", "neg_clash/1").?;
    const neg_hidden = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_hidden", "function", "neg_hidden/1").?;
    const neg_kernel = elixirDefinitionInContainer(&snap, "OpenConsumer", "neg_kernel", "function", "neg_kernel/1").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_excluded, excluded));
    try expectElixirCallUnresolved(&snap, neg_shared, "shared", "open or ambiguous");
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_clash, local_clash));
    try expectElixirCallUnresolved(&snap, neg_clash, "clash", "conflicts with an imported callable");
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_hidden, hidden));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, neg_kernel, h_to_string));
    try expectElixirCallUnresolved(&snap, neg_kernel, "to_string", "collides with auto-imported `Kernel`");

    // `only: :macros` imports `mac_b` (not `beta`); `only: :sigils` imports `sigil_x`.
    const filt_pos = elixirDefinitionInContainer(&snap, "FilteredModes", "pos", "function", "pos/1").?;
    const filt_neg = elixirDefinitionInContainer(&snap, "FilteredModes", "neg_fn", "function", "neg_fn/1").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, filt_neg, beta));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, filt_pos, mac_b));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, filt_pos, sigil_x));

    // Explicit `only: [_hidden: 1, to_string: 1]` resolves `_hidden/1`, while `to_string/1` STILL collides with `Kernel`!
    const exp_run = elixirDefinitionInContainer(&snap, "ExplicitUnderscore", "run", "function", "run/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, exp_run, hidden));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, exp_run, h_to_string));
    try expectElixirCallUnresolved(&snap, exp_run, "to_string", "collides with auto-imported `Kernel`");
}

fn countElixirRefFacts(snapshot: *const core.Snapshot, from: model.Entity, to: model.Entity) usize {
    return snapshot.countRelationships(.{ .kind = .references, .source = from.id, .target = to.id, .resolution = .fact });
}

fn elixirUnresolvedRef(snapshot: *const core.Snapshot, from: model.Entity, designator: []const u8) ?model.Assertion {
    var refs = snapshot.relationships(.{ .kind = .references, .source = from.id, .designator = designator });
    while (refs.next()) |r| {
        if (!r.resolution.isFact()) return r;
    }
    return null;
}

fn expectElixirRefUnresolved(snapshot: *const core.Snapshot, from: model.Entity, designator: []const u8, fragment: []const u8) !void {
    const r = elixirUnresolvedRef(snapshot, from, designator) orelse {
        std.debug.print("expected unresolved reference `{s}` from `{s}`\n", .{ designator, from.identity.name orelse "?" });
        return error.TestExpectedReference;
    };
    if (std.mem.indexOf(u8, r.resolution.unresolved.explanation, fragment) == null) {
        std.debug.print("ref {s}: unexpected explanation: {s}\n", .{ designator, r.resolution.unresolved.explanation });
        return error.TestUnexpectedExplanation;
    }
}

test "elixir resolves function captures, defguard/defguardp, defstruct/defexception, and %Struct{} references" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/stage2_features.ex",
        \\defmodule Clock do
        \\  def now, do: 100
        \\  def default_lim, do: 50
        \\  def transform(a, b \\ 1), do: a + b
        \\  defp secret(x), do: x
        \\  defmacro pub_mac(ast), do: ast
        \\  defguard pub_guard(x) when is_integer(x) and x > 0
        \\end
        \\
        \\defmodule ImpSource do
        \\  def imported_fn(x), do: x
        \\end
        \\
        \\defmodule PlainNoStruct do
        \\  def ping, do: :pong
        \\end
        \\
        \\defmodule UntrustedStruct do
        \\  defstruct [:x]
        \\  use UnknownSchema
        \\end
        \\
        \\defmodule PreMsgError do
        \\  def message(_), do: "pre"
        \\  defexception [:code]
        \\  def check(e), do: message(e)
        \\end
        \\
        \\defmodule PostMsgError do
        \\  defexception [:code]
        \\  def message(_), do: "post"
        \\  def check(e), do: message(e)
        \\end
        \\
        \\defmodule DefaultError do
        \\  defexception [:message]
        \\  def check(e), do: message(e)
        \\end
        \\
        \\defmodule Account do
        \\  alias Clock, as: C
        \\  import ImpSource
        \\
        \\  defstruct [id: 0, created_at: C.now()]
        \\
        \\  defguard zero_ok when 0 == 0
        \\  defguard bounded(x, max \\ C.default_lim()) when is_integer(x) and x <= max
        \\  defguardp priv_guard(x) when is_integer(x) and x >= 0
        \\  defguard bad_body(x), do: x
        \\  defguard bad_pat(1) when true
        \\
        \\  def pub_self(x), do: x
        \\  defp local_fn(x), do: x
        \\  defmacrop local_mac(ast), do: ast
        \\
        \\  def captures_unreq do
        \\    {&local_fn/1, &local_mac/1, &priv_guard/1, &imported_fn/1, &C.transform/1, &__MODULE__.pub_self/1, &C.pub_mac/1, &C.pub_guard/1, &C.secret/1, &+/2, &Kernel.+/2}
        \\  end
        \\
        \\  require C
        \\  def captures_req(x) do
        \\    anon_div = &((&1 + local_fn(x)) / 2)
        \\    {anon_div, &C.pub_mac/1, &C.pub_guard/1}
        \\  end
        \\
        \\  def guard_preserves_scope(x) when bounded(x) and priv_guard(x) do
        \\    C.pub_guard(x)
        \\    if zero_ok() do
        \\      C.now()
        \\    end
        \\  end
        \\
        \\  def structs(existing, x) do
        \\    s1 = %Account{id: local_fn(x)}
        \\    s2 = %__MODULE__{s1 | id: 2}
        \\    s3 = %existing{id: local_fn(x)}
        \\    _ = {%PlainNoStruct{}, %UntrustedStruct{}, %UnindexedStruct{}}
        \\    {s2, s3}
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const clock_now = elixirDefinitionInContainer(&snap, "Clock", "now", "function", "now/0").?;
    const default_lim = elixirDefinitionInContainer(&snap, "Clock", "default_lim", "function", "default_lim/0").?;
    const transform = elixirDefinitionInContainer(&snap, "Clock", "transform", "function", "transform/2").?;
    const pub_mac = elixirDefinitionInContainer(&snap, "Clock", "pub_mac", "macro", "pub_mac/1").?;
    const pub_guard = elixirDefinitionInContainer(&snap, "Clock", "pub_guard", "macro", "pub_guard/1").?;
    const imported_fn = elixirDefinitionInContainer(&snap, "ImpSource", "imported_fn", "function", "imported_fn/1").?;

    const account_mod = elixirDefinition(&snap, "Account", "defmodule", null).?;
    try testing.expectEqualStrings("true", account_mod.extension.get("elixir.struct").?);
    try testing.expectEqualStrings("closed", account_mod.extension.get("elixir.exports").?);

    const account_struct = elixirDefinitionInContainer(&snap, "Account", "__struct__", "struct", "__struct__/0").?;
    try testing.expectEqualStrings("defstruct", account_struct.extension.get("elixir.construct").?);
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, account_struct, clock_now));

    // `defguard` / `defguardp` metadata, default expression walking, and invalid forms rejected.
    const zero_ok = elixirDefinitionInContainer(&snap, "Account", "zero_ok", "macro", "zero_ok/0").?;
    const bounded = elixirDefinitionInContainer(&snap, "Account", "bounded", "macro", "bounded/2").?;
    const priv_guard = elixirDefinitionInContainer(&snap, "Account", "priv_guard", "macro", "priv_guard/1").?;
    try testing.expectEqualStrings("defguard", zero_ok.extension.get("elixir.construct").?);
    try testing.expectEqualStrings("defguard", bounded.extension.get("elixir.construct").?);
    try testing.expectEqualStrings("1", bounded.extension.get("elixir.min_arity").?);
    try testing.expectEqualStrings("defguardp", priv_guard.extension.get("elixir.construct").?);
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, bounded, default_lim));
    try testing.expect(elixirDefinitionInContainer(&snap, "Account", "bad_body", "macro", "bad_body/1") == null);
    try testing.expect(elixirDefinitionInContainer(&snap, "Account", "bad_pat", "macro", "bad_pat/1") == null);
    try testing.expect(hasDiagnostic(&snap, "2 module-body `defguard`"));

    // `defexception` pre/post user `def message/1` resolves without splitting, while injected default stays withheld.
    const pre_msg = elixirDefinitionInContainer(&snap, "PreMsgError", "message", "function", "message/1").?;
    const pre_chk = elixirDefinitionInContainer(&snap, "PreMsgError", "check", "function", "check/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, pre_chk, pre_msg));
    const post_msg = elixirDefinitionInContainer(&snap, "PostMsgError", "message", "function", "message/1").?;
    const post_chk = elixirDefinitionInContainer(&snap, "PostMsgError", "check", "function", "check/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, post_chk, post_msg));
    const def_chk = elixirDefinitionInContainer(&snap, "DefaultError", "check", "function", "check/1").?;
    try expectElixirCallUnresolved(&snap, def_chk, "message", "conditionally or dynamically defines");

    // Captures without `require C`: local/imported/remote functions resolve; remote macro & guard require `require`!
    const local_fn = elixirDefinitionInContainer(&snap, "Account", "local_fn", "function", "local_fn/1").?;
    const local_mac = elixirDefinitionInContainer(&snap, "Account", "local_mac", "macro", "local_mac/1").?;
    const pub_self = elixirDefinitionInContainer(&snap, "Account", "pub_self", "function", "pub_self/1").?;
    const caps_unreq = elixirDefinitionInContainer(&snap, "Account", "captures_unreq", "function", "captures_unreq/0").?;
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, local_fn));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, local_mac));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, priv_guard));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, imported_fn));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, transform));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_unreq, pub_self));
    try testing.expectEqual(@as(usize, 0), countElixirRefFacts(&snap, caps_unreq, pub_mac));
    try testing.expectEqual(@as(usize, 0), countElixirRefFacts(&snap, caps_unreq, pub_guard));
    try expectElixirRefUnresolved(&snap, caps_unreq, "pub_mac", "not required");
    try expectElixirRefUnresolved(&snap, caps_unreq, "pub_guard", "not required");
    try expectElixirRefUnresolved(&snap, caps_unreq, "secret", "private");
    try testing.expectEqualStrings("C", elixirUnresolvedRef(&snap, caps_unreq, "pub_mac").?.claim.relationship.target.designator.qualifier.?);

    // Captures after `require C` + `&((&1 + local_fn(x)) / 2)` division anonymous capture!
    const caps_req = elixirDefinitionInContainer(&snap, "Account", "captures_req", "function", "captures_req/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, caps_req, local_fn));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_req, pub_mac));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, caps_req, pub_guard));

    // Calling `defguard` / `defguardp` does NOT taint subsequent `if` or alias `C.now()`.
    const guard_scope = elixirDefinitionInContainer(&snap, "Account", "guard_preserves_scope", "function", "guard_preserves_scope/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, guard_scope, bounded));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, guard_scope, priv_guard));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, guard_scope, pub_guard));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, guard_scope, zero_ok));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, guard_scope, clock_now));

    // `%Account{}` and `%__MODULE__{}` emit 2 `REFERENCES` facts to `Account`, `%existing{}` emits 0, and field calls walk!
    const structs_fn = elixirDefinitionInContainer(&snap, "Account", "structs", "function", "structs/2").?;
    try testing.expectEqual(@as(usize, 2), countElixirRefFacts(&snap, structs_fn, account_mod));
    try testing.expectEqual(@as(usize, 2), countElixirCallFacts(&snap, structs_fn, local_fn));
    try expectElixirRefUnresolved(&snap, structs_fn, "PlainNoStruct", "does not declare a covered");
    try expectElixirRefUnresolved(&snap, structs_fn, "UntrustedStruct", "untrusted macro");
    try expectElixirRefUnresolved(&snap, structs_fn, "UnindexedStruct", "not established");
    try testing.expectEqual(@as(usize, 3), snap.countRelationships(.{
        .kind = .references,
        .source = structs_fn.id,
        .resolution = .unresolved,
    }));
}

test "elixir indexes defprotocol signatures and single-target and inline defimpl containers" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/protocols.ex",
        \\defprotocol App.Serializable do
        \\  @doc "encodes item"
        \\  @fallback_to_any true
        \\  def encode(item, opts \\ [])
        \\end
        \\
        \\defmodule App.NotAProto do
        \\  def nope(x), do: x
        \\end
        \\
        \\defmodule App.User do
        \\  defstruct [:name]
        \\  def format_name(u), do: u.name
        \\end
        \\
        \\defimpl App.Serializable, for: App.User do
        \\  def encode(u, _opts), do: App.User.format_name(u)
        \\end
        \\
        \\defimpl App.Serializable, for: Integer do
        \\  def encode(i, _opts), do: i
        \\end
        \\
        \\defimpl App.Serializable, for: [Atom, BitString] do
        \\  def encode(x, _opts), do: x
        \\end
        \\
        \\defimpl App.Serializable do
        \\  def encode(x, _opts), do: x
        \\end
        \\
        \\defimpl App.NotAProto, for: App.User do
        \\  def nope(u), do: u
        \\end
        \\
        \\defmodule App.Outer do
        \\  defprotocol InnerProto do
        \\    def tag(x)
        \\  end
        \\
        \\  defmodule SubItem do
        \\    defstruct [:k]
        \\    defimpl App.Serializable do
        \\      def encode(s, _opts), do: s.k
        \\    end
        \\  end
        \\
        \\  defimpl InnerProto, for: SubItem do
        \\    def tag(s), do: s.k
        \\  end
        \\
        \\  def dispatch(x) do
        \\    {App.Serializable.encode(x), InnerProto.tag(x), &App.Serializable.encode/1}
        \\  end
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const ser_proto = elixirDefinition(&snap, "App.Serializable", "defprotocol", null).?;
    try testing.expectEqualStrings("App.Serializable", ser_proto.extension.get("elixir.module").?);
    try testing.expectEqualStrings("closed", ser_proto.extension.get("elixir.exports").?);
    const proto_encode = elixirDefinitionInContainer(&snap, "App.Serializable", "encode", "function", "encode/2").?;
    try testing.expectEqualStrings("1", proto_encode.extension.get("elixir.min_arity").?);

    const user_mod = elixirDefinition(&snap, "App.User", "defmodule", null).?;
    const fmt_name = elixirDefinitionInContainer(&snap, "App.User", "format_name", "function", "format_name/1").?;

    // Top-level `defimpl App.Serializable, for: App.User` references BOTH protocol and struct module!
    const user_impl = elixirDefinition(&snap, "App.Serializable.App.User", "defimpl", null).?;
    try testing.expectEqualStrings("App.Serializable.App.User", user_impl.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, user_impl, ser_proto));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, user_impl, user_mod));
    const user_impl_encode = elixirDefinitionInContainer(&snap, "App.Serializable.App.User", "encode", "function", "encode/2").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, user_impl_encode, fmt_name));

    // Built-in `for: Integer` references `App.Serializable` and emits NO unresolved reference for `Integer`!
    const int_impl = elixirDefinition(&snap, "App.Serializable.Integer", "defimpl", null).?;
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, int_impl, ser_proto));
    try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{
        .kind = .references,
        .source = int_impl.id,
        .resolution = .unresolved,
    }));

    // Multi-target `for: [Atom, BitString]` now emits two `defimpl` entities referencing `App.Serializable` (ADR 021),
    // and top-level `defimpl` without `for:` is reported as `1 top-level defimpl`!
    const atom_impl = elixirDefinition(&snap, "App.Serializable.Atom", "defimpl", null).?;
    try testing.expectEqualStrings("App.Serializable.Atom", atom_impl.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, atom_impl, ser_proto));
    const bs_impl = elixirDefinition(&snap, "App.Serializable.BitString", "defimpl", null).?;
    try testing.expectEqualStrings("App.Serializable.BitString", bs_impl.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, bs_impl, ser_proto));
    try testing.expect(hasDiagnostic(&snap, "1 top-level `defimpl`"));

    // `defimpl App.NotAProto, for: App.User` rejects `defmodule` as protocol target!
    const bad_proto_impl = elixirDefinition(&snap, "App.NotAProto.App.User", "defimpl", null).?;
    try expectElixirRefUnresolved(&snap, bad_proto_impl, "App.NotAProto", "not a `defprotocol`");
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, bad_proto_impl, user_mod));

    // Nested `InnerProto` (`App.Outer.InnerProto`), inline `defimpl App.Serializable` inside `SubItem`,
    // and nested `defimpl InnerProto, for: SubItem` (`App.Outer.InnerProto.App.Outer.SubItem` — NOT double-prefixed!).
    const inner_proto = elixirDefinition(&snap, "InnerProto", "defprotocol", null).?;
    try testing.expectEqualStrings("App.Outer.InnerProto", inner_proto.extension.get("elixir.module").?);
    const inner_tag = elixirDefinitionInContainer(&snap, "InnerProto", "tag", "function", "tag/1").?;

    const sub_item = elixirDefinition(&snap, "SubItem", "defmodule", null).?;
    const inline_impl = elixirDefinition(&snap, "App.Serializable", "defimpl", null).?;
    try testing.expectEqualStrings("App.Serializable.App.Outer.SubItem", inline_impl.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, inline_impl, ser_proto));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, inline_impl, sub_item));

    const nested_impl = elixirDefinition(&snap, "InnerProto.SubItem", "defimpl", null).?;
    try testing.expectEqualStrings("App.Outer.InnerProto.App.Outer.SubItem", nested_impl.extension.get("elixir.module").?);
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, nested_impl, inner_proto));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, nested_impl, sub_item));

    // Protocol calls and captures strictly target `defprotocol` signatures, NEVER guessing a `defimpl`!
    const dispatch = elixirDefinitionInContainer(&snap, "App.Outer", "dispatch", "function", "dispatch/1").?;
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, dispatch, proto_encode));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, dispatch, user_impl_encode));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, dispatch, inner_tag));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, dispatch, proto_encode));
    try testing.expectEqual(@as(usize, 0), snap.countApproximateAssertions());
}

test "elixir resolves @behaviour REFERENCES to defmodule and defprotocol and rejects defimpl" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/behaviours.ex",
        \\defmodule App.Adapter do
        \\  def ping, do: :pong
        \\end
        \\
        \\defprotocol App.Codec do
        \\  def dump(x)
        \\end
        \\
        \\defimpl App.Codec, for: App.Adapter do
        \\  def dump(x), do: x
        \\end
        \\
        \\defmodule App.Worker do
        \\  alias App.Adapter, as: A
        \\  @behaviour A
        \\  @behaviour App.Codec
        \\  @behaviour App.Codec.App.Adapter
        \\  @behaviour GenServer
        \\  @behaviour :gen_server
        \\  @behaviour get_beh()
        \\
        \\  def ping, do: A.ping()
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const adapter = elixirDefinition(&snap, "App.Adapter", "defmodule", null).?;
    const codec = elixirDefinition(&snap, "App.Codec", "defprotocol", null).?;
    const worker = elixirDefinition(&snap, "App.Worker", "defmodule", null).?;

    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, worker, adapter));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, worker, codec));
    try expectElixirRefUnresolved(&snap, worker, "App.Codec.App.Adapter", "is a `defimpl`");
    try expectElixirRefUnresolved(&snap, worker, "GenServer", "not established in any visible");
    try expectElixirRefUnresolved(&snap, worker, "gen_server", "Erlang or atom module");
    try expectElixirRefUnresolved(&snap, worker, "", "could not be resolved");
    // Valid `@behaviour` attributes are consumed without `module_attribute` unsupported diagnostics.
    try testing.expect(!hasDiagnostic(&snap, "module_attribute"));
    try testing.expectEqual(@as(usize, 0), snap.countApproximateAssertions());
}

test "elixir supports import Kernel except: with structural guard, Rule 4 gating, and except: accumulation" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const outcome = try indexElixir(&analyzer, &graph, "lib/kernel_except.ex",
        \\defmodule App.Custom do
        \\  def length(x), do: x
        \\  def to_string(x), do: x
        \\  def a, do: 1
        \\  def b, do: 2
        \\  def c, do: 3
        \\end
        \\
        \\defmodule App.UseExcept do
        \\  import Kernel, except: [length: 1], warn: false
        \\  import Kernel, except: [to_string: 1]
        \\  import App.Custom
        \\  import App.Custom, except: [a: 0]
        \\  import App.Custom, except: [b: 0]
        \\
        \\  def run(x) do
        \\    {length(x), to_string(x), &length/1, c()}
        \\  end
        \\  def call_a, do: a()
        \\  def call_b, do: b()
        \\
        \\  import Kernel
        \\  def after_reset(x), do: length(x)
        \\end
        \\
        \\defmodule App.Rule4Gated do
        \\  import Kernel, except: [|>: 2, if: 2, +: 2]
        \\  def helper(x), do: x
        \\
        \\  def blocked_pipe(x), do: x |> helper()
        \\  def blocked_if(x), do: if(helper(x), do: helper(x))
        \\  def blocked_plus(x), do: helper(x) + 1
        \\  def direct(x), do: helper(x)
        \\end
        \\
        \\defmodule App.StructuralExcluded do
        \\  import Kernel, except: [defp: 2]
        \\  def foo, do: :ok
        \\end
        \\
    );
    try testing.expect(outcome.applied);

    var snap = try graph.publish();
    defer snap.deinit();

    const custom_len = elixirDefinitionInContainer(&snap, "App.Custom", "length", "function", "length/1").?;
    const custom_str = elixirDefinitionInContainer(&snap, "App.Custom", "to_string", "function", "to_string/1").?;
    const custom_a = elixirDefinitionInContainer(&snap, "App.Custom", "a", "function", "a/0").?;
    const custom_b = elixirDefinitionInContainer(&snap, "App.Custom", "b", "function", "b/0").?;
    const custom_c = elixirDefinitionInContainer(&snap, "App.Custom", "c", "function", "c/0").?;

    const run = elixirDefinitionInContainer(&snap, "App.UseExcept", "run", "function", "run/1").?;
    const call_a = elixirDefinitionInContainer(&snap, "App.UseExcept", "call_a", "function", "call_a/0").?;
    const call_b = elixirDefinitionInContainer(&snap, "App.UseExcept", "call_b", "function", "call_b/0").?;
    // Both accumulated `Kernel` exclusions allow `App.Custom.length/1`, `to_string/1`, and `&length/1` to resolve!
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, run, custom_len));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, run, custom_str));
    try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, run, custom_len));
    // Accumulated non-Kernel `except:` blocks BOTH `a/0` and `b/0`, while `c/0` still resolves!
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, call_a, custom_a));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, call_b, custom_b));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, run, custom_c));

    // Bare `import Kernel` restores `Kernel.length/1`, so `length(x)` collides with `Kernel` again!
    const after_reset = elixirDefinitionInContainer(&snap, "App.UseExcept", "after_reset", "function", "after_reset/1").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, after_reset, custom_len));
    try expectElixirCallUnresolved(&snap, after_reset, "length", "collides with auto-imported `Kernel`");

    // Excluded Rule 4 operators/macros (`|>/2`, `if/2`, `+/2`) do NOT walk arguments under Rule 4,
    // while `direct/1` still resolves `helper/1` because `Kernel` meaning stays established!
    const helper = elixirDefinitionInContainer(&snap, "App.Rule4Gated", "helper", "function", "helper/1").?;
    const blocked_pipe = elixirDefinitionInContainer(&snap, "App.Rule4Gated", "blocked_pipe", "function", "blocked_pipe/1").?;
    const blocked_if = elixirDefinitionInContainer(&snap, "App.Rule4Gated", "blocked_if", "function", "blocked_if/1").?;
    const blocked_plus = elixirDefinitionInContainer(&snap, "App.Rule4Gated", "blocked_plus", "function", "blocked_plus/1").?;
    const direct = elixirDefinitionInContainer(&snap, "App.Rule4Gated", "direct", "function", "direct/1").?;
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, blocked_pipe, helper));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, blocked_if, helper));
    try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, blocked_plus, helper));
    try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, direct, helper));

    // Excluding structural `defp/2` withdraws `Kernel` meaning on `App.StructuralExcluded`.
    const struct_exc = elixirDefinition(&snap, "App.StructuralExcluded", "defmodule", null).?;
    try testing.expectEqualStrings("open", struct_exc.extension.get("elixir.exports").?);
    try testing.expect(elixirDefinitionInContainer(&snap, "App.StructuralExcluded", "foo", "function", "foo/0") == null);
    try testing.expectEqual(@as(usize, 0), snap.countApproximateAssertions());
}

test "elixir indexes multi-target defimpl with per-target REFERENCES, identity stability, and duplicate/empty rejection" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const v1 =
        \\defprotocol App.Fmt do
        \\  def show(x)
        \\end
        \\
        \\defmodule App.A do
        \\  defstruct [:x]
        \\end
        \\
        \\defmodule App.B do
        \\  defstruct [:x]
        \\end
        \\
        \\defmodule App.C do
        \\  defstruct [:x]
        \\end
        \\
        \\defimpl App.Fmt, for: [App.A, App.B, Integer] do
        \\  def show(v), do: __MODULE__.finish(v)
        \\  def finish(v), do: v
        \\end
        \\
        \\defmodule App.Host do
        \\  alias App.A
        \\  defimpl App.Fmt, for: [A, App.A] do
        \\    def show(v), do: v
        \\  end
        \\  defimpl App.Fmt, for: [] do
        \\    def show(v), do: v
        \\  end
        \\  defimpl App.Fmt, for: [App.C] do
        \\    def show(v), do: v
        \\  end
        \\end
        \\
    ;
    const unit = try graph.addSourceUnit("lib/multi_impl.ex", .elixir, v1);
    try testing.expect((try analyzer.indexUnit(&graph, unit)).applied);

    var a_impl_id: core.model.EntityId = undefined;
    var b_impl_id: core.model.EntityId = undefined;
    var a_show_id: core.model.EntityId = undefined;
    {
        var snap = try graph.publish();
        defer snap.deinit();

        const proto = elixirDefinition(&snap, "App.Fmt", "defprotocol", null).?;
        const mod_a = elixirDefinition(&snap, "App.A", "defmodule", null).?;
        const mod_b = elixirDefinition(&snap, "App.B", "defmodule", null).?;
        const mod_c = elixirDefinition(&snap, "App.C", "defmodule", null).?;

        const a_impl = elixirDefinition(&snap, "App.Fmt.App.A", "defimpl", null).?;
        const b_impl = elixirDefinition(&snap, "App.Fmt.App.B", "defimpl", null).?;
        const int_impl = elixirDefinition(&snap, "App.Fmt.Integer", "defimpl", null).?;
        const c_impl = elixirDefinition(&snap, "App.Fmt.App.C", "defimpl", null).?;
        a_impl_id = a_impl.id;
        b_impl_id = b_impl.id;

        try testing.expectEqualStrings("App.Fmt.App.A", a_impl.extension.get("elixir.module").?);
        try testing.expectEqualStrings("App.Fmt.App.B", b_impl.extension.get("elixir.module").?);
        try testing.expectEqualStrings("App.Fmt.Integer", int_impl.extension.get("elixir.module").?);
        // Nested `defimpl App.Fmt, for: [App.C]` inside `App.Host` is NOT double-prefixed!
        try testing.expectEqualStrings("App.Fmt.App.C", c_impl.extension.get("elixir.module").?);

        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, a_impl, proto));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, a_impl, mod_a));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, b_impl, proto));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, b_impl, mod_b));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, int_impl, proto));
        try testing.expectEqual(@as(usize, 0), snap.countRelationships(.{ .kind = .references, .source = int_impl.id, .resolution = .unresolved }));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, c_impl, proto));
        try testing.expectEqual(@as(usize, 1), countElixirRefFacts(&snap, c_impl, mod_c));

        // `__MODULE__.finish(v)` inside `App.Fmt.App.A` resolves to `App.Fmt.App.A.finish/1`!
        const a_show = elixirDefinitionInContainer(&snap, "App.Fmt.App.A", "show", "function", "show/1").?;
        const a_finish = elixirDefinitionInContainer(&snap, "App.Fmt.App.A", "finish", "function", "finish/1").?;
        const b_show = elixirDefinitionInContainer(&snap, "App.Fmt.App.B", "show", "function", "show/1").?;
        const b_finish = elixirDefinitionInContainer(&snap, "App.Fmt.App.B", "finish", "function", "finish/1").?;
        a_show_id = a_show.id;
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, a_show, a_finish));
        try testing.expectEqual(@as(usize, 0), countElixirCallFacts(&snap, a_show, b_finish));
        try testing.expectEqual(@as(usize, 1), countElixirCallFacts(&snap, b_show, b_finish));

        // Alias-colliding `[A, App.A]` and empty `[]` inside `App.Host` are rejected as `2 module-body defimpl`!
        try testing.expect(hasDiagnostic(&snap, "2 module-body `defimpl`"));
        try testing.expectEqual(@as(usize, 0), snap.countApproximateAssertions());
    }

    // Reordering `[App.B, App.A, Integer]` preserves EntityIds for `App.Fmt.App.A`, `App.Fmt.App.B`, and `show/1`!
    const v2 =
        \\defprotocol App.Fmt do
        \\  def show(x)
        \\end
        \\
        \\defmodule App.A do
        \\  defstruct [:x]
        \\end
        \\
        \\defmodule App.B do
        \\  defstruct [:x]
        \\end
        \\
        \\defimpl App.Fmt, for: [App.B, App.A, Integer] do
        \\  def show(v), do: __MODULE__.finish(v)
        \\  def finish(v), do: v
        \\end
        \\
    ;
    _ = try graph.setSourceUnitBytes(unit, v2);
    try testing.expect((try analyzer.indexUnit(&graph, unit)).applied);
    {
        var snap = try graph.publish();
        defer snap.deinit();
        try testing.expectEqual(a_impl_id, elixirDefinition(&snap, "App.Fmt.App.A", "defimpl", null).?.id);
        try testing.expectEqual(b_impl_id, elixirDefinition(&snap, "App.Fmt.App.B", "defimpl", null).?.id);
        try testing.expectEqual(a_show_id, elixirDefinitionInContainer(&snap, "App.Fmt.App.A", "show", "function", "show/1").?.id);
    }

    // Allocation-failure safety across `@behaviour`, `import Kernel, except:`, and multi-target `defimpl`.
    const oom_src =
        \\defprotocol P do
        \\  def f(x)
        \\end
        \\defmodule M do
        \\  import Kernel, except: [length: 1]
        \\  @behaviour P
        \\  def f(x), do: x
        \\end
        \\defimpl P, for: [M, Atom] do
        \\  def f(x), do: x
        \\end
        \\
    ;
    var oom_parser = try ts.Parser.init(.elixir);
    defer oom_parser.deinit();
    var oom_tree = try oom_parser.parse(oom_src, null);
    defer oom_tree.deinit();

    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: std.mem.Allocator, tree_val: ts.Tree, src: []const u8) !void {
            const pairs = try elixir.referencedPairs(gpa, tree_val.root(), src);
            defer {
                for (pairs) |p| {
                    gpa.free(p.module);
                    gpa.free(p.callable);
                }
                gpa.free(pairs);
            }
            var builder = core.contract.BatchBuilder.init(gpa, @fromBackingInt(@intCast(1)), elixir.capabilities);
            defer builder.deinit();
            try elixir.analyze(&builder, .{ .unit = .{
                .id = @fromBackingInt(@intCast(1)),
                .path = "lib/oom.ex",
                .language = .elixir,
                .bytes = src,
            } }, tree_val, .empty);
        }
    }.run, .{ oom_tree, oom_src });
}

test "Swift signatures keep overload identities across body edits and report changed ones as lost" {
    var analyzer = Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const unit = try graph.addSourceUnit("Sample.swift", .swift,
        \\private struct Box {
        \\    func greet(to name: String) -> String { name }
        \\    func decode() -> Int { 1 }
        \\    func decode() -> String { "" }
        \\    static func n() {}
        \\    func n() {}
        \\    static func s() {}
        \\}
        \\
    );
    const first = try analyzer.indexUnit(&graph, unit);
    try testing.expect(first.applied);
    try testing.expectEqual(@as(usize, 7), first.created);

    const edits = [_]struct { source: []const u8, preserved: usize, lost: usize }{
        // Bodies of both members of each pair and an internal parameter name.
        .{ .source = "private struct Box {\n func greet(to who: String) -> String { who + \"\" }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() { _ = 1 }\n func n() { _ = 2 }\n static func s() {}\n}\n", .preserved = 7, .lost = 0 },
        // Argument label.
        .{ .source = "private struct Box {\n func greet(from who: String) -> String { who }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() {}\n static func s() {}\n}\n", .preserved = 6, .lost = 1 },
        // Parameter type.
        .{ .source = "private struct Box {\n func greet(from who: Int) -> String { \"\" }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() {}\n static func s() {}\n}\n", .preserved = 6, .lost = 1 },
        // Return type.
        .{ .source = "private struct Box {\n func greet(from who: Int) -> Int { who }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() {}\n static func s() {}\n}\n", .preserved = 6, .lost = 1 },
        // `async`.
        .{ .source = "private struct Box {\n func greet(from who: Int) -> Int { who }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() async {}\n static func s() {}\n}\n", .preserved = 6, .lost = 1 },
        // `static`.
        .{ .source = "private struct Box {\n func greet(from who: Int) -> Int { who }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() async {}\n func s() {}\n}\n", .preserved = 6, .lost = 1 },
        // Type rename.
        .{ .source = "private struct Crate {\n func greet(from who: Int) -> Int { who }\n func decode() -> Int { 2 }\n func decode() -> String { \"x\" }\n static func n() {}\n func n() async {}\n func s() {}\n}\n", .preserved = 0, .lost = 7 },
    };
    for (edits) |edit| {
        _ = try graph.setSourceUnitBytes(unit, edit.source);
        const outcome = try analyzer.indexUnit(&graph, unit);
        try testing.expect(outcome.applied);
        try testing.expectEqual(edit.preserved, outcome.preserved);
        try testing.expectEqual(edit.lost, outcome.lost);
    }

    _ = try graph.setSourceUnitBytes(unit, "private struct Crate { func f(");
    try testing.expect(!(try analyzer.indexUnit(&graph, unit)).applied);
    var snapshot = try graph.publish();
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 1), snapshot.countDiagnostics(.analysis_failed));
    try testing.expect(snapshot.findDefinition("Sample.swift", "Crate") == null);
}

/// Every Kotlin closed-root step that owns memory, on one allocator: inventory
/// extraction, scope tracking, reader hints, the aspects `Upkeep` compares,
/// and a move to another root that drops the reader's hints.
fn kotlinScopeOomProbe(
    gpa: Allocator,
    graph: *core.Graph,
    units: [2]model.SourceUnitId,
    trees: [2]ts.Tree,
    sources: [2][]const u8,
) !void {
    var scope = try kotlin_scope.Scope.initWithRoots(gpa, &.{ "mod_a", "mod_b" }, &.{"build"});
    defer scope.deinit();
    const paths = [2][]const u8{ "mod_a/Library.kt", "mod_a/Reader.kt" };
    for (units, trees, sources, paths) |unit, tree, source, path| {
        try scope.trackUnit(unit, .kotlin, path);
        try scope.noteInventory(unit, try kotlin.extractUnitInventory(gpa, tree.root(), source));
    }
    try scope.noteScopeReader(0, units[1]);
    try scope.noteNameReader(0, "sample", "top", units[1]);
    try scope.noteMemberReader(0, "sample", "Token", "value", units[1]);

    var aspects: std.ArrayList(kotlin_scope.Aspect) = .empty;
    defer {
        kotlin_scope.freeAspects(gpa, &aspects);
        aspects.deinit(gpa);
    }
    try kotlin_scope.aspectsOf(graph, &scope, units[0], gpa, &aspects);
    // Every string an aspect owns is exercised: package, name, and member,
    // the nested classifier and the import-bound superclass included.
    var member_aspects: usize = 0;
    var chain_aspects: usize = 0;
    for (aspects.items) |aspect| {
        if (aspect.kind == .class_member and std.mem.eql(u8, aspect.member, "value")) member_aspects += 1;
        if (aspect.kind == .type_nested or aspect.kind == .type_super) chain_aspects += 1;
    }
    try testing.expectEqual(@as(usize, 1), member_aspects);
    try testing.expectEqual(@as(usize, 3), chain_aspects);

    // The rule 1, 2 and 3 lookups a reader's analysis makes, hints
    // included. The graph holds no definition, so the imported function is
    // found and then refused as no current graph definition, as is the
    // receiver type `Token`. Rule 3 settles the reader's own `Mine`.
    {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const context = try kotlin_types.Resolver.context(&scope, graph, 0, units[1], trees[1].root(), sources[1], scratch.allocator());
        try testing.expect(context.scoped);
        try testing.expectEqual(@as(usize, 6), context.types.len);
        try testing.expectEqual(@as(usize, 2), context.calls.len);
        try testing.expectEqual(@as(usize, 2), context.receiver_calls.len);
        for (context.receiver_calls) |call| {
            if (std.mem.eql(u8, call.query.member, "ping")) {
                try testing.expectEqualStrings("Mine", call.answer.local.owner);
                try testing.expectEqualStrings("ping", call.answer.local.member);
            } else {
                try testing.expectEqualStrings("value", call.query.member);
                try testing.expect(std.mem.indexOf(u8, call.answer.unresolved, "not a current graph definition") != null);
            }
        }
        try testing.expectEqual(@as(usize, 1), (try scope.readersOfMember(0, "sample", "Mine", "ping", gpa)).len);
        for (context.calls) |call| {
            if (std.mem.eql(u8, call.name, "helper")) {
                try testing.expectEqualStrings("helper", call.answer.local);
            } else {
                try testing.expectEqualStrings("go", call.name);
                try testing.expect(std.mem.indexOf(u8, call.answer.unresolved, "not a current graph definition") != null);
            }
        }
        try testing.expectEqual(@as(usize, 1), (try scope.readersOfName(0, "sample", "top", gpa)).len);
    }

    try scope.moveUnit(units[1], .kotlin, "mod_b/Reader.kt");
    try testing.expectEqual(@as(?kotlin_scope.ScopeId, 1), scope.scopeOfUnit(units[1]));
    try testing.expectEqual(@as(usize, 0), (try scope.readersOfName(0, "sample", "top", gpa)).len);
    try kotlin_scope.aspectsOf(graph, &scope, units[1], gpa, &aspects);
}

test "Kotlin closed-root bookkeeping that fails at any allocation leaks nothing" {
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();
    const sources = [2][]const u8{
        \\package sample
        \\import other.Base as Root
        \\open class Token : Root() {
        \\    class Nested
        \\    companion object {}
        \\    fun value(): String = "x"
        \\}
        \\fun top() {}
        \\
        ,
        \\package sample
        \\import sample.Token as Alias
        \\import sample.top as go
        \\fun read(t: Alias, p: Token?): Token = p!!
        \\class Sub : Token() {
        \\    fun keep(x: Alias): Nested? = null
        \\}
        \\fun call() = go()
        \\fun local() = helper()
        \\fun helper() = 1
        \\fun viaParam(t: Alias): String = t.value()
        \\fun viaMine(m: Mine) = m.ping()
        \\class Mine {
        \\    fun ping() = 1
        \\}
        \\
        ,
    };
    const units = [2]model.SourceUnitId{
        try graph.addSourceUnit("mod_a/Library.kt", .kotlin, sources[0]),
        try graph.addSourceUnit("mod_a/Reader.kt", .kotlin, sources[1]),
    };
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var trees: [2]ts.Tree = undefined;
    trees[0] = try parser.parse(sources[0], null);
    defer trees[0].deinit();
    trees[1] = try parser.parse(sources[1], null);
    defer trees[1].deinit();
    for (units) |unit| {
        try graph.markAnalyzed(unit);
        try testing.expectEqual(core.graph.UnitAnalysis.current, graph.unit(unit).?.analysis());
    }

    try testing.checkAllAllocationFailures(
        testing.allocator,
        kotlinScopeOomProbe,
        .{ &graph, units, trees, sources },
    );
}

test {
    _ = kotlin_scope;
    _ = kotlin;
}
