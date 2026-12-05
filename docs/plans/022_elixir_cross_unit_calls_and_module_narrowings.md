---
title: "Elixir cross-unit calls and module narrowings"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-11-30"
---

# 022: Elixir Cross-Unit Calls And Module Narrowings

## Goal

Advance the Elixir frontend from the single-module minimal slice of
[ADR 016](../adr/016_add_minimal_elixir_frontend.md) to the cross-unit and
OTP/ExUnit slice accepted in
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md): lexical
`alias` and `import ..., only:` resolution, narrowed Rule 5 required-module
tracking, isolated module-level `if`/`unless`/`for` regions, the six-module
OTP/`ExUnit.Case` `use` allowlist, `defdelegate` definitions and delegated calls,
cross-unit `Mod.fun(...)` resolution within Mix `main`/`test` and umbrella
boundaries, and incremental `Upkeep` invalidation via reader hints and module
aspects.

Progress log:
[docs/reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md](../reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md).

## Start Rule

- Operator requested and authorized full execution on 2026-11-29, accepting the
  scope in [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md)
  (`status: "accepted"`).
- Runs ahead of [Plan 017](017_adoption_baseline_and_priority_selection.md) and
  alongside paused [Plan 015](015_optional_jev_ranking_projection.md) and blocked
  [Plan 020](020_minimal_kotlin_frontend.md) /
  [Plan 021](021_minimal_swift_frontend.md), touching none of their files.

## Scope

- `src/frontends/elixir.zig`:
  - bump producer version to `plan-022.0+ts-abi{d}`;
  - lexical `AliasTable`, `RequiredSet`, and per-module sequential `OnlyImport`
    tracking in source order across top level, module body, nested `defmodule`
    auto-aliasing, and in-clause rebinding guards;
  - narrowed Rule 5 remote-call argument walking keyed to modules that may be
    required or imported;
  - isolated module-level `if`/`unless`/`for` regions holding only comments, doc
    attributes, and literal `def`/`defp` clauses without `unquote_splicing`;
  - Elixir 1.19.5 allowlist for `use` of `GenServer`, `Supervisor`,
    `Application`, `Agent`, `Task`, and `ExUnit.Case` (including pre-`use`
    callback split marking and `ExUnit.Case` `test`/`setup`/`setup_all`/`doctest`
    and isolated `describe` module-body forms);
  - `defdelegate` definitions, identity correspondence, default-arg code walking,
    and full-arity outgoing `CALLS`;
  - extension labels for cross-unit projection (`elixir.exports`,
    `elixir.ambiguous_arities`, `elixir.visibility`, `elixir.split`);
  - same-unit and cross-unit resolution of remote calls, `import ..., only:`,
    and `defdelegate` targets, with `DraftDependency` declarations.
- `src/frontends/elixir_modules.zig` (new):
  - Mix visibility (`apps/<app>` prefix, `main` vs `test` one-way visibility,
    `.ex`-only cross-unit provider rule);
  - graph-backed `ModuleShape`, `Callable`, `Aspect`, `aspectsOf`, `contextFor`,
    and `(module, callable)` / `(module, "")` reader hints; no re-parsing of
    providers.
- `src/frontends/root.zig` and `src/root.zig`:
  - wire `elixir_modules.Modules` into `Analyzer` (`analyze`, `deinit`) and
    `elixir_modules.Aspect` into `Upkeep` (`captureBefore`, `recordRemoval`,
    `recordAnalysis`, `recordRenames`, `markChanges`, `finish`).
- Tests and documentation:
  - unit and frontend tests in `src/frontends/root.zig`;
  - index-level cross-unit, Mix visibility, duplicate-module, move, and
    invalidation work-bound tests in `tests/vertical_slice_test.zig`;
  - align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
    `docs/adr/README.md`, close `docs/followups/023_elixir_cross_unit_and_macro_surface.md`,
    add a new follow-up record (`NNN_elixir_remaining_macro_and_protocol_surface.md`,
    using the next available numeric prefix in `docs/followups/`), and update
    `docs/followups/README.md`.

## Non-Scope

- `Record.defrecord`/`defrecordp` or `import Kernel, except:` library/version
  narrowings (explicitly excluded by operator choice).
- Third-party or arbitrary `use` expansion (`Phoenix.*`, `Ecto.*`, `TypedStruct`).
- Resolving calls through open `import Mod` (without `only: [...]`).
- `defprotocol`, `defimpl`, `defstruct`, `defexception`, `defguard`, behaviours,
  callbacks, or dynamic/atom module dispatch (`apply/3`, `:erlang.foo()`,
  `var.foo()`).
- Cross-umbrella Mix dependency reading from `mix.exs` or `.beam` files.
- Shared-core `module` or `IMPORTS` admission, `REFERENCES` for `&foo/1`
  captures, templates (`.eex`, `.heex`, `.leex`), or public MCP schema changes.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §1–§8, §11.
- [ADR 003](../adr/003_reject_name_match_assertions.md),
  [ADR 008](../adr/008_java_visibility_boundaries.md),
  [ADR 010](../adr/010_designator_is_a_structured_name.md),
  [ADR 016](../adr/016_add_minimal_elixir_frontend.md),
  [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md).
- [SPEC.md](../../SPEC.md), [CORE.md](../../CORE.md),
  [GLOSSARY.md](../../GLOSSARY.md), [MEMORY.md](../../MEMORY.md).

## Drift Control Check (Readiness)

- Checked `ARCHITECTURE_CONSTITUTION.md`: frozen, untouched; no approximate
  claims or chunk nodes introduced.
- Checked `CORE.md`: `module` and `IMPORTS` remain blocked; `defdelegate` reuses
  `definition` (`role = "function"`) and `CALLS`.
- Checked `GLOSSARY.md`: *analysis context*, *aspect*, *clause run*, *code
  position*, *external target*, *import alias*, *invalidation*, *Kernel meaning*,
  *projection*, *reader hint*, and *visibility scope* already cover the concepts
  used here; no new project-wide term is needed outside ADR 019's Mix visibility
  rule (check again at closure).
- Closure will align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
  `docs/followups/023_elixir_cross_unit_and_macro_surface.md`, a new follow-up
  for the remaining macro/protocol surface, `docs/followups/README.md`, and
  `docs/adr/README.md`.

## Risk-Based Test Matrix

| Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| Lexical `alias` & nested `defmodule` | Clause above `alias` resolves to later alias, or nested `defmodule A.B` binds `B` instead of `A` | Frontend integration (`src/frontends/root.zig`) | Clauses before/after `alias`, multi-alias `Prefix.{A, B.C}`, top-level `alias` before `defmodule`, nested `defmodule A.B` -> `Outer.A` | In-clause conditional `alias` rebinding stays unresolved; `defmodule Elixir.Abs` binds no alias | Named Elixir frontend test |
| Narrowed Rule 5 | Required macro consumes AST and emits false `CALLS` fact for its argument | Frontend integration | `require Drop` blocks `Drop.mac(helper())` while sibling `Plain.fun(helper())` walks `helper()`; resolved remote `def` under `require` walks args | Resolved remote `defmacro` under `require` records macro call fact without walking arg; unrequired remote `defmacro` stays unresolved | Named Elixir frontend test + `elixir` probe |
| Isolated `if`/`unless`/`for` | Conditional/loop definitions create false facts, or `if` under open import hides macro expansion | Frontend integration | `for` + `if` with literal `defp` preserve surrounding module local/remote facts | Calls to withheld `(name, arity)` stay unresolved; `if` under open `import` or with `alias`/`unquote_splicing` withdraws `Kernel` meaning | Named Elixir frontend test |
| OTP / `ExUnit.Case` `use` allowlist | Pre-`use` partial callback produces false fact, or shadowed `GenServer` alias trusts custom macro | Frontend integration | `use GenServer`/`Supervisor`/`Application`/`Agent`/`Task`/`ExUnit.Case` preserve post-`use` `def` and calls; `ExUnit.Case` permits `test`/`setup`/`describe` | Pre-`use` `def child_spec` marked split (unresolved); `alias Fake, as: GenServer; use GenServer` withdraws `Kernel` meaning; `describe` with `@before_compile` withdraws `Kernel` meaning | Named Elixir frontend test |
| `defdelegate` | Default-arg `defdelegate` resolves to `min_arity` instead of full `arity`, or resolves to `defmacro` | Frontend integration | `defdelegate f(x, y \\ helper()), to: M, as: :g` walks `helper()`, resolves local callers at arity 1 & 2, and emits `CALLS` fact to `M.g/2`; preserves `EntityId` when replaced by `def f/2` | `defdelegate` to `defmacro` or `defp` stays unresolved | Named Elixir frontend test |
| Cross-unit resolution, Mix visibility, & `Upkeep` | `.exs` test mock or other umbrella app hijacks `lib/` call, or adding duplicate module / editing provider leaves stale cross-unit fact | Index integration (`tests/vertical_slice_test.zig`) | `lib/a.ex` -> `lib/b.ex` and `test/a_test.exs` -> `lib/b.ex` resolve; sequential `import M` replaces prior `only:` list; late provider addition upgrades unresolved -> fact; duplicate module downgrades fact -> unresolved | `lib/a.ex` -> `test/support/mock.ex`, `lib/a.ex` -> `test/x.exs`, `apps/a` -> `apps/b`, and untrusted provider module (`exports = open`) stay unresolved; unrelated provider body edit leaves unresolved reader untouched | Index test + `zig build preview-gate` |

## Stages

### Stage 1: Intra-Module Narrowings, OTP/ExUnit `use`, `defdelegate`, And Export Labels

Purpose: upgrade single-unit Elixir analysis in `src/frontends/elixir.zig` with
source-ordered lexical `alias`/`require`/`import` scopes, narrowed Rule 5,
isolated `if`/`unless`/`for` regions, the six-module OTP/`ExUnit.Case` `use`
allowlist, `defdelegate` definitions and same-unit calls, and graph extension
labels for Stage 2's cross-unit projection.

Outputs:
- Updated `src/frontends/elixir.zig` (accepting optional `Context` defaulted to
  empty until Stage 2 wires `elixir_modules`) and `src/frontends/root.zig` Stage
  1 tests.
- Created `docs/reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md`
  (`in_progress`).

Verification:
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`

### Stage 2: Cross-Unit Module Projection, Remote/Imported Calls, And `Upkeep` Invalidation

Purpose: add `src/frontends/elixir_modules.zig`, wire it into `Analyzer` and
`Upkeep`, and resolve cross-unit `Mod.fun(...)`, `import Mod, only: [fun:
arity]`, and `defdelegate ..., to: Mod` with Mix visibility boundaries,
`DraftDependency` declarations, and `(module, callable)` reader-hint
invalidation.

Outputs:
- `src/frontends/elixir_modules.zig` (new), `src/frontends/elixir.zig`,
  `src/frontends/root.zig`, `src/root.zig`, and cross-unit + invalidation tests
  in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`.

Verification:
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`
- `zig build test-mcp --summary all`

### Stage 3: End-To-End Proof, Documentation Alignment, Self-Review, And Closure

Purpose: run end-to-end `semidx-mcp` verification on a Mix-shaped root and
compare coverage on real-world Elixir modules against `Elixir 1.19.5`, align all
canonical documentation, perform findings-first self-review, run
`zig build preview-gate` and repository guards, and close Plan 022.

Outputs:
- Aligned `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
  `docs/followups/023_elixir_cross_unit_and_macro_surface.md` (`completed`),
  the next numbered follow-up `NNN_elixir_remaining_macro_and_protocol_surface.md`
  (`open`), `docs/followups/README.md`, `docs/plans/022_...` (`completed`), and
  `docs/reports/022_...` (`completed`).

Verification:
- `./scripts/check-zig-version.sh`
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`
- `zig build test-mcp --summary all`
- `zig build preview-gate`
- `./scripts/check-plan-status.sh`
- `./scripts/check-register-status.sh`
- `./scripts/check-readme-stewardship.sh --all`
- `wc -l RULES.md MEMORY.md`

## Definition Of Done

1. `ADR 019` is accepted and indexed in `docs/adr/README.md`; `Plan 022` and its
   progress log are `completed` with zero status drift.
2. Every row of the Risk-Based Test Matrix passes in `zig build test`, and
   `zig build test-core -Dgrammars-dir=/nonexistent` and `zig build preview-gate`
   pass cleanly.
3. No shared-core kind (`module`, `IMPORTS`), approximate assertion, or non-null
   `semantic_contract_version` is introduced.
4. Canonical documentation (`capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
   `docs/followups/`) accurately states the new slice and its remaining
   boundaries, within `RULES.md <= 200` and `MEMORY.md < 350` line budgets.
