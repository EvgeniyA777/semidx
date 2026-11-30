---
title: "Elixir cross-unit calls and module narrowings progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-11-30"
---

# 022: Elixir Cross-Unit Calls And Module Narrowings Progress

Companion log for
[docs/plans/022_elixir_cross_unit_calls_and_module_narrowings.md](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md),
implementing
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md).

## Current Status

Plan 022 is `completed` on `dev`.

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Intra-module narrowings, OTP/ExUnit `use`, `defdelegate`, and export labels | Completed | Implemented source-ordered `alias`/`require`/`import`, narrowed Rule 5, isolated `if`/`unless`/`for` clause regions, the 6-module OTP/`ExUnit.Case` `use` allowlist, `defdelegate`, graph export labels, and `Context`/`referencedPairs` hooks in `src/frontends/elixir.zig` (`plan-022.0+ts-abi14`), plus Stage 1 frontend tests in `src/frontends/root.zig` (`108d6fd`). |
| Stage 2: Cross-unit module projection, remote/imported calls, and `Upkeep` invalidation | Completed | Added `src/frontends/elixir_modules.zig` (Mix `apps/<app>` and `main`/`test` visibility, `.ex`-only provider rule, graph-backed `Context` projection, `(module, callable)` and module reader hints, and `Aspect` descriptors), restricted provider dependency declarations to resolved cross-unit calls, wired `Analyzer` (`src/frontends/root.zig`) and `Upkeep` (`src/root.zig`), and added Mix visibility and `Upkeep` work-bound tests (`a33f36e`). |
| Stage 3: End-to-end proof, documentation alignment, self-review, and closure | Completed | Verified a 5-unit Mix-shaped tree (`GenServer`, `ExUnit.Case`, `alias`, `import ..., only:`, `defdelegate`, `test/support/`, `deps/` and `_build/` exclusions) end to end against `Elixir 1.19.5` and `semidx-mcp` stdio (`semidx_sync`, `semidx_find_definitions`, `semidx_references`, fail-closed preflight, transitive `Upkeep` invalidation); aligned `docs/spec/capability_matrix.md`, `SPEC.md`, `GLOSSARY.md`, `MEMORY.md` (`345` lines), closed `Follow-up 023`, opened `Follow-up 025`, fixed two self-review edge cases in `src/frontends/elixir.zig`, and passed `zig build preview-gate` and all repository guards. |

## Plan Readiness Gate

Applied on 2026-11-29 before Stage 1. ADR 019 was accepted and indexed in
`docs/adr/README.md`. All language rules were verified against local Elixir
1.19.5 (OTP 28) probes before drafting ADR 019. Local Zig is `0.16.0`. No hard
fail.

## Self-Review Findings Fixed Before Closure

1. **`referencedPairs` fixed root buffer and default-arg alias order (`src/frontends/elixir.zig`):**
   `preScanClauseAliasesAndImports` used a fixed `[6]ts.Node` array that would
   overflow on clauses with `>= 6` defaulted parameters plus a guard/body, and
   pre-scanned body in-clause aliases before scanning parameter default
   expressions (diverging from `walkClauseCalls`, where body aliases do not
   taint default expressions). Removed `preScanClauseAliasesAndImports` and
   matched `walkClauseCalls`'s exact sequential scan order with zero fixed
   buffer; added a 7-default + in-body alias regression test in
   `src/frontends/root.zig`.
2. **Duplicate `else_block` guard in `tryCollectIsolatedRegion` (`src/frontends/elixir.zig`):**
   Added an explicit `container_count >= branch_containers.len` bounds check so
   a malformed `do_block` with multiple `else_block` children returns `null`
   instead of indexing past `branch_containers`.

## Verification Evidence

- `./scripts/check-zig-version.sh` (`0.16.0`)
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`113/114` passed, `1` skipped)
- `zig build test --summary all` (`398/400` passed, `2` skipped)
- `zig build test-mcp --summary all` (`85/86` passed, `1` skipped)
- End-to-end `Elixir 1.19.5` + `zig-out/bin/semidx-mcp` stdio probe over a Mix-shaped root (`definitions_total=13`, exact `defdelegate`/`import ..., only:`/alias `CALLS` facts, `test/support` `out_of_scope` mention separation, fail-closed edit preflight, and bounded `semidx_sync` invalidation)
- `zig build preview-gate`
- `./scripts/check-plan-status.sh` (`Plan status drift: none`)
- `./scripts/check-register-status.sh` (`Register drift: none`)
- `./scripts/check-readme-stewardship.sh --all`
- `wc -l RULES.md MEMORY.md` (`171` and `345`)

## Residual Risk

Tracked in
[Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md):
non-allowlisted third-party `use` (`Phoenix.*`, `Ecto.*`), open `import` target
resolution, `ExUnit.Case` `test` block callers, `defprotocol`/`defimpl`,
`defstruct`/`defexception`, `defguard`, `Record`, `import Kernel, except:`,
`&foo/1` captures, `.eex`/`.heex` templates, and cross-umbrella `mix.exs`
dependency edges remain outside the slice and stay visibly unresolved or
unsupported.
