---
title: "Elixir ExUnit test entities, closed open-imports, captures, structs, guards, and protocols"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-01"
---

# 023: Elixir ExUnit Test Entities, Closed Open-Imports, Captures, Structs, Guards, And Protocols

## Goal

Advance the Elixir frontend from [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md)
(`Plan 022`) to the Level 3 standard-Elixir slice accepted in
[ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md):
`ExUnit.Case` `test`, `setup`, and `setup_all` entities with pinned Elixir
1.19.5 `ExUnit.Assertions` argument walking; closed-world open and filtered
`import Mod` (`except:`, `only: :functions | :macros | :sigils`) resolution and
`Kernel` / local collision checking across visible `.ex` units with `Upkeep`
invalidation; and `&fun/arity` / `&Mod.fun/arity` captures (`REFERENCES`),
`defguard`/`defguardp`, `defstruct`/`defexception` + `%Struct{}` (`REFERENCES`),
and `defprotocol` + single-target `defimpl` (`DEFINES` + `REFERENCES`).

Progress log:
[docs/reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md](../reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md).

## Start Rule

- Operator requested and authorized full execution of the 3-pillar Elixir Level
  3 slice on 2026-11-30 (`status: "accepted"` on
  [ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md)).
- Runs ahead of [Plan 017](017_adoption_baseline_and_priority_selection.md) and
  alongside paused [Plan 015](015_optional_jev_ranking_projection.md), touching
  none of their files.

## Scope

- `src/frontends/elixir.zig` (`plan-023.0+ts-abi{d}`):
  - `ExUnit.Case` `test`, `setup`, and `setup_all` definition entities (module
    level and inside isolated plain-string `describe` blocks, including block
    and callback-list `:atom` / `{Mod, :atom}` forms) and pinned Elixir 1.19.5
    `ExUnit.{Assertions, Callbacks, Case, DocTest}` table (`assert`/`refute`
    expression walking, `assert_receive`/`refute_receive` pattern exclusion);
  - structured `ModuleImport` modes (`only_list`, `all`, `only_functions`,
    `only_macros`, `only_sigils`, optional `except: [...]`), leading-underscore
    exclusion on non-explicit imports, full `Kernel` export collision check (`85`
    functions + `76` macros) on all imports, local-vs-imported conflict check,
    and closed-world candidate resolution preserving Rule 4 when all open
    imports are closed and non-matching;
  - `&fun/arity`, `&Mod.fun/arity`, and `&__MODULE__.fun/arity` function capture
    `REFERENCES` (with `require` check on remote macros);
  - `defguard` / `defguardp` definitions (`role = "macro"`) and expansion-free
    lexical directive behavior;
  - `defstruct` / `defexception` definitions (`role = "struct"`) and `%Struct{}`
    `REFERENCES` targeting `defmodule`;
  - `defprotocol` (`role = "defprotocol"` + bodyless `def` signatures) and
    single-target `defimpl` (`role = "defimpl"` + `REFERENCES` to protocol and
    target module).
- `src/frontends/elixir_modules.zig`:
  - expose container entity (`EntityId` and `role`) on `ExternalModule.unique`
    so `%Struct{}` and `defimpl` can emit cross-unit `REFERENCES` facts to
    visible `.ex` `defmodule` and `defprotocol` entities;
  - project `defprotocol` entities alongside `defmodule` entities as providers
    and `Upkeep` aspects;
  - support module-only `(module, "")` pairs in `referencedPairs` / `noteReader`
    for `%Struct{}`, `defimpl`, and open `import` module closedness.
- Tests and documentation:
  - frontend tests in `src/frontends/root.zig`;
  - cross-unit and `Upkeep` tests in `tests/vertical_slice_test.zig`;
  - align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
    `docs/adr/README.md`, narrow `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`,
    and update `docs/followups/README.md`.

## Non-Scope

- Third-party or custom `use` expansion (`Phoenix.*`, `Ecto.*`, `Plug.*`).
- `import Kernel, except: [...]` or `Record.defrecord`/`defrecordp`.
- Multi-target list `defimpl Proto, for: [TypeA, TypeB]` or static guessing of
  which `defimpl` a protocol call `Proto.fun(x)` dispatches to at runtime.
- Cross-umbrella `in_umbrella: true` dependency reading from `mix.exs`.
- Templates (`.eex`, `.heex`, `.leex`), `.beam` files, or shared-core `module` /
  `IMPORTS` admission.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §1–§8, §11.
- [CORE.md](../../CORE.md) (`definition`, `DEFINES`, `CALLS`, `REFERENCES`).
- [ADR 003](../adr/003_reject_name_match_assertions.md),
  [ADR 010](../adr/010_designator_is_a_structured_name.md),
  [ADR 016](../adr/016_add_minimal_elixir_frontend.md),
  [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md),
  [ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md).
- [SPEC.md](../../SPEC.md), [GLOSSARY.md](../../GLOSSARY.md),
  [MEMORY.md](../../MEMORY.md).

## Drift Control Check (Readiness)

- Checked `ARCHITECTURE_CONSTITUTION.md`: frozen, untouched; zero approximate
  assertions or chunk nodes.
- Checked `CORE.md`: `REFERENCES` is already accepted (`definition` endpoints);
  `module` and `IMPORTS` remain blocked and untouched.
- Checked `GLOSSARY.md`: existing entries already define *aspect*, *covered*,
  *designator*, *extension label*, *external target*, *Kernel meaning*, *reader
  hint*, and *visibility scope*; re-verify at closure.
- Closure will align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`
  (`< 350` lines), `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`,
  and `docs/followups/README.md`.

## Risk-Based Test Matrix

| Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| `ExUnit.Case` `test` / `setup` / `setup_all` & `ExUnit.Assertions` | `assert(...)` drops tested calls, or `assert_receive` walks message pattern as a runtime call | Frontend integration (`src/frontends/root.zig`) | `test` at module level and inside `describe` (with isolated inner `alias`), `setup` block + `setup [:local, {Mod, :ext}]`, `assert`/`refute`/`assert_raise` walk calls and preserve subsequent aliases | `assert_receive pat_macro(), timeout_fn()` skips `pat_macro()` and walks `timeout_fn()` + `when` guard; interpolated `test "x #{i}"` and duplicate `test "dup"` fail closed | Named Elixir frontend test + `elixir` probe |
| Closed-world open & filtered `import Mod` | Open `import` resolves underscore `_fn`, ignores `Kernel` or local conflict, or misses `Upkeep` invalidation when provider adds `fn` | Frontend + index integration (`src/frontends/root.zig`, `tests/vertical_slice_test.zig`) | `import M`, `import M, except: [...]`, `import M, only: :functions` / `:macros` / `:sigils` resolve across `.ex` units and keep `Kernel` Rule 4 (`\|>`, `if`, `==`) active; adding `def f` to `M` upgrades importer `unresolved -> fact` | `_leading_underscore` not imported by open `import`; `to_string/1` imported alongside `Kernel` stays `unresolved`; local `def f/1` + imported `f/1` stays `unresolved`; unindexed or `exports = open` import blocks resolution | Frontend + index `Upkeep` tests |
| Captures, `defguard`, `defstruct`/`defexception`, `defprotocol`/`defimpl` | `&Mod.mac/1` resolves without `require`, `Proto.f(x)` guesses a `defimpl`, or `defimpl for: [A, B]` fabricates duplicate entities | Frontend + index integration | `&local/1`, `&imported/1`, `&Mod.fun/2` (covering defaults), required `&Mod.mac/1`, `%Struct{f: helper()}`, `defguard`/`defguardp`, `defprotocol` signatures, top-level & inline `defimpl` (`REFERENCES` to protocol & struct module) | Unrequired `&Mod.mac/1` stays `unresolved`; `%var{}` emits no struct type reference; `defimpl P, for: [A, B]` stays `unsupported_construct`; `Proto.f(x)` targets `defprotocol` only, never `defimpl` | Frontend + index tests + `zig build preview-gate` |

## Stages

### Stage 1: `ExUnit.Case` Test/Callback Entities And Closed Open/Filtered `import`

Purpose: upgrade `src/frontends/elixir.zig` and `src/frontends/elixir_modules.zig`
with `ExUnit.Case` `test`/`setup`/`setup_all` entities, pinned `ExUnit` stdlib
argument walking, structured open/filtered `ModuleImport` resolution (including
underscore exclusion and full `Kernel`/local conflict checks), and `Upkeep`
reader-hint wiring.

Outputs:
- Updated `src/frontends/elixir.zig`, `src/frontends/elixir_modules.zig`, and
  Stage 1 tests in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`.
- Created `docs/reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md`
  (`in_progress`).

Verification:
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`

### Stage 2: Function Captures, Guards, Structs/Exceptions, And Protocols

Purpose: add `&fun/n` / `&Mod.fun/n` `REFERENCES`, `defguard`/`defguardp`,
`defstruct`/`defexception` + `%Struct{}` `REFERENCES`, and `defprotocol` +
single-target `defimpl` (`DEFINES` + `REFERENCES`) across single-unit and
visible `.ex` cross-unit targets with `Upkeep` invalidation.

Outputs:
- Updated `src/frontends/elixir.zig`, `src/frontends/elixir_modules.zig`, and
  Stage 2 tests in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`.

Verification:
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`
- `zig build test-mcp --summary all`

### Stage 3: End-To-End Proof, Documentation Alignment, Self-Review, And Closure

Purpose: run end-to-end `semidx-mcp` + `Elixir 1.19.5` verification on a
Mix-shaped project exercising `ExUnit` tests, open imports, captures, structs,
guards, and protocols; align canonical documentation; run findings-first
self-review, `zig build preview-gate`, and repository guards; and close Plan
023.

Outputs:
- Aligned `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
  `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`,
  `docs/followups/README.md`, `docs/plans/023_...` (`completed`), and
  `docs/reports/023_...` (`completed`).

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

1. `ADR 020` is accepted and indexed in `docs/adr/README.md`; `Plan 023` and its
   progress log are `completed` with zero status drift.
2. Every row of the Risk-Based Test Matrix passes in `zig build test`, and
   `zig build test-core -Dgrammars-dir=/nonexistent` and `zig build preview-gate`
   pass cleanly.
3. No shared-core `module` or `IMPORTS`, approximate assertion, or non-null
   `semantic_contract_version` is introduced.
4. Canonical documentation accurately states the Level 3 slice and its remaining
   boundaries within `RULES.md <= 200` and `MEMORY.md < 350` line budgets.
