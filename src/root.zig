//! The assembled vertical slice: a local semantic index over a set of source
//! units, built and maintained in memory.
//!
//! Everything a consumer can ask is answered from a published `Snapshot`. The
//! frontends and the parser sit behind `Analyzer` and contribute assertions;
//! they are never the source of an answer.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const core = @import("semidx_core");
pub const ts = @import("semidx_tree_sitter");
pub const frontends = @import("semidx_frontends");
pub const source = @import("semidx_source");

pub const model = core.model;
pub const contract = core.contract;
pub const reconcile = core.reconcile;
pub const Graph = core.Graph;
pub const Snapshot = core.Snapshot;
pub const Analyzer = frontends.Analyzer;
pub const python_coverage = @import("python_coverage.zig");

test {
    _ = python_coverage;
}

/// The language a source unit is presented to analysis as, from its path.
/// Returns null for paths no frontend in this build covers.
///
/// One table, owned by `source/languages`. A second one here would drift.
pub const languageForPath = source.languageForPath;

/// Test-only counters for what keeping the graph current costs.
///
/// A dependent that is never reanalyzed is stale, and a dependent reanalyzed on
/// every edit is a scan wearing the word incremental. Both are correct-looking
/// from the outside, so the write path needs numbers the way the query path does
/// (`core.graph.work`). Rounds and reanalyses are kept apart because they are
/// two different costs: rounds measure how far along the dependency chain one
/// change reached, reanalyses how much work that reach turned into.
///
/// Counts accumulate until `reset`, except `propagation_rounds`, which keeps the
/// deepest chain any single batch walked in that window.
///
/// Outside a test build every call here compiles away.
pub const work = struct {
    /// Units reanalyzed by upkeep because something they read changed.
    pub var upkeep_reanalyses: usize = 0;
    /// The most propagation rounds one batch spent.
    pub var propagation_rounds: u32 = 0;
    /// Whether any batch stopped at `dependencies.max_propagation_rounds`.
    pub var propagation_exhausted: bool = false;

    pub fn reset() void {
        upkeep_reanalyses = 0;
        propagation_rounds = 0;
        propagation_exhausted = false;
    }

    inline fn reanalysis() void {
        if (!builtin.is_test) return;
        upkeep_reanalyses += 1;
    }

    inline fn propagation(rounds: u32, exhausted: bool) void {
        if (!builtin.is_test) return;
        if (rounds > propagation_rounds) propagation_rounds = rounds;
        if (exhausted) propagation_exhausted = true;
    }
};

pub const Index = struct {
    graph: Graph,
    analyzer: Analyzer,

    pub const Options = struct {
        kotlin_closed_roots: []const []const u8 = &.{},
        excluded_directories: []const []const u8 = &source.scan.default_excluded_directories,
    };

    pub fn init(gpa: Allocator, repository_path: []const u8) !Index {
        return initAfter(gpa, repository_path, .{});
    }

    pub fn initWithOptions(
        gpa: Allocator,
        repository_path: []const u8,
        options: Options,
    ) !Index {
        return initAfterWithOptions(gpa, repository_path, .{}, options);
    }

    /// An empty index that issues none of the ids an earlier index for the same
    /// consumer issued. See `Graph.IdFloor`.
    pub fn initAfter(gpa: Allocator, repository_path: []const u8, floor: Graph.IdFloor) !Index {
        return initAfterWithOptions(gpa, repository_path, floor, .{});
    }

    pub fn initAfterWithOptions(
        gpa: Allocator,
        repository_path: []const u8,
        floor: Graph.IdFloor,
        options: Options,
    ) !Index {
        var analyzer = try Analyzer.initWithKotlinRoots(
            gpa,
            Analyzer.default_budget,
            options.kotlin_closed_roots,
            options.excluded_directories,
        );
        errdefer analyzer.deinit();
        const graph = try Graph.initAfter(gpa, repository_path, floor);
        return .{
            .graph = graph,
            .analyzer = analyzer,
        };
    }

    pub fn kotlinClosedRoots(self: *const Index) []const []u8 {
        return self.analyzer.kotlin_scope.roots.items;
    }

    pub fn kotlinClosureStatus(
        self: *const Index,
        scope_id: frontends.kotlin_scope.ScopeId,
    ) frontends.kotlin_scope.ClosureBlocker {
        return self.analyzer.kotlin_scope.closureStatus(&self.graph, scope_id);
    }

    pub fn kotlinRootAvailable(
        self: *const Index,
        scope_id: frontends.kotlin_scope.ScopeId,
    ) bool {
        return self.analyzer.kotlin_scope.rootAvailable(scope_id);
    }

    pub fn setKotlinRootAvailable(
        self: *Index,
        scope_id: frontends.kotlin_scope.ScopeId,
        available: bool,
    ) !void {
        if (!self.analyzer.kotlin_scope.setRootAvailable(scope_id, available)) return;
        var upkeep = try Upkeep.begin(self, &.{});
        defer upkeep.deinit();
        upkeep.step += 1;
        try upkeep.noteChangedKotlinScope(scope_id);
        try upkeep.finish(null);
    }

    pub fn deinit(self: *Index) void {
        self.analyzer.deinit();
        self.graph.deinit();
        self.* = undefined;
    }

    /// Registers a source unit and analyzes it, then reanalyzes units whose
    /// Java package bindings it changed.
    pub fn addUnit(
        self: *Index,
        path: []const u8,
        language: model.Language,
        bytes: []const u8,
    ) !model.SourceUnitId {
        var upkeep = try Upkeep.begin(self, &.{});
        defer upkeep.deinit();
        const unit = try self.registerUnit(path, language, bytes, &upkeep);
        try upkeep.finish(null);
        return unit;
    }

    fn registerUnit(
        self: *Index,
        path: []const u8,
        language: model.Language,
        bytes: []const u8,
        upkeep: *Upkeep,
    ) !model.SourceUnitId {
        const unit = try self.graph.addSourceUnit(path, language, bytes);
        try self.analyzer.kotlin_scope.trackUnit(unit, language, path);
        try self.analyzeAdded(unit, upkeep);
        return unit;
    }

    /// Analyzes a unit that was registered in this batch and never analyzed.
    fn analyzeAdded(self: *Index, unit: model.SourceUnitId, upkeep: *Upkeep) !void {
        upkeep.before.clearRetainingCapacity();
        upkeep.shape_before.clearRetainingCapacity();
        upkeep.elixir_shape_before.clearRetainingCapacity();
        frontends.kotlin_scope.freeAspects(self.graph.gpa, &upkeep.kotlin_shape_before);
        _ = try self.analyzer.indexUnit(&self.graph, unit);
        try upkeep.recordAnalysis(unit);
    }

    /// Applies an edit to one unit and reconciles only that unit's semantic
    /// region against the existing graph, then reanalyzes what read it.
    ///
    /// The two steps are separate revisions on purpose. Ingestion establishes
    /// the unit's new contents first, which marks the unit's existing analysis
    /// stale; analysis then either makes it current again or leaves it stale.
    /// An edit whose analysis fails therefore cannot leave earlier facts
    /// answering questions about source that no longer exists.
    pub fn applyEdit(
        self: *Index,
        unit: model.SourceUnitId,
        bytes: []const u8,
    ) !reconcile.Outcome {
        var upkeep = try Upkeep.begin(self, &.{unit});
        defer upkeep.deinit();
        const outcome = try self.editUnit(unit, bytes, &upkeep);
        try upkeep.finish(null);
        return outcome;
    }

    fn editUnit(
        self: *Index,
        unit: model.SourceUnitId,
        bytes: []const u8,
        upkeep: *Upkeep,
    ) !reconcile.Outcome {
        try upkeep.captureBefore(unit);
        _ = try self.graph.setSourceUnitBytes(unit, bytes);
        const outcome = try self.analyzer.indexUnit(&self.graph, unit);
        try upkeep.recordAnalysis(unit);
        return outcome;
    }

    /// What one scan did to the graph.
    pub const ScanOutcome = struct {
        unchanged: usize = 0,
        changed: usize = 0,
        renamed: usize = 0,
        added: usize = 0,
        removed: usize = 0,
        /// Units a frontend was asked to read. The number that matters: it must
        /// track what changed, not how large the repository is.
        analyzed: usize = 0,
        /// Moves the scan declined to claim because the content did not
        /// identify one unit. Those units appear as removals and additions.
        ambiguous_renames: usize = 0,
        /// Units reanalyzed not because they changed but because something they
        /// had read did, or because the Java package bindings they resolve
        /// names against changed.
        invalidated: usize = 0,
    };

    /// Applies a scan of the source tree to the graph.
    ///
    /// The first scan against an empty index is all additions; every later one
    /// is reconciled against what the index already holds. A unit is reanalyzed
    /// when its contents changed, and when it moved to another directory: since
    /// [ADR 008](../docs/adr/008_java_visibility_boundaries.md) a unit's place
    /// is an input to its analysis, so a file that arrives somewhere else
    /// resolves names differently even though not a byte of it changed. A move
    /// within one directory changes nothing a frontend reads and is not
    /// re-read, and neither is an untouched file.
    ///
    /// Order matters. Removals go first so that a unit renamed onto a path a
    /// departing unit still occupies has somewhere to land.
    pub fn applyScan(self: *Index, found: source.SourceScan) !ScanOutcome {
        const gpa = self.graph.gpa;

        var known_records: std.ArrayList(core.graph.SourceUnitRecord) = .empty;
        defer known_records.deinit(gpa);
        try self.graph.knownUnits(&known_records, gpa);

        var known: std.ArrayList(source.registry.KnownUnit) = .empty;
        defer known.deinit(gpa);
        try known.ensureTotalCapacity(gpa, known_records.items.len);
        for (known_records.items) |record| {
            known.appendAssumeCapacity(.{ .id = record.id, .identity = record.identity() });
        }

        var correspondence = try source.registry.reconcile(gpa, known.items, found.units);
        defer correspondence.deinit();

        var outcome: ScanOutcome = .{ .ambiguous_renames = correspondence.ambiguous.len };

        // Dependency propagation reads the declarations as they stand before
        // the scan: a removal forgets every declaration naming the unit, which
        // is exactly the information needed to find what read it.
        var seeds: std.ArrayList(model.SourceUnitId) = .empty;
        defer seeds.deinit(gpa);
        for (correspondence.decisions) |decision| {
            switch (decision) {
                // An addition has nothing pointing at it yet: a declaration
                // names a unit, and no unit can have named one that did not
                // exist. A move changes no contents, but a unit that found it
                // by path read where it was.
                .changed, .renamed => |match| try seeds.append(gpa, match.id),
                .removed => |id| try seeds.append(gpa, id),
                else => {},
            }
        }
        var upkeep = try Upkeep.begin(self, seeds.items);
        defer upkeep.deinit();

        const kt_count = self.analyzer.kotlin_scope.rootCount();
        const prev_kt_scan_blocked = if (kt_count > 0)
            try gpa.dupe(bool, self.analyzer.kotlin_scope.scan_blocked)
        else
            &.{};
        defer if (kt_count > 0) gpa.free(prev_kt_scan_blocked);
        if (kt_count > 0) {
            self.analyzer.kotlin_scope.resetScanBlockers();
            for (found.diagnostics) |diagnostic| {
                self.analyzer.kotlin_scope.noteScanDiagnostic(diagnostic.path, diagnostic.message);
            }
            for (prev_kt_scan_blocked, self.analyzer.kotlin_scope.scan_blocked, 0..) |was, now, sid| {
                if (was != now) {
                    upkeep.step += 1;
                    try upkeep.noteChangedKotlinScope(@intCast(sid));
                }
            }
        }

        for (correspondence.decisions) |decision| {
            switch (decision) {
                .removed => |id| {
                    try upkeep.captureBefore(id);
                    try self.graph.removeSourceUnit(id);
                    self.analyzer.kotlin_scope.untrackUnit(id);
                    try upkeep.recordRemoval();
                    outcome.removed += 1;
                },
                else => {},
            }
        }
        // Renames are applied before additions so a unit moving off a path
        // vacates it first. Which of them the frontends must re-read is decided
        // here, while the old path is still readable, and acted on after every
        // other unit in the batch has been analyzed.
        var moved: std.ArrayList(model.SourceUnitId) = .empty;
        defer moved.deinit(gpa);
        var moved_old_py_mods: std.ArrayList([]u8) = .empty;
        defer {
            for (moved_old_py_mods.items) |m| gpa.free(m);
            moved_old_py_mods.deinit(gpa);
        }
        var moved_kt_scopes: std.ArrayList(frontends.kotlin_scope.ScopeId) = .empty;
        defer moved_kt_scopes.deinit(gpa);
        for (correspondence.decisions) |decision| {
            switch (decision) {
                .renamed => |match| {
                    const destination = found.units[match.scan_index].path;
                    const rec = self.graph.unit(match.id);
                    const origin = if (rec) |r| r.path else "";
                    const lang: model.Language = if (rec) |r| r.language else .java;
                    const is_python = lang == .python;
                    const old_kt_scope = self.analyzer.kotlin_scope.scopeOfUnit(match.id);
                    // For Python, the filename stem IS the module name, so any
                    // path change (even in the same directory) changes the module
                    // name and must notify readers of both old and new names.
                    if (is_python) {
                        if (try frontends.python_modules.anyModuleNameOf(&self.graph, match.id, gpa)) |m| {
                            try moved_old_py_mods.append(gpa, m);
                        }
                    }

                    try self.analyzer.kotlin_scope.moveUnit(match.id, lang, destination);
                    const new_kt_scope = self.analyzer.kotlin_scope.scopeOfUnit(match.id);
                    if (old_kt_scope != new_kt_scope) {
                        if (old_kt_scope) |sid| try moved_kt_scopes.append(gpa, sid);
                        if (new_kt_scope) |sid| try moved_kt_scopes.append(gpa, sid);
                    }

                    const relocated = relocatedPath(origin, destination) or
                        (is_python and !std.mem.eql(u8, origin, destination)) or
                        old_kt_scope != new_kt_scope;
                    _ = try self.graph.setSourceUnitPath(match.id, destination);
                    outcome.renamed += 1;
                    if (relocated) try moved.append(gpa, match.id);
                },
                else => {},
            }
        }
        // Every addition is registered before anything is analyzed, so a unit
        // that names another by path finds it whatever order the scan lists
        // them in. Analysis order still matters; `Upkeep` accounts for it.
        var added: std.ArrayList(model.SourceUnitId) = .empty;
        defer added.deinit(gpa);
        for (correspondence.decisions) |decision| {
            switch (decision) {
                .added => |scan_index| {
                    const unit = found.units[scan_index];
                    const uid = try self.graph.addSourceUnit(unit.path, unit.language, unit.bytes);
                    try self.analyzer.kotlin_scope.trackUnit(uid, unit.language, unit.path);
                    try added.append(gpa, uid);
                },
                else => {},
            }
        }
        var next_added: usize = 0;
        for (correspondence.decisions) |decision| {
            switch (decision) {
                .unchanged => outcome.unchanged += 1,
                .changed => |match| {
                    const unit = found.units[match.scan_index];
                    _ = try self.editUnit(match.id, unit.bytes, &upkeep);
                    outcome.changed += 1;
                    outcome.analyzed += 1;
                },
                .added => {
                    try self.analyzeAdded(added.items[next_added], &upkeep);
                    next_added += 1;
                    outcome.added += 1;
                    outcome.analyzed += 1;
                },
                else => {},
            }
        }

        // Last, because a relocated unit resolves names against whatever the
        // rest of the batch established, and because what it now exposes has to
        // reach the units that may see it differently.
        if (moved.items.len != 0) {
            for (moved.items) |unit| {
                _ = try self.analyzer.indexUnit(&self.graph, unit);
                outcome.analyzed += 1;
            }
            try upkeep.recordRenames(moved.items, moved_old_py_mods.items, moved_kt_scopes.items);
        } else if (moved_kt_scopes.items.len != 0) {
            try upkeep.recordRenames(&.{}, &.{}, moved_kt_scopes.items);
        }

        try upkeep.finish(&outcome);
        try self.recordScanDiagnostics(found, correspondence);
        return outcome;
    }

    /// Records what the scan declined to ingest and what it declined to decide,
    /// replacing the previous scan's account rather than accumulating beside it.
    fn recordScanDiagnostics(
        self: *Index,
        found: source.SourceScan,
        correspondence: source.registry.Correspondence,
    ) !void {
        const gpa = self.graph.gpa;
        self.graph.dropScanDiagnostics();

        for (found.diagnostics) |diagnostic| {
            const message = try std.fmt.allocPrint(
                gpa,
                "{s}: {s}",
                .{ diagnostic.path, diagnostic.message },
            );
            defer gpa.free(message);
            try self.graph.addDiagnostic(diagnostic.kind, null, core.graph.ingestion, message);
        }

        for (correspondence.ambiguous) |ambiguity| {
            const message = try std.fmt.allocPrint(
                gpa,
                "{d} removed and {d} added source units share identical contents, " ++
                    "so no move could be established between them",
                .{ ambiguity.removed_units, ambiguity.added_units },
            );
            defer gpa.free(message);
            try self.graph.addDiagnostic(
                .unsupported_construct,
                null,
                core.graph.ingestion,
                message,
            );
        }
    }

    /// Moves a unit to a new path. Nothing inside it loses its identity, and a
    /// unit that found it by its old path is reanalyzed.
    ///
    /// The moved unit is reanalyzed too when it lands in another directory. Its
    /// bytes did not change, but where it sits decides which other units it may
    /// resolve names to, so its own claims are as out of date as a reader's
    /// ([ADR 008](../docs/adr/008_java_visibility_boundaries.md),
    /// [Follow-up 015](../docs/followups/015_unit_path_change_does_not_reanalyze.md)).
    pub fn renameUnit(
        self: *Index,
        unit: model.SourceUnitId,
        path: []const u8,
    ) !void {
        const rec = self.graph.unit(unit);
        const origin = if (rec) |r| r.path else "";
        const lang: model.Language = if (rec) |r| r.language else .java;
        const is_python = lang == .python;
        const old_py_mod = if (is_python)
            try frontends.python_modules.anyModuleNameOf(&self.graph, unit, self.graph.gpa)
        else
            null;
        defer if (old_py_mod) |m| self.graph.gpa.free(m);

        const old_kt_scope = self.analyzer.kotlin_scope.scopeOfUnit(unit);
        try self.analyzer.kotlin_scope.moveUnit(unit, lang, path);
        const new_kt_scope = self.analyzer.kotlin_scope.scopeOfUnit(unit);

        var kt_scopes_buf: [2]frontends.kotlin_scope.ScopeId = undefined;
        var kt_scopes_len: usize = 0;
        if (old_kt_scope != new_kt_scope) {
            if (old_kt_scope) |sid| {
                kt_scopes_buf[kt_scopes_len] = sid;
                kt_scopes_len += 1;
            }
            if (new_kt_scope) |sid| {
                kt_scopes_buf[kt_scopes_len] = sid;
                kt_scopes_len += 1;
            }
        }

        const relocated = relocatedPath(origin, path) or
            (is_python and !std.mem.eql(u8, origin, path)) or
            old_kt_scope != new_kt_scope;
        var upkeep = try Upkeep.begin(self, &.{unit});
        defer upkeep.deinit();
        _ = try self.graph.setSourceUnitPath(unit, path);
        if (relocated) {
            _ = try self.analyzer.indexUnit(&self.graph, unit);
            const old_slice: []const []const u8 = if (old_py_mod) |m| &.{m} else &.{};
            try upkeep.recordRenames(&.{unit}, old_slice, kt_scopes_buf[0..kt_scopes_len]);
        }
        try upkeep.finish(null);
    }

    /// Takes a unit out of the index, removing what it introduced, then
    /// reanalyzes what read it.
    pub fn removeUnit(self: *Index, unit: model.SourceUnitId) !void {
        var upkeep = try Upkeep.begin(self, &.{unit});
        defer upkeep.deinit();
        try upkeep.captureBefore(unit);
        try self.graph.removeSourceUnit(unit);
        self.analyzer.kotlin_scope.untrackUnit(unit);
        try upkeep.recordRemoval();
        try upkeep.finish(null);
    }

    pub fn publish(self: *Index) !Snapshot {
        return self.graph.publish();
    }
};

/// The directory part of a root-relative path, or the empty string when it has
/// none.
///
/// It is what decides whether a move is semantically a move: a Java source root
/// is the unit's directory with its package directories stripped, and a Zig
/// local import resolves against the same directory, so two paths sharing one
/// directory are read identically by every frontend here.
fn directoryOf(path: []const u8) []const u8 {
    const cut = std.mem.lastIndexOfScalar(u8, path, '/') orelse return "";
    return path[0..cut];
}

/// Whether moving `origin` to `destination` can change visibility or cross-unit
/// provider eligibility (different directory, or a different file extension such
/// as `.ex` vs `.exs`).
fn relocatedPath(origin: []const u8, destination: []const u8) bool {
    return !std.mem.eql(u8, directoryOf(origin), directoryOf(destination)) or
        !std.mem.eql(u8, std.fs.path.extension(origin), std.fs.path.extension(destination));
}

/// Keeps cross-unit facts current across one batch of source changes: a single
/// edit, addition, or removal, or a whole scan.
///
/// Two things can make a unit's analysis out of date without its own contents
/// changing, and each has its own mechanism:
///
/// - A unit it read changed or moved. Its dependency declarations say so, and
///   they are read once, before the batch touches anything. A declaration
///   made during the batch counts too: a unit analyzed before a unit it read
///   was analyzed in the same batch read the provider's earlier state.
/// - The set of top-level classes its Java package exports changed. No
///   declaration can say so, because a name that was unresolved read no
///   provider — the provider did not exist yet. So each step that removes or
///   analyzes a unit compares that unit's exports before and after, and a
///   package whose exports changed owes its other Java units a reanalysis.
///
/// Order within a batch matters and is tracked: a unit analyzed before a later
/// step changed its package saw the old bindings and is read again, while a
/// unit analyzed after the last change already saw the final ones and is not.
/// Reanalysis cannot change exports — they depend only on a unit's own
/// contents — so one round settles the batch.
/// How many times one batch will reanalyze what a previous round changed.
///
/// A supertype chain makes reanalysis able to change what a later reader sees,
/// so a batch no longer settles in one round. The bound is small because the
/// chains it follows are: a walk is capped at 16 links, and a repository whose
/// hierarchies need more rounds than this is reported rather than chased.
const max_upkeep_rounds: u32 = 8;

/// A `Class.method` aspect that changed, and the step it changed at. The
/// class-level aspect has an empty method name.
const ChangedAspect = struct {
    class: []const u8,
    method: []const u8,
    step: u64,
};

/// An Elixir `Module.callable` aspect that changed, and the step it changed at.
/// The module-level aspect has an empty callable name.
const ChangedElixirAspect = struct {
    module: []const u8,
    callable: []const u8,
    step: u64,
};

const Upkeep = struct {
    index: *Index,
    gpa: Allocator,
    /// Counts removals and own-content analyses, in the order they happen.
    step: u64,
    /// The step at which each unit was last analyzed in this batch.
    analyzed_at: std.AutoHashMapUnmanaged(model.SourceUnitId, u64),
    /// The latest step that changed each package's exports. Keys are borrowed
    /// from the graph's interned strings.
    changed_packages: std.StringHashMapUnmanaged(u64),
    /// The unit being changed, before and after the step.
    before: std.ArrayList(frontends.java_packages.Export),
    after: std.ArrayList(frontends.java_packages.Export),
    /// The Java class shape the same unit exposed, before and after that step.
    /// Kept apart from the package export above because they answer different
    /// questions: a package export changes what a *name* can mean, a class
    /// shape changes what a *call* on a named class can select. Folding a
    /// method edit into the package channel would reanalyze every declarer and
    /// importer of the package for a change none of them can see.
    shape_before: std.ArrayList(frontends.java_members.Aspect),
    shape_after: std.ArrayList(frontends.java_members.Aspect),
    /// `Class.method` aspects whose answer may have changed, and when.
    changed_shapes: std.ArrayList(ChangedAspect),
    /// The Elixir module and callable shapes the same unit exposed, before and
    /// after that step.
    elixir_shape_before: std.ArrayList(frontends.elixir_modules.Aspect),
    elixir_shape_after: std.ArrayList(frontends.elixir_modules.Aspect),
    /// Elixir `Module.callable` aspects whose answer may have changed, and when.
    changed_elixir_shapes: std.ArrayList(ChangedElixirAspect),
    /// The Python module export shapes the same unit exposed, before and after.
    python_shape_before: std.ArrayList(frontends.python_modules.Aspect),
    python_shape_after: std.ArrayList(frontends.python_modules.Aspect),
    /// Dotted Python module names whose export surface changed, and when.
    changed_python_modules: std.StringHashMapUnmanaged(u64),
    /// Explicit-root Kotlin scope, package, declaration, and member shapes.
    kotlin_shape_before: std.ArrayList(frontends.kotlin_scope.Aspect),
    kotlin_shape_after: std.ArrayList(frontends.kotlin_scope.Aspect),
    changed_kotlin_scopes: std.AutoHashMapUnmanaged(frontends.kotlin_scope.ScopeId, u64),
    changed_kotlin_names: std.StringHashMapUnmanaged(u64),
    changed_kotlin_members: std.StringHashMapUnmanaged(u64),
    /// Units owed reanalysis because a unit they read is changing.
    dependents: []const model.SourceUnitId,
    exhausted: bool,

    fn begin(index: *Index, seeds: []const model.SourceUnitId) !Upkeep {
        const gpa = index.graph.gpa;
        var dependents: []const model.SourceUnitId = &.{};
        var exhausted = false;
        if (seeds.len != 0 and index.graph.dependencies.count() != 0) {
            const propagation = try index.graph.dependencies.propagate(gpa, seeds);
            dependents = propagation.affected;
            exhausted = propagation.exhausted;
            work.propagation(propagation.rounds, propagation.exhausted);
        }
        return .{
            .index = index,
            .gpa = gpa,
            .step = 0,
            .analyzed_at = .empty,
            .changed_packages = .empty,
            .before = .empty,
            .after = .empty,
            .shape_before = .empty,
            .shape_after = .empty,
            .changed_shapes = .empty,
            .elixir_shape_before = .empty,
            .elixir_shape_after = .empty,
            .changed_elixir_shapes = .empty,
            .python_shape_before = .empty,
            .python_shape_after = .empty,
            .changed_python_modules = .empty,
            .kotlin_shape_before = .empty,
            .kotlin_shape_after = .empty,
            .changed_kotlin_scopes = .empty,
            .changed_kotlin_names = .empty,
            .changed_kotlin_members = .empty,
            .dependents = dependents,
            .exhausted = exhausted,
        };
    }

    fn deinit(self: *Upkeep) void {
        self.analyzed_at.deinit(self.gpa);
        self.changed_packages.deinit(self.gpa);
        self.before.deinit(self.gpa);
        self.after.deinit(self.gpa);
        self.shape_before.deinit(self.gpa);
        self.shape_after.deinit(self.gpa);
        self.changed_shapes.deinit(self.gpa);
        self.elixir_shape_before.deinit(self.gpa);
        self.elixir_shape_after.deinit(self.gpa);
        self.changed_elixir_shapes.deinit(self.gpa);
        frontends.python_modules.freeAspects(self.gpa, &self.python_shape_before);
        self.python_shape_before.deinit(self.gpa);
        frontends.python_modules.freeAspects(self.gpa, &self.python_shape_after);
        self.python_shape_after.deinit(self.gpa);
        var py_it = self.changed_python_modules.keyIterator();
        while (py_it.next()) |key| self.gpa.free(key.*);
        self.changed_python_modules.deinit(self.gpa);
        frontends.kotlin_scope.freeAspects(self.gpa, &self.kotlin_shape_before);
        self.kotlin_shape_before.deinit(self.gpa);
        frontends.kotlin_scope.freeAspects(self.gpa, &self.kotlin_shape_after);
        self.kotlin_shape_after.deinit(self.gpa);
        self.changed_kotlin_scopes.deinit(self.gpa);
        var kt_name_it = self.changed_kotlin_names.keyIterator();
        while (kt_name_it.next()) |key| self.gpa.free(key.*);
        self.changed_kotlin_names.deinit(self.gpa);
        var kt_mem_it = self.changed_kotlin_members.keyIterator();
        while (kt_mem_it.next()) |key| self.gpa.free(key.*);
        self.changed_kotlin_members.deinit(self.gpa);
        self.gpa.free(self.dependents);
        self.* = undefined;
    }

    /// Reads what `unit` exports, and what shape it exposes, before it changes.
    fn captureBefore(self: *Upkeep, unit: model.SourceUnitId) !void {
        self.before.clearRetainingCapacity();
        try frontends.java_packages.exportsOf(&self.index.graph, unit, self.gpa, &self.before);
        self.shape_before.clearRetainingCapacity();
        try frontends.java_members.aspectsOf(&self.index.graph, unit, self.gpa, &self.shape_before);
        try frontends.java_hierarchy.annotateChains(&self.index.graph, self.shape_before.items, self.gpa);
        self.elixir_shape_before.clearRetainingCapacity();
        try frontends.elixir_modules.aspectsOf(&self.index.graph, unit, self.gpa, &self.elixir_shape_before);
        frontends.python_modules.freeAspects(self.gpa, &self.python_shape_before);
        try frontends.python_modules.aspectsOf(&self.index.graph, &self.index.analyzer.python_modules, unit, self.gpa, &self.python_shape_before);
        frontends.kotlin_scope.freeAspects(self.gpa, &self.kotlin_shape_before);
        try frontends.kotlin_scope.aspectsOf(&self.index.graph, &self.index.analyzer.kotlin_scope, unit, self.gpa, &self.kotlin_shape_before);
    }

    /// The captured unit left the index and exports nothing now.
    fn recordRemoval(self: *Upkeep) !void {
        self.step += 1;
        self.after.clearRetainingCapacity();
        self.shape_after.clearRetainingCapacity();
        self.elixir_shape_after.clearRetainingCapacity();
        frontends.python_modules.freeAspects(self.gpa, &self.python_shape_after);
        frontends.kotlin_scope.freeAspects(self.gpa, &self.kotlin_shape_after);
        try self.markChanges();
    }

    /// `unit` was just analyzed against its own contents.
    fn recordAnalysis(self: *Upkeep, unit: model.SourceUnitId) !void {
        self.step += 1;
        try self.analyzed_at.put(self.gpa, unit, self.step);
        self.after.clearRetainingCapacity();
        try frontends.java_packages.exportsOf(&self.index.graph, unit, self.gpa, &self.after);
        self.shape_after.clearRetainingCapacity();
        try frontends.java_members.aspectsOf(&self.index.graph, unit, self.gpa, &self.shape_after);
        try frontends.java_hierarchy.annotateChains(&self.index.graph, self.shape_after.items, self.gpa);
        self.elixir_shape_after.clearRetainingCapacity();
        try frontends.elixir_modules.aspectsOf(&self.index.graph, unit, self.gpa, &self.elixir_shape_after);
        frontends.python_modules.freeAspects(self.gpa, &self.python_shape_after);
        try frontends.python_modules.aspectsOf(&self.index.graph, &self.index.analyzer.python_modules, unit, self.gpa, &self.python_shape_after);
        frontends.kotlin_scope.freeAspects(self.gpa, &self.kotlin_shape_after);
        try frontends.kotlin_scope.aspectsOf(&self.index.graph, &self.index.analyzer.kotlin_scope, unit, self.gpa, &self.kotlin_shape_after);
        try self.markChanges();
    }

    /// The units that were just reanalyzed after landing in other directories.
    ///
    /// A move changes no byte, so the before/after comparison the other steps
    /// use would find nothing: a class keeps its package, its name, its methods
    /// and their modifiers wherever the file sits. What it changes is who may
    /// resolve a name to it, and none of those records that. So everything the
    /// moved units expose is marked changed outright. It is broader than a
    /// comparison would be, and a reader that reanalyzes to the same answer
    /// costs a pass and changes no claim, which is the direction this channel
    /// is allowed to err in.
    ///
    /// They share one step, because they do share one: every path in the batch
    /// was set before any of them was analyzed, so each of them read the final
    /// places of all of them. Numbering them in sequence would make each one
    /// owe the ones analyzed before it a second pass for a change none of them
    /// can see.
    fn recordRenames(
        self: *Upkeep,
        units: []const model.SourceUnitId,
        old_py_mods: []const []const u8,
        moved_kt_scopes: []const frontends.kotlin_scope.ScopeId,
    ) !void {
        self.step += 1;
        for (old_py_mods) |old_mod| {
            try self.noteMovedPythonModule(old_mod);
        }
        for (moved_kt_scopes) |sid| {
            try self.noteChangedKotlinScope(sid);
        }
        var elixir_names: std.ArrayList([]const u8) = .empty;
        defer elixir_names.deinit(self.gpa);
        for (units) |unit| {
            try self.analyzed_at.put(self.gpa, unit, self.step);

            self.after.clearRetainingCapacity();
            try frontends.java_packages.exportsOf(&self.index.graph, unit, self.gpa, &self.after);
            for (self.after.items) |declared| {
                try self.changed_packages.put(self.gpa, declared.package, self.step);
            }

            self.shape_after.clearRetainingCapacity();
            try frontends.java_members.aspectsOf(&self.index.graph, unit, self.gpa, &self.shape_after);
            try frontends.java_hierarchy.annotateChains(&self.index.graph, self.shape_after.items, self.gpa);
            for (self.shape_after.items) |aspect| {
                try self.noteChangedAspect(aspect.class, aspect.method);
            }

            elixir_names.clearRetainingCapacity();
            try frontends.elixir_modules.anyModuleNamesOf(&self.index.graph, unit, self.gpa, &elixir_names);
            for (elixir_names.items) |module_name| {
                try self.noteChangedElixirAspect(module_name, "");
            }

            if (try frontends.python_modules.anyModuleNameOf(&self.index.graph, unit, self.gpa)) |py_mod| {
                defer self.gpa.free(py_mod);
                try self.noteMovedPythonModule(py_mod);
            }

            if (self.index.analyzer.kotlin_scope.scopeOfUnit(unit)) |sid| {
                try self.noteChangedKotlinScope(sid);
            }
        }
    }

    fn noteChangedKotlinScope(self: *Upkeep, scope_id: frontends.kotlin_scope.ScopeId) !void {
        try self.changed_kotlin_scopes.put(self.gpa, scope_id, self.step);
    }

    fn noteChangedKotlinName(
        self: *Upkeep,
        scope_id: frontends.kotlin_scope.ScopeId,
        package: []const u8,
        name: []const u8,
    ) !void {
        const key = try std.fmt.allocPrint(self.gpa, "{d}\x00{s}\x00{s}", .{ scope_id, package, name });
        const gop = self.changed_kotlin_names.getOrPut(self.gpa, key) catch |err| {
            self.gpa.free(key);
            return err;
        };
        if (gop.found_existing) {
            self.gpa.free(key);
        }
        gop.value_ptr.* = self.step;
    }

    fn noteChangedKotlinMember(
        self: *Upkeep,
        scope_id: frontends.kotlin_scope.ScopeId,
        package: []const u8,
        owner: []const u8,
        member: []const u8,
    ) !void {
        const key = try std.fmt.allocPrint(self.gpa, "{d}\x00{s}\x00{s}\x00{s}", .{ scope_id, package, owner, member });
        const gop = self.changed_kotlin_members.getOrPut(self.gpa, key) catch |err| {
            self.gpa.free(key);
            return err;
        };
        if (gop.found_existing) {
            self.gpa.free(key);
        }
        gop.value_ptr.* = self.step;
    }

    fn markKotlinShapeMissing(
        self: *Upkeep,
        from: []const frontends.kotlin_scope.Aspect,
        against: []const frontends.kotlin_scope.Aspect,
    ) !void {
        outer: for (from) |candidate| {
            for (against) |other| {
                if (candidate.eql(other)) continue :outer;
            }
            switch (candidate.kind) {
                .unit_scope, .package_surface => try self.noteChangedKotlinScope(candidate.scope),
                .top_type,
                .top_callable,
                .class_shape,
                .type_nested,
                .type_super,
                => try self.noteChangedKotlinName(candidate.scope, candidate.package, candidate.name),
                .class_member => try self.noteChangedKotlinMember(candidate.scope, candidate.package, candidate.name, candidate.member),
            }
        }
    }

    /// A module appeared or went away at this name, and with it a member of every
    /// package above it.
    fn noteMovedPythonModule(self: *Upkeep, module_name: []const u8) !void {
        try self.noteChangedPythonModule(module_name);
        try frontends.python_modules.eachMemberKey(self.gpa, module_name, self, noteChangedPythonModule);
    }

    fn noteChangedPythonModule(self: *Upkeep, module_name: []const u8) Allocator.Error!void {
        const gop = try self.changed_python_modules.getOrPut(self.gpa, module_name);
        if (!gop.found_existing) {
            errdefer _ = self.changed_python_modules.remove(module_name);
            gop.key_ptr.* = try self.gpa.dupe(u8, module_name);
        }
        gop.value_ptr.* = self.step;
    }

    fn markPythonShapeMissing(
        self: *Upkeep,
        from: []const frontends.python_modules.Aspect,
        against: []const frontends.python_modules.Aspect,
    ) !void {
        for (from) |a| {
            var found = false;
            for (against) |b| {
                if (frontends.python_modules.Aspect.eql(a, b)) {
                    found = true;
                    break;
                }
            }
            if (!found) try self.noteChangedPythonModule(a.module_name);
        }
    }

    /// Every package with an export in one of `before` and `after` but not the
    /// other changed at this step.
    fn markChanges(self: *Upkeep) !void {
        try self.markMissing(self.before.items, self.after.items);
        try self.markMissing(self.after.items, self.before.items);
        try self.markShapeMissing(self.shape_before.items, self.shape_after.items);
        try self.markShapeMissing(self.shape_after.items, self.shape_before.items);
        try self.markElixirShapeMissing(self.elixir_shape_before.items, self.elixir_shape_after.items);
        try self.markElixirShapeMissing(self.elixir_shape_after.items, self.elixir_shape_before.items);
        try self.markPythonShapeMissing(self.python_shape_before.items, self.python_shape_after.items);
        try self.markPythonShapeMissing(self.python_shape_after.items, self.python_shape_before.items);
        try self.markKotlinShapeMissing(self.kotlin_shape_before.items, self.kotlin_shape_after.items);
        try self.markKotlinShapeMissing(self.kotlin_shape_after.items, self.kotlin_shape_before.items);
    }

    /// Every aspect present on one side and not answered identically on the
    /// other changed at this step. The comparison is over one unit's own
    /// classes and methods, which is work the edit already pays to analyze.
    fn markShapeMissing(
        self: *Upkeep,
        from: []const frontends.java_members.Aspect,
        against: []const frontends.java_members.Aspect,
    ) !void {
        outer: for (from) |candidate| {
            for (against) |other| {
                if (candidate.eql(other)) continue :outer;
            }
            try self.noteChangedAspect(candidate.class, candidate.method);
        }
    }

    fn noteChangedAspect(self: *Upkeep, class: []const u8, method: []const u8) !void {
        for (self.changed_shapes.items) |*existing| {
            if (!std.mem.eql(u8, existing.class, class)) continue;
            if (!std.mem.eql(u8, existing.method, method)) continue;
            existing.step = self.step;
            return;
        }
        try self.changed_shapes.append(self.gpa, .{
            .class = class,
            .method = method,
            .step = self.step,
        });
    }

    fn markElixirShapeMissing(
        self: *Upkeep,
        from: []const frontends.elixir_modules.Aspect,
        against: []const frontends.elixir_modules.Aspect,
    ) !void {
        outer: for (from) |candidate| {
            for (against) |other| {
                if (candidate.eql(other)) continue :outer;
            }
            try self.noteChangedElixirAspect(candidate.module, candidate.callable);
        }
    }

    fn noteChangedElixirAspect(self: *Upkeep, module_name: []const u8, callable_name: []const u8) !void {
        for (self.changed_elixir_shapes.items) |*existing| {
            if (!std.mem.eql(u8, existing.module, module_name)) continue;
            if (!std.mem.eql(u8, existing.callable, callable_name)) continue;
            existing.step = self.step;
            return;
        }
        try self.changed_elixir_shapes.append(self.gpa, .{
            .module = module_name,
            .callable = callable_name,
            .step = self.step,
        });
    }

    fn markMissing(
        self: *Upkeep,
        from: []const frontends.java_packages.Export,
        against: []const frontends.java_packages.Export,
    ) !void {
        outer: for (from) |candidate| {
            for (against) |other| {
                if (candidate.eql(other)) continue :outer;
            }
            try self.changed_packages.put(self.gpa, candidate.package, self.step);
        }
    }

    /// Reanalyzes every unit the batch left out of date, each once.
    fn finish(self: *Upkeep, outcome: ?*Index.ScanOutcome) !void {
        const graph = &self.index.graph;
        var owed: std.ArrayList(model.SourceUnitId) = .empty;
        defer owed.deinit(self.gpa);

        for (self.dependents) |unit| {
            if (self.analyzed_at.contains(unit)) continue;
            try appendOwed(self.gpa, &owed, graph, unit);
        }
        // A unit analyzed in this batch is covered above only by what it
        // declared before the batch, so its fresh declarations are checked
        // against every provider analyzed after it.
        for (graph.dependencies.declarations.items) |declaration| {
            const read_at = self.analyzed_at.get(declaration.dependent) orelse continue;
            const provided_at = self.analyzed_at.get(declaration.provider) orelse continue;
            if (provided_at <= read_at) continue;
            try appendOwed(self.gpa, &owed, graph, declaration.dependent);
        }

        var exports: std.ArrayList(frontends.java_packages.Export) = .empty;
        defer exports.deinit(self.gpa);
        var packages = self.changed_packages.iterator();
        while (packages.next()) |entry| {
            const package = entry.key_ptr.*;
            const changed_at = entry.value_ptr.*;
            for (self.index.analyzer.java_packages.candidates(package)) |unit| {
                if ((self.analyzed_at.get(unit) orelse 0) >= changed_at) continue;
                // Only a unit that currently declares classes in the package
                // resolves names against it. A hinted unit that moved away or
                // can no longer be analyzed is not owed anything here.
                exports.clearRetainingCapacity();
                try frontends.java_packages.exportsOf(graph, unit, self.gpa, &exports);
                for (exports.items) |declared| {
                    if (!std.mem.eql(u8, declared.package, package)) continue;
                    try appendOwed(self.gpa, &owed, graph, unit);
                    break;
                }
            }
            // A unit that imports from the package resolves names against it
            // too, and its import may have resolved to nothing last time, so it
            // has no dependency to propagate along. Imports are not in the
            // graph, so the hint is taken as it stands and the unit decides.
            for (self.index.analyzer.java_packages.importersOf(package)) |unit| {
                if ((self.analyzed_at.get(unit) orelse 0) >= changed_at) continue;
                try appendOwed(self.gpa, &owed, graph, unit);
            }
        }

        // A reader of a changed `Class.method` pair has no dependency to be
        // found by: its call resolved to nothing, so it read nothing. Only the
        // hint reaches it, and only the readers of what actually changed are
        // owed anything — not the package's declarers, not its importers.
        for (self.changed_shapes.items) |changed| {
            const readers = try self.index.analyzer.java_members.readersOf(
                changed.class,
                changed.method,
                self.gpa,
            );
            for (readers) |unit| {
                if ((self.analyzed_at.get(unit) orelse 0) >= changed.step) continue;
                try appendOwed(self.gpa, &owed, graph, unit);
            }
        }

        for (self.changed_elixir_shapes.items) |changed| {
            const readers = try self.index.analyzer.elixir_modules.readersOf(
                changed.module,
                changed.callable,
                self.gpa,
            );
            for (readers) |unit| {
                if ((self.analyzed_at.get(unit) orelse 0) >= changed.step) continue;
                try appendOwed(self.gpa, &owed, graph, unit);
            }
        }

        var py_readers: std.ArrayList(model.SourceUnitId) = .empty;
        defer py_readers.deinit(self.gpa);
        {
            var py_it = self.changed_python_modules.iterator();
            while (py_it.next()) |entry| {
                py_readers.clearRetainingCapacity();
                try self.index.analyzer.python_modules.readersOf(entry.key_ptr.*, self.gpa, &py_readers);
                for (py_readers.items) |unit| {
                    if ((self.analyzed_at.get(unit) orelse 0) >= entry.value_ptr.*) continue;
                    try appendOwed(self.gpa, &owed, graph, unit);
                }
            }
        }
        try self.collectKotlinOwed(0, &owed, graph);

        // Reanalysis used to settle a batch in one round, because the only
        // thing it could change was a claim, and a claim reaches its readers
        // through declarations made before the batch. A supertype chain broke
        // that: reanalyzing a unit can change the *chain verdict* of a type it
        // declares, and a reader further down owes itself another pass — even
        // though nothing that unit exports changed.
        //
        // So the reanalysis is a loop: each round records what the units it
        // reanalyzed now expose, and the next round is whoever reads something
        // that moved. It terminates because a verdict that stops changing stops
        // producing readers, and it is bounded anyway.
        var round: u32 = 0;
        while (owed.items.len != 0) : (round += 1) {
            if (round >= max_upkeep_rounds) {
                self.exhausted = true;
                break;
            }
            // Independent of hash-map iteration order.
            std.mem.sort(model.SourceUnitId, owed.items, {}, lessUnit);
            // An aspect already noted in an earlier round has its step moved
            // rather than a second entry appended, so the round is bounded by
            // the step counter and not by a slice.
            const round_start = self.step;
            for (owed.items) |unit| {
                try self.captureBefore(unit);
                _ = try self.index.analyzer.indexUnit(graph, unit);
                try self.recordAnalysis(unit);
                work.reanalysis();
                if (outcome) |counts| {
                    counts.invalidated += 1;
                    counts.analyzed += 1;
                }
            }

            owed.clearRetainingCapacity();
            for (self.changed_shapes.items) |changed| {
                if (changed.step <= round_start) continue;
                const readers = try self.index.analyzer.java_members.readersOf(
                    changed.class,
                    changed.method,
                    self.gpa,
                );
                for (readers) |unit| {
                    if ((self.analyzed_at.get(unit) orelse 0) >= changed.step) continue;
                    try appendOwed(self.gpa, &owed, graph, unit);
                }
            }
            for (self.changed_elixir_shapes.items) |changed| {
                if (changed.step <= round_start) continue;
                const readers = try self.index.analyzer.elixir_modules.readersOf(
                    changed.module,
                    changed.callable,
                    self.gpa,
                );
                for (readers) |unit| {
                    if ((self.analyzed_at.get(unit) orelse 0) >= changed.step) continue;
                    try appendOwed(self.gpa, &owed, graph, unit);
                }
            }
            {
                var py_it = self.changed_python_modules.iterator();
                while (py_it.next()) |entry| {
                    if (entry.value_ptr.* <= round_start) continue;
                    py_readers.clearRetainingCapacity();
                    try self.index.analyzer.python_modules.readersOf(entry.key_ptr.*, self.gpa, &py_readers);
                    for (py_readers.items) |unit| {
                        if ((self.analyzed_at.get(unit) orelse 0) >= entry.value_ptr.*) continue;
                        try appendOwed(self.gpa, &owed, graph, unit);
                    }
                }
            }
            try self.collectKotlinOwed(round_start, &owed, graph);
        }

        if (self.exhausted) {
            try graph.addDiagnostic(
                .analysis_unavailable,
                null,
                core.graph.ingestion,
                "invalidation stopped at its propagation budget; units further " ++
                    "along the dependency chain were not reanalyzed",
            );
        }
    }

    fn collectKotlinOwed(
        self: *Upkeep,
        round_start: u64,
        owed: *std.ArrayList(model.SourceUnitId),
        graph: *Graph,
    ) !void {
        var kt_scope_it = self.changed_kotlin_scopes.iterator();
        while (kt_scope_it.next()) |entry| {
            if (entry.value_ptr.* <= round_start) continue;
            for (self.index.analyzer.kotlin_scope.readersOfScope(entry.key_ptr.*)) |unit| {
                if ((self.analyzed_at.get(unit) orelse 0) >= entry.value_ptr.*) continue;
                try appendOwed(self.gpa, owed, graph, unit);
            }
        }
        var kt_name_it = self.changed_kotlin_names.iterator();
        while (kt_name_it.next()) |entry| {
            if (entry.value_ptr.* <= round_start) continue;
            if (self.index.analyzer.kotlin_scope.name_readers.get(entry.key_ptr.*)) |list| {
                for (list.items) |unit| {
                    if ((self.analyzed_at.get(unit) orelse 0) >= entry.value_ptr.*) continue;
                    try appendOwed(self.gpa, owed, graph, unit);
                }
            }
        }
        var kt_mem_it = self.changed_kotlin_members.iterator();
        while (kt_mem_it.next()) |entry| {
            if (entry.value_ptr.* <= round_start) continue;
            if (self.index.analyzer.kotlin_scope.member_readers.get(entry.key_ptr.*)) |list| {
                for (list.items) |unit| {
                    if ((self.analyzed_at.get(unit) orelse 0) >= entry.value_ptr.*) continue;
                    try appendOwed(self.gpa, owed, graph, unit);
                }
            }
        }
    }

    fn appendOwed(
        gpa: Allocator,
        owed: *std.ArrayList(model.SourceUnitId),
        graph: *Graph,
        unit: model.SourceUnitId,
    ) !void {
        const record = graph.unit(unit) orelse return;
        if (!record.isLive()) return;
        if (std.mem.indexOfScalar(model.SourceUnitId, owed.items, unit) != null) return;
        try owed.append(gpa, unit);
    }

    fn lessUnit(_: void, a: model.SourceUnitId, b: model.SourceUnitId) bool {
        return @intFromEnum(a) < @intFromEnum(b);
    }
};

test {
    _ = core;
    _ = ts;
    _ = frontends;
    _ = source;
}
