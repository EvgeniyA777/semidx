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
Stages 1-3 are complete; Stage 4 is next.

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Grammar and Elixir definitions | Completed | `tree-sitter-elixir` v0.3.5 (`e2d9e6e0e76b0c436fa48a0b8c32a031d0cbdf49`, ABI 14) pinned and compiled with its external scanner; `.ex`/`.exs` units record modules, clause runs with `name/arity`, `DEFINES`, `elixir.*` labels, split/conflicting diagnostics, and uncovered-form diagnostics. Clause bodies report not analyzed for calls yet. |
| Stage 2: Local call facts | Completed | Per-module `Kernel`-meaning and `import`/`require` scope analysis, explicit-stack code-position walk, special forms by name and arity, Elixir 1.19.5 `Kernel` tables, arity counting, innermost-module resolution, and designator shapes implemented and tested against every ADR 016 positive and negative check. |
| Stage 3: Scan policy for Mix projects | Completed | `deps` and `_build` added to `default_excluded_directories`; pinned source-state identity vectors recomputed and committed; discovery test added. |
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

Commit: `c41fe61`.

## Stage 2: Local Call Facts

Changed: `src/frontends/elixir.zig` (per-module `Kernel`-meaning, open-import,
`only:` import, and `require`/`import` scoping; explicit-stack code-position
walk; special forms by name and arity; Elixir 1.19.5 `Kernel` function and
allowlisted macro tables; local call resolution and unresolved reasons;
capabilities now declare `CALLS`), `src/frontends/root.zig` (Stage 2 tests).

The pinned `kernel_functions` table (84 entries, Elixir 1.19.5 / OTP 28) was
produced with:

```sh
elixir -e 'Kernel.__info__(:functions) |> Enum.sort() |> Enum.each(fn {f, a} -> IO.puts("#{f}/#{a}") end)'
```

Verification:

- `zig fmt --check build.zig src tests`: clean.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps,
  110/111 passed, 1 skipped.
- `zig build test --summary all`: 22/22 steps, 362/364 passed, 2 skipped.

New tests cover every ADR 016 Stage 2 check: negative/positive code-position
twins (local macro vs local function, unknown callee vs `if`, custom operator
vs `&&`, alias remote with `require`/`import` vs unrequired alias remote, plus
atom/variable/`__MODULE__` remotes); untrusted `Kernel` meaning (`use`,
`import Kernel, except: ...`, `@before_compile`, unknown module-level call,
and modules nested in them); open `import` vs `only:` `import`; `case/1` vs
`case/2`; all arity forms (parens, no-parens, keyword list, `do` block, pipe
into call and bare identifier, `fn`, `&`, guards, defaults, default range);
all unresolved reasons and designator shapes; nested-module scoping; `quote`,
special forms, bare identifiers, `state.field`, `opts[:key]`, sigils, and
`&foo/0` exclusions.

Commit: `0a5a52b`.

## Stage 3: Scan Policy For Mix Projects

Changed: `src/source/scan.zig` (`deps`, `_build`), `src/source/discovery.zig`
(Mix discovery test), `src/source/identity.zig` (recomputed pinned vectors),
`fixtures/working_copy_sync/identity_vectors.md` (Plan 019 update note).

Pinned vectors, recomputed from the implementation after adding `deps` and
`_build` to `default_excluded_directories`:

| Case | Before | After |
| --- | --- | --- |
| Empty, default policy | `31812246...36171c16` | `0964545a...f775cd15` |
| One unit, default policy | `f28698e9...30fb52f8` | `a3813326...398c38a6` |

Verification:

- `zig fmt --check build.zig src tests`: clean.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps,
  111/112 passed, 1 skipped.
- `zig build test --summary all`: 22/22 steps, 363/365 passed, 2 skipped.
- `zig build test-mcp --summary all`: 11/11 steps, 85/86 passed, 1 skipped.

New test: `lib/x.ex` and `mix.exs` are Elixir units; `lib/x.heex` is not;
`deps/x/lib/x.ex` and `_build/dev/lib/x.ex` are skipped without diagnostics.
