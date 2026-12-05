//! Elixir frontend.
//!
//! Implements the [ADR 016](../../docs/adr/016_add_minimal_elixir_frontend.md),
//! [ADR 019](../../docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md),
//! [ADR 020](../../docs/adr/020_elixir_exunit_open_imports_captures_and_protocols.md),
//! and [ADR 021](../../docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)
//! slices: modules (`defmodule`), protocols (`defprotocol`), single-target,
//! inline, and multi-target protocol implementations (`defimpl`), `@behaviour`
//! references, clause runs of functions (`def`/`defp`), macros
//! (`defmacro`/`defmacrop`), guards (`defguard`/`defguardp`), and `defdelegate`
//! definitions with `name/arity` signatures, structs and exceptions
//! (`defstruct`/`defexception`), `ExUnit.Case` tests and callbacks, containment
//! via `DEFINES`, lexical `alias`, `require`, `import Kernel, except:`, and
//! closed open/filtered/`only:` `import` resolution, narrowed Rule 5
//! required-module tracking, isolated module-level `if`/`unless`/`for` regions,
//! the pinned Elixir 1.20.5 OTP/`ExUnit.Case` `use` allowlist, and same-unit
//! plus cross-unit `CALLS` and `REFERENCES` facts within Mix visibility
//! boundaries. Everything outside the slice is reported as unsupported or
//! unresolved rather than approximated, and Elixir vocabulary stays in the
//! `elixir` extension namespace.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .elixir;

pub const pinned_elixir_version = "1.20.5";

pub const version = std.fmt.comptimePrint("plan-024.1+ts-abi{d}", .{ts.runtime_abi_version});

pub const exports_label_key = "elixir.exports";
pub const struct_label_key = "elixir.struct";
pub const ambiguous_arities_key = "elixir.ambiguous_arities";
pub const visibility_key = "elixir.visibility";
pub const split_key = "elixir.split";

pub const capabilities: contract.Capabilities = .{
    .language = .elixir,
    .producer = .{ .name = "frontend.elixir", .version = version },
    .entity_roles = &.{ "defmodule", "defprotocol", "defimpl", "function", "macro", "test", "callback", "struct" },
    .relationship_kinds = &.{ .defines, .calls, .references },
    .coverage_note = "`defmodule`, `defprotocol` (with bodyless `def` signatures), " ++
        "and single-target, inline, or multi-target `defimpl` containers " ++
        "(`REFERENCES` to protocol and target module), `@behaviour` `REFERENCES` " ++
        "to `defmodule`/`defprotocol`, consecutive clause runs of `def`, `defp`, " ++
        "`defmacro`, `defmacrop`, `defguard`, and `defguardp` with identifier " ++
        "heads, `defdelegate` definitions, `defstruct`/`defexception` struct " ++
        "definitions, and `ExUnit.Case` `test`, `setup`, and `setup_all` " ++
        "definitions; calls, `&fun/arity` and `&Mod.fun/arity` captures, and " ++
        "`%Struct{}` references in established code positions (including " ++
        "`ExUnit.Assertions` expression arguments and isolated `if`/`unless`/" ++
        "`for` clause regions), resolving local, `import Kernel, except:`, " ++
        "closed open/filtered/`only:` `import`, `defdelegate`, and " ++
        "alias/`__MODULE__` remote targets within the unit and across visible " ++
        "`.ex` units; unmatched, conflicting, ambiguous, out-of-scope, dynamic, " ++
        "anonymous, and `super` targets stay unresolved, and every other form " ++
        "is unsupported",
};

pub const AritySpan = struct {
    name: []const u8,
    min_arity: u32,
    arity: u32,

    pub fn covers(self: AritySpan, name: []const u8, arity: u32) bool {
        return std.mem.eql(u8, self.name, name) and arity >= self.min_arity and arity <= self.arity;
    }
};

pub const ExternalCallable = struct {
    name: []const u8,
    arity: u32,
    min_arity: u32,
    is_public: bool,
    is_function: bool,
    is_guard: bool = false,
    split: bool,
    target: contract.ExternalTarget,
};

pub const ExternalModule = union(enum) {
    unique: struct {
        entity: model.EntityId,
        role: []const u8,
        unit: model.SourceUnitId,
        exports_closed: bool,
        has_struct: bool = false,
        ambiguous_arities: []const AritySpan,
        callables: []const ExternalCallable,
    },
    ambiguous: u32,
    out_of_scope: u32,
};

pub const NamedExternalModule = struct {
    name: []const u8,
    resolution: ExternalModule,
};

pub const Context = struct {
    modules: []const NamedExternalModule = &.{},

    pub const empty: Context = .{};

    pub fn lookup(self: Context, canonical_module: []const u8) ?ExternalModule {
        for (self.modules) |entry| {
            if (std.mem.eql(u8, entry.name, canonical_module)) return entry.resolution;
        }
        return null;
    }
};

/// A `(module, callable)` pair a unit's source asks about across modules.
/// Used by `elixir_modules` to record reader hints and assemble `Context`.
pub const ModulePair = struct {
    module: []const u8,
    callable: []const u8,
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

pub const Construct = enum {
    def,
    defp,
    defmacro,
    defmacrop,
    defguard,
    defguardp,
    defdelegate,

    fn fromClauseName(name: []const u8) ?Construct {
        if (std.mem.eql(u8, name, "def")) return .def;
        if (std.mem.eql(u8, name, "defp")) return .defp;
        if (std.mem.eql(u8, name, "defmacro")) return .defmacro;
        if (std.mem.eql(u8, name, "defmacrop")) return .defmacrop;
        if (std.mem.eql(u8, name, "defguard")) return .defguard;
        if (std.mem.eql(u8, name, "defguardp")) return .defguardp;
        return null;
    }

    pub fn tag(self: Construct) []const u8 {
        return @tagName(self);
    }

    pub fn role(self: Construct) []const u8 {
        return switch (self) {
            .def, .defp, .defdelegate => "function",
            .defmacro, .defmacrop, .defguard, .defguardp => "macro",
        };
    }

    pub fn isFunction(self: Construct) bool {
        return switch (self) {
            .def, .defp, .defdelegate => true,
            .defmacro, .defmacrop, .defguard, .defguardp => false,
        };
    }

    pub fn isGuard(self: Construct) bool {
        return switch (self) {
            .defguard, .defguardp => true,
            else => false,
        };
    }

    pub fn isExpansionFree(self: Construct) bool {
        return self.isFunction() or self.isGuard();
    }

    pub fn isPublic(self: Construct) bool {
        return switch (self) {
            .def, .defmacro, .defguard, .defdelegate => true,
            .defp, .defmacrop, .defguardp => false,
        };
    }
};

pub const NameArity = struct {
    name: []const u8,
    arity: u32,
};

/// `Kernel.__info__(:functions)` in Elixir 1.20.5 (OTP 28), generated with:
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
/// operands as code (ADR 016 rule 4, pinned to Elixir 1.20.5).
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

/// Remaining `Kernel.__info__(:macros)` entries in Elixir 1.20.5 (OTP 28)
/// outside `kernel_code_macros` (`19 + 57 = 76` macros total). Used so any
/// imported callable colliding with an auto-imported `Kernel` export fails
/// closed as ambiguous (`ADR 020 §2`).
const kernel_other_macros = [_]NameArity{
    .{ .name = "..", .arity = 0 },
    .{ .name = "..//", .arity = 3 },
    .{ .name = "@", .arity = 1 },
    .{ .name = "alias!", .arity = 1 },
    .{ .name = "binding", .arity = 0 },
    .{ .name = "binding", .arity = 1 },
    .{ .name = "dbg", .arity = 0 },
    .{ .name = "dbg", .arity = 1 },
    .{ .name = "dbg", .arity = 2 },
    .{ .name = "def", .arity = 1 },
    .{ .name = "def", .arity = 2 },
    .{ .name = "defdelegate", .arity = 2 },
    .{ .name = "defexception", .arity = 1 },
    .{ .name = "defguard", .arity = 1 },
    .{ .name = "defguardp", .arity = 1 },
    .{ .name = "defimpl", .arity = 2 },
    .{ .name = "defimpl", .arity = 3 },
    .{ .name = "defmacro", .arity = 1 },
    .{ .name = "defmacro", .arity = 2 },
    .{ .name = "defmacrop", .arity = 1 },
    .{ .name = "defmacrop", .arity = 2 },
    .{ .name = "defmodule", .arity = 2 },
    .{ .name = "defoverridable", .arity = 1 },
    .{ .name = "defp", .arity = 1 },
    .{ .name = "defp", .arity = 2 },
    .{ .name = "defprotocol", .arity = 2 },
    .{ .name = "defstruct", .arity = 1 },
    .{ .name = "destructure", .arity = 2 },
    .{ .name = "get_and_update_in", .arity = 2 },
    .{ .name = "get_in", .arity = 1 },
    .{ .name = "is_exception", .arity = 1 },
    .{ .name = "is_exception", .arity = 2 },
    .{ .name = "is_nil", .arity = 1 },
    .{ .name = "is_non_struct_map", .arity = 1 },
    .{ .name = "is_struct", .arity = 1 },
    .{ .name = "is_struct", .arity = 2 },
    .{ .name = "match?", .arity = 2 },
    .{ .name = "pop_in", .arity = 1 },
    .{ .name = "put_in", .arity = 2 },
    .{ .name = "sigil_C", .arity = 2 },
    .{ .name = "sigil_D", .arity = 2 },
    .{ .name = "sigil_N", .arity = 2 },
    .{ .name = "sigil_R", .arity = 2 },
    .{ .name = "sigil_S", .arity = 2 },
    .{ .name = "sigil_T", .arity = 2 },
    .{ .name = "sigil_U", .arity = 2 },
    .{ .name = "sigil_W", .arity = 2 },
    .{ .name = "sigil_c", .arity = 2 },
    .{ .name = "sigil_r", .arity = 2 },
    .{ .name = "sigil_s", .arity = 2 },
    .{ .name = "sigil_w", .arity = 2 },
    .{ .name = "to_char_list", .arity = 1 },
    .{ .name = "update_in", .arity = 2 },
    .{ .name = "use", .arity = 1 },
    .{ .name = "use", .arity = 2 },
    .{ .name = "var!", .arity = 1 },
    .{ .name = "var!", .arity = 2 },
};

const StdlibCalleeKind = enum {
    regular_fn,
    single_expr_macro,
    receive_pattern_macro,
    non_expr_macro,
};

const StdlibExport = struct {
    name: []const u8,
    arity: u32,
    is_function: bool,
    kind: StdlibCalleeKind,
};

const supervisor_spec_imports = [_]NameArity{
    .{ .name = "supervise", .arity = 2 },
    .{ .name = "supervisor", .arity = 2 },
    .{ .name = "supervisor", .arity = 3 },
    .{ .name = "worker", .arity = 2 },
    .{ .name = "worker", .arity = 3 },
};

const supervisor_spec_exports = [_]StdlibExport{
    .{ .name = "supervise", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "supervisor", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "supervisor", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "worker", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "worker", .arity = 3, .is_function = true, .kind = .regular_fn },
};

/// `ExUnit.Assertions` exports in Elixir 1.20.5 (OTP 28).
const ex_unit_assertions_exports = [_]StdlibExport{
    .{ .name = "__equal__?", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__expand_pattern__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__match__", .arity = 5, .is_function = true, .kind = .regular_fn },
    .{ .name = "__pins__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__timeout__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__timeout__", .arity = 5, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert_in_delta", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert_in_delta", .arity = 4, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert_raise", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert_raise", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "flunk", .arity = 0, .is_function = true, .kind = .regular_fn },
    .{ .name = "flunk", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "refute", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "refute_in_delta", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "refute_in_delta", .arity = 4, .is_function = true, .kind = .regular_fn },
    .{ .name = "assert", .arity = 1, .is_function = false, .kind = .single_expr_macro },
    .{ .name = "assert_receive", .arity = 1, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "assert_receive", .arity = 2, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "assert_receive", .arity = 3, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "assert_received", .arity = 1, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "assert_received", .arity = 2, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "catch_error", .arity = 1, .is_function = false, .kind = .single_expr_macro },
    .{ .name = "catch_exit", .arity = 1, .is_function = false, .kind = .single_expr_macro },
    .{ .name = "catch_throw", .arity = 1, .is_function = false, .kind = .single_expr_macro },
    .{ .name = "refute", .arity = 1, .is_function = false, .kind = .single_expr_macro },
    .{ .name = "refute_receive", .arity = 1, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "refute_receive", .arity = 2, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "refute_receive", .arity = 3, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "refute_received", .arity = 1, .is_function = false, .kind = .receive_pattern_macro },
    .{ .name = "refute_received", .arity = 2, .is_function = false, .kind = .receive_pattern_macro },
};

/// `ExUnit.Callbacks` exports in Elixir 1.20.5 (OTP 28).
const ex_unit_callbacks_exports = [_]StdlibExport{
    .{ .name = "__callback__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__callbacks__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__describe__", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "__describe__", .arity = 4, .is_function = true, .kind = .regular_fn },
    .{ .name = "__merge__", .arity = 4, .is_function = true, .kind = .regular_fn },
    .{ .name = "__noop__", .arity = 0, .is_function = true, .kind = .regular_fn },
    .{ .name = "__register__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__setup__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__setup__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__setup_all__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__setup_all__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "on_exit", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "on_exit", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_link_supervised!", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_link_supervised!", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_supervised", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_supervised", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_supervised!", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "start_supervised!", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "stop_supervised", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "stop_supervised!", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__before_compile__", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "setup", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "setup", .arity = 2, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "setup_all", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "setup_all", .arity = 2, .is_function = false, .kind = .non_expr_macro },
};

/// `ExUnit.Case` exports and `use ExUnit.Case` explicit `only:` list in Elixir 1.20.5.
const ex_unit_case_use_only = [_]NameArity{
    .{ .name = "describe", .arity = 2 },
    .{ .name = "test", .arity = 1 },
    .{ .name = "test", .arity = 2 },
    .{ .name = "test", .arity = 3 },
};

const ex_unit_case_exports = [_]StdlibExport{
    .{ .name = "__after_compile__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__keys__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__register__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "get_last_registered_test", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_attribute", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_attribute", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_describe_attribute", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_describe_attribute", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_module_attribute", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_module_attribute", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_test", .arity = 4, .is_function = true, .kind = .regular_fn },
    .{ .name = "register_test", .arity = 6, .is_function = true, .kind = .regular_fn },
    .{ .name = "__before_compile__", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "__using__", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "describe", .arity = 2, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "test", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "test", .arity = 2, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "test", .arity = 3, .is_function = false, .kind = .non_expr_macro },
};

/// `ExUnit.DocTest` exports in Elixir 1.20.5 (OTP 28).
const ex_unit_doctest_exports = [_]StdlibExport{
    .{ .name = "__doctest_file__", .arity = 3, .is_function = true, .kind = .regular_fn },
    .{ .name = "__doctests__", .arity = 2, .is_function = true, .kind = .regular_fn },
    .{ .name = "__error__", .arity = 7, .is_function = true, .kind = .regular_fn },
    .{ .name = "__file__", .arity = 1, .is_function = true, .kind = .regular_fn },
    .{ .name = "__inspect__", .arity = 9, .is_function = true, .kind = .regular_fn },
    .{ .name = "__test__", .arity = 8, .is_function = true, .kind = .regular_fn },
    .{ .name = "__assert__", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "doctest", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "doctest", .arity = 2, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "doctest_file", .arity = 1, .is_function = false, .kind = .non_expr_macro },
    .{ .name = "doctest_file", .arity = 2, .is_function = false, .kind = .non_expr_macro },
};

fn lookupStdlibExports(canonical_module: []const u8, allow_supervisor_spec: bool) ?[]const StdlibExport {
    if (std.mem.eql(u8, canonical_module, "ExUnit.Assertions")) return &ex_unit_assertions_exports;
    if (std.mem.eql(u8, canonical_module, "ExUnit.Callbacks")) return &ex_unit_callbacks_exports;
    if (std.mem.eql(u8, canonical_module, "ExUnit.Case")) return &ex_unit_case_exports;
    if (std.mem.eql(u8, canonical_module, "ExUnit.DocTest")) return &ex_unit_doctest_exports;
    if (allow_supervisor_spec and std.mem.eql(u8, canonical_module, "Supervisor.Spec")) return &supervisor_spec_exports;
    return null;
}

fn findStdlibExport(exports: []const StdlibExport, name: []const u8, arity: u32) ?StdlibExport {
    for (exports) |entry| {
        if (entry.arity == arity and std.mem.eql(u8, entry.name, name)) return entry;
    }
    return null;
}

const genserver_callbacks = [_]NameArity{
    .{ .name = "init", .arity = 1 },
    .{ .name = "child_spec", .arity = 1 },
    .{ .name = "handle_call", .arity = 3 },
    .{ .name = "handle_cast", .arity = 2 },
    .{ .name = "handle_info", .arity = 2 },
    .{ .name = "terminate", .arity = 2 },
    .{ .name = "code_change", .arity = 3 },
};

const child_spec_callback = [_]NameArity{
    .{ .name = "child_spec", .arity = 1 },
};

const application_callbacks = [_]NameArity{
    .{ .name = "stop", .arity = 1 },
};

const ex_unit_callbacks = [_]NameArity{
    .{ .name = "__ex_unit__", .arity = 0 },
    .{ .name = "__ex_unit__", .arity = 1 },
    .{ .name = "__ex_unit__", .arity = 2 },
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
    if (arity == 0 and isZeroArityEnvForm(name)) return .code_form;
    return null;
}

fn isZeroArityEnvForm(name: []const u8) bool {
    return std.mem.eql(u8, name, "__CALLER__") or
        std.mem.eql(u8, name, "__DIR__") or
        std.mem.eql(u8, name, "__ENV__") or
        std.mem.eql(u8, name, "__MODULE__") or
        std.mem.eql(u8, name, "__STACKTRACE__");
}

fn isModuleEnvNode(node: ts.Node, source: []const u8) bool {
    const k = node.kind();
    if (std.mem.eql(u8, k, "identifier")) {
        return std.mem.eql(u8, node.text(source), "__MODULE__");
    }
    if (std.mem.eql(u8, k, "call")) {
        const target = node.childByFieldName("target") orelse return false;
        if (!std.mem.eql(u8, target.kind(), "identifier")) return false;
        if (!std.mem.eql(u8, target.text(source), "__MODULE__")) return false;
        if (findChildOfKind(node, "do_block") != null) return false;
        if (findChildOfKind(node, "arguments")) |args| {
            return countNonCommentChildren(args) == 0;
        }
        return true;
    }
    return false;
}

/// A plain runtime variable identifier (excluding `__MODULE__` and sibling
/// compile-time special-form identifiers, which `tree-sitter-elixir` tokenizes
/// as `identifier`).
fn isRuntimeVarIdentifier(node: ts.Node, source: []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "identifier")) return false;
    return !isZeroArityEnvForm(node.text(source));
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

fn isAnyKernelExport(name: []const u8, arity: u32) bool {
    if (isKernelRule4Target(name, arity)) return true;
    for (kernel_other_macros) |entry| {
        if (entry.arity == arity and std.mem.eql(u8, entry.name, name)) return true;
    }
    return false;
}

fn isKnownModuleLevelForm(name: []const u8) bool {
    return std.mem.eql(u8, name, "defmodule") or
        std.mem.eql(u8, name, "defprotocol") or
        std.mem.eql(u8, name, "defimpl") or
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

fn isBuiltinProtocolTarget(canonical_name: []const u8) bool {
    return std.mem.eql(u8, canonical_name, "Any") or
        std.mem.eql(u8, canonical_name, "Atom") or
        std.mem.eql(u8, canonical_name, "BitString") or
        std.mem.eql(u8, canonical_name, "Float") or
        std.mem.eql(u8, canonical_name, "Function") or
        std.mem.eql(u8, canonical_name, "Integer") or
        std.mem.eql(u8, canonical_name, "List") or
        std.mem.eql(u8, canonical_name, "Map") or
        std.mem.eql(u8, canonical_name, "PID") or
        std.mem.eql(u8, canonical_name, "Port") or
        std.mem.eql(u8, canonical_name, "Reference") or
        std.mem.eql(u8, canonical_name, "Tuple");
}

const AliasBinding = struct {
    short: []const u8,
    /// `null` means `short` was bound to an unreadable target or rebound inside
    /// a clause body, so `short` cannot resolve to a unique canonical module.
    target: ?[]const u8,
};

const ImportMode = enum {
    only_list,
    all,
    only_functions,
    only_macros,
    only_sigils,
};

const ModuleImport = struct {
    /// `null` means an `import <unreadable>, only: [...]` directive: blocks
    /// Rule 4 and prevents resolving those `(name, arity)` pairs to another
    /// module.
    module: ?[]const u8,
    mode: ImportMode,
    /// Included `(name, arity)` pairs for `only_list`, or `except:` pairs for
    /// `all` / `only_functions` / `only_macros` / `only_sigils`.
    items: []const NameArity = &.{},
    /// True when added by `use Supervisor` (`Supervisor.Spec`).
    allow_supervisor_spec: bool = false,

    fn isOpenOrFiltered(self: ModuleImport) bool {
        return self.mode != .only_list;
    }

    fn allowsSyntactically(self: ModuleImport, name: []const u8, arity: u32) bool {
        switch (self.mode) {
            .only_list => {
                for (self.items) |it| {
                    if (it.arity == arity and std.mem.eql(u8, it.name, name)) return true;
                }
                return false;
            },
            .all, .only_functions, .only_macros, .only_sigils => {
                if (name.len == 0 or name[0] == '_') return false;
                if (self.mode == .only_sigils and !std.mem.startsWith(u8, name, "sigil_")) return false;
                for (self.items) |ex| {
                    if (ex.arity == arity and std.mem.eql(u8, ex.name, name)) return false;
                }
                return true;
            },
        }
    }

    fn matchesCallableKind(self: ModuleImport, is_function: bool) bool {
        return switch (self.mode) {
            .only_list, .all, .only_sigils => true,
            .only_functions => is_function,
            .only_macros => !is_function,
        };
    }
};

/// Immutable snapshot-friendly lexical scope carried in source order through top
/// level, module bodies, nested modules, and clauses. Slices live in the
/// analysis scratch arena.
const LexScope = struct {
    untrusted_form: ?[]const u8 = null,
    enclosing_module: ?[]const u8 = null,
    aliases: []const AliasBinding = &.{},
    unknown_alias_binding: bool = false,
    required_modules: []const []const u8 = &.{},
    required_atoms: []const []const u8 = &.{},
    unknown_required_module: bool = false,
    unknown_import_source: bool = false,
    imports: []const ModuleImport = &.{},
    kernel_except: []const NameArity = &.{},
    in_clause_imported: []const NameArity = &.{},
    in_clause_has_import: bool = false,
    clause_disables_rules_4_5: bool = false,
    first_directive_expansion_byte: ?u32 = null,
    ex_unit_case: bool = false,

    fn isKernelExcluded(self: LexScope, name: []const u8, arity: u32) bool {
        for (self.kernel_except) |ex| {
            if (ex.arity == arity and std.mem.eql(u8, ex.name, name)) return true;
        }
        return false;
    }

    fn isKernelExportActive(self: LexScope, name: []const u8, arity: u32) bool {
        return isAnyKernelExport(name, arity) and !self.isKernelExcluded(name, arity);
    }

    fn effectiveAt(self: LexScope, start_byte: u32) LexScope {
        if (self.first_directive_expansion_byte) |min_byte| {
            if (start_byte > min_byte) {
                var tainted = self;
                tainted.clause_disables_rules_4_5 = true;
                tainted.unknown_import_source = true;
                tainted.unknown_alias_binding = true;
                tainted.unknown_required_module = true;
                return tainted;
            }
        }
        return self;
    }

    /// Superset-safe Rule 4 check used during `referencedPairs` before
    /// cross-unit `Context` exists: blocks only on unreadable import sources,
    /// `import Kernel, except:`, or explicit `only: [name: arity]` overrides.
    fn allowsRule4ForPairScan(self: LexScope, name: []const u8, arity: u32) bool {
        if (self.unknown_import_source or self.in_clause_has_import or self.clause_disables_rules_4_5) return false;
        if (std.mem.eql(u8, name, "not in") and arity == 2) {
            return self.allowsRule4ForPairScan("in", 2) and self.allowsRule4ForPairScan("not", 1);
        }
        if (self.isKernelExcluded(name, arity)) return false;
        if (!isKernelRule4Target(name, arity)) return false;
        for (self.imports) |imp| {
            if (imp.mode == .only_list and imp.allowsSyntactically(name, arity)) return false;
        }
        for (self.in_clause_imported) |blocked| {
            if (blocked.arity == arity and std.mem.eql(u8, blocked.name, name)) return false;
        }
        return true;
    }

    fn hasActiveExUnitImport(self: LexScope, mod_name: []const u8, name: []const u8, arity: u32) bool {
        if (!self.ex_unit_case or self.unknown_import_source) return false;
        for (self.imports) |imp| {
            const m = imp.module orelse continue;
            if (!std.mem.eql(u8, m, mod_name)) continue;
            if (!imp.allowsSyntactically(name, arity)) return false;
            return imp.matchesCallableKind(false);
        }
        return false;
    }

    fn isModuleRequired(self: LexScope, canonical_module: []const u8) bool {
        if (std.mem.eql(u8, canonical_module, "Kernel")) return true;
        for (self.required_modules) |req| {
            if (std.mem.eql(u8, req, canonical_module)) return true;
        }
        return false;
    }

    fn mayModuleBeRequired(self: LexScope, canonical_module: []const u8) bool {
        if (self.unknown_required_module) return true;
        return self.isModuleRequired(canonical_module);
    }

    fn mayAtomBeRequired(self: LexScope, atom_text: []const u8) bool {
        if (self.unknown_required_module) return true;
        if (std.mem.eql(u8, atom_text, ":Elixir.Kernel")) return true;
        if (std.mem.startsWith(u8, atom_text, ":Elixir.")) {
            return self.isModuleRequired(atom_text[":Elixir.".len..]);
        }
        for (self.required_atoms) |req| {
            if (std.mem.eql(u8, req, atom_text)) return true;
        }
        return false;
    }

    /// Resolves a normalized alias string (whitespace stripped, e.g. `"Foo.Bar"`
    /// or `"Elixir.Foo.Bar"`) against active lexical alias bindings.
    fn resolveNormalizedAlias(self: LexScope, arena: Allocator, normalized: []const u8) Allocator.Error!?[]const u8 {
        if (std.mem.startsWith(u8, normalized, "Elixir.")) {
            const rest = normalized["Elixir.".len..];
            return if (rest.len > 0) rest else null;
        }
        if (self.unknown_alias_binding) return null;

        const dot = std.mem.indexOfScalar(u8, normalized, '.');
        const first = if (dot) |idx| normalized[0..idx] else normalized;
        const rest = if (dot) |idx| normalized[idx + 1 ..] else "";

        for (self.aliases) |entry| {
            if (std.mem.eql(u8, entry.short, first)) {
                const base = entry.target orelse return null;
                if (rest.len == 0) return base;
                return try std.fmt.allocPrint(arena, "{s}.{s}", .{ base, rest });
            }
        }
        return normalized;
    }

    /// Resolves an AST expression denoting a module (`alias`, `__MODULE__`, or
    /// `__MODULE__.Sub`) to its canonical module name when established.
    fn resolveModuleNode(self: LexScope, arena: Allocator, node: ts.Node, source: []const u8) Allocator.Error!?[]const u8 {
        if (std.mem.eql(u8, node.kind(), "alias")) {
            const norm = try normalizeAliasText(arena, node.text(source));
            return self.resolveNormalizedAlias(arena, norm);
        }
        if (isModuleEnvNode(node, source)) {
            return self.enclosing_module;
        }
        if (std.mem.eql(u8, node.kind(), "dot")) {
            const left = node.childByFieldName("left") orelse return null;
            const right = node.childByFieldName("right") orelse return null;
            if (!std.mem.eql(u8, right.kind(), "alias")) return null;
            const base = (try self.resolveModuleNode(arena, left, source)) orelse return null;
            const suffix = try normalizeAliasText(arena, right.text(source));
            return try std.fmt.allocPrint(arena, "{s}.{s}", .{ base, suffix });
        }
        return null;
    }

    /// Conservatively checks whether `node` in module position could denote
    /// `Kernel`.
    fn mayDenoteKernel(self: LexScope, arena: Allocator, node: ts.Node, source: []const u8) Allocator.Error!bool {
        if (std.mem.eql(u8, node.kind(), "atom")) {
            return std.mem.eql(u8, node.text(source), ":Elixir.Kernel");
        }
        if (isRuntimeVarIdentifier(node, source)) return false;
        if (isModuleEnvNode(node, source)) {
            if (self.enclosing_module) |enc| return std.mem.eql(u8, enc, "Kernel");
            return true;
        }
        if (std.mem.eql(u8, node.kind(), "alias")) {
            const norm = try normalizeAliasText(arena, node.text(source));
            if (std.mem.eql(u8, norm, "Kernel") or std.mem.eql(u8, norm, "Elixir.Kernel")) return true;
            const resolved = (try self.resolveNormalizedAlias(arena, norm)) orelse return true;
            return std.mem.eql(u8, resolved, "Kernel");
        }
        return true;
    }
};

fn putAliasBinding(arena: Allocator, current: []const AliasBinding, short: []const u8, target: ?[]const u8) Allocator.Error![]const AliasBinding {
    for (current, 0..) |entry, idx| {
        if (std.mem.eql(u8, entry.short, short)) {
            const copy = try arena.dupe(AliasBinding, current);
            copy[idx] = .{ .short = short, .target = target };
            return copy;
        }
    }
    const next = try arena.alloc(AliasBinding, current.len + 1);
    @memcpy(next[0..current.len], current);
    next[current.len] = .{ .short = short, .target = target };
    return next;
}

fn appendUniqueString(arena: Allocator, current: []const []const u8, item: []const u8) Allocator.Error![]const []const u8 {
    for (current) |existing| {
        if (std.mem.eql(u8, existing, item)) return current;
    }
    const next = try arena.alloc([]const u8, current.len + 1);
    @memcpy(next[0..current.len], current);
    next[current.len] = item;
    return next;
}

fn clearModuleImport(
    arena: Allocator,
    current: []const ModuleImport,
    module_name: []const u8,
) Allocator.Error![]const ModuleImport {
    var kept: std.ArrayList(ModuleImport) = .empty;
    for (current) |entry| {
        if (entry.module) |em| {
            if (std.mem.eql(u8, em, module_name)) continue;
        }
        try kept.append(arena, entry);
    }
    return kept.items;
}

fn appendUniqueNameArities(
    arena: Allocator,
    current: []const NameArity,
    additions: []const NameArity,
) Allocator.Error![]const NameArity {
    if (additions.len == 0) return current;
    var merged: std.ArrayList(NameArity) = .empty;
    try merged.appendSlice(arena, current);
    for (additions) |add| {
        var exists = false;
        for (merged.items) |existing| {
            if (existing.arity == add.arity and std.mem.eql(u8, existing.name, add.name)) {
                exists = true;
                break;
            }
        }
        if (!exists) try merged.append(arena, add);
    }
    return merged.items;
}

fn subtractNameArities(
    arena: Allocator,
    current: []const NameArity,
    removals: []const NameArity,
) Allocator.Error![]const NameArity {
    if (removals.len == 0 or current.len == 0) return current;
    var kept: std.ArrayList(NameArity) = .empty;
    for (current) |item| {
        var removed = false;
        for (removals) |rem| {
            if (rem.arity == item.arity and std.mem.eql(u8, rem.name, item.name)) {
                removed = true;
                break;
            }
        }
        if (!removed) try kept.append(arena, item);
    }
    return kept.items;
}

/// Structural `Kernel` macros whose exclusion withdraws `Kernel` meaning for
/// container and definition syntax (ADR 021).
fn isKernelStructuralMacro(name: []const u8, arity: u32) bool {
    if (std.mem.eql(u8, name, "def") or
        std.mem.eql(u8, name, "defp") or
        std.mem.eql(u8, name, "defmacro") or
        std.mem.eql(u8, name, "defmacrop") or
        std.mem.eql(u8, name, "use"))
    {
        return arity == 1 or arity == 2;
    }
    if (std.mem.eql(u8, name, "defguard") or
        std.mem.eql(u8, name, "defguardp") or
        std.mem.eql(u8, name, "defstruct") or
        std.mem.eql(u8, name, "defexception") or
        std.mem.eql(u8, name, "defoverridable") or
        std.mem.eql(u8, name, "@"))
    {
        return arity == 1;
    }
    if (std.mem.eql(u8, name, "defdelegate") or
        std.mem.eql(u8, name, "defmodule") or
        std.mem.eql(u8, name, "defprotocol"))
    {
        return arity == 2;
    }
    if (std.mem.eql(u8, name, "defimpl")) {
        return arity == 2 or arity == 3;
    }
    return false;
}

fn refineModuleImportExcept(
    arena: Allocator,
    current: []const ModuleImport,
    module_name: []const u8,
    except_items: []const NameArity,
) Allocator.Error![]const ModuleImport {
    var found_idx: ?usize = null;
    for (current, 0..) |entry, idx| {
        if (entry.module) |em| {
            if (std.mem.eql(u8, em, module_name)) {
                found_idx = idx;
                break;
            }
        }
    }
    if (found_idx) |idx| {
        const existing = current[idx];
        var kept: std.ArrayList(ModuleImport) = .empty;
        for (current, 0..) |entry, i| {
            if (i == idx) continue;
            try kept.append(arena, entry);
        }
        if (existing.mode == .only_list) {
            const remaining = try subtractNameArities(arena, existing.items, except_items);
            if (remaining.len > 0) {
                var updated = existing;
                updated.items = remaining;
                try kept.append(arena, updated);
            }
            return kept.items;
        }
        var updated = existing;
        updated.items = try appendUniqueNameArities(arena, existing.items, except_items);
        try kept.append(arena, updated);
        return kept.items;
    }
    return upsertModuleImport(arena, current, .{
        .module = module_name,
        .mode = .all,
        .items = except_items,
    });
}

fn upsertModuleImport(
    arena: Allocator,
    current: []const ModuleImport,
    new_imp: ModuleImport,
) Allocator.Error![]const ModuleImport {
    if (new_imp.mode == .only_list and new_imp.items.len == 0) {
        if (new_imp.module) |m| return clearModuleImport(arena, current, m);
        return current;
    }
    if (new_imp.module) |mod_name| {
        var kept: std.ArrayList(ModuleImport) = .empty;
        for (current) |entry| {
            if (entry.module) |em| {
                if (std.mem.eql(u8, em, mod_name)) continue;
            }
            try kept.append(arena, entry);
        }
        try kept.append(arena, new_imp);
        return kept.items;
    }
    const next = try arena.alloc(ModuleImport, current.len + 1);
    @memcpy(next[0..current.len], current);
    next[current.len] = new_imp;
    return next;
}

fn normalizeAliasText(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var needs_strip = false;
    for (raw) |ch| {
        if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n') {
            needs_strip = true;
            break;
        }
    }
    if (!needs_strip) return raw;
    var buf: std.ArrayList(u8) = .empty;
    for (raw) |ch| {
        if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n') continue;
        try buf.append(arena, ch);
    }
    return buf.items;
}

fn lastAliasSegment(normalized: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, normalized, '.')) |idx| {
        return normalized[idx + 1 ..];
    }
    return normalized;
}

fn firstAliasSegment(normalized: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, normalized, '.')) |idx| {
        return normalized[0..idx];
    }
    return normalized;
}

const ContainerKind = enum {
    defmodule,
    defprotocol,
    defimpl,

    fn role(self: ContainerKind) []const u8 {
        return @tagName(self);
    }

    fn construct(self: ContainerKind) []const u8 {
        return @tagName(self);
    }
};

const ImplHeader = struct {
    call_node: ts.Node,
    proto_node: ts.Node,
    for_node: ?ts.Node,
    parent_defmodule_index: ?u32 = null,
    scope: LexScope = .{},
};

const ParsedModule = struct {
    kind: ContainerKind = .defmodule,
    written_alias: []const u8,
    impl_proto_node: ?ts.Node = null,
    impl_for_node: ?ts.Node = null,
    body_kind: union(enum) {
        do_block: ts.Node,
        expr: ts.Node,
    },
};

const BehaviourRef = struct {
    attr_node: ts.Node,
    target_node: ts.Node,
    scope: LexScope,
};

const StructDef = struct {
    construct: []const u8,
    is_exception: bool,
    node: ts.Node,
    fields_expr: ts.Node,
    scope: LexScope,
    entity_index: u32 = 0,
    split_or_conflict: bool = false,
};

const ClauseBody = union(enum) {
    none,
    do_block: ts.Node,
    keywords: ts.Node,
};

const ParsedClause = struct {
    construct: Construct,
    name: []const u8,
    arity: u32,
    min_arity: u32,
    unquoted_params: u32 = 0,
    has_unquote_splicing: bool = false,
    node: ts.Node,
    head_args: ?ts.Node,
    guard: ?ts.Node,
    body: ClauseBody,
    scope: LexScope = .{},
};

const DelegateInfo = struct {
    to_node: ts.Node,
    target_name: []const u8,
    call_node: ts.Node,
    head_args: ?ts.Node,
    scope: LexScope,
};

const ClauseRun = struct {
    construct: Construct,
    name: []const u8,
    arity: u32,
    min_arity: u32,
    first_node: ts.Node,
    last_node: ts.Node,
    clauses: std.ArrayList(ParsedClause) = .empty,
    delegate: ?DelegateInfo = null,
    entity_index: u32 = 0,
    split_or_conflict: bool = false,
};

const SetupCallbackItem = union(enum) {
    local_atom: struct {
        atom_node: ts.Node,
        name: []const u8,
    },
    remote_tuple: struct {
        tuple_node: ts.Node,
        mod_node: ts.Node,
        fun_name: []const u8,
    },
    dynamic: ts.Node,
};

const ExUnitBody = union(enum) {
    none,
    clause_body: struct {
        guard: ?ts.Node = null,
        body: ClauseBody,
    },
    callback_items: []const SetupCallbackItem,
};

const ExUnitDef = struct {
    role: []const u8,
    construct: []const u8,
    is_public: bool,
    name: []const u8,
    signature: []const u8,
    node: ts.Node,
    body: ExUnitBody,
    scope: LexScope,
    entity_index: u32 = 0,
    split_or_conflict: bool = false,
};

const NestedModulePending = struct {
    node: ts.Node,
    parsed: ParsedModule,
    established_name: ?[]const u8,
    inherited_scope: LexScope,
};

const ModuleRecord = struct {
    kind: ContainerKind = .defmodule,
    written: []const u8,
    established_name: ?[]const u8,
    module_index: u32,
    untrusted_form: ?[]const u8,
    has_struct: bool = false,
    struct_def: ?StructDef = null,
    impl_header: ?ImplHeader = null,
    behaviours: []const BehaviourRef = &.{},
    runs: []ClauseRun,
    ex_unit_defs: []ExUnitDef,
    withheld_arities: []const AritySpan,
    injected_callbacks: []const NameArity,

    fn hasInjectedCallback(self: *const ModuleRecord, name: []const u8, arity: u32) bool {
        for (self.injected_callbacks) |cb| {
            if (cb.arity == arity and std.mem.eql(u8, cb.name, name)) return true;
        }
        return false;
    }

    fn hasWithheldArity(self: *const ModuleRecord, name: []const u8, arity: u32) bool {
        for (self.withheld_arities) |span| {
            if (span.covers(name, arity)) return true;
        }
        return false;
    }
};

const AnalyzeState = struct {
    builder: *contract.BatchBuilder,
    arena: Allocator,
    source: []const u8,
    scope: model.Scope,
    context: Context,
    uncovered: Uncovered = .{},
    definitions: usize = 0,
    modules: std.ArrayList(ModuleRecord) = .empty,
    declared_providers: std.ArrayList(model.SourceUnitId) = .empty,

    fn ensureProviderDependency(self: *AnalyzeState, provider: model.SourceUnitId) Allocator.Error!void {
        if (provider == self.builder.unit) return;
        for (self.declared_providers.items) |existing| {
            if (existing == provider) return;
        }
        try self.declared_providers.append(self.arena, provider);
        try self.builder.addDependency(
            provider,
            "elixir cross-unit module export inspection",
        );
    }
};

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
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

    var scratch = std.heap.ArenaAllocator.init(builder.gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();

    var state: AnalyzeState = .{
        .builder = builder,
        .arena = arena,
        .source = source,
        .scope = .{ .unit = input.unit.id },
        .context = context,
    };

    var withheld_module = false;
    var top_scope: LexScope = .{};
    var top_alias_tainted = false;

    // Pass 1: collect every covered module, protocol, and implementation across
    // the whole unit, emitting entities and `DEFINES` edges before walking calls
    // and references so forward and sibling targets inside the unit have `.local`
    // entity indices.
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node)) continue;
        if (try parseContainers(arena, node, source, false)) |parsed_list| {
            if (top_scope.untrusted_form) |reason| {
                withheld_module = true;
                try builder.addDiagnostic(.unsupported_construct, try builder.print(
                    "module declaration withheld because `{s}` may change {s} meaning",
                    .{ reason, parsed_list[0].kind.construct() },
                ));
                continue;
            }
            var eff_top_scope = top_scope;
            if (top_alias_tainted) eff_top_scope.unknown_alias_binding = true;
            const established_list = try arena.alloc(?[]const u8, parsed_list.len);
            for (parsed_list, 0..) |parsed, idx| {
                established_list[idx] = switch (parsed.kind) {
                    .defmodule, .defprotocol => try establishTopModuleName(
                        arena,
                        parsed.written_alias,
                        top_scope,
                        top_alias_tainted,
                        builder,
                    ),
                    .defimpl => if (try establishDefimplNameScratch(arena, parsed, eff_top_scope, null, source)) |s|
                        try builder.dupe(s)
                    else
                        null,
                };
            }
            if (parsed_list.len > 1 and hasDuplicateCanonicalName(established_list)) {
                state.uncovered.note("defimpl", .top_level);
                continue;
            }
            for (parsed_list, 0..) |parsed, idx| {
                const established = established_list[idx];
                try collectModuleTree(
                    &state,
                    node,
                    parsed,
                    .unit_container,
                    null,
                    &.{},
                    established,
                    eff_top_scope,
                );
                // A top-level `defmodule` or `defprotocol` `First.Rest` (not
                // `Elixir.`-prefixed) also binds `First` in top-level script scope.
                if (parsed.kind != .defimpl) {
                    if (established) |est| {
                        const norm = try normalizeAliasText(arena, parsed.written_alias);
                        if (!std.mem.startsWith(u8, norm, "Elixir.")) {
                            const first = firstAliasSegment(norm);
                            const est_first = firstAliasSegment(est);
                            top_scope.aliases = try putAliasBinding(arena, top_scope.aliases, first, est_first);
                        }
                    }
                }
            }
            continue;
        }
        if (mayTaintTopLevelAlias(node, source)) top_alias_tainted = true;
        const consumed = try observeScopeForm(
            arena,
            node,
            source,
            &top_scope,
            null,
            null,
        );
        if (!consumed) {
            state.uncovered.note(uncoveredKind(node, source), .top_level);
        }
    }

    // Pass 2: walk calls and references in every container whose `Kernel`
    // meaning stayed established.
    for (state.modules.items) |*mod_rec| {
        if (mod_rec.untrusted_form) |reason| {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "calls in module `{s}` were not analyzed and definitions in untrusted scope were withheld because `{s}` may change Kernel or definition meanings",
                .{ mod_rec.written, reason },
            ));
            continue;
        }
        if (mod_rec.impl_header) |ih| {
            try walkImplHeaderRefs(&state, mod_rec.module_index, ih);
        }
        if (mod_rec.behaviours.len > 0) {
            try walkBehaviourRefs(&state, mod_rec.module_index, mod_rec.behaviours);
        }
        if (mod_rec.struct_def) |sd| {
            try walkStructDef(&state, mod_rec, sd);
        }
        for (mod_rec.runs) |run| {
            if (run.delegate) |del_info| {
                try walkDelegateCalls(&state, mod_rec, run, del_info);
            } else {
                for (run.clauses.items) |clause| {
                    try walkClauseCalls(&state, mod_rec, run.entity_index, clause);
                }
            }
        }
        for (mod_rec.ex_unit_defs) |ex_def| {
            try walkExUnitDef(&state, mod_rec, ex_def);
        }
    }

    try state.uncovered.report(builder);
    if (state.definitions == 0 and !withheld_module) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no covered Elixir module",
        );
    }
}

/// Extracts the `(canonical_module, callable_name)` pairs that `root` may ask
/// about across units, so `Analyzer` can record reader hints and assemble
/// `Context` before running `analyze`.
pub fn referencedPairs(
    allocator: Allocator,
    root: ts.Node,
    source: []const u8,
) Allocator.Error![]const ModulePair {
    if (root.hasError()) return &.{};
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();

    var pairs: std.ArrayList(ModulePair) = .empty;
    errdefer {
        for (pairs.items) |p| {
            allocator.free(p.module);
            allocator.free(p.callable);
        }
        pairs.deinit(allocator);
    }
    var top_scope: LexScope = .{};
    var top_alias_tainted = false;

    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node)) continue;
        if (try parseContainers(arena, node, source, false)) |parsed_list| {
            if (top_scope.untrusted_form != null) continue;
            var eff_top_scope = top_scope;
            if (top_alias_tainted) eff_top_scope.unknown_alias_binding = true;
            const established_list = try arena.alloc(?[]const u8, parsed_list.len);
            for (parsed_list, 0..) |parsed, idx| {
                established_list[idx] = switch (parsed.kind) {
                    .defmodule, .defprotocol => try establishTopModuleNameScratch(
                        arena,
                        parsed.written_alias,
                        top_scope,
                        top_alias_tainted,
                    ),
                    .defimpl => try establishDefimplNameScratch(arena, parsed, eff_top_scope, null, source),
                };
            }
            if (parsed_list.len > 1 and hasDuplicateCanonicalName(established_list)) continue;
            for (parsed_list, 0..) |parsed, idx| {
                const established = established_list[idx];
                try collectModulePairs(allocator, arena, node, parsed, established, eff_top_scope, source, &pairs);
                if (parsed.kind != .defimpl) {
                    if (established) |est| {
                        const norm = try normalizeAliasText(arena, parsed.written_alias);
                        if (!std.mem.startsWith(u8, norm, "Elixir.")) {
                            top_scope.aliases = try putAliasBinding(arena, top_scope.aliases, firstAliasSegment(norm), firstAliasSegment(est));
                        }
                    }
                }
            }
            continue;
        }
        if (mayTaintTopLevelAlias(node, source)) top_alias_tainted = true;
        _ = try observeScopeForm(arena, node, source, &top_scope, null, null);
    }
    return pairs.toOwnedSlice(allocator);
}

fn appendUniquePair(
    out_alloc: Allocator,
    pairs: *std.ArrayList(ModulePair),
    module_name: []const u8,
    callable_name: []const u8,
) Allocator.Error!void {
    if (module_name.len == 0) return;
    if (std.mem.eql(u8, module_name, "Kernel")) return;
    for (pairs.items) |existing| {
        if (std.mem.eql(u8, existing.module, module_name) and
            std.mem.eql(u8, existing.callable, callable_name))
        {
            return;
        }
    }
    const mod_copy = try out_alloc.dupe(u8, module_name);
    errdefer out_alloc.free(mod_copy);
    const cal_copy = try out_alloc.dupe(u8, callable_name);
    errdefer out_alloc.free(cal_copy);
    try pairs.append(out_alloc, .{
        .module = mod_copy,
        .callable = cal_copy,
    });
}

fn appendScopeOpenImportModulePairs(
    out_alloc: Allocator,
    scope: LexScope,
    pairs: *std.ArrayList(ModulePair),
) Allocator.Error!void {
    for (scope.imports) |imp| {
        if (!imp.isOpenOrFiltered()) continue;
        if (imp.module) |mod_name| {
            try appendUniquePair(out_alloc, pairs, mod_name, "");
        }
    }
}

fn emitUnqualifiedImportPairs(
    out_alloc: Allocator,
    scope: LexScope,
    name: []const u8,
    arity: u32,
    pairs: *std.ArrayList(ModulePair),
) Allocator.Error!void {
    if (name.len == 0) return;
    for (scope.imports) |imp| {
        const mod_name = imp.module orelse continue;
        if (imp.allowsSyntactically(name, arity)) {
            try appendUniquePair(out_alloc, pairs, mod_name, name);
        }
    }
}

fn collectModulePairs(
    out_alloc: Allocator,
    arena: Allocator,
    _: ts.Node,
    parsed: ParsedModule,
    established_name: ?[]const u8,
    inherited_scope: LexScope,
    source: []const u8,
    pairs: *std.ArrayList(ModulePair),
) Allocator.Error!void {
    var module_scope = inherited_scope;
    module_scope.enclosing_module = established_name;
    module_scope.untrusted_form = null;

    var runs: std.ArrayList(ClauseRun) = .empty;
    var ex_unit_defs: std.ArrayList(ExUnitDef) = .empty;
    var struct_def: ?StructDef = null;
    var behaviours: std.ArrayList(BehaviourRef) = .empty;
    var active_run: ?usize = null;
    var withheld_arities: std.ArrayList(AritySpan) = .empty;
    var injected_callbacks: std.ArrayList(NameArity) = .empty;
    var nested_modules: std.ArrayList(NestedModulePending) = .empty;
    var dummy_uncovered: Uncovered = .{};

    switch (parsed.body_kind) {
        .do_block => |block| {
            var children = block.namedChildren();
            while (children.next()) |form| {
                try collectContainerFormScratch(
                    null,
                    arena,
                    source,
                    form,
                    parsed.kind,
                    established_name,
                    &runs,
                    &ex_unit_defs,
                    &struct_def,
                    &behaviours,
                    &active_run,
                    &withheld_arities,
                    &injected_callbacks,
                    &nested_modules,
                    &module_scope,
                    &dummy_uncovered,
                    null,
                );
            }
        },
        .expr => |expr| {
            if (std.mem.eql(u8, expr.kind(), "block")) {
                var children = expr.namedChildren();
                while (children.next()) |form| {
                    try collectContainerFormScratch(
                        null,
                        arena,
                        source,
                        form,
                        parsed.kind,
                        established_name,
                        &runs,
                        &ex_unit_defs,
                        &struct_def,
                        &behaviours,
                        &active_run,
                        &withheld_arities,
                        &injected_callbacks,
                        &nested_modules,
                        &module_scope,
                        &dummy_uncovered,
                        null,
                    );
                }
            } else {
                try collectContainerFormScratch(
                    null,
                    arena,
                    source,
                    expr,
                    parsed.kind,
                    established_name,
                    &runs,
                    &ex_unit_defs,
                    &struct_def,
                    &behaviours,
                    &active_run,
                    &withheld_arities,
                    &injected_callbacks,
                    &nested_modules,
                    &module_scope,
                    &dummy_uncovered,
                    null,
                );
            }
        },
    }
    if (module_scope.untrusted_form == null) module_scope.untrusted_form = inherited_scope.untrusted_form;

    if (module_scope.untrusted_form == null) {
        if (parsed.kind == .defimpl) {
            if (parsed.impl_proto_node) |pnode| {
                if (try inherited_scope.resolveModuleNode(arena, pnode, source)) |pmod| {
                    try appendUniquePair(out_alloc, pairs, pmod, "");
                }
            }
            if (parsed.impl_for_node) |fnode| {
                if (try inherited_scope.resolveModuleNode(arena, fnode, source)) |tmod| {
                    try appendUniquePair(out_alloc, pairs, tmod, "");
                }
            }
        }
        for (behaviours.items) |beh| {
            if (try beh.scope.resolveModuleNode(arena, beh.target_node, source)) |bmod| {
                try appendUniquePair(out_alloc, pairs, bmod, "");
            }
        }
        if (struct_def) |sd| {
            var sd_scope = sd.scope;
            try appendScopeOpenImportModulePairs(out_alloc, sd_scope, pairs);
            try scanInClauseDirectivesPassA(arena, sd.fields_expr, source, &sd_scope);
            try scanExprPairs(out_alloc, arena, sd.fields_expr, sd_scope, source, pairs);
        }
        try appendScopeOpenImportModulePairs(out_alloc, module_scope, pairs);
        for (runs.items) |run| {
            if (run.delegate) |del_info| {
                try appendScopeOpenImportModulePairs(out_alloc, del_info.scope, pairs);
                if (try del_info.scope.resolveModuleNode(arena, del_info.to_node, source)) |mod_name| {
                    try appendUniquePair(out_alloc, pairs, mod_name, del_info.target_name);
                }
                if (del_info.head_args) |args| {
                    var iter = args.namedChildren();
                    while (iter.next()) |param| {
                        if (isBinaryOp(param, source, "\\\\")) {
                            if (param.childByFieldName("right")) |def_expr| {
                                try scanExprPairs(out_alloc, arena, def_expr, del_info.scope, source, pairs);
                            }
                        }
                    }
                }
            } else {
                for (run.clauses.items) |clause| {
                    var clause_scope = clause.scope;
                    try appendScopeOpenImportModulePairs(out_alloc, clause_scope, pairs);
                    if (clause.head_args) |args| {
                        var iter = args.namedChildren();
                        while (iter.next()) |param| {
                            if (isBinaryOp(param, source, "\\\\")) {
                                if (param.childByFieldName("right")) |def_expr| {
                                    try scanInClauseDirectivesPassA(arena, def_expr, source, &clause_scope);
                                    try scanExprPairs(out_alloc, arena, def_expr, clause_scope, source, pairs);
                                }
                            }
                        }
                    }
                    if (clause.guard) |g| try scanInClauseDirectivesPassA(arena, g, source, &clause_scope);
                    switch (clause.body) {
                        .none => {},
                        .do_block => |b| try scanInClauseDirectivesPassA(arena, b, source, &clause_scope),
                        .keywords => |kw| try scanInClauseDirectivesPassA(arena, kw, source, &clause_scope),
                    }
                    if (clause.guard) |g| try scanExprPairs(out_alloc, arena, g, clause_scope, source, pairs);
                    switch (clause.body) {
                        .none => {},
                        .do_block => |b| try scanExprPairs(out_alloc, arena, b, clause_scope, source, pairs),
                        .keywords => |kw| try scanExprPairs(out_alloc, arena, kw, clause_scope, source, pairs),
                    }
                }
            }
        }
        for (ex_unit_defs.items) |ex_def| {
            try appendScopeOpenImportModulePairs(out_alloc, ex_def.scope, pairs);
            switch (ex_def.body) {
                .none => {},
                .clause_body => |cb| {
                    var body_scope = ex_def.scope;
                    if (cb.guard) |g| try scanInClauseDirectivesPassA(arena, g, source, &body_scope);
                    switch (cb.body) {
                        .none => {},
                        .do_block => |b| try scanInClauseDirectivesPassA(arena, b, source, &body_scope),
                        .keywords => |kw| try scanInClauseDirectivesPassA(arena, kw, source, &body_scope),
                    }
                    if (cb.guard) |g| try scanExprPairs(out_alloc, arena, g, body_scope, source, pairs);
                    switch (cb.body) {
                        .none => {},
                        .do_block => |b| try scanExprPairs(out_alloc, arena, b, body_scope, source, pairs),
                        .keywords => |kw| try scanExprPairs(out_alloc, arena, kw, body_scope, source, pairs),
                    }
                },
                .callback_items => |items| {
                    for (items) |item| {
                        switch (item) {
                            .local_atom => |la| try emitUnqualifiedImportPairs(out_alloc, ex_def.scope, la.name, 1, pairs),
                            .remote_tuple => |rt| {
                                if (try ex_def.scope.resolveModuleNode(arena, rt.mod_node, source)) |mod_name| {
                                    try appendUniquePair(out_alloc, pairs, mod_name, rt.fun_name);
                                }
                                try scanExprPairs(out_alloc, arena, rt.mod_node, ex_def.scope, source, pairs);
                            },
                            .dynamic => |dyn| try scanExprPairs(out_alloc, arena, dyn, ex_def.scope, source, pairs),
                        }
                    }
                },
            }
        }
    }

    for (nested_modules.items) |nested| {
        try collectModulePairs(
            out_alloc,
            arena,
            nested.node,
            nested.parsed,
            nested.established_name,
            nested.inherited_scope,
            source,
            pairs,
        );
    }
}

fn scanExprPairs(
    out_alloc: Allocator,
    arena: Allocator,
    root: ts.Node,
    scope: LexScope,
    source: []const u8,
    pairs: *std.ArrayList(ModulePair),
) Allocator.Error!void {
    var stack: std.ArrayList(WalkItem) = .empty;
    try stack.append(arena, .{ .node = root });
    while (stack.pop()) |item| {
        const node = item.node;
        const kind = node.kind();
        if (isComment(node)) continue;
        if (std.mem.eql(u8, kind, "identifier")) {
            if (item.piped_arg != null) {
                try emitUnqualifiedImportPairs(out_alloc, scope, node.text(source), 1, pairs);
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "struct")) {
            if (firstNonCommentChild(node)) |target_expr| {
                if (!isRuntimeVarIdentifier(target_expr, source)) {
                    if (try scope.resolveModuleNode(arena, target_expr, source)) |mod_name| {
                        try appendUniquePair(out_alloc, pairs, mod_name, "");
                    }
                }
            }
        }
        if (std.mem.eql(u8, kind, "call")) {
            if (node.childByFieldName("target")) |target| {
                const tk = target.kind();
                if (std.mem.eql(u8, tk, "identifier")) {
                    const name = target.text(source);
                    if (std.mem.eql(u8, name, "quote")) continue;
                    var arity: u32 = if (item.piped_arg != null) 1 else 0;
                    if (findChildOfKind(node, "arguments")) |args| arity += countNonCommentChildren(args);
                    if (findChildOfKind(node, "do_block") != null) arity += 1;
                    if (classifySpecialForm(name, arity) == null) {
                        try emitUnqualifiedImportPairs(out_alloc, scope, name, arity, pairs);
                    }
                } else if (std.mem.eql(u8, tk, "dot")) {
                    if (target.childByFieldName("left")) |left| {
                        if (target.childByFieldName("right")) |right| {
                            if (std.mem.eql(u8, right.kind(), "identifier")) {
                                if (try scope.resolveModuleNode(arena, left, source)) |mod_name| {
                                    try appendUniquePair(out_alloc, pairs, mod_name, right.text(source));
                                }
                            }
                        }
                    }
                }
            }
        }
        if (std.mem.eql(u8, kind, "binary_operator")) {
            if (node.childByFieldName("operator")) |op_node| {
                const op = op_node.text(source);
                if (std.mem.eql(u8, op, "not in")) {
                    try emitUnqualifiedImportPairs(out_alloc, scope, "in", 2, pairs);
                    try emitUnqualifiedImportPairs(out_alloc, scope, "not", 1, pairs);
                } else {
                    try emitUnqualifiedImportPairs(out_alloc, scope, op, 2, pairs);
                }
                if (std.mem.eql(u8, op, "|>")) {
                    const left = node.childByFieldName("left");
                    if (node.childByFieldName("right")) |r| try stack.append(arena, .{ .node = r, .piped_arg = left });
                    if (left) |l| try stack.append(arena, .{ .node = l });
                    continue;
                }
            }
        }
        if (std.mem.eql(u8, kind, "unary_operator")) {
            if (node.childByFieldName("operator")) |op_node| {
                const op = op_node.text(source);
                if (std.mem.eql(u8, op, "&")) {
                    if (unaryOperand(node)) |operand| {
                        if (std.mem.eql(u8, operand.kind(), "integer")) continue;
                        if (parseCaptureRef(operand, source)) |cap| {
                            switch (cap.target) {
                                .unqualified => |cname| {
                                    if (cap.arity) |ca| {
                                        try emitUnqualifiedImportPairs(out_alloc, scope, cname, ca, pairs);
                                    }
                                },
                                .remote => |rem| {
                                    if (rem.right_is_ident) {
                                        if (try scope.resolveModuleNode(arena, rem.left, source)) |mod_name| {
                                            try appendUniquePair(out_alloc, pairs, mod_name, rem.right_name);
                                        }
                                    }
                                    try scanExprPairs(out_alloc, arena, rem.left, scope, source, pairs);
                                },
                            }
                            continue;
                        }
                    }
                } else if (!std.mem.eql(u8, op, "@") and !std.mem.eql(u8, op, "^")) {
                    try emitUnqualifiedImportPairs(out_alloc, scope, op, 1, pairs);
                }
            }
        }
        var idx = node.namedChildCount();
        while (idx > 0) {
            idx -= 1;
            if (node.namedChild(idx)) |child| try stack.append(arena, .{ .node = child });
        }
    }
}

fn collectModuleTree(
    state: *AnalyzeState,
    module_node: ts.Node,
    parsed: ParsedModule,
    parent_target: contract.LocalRef,
    parent_defmodule_index: ?u32,
    parent_path: []const []const u8,
    established_name: ?[]const u8,
    inherited_scope: LexScope,
) Allocator.Error!void {
    const builder = state.builder;
    const arena = state.arena;
    const written = try builder.dupe(parsed.written_alias);

    var module_scope = inherited_scope;
    module_scope.enclosing_module = established_name;
    module_scope.untrusted_form = null;

    var runs: std.ArrayList(ClauseRun) = .empty;
    var ex_unit_defs: std.ArrayList(ExUnitDef) = .empty;
    var struct_def: ?StructDef = null;
    var behaviours: std.ArrayList(BehaviourRef) = .empty;
    var active_run: ?usize = null;
    var withheld_arities: std.ArrayList(AritySpan) = .empty;
    var injected_callbacks: std.ArrayList(NameArity) = .empty;
    var nested_modules: std.ArrayList(NestedModulePending) = .empty;

    switch (parsed.body_kind) {
        .do_block => |block| {
            var forms = block.namedChildren();
            while (forms.next()) |form| {
                try collectContainerFormScratch(
                    state,
                    arena,
                    state.source,
                    form,
                    parsed.kind,
                    established_name,
                    &runs,
                    &ex_unit_defs,
                    &struct_def,
                    &behaviours,
                    &active_run,
                    &withheld_arities,
                    &injected_callbacks,
                    &nested_modules,
                    &module_scope,
                    &state.uncovered,
                    builder,
                );
            }
        },
        .expr => |expr| {
            if (std.mem.eql(u8, expr.kind(), "block")) {
                var forms = expr.namedChildren();
                while (forms.next()) |form| {
                    try collectContainerFormScratch(
                        state,
                        arena,
                        state.source,
                        form,
                        parsed.kind,
                        established_name,
                        &runs,
                        &ex_unit_defs,
                        &struct_def,
                        &behaviours,
                        &active_run,
                        &withheld_arities,
                        &injected_callbacks,
                        &nested_modules,
                        &module_scope,
                        &state.uncovered,
                        builder,
                    );
                }
            } else {
                try collectContainerFormScratch(
                    state,
                    arena,
                    state.source,
                    expr,
                    parsed.kind,
                    established_name,
                    &runs,
                    &ex_unit_defs,
                    &struct_def,
                    &behaviours,
                    &active_run,
                    &withheld_arities,
                    &injected_callbacks,
                    &nested_modules,
                    &module_scope,
                    &state.uncovered,
                    builder,
                );
            }
        },
    }
    if (module_scope.untrusted_form == null) module_scope.untrusted_form = inherited_scope.untrusted_form;

    if (parsed.kind == .defprotocol) {
        if (!hasLocalCoveringRun(runs.items, "impl_for", 1)) {
            try withheld_arities.append(arena, .{ .name = "impl_for", .min_arity = 1, .arity = 1 });
        }
        if (!hasLocalCoveringRun(runs.items, "impl_for!", 1)) {
            try withheld_arities.append(arena, .{ .name = "impl_for!", .min_arity = 1, .arity = 1 });
        }
    } else if (struct_def) |sd| {
        if (sd.is_exception) {
            if (!hasLocalCoveringRun(runs.items, "exception", 1)) {
                try withheld_arities.append(arena, .{ .name = "exception", .min_arity = 1, .arity = 1 });
            }
            if (!hasLocalCoveringRun(runs.items, "message", 1)) {
                try withheld_arities.append(arena, .{ .name = "message", .min_arity = 1, .arity = 1 });
            }
        }
    }

    const exports_closed = module_scope.untrusted_form == null;
    const has_valid_struct = exports_closed and struct_def != null and !struct_def.?.split_or_conflict;

    var labels_buf: [5]model.ExtensionLabel = undefined;
    var label_count: usize = 0;
    labels_buf[label_count] = .{ .key = "elixir.construct", .value = parsed.kind.construct() };
    label_count += 1;
    if (established_name) |full| {
        labels_buf[label_count] = .{ .key = "elixir.module", .value = try builder.dupe(full) };
        label_count += 1;
    }
    labels_buf[label_count] = .{
        .key = exports_label_key,
        .value = if (exports_closed) "closed" else "open",
    };
    label_count += 1;
    if (has_valid_struct) {
        labels_buf[label_count] = .{ .key = struct_label_key, .value = "true" };
        label_count += 1;
    }
    if (withheld_arities.items.len > 0) {
        labels_buf[label_count] = .{
            .key = ambiguous_arities_key,
            .value = try formatAritySpans(builder, withheld_arities.items),
        };
        label_count += 1;
    }

    const container_method: []const u8 = switch (parsed.kind) {
        .defmodule => if (parent_path.len == 0)
            "`defmodule` call directly at the top level of the analyzed source unit"
        else
            "`defmodule` call directly in the `do` block of a covered Elixir module",
        .defprotocol => if (parent_path.len == 0)
            "`defprotocol` call directly at the top level of the analyzed source unit"
        else
            "`defprotocol` call directly in the `do` block of a covered Elixir module",
        .defimpl => if (parent_path.len == 0)
            "`defimpl` call directly at the top level of the analyzed source unit"
        else
            "`defimpl` call directly in the `do` block of a covered Elixir module",
    };

    const module_index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = state.scope,
            .language = .elixir,
            .role = parsed.kind.role(),
            .name = written,
            .signature = null,
            .container_path = parent_path,
        },
        .evidence = evidenceOf(builder, module_node.range(), written),
        .extension = .{
            .namespace = "elixir",
            .labels = try builder.labels(labels_buf[0..label_count]),
        },
        .resolution = .{ .fact = .{ .method = container_method } },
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

    const child_path_buf = try arena.alloc([]const u8, parent_path.len + 1);
    @memcpy(child_path_buf[0..parent_path.len], parent_path);
    child_path_buf[parent_path.len] = written;
    const child_path = try builder.dupeSlice(child_path_buf);

    if (exports_closed) {
        if (struct_def) |*sd| {
            var st_labels: [4]model.ExtensionLabel = undefined;
            var st_label_count: usize = 0;
            st_labels[st_label_count] = .{ .key = "elixir.construct", .value = sd.construct };
            st_label_count += 1;
            if (established_name) |full| {
                st_labels[st_label_count] = .{ .key = "elixir.module", .value = try builder.dupe(full) };
                st_label_count += 1;
            }
            st_labels[st_label_count] = .{ .key = visibility_key, .value = "public" };
            st_label_count += 1;
            if (sd.split_or_conflict) {
                st_labels[st_label_count] = .{ .key = split_key, .value = "true" };
                st_label_count += 1;
            }
            const st_entity = try builder.addEntity(.{
                .kind = .definition,
                .identity = .{
                    .scope = state.scope,
                    .language = .elixir,
                    .role = "struct",
                    .name = "__struct__",
                    .signature = "__struct__/0",
                    .container_path = child_path,
                },
                .evidence = evidenceOf(builder, sd.node.range(), "__struct__"),
                .extension = .{
                    .namespace = "elixir",
                    .labels = try builder.labels(st_labels[0..st_label_count]),
                },
                .resolution = .{ .fact = .{
                    .method = "`defstruct` or `defexception` declaration directly in the `do` block of a covered Elixir module",
                } },
            });
            try builder.addRelationship(.{
                .kind = .defines,
                .source = .{ .entity = module_index },
                .target = .{ .local = st_entity },
                .evidence = evidenceOf(builder, sd.node.range(), "__struct__"),
                .resolution = .{ .fact = .{
                    .method = "declared directly in the `do` block of this Elixir module",
                } },
            });
            sd.entity_index = st_entity;
            state.definitions += 1;
        }
    }

    for (runs.items) |*run| {
        const name = try builder.dupe(run.name);
        const signature = try builder.print("{s}/{d}", .{ name, run.arity });

        var run_labels: [5]model.ExtensionLabel = undefined;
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
        run_labels[run_label_count] = .{
            .key = visibility_key,
            .value = if (run.construct.isPublic()) "public" else "private",
        };
        run_label_count += 1;
        if (run.split_or_conflict) {
            run_labels[run_label_count] = .{ .key = split_key, .value = "true" };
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
                .method = if (parsed.kind == .defprotocol)
                    "`def` protocol signature directly in the `do` block of a covered `defprotocol`"
                else if (run.construct == .defdelegate)
                    "`defdelegate` declaration directly in the `do` block of a covered Elixir module"
                else
                    "covered clause run directly in the `do` block of a covered Elixir module",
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

    if (exports_closed) {
        for (ex_unit_defs.items) |*ex_def| {
            const name = try builder.dupe(ex_def.name);
            const signature = try builder.dupe(ex_def.signature);

            var ex_labels: [4]model.ExtensionLabel = undefined;
            var ex_label_count: usize = 0;
            ex_labels[ex_label_count] = .{ .key = "elixir.construct", .value = ex_def.construct };
            ex_label_count += 1;
            if (established_name) |full| {
                ex_labels[ex_label_count] = .{ .key = "elixir.module", .value = try builder.dupe(full) };
                ex_label_count += 1;
            }
            ex_labels[ex_label_count] = .{
                .key = visibility_key,
                .value = if (ex_def.is_public) "public" else "private",
            };
            ex_label_count += 1;
            if (ex_def.split_or_conflict) {
                ex_labels[ex_label_count] = .{ .key = split_key, .value = "true" };
                ex_label_count += 1;
            }

            const entity_index = try builder.addEntity(.{
                .kind = .definition,
                .identity = .{
                    .scope = state.scope,
                    .language = .elixir,
                    .role = ex_def.role,
                    .name = name,
                    .signature = signature,
                    .container_path = child_path,
                },
                .evidence = evidenceOf(builder, ex_def.node.range(), name),
                .extension = .{
                    .namespace = "elixir",
                    .labels = try builder.labels(ex_labels[0..ex_label_count]),
                },
                .resolution = .{ .fact = .{
                    .method = if (std.mem.eql(u8, ex_def.role, "test"))
                        "`ExUnit.Case` `test` macro declaration in a covered test module"
                    else
                        "`ExUnit.Callbacks` callback declaration in a covered test module",
                } },
            });
            try builder.addRelationship(.{
                .kind = .defines,
                .source = .{ .entity = module_index },
                .target = .{ .local = entity_index },
                .evidence = evidenceOf(builder, ex_def.node.range(), name),
                .resolution = .{ .fact = .{
                    .method = "declared in this `ExUnit.Case` test module",
                } },
            });
            ex_def.entity_index = entity_index;
            state.definitions += 1;
        }
    }

    const impl_header: ?ImplHeader = if (parsed.kind == .defimpl and parsed.impl_proto_node != null) .{
        .call_node = module_node,
        .proto_node = parsed.impl_proto_node.?,
        .for_node = parsed.impl_for_node,
        .parent_defmodule_index = parent_defmodule_index,
        .scope = inherited_scope,
    } else null;

    try state.modules.append(arena, .{
        .kind = parsed.kind,
        .written = written,
        .established_name = if (established_name) |full| try builder.dupe(full) else null,
        .module_index = module_index,
        .untrusted_form = module_scope.untrusted_form,
        .has_struct = has_valid_struct,
        .struct_def = if (exports_closed) struct_def else null,
        .impl_header = impl_header,
        .behaviours = if (exports_closed) behaviours.items else &.{},
        .runs = runs.items,
        .ex_unit_defs = if (exports_closed) ex_unit_defs.items else &.{},
        .withheld_arities = withheld_arities.items,
        .injected_callbacks = injected_callbacks.items,
    });

    const child_defmod_idx: ?u32 = if (parsed.kind == .defmodule) module_index else null;
    for (nested_modules.items) |nested| {
        try collectModuleTree(
            state,
            nested.node,
            nested.parsed,
            .{ .entity = module_index },
            child_defmod_idx,
            child_path,
            nested.established_name,
            nested.inherited_scope,
        );
    }
}

fn formatAritySpans(builder: *contract.BatchBuilder, spans: []const AritySpan) Allocator.Error![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(builder.gpa);
    for (spans, 0..) |span, idx| {
        if (idx > 0) try buf.append(builder.gpa, ',');
        const piece = try builder.print("{s}/{d}..{d}", .{ span.name, span.min_arity, span.arity });
        try buf.appendSlice(builder.gpa, piece);
    }
    return builder.dupe(buf.items);
}

fn collectContainerFormScratch(
    state: ?*AnalyzeState,
    arena: Allocator,
    source: []const u8,
    form: ts.Node,
    container_kind: ContainerKind,
    established_name: ?[]const u8,
    runs: *std.ArrayList(ClauseRun),
    ex_unit_defs: *std.ArrayList(ExUnitDef),
    struct_def: *?StructDef,
    behaviours: *std.ArrayList(BehaviourRef),
    active_run: *?usize,
    withheld_arities: *std.ArrayList(AritySpan),
    injected_callbacks: *std.ArrayList(NameArity),
    nested_modules: *std.ArrayList(NestedModulePending),
    module_scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!void {
    if (container_kind == .defprotocol) {
        return collectProtocolFormScratch(arena, source, form, runs, active_run, module_scope, uncovered, builder);
    }
    return collectModuleFormScratch(
        state,
        arena,
        source,
        form,
        container_kind,
        established_name,
        runs,
        ex_unit_defs,
        struct_def,
        behaviours,
        active_run,
        withheld_arities,
        injected_callbacks,
        nested_modules,
        module_scope,
        uncovered,
        builder,
    );
}

fn collectProtocolFormScratch(
    arena: Allocator,
    source: []const u8,
    form: ts.Node,
    runs: *std.ArrayList(ClauseRun),
    active_run: *?usize,
    module_scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!void {
    if (isComment(form)) return;
    if (moduleAttributeName(form, source)) |attr_name| {
        if (std.mem.eql(u8, attr_name, "before_compile") and module_scope.untrusted_form == null) {
            module_scope.untrusted_form = "@before_compile";
        }
        if (!isDocAttribute(attr_name) and !std.mem.eql(u8, attr_name, "fallback_to_any")) {
            uncovered.note("module_attribute", .module_body);
        }
        return;
    }

    if (parseClause(form, source, false)) |base_clause| {
        if (module_scope.untrusted_form != null) return;
        active_run.* = null;
        if (base_clause.construct == .def and base_clause.body == .none and base_clause.guard == null and base_clause.arity >= 1) {
            var clause = base_clause;
            clause.scope = module_scope.*;
            for (runs.items) |*existing| {
                if (existing.arity == clause.arity and std.mem.eql(u8, existing.name, clause.name)) {
                    existing.split_or_conflict = true;
                    if (builder) |b| {
                        try b.addDiagnostic(.unsupported_construct, try b.print(
                            "duplicate protocol `def` signature for `{s}/{d}`",
                            .{ clause.name, clause.arity },
                        ));
                    }
                    return;
                }
            }
            var run: ClauseRun = .{
                .construct = .def,
                .name = clause.name,
                .arity = clause.arity,
                .min_arity = clause.min_arity,
                .first_node = clause.node,
                .last_node = clause.node,
            };
            try run.clauses.append(arena, clause);
            try runs.append(arena, run);
            return;
        }
        uncovered.note(base_clause.construct.tag(), .module_body);
        return;
    }

    active_run.* = null;
    const consumed = try observeScopeForm(arena, form, source, module_scope, null, null);
    if (!consumed) {
        uncovered.note(uncoveredKind(form, source), .module_body);
    }
}

fn collectModuleFormScratch(
    state: ?*AnalyzeState,
    arena: Allocator,
    source: []const u8,
    form: ts.Node,
    container_kind: ContainerKind,
    established_name: ?[]const u8,
    runs: *std.ArrayList(ClauseRun),
    ex_unit_defs: *std.ArrayList(ExUnitDef),
    struct_def: *?StructDef,
    behaviours: *std.ArrayList(BehaviourRef),
    active_run: *?usize,
    withheld_arities: *std.ArrayList(AritySpan),
    injected_callbacks: *std.ArrayList(NameArity),
    nested_modules: *std.ArrayList(NestedModulePending),
    module_scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!void {
    if (isComment(form)) return;

    if (parseBehaviourAttr(form, source, module_scope.*)) |beh| {
        if (module_scope.untrusted_form == null) {
            try behaviours.append(arena, beh);
        }
        return;
    }

    if (moduleAttributeName(form, source)) |attr_name| {
        if (std.mem.eql(u8, attr_name, "before_compile") and module_scope.untrusted_form == null) {
            module_scope.untrusted_form = "@before_compile";
        }
        if (!isDocAttribute(attr_name) and !(module_scope.ex_unit_case and isExUnitTagAttribute(attr_name))) {
            uncovered.note("module_attribute", .module_body);
        }
        return;
    }

    if (try parseContainers(arena, form, source, container_kind == .defmodule)) |nested_list| {
        if (module_scope.untrusted_form != null) return;
        active_run.* = null;
        const est_list = try arena.alloc(?[]const u8, nested_list.len);
        for (nested_list, 0..) |nested, idx| {
            est_list[idx] = switch (nested.kind) {
                .defmodule, .defprotocol => try establishNestedModuleName(
                    arena,
                    nested.written_alias,
                    established_name,
                ),
                .defimpl => try establishDefimplNameScratch(arena, nested, module_scope.*, established_name, source),
            };
        }
        if (nested_list.len > 1 and hasDuplicateCanonicalName(est_list)) {
            uncovered.note("defimpl", .module_body);
            return;
        }
        for (nested_list, 0..) |nested, idx| {
            const nested_established = est_list[idx];
            try nested_modules.append(arena, .{
                .node = form,
                .parsed = nested,
                .established_name = nested_established,
                .inherited_scope = module_scope.*,
            });
            // Elixir auto-aliases `First -> Outer.First` in `Outer` after a nested
            // non-`Elixir.`-prefixed `defmodule` or `defprotocol` `First.Rest`.
            if (nested.kind != .defimpl) {
                const norm = try normalizeAliasText(arena, nested.written_alias);
                if (!std.mem.startsWith(u8, norm, "Elixir.")) {
                    const first = firstAliasSegment(norm);
                    const target = if (established_name) |est|
                        try std.fmt.allocPrint(arena, "{s}.{s}", .{ est, first })
                    else
                        null;
                    module_scope.aliases = try putAliasBinding(arena, module_scope.aliases, first, target);
                }
            }
        }
        return;
    }

    if (container_kind == .defmodule) {
        if (parseStructDef(form, source, module_scope.*)) |parsed_st| {
            if (module_scope.untrusted_form != null) return;
            active_run.* = null;
            if (struct_def.*) |*existing_st| {
                existing_st.split_or_conflict = true;
                if (builder) |b| {
                    try b.addDiagnostic(.unsupported_construct, try b.print(
                        "duplicate `{s}` declaration in module",
                        .{parsed_st.construct},
                    ));
                }
            } else {
                struct_def.* = parsed_st;
            }
            return;
        }
    }

    if (parseClause(form, source, false)) |base_clause| {
        if (module_scope.untrusted_form != null) return;
        var clause = base_clause;
        clause.scope = module_scope.*;
        if (active_run.*) |idx| {
            const current = &runs.items[idx];
            if (current.construct == clause.construct and
                current.arity == clause.arity and
                std.mem.eql(u8, current.name, clause.name))
            {
                current.last_node = clause.node;
                if (clause.min_arity < current.min_arity) current.min_arity = clause.min_arity;
                try current.clauses.append(arena, clause);
                return;
            }
        }

        for (runs.items) |*existing| {
            if (existing.arity == clause.arity and std.mem.eql(u8, existing.name, clause.name)) {
                existing.split_or_conflict = true;
                active_run.* = null;
                if (builder) |b| {
                    try b.addDiagnostic(.unsupported_construct, try b.print(
                        "split or conflicting `{s}` clause for `{s}/{d}` after an earlier run",
                        .{ clause.construct.tag(), clause.name, clause.arity },
                    ));
                }
                return;
            }
        }

        // A clause defined after an OTP `use` for one of that `use`'s injected
        // callbacks overrides the injected default, so remove it from
        // `injected_callbacks` for `import ..., only:` checks.
        removeCallback(injected_callbacks, clause.name, clause.arity);

        var run: ClauseRun = .{
            .construct = clause.construct,
            .name = clause.name,
            .arity = clause.arity,
            .min_arity = clause.min_arity,
            .first_node = clause.node,
            .last_node = clause.node,
        };
        try run.clauses.append(arena, clause);
        try runs.append(arena, run);
        active_run.* = runs.items.len - 1;
        return;
    }

    if (parseDefdelegate(form, source, module_scope.*)) |parsed_del| {
        if (module_scope.untrusted_form != null) return;
        active_run.* = null;
        for (runs.items) |*existing| {
            if (existing.arity == parsed_del.arity and std.mem.eql(u8, existing.name, parsed_del.name)) {
                existing.split_or_conflict = true;
                if (builder) |b| {
                    try b.addDiagnostic(.unsupported_construct, try b.print(
                        "split or conflicting `defdelegate` clause for `{s}/{d}` after an earlier run",
                        .{ parsed_del.name, parsed_del.arity },
                    ));
                }
                return;
            }
        }
        removeCallback(injected_callbacks, parsed_del.name, parsed_del.arity);
        try runs.append(arena, .{
            .construct = .defdelegate,
            .name = parsed_del.name,
            .arity = parsed_del.arity,
            .min_arity = parsed_del.min_arity,
            .first_node = form,
            .last_node = form,
            .delegate = parsed_del.info,
        });
        return;
    }

    // `ExUnit.Case` module forms (`test`, `setup`, `setup_all`, `describe`).
    if (module_scope.untrusted_form == null and module_scope.ex_unit_case) {
        if (try tryCollectExUnitForm(
            arena,
            source,
            form,
            null,
            runs.items,
            ex_unit_defs,
            withheld_arities,
            module_scope,
            uncovered,
            builder,
        )) {
            active_run.* = null;
            return;
        }
    }

    // Isolated module-level `if`, `unless`, or `for` region holding only
    // comments, doc attributes, and literal `def`/`defp` clauses (ADR 019 §3).
    if (module_scope.untrusted_form == null) {
        if (try tryCollectIsolatedRegion(state, arena, form, source, runs.items, module_scope.*, withheld_arities)) |region_kind| {
            active_run.* = null;
            uncovered.note(region_kind, .module_body);
            return;
        }
    }

    active_run.* = null;
    const consumed = try observeScopeForm(
        arena,
        form,
        source,
        module_scope,
        runs.items,
        injected_callbacks,
    );
    if (!consumed) {
        uncovered.note(uncoveredKind(form, source), .module_body);
    }
}

fn isExUnitTagAttribute(name: []const u8) bool {
    return std.mem.eql(u8, name, "tag") or
        std.mem.eql(u8, name, "describetag") or
        std.mem.eql(u8, name, "moduletag");
}

fn hasLocalCoveringRun(runs: []const ClauseRun, name: []const u8, arity: u32) bool {
    for (runs) |run| {
        if (std.mem.eql(u8, run.name, name) and arity >= run.min_arity and arity <= run.arity) return true;
    }
    return false;
}

fn tryCollectExUnitForm(
    arena: Allocator,
    source: []const u8,
    node: ts.Node,
    describe_group: ?[]const u8,
    runs: []const ClauseRun,
    ex_unit_defs: *std.ArrayList(ExUnitDef),
    withheld_arities: *std.ArrayList(AritySpan),
    scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!bool {
    if (!std.mem.eql(u8, node.kind(), "call")) return false;
    const target = node.childByFieldName("target") orelse return false;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return false;
    const name = target.text(source);

    const arguments = findChildOfKind(node, "arguments");
    const do_block = findChildOfKind(node, "do_block");
    var arity: u32 = 0;
    if (arguments) |args| arity += countNonCommentChildren(args);
    if (do_block != null) arity += 1;

    if (std.mem.eql(u8, name, "test") and arity >= 1 and arity <= 3 and
        !hasLocalCoveringRun(runs, "test", arity) and
        scope.hasActiveExUnitImport("ExUnit.Case", "test", arity))
    {
        if (try parseExUnitTest(arena, node, arguments, do_block, arity, describe_group, scope.*, source)) |parsed_test| {
            for (ex_unit_defs.items) |*existing| {
                if (std.mem.eql(u8, existing.role, "test") and std.mem.eql(u8, existing.name, parsed_test.name)) {
                    existing.split_or_conflict = true;
                    if (builder) |b| {
                        try b.addDiagnostic(.unsupported_construct, try b.print(
                            "duplicate ExUnit `test` `{s}` in module",
                            .{parsed_test.name},
                        ));
                    }
                    return true;
                }
            }
            try ex_unit_defs.append(arena, parsed_test);
        } else {
            uncovered.note("test", .module_body);
        }
        return true;
    }

    if ((std.mem.eql(u8, name, "setup") or (describe_group == null and std.mem.eql(u8, name, "setup_all"))) and
        (arity == 1 or arity == 2) and
        !hasLocalCoveringRun(runs, name, arity) and
        scope.hasActiveExUnitImport("ExUnit.Callbacks", name, arity))
    {
        if (try parseExUnitSetup(arena, node, name, arguments, do_block, arity, describe_group, scope.*, source)) |parsed_setup| {
            try ex_unit_defs.append(arena, parsed_setup);
        } else {
            uncovered.note(name, .module_body);
        }
        return true;
    }

    if (describe_group == null and std.mem.eql(u8, name, "describe") and arity == 2 and
        !hasLocalCoveringRun(runs, "describe", 2) and
        scope.hasActiveExUnitImport("ExUnit.Case", "describe", 2))
    {
        try collectExUnitDescribe(arena, source, node, arguments, do_block, runs, ex_unit_defs, withheld_arities, scope, uncovered, builder);
        return true;
    }

    return false;
}

fn parseExUnitTest(
    arena: Allocator,
    node: ts.Node,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
    arity: u32,
    describe_group: ?[]const u8,
    scope: LexScope,
    source: []const u8,
) Allocator.Error!?ExUnitDef {
    const args = arguments orelse return null;
    const desc_node = nthNonCommentChild(args, 0) orelse return null;
    const desc = (try extractPlainString(arena, desc_node, source)) orelse return null;

    var guard: ?ts.Node = null;
    var body: ClauseBody = .none;

    if (arity == 1) {
        if (do_block != null) return null;
        body = .none;
    } else if (arity == 2) {
        if (do_block) |block| {
            if (findChildOfKind(block, "stab_clause") != null) return null;
            body = .{ .do_block = block };
        } else {
            const kw = nthNonCommentChild(args, 1) orelse return null;
            if (!std.mem.eql(u8, kw.kind(), "keywords") or !hasDoKeyword(kw, source)) return null;
            body = .{ .keywords = kw };
        }
    } else if (arity == 3) {
        const ctx_arg = nthNonCommentChild(args, 1) orelse return null;
        if (isBinaryOp(ctx_arg, source, "when")) {
            guard = ctx_arg.childByFieldName("right");
        }
        if (do_block) |block| {
            if (findChildOfKind(block, "stab_clause") != null) return null;
            body = .{ .do_block = block };
        } else {
            const kw = nthNonCommentChild(args, 2) orelse return null;
            if (!std.mem.eql(u8, kw.kind(), "keywords") or !hasDoKeyword(kw, source)) return null;
            body = .{ .keywords = kw };
        }
    } else return null;

    const full_name = if (describe_group) |grp|
        try std.fmt.allocPrint(arena, "test {s} {s}", .{ grp, desc })
    else
        try std.fmt.allocPrint(arena, "test {s}", .{desc});
    const sig = try std.fmt.allocPrint(arena, "{s}/1", .{full_name});

    return .{
        .role = "test",
        .construct = "test",
        .is_public = true,
        .name = full_name,
        .signature = sig,
        .node = node,
        .body = if (arity == 1) .none else .{ .clause_body = .{ .guard = guard, .body = body } },
        .scope = scope,
    };
}

fn parseExUnitSetup(
    arena: Allocator,
    node: ts.Node,
    name: []const u8,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
    arity: u32,
    describe_group: ?[]const u8,
    scope: LexScope,
    source: []const u8,
) Allocator.Error!?ExUnitDef {
    const sig = if (describe_group) |grp|
        try std.fmt.allocPrint(arena, "{s} ({s})/1", .{ name, grp })
    else
        try std.fmt.allocPrint(arena, "{s}/1", .{name});

    if (do_block) |block| {
        if (findChildOfKind(block, "stab_clause") != null) return null;
        var guard: ?ts.Node = null;
        if (arity == 2) {
            const args = arguments orelse return null;
            const ctx_arg = nthNonCommentChild(args, 0) orelse return null;
            if (isBinaryOp(ctx_arg, source, "when")) {
                guard = ctx_arg.childByFieldName("right");
            }
        }
        return .{
            .role = "callback",
            .construct = name,
            .is_public = false,
            .name = name,
            .signature = sig,
            .node = node,
            .body = .{ .clause_body = .{ .guard = guard, .body = .{ .do_block = block } } },
            .scope = scope,
        };
    }

    const args = arguments orelse return null;
    if (arity == 2) {
        const ctx_arg = nthNonCommentChild(args, 0) orelse return null;
        const kw = nthNonCommentChild(args, 1) orelse return null;
        if (!std.mem.eql(u8, kw.kind(), "keywords") or !hasDoKeyword(kw, source)) return null;
        const guard = if (isBinaryOp(ctx_arg, source, "when")) ctx_arg.childByFieldName("right") else null;
        return .{
            .role = "callback",
            .construct = name,
            .is_public = false,
            .name = name,
            .signature = sig,
            .node = node,
            .body = .{ .clause_body = .{ .guard = guard, .body = .{ .keywords = kw } } },
            .scope = scope,
        };
    }

    // `arity == 1` without `do_block`: either `setup(do: ...)` or callback
    // atom/tuple/list (`setup :cb`, `setup {Mod, :cb}`, `setup [:a, {M, :b}]`).
    const only_arg = nthNonCommentChild(args, 0) orelse return null;
    if (std.mem.eql(u8, only_arg.kind(), "keywords") and hasDoKeyword(only_arg, source)) {
        return .{
            .role = "callback",
            .construct = name,
            .is_public = false,
            .name = name,
            .signature = sig,
            .node = node,
            .body = .{ .clause_body = .{ .guard = null, .body = .{ .keywords = only_arg } } },
            .scope = scope,
        };
    }

    var cb_items: std.ArrayList(SetupCallbackItem) = .empty;
    if (std.mem.eql(u8, only_arg.kind(), "list")) {
        var iter = only_arg.namedChildren();
        while (iter.next()) |elem| {
            if (isComment(elem)) continue;
            try cb_items.append(arena, parseSingleCallbackItem(elem, source));
        }
    } else {
        try cb_items.append(arena, parseSingleCallbackItem(only_arg, source));
    }

    return .{
        .role = "callback",
        .construct = name,
        .is_public = false,
        .name = name,
        .signature = sig,
        .node = node,
        .body = .{ .callback_items = cb_items.items },
        .scope = scope,
    };
}

fn parseSingleCallbackItem(node: ts.Node, source: []const u8) SetupCallbackItem {
    if (extractPlainAtomName(node, source)) |atom_name| {
        return .{ .local_atom = .{ .atom_node = node, .name = atom_name } };
    }
    if (std.mem.eql(u8, node.kind(), "tuple") and countNonCommentChildren(node) == 2) {
        const mod_node = nthNonCommentChild(node, 0).?;
        const atom_node = nthNonCommentChild(node, 1).?;
        if (extractPlainAtomName(atom_node, source)) |fun_name| {
            return .{ .remote_tuple = .{
                .tuple_node = node,
                .mod_node = mod_node,
                .fun_name = fun_name,
            } };
        }
    }
    return .{ .dynamic = node };
}

fn collectExUnitDescribe(
    arena: Allocator,
    source: []const u8,
    node: ts.Node,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
    runs: []const ClauseRun,
    ex_unit_defs: *std.ArrayList(ExUnitDef),
    withheld_arities: *std.ArrayList(AritySpan),
    module_scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!void {
    const args = arguments orelse {
        uncovered.note("describe", .module_body);
        return;
    };
    const head_node = nthNonCommentChild(args, 0) orelse {
        uncovered.note("describe", .module_body);
        return;
    };
    const group_opt = try extractPlainString(arena, head_node, source);

    const body_container: ts.Node = if (do_block) |block| blk: {
        if (hasExtraBlockSectionsOrStab(block)) {
            uncovered.note("describe", .module_body);
            return;
        }
        break :blk block;
    } else blk: {
        const kw = nthNonCommentChild(args, 1) orelse {
            uncovered.note("describe", .module_body);
            return;
        };
        if (!std.mem.eql(u8, kw.kind(), "keywords")) {
            uncovered.note("describe", .module_body);
            return;
        }
        break :blk singleDoKeywordValue(kw, source) orelse {
            uncovered.note("describe", .module_body);
            return;
        };
    };

    if (group_opt == null) {
        uncovered.note("describe", .module_body);
    }

    var desc_scope = module_scope.*;
    const ck = body_container.kind();
    if (std.mem.eql(u8, ck, "do_block") or std.mem.eql(u8, ck, "block")) {
        var iter = body_container.namedChildren();
        while (iter.next()) |stmt| {
            try collectDescribeStmt(arena, source, stmt, group_opt, runs, ex_unit_defs, withheld_arities, module_scope, &desc_scope, uncovered, builder);
        }
    } else {
        try collectDescribeStmt(arena, source, body_container, group_opt, runs, ex_unit_defs, withheld_arities, module_scope, &desc_scope, uncovered, builder);
    }
    _ = node;
}

fn collectDescribeStmt(
    arena: Allocator,
    source: []const u8,
    stmt: ts.Node,
    group_opt: ?[]const u8,
    runs: []const ClauseRun,
    ex_unit_defs: *std.ArrayList(ExUnitDef),
    withheld_arities: *std.ArrayList(AritySpan),
    module_scope: *LexScope,
    desc_scope: *LexScope,
    uncovered: *Uncovered,
    builder: ?*contract.BatchBuilder,
) Allocator.Error!void {
    if (isComment(stmt)) return;
    if (moduleAttributeName(stmt, source)) |attr| {
        if (std.mem.eql(u8, attr, "before_compile") or
            std.mem.eql(u8, attr, "on_definition") or
            std.mem.eql(u8, attr, "after_compile") or
            std.mem.eql(u8, attr, "after_verify"))
        {
            if (module_scope.untrusted_form == null) module_scope.untrusted_form = "@before_compile";
        } else if (!isDocAttribute(attr) and !isExUnitTagAttribute(attr)) {
            uncovered.note("module_attribute", .module_body);
        }
        return;
    }

    if (desc_scope.untrusted_form == null) {
        if (group_opt) |grp| {
            if (try tryCollectExUnitForm(arena, source, stmt, grp, runs, ex_unit_defs, withheld_arities, desc_scope, uncovered, builder)) {
                return;
            }
        } else if (std.mem.eql(u8, stmt.kind(), "call")) {
            if (stmt.childByFieldName("target")) |ct| {
                if (std.mem.eql(u8, ct.kind(), "identifier")) {
                    const cname = ct.text(source);
                    if (std.mem.eql(u8, cname, "test") or std.mem.eql(u8, cname, "setup")) return;
                }
            }
        }
    }

    if (parseClause(stmt, source, true)) |clause| {
        if (clause.construct.isFunction() and !clause.has_unquote_splicing) {
            const min_arity = if (clause.unquoted_params >= clause.min_arity) 0 else clause.min_arity - clause.unquoted_params;
            try withheld_arities.append(arena, .{ .name = clause.name, .min_arity = min_arity, .arity = clause.arity });
            uncovered.note(clause.construct.tag(), .module_body);
            return;
        }
        if (module_scope.untrusted_form == null) module_scope.untrusted_form = clause.construct.tag();
        uncovered.note(clause.construct.tag(), .module_body);
        return;
    }

    const consumed = try observeScopeForm(arena, stmt, source, desc_scope, null, null);
    if (desc_scope.untrusted_form != null and module_scope.untrusted_form == null) {
        module_scope.untrusted_form = desc_scope.untrusted_form;
    }
    if (!consumed) {
        uncovered.note(uncoveredKind(stmt, source), .module_body);
    }
}

fn extractPlainString(arena: Allocator, node: ts.Node, source: []const u8) Allocator.Error!?[]const u8 {
    if (!std.mem.eql(u8, node.kind(), "string")) return null;
    const raw = node.text(source);
    if (raw.len < 2 or raw[0] != '"' or std.mem.startsWith(u8, raw, "\"\"\"")) return null;
    if (findChildOfKind(node, "interpolation") != null) return null;

    var buf: std.ArrayList(u8) = .empty;
    var iter = node.namedChildren();
    while (iter.next()) |child| {
        const ck = child.kind();
        if (std.mem.eql(u8, ck, "quoted_content")) {
            try buf.appendSlice(arena, child.text(source));
        } else if (std.mem.eql(u8, ck, "escape_sequence")) {
            try appendDecodedEscape(arena, &buf, child.text(source));
        } else {
            return null;
        }
    }
    return buf.items;
}

fn appendDecodedEscape(arena: Allocator, buf: *std.ArrayList(u8), esc: []const u8) Allocator.Error!void {
    if (esc.len < 2 or esc[0] != '\\') return;
    switch (esc[1]) {
        'a' => try buf.append(arena, 0x07),
        'b' => try buf.append(arena, 0x08),
        'd' => try buf.append(arena, 0x7f),
        'e' => try buf.append(arena, 0x1b),
        'f' => try buf.append(arena, 0x0c),
        'n' => try buf.append(arena, '\n'),
        'r' => try buf.append(arena, '\r'),
        's' => try buf.append(arena, ' '),
        't' => try buf.append(arena, '\t'),
        'v' => try buf.append(arena, 0x0b),
        '0' => try buf.append(arena, 0x00),
        '\n' => {},
        '\r' => {},
        'x' => {
            const hex = if (esc.len >= 4 and esc[2] == '{' and esc[esc.len - 1] == '}')
                esc[3 .. esc.len - 1]
            else
                esc[2..];
            if (std.fmt.parseInt(u21, hex, 16) catch null) |cp| {
                var u8_buf: [4]u8 = undefined;
                if (std.unicode.utf8Encode(cp, &u8_buf) catch null) |len| {
                    try buf.appendSlice(arena, u8_buf[0..len]);
                    return;
                }
            }
            try buf.appendSlice(arena, esc);
        },
        'u' => {
            const hex = if (esc.len >= 4 and esc[2] == '{' and esc[esc.len - 1] == '}')
                esc[3 .. esc.len - 1]
            else
                esc[2..];
            if (std.fmt.parseInt(u21, hex, 16) catch null) |cp| {
                var u8_buf: [4]u8 = undefined;
                if (std.unicode.utf8Encode(cp, &u8_buf) catch null) |len| {
                    try buf.appendSlice(arena, u8_buf[0..len]);
                    return;
                }
            }
            try buf.appendSlice(arena, esc);
        },
        else => |ch| try buf.append(arena, ch),
    }
}

fn removeCallback(list: *std.ArrayList(NameArity), name: []const u8, arity: u32) void {
    var i: usize = 0;
    while (i < list.items.len) {
        if (list.items[i].arity == arity and std.mem.eql(u8, list.items[i].name, name)) {
            _ = list.orderedRemove(i);
        } else {
            i += 1;
        }
    }
}

/// Attempts to recognize an isolated module-level `if`, `unless`, or `for`
/// block whose branches contain only comments, doc attributes, and literal
/// `def`/`defp` clauses without `unquote_splicing`. Appends each region clause's
/// conservative arity span to `withheld_arities` and returns the construct name
/// when matched.
fn tryCollectIsolatedRegion(
    state: ?*AnalyzeState,
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    existing_runs: []const ClauseRun,
    scope: LexScope,
    withheld_arities: *std.ArrayList(AritySpan),
) Allocator.Error!?[]const u8 {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    const name = target.text(source);

    const arguments = findChildOfKind(node, "arguments");
    const do_block = findChildOfKind(node, "do_block");
    var arity: u32 = 0;
    if (arguments) |args| arity += countNonCommentChildren(args);
    if (do_block != null) arity += 1;

    var branch_containers: [2]ts.Node = undefined;
    var container_count: usize = 0;

    if (std.mem.eql(u8, name, "for")) {
        if (arity < 2 or do_block == null) return null;
        if (hasExtraBlockSectionsOrStab(do_block.?)) return null;
        branch_containers[0] = do_block.?;
        container_count = 1;
    } else if (std.mem.eql(u8, name, "if") or std.mem.eql(u8, name, "unless")) {
        if (arity != 2) return null;
        const allowed = if (state) |s|
            try allowsRule4WithState(s, scope, name, 2)
        else
            scope.allowsRule4ForPairScan(name, 2);
        if (!allowed) return null;
        for (existing_runs) |run| {
            if (std.mem.eql(u8, run.name, name) and 2 >= run.min_arity and 2 <= run.arity) return null;
        }
        if (do_block) |block| {
            if (hasNonElseExtraSectionsOrStab(block)) return null;
            branch_containers[container_count] = block;
            container_count += 1;
            var children = block.namedChildren();
            while (children.next()) |child| {
                if (std.mem.eql(u8, child.kind(), "else_block")) {
                    if (container_count >= branch_containers.len) return null;
                    branch_containers[container_count] = child;
                    container_count += 1;
                }
            }
        } else {
            const args = arguments orelse return null;
            if (countNonCommentChildren(args) != 2) return null;
            const kw = nthNonCommentChild(args, 1) orelse return null;
            if (!std.mem.eql(u8, kw.kind(), "keywords")) return null;
            var pairs = kw.namedChildren();
            var saw_do = false;
            while (pairs.next()) |pair| {
                if (isComment(pair)) continue;
                if (!std.mem.eql(u8, pair.kind(), "pair")) return null;
                const key_name = keywordPairName(pair, source) orelse return null;
                const val = pair.childByFieldName("value") orelse return null;
                if (std.mem.eql(u8, key_name, "do")) {
                    saw_do = true;
                } else if (!std.mem.eql(u8, key_name, "else")) {
                    return null;
                }
                if (container_count >= 2) return null;
                branch_containers[container_count] = val;
                container_count += 1;
            }
            if (!saw_do) return null;
        }
    } else {
        return null;
    }

    var pending_spans: std.ArrayList(AritySpan) = .empty;
    for (branch_containers[0..container_count]) |container| {
        if (!try collectRegionBranchSpans(arena, container, source, &pending_spans)) return null;
    }

    try withheld_arities.appendSlice(arena, pending_spans.items);
    return name;
}

fn collectRegionBranchSpans(
    arena: Allocator,
    container: ts.Node,
    source: []const u8,
    out_spans: *std.ArrayList(AritySpan),
) Allocator.Error!bool {
    const ck = container.kind();
    if (std.mem.eql(u8, ck, "do_block") or std.mem.eql(u8, ck, "else_block") or std.mem.eql(u8, ck, "block")) {
        var iter = container.namedChildren();
        while (iter.next()) |stmt| {
            if (isComment(stmt)) continue;
            if (std.mem.eql(u8, stmt.kind(), "else_block")) continue;
            if (!try checkSingleRegionStmt(arena, stmt, source, out_spans)) return false;
        }
        return true;
    }
    return checkSingleRegionStmt(arena, container, source, out_spans);
}

fn checkSingleRegionStmt(
    arena: Allocator,
    stmt: ts.Node,
    source: []const u8,
    out_spans: *std.ArrayList(AritySpan),
) Allocator.Error!bool {
    if (isComment(stmt)) return true;
    if (moduleAttributeName(stmt, source)) |attr| {
        return isDocAttribute(attr);
    }
    const clause = parseClause(stmt, source, true) orelse return false;
    if (!clause.construct.isFunction() or clause.construct == .defdelegate) return false;
    if (clause.has_unquote_splicing) return false;
    const min_arity = if (clause.unquoted_params >= clause.min_arity)
        0
    else
        clause.min_arity - clause.unquoted_params;
    try out_spans.append(arena, .{
        .name = clause.name,
        .min_arity = min_arity,
        .arity = clause.arity,
    });
    return true;
}

/// Observes a non-definition form at top level or in a module body. Returns
/// `true` when the form is a consumed covered directive (`alias`, `require`,
/// covered `import ..., only:`, or allowlisted OTP/`ExUnit.Case` `use`) and
/// needs no `unsupported_construct` diagnostic, or `false` when it should be
/// counted as uncovered.
fn observeScopeForm(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *LexScope,
    module_runs: ?[]ClauseRun,
    injected_callbacks: ?*std.ArrayList(NameArity),
) Allocator.Error!bool {
    if (moduleAttributeName(node, source)) |attr_name| {
        if (std.mem.eql(u8, attr_name, "before_compile") and scope.untrusted_form == null) {
            scope.untrusted_form = "@before_compile";
        }
        return false;
    }
    if (!std.mem.eql(u8, node.kind(), "call")) return false;

    const target = node.childByFieldName("target") orelse {
        if (scope.untrusted_form == null) scope.untrusted_form = "call";
        return false;
    };
    if (!std.mem.eql(u8, target.kind(), "identifier")) {
        if (scope.untrusted_form == null) scope.untrusted_form = target.text(source);
        return false;
    }

    const name = target.text(source);
    if (std.mem.eql(u8, name, "use")) {
        if (module_runs != null and scope.untrusted_form == null) {
            if (try tryApplyAllowedUse(arena, node, source, scope, module_runs.?, injected_callbacks.?)) {
                return true;
            }
        }
        if (scope.untrusted_form == null) scope.untrusted_form = "use";
        return false;
    }
    if (std.mem.eql(u8, name, "require")) {
        return observeRequireDirective(arena, node, source, scope);
    }
    if (std.mem.eql(u8, name, "alias")) {
        return observeAliasDirective(arena, node, source, scope);
    }
    if (std.mem.eql(u8, name, "import")) {
        return observeImportDirective(arena, node, source, scope);
    }

    if (scope.ex_unit_case and isPermittedExUnitModuleForm(node, name, source)) {
        return false;
    }

    if (!isKnownModuleLevelForm(name)) {
        if (scope.untrusted_form == null) scope.untrusted_form = name;
    }
    return false;
}

fn tryApplyAllowedUse(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *LexScope,
    runs: []ClauseRun,
    injected_callbacks: *std.ArrayList(NameArity),
) Allocator.Error!bool {
    if (findChildOfKind(node, "do_block") != null) return false;
    const arguments = findChildOfKind(node, "arguments") orelse return false;
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count < 1 or arg_count > 2) return false;

    const first = nthNonCommentChild(arguments, 0) orelse return false;
    if (!std.mem.eql(u8, first.kind(), "alias")) return false;
    if (arg_count == 2) {
        const opts = nthNonCommentChild(arguments, 1) orelse return false;
        if (!isLiteralKeywordList(opts, source)) return false;
    }

    const resolved = (try scope.resolveModuleNode(arena, first, source)) orelse return false;

    const callbacks: []const NameArity = if (std.mem.eql(u8, resolved, "GenServer")) blk: {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "GenServer");
        break :blk &genserver_callbacks;
    } else if (std.mem.eql(u8, resolved, "Supervisor")) blk: {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "Supervisor");
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "Supervisor.Spec");
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = "Supervisor.Spec",
            .mode = .only_list,
            .items = &supervisor_spec_imports,
            .allow_supervisor_spec = true,
        });
        break :blk &child_spec_callback;
    } else if (std.mem.eql(u8, resolved, "Application")) blk: {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "Application");
        break :blk &application_callbacks;
    } else if (std.mem.eql(u8, resolved, "Agent")) blk: {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "Agent");
        break :blk &child_spec_callback;
    } else if (std.mem.eql(u8, resolved, "Task")) blk: {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, "Task");
        break :blk &child_spec_callback;
    } else if (std.mem.eql(u8, resolved, "ExUnit.Case")) blk: {
        for ([_][]const u8{ "ExUnit.Assertions", "ExUnit.Callbacks", "ExUnit.Case", "ExUnit.DocTest" }) |req| {
            scope.required_modules = try appendUniqueString(arena, scope.required_modules, req);
        }
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = "ExUnit.Case",
            .mode = .only_list,
            .items = &ex_unit_case_use_only,
        });
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = "ExUnit.Callbacks",
            .mode = .all,
        });
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = "ExUnit.Assertions",
            .mode = .all,
        });
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = "ExUnit.DocTest",
            .mode = .all,
        });
        scope.ex_unit_case = true;
        break :blk &ex_unit_callbacks;
    } else return false;

    // Any callback clause run declared BEFORE `use` is combined with or made
    // overridable by the injected default, so mark earlier runs split.
    for (callbacks) |cb| {
        for (runs) |*run| {
            if (std.mem.eql(u8, run.name, cb.name) and cb.arity >= run.min_arity and cb.arity <= run.arity) {
                run.split_or_conflict = true;
            }
        }
        var exists = false;
        for (injected_callbacks.items) |existing| {
            if (existing.arity == cb.arity and std.mem.eql(u8, existing.name, cb.name)) {
                exists = true;
                break;
            }
        }
        if (!exists) try injected_callbacks.append(arena, cb);
    }
    return true;
}

fn isPermittedExUnitModuleForm(node: ts.Node, name: []const u8, source: []const u8) bool {
    const arguments = findChildOfKind(node, "arguments");
    const do_block = findChildOfKind(node, "do_block");
    var arity: u32 = 0;
    if (arguments) |args| arity += countNonCommentChildren(args);
    if (do_block != null) arity += 1;

    if (std.mem.eql(u8, name, "test") and arity >= 1 and arity <= 3) return true;
    if (std.mem.eql(u8, name, "setup") and (arity == 1 or arity == 2)) return true;
    if (std.mem.eql(u8, name, "setup_all") and (arity == 1 or arity == 2)) return true;
    if (std.mem.eql(u8, name, "doctest") and (arity == 1 or arity == 2)) return true;

    if (std.mem.eql(u8, name, "describe") and arity == 2 and do_block != null) {
        const block = do_block.?;
        if (hasExtraBlockSectionsOrStab(block)) return false;
        var children = block.namedChildren();
        while (children.next()) |child| {
            if (isComment(child)) continue;
            if (moduleAttributeName(child, source)) |attr| {
                if (std.mem.eql(u8, attr, "before_compile") or
                    std.mem.eql(u8, attr, "on_definition") or
                    std.mem.eql(u8, attr, "after_compile") or
                    std.mem.eql(u8, attr, "after_verify"))
                {
                    return false;
                }
                continue;
            }
            if (!std.mem.eql(u8, child.kind(), "call")) return false;
            const ct = child.childByFieldName("target") orelse return false;
            if (!std.mem.eql(u8, ct.kind(), "identifier")) return false;
            const cname = ct.text(source);
            var carity: u32 = 0;
            if (findChildOfKind(child, "arguments")) |cargs| carity += countNonCommentChildren(cargs);
            if (findChildOfKind(child, "do_block") != null) carity += 1;
            const ok = (std.mem.eql(u8, cname, "test") and carity >= 1 and carity <= 3) or
                (std.mem.eql(u8, cname, "setup") and (carity == 1 or carity == 2));
            if (!ok) return false;
        }
        return true;
    }
    return false;
}

fn isLiteralKeywordList(node: ts.Node, source: []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "keywords")) return false;
    var iter = node.namedChildren();
    while (iter.next()) |child| {
        if (isComment(child)) continue;
        if (!std.mem.eql(u8, child.kind(), "pair")) return false;
        if (keywordPairName(child, source) == null) return false;
        const val = child.childByFieldName("value") orelse return false;
        if (!isCompileTimeLiteral(val)) return false;
    }
    return true;
}

fn isCompileTimeLiteral(node: ts.Node) bool {
    const k = node.kind();
    if (std.mem.eql(u8, k, "atom") or
        std.mem.eql(u8, k, "boolean") or
        std.mem.eql(u8, k, "integer") or
        std.mem.eql(u8, k, "float") or
        std.mem.eql(u8, k, "char") or
        std.mem.eql(u8, k, "nil") or
        std.mem.eql(u8, k, "alias"))
    {
        return true;
    }
    if (std.mem.eql(u8, k, "string") or std.mem.eql(u8, k, "charlist") or std.mem.eql(u8, k, "quoted_atom")) {
        return findChildOfKind(node, "interpolation") == null;
    }
    if (std.mem.eql(u8, k, "list") or std.mem.eql(u8, k, "tuple")) {
        var iter = node.namedChildren();
        while (iter.next()) |item| {
            if (isComment(item)) continue;
            if (std.mem.eql(u8, item.kind(), "keywords")) {
                var pairs = item.namedChildren();
                while (pairs.next()) |p| {
                    if (isComment(p)) continue;
                    if (!std.mem.eql(u8, p.kind(), "pair")) return false;
                    const pv = p.childByFieldName("value") orelse return false;
                    if (!isCompileTimeLiteral(pv)) return false;
                }
                continue;
            }
            if (!isCompileTimeLiteral(item)) return false;
        }
        return true;
    }
    return false;
}

fn observeAliasDirective(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!bool {
    if (findChildOfKind(node, "do_block") != null) {
        scope.unknown_alias_binding = true;
        return false;
    }
    const arguments = findChildOfKind(node, "arguments") orelse {
        scope.unknown_alias_binding = true;
        return false;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count < 1 or arg_count > 2) {
        scope.unknown_alias_binding = true;
        return false;
    }
    const first = nthNonCommentChild(arguments, 0) orelse return false;

    // Multi-alias `alias Prefix.{A, B.C}` (optional `warn:` keyword, never `as:`).
    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        if (arg_count == 2) {
            const opts = nthNonCommentChild(arguments, 1) orelse return false;
            if (!std.mem.eql(u8, opts.kind(), "keywords") or keywordValue(opts, source, "as") != null) {
                scope.unknown_alias_binding = true;
                return false;
            }
        }
        for (expanded.items) |item| {
            scope.aliases = try putAliasBinding(arena, scope.aliases, item.short, item.full);
        }
        return expanded.all_known;
    }

    var explicit_as: ?[]const u8 = null;
    if (arg_count == 2) {
        const opts = nthNonCommentChild(arguments, 1) orelse return false;
        if (!std.mem.eql(u8, opts.kind(), "keywords")) {
            scope.unknown_alias_binding = true;
            return false;
        }
        if (keywordValue(opts, source, "as")) |as_val| {
            if (!std.mem.eql(u8, as_val.kind(), "alias")) {
                scope.unknown_alias_binding = true;
                return false;
            }
            const norm_as = try normalizeAliasText(arena, as_val.text(source));
            if (std.mem.indexOfScalar(u8, norm_as, '.') != null) {
                scope.unknown_alias_binding = true;
                return false;
            }
            explicit_as = norm_as;
        }
    }

    const resolved = try scope.resolveModuleNode(arena, first, source);
    if (explicit_as) |short_name| {
        scope.aliases = try putAliasBinding(arena, scope.aliases, short_name, resolved);
        return resolved != null;
    }

    if (defaultAliasShortName(arena, first, source)) |short_opt| {
        if (short_opt) |short_name| {
            scope.aliases = try putAliasBinding(arena, scope.aliases, short_name, resolved);
            return resolved != null;
        }
    } else |_| {
        return error.OutOfMemory;
    }

    scope.unknown_alias_binding = true;
    return false;
}

fn defaultAliasShortName(arena: Allocator, node: ts.Node, source: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, node.kind(), "alias")) {
        const norm = try normalizeAliasText(arena, node.text(source));
        return lastAliasSegment(norm);
    }
    if (isModuleEnvNode(node, source)) {
        if (node.text(source).len > 0) return null;
    }
    if (std.mem.eql(u8, node.kind(), "dot")) {
        const right = node.childByFieldName("right") orelse return null;
        if (std.mem.eql(u8, right.kind(), "alias")) {
            const norm = try normalizeAliasText(arena, right.text(source));
            return lastAliasSegment(norm);
        }
    }
    return null;
}

const ExpandedMultiItem = struct {
    short: []const u8,
    full: ?[]const u8,
};

const ExpandedMulti = struct {
    items: []const ExpandedMultiItem,
    all_known: bool,
};

fn parseMultiTargetTuple(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: LexScope,
) Allocator.Error!?ExpandedMulti {
    if (!std.mem.eql(u8, node.kind(), "dot")) return null;
    const left = node.childByFieldName("left") orelse return null;
    const right = node.childByFieldName("right") orelse return null;
    if (!std.mem.eql(u8, right.kind(), "tuple")) return null;

    const prefix = try scope.resolveModuleNode(arena, left, source);
    var items: std.ArrayList(ExpandedMultiItem) = .empty;
    const all_known = prefix != null;

    var iter = right.namedChildren();
    while (iter.next()) |elem| {
        if (isComment(elem)) continue;
        if (!std.mem.eql(u8, elem.kind(), "alias")) return null;
        const norm = try normalizeAliasText(arena, elem.text(source));
        const short = lastAliasSegment(norm);
        const full = if (prefix) |p|
            try std.fmt.allocPrint(arena, "{s}.{s}", .{ p, norm })
        else
            null;
        try items.append(arena, .{ .short = short, .full = full });
    }
    return .{ .items = items.items, .all_known = all_known };
}

fn observeRequireDirective(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!bool {
    if (findChildOfKind(node, "do_block") != null) {
        scope.unknown_required_module = true;
        return false;
    }
    const arguments = findChildOfKind(node, "arguments") orelse {
        scope.unknown_required_module = true;
        return false;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count < 1 or arg_count > 2) {
        scope.unknown_required_module = true;
        return false;
    }
    const first = nthNonCommentChild(arguments, 0) orelse return false;

    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        if (arg_count == 2) {
            const opts = nthNonCommentChild(arguments, 1) orelse return false;
            if (!std.mem.eql(u8, opts.kind(), "keywords") or keywordValue(opts, source, "as") != null) {
                scope.unknown_alias_binding = true;
                scope.unknown_required_module = true;
                return false;
            }
        }
        for (expanded.items) |item| {
            if (item.full) |full| {
                scope.required_modules = try appendUniqueString(arena, scope.required_modules, full);
            } else {
                scope.unknown_required_module = true;
            }
        }
        return expanded.all_known;
    }

    const resolved = try recordRequiredTarget(arena, first, source, scope);

    if (arg_count == 2) {
        const opts = nthNonCommentChild(arguments, 1) orelse return false;
        if (!std.mem.eql(u8, opts.kind(), "keywords")) {
            scope.unknown_alias_binding = true;
            return false;
        }
        if (keywordValue(opts, source, "as")) |as_val| {
            if (!std.mem.eql(u8, as_val.kind(), "alias")) {
                scope.unknown_alias_binding = true;
                return false;
            }
            const norm_as = try normalizeAliasText(arena, as_val.text(source));
            if (std.mem.indexOfScalar(u8, norm_as, '.') != null) {
                scope.unknown_alias_binding = true;
                return false;
            }
            scope.aliases = try putAliasBinding(arena, scope.aliases, norm_as, resolved);
            return resolved != null;
        }
    }
    return resolved != null or std.mem.eql(u8, first.kind(), "atom");
}

fn recordRequiredTarget(
    arena: Allocator,
    target_node: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, target_node.kind(), "atom")) {
        const txt = target_node.text(source);
        if (std.mem.startsWith(u8, txt, ":Elixir.")) {
            const mod = txt[":Elixir.".len..];
            if (mod.len > 0) {
                scope.required_modules = try appendUniqueString(arena, scope.required_modules, mod);
                return mod;
            }
        }
        scope.required_atoms = try appendUniqueString(arena, scope.required_atoms, txt);
        return null;
    }
    if (try scope.resolveModuleNode(arena, target_node, source)) |mod_name| {
        scope.required_modules = try appendUniqueString(arena, scope.required_modules, mod_name);
        return mod_name;
    }
    scope.unknown_required_module = true;
    return null;
}

fn parseNameArityList(
    arena: Allocator,
    list_node: ts.Node,
    source: []const u8,
) Allocator.Error!?[]const NameArity {
    if (!std.mem.eql(u8, list_node.kind(), "list")) return null;
    const list_items = countNonCommentChildren(list_node);
    if (list_items == 0) return &.{};
    if (list_items != 1) return null;
    const inner = firstNonCommentChild(list_node) orelse return null;
    if (!std.mem.eql(u8, inner.kind(), "keywords")) return null;

    var parsed_items: std.ArrayList(NameArity) = .empty;
    var pairs = inner.namedChildren();
    while (pairs.next()) |pair| {
        if (isComment(pair)) continue;
        if (!std.mem.eql(u8, pair.kind(), "pair")) return null;
        const key_name = keywordPairName(pair, source) orelse return null;
        const val = pair.childByFieldName("value") orelse return null;
        if (!std.mem.eql(u8, val.kind(), "integer")) return null;
        const arity = std.fmt.parseInt(u32, val.text(source), 10) catch return null;
        try parsed_items.append(arena, .{ .name = key_name, .arity = arity });
    }
    return parsed_items.items;
}

fn isOnlyWarnKeywords(kw_node: ts.Node, source: []const u8) bool {
    if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return false;
    var iter = kw_node.namedChildren();
    var saw_warn = false;
    while (iter.next()) |pair| {
        if (isComment(pair)) continue;
        if (!std.mem.eql(u8, pair.kind(), "pair")) return false;
        const key_name = keywordPairName(pair, source) orelse return false;
        if (!std.mem.eql(u8, key_name, "warn") or saw_warn) return false;
        saw_warn = true;
        const val = pair.childByFieldName("value") orelse return false;
        if (!std.mem.eql(u8, val.kind(), "boolean")) return false;
    }
    return true;
}

fn observeImportDirective(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!bool {
    if (findChildOfKind(node, "do_block") != null) {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return false;
    }
    const arguments = findChildOfKind(node, "arguments") orelse {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return false;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count == 0 or arg_count > 2) {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return false;
    }
    const first = nthNonCommentChild(arguments, 0) orelse {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return false;
    };

    // Multi-import `import Prefix.{A, B}` (optional `warn: true|false` only).
    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        if (arg_count == 2) {
            const opts = nthNonCommentChild(arguments, 1) orelse return false;
            if (!isOnlyWarnKeywords(opts, source)) {
                if (scope.untrusted_form == null) scope.untrusted_form = "import";
                scope.unknown_import_source = true;
                return false;
            }
        }
        for (expanded.items) |item| {
            if (item.full) |full| {
                scope.required_modules = try appendUniqueString(arena, scope.required_modules, full);
                if (std.mem.eql(u8, full, "Kernel")) {
                    scope.kernel_except = &.{};
                } else {
                    scope.imports = try upsertModuleImport(arena, scope.imports, .{
                        .module = full,
                        .mode = .all,
                    });
                }
            } else {
                scope.unknown_import_source = true;
                scope.unknown_required_module = true;
            }
        }
        return expanded.all_known;
    }

    const may_be_kernel = try scope.mayDenoteKernel(arena, first, source);
    const resolved = try recordRequiredTarget(arena, first, source, scope);

    if (arg_count < 2) {
        if (resolved) |m| {
            if (std.mem.eql(u8, m, "Kernel")) {
                scope.kernel_except = &.{};
            } else {
                scope.imports = try upsertModuleImport(arena, scope.imports, .{
                    .module = m,
                    .mode = .all,
                });
            }
            return true;
        }
        scope.unknown_import_source = true;
        return false;
    }

    // `import` with options of a module that merely *may* be `Kernel` (unknown
    // alias) withdraws `Kernel` meaning immediately; an established `Kernel`
    // target may still use covered `import Kernel, except: [...]` (ADR 021).
    const is_known_kernel = if (resolved) |m| std.mem.eql(u8, m, "Kernel") else false;
    if (may_be_kernel and !is_known_kernel) {
        if (scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
        scope.unknown_import_source = true;
        if (resolved) |m| {
            scope.imports = try clearModuleImport(arena, scope.imports, m);
        }
        return false;
    }

    const second = nthNonCommentChild(arguments, 1) orelse {
        if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
        scope.unknown_import_source = true;
        return false;
    };
    if (!std.mem.eql(u8, second.kind(), "keywords")) {
        if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
        scope.unknown_import_source = true;
        if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
        return false;
    }

    var saw_only = false;
    var saw_except = false;
    var saw_warn = false;
    var mode: ImportMode = .all;
    var only_list_items: ?[]const NameArity = null;
    var except_items: []const NameArity = &.{};

    var pairs = second.namedChildren();
    while (pairs.next()) |pair| {
        if (isComment(pair)) continue;
        if (!std.mem.eql(u8, pair.kind(), "pair")) {
            if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
            scope.unknown_import_source = true;
            if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
            return false;
        }
        const key_name = keywordPairName(pair, source) orelse {
            if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
            scope.unknown_import_source = true;
            if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
            return false;
        };
        const val = pair.childByFieldName("value") orelse {
            if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
            scope.unknown_import_source = true;
            if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
            return false;
        };

        if (std.mem.eql(u8, key_name, "warn")) {
            if (saw_warn or !std.mem.eql(u8, val.kind(), "boolean")) {
                if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
                scope.unknown_import_source = true;
                if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                return false;
            }
            saw_warn = true;
        } else if (std.mem.eql(u8, key_name, "only")) {
            if (saw_only or is_known_kernel) {
                if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
                scope.unknown_import_source = true;
                if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                return false;
            }
            saw_only = true;
            if (extractPlainAtomName(val, source)) |atom_name| {
                if (std.mem.eql(u8, atom_name, "functions")) {
                    mode = .only_functions;
                } else if (std.mem.eql(u8, atom_name, "macros")) {
                    mode = .only_macros;
                } else if (std.mem.eql(u8, atom_name, "sigils")) {
                    mode = .only_sigils;
                } else {
                    scope.unknown_import_source = true;
                    if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                    return false;
                }
            } else if (try parseNameArityList(arena, val, source)) |items| {
                mode = .only_list;
                only_list_items = items;
            } else {
                scope.unknown_import_source = true;
                if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                return false;
            }
        } else if (std.mem.eql(u8, key_name, "except")) {
            if (saw_except) {
                if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
                scope.unknown_import_source = true;
                if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                return false;
            }
            saw_except = true;
            except_items = (try parseNameArityList(arena, val, source)) orelse {
                if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
                scope.unknown_import_source = true;
                if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
                return false;
            };
        } else {
            if (is_known_kernel and scope.untrusted_form == null) scope.untrusted_form = "import Kernel";
            scope.unknown_import_source = true;
            if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
            return false;
        }
    }

    if (is_known_kernel) {
        if (!saw_except) {
            // `import Kernel, warn: false` (no `only:`/`except:`) restores full `Kernel`.
            scope.kernel_except = &.{};
            return true;
        }
        for (except_items) |ex| {
            if (isKernelStructuralMacro(ex.name, ex.arity)) {
                if (scope.untrusted_form == null) scope.untrusted_form = "import Kernel, except:";
                scope.unknown_import_source = true;
                return false;
            }
        }
        scope.kernel_except = try appendUniqueNameArities(arena, scope.kernel_except, except_items);
        return true;
    }

    if (mode == .only_list and saw_except) {
        scope.unknown_import_source = true;
        if (resolved) |m| scope.imports = try clearModuleImport(arena, scope.imports, m);
        return false;
    }

    if (mode == .only_list) {
        const items = only_list_items.?;
        if (items.len == 0) {
            if (resolved) |m| {
                scope.imports = try clearModuleImport(arena, scope.imports, m);
                return true;
            }
            return false;
        }
        scope.imports = try upsertModuleImport(arena, scope.imports, .{
            .module = resolved,
            .mode = .only_list,
            .items = items,
        });
        return resolved != null;
    }

    if (resolved) |m| {
        if (saw_except and !saw_only) {
            scope.imports = try refineModuleImportExcept(arena, scope.imports, m, except_items);
        } else {
            scope.imports = try upsertModuleImport(arena, scope.imports, .{
                .module = m,
                .mode = mode,
                .items = except_items,
            });
        }
        return true;
    }
    scope.unknown_import_source = true;
    return false;
}

const WalkItem = struct {
    node: ts.Node,
    piped_arg: ?ts.Node = null,
};

const ResolvedContainer = union(enum) {
    resolved_local: u32,
    resolved_external: contract.ExternalTarget,
    not_found,
    unresolved: []const u8,
};

const ExpectedContainer = enum {
    defmodule,
    defprotocol,
    behaviour_target,

    fn matchesKind(self: ExpectedContainer, kind: ContainerKind) bool {
        return switch (self) {
            .defmodule => kind == .defmodule,
            .defprotocol => kind == .defprotocol,
            .behaviour_target => kind == .defmodule or kind == .defprotocol,
        };
    }

    fn matchesRole(self: ExpectedContainer, role: []const u8) bool {
        return switch (self) {
            .defmodule => std.mem.eql(u8, role, "defmodule"),
            .defprotocol => std.mem.eql(u8, role, "defprotocol"),
            .behaviour_target => std.mem.eql(u8, role, "defmodule") or std.mem.eql(u8, role, "defprotocol"),
        };
    }

    fn mismatchReason(self: ExpectedContainer, is_local: bool) []const u8 {
        return switch (self) {
            .defprotocol => if (is_local)
                "target module in this unit is not a `defprotocol`"
            else
                "target module in visible `.ex` unit is not a `defprotocol`",
            .defmodule => if (is_local)
                "target container in this unit is not a `defmodule`"
            else
                "target container in visible `.ex` unit is not a `defmodule`",
            .behaviour_target => if (is_local)
                "target container in this unit is a `defimpl`, not a behaviour module or protocol"
            else
                "target container in visible `.ex` unit is a `defimpl`, not a behaviour module or protocol",
        };
    }
};

fn resolveContainerEntity(
    state: *AnalyzeState,
    canonical_mod: []const u8,
    expected: ExpectedContainer,
    require_struct: bool,
) Allocator.Error!ResolvedContainer {
    var local_found: ?*const ModuleRecord = null;
    var local_count: usize = 0;
    for (state.modules.items) |*m| {
        const est = m.established_name orelse continue;
        if (std.mem.eql(u8, est, canonical_mod)) {
            local_found = m;
            local_count += 1;
        }
    }

    const ext_lookup = state.context.lookup(canonical_mod);
    const ext_visible_count: usize = if (ext_lookup) |ext| switch (ext) {
        .unique => 1,
        .ambiguous => |n| n,
        .out_of_scope => 0,
    } else 0;
    const ext_out_of_scope_count: usize = if (ext_lookup) |ext| switch (ext) {
        .out_of_scope => |n| n,
        else => 0,
    } else 0;

    const total_visible = local_count + ext_visible_count;
    if (total_visible > 1) {
        return .{ .unresolved = "more than one indexed Elixir module in scope establishes this module name, so the target is ambiguous" };
    }
    if (total_visible == 0) {
        if (ext_out_of_scope_count > 0) {
            return .{ .unresolved = "target Elixir module is declared only outside this unit's Mix visibility scope" };
        }
        return .not_found;
    }

    if (local_count == 1) {
        const m = local_found.?;
        if (!expected.matchesKind(m.kind)) {
            return .{ .unresolved = expected.mismatchReason(true) };
        }
        if (require_struct) {
            if (m.untrusted_form != null) {
                return .{ .unresolved = "target module contains an untrusted macro or directive that may alter its struct definition" };
            }
            if (!m.has_struct) {
                return .{ .unresolved = "target module does not declare a covered `defstruct` or `defexception`" };
            }
        }
        return .{ .resolved_local = m.module_index };
    }

    const ext_mod = ext_lookup.?.unique;
    if (!expected.matchesRole(ext_mod.role)) {
        return .{ .unresolved = expected.mismatchReason(false) };
    }
    if (require_struct) {
        if (!ext_mod.exports_closed) {
            return .{ .unresolved = "target module contains an untrusted macro or directive that may alter its struct definition" };
        }
        if (!ext_mod.has_struct) {
            return .{ .unresolved = "target module does not declare a covered `defstruct` or `defexception`" };
        }
    }
    try state.ensureProviderDependency(ext_mod.unit);
    return .{ .resolved_external = .{ .entity = ext_mod.entity, .provider = ext_mod.unit } };
}

fn moduleNodeDesignator(
    builder: *contract.BatchBuilder,
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    scope: LexScope,
) Allocator.Error!model.Designator {
    if (std.mem.eql(u8, node.kind(), "alias")) {
        const norm = try normalizeAliasText(arena, node.text(source));
        return .{ .name = try builder.dupe(norm) };
    }
    if (isModuleEnvNode(node, source)) {
        if (scope.enclosing_module) |enc| {
            return .{ .name = try builder.dupe(enc) };
        }
        return .{ .name = "" };
    }
    if (std.mem.eql(u8, node.kind(), "dot")) {
        if (node.childByFieldName("right")) |right| {
            if (std.mem.eql(u8, right.kind(), "alias")) {
                const norm = try normalizeAliasText(arena, right.text(source));
                return .{ .name = try builder.dupe(norm) };
            }
        }
    }
    if (extractPlainAtomName(node, source)) |atom_name| {
        const clean = if (std.mem.startsWith(u8, atom_name, "Elixir.") and atom_name.len > "Elixir.".len)
            atom_name["Elixir.".len..]
        else
            atom_name;
        return .{ .name = try builder.dupe(clean) };
    }
    return .{ .name = "" };
}

fn walkImplHeaderRefs(
    state: *AnalyzeState,
    impl_entity_index: u32,
    ih: ImplHeader,
) Allocator.Error!void {
    const builder = state.builder;
    const arena = state.arena;
    const source = state.source;

    // 1. Reference to implemented `defprotocol`.
    const proto_written = try builder.dupe(ih.proto_node.text(source));
    const proto_desig = try moduleNodeDesignator(builder, arena, ih.proto_node, source, ih.scope);
    if (try ih.scope.resolveModuleNode(arena, ih.proto_node, source)) |proto_mod| {
        if (!std.mem.eql(u8, proto_mod, "Kernel")) {
            switch (try resolveContainerEntity(state, proto_mod, .defprotocol, false)) {
                .resolved_local => |loc_idx| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = impl_entity_index },
                        .target = .{ .local = loc_idx },
                        .evidence = evidenceOf(builder, ih.proto_node.range(), proto_written),
                        .resolution = .{ .fact = .{
                            .method = "`defimpl` protocol resolved through lexical module scope to the unique covered `defprotocol` in this unit",
                        } },
                    });
                },
                .resolved_external => |ext_target| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = impl_entity_index },
                        .target = .{ .external = ext_target },
                        .evidence = evidenceOf(builder, ih.proto_node.range(), proto_written),
                        .resolution = .{ .fact = .{
                            .method = "`defimpl` protocol resolved through lexical module scope to the unique covered `defprotocol` of a visible `.ex` unit",
                        } },
                    });
                },
                .not_found => {
                    try emitUnresolvedReference(
                        state,
                        impl_entity_index,
                        ih.proto_node,
                        proto_written,
                        proto_desig,
                        "`defimpl` protocol is not established in any visible indexed Elixir unit",
                    );
                },
                .unresolved => |reason| {
                    try emitUnresolvedReference(state, impl_entity_index, ih.proto_node, proto_written, proto_desig, reason);
                },
            }
        } else {
            try emitUnresolvedReference(state, impl_entity_index, ih.proto_node, proto_written, proto_desig, "`Kernel` is not a protocol");
        }
    } else {
        try emitUnresolvedReference(
            state,
            impl_entity_index,
            ih.proto_node,
            proto_written,
            proto_desig,
            "`defimpl` protocol alias binding could not be resolved",
        );
    }

    // 2. Reference to target `defmodule` (inline enclosing `defmodule` or `for:` target).
    if (ih.for_node) |for_node| {
        const for_written = try builder.dupe(for_node.text(source));
        const for_desig = try moduleNodeDesignator(builder, arena, for_node, source, ih.scope);
        if (try ih.scope.resolveModuleNode(arena, for_node, source)) |target_mod| {
            if (std.mem.eql(u8, target_mod, "Kernel")) return;
            switch (try resolveContainerEntity(state, target_mod, .defmodule, false)) {
                .resolved_local => |loc_idx| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = impl_entity_index },
                        .target = .{ .local = loc_idx },
                        .evidence = evidenceOf(builder, for_node.range(), for_written),
                        .resolution = .{ .fact = .{
                            .method = "`defimpl` `for:` target resolved through lexical module scope to the unique covered `defmodule` in this unit",
                        } },
                    });
                },
                .resolved_external => |ext_target| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = impl_entity_index },
                        .target = .{ .external = ext_target },
                        .evidence = evidenceOf(builder, for_node.range(), for_written),
                        .resolution = .{ .fact = .{
                            .method = "`defimpl` `for:` target resolved through lexical module scope to the unique covered `defmodule` of a visible `.ex` unit",
                        } },
                    });
                },
                .not_found => {
                    if (!isBuiltinProtocolTarget(target_mod)) {
                        try emitUnresolvedReference(
                            state,
                            impl_entity_index,
                            for_node,
                            for_written,
                            for_desig,
                            "`defimpl` `for:` target module is not established in any visible indexed Elixir unit",
                        );
                    }
                },
                .unresolved => |reason| {
                    try emitUnresolvedReference(state, impl_entity_index, for_node, for_written, for_desig, reason);
                },
            }
        } else {
            try emitUnresolvedReference(
                state,
                impl_entity_index,
                for_node,
                for_written,
                for_desig,
                "`defimpl` `for:` target module or alias binding could not be resolved",
            );
        }
    } else if (ih.parent_defmodule_index) |parent_idx| {
        const call_written = try builder.dupe(ih.proto_node.text(source));
        try builder.addRelationship(.{
            .kind = .references,
            .source = .{ .entity = impl_entity_index },
            .target = .{ .local = parent_idx },
            .evidence = evidenceOf(builder, ih.call_node.range(), call_written),
            .resolution = .{ .fact = .{
                .method = "inline `defimpl` without `:for` targets its enclosing `defmodule`",
            } },
        });
    }
}

fn walkBehaviourRefs(
    state: *AnalyzeState,
    mod_index: u32,
    behaviours: []const BehaviourRef,
) Allocator.Error!void {
    const builder = state.builder;
    const arena = state.arena;
    const source = state.source;

    for (behaviours) |beh| {
        const written = try builder.dupe(beh.attr_node.text(source));
        const desig = try moduleNodeDesignator(builder, arena, beh.target_node, source, beh.scope);

        if (try beh.scope.resolveModuleNode(arena, beh.target_node, source)) |target_mod| {
            if (std.mem.eql(u8, target_mod, "Kernel")) {
                try emitUnresolvedReference(state, mod_index, beh.attr_node, written, desig, "`Kernel` is not a behaviour module");
                continue;
            }
            switch (try resolveContainerEntity(state, target_mod, .behaviour_target, false)) {
                .resolved_local => |loc_idx| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = mod_index },
                        .target = .{ .local = loc_idx },
                        .evidence = evidenceOf(builder, beh.attr_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = "`@behaviour` target resolved through lexical module scope to the unique covered module or protocol in this unit",
                        } },
                    });
                },
                .resolved_external => |ext_target| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = mod_index },
                        .target = .{ .external = ext_target },
                        .evidence = evidenceOf(builder, beh.attr_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = "`@behaviour` target resolved through lexical module scope to the unique covered module or protocol of a visible `.ex` unit",
                        } },
                    });
                },
                .not_found => {
                    try emitUnresolvedReference(
                        state,
                        mod_index,
                        beh.attr_node,
                        written,
                        desig,
                        "`@behaviour` target module is not established in any visible indexed Elixir unit",
                    );
                },
                .unresolved => |reason| {
                    try emitUnresolvedReference(state, mod_index, beh.attr_node, written, desig, reason);
                },
            }
        } else if (extractPlainAtomName(beh.target_node, source) != null) {
            try emitUnresolvedReference(
                state,
                mod_index,
                beh.attr_node,
                written,
                desig,
                "`@behaviour` targets an Erlang or atom module; Erlang modules are not indexed",
            );
        } else {
            try emitUnresolvedReference(
                state,
                mod_index,
                beh.attr_node,
                written,
                desig,
                "`@behaviour` target module or alias binding could not be resolved",
            );
        }
    }
}

fn walkStructDef(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    sd: StructDef,
) Allocator.Error!void {
    var sd_scope = sd.scope;
    try collectInClauseDirectives(state, mod_rec, sd.fields_expr, &sd_scope);
    try walkCodeRoot(state, mod_rec, sd_scope, sd.entity_index, sd.fields_expr);
}

fn walkDelegateCalls(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    run: ClauseRun,
    del_info: DelegateInfo,
) Allocator.Error!void {
    // 1. Walk default-value expressions in the `defdelegate` head as code
    // positions attributed to the `defdelegate` entity.
    if (del_info.head_args) |args| {
        var iter = args.namedChildren();
        while (iter.next()) |param| {
            if (isBinaryOp(param, state.source, "\\\\")) {
                if (param.childByFieldName("right")) |default_expr| {
                    var expr_scope = del_info.scope;
                    try collectInClauseDirectives(state, mod_rec, default_expr, &expr_scope);
                    try walkCodeRoot(state, mod_rec, expr_scope, run.entity_index, default_expr);
                }
            }
        }
    }

    // 2. Emit the delegated call at full `run.arity` (ADR 019 §5).
    const written = try state.builder.dupe(del_info.call_node.text(state.source));
    const to_is_alias = std.mem.eql(u8, del_info.to_node.kind(), "alias");
    const target_name = try state.builder.dupe(del_info.target_name);
    const designator: model.Designator = .{
        .name = target_name,
        .qualifier = if (to_is_alias) try state.builder.dupe(del_info.to_node.text(state.source)) else null,
    };

    const resolved_mod = (try del_info.scope.resolveModuleNode(state.arena, del_info.to_node, state.source)) orelse {
        try emitUnresolvedCall(
            state,
            run.entity_index,
            del_info.call_node,
            written,
            designator,
            "`defdelegate` `to:` module could not be resolved to an established module name",
        );
        return;
    };

    const outcome = try resolveModuleCallable(
        state,
        resolved_mod,
        del_info.target_name,
        run.arity,
        del_info.scope,
        .delegate,
    );
    switch (outcome) {
        .resolved_local => |loc| {
            try state.builder.addRelationship(.{
                .kind = .calls,
                .source = .{ .entity = run.entity_index },
                .target = .{ .local = loc.entity_index },
                .evidence = evidenceOf(state.builder, del_info.call_node.range(), written),
                .resolution = .{ .fact = .{
                    .method = "`defdelegate` target resolved to the unique covered public function of the target module in this unit",
                } },
            });
        },
        .resolved_external => |ext| {
            try state.builder.addRelationship(.{
                .kind = .calls,
                .source = .{ .entity = run.entity_index },
                .target = .{ .external = ext.target },
                .evidence = evidenceOf(state.builder, del_info.call_node.range(), written),
                .resolution = .{ .fact = .{
                    .method = "`defdelegate` target resolved to the unique covered public function of the visible indexed target module",
                } },
            });
        },
        .unresolved => |explanation| {
            try emitUnresolvedCall(state, run.entity_index, del_info.call_node, written, designator, explanation);
        },
    }
}

fn walkClauseCalls(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    caller_index: u32,
    clause: ParsedClause,
) Allocator.Error!void {
    var clause_scope = clause.scope;

    var roots: [4]ts.Node = undefined;
    var root_count: usize = 0;

    if (clause.head_args) |args| {
        var iter = args.namedChildren();
        while (iter.next()) |param| {
            if (isBinaryOp(param, state.source, "\\\\")) {
                if (param.childByFieldName("right")) |default_expr| {
                    try collectInClauseDirectives(state, mod_rec, default_expr, &clause_scope);
                    try walkCodeRoot(state, mod_rec, clause_scope, caller_index, default_expr);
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
        try collectInClauseDirectives(state, mod_rec, root_node, &clause_scope);
    }

    for (roots[0..root_count]) |root_node| {
        try walkCodeRoot(state, mod_rec, clause_scope, caller_index, root_node);
    }
}

fn walkExUnitDef(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    ex_def: ExUnitDef,
) Allocator.Error!void {
    switch (ex_def.body) {
        .none => {},
        .clause_body => |cb| {
            var body_scope = ex_def.scope;
            var roots: [2]ts.Node = undefined;
            var root_count: usize = 0;
            if (cb.guard) |g| {
                roots[root_count] = g;
                root_count += 1;
            }
            switch (cb.body) {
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
                try collectInClauseDirectives(state, mod_rec, root_node, &body_scope);
            }
            for (roots[0..root_count]) |root_node| {
                try walkCodeRoot(state, mod_rec, body_scope, ex_def.entity_index, root_node);
            }
        },
        .callback_items => |items| {
            var dummy_stack: std.ArrayList(WalkItem) = .empty;
            for (items) |item| {
                switch (item) {
                    .local_atom => |la| {
                        try emitLocalOrImportedCall(
                            state,
                            mod_rec,
                            ex_def.scope,
                            ex_def.entity_index,
                            la.atom_node,
                            la.name,
                            1,
                            null,
                            null,
                            null,
                            &dummy_stack,
                        );
                    },
                    .remote_tuple => |rt| {
                        const written = try state.builder.dupe(rt.tuple_node.text(state.source));
                        const mod_is_alias = std.mem.eql(u8, rt.mod_node.kind(), "alias");
                        const designator: model.Designator = .{
                            .name = try state.builder.dupe(rt.fun_name),
                            .qualifier = if (mod_is_alias) try state.builder.dupe(rt.mod_node.text(state.source)) else null,
                        };
                        if (try ex_def.scope.resolveModuleNode(state.arena, rt.mod_node, state.source)) |resolved_mod| {
                            if (!std.mem.eql(u8, resolved_mod, "Kernel")) {
                                const outcome = try resolveModuleCallable(state, resolved_mod, rt.fun_name, 1, ex_def.scope, .delegate);
                                switch (outcome) {
                                    .resolved_local => |loc| {
                                        try state.builder.addRelationship(.{
                                            .kind = .calls,
                                            .source = .{ .entity = ex_def.entity_index },
                                            .target = .{ .local = loc.entity_index },
                                            .evidence = evidenceOf(state.builder, rt.tuple_node.range(), written),
                                            .resolution = .{ .fact = .{
                                                .method = "ExUnit callback `{Module, :function}` resolved to the unique covered public function in this unit",
                                            } },
                                        });
                                    },
                                    .resolved_external => |ext| {
                                        try state.builder.addRelationship(.{
                                            .kind = .calls,
                                            .source = .{ .entity = ex_def.entity_index },
                                            .target = .{ .external = ext.target },
                                            .evidence = evidenceOf(state.builder, rt.tuple_node.range(), written),
                                            .resolution = .{ .fact = .{
                                                .method = "ExUnit callback `{Module, :function}` resolved to the unique covered public function of a visible `.ex` unit",
                                            } },
                                        });
                                    },
                                    .unresolved => |reason| {
                                        try emitUnresolvedCall(state, ex_def.entity_index, rt.tuple_node, written, designator, reason);
                                    },
                                }
                                continue;
                            }
                        }
                        try emitUnresolvedCall(
                            state,
                            ex_def.entity_index,
                            rt.tuple_node,
                            written,
                            designator,
                            "ExUnit callback `{Module, :function}` module could not be resolved",
                        );
                        try walkCodeRoot(state, mod_rec, ex_def.scope, ex_def.entity_index, rt.mod_node);
                    },
                    .dynamic => |dyn| {
                        const written = try state.builder.dupe(dyn.text(state.source));
                        try emitUnresolvedCall(
                            state,
                            ex_def.entity_index,
                            dyn,
                            written,
                            .{ .name = "" },
                            "dynamic ExUnit callback expression; target function is determined at runtime",
                        );
                        try walkCodeRoot(state, mod_rec, ex_def.scope, ex_def.entity_index, dyn);
                    },
                }
            }
        },
    }
}

/// Pass A of in-clause directive analysis: records every `alias`, `require`, and
/// `import` written inside `root`. Any short alias name bound inside the clause
/// is marked `target = null` (rebound) so branch-sensitive in-clause aliases
/// never falsely resolve cross-module calls, while required modules and
/// `Kernel`-alias tainting remain conservatively tracked.
fn scanInClauseDirectivesPassA(
    arena: Allocator,
    root: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    try stack.append(arena, root);

    var extra_imported: std.ArrayList(NameArity) = .empty;
    try extra_imported.appendSlice(arena, scope.in_clause_imported);

    while (stack.pop()) |current| {
        if (std.mem.eql(u8, current.kind(), "unary_operator")) {
            if (current.childByFieldName("operator")) |op_node| {
                if (std.mem.eql(u8, op_node.text(source), "&")) {
                    if (unaryOperand(current)) |operand| {
                        if (std.mem.eql(u8, operand.kind(), "integer")) continue;
                        if (parseCaptureRef(operand, source)) |cap| {
                            switch (cap.target) {
                                .unqualified => {},
                                .remote => |rem| try stack.append(arena, rem.left),
                            }
                            continue;
                        }
                    }
                }
            }
        }
        if (std.mem.eql(u8, current.kind(), "call")) {
            if (current.childByFieldName("target")) |target| {
                if (std.mem.eql(u8, target.kind(), "identifier")) {
                    const name = target.text(source);
                    if (std.mem.eql(u8, name, "quote")) continue;
                    if (std.mem.eql(u8, name, "alias")) {
                        try observeInClauseAlias(arena, current, source, scope);
                    } else if (std.mem.eql(u8, name, "require")) {
                        try observeInClauseRequire(arena, current, source, scope);
                    } else if (std.mem.eql(u8, name, "import")) {
                        scope.in_clause_has_import = true;
                        try observeInClauseImport(arena, current, source, scope, &extra_imported);
                    }
                }
            }
        }
        var idx = current.namedChildCount();
        while (idx > 0) {
            idx -= 1;
            if (current.namedChild(idx)) |child| try stack.append(arena, child);
        }
    }
    scope.in_clause_imported = extra_imported.items;
}

fn observeInClauseAlias(
    arena: Allocator,
    call: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!void {
    const arguments = findChildOfKind(call, "arguments") orelse {
        scope.unknown_alias_binding = true;
        return;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count < 1 or arg_count > 2) {
        scope.unknown_alias_binding = true;
        return;
    }
    const first = nthNonCommentChild(arguments, 0) orelse return;
    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        for (expanded.items) |item| {
            scope.aliases = try putAliasBinding(arena, scope.aliases, item.short, null);
        }
        return;
    }
    if (arg_count == 2) {
        const opts = nthNonCommentChild(arguments, 1) orelse return;
        if (!std.mem.eql(u8, opts.kind(), "keywords")) {
            scope.unknown_alias_binding = true;
            return;
        }
        if (keywordValue(opts, source, "as")) |as_val| {
            if (!std.mem.eql(u8, as_val.kind(), "alias")) {
                scope.unknown_alias_binding = true;
                return;
            }
            const norm_as = try normalizeAliasText(arena, as_val.text(source));
            scope.aliases = try putAliasBinding(arena, scope.aliases, norm_as, null);
            return;
        }
    }
    if (try defaultAliasShortName(arena, first, source)) |short_name| {
        scope.aliases = try putAliasBinding(arena, scope.aliases, short_name, null);
    } else {
        scope.unknown_alias_binding = true;
    }
}

fn observeInClauseRequire(
    arena: Allocator,
    call: ts.Node,
    source: []const u8,
    scope: *LexScope,
) Allocator.Error!void {
    const arguments = findChildOfKind(call, "arguments") orelse {
        scope.unknown_required_module = true;
        return;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count < 1 or arg_count > 2) {
        scope.unknown_required_module = true;
        return;
    }
    const first = nthNonCommentChild(arguments, 0) orelse return;
    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        for (expanded.items) |item| {
            if (item.full) |full| {
                scope.required_modules = try appendUniqueString(arena, scope.required_modules, full);
            } else {
                scope.unknown_required_module = true;
            }
        }
        return;
    }
    _ = try recordRequiredTarget(arena, first, source, scope);
    if (arg_count == 2) {
        const opts = nthNonCommentChild(arguments, 1) orelse return;
        if (!std.mem.eql(u8, opts.kind(), "keywords")) {
            scope.unknown_alias_binding = true;
            return;
        }
        if (keywordValue(opts, source, "as")) |as_val| {
            if (!std.mem.eql(u8, as_val.kind(), "alias")) {
                scope.unknown_alias_binding = true;
                return;
            }
            const norm_as = try normalizeAliasText(arena, as_val.text(source));
            scope.aliases = try putAliasBinding(arena, scope.aliases, norm_as, null);
        }
    }
}

fn observeInClauseImport(
    arena: Allocator,
    call: ts.Node,
    source: []const u8,
    scope: *LexScope,
    extra_imported: *std.ArrayList(NameArity),
) Allocator.Error!void {
    const arguments = findChildOfKind(call, "arguments") orelse {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return;
    };
    const arg_count = countNonCommentChildren(arguments);
    if (arg_count == 0 or arg_count > 2) {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return;
    }
    const first = nthNonCommentChild(arguments, 0) orelse {
        scope.unknown_import_source = true;
        scope.unknown_required_module = true;
        return;
    };
    if (try parseMultiTargetTuple(arena, first, source, scope.*)) |expanded| {
        scope.unknown_import_source = true;
        for (expanded.items) |item| {
            if (item.full) |full| {
                scope.required_modules = try appendUniqueString(arena, scope.required_modules, full);
            } else {
                scope.unknown_required_module = true;
            }
        }
        return;
    }
    _ = try recordRequiredTarget(arena, first, source, scope);
    if (arg_count < 2) {
        scope.unknown_import_source = true;
        return;
    }
    const second = nthNonCommentChild(arguments, 1) orelse {
        scope.unknown_import_source = true;
        return;
    };
    if (!std.mem.eql(u8, second.kind(), "keywords") or keywordValue(second, source, "except") != null) {
        scope.unknown_import_source = true;
        return;
    }
    const only_val = keywordValue(second, source, "only") orelse {
        scope.unknown_import_source = true;
        return;
    };
    if (try parseNameArityList(arena, only_val, source)) |items| {
        try extra_imported.appendSlice(arena, items);
    } else {
        scope.unknown_import_source = true;
    }
}

/// Collects lexical directives inside `root` (Pass A) and checks whether any
/// call in `root` may expand into lexical directives (Pass B), withdrawing
/// Rules 4 and 5 for the clause when so (ADR 016, ADR 019 §2).
fn collectInClauseDirectives(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    root: ts.Node,
    scope: *LexScope,
) Allocator.Error!void {
    const arena = state.arena;
    const source = state.source;
    try scanInClauseDirectivesPassA(arena, root, source, scope);

    var stack: std.ArrayList(WalkItem) = .empty;
    try stack.append(arena, .{ .node = root });

    var first_expansion_byte: ?u32 = scope.first_directive_expansion_byte;
    while (stack.pop()) |item| {
        const current = item.node;
        const effective_byte = if (item.piped_arg) |p| p.range().start_byte else current.range().start_byte;
        if (std.mem.eql(u8, current.kind(), "unary_operator")) {
            if (current.childByFieldName("operator")) |op_node| {
                if (std.mem.eql(u8, op_node.text(source), "&")) {
                    if (unaryOperand(current)) |operand| {
                        if (std.mem.eql(u8, operand.kind(), "integer")) continue;
                        if (parseCaptureRef(operand, source)) |cap| {
                            switch (cap.target) {
                                .unqualified => {},
                                .remote => |rem| try stack.append(arena, .{ .node = rem.left }),
                            }
                            continue;
                        }
                    }
                }
            }
        }
        if (std.mem.eql(u8, current.kind(), "call")) {
            if (current.childByFieldName("target")) |target| {
                if (std.mem.eql(u8, target.kind(), "identifier")) {
                    const name = target.text(source);
                    if (std.mem.eql(u8, name, "quote")) continue;
                    if (!std.mem.eql(u8, name, "alias") and
                        !std.mem.eql(u8, name, "require") and
                        !std.mem.eql(u8, name, "import"))
                    {
                        var arity: u32 = if (item.piped_arg != null) 1 else 0;
                        if (findChildOfKind(current, "arguments")) |args| arity += countNonCommentChildren(args);
                        if (findChildOfKind(current, "do_block") != null) arity += 1;
                        if (!try isExpansionFreeLocalCallee(state, mod_rec, scope.*, name, arity)) {
                            first_expansion_byte = if (first_expansion_byte) |prev| @min(prev, effective_byte) else effective_byte;
                        }
                    }
                } else if (std.mem.eql(u8, target.kind(), "dot")) {
                    if (target.childByFieldName("left")) |left| {
                        if (target.childByFieldName("right")) |right| {
                            var arity: u32 = if (item.piped_arg != null) 1 else 0;
                            if (findChildOfKind(current, "arguments")) |args| arity += countNonCommentChildren(args);
                            if (findChildOfKind(current, "do_block") != null) arity += 1;
                            const right_name = right.text(source);
                            if (try mayRemoteCallExpandDirectives(state, scope.*, left, right, right_name, arity)) {
                                first_expansion_byte = if (first_expansion_byte) |prev| @min(prev, effective_byte) else effective_byte;
                            }
                        }
                    }
                }
            }
        }
        if (isBinaryOp(current, source, "|>")) {
            if (scope.isKernelExcluded("|>", 2)) {
                first_expansion_byte = if (first_expansion_byte) |prev| @min(prev, effective_byte) else effective_byte;
                continue;
            }
            const left = current.childByFieldName("left");
            if (current.childByFieldName("right")) |r| try stack.append(arena, .{ .node = r, .piped_arg = left });
            if (left) |l| try stack.append(arena, .{ .node = l });
            continue;
        }
        var idx = current.namedChildCount();
        while (idx > 0) {
            idx -= 1;
            if (current.namedChild(idx)) |child| try stack.append(arena, .{ .node = child });
        }
    }

    if (first_expansion_byte) |min_byte| {
        scope.first_directive_expansion_byte = min_byte;
    }
}

fn mayRemoteCallExpandDirectives(
    state: *AnalyzeState,
    scope: LexScope,
    left: ts.Node,
    right: ts.Node,
    right_name: []const u8,
    arity: u32,
) Allocator.Error!bool {
    const source = state.source;
    // A runtime variable receiver (`mod.setup()`) can never invoke a macro.
    if (isRuntimeVarIdentifier(left, source)) return false;

    // `require __MODULE__` inside the module being defined is a compile error,
    // so `__MODULE__.foo(...)` cannot invoke a macro unless the module itself is
    // `Elixir.Kernel`.
    if (isModuleEnvNode(left, source)) {
        if (scope.enclosing_module) |enc| {
            if (!std.mem.eql(u8, enc, "Kernel")) return false;
        }
    }

    const right_is_ident = std.mem.eql(u8, right.kind(), "identifier");
    if (try scope.mayDenoteKernel(state.arena, left, source)) {
        if (right_is_ident and isKernelRule4Target(right_name, arity)) return false;
        return true;
    }

    if (std.mem.eql(u8, left.kind(), "atom")) {
        return scope.mayAtomBeRequired(left.text(source));
    }

    if (try scope.resolveModuleNode(state.arena, left, source)) |mod_name| {
        if (!scope.mayModuleBeRequired(mod_name)) return false;
        if (!right_is_ident) return true;
        // Even when `mod_name` is required, a call that resolves to a covered
        // public function or guard (`def`/`defdelegate`/`defguard`) or an
        // allowlisted stdlib assertion/callback function or macro cannot expand
        // into lexical directives.
        if (try isKnownExpansionFreeCrossModuleCallable(state, mod_name, right_name, arity, scope)) return false;
        if (lookupStdlibExports(mod_name, false)) |std_exports| {
            if (findStdlibExport(std_exports, right_name, arity)) |std_exp| {
                if (std_exp.kind != .non_expr_macro) return false;
            }
        }
        return true;
    }

    // Unresolved compile-time receiver (e.g. `@mod`, quoted atom, rebound alias):
    // may expand if any module/atom is required or if it could denote `Kernel`
    // (already checked above).
    return scope.unknown_required_module or
        scope.required_modules.len > 0 or
        scope.required_atoms.len > 0;
}

const ImportCandidateEval = union(enum) {
    none,
    unique_module: struct {
        module_name: []const u8,
        mode: ImportMode,
    },
    unique_stdlib: StdlibExport,
    open_or_ambiguous,
};

/// Evaluates all active `ModuleImport` entries in `scope` for `(name, arity)`.
/// When `record_deps` is true, inspecting a unique external module's closed
/// export table declares a provider dependency on that `.ex` unit.
fn evaluateImports(
    state: *AnalyzeState,
    scope: LexScope,
    name: []const u8,
    arity: u32,
    record_deps: bool,
) Allocator.Error!ImportCandidateEval {
    for (scope.in_clause_imported) |item| {
        if (item.arity == arity and std.mem.eql(u8, item.name, name)) return .open_or_ambiguous;
    }
    if (scope.unknown_import_source or scope.in_clause_has_import) return .open_or_ambiguous;

    var matched_mod: ?[]const u8 = null;
    var matched_mode: ImportMode = .only_list;
    var mod_matches: usize = 0;

    var matched_stdlib: ?StdlibExport = null;
    var stdlib_matches: usize = 0;

    var has_open_or_unknown = false;

    for (scope.imports) |imp| {
        if (!imp.allowsSyntactically(name, arity)) continue;
        const mod_name = imp.module orelse {
            has_open_or_unknown = true;
            continue;
        };

        var local_found: ?*const ModuleRecord = null;
        var local_count: usize = 0;
        for (state.modules.items) |*m| {
            const est = m.established_name orelse continue;
            if (std.mem.eql(u8, est, mod_name)) {
                local_found = m;
                local_count += 1;
            }
        }
        const ext_lookup = state.context.lookup(mod_name);
        const ext_visible_count: usize = if (ext_lookup) |ext| switch (ext) {
            .unique => 1,
            .ambiguous => |n| n,
            .out_of_scope => 0,
        } else 0;
        const ext_out_of_scope_count: usize = if (ext_lookup) |ext| switch (ext) {
            .out_of_scope => |n| n,
            else => 0,
        } else 0;
        const total_visible = local_count + ext_visible_count;

        if (total_visible == 0 and ext_out_of_scope_count == 0) {
            if (lookupStdlibExports(mod_name, imp.allow_supervisor_spec)) |std_exports| {
                if (findStdlibExport(std_exports, name, arity)) |std_exp| {
                    if (imp.matchesCallableKind(std_exp.is_function)) {
                        matched_stdlib = std_exp;
                        stdlib_matches += 1;
                    }
                } else if (imp.mode == .only_list) {
                    has_open_or_unknown = true;
                }
                continue;
            }
            if (imp.mode == .only_list) {
                if (matched_mod) |prev| {
                    if (!std.mem.eql(u8, prev, mod_name)) mod_matches += 1;
                } else {
                    matched_mod = mod_name;
                    matched_mode = imp.mode;
                    mod_matches = 1;
                }
            } else {
                has_open_or_unknown = true;
            }
            continue;
        }

        if (imp.mode == .only_list) {
            if (matched_mod) |prev| {
                if (!std.mem.eql(u8, prev, mod_name)) mod_matches += 1;
            } else {
                matched_mod = mod_name;
                matched_mode = imp.mode;
                mod_matches = 1;
            }
            continue;
        }

        // Open or filtered import (`all`, `only_functions`, `only_macros`, `only_sigils`)
        // against an indexed module name.
        if (total_visible != 1) {
            has_open_or_unknown = true;
            continue;
        }

        if (local_count == 1) {
            const m = local_found.?;
            if (m.untrusted_form != null or m.hasWithheldArity(name, arity)) {
                has_open_or_unknown = true;
                continue;
            }
            var pub_matches: usize = 0;
            var saw_split = false;
            for (m.runs) |run| {
                if (!std.mem.eql(u8, run.name, name)) continue;
                if (arity >= run.min_arity and arity <= run.arity) {
                    if (run.split_or_conflict) saw_split = true;
                    if (run.construct.isPublic() and imp.matchesCallableKind(run.construct.isFunction())) {
                        pub_matches += 1;
                    }
                }
            }
            if (saw_split) {
                has_open_or_unknown = true;
                continue;
            }
            if (pub_matches > 0) {
                if (matched_mod) |prev| {
                    if (!std.mem.eql(u8, prev, mod_name)) mod_matches += 1;
                } else {
                    matched_mod = mod_name;
                    matched_mode = imp.mode;
                    mod_matches = 1;
                }
            }
            continue;
        }

        const ext_mod = ext_lookup.?.unique;
        if (record_deps) {
            try state.ensureProviderDependency(ext_mod.unit);
        }
        if (!ext_mod.exports_closed) {
            has_open_or_unknown = true;
            continue;
        }
        var in_ambig = false;
        for (ext_mod.ambiguous_arities) |span| {
            if (span.covers(name, arity)) {
                in_ambig = true;
                break;
            }
        }
        if (in_ambig) {
            has_open_or_unknown = true;
            continue;
        }
        var pub_matches: usize = 0;
        var saw_split = false;
        for (ext_mod.callables) |c| {
            if (!std.mem.eql(u8, c.name, name)) continue;
            if (arity >= c.min_arity and arity <= c.arity) {
                if (c.split) saw_split = true;
                if (c.is_public and imp.matchesCallableKind(c.is_function)) {
                    pub_matches += 1;
                }
            }
        }
        if (saw_split) {
            has_open_or_unknown = true;
            continue;
        }
        if (pub_matches > 0) {
            if (matched_mod) |prev| {
                if (!std.mem.eql(u8, prev, mod_name)) mod_matches += 1;
            } else {
                matched_mod = mod_name;
                matched_mode = imp.mode;
                mod_matches = 1;
            }
        }
    }

    const total = mod_matches + stdlib_matches + @intFromBool(has_open_or_unknown);
    if (total == 0) return .none;
    if (has_open_or_unknown or total > 1) return .open_or_ambiguous;
    if (mod_matches == 1) {
        return .{ .unique_module = .{
            .module_name = matched_mod.?,
            .mode = matched_mode,
        } };
    }
    return .{ .unique_stdlib = matched_stdlib.? };
}

fn hasImportedConflictWithLocal(
    state: *AnalyzeState,
    scope: LexScope,
    name: []const u8,
    arity: u32,
) Allocator.Error!bool {
    for (scope.in_clause_imported) |item| {
        if (item.arity == arity and std.mem.eql(u8, item.name, name)) return true;
    }
    for (scope.imports) |imp| {
        if (!imp.allowsSyntactically(name, arity)) continue;
        if (imp.mode == .only_list) return true;
        const mod_name = imp.module orelse continue;

        var local_found: ?*const ModuleRecord = null;
        var local_count: usize = 0;
        for (state.modules.items) |*m| {
            const est = m.established_name orelse continue;
            if (std.mem.eql(u8, est, mod_name)) {
                local_found = m;
                local_count += 1;
            }
        }
        const ext_lookup = state.context.lookup(mod_name);
        const ext_visible_count: usize = if (ext_lookup) |ext| switch (ext) {
            .unique => 1,
            .ambiguous => |n| n,
            .out_of_scope => 0,
        } else 0;
        const total_visible = local_count + ext_visible_count;

        if (total_visible == 0) {
            if (lookupStdlibExports(mod_name, imp.allow_supervisor_spec)) |std_exports| {
                if (findStdlibExport(std_exports, name, arity)) |std_exp| {
                    if (imp.matchesCallableKind(std_exp.is_function)) return true;
                }
            }
            continue;
        }
        if (total_visible != 1) continue;

        if (local_count == 1) {
            const m = local_found.?;
            if (m.hasWithheldArity(name, arity)) return true;
            for (m.runs) |run| {
                if (std.mem.eql(u8, run.name, name) and arity >= run.min_arity and arity <= run.arity) {
                    if (run.split_or_conflict or (run.construct.isPublic() and imp.matchesCallableKind(run.construct.isFunction()))) {
                        return true;
                    }
                }
            }
            continue;
        }

        const ext_mod = ext_lookup.?.unique;
        try state.ensureProviderDependency(ext_mod.unit);
        for (ext_mod.ambiguous_arities) |span| {
            if (span.covers(name, arity)) return true;
        }
        for (ext_mod.callables) |c| {
            if (std.mem.eql(u8, c.name, name) and arity >= c.min_arity and arity <= c.arity) {
                if (c.split or (c.is_public and imp.matchesCallableKind(c.is_function))) return true;
            }
        }
    }
    return false;
}

fn allowsRule4WithState(
    state: *AnalyzeState,
    scope: LexScope,
    name: []const u8,
    arity: u32,
) Allocator.Error!bool {
    if (scope.unknown_import_source or scope.in_clause_has_import or scope.clause_disables_rules_4_5) return false;
    if (std.mem.eql(u8, name, "not in") and arity == 2) {
        return (try allowsRule4WithState(state, scope, "in", 2)) and
            (try allowsRule4WithState(state, scope, "not", 1));
    }
    if (scope.isKernelExcluded(name, arity)) return false;
    if (!isKernelRule4Target(name, arity)) return false;
    const eval = try evaluateImports(state, scope, name, arity, true);
    return eval == .none;
}

fn isExpansionFreeLocalCallee(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    name: []const u8,
    arity: u32,
) Allocator.Error!bool {
    if (std.mem.eql(u8, name, "use")) return false;
    if (classifySpecialForm(name, arity) != null) return true;

    // Unconditional local `def`/`defp`/`defdelegate`/`defguard`/`defguardp` run
    // (never conditional `if`/`for` region spans, which may compile zero clauses).
    if (!mod_rec.hasWithheldArity(name, arity)) {
        var matches: usize = 0;
        var all_safe = true;
        for (mod_rec.runs) |run| {
            if (!std.mem.eql(u8, run.name, name)) continue;
            if (arity >= run.min_arity and arity <= run.arity) {
                if (run.split_or_conflict or !run.construct.isExpansionFree()) all_safe = false;
                matches += 1;
            }
        }
        if (matches == 1) {
            if (all_safe and !(try hasImportedConflictWithLocal(state, scope, name, arity))) return true;
            return false;
        }
        if (matches > 1) return false;
    } else {
        return false;
    }

    const eval = try evaluateImports(state, scope, name, arity, false);
    switch (eval) {
        .none => return isKernelRule4Target(name, arity) and !scope.isKernelExcluded(name, arity),
        .unique_module => |um| {
            if (mod_rec.hasInjectedCallback(name, arity) or scope.isKernelExportActive(name, arity)) return false;
            return isKnownExpansionFreeCrossModuleCallable(state, um.module_name, name, arity, scope);
        },
        .unique_stdlib => |std_exp| {
            if (mod_rec.hasInjectedCallback(name, arity) or scope.isKernelExportActive(name, arity)) return false;
            return std_exp.kind != .non_expr_macro;
        },
        .open_or_ambiguous => return isKernelRule4Target(name, arity) and !scope.isKernelExcluded(name, arity),
    }
}

/// Checks without side-effecting diagnostics whether `(mod_name, fun, arity)`
/// resolves uniquely to a covered public function or `defguard` (which cannot
/// expand into `alias`/`import`/`require`/`use`).
fn isKnownExpansionFreeCrossModuleCallable(
    state: *AnalyzeState,
    mod_name: []const u8,
    fun: []const u8,
    arity: u32,
    scope: LexScope,
) Allocator.Error!bool {
    const res = try resolveModuleCallable(state, mod_name, fun, arity, scope, .expansion_probe);
    return switch (res) {
        .resolved_local => |loc| loc.is_function or loc.is_guard,
        .resolved_external => |ext| ext.is_function or ext.is_guard,
        .unresolved => false,
    };
}

const CallSiteKind = enum {
    remote,
    remote_capture,
    imported_only,
    imported_open,
    delegate,
    expansion_probe,
};

const ResolvedCallable = union(enum) {
    resolved_local: struct {
        entity_index: u32,
        is_function: bool,
        is_guard: bool = false,
    },
    resolved_external: struct {
        target: contract.ExternalTarget,
        is_function: bool,
        is_guard: bool = false,
    },
    unresolved: []const u8,
};

fn resolveModuleCallable(
    state: *AnalyzeState,
    canonical_mod: []const u8,
    fun_name: []const u8,
    arity: u32,
    scope: LexScope,
    site_kind: CallSiteKind,
) Allocator.Error!ResolvedCallable {
    var local_found: ?*const ModuleRecord = null;
    var local_count: usize = 0;
    for (state.modules.items) |*m| {
        const est = m.established_name orelse continue;
        if (std.mem.eql(u8, est, canonical_mod)) {
            local_found = m;
            local_count += 1;
        }
    }

    const ext_lookup = state.context.lookup(canonical_mod);
    const ext_visible_count: usize = if (ext_lookup) |ext| switch (ext) {
        .unique => 1,
        .ambiguous => |n| n,
        .out_of_scope => 0,
    } else 0;
    const ext_out_of_scope_count: usize = if (ext_lookup) |ext| switch (ext) {
        .out_of_scope => |n| n,
        else => 0,
    } else 0;

    const total_visible = local_count + ext_visible_count;
    if (total_visible > 1) {
        return .{ .unresolved = "more than one indexed Elixir module in scope establishes this module name, so the target is ambiguous" };
    }
    if (total_visible == 0) {
        if (ext_out_of_scope_count > 0) {
            return .{ .unresolved = "target Elixir module is declared only outside this unit's Mix visibility scope" };
        }
        return .{ .unresolved = switch (site_kind) {
            .remote, .expansion_probe => "remote call through an alias; no indexed Elixir module in scope establishes this module",
            .remote_capture => "remote function capture through an alias; no indexed Elixir module in scope establishes this module",
            .imported_only => "imported call via `only:`; no indexed Elixir module in scope establishes the imported module",
            .imported_open => "imported call; no indexed Elixir module in scope establishes the imported module",
            .delegate => "`defdelegate` target module is not established in any visible indexed Elixir unit",
        } };
    }

    if (local_count == 1) {
        const m = local_found.?;
        if (m.untrusted_form != null) {
            return .{ .unresolved = "target module contains an untrusted macro or directive that may alter its exported definitions" };
        }
        if (m.hasWithheldArity(fun_name, arity)) {
            return .{ .unresolved = "target module declares this name and arity inside a conditional or comprehension region" };
        }
        var match_count: usize = 0;
        var matched_run: ?*const ClauseRun = null;
        for (m.runs) |*run| {
            if (!std.mem.eql(u8, run.name, fun_name)) continue;
            if (arity >= run.min_arity and arity <= run.arity) {
                match_count += 1;
                matched_run = run;
            }
        }
        if (match_count == 0) {
            return .{ .unresolved = "target module declares no covered public callable covering this name and arity" };
        }
        if (match_count > 1) {
            return .{ .unresolved = "target module has overlapping default-argument definitions for this name and arity" };
        }
        const run = matched_run.?;
        if (run.split_or_conflict) {
            return .{ .unresolved = "target module has a split or conflicting definition for this name and arity" };
        }
        if (!run.construct.isPublic()) {
            return .{ .unresolved = "target definition in the target module is private (`defp`/`defmacrop`/`defguardp`)" };
        }
        if (!run.construct.isFunction()) {
            switch (site_kind) {
                .delegate => {
                    return .{ .unresolved = "`defdelegate` invokes a runtime function and cannot target a `defmacro`" };
                },
                .expansion_probe => {
                    if (!run.construct.isGuard()) {
                        return .{ .unresolved = "target is a non-guard `defmacro` that may expand into directives" };
                    }
                },
                .remote, .remote_capture => {
                    if (!scope.isModuleRequired(canonical_mod)) {
                        return .{ .unresolved = "target in the target module is a macro (`defmacro`/`defguard`), and the module is not required in scope" };
                    }
                },
                .imported_only, .imported_open => {},
            }
        }
        return .{ .resolved_local = .{
            .entity_index = run.entity_index,
            .is_function = run.construct.isFunction(),
            .is_guard = run.construct.isGuard(),
        } };
    }

    // Unique external module in `state.context`.
    const ext_mod = ext_lookup.?.unique;
    if (!ext_mod.exports_closed) {
        return .{ .unresolved = "target module contains an untrusted macro or directive that may alter its exported definitions" };
    }
    for (ext_mod.ambiguous_arities) |span| {
        if (span.covers(fun_name, arity)) {
            return .{ .unresolved = "target module declares this name and arity inside a conditional or comprehension region" };
        }
    }
    var match_count: usize = 0;
    var matched_ext: ?ExternalCallable = null;
    for (ext_mod.callables) |c| {
        if (!std.mem.eql(u8, c.name, fun_name)) continue;
        if (arity >= c.min_arity and arity <= c.arity) {
            match_count += 1;
            matched_ext = c;
        }
    }
    if (match_count == 0) {
        return .{ .unresolved = "target module declares no covered public callable covering this name and arity" };
    }
    if (match_count > 1) {
        return .{ .unresolved = "target module has overlapping default-argument definitions for this name and arity" };
    }
    const chosen = matched_ext.?;
    if (chosen.split) {
        return .{ .unresolved = "target module has a split or conflicting definition for this name and arity" };
    }
    if (!chosen.is_public) {
        return .{ .unresolved = "target definition in the target module is private (`defp`/`defmacrop`/`defguardp`)" };
    }
    if (!chosen.is_function) {
        switch (site_kind) {
            .delegate => {
                return .{ .unresolved = "`defdelegate` invokes a runtime function and cannot target a `defmacro`" };
            },
            .expansion_probe => {
                if (!chosen.is_guard) {
                    return .{ .unresolved = "target is a non-guard `defmacro` that may expand into directives" };
                }
            },
            .remote, .remote_capture => {
                if (!scope.isModuleRequired(canonical_mod)) {
                    return .{ .unresolved = "target in the target module is a macro (`defmacro`/`defguard`), and the module is not required in scope" };
                }
            },
            .imported_only, .imported_open => {},
        }
    }
    if (site_kind != .expansion_probe) {
        try state.ensureProviderDependency(chosen.target.provider);
    }
    return .{ .resolved_external = .{
        .target = chosen.target,
        .is_function = chosen.is_function,
        .is_guard = chosen.is_guard,
    } };
}

fn walkCodeRoot(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    caller_index: u32,
    root: ts.Node,
) Allocator.Error!void {
    const arena = state.arena;

    var stack: std.ArrayList(WalkItem) = .empty;
    try stack.append(arena, .{ .node = root });

    while (stack.pop()) |item| {
        const node = item.node;
        const kind = node.kind();

        if (isComment(node)) continue;

        if (std.mem.eql(u8, kind, "identifier")) {
            if (item.piped_arg) |piped_node| {
                const eff_scope = scope.effectiveAt(piped_node.range().start_byte);
                try emitLocalOrImportedCall(state, mod_rec, eff_scope, caller_index, node, node.text(state.source), 1, null, null, piped_node, &stack);
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "call")) {
            const eff_byte = if (item.piped_arg) |p| p.range().start_byte else node.range().start_byte;
            try handleCall(state, mod_rec, scope.effectiveAt(eff_byte), caller_index, node, item.piped_arg, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "binary_operator")) {
            try handleBinaryOp(state, scope, node, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "unary_operator")) {
            try handleUnaryOp(state, mod_rec, scope, caller_index, node, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "struct")) {
            try handleStructNode(state, scope.effectiveAt(node.range().start_byte), caller_index, node, &stack);
            continue;
        }

        if (std.mem.eql(u8, kind, "access_call")) {
            if (node.childByFieldName("key")) |key| try stack.append(arena, .{ .node = key });
            if (node.childByFieldName("target")) |target| try stack.append(arena, .{ .node = target });
            continue;
        }

        if (std.mem.eql(u8, kind, "sigil")) continue;

        if (std.mem.eql(u8, kind, "string") or
            std.mem.eql(u8, kind, "charlist") or
            std.mem.eql(u8, kind, "quoted_atom") or
            std.mem.eql(u8, kind, "quoted_keyword"))
        {
            try pushInterpolations(arena, &stack, node);
            continue;
        }

        if (std.mem.eql(u8, kind, "stab_clause")) {
            if (node.childByFieldName("right")) |body| try stack.append(arena, .{ .node = body });
            if (node.childByFieldName("left")) |left| {
                if (isBinaryOp(left, state.source, "when")) {
                    if (left.childByFieldName("right")) |guard| try stack.append(arena, .{ .node = guard });
                }
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "pair")) {
            if (node.childByFieldName("value")) |val| try stack.append(arena, .{ .node = val });
            continue;
        }

        if (std.mem.eql(u8, kind, "block") or
            std.mem.eql(u8, kind, "list") or
            std.mem.eql(u8, kind, "tuple") or
            std.mem.eql(u8, kind, "bitstring") or
            std.mem.eql(u8, kind, "map") or
            std.mem.eql(u8, kind, "map_content") or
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
            try pushNamedChildren(arena, &stack, node);
            continue;
        }
    }
}

fn handleStructNode(
    state: *AnalyzeState,
    scope: LexScope,
    caller_index: u32,
    struct_node: ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const target_expr = firstNonCommentChild(struct_node) orelse return;
    const source = state.source;
    const builder = state.builder;
    const arena = state.arena;

    // Runtime variable struct update/match (`%var{...}`) has no static module target.
    if (isRuntimeVarIdentifier(target_expr, source)) return;

    // Call expression (`%get_mod(){...}`, excluding `__MODULE__()`) is a call, not a static struct type.
    if (std.mem.eql(u8, target_expr.kind(), "call") and !isModuleEnvNode(target_expr, source)) {
        try stack.append(arena, .{ .node = target_expr });
        return;
    }

    const written = try builder.dupe(struct_node.text(source));
    const desig = try moduleNodeDesignator(builder, arena, target_expr, source, scope);

    if (try scope.resolveModuleNode(arena, target_expr, source)) |resolved_mod| {
        if (!std.mem.eql(u8, resolved_mod, "Kernel")) {
            switch (try resolveContainerEntity(state, resolved_mod, .defmodule, true)) {
                .resolved_local => |loc_idx| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = caller_index },
                        .target = .{ .local = loc_idx },
                        .evidence = evidenceOf(builder, struct_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = "`%Struct{}` reference resolved through lexical module scope to the unique covered struct `defmodule` in this unit",
                        } },
                    });
                    return;
                },
                .resolved_external => |ext_target| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = caller_index },
                        .target = .{ .external = ext_target },
                        .evidence = evidenceOf(builder, struct_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = "`%Struct{}` reference resolved through lexical module scope to the unique covered struct `defmodule` of a visible `.ex` unit",
                        } },
                    });
                    return;
                },
                .not_found => {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        struct_node,
                        written,
                        desig,
                        "struct target module is not established in any visible indexed Elixir unit",
                    );
                    return;
                },
                .unresolved => |reason| {
                    try emitUnresolvedReference(state, caller_index, struct_node, written, desig, reason);
                    return;
                },
            }
        }
    }

    try emitUnresolvedReference(
        state,
        caller_index,
        struct_node,
        written,
        desig,
        "struct target module or alias binding could not be resolved",
    );
}

fn handleBinaryOp(
    state: *AnalyzeState,
    scope: LexScope,
    node: ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const arena = state.arena;
    const operator = node.childByFieldName("operator") orelse return;
    const op = operator.text(state.source);
    const left = node.childByFieldName("left");
    const right = node.childByFieldName("right");

    if (std.mem.eql(u8, op, "|>")) {
        if (!try allowsRule4WithState(state, scope.effectiveAt(node.range().start_byte), "|>", 2)) return;
        if (right) |r| try stack.append(arena, .{ .node = r, .piped_arg = left });
        return;
    }

    if (std.mem.eql(u8, op, "::")) {
        if (right) |r| try pushBitstringModifierArgs(arena, stack, r, state.source);
        if (left) |l| try stack.append(arena, .{ .node = l });
        return;
    }

    if (std.mem.eql(u8, op, "=") or
        std.mem.eql(u8, op, "|") or
        std.mem.eql(u8, op, "=>") or
        std.mem.eql(u8, op, "<-") or
        std.mem.eql(u8, op, "when") or
        std.mem.eql(u8, op, "\\\\"))
    {
        if (right) |r| try stack.append(arena, .{ .node = r });
        if (left) |l| try stack.append(arena, .{ .node = l });
        return;
    }

    const eff_scope = scope.effectiveAt(node.range().start_byte);
    if (std.mem.eql(u8, op, "//")) {
        if (left) |l| {
            if (isBinaryOp(l, state.source, "..") and try allowsRule4WithState(state, eff_scope, "..", 2)) {
                if (right) |r| try stack.append(arena, .{ .node = r });
                try stack.append(arena, .{ .node = l });
            }
        }
        return;
    }

    if (try allowsRule4WithState(state, eff_scope, op, 2)) {
        if (right) |r| try stack.append(arena, .{ .node = r });
        if (left) |l| try stack.append(arena, .{ .node = l });
    }
}

fn unaryOperand(node: ts.Node) ?ts.Node {
    if (node.childByFieldName("operand")) |opd| {
        if (opd.isNamed()) return opd;
    }
    var idx = node.namedChildCount();
    while (idx > 0) {
        idx -= 1;
        if (node.namedChild(idx)) |child| {
            if (!isComment(child)) return child;
        }
    }
    return null;
}

fn handleUnaryOp(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    caller_index: u32,
    node: ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const arena = state.arena;
    const operator = node.childByFieldName("operator") orelse return;
    const op = operator.text(state.source);
    const operand = unaryOperand(node) orelse return;

    if (std.mem.eql(u8, op, "&")) {
        if (std.mem.eql(u8, operand.kind(), "integer")) return;
        if (parseCaptureRef(operand, state.source)) |cap| {
            try emitCaptureReference(
                state,
                mod_rec,
                scope.effectiveAt(node.range().start_byte),
                caller_index,
                node,
                cap,
                stack,
            );
            return;
        }
        try stack.append(arena, .{ .node = operand });
        return;
    }

    if (std.mem.eql(u8, op, "^")) {
        try stack.append(arena, .{ .node = operand });
        return;
    }

    if (std.mem.eql(u8, op, "@")) return;

    if (try allowsRule4WithState(state, scope.effectiveAt(node.range().start_byte), op, 1)) {
        try stack.append(arena, .{ .node = operand });
    }
}

const CaptureTarget = union(enum) {
    unqualified: []const u8,
    remote: struct {
        left: ts.Node,
        right_name: []const u8,
        right_is_ident: bool,
    },
};

const ParsedCaptureRef = struct {
    target: CaptureTarget,
    arity: ?u32,
};

fn parseElixirUnsignedInt(raw: []const u8) ?u32 {
    if (raw.len == 0) return null;
    var acc: u32 = 0;
    var saw_digit = false;
    for (raw) |ch| {
        if (ch == '_') continue;
        if (ch < '0' or ch > '9') return null;
        saw_digit = true;
        acc = std.math.mul(u32, acc, 10) catch return null;
        acc = std.math.add(u32, acc, ch - '0') catch return null;
    }
    return if (saw_digit) acc else null;
}

fn parseCaptureRef(operand: ts.Node, source: []const u8) ?ParsedCaptureRef {
    if (!isBinaryOp(operand, source, "/")) return null;
    const right = operand.childByFieldName("right") orelse return null;
    if (!std.mem.eql(u8, right.kind(), "integer")) return null;
    const left = operand.childByFieldName("left") orelse return null;
    const arity = parseElixirUnsignedInt(right.text(source));

    const lk = left.kind();
    if (std.mem.eql(u8, lk, "identifier")) {
        const name = left.text(source);
        if (isZeroArityEnvForm(name)) return null;
        return .{ .target = .{ .unqualified = name }, .arity = arity };
    }
    if (std.mem.eql(u8, lk, "operator_identifier")) {
        return .{ .target = .{ .unqualified = left.text(source) }, .arity = arity };
    }
    if (std.mem.eql(u8, lk, "call")) {
        if (findChildOfKind(left, "arguments") != null or findChildOfKind(left, "do_block") != null) return null;
        const call_target = left.childByFieldName("target") orelse return null;
        if (!std.mem.eql(u8, call_target.kind(), "dot")) return null;
        const dot_left = call_target.childByFieldName("left") orelse return null;
        const dot_right = call_target.childByFieldName("right") orelse return null;
        const rk = dot_right.kind();
        const right_is_ident = std.mem.eql(u8, rk, "identifier") or std.mem.eql(u8, rk, "operator_identifier");
        return .{
            .target = .{ .remote = .{
                .left = dot_left,
                .right_name = dot_right.text(source),
                .right_is_ident = right_is_ident,
            } },
            .arity = arity,
        };
    }
    return null;
}

fn emitCaptureReference(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    caller_index: u32,
    capture_node: ts.Node,
    cap: ParsedCaptureRef,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const builder = state.builder;
    const arena = state.arena;
    const written = try builder.dupe(capture_node.text(state.source));

    switch (cap.target) {
        .unqualified => |name| {
            const name_duped = try builder.dupe(name);
            const arity = cap.arity orelse {
                try emitUnresolvedReference(
                    state,
                    caller_index,
                    capture_node,
                    written,
                    .{ .name = name_duped },
                    "function capture arity literal could not be parsed",
                );
                return;
            };

            if (mod_rec.hasWithheldArity(name, arity)) {
                try emitUnresolvedReference(
                    state,
                    caller_index,
                    capture_node,
                    written,
                    .{ .name = name_duped },
                    "the enclosing module conditionally or dynamically defines a clause covering this name and arity",
                );
                return;
            }

            var match_count: usize = 0;
            var matched_run: ?*const ClauseRun = null;
            for (mod_rec.runs) |*run| {
                if (!std.mem.eql(u8, run.name, name)) continue;
                if (arity >= run.min_arity and arity <= run.arity) {
                    match_count += 1;
                    matched_run = run;
                }
            }

            if (match_count == 1) {
                const run = matched_run.?;
                if (run.split_or_conflict) {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        capture_node,
                        written,
                        .{ .name = name_duped },
                        "the enclosing module has a split or conflicting clause for this name and arity",
                    );
                    return;
                }
                if (try hasImportedConflictWithLocal(state, scope, name, arity)) {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        capture_node,
                        written,
                        .{ .name = name_duped },
                        "local definition conflicts with an imported callable of the same name and arity",
                    );
                    return;
                }
                try builder.addRelationship(.{
                    .kind = .references,
                    .source = .{ .entity = caller_index },
                    .target = .{ .local = run.entity_index },
                    .evidence = evidenceOf(builder, capture_node.range(), written),
                    .resolution = .{ .fact = .{
                        .method = "unqualified `&name/arity` capture resolved to the enclosing module's unique non-split callable covering its arity",
                    } },
                });
                return;
            }

            if (match_count > 1) {
                try emitUnresolvedReference(
                    state,
                    caller_index,
                    capture_node,
                    written,
                    .{ .name = name_duped },
                    "more than one clause run in the enclosing module covers this name and arity through defaults",
                );
                return;
            }

            const eval = try evaluateImports(state, scope, name, arity, true);
            switch (eval) {
                .unique_module => |um| {
                    if (mod_rec.hasInjectedCallback(name, arity)) {
                        try emitUnresolvedReference(
                            state,
                            caller_index,
                            capture_node,
                            written,
                            .{ .name = name_duped },
                            "no covered clause run in the enclosing module covers this name and arity, and imports conflict with an injected callback",
                        );
                        return;
                    }
                    if (scope.isKernelExportActive(name, arity)) {
                        try emitUnresolvedReference(
                            state,
                            caller_index,
                            capture_node,
                            written,
                            .{ .name = name_duped },
                            "no covered clause run in the enclosing module covers this name and arity, and the imported callable collides with auto-imported `Kernel`",
                        );
                        return;
                    }
                    const site_kind: CallSiteKind = if (um.mode == .only_list) .imported_only else .imported_open;
                    switch (try resolveModuleCallable(state, um.module_name, name, arity, scope, site_kind)) {
                        .resolved_local => |loc| {
                            try builder.addRelationship(.{
                                .kind = .references,
                                .source = .{ .entity = caller_index },
                                .target = .{ .local = loc.entity_index },
                                .evidence = evidenceOf(builder, capture_node.range(), written),
                                .resolution = .{ .fact = .{
                                    .method = "unqualified `&name/arity` capture resolved via `import` to the unique covered public callable in this unit",
                                } },
                            });
                            return;
                        },
                        .resolved_external => |ext| {
                            try builder.addRelationship(.{
                                .kind = .references,
                                .source = .{ .entity = caller_index },
                                .target = .{ .external = ext.target },
                                .evidence = evidenceOf(builder, capture_node.range(), written),
                                .resolution = .{ .fact = .{
                                    .method = "unqualified `&name/arity` capture resolved via `import` to the unique covered public callable of a visible `.ex` unit",
                                } },
                            });
                            return;
                        },
                        .unresolved => |reason| {
                            try emitUnresolvedReference(state, caller_index, capture_node, written, .{ .name = name_duped }, reason);
                            return;
                        },
                    }
                },
                .unique_stdlib => {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        capture_node,
                        written,
                        .{ .name = name_duped },
                        "no covered clause run in the enclosing module covers this name and arity; resolves to an unindexed standard-library import",
                    );
                    return;
                },
                .open_or_ambiguous => {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        capture_node,
                        written,
                        .{ .name = name_duped },
                        "no covered clause run in the enclosing module covers this name and arity, and imports for this name and arity are open or ambiguous",
                    );
                    return;
                },
                .none => {
                    try emitUnresolvedReference(
                        state,
                        caller_index,
                        capture_node,
                        written,
                        .{ .name = name_duped },
                        "no covered clause run in the enclosing module covers this name and arity; it may be from Kernel or defined by an uncovered construct",
                    );
                    return;
                },
            }
        },
        .remote => |rem| {
            const left_is_alias = std.mem.eql(u8, rem.left.kind(), "alias");
            const designator: model.Designator = if (rem.right_is_ident) .{
                .name = try builder.dupe(rem.right_name),
                .qualifier = if (left_is_alias) try builder.dupe(rem.left.text(state.source)) else null,
            } else .{ .name = "" };

            try stack.append(arena, .{ .node = rem.left });

            if (rem.right_is_ident) {
                if (cap.arity) |arity| {
                    if (try scope.resolveModuleNode(arena, rem.left, state.source)) |resolved_mod| {
                        if (!std.mem.eql(u8, resolved_mod, "Kernel")) {
                            switch (try resolveModuleCallable(state, resolved_mod, rem.right_name, arity, scope, .remote_capture)) {
                                .resolved_local => |loc| {
                                    try builder.addRelationship(.{
                                        .kind = .references,
                                        .source = .{ .entity = caller_index },
                                        .target = .{ .local = loc.entity_index },
                                        .evidence = evidenceOf(builder, capture_node.range(), written),
                                        .resolution = .{ .fact = .{
                                            .method = "remote `&Mod.name/arity` capture resolved through lexical module scope to the unique covered public callable in this unit",
                                        } },
                                    });
                                    return;
                                },
                                .resolved_external => |ext| {
                                    try builder.addRelationship(.{
                                        .kind = .references,
                                        .source = .{ .entity = caller_index },
                                        .target = .{ .external = ext.target },
                                        .evidence = evidenceOf(builder, capture_node.range(), written),
                                        .resolution = .{ .fact = .{
                                            .method = "remote `&Mod.name/arity` capture resolved through lexical module scope to the unique covered public callable of a visible `.ex` unit",
                                        } },
                                    });
                                    return;
                                },
                                .unresolved => |reason| {
                                    try emitUnresolvedReference(state, caller_index, capture_node, written, designator, reason);
                                    return;
                                },
                            }
                        }
                    }
                }
            }

            try emitUnresolvedReference(
                state,
                caller_index,
                capture_node,
                written,
                designator,
                if (left_is_alias)
                    "remote function capture through an alias; target module or alias binding could not be resolved"
                else
                    "remote function capture through a non-alias target; dynamic and `Kernel` captures are not resolved",
            );
        },
    }
}

fn handleCall(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    caller_index: u32,
    call: ts.Node,
    piped_arg: ?ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const arena = state.arena;
    const extra_arity: u32 = if (piped_arg != null) 1 else 0;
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
                    try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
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
                        if (branch.childByFieldName("left")) |predicate| try stack.append(arena, .{ .node = predicate });
                        if (branch.childByFieldName("right")) |body| try stack.append(arena, .{ .node = body });
                    }
                    return;
                },
                .code_form => {
                    try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                    return;
                },
            }
        }

        try emitLocalOrImportedCall(state, mod_rec, scope, caller_index, call, name, arity, arguments, do_block, piped_arg, stack);
        return;
    }

    if (std.mem.eql(u8, target_kind, "dot")) {
        const left = target.childByFieldName("left");
        const right = target.childByFieldName("right");

        if (right == null) {
            const written = try state.builder.dupe(target.text(state.source));
            try emitUnresolvedCall(
                state,
                caller_index,
                call,
                written,
                .{ .name = "" },
                "anonymous call `f.(...)`; the callee is a runtime value",
            );
            try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
            if (left) |l| try stack.append(arena, .{ .node = l });
            return;
        }

        const right_node = right.?;
        const left_is_alias = if (left) |l| std.mem.eql(u8, l.kind(), "alias") else false;

        if (!left_is_alias and arguments == null and do_block == null and extra_arity == 0) {
            if (left) |l| try stack.append(arena, .{ .node = l });
            return;
        }

        var arity: u32 = extra_arity;
        if (arguments) |args| arity += countNonCommentChildren(args);
        if (do_block != null) arity += 1;

        const written = try state.builder.dupe(target.text(state.source));
        const right_is_ident = std.mem.eql(u8, right_node.kind(), "identifier");
        const right_name = right_node.text(state.source);

        // Try resolving alias / `__MODULE__` / `__MODULE__.Sub` remote calls when
        // the callee is an identifier and not `Kernel`.
        if (right_is_ident and left != null) {
            const l = left.?;
            if (try scope.resolveModuleNode(arena, l, state.source)) |resolved_mod| {
                if (!std.mem.eql(u8, resolved_mod, "Kernel")) {
                    const outcome = try resolveModuleCallable(state, resolved_mod, right_name, arity, scope, .remote);
                    switch (outcome) {
                        .resolved_local => |loc| {
                            try state.builder.addRelationship(.{
                                .kind = .calls,
                                .source = .{ .entity = caller_index },
                                .target = .{ .local = loc.entity_index },
                                .evidence = evidenceOf(state.builder, call.range(), written),
                                .resolution = .{ .fact = .{
                                    .method = "remote call resolved through lexical module scope to the unique covered public callable in this unit",
                                } },
                            });
                            if (loc.is_function) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                            try stack.append(arena, .{ .node = l });
                            return;
                        },
                        .resolved_external => |ext| {
                            try state.builder.addRelationship(.{
                                .kind = .calls,
                                .source = .{ .entity = caller_index },
                                .target = .{ .external = ext.target },
                                .evidence = evidenceOf(state.builder, call.range(), written),
                                .resolution = .{ .fact = .{
                                    .method = "remote call resolved through lexical module scope to the unique covered public callable of a visible `.ex` unit",
                                } },
                            });
                            if (ext.is_function) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                            try stack.append(arena, .{ .node = l });
                            return;
                        },
                        .unresolved => |reason| {
                            const designator: model.Designator = .{
                                .name = try state.builder.dupe(right_name),
                                .qualifier = if (left_is_alias) try state.builder.dupe(l.text(state.source)) else null,
                            };
                            try emitUnresolvedCall(state, caller_index, call, written, designator, reason);
                            if (lookupStdlibExports(resolved_mod, false)) |std_exports| {
                                if (findStdlibExport(std_exports, right_name, arity)) |std_exp| {
                                    if (!scope.clause_disables_rules_4_5) {
                                        try pushStdlibCalleeArgs(arena, stack, state.source, std_exp.kind, piped_arg, arguments, do_block);
                                    }
                                    try stack.append(arena, .{ .node = l });
                                    return;
                                }
                            }
                            const walk_args = try shouldWalkUnresolvedRemoteArgs(state, scope, l, right_is_ident, right_name, arity);
                            if (walk_args) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                            try stack.append(arena, .{ .node = l });
                            return;
                        },
                    }
                }
            }
        }

        const designator: model.Designator = if (right_is_ident) .{
            .name = try state.builder.dupe(right_name),
            .qualifier = if (left_is_alias) try state.builder.dupe(left.?.text(state.source)) else null,
        } else .{ .name = "" };

        const explanation = if (left_is_alias)
            if (right_is_ident)
                "remote call through an alias; target module or alias binding could not be resolved"
            else
                "remote call whose callee is not an identifier"
        else if (right_is_ident)
            "remote call through a non-alias target; remote and dynamic calls are not resolved"
        else
            "remote call whose callee is not an identifier";

        try emitUnresolvedCall(state, caller_index, call, written, designator, explanation);

        const walk_args = if (left) |l|
            try shouldWalkUnresolvedRemoteArgs(state, scope, l, right_is_ident, right_name, arity)
        else
            false;
        if (walk_args) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
        if (left) |l| try stack.append(arena, .{ .node = l });
        return;
    }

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

/// Narrowed Rule 5 (ADR 019 §2): decides whether arguments of an unresolved
/// remote call `left.right(...)` are evaluated code positions.
fn shouldWalkUnresolvedRemoteArgs(
    state: *AnalyzeState,
    scope: LexScope,
    left: ts.Node,
    right_is_ident: bool,
    right_name: []const u8,
    arity: u32,
) Allocator.Error!bool {
    const source = state.source;
    // Runtime variable (`mod.run(helper())`) is always a function call.
    if (isRuntimeVarIdentifier(left, source)) return true;

    // `__MODULE__` inside a non-`Kernel` module cannot be `require`d while
    // compiling itself, so `__MODULE__.run(helper())` is a runtime call.
    if (isModuleEnvNode(left, source)) {
        if (scope.enclosing_module) |enc| {
            if (!std.mem.eql(u8, enc, "Kernel")) return true;
        } else {
            return true;
        }
    }

    if (scope.clause_disables_rules_4_5) return false;

    // `Kernel` is always required: only `Kernel` functions and allowlisted
    // `Kernel` code macros walk their arguments.
    if (try scope.mayDenoteKernel(state.arena, left, source)) {
        return right_is_ident and isKernelRule4Target(right_name, arity);
    }

    if (std.mem.eql(u8, left.kind(), "atom")) {
        return !scope.mayAtomBeRequired(left.text(source));
    }

    if (try scope.resolveModuleNode(state.arena, left, source)) |resolved_mod| {
        return !scope.mayModuleBeRequired(resolved_mod);
    }

    return false;
}

fn emitLocalOrImportedCall(
    state: *AnalyzeState,
    mod_rec: *const ModuleRecord,
    scope: LexScope,
    caller_index: u32,
    call_node: ts.Node,
    name: []const u8,
    arity: u32,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
    piped_arg: ?ts.Node,
    stack: *std.ArrayList(WalkItem),
) Allocator.Error!void {
    const builder = state.builder;
    const arena = state.arena;
    const written = try builder.dupe(name);

    if (mod_rec.hasWithheldArity(name, arity)) {
        try emitUnresolvedCall(
            state,
            caller_index,
            call_node,
            written,
            .{ .name = written },
            "the enclosing module conditionally or dynamically defines a clause covering this name and arity",
        );
        return;
    }

    var match_count: usize = 0;
    var matched_run: ?*const ClauseRun = null;
    for (mod_rec.runs) |*run| {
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
        if (try hasImportedConflictWithLocal(state, scope, name, arity)) {
            try emitUnresolvedCall(
                state,
                caller_index,
                call_node,
                written,
                .{ .name = written },
                "local definition conflicts with an imported callable of the same name and arity",
            );
            return;
        }

        try builder.addRelationship(.{
            .kind = .calls,
            .source = .{ .entity = caller_index },
            .target = .{ .local = run.entity_index },
            .evidence = evidenceOf(builder, call_node.range(), written),
            .resolution = .{ .fact = .{
                .method = "local call in an established code position matching the enclosing module's one non-split definition covering its arity",
            } },
        });

        if (run.construct.isFunction()) {
            try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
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

    const eval = try evaluateImports(state, scope, name, arity, true);
    switch (eval) {
        .unique_module => |um| {
            if (mod_rec.hasInjectedCallback(name, arity)) {
                try emitUnresolvedCall(
                    state,
                    caller_index,
                    call_node,
                    written,
                    .{ .name = written },
                    "no covered clause run in the enclosing module covers this name and arity, and imports conflict with an injected callback",
                );
                return;
            }
            if (scope.isKernelExportActive(name, arity)) {
                try emitUnresolvedCall(
                    state,
                    caller_index,
                    call_node,
                    written,
                    .{ .name = written },
                    "no covered clause run in the enclosing module covers this name and arity, and the imported callable collides with auto-imported `Kernel`",
                );
                return;
            }
            const site_kind: CallSiteKind = if (um.mode == .only_list) .imported_only else .imported_open;
            const outcome = try resolveModuleCallable(state, um.module_name, name, arity, scope, site_kind);
            switch (outcome) {
                .resolved_local => |loc| {
                    try builder.addRelationship(.{
                        .kind = .calls,
                        .source = .{ .entity = caller_index },
                        .target = .{ .local = loc.entity_index },
                        .evidence = evidenceOf(builder, call_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = if (um.mode == .only_list)
                                "imported call resolved via `import ..., only:` to the unique covered public callable in this unit"
                            else
                                "imported call resolved via closed `import` to the unique covered public callable in this unit",
                        } },
                    });
                    if (loc.is_function) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                    return;
                },
                .resolved_external => |ext| {
                    try builder.addRelationship(.{
                        .kind = .calls,
                        .source = .{ .entity = caller_index },
                        .target = .{ .external = ext.target },
                        .evidence = evidenceOf(builder, call_node.range(), written),
                        .resolution = .{ .fact = .{
                            .method = if (um.mode == .only_list)
                                "imported call resolved via `import ..., only:` to the unique covered public callable of a visible `.ex` unit"
                            else
                                "imported call resolved via closed `import` to the unique covered public callable of a visible `.ex` unit",
                        } },
                    });
                    if (ext.is_function) try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
                    return;
                },
                .unresolved => |reason| {
                    try emitUnresolvedCall(state, caller_index, call_node, written, .{ .name = written }, reason);
                    return;
                },
            }
        },
        .unique_stdlib => |std_exp| {
            if (mod_rec.hasInjectedCallback(name, arity) or scope.isKernelExportActive(name, arity)) {
                try emitUnresolvedCall(
                    state,
                    caller_index,
                    call_node,
                    written,
                    .{ .name = written },
                    "no covered clause run in the enclosing module covers this name and arity, and imports are ambiguous with `Kernel` or an injected callback",
                );
                return;
            }
            try emitUnresolvedCall(
                state,
                caller_index,
                call_node,
                written,
                .{ .name = written },
                "no covered clause run in the enclosing module covers this name and arity; resolves to an unindexed standard-library import",
            );
            if (!scope.clause_disables_rules_4_5) {
                try pushStdlibCalleeArgs(arena, stack, state.source, std_exp.kind, piped_arg, arguments, do_block);
            }
            return;
        },
        .open_or_ambiguous => {
            try emitUnresolvedCall(
                state,
                caller_index,
                call_node,
                written,
                .{ .name = written },
                "no covered clause run in the enclosing module covers this name and arity, and imports for this name and arity are open or ambiguous",
            );
            return;
        },
        .none => {},
    }

    try emitUnresolvedCall(
        state,
        caller_index,
        call_node,
        written,
        .{ .name = written },
        "no covered clause run in the enclosing module covers this name and arity; it may be imported, from Kernel, or defined by an uncovered construct",
    );

    if (try allowsRule4WithState(state, scope, name, arity)) {
        try pushCallArgs(arena, stack, piped_arg, arguments, do_block);
    }
}

fn pushStdlibCalleeArgs(
    arena: Allocator,
    stack: *std.ArrayList(WalkItem),
    source: []const u8,
    kind: StdlibCalleeKind,
    piped_arg: ?ts.Node,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
) Allocator.Error!void {
    switch (kind) {
        .regular_fn, .single_expr_macro => try pushCallArgs(arena, stack, piped_arg, arguments, do_block),
        .receive_pattern_macro => try pushReceiveAssertionArgs(arena, stack, source, piped_arg, arguments, do_block),
        .non_expr_macro => {},
    }
}

fn pushReceiveAssertionArgs(
    arena: Allocator,
    stack: *std.ArrayList(WalkItem),
    source: []const u8,
    piped_arg: ?ts.Node,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
) Allocator.Error!void {
    if (do_block) |block| try stack.append(arena, .{ .node = block });
    if (piped_arg) |p| {
        if (arguments) |args| try stack.append(arena, .{ .node = args });
        if (isBinaryOp(p, source, "when")) {
            if (p.childByFieldName("right")) |guard| try stack.append(arena, .{ .node = guard });
        }
        return;
    }
    const args = arguments orelse return;
    const total = args.namedChildCount();
    var idx = total;
    var first_non_comment: ?u32 = null;
    var scan: u32 = 0;
    while (scan < total) : (scan += 1) {
        if (args.namedChild(scan)) |c| {
            if (!isComment(c)) {
                first_non_comment = scan;
                break;
            }
        }
    }
    const pat_idx = first_non_comment orelse return;
    while (idx > 0) {
        idx -= 1;
        const child = args.namedChild(idx) orelse continue;
        if (isComment(child)) continue;
        if (idx == pat_idx) {
            if (isBinaryOp(child, source, "when")) {
                if (child.childByFieldName("right")) |guard| try stack.append(arena, .{ .node = guard });
            }
        } else {
            try stack.append(arena, .{ .node = child });
        }
    }
}

fn emitUnresolvedReference(
    state: *AnalyzeState,
    source_index: u32,
    ref_node: ts.Node,
    written: []const u8,
    designator: model.Designator,
    explanation: []const u8,
) Allocator.Error!void {
    if (written.len == 0) return;
    try state.builder.addRelationship(.{
        .kind = .references,
        .source = .{ .entity = source_index },
        .target = .{ .designator = designator },
        .evidence = evidenceOf(state.builder, ref_node.range(), written),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = explanation,
        } },
    });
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
    arena: Allocator,
    stack: *std.ArrayList(WalkItem),
    piped_arg: ?ts.Node,
    arguments: ?ts.Node,
    do_block: ?ts.Node,
) Allocator.Error!void {
    if (do_block) |block| try stack.append(arena, .{ .node = block });
    if (arguments) |args| try stack.append(arena, .{ .node = args });
    if (piped_arg) |p| try stack.append(arena, .{ .node = p });
}

fn pushNamedChildren(arena: Allocator, stack: *std.ArrayList(WalkItem), node: ts.Node) Allocator.Error!void {
    var index = node.namedChildCount();
    while (index > 0) {
        index -= 1;
        if (node.namedChild(index)) |child| try stack.append(arena, .{ .node = child });
    }
}

fn pushBitstringModifierArgs(
    arena: Allocator,
    stack: *std.ArrayList(WalkItem),
    spec: ts.Node,
    source: []const u8,
) Allocator.Error!void {
    var current = spec;
    while (isBinaryOp(current, source, "-")) {
        if (current.childByFieldName("right")) |modifier| {
            try pushSizeOrUnitArgs(arena, stack, modifier, source);
        }
        current = current.childByFieldName("left") orelse return;
    }
    try pushSizeOrUnitArgs(arena, stack, current, source);
}

fn pushSizeOrUnitArgs(
    arena: Allocator,
    stack: *std.ArrayList(WalkItem),
    modifier: ts.Node,
    source: []const u8,
) Allocator.Error!void {
    if (!std.mem.eql(u8, modifier.kind(), "call")) return;
    const target = modifier.childByFieldName("target") orelse return;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return;
    const name = target.text(source);
    if (!std.mem.eql(u8, name, "size") and !std.mem.eql(u8, name, "unit")) return;
    if (findChildOfKind(modifier, "arguments")) |args| try stack.append(arena, .{ .node = args });
}

fn pushInterpolations(arena: Allocator, stack: *std.ArrayList(WalkItem), node: ts.Node) Allocator.Error!void {
    var index = node.namedChildCount();
    while (index > 0) {
        index -= 1;
        const child = node.namedChild(index) orelse continue;
        if (std.mem.eql(u8, child.kind(), "interpolation")) {
            try stack.append(arena, .{ .node = child });
        }
    }
}

fn establishTopModuleName(
    arena: Allocator,
    written_alias: []const u8,
    top_scope: LexScope,
    top_alias_tainted: bool,
    builder: *contract.BatchBuilder,
) Allocator.Error!?[]const u8 {
    if (try establishTopModuleNameScratch(arena, written_alias, top_scope, top_alias_tainted)) |s| {
        return try builder.dupe(s);
    }
    return null;
}

fn establishTopModuleNameScratch(
    arena: Allocator,
    written_alias: []const u8,
    top_scope: LexScope,
    top_alias_tainted: bool,
) Allocator.Error!?[]const u8 {
    const norm = try normalizeAliasText(arena, written_alias);
    if (std.mem.startsWith(u8, norm, "Elixir.") and norm.len > "Elixir.".len) {
        return norm["Elixir.".len..];
    }
    if (top_alias_tainted) return null;
    return top_scope.resolveNormalizedAlias(arena, norm);
}

fn establishNestedModuleName(
    arena: Allocator,
    written_alias: []const u8,
    parent_established: ?[]const u8,
) Allocator.Error!?[]const u8 {
    const norm = try normalizeAliasText(arena, written_alias);
    if (std.mem.startsWith(u8, norm, "Elixir.") and norm.len > "Elixir.".len) {
        return norm["Elixir.".len..];
    }
    const parent = parent_established orelse return null;
    return try std.fmt.allocPrint(arena, "{s}.{s}", .{ parent, norm });
}

/// Top-level forms other than `defmodule`, `defprotocol`, `defimpl`, `import`,
/// `alias`, and `require` that may inject arbitrary aliases before a subsequent
/// top-level container declaration.
fn mayTaintTopLevelAlias(node: ts.Node, source: []const u8) bool {
    if (!std.mem.eql(u8, node.kind(), "call")) return false;
    const target = node.childByFieldName("target") orelse return true;
    if (std.mem.eql(u8, target.kind(), "identifier")) {
        const name = target.text(source);
        if (std.mem.eql(u8, name, "import") or
            std.mem.eql(u8, name, "alias") or
            std.mem.eql(u8, name, "require") or
            std.mem.eql(u8, name, "defprotocol") or
            std.mem.eql(u8, name, "defimpl"))
        {
            return false;
        }
    }
    return true;
}

fn establishDefimplNameScratch(
    arena: Allocator,
    parsed: ParsedModule,
    scope: LexScope,
    parent_defmodule_established: ?[]const u8,
    source: []const u8,
) Allocator.Error!?[]const u8 {
    const pnode = parsed.impl_proto_node orelse return null;
    const proto_mod = (try scope.resolveModuleNode(arena, pnode, source)) orelse return null;
    const target_mod = if (parsed.impl_for_node) |fnode|
        (try scope.resolveModuleNode(arena, fnode, source)) orelse return null
    else
        parent_defmodule_established orelse return null;
    return try std.fmt.allocPrint(arena, "{s}.{s}", .{ proto_mod, target_mod });
}

fn isStaticModuleRefNode(node: ts.Node, source: []const u8) bool {
    const k = node.kind();
    if (std.mem.eql(u8, k, "alias")) return true;
    if (isModuleEnvNode(node, source)) return true;
    if (std.mem.eql(u8, k, "dot")) {
        const left = node.childByFieldName("left") orelse return false;
        const right = node.childByFieldName("right") orelse return false;
        return std.mem.eql(u8, right.kind(), "alias") and isStaticModuleRefNode(left, source);
    }
    return false;
}

fn hasDuplicateCanonicalName(names: []const ?[]const u8) bool {
    for (names, 0..) |maybe_a, i| {
        const a = maybe_a orelse continue;
        for (names[i + 1 ..]) |maybe_b| {
            const b = maybe_b orelse continue;
            if (std.mem.eql(u8, a, b)) return true;
        }
    }
    return false;
}

fn parseBehaviourAttr(node: ts.Node, source: []const u8, scope: LexScope) ?BehaviourRef {
    if (!std.mem.eql(u8, node.kind(), "unary_operator")) return null;
    const operator = node.childByFieldName("operator") orelse return null;
    if (!std.mem.eql(u8, operator.text(source), "@")) return null;
    const operand = node.childByFieldName("operand") orelse return null;
    if (!std.mem.eql(u8, operand.kind(), "call")) return null;
    if (findChildOfKind(operand, "do_block") != null) return null;
    const target = operand.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    if (!std.mem.eql(u8, target.text(source), "behaviour")) return null;
    const args = findChildOfKind(operand, "arguments") orelse return null;
    if (countNonCommentChildren(args) != 1) return null;
    const target_node = firstNonCommentChild(args) orelse return null;
    return .{
        .attr_node = node,
        .target_node = target_node,
        .scope = scope,
    };
}

fn buildDefimplContainers(
    arena: Allocator,
    proto_node: ts.Node,
    for_val: ts.Node,
    body_kind: @FieldType(ParsedModule, "body_kind"),
    source: []const u8,
) Allocator.Error!?[]const ParsedModule {
    const proto_norm = try normalizeAliasText(arena, proto_node.text(source));
    if (isStaticModuleRefNode(for_val, source)) {
        const for_norm = try normalizeAliasText(arena, for_val.text(source));
        const single = try arena.alloc(ParsedModule, 1);
        single[0] = .{
            .kind = .defimpl,
            .written_alias = try std.fmt.allocPrint(arena, "{s}.{s}", .{ proto_norm, for_norm }),
            .impl_proto_node = proto_node,
            .impl_for_node = for_val,
            .body_kind = body_kind,
        };
        return single;
    }
    if (!std.mem.eql(u8, for_val.kind(), "list")) return null;
    var items: std.ArrayList(ParsedModule) = .empty;
    var seen_targets: std.ArrayList([]const u8) = .empty;
    var iter = for_val.namedChildren();
    while (iter.next()) |elem| {
        if (isComment(elem)) continue;
        if (!isStaticModuleRefNode(elem, source)) return null;
        const elem_norm = try normalizeAliasText(arena, elem.text(source));
        for (seen_targets.items) |prev| {
            if (std.mem.eql(u8, prev, elem_norm)) return null;
        }
        try seen_targets.append(arena, elem_norm);
        try items.append(arena, .{
            .kind = .defimpl,
            .written_alias = try std.fmt.allocPrint(arena, "{s}.{s}", .{ proto_norm, elem_norm }),
            .impl_proto_node = proto_node,
            .impl_for_node = elem,
            .body_kind = body_kind,
        });
    }
    if (items.items.len == 0) return null;
    return items.items;
}

fn parseContainers(
    arena: Allocator,
    node: ts.Node,
    source: []const u8,
    allow_omitted_for: bool,
) Allocator.Error!?[]const ParsedModule {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    const tname = target.text(source);

    if (std.mem.eql(u8, tname, "defmodule") or std.mem.eql(u8, tname, "defprotocol")) {
        const ckind: ContainerKind = if (std.mem.eql(u8, tname, "defprotocol")) .defprotocol else .defmodule;
        const arguments = findChildOfKind(node, "arguments") orelse return null;
        const do_block = findChildOfKind(node, "do_block");

        if (do_block) |block| {
            if (countNonCommentChildren(arguments) != 1) return null;
            const alias_node = firstNonCommentChild(arguments) orelse return null;
            if (!std.mem.eql(u8, alias_node.kind(), "alias")) return null;
            if (hasExtraBlockSectionsOrStab(block)) return null;
            const single = try arena.alloc(ParsedModule, 1);
            single[0] = .{
                .kind = ckind,
                .written_alias = alias_node.text(source),
                .body_kind = .{ .do_block = block },
            };
            return single;
        }

        if (countNonCommentChildren(arguments) != 2) return null;
        const alias_node = nthNonCommentChild(arguments, 0) orelse return null;
        const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
        if (!std.mem.eql(u8, alias_node.kind(), "alias")) return null;
        if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;
        const do_value = singleDoKeywordValue(kw_node, source) orelse return null;
        const single = try arena.alloc(ParsedModule, 1);
        single[0] = .{
            .kind = ckind,
            .written_alias = alias_node.text(source),
            .body_kind = .{ .expr = do_value },
        };
        return single;
    }

    if (std.mem.eql(u8, tname, "defimpl")) {
        const arguments = findChildOfKind(node, "arguments") orelse return null;
        const do_block = findChildOfKind(node, "do_block");
        const arg_count = countNonCommentChildren(arguments);

        if (do_block) |block| {
            if (hasExtraBlockSectionsOrStab(block)) return null;
            if (arg_count == 1) {
                if (!allow_omitted_for) return null;
                const proto_node = firstNonCommentChild(arguments) orelse return null;
                if (!isStaticModuleRefNode(proto_node, source)) return null;
                const proto_norm = try normalizeAliasText(arena, proto_node.text(source));
                const single = try arena.alloc(ParsedModule, 1);
                single[0] = .{
                    .kind = .defimpl,
                    .written_alias = proto_norm,
                    .impl_proto_node = proto_node,
                    .impl_for_node = null,
                    .body_kind = .{ .do_block = block },
                };
                return single;
            }
            if (arg_count == 2) {
                const proto_node = nthNonCommentChild(arguments, 0) orelse return null;
                const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
                if (!isStaticModuleRefNode(proto_node, source)) return null;
                if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;
                if (countNonCommentChildren(kw_node) != 1) return null;
                const for_val = keywordValue(kw_node, source, "for") orelse return null;
                return buildDefimplContainers(arena, proto_node, for_val, .{ .do_block = block }, source);
            }
            return null;
        }

        if (arg_count != 2) return null;
        const proto_node = nthNonCommentChild(arguments, 0) orelse return null;
        const kw_node = nthNonCommentChild(arguments, 1) orelse return null;
        if (!isStaticModuleRefNode(proto_node, source)) return null;
        if (!std.mem.eql(u8, kw_node.kind(), "keywords")) return null;

        const kw_count = countNonCommentChildren(kw_node);
        const do_val = keywordValue(kw_node, source, "do") orelse return null;
        if (kw_count == 1) {
            if (!allow_omitted_for) return null;
            const proto_norm = try normalizeAliasText(arena, proto_node.text(source));
            const single = try arena.alloc(ParsedModule, 1);
            single[0] = .{
                .kind = .defimpl,
                .written_alias = proto_norm,
                .impl_proto_node = proto_node,
                .impl_for_node = null,
                .body_kind = .{ .expr = do_val },
            };
            return single;
        }
        if (kw_count == 2) {
            const for_val = keywordValue(kw_node, source, "for") orelse return null;
            return buildDefimplContainers(arena, proto_node, for_val, .{ .expr = do_val }, source);
        }
        return null;
    }

    return null;
}

fn parseStructDef(node: ts.Node, source: []const u8, scope: LexScope) ?StructDef {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    const tname = target.text(source);
    const is_exc = if (std.mem.eql(u8, tname, "defstruct"))
        false
    else if (std.mem.eql(u8, tname, "defexception"))
        true
    else
        return null;

    if (findChildOfKind(node, "do_block") != null) return null;
    const arguments = findChildOfKind(node, "arguments") orelse return null;
    if (countNonCommentChildren(arguments) != 1) return null;
    const fields_expr = firstNonCommentChild(arguments) orelse return null;
    return .{
        .construct = if (is_exc) "defexception" else "defstruct",
        .is_exception = is_exc,
        .node = node,
        .fields_expr = fields_expr,
        .scope = scope,
    };
}

const ParsedDefdelegate = struct {
    name: []const u8,
    arity: u32,
    min_arity: u32,
    info: DelegateInfo,
};

fn parseDefdelegate(node: ts.Node, source: []const u8, scope: LexScope) ?ParsedDefdelegate {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    if (!std.mem.eql(u8, target.text(source), "defdelegate")) return null;
    if (findChildOfKind(node, "do_block") != null) return null;

    const arguments = findChildOfKind(node, "arguments") orelse return null;
    if (countNonCommentChildren(arguments) != 2) return null;
    const head_expr = nthNonCommentChild(arguments, 0) orelse return null;
    const opts_node = nthNonCommentChild(arguments, 1) orelse return null;
    if (!std.mem.eql(u8, opts_node.kind(), "keywords")) return null;
    if (isBinaryOp(head_expr, source, "when")) return null;

    var name: []const u8 = "";
    var arity: u32 = 0;
    var defaults: u32 = 0;
    var head_args: ?ts.Node = null;

    const hk = head_expr.kind();
    if (std.mem.eql(u8, hk, "identifier")) {
        name = head_expr.text(source);
        if (std.mem.eql(u8, name, "unquote") or std.mem.eql(u8, name, "...")) return null;
    } else if (std.mem.eql(u8, hk, "call")) {
        if (findChildOfKind(head_expr, "do_block") != null) return null;
        const ht = head_expr.childByFieldName("target") orelse return null;
        if (!std.mem.eql(u8, ht.kind(), "identifier")) return null;
        name = ht.text(source);
        if (std.mem.eql(u8, name, "unquote") or std.mem.eql(u8, name, "...")) return null;
        const hargs = findChildOfKind(head_expr, "arguments") orelse return null;
        head_args = hargs;
        var iter = hargs.namedChildren();
        while (iter.next()) |param| {
            if (isComment(param)) continue;
            if (!isValidDelegateParam(param, source)) return null;
            arity += 1;
            if (isBinaryOp(param, source, "\\\\")) defaults += 1;
        }
    } else return null;

    var to_node: ?ts.Node = null;
    var as_name: ?[]const u8 = null;
    var pairs = opts_node.namedChildren();
    while (pairs.next()) |pair| {
        if (isComment(pair)) continue;
        if (!std.mem.eql(u8, pair.kind(), "pair")) return null;
        const key_name = keywordPairName(pair, source) orelse return null;
        const val = pair.childByFieldName("value") orelse return null;
        if (std.mem.eql(u8, key_name, "to")) {
            if (to_node != null) return null;
            to_node = val;
        } else if (std.mem.eql(u8, key_name, "as")) {
            if (as_name != null) return null;
            as_name = extractPlainAtomName(val, source) orelse return null;
        } else {
            return null;
        }
    }
    const final_to = to_node orelse return null;

    return .{
        .name = name,
        .arity = arity,
        .min_arity = arity - defaults,
        .info = .{
            .to_node = final_to,
            .target_name = as_name orelse name,
            .call_node = node,
            .head_args = head_args,
            .scope = scope,
        },
    };
}

fn isValidDelegateParam(param: ts.Node, source: []const u8) bool {
    const target_param = if (isBinaryOp(param, source, "\\\\"))
        param.childByFieldName("left") orelse return false
    else
        param;
    if (!std.mem.eql(u8, target_param.kind(), "identifier")) return false;
    const pname = target_param.text(source);
    return !std.mem.eql(u8, pname, "unquote") and
        !std.mem.eql(u8, pname, "unquote_splicing") and
        !std.mem.eql(u8, pname, "...") and
        !isZeroArityEnvForm(pname);
}

fn extractPlainAtomName(node: ts.Node, source: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, node.kind(), "atom")) {
        const txt = node.text(source);
        if (txt.len > 1 and txt[0] == ':') return txt[1..];
        return null;
    }
    if (std.mem.eql(u8, node.kind(), "quoted_atom")) {
        if (findChildOfKind(node, "interpolation") != null) return null;
        const txt = node.text(source);
        if (txt.len >= 4 and txt[0] == ':' and (txt[1] == '"' or txt[1] == '\'') and txt[txt.len - 1] == txt[1]) {
            return txt[2 .. txt.len - 1];
        }
    }
    return null;
}

fn parseClause(node: ts.Node, source: []const u8, inspect_unquotes: bool) ?ParsedClause {
    if (!std.mem.eql(u8, node.kind(), "call")) return null;
    const target = node.childByFieldName("target") orelse return null;
    if (!std.mem.eql(u8, target.kind(), "identifier")) return null;
    const construct = Construct.fromClauseName(target.text(source)) orelse return null;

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

    if (construct.isGuard()) {
        if (body != .none or guard == null) return null;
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
        if (std.mem.eql(u8, name, "unquote") or std.mem.eql(u8, name, "unquote_splicing")) return null;
        const head_args = findChildOfKind(head_core, "arguments") orelse return null;

        var arity: u32 = 0;
        var defaults: u32 = 0;
        var unquoted_params: u32 = 0;
        var has_splicing = false;
        var iter = head_args.namedChildren();
        while (iter.next()) |param| {
            if (isComment(param)) continue;
            if (std.mem.eql(u8, param.kind(), "keywords")) return null;
            if (construct.isGuard() and !isValidDelegateParam(param, source)) return null;
            arity += 1;
            const is_def = isBinaryOp(param, source, "\\\\");
            if (is_def) defaults += 1;
            if (inspect_unquotes) {
                const info = scanParamUnquotes(param, source);
                if (info.has_splicing) has_splicing = true;
                if (info.has_unquote and !is_def) unquoted_params += 1;
            }
        }
        return .{
            .construct = construct,
            .name = name,
            .arity = arity,
            .min_arity = arity - defaults,
            .unquoted_params = unquoted_params,
            .has_unquote_splicing = has_splicing,
            .node = node,
            .head_args = head_args,
            .guard = guard,
            .body = body,
        };
    }

    return null;
}

fn scanParamUnquotes(node: ts.Node, source: []const u8) struct { has_unquote: bool, has_splicing: bool } {
    var has_u = false;
    var has_s = false;
    if (std.mem.eql(u8, node.kind(), "call")) {
        if (node.childByFieldName("target")) |t| {
            if (std.mem.eql(u8, t.kind(), "identifier")) {
                const tn = t.text(source);
                if (std.mem.eql(u8, tn, "unquote")) has_u = true;
                if (std.mem.eql(u8, tn, "unquote_splicing")) has_s = true;
            }
        }
    }
    const count = node.namedChildCount();
    var idx: u32 = 0;
    while (idx < count) : (idx += 1) {
        if (node.namedChild(idx)) |child| {
            const sub = scanParamUnquotes(child, source);
            if (sub.has_unquote) has_u = true;
            if (sub.has_splicing) has_s = true;
        }
    }
    return .{ .has_unquote = has_u, .has_splicing = has_s };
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

fn hasNonElseExtraSectionsOrStab(block: ts.Node) bool {
    var iter = block.namedChildren();
    while (iter.next()) |child| {
        const k = child.kind();
        if (std.mem.eql(u8, k, "after_block") or
            std.mem.eql(u8, k, "rescue_block") or
            std.mem.eql(u8, k, "catch_block") or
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
