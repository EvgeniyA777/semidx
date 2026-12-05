//! The local MCP stdio preview.
//!
//! A consumer of the graph, not a producer: the server scans a configured root
//! into an in-memory index, publishes one snapshot, and answers every tool call
//! from the snapshot that is published when the call arrives. A refresh builds
//! and publishes the next snapshot before any later call can observe it, so no
//! response mixes two graph states.
//!
//! This is an experimental consumer interface. It publishes no semantic
//! contract version, and its tool schemas may change with the implementation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Reader = std.Io.Reader;
const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;

const semidx = @import("semidx");

pub const protocol = @import("protocol.zig");
pub const stdio = @import("stdio.zig");
pub const tools = @import("tools.zig");
pub const jev_consent = @import("jev_consent.zig");
pub const jev = @import("jev.zig");
pub const sync = @import("sync.zig");
pub const call_path = @import("call_path.zig");

const model = semidx.model;

/// The candidate budget `semidx_call_path` runs under unless an operator
/// lowers it: the smallest budget Plan 032 Stage 3 tested that completes its
/// labeled Apache Dubbo requests and finds its synthetic long proof within the
/// Plan 017 graph-read latency and memory limits
/// ([evidence](../../docs/reports/032_bounded_call_paths_for_impact_analysis_progress.md#stage-3-qualify-the-candidate-budget-2026-12-05)).
pub const qualified_call_path_max_candidates: u64 = 1_000;

pub const Options = struct {
    /// The source tree to index. Unit paths in results are relative to it.
    root: []const u8,
    /// Opt-in: tool results may carry the source text producers recorded as
    /// evidence for each claim, bounded per claim.
    evidence_text: bool = false,
    /// Opt-in: explicit root-relative directories that each declare an
    /// independent Kotlin/JVM compilation (ADR 023).
    kotlin_closed_roots: []const []const u8 = &.{},
    /// Validated Jev ranking outbound consent (ADR 013 D2), or null when
    /// `--enable-jev-ranking` was absent or consent was incomplete. Never
    /// carries the API key: its value is read and checked for presence in
    /// `main.zig` and then discarded, never stored here or anywhere else.
    jev: ?jev_consent.Consent = null,
    /// The limits `semidx_call_path` runs under, or null when the server does
    /// not offer it (Plan 032). Null hides the tool from discovery and
    /// invocation, and leaves `snapshot.token` out of every result.
    call_path: ?tools.CallPathLimits = null,
};

const instructions = "semidx answers from an in-memory semantic graph of the configured root. " ++
    "Every relationship carries its resolution (fact, unresolved, approximate), freshness, and producer; " ++
    "an unresolved designator is a name the graph could not resolve, not a relationship to a definition of that name. " ++
    "Results carry paths and ranges, not source text. Call semidx_sync first, every session and after every edit: every " ++
    "other graph-reading tool fails closed instead of answering when the working copy does not match the published " ++
    "snapshot. Then start orientation with semidx_outline, then semidx_repo_map for one path_prefix; " ++
    "when a result is cut, follow its narrowing_hints. semidx_refresh remains a compatible alias for semidx_sync.";

/// How long a client may cache the tool list and discovery result. The tool
/// set is fixed for the lifetime of the binary.
const list_ttl_ms: u64 = 3_600_000;

pub const Server = struct {
    gpa: Allocator,
    io: Io,
    options: Options,
    /// Normalized Kotlin closed-root paths owned by the server across sync
    /// rebuilds (ADR 023).
    owned_kotlin_closed_roots: [][]const u8,
    /// Diagnostics for the operator. Never stdout.
    log: *Writer,
    index: semidx.Index,
    snapshot: semidx.Snapshot,
    /// The index `snapshot` borrows from, when a rebuild has replaced it and
    /// no snapshot of the rebuilt index has been published yet.
    retired: ?semidx.Index,
    /// Set when a refresh failed part-way and the index could not be rebuilt.
    /// Such an index is never reconciled again; the next refresh rebuilds it.
    poisoned: bool,
    /// How many times the index was rebuilt after a failed refresh.
    rebuilds: u32,
    last_scan: semidx.Index.ScanOutcome,
    /// The source-state identity paired with `snapshot`
    /// ([ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
    /// D2-D3): the identity of the scan that last actually reconciled into the
    /// index, kept unchanged by an idempotent sync.
    source_state_id: sync.SourceStateId,
    /// Set by a legacy `initialize`. Modern requests never read it.
    legacy_initialized: bool,
    /// Secret per process, authenticating the cursors it issues: a cursor
    /// from an earlier process, whose revision numbers may repeat, or one a
    /// client changed, does not verify under it.
    cursor_key: tools.CursorKey,
    message_arena: std.heap.ArenaAllocator,
    /// The Jev ranking provider, or null when no adapter is wired in (ranking
    /// disabled, or the operator's own tests inject a provider directly).
    /// `semidx_rank_context` treats a null provider exactly like a provider
    /// that reported itself unavailable: a visible fallback, never a crash or
    /// a silent success.
    rank_provider: ?tools.ranking.Provider = null,
    /// Owns the real HTTP client when Jev ranking is enabled; null otherwise.
    /// `init` constructs it but does not point `rank_provider` at it yet,
    /// because `self` is not at its final address until the caller's `var
    /// server = try Server.init(...)` returns it there; the caller finishes
    /// wiring with `wireJevProvider`.
    jev_adapter: ?jev.JevProvider = null,

    /// Scans `options.root` and publishes the first snapshot. `jev_api_key`
    /// is the already-validated secret read from the environment, or null;
    /// it is never stored anywhere but the adapter this constructs, and never
    /// appears in `options`, logs, or any result.
    pub fn init(gpa: Allocator, io: Io, options: Options, log: *Writer, jev_api_key: ?[]const u8) !Server {
        var index = semidx.Index.initWithOptions(gpa, options.root, .{
            .kotlin_closed_roots = options.kotlin_closed_roots,
        }) catch |err| {
            try log.print("semidx-mcp: invalid --kotlin-closed-root configuration: {t}\n", .{err});
            try log.flush();
            return err;
        };
        errdefer index.deinit();

        const normalized_roots = index.kotlinClosedRoots();
        for (normalized_roots) |rel| {
            const dir_status = semidx.source.discovery.checkRelativeDirectory(io, options.root, rel);
            if (dir_status != .ok) {
                try log.print("semidx-mcp: invalid --kotlin-closed-root {s}: {t}\n", .{ rel, dir_status });
                try log.flush();
                return error.InvalidKotlinClosedRoot;
            }
        }

        const owned_kotlin_closed_roots = try gpa.alloc([]const u8, normalized_roots.len);
        var owned_count: usize = 0;
        errdefer {
            for (owned_kotlin_closed_roots[0..owned_count]) |item| gpa.free(item);
            gpa.free(owned_kotlin_closed_roots);
        }
        for (normalized_roots) |rel| {
            owned_kotlin_closed_roots[owned_count] = try gpa.dupe(u8, rel);
            owned_count += 1;
        }

        var found = try semidx.source.discovery.scan(gpa, io, options.root, .{});
        defer found.deinit();
        const outcome = try index.applyScan(found);
        var snapshot = try index.publish();
        errdefer snapshot.deinit();
        const source_state_id = try semidx.source.identity.calculate(gpa, found);

        try log.print("semidx-mcp: indexed {d} source units under {s}; snapshot revision {d}; {d} scan diagnostics\n", .{
            snapshot.units.len,
            options.root,
            snapshot.revision,
            found.diagnostics.len,
        });
        try log.flush();

        var cursor_key: tools.CursorKey = undefined;
        try io.randomSecure(&cursor_key);

        const jev_adapter: ?jev.JevProvider = if (options.jev) |consent|
            (if (jev_api_key) |key| jev.JevProvider.init(gpa, io, consent.endpoint, consent.model, key) else null)
        else
            null;

        return .{
            .gpa = gpa,
            .io = io,
            .options = options,
            .owned_kotlin_closed_roots = owned_kotlin_closed_roots,
            .log = log,
            .index = index,
            .snapshot = snapshot,
            .retired = null,
            .poisoned = false,
            .rebuilds = 0,
            .last_scan = outcome,
            .source_state_id = source_state_id,
            .legacy_initialized = false,
            .cursor_key = cursor_key,
            .message_arena = std.heap.ArenaAllocator.init(gpa),
            .jev_adapter = jev_adapter,
        };
    }

    /// Points `rank_provider` at `jev_adapter`, when present. Must be called
    /// once, after `Server.init` returns and `self` is at its final address:
    /// the provider's `ptr` captures `&self.jev_adapter.?`, which would dangle
    /// if taken before this value stops moving.
    pub fn wireJevProvider(self: *Server) void {
        if (self.jev_adapter) |*adapter| self.rank_provider = adapter.provider();
    }

    pub fn deinit(self: *Server) void {
        if (self.jev_adapter) |*adapter| adapter.deinit();
        self.message_arena.deinit();
        self.snapshot.deinit();
        if (self.retired) |*retired| retired.deinit();
        self.index.deinit();
        for (self.owned_kotlin_closed_roots) |rel| self.gpa.free(rel);
        if (self.owned_kotlin_closed_roots.len > 0) self.gpa.free(self.owned_kotlin_closed_roots);
        self.* = undefined;
    }

    pub fn serve(self: *Server, in: *Reader, out: *Writer) !void {
        return stdio.serve(self, in, out);
    }

    fn logf(self: *Server, comptime fmt: []const u8, args: anytype) Writer.Error!void {
        try self.log.print("semidx-mcp: " ++ fmt ++ "\n", args);
        try self.log.flush();
    }

    /// Answers one message with zero or one complete line on `out`.
    ///
    /// The response is rendered in full before any of it is written, so a
    /// failure while rendering can still be answered with an error instead of
    /// a truncated line.
    pub fn handleLine(self: *Server, line: []const u8, out: *Writer) !void {
        defer _ = self.message_arena.reset(.retain_capacity);
        const arena = self.message_arena.allocator();

        var response: Writer.Allocating = .init(arena);
        var request_id: ?protocol.Id = null;
        self.respond(arena, line, &response.writer, &request_id) catch |err| {
            try self.logf("internal error while answering a message: {t}", .{err});
            response.clearRetainingCapacity();
            var s: Stringify = .{ .writer = &response.writer };
            try protocol.writeError(&s, request_id, .internal_error, "Internal error", null);
        };
        const written = response.written();
        if (written.len == 0) return;
        try out.writeAll(written);
        try out.writeByte('\n');
    }

    pub fn oversized(self: *Server, out: *Writer) !void {
        try self.logf("refused a message longer than {d} bytes", .{protocol.max_message_bytes});
        var buffer: [256]u8 = undefined;
        var fixed: Writer = .fixed(&buffer);
        var s: Stringify = .{ .writer = &fixed };
        try protocol.writeError(&s, null, .invalid_request, "message exceeds the maximum length of 1048576 bytes", null);
        try out.writeAll(fixed.buffered());
        try out.writeByte('\n');
    }

    fn respond(self: *Server, arena: Allocator, line: []const u8, w: *Writer, request_id: *?protocol.Id) !void {
        var s: Stringify = .{ .writer = w };
        switch (try protocol.parse(arena, line)) {
            .invalid => |invalid| try protocol.writeError(&s, invalid.id, invalid.code, invalid.message, null),
            .notification => |notification| try self.notify(notification),
            .request => |request| {
                request_id.* = request.id;
                switch (protocol.checkMeta(request.params)) {
                    .refused => |refusal| try protocol.writeError(&s, request.id, refusal.code, refusal.message, refusal.requested),
                    .modern => try self.dispatchModern(arena, &s, request),
                    .legacy => try self.dispatchLegacy(arena, &s, request),
                }
            },
        }
    }

    fn notify(self: *Server, notification: protocol.Notification) !void {
        // Requests are answered one at a time, in order, so a cancellation can
        // only arrive after the response it names has been written.
        if (std.mem.eql(u8, notification.method, "notifications/initialized")) return;
        if (std.mem.eql(u8, notification.method, "notifications/cancelled")) return;
        try self.logf("ignored notification {s}", .{notification.method});
    }

    fn dispatchModern(self: *Server, arena: Allocator, s: *Stringify, request: protocol.Request) !void {
        const method = request.method;
        if (std.mem.eql(u8, method, "server/discover")) {
            try protocol.beginResult(s, request.id, .modern);
            try s.objectField("supportedVersions");
            try s.beginArray();
            try s.write(protocol.modern_version);
            try s.endArray();
            try writeServerCapabilities(s);
            try s.objectField("instructions");
            try s.write(instructions);
            try writeCacheFields(s);
            return protocol.endResult(s);
        }
        if (std.mem.eql(u8, method, "tools/list")) return self.listTools(s, request, .modern);
        if (std.mem.eql(u8, method, "tools/call")) return self.callTool(arena, s, request, .modern);
        const message = try std.fmt.allocPrint(arena, "Method not found: {s}", .{method});
        try protocol.writeError(s, request.id, .method_not_found, message, null);
    }

    fn dispatchLegacy(self: *Server, arena: Allocator, s: *Stringify, request: protocol.Request) !void {
        const method = request.method;
        if (std.mem.eql(u8, method, "initialize")) return self.initialize(s, request);
        if (std.mem.eql(u8, method, "ping")) {
            try protocol.beginResult(s, request.id, .legacy);
            return protocol.endResult(s);
        }
        const needs_session = std.mem.eql(u8, method, "tools/list") or std.mem.eql(u8, method, "tools/call");
        if (needs_session and !self.legacy_initialized) {
            return protocol.writeError(s, request.id, .invalid_params, "this request carries no " ++
                protocol.meta_protocol_version ++ " in _meta and no initialize preceded it; " ++
                "send per-request _meta for " ++ protocol.modern_version ++ " or initialize for " ++
                protocol.legacy_version, null);
        }
        if (std.mem.eql(u8, method, "tools/list")) return self.listTools(s, request, .legacy);
        if (std.mem.eql(u8, method, "tools/call")) return self.callTool(arena, s, request, .legacy);
        if (std.mem.eql(u8, method, "server/discover")) {
            return protocol.writeError(s, request.id, .invalid_params, "server/discover requires " ++
                protocol.meta_protocol_version ++ " and " ++ protocol.meta_client_capabilities ++ " in _meta", null);
        }
        const message = try std.fmt.allocPrint(arena, "Method not found: {s}", .{method});
        try protocol.writeError(s, request.id, .method_not_found, message, null);
    }

    fn initialize(self: *Server, s: *Stringify, request: protocol.Request) !void {
        const params = request.params orelse
            return protocol.writeError(s, request.id, .invalid_params, "initialize requires params", null);
        switch (params.get("protocolVersion") orelse .null) {
            .string => {},
            else => return protocol.writeError(s, request.id, .invalid_params, "initialize requires a string protocolVersion", null),
        }
        // 2025-06-18 lifecycle: answer with the requested version when it is
        // supported, otherwise with the one this server supports. Either way
        // that is the only legacy version served here.
        self.legacy_initialized = true;
        try protocol.beginResult(s, request.id, .legacy);
        try s.objectField("protocolVersion");
        try s.write(protocol.legacy_version);
        try writeServerCapabilities(s);
        try s.objectField("serverInfo");
        try protocol.writeImplementation(s);
        try s.objectField("instructions");
        try s.write(instructions);
        try protocol.endResult(s);
    }

    fn availability(self: *const Server) tools.Availability {
        return .{ .jev_ranking = self.options.jev != null, .call_path = self.options.call_path != null };
    }

    fn listTools(self: *Server, s: *Stringify, request: protocol.Request, era: protocol.Era) !void {
        if (request.params) |params| {
            // No list here is paginated, so no cursor was ever issued.
            if (params.get("cursor") != null) {
                return protocol.writeError(s, request.id, .invalid_params, "Invalid cursor", null);
            }
        }
        try protocol.beginResult(s, request.id, era);
        try s.objectField("tools");
        try tools.writeToolList(s, self.availability());
        if (era == .modern) try writeCacheFields(s);
        try protocol.endResult(s);
    }

    fn callTool(self: *Server, arena: Allocator, s: *Stringify, request: protocol.Request, era: protocol.Era) !void {
        const params = request.params orelse
            return protocol.writeError(s, request.id, .invalid_params, "tools/call requires params", null);
        const name = switch (params.get("name") orelse .null) {
            .string => |value| value,
            else => return protocol.writeError(s, request.id, .invalid_params, "tools/call requires a string name", null),
        };
        const arguments: ?std.json.ObjectMap = if (params.get("arguments")) |value| switch (value) {
            .object => |object| object,
            else => return protocol.writeError(s, request.id, .invalid_params, "tools/call arguments must be an object", null),
        } else null;
        const tool = tools.byName(name, self.availability()) orelse {
            const message = try std.fmt.allocPrint(arena, "Unknown tool: {s}", .{name});
            return protocol.writeError(s, request.id, .invalid_params, message, null);
        };

        var body: Writer.Allocating = .init(arena);
        var body_stringify: Stringify = .{ .writer = &body.writer };
        var ctx: tools.Context = .{
            .arena = arena,
            .snapshot = &self.snapshot,
            .evidence_text = self.options.evidence_text,
            .cursor_key = self.cursor_key,
            .call_path = self.options.call_path,
        };

        // ADR 014 D4-D5: every graph-reading tool and semidx_health run a
        // read-only source-state comparison immediately before answering.
        // D4's tools fail closed on a mismatch or scan failure; health always
        // reports what the comparison found instead.
        var rendered_retained: [semidx.source.identity.hex_len]u8 = undefined;
        var rendered_observed: [semidx.source.identity.hex_len]u8 = undefined;
        const fails_closed = switch (tool) {
            .semidx_outline, .semidx_repo_map, .semidx_find_definitions, .semidx_references, .semidx_context, .semidx_rank_context, .semidx_call_path => true,
            else => false,
        };
        var preflight_failure: ?tools.Error = null;
        if (fails_closed or tool == .semidx_health) {
            const observed_state = try self.preflight();
            rendered_retained = semidx.source.identity.toHex(self.source_state_id);
            ctx.source_state_id = &rendered_retained;
            ctx.working_copy_status = switch (observed_state.status) {
                .in_sync => .in_sync,
                .out_of_date => .out_of_date,
                .scan_failed => .scan_failed,
            };
            if (observed_state.observed) |observed| {
                rendered_observed = semidx.source.identity.toHex(observed);
                ctx.observed_source_state_id = &rendered_observed;
            } else {
                ctx.observed_source_state_id = null;
            }
            if (fails_closed and observed_state.status != .in_sync) {
                const previous = self.snapshot.revision;
                preflight_failure = switch (observed_state.status) {
                    .out_of_date => ctx.fail("semidx_preflight_out_of_date: working copy differs from the published snapshot; call semidx_sync and retry (retained snapshot revision {d}, source_state_id {s})", .{ previous, rendered_retained }),
                    .scan_failed => ctx.fail("semidx_preflight_scan_failed: working-copy scan failed; fix root access, then call semidx_sync and retry (retained snapshot revision {d}, source_state_id {s})", .{ previous, rendered_retained }),
                    .in_sync => unreachable,
                };
            }
        }

        const outcome: tools.Error!void = if (preflight_failure) |failure| failure else switch (tool) {
            .semidx_health => tools.health(&ctx, &body_stringify, arguments, try self.status(arena)),
            .semidx_outline => tools.outline(&ctx, &body_stringify, arguments),
            .semidx_repo_map => tools.repoMap(&ctx, &body_stringify, arguments),
            .semidx_find_definitions => tools.findDefinitions(&ctx, &body_stringify, arguments),
            .semidx_references => tools.references(&ctx, &body_stringify, arguments),
            .semidx_context => tools.context(&ctx, &body_stringify, arguments),
            .semidx_refresh => self.performSync(&ctx, &body_stringify, arguments),
            .semidx_sync => self.performSync(&ctx, &body_stringify, arguments),
            .semidx_rank_context => tools.rankContext(&ctx, &body_stringify, arguments, .{
                .provider = self.rank_provider,
                .destination_origin = if (self.options.jev) |consent| consent.origin else "",
                .categories = .{ "query-text", "graph-metadata" },
            }),
            .semidx_call_path => tools.callPath(&ctx, &body_stringify, arguments),
        };

        try protocol.beginResult(s, request.id, era);
        try s.objectField("content");
        try s.beginArray();
        try s.beginObject();
        try s.objectField("type");
        try s.write("text");
        try s.objectField("text");
        outcome catch |err| switch (err) {
            error.ToolFailed => {
                try protocol.writeString(s, ctx.failure.?);
                try s.endObject();
                try s.endArray();
                try s.objectField("isError");
                try s.write(true);
                return protocol.endResult(s);
            },
            else => |e| return e,
        };
        // The compact text fallback is the structured result serialized, as
        // both protocol versions recommend for structured tool output.
        try s.write(body.written());
        try s.endObject();
        try s.endArray();
        try s.objectField("structuredContent");
        try s.beginWriteRaw();
        try s.writer.writeAll(body.written());
        s.endWriteRaw();
        try s.objectField("isError");
        try s.write(false);
        try protocol.endResult(s);
    }

    fn status(self: *Server, arena: Allocator) !tools.Status {
        const languages = std.enums.values(model.Language);
        const statuses = try arena.alloc(tools.LanguageStatus, languages.len);
        for (languages, statuses) |language, *entry| {
            var extensions: std.ArrayList([]const u8) = .empty;
            for (semidx.source.languages.mappings) |mapping| {
                if (mapping.language == language) try extensions.append(arena, mapping.extension);
            }
            entry.* = .{
                .language = language,
                .extensions = extensions.items,
                .parser_error = if (self.index.analyzer.probeParser(language)) |_| null else |err| @errorName(err),
                .capabilities = semidx.frontends.capabilitiesFor(language),
            };
        }
        return .{
            .root = self.options.root,
            .languages = statuses,
            .last_scan = self.last_scan,
            .recovery = .{
                .rebuilds = self.rebuilds,
                .rebuilt_index_unpublished = self.retired != null,
                .needs_rebuild = self.poisoned,
            },
            .outbound_projection = if (self.options.jev) |consent| .{
                .destination_origin = consent.origin,
                .model = consent.model,
            } else null,
        };
    }

    /// Answers `semidx_sync` and its `semidx_refresh` compatibility alias:
    /// runs one scan/compare/apply/publish cycle through `sync.run` and
    /// renders its outcome.
    ///
    /// On any failure the published snapshot stays the one every earlier call
    /// observed. A failure after reconciliation started can leave the index
    /// partly updated, and a partly updated index is not trusted again: it is
    /// replaced by an index rebuilt from the same scan. The rebuilt index
    /// issues none of the old index's ids, so an id from an earlier snapshot
    /// names nothing in it rather than a different entity.
    fn performSync(self: *Server, ctx: *tools.Context, s: *Stringify, arguments: ?std.json.ObjectMap) tools.Error!void {
        try tools.expectNoArguments(ctx, arguments);
        const previous = self.snapshot.revision;

        const outcome = try sync.run(.{
            .gpa = self.gpa,
            .io = self.io,
            .root = self.options.root,
            .log = self.log,
            .index = &self.index,
            .snapshot = &self.snapshot,
            .retired = &self.retired,
            .poisoned = &self.poisoned,
            .rebuilds = &self.rebuilds,
            .last_scan = &self.last_scan,
            .source_state_id = &self.source_state_id,
            .kotlin_closed_roots = self.owned_kotlin_closed_roots,
        });
        switch (outcome) {
            .scan_failed => |err| return ctx.fail("refresh could not scan the root: {t}; the index was not changed and snapshot revision {d} is still published", .{ err, previous }),
            .rebuild_retry_failed => return ctx.fail("an earlier refresh failed and rebuilding the index failed again; snapshot revision {d} is still published, and the next refresh retries the rebuild", .{previous}),
            .reconcile_failed => |failure| {
                if (failure.rebuilt) {
                    return ctx.fail("refresh failed while {s}: {t}. The index was rebuilt from a fresh scan; snapshot revision {d} " ++
                        "is still published, and the next refresh publishes the rebuilt index, in which entity ids from " ++
                        "earlier snapshots name nothing", .{ failure.stage, failure.err, previous });
                }
                return ctx.fail("refresh failed while {s}: {t}, and rebuilding the index failed too; snapshot revision {d} " ++
                    "is still published, and the next refresh retries the rebuild", .{ failure.stage, failure.err, previous });
            },
            .unchanged, .changed => {},
        }

        ctx.snapshot = &self.snapshot;
        ctx.existence = null;
        try self.writeSyncResult(ctx, s, previous, outcome);
    }

    /// Renders a sync/refresh outcome: the shared envelope
    /// (`snapshot.source_state_id`, `working_copy`, always `in_sync` here
    /// since this is the post-operation state a completed sync itself just
    /// established) plus `semidx_refresh`'s original fields, which
    /// `semidx_sync` shares rather than duplicating under another shape.
    fn writeSyncResult(self: *Server, ctx: *tools.Context, s: *Stringify, previous: u64, outcome: sync.Outcome) tools.Error!void {
        const rendered = semidx.source.identity.toHex(self.source_state_id);
        ctx.source_state_id = &rendered;
        ctx.working_copy_status = .in_sync;
        ctx.observed_source_state_id = &rendered;

        try tools.beginStructured(ctx, s);
        try s.objectField("previous_revision");
        try s.write(previous);
        try s.objectField("changed");
        try s.write(outcome == .changed);
        try s.objectField("entity_ids_preserved");
        try s.write(if (outcome == .changed) outcome.changed.entity_ids_preserved else true);
        try s.objectField("scan");
        try s.write(if (outcome == .changed) outcome.changed.outcome else self.last_scan);
        try s.objectField("units");
        try tools.writeUnitCounts(ctx, s);
        try s.objectField("diagnostics");
        try tools.writeDiagnosticCounts(ctx, s, null);
        try s.endObject();
    }

    /// Runs the read-only source-state comparison every graph-reading tool and
    /// `semidx_health` perform immediately before answering
    /// ([ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
    /// D4-D5). Never mutates the index, snapshot, or `source_state_id`.
    fn preflight(self: *Server) Allocator.Error!sync.Preflight {
        return sync.preflight(self.gpa, self.io, self.options.root, self.source_state_id);
    }
};

fn writeServerCapabilities(s: *Stringify) Writer.Error!void {
    try s.objectField("capabilities");
    try s.beginObject();
    try s.objectField("tools");
    try s.beginObject();
    try s.endObject();
    try s.endObject();
}

fn writeCacheFields(s: *Stringify) Writer.Error!void {
    try s.objectField("ttlMs");
    try s.write(list_ttl_ms);
    try s.objectField("cacheScope");
    try s.write("public");
}

// -- tests ------------------------------------------------------------------

const testing = std.testing;
const test_io = testing.io;
/// Set only by `zig build dogfood`, which runs the tests over this repository.
const dogfood = @import("semidx_dogfood");

const modern_meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
    "\"io.modelcontextprotocol/clientCapabilities\":{}}";

const greeter_source =
    \\const std = @import("std");
    \\
    \\fn greeting() []const u8 {
    \\    return "a greeting body that must not leak";
    \\}
    \\
    \\pub fn greet() []const u8 {
    \\    return greeting();
    \\}
    \\
;

const Harness = struct {
    tmp: testing.TmpDir,
    root: [:0]u8,
    log: Writer.Allocating,
    server: Server,
    out: Writer.Allocating,

    const Unit = struct { path: []const u8, data: []const u8 };

    fn init(self: *Harness, evidence_text: bool, extra: []const u8) !void {
        if (extra.len == 0) return self.initUnits(evidence_text, &.{});
        return self.initUnits(evidence_text, &.{.{ .path = "extra.zig", .data = extra }});
    }

    fn initNamed(self: *Harness, evidence_text: bool, extra_path: []const u8, extra: []const u8) !void {
        return self.initUnits(evidence_text, &.{.{ .path = extra_path, .data = extra }});
    }

    /// The same root with any extra units the caller names, so a test can put
    /// units of several languages in it.
    fn initUnits(self: *Harness, evidence_text: bool, extras: []const Unit) !void {
        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        try self.tmp.dir.writeFile(test_io, .{ .sub_path = "greeter.zig", .data = greeter_source });
        for (extras) |unit| try self.tmp.dir.writeFile(test_io, .{ .sub_path = unit.path, .data = unit.data });
        self.root = try self.tmp.dir.realPathFileAlloc(test_io, ".", testing.allocator);
        errdefer testing.allocator.free(self.root);
        self.log = .init(testing.allocator);
        errdefer self.log.deinit();
        self.server = try Server.init(testing.allocator, test_io, .{ .root = self.root, .evidence_text = evidence_text }, &self.log.writer, null);
        self.out = .init(testing.allocator);
    }

    fn deinit(self: *Harness) void {
        self.out.deinit();
        self.server.deinit();
        self.log.deinit();
        testing.allocator.free(self.root);
        self.tmp.cleanup();
    }

    /// Sends one line and returns the parsed response, or null for none.
    fn send(self: *Harness, arena: Allocator, line: []const u8) !?std.json.Value {
        self.out.clearRetainingCapacity();
        try self.server.handleLine(line, &self.out.writer);
        const written = self.out.written();
        if (written.len == 0) return null;
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, written, "\n"));
        try testing.expect(written[written.len - 1] == '\n');
        return try std.json.parseFromSliceLeaky(std.json.Value, arena, try arena.dupe(u8, written), .{});
    }

    fn callTool(self: *Harness, arena: Allocator, name: []const u8, arguments: []const u8) !std.json.Value {
        const line = try std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{{" ++
            "{s},\"name\":\"{s}\",\"arguments\":{s}}}}}", .{ modern_meta, name, arguments });
        const response = (try self.send(arena, line)).?;
        return response.object.get("result").?;
    }
};

fn errorCode(response: std.json.Value) i64 {
    return response.object.get("error").?.object.get("code").?.integer;
}

test "one dispatcher serves modern requests statelessly and legacy requests after initialize" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const discover = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{" ++ modern_meta ++ "}}")).?;
    const discovered = discover.object.get("result").?.object;
    try testing.expectEqualStrings("complete", discovered.get("resultType").?.string);
    try testing.expectEqualStrings("2026-07-28", discovered.get("supportedVersions").?.array.items[0].string);
    try testing.expect(discovered.get("capabilities").?.object.get("tools") != null);
    try testing.expect(discovered.get("ttlMs") != null and discovered.get("cacheScope") != null);
    try testing.expectEqualStrings("semidx", discovered.get("_meta").?.object.get("io.modelcontextprotocol/serverInfo").?.object.get("name").?.string);

    // This harness enables neither Jev ranking nor call paths, so their two
    // gated tools are never advertised; every other declared tool always is.
    const advertised_tools = tools.definitions.len - 2;

    // A modern tools/list needs no handshake, and says nothing legacy-shaped.
    const modern_list = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ modern_meta ++ "}}")).?;
    try testing.expectEqual(advertised_tools, modern_list.object.get("result").?.object.get("tools").?.array.items.len);
    try testing.expect(!h.server.legacy_initialized);

    // Without _meta and before initialize, a legacy request is refused.
    const early = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}")).?;
    try testing.expectEqual(@as(i64, -32602), errorCode(early));

    const init_response = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}}")).?;
    const initialized = init_response.object.get("result").?.object;
    try testing.expectEqualStrings("2025-06-18", initialized.get("protocolVersion").?.string);
    try testing.expect(initialized.get("resultType") == null);
    try testing.expect(try h.send(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}") == null);

    const legacy_list = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\"}")).?;
    const legacy_result = legacy_list.object.get("result").?.object;
    try testing.expect(legacy_result.get("resultType") == null and legacy_result.get("ttlMs") == null);
    try testing.expectEqual(advertised_tools, legacy_result.get("tools").?.array.items.len);

    const ping = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}")).?;
    try testing.expectEqual(@as(usize, 0), ping.object.get("result").?.object.count());

    // Modern refusals are decided by the request alone.
    const unsupported = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2025-11-25\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}")).?;
    try testing.expectEqual(@as(i64, -32022), errorCode(unsupported));
    try testing.expectEqualStrings("2025-11-25", unsupported.object.get("error").?.object.get("data").?.object.get("requested").?.string);
    const modern_ping = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\",\"params\":{" ++ modern_meta ++ "}}")).?;
    try testing.expectEqual(@as(i64, -32601), errorCode(modern_ping));
    const cursor = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/list\",\"params\":{" ++ modern_meta ++ ",\"cursor\":\"x\"}}")).?;
    try testing.expectEqual(@as(i64, -32602), errorCode(cursor));

    const unknown_tool = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++ ",\"name\":\"nope\"}}")).?;
    try testing.expectEqual(@as(i64, -32602), errorCode(unknown_tool));

    // An invalid argument is a tool execution error the model can act on.
    const bad = try h.callTool(arena, "semidx_find_definitions", "{\"limit\":0}");
    try testing.expect(bad.object.get("isError").?.bool);
    try testing.expect(bad.object.get("structuredContent") == null);
    const unknown_argument = try h.callTool(arena, "semidx_health", "{\"verbose\":true}");
    try testing.expect(unknown_argument.object.get("isError").?.bool);

    try testing.expect(std.mem.indexOf(u8, h.log.written(), "indexed 1 source units") != null);
}

test "every declared argument is validated as its advertised schema says, and annotations stay accurate" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();
    // Enabled so this generic sweep also covers semidx_rank_context's schema;
    // no provider is set, so every accepted call still just falls back.
    h.server.options.jev = .{
        .endpoint = "https://api.typesafe.ai/v1/systemone",
        .origin = "https://api.typesafe.ai",
        .model = "jev-1.13.0",
        .categories = .{ .query_text = true, .graph_metadata = true },
    };
    // Offered so the sweep covers semidx_call_path's schema too. Its required
    // arguments come from real lookups: greet calls greeting.
    h.server.options.call_path = .{ .max_candidates = 1_000 };
    const greet_lookup = (try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"greet\"}")).object.get("structuredContent").?.object;
    const greeting_lookup = (try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"greeting\"}")).object.get("structuredContent").?.object;
    const path_required = [_][2][]const u8{
        .{ "from_entity_id", try std.fmt.allocPrint(arena, "{d}", .{greet_lookup.get("definitions").?.array.items[0].object.get("id").?.integer}) },
        .{ "to_entity_id", try std.fmt.allocPrint(arena, "{d}", .{greeting_lookup.get("definitions").?.array.items[0].object.get("id").?.integer}) },
        .{ "snapshot_token", try std.fmt.allocPrint(arena, "\"{s}\"", .{greet_lookup.get("snapshot").?.object.get("token").?.string}) },
    };

    const Check = struct {
        fn call(harness: *Harness, a: Allocator, tool: tools.Tool, base: []const u8, argument: []const u8, value: []const u8) !std.json.Value {
            const arguments = try std.fmt.allocPrint(a, "{{{s}\"{s}\":{s}}}", .{ base, argument, value });
            return harness.callTool(a, @tagName(tool), arguments);
        }
        fn refused(result: std.json.Value, needle: []const u8) !void {
            try testing.expect(result.object.get("isError").?.bool);
            const text = result.object.get("content").?.array.items[0].object.get("text").?.string;
            try testing.expect(std.mem.indexOf(u8, text, needle) != null);
        }
        fn accepted(result: std.json.Value) !void {
            try testing.expect(!result.object.get("isError").?.bool);
        }
    };

    for (tools.definitions) |definition| {
        // References and context need a target; rank_context needs a target
        // and a query; call_path needs its required arguments; the others
        // need nothing.
        const base: []const u8 = switch (definition.tool) {
            .semidx_references, .semidx_context => "\"name\":\"greet\",",
            .semidx_rank_context => "\"query\":\"q\",\"name\":\"greet\",",
            .semidx_call_path => try requiredExcept(arena, &path_required, ""),
            else => "",
        };
        try Check.refused(try Check.call(&h, arena, definition.tool, base, "bogus_argument", "1"), "unknown argument \"bogus_argument\"");
        for (definition.params) |param| {
            const is_rank = definition.tool == .semidx_rank_context;
            const own_base = if (definition.tool == .semidx_call_path)
                try requiredExcept(arena, &path_required, param.name)
            else if (is_rank and std.mem.eql(u8, param.name, "query"))
                "\"name\":\"greet\","
            else if (std.mem.eql(u8, param.name, "name") or std.mem.eql(u8, param.name, "entity_id"))
                (if (is_rank) "\"query\":\"q\"," else "")
            else
                base;
            switch (param.type) {
                .string => try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "1"), "must be a string"),
                .entity_id => {
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "\"1\""), "must be an integer");
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "-1"), "is not an entity id");
                },
                .bound => |bound| {
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "\"1\""), "must be an integer");
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "0"), "must be between 1 and");
                    const above = try std.fmt.allocPrint(arena, "{d}", .{@as(u64, bound.maximum) + 1});
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, above), "must be between 1 and");
                    const maximum = try std.fmt.allocPrint(arena, "{d}", .{bound.maximum});
                    try Check.accepted(try Check.call(&h, arena, definition.tool, own_base, param.name, maximum));
                },
                .count => |count| {
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "\"1\""), "must be an integer");
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "0"), "must be between 1 and");
                    const above = try std.fmt.allocPrint(arena, "{d}", .{count.maximum + 1});
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, above), "must be between 1 and");
                    const maximum = try std.fmt.allocPrint(arena, "{d}", .{count.maximum});
                    try Check.accepted(try Check.call(&h, arena, definition.tool, own_base, param.name, maximum));
                },
                .choice => |choice| {
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "1"), "must be a string");
                    try Check.refused(try Check.call(&h, arena, definition.tool, own_base, param.name, "\"not-a-value\""), "unsupported value");
                    for (choice.values) |value| {
                        const quoted = try std.fmt.allocPrint(arena, "\"{s}\"", .{value});
                        try Check.accepted(try Check.call(&h, arena, definition.tool, own_base, param.name, quoted));
                    }
                },
            }
        }
    }

    const list = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ modern_meta ++ "}}")).?;
    for (list.object.get("result").?.object.get("tools").?.array.items) |tool| {
        const annotations = tool.object.get("annotations").?.object;
        const name = tool.object.get("name").?.string;
        const publishes = std.mem.eql(u8, "semidx_refresh", name) or std.mem.eql(u8, "semidx_sync", name);
        try testing.expectEqual(!publishes, annotations.get("readOnlyHint").?.bool);
        try testing.expect(!annotations.get("openWorldHint").?.bool);
        // Sync and refresh rebuild the server's own index and touch no file.
        if (publishes) try testing.expect(!annotations.get("destructiveHint").?.bool);
    }
}

// -- semidx_call_path (Plan 032) ----------------------------------------------

/// alpha -> beta -> gamma in one unit, an unresolved call in beta, and a
/// definition nothing calls.
const call_path_source =
    \\pub fn alpha() void {
    \\    beta();
    \\}
    \\
    \\fn beta() void {
    \\    gamma();
    \\    missing();
    \\}
    \\
    \\fn gamma() void {}
    \\
    \\fn lonely() void {}
    \\
;

const Lookup = struct { id: i64, token: []const u8 };

fn lookupDefinition(h: *Harness, arena: Allocator, name: []const u8) !Lookup {
    const arguments = try std.fmt.allocPrint(arena, "{{\"name\":\"{s}\",\"resolution\":\"fact\"}}", .{name});
    const result = try h.callTool(arena, "semidx_find_definitions", arguments);
    try testing.expect(!result.object.get("isError").?.bool);
    const structured = result.object.get("structuredContent").?.object;
    const definitions = structured.get("definitions").?.array.items;
    try testing.expectEqual(@as(usize, 1), definitions.len);
    return .{
        .id = definitions[0].object.get("id").?.integer,
        .token = structured.get("snapshot").?.object.get("token").?.string,
    };
}

fn callPathArguments(arena: Allocator, from: i64, to: i64, token: []const u8, extra: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{{\"from_entity_id\":{d},\"to_entity_id\":{d},\"snapshot_token\":\"{s}\"{s}}}", .{ from, to, token, extra });
}

fn callPathResult(h: *Harness, arena: Allocator, arguments: []const u8) !std.json.ObjectMap {
    const result = try h.callTool(arena, "semidx_call_path", arguments);
    if (result.object.get("isError").?.bool) {
        std.debug.print("unexpected tool error: {s}\n", .{try toolError(result)});
        return error.TestUnexpectedToolError;
    }
    return result.object.get("structuredContent").?.object;
}

fn initCallPathHarness(h: *Harness, evidence_text: bool, extra_path: []const u8) !void {
    try h.initNamed(evidence_text, extra_path, call_path_source);
    h.server.options.call_path = .{ .max_candidates = 1_000 };
}

test "semidx_call_path and the snapshot token exist only with a call-path configuration" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.initNamed(false, "extra.zig", call_path_source);
    defer h.deinit();

    const list = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ modern_meta ++ "}}")).?;
    for (list.object.get("result").?.object.get("tools").?.array.items) |tool| {
        try testing.expect(!std.mem.eql(u8, "semidx_call_path", tool.object.get("name").?.string));
    }
    const refused = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++
        ",\"name\":\"semidx_call_path\",\"arguments\":{}}}")).?;
    try testing.expectEqual(@as(i64, -32602), errorCode(refused));
    const found = (try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"alpha\"}")).object.get("structuredContent").?.object;
    try testing.expect(found.get("snapshot").?.object.get("token") == null);

    h.server.options.call_path = .{ .max_candidates = 1_000 };
    const offered = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{" ++ modern_meta ++ "}}")).?;
    var listed = false;
    for (offered.object.get("result").?.object.get("tools").?.array.items) |tool| {
        if (std.mem.eql(u8, "semidx_call_path", tool.object.get("name").?.string)) listed = true;
    }
    try testing.expect(listed);
    const alpha = try lookupDefinition(&h, arena, "alpha");
    try testing.expectEqual(@as(usize, tools.snapshot_token_len), alpha.token.len);
}

test "a found call path renders every hop's call site and producer and never source text" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // Evidence text is opted in, and this tool still renders none.
    try initCallPathHarness(&h, true, "extra.zig");
    defer h.deinit();

    const alpha = try lookupDefinition(&h, arena, "alpha");
    const beta = try lookupDefinition(&h, arena, "beta");
    const gamma = try lookupDefinition(&h, arena, "gamma");
    const result = try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ""));
    try testing.expect(!result.object.get("isError").?.bool);
    const text = result.object.get("content").?.array.items[0].object.get("text").?.string;
    try testing.expect(std.mem.indexOf(u8, text, "source_text") == null);
    try testing.expect(std.mem.indexOf(u8, text, "gamma();") == null);

    const structured = result.object.get("structuredContent").?.object;
    try testing.expectEqualStrings(alpha.token, structured.get("snapshot").?.object.get("token").?.string);
    try testing.expectEqualStrings("found", structured.get("outcome").?.string);
    try testing.expect(structured.get("max_hops").? == .null);
    try testing.expectEqual(@as(i64, 1_000), structured.get("candidate_budget").?.integer);
    try testing.expect(structured.get("next_step") == null);
    try testing.expect(structured.get("unresolved_example") == null);

    const path = structured.get("path").?.object;
    try testing.expectEqual(@as(i64, 2), path.get("hops").?.integer);
    const definitions = path.get("definitions").?.array.items;
    const steps = path.get("steps").?.array.items;
    try testing.expectEqual(@as(usize, 3), definitions.len);
    try testing.expectEqual(@as(usize, 2), steps.len);
    for ([_]i64{ alpha.id, beta.id, gamma.id }, [_][]const u8{ "alpha", "beta", "gamma" }, definitions) |id, name, definition| {
        try testing.expectEqual(id, definition.object.get("id").?.integer);
        try testing.expectEqualStrings(name, definition.object.get("name").?.string);
        try testing.expectEqualStrings("extra.zig", definition.object.get("path").?.string);
        try testing.expect(definition.object.get("range").?.object.get("start_line") != null);
    }
    // Each step joins the definitions on either side of it, and its call
    // site is the line the call is written on.
    for (steps, 0..) |step, i| {
        try testing.expectEqual(definitions[i].object.get("id").?.integer, step.object.get("source_id").?.integer);
        try testing.expectEqual(definitions[i + 1].object.get("id").?.integer, step.object.get("target_id").?.integer);
        try testing.expectEqualStrings("calls", step.object.get("kind").?.string);
        try testing.expectEqualStrings("fact", step.object.get("resolution").?.object.get("category").?.string);
        try testing.expectEqualStrings("current", step.object.get("freshness").?.string);
        try testing.expectEqualStrings("frontend.zig", step.object.get("producer").?.object.get("name").?.string);
        try testing.expectEqualStrings("extra.zig", step.object.get("call_site").?.object.get("path").?.string);
    }
    try testing.expectEqual(@as(i64, 2), steps[0].object.get("call_site").?.object.get("range").?.object.get("start_line").?.integer);
    try testing.expectEqual(@as(i64, 6), steps[1].object.get("call_site").?.object.get("range").?.object.get("start_line").?.integer);

    // The same graph, asked for the same pair, is answered the same way.
    const again = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ""));
    try testing.expectEqual(structured.get("inspected_candidates").?.integer, again.get("inspected_candidates").?.integer);
    for (steps, again.get("path").?.object.get("steps").?.array.items) |first, second| {
        try testing.expectEqual(first.object.get("assertion_id").?.integer, second.object.get("assertion_id").?.integer);
    }
}

test "a negative call path is scoped, cites an unresolved call it reached, and says what to do next" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try initCallPathHarness(&h, false, "extra.zig");
    defer h.deinit();

    const alpha = try lookupDefinition(&h, arena, "alpha");
    const beta = try lookupDefinition(&h, arena, "beta");
    const gamma = try lookupDefinition(&h, arena, "gamma");
    const lonely = try lookupDefinition(&h, arena, "lonely");

    // Through one hop: beta's calls are past the bound and not read.
    const bounded = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ",\"max_hops\":1"));
    try testing.expectEqualStrings("no_path", bounded.get("outcome").?.string);
    try testing.expectEqual(@as(i64, 1), bounded.get("max_hops").?.integer);
    try testing.expectEqualStrings("retry_without_max_hops", bounded.get("next_step").?.object.get("action").?.string);
    try testing.expect(bounded.get("unresolved_example") == null);

    // Complete: no route, and the unresolved call met on the way in beta.
    const none = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, lonely.id, alpha.token, ""));
    try testing.expectEqualStrings("no_path", none.get("outcome").?.string);
    try testing.expect(none.get("next_step") == null);
    const example = none.get("unresolved_example").?.object;
    const prefix = example.get("prefix").?.object;
    try testing.expectEqual(@as(i64, 1), prefix.get("hops").?.integer);
    try testing.expectEqual(beta.id, prefix.get("definitions").?.array.items[1].object.get("id").?.integer);
    const call = example.get("call").?.object;
    try testing.expectEqual(beta.id, call.get("source_id").?.integer);
    try testing.expectEqualStrings("missing", call.get("designator").?.object.get("name").?.string);
    try testing.expectEqualStrings("unresolved", call.get("resolution").?.object.get("category").?.string);
    try testing.expect(call.get("resolution").?.object.get("explanation") != null);
    try testing.expect(call.get("target_id") == null);

    // The example is omitted whole when it does not fit, and the outcome stays.
    const tiny = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, lonely.id, alpha.token, ",\"max_response_bytes\":1"));
    try testing.expectEqualStrings("no_path", tiny.get("outcome").?.string);
    try testing.expect(tiny.get("unresolved_example") == null);
    try testing.expect(tiny.get("unresolved_example_omitted").?.bool);

    // A work limit leaves reachability open and points at the target's callers.
    h.server.options.call_path = .{ .max_candidates = 1 };
    const limited = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ""));
    try testing.expectEqualStrings("search_limit_reached", limited.get("outcome").?.string);
    try testing.expect(limited.get("path") == null and limited.get("unresolved_example") == null);
    try testing.expectEqual(@as(i64, 1), limited.get("inspected_candidates").?.integer);
    const step = limited.get("next_step").?.object;
    try testing.expectEqualStrings("inspect_callers", step.get("action").?.string);
    try testing.expectEqual(gamma.id, step.get("entity_id").?.integer);
}

test "the snapshot token binds endpoint ids to one publication of one server process" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try initCallPathHarness(&h, false, "extra.zig");
    defer h.deinit();

    const alpha = try lookupDefinition(&h, arena, "alpha");
    const gamma = try lookupDefinition(&h, arena, "gamma");
    try testing.expectEqualStrings(alpha.token, gamma.token);

    // An unchanged sync publishes nothing, so the token still holds.
    _ = try h.callTool(arena, "semidx_sync", "{}");
    try testing.expectEqualStrings("found", (try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ""))).get("outcome").?.string);

    // An altered token is refused before either id is read, even ids that
    // name nothing.
    var altered = try arena.dupe(u8, alpha.token);
    altered[0] = if (altered[0] == '0') '1' else '0';
    const mismatch = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, 999_999, 999_998, altered, "")));
    try testing.expect(std.mem.startsWith(u8, mismatch, "semidx_snapshot_token_mismatch:"));
    for ([_][]const u8{ "", "not-a-token", alpha.token[0 .. alpha.token.len - 1] }) |malformed| {
        const refused = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, gamma.id, malformed, "")));
        try testing.expect(std.mem.startsWith(u8, refused, "semidx_snapshot_token_mismatch:"));
    }

    // Another process over the same files reaches the same revision and the
    // same ids, and still refuses this process's token.
    {
        var other: Harness = undefined;
        try initCallPathHarness(&other, false, "extra.zig");
        defer other.deinit();
        const other_alpha = try lookupDefinition(&other, arena, "alpha");
        const other_gamma = try lookupDefinition(&other, arena, "gamma");
        try testing.expectEqual(h.server.snapshot.revision, other.server.snapshot.revision);
        try testing.expectEqual(alpha.id, other_alpha.id);
        const foreign = try toolError(try other.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, gamma.id, alpha.token, "")));
        try testing.expect(std.mem.startsWith(u8, foreign, "semidx_snapshot_token_mismatch:"));
        try testing.expectEqualStrings("found", (try callPathResult(&other, arena, try callPathArguments(arena, other_alpha.id, other_gamma.id, other_alpha.token, ""))).get("outcome").?.string);
    }

    // A changed sync publishes the next snapshot: the old token is refused
    // for the very same ids, and fresh lookups work.
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "extra.zig", .data = call_path_source ++ "\nfn added() void {}\n" });
    // Before the sync, the edit fails the preflight closed, as for every
    // graph-reading tool.
    const unsynced = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, gamma.id, alpha.token, "")));
    try testing.expect(std.mem.startsWith(u8, unsynced, "semidx_preflight_out_of_date:"));
    _ = try h.callTool(arena, "semidx_sync", "{}");
    const old = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, gamma.id, alpha.token, "")));
    try testing.expect(std.mem.startsWith(u8, old, "semidx_snapshot_token_mismatch:"));
    const new_alpha = try lookupDefinition(&h, arena, "alpha");
    const new_gamma = try lookupDefinition(&h, arena, "gamma");
    try testing.expect(!std.mem.eql(u8, alpha.token, new_alpha.token));
    try testing.expectEqualStrings("found", (try callPathResult(&h, arena, try callPathArguments(arena, new_alpha.id, new_gamma.id, new_alpha.token, ""))).get("outcome").?.string);
}

test "call path endpoints are required, distinct, live definitions" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try initCallPathHarness(&h, false, "extra.zig");
    defer h.deinit();

    const alpha = try lookupDefinition(&h, arena, "alpha");
    const missing_token = try toolError(try h.callTool(arena, "semidx_call_path", try std.fmt.allocPrint(arena, "{{\"from_entity_id\":{d},\"to_entity_id\":{d}}}", .{ alpha.id, alpha.id })));
    try testing.expect(std.mem.indexOf(u8, missing_token, "missing required argument \"snapshot_token\"") != null);
    const missing_to = try toolError(try h.callTool(arena, "semidx_call_path", try std.fmt.allocPrint(arena, "{{\"from_entity_id\":{d},\"snapshot_token\":\"{s}\"}}", .{ alpha.id, alpha.token })));
    try testing.expect(std.mem.indexOf(u8, missing_to, "missing required argument \"to_entity_id\"") != null);

    const same = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, alpha.id, alpha.token, "")));
    try testing.expect(std.mem.indexOf(u8, same, "two distinct definitions") != null);

    const absent = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, alpha.id, 999_999, alpha.token, "")));
    try testing.expect(std.mem.startsWith(u8, absent, "semidx_call_path_endpoint_unavailable: to_entity_id 999999 is not a live entity"));

    const file = h.server.snapshot.unitByPath("extra.zig").?.entity;
    const not_definition = try toolError(try h.callTool(arena, "semidx_call_path", try callPathArguments(arena, @backingInt(file), alpha.id, alpha.token, "")));
    try testing.expect(std.mem.startsWith(u8, not_definition, "semidx_call_path_endpoint_unavailable: from_entity_id"));
    try testing.expect(std.mem.indexOf(u8, not_definition, "is not a definition") != null);
}

test "a proof is emitted whole at its exact encoded size and refused one byte below it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // A path that needs escaping and multibyte characters in every location.
    const escaped_path = "d\u{fc}r \"q\" \\ \u{2603}.zig";
    try initCallPathHarness(&h, false, escaped_path);
    defer h.deinit();

    const alpha = try lookupDefinition(&h, arena, "alpha");
    const gamma = try lookupDefinition(&h, arena, "gamma");

    const tiny = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, ",\"max_response_bytes\":1"));
    try testing.expectEqualStrings("response_limit_reached", tiny.get("outcome").?.string);
    try testing.expect(tiny.get("path") == null);
    const required: i64 = tiny.get("required_path_bytes").?.integer;
    const hint = tiny.get("next_step").?.object;
    try testing.expectEqualStrings("increase_max_response_bytes", hint.get("action").?.string);
    try testing.expectEqual(required, hint.get("max_response_bytes").?.integer);

    const exact = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, try std.fmt.allocPrint(arena, ",\"max_response_bytes\":{d}", .{required})));
    try testing.expectEqualStrings("found", exact.get("outcome").?.string);
    const path = exact.get("path").?;
    try testing.expectEqualStrings(escaped_path, path.object.get("definitions").?.array.items[0].object.get("path").?.string);
    // Encoded independently from the parsed proof, the same bytes.
    const encoded = try std.json.Stringify.valueAlloc(arena, path, .{});
    try testing.expectEqual(@as(usize, @intCast(required)), encoded.len);
    try testing.expect(std.mem.indexOf(u8, encoded, "\\\"q\\\" \\\\") != null);

    const below = try callPathResult(&h, arena, try callPathArguments(arena, alpha.id, gamma.id, alpha.token, try std.fmt.allocPrint(arena, ",\"max_response_bytes\":{d}", .{required - 1})));
    try testing.expectEqualStrings("response_limit_reached", below.get("outcome").?.string);
    try testing.expectEqual(required, below.get("required_path_bytes").?.integer);
}

/// `"name":value,` for every pair but `skip`, for a call that must carry all
/// of a tool's required arguments except the one under test.
fn requiredExcept(arena: Allocator, pairs: []const [2][]const u8, skip: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (pairs) |pair| {
        if (std.mem.eql(u8, pair[0], skip)) continue;
        try out.print(arena, "\"{s}\":{s},", .{ pair[0], pair[1] });
    }
    return out.items;
}

test "the product version is reported in server identity and health, apart from the contract version" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const discover = (try h.send(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{" ++ modern_meta ++ "}}")).?;
    const server_info = discover.object.get("result").?.object.get("_meta").?.object.get("io.modelcontextprotocol/serverInfo").?.object;
    try testing.expectEqualStrings(protocol.product_version, server_info.get("version").?.string);

    const health = try h.callTool(arena, "semidx_health", "{}");
    const structured = health.object.get("structuredContent").?.object;
    try testing.expectEqualStrings(protocol.product_version, structured.get("product_version").?.string);
    try testing.expectEqualStrings(protocol.product_version, structured.get("server").?.object.get("version").?.string);
    try testing.expect(structured.get("semantic_contract_version").? == .null);
}

test "tool results carry resolution, freshness, producer, and the snapshot revision" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const found = try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"greet\"}");
    try testing.expect(!found.object.get("isError").?.bool);
    const structured = found.object.get("structuredContent").?.object;
    try testing.expectEqual(@as(i64, @intCast(h.server.snapshot.revision)), structured.get("snapshot").?.object.get("revision").?.integer);
    const definition = structured.get("definitions").?.array.items[0].object;
    try testing.expectEqualStrings("function", definition.get("role").?.string);
    try testing.expectEqualStrings("current", definition.get("freshness").?.string);
    const existence = definition.get("existence").?.object;
    try testing.expectEqualStrings("fact", existence.get("resolution").?.object.get("category").?.string);
    try testing.expectEqualStrings("frontend.zig", existence.get("producer").?.object.get("name").?.string);
    try testing.expectEqualStrings("greeter.zig", definition.get("evidence").?.object.get("unit").?.object.get("path").?.string);

    // The text block is the structured result, serialized.
    const text = found.object.get("content").?.array.items[0].object.get("text").?.string;
    const reparsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    try testing.expectEqual(structured.get("total").?.integer, reparsed.object.get("total").?.integer);

    const refs = try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\"}");
    const relationships = refs.object.get("structuredContent").?.object.get("relationships").?.array.items;
    try testing.expectEqual(@as(usize, 1), relationships.len);
    const call = relationships[0].object;
    try testing.expectEqualStrings("calls", call.get("kind").?.string);
    try testing.expectEqualStrings("fact", call.get("resolution").?.object.get("category").?.string);
    try testing.expectEqualStrings("greet", call.get("source").?.object.get("name").?.string);

    const ctx = try h.callTool(arena, "semidx_context", "{\"path\":\"greeter.zig\"}");
    const focus = ctx.object.get("structuredContent").?.object.get("focus").?.array.items[0].object;
    try testing.expectEqualStrings("file", focus.get("entity").?.object.get("kind").?.string);
    try testing.expectEqualStrings("current", focus.get("unit").?.object.get("analysis").?.string);
    try testing.expect(focus.get("diagnostics").?.array.items.len > 0);
    var defines: usize = 0;
    for (focus.get("outgoing").?.array.items) |item| {
        if (std.mem.eql(u8, item.object.get("kind").?.string, "defines")) defines += 1;
    }
    try testing.expectEqual(@as(usize, 2), defines);

    // Bounds report truncation instead of silently dropping entries.
    const bounded = try h.callTool(arena, "semidx_find_definitions", "{\"limit\":1}");
    const bounded_result = bounded.object.get("structuredContent").?.object;
    try testing.expectEqual(@as(usize, 1), bounded_result.get("definitions").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), bounded_result.get("total").?.integer);
    try testing.expect(bounded_result.get("truncated").?.bool);
}

test "the default repository map is compact, and a full map recovers every unit and entity field" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const compact = (try h.callTool(arena, "semidx_repo_map", "{}")).object.get("structuredContent").?.object;
    const compact_bytes = h.out.written().len;
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "start_byte") == null);
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "file_entity_id") == null);
    const compact_file = compact.get("files").?.array.items[0].object;
    const compact_unit = compact_file.get("unit").?.object;
    try testing.expectEqualStrings("greeter.zig", compact_unit.get("path").?.string);
    try testing.expectEqualStrings("zig", compact_unit.get("language").?.string);
    try testing.expectEqualStrings("current", compact_unit.get("analysis").?.string);
    try testing.expect(compact_file.get("diagnostics").?.object.get("unsupported_construct").?.integer > 0);
    try testing.expectEqual(@as(i64, 2), compact_file.get("top_level_definitions_total").?.integer);
    try testing.expect(!compact_file.get("definitions_truncated").?.bool);
    try testing.expectEqual(@as(i64, 0), compact_file.get("nested_definitions_total").?.integer);
    for (compact_file.get("definitions").?.array.items) |item| {
        const definition = item.object;
        try testing.expect(definition.get("id") != null);
        try testing.expectEqualStrings("function", definition.get("role").?.string);
        try testing.expect(definition.get("name") != null);
        try testing.expectEqualStrings("current", definition.get("freshness").?.string);
        const range = definition.get("range").?.object;
        try testing.expect(range.get("start_line").?.integer <= range.get("end_line").?.integer);
        try testing.expectEqual(@as(usize, 2), range.count());
        try testing.expect(definition.get("evidence") == null and definition.get("kind") == null);
    }
    const compact_budget = compact.get("budget").?.object;
    try testing.expectEqualStrings("compact", compact_budget.get("detail").?.string);
    try testing.expectEqual(@as(i64, 100), compact_budget.get("limit").?.integer);
    try testing.expectEqual(@as(i64, 50), compact_budget.get("definitions_per_file").?.integer);

    const full = (try h.callTool(arena, "semidx_repo_map", "{\"detail\":\"full\"}")).object.get("structuredContent").?.object;
    try testing.expect(h.out.written().len > compact_bytes);
    const full_file = full.get("files").?.array.items[0].object;
    const full_unit = full_file.get("unit").?.object;
    for ([_][]const u8{ "id", "path", "language", "analysis", "file_entity_id", "content_revision", "analysis_revision" }) |field| {
        try testing.expect(full_unit.get(field) != null);
    }
    for (full_file.get("definitions").?.array.items) |item| {
        const definition = item.object;
        for ([_][]const u8{ "id", "kind", "language", "role", "name", "freshness", "evidence" }) |field| {
            try testing.expect(definition.get(field) != null);
        }
        const evidence = definition.get("evidence").?.object;
        try testing.expectEqualStrings("greeter.zig", evidence.get("unit").?.object.get("path").?.string);
        try testing.expectEqual(@as(usize, 6), evidence.get("range").?.object.count());
    }
    try testing.expectEqualStrings("full", full.get("budget").?.object.get("detail").?.string);

    // Item bounds report what was cut, per file and per list.
    const bounded = (try h.callTool(arena, "semidx_repo_map", "{\"definitions_per_file\":1}")).object.get("structuredContent").?.object;
    const bounded_file = bounded.get("files").?.array.items[0].object;
    try testing.expectEqual(@as(usize, 1), bounded_file.get("definitions").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), bounded_file.get("top_level_definitions_total").?.integer);
    try testing.expect(bounded_file.get("definitions_truncated").?.bool);
    try testing.expectEqual(@as(i64, 1), bounded.get("budget").?.object.get("definitions_per_file").?.integer);
}

test "compact context keeps every claim's resolution, producer, and freshness; full context keeps the evidence for review" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // `shout` makes one call the frontend cannot resolve.
    try h.init(false, "const std = @import(\"std\");\n\npub fn shout() void {\n    std.debug.print(\"x\", .{});\n}\n");
    defer h.deinit();

    const compact_result = try h.callTool(arena, "semidx_context", "{\"name\":\"shout\"}");
    const compact = compact_result.object.get("structuredContent").?.object;
    const compact_text = compact_result.object.get("content").?.array.items[0].object.get("text").?.string;
    for ([_][]const u8{ "\"explanation\"", "\"method\"", "\"start_byte\"", "\"start_column\"", "\"extension\"", "\"version\"", "\"file_entity_id\"" }) |absent| {
        try testing.expect(std.mem.indexOf(u8, compact_text, absent) == null);
    }
    const compact_budget = compact.get("budget").?.object;
    try testing.expectEqualStrings("compact", compact_budget.get("detail").?.string);
    try testing.expectEqual(@as(i64, 50), compact_budget.get("relationship_limit").?.integer);
    try testing.expectEqual(@as(i64, 50), compact_budget.get("diagnostic_limit").?.integer);
    try testing.expectEqual(@as(i64, 10), compact_budget.get("focus_limit").?.integer);

    const compact_focus = compact.get("focus").?.array.items[0].object;
    const focus_entity = compact_focus.get("entity").?.object;
    const focus_id = focus_entity.get("id").?.integer;
    try testing.expectEqual(@as(usize, 0), focus_entity.get("container_path").?.array.items.len);
    try testing.expectEqualStrings("extra.zig", focus_entity.get("evidence").?.object.get("unit").?.object.get("path").?.string);
    const existence = focus_entity.get("existence").?.object;
    try testing.expectEqualStrings("fact", existence.get("resolution").?.object.get("category").?.string);
    try testing.expectEqualStrings("frontend.zig", existence.get("producer").?.object.get("name").?.string);
    try testing.expectEqualStrings("current", existence.get("freshness").?.string);

    var compact_unresolved = false;
    for (compact_focus.get("outgoing").?.array.items) |item| {
        const relationship = item.object;
        // The focus end is named by id alone.
        const source = relationship.get("source").?.object;
        try testing.expectEqual(focus_id, source.get("id").?.integer);
        try testing.expectEqual(@as(usize, 1), source.count());
        try testing.expectEqualStrings("frontend.zig", relationship.get("producer").?.object.get("name").?.string);
        try testing.expectEqualStrings("current", relationship.get("freshness").?.string);
        try testing.expect(relationship.get("revision") == null);
        try testing.expectEqual(@as(usize, 2), relationship.get("evidence").?.object.get("range").?.object.count());
        const resolution = relationship.get("resolution").?.object;
        if (std.mem.eql(u8, "unresolved", resolution.get("category").?.string)) {
            // An unresolved claim stays unresolved: it names what is missing
            // and a designator, never an entity.
            try testing.expect(resolution.get("missing") != null);
            const target = relationship.get("target").?.object;
            const designator = target.get("designator").?.object;
            try testing.expectEqualStrings("print", designator.get("name").?.string);
            try testing.expectEqualStrings("std.debug", designator.get("qualifier").?.string);
            try testing.expect(target.get("entity") == null);
            compact_unresolved = true;
        }
    }
    try testing.expect(compact_unresolved);
    for (compact_focus.get("incoming").?.array.items) |item| {
        const target = item.object.get("target").?.object.get("entity").?.object;
        try testing.expectEqual(@as(usize, 1), target.count());
        try testing.expectEqualStrings("file", item.object.get("source").?.object.get("kind").?.string);
    }
    try testing.expect(compact_focus.get("diagnostics").?.array.items.len > 0);
    for (compact_focus.get("diagnostics").?.array.items) |item| {
        const diagnostic = item.object;
        try testing.expect(diagnostic.get("kind") != null and diagnostic.get("message") != null);
        try testing.expect(diagnostic.get("producer").?.object.get("name") != null);
        try testing.expect(diagnostic.get("unit") == null and diagnostic.get("revision") == null);
    }

    // Full context exposes everything review and impact analysis read.
    const full = (try h.callTool(arena, "semidx_context", "{\"name\":\"shout\",\"detail\":\"full\"}")).object.get("structuredContent").?.object;
    try testing.expectEqualStrings("full", full.get("budget").?.object.get("detail").?.string);
    const full_focus = full.get("focus").?.array.items[0].object;
    const full_entity = full_focus.get("entity").?.object;
    try testing.expect(full_entity.get("extension") != null and full_entity.get("created_revision") != null);
    const full_existence = full_entity.get("existence").?.object;
    try testing.expect(full_existence.get("assertion_id") != null and full_existence.get("revision") != null);
    try testing.expect(full_existence.get("resolution").?.object.get("method") != null);
    try testing.expect(full_existence.get("producer").?.object.get("version") != null);
    try testing.expect(full_focus.get("unit").?.object.get("file_entity_id") != null);
    var full_unresolved = false;
    for (full_focus.get("outgoing").?.array.items) |item| {
        const relationship = item.object;
        try testing.expect(relationship.get("revision") != null);
        try testing.expect(relationship.get("producer").?.object.get("version") != null);
        try testing.expectEqual(@as(usize, 6), relationship.get("evidence").?.object.get("range").?.object.count());
        try testing.expect(relationship.get("evidence").?.object.get("unit").?.object.get("id") != null);
        try testing.expect(relationship.get("source").?.object.get("evidence") != null);
        const resolution = relationship.get("resolution").?.object;
        if (std.mem.eql(u8, "unresolved", resolution.get("category").?.string)) {
            try testing.expect(resolution.get("explanation") != null);
            full_unresolved = true;
        }
    }
    try testing.expect(full_unresolved);
    for (full_focus.get("diagnostics").?.array.items) |item| {
        try testing.expect(item.object.get("unit") != null and item.object.get("revision") != null);
    }

    // Each list reports its own total and truncation.
    const bounded = (try h.callTool(arena, "semidx_context", "{\"path\":\"greeter.zig\",\"relationship_limit\":1,\"diagnostic_limit\":1}")).object.get("structuredContent").?.object;
    const bounded_focus = bounded.get("focus").?.array.items[0].object;
    try testing.expectEqual(@as(usize, 1), bounded_focus.get("outgoing").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), bounded_focus.get("outgoing_total").?.integer);
    try testing.expect(bounded_focus.get("outgoing_truncated").?.bool);
    try testing.expectEqual(@as(i64, 1), bounded_focus.get("incoming_total").?.integer);
    try testing.expect(!bounded_focus.get("incoming_truncated").?.bool);
    const diagnostics_total = bounded_focus.get("diagnostics_total").?.integer;
    try testing.expectEqual(@as(usize, @min(1, @as(usize, @intCast(diagnostics_total)))), bounded_focus.get("diagnostics").?.array.items.len);
    try testing.expectEqual(diagnostics_total > 1, bounded_focus.get("diagnostics_truncated").?.bool);
    try testing.expectEqual(@as(i64, 1), bounded.get("focus_total").?.integer);
    try testing.expect(!bounded.get("focus_truncated").?.bool);
    try testing.expectEqual(@as(i64, 1), bounded.get("budget").?.object.get("diagnostic_limit").?.integer);

    // The other list tools name the limits they applied.
    const found = (try h.callTool(arena, "semidx_find_definitions", "{\"limit\":3}")).object.get("structuredContent").?.object;
    try testing.expectEqual(@as(i64, 3), found.get("budget").?.object.get("limit").?.integer);
    const refs = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\"}")).object.get("structuredContent").?.object;
    try testing.expectEqual(@as(i64, 100), refs.get("budget").?.object.get("limit").?.integer);
    try testing.expectEqual(@as(i64, 50), refs.get("budget").?.object.get("target_limit").?.integer);
}

test "compact references render each target once and keep every claim's resolution; full references keep every field" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // `shout` makes one call the frontend resolves and one it cannot.
    try h.init(false, "const std = @import(\"std\");\n\npub fn shout() void {\n    std.debug.print(\"x\", .{});\n    loud();\n}\n\nfn loud() void {}\n");
    defer h.deinit();

    const compact_result = try h.callTool(arena, "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\"}");
    const compact_bytes = h.out.written().len;
    const compact = compact_result.object.get("structuredContent").?.object;
    const compact_text = compact_result.object.get("content").?.array.items[0].object.get("text").?.string;
    for ([_][]const u8{ "\"explanation\"", "\"method\"", "\"start_byte\"", "\"extension\"", "\"version\"", "\"created_revision\"" }) |absent| {
        try testing.expect(std.mem.indexOf(u8, compact_text, absent) == null);
    }
    const compact_budget = compact.get("budget").?.object;
    try testing.expectEqualStrings("compact", compact_budget.get("detail").?.string);
    try testing.expectEqual(@as(i64, 100), compact_budget.get("limit").?.integer);
    try testing.expectEqual(@as(i64, 50), compact_budget.get("target_limit").?.integer);
    try testing.expectEqual(@as(i64, 1), compact.get("targets_total").?.integer);
    try testing.expect(!compact.get("targets_truncated").?.bool);

    // The target is rendered once, with its existence claim.
    const target = compact.get("targets").?.array.items[0].object;
    const target_id = target.get("id").?.integer;
    try testing.expectEqualStrings("shout", target.get("name").?.string);
    const existence = target.get("existence").?.object;
    try testing.expectEqualStrings("fact", existence.get("resolution").?.object.get("category").?.string);
    try testing.expectEqualStrings("frontend.zig", existence.get("producer").?.object.get("name").?.string);
    try testing.expectEqualStrings("current", existence.get("freshness").?.string);

    const relationships = compact.get("relationships").?.array.items;
    try testing.expectEqual(@as(i64, 2), compact.get("relationships_total").?.integer);
    try testing.expectEqual(@as(usize, 2), relationships.len);
    var fact_to_loud = false;
    var unresolved_print = false;
    for (relationships) |item| {
        const relationship = item.object;
        try testing.expectEqualStrings("outgoing", relationship.get("direction").?.string);
        try testing.expectEqualStrings("calls", relationship.get("kind").?.string);
        try testing.expectEqualStrings("frontend.zig", relationship.get("producer").?.object.get("name").?.string);
        try testing.expectEqualStrings("current", relationship.get("freshness").?.string);
        const evidence = relationship.get("evidence").?.object;
        try testing.expectEqualStrings("extra.zig", evidence.get("unit").?.object.get("path").?.string);
        try testing.expectEqual(@as(usize, 2), evidence.get("range").?.object.count());
        // The target end is the listed target, named by id alone.
        const source = relationship.get("source").?.object;
        try testing.expectEqual(target_id, source.get("id").?.integer);
        try testing.expectEqual(@as(usize, 1), source.count());
        const resolution = relationship.get("resolution").?.object;
        const end = relationship.get("target").?.object;
        if (std.mem.eql(u8, "unresolved", resolution.get("category").?.string)) {
            try testing.expect(resolution.get("missing") != null);
            const designator = end.get("designator").?.object;
            try testing.expectEqualStrings("print", designator.get("name").?.string);
            try testing.expectEqualStrings("std.debug", designator.get("qualifier").?.string);
            try testing.expect(end.get("entity") == null);
            unresolved_print = true;
        } else {
            try testing.expectEqualStrings("fact", resolution.get("category").?.string);
            const callee = end.get("entity").?.object;
            try testing.expectEqualStrings("loud", callee.get("name").?.string);
            try testing.expect(callee.get("evidence") != null and callee.get("existence") == null);
            fact_to_loud = true;
        }
    }
    try testing.expect(fact_to_loud and unresolved_print);

    // Incoming: the caller is rendered, the listed target is its id.
    const incoming = (try h.callTool(arena, "semidx_references", "{\"name\":\"loud\"}")).object.get("structuredContent").?.object;
    const call = incoming.get("relationships").?.array.items[0].object;
    try testing.expectEqualStrings("shout", call.get("source").?.object.get("name").?.string);
    try testing.expectEqual(@as(usize, 1), call.get("target").?.object.get("entity").?.object.count());

    const full_result = try h.callTool(arena, "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\",\"detail\":\"full\"}");
    try testing.expect(h.out.written().len > compact_bytes);
    const full = full_result.object.get("structuredContent").?.object;
    try testing.expectEqualStrings("full", full.get("budget").?.object.get("detail").?.string);
    const full_target = full.get("targets").?.array.items[0].object;
    try testing.expect(full_target.get("extension") != null and full_target.get("created_revision") != null and full_target.get("observed_revision") != null);
    const full_existence = full_target.get("existence").?.object;
    try testing.expect(full_existence.get("assertion_id") != null and full_existence.get("revision") != null);
    try testing.expect(full_existence.get("producer").?.object.get("version") != null);
    var full_explanation = false;
    var full_method = false;
    for (full.get("relationships").?.array.items) |item| {
        const relationship = item.object;
        try testing.expect(relationship.get("revision") != null);
        try testing.expect(relationship.get("producer").?.object.get("version") != null);
        try testing.expectEqual(@as(usize, 6), relationship.get("evidence").?.object.get("range").?.object.count());
        try testing.expect(relationship.get("evidence").?.object.get("unit").?.object.get("id") != null);
        try testing.expect(relationship.get("source").?.object.get("evidence") != null);
        const resolution = relationship.get("resolution").?.object;
        if (resolution.get("explanation") != null) full_explanation = true;
        if (resolution.get("method") != null) full_method = true;
    }
    try testing.expect(full_explanation and full_method);
}

test "the outline lists a directory's children with exact counts and no definitions" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "pub fn shout() void {\n    loud();\n}\n\nfn loud() void {}\n");
    defer h.deinit();
    try h.tmp.dir.createDirPath(test_io, "lib/deep");
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "lib/a.zig", .data = "pub fn alpha() void {}\n" });
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "lib/deep/b.zig", .data = "pub fn beta() void {}\n\nconst Box = struct {\n    fn open() void {}\n};\n" });
    // An empty container body fails analysis (follow-up 002).
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "lib/broken.zig", .data = "const Empty = struct {};\n" });
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "lib/notes.txt", .data = "not a unit\n" });
    try testing.expect(!(try h.callTool(arena, "semidx_refresh", "{}")).object.get("isError").?.bool);

    const Entries = struct {
        fn of(harness: *Harness, a: Allocator, arguments: []const u8) !std.json.ObjectMap {
            const result = try harness.callTool(a, "semidx_outline", arguments);
            try testing.expect(!result.object.get("isError").?.bool);
            // The outline counts definitions; it never lists one.
            try testing.expect(std.mem.indexOf(u8, harness.out.written(), "\"definitions\"") == null);
            try testing.expect(std.mem.indexOf(u8, harness.out.written(), "alpha") == null);
            return result.object.get("structuredContent").?.object;
        }
        fn named(structured: std.json.ObjectMap, name: []const u8) !std.json.ObjectMap {
            for (structured.get("entries").?.array.items) |entry| {
                if (std.mem.eql(u8, name, entry.object.get("name").?.string)) return entry.object;
            }
            return error.TestExpectedEntry;
        }
    };

    const root = try Entries.of(&h, arena, "{}");
    try testing.expectEqualStrings("", root.get("path_prefix").?.string);
    const names = [_][]const u8{ "extra.zig", "greeter.zig", "lib" };
    const entries = root.get("entries").?.array.items;
    try testing.expectEqual(names.len, entries.len);
    for (names, entries) |name, entry| try testing.expectEqualStrings(name, entry.object.get("name").?.string);
    try testing.expectEqual(@as(i64, 3), root.get("entries_total").?.integer);
    try testing.expect(!root.get("truncated").?.bool);
    try testing.expect(root.get("narrowing_hints") == null);
    try testing.expectEqual(@as(i64, 100), root.get("budget").?.object.get("limit").?.integer);

    const greeter = try Entries.named(root, "greeter.zig");
    try testing.expectEqualStrings("file", greeter.get("type").?.string);
    try testing.expectEqualStrings("greeter.zig", greeter.get("path").?.string);
    try testing.expectEqualStrings("current", greeter.get("unit").?.object.get("analysis").?.string);
    try testing.expectEqual(@as(i64, 2), greeter.get("counts").?.object.get("top_level_definitions").?.integer);
    try testing.expect(greeter.get("counts").?.object.get("units") == null);

    // A directory's counts are cumulative over every unit under it.
    const lib = try Entries.named(root, "lib");
    try testing.expectEqualStrings("directory", lib.get("type").?.string);
    try testing.expectEqualStrings("lib/", lib.get("path").?.string);
    try testing.expect(lib.get("unit") == null);
    const lib_counts = lib.get("counts").?.object;
    try testing.expectEqual(@as(i64, 3), lib_counts.get("units").?.integer);
    try testing.expectEqual(@as(i64, 3), lib_counts.get("languages").?.object.get("zig").?.integer);
    try testing.expectEqual(@as(i64, 0), lib_counts.get("languages").?.object.get("java").?.integer);
    try testing.expectEqual(@as(i64, 2), lib_counts.get("analysis").?.object.get("current").?.integer);
    try testing.expectEqual(@as(i64, 1), lib_counts.get("analysis").?.object.get("pending").?.integer);
    try testing.expectEqual(@as(i64, 1), lib_counts.get("diagnostics").?.object.get("analysis_failed").?.integer);
    try testing.expectEqual(@as(i64, 3), lib_counts.get("top_level_definitions").?.integer);
    try testing.expectEqual(@as(i64, 1), lib_counts.get("nested_definitions").?.integer);

    // Totals agree with health.
    const health = (try h.callTool(arena, "semidx_health", "{}")).object.get("structuredContent").?.object;
    const totals = root.get("totals").?.object;
    try testing.expectEqual(health.get("units").?.object.get("total").?.integer, totals.get("units").?.integer);
    try testing.expectEqual(health.get("diagnostics").?.object.get("unsupported_construct").?.integer, totals.get("diagnostics").?.object.get("unsupported_construct").?.integer);

    // A trailing slash is optional; children are one level deep.
    for ([_][]const u8{ "{\"path_prefix\":\"lib\"}", "{\"path_prefix\":\"lib/\"}" }) |arguments| {
        const in_lib = try Entries.of(&h, arena, arguments);
        try testing.expectEqualStrings("lib/", in_lib.get("path_prefix").?.string);
        const lib_names = [_][]const u8{ "a.zig", "broken.zig", "deep" };
        const lib_entries = in_lib.get("entries").?.array.items;
        try testing.expectEqual(lib_names.len, lib_entries.len);
        for (lib_names, lib_entries) |name, entry| try testing.expectEqualStrings(name, entry.object.get("name").?.string);
        try testing.expectEqual(lib_counts.get("units").?.integer, in_lib.get("totals").?.object.get("units").?.integer);
    }

    // File counts agree with the repository map of the same file.
    const deep = try Entries.of(&h, arena, "{\"path_prefix\":\"lib/deep\"}");
    const b = try Entries.named(deep, "b.zig");
    try testing.expectEqualStrings("lib/deep/b.zig", b.get("path").?.string);
    const map = (try h.callTool(arena, "semidx_repo_map", "{\"path_prefix\":\"lib/deep/\"}")).object.get("structuredContent").?.object;
    const mapped = map.get("files").?.array.items[0].object;
    try testing.expectEqual(mapped.get("top_level_definitions_total").?.integer, b.get("counts").?.object.get("top_level_definitions").?.integer);
    try testing.expectEqual(mapped.get("nested_definitions_total").?.integer, b.get("counts").?.object.get("nested_definitions").?.integer);

    const bounded = try Entries.of(&h, arena, "{\"limit\":1}");
    try testing.expectEqual(@as(usize, 1), bounded.get("entries").?.array.items.len);
    try testing.expectEqual(@as(i64, 3), bounded.get("entries_total").?.integer);
    try testing.expect(bounded.get("truncated").?.bool);
    try expectHint(bounded, "entries", "narrow", &.{ "path_prefix", "language" });
    try expectHint(bounded, "entries", "raise", &.{"limit"});

    for ([_][]const u8{ "{\"language\":\"java\"}", "{\"path_prefix\":\"missing\"}" }) |arguments| {
        const empty = try Entries.of(&h, arena, arguments);
        try testing.expectEqual(@as(i64, 0), empty.get("entries_total").?.integer);
        try testing.expectEqual(@as(i64, 0), empty.get("totals").?.object.get("units").?.integer);
        try testing.expect(!empty.get("truncated").?.bool);
    }
}

test "the response budget appends whole items, keeps valid JSON, and reports what it omitted" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "const std = @import(\"std\");\n\npub fn shout() void {\n    std.debug.print(\"x\", .{});\n    loud();\n}\n\nfn loud() void {}\n");
    defer h.deinit();

    const Budgeted = struct {
        /// Checks the text block is the structured result and returns it.
        fn call(harness: *Harness, a: Allocator, tool: []const u8, arguments: []const u8) !std.json.ObjectMap {
            const result = try harness.callTool(a, tool, arguments);
            try testing.expect(!result.object.get("isError").?.bool);
            const text = result.object.get("content").?.array.items[0].object.get("text").?.string;
            const reparsed = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
            try testing.expect(reparsed == .object);
            return result.object.get("structuredContent").?.object;
        }
        fn exhausted(structured: std.json.ObjectMap, list: []const u8, expected_omitted: i64) !void {
            try testing.expect(structured.get("budget_exhausted").?.bool);
            try testing.expectEqual(expected_omitted, structured.get("omitted_by_budget").?.object.get(list).?.integer);
            try testing.expectEqual(@as(i64, 1), structured.get("budget").?.object.get("max_response_bytes").?.integer);
            try expectHint(structured, "response", "raise", &.{"max_response_bytes"});
        }
    };

    // Defaults fit: the budget is reported and nothing is omitted.
    for ([_][2][]const u8{
        .{ "semidx_outline", "{}" },
        .{ "semidx_repo_map", "{}" },
        .{ "semidx_find_definitions", "{}" },
        .{ "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\"}" },
        .{ "semidx_context", "{\"name\":\"shout\"}" },
    }) |call| {
        const fits = try Budgeted.call(&h, arena, call[0], call[1]);
        try testing.expect(!fits.get("budget_exhausted").?.bool);
        try testing.expect(fits.get("omitted_by_budget") == null);
        try testing.expectEqual(@as(i64, 32_000), fits.get("budget").?.object.get("max_response_bytes").?.integer);
    }

    // A budget smaller than any item still returns the first one, and every
    // list that lost items says so.
    const outline = try Budgeted.call(&h, arena, "semidx_outline", "{\"max_response_bytes\":1}");
    try testing.expectEqual(@as(usize, 1), outline.get("entries").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), outline.get("entries_total").?.integer);
    try testing.expect(outline.get("truncated").?.bool);
    try Budgeted.exhausted(outline, "entries", 1);

    const map = try Budgeted.call(&h, arena, "semidx_repo_map", "{\"max_response_bytes\":1}");
    try testing.expectEqual(@as(usize, 1), map.get("files").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), map.get("files_total").?.integer);
    try testing.expect(map.get("truncated").?.bool);
    try Budgeted.exhausted(map, "files", 1);
    try expectHint(map, "response", "narrow", &.{ "path_prefix", "language" });

    const definitions = try Budgeted.call(&h, arena, "semidx_find_definitions", "{\"max_response_bytes\":1}");
    try testing.expectEqual(@as(usize, 1), definitions.get("definitions").?.array.items.len);
    try testing.expectEqual(@as(i64, 4), definitions.get("total").?.integer);
    try testing.expect(definitions.get("truncated").?.bool);
    try Budgeted.exhausted(definitions, "definitions", 3);

    const refs = try Budgeted.call(&h, arena, "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\",\"max_response_bytes\":1}");
    try testing.expectEqual(@as(usize, 1), refs.get("targets").?.array.items.len);
    try testing.expect(!refs.get("targets_truncated").?.bool);
    try testing.expectEqual(@as(i64, 2), refs.get("relationships_total").?.integer);
    try testing.expect(refs.get("truncated").?.bool);
    // The first relationship is always returned; targets do not spend it.
    try testing.expectEqual(@as(usize, 1), refs.get("relationships").?.array.items.len);
    try Budgeted.exhausted(refs, "relationships", 1);

    const context = try Budgeted.call(&h, arena, "semidx_context", "{\"name\":\"shout\",\"max_response_bytes\":1}");
    const focus = context.get("focus").?.array.items[0].object;
    try testing.expectEqual(@as(usize, 0), focus.get("outgoing").?.array.items.len);
    try testing.expectEqual(@as(i64, 2), focus.get("outgoing_total").?.integer);
    try testing.expect(focus.get("outgoing_truncated").?.bool);
    try testing.expect(focus.get("incoming_truncated").?.bool);
    try testing.expect(!context.get("focus_truncated").?.bool);
    try Budgeted.exhausted(context, "relationships", 3);
    try expectHint(context, "response", "lower", &.{ "relationship_limit", "diagnostic_limit" });
}

/// The text of a tool execution error.
fn toolError(result: std.json.Value) ![]const u8 {
    try testing.expect(result.object.get("isError").?.bool);
    return result.object.get("content").?.array.items[0].object.get("text").?.string;
}

test "cursors walk a result in pages over one snapshot and fail clearly across refresh, tools, and arguments" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "const std = @import(\"std\");\n\npub fn shout() void {\n    std.debug.print(\"x\", .{});\n    loud();\n}\n\nfn loud() void {}\n");
    defer h.deinit();

    const Walk = struct {
        /// Walks every page of `tool` with `arguments` (an object body without
        /// braces) and returns the key of every item, in order.
        fn keys(harness: *Harness, a: Allocator, tool: []const u8, arguments: []const u8, list: []const u8, key: []const u8, total_field: []const u8) ![]const []const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            var cursor: ?[]const u8 = null;
            var total: ?i64 = null;
            var pages: usize = 0;
            while (true) : (pages += 1) {
                try testing.expect(pages < 64);
                const body = if (cursor) |c| try std.fmt.allocPrint(a, "{{{s},\"cursor\":\"{s}\"}}", .{ arguments, c }) else try std.fmt.allocPrint(a, "{{{s}}}", .{arguments});
                const result = try harness.callTool(a, tool, body);
                try testing.expect(!result.object.get("isError").?.bool);
                const page = result.object.get("structuredContent").?.object;
                try testing.expectEqual(@as(i64, @intCast(out.items.len)), page.get("offset").?.integer);
                // Every page keeps the whole call's total.
                const page_total = page.get(total_field).?.integer;
                if (total) |t| try testing.expectEqual(t, page_total) else total = page_total;
                const items = page.get(list).?.array.items;
                try testing.expect(items.len > 0);
                for (items) |item| {
                    const value = item.object.get(key).?;
                    try out.append(a, switch (value) {
                        .string => |text| text,
                        .object => |object| object.get("path").?.string,
                        else => try std.fmt.allocPrint(a, "{d}", .{value.integer}),
                    });
                }
                const next = page.get("next_cursor") orelse {
                    try testing.expect(hintArguments(page, list, "continue") == null and hintArguments(page, "response", "continue") == null);
                    break;
                };
                try testing.expect(page.get("truncated").?.bool);
                cursor = next.string;
            }
            try testing.expectEqual(total.?, @as(i64, @intCast(out.items.len)));
            return out.items;
        }

        fn expectSame(expected: []const []const u8, actual: []const []const u8) !void {
            try testing.expectEqual(expected.len, actual.len);
            for (expected, actual) |e, x| try testing.expectEqualStrings(e, x);
        }
    };

    // One page per item, by limit and by budget, equals one unbounded call.
    const cases = [_]struct { tool: []const u8, base: []const u8, list: []const u8, key: []const u8, total: []const u8 }{
        .{ .tool = "semidx_outline", .base = "", .list = "entries", .key = "path", .total = "entries_total" },
        .{ .tool = "semidx_repo_map", .base = "", .list = "files", .key = "unit", .total = "files_total" },
        .{ .tool = "semidx_find_definitions", .base = "", .list = "definitions", .key = "id", .total = "total" },
        .{ .tool = "semidx_references", .base = "\"name\":\"shout\",\"direction\":\"both\"", .list = "relationships", .key = "assertion_id", .total = "relationships_total" },
    };
    for (cases) |case| {
        const sep = if (case.base.len == 0) "" else ",";
        const whole = try Walk.keys(&h, arena, case.tool, try std.fmt.allocPrint(arena, "{s}{s}\"max_response_bytes\":2000000", .{ case.base, sep }), case.list, case.key, case.total);
        try testing.expect(whole.len >= 2);
        try Walk.expectSame(whole, try Walk.keys(&h, arena, case.tool, try std.fmt.allocPrint(arena, "{s}{s}\"limit\":1", .{ case.base, sep }), case.list, case.key, case.total));
        try Walk.expectSame(whole, try Walk.keys(&h, arena, case.tool, try std.fmt.allocPrint(arena, "{s}{s}\"max_response_bytes\":1", .{ case.base, sep }), case.list, case.key, case.total));
    }

    // A page names what continues it; limit may change between pages.
    const first = (try h.callTool(arena, "semidx_find_definitions", "{\"limit\":1}")).object.get("structuredContent").?.object;
    try expectHint(first, "definitions", "continue", &.{"cursor"});
    const cursor = first.get("next_cursor").?.string;
    const rest_body = try std.fmt.allocPrint(arena, "{{\"limit\":50,\"cursor\":\"{s}\"}}", .{cursor});
    const rest = (try h.callTool(arena, "semidx_find_definitions", rest_body)).object.get("structuredContent").?.object;
    try testing.expectEqual(@as(usize, 3), rest.get("definitions").?.array.items.len);
    try testing.expect(rest.get("next_cursor") == null);

    // Another tool, other arguments, and an invented cursor are refused.
    const other_tool = try std.fmt.allocPrint(arena, "{{\"cursor\":\"{s}\"}}", .{cursor});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_repo_map", other_tool)), "issued by semidx_find_definitions") != null);
    const other_arguments = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"language\":\"zig\",\"cursor\":\"{s}\"}}", .{cursor});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", other_arguments)), "different arguments") != null);
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", "{\"cursor\":\"sdx2.bm9wZQ\"}")), "not one this server process issued") != null);
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", "{\"cursor\":\"abc\"}")), "not one this server process issued") != null);

    // A cursor changed after it was issued is refused, not honored as a
    // continuation of a page the server never issued.
    const Forge = struct {
        /// The cursor body `tools.zig` writes: tool, revision, position,
        /// arguments length, arguments; then the tag.
        const prefix = "sdx2.";
        const position_offset = 1 + 8;

        /// Re-encodes `text` with `value` as its position, keeping the tag it
        /// was issued with.
        fn position(a: Allocator, text: []const u8, value: u64) ![]const u8 {
            const base64 = std.base64.url_safe_no_pad;
            const encoded = text[prefix.len..];
            const signed = try a.alloc(u8, try base64.Decoder.calcSizeForSlice(encoded));
            try base64.Decoder.decode(signed, encoded);
            std.mem.writeInt(u64, signed[position_offset..][0..8], value, .little);
            const out = try a.alloc(u8, prefix.len + base64.Encoder.calcSize(signed.len));
            @memcpy(out[0..prefix.len], prefix);
            _ = base64.Encoder.encode(out[prefix.len..], signed);
            return out;
        }
    };
    const forged = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"cursor\":\"{s}\"}}", .{try Forge.position(arena, cursor, 3)});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", forged)), "changed after it was issued") != null);
    // The same position, in a cursor the server issued, is honored.
    const issued = (try h.callTool(arena, "semidx_find_definitions", "{\"limit\":3}")).object.get("structuredContent").?.object;
    const third = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"cursor\":\"{s}\"}}", .{issued.get("next_cursor").?.string});
    const third_page = (try h.callTool(arena, "semidx_find_definitions", third)).object.get("structuredContent").?.object;
    try testing.expectEqual(@as(i64, 3), third_page.get("offset").?.integer);

    // Arguments travel in the cursor and are compared byte for byte, so a
    // genuine cursor is refused for any other argument set. An absent argument
    // and an empty one are not the same set.
    const empty_name = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"name\":\"\",\"cursor\":\"{s}\"}}", .{cursor});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", empty_name)), "different arguments") != null);
    const empty_path = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"path\":\"\",\"cursor\":\"{s}\"}}", .{cursor});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", empty_path)), "different arguments") != null);
    // Two sets whose values concatenate to the same text ("function" as one
    // `role`, or as `name` "funct" plus `role` "ion") stay distinct.
    const whole = (try h.callTool(arena, "semidx_find_definitions", "{\"limit\":1,\"role\":\"function\",\"freshness\":\"any\"}")).object.get("structuredContent").?.object;
    try testing.expect(whole.get("total").?.integer > 1);
    const split_across = try std.fmt.allocPrint(arena, "{{\"limit\":1,\"name\":\"funct\",\"role\":\"ion\",\"freshness\":\"any\",\"cursor\":\"{s}\"}}", .{whole.get("next_cursor").?.string});
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", split_across)), "different arguments") != null);

    // A cursor from another server process does not verify either.
    const key = h.server.cursor_key;
    h.server.cursor_key[0] +%= 1;
    try testing.expect(std.mem.indexOf(u8, try toolError(try h.callTool(arena, "semidx_find_definitions", rest_body)), "not one this server process issued") != null);
    h.server.cursor_key = key;

    // After a refresh publishes a new revision, the old cursor fails.
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "added.zig", .data = "pub fn added() void {}\n" });
    try testing.expect(!(try h.callTool(arena, "semidx_refresh", "{}")).object.get("isError").?.bool);
    const stale = try toolError(try h.callTool(arena, "semidx_find_definitions", rest_body));
    try testing.expect(std.mem.indexOf(u8, stale, "snapshot revision") != null);
    try testing.expect(std.mem.indexOf(u8, stale, "without cursor") != null);
}

test "context traversal is explicit, bounded, renders each entity once, and keeps every edge's resolution" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // `a` calls `b` and `c`; `b` calls `c` and back to `a`; `c` calls `b` and
    // an unresolved designator: a cycle and a repeated neighbor.
    try h.init(false, "const std = @import(\"std\");\n\n" ++
        "pub fn a() void {\n    b();\n    c();\n}\n\n" ++
        "fn b() void {\n    c();\n    a();\n}\n\n" ++
        "fn c() void {\n    b();\n    std.debug.print(\"x\", .{});\n}\n");
    defer h.deinit();

    const Shape = struct {
        /// How many times each entity id is rendered with a name, anywhere.
        fn renderings(value: std.json.Value, counts: *std.AutoHashMapUnmanaged(i64, usize), a: Allocator) !void {
            switch (value) {
                .object => |object| {
                    if (object.get("id")) |id| {
                        if (object.get("name") != null) (try counts.getOrPutValue(a, id.integer, 0)).value_ptr.* += 1;
                    }
                    var fields = object.iterator();
                    while (fields.next()) |field| try renderings(field.value_ptr.*, counts, a);
                },
                .array => |array| for (array.items) |item| try renderings(item, counts, a),
                else => {},
            }
        }
    };

    // Depth 1 with the defaults spelled out renders exactly the default call.
    _ = try h.callTool(arena, "semidx_context", "{\"name\":\"a\"}");
    const default_text = try arena.dupe(u8, h.out.written());
    _ = try h.callTool(arena, "semidx_context", "{\"name\":\"a\",\"depth\":1,\"direction\":\"both\"}");
    try testing.expectEqualStrings(default_text, h.out.written());
    try testing.expect(std.mem.indexOf(u8, default_text, "\"traversal\"") == null);

    // A direction omits the other list rather than reporting it empty.
    const outgoing_only = (try h.callTool(arena, "semidx_context", "{\"name\":\"a\",\"direction\":\"outgoing\"}")).object.get("structuredContent").?.object;
    const outgoing_focus = outgoing_only.get("focus").?.array.items[0].object;
    try testing.expect(outgoing_focus.get("incoming") == null and outgoing_focus.get("incoming_total") == null);
    try testing.expectEqual(@as(i64, 2), outgoing_focus.get("outgoing_total").?.integer);

    for ([_][]const u8{ "{\"name\":\"a\",\"direction\":\"outgoing\",\"depth\":2}", "{\"name\":\"a\",\"direction\":\"outgoing\",\"depth\":3}" }) |arguments| {
        const result = try h.callTool(arena, "semidx_context", arguments);
        const structured = result.object.get("structuredContent").?.object;
        const a_id = structured.get("focus").?.array.items[0].object.get("entity").?.object.get("id").?.integer;
        const traversal = structured.get("traversal").?.object;
        try testing.expectEqualStrings("outgoing", traversal.get("direction").?.string);
        // From `b`: b->c and b->a; from `c`: c->b and c->print. Nothing new is
        // reached, so depth 3 lists the same edges and ends.
        const edges = traversal.get("edges").?.array.items;
        try testing.expectEqual(@as(usize, 4), edges.len);
        try testing.expectEqual(@as(i64, 4), traversal.get("edges_total").?.integer);
        try testing.expect(!traversal.get("edges_truncated").?.bool);
        try testing.expectEqual(@as(i64, 2), traversal.get("reached_total").?.integer);
        var unresolved = false;
        for (edges) |item| {
            const edge = item.object;
            try testing.expectEqual(@as(i64, 2), edge.get("distance").?.integer);
            try testing.expect(edge.get("from").?.integer != a_id);
            try testing.expectEqualStrings("outgoing", edge.get("direction").?.string);
            try testing.expectEqualStrings("frontend.zig", edge.get("producer").?.object.get("name").?.string);
            try testing.expectEqualStrings("current", edge.get("freshness").?.string);
            // Every end was rendered earlier, so it is named by id alone.
            try testing.expectEqual(@as(usize, 1), edge.get("source").?.object.count());
            const target = edge.get("target").?.object;
            if (std.mem.eql(u8, "unresolved", edge.get("resolution").?.object.get("category").?.string)) {
                const designator = target.get("designator").?.object;
                try testing.expectEqualStrings("print", designator.get("name").?.string);
                try testing.expectEqualStrings("std.debug", designator.get("qualifier").?.string);
                try testing.expect(target.get("entity") == null);
                try testing.expect(edge.get("resolution").?.object.get("missing") != null);
                unresolved = true;
            } else {
                try testing.expectEqualStrings("fact", edge.get("resolution").?.object.get("category").?.string);
                try testing.expectEqual(@as(usize, 1), target.get("entity").?.object.count());
            }
        }
        try testing.expect(unresolved);
        // Each entity is rendered with its fields once in the whole response.
        var counts: std.AutoHashMapUnmanaged(i64, usize) = .empty;
        try Shape.renderings(result.object.get("structuredContent").?, &counts, arena);
        try testing.expectEqual(@as(usize, 3), counts.count());
        var ids = counts.iterator();
        while (ids.next()) |entry| try testing.expectEqual(@as(usize, 1), entry.value_ptr.*);
        try testing.expect(!structured.get("budget_exhausted").?.bool);
        try testing.expectEqual(traversal.get("depth").?.integer, structured.get("budget").?.object.get("depth").?.integer);
    }

    // Both directions reach the defining file and the repository, and each
    // relationship is listed once however many ends reach it.
    const both = (try h.callTool(arena, "semidx_context", "{\"name\":\"a\",\"depth\":3}")).object.get("structuredContent").?.object;
    var assertion_ids: std.AutoHashMapUnmanaged(i64, void) = .empty;
    const both_focus = both.get("focus").?.array.items[0].object;
    for ([_][]const u8{ "incoming", "outgoing" }) |list| {
        for (both_focus.get(list).?.array.items) |item| try testing.expect(!(try assertion_ids.getOrPut(arena, item.object.get("assertion_id").?.integer)).found_existing);
    }
    var max_distance: i64 = 0;
    for (both.get("traversal").?.object.get("edges").?.array.items) |item| {
        try testing.expect(!(try assertion_ids.getOrPut(arena, item.object.get("assertion_id").?.integer)).found_existing);
        max_distance = @max(max_distance, item.object.get("distance").?.integer);
    }
    try testing.expectEqual(@as(i64, 3), max_distance);

    // The per-entity limit cuts traversal edges and says so.
    const cut = (try h.callTool(arena, "semidx_context", "{\"name\":\"a\",\"direction\":\"outgoing\",\"depth\":2,\"relationship_limit\":1}")).object.get("structuredContent").?.object;
    const cut_traversal = cut.get("traversal").?.object;
    try testing.expect(cut_traversal.get("edges_truncated").?.bool);
    try expectHint(cut, "edges", "lower", &.{"depth"});
    try expectHint(cut, "edges", "raise", &.{"relationship_limit"});

    // A budget refusal leaves no entity named by an id it never rendered.
    const tight = try h.callTool(arena, "semidx_context", "{\"name\":\"a\",\"depth\":3,\"max_response_bytes\":1200}");
    const tight_structured = tight.object.get("structuredContent").?.object;
    try testing.expect(tight_structured.get("budget_exhausted").?.bool);
    var tight_counts: std.AutoHashMapUnmanaged(i64, usize) = .empty;
    try Shape.renderings(tight.object.get("structuredContent").?, &tight_counts, arena);
    const Ids = struct {
        fn check(value: std.json.Value, rendered: *std.AutoHashMapUnmanaged(i64, usize)) !void {
            switch (value) {
                .object => |object| {
                    if (object.count() == 1) {
                        if (object.get("id")) |id| try testing.expect(rendered.contains(id.integer));
                    }
                    var fields = object.iterator();
                    while (fields.next()) |field| try check(field.value_ptr.*, rendered);
                },
                .array => |array| for (array.items) |item| try check(item, rendered),
                else => {},
            }
        }
    };
    try Ids.check(tight.object.get("structuredContent").?, &tight_counts);
}

test "an indexed hot path renders exactly what the full-scan path rendered" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    // The same cycle-with-a-repeated-neighbour shape the traversal test uses.
    // A reordering that only appears when an entity is reached from two ends
    // would have nowhere to hide here.
    try h.init(false, "const std = @import(\"std\");\n\n" ++
        "pub fn a() void {\n    b();\n    c();\n}\n\n" ++
        "fn b() void {\n    c();\n    a();\n}\n\n" ++
        "fn c() void {\n    b();\n    std.debug.print(\"x\", .{});\n}\n");
    defer h.deinit();

    const graph = semidx.core.graph;
    const calls = [_][2][]const u8{
        .{ "semidx_context", "{\"name\":\"a\",\"depth\":2,\"direction\":\"both\"}" },
        .{ "semidx_context", "{\"name\":\"a\",\"depth\":3,\"direction\":\"outgoing\"}" },
        .{ "semidx_references", "{\"name\":\"a\",\"direction\":\"both\"}" },
    };

    for (calls) |call| {
        graph.work.reset();
        _ = try h.callTool(arena, call[0], call[1]);
        const indexed = try arena.dupe(u8, h.out.written());
        const indexed_candidates = graph.work.candidates;

        graph.bypass_relationship_index = true;
        defer graph.bypass_relationship_index = false;
        graph.work.reset();
        _ = try h.callTool(arena, call[0], call[1]);
        const scanned_candidates = graph.work.candidates;

        // Byte for byte, so this covers more than relationship ids and their
        // order: the same fields, the same de-duplication, the same traversal
        // rendering, the same budget outcome, the same hints.
        try testing.expectEqualStrings(h.out.written(), indexed);
        // And the two runs really did take different paths, so the comparison
        // above is not one implementation agreeing with itself.
        try testing.expect(indexed_candidates < scanned_candidates);
    }
}

test "a worst-case multi-focus context cannot exceed the default response budget silently" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    // Twelve units each define `same` with sixty unresolved calls: ten focus
    // entities at fifty relationships each render far more than the default.
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(arena, "pub fn same() void {\n");
    for (0..60) |i| try body.print(arena, "    value.call{d}();\n", .{i});
    try body.appendSlice(arena, "}\n");
    for (0..12) |i| {
        const path = try std.fmt.allocPrint(arena, "same{d:0>2}.zig", .{i});
        try h.tmp.dir.writeFile(test_io, .{ .sub_path = path, .data = body.items });
    }
    try testing.expect(!(try h.callTool(arena, "semidx_refresh", "{}")).object.get("isError").?.bool);

    const result = try h.callTool(arena, "semidx_context", "{\"name\":\"same\"}");
    const text = result.object.get("content").?.array.items[0].object.get("text").?.string;
    const structured = result.object.get("structuredContent").?.object;
    // The fixed closing fields follow the last item, within a small margin.
    try testing.expect(text.len <= 32_000 + 2_000);
    try testing.expect(structured.get("budget_exhausted").?.bool);
    try testing.expectEqual(@as(i64, 12), structured.get("focus_total").?.integer);
    try testing.expect(structured.get("focus_truncated").?.bool);
    const omitted = structured.get("omitted_by_budget").?.object;
    try testing.expect(omitted.get("focus").?.integer + omitted.get("relationships").?.integer > 0);
    // No list looks complete while items remain.
    for (structured.get("focus").?.array.items) |item| {
        const focus = item.object;
        for ([_][3][]const u8{ .{ "incoming", "incoming_total", "incoming_truncated" }, .{ "outgoing", "outgoing_total", "outgoing_truncated" }, .{ "diagnostics", "diagnostics_total", "diagnostics_truncated" } }) |list| {
            const returned: i64 = @intCast(focus.get(list[0]).?.array.items.len);
            try testing.expectEqual(returned < focus.get(list[1]).?.integer, focus.get(list[2]).?.bool);
        }
    }

    const unbounded = (try h.callTool(arena, "semidx_context", "{\"name\":\"same\",\"max_response_bytes\":2000000}")).object.get("structuredContent").?.object;
    try testing.expect(!unbounded.get("budget_exhausted").?.bool);
    try testing.expectEqual(@as(usize, 10), unbounded.get("focus").?.array.items.len);
}

/// The `arguments` of the hint for `list` and `action`, or null for none.
fn hintArguments(structured: std.json.ObjectMap, list: []const u8, action: []const u8) ?[]const std.json.Value {
    const hints = structured.get("narrowing_hints") orelse return null;
    for (hints.array.items) |hint| {
        if (std.mem.eql(u8, list, hint.object.get("list").?.string) and std.mem.eql(u8, action, hint.object.get("action").?.string)) {
            return hint.object.get("arguments").?.array.items;
        }
    }
    return null;
}

fn expectHint(structured: std.json.ObjectMap, list: []const u8, action: []const u8, expected: []const []const u8) !void {
    const arguments = hintArguments(structured, list, action) orelse return error.TestExpectedHint;
    try testing.expectEqual(expected.len, arguments.len);
    for (expected, arguments) |name, argument| try testing.expectEqualStrings(name, argument.string);
}

test "narrowing hints name declared arguments of a cut list and are absent from complete results" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "const std = @import(\"std\");\n\npub fn shout() void {\n    std.debug.print(\"x\", .{});\n    loud();\n}\n\nfn loud() void {}\n");
    defer h.deinit();

    const Call = struct {
        fn structured(harness: *Harness, a: Allocator, tool: []const u8, arguments: []const u8) !std.json.ObjectMap {
            const result = try harness.callTool(a, tool, arguments);
            try testing.expect(!result.object.get("isError").?.bool);
            const object = result.object.get("structuredContent").?.object;
            // Every argument a hint names is one the tool declares.
            const definition = tools.definitions[@backingInt(tools.byName(tool, .{ .jev_ranking = true, .call_path = true }).?)];
            if (object.get("narrowing_hints")) |hints| {
                try testing.expect(hints.array.items.len > 0);
                for (hints.array.items) |hint| {
                    for (hint.object.get("arguments").?.array.items) |argument| {
                        for (definition.params) |param| {
                            if (std.mem.eql(u8, param.name, argument.string)) break;
                        } else return error.TestHintNamesUndeclaredArgument;
                    }
                }
            }
            return object;
        }
    };

    // Complete results carry no hint.
    for ([_][2][]const u8{
        .{ "semidx_repo_map", "{}" },
        .{ "semidx_find_definitions", "{}" },
        .{ "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\"}" },
        .{ "semidx_context", "{\"name\":\"shout\"}" },
    }) |call| {
        const complete = try Call.structured(&h, arena, call[0], call[1]);
        try testing.expect(complete.get("narrowing_hints") == null);
    }

    const files = try Call.structured(&h, arena, "semidx_repo_map", "{\"limit\":1}");
    try testing.expect(files.get("truncated").?.bool);
    try expectHint(files, "files", "narrow", &.{ "path_prefix", "language" });
    try expectHint(files, "files", "raise", &.{"limit"});
    // An argument the call already gave is not suggested again.
    const zig_files = try Call.structured(&h, arena, "semidx_repo_map", "{\"limit\":1,\"language\":\"zig\"}");
    try expectHint(zig_files, "files", "narrow", &.{"path_prefix"});
    // A limit already at its maximum is not suggested for raising.
    const per_file = try Call.structured(&h, arena, "semidx_repo_map", "{\"definitions_per_file\":1}");
    try expectHint(per_file, "definitions", "raise", &.{"definitions_per_file"});
    try testing.expect(hintArguments(per_file, "files", "narrow") == null);

    const definitions = try Call.structured(&h, arena, "semidx_find_definitions", "{\"limit\":1}");
    try expectHint(definitions, "definitions", "narrow", &.{ "name", "path", "language", "role", "resolution" });
    try expectHint(definitions, "definitions", "raise", &.{"limit"});

    const by_name = try Call.structured(&h, arena, "semidx_references", "{\"name\":\"shout\",\"direction\":\"both\",\"limit\":1}");
    try expectHint(by_name, "relationships", "narrow", &.{ "path", "language", "direction", "resolution" });
    try expectHint(by_name, "relationships", "raise", &.{"limit"});
    const shout_id = by_name.get("targets").?.array.items[0].object.get("id").?.integer;
    const by_id = try Call.structured(&h, arena, "semidx_references", try std.fmt.allocPrint(arena, "{{\"entity_id\":{d},\"direction\":\"outgoing\",\"resolution\":\"any\",\"limit\":1}}", .{shout_id}));
    try expectHint(by_id, "relationships", "narrow", &.{"resolution"});
    const at_maximum = try Call.structured(&h, arena, "semidx_references", "{\"name\":\"shout\",\"direction\":\"outgoing\",\"resolution\":\"fact\",\"path\":\"extra.zig\",\"language\":\"zig\",\"limit\":1000}");
    try testing.expect(at_maximum.get("narrowing_hints") == null);

    const context = try Call.structured(&h, arena, "semidx_context", "{\"name\":\"shout\",\"relationship_limit\":1}");
    try expectHint(context, "outgoing", "raise", &.{"relationship_limit"});
    try testing.expect(hintArguments(context, "incoming", "raise") == null);
}

test "no tool result carries source text unless evidence text was opted into, and then bounded" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const body = "a greeting body that must not leak";
    // Evidence text longer than the bound: the frontend records a
    // definition's name as its evidence.
    const long_name: [600]u8 = @splat('n');
    const extra = "pub fn " ++ long_name ++ "() void {}\n";
    const calls = [_][2][]const u8{
        .{ "semidx_health", "{}" },
        .{ "semidx_outline", "{}" },
        .{ "semidx_repo_map", "{}" },
        .{ "semidx_repo_map", "{\"detail\":\"full\"}" },
        .{ "semidx_find_definitions", "{}" },
        .{ "semidx_references", "{\"name\":\"greeting\",\"direction\":\"both\"}" },
        .{ "semidx_context", "{\"name\":\"greeting\"}" },
        .{ "semidx_context", "{\"path\":\"greeter.zig\"}" },
        .{ "semidx_context", "{\"name\":\"greeting\",\"detail\":\"full\"}" },
    };

    var off: Harness = undefined;
    try off.init(false, extra);
    defer off.deinit();
    for (calls) |call| {
        _ = try off.callTool(arena, call[0], call[1]);
        try testing.expect(std.mem.indexOf(u8, off.out.written(), body) == null);
        try testing.expect(std.mem.indexOf(u8, off.out.written(), "\"source_text\":{") == null);
    }

    var on: Harness = undefined;
    try on.init(true, extra);
    defer on.deinit();
    for (calls) |call| {
        _ = try on.callTool(arena, call[0], call[1]);
        // The opt-in covers recorded evidence text, never unit contents.
        try testing.expect(std.mem.indexOf(u8, on.out.written(), body) == null);
    }
    const greeting = try on.callTool(arena, "semidx_context", "{\"name\":\"greeting\"}");
    const greeting_text = greeting.object.get("structuredContent").?.object.get("focus").?.array.items[0].object
        .get("entity").?.object.get("evidence").?.object.get("source_text").?.object;
    try testing.expectEqualStrings("greeting", greeting_text.get("text").?.string);
    try testing.expect(!greeting_text.get("truncated").?.bool);

    const long = try on.callTool(arena, "semidx_find_definitions", "{\"path\":\"extra.zig\"}");
    const long_text = long.object.get("structuredContent").?.object.get("definitions").?.array.items[0].object
        .get("evidence").?.object.get("source_text").?.object;
    try testing.expectEqual(tools.max_evidence_text_bytes, long_text.get("text").?.string.len);
    try testing.expect(long_text.get("truncated").?.bool);

    // A compact repository map definition has no `evidence`; its bounded text
    // sits next to its `range`.
    const map = try on.callTool(arena, "semidx_repo_map", "{\"path_prefix\":\"extra.zig\"}");
    const listed = map.object.get("structuredContent").?.object.get("files").?.array.items[0].object
        .get("definitions").?.array.items[0].object;
    try testing.expect(listed.get("evidence") == null and listed.get("range") != null);
    const listed_text = listed.get("source_text").?.object;
    try testing.expectEqual(tools.max_evidence_text_bytes, listed_text.get("text").?.string.len);
    try testing.expect(listed_text.get("truncated").?.bool);
    const off_map = try off.callTool(arena, "semidx_repo_map", "{\"path_prefix\":\"extra.zig\"}");
    const off_listed = off_map.object.get("structuredContent").?.object.get("files").?.array.items[0].object
        .get("definitions").?.array.items[0].object;
    try testing.expect(off_listed.get("source_text") == null);
}

test "a designator renders as a name, and the expression around it only with the opt-in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A Java instance receiver: the frontend reads `config` as a value, so it
    // records no qualifier, and the text the source wrote around the name is
    // evidence rather than part of the claim's target.
    const java =
        \\package demo;
        \\
        \\class Caller {
        \\    Helper config;
        \\    void run() {
        \\        config.load(secret, 42);
        \\    }
        \\}
        \\
    ;
    const expression = "config.load(secret, 42)";

    var off: Harness = undefined;
    try off.initNamed(false, "Caller.java", java);
    defer off.deinit();
    const references = try off.callTool(arena, "semidx_references", "{\"name\":\"run\",\"direction\":\"outgoing\"}");
    const relationships = references.object.get("structuredContent").?.object.get("relationships").?.array;
    const designator = for (relationships.items) |item| {
        const target = item.object.get("target").?.object;
        if (target.get("designator")) |value| break value.object;
    } else return error.TestExpectedDesignator;
    try testing.expectEqualStrings("load", designator.get("name").?.string);
    try testing.expect(designator.get("qualifier") == null);
    // The receiver and the argument the source wrote are nowhere in the default
    // answer: not in the designator, and not as evidence text.
    try testing.expect(std.mem.indexOf(u8, off.out.written(), expression) == null);
    try testing.expect(std.mem.indexOf(u8, off.out.written(), "secret") == null);
    try testing.expect(std.mem.indexOf(u8, off.out.written(), "\"source_text\":{") == null);

    var on: Harness = undefined;
    try on.initNamed(true, "Caller.java", java);
    defer on.deinit();
    _ = try on.callTool(arena, "semidx_references", "{\"name\":\"run\",\"direction\":\"outgoing\"}");
    try testing.expect(std.mem.indexOf(u8, on.out.written(), expression) != null);
}

// -- Plan 013 Stage 3: unresolved mentions ----------------------------------

/// Two Java classes in one unit: `Util` declares the name twice so a
/// class-qualified call is established as a class and then declines on the
/// overload, and `Caller` calls the same name through a field, which is a value
/// and names no scope.
const mention_java =
    \\package demo;
    \\
    \\class Util {
    \\    static String greeting() { return "a"; }
    \\    static String greeting(String name) { return name; }
    \\}
    \\
    \\class Caller {
    \\    Util helper;
    \\    void run() {
    \\        helper.greeting(secret, 42);
    \\        Util.greeting();
    \\    }
    \\}
    \\
;

/// A Zig claim writing the same name, so the language scoping has something to
/// exclude.
const mention_zig =
    \\pub fn probe(self: *@This()) void {
    \\    self.greeting();
    \\}
    \\
;

const mention_units = [_]Harness.Unit{
    .{ .path = "Caller.java", .data = mention_java },
    .{ .path = "probe.zig", .data = mention_zig },
};

fn mentionsOf(structured: std.json.ObjectMap) []const std.json.Value {
    return structured.get("unresolved_mentions").?.array.items;
}

test "an unresolved mention is a recorded claim beside the anchor, never a relationship to it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.initUnits(false, &mention_units);
    defer h.deinit();

    const result = try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\",\"direction\":\"incoming\"}");
    const structured = result.object.get("structuredContent").?.object;

    // The anchor is two definitions of that name and nothing points at either.
    try testing.expectEqual(@as(i64, 2), structured.get("targets_total").?.integer);
    try testing.expectEqual(@as(i64, 0), structured.get("relationships_total").?.integer);
    try testing.expectEqual(@as(usize, 0), structured.get("relationships").?.array.items.len);

    // Two claims wrote that name, and both are here with their own reasons.
    try testing.expectEqual(@as(i64, 2), structured.get("unresolved_mentions_total").?.integer);
    try testing.expect(!structured.get("unresolved_mentions_truncated").?.bool);
    const mentions = mentionsOf(structured);
    try testing.expectEqual(@as(usize, 2), mentions.len);

    var qualified_seen = false;
    var bare_seen = false;
    for (mentions) |item| {
        const mention = item.object;
        // It names no target: a mention has none, and rendering one would be
        // the name match becoming a relationship.
        try testing.expect(mention.get("target") == null);
        try testing.expectEqualStrings("calls", mention.get("kind").?.string);
        const designator = mention.get("designator").?.object;
        try testing.expectEqualStrings("greeting", designator.get("name").?.string);
        // Its own category and reason, at compact detail, which is what keeps
        // it from reading as a call to the anchor.
        const resolution = mention.get("resolution").?.object;
        try testing.expectEqualStrings("unresolved", resolution.get("category").?.string);
        try testing.expectEqualStrings("target_entity", resolution.get("missing").?.string);
        try testing.expect(resolution.get("explanation").?.string.len != 0);
        try testing.expectEqualStrings("frontend.java", mention.get("producer").?.object.get("name").?.string);
        try testing.expectEqualStrings("current", mention.get("freshness").?.string);
        // The caller, by id, with where it is written.
        const source = mention.get("source").?.object;
        try testing.expectEqualStrings("run", source.get("name").?.string);
        try testing.expectEqualStrings("Caller.java", source.get("evidence").?.object.get("unit").?.object.get("path").?.string);
        if (designator.get("qualifier")) |qualifier| {
            try testing.expectEqualStrings("Util", qualifier.string);
            qualified_seen = true;
        } else bare_seen = true;
    }
    // The class-qualified call kept the class; the call through a field kept
    // nothing, because a field is a value.
    try testing.expect(qualified_seen and bare_seen);

    // Default output carries names and qualifiers, and no text the source
    // wrote around them.
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "helper.greeting") == null);
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "secret") == null);
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "\"source_text\":{") == null);
    // And the Zig claim of the same name is not in a Java answer.
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "probe.zig") == null);
}

test "a mention section is exact, language-scoped, and present when it is empty" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.initUnits(false, &mention_units);
    defer h.deinit();

    // Asking for facts asks for something a mention never is.
    const facts = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\",\"resolution\":\"fact\"}"))
        .object.get("structuredContent").?.object;
    try testing.expectEqual(@as(usize, 0), mentionsOf(facts).len);
    try testing.expectEqual(@as(i64, 0), facts.get("unresolved_mentions_total").?.integer);
    // Present and empty: an absent section would read as "not supported".
    try testing.expect(facts.get("unresolved_mentions") != null);

    // The same name in the other language answers with that language's claim
    // and no other.
    const zig = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"zig\"}"))
        .object.get("structuredContent").?.object;
    const mentions = mentionsOf(zig);
    try testing.expectEqual(@as(usize, 1), mentions.len);
    const source = mentions[0].object.get("source").?.object;
    try testing.expectEqualStrings("probe", source.get("name").?.string);
    try testing.expectEqualStrings("probe.zig", source.get("evidence").?.object.get("unit").?.object.get("path").?.string);
    try testing.expect(std.mem.indexOf(u8, h.out.written(), "Caller.java") == null);

    // A name nothing wrote is an empty section, not a missing one.
    const absent = (try h.callTool(arena, "semidx_references", "{\"name\":\"greet\",\"language\":\"zig\"}"))
        .object.get("structuredContent").?.object;
    try testing.expect(absent.get("unresolved_mentions") != null);
    try testing.expectEqual(@as(i64, 0), absent.get("unresolved_mentions_total").?.integer);
}

test "the mention section has its own limit, truncation, hint, and budget share" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.initUnits(false, &mention_units);
    defer h.deinit();

    const cut = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\",\"mention_limit\":1}"))
        .object.get("structuredContent").?.object;
    try testing.expectEqual(@as(usize, 1), mentionsOf(cut).len);
    try testing.expectEqual(@as(i64, 2), cut.get("unresolved_mentions_total").?.integer);
    try testing.expect(cut.get("unresolved_mentions_truncated").?.bool);
    // Its own list name in the hints, and the argument that raises it.
    try expectHint(cut, "unresolved_mentions", "raise", &.{"mention_limit"});
    // The relationships list is complete, so it is not hinted about.
    try testing.expect(hintArguments(cut, "relationships", "raise") == null);
    try testing.expect(!cut.get("budget_exhausted").?.bool);
    // The declared limit is part of what the answer says about itself.
    try testing.expectEqual(@as(i64, 1), cut.get("budget").?.object.get("mention_limit").?.integer);

    // Mentions are not merged into the relationships list and are not counted
    // in its total.
    try testing.expectEqual(@as(i64, 0), cut.get("relationships_total").?.integer);

    const whole = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\"}"))
        .object.get("structuredContent").?.object;
    try testing.expect(!whole.get("unresolved_mentions_truncated").?.bool);
    try testing.expect(hintArguments(whole, "unresolved_mentions", "raise") == null);

    // Under a byte budget the section is cut like every other list, says so,
    // and reports what it selected but did not return.
    const bounded = (try h.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\",\"max_response_bytes\":900}"))
        .object.get("structuredContent").?.object;
    try testing.expect(bounded.get("budget_exhausted").?.bool);
    try testing.expect(bounded.get("unresolved_mentions_truncated").?.bool);
    const omitted = bounded.get("omitted_by_budget").?.object;
    try testing.expect(omitted.get("unresolved_mentions").?.integer > 0);
    try testing.expect(omitted.get("relationships") != null);
    try expectHint(bounded, "response", "raise", &.{"max_response_bytes"});
}

test "a mention carries the text around the name only under the evidence opt-in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var on: Harness = undefined;
    try on.initUnits(true, &mention_units);
    defer on.deinit();

    _ = try on.callTool(arena, "semidx_references", "{\"name\":\"greeting\",\"language\":\"java\"}");
    // The same claim, with the opt-in, carries what the source wrote as
    // evidence text — and that is the only place it appears.
    try testing.expect(std.mem.indexOf(u8, on.out.written(), "helper.greeting(secret, 42)") != null);
    try testing.expect(std.mem.indexOf(u8, on.out.written(), "\"source_text\":{") != null);
}

test "refresh publishes a new snapshot that observes edited and added units" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const before = h.server.snapshot.revision;
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "greeter.zig", .data = greeter_source ++ "pub fn farewell() void {}\n" });
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "added.zig", .data = "pub fn added() void {}\n" });

    // Before the sync, the working copy differs from the published snapshot:
    // the read fails closed (ADR 014 D4) instead of answering from the old
    // snapshot's now-stale idea of what added.zig holds.
    const out_of_date = try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"added\"}");
    try testing.expect(out_of_date.object.get("isError").?.bool);
    try testing.expect(std.mem.startsWith(u8, out_of_date.object.get("content").?.array.items[0].object.get("text").?.string, "semidx_preflight_out_of_date:"));
    try testing.expect(out_of_date.object.get("structuredContent") == null);
    try testing.expectEqual(before, h.server.snapshot.revision);

    const refreshed = try h.callTool(arena, "semidx_refresh", "{}");
    const result = refreshed.object.get("structuredContent").?.object;
    const after = result.get("snapshot").?.object.get("revision").?.integer;
    try testing.expect(after > @as(i64, @intCast(before)));
    try testing.expectEqual(@as(i64, @intCast(before)), result.get("previous_revision").?.integer);
    try testing.expectEqual(@as(i64, 1), result.get("scan").?.object.get("added").?.integer);
    try testing.expectEqual(@as(i64, 1), result.get("scan").?.object.get("changed").?.integer);
    try testing.expectEqual(@as(i64, 2), result.get("units").?.object.get("total").?.integer);

    for ([_][]const u8{ "{\"name\":\"added\"}", "{\"name\":\"farewell\"}" }) |arguments| {
        const found = try h.callTool(arena, "semidx_find_definitions", arguments);
        const structured = found.object.get("structuredContent").?.object;
        try testing.expectEqual(after, structured.get("snapshot").?.object.get("revision").?.integer);
        try testing.expectEqual(@as(i64, 1), structured.get("total").?.integer);
    }

    // A refresh that cannot scan the root keeps the published snapshot, and a
    // later read fails closed on the scan failure rather than answering from
    // that retained snapshot (ADR 014 D4).
    try h.tmp.parent_dir.deleteTree(test_io, &h.tmp.sub_path);
    const failed = try h.callTool(arena, "semidx_refresh", "{}");
    try testing.expect(failed.object.get("isError").?.bool);
    try testing.expectEqual(@as(u64, @intCast(after)), h.server.snapshot.revision);
    const still = try h.callTool(arena, "semidx_find_definitions", "{\"name\":\"added\"}");
    try testing.expect(still.object.get("isError").?.bool);
    try testing.expect(std.mem.startsWith(u8, still.object.get("content").?.array.items[0].object.get("text").?.string, "semidx_preflight_scan_failed:"));
    try testing.expectEqual(@as(u64, @intCast(after)), h.server.snapshot.revision);
}

test "semidx_sync is idempotent on an unchanged working copy and semidx_refresh shares its result shape" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const before_revision = h.server.snapshot.revision;
    const before_id = h.server.source_state_id;
    const before_entity = h.server.snapshot.entities[0].id;

    // Nothing on disk changed: sync must not touch the published snapshot,
    // its revision, or entity ids (ADR 014 D3).
    const unchanged = (try h.callTool(arena, "semidx_sync", "{}")).object.get("structuredContent").?.object;
    try testing.expectEqual(false, unchanged.get("changed").?.bool);
    try testing.expectEqual(true, unchanged.get("entity_ids_preserved").?.bool);
    try testing.expectEqual(@as(i64, @intCast(before_revision)), unchanged.get("snapshot").?.object.get("revision").?.integer);
    try testing.expectEqual(@as(i64, @intCast(before_revision)), unchanged.get("previous_revision").?.integer);
    try testing.expectEqualStrings("in_sync", unchanged.get("working_copy").?.object.get("status").?.string);
    const rendered_before = semidx.source.identity.toHex(before_id);
    try testing.expectEqualStrings(&rendered_before, unchanged.get("snapshot").?.object.get("source_state_id").?.string);
    try testing.expectEqualStrings(&rendered_before, unchanged.get("working_copy").?.object.get("observed_source_state_id").?.string);
    try testing.expectEqual(before_revision, h.server.snapshot.revision);
    try testing.expectEqual(before_entity, h.server.snapshot.entities[0].id);

    // A real change: both sync and the identity must reflect it.
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "added.zig", .data = "pub fn added() void {}\n" });
    const changed = (try h.callTool(arena, "semidx_sync", "{}")).object.get("structuredContent").?.object;
    try testing.expectEqual(true, changed.get("changed").?.bool);
    try testing.expect(changed.get("snapshot").?.object.get("revision").?.integer > @as(i64, @intCast(before_revision)));
    try testing.expectEqualStrings("in_sync", changed.get("working_copy").?.object.get("status").?.string);
    try testing.expect(!std.mem.eql(u8, &rendered_before, changed.get("snapshot").?.object.get("source_state_id").?.string));
    const after_revision = h.server.snapshot.revision;

    // Nothing changed again: a second sync stays idempotent at the new state.
    const still_unchanged = (try h.callTool(arena, "semidx_sync", "{}")).object.get("structuredContent").?.object;
    try testing.expectEqual(false, still_unchanged.get("changed").?.bool);
    try testing.expectEqual(after_revision, h.server.snapshot.revision);

    // semidx_refresh shares the same coordinator and result shape.
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "added.zig", .data = "pub fn added() void {\n    return;\n}\n" });
    const via_refresh = (try h.callTool(arena, "semidx_refresh", "{}")).object.get("structuredContent").?.object;
    try testing.expectEqual(true, via_refresh.get("changed").?.bool);
    try testing.expect(via_refresh.get("snapshot").?.object.get("source_state_id") != null);
    try testing.expect(via_refresh.get("working_copy") != null);
    try testing.expectEqual(@as(i64, @intCast(after_revision)), via_refresh.get("previous_revision").?.integer);
}

test "a graph read fails closed on an external edit and returns corrected ranges only after sync" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();

    const before_revision = h.server.snapshot.revision;
    const before_graph = h.server.snapshot.entities.len;
    const original = try h.callTool(arena, "semidx_context", "{\"name\":\"greet\",\"path\":\"greeter.zig\"}");
    const original_focus = original.object.get("structuredContent").?.object.get("focus").?.array.items[0].object.get("entity").?.object;
    const original_start_line = original_focus.get("evidence").?.object.get("range").?.object.get("start_line").?.integer;

    // An edit from outside the server moves greet's range three lines down.
    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "greeter.zig", .data = "\n\n\n" ++ greeter_source });

    const blocked = try h.callTool(arena, "semidx_context", "{\"name\":\"greet\",\"path\":\"greeter.zig\"}");
    try testing.expect(blocked.object.get("isError").?.bool);
    try testing.expect(blocked.object.get("structuredContent") == null);
    const blocked_text = blocked.object.get("content").?.array.items[0].object.get("text").?.string;
    try testing.expect(std.mem.startsWith(u8, blocked_text, "semidx_preflight_out_of_date:"));
    try testing.expect(std.mem.indexOf(u8, blocked_text, "call semidx_sync and retry") != null);

    // The failed preflight touched nothing: same revision, same graph size,
    // and (structurally, since the tool body that would call it never ran)
    // no ranking provider call would follow either.
    try testing.expectEqual(before_revision, h.server.snapshot.revision);
    try testing.expectEqual(before_graph, h.server.snapshot.entities.len);

    _ = try h.callTool(arena, "semidx_sync", "{}");
    try testing.expect(h.server.snapshot.revision > before_revision);

    const after = try h.callTool(arena, "semidx_context", "{\"name\":\"greet\",\"path\":\"greeter.zig\"}");
    try testing.expect(!after.object.get("isError").?.bool);
    const structured = after.object.get("structuredContent").?.object;
    try testing.expectEqualStrings("in_sync", structured.get("working_copy").?.object.get("status").?.string);
    const focus = structured.get("focus").?.array.items[0].object.get("entity").?.object;
    try testing.expectEqual(original_start_line + 3, focus.get("evidence").?.object.get("range").?.object.get("start_line").?.integer);
}

test "semidx_rank_context calls no provider when the working copy is out of date or unscannable" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var h: Harness = undefined;
    try h.init(false, "");
    defer h.deinit();
    h.server.options.jev = .{
        .endpoint = "https://api.typesafe.ai/v1/systemone",
        .origin = "https://api.typesafe.ai",
        .model = "jev-1.13.0",
        .categories = .{ .query_text = true, .graph_metadata = true },
    };
    const CountingProvider = struct {
        calls: usize = 0,

        fn rankImpl(ptr: *anyopaque, _: Allocator, _: []const u8, _: []const tools.ranking.Card) anyerror!tools.ranking.RankOutcome {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.calls += 1;
            return .{ .unavailable = .{ .reason = "test provider should never be reached" } };
        }

        fn provider(self: *@This()) tools.ranking.Provider {
            return .{ .name = "counting", .requested_model = "counting-1.0.0", .ptr = self, .rankFn = rankImpl };
        }
    };
    var counting: CountingProvider = .{};
    h.server.rank_provider = counting.provider();

    try h.tmp.dir.writeFile(test_io, .{ .sub_path = "added.zig", .data = "pub fn added() void {}\n" });
    const blocked = try h.callTool(arena, "semidx_rank_context", "{\"query\":\"q\",\"name\":\"greet\"}");
    try testing.expect(blocked.object.get("isError").?.bool);
    try testing.expectEqual(@as(usize, 0), counting.calls);

    _ = try h.callTool(arena, "semidx_sync", "{}");
    const ranked = try h.callTool(arena, "semidx_rank_context", "{\"query\":\"q\",\"name\":\"greet\"}");
    try testing.expect(!ranked.object.get("isError").?.bool);
    try testing.expectEqual(@as(usize, 1), counting.calls);

    // scan_failed is the other non-in_sync preflight status (ADR 014 D4); it
    // must block the provider exactly like out_of_date does.
    try h.tmp.parent_dir.deleteTree(test_io, &h.tmp.sub_path);
    const scan_failed = try h.callTool(arena, "semidx_rank_context", "{\"query\":\"q\",\"name\":\"greet\"}");
    try testing.expect(scan_failed.object.get("isError").?.bool);
    const scan_failed_text = scan_failed.object.get("content").?.array.items[0].object.get("text").?.string;
    try testing.expect(std.mem.startsWith(u8, scan_failed_text, "semidx_preflight_scan_failed:"));
    try testing.expectEqual(@as(usize, 1), counting.calls);
}

/// Fails exactly one allocation, or every allocation from one onwards, so a
/// test can inject a failure at each point of an operation in turn.
const InjectedFailures = struct {
    child: Allocator,
    count: usize = 0,
    fail_at: usize = std.math.maxInt(usize),
    sticky: bool = false,
    fired: bool = false,

    fn allocator(self: *InjectedFailures) Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn arm(self: *InjectedFailures, offset: usize, sticky: bool) void {
        self.fail_at = self.count + offset;
        self.sticky = sticky;
        self.fired = false;
    }

    fn disarm(self: *InjectedFailures) void {
        self.fail_at = std.math.maxInt(usize);
        self.sticky = false;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *InjectedFailures = @ptrCast(@alignCast(ctx));
        const index = self.count;
        self.count += 1;
        if (index == self.fail_at or (self.sticky and index > self.fail_at)) {
            self.fired = true;
            return null;
        }
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *InjectedFailures = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *InjectedFailures = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *InjectedFailures = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ret_addr);
    }
};

/// Everything a snapshot says, by content rather than by id or revision, in a
/// stable order: two graphs of the same tree project identically.
fn projectSnapshot(gpa: Allocator, snapshot: *const semidx.Snapshot) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (snapshot.units) |view| {
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "unit {s} {s} {t}", .{ view.path, @tagName(view.language), view.analysis() }));
    }
    for (snapshot.entities) |entity| {
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "entity {t} {s} {s} {s} {t}", .{
            entity.kind,
            entityPath(snapshot, entity),
            entity.identity.role,
            entity.identity.name orelse "",
            snapshot.entityFreshness(entity),
        }));
    }
    for (snapshot.assertions) |assertion| {
        const relationship = assertion.relationship() orelse continue;
        const source = snapshot.entityById(relationship.source).?;
        const target = switch (relationship.target) {
            .entity => |id| if (snapshot.entityById(id)) |found| try std.fmt.allocPrint(gpa, "{s}:{s}", .{ entityPath(snapshot, found), found.identity.name orelse found.identity.role }) else "<withdrawn>",
            .designator => |designator| if (designator.qualifier) |qualifier|
                try std.fmt.allocPrint(gpa, "{s}/{s}", .{ qualifier, designator.name })
            else
                designator.name,
        };
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "relationship {t} {s}:{s} -> {s} {t} {t}", .{
            relationship.kind,
            entityPath(snapshot, source),
            source.identity.name orelse source.identity.role,
            target,
            assertion.resolution.category(),
            snapshot.assertionFreshness(assertion),
        }));
    }
    for (snapshot.diagnostics) |diagnostic| {
        const path = if (diagnostic.unit) |id| (if (snapshot.unit(id)) |view| view.path else "<unknown unit>") else "-";
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "diagnostic {t} {s} {s}", .{ diagnostic.kind, path, diagnostic.message }));
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return std.mem.join(gpa, "\n", lines.items);
}

fn entityPath(snapshot: *const semidx.Snapshot, entity: model.Entity) []const u8 {
    const evidence = entity.evidence orelse return "-";
    const view = snapshot.unit(evidence.unit) orelse return "<unknown unit>";
    return view.path;
}

const recovery_v1 = [_][2][]const u8{
    .{ "demo/Helper.java", "package demo;\nclass Helper {}\n" },
    .{ "demo/Greeter.java", "package demo;\nclass Greeter {\n    Helper helper;\n    void go() { go2(); }\n    void go2() {}\n}\n" },
    .{ "a.zig", "fn a() void { b(); }\nfn b() void {}\n" },
    .{ "gone.zig", "pub fn gone() void {}\n" },
};

/// A rescan that renames a class other units resolve against, edits a unit,
/// removes one, and adds one: every kind of mutation a refresh performs.
const recovery_v2 = [_][2][]const u8{
    .{ "demo/Helper.java", "package demo;\nclass Aide {}\n" },
    .{ "demo/Greeter.java", recovery_v1[1][1] },
    .{ "a.zig", "fn a() void { c(); }\nfn c() void {}\n" },
    .{ "new.zig", "pub fn fresh() void {}\n" },
};

const TreeVersion = enum { before, after };

/// The small tree above: every kind of mutation in a handful of units, so
/// every allocation of the refresh can be failed in turn.
const SmallTree = struct {
    fn write(_: SmallTree, dir: std.Io.Dir, version: TreeVersion) !void {
        for ([_][]const u8{ "demo/Helper.java", "demo/Greeter.java", "a.zig", "gone.zig", "new.zig" }) |path| {
            dir.deleteFile(test_io, path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
        try dir.createDirPath(test_io, "demo");
        const files: []const [2][]const u8 = switch (version) {
            .before => &recovery_v1,
            .after => &recovery_v2,
        };
        for (files) |file| try dir.writeFile(test_io, .{ .sub_path = file[0], .data = file[1] });
    }
};

/// Two disjoint Kotlin closed roots and units outside them, changed by every
/// kind of mutation a refresh performs inside the roots: a provider edit, a
/// reader moved to the other root, a removal, a broken addition, and a Java
/// input. Before the change, `Reader.kt` has a cross-file rule 1 type fact and
/// `Caller.kt` a cross-file rule 2 call fact on `work`; the change withdraws
/// both.
///
/// The Java package `demo` exists before the change, in `outside/`. A refresh
/// that introduces a new Java package crashes the rebuild after an allocation
/// failure with or without closed roots, which is a defect of its own and not
/// of this tree's subject (see the Plan 026 progress log).
const KotlinRootsTree = struct {
    // The generic recovery helpers discover these two declarations with @hasDecl.
    pub const kotlin_closed_roots: []const []const u8 = &.{ "comp_a/src", "comp_b/src" };
    /// Units the change moves, as `{ from, to }`: their entities keep their
    /// ids and change only their path.
    pub const moved = [_][2][]const u8{.{ "comp_a/src/Reader.kt", "comp_b/src/Reader.kt" }};

    const before = [_][2][]const u8{
        .{ "comp_a/src/Provider.kt", "package demo\nclass Token {\n    fun value(): String = \"a\"\n}\nfun work() {}\n" },
        .{ "comp_a/src/Reader.kt", "package demo\nfun read(t: Token): String = t.value()\n" },
        .{ "comp_a/src/Gone.kt", "package demo\nfun gone() {}\n" },
        .{ "comp_a/src/Caller.kt", "package demo\nfun call() = work()\n" },
        .{ "comp_b/src/Other.kt", "package demo\nclass Token\nfun work() {}\n" },
        .{ "outside/Plain.kt", "fun plain() {}\n" },
        .{ "outside/Legacy.java", "package demo;\nclass Legacy {}\n" },
    };
    const after = [_][2][]const u8{
        .{ "comp_a/src/Provider.kt", "package demo\nclass Token {\n    fun value(): String = \"a\"\n    fun extra() {}\n}\nfun work(x: Int) {}\n" },
        .{ "comp_b/src/Reader.kt", before[1][1] },
        .{ "comp_a/src/Caller.kt", before[3][1] },
        .{ "comp_b/src/Other.kt", before[4][1] },
        .{ "comp_b/src/Broken.kt", "package demo\nclass Broken {\n" },
        .{ "comp_a/src/Interop.java", "package demo;\nclass Interop {}\n" },
        .{ "outside/Plain.kt", before[5][1] },
        .{ "outside/Legacy.java", before[6][1] },
    };

    fn write(_: KotlinRootsTree, dir: std.Io.Dir, version: TreeVersion) !void {
        for ([_][]const [2][]const u8{ &before, &after }) |files| {
            for (files) |file| {
                dir.deleteFile(test_io, file[0]) catch |err| switch (err) {
                    error.FileNotFound => {},
                    else => return err,
                };
            }
        }
        // Configured roots must exist when a server starts.
        for (kotlin_closed_roots) |rel| try dir.createDirPath(test_io, rel);
        try dir.createDirPath(test_io, "outside");
        const files: []const [2][]const u8 = switch (version) {
            .before => &before,
            .after => &after,
        };
        for (files) |file| try dir.writeFile(test_io, .{ .sub_path = file[0], .data = file[1] });
    }
};

/// Where a unit at `path` before `tree` changes is afterwards.
fn pathAfter(tree: anytype, path: []const u8) []const u8 {
    const T = @TypeOf(tree);
    if (@hasDecl(T, "moved")) {
        for (T.moved) |move| {
            if (std.mem.eql(u8, move[0], path)) return move[1];
        }
    }
    return path;
}

/// The options a server indexes `tree` with: its root, and the Kotlin closed
/// roots the tree declares, if any.
fn treeOptions(tree: anytype, root: []const u8) Options {
    const T = @TypeOf(tree);
    return .{
        .root = root,
        .kotlin_closed_roots = if (@hasDecl(T, "kotlin_closed_roots")) T.kotlin_closed_roots else &.{},
    };
}

/// `projectSnapshot`, plus the Kotlin closed-root state of the index the
/// snapshot was published from: each root's closure verdict and the root each
/// tracked unit belongs to. Equal to `projectSnapshot` without closed roots.
fn projectServer(gpa: Allocator, server: *Server) ![]const u8 {
    const graph_part = try projectSnapshot(gpa, &server.snapshot);
    const roots = server.index.kotlinClosedRoots();
    if (roots.len == 0) return graph_part;
    var lines: std.ArrayList([]const u8) = .empty;
    for (roots, 0..) |rel, sid| {
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "kotlin_root {s} {t}", .{
            rel,
            server.index.kotlinClosureStatus(@intCast(sid)),
        }));
    }
    for (server.snapshot.units) |view| {
        const sid = server.index.analyzer.kotlin_scope.scopeOfUnit(view.id) orelse continue;
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "kotlin_member {s} {s}", .{ view.path, roots[sid] }));
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    try lines.insert(gpa, 0, graph_part);
    return std.mem.join(gpa, "\n", lines.items);
}

/// The projection of a server started fresh on `version` of `tree`.
fn oracleProjection(arena: Allocator, dir: std.Io.Dir, root: []const u8, tree: anytype, version: TreeVersion) ![]const u8 {
    try tree.write(dir, version);
    var log: Writer.Allocating = .init(arena);
    var server = try Server.init(std.heap.c_allocator, test_io, treeOptions(tree, root), &log.writer, null);
    defer server.deinit();
    return projectServer(arena, &server);
}

const refresh_line = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++
    ",\"name\":\"semidx_refresh\",\"arguments\":{}}}";

const RefreshReply = struct {
    completed: bool,
    /// Present when the refresh completed.
    ids_preserved: ?bool = null,
};

/// Sends a refresh and reports whether it completed without a tool error.
fn refreshOnce(server: *Server, arena: Allocator) !RefreshReply {
    var out: Writer.Allocating = .init(arena);
    server.handleLine(refresh_line, &out.writer) catch return .{ .completed = false };
    const written = out.written();
    if (written.len == 0) return .{ .completed = false };
    const response = try std.json.parseFromSliceLeaky(std.json.Value, arena, written, .{});
    const result = response.object.get("result") orelse return .{ .completed = false };
    if (result.object.get("isError").?.bool) return .{ .completed = false };
    const structured = result.object.get("structuredContent").?.object;
    return .{ .completed = true, .ids_preserved = structured.get("entity_ids_preserved").?.bool };
}

const FailurePoints = union(enum) {
    /// Fail every allocation of the refresh in turn.
    every,
    /// Fail this many allocations spread evenly over the refresh, the first
    /// and last included. For trees whose refresh allocates too often to fail
    /// each allocation.
    spread: usize,
};

const RecoveryCounts = struct { points: usize, rebuilt: usize };

/// Starts a server on the `before` version of `tree`, changes it to `after`,
/// and fails allocations of the refresh that observes the change, checking
/// the three recovery guarantees against a fresh-index oracle at each point.
fn expectRecovery(tree: anytype, failure_points: FailurePoints, sticky: bool) !RecoveryCounts {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(test_io, ".", arena);

    const expected_before = try oracleProjection(arena, tmp.dir, root, tree, .before);
    const expected_after = try oracleProjection(arena, tmp.dir, root, tree, .after);
    try testing.expect(!std.mem.eql(u8, expected_before, expected_after));

    var counts: RecoveryCounts = .{ .points = 0, .rebuilt = 0 };
    switch (failure_points) {
        .every => {
            var offset: usize = 0;
            while (true) : (offset += 1) {
                try testing.expect(offset < 100_000);
                if (!try expectRecoveryAt(arena, tmp.dir, root, tree, expected_after, offset, sticky, &counts)) break;
            }
        },
        .spread => |wanted| {
            try testing.expect(wanted >= 2);
            const total = try refreshAllocations(arena, tmp.dir, root, tree, expected_after);
            try testing.expect(total >= wanted);
            for (0..wanted) |i| {
                const offset = i * (total - 1) / (wanted - 1);
                try testing.expect(try expectRecoveryAt(arena, tmp.dir, root, tree, expected_after, offset, sticky, &counts));
            }
        },
    }
    try testing.expect(counts.points > 0);
    try testing.expect(counts.rebuilt > 0);
    return counts;
}

/// How many allocations a refresh from `before` to `after` makes when none
/// fails.
fn refreshAllocations(arena: Allocator, dir: std.Io.Dir, root: []const u8, tree: anytype, expected_after: []const u8) !usize {
    var failures: InjectedFailures = .{ .child = std.heap.c_allocator };
    try tree.write(dir, .before);
    var log: Writer.Allocating = .init(arena);
    var server = try Server.init(failures.allocator(), test_io, treeOptions(tree, root), &log.writer, null);
    defer server.deinit();
    try tree.write(dir, .after);
    const start = failures.count;
    const reply = try refreshOnce(&server, arena);
    const total = failures.count - start;
    try testing.expect(reply.completed);
    try testing.expect(reply.ids_preserved.?);
    try testing.expectEqualStrings(expected_after, try projectServer(arena, &server));
    return total;
}

/// Checks the recovery guarantees with allocation `offset` of the refresh
/// failing. Returns false when the refresh made fewer allocations than that.
fn expectRecoveryAt(
    arena: Allocator,
    dir: std.Io.Dir,
    root: []const u8,
    tree: anytype,
    expected_after: []const u8,
    offset: usize,
    sticky: bool,
    counts: *RecoveryCounts,
) !bool {
    var failures: InjectedFailures = .{ .child = std.heap.c_allocator };
    try tree.write(dir, .before);
    var log: Writer.Allocating = .init(arena);
    var server = try Server.init(failures.allocator(), test_io, treeOptions(tree, root), &log.writer, null);
    defer server.deinit();
    const before = server.snapshot;
    const before_projection = try projectSnapshot(arena, &before);
    // Copied out: the earlier snapshot's strings belong to an index a
    // successful refresh releases.
    const Remembered = struct { id: model.EntityId, kind: model.EntityKind, role: []const u8, name: []const u8, path: []const u8 };
    var before_ids: std.ArrayList(Remembered) = .empty;
    for (before.entities) |entity| {
        try before_ids.append(arena, .{
            .id = entity.id,
            .kind = entity.kind,
            .role = try arena.dupe(u8, entity.identity.role),
            .name = try arena.dupe(u8, entity.identity.name orelse ""),
            .path = try arena.dupe(u8, entityPath(&before, entity)),
        });
    }
    const before_revision = before.revision;

    try tree.write(dir, .after);
    failures.arm(offset, sticky);
    const first = try refreshOnce(&server, arena);
    failures.disarm();
    if (!failures.fired) {
        try testing.expect(first.completed);
        try testing.expect(first.ids_preserved.?);
        try testing.expectEqualStrings(expected_after, try projectServer(arena, &server));
        return false;
    }
    counts.points += 1;

    // 1. The published snapshot is the one every earlier call observed,
    // unless the refresh finished and only its response was lost. Only a
    // finished refresh says anything about the index's own state.
    if (server.snapshot.revision == before_revision) {
        try testing.expectEqualStrings(before_projection, try projectSnapshot(arena, &server.snapshot));
    } else {
        try testing.expectEqualStrings(expected_after, try projectServer(arena, &server));
    }
    if (server.retired != null or server.poisoned) counts.rebuilt += 1;

    // 2. The next successful refresh publishes what a fresh index of the
    // tree holds.
    // A refresh whose response was lost may already have published.
    const second = if (server.snapshot.revision != before_revision and !server.poisoned and server.retired == null)
        RefreshReply{ .completed = true, .ids_preserved = true }
    else
        try refreshOnce(&server, arena);
    try testing.expect(second.completed);
    try testing.expect(!server.poisoned and server.retired == null);
    try testing.expectEqualStrings(expected_after, try projectServer(arena, &server));

    // 3. An id from the earlier snapshot never names a different entity:
    // after a rebuild it names nothing, and otherwise it names the same
    // entity.
    for (before_ids.items) |old| {
        const now = server.snapshot.entityById(old.id) orelse continue;
        try testing.expect(second.ids_preserved.?);
        try testing.expectEqual(old.kind, now.kind);
        try testing.expectEqualStrings(old.role, now.identity.role);
        try testing.expectEqualStrings(old.name, now.identity.name orelse "");
        try testing.expectEqualStrings(pathAfter(tree, old.path), entityPath(&server.snapshot, now));
    }
    return true;
}

test "a refresh that fails at any allocation publishes nothing half-applied and the next refresh converges" {
    _ = try expectRecovery(SmallTree{}, .every, false);
}

test "when rebuilding after a failed refresh also fails, the next refresh rebuilds and converges" {
    _ = try expectRecovery(SmallTree{}, .every, true);
}

test "with Kotlin closed roots, a refresh that fails at any allocation publishes nothing half-applied and the next refresh converges" {
    _ = try expectRecovery(KotlinRootsTree{}, .every, false);
}

test "with Kotlin closed roots, when rebuilding after a failed refresh also fails, the next refresh rebuilds and converges" {
    _ = try expectRecovery(KotlinRootsTree{}, .every, true);
}

test "the Kotlin closed-root recovery tree starts with a cross-file rule 1 type fact and rule 2 call fact" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(test_io, ".", testing.allocator);
    defer testing.allocator.free(root);
    try (KotlinRootsTree{}).write(tmp.dir, .before);
    var log: Writer.Allocating = .init(testing.allocator);
    defer log.deinit();
    var server = try Server.init(testing.allocator, test_io, treeOptions(KotlinRootsTree{}, root), &log.writer, null);
    defer server.deinit();
    const snapshot = &server.snapshot;

    const expectations = [_]struct { path: []const u8, from: []const u8, kind: model.RelationshipKind, target: []const u8 }{
        .{ .path = "comp_a/src/Reader.kt", .from = "read", .kind = .references, .target = "Token" },
        .{ .path = "comp_a/src/Caller.kt", .from = "call", .kind = .calls, .target = "work" },
    };
    for (expectations) |expected| {
        const from = snapshot.findDefinition(expected.path, expected.from).?;
        var claims = snapshot.relationships(.{ .kind = expected.kind, .source = from.id, .resolution = .fact });
        const claim = claims.next().?;
        const target = snapshot.entityById(claim.relationship().?.target.entity).?;
        try testing.expectEqualStrings(expected.target, target.identity.name.?);
        try testing.expectEqualStrings("comp_a/src/Provider.kt", snapshot.unit(target.identity.scope.unit).?.path);
        try testing.expect(claims.next() == null);
    }
}

/// A copy of the source units a scan of this repository finds, byte for byte,
/// and a change to it that edits, removes, and adds units.
const RepositoryCopy = struct {
    scan: *const semidx.source.SourceScan,

    const edited_path = "src/source/discovery.zig";
    const removed_path = "src/mcp/stdio.zig";
    const added_path = "dogfood/added.zig";
    const appended =
        \\
        \\pub fn dogfoodProbe() void {
        \\    dogfoodProbeCallee();
        \\}
        \\
        \\fn dogfoodProbeCallee() void {}
        \\
    ;
    const added = "pub fn dogfoodAdded() void {}\n";

    fn write(self: RepositoryCopy, dir: std.Io.Dir, version: TreeVersion) !void {
        dir.deleteFile(test_io, added_path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        for (self.scan.units) |unit| {
            if (std.fs.path.dirnamePosix(unit.path)) |parent| try dir.createDirPath(test_io, parent);
            if (version == .after and std.mem.eql(u8, unit.path, removed_path)) {
                dir.deleteFile(test_io, unit.path) catch |err| switch (err) {
                    error.FileNotFound => {},
                    else => return err,
                };
                continue;
            }
            if (version == .after and std.mem.eql(u8, unit.path, edited_path)) {
                const edited = try std.mem.concat(testing.allocator, u8, &.{ unit.bytes, appended });
                defer testing.allocator.free(edited);
                try dir.writeFile(test_io, .{ .sub_path = unit.path, .data = edited });
                continue;
            }
            try dir.writeFile(test_io, .{ .sub_path = unit.path, .data = unit.bytes });
        }
        if (version == .after) {
            try dir.createDirPath(test_io, "dogfood");
            try dir.writeFile(test_io, .{ .sub_path = added_path, .data = added });
        }
    }
};

test "dogfood: a refresh of a copy of this repository that fails part-way publishes nothing half-applied and the next refresh converges" {
    const repo_root = dogfood.repo_root orelse return error.SkipZigTest;
    var scan = try semidx.source.discovery.scan(testing.allocator, test_io, repo_root, .{});
    defer scan.deinit();
    for ([_][]const u8{ RepositoryCopy.edited_path, RepositoryCopy.removed_path }) |path| {
        if (scan.unitByPath(path) == null) {
            std.debug.print("the dogfood change names {s}, which this repository no longer has\n", .{path});
            return error.DogfoodTreeChanged;
        }
    }
    const tree: RepositoryCopy = .{ .scan = &scan };
    for ([_]bool{ false, true }) |sticky| {
        const counts = try expectRecovery(tree, .{ .spread = dogfood.failure_points }, sticky);
        std.debug.print("dogfood recovery over {d} units ({s} failures): {d} failure points, {d} rebuilds\n", .{
            scan.units.len,
            if (sticky) "sticky" else "one-shot",
            counts.points,
            counts.rebuilt,
        });
    }
}

test {
    _ = protocol;
    _ = stdio;
    _ = tools;
    _ = call_path;
}

/// The value of one extension label on a serialized definition.
fn labelOf(definition: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const labels = definition.get("extension").?.object.get("labels").?.array.items;
    for (labels) |label| {
        if (std.mem.eql(u8, label.object.get("key").?.string, key)) {
            return label.object.get("value").?.string;
        }
    }
    return null;
}

test "the java class-shape and modifier labels reach a tool result" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(test_io, .{
        .sub_path = "Util.java",
        .data =
        \\class Util {
        \\    public static String make() { return null; }
        \\    String packaged() { return null; }
        \\}
        \\
        \\class Shaped extends Absent {
        \\}
        \\
        ,
    });
    const root = try tmp.dir.realPathFileAlloc(test_io, ".", testing.allocator);
    defer testing.allocator.free(root);

    var log: Writer.Allocating = .init(testing.allocator);
    defer log.deinit();
    var server = try Server.init(testing.allocator, test_io, .{ .root = root }, &log.writer, null);
    defer server.deinit();

    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try server.handleLine(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++
            ",\"name\":\"semidx_find_definitions\",\"arguments\":{\"language\":\"java\"}}}",
        &out.writer,
    );
    const parsed = try std.json.parseFromSliceLeaky(
        std.json.Value,
        arena,
        try arena.dupe(u8, out.written()),
        .{},
    );
    const definitions = parsed.object.get("result").?.object
        .get("structuredContent").?.object.get("definitions").?.array.items;

    // The shape a caller cannot read from its own source is carried by the
    // definition itself, and a consumer sees exactly what the frontend recorded.
    var checked: usize = 0;
    for (definitions) |value| {
        const definition = value.object;
        const name = definition.get("name").?.string;
        if (std.mem.eql(u8, name, "Util")) {
            try testing.expectEqualStrings("none", labelOf(definition, "java.supertypes").?);
            checked += 1;
        } else if (std.mem.eql(u8, name, "Shaped")) {
            try testing.expectEqualStrings("declared", labelOf(definition, "java.supertypes").?);
            checked += 1;
        } else if (std.mem.eql(u8, name, "make")) {
            try testing.expectEqualStrings("public", labelOf(definition, "java.access").?);
            try testing.expectEqualStrings("true", labelOf(definition, "java.static").?);
            checked += 1;
        } else if (std.mem.eql(u8, name, "packaged")) {
            try testing.expectEqualStrings("package_private", labelOf(definition, "java.access").?);
            try testing.expectEqualStrings("false", labelOf(definition, "java.static").?);
            checked += 1;
        }
    }
    try testing.expectEqual(@as(usize, 4), checked);
}

test "Server validates kotlin_closed_roots, preserves source_state_id, tracks availability, and keeps options across rebuild" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(test_io, "comp_a/src/pkg");
    try tmp.dir.createDirPath(test_io, "comp_b/src/pkg");
    try tmp.dir.createDirPath(test_io, "build/gen");
    try tmp.dir.writeFile(test_io, .{ .sub_path = "comp_a/src/pkg/Lib.kt", .data = "package pkg\nclass Token {\n    fun value() = 1\n}\n" });
    try tmp.dir.writeFile(test_io, .{ .sub_path = "comp_b/src/pkg/Lib.kt", .data = "package pkg\nclass Token {\n    fun value() = 2\n}\n" });
    try tmp.dir.writeFile(test_io, .{ .sub_path = "plain.kt", .data = "fun loose() {}\n" });

    const root = try tmp.dir.realPathFileAlloc(test_io, ".", testing.allocator);
    defer testing.allocator.free(root);

    var log_plain: Writer.Allocating = .init(testing.allocator);
    defer log_plain.deinit();
    var srv_plain = try Server.init(testing.allocator, test_io, .{ .root = root }, &log_plain.writer, null);
    defer srv_plain.deinit();

    var log_scoped: Writer.Allocating = .init(testing.allocator);
    defer log_scoped.deinit();
    var srv_scoped = try Server.init(
        testing.allocator,
        test_io,
        .{ .root = root, .kotlin_closed_roots = &.{ "comp_a/src", "comp_b/src" } },
        &log_scoped.writer,
        null,
    );
    defer srv_scoped.deinit();

    // Option never changes source_state_id over the same tree.
    try testing.expect(semidx.source.identity.same(srv_plain.source_state_id, srv_scoped.source_state_id));
    try testing.expectEqual(@as(usize, 2), srv_scoped.owned_kotlin_closed_roots.len);
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, srv_scoped.index.kotlinClosureStatus(0));
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, srv_scoped.index.kotlinClosureStatus(1));

    // Reject overlap, duplicate, excluded, missing, file-not-dir, and symlink.
    var log_err: Writer.Allocating = .init(testing.allocator);
    defer log_err.deinit();
    try testing.expectError(error.OverlappingRoots, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{ "comp_a", "comp_a/src" } }, &log_err.writer, null));
    try testing.expectError(error.DuplicateRoot, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{ "comp_a/src", "./comp_a/src/" } }, &log_err.writer, null));
    try testing.expectError(error.ExcludedDirectory, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{"build/gen"} }, &log_err.writer, null));
    try testing.expectError(error.InvalidKotlinClosedRoot, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{"missing_dir"} }, &log_err.writer, null));
    try testing.expectError(error.InvalidKotlinClosedRoot, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{"plain.kt"} }, &log_err.writer, null));

    tmp.dir.symLink(test_io, "comp_a", "sym_comp", .{ .is_directory = true }) catch |err| switch (err) {
        error.AccessDenied, error.Unexpected => return error.SkipZigTest,
        else => return err,
    };
    try testing.expectError(error.InvalidKotlinClosedRoot, Server.init(testing.allocator, test_io, .{ .root = root, .kotlin_closed_roots = &.{"sym_comp/src"} }, &log_err.writer, null));
    tmp.dir.deleteFile(test_io, "sym_comp") catch {};

    // Root removed after startup: sync marks scope root_unavailable; restoring closes it.
    try tmp.dir.rename("comp_b/src", tmp.dir, "comp_b_moved_src", test_io);
    var out1: Writer.Allocating = .init(testing.allocator);
    defer out1.deinit();
    try srv_scoped.handleLine(
        "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++ ",\"name\":\"semidx_sync\",\"arguments\":{}}}",
        &out1.writer,
    );
    try testing.expect(!srv_scoped.index.kotlinRootAvailable(1));
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.root_unavailable, srv_scoped.index.kotlinClosureStatus(1));
    try testing.expect(srv_scoped.index.kotlinRootAvailable(0));

    try tmp.dir.rename("comp_b_moved_src", tmp.dir, "comp_b/src", test_io);
    var out2: Writer.Allocating = .init(testing.allocator);
    defer out2.deinit();
    try srv_scoped.handleLine(
        "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++ ",\"name\":\"semidx_sync\",\"arguments\":{}}}",
        &out2.writer,
    );
    try testing.expect(srv_scoped.index.kotlinRootAvailable(1));
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, srv_scoped.index.kotlinClosureStatus(1));

    // Poisoned rebuild preserves kotlin_closed_roots on the replacement Index.
    srv_scoped.poisoned = true;
    var out3: Writer.Allocating = .init(testing.allocator);
    defer out3.deinit();
    try srv_scoped.handleLine(
        "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"tools/call\",\"params\":{" ++ modern_meta ++ ",\"name\":\"semidx_sync\",\"arguments\":{}}}",
        &out3.writer,
    );
    try testing.expect(!srv_scoped.poisoned);
    try testing.expectEqual(@as(u32, 1), srv_scoped.rebuilds);
    try testing.expectEqual(@as(usize, 2), srv_scoped.index.kotlinClosedRoots().len);
    try testing.expectEqualStrings("comp_a/src", srv_scoped.index.kotlinClosedRoots()[0]);
    try testing.expectEqualStrings("comp_b/src", srv_scoped.index.kotlinClosedRoots()[1]);
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, srv_scoped.index.kotlinClosureStatus(0));
    try testing.expectEqual(semidx.frontends.kotlin_scope.ClosureBlocker.closed, srv_scoped.index.kotlinClosureStatus(1));
}
