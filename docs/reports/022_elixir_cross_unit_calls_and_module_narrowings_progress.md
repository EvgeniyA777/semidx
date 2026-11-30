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

Plan 022 is `in_progress` (Stages 1 and 2 completed and verified; starting Stage 3 on `dev`).

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Intra-module narrowings, OTP/ExUnit `use`, `defdelegate`, and export labels | Completed | Implemented lexical `alias`/`require`/`import`, narrowed Rule 5, isolated `if`/`unless`/`for` regions, the 6-module OTP/`ExUnit.Case` `use` allowlist, `defdelegate`, graph export labels, and `Context`/`referencedPairs` hooks in `src/frontends/elixir.zig` (`plan-022.0+ts-abi14`), plus Stage 1 frontend tests in `src/frontends/root.zig` (`108d6fd`). Verified with `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`112/113` passed, `1` skipped), and `zig build test --summary all` (`384/386` passed, `2` skipped). |
| Stage 2: Cross-unit module projection, remote/imported calls, and `Upkeep` invalidation | Completed | Added `src/frontends/elixir_modules.zig` (Mix `apps/<app>` and `main`/`test` visibility, `.ex`-only provider rule, graph-backed `Context` projection, `(module, callable)` / module reader hints, and `Aspect` descriptors), tightened provider dependency emission in `src/frontends/elixir.zig` to resolved calls only, wired `Analyzer` (`src/frontends/root.zig`) and `Upkeep` (`src/root.zig`, including extension-changing moves and batch addition resets), and added cross-unit Mix visibility and `Upkeep` work-bound tests in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`. Verified with `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`112/113` passed, `1` skipped), `zig build test --summary all` (`387/389` passed, `2` skipped), and `zig build test-mcp --summary all`. |
| Stage 3: End-to-end proof, documentation alignment, self-review, and closure | In progress | Running Mix-tree `semidx-mcp` stdio proof and Elixir 1.19.5 comparison, aligning canonical documentation and follow-ups, self-reviewing, and running `zig build preview-gate`. |

## Plan Readiness Gate

Applied on 2026-11-29 before Stage 1. ADR 019 is accepted and indexed in
`docs/adr/README.md`. All language rules were verified against local Elixir
1.19.5 (OTP 28) probes before drafting ADR 019. Local Zig is `0.16.0`. No hard
fail.
