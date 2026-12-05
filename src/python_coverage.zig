//! Python semantic coverage classifier ([ADR 026](../docs/adr/026_python_type_checking_generics_stubs_and_coverage.md)).
//!
//! Classifies every `frontend.python` `CALLS` and `REFERENCES` assertion in a
//! published `Snapshot` into structured buckets so regressions on real Python
//! repositories can be measured quantitatively.

const std = @import("std");
const core = @import("semidx_core");
const frontends = @import("semidx_frontends");

pub const Bucket = enum {
    fact,
    ambiguous,
    open_hierarchy,
    external_or_builtin,
    dynamic_or_shadowed,
    other_unresolved,
};

pub const Summary = struct {
    calls_total: usize = 0,
    calls_fact: usize = 0,
    refs_total: usize = 0,
    refs_fact: usize = 0,
    buckets: [@typeInfo(Bucket).@"enum".field_names.len]usize = @splat(0),

    pub fn count(self: Summary, bucket: Bucket) usize {
        return self.buckets[@backingInt(bucket)];
    }

    pub fn total(self: Summary) usize {
        return self.calls_total + self.refs_total;
    }

    pub fn totalFacts(self: Summary) usize {
        return self.calls_fact + self.refs_fact;
    }

    pub fn resolvedRatio(self: Summary) f64 {
        const t = self.total();
        if (t == 0) return 1.0;
        return @as(f64, @floatFromInt(self.totalFacts())) / @as(f64, @floatFromInt(t));
    }
};

pub fn classifyExplanation(explanation: []const u8) Bucket {
    if (std.mem.indexOf(u8, explanation, "ambiguous") != null or
        std.mem.indexOf(u8, explanation, "more than once") != null or
        std.mem.indexOf(u8, explanation, "more than one") != null)
    {
        return .ambiguous;
    }
    if (std.mem.indexOf(u8, explanation, "hierarchy") != null or
        std.mem.indexOf(u8, explanation, "C3 method resolution order") != null or
        std.mem.indexOf(u8, explanation, "MRO") != null)
    {
        return .open_hierarchy;
    }
    if (std.mem.indexOf(u8, explanation, "not indexed in scope") != null or
        std.mem.indexOf(u8, explanation, "may be a builtin") != null or
        std.mem.indexOf(u8, explanation, "not bound at module level") != null)
    {
        return .external_or_builtin;
    }
    if (std.mem.indexOf(u8, explanation, "dynamic dispatch") != null or
        std.mem.indexOf(u8, explanation, "import *") != null or
        std.mem.indexOf(u8, explanation, "Unicode normalization") != null or
        std.mem.indexOf(u8, explanation, "__all__") != null or
        std.mem.indexOf(u8, explanation, "TYPE_CHECKING") != null or
        std.mem.indexOf(u8, explanation, "rebound") != null or
        std.mem.indexOf(u8, explanation, "decorated") != null or
        std.mem.indexOf(u8, explanation, "decorator") != null or
        std.mem.indexOf(u8, explanation, "shadowed") != null or
        std.mem.indexOf(u8, explanation, "binding in the enclosing definition") != null)
    {
        return .dynamic_or_shadowed;
    }
    return .other_unresolved;
}

pub fn summarize(snapshot: *const core.Snapshot) Summary {
    var out: Summary = .{};
    const producer = frontends.python.capabilities.producer.name;
    for (snapshot.assertions) |assertion| {
        if (!std.mem.eql(u8, assertion.producer.name, producer)) continue;
        if (assertion.claim != .relationship) continue;
        const kind = assertion.claim.relationship.kind;
        if (kind != .calls and kind != .references) continue;

        if (kind == .calls) out.calls_total += 1 else out.refs_total += 1;
        switch (assertion.resolution) {
            .fact => {
                if (kind == .calls) out.calls_fact += 1 else out.refs_fact += 1;
                out.buckets[@backingInt(Bucket.fact)] += 1;
            },
            .unresolved => |u| {
                const b = classifyExplanation(u.explanation);
                out.buckets[@backingInt(b)] += 1;
            },
            else => {
                out.buckets[@backingInt(Bucket.other_unresolved)] += 1;
            },
        }
    }
    return out;
}

const testing = std.testing;

test "python_coverage classifies resolved facts and unresolved buckets" {
    var analyzer = frontends.Analyzer.init(testing.allocator, null);
    defer analyzer.deinit();
    var graph = try core.Graph.init(testing.allocator, "fixtures");
    defer graph.deinit();

    const u = try graph.addSourceUnit("cov.py", .python,
        \\def helper():
        \\    pass
        \\def main():
        \\    helper()
        \\    print("hi")
        \\
    );
    _ = try analyzer.indexUnit(&graph, u);

    var snap = try graph.publish();
    defer snap.deinit();
    const s = summarize(&snap);
    try testing.expectEqual(@as(usize, 2), s.calls_total);
    try testing.expectEqual(@as(usize, 1), s.calls_fact);
    try testing.expectEqual(@as(usize, 1), s.count(.fact));
    try testing.expectEqual(@as(usize, 1), s.count(.external_or_builtin));
}
