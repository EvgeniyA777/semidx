---
title: "Elixir remaining macro, framework, template, and build-descriptor coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-01"
---

# Elixir Remaining Macro, Framework, Template, And Build-Descriptor Coverage

## Classification

`coverage_gap`

## Source

Split from completed
[Follow-up 023](023_elixir_cross_unit_and_macro_surface.md) after
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md) and the
[Plan 022 progress log](../reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md);
narrowed after
[ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md)
([Plan 023 log](../reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md))
and
[ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)
([Plan 024 log](../reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md)).

## Current Behavior

After [Plan 022](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md),
[Plan 023](../plans/023_elixir_exunit_open_imports_captures_and_protocols.md),
and
[Plan 024](../plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md),
the Elixir frontend covers standard Elixir and OTP libraries (`defmodule`,
`defprotocol` with signatures, single-target/inline/multi-target `defimpl`,
`@behaviour` `REFERENCES`, `def`/`defp`/`defmacro`/`defmacrop`/`defguard`/
`defguardp`, `defdelegate`, `defstruct`/`defexception` + `%Struct{}`
`REFERENCES`, `&fun/n` / `&Mod.fun/n` `REFERENCES`, `ExUnit.Case` `test`/
`setup`/`setup_all` + `ExUnit.Assertions`, `import Kernel, except: [...]`, and
closed open/filtered/`only:` `import` plus alias/`__MODULE__` remote calls
across visible `.ex` units). The following areas remain outside coverage:

- **Framework and custom `use` directives:** `Phoenix.*`, `Ecto.*` (including
  `Ecto.Schema` `schema`/`field`/`has_many`), `Plug.*`, `TypedStruct`, and
  project-local wrapper `__using__/1` macros (such as `use MyAppWeb, :live_view`
  or `:controller`) withdraw `Kernel` meaning for the enclosing module.
- **Unindexed/open imports and `import Kernel, only:`:** Open `import Mod` when
  `Mod` is unindexed (such as external `deps/` packages) or has
  `elixir.exports = "open"` keeps affected unqualified calls unresolved;
  `import Kernel, only: [...]` and `import Kernel, except:` of structural macros
  withdraw `Kernel` meaning.
- **Erlang-interop and metaprogramming declarations:** `Record.defrecord`/
  `defrecordp`, `defoverridable`, and `@callback`/`@macrocallback` definitions
  remain unsupported or unrecorded.
- **Runtime protocol dispatch:** `Proto.fun(x)` resolves strictly to the
  `defprotocol` signature without guessing which `defimpl` executes at runtime.
- **Templates:** `.eex`, `.heex`, and `.leex` templates (and `~H"""..."""`
  sigil component references `<.button>` / `<MyComp.card>`) are not source units
  and require a dedicated tree-sitter grammar plus module/component binding.
- **Cross-umbrella `mix.exs` dependencies:** Sibling `apps/<app>` visibility
  does not read `in_umbrella: true` declarations from `apps/*/mix.exs`.

## Deferral Reason

- Framework `use` and project-local `MyAppWeb` `__using__/1` require either
  curated framework tables (with version-drift risk) or bounded static `quote`
  inspection with `Upkeep` invalidation across every module using the wrapper.
- Cross-umbrella `in_umbrella: true` requires fail-closed `mix.exs` parsing
  without executing Elixir code plus application-wide `Upkeep` invalidation on
  `mix.exs` edits.
- `.eex`/`.heex` templates require a separate tree-sitter grammar in `build.zig`
  and `scripts/setup-tree-sitter-grammars.sh`, a new source-unit type, and
  template-to-component linkage.
- Guessing runtime `defimpl` dispatch on dynamic `Proto.fun(x)` violates
  `ARCHITECTURE_CONSTITUTION.md` §3 without sound type inference.
- `Record`, `defoverridable`, `@callback` entities, and `import Kernel, only:`
  were deferred by operator scope choice after standard Elixir/OTP coverage was
  completed in Plan 024.

## Acceptance Direction

A future ADR and plan may admit one or more of these slices under compiler-tested
rules:

- curated framework `use` allowlists (`Ecto.Schema`, `Plug.Router`, `Phoenix.*`)
  and/or bounded static project-local `__using__/1` inspection (e.g.
  `use MyAppWeb, :controller`) where `Kernel` preservation is provable;
- `mix.exs` `in_umbrella: true` dependency visibility across `apps/<app>` with
  `Upkeep` invalidation on `mix.exs` changes;
- `.heex`/`.eex` template grammar integration and functional-component
  `REFERENCES`; or
- `Record.defrecord`/`defrecordp`, `defoverridable`, or `@callback` definition
  entities if real-repository demand justifies them.

## Required Tests

- Positive and negative `Elixir 1.20.5`-verified twins (re-checking the latest
  upstream release at `https://github.com/elixir-lang/elixir/releases` via
  `./scripts/check-elixir-release.sh --latest` before promoting to a plan) for
  any newly admitted `use`, `mix.exs` umbrella, template, or `Record` rule.
- Proof that unknown third-party `use` macros still fail closed rather than
  emitting guessed `CALLS` facts.
- Incremental `Upkeep` tests when a `__using__/1` provider, umbrella `mix.exs`,
  or component module changes.
