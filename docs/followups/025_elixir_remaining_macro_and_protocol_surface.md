---
title: "Elixir remaining macro, protocol, and build-descriptor coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-30"
---

# Elixir Remaining Macro, Protocol, And Build-Descriptor Coverage

## Classification

`coverage_gap`

## Source

Split from completed
[Follow-up 023](023_elixir_cross_unit_and_macro_surface.md) after
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md) and the
[Plan 022 progress log](../reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md).

## Current Behavior

After [Plan 022](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md),
the Elixir frontend resolves local calls, `import ..., only:` calls,
`defdelegate` targets, and alias/`__MODULE__` remote calls within and across
visible `.ex` units, including modules that `use` `GenServer`, `Supervisor`,
`Application`, `Agent`, `Task`, or `ExUnit.Case`. The following areas remain
outside coverage:

- Third-party or custom `use` directives (`Phoenix.*`, `Ecto.*`, `Plug.*`,
  `TypedStruct`, project `__using__/1` macros) withdraw `Kernel` meaning for the
  enclosing module.
- Open `import Mod` (without `only: [...]`) and `import Kernel, except: [...]`
  do not resolve imported targets; `Record.defrecord`/`defrecordp` and
  `defguard`/`defguardp` are unsupported.
- `ExUnit.Case` `test`, `setup`, and `setup_all` macro bodies are not walked as
  caller entities (only `def`/`defp` helpers inside `ExUnit.Case` modules emit
  outgoing `CALLS`).
- `defprotocol`, `defimpl`, `defstruct`, `defexception`, behaviours, callbacks,
  function captures (`&foo/1`, `&Mod.foo/1`), templates (`.eex`, `.heex`,
  `.leex`), and cross-umbrella `in_umbrella: true` dependencies in `mix.exs`
  are unsupported or unrecorded.

## Deferral Reason

Arbitrary `__using__/1` macros can redefine `def` or inject `@before_compile`
callbacks without local syntactic evidence; resolving open `import Mod` across
units requires exported-callable set closure and conflict checking across all
open-imported modules; protocols and structs need type/dispatch modeling; and
cross-umbrella visibility requires reading `mix.exs` dependency declarations.
`Record` and `import Kernel, except:` were explicitly left out of Plan 022 by
operator scope choice.

## Acceptance Direction

A future ADR and plan may admit one or more of these slices under compiler-tested
rules:

- open `import Mod` resolution when every open-imported module in scope is an
  indexed `.ex` unit with `elixir.exports = "closed"` and zero `(name, arity)`
  overlap;
- `ExUnit.Case` `test` block entities or enclosing-module call attribution;
- `defprotocol`/`defimpl` definitions and static protocol dispatch boundaries;
- `defstruct`/`defexception` definitions and `&foo/arity` `REFERENCES`; or
- `mix.exs` `in_umbrella: true` dependency visibility across `apps/<app>`.

## Required Tests

- Positive and negative `Elixir 1.19.5`-verified twins for any newly admitted
  macro, protocol, open-import, or umbrella dependency rule.
- Proof that unknown third-party `use` macros still fail closed rather than
  emitting guessed `CALLS` facts.
- Incremental `Upkeep` tests when an open-imported or umbrella provider adds,
  removes, or duplicates an exported callable.
