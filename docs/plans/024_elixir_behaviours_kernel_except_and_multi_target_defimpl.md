---
title: "Elixir @behaviour references, import Kernel except:, and multi-target defimpl"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-01"
---

# 024: Elixir `@behaviour` References, `import Kernel, except:`, And Multi-Target `defimpl`

## Goal

Deliver the compact standard-Elixir/OTP polish slice accepted in
[ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md):
`@behaviour Target` `REFERENCES` (to `defmodule` or `defprotocol`),
`import Kernel, except: [...]` (plus Elixir 1.19.5-accurate sequential `except:`
accumulation), and multi-target `defimpl Proto, for: [TypeA, TypeB]` with
per-target entities, `REFERENCES`, and `Upkeep` invalidation, while keeping all
remaining framework/template/umbrella gaps documented in
[Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md).

Progress log:
[docs/reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md](../reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md).

## Start Rule

- Operator authorized execution on 2026-12-01 (`status: "accepted"` on
  [ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)).
- Runs ahead of [Plan 017](017_adoption_baseline_and_priority_selection.md) and
  alongside paused [Plan 015](015_optional_jev_ranking_projection.md), touching
  none of their files.

## Scope

- `src/frontends/elixir.zig` (`plan-024.0+ts-abi{d}`):
  - `@behaviour Target` parsing, `(module, "")` reader hints in
    `referencedPairs`, and `REFERENCES` emission targeting unique visible
    `defmodule` or `defprotocol` (rejecting `defimpl`; structured unresolved
    `REFERENCES` for unindexed, ambiguous, out-of-scope, Erlang atom, or dynamic
    targets);
  - `LexScope.kernel_except` tracking for `import Kernel, except: [...]` (with
    structural-macro withdrawal guard, multi-directive accumulation, bare
    `import Kernel` reset, active-`Kernel` collision check, Rule 4 / isolated
    `if`/`unless` / `|>` directive-expansion gating) plus sequential `except:`
    accumulation for non-`Kernel` imports;
  - multi-target `defimpl Proto, for: [T1, T2, ...]` expanding to one `defimpl`
    entity per target with duplicate/empty/dynamic list rejection and
    per-target `REFERENCES`, member `DEFINES`/`CALLS`, and `Upkeep` hints.
- Tests and documentation:
  - frontend tests in `src/frontends/root.zig` (including `checkAllAllocationFailures`
    coverage and identity-preservation test on `for:` list edit/reorder);
  - cross-unit and `Upkeep` tests in `tests/vertical_slice_test.zig`;
  - align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md` (`< 350`
    lines), and narrow `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`
    plus `docs/followups/README.md`.

## Non-Scope

- Framework or custom `use` (`Phoenix.*`, `Ecto.*`, `Plug.*`, project
  `__using__/1` macros).
- `Record.defrecord`/`defrecordp`, `defoverridable`, `@callback`/`@macrocallback`
  entities, or `import Kernel, only: [...]`.
- Static guessing of runtime `defimpl` dispatch on `Proto.fun(x)`.
- Templates (`.eex`, `.heex`, `.leex`), cross-umbrella `mix.exs` `in_umbrella:
  true` reading, or shared-core `module`/`IMPORTS`.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §1–§8, §11.
- [CORE.md](../../CORE.md), [SPEC.md](../../SPEC.md), [MEMORY.md](../../MEMORY.md).
- [ADR 016](../adr/016_add_minimal_elixir_frontend.md),
  [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md),
  [ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md),
  [ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md).

## Risk-Based Test Matrix

| Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| `@behaviour Target` `REFERENCES` + `Upkeep` | Alias ignored, `defimpl` accepted as behaviour, or missing `Upkeep` invalidation on behaviour add/remove/move | Frontend + index integration (`src/frontends/root.zig`, `tests/vertical_slice_test.zig`) | `@behaviour Alias`, `@behaviour Proto`, cross-unit `@behaviour` with `Upkeep` transition `unresolved -> fact -> unresolved` on provider add/remove/move | `@behaviour SomeImpl` rejected (`defimpl`); `@behaviour :gen_server` and `@behaviour GenServer` stay unresolved with structured designator; dynamic `@behaviour expr` stays unresolved | Named frontend + index `Upkeep` tests |
| `import Kernel, except: [...]` & `except:` accumulation | Excluded `def/2` keeps module trusted, excluded `\|>`/`if` still walks Rule 4, or second `except:` resets first | Frontend integration (`src/frontends/root.zig`) | `import Kernel, except: [length: 1]` + `import Helpers` resolves `length/1` and `&length/1`; two `except:` accumulate; bare `import Kernel` resets; non-`Kernel` `except:` accumulates | `import Kernel, except: [def: 2]` and `import Kernel, only: [...]` withdraw `Kernel` meaning; `import Kernel, except: [\|>: 2, if: 2]` disables Rule 4 on `\|>` and `if` | Named Elixir frontend test |
| Multi-target `defimpl Proto, for: [A, B]` | Duplicate entities collide, enclosing `defmodule` double-prefixes `elixir.module`, or list reorder loses entity IDs | Frontend + index integration (`src/frontends/root.zig`, `tests/vertical_slice_test.zig`) | Top-level and nested `defimpl P, for: [A, B, Atom]` emit distinct entities with per-target `REFERENCES`, `__MODULE__` calls, cross-unit `Upkeep` invalidation, and ID preservation across reorder/append | `for: []`, duplicate `for: [A, A]`, alias-colliding `for: [A, Full.A]`, and dynamic `for: [var]` stay `unsupported_construct` | Named frontend + index `Upkeep` tests |

## Stages

### Stage 1: Implementation And Risk-Based Tests

Purpose: implement `@behaviour` `REFERENCES`, `import Kernel, except: [...]`
(and sequential `except:` accumulation), and multi-target `defimpl Proto, for:
[A, B]` in `src/frontends/elixir.zig` with full frontend and cross-unit `Upkeep`
tests in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`.

Verification:
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`
- `zig build test-mcp --summary all`

### Stage 2: Documentation Alignment, Gate Verification, And Closure

Purpose: align `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`,
`docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`, and
`docs/followups/README.md`, run `zig build preview-gate` and repository guards,
and close Plan 024.

Verification:
- `./scripts/check-zig-version.sh`
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`
- `zig build test-mcp --summary all`
- `zig build preview-gate --summary all`
- `./scripts/check-plan-status.sh`, `./scripts/check-register-status.sh`, `./scripts/check-readme-stewardship.sh --all`
- `wc -l RULES.md MEMORY.md`

## Definition Of Done

1. `ADR 021` is accepted and indexed; `Plan 024` and its progress log are
   `completed` with zero status/register drift.
2. Every row of the Risk-Based Test Matrix passes in `zig build test`, and
   `zig build test-core -Dgrammars-dir=/nonexistent` and `zig build preview-gate`
   pass cleanly.
3. No shared-core `module` or `IMPORTS`, approximate assertion, or non-null
   `semantic_contract_version` is introduced.
4. Canonical documentation and `Follow-up 025` reflect the completed slice and
   explicitly record the remaining deferred items within `RULES.md <= 200` and
   `MEMORY.md < 350` line budgets.
