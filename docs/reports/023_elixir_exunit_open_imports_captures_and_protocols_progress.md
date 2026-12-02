---
title: "Elixir ExUnit test entities, closed open-imports, captures, structs, guards, and protocols progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-01"
---

# 023: Elixir ExUnit Test Entities, Closed Open-Imports, Captures, Structs, Guards, And Protocols Progress

Companion log for
[docs/plans/023_elixir_exunit_open_imports_captures_and_protocols.md](../plans/023_elixir_exunit_open_imports_captures_and_protocols.md),
implementing
[ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md).

## Current Status

Plan 023 is `completed` across all three stages.

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: `ExUnit.Case` test/callback entities and closed open/filtered `import` | Completed (`1cf37a4`) | Added `ExUnit.Case` `test`, `setup`, and `setup_all` definition entities (`role = "test"` / `"callback"`) at module level and inside isolated plain-string `describe` blocks (including callback-list `:atom` and `{Mod, :atom}` forms); wired pinned Elixir 1.19.5 `ExUnit.{Assertions, Callbacks, Case, DocTest}` exports (`assert`/`refute`/`catch_*` expression walking and `assert_receive*`/`refute_receive*` pattern exclusion); replaced coarse `open_import` with structured `ModuleImport` modes (`only_list`, `all`, `only_functions`, `only_macros`, `only_sigils`, optional `except:`), leading-underscore exclusion, full `Kernel` (`85` functions + `76` macros) and local-function collision checks, and `Upkeep` reader hints (`(module, callable)` + `(module, "")`). Verified `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`113/114`), and `zig build test --summary all` (`401/403`). |
| Stage 2: Function captures, guards, structs/exceptions, and protocols | Completed (`4df0108`) | Added `&fun/arity` and `&Mod.fun/arity` (`&__MODULE__.fun/arity`, operator captures, parenthesized anonymous captures) `REFERENCES` resolution with `require` checks on remote macros/guards; added `defguard`/`defguardp` (`role = "macro"`, expansion-free lexical scope); added `defstruct`/`defexception` (`role = "struct"`, `elixir.struct = "true"`, injected `exception/1` and `message/1` arity withholding when not explicitly defined) and `%Struct{}` `REFERENCES` targeting covered struct `defmodule`s; added `defprotocol` (`role = "defprotocol"` + bodyless `def` signatures + `impl_for`/`impl_for!` arity withholding) and single-target/inline `defimpl` (`role = "defimpl"` + `REFERENCES` to `defprotocol` and non-builtin `defmodule`, keeping multi-target `for: [...]` `unsupported_construct`), plus cross-unit `Upkeep` aspects and module reader hints. Verified `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`113/114`), `zig build test --summary all` (`404/406`), and `zig build test-mcp --summary all` (`85/86`). |
| Stage 3: End-to-end proof, documentation alignment, self-review, and closure | Completed | Proved `semidx-mcp` stdio end-to-end on a temporary 6-unit Mix project compiled and tested with `Elixir 1.19.5` (`ExUnit.run()` `1 test, 0 failures`, zero warnings; `18` definitions, `69` facts, `4` unresolved, `0` approximate, `0` `unsupported_construct`, `semidx_preflight_out_of_date` fail-closed on edit, `semidx_sync` `changed: 1, invalidated: 3, entity_ids_preserved: true`); aligned `docs/spec/capability_matrix.md`, `SPEC.md`, `GLOSSARY.md`, `MEMORY.md`, `docs/followups/025_elixir_remaining_macro_and_protocol_surface.md`, and `docs/followups/README.md`; completed findings-first self-review and passed `zig build preview-gate` and repository closure guards. |

## Plan Readiness Gate

Applied on 2026-11-30 before Stage 1. ADR 020 is accepted and indexed in
`docs/adr/README.md`. All language rules (`ExUnit` exports and compiled test
atoms, leading-underscore exclusion on open imports, `Kernel` and local import
collisions, macro captures, `defguard` defaults, `defstruct`/`defexception`, and
`defprotocol`/`defimpl`) were verified live against local Elixir 1.19.5 (OTP
28). Local Zig is `0.16.0`. No hard fail.

## Review And Test-Caught Findings

1. **Parenthesized anonymous division capture (`&((&1 + local_fn(x)) / 2)`) AST shape (Fixed in `4df0108`):**
   - `tree-sitter-elixir`'s `_capture_expression` rule attaches the `"operand"` field to the unnamed `"("` token before the inner expression. Fixed with `unaryOperand(node)` selecting the named operand child and restricting `parseCaptureRef` left targets to `identifier`, `operator_identifier`, or zero-arg `dot` `call`.
2. **Remote capture `&Mod.fun/n` inside `collectInClauseDirectives` (Fixed in `4df0108`):**
   - A remote capture `&User.label/1` contains a 0-argument `dot` `call` (`User.label`) under `/`, which `collectInClauseDirectives` initially treated as a 0-arity macro invocation when `User` was `require`d, tainting aliases after the capture. Fixed by skipping `parseCaptureRef` subtrees in both `scanInClauseDirectivesPassA` and `collectInClauseDirectives`.
3. **Top-level alias scope after uncovered `defimpl ..., for: [...]` (Fixed in `4df0108`):**
   - Added `"defprotocol"` and `"defimpl"` to `mayTaintTopLevelAlias`'s non-tainting container list so an uncovered multi-target `defimpl` does not withdraw top-level alias scope for subsequent containers.
4. **Stage 3 findings-first self-review (`Accepted — 0 open defects`):**
   - Checked semantic identity, resolution provenance (`0` approximate assertions, `semantic_contract_version: null`), incremental `Upkeep` reader hints (`(module, callable)` and `(module, "")`) and aspect hashing (`defmodule`, `defprotocol`, `has_struct`, `exports_closed`), Mix visibility boundaries (`test -> main`, never `main -> test` or `.exs` as cross-unit provider), `CORE.md` alignment (`REFERENCES` already accepted; `module` and `IMPORTS` untouched), and `GLOSSARY.md` (`clause run` updated to include `defguard`/`defguardp`).

## Verification Evidence

- `./scripts/check-zig-version.sh` -> `OK: Zig 0.16.0`
- `zig fmt --check build.zig src tests` -> exit `0`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` -> `6/6` steps succeeded (`113/114` passed, `1` external-scale release-only test skipped)
- `zig build test --summary all` -> `22/22` steps succeeded (`404/406` passed, `2` skipped)
- `zig build test-mcp --summary all` -> `11/11` steps succeeded (`85/86` passed, `1` skipped)
- End-to-end `Elixir 1.19.5` + `semidx-mcp` stdio verification on temporary Mix project (cleaned up after run): `elixirc --warnings-as-errors` clean, `ExUnit.run()` `1 test, 0 failures`, exact cross-unit incoming `CALLS`/`REFERENCES` across open `import`, `&Serializable.encode/1`, `Serializable.encode(u)`, `%User{}`, inline `defimpl`, and `ExUnit` `test` callers, plus `semidx_preflight_out_of_date` and `semidx_sync` incremental invalidation (`entity_ids_preserved: true`).
- `zig build preview-gate --summary all` -> `19/19` steps succeeded (`7/7` tests passed across `repository-copy`, `fixture`, and `sync-trust` profiles)
- `./scripts/check-plan-status.sh`, `./scripts/check-register-status.sh`, `./scripts/check-readme-stewardship.sh --all` -> all exit `0` (`Plan status drift: none`, `Register drift: none`)
- Line budgets: `wc -l RULES.md MEMORY.md` -> `RULES.md` `171` lines (`<= 200`), `MEMORY.md` `345` lines (`< 350`).

## Skipped Checks And Residual Risk

- **Skipped checks:** Only the release-mode external-scale query work-bound test (`zig build test-core -Doptimize=ReleaseFast`) and optional external Jev runtime smoke, neither of which exercises the Elixir frontend.
- **Residual risk:** Third-party `use` macros (`Phoenix.*`, `Ecto.*`, `Plug.*`), `import Kernel, except: [...]`, `Record.defrecord`/`defrecordp`, multi-target `defimpl ..., for: [...]`, static guessing of runtime `defimpl` dispatch on `Proto.fun(x)`, behaviours, templates (`.eex`/`.heex`), and cross-umbrella `mix.exs` dependency resolution remain outside coverage and are tracked in [Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md).
