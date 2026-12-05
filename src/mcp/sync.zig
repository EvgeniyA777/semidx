//! Idempotent scan/compare/apply/publish coordination shared by `semidx_sync`
//! and its `semidx_refresh` compatibility alias
//! ([ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
//! D3).
//!
//! An unchanged source-state identity keeps the published snapshot, revision,
//! and entity ids exactly as they are. A changed one reconciles through the
//! same `Index.applyScan`/`publish` path a plain refresh always used, and
//! pairs the newly published snapshot with the identity that produced it.
//! Every failure retains whatever snapshot/identity pair was already
//! published; the caller reports which state remains published and what
//! recovery step, if any, completed.
//!
//! This module knows about the configured root, discovery, `Index`, the
//! published `Snapshot`, and refresh recovery. It renders no tool schema,
//! JSON, or error text — `src/mcp/root.zig` turns its `Outcome` into a result.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = std.Io.Writer;

const semidx = @import("semidx");
const identity = semidx.source.identity;

pub const SourceStateId = identity.SourceStateId;

pub const Error = Allocator.Error || Writer.Error;

/// The server state this coordinator reads and mutates, addressed through
/// pointers so `Server`'s fields stay the single owner of this state: this
/// module coordinates it without taking it over.
pub const Target = struct {
    gpa: Allocator,
    io: Io,
    root: []const u8,
    log: *Writer,
    index: *semidx.Index,
    snapshot: *semidx.Snapshot,
    retired: *?semidx.Index,
    poisoned: *bool,
    rebuilds: *u32,
    last_scan: *semidx.Index.ScanOutcome,
    source_state_id: *SourceStateId,
    kotlin_closed_roots: []const []const u8 = &.{},
};

/// What a rebuild-then-reconcile step failed at, and whether the emergency
/// rebuild itself completed.
pub const ReconcileFailure = struct {
    stage: []const u8,
    err: anyerror,
    rebuilt: bool,
};

pub const Changed = struct {
    previous_revision: u64,
    outcome: semidx.Index.ScanOutcome,
    entity_ids_preserved: bool,
};

pub const Outcome = union(enum) {
    /// The observed identity matched the retained one and no recovery was
    /// pending: the published snapshot, revision, and entity ids are
    /// untouched.
    unchanged,
    /// A new snapshot was published.
    changed: Changed,
    /// Discovery itself failed; nothing was touched.
    scan_failed: anyerror,
    /// An earlier call had already failed and the retry rebuild failed again;
    /// nothing was touched this time either.
    rebuild_retry_failed,
    /// Reconciling or publishing the scan failed; see `ReconcileFailure`.
    reconcile_failed: ReconcileFailure,
};

/// Working-copy synchronization state: whether a scan run immediately before
/// a result matched the source-state identity paired with the published
/// snapshot ([ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
/// D1).
pub const Status = enum { in_sync, out_of_date, scan_failed };

pub const Preflight = struct {
    status: Status,
    /// The identity `discovery.scan` observed, or null when the scan itself
    /// failed (`status == .scan_failed`).
    observed: ?SourceStateId,
};

/// The read-only comparison `semidx_health` and every graph-reading tool
/// perform before answering (ADR 014 D4-D5): one discovery scan, compared
/// against `retained`. Never mutates the index or the published snapshot —
/// unlike `run`, this never applies or publishes, even on a mismatch.
pub fn preflight(gpa: Allocator, io: Io, root: []const u8, retained: SourceStateId) Allocator.Error!Preflight {
    var found = semidx.source.discovery.scan(gpa, io, root, .{}) catch {
        return .{ .status = .scan_failed, .observed = null };
    };
    defer found.deinit();

    const observed = try identity.calculate(gpa, found);
    return .{
        .status = if (identity.same(retained, observed)) .in_sync else .out_of_date,
        .observed = observed,
    };
}

fn checkRootAvailability(
    gpa: Allocator,
    io: Io,
    root: []const u8,
    kotlin_closed_roots: []const []const u8,
) Allocator.Error![]bool {
    const avail = try gpa.alloc(bool, kotlin_closed_roots.len);
    for (kotlin_closed_roots, avail) |rel, *slot| {
        slot.* = semidx.source.discovery.checkRelativeDirectory(io, root, rel) == .ok;
    }
    return avail;
}

/// Runs one scan/compare/apply/publish cycle against `target`.
pub fn run(target: Target) Error!Outcome {
    var found = semidx.source.discovery.scan(target.gpa, target.io, target.root, .{}) catch |err| {
        return .{ .scan_failed = err };
    };
    defer found.deinit();

    const observed = try identity.calculate(target.gpa, found);

    const avail = if (target.kotlin_closed_roots.len > 0)
        try checkRootAvailability(target.gpa, target.io, target.root, target.kotlin_closed_roots)
    else
        &[_]bool{};
    defer if (avail.len > 0) target.gpa.free(avail);

    var availability_changed = false;
    for (avail, 0..) |ok, idx| {
        if (target.index.kotlinRootAvailable(@intCast(idx)) != ok) {
            availability_changed = true;
            break;
        }
    }

    if (!target.poisoned.* and !availability_changed and identity.same(target.source_state_id.*, observed)) {
        return .unchanged;
    }

    if (target.poisoned.* and !try rebuild(target, found, avail)) {
        return .rebuild_retry_failed;
    }

    for (avail, 0..) |ok, idx| {
        target.index.setKotlinRootAvailable(@intCast(idx), ok) catch |err| return reconcileFailed(target, found, avail, "updating root availability", err);
    }

    const previous = target.snapshot.revision;
    const outcome = target.index.applyScan(found) catch |err| return reconcileFailed(target, found, avail, "applying the scan", err);
    const next = target.index.publish() catch |err| return reconcileFailed(target, found, avail, "publishing", err);

    const rebuilt = target.retired.* != null;
    target.snapshot.deinit();
    target.snapshot.* = next;
    if (target.retired.*) |*retired| {
        retired.deinit();
        target.retired.* = null;
    }
    target.last_scan.* = outcome;
    target.source_state_id.* = observed;

    return .{ .changed = .{
        .previous_revision = previous,
        .outcome = outcome,
        .entity_ids_preserved = !rebuilt,
    } };
}

fn reconcileFailed(target: Target, found: semidx.source.SourceScan, avail: []const bool, stage: []const u8, err: anyerror) Error!Outcome {
    try target.log.print("semidx-mcp: sync: {s} failed: {t}; rebuilding the index\n", .{ stage, err });
    try target.log.flush();
    target.poisoned.* = true;
    const rebuilt = try rebuild(target, found, avail);
    return .{ .reconcile_failed = .{ .stage = stage, .err = err, .rebuilt = rebuilt } };
}

/// Builds a fresh index from `found` above the current index's ids. On
/// success it becomes the index; the index the published snapshot borrows
/// from stays alive until a snapshot of the new one replaces it.
fn rebuild(target: Target, found: semidx.source.SourceScan, avail: []const bool) Error!bool {
    const floor = target.index.graph.idFloor();
    var fresh = semidx.Index.initAfterWithOptions(target.gpa, target.root, floor, .{
        .kotlin_closed_roots = target.kotlin_closed_roots,
    }) catch |err| {
        try target.log.print("semidx-mcp: sync: recovery: creating a fresh index failed: {t}\n", .{err});
        try target.log.flush();
        target.poisoned.* = true;
        return false;
    };
    for (avail, 0..) |ok, idx| {
        fresh.setKotlinRootAvailable(@intCast(idx), ok) catch |err| {
            try target.log.print("semidx-mcp: sync: recovery: setting root availability failed: {t}\n", .{err});
            try target.log.flush();
            fresh.deinit();
            target.poisoned.* = true;
            return false;
        };
    }
    _ = fresh.applyScan(found) catch |err| {
        try target.log.print("semidx-mcp: sync: recovery: indexing the scan into a fresh index failed: {t}\n", .{err});
        try target.log.flush();
        fresh.deinit();
        target.poisoned.* = true;
        return false;
    };
    if (target.retired.* == null) {
        target.retired.* = target.index.*;
    } else {
        target.index.deinit();
    }
    target.index.* = fresh;
    target.poisoned.* = false;
    target.rebuilds.* += 1;
    try target.log.print("semidx-mcp: sync: recovery: rebuilt the index ({d} rebuilds so far)\n", .{target.rebuilds.*});
    try target.log.flush();
    return true;
}
