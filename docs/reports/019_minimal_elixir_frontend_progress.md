---
title: "Minimal Elixir frontend progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-11-29"
---

# 019: Minimal Elixir Frontend Progress

Companion log for
[docs/plans/019_minimal_elixir_frontend.md](../plans/019_minimal_elixir_frontend.md),
implementing [ADR 016](../adr/016_add_minimal_elixir_frontend.md).

## Current Status

Plan 019 is complete. Stages 1-4 are implemented and verified; the closure lane
and `zig build preview-gate` pass. Residual risks are recorded below and the
deferred coverage in
[Follow-up 023](../followups/023_elixir_cross_unit_and_macro_surface.md).

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: Grammar and Elixir definitions | Completed | `tree-sitter-elixir` v0.3.5 (`e2d9e6e0e76b0c436fa48a0b8c32a031d0cbdf49`, ABI 14) pinned and compiled with its external scanner; `.ex`/`.exs` units record modules, clause runs with `name/arity`, `DEFINES`, `elixir.*` labels, split/conflicting diagnostics, and uncovered-form diagnostics. Clause bodies report not analyzed for calls yet. |
| Stage 2: Local call facts | Completed | Per-module `Kernel`-meaning and `import`/`require` scope analysis, explicit-stack code-position walk, special forms by name and arity, Elixir 1.19.5 `Kernel` tables, arity counting, innermost-module resolution, and designator shapes implemented and tested against every ADR 016 positive and negative check. |
| Stage 3: Scan policy for Mix projects | Completed | `deps` and `_build` added to `default_excluded_directories`; pinned source-state identity vectors recomputed and committed; discovery test added. |
| Stage 4: End-to-end proof, documentation, closure | Completed | Index-level Elixir test in `tests/vertical_slice_test.zig` and manual `semidx-mcp` run over a Mix-shaped temporary tree prove the slice end to end; capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md`, `README.md`, `docs/mcp/local_preview.md`, and Follow-up 023 are aligned. |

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

Commit: `0f14695`.

## Stage 4: End-To-End Proof, Documentation, Closure

Changed: `tests/vertical_slice_test.zig` (index-level Elixir test),
`docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`, `RULES.md` (language
list, 171 lines), `README.md` (language list), `docs/mcp/local_preview.md`,
`docs/followups/023_elixir_cross_unit_and_macro_surface.md`,
`docs/followups/README.md`, `docs/plans/019_minimal_elixir_frontend.md`
(completed), and this progress log.

Index-level test (`tests/vertical_slice_test.zig`): three Elixir units
(`lib/demo.ex`, `lib/demo_other.ex` redefining `Demo`, `lib/helper.ex`) plus
excluded `deps/plug/lib/plug.ex` and `_build/dev/lib/demo.ex`; scan adds 3
units; `Demo.run/1 -> Demo.local/1` is a fact; `other_unit/1` (defined in
another unit with the same module name) and `Demo.Helper.compute/1` stay
unresolved with zero approximate claims; editing `lib/helper.ex` is 1 frontend
invocation with identities preserved; breaking syntax yields `analysis_failed`
and marks prior definitions stale.

Manual MCP run (`zig-out/bin/semidx-mcp --root <tmp>`, legacy initialized
shape) over `lib/demo.ex`, `lib/helper.ex`, `test/demo_test.exs` (with
`use ExUnit.Case`), `config/config.exs` (no module), and
`deps/plug/lib/plug.ex`:

- `semidx_sync`: `units.total = 4`, `by_language.elixir = 4`,
  `unsupported_construct = 4`, `confirmed_absence = 1`; `deps/` is excluded.
- `semidx_outline`: lists `config/` (1 unit, `confirmed_absence: 1`), `lib/`
  (2 units, 2 top-level / 3 nested definitions), and `test/` (1 unit, 1
  top-level / 1 nested definition, 2 `unsupported_construct`).
- `semidx_repo_map {"language": "elixir"}`: lists all 4 units with `Demo`,
  `Demo.Helper`, and `DemoTest` (`role: "defmodule"`), and empty definitions for
  `config/config.exs`.
- `semidx_references {"name": "local", "language": "elixir", "direction": "both"}`:
  target `local` (`lib/demo.ex:6`, `container_path: ["Demo"]`), incoming `fact`
  `CALLS` from `run` (`lib/demo.ex:3`). No error.

Closure verification:

- `zig fmt --check build.zig src tests`: clean.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps,
  111/112 passed, 1 skipped.
- `zig build test --summary all`: 22/22 steps, 364/366 passed, 2 skipped.
- `zig build test-mcp --summary all`: 11/11 steps, 85/86 passed, 1 skipped.
- `zig build preview-gate`: success across all 3 profiles (`repository-copy`,
  `fixture`, `sync-trust`), each reporting `parsers_available: 5 languages`.
- `wc -l RULES.md`: 171 lines (within 200-line budget).
- `./scripts/check-readme-stewardship.sh --all`: clean.
- `./scripts/check-plan-status.sh`: no drift.

## Drift Control

Checked against `ARCHITECTURE_CONSTITUTION.md` (§3, §4, §6 unchanged; no edit),
ADR 003 (proven by same-module-name cross-unit test), ADR 010 (structured
designators with qualifier only on alias remotes), `CORE.md` (`module` and
`IMPORTS` stay blocked; `defmodule` is a `definition` role), `CONFORMANCE.md`
(unchanged), and `GLOSSARY.md` (no new durable term; "clause run" is owned by
ADR 016). Aligned: capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md`,
`README.md`, `docs/mcp/local_preview.md`, `docs/followups/README.md`, and
Follow-up 023. No document claims Elixir support beyond ADR 016.

## Review

Self-review findings and disposition:

- **Hardcoded `[3]` language array size in `src/designator_shape.zig` (fixed in
  Stage 1).** Sizing by `std.enums.values(model.Language).len` prevents
  out-of-bounds indexing when inspecting Python or Elixir roots.
- **`def unquote(name) do ... end` parsed as `call` with target identifier
  `unquote` (fixed in Stage 1).** Explicitly rejected as an unsupported head so
  it never registers as a function named `unquote/1`.
- **In-clause `import`/`require` directives (handled in Stage 2).** Pre-scanned
  per clause before walking calls so a local `require Logger` still disables
  rule 5 on alias remotes in that clause.
- **Reflection boundary (accepted, documented).** Compile-time `Module` / `Code`
  reflection is outside static single-unit reading; stated in ADR 016 and the
  capability matrix.

## Residual Risk

- In modules with `use` (`GenServer`, `Supervisor`, `ExUnit.Case`, Phoenix),
  only declarations preceding the directive remain eligible for indexing and
  call analysis is skipped throughout the module. Follow-up 023 tracks this limit.
- Every `source_state_id` under the default policy changed once (Stage 3).
- `deps` exclusion by directory name also skips a non-Mix directory named
  `deps`, documented in ADR 016 and the capability matrix.
- The `Kernel` function/macro lists are pinned to Elixir 1.19.5 (OTP 28); they
  govern only rule 4 argument walking, never fact creation.

## Post-closure implementation review, 2026-11-29

Reviewed `12264dc` with Elixir 1.19.5 and the local MCP server. The four findings below were open at review time. Their fixes and verification are recorded below. The full Zig lane passed 364 tests with two skipped on that revision.

- **P1, false definition.** Excluding Kernel's `def/2` and importing a replacement macro that discards its arguments made `def ghost(), do: 42` compile with an empty exported function list. MCP reported `ghost` as a fact. In [analyzeModule](../../src/frontends/elixir.zig), definition publication precedes the scope check. Revise ADR 016 and withhold the definition and its DEFINES edge when the meaning of the defining macro is unknown.
- **P1, false call.** After `require :drop_ast`, `:drop_ast.discard(helper())` returned `:ok` without evaluating its argument, yet MCP reported a CALLS fact to `helper`. In `handleCall`, atom receivers unconditionally permit argument traversal. Preserve the unresolved outer call and skip arguments when a remote macro can consume them as syntax.
- **P2, missing call.** In `cond do helper() -> :ok end`, Elixir evaluates the predicate but MCP returned no outgoing call. In `walkCodeRoot`, distinguish a cond clause's condition from a case or fn pattern. Verify the helper edge and retain the negative pattern cases.
- **P2, allocation failure.** In `collectModuleForm`, if appending to `runs` fails after allocating the first clause, the list owning that allocation has not been transferred and goes out of scope. Confirmed by ownership inspection; no allocation failure was injected. Add error-path cleanup before transfer and exercise the failing allocation with a leak-checking allocator.
- **P1, false call, fixed.** Elixir 1.19.5 never calls a local `size/1` or `unit/1` for `<<b::size(8)>>` or `<<b::integer-size(16)-unit(1)>>`, yet MCP reported both as CALLS facts. `handleBinaryOp` walked both sides of `::`, and ADR 016 rule 2 listed `::` among the data constructors whose children are all code. Fixed in `handleBinaryOp` (`pushBitstringModifierArgs`): only the segment value and the arguments of `size(...)`/`unit(...)` are walked. The probe also showed that `size(helper())` calls `helper`. ADR 016 rule 2, its evidence, its planned checks, and the capability matrix were revised. The test `elixir treats bitstring type specifiers as non-calls and walks only size and unit arguments` failed before the fix. Verification: `zig fmt --check build.zig src tests` clean. `zig build test --summary all` reports 22/22 steps and 365/367 tests, two skipped. The MCP probe now returns only the `DEFINES` edge for `size`.

## Corrective verification, 2026-11-29

All four post-closure findings are fixed. Before the implementation change,
the frontend lane failed the four regression checks, including an allocator
leak in the clause-run collection path.

- **False definition:** declarations encountered after definition trust is lost
  produce neither an entity nor a containment edge. The rebuilt MCP server
  returned no definition for `GhostProbe.ghost` on the original probe.
- **False call:** the original required-atom probe now reports only the
  unresolved outer `discard` call. The tests retain a positive unrequired
  atom receiver and a runtime receiver under a directive.
- **Missing call:** the original `cond` probe now reports one factual edge to
  `helper`. Tests cover block and keyword syntax and nested case/fn patterns.
- **Allocation failure:** the temporary clause list releases its buffer on
  error before transfer. The same frontend input passes
  `checkAllAllocationFailures` with the leak-checking test allocator.

Elixir 1.19.5 returned `{[], :ok, :ok}` for the ghost export list, macro
call, and conditional respectively. The standalone MCP probes agreed.
`zig fmt --check build.zig src tests` passed. `zig build test --summary all`
completed all 22 steps with 368 tests passing and two skipped.
`zig build preview-gate --summary all` passed all three profiles
(`repository-copy`, `fixture`, and `sync-trust`).

## Second post-closure review, 2026-11-29

Reviewed `1c78f12..6869477` against Elixir 1.19.5 (OTP 28) and the built
`semidx-dev` and `semidx-mcp` binaries. All five fixes from `f2c407a` and
`6869477` held under targeted probes, and four extra hypotheses were ruled out:

- a local `defmacrop size(_ast)` inside a module does not intercept bitstring
  `<<b::size(helper())>>` (Elixir warned `size/1` was unused and evaluated
  `helper/0`), and `<<b::size(8)-unit(helper())>>` is a compile error (`unit`
  accepts only integer literals);
- `require __MODULE__` inside a module being defined is a compile error, and a
  zero-arity macro identifier in receiver position (`target_mod.discard(...)`
  without parentheses) fails as an undefined variable rather than expanding to a
  required module.

Two new P1 false-fact findings remain open on `6869477`:

- **P1, false call (in-clause lexical `use` and macro calls).** Elixir scopes
  `use`, `require`, and `import` lexically, including inside `def` bodies. In a
  one-file probe on Elixir 1.19.5, a function calling `use Provider` (whose
  `__using__/1` emitted `require DropMacro`, `import Kernel, except: [if: 2]`,
  and `import DropMacro, only: [if: 2]`) and a sibling function calling a
  same-module `defmacro install_macros` with the same `quote` body both compiled
  and evaluated `{if(helper(), do: :ok), DropMacro.discard(helper())}` to
  `{:dropped, :dropped}` without running `helper/0`. In
  [elixir.zig](../../src/frontends/elixir.zig), `collectInClauseDirectives`
  inspects only direct `require` and `import` calls inside a clause, leaving
  `open_import` and `has_require_or_import` false, so `semidx-mcp` reported four
  incoming `CALLS` facts to `helper`. Disable rules 4 and 5 in a clause when it
  invokes `use`, a local macro, or a call that may expand to lexical directives,
  and align [ADR 016](../adr/016_add_minimal_elixir_frontend.md).
- **P1, false definition (atom or aliased `Kernel` import).** `observeImportCall`
  in [elixir.zig](../../src/frontends/elixir.zig) sets `untrusted_form` only
  when `import`'s first argument is a literal `alias` equal to `Kernel` or
  `Elixir.Kernel`. On Elixir 1.19.5, both
  `import :"Elixir.Kernel", except: [def: 2]` and
  `alias Kernel, as: K; import K, except: [def: 2]` (followed by importing a
  replacement `def/2` macro that drops its body) compiled with
  `__info__(:functions) == []`, yet `semidx-dev` recorded `ghost` as a
  `definition` fact in both modules and kept call analysis enabled. Withdraw
  `Kernel` trust whenever `import` with options targets a non-alias expression
  (such as an atom or module attribute) or when `Kernel` may have been aliased in
  scope.

## Second review fixes, 2026-11-29

Both P1 findings from the second post-closure review are fixed.

- **False call, in-clause lexical expansion: fixed.** `collectInClauseDirectives` now withdraws rules 4 and 5 for the whole clause when the clause contains any of these calls:
  - `use`;
  - a call to a local macro;
  - a local callee that is not a special form, a `Kernel` function or allowlisted macro, or a covered `def`/`defp` run for its arity (pipe arity included);
  - a remote call through an alias or atom while a `require` or `import` is in scope.

  The clause is treated as if an open import and a require were in scope. Rules 1–3 still apply. The test `elixir withdraws rules 4 and 5 in a clause whose calls may expand into directives` covers both probe shapes (`use Provider` and a local macro) plus an imported-only callee and a required remote. Its positive twins are a plain clause, a local function call, a variable remote, and a piped local function.
- **False definition, Kernel through an atom or alias: fixed.** Every `import` with options counts as `import Kernel` with options when its module may be `Kernel`:
  - a non-alias expression such as `:"Elixir.Kernel"`;
  - an alias that `observeAliasBinding` recorded from `alias ..., as:` or `require ..., as:` at top level, in an enclosing module, or in the module, chains included;
  - any aliased import, when an `as:` value is unreadable.

  The test `elixir withholds declarations after Kernel is imported with options through an atom or alias` covers the atom, alias, chained, and inherited-nested forms, and a non-Kernel alias that keeps its definition. Elixir 1.19.5 printed `{[], [], []}` for the exported functions of the atom, chained, and nested probes with a replacement `def/2`. It also warned `unused import Kernel` for the nested `import K`, confirming that `K` denotes `Kernel` there.

Both new tests failed against the previous `elixir.zig` and pass with the fix. ADR 016 (`Kernel` meaning, a new "Directives inside a clause" paragraph, evidence, and planned checks), the capability matrix, and `MEMORY.md` are aligned. Verification: `zig fmt --check build.zig src tests` is clean. `zig build test --summary all` passes all 22 steps, with 370/372 tests passing and two skipped. `zig build test-mcp --summary all` passes 85/86 with one skipped. `zig build preview-gate --summary all` exits 0 with 48 hard passes across the `sync-trust`, `fixture`, and `repository-copy` profiles.

## Corrective review of bf6294f

**P1, open.** A qualified `Kernel.use(Provider)` inside `Example.run/0`
can expand without an explicit `require Kernel`. In a one-file probe,
`Provider.__using__/1` quoted `require DropMacro`. The next expression
was `DropMacro.discard(helper())`, whose macro returns `:dropped`.
Elixir returned `:dropped` even though `helper/0` raises. On the same
temporary root, after sync, `semidx_references(name="helper", path="main.ex")`
returned one incoming factual CALLS edge from `run`. The remote macro check
in `collectInClauseDirectives` depends on an explicit require/import flag.
Account for implicitly available Kernel macros in qualified form and add
the qualified-use regression alongside the existing unqualified-use case.

**Fixed, 2026-11-29.** `collectInClauseDirectives` now withdraws rules 4 and 5 for a clause when the clause contains one of these calls:
- a remote call whose receiver may be `Kernel`, where the callee is not a `Kernel` function or allowlisted macro. `mayQualifyKernel` covers `Kernel`, `Elixir.Kernel`, a `Kernel` alias from an enclosing scope, and a quoted atom. A `require` or `import` in scope is not needed, because `Kernel` is always required;
- any alias-qualified call of the same kind when the clause has an `alias ..., as:` or `require ..., as:`. In-clause bindings are not tracked by name.

Elixir 1.19.5 probes:
- `:"Elixir.Kernel".use(Provider)` and `K.use(Provider)` through a module-level `alias Kernel, as: K` both returned `:dropped`;
- `Kernel.inspect(helper())` and `Kernel.if(helper(), do: :ok)` evaluated `helper/0`;
- `Kernel.SpecialForms.require(DropMacro)` raised `UndefinedFunctionError`.

The test `elixir withdraws rules 4 and 5 in a clause whose calls may expand into directives` gains six clauses:
- `Kernel.use`, the quoted-atom spelling, the alias spelling, and an in-clause `alias Kernel, as: J` with `J.use`, each with no `helper` fact;
- qualified `Kernel.inspect` and `Kernel.if`, each keeping one `helper` fact.

The extended test failed against `f374d27`'s `elixir.zig` and passes with the fix. Rebuilt on the reviewer's probe root, `semidx-mcp` now returns only the `DEFINES` edge for `helper`. ADR 016 (rule 5's `Kernel` exception, the clause rule, evidence, planned checks) and the capability matrix are aligned. Verification: `zig fmt --check build.zig src tests` is clean, and `zig build test --summary all` passes 370/372 tests with two skipped. `zig build test-mcp --summary all` passes 85/86 with one skipped, and `zig build preview-gate --summary all` exits 0.

## Review of 3d47493 at 0d72b02

**P1, open.** In a single-file temporary root, two functions used the same
provider (its expansion requires DropMacro) followed by
`DropMacro.discard(helper())`. One used `Kernel.use(Provider)`; the other used
`@k.use(Provider)` with module attribute `@k Kernel`. Both returned
`:dropped` while `helper/0` raises. After sync on the rebuilt MCP binary,
`semidx_references(name="helper", path="main.ex")` returned exactly one
incoming fact, from the attribute form. The direct form passed.
`mayQualifyKernel` rules out the attribute expression based on its node kind.
Treat unresolved compile-time receiver expressions conservatively and retain
the direct/attribute pair as a regression. The full Zig lane passed 370 tests
with two skipped on this revision.

## Receiver trust correction and coverage sample

The attribute-receiver P1 is fixed. An unclassified receiver may expand to
Kernel; a remote call through a non-variable receiver may also expand when a
require/import is present. The producer version is now plan-019.2.
Run `elixir fixtures/elixir/receiver_trust.exs` to check argument evaluation
with mailbox evidence and `zig build test --summary all` to check the exact
same source against the graph. The new test failed before the fix (one false
edge) and passed afterward (zero edges for the two macro paths, one for the
ordinary function). The full lane passed 371 tests with two skipped.

A small source-only sample compared incoming factual calls from the rebuilt
MCP server with Elixir compiler tracer `:local_function` events carrying a
source line and enclosing function. Counts below are distinct tuples of file,
line, caller name, and target name. This comparison does not distinguish
arities or multiple calls to the same name on the same line. Files were
compiled separately; the compiler warned about unavailable remote dependencies.

| Revision and source file | Compiler positions | Graph positions | Matched |
| --- | ---: | ---: | ---: |
| Jason v1.4.4 (926d2ac), lib/codegen.ex | 19 | 12 | 12 |
| Jason v1.4.4, lib/formatter.ex | 35 | 0 | 0 |
| plug_crypto v2.1.1 (70af9d8), lib/plug/crypto/key_generator.ex | 3 | 0 | 0 |
| plug_crypto v2.1.1, lib/plug/crypto/message_verifier.ex | 4 | 4 | 4 |

The four-file sample covers 16 of 61 compiler positions. It measures current
coverage across different module shapes, not the coverage delta of this fix.

## Diagnosis of the zero-coverage files in the sample

Revision f811b5a, producer `plan-019.2`, Elixir 1.19.5. No code changed. The
two files that scored zero in the sample lose every call to one all-or-nothing
module-level rule each. Neither loss requires a macro's expansion result.

`semidx-dev` diagnostics name the form that withdraws `Kernel` meaning:

- Jason `lib/formatter.ex`: `defrecordp :opts, [...]` on line 18. Calls and
  every later declaration are withheld, so the graph holds only the
  `defmodule`. A second blocker follows: the module-level
  `for depth <- 1..16 do defp tab(...) end` on line 136. Removing
  `defrecordp` alone still yields zero calls.
- plug_crypto `lib/plug/crypto/key_generator.ex`: the module-level
  `if Code.ensure_loaded?(:crypto) and ... do defp pbkdf2_hmac ... else ... end`
  block.

The blocking forms were replaced with blank lines so that line numbers stay
put, and the comparison was repeated with the same tuples as the sample:

| Variant | Compiler positions | Graph positions | Matched |
| --- | ---: | ---: | ---: |
| formatter.ex as published | 35 | 0 | 0 |
| formatter.ex without `defrecordp` | 35 | 0 | 0 |
| formatter.ex without `defrecordp` and the `for` block | 35 | 29 | 29 |
| key_generator.ex as published | 3 | 0 | 0 |
| key_generator.ex without the module-level `if` | 3 | 2 | 2 |

No variant produced a graph-only position. In formatter.ex the six remaining
positions all trace to the open `import Record`:

- lines 53 and 98 sit in a pipe into `IO.iodata_to_binary`, and rule 5 is
  withdrawn while any `require` or `import` is in scope;
- lines 207, 211 (twice) and 213 sit in `if` arguments, and an open import
  withdraws rule 4.

In key_generator.ex the remaining position calls `pbkdf2_hmac/5`, which both
branches of the module-level `if` define. Which branch exists is decided at
compile time, so `unresolved` is the correct answer there.

### Compiler probes for possible narrowings

Each probe is a standalone `.exs` file run with `elixir`:

| Probe | Observation | Consequence |
| --- | --- | --- |
| P1, P1b, P1c | `import Shadow` of a module exporting `if/2` (as a macro or a function) or `inspect/1`, then a local call: compile error "imported from both Shadow and Kernel, call is ambiguous" | An open import cannot silently take a name `Kernel` has in the compiling version |
| P2, P3 | `import Lib` inside a module-level `if true do ... end` or `for _ <- [1] do ... end`; a later `drop(:kept)` is "undefined function drop/1" | Lexical directives do not leave a module-level `if` or `for` |
| P5 | `use Prov` inside a module-level `if`, whose `__using__` imports Kernel without `def/2`; a later `def run` is still exported | `use`'s lexical effects do not leave the `if` either |
| P6 | `@before_compile Hook` inside a module-level `if`; the hook's `defoverridable` plus `def helper` replaces the earlier `helper/0`, and `run/0` returns `:overridden` | Module-state effects do leave an `if` |
| P4 | `import Other` in scope, then `Lib.drop(:kept)` without `require Lib`: UndefinedFunctionError, "Be sure to require Lib" | A `require` or `import` makes macros callable only through the module it names |
| P7 | `def helper` and `def run, do: helper()`, then a later `Late.override_helper()` emitting `defoverridable helper: 0` and a new `def helper`; `run/0` returns `:overridden` | A later module-level macro can redirect a call written earlier |

What these probes imply for each candidate narrowing:

- **Trusting the module prefix before the first unknown form is unsafe** (P7).
  The call fact would name the overridden clause run.
- **A module-level `if` or `for` could become an isolated region**, but only
  when its body holds nothing but `def`/`defp` clauses with literal names
  (P2, P3, P5, P6). Definitions inside the region would be withheld, and calls
  to their names and arities would stay unresolved. For `for`, the region's
  clauses join a run defined outside it: the four `tab/2` positions in
  formatter.ex stay unresolved. A module-level `if` is itself a `Kernel`
  macro, so under ADR 016's version argument an open import makes it possibly
  imported. key_generator.ex has an open `import Bitwise` before its `if`, so
  its two recoverable positions depend on the rule 4 decision below. `for` is
  a special form and carries no such dependency. A region's conditions and
  generators run at compile time and could reach the `Module` API. ADR 016's
  boundary of exactness excludes such reflection only from module attribute
  values, so the region rule needs that boundary extended explicitly.
- **Rule 5 could be withdrawn only for receivers that may denote a required
  or imported module** (P4), with alias tracking like `kernel_aliases`. This is
  a language rule. It recovers lines 53 and 98 in formatter.ex.
- **Rule 4 under an open import** rests on ADR 016's version argument, not on
  the ambiguity error itself (P1). A safe subset would be the `Kernel` names
  present in the oldest Elixir version that can compile the project. Jason
  declares `elixir: "~> 1.4"` and plug_crypto `elixir: "~> 1.11"`. It is not
  yet checked since which version each name has been in `Kernel`, or since
  which version the ambiguity error exists. This would recover three
  positions; line 207 also calls `tab/2`.
- **`defrecordp`** can be understood only by assuming the standard-library
  semantics of `Record`. That is an assumption about a library, not the
  language, and needs an ADR decision. Without it formatter.ex stays at zero
  whatever else changes.

Together, `defrecordp`, the `if`/`for` region and rule 5 are projected to give
about 28 of 35 positions in formatter.ex, and about 31 with rule 4 as well.
These are projections from the blank-line experiments, not measurements.

### Frequency in a larger local corpus

All 30 `lib/**/*.ex` files of Jason 1.4.4 and Sourceror 1.11.0 were indexed
together. Calls were withheld in nine modules. The denominator is
approximate, because withheld nested modules are not counted.

| Form named by the diagnostic | Modules | Narrowing |
| --- | ---: | --- |
| `typedstruct` (third-party macro) | 3 | None from source; needs expansion results |
| `import Kernel, except: [node: 1]` | 2 | A literal list without definition forms looks narrowable; not probed |
| `defrecordp` | 2 | Needs the `Record` decision |
| module-level `if` / `cond` | 2 | The isolated region rule above |

Two packages show the shape of the problem, not its distribution.

### Conclusion

This diagnosis does not justify a compiler-derived data source; only the
third-party macro case does. The narrowings that rest on language rules
confirmed by the compiler are, in order of cost:

1. rule 5 keyed to the modules actually required or imported;
2. module-level `if`/`for` regions holding only literal `def`/`defp` clauses,
   with ADR 016's reflection boundary extended to region conditions and
   generators; an `if` region under an open import waits on the rule 4
   decision.

The `Record` semantics and the rule 4 version subset go beyond the source and
are an operator decision through ADR 016. None of this is implemented.

### Conclusion and next investigation

Use published Elixir call facts to navigate to known callers. An empty
`semidx_references` result alone is insufficient evidence for deleting a
function. All 16 published positions matched the compiler under the comparison
above, but the index missed 45 positions and the sample spans only four files.

Keep the distinction between factual and unresolved calls. Before expanding
the resolution rules, trace why all 35 local call positions in
`Jason.Formatter` were missed. If one module-level form suppresses analysis,
check whether its effect can be bounded using evidence from the source. If
resolution depends on macro expansion, evaluate compiler-derived evidence for
that case. Use the same input for the compiler and index to verify any change.
