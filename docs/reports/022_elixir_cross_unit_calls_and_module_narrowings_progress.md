---
title: "Elixir cross-unit calls and module narrowings progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 022: Elixir Cross-Unit Calls And Module Narrowings Progress

Companion log for
[docs/plans/022_elixir_cross_unit_calls_and_module_narrowings.md](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md),
implementing
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md).

## Current Status

Plan 022 is `in_progress` (Stage 1 completed and verified; starting Stage 2 on `dev` after `2ff64b9`).

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Intra-module narrowings, OTP/ExUnit `use`, `defdelegate`, and export labels | Completed | Implemented lexical `alias`/`require`/`import`, narrowed Rule 5, isolated `if`/`unless`/`for` regions, the 6-module OTP/`ExUnit.Case` `use` allowlist, `defdelegate`, graph export labels, and `Context`/`referencedPairs` hooks in `src/frontends/elixir.zig` (`plan-022.0+ts-abi14`), plus Stage 1 frontend tests in `src/frontends/root.zig`. Verified with `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`112/113` passed, `1` skipped), and `zig build test --summary all` (`384/386` passed, `2` skipped). |
| Stage 2: Cross-unit module projection, remote/imported calls, and `Upkeep` invalidation | In progress | Adding `src/frontends/elixir_modules.zig` and wiring Mix visibility, cross-unit context projection, and `Upkeep` invalidation into `src/frontends/root.zig` and `src/root.zig`. |
| Stage 3: End-to-end proof, documentation alignment, self-review, and closure | Pending | — |

## Plan Readiness Gate

Applied on 2026-11-29 before Stage 1. ADR 019 is accepted and indexed in
`docs/adr/README.md`. All language rules were verified against local Elixir
1.19.5 (OTP 28) probes before drafting ADR 019. Local Zig is `0.16.0`. No hard
fail.
