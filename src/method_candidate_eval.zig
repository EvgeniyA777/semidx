//! Developer-only evaluation command for
//! [Plan 030](../docs/plans/030_python_method_call_candidates.md): how many
//! same-name Python call sites a reader opens before the first real caller of a
//! method declaration.
//!
//! It is not a lane and not a conformance check. `zig build test`,
//! `zig build test-mcp`, `zig build dogfood` and `zig build preview-gate` do not
//! build it, and no test asserts against its output. The procedure is written
//! out in the [progress log](../docs/reports/030_python_method_call_candidates_progress.md)
//! so that it can be repeated without this program.
//!
//! Modes:
//!
//!   * `anchors` lists eligible method declarations in a fixed pseudo-random
//!     order, with the size of each one's name bucket.
//!   * `sites` prints the whole name bucket of one declaration, for labeling.
//!   * `run` replays a frozen, labeled query set and reports navigation effort.
//!
//! The lists `run` measures come from the `semidx_references` tool itself at its
//! default arguments, so its limit and its response budget cut them exactly as
//! they cut a client's answer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const semidx = @import("semidx");
const mcp = @import("semidx_mcp");

const model = semidx.model;

const usage =
    \\usage: semidx-method-eval anchors --root <dir> --corpus <name> --package <prefix>
    \\       semidx-method-eval sites   --root <dir> --path <file> --container <a.b> --name <method>
    \\       semidx-method-eval run     --root <dir> --queries <file.json>
    \\
;

const Mode = enum { anchors, sites, run };

const Options = struct {
    mode: Mode,
    root: []const u8 = "",
    corpus: []const u8 = "",
    package: []const u8 = "",
    path: []const u8 = "",
    container: []const u8 = "",
    name: []const u8 = "",
    queries: []const u8 = "",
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
    if (options.root.len == 0) return error.MissingRoot;
    return options;
}

/// Where one call is written. The end is part of the key because `a.m().m()`
/// holds two calls that start at the same byte.
const Site = struct {
    path: []const u8,
    line: u32,
    start_byte: u32,
    end_byte: u32,

    fn eql(a: Site, b: Site) bool {
        return a.start_byte == b.start_byte and a.end_byte == b.end_byte and std.mem.eql(u8, a.path, b.path);
    }
};

const Label = enum { reachable, refuted, unknown };

const LabeledSite = struct {
    path: []const u8,
    line: u32,
    start_byte: u32,
    end_byte: u32,
    label: Label,
    why: []const u8 = "",
};

const Stratum = enum { frequent, less_frequent };
const Role = enum { positive, control };

const Anchor = struct {
    id: []const u8,
    path: []const u8,
    container: []const u8,
    name: []const u8,
    line: u32,
    stratum: Stratum,
    role: Role,
    sites: []const LabeledSite,
    /// Confirmed callers the name bucket does not hold, with where they are.
    outside: []const struct { path: []const u8, line: u32, why: []const u8 } = &.{},
};

const Queries = struct {
    schema: []const u8,
    corpus: []const u8,
    repository: []const u8,
    revision: []const u8,
    package: []const u8,
    anchors: []const Anchor,
};

const Corpus = struct {
    arena: Allocator,
    snapshot: *const semidx.Snapshot,

    fn siteOf(self: Corpus, assertion: model.Assertion) ?Site {
        const evidence = assertion.evidence orelse return null;
        const view = self.snapshot.unit(evidence.unit) orelse return null;
        return .{
            .path = view.path,
            .line = evidence.range.start_row + 1,
            .start_byte = evidence.range.start_byte,
            .end_byte = evidence.range.end_byte,
        };
    }

    fn containerOf(self: Corpus, entity: model.Entity) ![]const u8 {
        return std.mem.join(self.arena, ".", entity.identity.container_path);
    }

    fn pathOf(self: Corpus, entity: model.Entity) ?[]const u8 {
        const evidence = entity.evidence orelse return null;
        const view = self.snapshot.unit(evidence.unit) orelse return null;
        return view.path;
    }

    /// Every unresolved claim that wrote `name` in Python, in the order
    /// `semidx_references` walks them.
    fn bucket(self: Corpus, name: []const u8) ![]const model.Assertion {
        var out: std.ArrayList(model.Assertion) = .empty;
        var found = self.snapshot.relationships(.{ .designator = name, .reference_query = true, .freshness = .current });
        while (found.next()) |assertion| {
            const relationship = assertion.relationship().?;
            if (relationship.target != .designator) continue;
            const writer = self.snapshot.entityById(relationship.source) orelse continue;
            if (writer.identity.language != .python) continue;
            try out.append(self.arena, assertion);
        }
        return out.items;
    }

    /// What `semidx_references` returns for one entity at its default arguments.
    fn mentions(self: Corpus, entity: model.EntityId) !struct { listed: []const model.AssertionId, total: usize } {
        var map: std.json.ObjectMap = .empty;
        try map.put(self.arena, "entity_id", .{ .integer = @backingInt(entity) });
        var body: std.Io.Writer.Allocating = .init(self.arena);
        var stringify: std.json.Stringify = .{ .writer = &body.writer };
        var ctx: mcp.tools.Context = .{ .arena = self.arena, .snapshot = self.snapshot, .evidence_text = false };
        try mcp.tools.references(&ctx, &stringify, map);
        const result = try std.json.parseFromSliceLeaky(struct {
            unresolved_mentions: []const struct { assertion_id: u32 },
            unresolved_mentions_total: usize,
        }, self.arena, body.written(), .{ .ignore_unknown_fields = true });
        const listed = try self.arena.alloc(model.AssertionId, result.unresolved_mentions.len);
        for (result.unresolved_mentions, listed) |mention, *id| id.* = @fromBackingInt(@intCast(mention.assertion_id));
        return .{ .listed = listed, .total = result.unresolved_mentions_total };
    }

    fn assertionById(self: Corpus, id: model.AssertionId) ?model.Assertion {
        for (self.snapshot.assertions) |assertion| {
            if (assertion.id == id) return assertion;
        }
        return null;
    }

    fn method(self: Corpus, path: []const u8, container: []const u8, name: []const u8, line: ?u32) !?model.Entity {
        var found = self.snapshot.entitiesMatching(.{ .kind = .definition, .name = name, .path = path, .language = .python });
        while (found.next()) |entity| {
            if (!std.mem.eql(u8, try self.containerOf(entity), container)) continue;
            if (line) |wanted| if (entity.evidence.?.range.start_row + 1 != wanted) continue;
            return entity;
        }
        return null;
    }
};

const Candidate = struct {
    key: [64]u8,
    path: []const u8,
    container: []const u8,
    name: []const u8,
    line: u32,
    bucket: usize,

    fn less(_: void, a: Candidate, b: Candidate) bool {
        return std.mem.order(u8, &a.key, &b.key) == .lt;
    }
};

/// Method declarations under `package`, in the order of
/// SHA-256("plan-030:<corpus>:<path>:<container>:<name>"), one per written name.
/// Dunder and class-private names are left out, as are names written by fewer
/// than two unresolved claims.
fn anchors(corpus: Corpus, options: Options, out: *std.Io.Writer) !void {
    var list: std.ArrayList(Candidate) = .empty;
    var found = corpus.snapshot.entitiesMatching(.{ .kind = .definition, .language = .python });
    while (found.next()) |entity| {
        const name = entity.identity.name orelse continue;
        if (entity.identity.container_path.len == 0) continue;
        if (!std.mem.eql(u8, entity.identity.role, "method")) continue;
        if (std.mem.startsWith(u8, name, "__")) continue;
        const path = corpus.pathOf(entity) orelse continue;
        if (!std.mem.startsWith(u8, path, options.package)) continue;
        const container = try corpus.containerOf(entity);
        const size = (try corpus.bucket(name)).len;
        if (size < 2) continue;
        const text = try std.fmt.allocPrint(corpus.arena, "plan-030:{s}:{s}:{s}:{s}", .{ options.corpus, path, container, name });
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(text, &digest, .{});
        try list.append(corpus.arena, .{
            .key = std.fmt.bytesToHex(digest, .lower),
            .path = path,
            .container = container,
            .name = name,
            .line = entity.evidence.?.range.start_row + 1,
            .bucket = size,
        });
    }
    std.mem.sort(Candidate, list.items, {}, Candidate.less);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (list.items) |candidate| {
        if ((try seen.getOrPut(corpus.arena, candidate.name)).found_existing) continue;
        const stratum: Stratum = if (candidate.bucket >= 10) .frequent else .less_frequent;
        try out.print("{s}\t{s}\t{d}\t{s}:{d}\t{s}\t{s}\n", .{ candidate.key[0..12], @tagName(stratum), candidate.bucket, candidate.path, candidate.line, candidate.container, candidate.name });
    }
}

fn sites(corpus: Corpus, options: Options, out: *std.Io.Writer) !void {
    _ = try corpus.method(options.path, options.container, options.name, null) orelse return error.NoSuchMethod;
    for (try corpus.bucket(options.name)) |assertion| {
        const site = corpus.siteOf(assertion) orelse continue;
        const relationship = assertion.relationship().?;
        const text = assertion.evidence.?.text;
        const first = text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
        try out.print("{s}\t{d}\t{d}\t{d}\t{s}\t{s}\n", .{ site.path, site.line, site.start_byte, site.end_byte, @tagName(relationship.kind), first });
    }
}

/// The one-based rank of the first reachable site, or one past the list when it
/// holds none.
fn cost(corpus: Corpus, anchor: Anchor, order: []const model.AssertionId) !usize {
    for (order, 1..) |id, rank| {
        const site = corpus.siteOf(corpus.assertionById(id).?) orelse continue;
        if (labelOf(anchor, site) == .reachable) return rank;
    }
    return order.len + 1;
}

fn labelOf(anchor: Anchor, site: Site) ?Label {
    for (anchor.sites) |labeled| {
        const at: Site = .{ .path = labeled.path, .line = labeled.line, .start_byte = labeled.start_byte, .end_byte = labeled.end_byte };
        if (at.eql(site)) return labeled.label;
    }
    return null;
}

fn median(values: []f64) f64 {
    if (values.len == 0) return 0;
    std.mem.sort(f64, values, {}, std.sort.asc(f64));
    const middle = values.len / 2;
    return if (values.len % 2 == 1) values[middle] else (values[middle - 1] + values[middle]) / 2;
}

fn run(corpus: Corpus, options: Options, io: std.Io, out: *std.Io.Writer) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, options.queries, corpus.arena, .limited(16 * 1024 * 1024));
    const queries = try std.json.parseFromSliceLeaky(Queries, corpus.arena, bytes, .{});
    try out.print("corpus {s} {s}\n", .{ queries.corpus, queries.revision });
    try out.print("id\tstratum\trole\tbucket\tlisted\treachable_in_bucket\treachable_listed\treachable_outside\tbaseline_cost\tbest_cost\n", .{});
    var costs: [std.enums.values(Stratum).len]std.ArrayList(f64) = @splat(.empty);
    var ceilings: std.ArrayList(f64) = .empty;
    for (queries.anchors) |anchor| {
        const entity = try corpus.method(anchor.path, anchor.container, anchor.name, anchor.line) orelse {
            try out.print("{s}\tMISSING\n", .{anchor.id});
            return error.NoSuchMethod;
        };
        const bucket = try corpus.bucket(anchor.name);
        // A label for every site in the bucket, and no label for anything else:
        // a frozen query set that no longer fits its source must not be scored.
        if (bucket.len != anchor.sites.len) return error.LabelsDoNotMatchBucket;
        var reachable: usize = 0;
        for (bucket) |assertion| {
            const label = labelOf(anchor, corpus.siteOf(assertion).?) orelse return error.LabelsDoNotMatchBucket;
            if (label == .reachable) reachable += 1;
        }
        const result = try corpus.mentions(entity.id);
        if (result.total != bucket.len) return error.MentionsDoNotMatchBucket;
        var reachable_listed: usize = 0;
        for (result.listed) |id| {
            if (labelOf(anchor, corpus.siteOf(corpus.assertionById(id).?).?) == .reachable) reachable_listed += 1;
        }
        const baseline = try cost(corpus, anchor, result.listed);
        // What a shortlist that named only confirmed callers would cost: the
        // most any candidate producer can improve this query.
        const best: usize = if (reachable > 0) 1 else baseline;
        if (anchor.role == .positive) {
            try costs[@backingInt(anchor.stratum)].append(corpus.arena, @floatFromInt(baseline));
            try ceilings.append(corpus.arena, 1 - @as(f64, @floatFromInt(best)) / @as(f64, @floatFromInt(baseline)));
        }
        try out.print("{s}\t{s}\t{s}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\n", .{ anchor.id, @tagName(anchor.stratum), @tagName(anchor.role), bucket.len, result.listed.len, reachable, reachable_listed, anchor.outside.len, baseline, best });
    }
    for (std.enums.values(Stratum)) |stratum| {
        const values = costs[@backingInt(stratum)].items;
        try out.print("median baseline cost, {s}: {d:.1} over {d} positive anchors\n", .{ @tagName(stratum), median(values), values.len });
    }
    try out.print("median reduction a perfect shortlist could reach: {d:.1}%\n", .{100 * median(ceilings.items)});
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buffer: [4096]u8 = undefined;
    // Streaming, because a positional writer would overwrite what an earlier
    // command wrote to the same redirected file.
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const out = &stdout.interface;

    var arguments = init.minimal.args.iterate();
    defer arguments.deinit();
    _ = arguments.skip();
    const options = parseOptions(&arguments) catch |err| {
        try out.print("{s}\n{t}\n", .{ usage, err });
        try out.flush();
        return err;
    };

    var index = try semidx.Index.init(gpa, options.root);
    defer index.deinit();
    var found = try semidx.source.discovery.scan(gpa, io, options.root, .{});
    defer found.deinit();
    _ = try index.applyScan(found);
    var snapshot = try index.publish();
    defer snapshot.deinit();

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const corpus: Corpus = .{ .arena = arena.allocator(), .snapshot = &snapshot };
    switch (options.mode) {
        .anchors => try anchors(corpus, options, out),
        .sites => try sites(corpus, options, out),
        .run => try run(corpus, options, io, out),
    }
    try out.flush();
}
