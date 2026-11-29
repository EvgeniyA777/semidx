---
title: "Minimal Elixir frontend progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-11-28"
---

# 019: Minimal Elixir Frontend Progress

Companion log for
[docs/plans/019_minimal_elixir_frontend.md](../plans/019_minimal_elixir_frontend.md),
implementing [ADR 016](../adr/016_add_minimal_elixir_frontend.md).

## Current Status

Operator accepted ADR 016 on 2026-11-28 and authorized execution of Plan 019.
Stage 1 is complete; Stage 2 is next.

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Grammar and Elixir definitions | Completed | `tree-sitter-elixir` v0.3.5 (`e2d9e6e0e76b0c436fa48a0b8c32a031d0cbdf49`, ABI 14) pinned and compiled with its external scanner; `.ex`/`.exs` units record modules, clause runs with `name/arity`, `DEFINES`, `elixir.*` labels, split/conflicting diagnostics, and uncovered-form diagnostics. Clause bodies report not analyzed for calls yet. |
| Stage 2: Local call facts | Pending | — |
| Stage 3: Scan policy for Mix projects | Pending | — |
| Stage 4: End-to-end proof, documentation, closure | Pending | — |

## Plan Readiness Gate

Applied on 2026-11-28 before Stage 1. ADR 016 is accepted; scope, non-scope,
stage order, grammar pin (`v0.3.5` / `e2d9e6e0e76b0c436fa48a0b8c32a031d0cbdf49`),
special-form and `Kernel` rules, verification commands, and DoD are explicit and
internally consistent. Local Zig is 0.16.0, local Elixir is 1.19.5 (OTP 28), and
the pinned grammar commit is available locally. No hard fail.

## Stage 1: Grammar And Elixir Definitions

Changed: `docs/adr/016_add_minimal_elixir_frontend.md` (accepted),
`docs/plans/019_minimal_elixir_frontend.md` (`in_progress`),
`scripts/setup-tree-sitter-grammars.sh`, `build.zig`, `src/core/model.zig`,
`src/frontend/tree_sitter.zig`, `src/source/languages.zig`,
`src/frontends/elixir.zig` (new), `src/frontends/root.zig`,
`src/designator_shape.zig` (Elixir arm plus sizing language arrays from
`std.enums.values(model.Language).len`), `src/claim_sample.zig`,
`tests/vertical_slice_test.zig`.

Verification:

- `./scripts/check-zig-version.sh`: 0.16.0 matches.
- `./scripts/setup-tree-sitter-grammars.sh`: Elixir checkout at `e2d9e6e`
  (`v0.3.5`), `src/scanner.c` present.
- `zig fmt --check build.zig src tests`: clean.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 110/111
  passed, 1 skipped.
- `zig build test --summary all`: 22/22 steps, 358/360 passed, 2 skipped.
- `zig build run -- <tmp>/demo.ex`: reported `Demo`, `greet`, `helper` and the
  "2 function and macro bodies were not analyzed for calls" diagnostic; also
  compiled `semidx-designator-shape` and `semidx-claim-sample`.
