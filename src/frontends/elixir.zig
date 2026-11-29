//! Elixir frontend.
//!
//! A minimal slice ([ADR 016](../../docs/adr/016_add_minimal_elixir_frontend.md)):
//! modules (`defmodule`), clause runs of functions (`def`/`defp`) and macros
//! (`defmacro`/`defmacrop`) with `name/arity` signatures, containment via
//! `DEFINES`, and Elixir-specific labels in the `elixir` extension namespace.
//! Everything outside the slice is reported as an unsupported construct rather
//! than approximated.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .elixir;

pub const version = std.fmt.comptimePrint("plan-019+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .elixir,
    .producer = .{ .name = "frontend.elixir", .version = version },
    .entity_roles = &.{ "defmodule", "function", "macro" },
    .relationship_kinds = &.{.defines},
    .coverage_note = "`defmodule` calls with an alias head at top level or " ++
        "directly inside another covered module, and consecutive clause runs " ++
        "of `def`, `defp`, `defmacro`, and `defmacrop` with identifier heads " ++
        "directly inside a covered module; clause bodies are not analyzed for " ++
        "calls yet, and every other form is unsupported",
};

const max_reported_kinds: usize = 16;

const Placement = enum { top_level, module_body };

const Uncovered = struct {
    const Entry = struct { kind: []const u8, placement: Placement, count: u32 };

    entries: [max_reported_kinds]Entry = undefined,
    len: usize = 0,
    overflow: u32 = 0,

    fn note(self: *Uncovered, kind: []const u8, placement: Placement) void {
        for (self.entries[0..self.len]) |*entry| {
            if (entry.placement == placement and std.mem.eql(u8, entry.kind, kind)) {
                entry.count += 1;
                return;
            }
        }
        if (self.len == max_reported_kinds) {
            self.overflow += 1;
            return;
        }
        self.entries[self.len] = .{ .kind = kind, .placement = placement, .count = 1 };
        self.len += 1;
    }

    fn report(self: *const Uncovered, builder: *contract.BatchBuilder) !void {
        for (self.entries[0..self.len]) |entry| {
            try builder.addDiagnostic(.unsupported_construct, switch (entry.placement) {
                .top_level => try builder.print(
                    "{d} top-level `{s}` outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .module_body => try builder.print(
                    "{d} module-body `{s}` outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
            });
        }
        if (self.overflow > 0) {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "{d} further constructs of other kinds outside this frontend's coverage",
                .{self.overflow},
            ));
        }
    }
};

const Construct = enum {
    def,
    defp,
    defmacro,
    defmacrop,

    fn fromName(name: []const u8) ?Construct {
        if (std.mem.eql(u8, name, "def")) return .def;
        if (std.mem.eql(u8, name, "defp")) return .defp;
        if (std.mem.eql(u8, name, "defmacro")) return .defmacro;
        if (std.mem.eql(u8, name, "defmacrop")) return .defmacrop;
        return null;
    }

    fn tag(self: Construct) []const u8 {
        return @tagName(self);
    }

    fn role(self: Construct) []const u8 {
        return switch (self) {
            .def, .defp => "function",
            .defmacro, .defmacrop => "macro",
        };
    }
};

const ParsedModule = struct {
    written_alias: []const u8,
    body_kind: union(enum) {
        do_block: ts.Node,
        expr: ts.Node,
    },
};

const ParsedClause = struct {
    construct: Construct,
    name: []const u8,
    arity: u32,
    min_arity: u32,
    node: ts.Node,
};

const ClauseRun = struct {
    construct: Construct,
    name: []const u8,
    arity: u32,
    min_arity: u32,
    first_node: ts.Node,
    last_node: ts.Node,
    split_or_conflict: bool = false,
};

const AnalyzeState = struct {
    builder: *contract.BatchBuilder,
    source: []const u8,
    scope: model.Scope,
    uncovered: Uncovered = .{},
    definitions: usize = 0,
    callable_runs: usize = 0,
};

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
) !void {
    const source = input.unit.bytes;
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(
            .analysis_failed,
            "the source unit does not parse cleanly, so no Elixir assertions were derived from it",
        );
        return;
    }

    var state: AnalyzeState = .{
        .builder = builder,
        .source = source,
        .scope = .{ .unit = input.unit.id },
    };

    // An earlier top-level `alias`, `require ... as:`, `use`, or other macro
    // call may have aliased the first segment of a later top-level `defmodule`.
    var top_level_alias_tainted = false;
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node)) continue;
        if (parseModule(node, source)) |parsed| {
            const established = establishModuleName(parsed.written_alias, false, null, top_level_alias_tainted, builder) catch |err| return err;
            try analyzeModule(
                &state,
                node,
                parsed,
                .unit_container,
                &.{},
                established,
            );
            continue;
        }
        state.uncovered.note(uncoveredKind(node, source), .top_level);
        if (mayAliasTopLevel(node, source)) top_level_alias_tainted = true;
    }

    try state.uncovered.report(builder);
    if (state.callable_runs > 0) {
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "{d} function and macro bodies were not analyzed for calls",
            .{state.callable_runs},
        ));
    }
    if (state.definitions == 0) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no covered Elixir module",
        );
    }
}

fn analyzeModule(
    state: *AnalyzeState,
    module_node: ts.Node,
    parsed: ParsedModule,
    parent_target: contract.LocalRef,
    parent_path: []const []const u8,
    established_name: ?[]const u8,
) Allocator.Error!void {
    const builder = state.builder;
    const written = try builder.dupe(parsed.written_alias);

    var labels_buf: [2]model.ExtensionLabel = undefined;
    var label_count: usize = 0;
    labels_buf[label_count] = .{ .key = "elixir.construct", .value = "defmodule" };
    label_count += 1;
    if (established_name) |full| {
        labels_buf[label_count] = .{ .key = "elixir.module", .value = try builder.dupe(full) };
        label_count += 1;
    }

    const module_index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = state.scope,
            .language = .elixir,
            .role = "defmodule",
            .name = written,
            .signature = null,
            .container_path = parent_path,
        },
        .evidence = evidenceOf(builder, module_node.range(), written),
        .extension = .{
            .namespace = "elixir",
            .labels = try builder.labels(labels_buf[0..label_count]),
        },
        .resolution = .{ .fact = .{
            .method = if (parent_path.len == 0)
                "`defmodule` call directly at the top level of the analyzed source unit"
            else
                "`defmodule` call directly in the `do` block of a covered Elixir module",
        } },
    });
    try builder.addRelationship(.{
        .kind = .defines,
        .source = parent_target,
        .target = .{ .local = module_index },
        .evidence = evidenceOf(builder, module_node.range(), written),
        .resolution = .{ .fact = .{
            .method = if (parent_path.len == 0)
                "declared directly at the top level of this source unit"
            else
                "declared directly in the `do` block of this Elixir module",
        } },
    });
    state.definitions += 1;

    // Build container_path for direct children of this module.
    const child_path_buf = try builder.gpa.alloc([]const u8, parent_path.len + 1);
    defer builder.gpa.free(child_path_buf);
    @memcpy(child_path_buf[0..parent_path.len], parent_path);
    child_path_buf[parent_path.len] = written;
    const child_path = try builder.dupeSlice(child_path_buf);

    var runs: std.ArrayList(ClauseRun) = .empty;
    defer runs.deinit(builder.gpa);
    var active_run: ?usize = null;

    switch (parsed.body_kind) {
        .do_block => |block| {
            var forms = block.namedChildren();
            while (forms.next()) |form| {
                try processModuleForm(state, form, module_index, child_path, established_name, &runs, &active_run);
            }
        },
        .expr => |expr| {
            if (std.mem.eql(u8, expr.kind(), "block")) {
                var forms = expr.namedChildren();
                while (forms.next()) |form| {
                    try processModuleForm(state, form, module_index, child_path, established_name, &runs, &active_run);
                }
            } else {
                try processModuleForm(state, expr, module_index, child_path, established_name, &runs, &active_run);
            }
        },
    }

    for (runs.items) |run| {
        const name = try builder.dupe(run.name);
        const signature = try builder.print("{s}/{d}", .{ name, run.arity });

        var run_labels: [3]model.ExtensionLabel = undefined;
        var run_label_count: usize = 0;
        run_labels[run_label_count] = .{ .key = "elixir.construct", .value = run.construct.tag() };
        run_label_count += 1;
        if (established_name) |full| {
            run_labels[run_label_count] = .{ .key = "elixir.module", .value = try builder.dupe(full) };
            run_label_count += 1;
        }
        if (run.min_arity < run.arity) {
            run_labels[run_label_count] = .{
                .key = "elixir.min_arity",
                .value = try builder.print("{d}", .{run.min_arity}),
            };
            run_label_count += 1;
        }

        const span = spanRange(run.first_node.range(), run.last_node.range());
        const entity_index = try builder.addEntity(.{
            .kind = .definition,
            .identity = .{
                .scope = state.scope,
                .language = .elixir,
                .role = run.construct.role(),
                .name = name,
                .signature = signature,
                .container_path = child_path,
            },
            .evidence = evidenceOf(builder, span, name),
            .extension = .{
                .namespace = "elixir",
                .labels = try builder.labels(run_labels[0..run_label_count]),
            },
            .resolution = .{ .fact = .{
                .method = "covered clause run directly in the `do` block of a covered Elixir module",
            } },
        });
        try builder.addRelationship(.{
            .kind = .defines,
            .source = .{ .entity = module_index },
            .target = .{ .local = entity_index },
            .evidence = evidenceOf(builder, span, name),
            .resolution = .{ .fact = .{
                .method = "declared directly in the `do` block of this Elixir module",
            } },
        });
        state.definitions += 1;
        state.callable_runs += 1;
    }
}

fn processModuleForm(
    state: *AnalyzeState,
    form: ts.Node,
    module_index: u32,
    child_path: []const []const u8,
    established_name: ?[]const u8,
    runs: *std.ArrayList(ClauseRun),
    active_run: *?usize,
) Allocator.Error!void {
    if (isComment(form)) return;

    // Module attributes do not break a clause run. Documentation attributes
    // (`@moduledoc`, `@doc`, `@typedoc`) are skipped silently; others are
    // reported as unsupported constructs.
    if (moduleAttributeName(form, state.source)) |attr_name| {
        if (!isDocAttribute(attr_name)) {
            state.uncovered.note("module_attribute", .module_body);
        }
        return;
    }

    if (parseModule(form, state.source)) |nested| {
        active_run.* = null;
        const nested_established = try establishModuleName(
            nested.written_alias,
            true,
            established_name,
            false,
            state.builder,
        );
        try analyzeModule(
            state,
            form,
            nested,
            .{ .entity = module_index },
            child_path,
            nested_established,
        );
        return;
    }

    if (parseClause(form, state.source)) |clause| {
        if (active_run.*) |idx| {
            const current = &runs.items[idx];
            if (current.construct == clause.construct and
                current.arity == clause.arity and
                std.mem.eql(u8, current.name, clause.name))
            {
                current.last_node = clause.node;
                if (clause.min_arity < current.min_arity) current.min_arity = clause.min_arity;
                return;
            }
        }

        // Not continuing the immediately preceding run: check whether this
        // name and arity already appeared earlier in the module.
        for (runs.items) |*existing| {
            if (existing.arity == clause.arity and std.mem.eql(u8, existing.name, clause.name)) {
                existing.split_or_conflict = true;
                active_run.* = null;
                try state.builder.addDiagnostic(.unsupported_construct, try state.builder.print(
                    "split or conflicting `{s}` clause for `{s}/{d}` after an earlier run",
                    .{ clause.construct.tag(), clause.name, clause.arity },
                ));
                return;
            }
        }

        try runs.append(state.builder.gpa, .{
            .construct = clause.construct,
            .name = clause.name,
            .arity = clause.arity,
            .min_arity = clause.min_arity,
            .first_node = clause.node,
            .last_node = clause.node,
        });
        active_run.* = runs.items.len - 1;
        return;
    }

    active_run.* = null;
    state.uncovered.note(uncoveredKind(form, state.source), .module_body);
}

fn establishModuleName(
    written_alias: []const u8,
    is_nested: bool,
    parent_established: ?[]const u8,
    top_level_alias_tainted: bool,
    builder: *contract.BatchBuilder,
) !?[]const u8 {
    if (std.mem.startsWith(u8, written_alias, "Elixir.") and written_alias.len > "Elixir.".len) {
        return written_alias["Elixir.".len..];
    }
    if (is_nested) {
        const parent = parent_established orelse return null;
        return try builder.print("{s}.{s}", .{ parent, written_alias });
    }
    if (top_level_alias_tainted) return null;
    return written_alias;
}

/// Top-level forms before a module that may bind an alias for its first
/// segment (`alias`, `require ... as:`, `use`, or any other macro call).
fn mayAliasTopLevel(node: ts.Node, source: []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "call")) return false;
    const target = node.childByFieldName("target") orelse return true;
    if (std.mem.eql(u8, target.kind(), "identifier")) {
        // `import` never defines an alias.
        if (std.mem.eql(u8, target.text(source), "import")) return false;
    }
    return true;
}

fn parseModule(node: ts.Node, source: []const u8) ?ParsedModule {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    if (!std.mem.eql(u8, target.text(source), "defmodule")) return null;

    const arguments = findChildOfKind(node, "arguments") orelse return null;
    const do_block = findChildOfKind(node, "do_block");

    if (do_block) |block| {
        if (countNonCommentChildren(arguments) != 1) return null;
        const alias_node = firstNonCommentChild(arguments) orelse return null;
        if (!std.mem.eql(u8, alias_node.kind(), "alias")) return null;
        if (hasExtraBlockSectionsOrStab(block)) return null;
        return .{
            .written_alias = alias_node.text(source),
            .body_kind = .{ .do_block = block },
        };
    }

    // `defmodule Foo, do: ...`
    if (countNonCommentChildren(arguments) != 2) return null;
    const alias_node = nthNonCommentChild(arguments, 0) orelse return null;
    const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
    if (!std.mem.eql(u8, alias_node.kind(), "alias")) return null;
    if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;
    const do_value = singleDoKeywordValue(kw_node, source) orelse return null;
    return .{
        .written_alias = alias_node.text(source),
        .body_kind = .{ .expr = do_value },
    };
}

fn parseClause(node: ts.Node, source: []const u8) ?ParsedClause {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    const construct = Construct.fromName(target.text(source)) orelse return null;

    const arguments = findChildOfKind(node, "arguments") orelse return null;
    const do_block = findChildOfKind(node, "do_block");
    const arg_count = countNonCommentChildren(arguments);

    var head_expr: ts.Node = undefined;
    if (do_block != null) {
        if (arg_count != 1) return null;
        head_expr = firstNonCommentChild(arguments) orelse return null;
    } else if (arg_count == 1) {
        // Bodiless head declaring defaults (or zero-arity head).
        head_expr = firstNonCommentChild(arguments) orelse return null;
    } else if (arg_count == 2) {
        head_expr = nthNonCommentChild(arguments, 0) orelse return null;
        const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
        if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;
        if (!hasDoKeyword(kw_node, source)) return null;
    } else {
        return null;
    }

    // Strip optional `when` guard.
    var head_core = head_expr;
    if (isBinaryOp(head_expr, source, "when")) {
        head_core = head_expr.childByFieldName("left") orelse return null;
    }

    const core_kind = head_core.kind();
    if (std.mem.eql(u8, core_kind, "identifier")) {
        const name = head_core.text(source);
        if (std.mem.eql(u8, name, "unquote")) return null;
        return .{
            .construct = construct,
            .name = name,
            .arity = 0,
            .min_arity = 0,
            .node = node,
        };
    }

    if (std.mem.eql(u8, core_kind, "call")) {
        if (findChildOfKind(head_core, "do_block") != null) return null;
        const head_target = head_core.childByFieldName("target") orelse return null;
        if (!std.mem.eql(u8, head_target.kind(), "identifier")) return null;
        const name = head_target.text(source);
        if (std.mem.eql(u8, name, "unquote")) return null;
        const head_args = findChildOfKind(head_core, "arguments") orelse return null;

        var arity: u32 = 0;
        var defaults: u32 = 0;
        var iter = head_args.namedChildren();
        while (iter.next()) |param| {
            if (isComment(param)) continue;
            // Trailing keyword list inside a head call is not a valid clause head.
            if (std.mem.eql(u8, param.kind(), "keywords")) return null;
            arity += 1;
            if (isBinaryOp(param, source, "\\\\")) defaults += 1;
        }
        return .{
            .construct = construct,
            .name = name,
            .arity = arity,
            .min_arity = arity - defaults,
            .node = node,
        };
    }

    return null;
}

fn hasExtraBlockSectionsOrStab(block: ts.Node) bool {
    var iter = block.namedChildren();
    while (iter.next()) |child| {
        const k = child.kind();
        if (std.mem.eql(u8, k, "after_block") or
            std.mem.eql(u8, k, "rescue_block") or
            std.mem.eql(u8, k, "catch_block") or
            std.mem.eql(u8, k, "else_block") or
            std.mem.eql(u8, k, "stab_clause"))
        {
            return true;
        }
    }
    return false;
}

fn singleDoKeywordValue(keywords: ts.Node, source: []const u8) ?ts.Node {
    if (countNonCommentChildren(keywords) != 1) return null;
    const pair = firstNonCommentChild(keywords) orelse return null;
    if (!std.mem.eql(u8, pair.kind(), "pair")) return null;
    if (!isKeywordNamed(pair, source, "do")) return null;
    return pair.childByFieldName("value");
}

fn hasDoKeyword(keywords: ts.Node, source: []const u8) bool {
    var iter = keywords.namedChildren();
    while (iter.next()) |child| {
        if (isComment(child)) continue;
        if (std.mem.eql(u8, child.kind(), "pair") and isKeywordNamed(child, source, "do")) return true;
    }
    return false;
}

fn isKeywordNamed(pair: ts.Node, source: []const u8, name: []const u8) bool {
    const key = pair.childByFieldName("key") orelse return false;
    if (!std.mem.eql(u8, key.kind(), "keyword")) return false;
    const trimmed = std.mem.trimEnd(u8, key.text(source), " \t\r\n");
    if (trimmed.len != name.len + 1 or trimmed[trimmed.len - 1] != ':') return false;
    return std.mem.eql(u8, trimmed[0..name.len], name);
}

fn isBinaryOp(node: ts.Node, source: []const u8, op: []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "binary_operator")) return false;
    const operator = node.childByFieldName("operator") orelse return false;
    return std.mem.eql(u8, operator.text(source), op);
}

fn moduleAttributeName(node: ts.Node, source: []const u8) ?[]const u8 {
    if (!std.mem.eql(u8, node.kind(), "unary_operator")) return null;
    const operator = node.childByFieldName("operator") orelse return null;
    if (!std.mem.eql(u8, operator.text(source), "@")) return null;
    const operand = node.childByFieldName("operand") orelse return "";
    if (std.mem.eql(u8, operand.kind(), "identifier")) return operand.text(source);
    if (std.mem.eql(u8, operand.kind(), "call")) {
        const target = operand.childByFieldName("target") orelse return "";
        if (std.mem.eql(u8, target.kind(), "identifier")) return target.text(source);
    }
    return "";
}

fn isDocAttribute(name: []const u8) bool {
    return std.mem.eql(u8, name, "moduledoc") or
        std.mem.eql(u8, name, "doc") or
        std.mem.eql(u8, name, "typedoc");
}

fn uncoveredKind(node: ts.Node, source: []const u8) []const u8 {
    if (moduleAttributeName(node, source) != null) return "module_attribute";
    if (std.mem.eql(u8, node.kind(), "call")) {
        if (node.childByFieldName("target")) |target| {
            if (std.mem.eql(u8, target.kind(), "identifier")) return target.text(source);
        }
    }
    return node.kind();
}

fn isComment(node: ts.Node) bool {
    return std.mem.eql(u8, node.kind(), "comment");
}

fn findChildOfKind(parent: ts.Node, kind: []const u8) ?ts.Node {
    var iter = parent.namedChildren();
    while (iter.next()) |child| {
        if (std.mem.eql(u8, child.kind(), kind)) return child;
    }
    return null;
}

fn countNonCommentChildren(parent: ts.Node) u32 {
    var count: u32 = 0;
    var iter = parent.namedChildren();
    while (iter.next()) |child| {
        if (!isComment(child)) count += 1;
    }
    return count;
}

fn firstNonCommentChild(parent: ts.Node) ?ts.Node {
    return nthNonCommentChild(parent, 0);
}

fn nthNonCommentChild(parent: ts.Node, target_index: u32) ?ts.Node {
    var seen: u32 = 0;
    var iter = parent.namedChildren();
    while (iter.next()) |child| {
        if (isComment(child)) continue;
        if (seen == target_index) return child;
        seen += 1;
    }
    return null;
}

fn spanRange(first: ts.Range, last: ts.Range) ts.Range {
    return .{
        .start_byte = first.start_byte,
        .end_byte = last.end_byte,
        .start_row = first.start_row,
        .start_column = first.start_column,
        .end_row = last.end_row,
        .end_column = last.end_column,
    };
}

fn evidenceOf(
    builder: *contract.BatchBuilder,
    range: ts.Range,
    text: []const u8,
) model.SourceEvidence {
    return .{
        .unit = builder.unit,
        .range = .{
            .start_byte = range.start_byte,
            .end_byte = range.end_byte,
            .start_row = range.start_row,
            .start_column = range.start_column,
            .end_row = range.end_row,
            .end_column = range.end_column,
        },
        .text = text,
    };
}
