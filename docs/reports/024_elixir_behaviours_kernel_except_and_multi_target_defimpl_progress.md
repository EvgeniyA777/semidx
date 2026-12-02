---
title: "Elixir @behaviour references, import Kernel except:, and multi-target defimpl progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-01"
---

# 024: Elixir `@behaviour` References, `import Kernel, except:`, And Multi-Target `defimpl` Progress

Companion log for
[docs/plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md](../plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md),
implementing
[ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md).

## Current Status

Plan 024 is `completed` across both stages.

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Implementation and risk-based tests | Completed | Implemented `@behaviour Target` `REFERENCES` (accepting `defmodule` and `defprotocol`, rejecting `defimpl`, recording `(module, "")` `Upkeep` hints and structured unresolved designators for unindexed/Erlang/dynamic targets); implemented `import Kernel, except: [...]` (structural-macro withdrawal guard, multi-directive accumulation, bare `import Kernel` reset, active-`Kernel` collision gating, Rule 4 and `\|>` gating) plus Elixir 1.19.5-accurate sequential `except:` accumulation on non-`Kernel` imports; implemented multi-target `defimpl Proto, for: [T1, T2, ...]` with per-target `defimpl` entities, `REFERENCES`, member `DEFINES`/`CALLS`, identity preservation on target reorder, and empty/duplicate/dynamic list rejection; added frontend tests (including `checkAllAllocationFailures`) in `src/frontends/root.zig` and cross-unit `Upkeep` tests in `tests/vertical_slice_test.zig`. |
| Stage 2: Documentation alignment, gate verification, and closure | Completed | Aligned `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`, `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`, and `docs/followups/README.md`; verified full Zig test lanes, `zig build preview-gate`, and repository guards; closed Plan 024. |

## Plan Readiness Gate

Applied on 2026-12-01 before Stage 1. ADR 021 is accepted and indexed in
`docs/adr/README.md`. All language rules (`@behaviour` accepting both
`defmodule` and `defprotocol` via `behaviour_info/1`, accumulating `import
Kernel, except:` and non-`Kernel` `except:` directives, bare `import Kernel`
reset, and multi-target `defimpl` BEAM module naming without outer module
prefixing) were verified live against local Elixir 1.19.5 (OTP 28). Local Zig
is `0.16.0`. No hard fail.

## Review And Test-Caught Findings

1. **`elixir.referencedPairs` slice ownership & OOM leak safety (Fixed in Stage 1):**
   - `testing.checkAllAllocationFailures` against `elixir.referencedPairs` caught that `referencedPairs` returned `pairs.items` (backed by a larger `ArrayList` capacity) instead of `pairs.toOwnedSlice(allocator)`, causing `Invalid free` when freed by a non-arena allocator, and `appendUniquePair` lacked `errdefer` cleanup for intermediate dupes. Fixed both; `checkAllAllocationFailures` passes with zero leaks.
2. **Sequential macro tainting after excluded unqualified calls (Verified expected behavior):**
   - Calling an excluded function `a()` before `c()` in one clause correctly triggers sequential macro tainting (`first_directive_expansion_byte`) because `a/0` is no longer a known imported function; verified with separate clauses `call_a/0` and `call_b/0`.
3. **Capability-matrix drift on module attributes (Fixed in Stage 2):**
   - Corrected `docs/spec/capability_matrix.md` to reflect that non-doc/non-behaviour/non-tag attributes (`@spec`, `@callback`, `@impl`) still emit `module_attribute` unsupported diagnostics rather than being silently skipped.

## Verification Evidence

- `./scripts/check-zig-version.sh` -> `Zig version 0.16.0 matches semidx target`
- `zig fmt --check build.zig src tests` -> exit `0`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` -> `6/6` steps succeeded (`113/114` passed, `1` release-only skipped)
- `zig build test --summary all` -> `22/22` steps succeeded (`408/410` passed, `2` skipped)
- `zig build test-mcp --summary all` -> `11/11` steps succeeded (`85/86` passed, `1` skipped)
- `zig build preview-gate --summary all` -> `19/19` steps succeeded (`7/7` passed across `repository-copy`, `fixture`, and `sync-trust` profiles)
- `./scripts/check-plan-status.sh`, `./scripts/check-register-status.sh`, `./scripts/check-readme-stewardship.sh --all` -> all exit `0`
- Line budgets: `RULES.md` `171` lines (`<= 200`), `MEMORY.md` `343` lines (`< 350`).

## Skipped Checks And Residual Risk

- **Skipped checks:** Release-mode external-scale query work-bound test (`zig build test-core -Doptimize=ReleaseFast`) and optional Jev runtime smoke, neither of which exercises the Elixir frontend.
- **Residual risk:** Framework/custom `use` (`Phoenix.*`, `Ecto.*`, `Plug.*`, project `__using__/1`), `import Kernel, only: [...]`, `Record.defrecord`/`defrecordp`, `defoverridable`, `@callback`/`@macrocallback` entities, runtime `defimpl` dispatch on `Proto.fun(x)`, `.eex`/`.heex`/`.leex` templates, and cross-umbrella `mix.exs` `in_umbrella: true` dependencies remain outside coverage and are recorded in [Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md).
