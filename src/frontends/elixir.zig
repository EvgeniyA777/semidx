//! Elixir frontend.
//!
//! A minimal slice ([ADR 016](../../docs/adr/016_add_minimal_elixir_frontend.md)):
//! modules (`defmodule`), clause runs of functions (`def`/`defp`) and macros
//! (`defmacro`/`defmacrop`) with `name/arity` signatures, containment via
//! `DEFINES`, and same-module local `CALLS` facts in established code positions.
//! Everything outside the slice is reported as unsupported or unresolved rather
//! than approximated, and Elixir vocabulary stays in the `elixir` extension
//! namespace.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .elixir;

pub const version = std.fmt.comptimePrint("plan-019.1+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .elixir,
    .producer = .{ .name = "frontend.elixir", .version = version },
    .entity_roles = &.{ "defmodule", "function", "macro" },
    .relationship_kinds = &.{ .defines, .calls },
    .coverage_note = "`defmodule` calls with an alias head at top level or " ++
        "directly inside another covered module, and consecutive clause runs " ++
        "of `def`, `defp`, `defmacro`, and `defmacrop` with identifier heads " ++
        "directly inside a covered module; calls in established code positions " ++
        "of covered clauses in modules whose `Kernel` meaning is established, " ++
        "where a local call resolves only to the innermost module's one " ++
        "non-split clause run covering its arity; remote, dynamic, anonymous, " ++
        "`super`, and unmatched local calls stay unresolved, modules with " ++
        "`use`, `import Kernel` with options, `@before_compile`, or unknown " ++
        "module-level calls withhold subsequent definitions and skip call analysis, and " ++
        "every other form is unsupported",
};

const max_reported_kinds: usize = 16;

const Placement = enum { top_level, module_body, clause_body };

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
                .clause_body => try builder.print(
                    "{d} `{s}` inside a clause body, whose contents were not walked",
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

    fn isFunction(self: Construct) bool {
        return self == .def or self == .defp;
    }
};

const NameArity = struct {
    name: []const u8,
    arity: u32,
};

/// `Kernel.__info__(:functions)` in Elixir 1.19.5 (OTP 28), generated with:
/// `elixir -e 'Kernel.__info__(:functions) |> Enum.sort() |> Enum.each(fn {f, a} -> IO.puts("#{f}/#{a}") end)'`
///
/// Decides only whether rule 4 walks arguments/operands, never a fact.
const kernel_functions = [_]NameArity{
    .{ .name = "!=", .arity = 2 },
    .{ .name = "!==", .arity = 2 },
    .{ .name = "*", .arity = 2 },
    .{ .name = "**", .arity = 2 },
    .{ .name = "+", .arity = 1 },
    .{ .name = "+", .arity = 2 },
    .{ .name = "++", .arity = 2 },
    .{ .name = "-", .arity = 1 },
    .{ .name = "-", .arity = 2 },
    .{ .name = "--", .arity = 2 },
    .{ .name = "/", .arity = 2 },
    .{ .name = "<", .arity = 2 },
    .{ .name = "<=", .arity = 2 },
    .{ .name = "==", .arity = 2 },
    .{ .name = "===", .arity = 2 },
    .{ .name = "=~", .arity = 2 },
    .{ .name = ">", .arity = 2 },
    .{ .name = ">=", .arity = 2 },
    .{ .name = "abs", .arity = 1 },
    .{ .name = "apply", .arity = 2 },
    .{ .name = "apply", .arity = 3 },
    .{ .name = "binary_part", .arity = 3 },
    .{ .name = "binary_slice", .arity = 2 },
    .{ .name = "binary_slice", .arity = 3 },
    .{ .name = "bit_size", .arity = 1 },
    .{ .name = "byte_size", .arity = 1 },
    .{ .name = "ceil", .arity = 1 },
    .{ .name = "div", .arity = 2 },
    .{ .name = "elem", .arity = 2 },
    .{ .name = "exit", .arity = 1 },
    .{ .name = "floor", .arity = 1 },
    .{ .name = "function_exported?", .arity = 3 },
    .{ .name = "get_and_update_in", .arity = 3 },
    .{ .name = "get_in", .arity = 2 },
    .{ .name = "hd", .arity = 1 },
    .{ .name = "inspect", .arity = 1 },
    .{ .name = "inspect", .arity = 2 },
    .{ .name = "is_atom", .arity = 1 },
    .{ .name = "is_binary", .arity = 1 },
    .{ .name = "is_bitstring", .arity = 1 },
    .{ .name = "is_boolean", .arity = 1 },
    .{ .name = "is_float", .arity = 1 },
    .{ .name = "is_function", .arity = 1 },
    .{ .name = "is_function", .arity = 2 },
    .{ .name = "is_integer", .arity = 1 },
    .{ .name = "is_list", .arity = 1 },
    .{ .name = "is_map", .arity = 1 },
    .{ .name = "is_map_key", .arity = 2 },
    .{ .name = "is_number", .arity = 1 },
    .{ .name = "is_pid", .arity = 1 },
    .{ .name = "is_port", .arity = 1 },
    .{ .name = "is_reference", .arity = 1 },
    .{ .name = "is_tuple", .arity = 1 },
    .{ .name = "length", .arity = 1 },
    .{ .name = "macro_exported?", .arity = 3 },
    .{ .name = "make_ref", .arity = 0 },
    .{ .name = "map_size", .arity = 1 },
    .{ .name = "max", .arity = 2 },
    .{ .name = "min", .arity = 2 },
    .{ .name = "node", .arity = 0 },
    .{ .name = "node", .arity = 1 },
    .{ .name = "not", .arity = 1 },
    .{ .name = "pop_in", .arity = 2 },
    .{ .name = "put_elem", .arity = 3 },
    .{ .name = "put_in", .arity = 3 },
    .{ .name = "rem", .arity = 2 },
    .{ .name = "round", .arity = 1 },
    .{ .name = "self", .arity = 0 },
    .{ .name = "send", .arity = 2 },
    .{ .name = "spawn", .arity = 1 },
    .{ .name = "spawn", .arity = 3 },
    .{ .name = "spawn_link", .arity = 1 },
    .{ .name = "spawn_link", .arity = 3 },
    .{ .name = "spawn_monitor", .arity = 1 },
    .{ .name = "spawn_monitor", .arity = 3 },
    .{ .name = "struct", .arity = 1 },
    .{ .name = "struct", .arity = 2 },
    .{ .name = "struct!", .arity = 1 },
    .{ .name = "struct!", .arity = 2 },
    .{ .name = "throw", .arity = 1 },
    .{ .name = "tl", .arity = 1 },
    .{ .name = "to_timeout", .arity = 1 },
    .{ .name = "trunc", .arity = 1 },
    .{ .name = "tuple_size", .arity = 1 },
    .{ .name = "update_in", .arity = 3 },
};

/// Allowlisted `Kernel` macros whose expansions evaluate their arguments or
/// operands as code (ADR 016 rule 4, pinned to Elixir 1.19.5).
const kernel_code_macros = [_]NameArity{
    .{ .name = "!", .arity = 1 },
    .{ .name = "&&", .arity = 2 },
    .{ .name = "..", .arity = 2 },
    .{ .name = "<>", .arity = 2 },
    .{ .name = "and", .arity = 2 },
    .{ .name = "if", .arity = 2 },
    .{ .name = "in", .arity = 2 },
    .{ .name = "or", .arity = 2 },
    .{ .name = "raise", .arity = 1 },
    .{ .name = "raise", .arity = 2 },
    .{ .name = "reraise", .arity = 2 },
    .{ .name = "reraise", .arity = 3 },
    .{ .name = "tap", .arity = 2 },
    .{ .name = "then", .arity = 2 },
    .{ .name = "to_charlist", .arity = 1 },
    .{ .name = "to_string", .arity = 1 },
    .{ .name = "unless", .arity = 2 },
    .{ .name = "|>", .arity = 2 },
    .{ .name = "||", .arity = 2 },
};

const SpecialFormKind = enum {
    quote,
    non_code_directive,
    super_call,
    code_form,
    cond_form,
};

fn classifySpecialForm(name: []const u8, arity: u32) ?SpecialFormKind {
    if (std.mem.eql(u8, name, "quote") and (arity == 1 or arity == 2)) return .quote;
    if ((std.mem.eql(u8, name, "alias") or
        std.mem.eql(u8, name, "import") or
        std.mem.eql(u8, name, "require")) and (arity == 1 or arity == 2))
    {
        return .non_code_directive;
    }
    if (std.mem.eql(u8, name, "super")) return .super_call;

    if (std.mem.eql(u8, name, "case") and arity == 2) return .code_form;
    if (std.mem.eql(u8, name, "cond") and arity == 1) return .cond_form;
    if (std.mem.eql(u8, name, "receive") and arity == 1) return .code_form;
    if (std.mem.eql(u8, name, "try") and arity == 1) return .code_form;
    if (std.mem.eql(u8, name, "unquote") and arity == 1) return .code_form;
    if (std.mem.eql(u8, name, "unquote_splicing") and arity == 1) return .code_form;
    if ((std.mem.eql(u8, name, "for") or std.mem.eql(u8, name, "with")) and arity >= 1) return .code_form;
    if (arity == 0 and (std.mem.eql(u8, name, "__CALLER__") or
        std.mem.eql(u8, name, "__DIR__") or
        std.mem.eql(u8, name, "__ENV__") or
        std.mem.eql(u8, name, "__MODULE__") or
        std.mem.eql(u8, name, "__STACKTRACE__")))
    {
        return .code_form;
    }
    return null;
}

fn isKernelRule4Target(name: []const u8, arity: u32) bool {
    for (kernel_functions) |entry| {
        if (entry.arity == arity and std.mem.eql(u8, entry.name, name)) return true;
    }
    for (kernel_code_macros) |entry| {
        if (entry.arity == arity and std.mem.eql(u8, entry.name, name)) return true;
    }
    return false;
}

/// Forms that ADR 016 recognizes at top level or directly inside a module's
/// `do` block without losing `Kernel` meaning (except `import Kernel` with
/// options and `use`, checked separately).
fn isKnownModuleLevelForm(name: []const u8) bool {
    return std.mem.eql(u8, name, "defmodule") or
        std.mem.eql(u8, name, "def") or
        std.mem.eql(u8, name, "defp") or
        std.mem.eql(u8, name, "defmacro") or
        std.mem.eql(u8, name, "defmacrop") or
        std.mem.eql(u8, name, "alias") or
        std.mem.eql(u8, name, "require") or
        std.mem.eql(u8, name, "import") or
        std.mem.eql(u8, name, "defstruct") or
        std.mem.eql(u8, name, "defexception") or
        std.mem.eql(u8, name, "defdelegate") or
        std.mem.eql(u8, name, "defguard") or
        std.mem.eql(u8, name, "defguardp") or
        std.mem.eql(u8, name, "defoverridable");
}

const CallScope = struct {
    /// First form in this module or an enclosing scope that withdraws
    /// `Kernel` meaning; null means `Kernel` meaning is established.
    untrusted_form: ?[]const u8 = null,
    /// An `import` without an `only:` keyword list is in scope.
    open_import: bool = false,
    /// Any `require` or `import` is in scope (disables rule 5 for alias remotes).
    has_require_or_import: bool = false,
    /// Names and arities imported via `import M, only: [...]`.
    imported_only: []const NameArity = &.{},
    /// Alias names an `alias ..., as:` or `require ..., as:` in scope may have
    /// bound to `Kernel` (ADR 016): importing one with options is treated as
    /// `import Kernel` with options.
    kernel_aliases: []const []const u8 = &.{},
    /// An `as:` binding whose name could not be read is in scope, so any
    /// aliased `import` with options may target `Kernel`.
    unknown_alias_binding: bool = false,
    /// A remote call through an alias or atom was seen in this clause; with a
    /// `require` or `import` in scope it may be a macro that adds directives.
    remote_macro_candidate: bool = false,

    fn allowsRule4(self: CallScope, name: []const u8, arity: u32) bool {
        if (self.open_import) return false;
        if (std.mem.eql(u8, name, "not in") and arity == 2) {
            return self.allowsRule4("in", 2) and self.allowsRule4("not", 1);
        }
        if (!isKernelRule4Target(name, arity)) return false;
        for (self.imported_only) |blocked| {
            if (blocked.arity == arity and std.mem.eql(u8, blocked.name, name)) return false;
        }
        return true;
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
    head_args: ?ts.Node,
    guard: ?ts.Node,
    body: ClauseBody,
};

const ClauseBody = union(enum) {
    none,
    do_block: ts.Node,
    keywords: ts.Node,
};

const ClauseRun = struct {
    construct: Construct,
    name: []const u8,
    arity: u32,
    min_arity: u32,
    first_node: ts.Node,
    last_node: ts.Node,
    clauses: std.ArrayList(ParsedClause) = .empty,
    entity_index: u32 = 0,
    split_or_conflict: bool = false,
};

const NestedModuleJob = struct {
    node: ts.Node,
    parsed: ParsedModule,
    established_name: ?[]const u8,
};

const AnalyzeState = struct {
    builder: *contract.BatchBuilder,
    source: []const u8,
    scope: model.Scope,
    uncovered: Uncovered = .{},
    definitions: usize = 0,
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

    var top_level_alias_tainted = false;
    var withheld_module = false;
    var top_scope: CallScope = .{};
    var top_imported_only: std.ArrayList(NameArity) = .empty;
    defer top_imported_only.deinit(builder.gpa);
    var top_kernel_aliases: std.ArrayList([]const u8) = .empty;
    defer top_kernel_aliases.deinit(builder.gpa);

    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node)) continue;
        if (parseModule(node, source)) |parsed| {
            if (top_scope.untrusted_form) |reason| {
                withheld_module = true;
                try builder.addDiagnostic(.unsupported_construct, try builder.print(
                    "module declaration withheld because `{s}` may change defmodule meaning",
                    .{reason},
                ));
                continue;
            }
            const established = try establishModuleName(parsed.written_alias, false, null, top_level_alias_tainted, builder);
            top_scope.imported_only = top_imported_only.items;
            top_scope.kernel_aliases = top_kernel_aliases.items;
            try analyzeModule(
                &state,
                node,
                parsed,
                .unit_container,
                &.{},
                established,
                top_scope,
            );
            continue;
        }
        state.uncovered.note(uncoveredKind(node, source), .top_level);
        if (mayAliasTopLevel(node, source)) top_level_alias_tainted = true;
        try observeScopeForm(builder.gpa, node, source, &top_scope, &top_imported_only, &top_kernel_aliases);
    }

    try state.uncovered.report(builder);
    if (state.definitions == 0 and !withheld_module) {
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
    inherited_scope: CallScope,
) Allocator.Error!void {
    const builder = state.builder;
    const gpa = builder.gpa;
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

    const child_path_buf = try gpa.alloc([]const u8, parent_path.len + 1);
    defer gpa.free(child_path_buf);
    @memcpy(child_path_buf[0..parent_path.len], parent_path);
    child_path_buf[parent_path.len] = written;
    const child_path = try builder.dupeSlice(child_path_buf);

    var runs: std.ArrayList(ClauseRun) = .empty;
    defer {
        for (runs.items) |*run| run.clauses.deinit(gpa);
        runs.deinit(gpa);
    }
    var nested_modules: std.ArrayList(NestedModuleJob) = .empty;
    defer nested_modules.deinit(gpa);

    var module_scope: CallScope = .{
        // This declaration was collected before any loss of definition trust
        // in its parent. A later parent directive can still disable call analysis.
        .open_import = inherited_scope.open_import,
        .has_require_or_import = inherited_scope.has_require_or_import,
        .unknown_alias_binding = inherited_scope.unknown_alias_binding,
    };
    var imported_only: std.ArrayList(NameArity) = .empty;
    defer imported_only.deinit(gpa);
    try imported_only.appendSlice(gpa, inherited_scope.imported_only);
    var kernel_aliases: std.ArrayList([]const u8) = .empty;
    defer kernel_aliases.deinit(gpa);
    try kernel_aliases.appendSlice(gpa, inherited_scope.kernel_aliases);

    var active_run: ?usize = null;

    // Pass 1: collect clause runs, nested modules, uncovered diagnostics, and
    // per-module scope state (`Kernel` meaning, imports, requires) before
    // walking any clause or descending into nested modules.
    switch (parsed.body_kind) {
        .do_block => |block| {
            var forms = block.namedChildren();
            while (forms.next()) |form| {
                try collectModuleForm(state, form, established_name, &runs, &active_run, &nested_modules, &module_scope, &imported_only, &kernel_aliases);
            }
        },
        .expr => |expr| {
            if (std.mem.eql(u8, expr.kind(), "block")) {
                var forms = expr.namedChildren();
                while (forms.next()) |form| {
                    try collectModuleForm(state, form, established_name, &runs, &active_run, &nested_modules, &module_scope, &imported_only, &kernel_aliases);
                }
            } else {
                try collectModuleForm(state, expr, established_name, &runs, &active_run, &nested_modules, &module_scope, &imported_only, &kernel_aliases);
            }
        },
    }
    if (module_scope.untrusted_form == null) module_scope.untrusted_form = inherited_scope.untrusted_form;
    module_scope.imported_only = imported_only.items;
    module_scope.kernel_aliases = kernel_aliases.items;

    // Emit definition entities for every clause run before walking calls so
    // forward and mutual calls within the module see every run's entity index.
    for (runs.items) |*run| {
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
        run.entity_index = entity_index;
        state.definitions += 1;
    }

    // Pass 2: analyze calls in covered clauses when `Kernel` meaning is
    // established; otherwise report one diagnostic naming the form responsible.
    if (module_scope.untrusted_form) |reason| {
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "calls in module `{s}` were not analyzed and definitions in untrusted scope were withheld because `{s}` may change Kernel or definition meanings",
            .{ written, reason },
        ));
    } else {
        for (runs.items) |run| {
            for (run.clauses.items) |clause| {
                try walkClauseCalls(state, runs.items, module_scope, run.entity_index, clause);
            }
        }
    }

    // Pass 3: analyze nested modules with this module's established scope.
    for (nested_modules.items) |nested| {
        try analyzeModule(
            state,
            nested.node,
            nested.parsed,
            .{ .entity = module_index },
            child_path,
            nested.established_name,
            module_scope,
        );
    }
}

fn collectModuleForm(
    state: *AnalyzeState,
    form: ts.Node,
    established_name: ?[]const u8,
    runs: *std.ArrayList(ClauseRun),
    active_run: *?usize,
    nested_modules: *std.ArrayList(NestedModuleJob),
    module_scope: *CallScope,
    imported_only: *std.ArrayList(NameArity),
    kernel_aliases: *std.ArrayList([]const u8),
) Allocator.Error!void {
    if (isComment(form)) return;

    if (moduleAttributeName(form, state.source)) |attr_name| {
        if (std.mem.eql(u8, attr_name, "before_compile") and module_scope.untrusted_form == null) {
            module_scope.untrusted_form = "@before_compile";
        }
        if (!isDocAttribute(attr_name)) {
            state.uncovered.note("module_attribute", .module_body);
        }
        return;
    }

    // Observe directives in source order. Once the defining macros may
    // have changed, later declarations cannot establish entities or edges.
    if (parseModule(form, state.source)) |nested| {
        if (module_scope.untrusted_form != null) return;
        active_run.* = null;
        const nested_established = try establishModuleName(
            nested.written_alias,
            true,
            established_name,
            false,
            state.builder,
        );
        try nested_modules.append(state.builder.gpa, .{
            .node = form,
            .parsed = nested,
            .established_name = nested_established,
        });
        return;
    }

    if (parseClause(form, state.source)) |clause| {
        if (module_scope.untrusted_form != null) return;
        if (active_run.*) |idx| {
            const current = &runs.items[idx];
            if (current.construct == clause.construct and
                current.arity == clause.arity and
                std.mem.eql(u8, current.name, clause.name))
            {
                current.last_node = clause.node;
                if (clause.min_arity < current.min_arity) current.min_arity = clause.min_arity;
                try current.clauses.append(state.builder.gpa, clause);
                return;
            }
        }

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

        var run: ClauseRun = .{
            .construct = clause.construct,
            .name = clause.name,
            .arity = clause.arity,
            .min_arity = clause.min_arity,
            .first_node = clause.node,
            .last_node = clause.node,
        };
        errdefer run.clauses.deinit(state.builder.gpa);
        try run.clauses.append(state.builder.gpa, clause);
        try runs.append(state.builder.gpa, run);
        active_run.* = runs.items.len - 1;
        return;
    }

    active_run.* = null;
    state.uncovered.note(uncoveredKind(form, state.source), .module_body);
    try observeScopeForm(state.builder.gpa, form, state.source, module_scope, imported_only, kernel_aliases);
}

fn observeScopeForm(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *CallScope,
    imported_only: *std.ArrayList(NameArity),
    kernel_aliases: *std.ArrayList([]const u8),
) Allocator.Error!void {
    if (moduleAttributeName(node, source)) |attr_name| {
        if (std.mem.eql(u8, attr_name, "before_compile") and scope.untrusted_form == null) {
            scope.untrusted_form = "@before_compile";
        }
        return;
    }
    defer scope.kernel_aliases = kernel_aliases.items;
    if (!std.mem.eql(u8, node.kind(), "call")) return;

    const target = node.childByFieldName("target") orelse {
        if (scope.untrusted_form == null) scope.untrusted_form = "call";
        return;
    };
    if (!std.mem.eql(u8, target.kind(), "identifier")) {
        if (scope.untrusted_form == null) scope.untrusted_form = target.text(source);
        return;
    }

    const name = target.text(source);
    if (std.mem.eql(u8, name, "use")) {
        if (scope.untrusted_form == null) scope.untrusted_form = "use";
        return;
    }
    if (std.mem.eql(u8, name, "require")) {
        scope.has_require_or_import = true;
        try observeAliasBinding(gpa, node, source, scope, kernel_aliases);
        return;
    }
    if (std.mem.eql(u8, name, "alias")) {
        try observeAliasBinding(gpa, node, source, scope, kernel_aliases);
        return;
    }
    if (std.mem.eql(u8, name, "import")) {
        scope.has_require_or_import = true;
        try observeImportCall(gpa, node, source, scope, imported_only, kernel_aliases.items);
        return;
    }
    if (!isKnownModuleLevelForm(name)) {
        if (scope.untrusted_form == null) scope.untrusted_form = name;
    }
}

/// Records the name an `alias X, as: N` or `require X, as: N` binds when `X`
/// may be `Kernel`: a literal `Kernel`/`Elixir.Kernel`, a non-alias module
/// expression (`:"Elixir.Kernel"`, `@mod`), or a name already recorded. A form
/// without `as:` binds the last segment of its own target and cannot rename
/// `Kernel`. An unreadable `as:` value marks every aliased import suspect.
fn observeAliasBinding(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *CallScope,
    kernel_aliases: *std.ArrayList([]const u8),
) Allocator.Error!void {
    const arguments = findChildOfKind(node, "arguments") orelse return;
    if (countNonCommentChildren(arguments) < 2) return;
    const target = nthNonCommentChild(arguments, 0) orelse return;
    const options = nthNonCommentChild(arguments, 1) orelse return;
    if (!std.mem.eql(u8, options.kind(), "keywords")) {
        scope.unknown_alias_binding = true;
        return;
    }
    const as_value = keywordValue(options, source, "as") orelse return;
    if (!std.mem.eql(u8, as_value.kind(), "alias")) {
        scope.unknown_alias_binding = true;
        return;
    }
    if (mayDenoteKernel(target, source, kernel_aliases.items)) {
        try kernel_aliases.append(gpa, as_value.text(source));
    }
}

/// Whether a module expression may denote `Kernel` given the alias names
/// recorded so far. Any non-alias expression may.
fn mayDenoteKernel(node: ts.Node, source: []const u8, kernel_aliases: []const []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "alias")) return true;
    const text = node.text(source);
    if (std.mem.eql(u8, text, "Kernel") or std.mem.eql(u8, text, "Elixir.Kernel")) return true;
    for (kernel_aliases) |bound| {
        if (std.mem.eql(u8, bound, text)) return true;
    }
    return false;
}

fn observeImportCall(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *CallScope,
    imported_only: *std.ArrayList(NameArity),
    kernel_aliases: []const []const u8,
) Allocator.Error!void {
    const arguments = findChildOfKind(node, "arguments") orelse {
        scope.open_import = true;
        return;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count == 0) {
        scope.open_import = true;
        return;
    }

    const first = nthNonCommentChild(arguments, 0) orelse {
        scope.open_import = true;
        return;
    };
    // `import` with options of a module that may be `Kernel` (written
    // directly, through an atom or other non-alias expression, or through an
    // alias bound to it) may remove `def`/`defp`/`defmacro` (ADR 016).
    if (arg_count > 1 and (mayDenoteKernel(first, source, kernel_aliases) or
        (scope.unknown_alias_binding and std.mem.eql(u8, first.kind(), "alias"))))
    {
        if (scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
        scope.open_import = true;
        return;
    }

    if (arg_count < 2) {
        scope.open_import = true;
        return;
    }
    const second = nthNonCommentChild(arguments, 1) orelse {
        scope.open_import = true;
        return;
    };
    if (!std.mem.eql(u8, second.kind(), "keywords")) {
        scope.open_import = true;
        return;
    }

    const only_value = keywordValue(second, source, "only") orelse {
        scope.open_import = true;
        return;
    };
    if (!std.mem.eql(u8, only_value.kind(), "list")) {
        // e.g. `only: :functions` or `only: :macros` -> open import.
        scope.open_import = true;
        return;
    }

    const list_items = countNonCommentChildren(only_value);
    if (list_items == 0) return; // `only: []` imports nothing.
    if (list_items != 1) {
        scope.open_import = true;
        return;
    }
    const inner = firstNonCommentChild(only_value) orelse {
        scope.open_import = true;
        return;
    };
    if (!std.mem.eql(u8, inner.kind(), "keywords")) {
        scope.open_import = true;
        return;
    }

    var pairs = inner.namedChildren();
    while (pairs.next()) |pair| {
        if (isComment(pair)) continue;
        if (!std.mem.eql(u8, pair.kind(), "pair")) {
            scope.open_import = true;
            return;
        }
        const key_name = keywordPairName(pair, source) orelse {
            scope.open_import = true;
            return;
        };
        const val = pair.childByFieldName("value") orelse {
            scope.open_import = true;
            return;
        };
        if (!std.mem.eql(u8, val.kind(), "integer")) {
            scope.open_import = true;
            return;
        }
        const arity = std.fmt.parseInt(u32, val.text(source), 10) catch {
            scope.open_import = true;
            return;
        };
        try imported_only.append(gpa, .{ .name = key_name, .arity = arity });
    }
}

const WalkItem = struct {
    node: ts.Node,
    piped: bool = false,
};

fn walkClauseCalls(
    state: *AnalyzeState,
    runs: []const ClauseRun,
    module_scope: CallScope,
    caller_index: u32,
    clause: ParsedClause,
) Allocator.Error!void {
    const gpa = state.builder.gpa;

    // Collect any `import`/`require` written inside the clause itself so
    // in-clause directives conservatively restrict rules 4 and 5 too.
    var clause_scope = module_scope;
    var clause_imported_only: std.ArrayList(NameArity) = .empty;
    defer clause_imported_only.deinit(gpa);
    try clause_imported_only.appendSlice(gpa, module_scope.imported_only);

    var roots: [4]ts.Node = undefined;
    var root_count: usize = 0;

    // Default-value expressions in the clause head.
    if (clause.head_args) |args| {
        var iter = args.namedChildren();
        while (iter.next()) |param| {
            if (isBinaryOp(param, state.source, "\\\\")) {
                if (param.childByFieldName("right")) |default_expr| {
                    try collectInClauseDirectives(gpa, runs, default_expr, state.source, &clause_scope, &clause_imported_only);
                    try walkCodeRoot(state, runs, clause_scope, clause_imported_only.items, caller_index, default_expr);
                }
            }
        }
    }

    if (clause.guard) |guard| {
        roots[root_count] = guard;
        root_count += 1;
    }
    switch (clause.body) {
        .none => {},
        .do_block => |block| {
            roots[root_count] = block;
            root_count += 1;
        },
        .keywords => |kw| {
            roots[root_count] = kw;
            root_count += 1;
        },
    }

    for (roots[0..root_count]) |root_node| {
        try collectInClauseDirectives(gpa, runs, root_node, state.source, &clause_scope, &clause_imported_only);
    }
    clause_scope.imported_only = clause_imported_only.items;

    for (roots[0..root_count]) |root_node| {
        try walkCodeRoot(state, runs, clause_scope, clause_imported_only.items, caller_index, root_node);
    }
}

/// Collects the lexical directives a clause can establish for itself (ADR 016
/// rules 4 and 5). Besides direct `require` and `import` calls, a call whose
/// expansion may add `require`/`import` directives withdraws rules 4 and 5 for
/// the whole clause: `use`, a local macro, any local callee that is neither a
/// special form, a `Kernel` function or allowlisted macro, nor a covered
/// `def`/`defp` run (it can only be an imported macro), and a remote call
/// through an alias or atom while a `require` or `import` is in scope.
fn collectInClauseDirectives(
    gpa: Allocator,
    runs: []const ClauseRun,
    root: ts.Node,
    source: []const u8,
    scope: *CallScope,
    imported_only: *std.ArrayList(NameArity),
) Allocator.Error!void {
    var stack: std.ArrayList(WalkItem) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .node = root });

    var may_add_directives = false;
    // An alias-qualified remote call that is not a known `Kernel` function or
    // allowlisted macro: it may be `Kernel.use` if an in-clause `as:` binding
    // (not tracked by name) renamed `Kernel`.
    var alias_remote_beyond_kernel_functions = false;
    while (stack.pop()) |item| {
        const current = item.node;
        if (std.mem.eql(u8, current.kind(), "call")) {
            if (current.childByFieldName("target")) |target| {
                if (std.mem.eql(u8, target.kind(), "identifier")) {
                    const name = target.text(source);
                    if (std.mem.eql(u8, name, "quote")) continue;
                    if (std.mem.eql(u8, name, "alias") or std.mem.eql(u8, name, "require")) {
                        if (hasAsOption(current, source)) scope.unknown_alias_binding = true;
                    }
                    if (std.mem.eql(u8, name, "require")) {
                        scope.has_require_or_import = true;
                    } else if (std.mem.eql(u8, name, "import")) {
                        scope.has_require_or_import = true;
                        try observeImportCall(gpa, current, source, scope, imported_only, scope.kernel_aliases);
                    } else {
                        var arity: u32 = if (item.piped) 1 else 0;
                        if (findChildOfKind(current, "arguments")) |args| arity += countNonCommentChildren(args);
                        if (findChildOfKind(current, "do_block") != null) arity += 1;
                        if (!isExpansionFreeLocalCallee(runs, name, arity)) may_add_directives = true;
                    }
                } else if (std.mem.eql(u8, target.kind(), "dot")) {
                    if (target.childByFieldName("left")) |left| {
                        if (target.childByFieldName("right")) |right| {
                            if (std.mem.eql(u8, left.kind(), "alias") or std.mem.eql(u8, left.kind(), "atom")) {
                                scope.remote_macro_candidate = true;
                            }
                            // `Kernel` is always required, so a qualified
                            // `Kernel.use(...)` expands with no `require` in
                            // scope. Only `Kernel` functions and allowlisted
                            // macros are known not to add directives.
                            var arity: u32 = if (item.piped) 1 else 0;
                            if (findChildOfKind(current, "arguments")) |args| arity += countNonCommentChildren(args);
                            if (findChildOfKind(current, "do_block") != null) arity += 1;
                            if (!isKernelRule4Target(right.text(source), arity)) {
                                if (mayQualifyKernel(left, source, scope.*)) may_add_directives = true;
                                if (std.mem.eql(u8, left.kind(), "alias")) alias_remote_beyond_kernel_functions = true;
                            }
                        }
                    }
                }
            }
        }
        if (isBinaryOp(current, source, "|>")) {
            if (current.childByFieldName("right")) |r| try stack.append(gpa, .{ .node = r, .piped = true });
            if (current.childByFieldName("left")) |l| try stack.append(gpa, .{ .node = l });
            continue;
        }
        var idx = current.namedChildCount();
        while (idx > 0) {
            idx -= 1;
            if (current.namedChild(idx)) |child| try stack.append(gpa, .{ .node = child });
        }
    }

    if (alias_remote_beyond_kernel_functions and scope.unknown_alias_binding) may_add_directives = true;
    if (may_add_directives or (scope.remote_macro_candidate and scope.has_require_or_import)) {
        // Treat the clause as if an open import and a require were in scope.
        scope.open_import = true;
        scope.has_require_or_import = true;
    }
}

/// Whether an `alias`/`require` call passes an `as:` option.
fn hasAsOption(call: ts.Node, source: []const u8) bool {
    const arguments = findChildOfKind(call, "arguments") orelse return false;
    const options = nthNonCommentChild(arguments, 1) orelse return false;
    if (!std.mem.eql(u8, options.kind(), "keywords")) return true;
    return keywordValue(options, source, "as") != null;
}

/// Whether the receiver of a remote call may be `Kernel`: `Kernel` or
/// `Elixir.Kernel`, an alias bound to it, any alias when an `as:` binding is
/// unreadable, or a quoted atom such as `:"Elixir.Kernel"`. Plain atoms
/// (`:erlang`) and runtime receivers (variables) are not.
fn mayQualifyKernel(left: ts.Node, source: []const u8, scope: CallScope) bool {
    const kind = left.kind();
    if (std.mem.eql(u8, kind, "quoted_atom")) return true;
    if (!std.mem.eql(u8, kind, "alias")) return false;
    return scope.unknown_alias_binding or mayDenoteKernel(left, source, scope.kernel_aliases);
}

/// A local callee whose call cannot expand into lexical directives: a special
/// form, a `Kernel` function or allowlisted `Kernel` macro, or a covered
/// `def`/`defp` run covering the arity. `use` and local macros are not.
fn isExpansionFreeLocalCallee(runs: []const ClauseRun, name: []const u8, arity: u32) bool {
    if (std.mem.eql(u8, name, "use")) return false;
    if (classifySpecialForm(name, arity) != null) return true;
    if (isKernelRule4Target(name, arity)) return true;
    for (runs) |run| {
        if (!run.construct.isFunction()) continue;
        if (run.split_or_conflict) continue;
        if (!std.mem.eql(u8, run.name, name)) continue;
        if (arity >= run.min_arity and arity <= run.arity) return true;
    }
    return false;
}

fn walkCodeRoot(
    state: *AnalyzeState,
    runs: []const ClauseRun,
    base_scope: CallScope,
    imported_only: []const NameArity,
    caller_index: u32,
    root: ts.Node,
) Allocator.Error!void {
    const gpa = state.builder.gpa;
    var scope = base_scope;
    scope.imported_only = imported_only;

    var stack: std.ArrayList(WalkItem) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .node = root });

    while (stack.pop()) |item| {
        const node = item.node;
        const kind = node.kind();

        if (isComment(node)) continue;

        // A bare identifier is a call only on the right side of an allowed `|>`.
        if (std.mem.eql(u8, kind, "identifier")) {
            if (item.piped) {
                try emitLocalCall(state, runs, scope, caller_index, node, node.text(state.source), 1, null, null, &stack);
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "call")) {
            try handleCall(state, runs, scope, caller_index, node, if (item.piped) 1 else 0, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "binary_operator")) {
            try handleBinaryOp(state, scope, node, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "unary_operator")) {
            try handleUnaryOp(state, scope, node, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "access_call")) {
            // Bracket access (`opts[:key]`) is not recorded as a call, while
            // its target and key expressions are evaluated as code.
            if (node.childByFieldName("key")) |key| try stack.append(gpa, .{ .node = key });
            if (node.childByFieldName("target")) |target| try stack.append(gpa, .{ .node = target });
            continue;
        }

        if (std.mem.eql(u8, kind, "sigil")) continue;

        if (std.mem.eql(u8, kind, "string") or
            std.mem.eql(u8, kind, "charlist") or
            std.mem.eql(u8, kind, "quoted_atom") or
            std.mem.eql(u8, kind, "quoted_keyword"))
        {
            try pushInterpolations(gpa, &stack, node);
            continue;
        }

        if (std.mem.eql(u8, kind, "stab_clause")) {
            // Walk the body (`right`) and any `when` guard on `left`, not the
            // head pattern itself.
            if (node.childByFieldName("right")) |body| try stack.append(gpa, .{ .node = body });
            if (node.childByFieldName("left")) |left| {
                if (isBinaryOp(left, state.source, "when")) {
                    if (left.childByFieldName("right")) |guard| try stack.append(gpa, .{ .node = guard });
                }
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "pair")) {
            if (node.childByFieldName("value")) |val| try stack.append(gpa, .{ .node = val });
            continue;
        }

        // Structural containers, data constructors, and grouping forms whose
        // children are code positions (ADR 016 rule 2).
        if (std.mem.eql(u8, kind, "block") or
            std.mem.eql(u8, kind, "list") or
            std.mem.eql(u8, kind, "tuple") or
            std.mem.eql(u8, kind, "bitstring") or
            std.mem.eql(u8, kind, "map") or
            std.mem.eql(u8, kind, "map_content") or
            std.mem.eql(u8, kind, "struct") or
            std.mem.eql(u8, kind, "keywords") or
            std.mem.eql(u8, kind, "body") or
            std.mem.eql(u8, kind, "do_block") or
            std.mem.eql(u8, kind, "after_block") or
            std.mem.eql(u8, kind, "rescue_block") or
            std.mem.eql(u8, kind, "catch_block") or
            std.mem.eql(u8, kind, "else_block") or
            std.mem.eql(u8, kind, "anonymous_function") or
            std.mem.eql(u8, kind, "arguments") or
            std.mem.eql(u8, kind, "interpolation"))
        {
            try pushNamedChildren(gpa, &stack, node);
            continue;
        }
    }
}

fn handleBinaryOp(
    state: *AnalyzeState,
    scope: CallScope,
    node: ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const gpa = state.builder.gpa;
    const operator = node.childByFieldName("operator") orelse return;
    const op = operator.text(state.source);
    const left = node.childByFieldName("left");
    const right = node.childByFieldName("right");

    if (std.mem.eql(u8, op, "|>")) {
        if (!scope.allowsRule4("|>", 2)) return;
        if (right) |r| try stack.append(gpa, .{ .node = r, .piped = true });
        if (left) |l| try stack.append(gpa, .{ .node = l });
        return;
    }

    // Bitstring segment `value::type_spec` (ADR 016 rule 2): the value and
    // the arguments of `size(...)` / `unit(...)` are code positions; the
    // modifier names themselves are type specifiers, never calls.
    if (std.mem.eql(u8, op, "::")) {
        if (right) |r| try pushBitstringModifierArgs(gpa, stack, r, state.source);
        if (left) |l| try stack.append(gpa, .{ .node = l });
        return;
    }

    // Structural / special-form binary operators (ADR 016 rule 2).
    if (std.mem.eql(u8, op, "=") or
        std.mem.eql(u8, op, "|") or
        std.mem.eql(u8, op, "=>") or
        std.mem.eql(u8, op, "<-") or
        std.mem.eql(u8, op, "when") or
        std.mem.eql(u8, op, "\\\\"))
    {
        if (right) |r| try stack.append(gpa, .{ .node = r });
        if (left) |l| try stack.append(gpa, .{ .node = l });
        return;
    }

    // Step range `a..b//c` uses `Kernel...///3` (`..` + `//`).
    if (std.mem.eql(u8, op, "//")) {
        if (left) |l| {
            if (isBinaryOp(l, state.source, "..") and scope.allowsRule4("..", 2)) {
                if (right) |r| try stack.append(gpa, .{ .node = r });
                try stack.append(gpa, .{ .node = l });
            }
        }
        return;
    }

    // `Kernel` binary functions and allowlisted binary macros (rule 4).
    if (scope.allowsRule4(op, 2)) {
        if (right) |r| try stack.append(gpa, .{ .node = r });
        if (left) |l| try stack.append(gpa, .{ .node = l });
    }
}

fn handleUnaryOp(
    state: *AnalyzeState,
    scope: CallScope,
    node: ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const gpa = state.builder.gpa;
    const operator = node.childByFieldName("operator") orelse return;
    const op = operator.text(state.source);
    const operand = node.childByFieldName("operand") orelse return;

    if (std.mem.eql(u8, op, "&")) {
        // `&1` (capture arg) and `&foo/1` / `&Mod.foo/1` (capture reference)
        // are not calls and are not recorded. Any other `&(...)` / `&foo(&1)`
        // is a capture body whose inner code is walked (ADR 016 rule 2).
        if (std.mem.eql(u8, operand.kind(), "integer")) return;
        if (isFunctionCaptureRef(operand, state.source)) return;
        try stack.append(gpa, .{ .node = operand });
        return;
    }

    if (std.mem.eql(u8, op, "^")) {
        try stack.append(gpa, .{ .node = operand });
        return;
    }

    if (std.mem.eql(u8, op, "@")) return;

    if (scope.allowsRule4(op, 1)) {
        try stack.append(gpa, .{ .node = operand });
    }
}

fn isFunctionCaptureRef(operand: ts.Node, source: []const u8) bool {
    if (!isBinaryOp(operand, source, "/")) return false;
    const right = operand.childByFieldName("right") orelse return false;
    return std.mem.eql(u8, right.kind(), "integer");
}

fn handleCall(
    state: *AnalyzeState,
    runs: []const ClauseRun,
    scope: CallScope,
    caller_index: u32,
    call: ts.Node,
    extra_arity: u32,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const gpa = state.builder.gpa;
    const target = call.childByFieldName("target") orelse return;
    const arguments = findChildOfKind(call, "arguments");
    const do_block = findChildOfKind(call, "do_block");
    const target_kind = target.kind();

    if (std.mem.eql(u8, target_kind, "identifier")) {
        const name = target.text(state.source);
        var arity: u32 = extra_arity;
        if (arguments) |args| arity += countNonCommentChildren(args);
        if (do_block != null) arity += 1;

        if (classifySpecialForm(name, arity)) |special| {
            switch (special) {
                .quote => {
                    state.uncovered.note("quote", .clause_body);
                    return;
                },
                .non_code_directive => return,
                .super_call => {
                    try emitUnresolvedCall(
                        state,
                        caller_index,
                        call,
                        name,
                        .{ .name = try state.builder.dupe(name) },
                        "special form `super` dispatches to an overridable definition and is not resolved",
                    );
                    try pushCallArgs(gpa, stack, arguments, do_block);
                    return;
                },
                .cond_form => {
                    const branches = do_block orelse blk: {
                        const args = arguments orelse return;
                        const keywords = findChildOfKind(args, "keywords") orelse return;
                        break :blk keywordValue(keywords, state.source, "do") orelse return;
                    };
                    var children = branches.namedChildren();
                    while (children.next()) |branch| {
                        if (!std.mem.eql(u8, branch.kind(), "stab_clause")) continue;
                        if (branch.childByFieldName("left")) |predicate| try stack.append(gpa, .{ .node = predicate });
                        if (branch.childByFieldName("right")) |body| try stack.append(gpa, .{ .node = body });
                    }
                    return;
                },
                .code_form => {
                    try pushCallArgs(gpa, stack, arguments, do_block);
                    return;
                },
            }
        }

        try emitLocalCall(state, runs, scope, caller_index, call, name, arity, arguments, do_block, stack);
        return;
    }

    if (std.mem.eql(u8, target_kind, "dot")) {
        const left = target.childByFieldName("left");
        const right = target.childByFieldName("right");

        if (right == null) {
            // Anonymous call `f.(x)` — always evaluates its arguments (rule 3).
            const written = try state.builder.dupe(target.text(state.source));
            try emitUnresolvedCall(
                state,
                caller_index,
                call,
                written,
                .{ .name = "" },
                "anonymous call `f.(...)`; the callee is a runtime value",
            );
            try pushCallArgs(gpa, stack, arguments, do_block);
            if (left) |l| try stack.append(gpa, .{ .node = l });
            return;
        }

        const right_node = right.?;
        const left_is_alias = if (left) |l| std.mem.eql(u8, l.kind(), "alias") else false;

        // `value.name` with no parentheses, no arguments, no `do` block, and
        // not piped may be a map field read rather than a call: not recorded.
        if (!left_is_alias and arguments == null and do_block == null and extra_arity == 0) {
            if (left) |l| try stack.append(gpa, .{ .node = l });
            return;
        }

        const written = try state.builder.dupe(target.text(state.source));
        const right_is_ident = std.mem.eql(u8, right_node.kind(), "identifier");
        const designator: model.Designator = if (right_is_ident) .{
            .name = try state.builder.dupe(right_node.text(state.source)),
            .qualifier = if (left_is_alias) try state.builder.dupe(left.?.text(state.source)) else null,
        } else .{ .name = "" };

        const explanation = if (left_is_alias)
            if (right_is_ident)
                "remote call through an alias; aliases and cross-unit calls are not resolved"
            else
                "remote call whose callee is not an identifier"
        else if (right_is_ident)
            "remote call through a non-alias target; remote and dynamic calls are not resolved"
        else
            "remote call whose callee is not an identifier";

        try emitUnresolvedCall(state, caller_index, call, written, designator, explanation);

        // Rule 5: walk arguments through a variable or `__MODULE__`,
        // and through a literal atom or alias only when no
        // `require` and no `import` is in scope.
        const walk_args = if (left) |l| blk: {
            const lk = l.kind();
            if (std.mem.eql(u8, lk, "identifier")) break :blk true;
            if (left_is_alias or std.mem.eql(u8, lk, "atom")) break :blk !scope.has_require_or_import;
            break :blk false;
        } else false;

        if (walk_args) try pushCallArgs(gpa, stack, arguments, do_block);
        if (left) |l| try stack.append(gpa, .{ .node = l });
        return;
    }

    // Non-identifier, non-dot callee (e.g. double call `f()()` or `unquote(x)()`).
    const written = try state.builder.dupe(target.text(state.source));
    if (written.len > 0) {
        try emitUnresolvedCall(
            state,
            caller_index,
            call,
            written,
            .{ .name = "" },
            "the callee is not an identifier or remote dot target",
        );
    }
}

fn emitLocalCall(
    state: *AnalyzeState,
    runs: []const ClauseRun,
    scope: CallScope,
    caller_index: u32,
    call_node: ts.Node,
    name: []const u8,
    arity: u32,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const builder = state.builder;
    const written = try builder.dupe(name);

    var match_count: usize = 0;
    var matched_run: ?*const ClauseRun = null;
    for (runs) |*run| {
        if (!std.mem.eql(u8, run.name, name)) continue;
        if (arity >= run.min_arity and arity <= run.arity) {
            match_count += 1;
            matched_run = run;
        }
    }

    if (match_count == 1) {
        const run = matched_run.?;
        if (run.split_or_conflict) {
            try emitUnresolvedCall(
                state,
                caller_index,
                call_node,
                written,
                .{ .name = written },
                "the enclosing module has a split or conflicting clause for this name and arity",
            );
            return;
        }

        try builder.addRelationship(.{
            .kind = .calls,
            .source = .{ .entity = caller_index },
            .target = .{ .local = run.entity_index },
            .evidence = evidenceOf(builder, call_node.range(), written),
            .resolution = .{ .fact = .{
                .method = "local call in an established code position matching the enclosing module's one non-split clause run covering its arity",
            } },
        });

        // Rule 3: a local function evaluates its arguments; a local macro may
        // treat them as data, so macro arguments are not walked.
        if (run.construct.isFunction()) {
            try pushCallArgs(builder.gpa, stack, arguments, do_block);
        }
        return;
    }

    if (match_count > 1) {
        try emitUnresolvedCall(
            state,
            caller_index,
            call_node,
            written,
            .{ .name = written },
            "more than one clause run in the enclosing module covers this name and arity through defaults",
        );
        return;
    }

    try emitUnresolvedCall(
        state,
        caller_index,
        call_node,
        written,
        .{ .name = written },
        "no covered clause run in the enclosing module covers this name and arity; it may be imported, from Kernel, or defined by an uncovered construct",
    );

    // Rule 4: walk arguments of a `Kernel` function or allowlisted `Kernel`
    // macro when no open `import` or matching `only:` import is in scope.
    if (scope.allowsRule4(name, arity)) {
        try pushCallArgs(builder.gpa, stack, arguments, do_block);
    }
}

fn emitUnresolvedCall(
    state: *AnalyzeState,
    caller_index: u32,
    call_node: ts.Node,
    written: []const u8,
    designator: model.Designator,
    explanation: []const u8,
) Allocator.Error!void {
    if (written.len == 0) return;
    try state.builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller_index },
        .target = .{ .designator = designator },
        .evidence = evidenceOf(state.builder, call_node.range(), written),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = explanation,
        } },
    });
}

fn pushCallArgs(
    gpa: Allocator,
    stack: *std.ArrayList(WalkItem),
    arguments: ?ts.Node,
    do_block: ?ts.Node,
) Allocator.Error!void {
    if (do_block) |block| try stack.append(gpa, .{ .node = block });
    if (arguments) |args| try stack.append(gpa, .{ .node = args });
}

fn pushNamedChildren(gpa: Allocator, stack: *std.ArrayList(WalkItem), node: ts.Node) Allocator.Error!void {
    var index = node.namedChildCount();
    while (index > 0) {
        index -= 1;
        if (node.namedChild(index)) |child| try stack.append(gpa, .{ .node = child });
    }
}

/// Pushes the code positions of a bitstring type specifier: the arguments of
/// its `size(...)` and `unit(...)` modifiers. Every other part of the
/// specifier (`integer`, `binary`, `little`, a bare size literal, the
/// modifier names) is not code. The `-` chain is left-associative, so the
/// walk descends `left` iteratively and inspects each `right` operand.
fn pushBitstringModifierArgs(
    gpa: Allocator,
    stack: *std.ArrayList(WalkItem),
    spec: ts.Node,
    source: []const u8,
) Allocator.Error!void {
    var current = spec;
    while (isBinaryOp(current, source, "-")) {
        if (current.childByFieldName("right")) |modifier| {
            try pushSizeOrUnitArgs(gpa, stack, modifier, source);
        }
        current = current.childByFieldName("left") orelse return;
    }
    try pushSizeOrUnitArgs(gpa, stack, current, source);
}

fn pushSizeOrUnitArgs(
    gpa: Allocator,
    stack: *std.ArrayList(WalkItem),
    modifier: ts.Node,
    source: []const u8,
) Allocator.Error!void {
    if (!std.mem.eql(u8, modifier.kind(), "call")) return;
    const target = modifier.childByFieldName("target") orelse return;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return;
    const name = target.text(source);
    if (!std.mem.eql(u8, name, "size") and !std.mem.eql(u8, name, "unit")) return;
    if (findChildOfKind(modifier, "arguments")) |args| try stack.append(gpa, .{ .node = args });
}

fn pushInterpolations(gpa: Allocator, stack: *std.ArrayList(WalkItem), node: ts.Node) Allocator.Error!void {
    var index = node.namedChildCount();
    while (index > 0) {
        index -= 1;
        const child = node.namedChild(index) orelse continue;
        if (std.mem.eql(u8, child.kind(), "interpolation")) {
            try stack.append(gpa, .{ .node = child });
        }
    }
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
    var body: ClauseBody = .none;
    if (do_block) |block| {
        if (arg_count != 1) return null;
        head_expr = firstNonCommentChild(arguments) orelse return null;
        body = .{ .do_block = block };
    } else if (arg_count == 1) {
        head_expr = firstNonCommentChild(arguments) orelse return null;
        body = .none;
    } else if (arg_count == 2) {
        head_expr = nthNonCommentChild(arguments, 0) orelse return null;
        const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
        if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;
        if (!hasDoKeyword(kw_node, source)) return null;
        body = .{ .keywords = kw_node };
    } else {
        return null;
    }

    var head_core = head_expr;
    var guard: ?ts.Node = null;
    if (isBinaryOp(head_expr, source, "when")) {
        head_core = head_expr.childByFieldName("left") orelse return null;
        guard = head_expr.childByFieldName("right");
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
            .head_args = null,
            .guard = guard,
            .body = body,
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
            .head_args = head_args,
            .guard = guard,
            .body = body,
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
    return keywordValue(keywords, source, "do") != null;
}

fn keywordValue(keywords: ts.Node, source: []const u8, name: []const u8) ?ts.Node {
    var iter = keywords.namedChildren();
    while (iter.next()) |child| {
        if (isComment(child)) continue;
        if (std.mem.eql(u8, child.kind(), "pair") and isKeywordNamed(child, source, name)) {
            return child.childByFieldName("value");
        }
    }
    return null;
}

fn keywordPairName(pair: ts.Node, source: []const u8) ?[]const u8 {
    const key = pair.childByFieldName("key") orelse return null;
    if (!std.mem.eql(u8, key.kind(), "keyword")) return null;
    const trimmed = std.mem.trimEnd(u8, key.text(source), " \t\r\n");
    if (trimmed.len < 2 or trimmed[trimmed.len - 1] != ':') return null;
    return trimmed[0 .. trimmed.len - 1];
}

fn isKeywordNamed(pair: ts.Node, source: []const u8, name: []const u8) bool {
    const key_name = keywordPairName(pair, source) orelse return false;
    return std.mem.eql(u8, key_name, name);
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
