//! Developer-only measurement command for
//! [Plan 032](../docs/plans/032_bounded_call_paths_for_impact_analysis.md)
//! Stage 3: the cost of `semidx_call_path` under candidate budgets.
//!
//! It is not a lane and not a conformance check. `zig build test`,
//! `zig build test-mcp`, `zig build dogfood` and `zig build preview-gate` do not
//! build it, and no test asserts against its output. The procedure and its
//! results are written out in the
//! [progress log](../docs/reports/032_bounded_call_paths_for_impact_analysis_progress.md).
//!
//! It runs the MCP server in this process, the way the stdio binary does, and
//! sends it whole JSON-RPC lines, so an end-to-end time includes argument
//! parsing, the working-copy preflight, the search and rendering. It is the only
//! place the call-path tool is enabled before Stage 4.
//!
//! Modes:
//!
//!   * `synth` writes a synthetic root: `fanout`, a call graph wider than any
//!     tested budget with a disconnected component that also calls the target,
//!     or `chain`, one long route with long names under an escaped,
//!     multibyte directory.
//!   * `probe` prints a definition's eligible direct callees and theirs.
//!   * `select` chooses labeled endpoint pairs before any budget is measured,
//!     by a fixed rule over snapshot order, and labels each with the outcome an
//!     independent, unbounded reachability walk predicts.
//!   * `replay` runs one server block over a frozen request file: startup, then
//!     for the control and for each request five warmups and fifteen measured
//!     repetitions, with traversal and end-to-end times and process RSS.
//!
//! RSS is this process's, which holds the server and a driver that keeps only
//! durations and small parsed values: the current resident size from the Mach
//! task, and the peak from `getrusage`. macOS only.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = std.Io.Writer;
const semidx = @import("semidx");
const mcp = @import("semidx_mcp");

const model = semidx.model;
const call_path = mcp.call_path;

const usage =
    \\usage: semidx-call-path-measure synth  --out <dir> --kind fanout|chain [--files N --functions N --calls N | --hops N]
    \\       semidx-call-path-measure probe  --root <dir> --path <file> --name <definition>
    \\       semidx-call-path-measure select --root <dir>
    \\       semidx-call-path-measure replay --root <dir> --requests <file.json> --budget <candidates>
    \\                                       [--warmups 5] [--repetitions 15]
    \\
;

const Mode = enum { synth, probe, select, replay };
const Kind = enum { fanout, chain };

const Options = struct {
    mode: Mode,
    root: []const u8 = "",
    out: []const u8 = "",
    kind: []const u8 = "",
    path: []const u8 = "",
    name: []const u8 = "",
    requests: []const u8 = "",
    budget: []const u8 = "",
    warmups: []const u8 = "5",
    repetitions: []const u8 = "15",
    files: []const u8 = "8",
    functions: []const u8 = "3000",
    calls: []const u8 = "40",
    hops: []const u8 = "600",
};

fn parseOptions(arguments: anytype) !Options {
    const mode = std.meta.stringToEnum(Mode, arguments.next() orelse return error.MissingMode) orelse return error.UnknownMode;
    var options: Options = .{ .mode = mode };
    while (arguments.next()) |argument| {
        if (!std.mem.startsWith(u8, argument, "--")) return error.UnknownArgument;
        const fields = @typeInfo(Options).@"struct";
        inline for (fields.field_names, fields.field_types) |name, Field| {
            if (Field == []const u8 and std.mem.eql(u8, argument[2..], name)) {
                @field(options, name) = arguments.next() orelse return error.MissingValue;
                break;
            }
        } else return error.UnknownArgument;
    }
    return options;
}

fn number(text: []const u8) !u64 {
    return std.fmt.parseInt(u64, text, 10);
}

// -- process memory -----------------------------------------------------------

fn currentRss() !u64 {
    if (builtin.os.tag != .macos) return error.RssUnavailable;
    var info: std.c.mach_task_basic_info = undefined;
    var count: std.c.mach_msg_type_number_t = std.c.MACH.TASK.BASIC.INFO_COUNT;
    const status = std.c.task_info(std.c.mach_task_self(), std.c.MACH.TASK.BASIC.INFO, @ptrCast(&info), &count);
    if (status != 0) return error.RssUnavailable;
    return info.resident_size;
}

/// Peak resident size of this process so far. macOS reports bytes.
fn peakRss() !u64 {
    if (builtin.os.tag != .macos) return error.RssUnavailable;
    const usage_now = std.posix.getrusage(std.posix.rusage.SELF);
    return @intCast(usage_now.maxrss);
}

// -- synthetic roots ----------------------------------------------------------

/// `fanout_K.zig` for K in 0..files: every `fI` calls `calls` local functions
/// and the same-named function of the next file through a local import alias,
/// so every definition reached has `calls + 1` outgoing calls. `target.zig`
/// holds `target`, which nothing reachable calls; `island.zig` is a
/// disconnected component of the same shape that does call it.
fn writeFanout(gpa: Allocator, io: Io, dir: std.Io.Dir, files: u64, functions: u64, calls: u64) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..files) |file| {
        text.clearRetainingCapacity();
        const last = file + 1 == files;
        if (!last) try text.print(gpa, "const next = @import(\"fanout_{d}.zig\");\n\n", .{file + 1});
        for (0..functions) |i| {
            try text.print(gpa, "pub fn f{d}() void {{\n", .{i});
            for (0..calls) |j| try text.print(gpa, "    f{d}();\n", .{(i * 7 + j * 13 + 1) % functions});
            if (!last) try text.print(gpa, "    next.f{d}();\n", .{i});
            try text.appendSlice(gpa, "}\n\n");
        }
        const name = try std.fmt.allocPrint(gpa, "fanout_{d}.zig", .{file});
        defer gpa.free(name);
        try dir.writeFile(io, .{ .sub_path = name, .data = text.items });
    }

    try dir.writeFile(io, .{ .sub_path = "target.zig", .data = "pub fn target() void {}\n" });

    text.clearRetainingCapacity();
    try text.appendSlice(gpa, "const target = @import(\"target.zig\");\n\n");
    for (0..functions) |i| {
        try text.print(gpa, "pub fn g{d}() void {{\n", .{i});
        for (0..calls) |j| try text.print(gpa, "    g{d}();\n", .{(i * 11 + j * 17 + 1) % functions});
        try text.appendSlice(gpa, "    target.target();\n}\n\n");
    }
    try dir.writeFile(io, .{ .sub_path = "island.zig", .data = text.items });
}

const chain_dir = "chain/d\u{fc}r \"q\" \\ \u{2603}";
const chain_file = chain_dir ++ "/long chain \u{e9}.zig";
const long_suffix = "_with_a_deliberately_long_descriptive_name_that_makes_every_rendered_definition_heavy" ++
    "_so_the_encoded_proof_grows_much_faster_than_the_candidates_the_search_has_to_read";

/// One file under an escaped, multibyte directory: `hop_0 -> hop_1 -> ...`,
/// every name long.
fn writeChain(gpa: Allocator, io: Io, dir: std.Io.Dir, hops: u64) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..hops + 1) |i| {
        try text.print(gpa, "pub fn hop_{d}" ++ long_suffix ++ "() void {{\n", .{i});
        if (i < hops) try text.print(gpa, "    hop_{d}" ++ long_suffix ++ "();\n", .{i + 1});
        try text.appendSlice(gpa, "}\n\n");
    }
    try dir.createDirPath(io, chain_dir);
    try dir.writeFile(io, .{ .sub_path = chain_file, .data = text.items });
}

fn synth(gpa: Allocator, io: Io, options: Options, out: *Writer) !void {
    if (options.out.len == 0) return error.MissingOut;
    const kind = std.meta.stringToEnum(Kind, options.kind) orelse return error.UnknownKind;
    try std.Io.Dir.cwd().createDirPath(io, options.out);
    var dir = try std.Io.Dir.cwd().openDir(io, options.out, .{});
    defer dir.close(io);
    switch (kind) {
        .fanout => {
            const files = try number(options.files);
            const functions = try number(options.functions);
            const calls = try number(options.calls);
            try writeFanout(gpa, io, dir, files, functions, calls);
            try out.print("fanout: {d} files x {d} functions x {d} local calls + 1 import call; target.zig; island.zig\n", .{ files, functions, calls });
            try out.print("reachable call candidates from fanout_0.zig:f0: {d}\n", .{files * functions * calls + (files - 1) * functions});
        },
        .chain => {
            const hops = try number(options.hops);
            try writeChain(gpa, io, dir, hops);
            try out.print("chain: {d} hops in {s}\n", .{ hops, chain_file });
        },
    }
}

// -- in-process server --------------------------------------------------------

const modern_meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
    "\"io.modelcontextprotocol/clientCapabilities\":{}}";

const Session = struct {
    server: *mcp.Server,
    response: Writer.Allocating,
    next_id: u64 = 1,

    /// Sends one `tools/call` and returns its structured result, or the tool
    /// error text. The parsed value lives in `arena`.
    fn call(self: *Session, arena: Allocator, tool: []const u8, arguments: []const u8) !Reply {
        const line = try std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{{s},\"name\":\"{s}\",\"arguments\":{s}}}}}", .{ self.next_id, modern_meta, tool, arguments });
        self.next_id += 1;
        self.response.clearRetainingCapacity();
        try self.server.handleLine(line, &self.response.writer);
        const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, try arena.dupe(u8, self.response.written()), .{});
        const result = (value.object.get("result") orelse return error.ProtocolError).object;
        if (result.get("isError")) |flag| if (flag.bool) {
            return .{ .failure = result.get("content").?.array.items[0].object.get("text").?.string };
        };
        return .{ .structured = result.get("structuredContent").?.object };
    }
};

const Reply = union(enum) { structured: std.json.ObjectMap, failure: []const u8 };

const Endpoint = struct { path: []const u8, name: []const u8 };

const Resolved = struct { id: i64, token: []const u8 };

/// Resolves `(path, name)` to exactly one current fact definition, fresh in
/// this process.
fn resolve(session: *Session, arena: Allocator, endpoint: Endpoint) !Resolved {
    var arguments: Writer.Allocating = .init(arena);
    var s: std.json.Stringify = .{ .writer = &arguments.writer };
    try s.write(.{ .path = endpoint.path, .name = endpoint.name, .resolution = "fact" });
    const reply = try session.call(arena, "semidx_find_definitions", arguments.written());
    const result = switch (reply) {
        .structured => |object| object,
        .failure => |text| {
            std.debug.print("find_definitions failed for {s}:{s}: {s}\n", .{ endpoint.path, endpoint.name, text });
            return error.LookupFailed;
        },
    };
    const definitions = result.get("definitions").?.array.items;
    if (definitions.len != 1) {
        std.debug.print("{s}:{s} resolves to {d} fact definitions; a selector must name exactly one\n", .{ endpoint.path, endpoint.name, definitions.len });
        return error.AmbiguousEndpoint;
    }
    const token = if (result.get("snapshot").?.object.get("token")) |value| value.string else "";
    return .{ .id = definitions[0].object.get("id").?.integer, .token = token };
}

// -- probe ----------------------------------------------------------------------

fn probe(gpa: Allocator, io: Io, options: Options, out: *Writer, log: *Writer) !void {
    var server = try mcp.Server.init(gpa, io, .{ .root = options.root, .call_path = .{ .max_candidates = 1 } }, log, null);
    defer server.deinit();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var session: Session = .{ .server = &server, .response = .init(gpa) };
    defer session.response.deinit();

    const start = try resolve(&session, arena, .{ .path = options.path, .name = options.name });
    const snapshot = &server.snapshot;
    const id: model.EntityId = @fromBackingInt(@intCast(start.id));
    try out.print("{s}:{s} id {d}\n", .{ options.path, options.name, start.id });
    try printCallees(snapshot, id, 1, out);
}

fn printCallees(snapshot: *const semidx.Snapshot, id: model.EntityId, depth: u32, out: *Writer) !void {
    var candidates = snapshot.relationships(.{ .source = id, .kind = .calls, .resolution = .fact });
    while (candidates.next()) |assertion| {
        const target = switch (assertion.relationship().?.target) {
            .entity => |entity| entity,
            .designator => continue,
        };
        const entity = call_path.eligibleDefinition(snapshot, target) catch continue;
        const view = snapshot.unit(entity.evidence.?.unit).?;
        for (0..depth) |_| try out.writeAll("  ");
        try out.print("-> {s}:{s} id {d}\n", .{ view.path, entity.identity.name orelse "", @backingInt(target) });
        if (depth < 2) try printCallees(snapshot, target, depth + 1, out);
    }
}

// -- select -----------------------------------------------------------------------

/// The eligible fact call targets of `source`, in snapshot order: the oracle's
/// own reading of the eligibility rule, written apart from the search.
fn oracleCallees(snapshot: *const semidx.Snapshot, source: model.EntityId, out: *std.ArrayList(model.EntityId), gpa: Allocator) !void {
    out.clearRetainingCapacity();
    var candidates = snapshot.relationships(.{ .source = source, .kind = .calls, .resolution = .fact, .freshness = .current });
    while (candidates.next()) |assertion| {
        const evidence = assertion.evidence orelse continue;
        const view = snapshot.unit(evidence.unit) orelse continue;
        if (view.analysis() != .current) continue;
        const target = switch (assertion.relationship().?.target) {
            .entity => |entity| entity,
            .designator => continue,
        };
        _ = call_path.eligibleDefinition(snapshot, target) catch continue;
        try out.append(gpa, target);
    }
}

/// Unbounded shortest hop count from `from` to `to` by plain BFS over the
/// oracle's callees, or null when `to` is unreachable.
fn oracleDistance(gpa: Allocator, snapshot: *const semidx.Snapshot, from: model.EntityId, to: model.EntityId) !?u32 {
    var depth: std.AutoHashMapUnmanaged(model.EntityId, u32) = .empty;
    defer depth.deinit(gpa);
    var queue: std.ArrayList(model.EntityId) = .empty;
    defer queue.deinit(gpa);
    var callees: std.ArrayList(model.EntityId) = .empty;
    defer callees.deinit(gpa);
    try depth.put(gpa, from, 0);
    try queue.append(gpa, from);
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const node = queue.items[head];
        const d = depth.get(node).?;
        try oracleCallees(snapshot, node, &callees, gpa);
        for (callees.items) |target| {
            if (depth.contains(target)) continue;
            if (target == to) return d + 1;
            try depth.put(gpa, target, d + 1);
            try queue.append(gpa, target);
        }
    }
    return null;
}

/// Whether `(path, name)` names exactly one current fact definition, so a
/// selector resolves without ambiguity.
fn uniqueSelector(snapshot: *const semidx.Snapshot, entity: model.Entity) ?Endpoint {
    const name = entity.identity.name orelse return null;
    const view = snapshot.unit(entity.evidence.?.unit).?;
    if (snapshot.countEntities(.{ .kind = .definition, .path = view.path, .name = name }) != 1) return null;
    return .{ .path = view.path, .name = name };
}

/// The rule, fixed before any budget is measured:
///   * direct: the first definition in snapshot order with an eligible fact
///     call to another definition, and its first such callee;
///   * multi-hop: the first definition whose oracle distance to some
///     definition three calls deep is exactly three, with that definition;
///   * exhausted: the multi-hop pair reversed, when the oracle finds no route.
/// Every selector must be unique by path and name.
fn select(gpa: Allocator, io: Io, options: Options, out: *Writer, log: *Writer) !void {
    var server = try mcp.Server.init(gpa, io, .{ .root = options.root }, log, null);
    defer server.deinit();
    const snapshot = &server.snapshot;

    var callees: std.ArrayList(model.EntityId) = .empty;
    defer callees.deinit(gpa);
    var second: std.ArrayList(model.EntityId) = .empty;
    defer second.deinit(gpa);
    var third: std.ArrayList(model.EntityId) = .empty;
    defer third.deinit(gpa);

    var direct: ?[2]Endpoint = null;
    var multi: ?[2]Endpoint = null;
    var multi_ids: [2]model.EntityId = undefined;
    for (snapshot.entities) |entity| {
        if (direct != null and multi != null) break;
        if (entity.kind != .definition) continue;
        _ = call_path.eligibleDefinition(snapshot, entity.id) catch continue;
        const from = uniqueSelector(snapshot, entity) orelse continue;
        try oracleCallees(snapshot, entity.id, &callees, gpa);
        if (direct == null) {
            for (callees.items) |target| {
                if (target == entity.id) continue;
                const to = uniqueSelector(snapshot, snapshot.entityById(target).?) orelse continue;
                direct = .{ from, to };
                break;
            }
        }
        if (multi != null) continue;
        found: for (callees.items) |b| {
            try oracleCallees(snapshot, b, &second, gpa);
            for (second.items) |c| {
                try oracleCallees(snapshot, c, &third, gpa);
                for (third.items) |d| {
                    if (d == entity.id) continue;
                    if (try oracleDistance(gpa, snapshot, entity.id, d) != 3) continue;
                    const to = uniqueSelector(snapshot, snapshot.entityById(d).?) orelse continue;
                    multi = .{ from, to };
                    multi_ids = .{ entity.id, d };
                    break :found;
                }
            }
        }
    }
    const direct_pair = direct orelse return error.NoDirectPair;
    const multi_pair = multi orelse return error.NoMultiHopPair;
    if (try oracleDistance(gpa, snapshot, multi_ids[1], multi_ids[0]) != null) return error.ReverseIsReachable;

    var s: std.json.Stringify = .{ .writer = out, .options = .{ .whitespace = .indent_2 } };
    try s.write(.{
        .control = multi_pair[0],
        .requests = .{
            .{ .label = "direct", .from = direct_pair[0], .to = direct_pair[1], .expected = "found", .expected_hops = 1 },
            .{ .label = "multi_hop", .from = multi_pair[0], .to = multi_pair[1], .expected = "found", .expected_hops = 3 },
            .{ .label = "exhausted_no_path", .from = multi_pair[1], .to = multi_pair[0], .expected = "no_path" },
        },
    });
    try out.writeByte('\n');
}

// -- replay -----------------------------------------------------------------------

const RequestFile = struct {
    control: Endpoint,
    requests: []const Request,
};

const Request = struct {
    label: []const u8,
    from: Endpoint,
    to: Endpoint,
    max_hops: ?u32 = null,
    max_response_bytes: ?u32 = null,
    /// The outcome the request was labeled with before any budget was
    /// measured, and for a found path its hop count.
    expected: []const u8,
    expected_hops: ?i64 = null,
    /// Re-encode the proof found at the largest response budget and compare
    /// its length with `required_path_bytes`.
    verify_bytes: bool = false,
};

/// Nearest rank on sorted values: index ceil(p*n)-1.
fn quantile(sorted: []const u64, p: f64) u64 {
    const n: f64 = @floatFromInt(sorted.len);
    const rank: usize = @intFromFloat(@ceil(p * n));
    return sorted[@max(rank, 1) - 1];
}

fn writeTimings(s: *std.json.Stringify, gpa: Allocator, name: []const u8, values: []const u64) !void {
    const sorted = try gpa.dupe(u64, values);
    defer gpa.free(sorted);
    std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
    try s.objectField(name);
    try s.write(.{
        .n = values.len,
        .p50_ns = quantile(sorted, 0.50),
        .p95_ns = quantile(sorted, 0.95),
        .max_ns = sorted[sorted.len - 1],
        .first5_ns = values[0..@min(5, values.len)],
        .last5_ns = values[values.len - @min(5, values.len) ..],
    });
}

fn elapsedNs(io: Io, started: std.Io.Timestamp) u64 {
    return @intCast(started.untilNow(io, .awake).toNanoseconds());
}

fn replay(gpa: Allocator, io: Io, options: Options, out: *Writer, log: *Writer) !void {
    const budget = try number(options.budget);
    const warmups = try number(options.warmups);
    const repetitions = try number(options.repetitions);
    if (budget == 0 or repetitions == 0) return error.InvalidCount;

    var file_arena = std.heap.ArenaAllocator.init(gpa);
    defer file_arena.deinit();
    const request_text = try std.Io.Dir.cwd().readFileAlloc(io, options.requests, file_arena.allocator(), .limited(1 << 20));
    const requests = try std.json.parseFromSliceLeaky(RequestFile, file_arena.allocator(), request_text, .{});

    const rss_before_start = try currentRss();
    const started = std.Io.Timestamp.now(io, .awake);
    var server = try mcp.Server.init(gpa, io, .{ .root = options.root, .call_path = .{ .max_candidates = budget } }, log, null);
    defer server.deinit();
    const startup_ns = elapsedNs(io, started);

    var session: Session = .{ .server = &server, .response = .init(gpa) };
    defer session.response.deinit();
    var request_arena = std.heap.ArenaAllocator.init(gpa);
    defer request_arena.deinit();

    var s: std.json.Stringify = .{ .writer = out, .options = .{ .whitespace = .indent_2 } };
    try s.beginObject();
    try s.objectField("root");
    try s.write(options.root);
    try s.objectField("budget");
    try s.write(budget);
    try s.objectField("snapshot_revision");
    try s.write(server.snapshot.revision);
    try s.objectField("units");
    try s.write(server.snapshot.units.len);
    try s.objectField("assertions");
    try s.write(server.snapshot.assertions.len);
    try s.objectField("startup_ns");
    try s.write(startup_ns);
    try s.objectField("rss_before_startup_bytes");
    try s.write(rss_before_start);
    try s.objectField("rss_after_startup_bytes");
    try s.write(try currentRss());

    // The control: Plan 017's Impact card over the control definition.
    {
        _ = request_arena.reset(.retain_capacity);
        const arena = request_arena.allocator();
        const control = try resolve(&session, arena, requests.control);
        const lookup = try std.json.Stringify.valueAlloc(arena, requests.control, .{});
        const references = try std.fmt.allocPrint(arena, "{{\"entity_id\":{d},\"direction\":\"incoming\",\"limit\":100,\"mention_limit\":50}}", .{control.id});
        const context = try std.fmt.allocPrint(arena, "{{\"entity_id\":{d},\"depth\":2,\"relationship_limit\":50}}", .{control.id});
        const operations = [_][2][]const u8{
            .{ "semidx_sync", "{}" },
            .{ "semidx_find_definitions", lookup },
            .{ "semidx_references", references },
            .{ "semidx_context", context },
        };
        var per_operation: [operations.len]std.ArrayList(u64) = @splat(.empty);
        defer for (&per_operation) |*list| list.deinit(gpa);
        var sequences: std.ArrayList(u64) = .empty;
        defer sequences.deinit(gpa);
        const rss_before = try currentRss();
        for (0..warmups + repetitions) |round| {
            var sequence: u64 = 0;
            for (operations, &per_operation) |operation, *list| {
                var call_arena = std.heap.ArenaAllocator.init(gpa);
                defer call_arena.deinit();
                const called = std.Io.Timestamp.now(io, .awake);
                const reply = try session.call(call_arena.allocator(), operation[0], operation[1]);
                const duration = elapsedNs(io, called);
                if (reply == .failure) {
                    std.debug.print("control {s} failed: {s}\n", .{ operation[0], reply.failure });
                    return error.ControlFailed;
                }
                sequence += duration;
                if (round >= warmups) try list.append(gpa, duration);
            }
            if (round >= warmups) try sequences.append(gpa, sequence);
        }
        try s.objectField("control");
        try s.beginObject();
        try s.objectField("definition");
        try s.write(requests.control);
        try s.objectField("rss_before_bytes");
        try s.write(rss_before);
        try s.objectField("rss_after_bytes");
        try s.write(try currentRss());
        try writeTimings(&s, gpa, "sequence", sequences.items);
        for (operations, per_operation) |operation, list| try writeTimings(&s, gpa, operation[0], list.items);
        try s.endObject();
    }

    try s.objectField("requests");
    try s.beginArray();
    for (requests.requests) |request| {
        _ = request_arena.reset(.retain_capacity);
        const arena = request_arena.allocator();
        const from = try resolve(&session, arena, request.from);
        const to = try resolve(&session, arena, request.to);
        var extra: []const u8 = "";
        if (request.max_hops) |hops| extra = try std.fmt.allocPrint(arena, "{s},\"max_hops\":{d}", .{ extra, hops });
        if (request.max_response_bytes) |bytes| extra = try std.fmt.allocPrint(arena, "{s},\"max_response_bytes\":{d}", .{ extra, bytes });
        const arguments = try std.fmt.allocPrint(arena, "{{\"from_entity_id\":{d},\"to_entity_id\":{d},\"snapshot_token\":\"{s}\"{s}}}", .{ from.id, to.id, from.token, extra });
        const bounds: call_path.Bounds = .{ .max_hops = request.max_hops, .max_candidates = budget };
        const from_id: model.EntityId = @fromBackingInt(@intCast(from.id));
        const to_id: model.EntityId = @fromBackingInt(@intCast(to.id));

        var end_to_end: std.ArrayList(u64) = .empty;
        defer end_to_end.deinit(gpa);
        var traversal: std.ArrayList(u64) = .empty;
        defer traversal.deinit(gpa);
        var outcome: []const u8 = "";
        var inspected: i64 = -1;
        var hops: ?i64 = null;
        var required: ?i64 = null;
        var next_step: ?[]const u8 = null;
        var consistent = true;
        var first_digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        const rss_before = try currentRss();
        for (0..warmups + repetitions) |round| {
            // Traversal alone, on the snapshot the server publishes.
            {
                var search_arena = std.heap.ArenaAllocator.init(gpa);
                defer search_arena.deinit();
                const searched = std.Io.Timestamp.now(io, .awake);
                _ = try call_path.search(search_arena.allocator(), &server.snapshot, from_id, to_id, bounds);
                const duration = elapsedNs(io, searched);
                if (round >= warmups) try traversal.append(gpa, duration);
            }
            var call_arena = std.heap.ArenaAllocator.init(gpa);
            defer call_arena.deinit();
            const called = std.Io.Timestamp.now(io, .awake);
            const reply = try session.call(call_arena.allocator(), "semidx_call_path", arguments);
            const duration = elapsedNs(io, called);
            const result = switch (reply) {
                .structured => |object| object,
                .failure => |text| {
                    std.debug.print("{s} failed: {s}\n", .{ request.label, text });
                    return error.RequestFailed;
                },
            };
            if (round >= warmups) try end_to_end.append(gpa, duration);
            var digest_buffer: [1024]u8 = undefined;
            var digest_writer = Writer.Hashing(std.crypto.hash.sha2.Sha256).init(&digest_buffer);
            try std.json.Stringify.value(std.json.Value{ .object = result }, .{}, &digest_writer.writer);
            try digest_writer.writer.flush();
            const digest = digest_writer.hasher.finalResult();
            if (round == 0) {
                first_digest = digest;
                outcome = try arena.dupe(u8, result.get("outcome").?.string);
                inspected = result.get("inspected_candidates").?.integer;
                if (result.get("path")) |path| hops = path.object.get("hops").?.integer;
                if (result.get("required_path_bytes")) |bytes| required = bytes.integer;
                if (result.get("next_step")) |step| next_step = try arena.dupe(u8, step.object.get("action").?.string);
            } else if (!std.mem.eql(u8, &first_digest, &digest)) consistent = false;
        }
        const rss_after = try currentRss();

        // The proof re-encoded from a result that carries it, against the
        // size the limited result reported.
        var independent_bytes: ?usize = null;
        if (request.verify_bytes) {
            var call_arena = std.heap.ArenaAllocator.init(gpa);
            defer call_arena.deinit();
            const full = try std.fmt.allocPrint(call_arena.allocator(), "{{\"from_entity_id\":{d},\"to_entity_id\":{d},\"snapshot_token\":\"{s}\",\"max_response_bytes\":2000000{s}}}", .{ from.id, to.id, from.token, if (request.max_hops) |h| try std.fmt.allocPrint(call_arena.allocator(), ",\"max_hops\":{d}", .{h}) else "" });
            const reply = try session.call(call_arena.allocator(), "semidx_call_path", full);
            if (reply == .structured) {
                if (reply.structured.get("path")) |path| {
                    independent_bytes = (try std.json.Stringify.valueAlloc(call_arena.allocator(), path, .{})).len;
                }
            }
        }

        try s.beginObject();
        try s.objectField("label");
        try s.write(request.label);
        try s.objectField("from");
        try s.write(request.from);
        try s.objectField("to");
        try s.write(request.to);
        try s.objectField("max_hops");
        try s.write(request.max_hops);
        try s.objectField("max_response_bytes");
        try s.write(request.max_response_bytes);
        try s.objectField("expected");
        try s.write(request.expected);
        try s.objectField("outcome");
        try s.write(outcome);
        try s.objectField("expected_hops");
        try s.write(request.expected_hops);
        const bytes_match = !request.verify_bytes or
            (if (required) |bytes| independent_bytes == std.math.cast(usize, bytes) and independent_bytes != null else false);
        try s.objectField("matches_expected");
        try s.write(std.mem.eql(u8, outcome, request.expected) and
            (request.expected_hops == null or request.expected_hops == hops) and bytes_match);
        try s.objectField("consistent_across_repetitions");
        try s.write(consistent);
        try s.objectField("inspected_candidates");
        try s.write(inspected);
        try s.objectField("hops");
        try s.write(hops);
        try s.objectField("required_path_bytes");
        try s.write(required);
        try s.objectField("independent_path_bytes");
        try s.write(independent_bytes);
        try s.objectField("next_step");
        try s.write(next_step);
        try s.objectField("rss_before_bytes");
        try s.write(rss_before);
        try s.objectField("rss_after_bytes");
        try s.write(rss_after);
        try writeTimings(&s, gpa, "traversal", traversal.items);
        try writeTimings(&s, gpa, "end_to_end", end_to_end.items);
        try s.endObject();
    }
    try s.endArray();
    try s.objectField("peak_rss_bytes");
    try s.write(try peakRss());
    try s.objectField("rss_at_end_bytes");
    try s.write(try currentRss());
    try s.endObject();
    try out.writeByte('\n');
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const out = &stdout.interface;
    var stderr_buffer: [1024]u8 = undefined;
    var stderr = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);
    const log = &stderr.interface;

    var arguments = init.minimal.args.iterate();
    defer arguments.deinit();
    _ = arguments.skip();
    const options = parseOptions(&arguments) catch |err| {
        try out.print("{s}\n{t}\n", .{ usage, err });
        try out.flush();
        return err;
    };
    switch (options.mode) {
        .synth => try synth(gpa, io, options, out),
        .probe => try probe(gpa, io, options, out, log),
        .select => try select(gpa, io, options, out, log),
        .replay => try replay(gpa, io, options, out, log),
    }
    try out.flush();
}
