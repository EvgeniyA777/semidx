---
title: "Elixir @behaviour references, import Kernel except:, and multi-target defimpl progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-02"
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

## Post-Completion Elixir Frontend Review

The 2026-12-02 review examined the Elixir frontend at `892ff78` across ADRs
016, 019, 020, and 021. All five findings were reproduced and were open at
the end of the review.

1. **P1 — Module-body macro expansion can invalidate an alias.** Start with
   `alias Original, as: Pick` and a required macro that returns a quoted
   `alias Replacement, as: Pick` followed by `:ok`. Invoke the macro as
   the value of `@attr` or as the condition of a module-level `if` whose
   branch contains only a literal `def`. In both cases, a later
   `def choose(), do: Pick.pick()` calls `Replacement.pick/0` in Elixir.
   The graph records a `CALLS` fact to `Original.pick/0`, sending navigation
   to the wrong definition. Check attribute values and isolated-region
   conditions for possible directive expansion before resolving subsequent
   calls. [Attribute collection](../../src/frontends/elixir.zig#L2491) ·
   [Isolated regions](../../src/frontends/elixir.zig#L3152)
2. **P1 — An overridable operator can change the scope of subsequent calls.**
   Exclude `+/2` from `Kernel` and import a `+/2` macro that expands to
   `alias Replacement, as: Pick` followed by `:ok`. After `:a + :b` in a
   function, Elixir resolves `Pick.pick()` to the replacement and the graph
   records a `CALLS` fact to the original target. The directive-expansion
   pass handles `|>` specially and misses this operator. Account for
   operators that may invoke user macros when establishing scope after them.
   [Directive-expansion scan](../../src/frontends/elixir.zig#L4932)
3. **P1 — A branch-local `require` resolves a macro outside its scope.** A
   function containing `if false do require Provider end` followed by
   `Provider.from_provider(:ok)` receives a `CALLS` fact to the macro
   `from_provider/1`. Elixir compiles a remote function call, which raises
   `UndefinedFunctionError` in the reproduction. Resolve a remote macro only
   when `require` or `import` is in effect at the call site.
   [Directive collection](../../src/frontends/elixir.zig#L4693) ·
   [Macro target check](../../src/frontends/elixir.zig#L5463)
4. **P2 — Function heads and arrow-clause patterns lose struct references.**
   With a covered `defstruct` in `Item`, both `def handle(%Item{})` and
   `case value do %Item{} -> :ok end` produce no `REFERENCES` edge to `Item`.
   Add a pattern walk for struct references and include those targets in the
   cross-unit reader scan. [Function heads](../../src/frontends/elixir.zig#L4502) ·
   [Arrow clauses](../../src/frontends/elixir.zig#L5602) ·
   [Declared coverage](../spec/capability_matrix.md#elixir)
5. **P2 — Moving a `defimpl` to another file loses direct call resolution.**
   With `defimpl Proto, for: [Integer, Atom]`, `Proto.Integer.run(1)`
   resolves in the same file. Moving the implementation to a visible `.ex`
   file changes the `CALLS` fact to `unresolved` after `semidx_sync`. Elixir
   returns the same result in both layouts. Include eligible `defimpl`
   modules in the cross-unit provider projection and its change detection.
   [Provider lookup](../../src/frontends/elixir_modules.zig#L79) ·
   [Invalidation aspects](../../src/frontends/elixir_modules.zig#L305)

### Review Verification

- Live checks ran against Elixir 1.20.5 on OTP 28. The local stdio preview
  of `892ff78` reproduced all five findings on temporary source roots using
  `semidx_sync` and `semidx_context`.
- `zig build test test-mcp -Dgrammars-dir=<local-grammar-dir> --summary all`
  passed on an isolated copy of `892ff78` with Zig 0.16.0 (23/23 steps, 410
  tests passed, 2 skipped). A separate working-tree `zig build test-mcp`
  attempt hit compilation errors in in-progress Python changes.
