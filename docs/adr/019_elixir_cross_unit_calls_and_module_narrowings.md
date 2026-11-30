---
title: "Allow Elixir cross-unit calls, defdelegate, OTP/ExUnit use, and module narrowings"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 019: Allow Elixir Cross-Unit Calls, `defdelegate`, OTP/ExUnit `use`, And Module Narrowings

## Feature Or Dependency

[ADR 016](016_add_minimal_elixir_frontend.md) admitted a minimal first Elixir
slice: `defmodule`, `def`/`defp`/`defmacro`/`defmacrop` clause runs, `DEFINES`,
and same-module local calls in established code positions. Dogfooding and the
compiler-tracer sample in the
[Plan 019 progress log](../reports/019_minimal_elixir_frontend_progress.md)
showed two concrete coverage boundaries:

1. **Cross-module and cross-unit blindness**
   ([Follow-up 023](../followups/023_elixir_cross_unit_and_macro_surface.md)):
   every remote call `Alias.fun(...)`, every explicit `import Mod, only: [fun:
   arity]`, every `defdelegate`, and every module using standard OTP behaviours
   (`GenServer`, `Supervisor`, `Application`, `Agent`, `Task`) or `ExUnit.Case`
   produced unresolved claims or withheld definitions and calls.
2. **All-or-nothing intra-module guards**: any `require` or `import` in scope
   withdrew remote-call argument walking for *all* alias and atom receivers, and
   a module-level `if`, `unless`, or `for` block holding only literal
   `def`/`defp` clauses withdrew `Kernel` meaning for the entire module.

The operator requested the next Elixir onboarding slice on 2026-11-29, selecting
cross-unit remote calls and `alias` resolution, explicit `import ..., only:`,
`defdelegate`, the intra-module narrowings from the Plan 019 diagnosis, and an
explicit Elixir 1.19.5 allowlist for standard OTP and `ExUnit.Case` `use`
directives, while keeping `Record` (`defrecord`/`defrecordp`) and `import
Kernel, except:` outside scope.

This record needs no new parser or external dependency. The implementation plan
is [022: Elixir Cross-Unit Calls And Module Narrowings](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md).

## Decision

### 1. Lexical `alias`, `require`, and `import` tracking

Within a unit's top level and each covered module's body, `alias`, `require`,
`import`, and nested `defmodule` forms are observed **in source order**, so each
clause run, `defdelegate`, and nested module inherits the lexical bindings active
at the point where it appears rather than the state at the end of the module.

**Canonical module names.** Module names are normalized without a leading
`Elixir.` prefix and with optional whitespace around `.` stripped (`Elixir.Foo.Bar`
and `Foo . Bar` both denote `Foo.Bar`).

**`alias` and `require ..., as:` bindings.**
- An `Elixir.`-prefixed alias (`Elixir.Foo.Bar`) resolves absolutely to
  `Foo.Bar`, ignoring current bindings.
- Any other written alias `First` or `First.Rest` checks `First` in the current
  alias map: when `First` is bound to `Target`, it resolves to `Target` or
  `Target.Rest`; when `First` is marked unknown or the scope has an unreadable
  alias binding, resolution declines (`null`); otherwise it resolves as written.
- `__MODULE__` resolves to the enclosing module's established `elixir.module`
  when known, and `__MODULE__.Sub` resolves to `<elixir.module>.Sub`.
- `alias Target` (with no `:as` option) binds the last segment of `Target` to the
  resolved `Target`. `alias Target, as: Short` and `require Target, as: Short`
  bind the single-segment alias `Short` to the resolved `Target`. Multi-alias
  syntax `alias Prefix.{A, B.C}` resolves `Prefix` once and binds `A ->
  <Prefix>.A` and `C -> <Prefix>.B.C`. Any unreadable target or `:as` option
  marks alias bindings unknown in that scope.
- Top-level deterministic `alias` and `require ..., as:` bindings establish
  `elixir.module` on subsequent top-level `defmodule` declarations (`alias
  Top.Prefix, as: P` before `defmodule P.Child` establishes `Top.Prefix.Child`).
- Inside `defmodule Outer`, Elixir nests every non-`Elixir.`-prefixed child
  `defmodule` directly under `Outer` (`Outer.<written>`) regardless of enclosing
  `alias` bindings, and **after** `defmodule First.Rest` (when not
  `Elixir.`-prefixed and `Outer`'s name is established) binds `First ->
  Outer.First` in `Outer`'s lexical alias map.
- Inside a clause body, `alias` and `require ..., as:` may sit inside conditional
  branches. Rather than guessing branch reachability, any short alias name bound
  inside a clause is marked rebound for the whole clause so cross-module calls
  through that short name in that clause stay unresolved; an unreadable
  in-clause alias marks all non-`Elixir.` aliases in that clause unknown.

### 2. Narrowed Rule 5 (required-module tracking)

In Elixir, a remote macro call `Mod.mac(...)` compiles only when `Mod` has been
required (via `require Mod` or `import Mod`, including `import Mod, only: [...]`
and multi-`require`/`import` tuples) or when `Mod` is `Kernel` (which is always
required). Rule 5 of [ADR 016](016_add_minimal_elixir_frontend.md) is narrowed
accordingly:

- Each scope tracks the set of canonical module names required or imported so
  far, plus an `unknown_required_module` flag set whenever a `require` or
  `import` names an expression that cannot be resolved to canonical module names
  (such as an atom `:drop_ast`, a module attribute `@m`, or an unresolved alias),
  or when an in-clause macro call may expand into lexical directives.
- For a remote call `Recv.fun(...)`:
  - if `Recv` is a variable (`identifier`), arguments are walked (runtime call);
  - if `Recv` may denote `Kernel`, arguments are walked **only** when
    `fun/arity` is in the pinned `Kernel` function or allowlisted macro tables;
  - if `Recv` is `__MODULE__` (or `__MODULE__.Sub`) or an `alias` resolving to a
    canonical module `M` (with `!unknown_required_module`), arguments are walked
    when `M` is **not** in the required set, OR when `M` resolves to a unique
    covered target whose matched definition is a function (`def` or
    `defdelegate`, not `defmacro`);
  - if `Recv` is a plain `atom` (`:erlang`), arguments are walked when no atom
    was required (`!atom_or_unknown_required`).
- In `collectInClauseDirectives`, a remote call through an alias triggers
  directive withdrawal only when the receiver may denote `Kernel` (for a
  non-Rule-4 target) or may denote a module required/imported in the clause or
  enclosing scope.

### 3. Isolated module-level `if`, `unless`, and `for` regions

A `for` comprehension (`arity >= 1`), or an `if`/`unless` call (`arity == 2`
when Rule 4 allows `if/2` or `unless/2` at that point in the module and no
earlier run in the module defines that name and arity), placed directly in a
covered module's `do` block is an **isolated conditional/comprehension region**
when every non-comment child of its `do` (and optional `else`) branch block is:

- a documentation attribute (`@doc`, `@typedoc`, `@moduledoc`), or
- a `def` or `defp` clause with a literal identifier head and no
  `unquote_splicing` in its parameters.

Consequences for an isolated region:
- `Kernel` meaning in the enclosing module is **preserved** (lexical directives
  cannot exist in or escape the region, and `@before_compile` / `defoverridable`
  are absent).
- The region is still reported as an `unsupported_construct` diagnostic, and
  definitions inside the region are **withheld** (not emitted as `definition`
  facts).
- Every `(name, min_arity..arity)` range covered by a clause inside the region
  (treating any `unquote(...)` parameter as potentially carrying a default down
  to `0` for blocking purposes) is recorded as **withheld/ambiguous** on the
  enclosing module: neither local calls nor cross-unit calls to an overlapping
  `(name, arity)` become facts, and `isExpansionFreeLocalCallee` never relies on
  withheld region clauses (since `if false` or `for _ <- []` defines nothing).
- ADR 016's compile-time reflection boundary is explicitly extended to cover
  compile-time `Module`/`Code` side effects inside the condition or generator
  expressions of an isolated `if`/`unless`/`for` region.

Any module-level `if`, `unless`, or `for` that violates these conditions
continues to withdraw `Kernel` meaning for the module as in ADR 016.

### 4. Standard OTP and `ExUnit.Case` `use` allowlist

A `use Target` (or `use Target, [key: literal, ...]`) directly in a covered
module's `do` block preserves `Kernel` meaning when `Target` resolves through
the current lexical alias map to one of six standard Elixir 1.19.5 modules and
any second argument is a keyword list whose values are literals (`atom`,
`boolean`, `integer`, `float`, `string`, `nil`, or lists/tuples of literals):

| Resolved `use` target | Lexical effects recorded | Overridable callbacks injected | Extra module-body forms permitted |
| --- | --- | --- | --- |
| `GenServer` | requires `GenServer` | `init/1`, `child_spec/1`, `handle_call/3`, `handle_cast/2`, `handle_info/2`, `terminate/2`, `code_change/3` | none |
| `Supervisor` | requires `Supervisor`, `Supervisor.Spec`; imports `Supervisor.Spec` `[supervise: 2, supervisor: 2, supervisor: 3, worker: 2, worker: 3]` | `child_spec/1` | none |
| `Application` | requires `Application` | `stop/1` | none |
| `Agent` | requires `Agent` | `child_spec/1` | none |
| `Task` | requires `Task` | `child_spec/1` | none |
| `ExUnit.Case` | requires `ExUnit.Assertions`, `ExUnit.Callbacks`, `ExUnit.Case`, `ExUnit.DocTest`; sets `open_import = true` | `__ex_unit__/0`, `__ex_unit__/1`, `__ex_unit__/2` | `test`, `setup`, `setup_all`, `doctest`, and isolated `describe` blocks holding only comments, module attributes other than `@before_compile`, `setup`, and `test` |

Because OTP behaviours emit default callback clauses plus `defoverridable` at
 the `use` site:
- Any clause run of an injected callback `(name, arity)` declared **before** the
  `use` directive in the same module is marked `split_or_conflict = true` (since
  `use` appends a clause or marks it overridable).
- A single non-split clause run of that callback declared **after** the `use`
  directive overrides the injected default and remains a normal covered
  `definition` and call target.
- When the module declares no clause run for an injected callback after `use`,
  the callback has no source definition entity; local calls to it stay
  unresolved and cannot resolve through `import ..., only:`.

Every other `use` target (including aliased shadows such as `alias Custom, as:
GenServer; use GenServer` or `use` with non-literal option expressions)
continues to withdraw `Kernel` meaning.

### 5. `defdelegate` definitions and delegated calls

Directly inside a covered module with established `Kernel` meaning,
`defdelegate head, opts` is covered when:
- `head` is an identifier (`foo`) or call (`foo(a, b \\ default)`) with no
  `when` guard, no `do` block, and no `unquote`; and
- `opts` is a keyword list containing `to: <target>` and optionally `as: <atom>`
  (with no other keys).

The frontend records:
- one `definition` fact (`role = "function"`, `signature = "name/arity"`,
  `elixir.construct = "defdelegate"`, `elixir.module` when established,
  `elixir.min_arity` when defaults exist) and `defmodule DEFINES function`;
- split/conflict diagnostics under the same single-run and default-overlap rules
  as `def`/`defp`;
- calls inside default-argument expressions (`b \\ helper()`) walked as code
  positions attributed to the `defdelegate` entity; and
- one outgoing `CALLS` claim from the `defdelegate` entity to `<to>.<as_or_name>`
  at the delegate's **full `arity`** (Elixir's `defdelegate` expands default
  clauses locally to call the full-arity head, which invokes `Target.fun` at full
  arity as a runtime function call — never a macro). When `<to>` resolves to a
  unique covered public function (`def` or `defdelegate`, never `defmacro` or
  `defp`) covering full `arity`, the outgoing `CALLS` is a fact (`.local` in the
  same unit, `.external` with a provider dependency across units); otherwise it
  is unresolved with its structured designator and reason.

### 6. Cross-module and cross-unit call resolution and Mix visibility

No shared-core `module` or `IMPORTS` kind is admitted. Cross-unit lookup uses an
analyzer-side projection (`src/frontends/elixir_modules.zig`), re-read from
current graph facts and extension labels on every analysis, paired with reader
hints and `Upkeep` aspect invalidation in `src/root.zig`.

**Mix visibility scope.** Derived from root-relative unit paths alone:
- **App prefix:** `apps/<app>` when the path sits under `apps/<app>/...` (Mix
  umbrella layout), otherwise `""`.
- **Tree role:** `test` when the path within the app prefix is `test` or starts
  with `test/`, otherwise `main`.
- **Cross-unit provider eligibility:** only live, current `.ex` units expose
  modules to other units. `.exs` script units never provide modules across units
  (they still resolve modules defined within the same `.exs` unit via `.local`
  targets, and they can read visible `.ex` providers).
- **Visibility rule:** unit `U` may resolve cross-unit targets in provider `.ex`
  unit `P` (`P != U`) iff `appPrefix(U) == appPrefix(P)` and (`treeRole(P) ==
  main` or `treeRole(U) == test`). Modules declared in `.ex` units outside `U`'s
  visibility are counted as `out_of_scope` so diagnostics distinguish
  out-of-scope declarations from absent ones.

**Module export closure.** Each `defmodule` entity records `elixir.exports =
"closed"` when its `Kernel` meaning is established, or `"open"` when untrusted,
plus `elixir.ambiguous_arities` listing any `(name, min_arity..arity)` withheld
by isolated `if`/`unless`/`for` regions. Public callables (`def`, `defdelegate`,
`defmacro`) record `elixir.visibility = "public"` (and `elixir.split = "true"`
when split, conflicting, or overlapping defaults).

A canonical module name `M` resolves to a unique module target for unit `U` only
when:
1. across `U`'s own covered modules plus all visible current `.ex` units,
   **exactly one** `defmodule` has `elixir.module == M` (if two units — or two
   `defmodule` blocks in `U` — declare `M`, `M` is ambiguous and unresolved);
2. that module's `elixir.exports` is `"closed"`; and
3. the requested `(fun, arity)` does not overlap `elixir.ambiguous_arities`.

**Remote calls `Recv.fun(args)`.** When `Recv` is a covered alias or
`__MODULE__` / `__MODULE__.Sub` resolving to canonical module `M`, and `M`
resolves uniquely under (1)–(3):
- `Recv.fun(args)` is a `CALLS` fact when `M` declares exactly one non-split,
  non-overlapping **public** callable covering `arity` that is either:
  - a function (`def` or `defdelegate`), or
  - a public macro (`defmacro`) **and** `M` is required in scope at the call
    site (`require M`, `import M`, or `M == Kernel`). Calling an unrequired
    `defmacro` remotely is a compile/runtime error in Elixir and stays
    unresolved.
- Same-unit targets (`M` declared in `U`, including `.exs` units and `M ==
  enclosing module` via `__MODULE__.pub(...)`) emit `.local` targets; cross-unit
  targets (`P != U`) emit `.external` targets and declare a `DraftDependency` on
  `P`.
- Rule 3/5 argument walking follows target kind: resolved function calls walk
  their arguments as code; resolved macro calls do not.

**Explicit `import Mod, only: [fun: arity, ...]`.**
- Sequential `import` directives for the same canonical module `M` **replace**
  `M`'s previous imported list in that scope (matching Elixir's compiler, where
  a second `import M, only: [...]`, `import M, only: []`, or `import M, except:
  [...]` replaces the earlier import of `M`).
- When an unqualified call `fun(args)` of `arity` matches no local clause run
  (and no withheld region arity or OTP-injected callback of the enclosing
  module):
  - if `!scope.open_import`, `fun` was not imported or rebound by an in-clause
    `import`, no unreadable-module `import ..., only:` lists `fun/arity`, and
    **exactly one** canonical module `M` in the active `only:` map lists
    `fun: arity`, then `fun(args)` resolves against `M` under the same
    uniqueness, visibility, `exports == "closed"`, and public callable (`def`,
    `defdelegate`, or `defmacro`) rules as above;
  - if resolved to a function (`def` or `defdelegate`), its arguments are walked
    as code (Rule 3) and `collectInClauseDirectives` treats `fun/arity` as
    expansion-free; if resolved to a `defmacro`, its arguments are not walked
    and `collectInClauseDirectives` continues to treat it as macro-expanding.

**Invalidation.**
- Every unit that resolves an external target declares a `DraftDependency` on
  the provider unit, and also declares a dependency whenever it inspects a
  unique visible cross-unit module's shape.
- Before resolution, `Analyzer` records reader hints `(M, fun)` and `(M, "")` in
  `elixir_modules` for every canonical module/callable pair the unit asks about
  (via remote calls, `import M, only:`, or `defdelegate ..., to: M`).
- `Upkeep` compares `elixir_modules.aspectsOf` before and after every unit
  addition, edit, removal, and directory-changing move, reanalyzing hinted
  readers whenever a module appears, disappears, becomes duplicate or unique,
  flips `exports` between `closed` and `open`, changes `ambiguous_arities`, or
  changes a public callable's selection for `fun`.

## Rationale

Each rule corresponds to behavior verified directly against Elixir 1.19.5:
- Tracking lexical directives in source order avoids attributing a later `alias`
  or `import` to functions defined above it, and replacing prior imports of the
  same module avoids fabricating edges that a narrower second `import` removed.
- Keeping cross-unit providers restricted to `.ex` within the Mix app/test
  boundary prevents test scripts (`.exs`) or sibling umbrella apps from silently
  claiming calls meant for excluded `deps/` packages.
- Requiring `elixir.exports == "closed"` prevents cross-unit resolution into a
  module whose later macro call may have overridden an earlier `def` via
  `defoverridable`.
- Keying reader hints on `(M, fun)` and `(M, "")` mirrors `java_members` so both
  late-arriving providers and newly introduced duplicate modules invalidate
  affected callers without scanning unrelated units.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Preserved. Cross-unit projections and
   reader hints only supply candidates read from current graph facts; the
   frontend checks every scoping, visibility, and arity rule before emitting an
   assertion, and `reconcile` re-validates every `ExternalTarget`.
2. **Nodes as entities, not chunks.** Preserved. `defdelegate` introduces a
   named `function` definition entity; aliases, imports, and Mix scopes are
   analysis context, not chunk or synthetic nodes, and OTP-injected callbacks
   not written in source produce no synthetic entity.
3. **Facts, unresolved, and approximate stay distinct.** Preserved. Ambiguous
   modules, out-of-scope modules, `.exs` cross-unit targets, `defp` targets,
   unrequired remote macros, `defdelegate` to macros, open imports, untrusted
   provider modules, and isolated-region arities all remain `unresolved` with
   distinct explanations; zero approximate assertions are emitted.
4. **Stable semantic identity.** Preserved. `defdelegate` uses the same
   `(unit, elixir, "function", name, "name/arity", container_path)` identity as
   `def`/`defp`, so converting a `defdelegate` to a `def` of the same arity in
   the same module preserves identity, while arity or name edits record identity
   loss.
5. **Incrementality and consistent observation.** Preserved. Provider
   dependencies and `(module, callable)` aspect invalidation reanalyze only the
   affected callers when a provider is added, edited, removed, duplicated, or
   relocated across Mix directories. Snapshots remain atomic.
6. **Language frontends preserve meaning.** Preserved. Elixir visibility,
   export closure, construct kinds, and ambiguous arity ranges stay in `elixir.*`
   extension labels; `module` and `IMPORTS` stay blocked in `CORE.md`.
7. **Consumers do not define the model.** Preserved. MCP tools require no schema
   change and continue rendering graph assertions and unresolved mentions.
8. **Local operation without mandatory source-data transmission.** Preserved.
   No build descriptor, `.beam` file, Mix subprocess, or network access is used.

## Consequences

- Idiomatic Elixir modules using `GenServer`, `Supervisor`, `Application`,
  `Agent`, `Task`, or `ExUnit.Case`, `alias`, `import ..., only:`, `defdelegate`,
  and cross-file `Mod.fun(...)` calls now produce exact `CALLS` facts and
  cross-unit invalidation.
- Modules with third-party `use` (`Phoenix.*`, `Ecto.Schema`, `TypedStruct`),
  `Record.defrecord`/`defrecordp`, `import Kernel, except:`, open `import`
  resolution, protocols (`defprotocol`/`defimpl`), `&foo/1` `REFERENCES`, and
  umbrella cross-app dependencies remain outside coverage and are tracked in a
  dedicated follow-up record when Plan 022 closes Follow-up 023.

## Verification Evidence And Planned Checks

### Evidence before acceptance (Elixir 1.19.5, OTP 28)

1. **OTP and `ExUnit.Case` `use` inspection:** compiled probe modules for
   `GenServer`, `Supervisor`, `Application`, `Agent`, `Task`, and `ExUnit.Case`
   and inspected `__ENV__.requires`, `__ENV__.functions`, `__ENV__.macros`, and
   `__info__(:functions)` / `__info__(:macros)`. None exports macros; only
   `Supervisor` imports `Supervisor.Spec` (`supervise/2`, `supervisor/2,3`,
   `worker/2,3`), and `ExUnit.Case` imports `ExUnit.{Assertions, Callbacks,
   Case, DocTest}`. Partial-clause probes proved that defining an overridable
   callback *before* `use GenServer`/`Supervisor`/`Application`/`Agent`/`Task`
   leaves the injected fallback clause active (and overridden if redefined
   *after* `use`), whereas defining it *after* `use` replaces the default.
   `ExUnit.Case` `describe` probe confirmed lexical directives inside `describe`
   do not leak to subsequent module definitions.
2. **Lexical `alias` and nested `defmodule` probes:** confirmed `def before`
   above `alias TargetB, as: TargetA` calls `Elixir.TargetA` while `def after`
   calls `TargetB`; `alias Alpha.{Beta, Gamma.Delta}` binds `Beta -> Alpha.Beta`
   and `Delta -> Alpha.Gamma.Delta`; top-level `alias Top.Prefix, as: P` makes
   top-level `defmodule P.TopChild` compile as `Top.Prefix.TopChild`, while
   nested `defmodule P.NestedChild` inside `Outer` compiles as
   `Outer.P.NestedChild` and auto-binds `[{P, Outer.P}]` in `Outer`'s
   `__ENV__.aliases` (while `defmodule Elixir.Abs.Mod` binds no alias).
3. **Sequential `import` and open+`only:` probes:** confirmed `import M, only:
   [a: 1, b: 1]` followed by `import M, only: [a: 1]` or `import M, except:
   [a: 1]` removes `b/1` (resp. `a/1`) with `undefined function`; confirmed
   `import Imp1` + `import Imp2, only: [shared: 1]` is a compile-time ambiguity
   error when both export `shared/1`; confirmed `import TargetA, only: [greet:
   1]` matches `TargetA`'s `def greet(x, y \\ :d)` and implicitly requires
   `TargetA` so `TargetA.mac(...)` expands as a macro.
4. **`defdelegate` probes:** confirmed `defdelegate del(x, y \\ helper()), to:
   TargetA, as: :only_one` evaluates `helper()` at `min_arity` and delegates both
   `del(10)` and `del(10, 20)` to `TargetA.only_one/2` (full arity), and
   confirmed `defdelegate` targeting a `defmacro` fails with
   `UndefinedFunctionError`.
5. **Isolated `for` parameter probe:** confirmed `unquote(n)` in a `def` head
   inside `for` preserves parameter count while `unquote_splicing(params)` can
   alter arity across iterations.

### Planned checks

Plan 022 must prove with automated tests:
- lexical `alias` (single, `as:`, chained, multi-alias `{...}`, `__MODULE__`,
  top-level before `defmodule`, nested `defmodule` auto-alias, and in-clause
  rebinding guard);
- narrowed Rule 5 (required/imported module blocks remote args only for that
  module while unrequired sibling aliases still walk args; resolved remote
  function under `require` still walks args while resolved `defmacro` does not);
- isolated module-level `if`/`unless`/`for` regions preserve surrounding calls,
  withhold region definitions and calls to their arities, reject
  `unquote_splicing` or non-clause statements inside the region, and reject `if`
  under an open import;
- OTP/ExUnit `use` allowlist preserves definitions and calls after `use`,
  marks pre-`use` injected callbacks split, rejects shadowed `alias Fake, as:
  GenServer`, and handles `ExUnit.Case` `test`/`setup`/`describe`;
- `defdelegate` definitions, identity correspondence with `def`, default-arg
  calls, full-arity delegation, and unresolved macro/private targets;
- cross-unit remote calls and `import ..., only:` facts, sequential same-module
  import replacement, Mix `main`/`test` and umbrella `apps/<app>` visibility,
  `.exs` non-provider rule, duplicate module ambiguity, untrusted provider
  withdrawal, and incremental `Upkeep` invalidation on provider add, edit,
  remove, duplicate, and directory move.
