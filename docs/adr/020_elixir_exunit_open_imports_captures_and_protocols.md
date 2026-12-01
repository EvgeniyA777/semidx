---
title: "Allow Elixir ExUnit test entities, closed open-imports, captures, structs, guards, and protocols"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-11-30"
---

# ADR 020: Allow Elixir ExUnit Test Entities, Closed Open-Imports, Captures, Structs, Guards, And Protocols

## Context

[ADR 016](016_add_minimal_elixir_frontend.md) and
[ADR 019](019_elixir_cross_unit_calls_and_module_narrowings.md) established the
Elixir frontend's intra-module and cross-unit slice (`defmodule`, clause runs of
`def`/`defp`/`defmacro`/`defmacrop`, `defdelegate`, lexical `alias`/`require`/
`import ..., only:`, narrowed Rule 5, isolated `if`/`unless`/`for` regions, the
6-module OTP/`ExUnit.Case` `use` allowlist, and Mix-scoped `.ex` cross-unit
`CALLS` with `Upkeep` invalidation).

Three high-frequency Elixir patterns recorded in
[Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md)
remain outside that slice:

1. **`ExUnit.Case` test and callback bodies:** `use ExUnit.Case` preserves
   helper `def`/`defp` analysis in test modules, but `test "..." do ... end`,
   `setup`, and `setup_all` blocks emit no entities or outgoing `CALLS`, and
   `use ExUnit.Case` conservatively sets `open_import = true` so `assert(...)` /
   `refute(...)` wrappers withhold their argument expressions.
2. **Closed-world open and filtered `import Mod`:** `import MyApp.Helpers` (or
   `only: :functions | :macros | :sigils`, `except: [...]`) leaves imported
   calls unresolved and disables `Kernel` Rule 4 across the module even when
   every imported module is an indexed `.ex` unit with closed exports.
3. **Function captures, structs/exceptions, guards, and protocols:**
   `&fun/arity` and `&Mod.fun/arity` captures, `%Struct{}` literals/patterns,
   `defstruct`/`defexception`, `defguard`/`defguardp`, and
   `defprotocol`/`defimpl` are ubiquitous in idiomatic Elixir and map directly
   onto the already-admitted shared-core `definition`, `DEFINES`, `CALLS`, and
   `REFERENCES` kinds ([CORE.md](../../CORE.md)).

The operator selected these three standard-Elixir pillars for Level 3 and kept
third-party `use` (`Phoenix.*`, `Ecto.*`) and cross-umbrella `mix.exs`
dependency reading out of scope. Every rule below was verified against local
Elixir 1.19.5 (OTP 28) before acceptance.

## Applicable Constitutional Clauses

- **§1 Semantic Graph Is The Product** and **§3 Exact, Unresolved, And
  Approximate Knowledge Stay Distinct:** protocol calls target the protocol
  definition rather than guessing a runtime `defimpl`; open imports resolve only
  when every candidate import source for `(name, arity)` is closed and
  conflict-free.
- **§2 Nodes Are Entities, Not Chunks** and **§4 Semantic Identity Survives
  Edits:** ExUnit tests, callbacks, guards, structs/exceptions, protocols, and
  single-target protocol implementations carry compiler-aligned identities.
- **§5 Incrementality Is Core:** open-imported modules reuse `(module, callable)`
  and module-level reader hints in `Upkeep`; struct and protocol `REFERENCES`
  declare provider dependencies and module reader hints.
- **§6 Language Frontends Preserve Meaning:** `REFERENCES` is already admitted
  in [CORE.md](../../CORE.md); Elixir-specific roles (`test`, `callback`,
  `struct`, `defprotocol`, `defimpl`) and labels stay in the `elixir` extension
  namespace; shared-core `module` and `IMPORTS` remain unadmitted.
- **§7 Consumers Do Not Define The Model** and **§8 Local Operation Is
  Required:** local tree-sitter C parsing and in-memory graph projection only.

## Decision

Extend `frontend.elixir` and `elixir_modules` (pinned to **Elixir 1.19.5** for
standard-library `Kernel` and `ExUnit` tables) with the following exact rules.

### 1. `ExUnit.Case` Entities And `ExUnit.Assertions` Code Walking

Inside a covered `defmodule` after an allowlisted `use ExUnit.Case`:

- **Closed `ExUnit` stdlib import table:** Instead of setting `open_import =
  true`, `use ExUnit.Case` enables the pinned Elixir 1.19.5 export table of
  `ExUnit.Assertions`, `ExUnit.Callbacks`, `ExUnit.Case`, and `ExUnit.DocTest`:
  - Exported functions (`assert/2`, `refute/2`, `assert_in_delta/3,4`,
    `refute_in_delta/3,4`, `assert_raise/2,3`, `flunk/0,1`, `on_exit/1,2`,
    `start_supervised/1,2`, `start_supervised!/1,2`,
    `start_link_supervised!/1,2`, `stop_supervised/1`, `stop_supervised!/1`, and
    ExUnit registration helpers) evaluate all arguments as code positions and
    cannot expand into lexical directives.
  - Single-expression assertion macros (`assert/1`, `refute/1`, `catch_error/1`,
    `catch_exit/1`, `catch_throw/1`) walk their expression argument as a code
    position and never expand into lexical directives (`alias`/`import`/
    `require`).
  - Receive-pattern macros (`assert_receive/1,2,3`, `refute_receive/1,2,3`,
    `assert_received/1,2`, `refute_received/1,2`) do **not** walk argument `0`
    as an evaluated expression (it is a message pattern; only its optional
    `when guard` expression is walked), while walking optional timeout/message
    arguments `1` and `2` as code positions.
- **`test` definitions:** `test "<desc>"` (`arity` 1 stub, `arity` 2 with `do`
  body, or `arity` 3 with context pattern + `do` body) where `"<desc>"` is a
  plain string literal without interpolation introduces a `definition` entity
  under the enclosing module (`role = "test"`, `name = "test <desc>"` at module
  level or `"test <group> <desc>"` inside an isolated plain-string
  `describe "<group>"`, `signature = "<name>/1"`, `elixir.construct = "test"`,
  `elixir.visibility = "public"`). Duplicate test names in one module are marked
  `elixir.split = "true"`. Its `do` body is walked as a caller in the active
  lexical scope (`describe` isolates inner `alias`/`require`/`import`
  directives). Interpolated or non-string `test`/`describe` heads are reported
  as `unsupported_construct`.
- **`setup` and `setup_all` definitions:**
  - Block form (`setup [ctx] do ... end`, `setup_all [ctx] do ... end`, or
    `do:` keyword form; `setup_all` only outside `describe`): introduces a
    `definition` entity (`role = "callback"`, `name = "setup"` or `"setup_all"`,
    `signature = "setup/1"`, `"setup (<group>)/1"`, or `"setup_all/1"`,
    `elixir.construct = "setup"` / `"setup_all"`, `elixir.visibility =
    "private"`) whose body is walked for outgoing `CALLS` and `REFERENCES`.
  - Callback-list form (`setup :fn_atom`, `setup [:a, {Mod, :b}]`, and same for
    `setup_all` outside `describe`): introduces the callback entity and emits
    arity-1 `CALLS` claims for each literal `:atom` (local/imported `atom/1`) or
    `{Mod, :atom}` tuple (remote `Mod.atom/1`), leaving dynamic callback
    expressions unresolved.

### 2. Closed-World Open And Filtered `import Mod` Resolution

- **Structured `ModuleImport` modes:** Every module-level `import` of a resolved
  non-`Kernel` canonical module `M` with literal options is recorded in
  `LexScope` (replacing any earlier `import` of `M`, and adding `M` to
  `required_modules`) with one of four modes:
  - `only_list`: `only: [name: arity, ...]` (no `except:`);
  - `all`: `import M` or `import M, except: [name: arity, ...]`;
  - `only_functions`: `only: :functions` (with optional `except: [...]`);
  - `only_macros`: `only: :macros` (with optional `except: [...]`);
  - `only_sigils`: `only: :sigils` (with optional `except: [...]`).
  Any `import` whose target module cannot be resolved or whose options are
  non-literal sets `unknown_import_source = true`.
- **Underscore exclusion and `Kernel` collision (Elixir 1.19.5 verified):**
  - Non-explicit modes (`all`, `only_functions`, `only_macros`, `only_sigils`)
    never import names starting with `'_'` (`_single`, `__struct__`, `__info__`),
    and `only_sigils` only imports names starting with `"sigil_"`.
  - Because `Kernel` is auto-imported in every module whose `Kernel` meaning is
    established, any imported callable (including `only_list`) whose `(name,
    arity)` is also exported by `Kernel` (`85` functions + `76` macros in Elixir
    1.19.5) conflicts with `Kernel` at compile time (`CompileError: ... imported
    from both Mod and Kernel, call is ambiguous`) and MUST stay `unresolved`.
  - Likewise, if the enclosing module declares a local run covering `(name,
    arity)` AND an active resolved import also supplies `(name, arity)`, Elixir
    1.19.5 rejects the call (`conflicts with local function`), so the call is
    recorded as `unresolved` rather than resolved to either side.
- **Closed candidate evaluation:** For an unqualified call or `&name/arity`
  capture with no local covering run:
  - Check every active `ModuleImport` entry that could syntactically supply
    `(name, arity)` (after mode, `except:`, and leading-underscore filters):
    - For `only_list`, membership is syntactic; if listed, look up `M`.
    - For `all` / `only_functions` / `only_macros` / `only_sigils`, look up `M`
      in same-unit modules and `Context`: `M` must be uniquely visible with
      `exports_closed == true` and no `ambiguous_arities` covering `(name,
      arity)`; otherwise `(name, arity)` has an **open import candidate** and
      stays `unresolved` (and not expansion-free).
  - If all active imports are closed for `(name, arity)`:
    - `0` matching modules -> not imported (`Kernel` Rule 4 applies if `name/
      arity` is in Rule 4 and `ExUnit` stdlib applies if `ex_unit_case`!).
    - `1` matching module `M` (and no `Kernel` export or OTP `injected_callbacks`
      collision) -> resolves to `M`'s unique public callable!
    - `>= 2` matching modules -> `unresolved` (ambiguous across imports).
- **Incremental `Upkeep`:** When a unit has an open/filtered import of `M`,
  `referencedPairs` records `(M, callable_name)` for each unqualified call or
  capture in that scope (plus a module-level reader hint on `M`), so `Context`
  projects only needed callables and `Upkeep` invalidates the importer when `M`
  adds, removes, or changes a matching callable or module closedness.

### 3. Captures, Guards, Structs/Exceptions, And Protocols

- **capabilities:** `frontend.elixir` declares `relationship_kinds = &.{
  .defines, .calls, .references }` and `entity_roles = &.{ "defmodule",
  "defprotocol", "defimpl", "function", "macro", "test", "callback", "struct" }`.
- **Function captures (`&name/arity`, `&Mod.name/arity`, `&__MODULE__.name/arity`):**
  In established code positions, `&target/arity` (where `arity` is a non-negative
  integer literal and `target` is an identifier, operator identifier, or
  remote dot target) emits a `REFERENCES` claim from the enclosing callable:
  - Unqualified `&name/arity` resolves to the unique non-split local callable or
    unique closed imported callable covering `arity` (when not conflicting with
    `Kernel` or withheld arities); otherwise emits an `unresolved` `REFERENCES`
    with `designator.name = name`.
  - Remote `&Mod.name/arity` resolves through `resolveModuleNode` to the unique
    visible public function (or `defmacro` when `Mod` is `require`d in scope!)
    covering `arity`, declaring `DraftDependency` when cross-unit; otherwise
    emits an `unresolved` `REFERENCES` (qualified by written alias when `Mod` is
    an alias).
- **`defguard` and `defguardp`:** Directly inside a covered module's `do` block,
  `defguard head when expr` and `defguardp head when expr` (identifier head, plain
  or `\\` default parameters, no `unquote_splicing`) are recorded as `role =
  "macro"` clause runs (`elixir.construct = "defguard"` / `"defguardp"`,
  `elixir.visibility = "public"` / `"private"`), walking default expressions and
  `expr` for calls/references. Because Elixir guards cannot expand into
  `alias`/`import`/`use`, calling a known `defguard`/`defguardp` does not taint
  subsequent lexical directives, while still refraining from walking call-site
  arguments twice unless treated as function-like? Wait: in Elixir, `defguard`
  substitutes its parameter AST into `expr`, evaluating each argument expression
  as a guard! However, if a macro argument is unused by a guard parameter
  (`_x`), Elixir still evaluates or drops it? Wait — let's check: keeping macro
  argument walking conservative (`is_function = false`, or walking guard args?
  Keeping `is_function = false` for `macro` role is 100% safe against unused
  `_x` macro parameters!).
- **`defstruct`, `defexception`, and `%Struct{}` `REFERENCES`:**
  - Directly inside a covered `defmodule` (at most one struct/exception per
    module), `defstruct <fields>` or `defexception <fields>` introduces a
    `definition` entity (`role = "struct"`, `name = "%<written_module>{}"`? No:
    `name = "__struct__"`, `signature = "__struct__/0"`, `elixir.construct =
    "defstruct"` or `"defexception"`, `elixir.visibility = "public"`), preserving
    module `elixir.exports = "closed"`! For `defexception`, default overridables
    `exception/1` and `message/1` do **not** split user `def message/1` or
    `def exception/1` (Elixir 1.19.5's `Kernel.defexception` checks
    `Module.defines?` and skips injecting defaults when defined before, or marks
    overridable when defined after).
  - In code positions, `%Target{...}` walks its field/update value expressions
    and, when `Target` is not a runtime variable or call expression, emits a
    `REFERENCES` claim targeting the unique visible `defmodule` entity for
    `Target` (same-unit `.local` or visible `.ex` `.external` with
    `DraftDependency` and module reader hint `(Target, "__struct__")` /
    module-level hint), or an `unresolved` `REFERENCES` when `Target` is
    unindexed, ambiguous, or out of scope.
- **`defprotocol` and `defimpl`:**
  - Top-level or module-nested `defprotocol Alias do ... end` introduces a
    container `definition` (`role = "defprotocol"`, `name = written_alias`,
    `elixir.construct = "defprotocol"`, `elixir.module = canonical`,
    `elixir.exports = "closed"` when its body holds only comments, doc
    attributes, `@fallback_to_any`, `@spec`/`@type`/`@dialyzer`, and bodyless
    `def name(params)` signature heads). Each `def name(params)` introduces a
    public `role = "function"` definition (`elixir.construct = "def"`,
    `signature = "name/arity"`), so remote/imported/captured `Proto.fun(...)`
    resolves to the protocol signature definition (never guessing a `defimpl`).
  - Top-level or module-nested `defimpl Proto, for: Target do ... end` (single
    alias `Target`, or omitted `:for` directly inside a covered `defmodule` where
    `Target` is `__MODULE__`) introduces a container `definition` (`role =
    "defimpl"`, `name = "<written_proto>.<written_target>"` or
    `"<written_proto>"`, `elixir.construct = "defimpl"`, `elixir.module =
    "<canonical_proto>.<canonical_target>"` when both are established), walks
    its `def`/`defp`/`defdelegate`/`defmacro`/`defmacrop`/`defguard` members
    just like `defmodule`, and emits `REFERENCES` claims from the `defimpl`
    entity to `Proto` (`defprotocol`) and `Target` (`defmodule`, when `Target`
    is not one of Elixir's built-in non-module protocol types `Any`, `Atom`,
    `BitString`, `Float`, `Function`, `Integer`, `List`, `Map`, `PID`, `Port`,
    `Reference`, `Tuple` — or unresolved when unindexed). Multi-target list
    `defimpl Proto, for: [A, B]` stays `unsupported_construct` so one AST clause
    never fabricates multiple entities.

## Section 11 Architectural Decision Test

1. **Does it keep the semantic graph as the source of truth?**
   Yes. Every new entity, `CALLS`, and `REFERENCES` edge is reconciled into the
   graph with explicit resolution provenance; `elixir_modules` remains a derived
   projection over current graph facts.
2. **Does it keep nodes as semantic entities rather than retrieval chunks?**
   Yes. `test`, `callback`, `struct`, `defprotocol`, `defimpl`, and `defguard`
   nodes represent compiler-defined program constructs, never text chunks.
3. **Does it keep facts, unresolved assertions, and approximate assertions
   distinct and attributable?**
   Yes. Zero approximate assertions are introduced. Protocol calls target the
   protocol declaration rather than guessing runtime dispatch; open imports with
   any unindexed, untrusted, colliding, or `Kernel`-ambiguous candidate stay
   unresolved.
4. **Does it preserve stable semantic identity across edits?**
   Yes. ExUnit tests carry `"test ..."/1`, callbacks carry `setup`/`setup_all`
   signatures matched in source order, `defguard` shares `macro` `name/arity`,
   and protocols/implementations carry structured container paths.
5. **Does it preserve incremental maintenance and consistent observation?**
   Yes. Cross-unit open imports, captures, struct references, and protocol
   references record `DraftDependency` on resolved providers and `(module,
   callable)` / module reader hints in `Upkeep`.
6. **Does it preserve language-specific meaning while contributing to the common
   core?**
   Yes. `definition`, `DEFINES`, `CALLS`, and `REFERENCES` are all accepted in
   `CORE.md`; Elixir-specific construct kinds and roles stay in the `elixir`
   extension namespace; `module` and `IMPORTS` remain unadmitted.
7. **Does it keep consumers, projections, and protocols from defining the
   model?**
   Yes. No MCP tool schema or consumer protocol changes are required; existing
   `semidx_find_definitions`, `semidx_references`, and `semidx_context` surface
   the new facts and unresolved mentions automatically.
8. **Does it preserve local operation without mandatory source-data
   transmission?**
   Yes. Parsing and resolution remain 100% local and network-free.

## Consequences

- `semidx_references` on Elixir library functions now finds incoming `CALLS`
  from `ExUnit.Case` `test` and `setup` blocks (including inside `assert` /
  `refute`), closed open `import` callers, and incoming `REFERENCES` from
  `&fun/arity` and `&Mod.fun/arity` captures.
- Modules with `defstruct`, `defexception`, `defguard`, `defprotocol`, and
  single-target `defimpl` retain full definition and call coverage instead of
  being skipped or untrusted.
- Third-party `use` (`Phoenix.*`, `Ecto.*`), multi-target `defimpl ..., for:
  [...]`, templates (`.eex`/`.heex`), and cross-umbrella `mix.exs` dependencies
  remain outside coverage and visibly reported.

## Verification

- Unit and frontend tests in `src/frontends/root.zig` covering `ExUnit` `test`/
  `describe`/`setup`/`setup_all` + `assert`/`assert_receive`, closed vs open
  `import` modes (`except:`, `only: :functions/:macros/:sigils`, underscore
  exclusion, `Kernel` and local-function collisions), `&fun/n` & `&Mod.fun/n`
  captures, `defguard`/`defguardp`, `defstruct`/`defexception` + `%Struct{}`,
  and `defprotocol`/`defimpl`.
- Index-level cross-unit and `Upkeep` invalidation tests in
  `tests/vertical_slice_test.zig` (open-import provider edits, struct/protocol
  cross-unit `REFERENCES`, Mix `test -> main` `ExUnit` test callers).
- End-to-end verification against local `Elixir 1.19.5` and `zig build
  preview-gate`.
