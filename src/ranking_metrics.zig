//! Per-query arithmetic for the offline ranking evaluation in Plan 015.
const std = @import("std");

pub const Label = enum(u8) { irrelevant = 0, context = 1, answer = 2 };

/// Fraction of all answers retrieved in the prefix. Undefined without answers.
pub fn recallAt(order: []const Label, k: usize) ?f64 {
    var answers: usize = 0;
    var hits: usize = 0;
    for (order, 0..) |label, i| {
        if (label == .answer) {
            answers += 1;
            if (i < k) hits += 1;
        }
    }
    if (answers == 0) return null;
    return @as(f64, @floatFromInt(hits)) / @as(f64, @floatFromInt(answers));
}

/// Linear label gain, normalized against the best ordering of the same set.
pub fn ndcgAt(order: []const Label, k: usize) ?f64 {
    var answers: usize = 0;
    var useful: usize = 0;
    for (order) |label| {
        if (label == .answer) answers += 1;
        if (label != .irrelevant) useful += 1;
    }
    var actual: f64 = 0;
    var ideal: f64 = 0;
    for (order[0..@min(k, order.len)], 0..) |label, i| {
        const discount = @log2(@as(f64, @floatFromInt(i)) + 2);
        actual += @as(f64, @floatFromInt(@intFromEnum(label))) / discount;
        const ideal_label: Label = if (i < answers) .answer else if (i < useful) .context else .irrelevant;
        ideal += @as(f64, @floatFromInt(@intFromEnum(ideal_label))) / discount;
    }
    return if (ideal == 0) null else actual / ideal;
}

test "moving the sole answer from sixth to first crosses only the cutoff at five" {
    const late = [_]Label{ .irrelevant, .irrelevant, .irrelevant, .irrelevant, .irrelevant, .answer };
    var first = late;
    std.mem.swap(Label, &first[0], &first[5]);
    try std.testing.expectEqual(@as(f64, 0), ndcgAt(&late, 5).?);
    try std.testing.expectEqual(@as(f64, 1), ndcgAt(&first, 5).?);
    try std.testing.expectEqual(@as(f64, 1), recallAt(&late, 10).?);
    try std.testing.expectEqual(@as(f64, 1), recallAt(&first, 10).?);
}

test "context earns linear gain while recall counts only answers" {
    const order = [_]Label{ .context, .answer, .answer };
    // Actual gains [1, 2], ideal [2, 2]. Rank two is discounted by log2(3).
    try std.testing.expectApproxEqAbs(@as(f64, 0.6934264), ndcgAt(&order, 2).?, 1e-7);
    try std.testing.expectEqual(@as(f64, 0.5), recallAt(&order, 2).?);
    try std.testing.expectEqual(null, recallAt(&.{.context}, 10));
    try std.testing.expectEqual(null, ndcgAt(&.{.irrelevant}, 5));
}
