---
title: "Elixir ExUnit test entities, closed open-imports, captures, structs, guards, and protocols progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-11-30"
---

# 023: Elixir ExUnit Test Entities, Closed Open-Imports, Captures, Structs, Guards, And Protocols Progress

Companion log for
[docs/plans/023_elixir_exunit_open_imports_captures_and_protocols.md](../plans/023_elixir_exunit_open_imports_captures_and_protocols.md),
implementing
[ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md).

## Current Status

Plan 023 is `in_progress` (Stages 1 and 2 completed; starting Stage 3).

## Stage Log

| Stage | Status | Outcome |
| --- | --- | --- |
| Stage 1: `ExUnit.Case` test/callback entities and closed open/filtered `import` | Completed | Added `ExUnit.Case` `test`, `setup`, and `setup_all` definition entities (`role = "test"` / `"callback"`) at module level and inside isolated plain-string `describe` blocks (including callback-list `:atom` and `{Mod, :atom}` forms); wired pinned Elixir 1.19.5 `ExUnit.{Assertions, Callbacks, Case, DocTest}` exports (`assert`/`refute`/`catch_*` expression walking and `assert_receive*`/`refute_receive*` pattern exclusion); replaced coarse `open_import` with structured `ModuleImport` modes (`only_list`, `all`, `only_functions`, `only_macros`, `only_sigils`, optional `except:`), leading-underscore exclusion, full `Kernel` (`85` functions + `76` macros) and local-function collision checks, and `Upkeep` reader hints (`(module, callable)` + `(module, "")`). Verified `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`113/114`), and `zig build test --summary all` (`401/403`). |
| Stage 2: Function captures, guards, structs/exceptions, and protocols | Completed | Added `&fun/arity` and `&Mod.fun/arity` (`&__MODULE__.fun/arity`, operator captures, parenthesized anonymous captures) `REFERENCES` resolution with `require` checks on remote macros/guards; added `defguard`/`defguardp` (`role = "macro"`, expansion-free lexical scope); added `defstruct`/`defexception` (`role = "struct"`, `elixir.struct = "true"`, injected `exception/1` and `message/1` arity withholding when not explicitly defined) and `%Struct{}` `REFERENCES` targeting covered struct `defmodule`s; added `defprotocol` (`role = "defprotocol"` + bodyless `def` signatures + `impl_for`/`impl_for!` arity withholding) and single-target/inline `defimpl` (`role = "defimpl"` + `REFERENCES` to `defprotocol` and non-builtin `defmodule`, keeping multi-target `for: [...]` `unsupported_construct`), plus cross-unit `Upkeep` aspects and module reader hints. Verified `zig fmt --check build.zig src tests`, `zig build test-core -Dgrammars-dir=/nonexistent --summary all` (`113/114`), `zig build test --summary all` (`404/406`), and `zig build test-mcp --summary all`. |
| Stage 3: End-to-end proof, documentation alignment, self-review, and closure | In progress | Running end-to-end `semidx-mcp` + Elixir 1.19.5 Mix verification, aligning canonical documentation, and running closure gates. |

## Plan Readiness Gate

Applied on 2026-11-30 before Stage 1. ADR 020 is accepted and indexed in
`docs/adr/README.md`. All language rules (`ExUnit` exports and compiled test
atoms, leading-underscore exclusion on open imports, `Kernel` and local import
collisions, macro captures, `defguard` defaults, `defstruct`/`defexception`, and
`defprotocol`/`defimpl`) were verified live against local Elixir 1.19.5 (OTP
28). Local Zig is `0.16.0`. No hard fail.
