---
title: "Elixir remaining macro, protocol, and build-descriptor coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-01"
---

# Elixir Remaining Macro, Protocol, And Build-Descriptor Coverage

## Classification

`coverage_gap`

## Source

Split from completed
[Follow-up 023](023_elixir_cross_unit_and_macro_surface.md) after
[ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md) and the
[Plan 022 progress log](../reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md);
narrowed after
[ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md) and
the
[Plan 023 progress log](../reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md).

## Current Behavior

After [Plan 022](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md)
and [Plan 023](../plans/023_elixir_exunit_open_imports_captures_and_protocols.md),
the Elixir frontend covers `defmodule`, `defprotocol` (with bodyless `def`
signatures), single-target and inline `defimpl` (`REFERENCES` to protocol and
target module), `def`/`defp`/`defmacro`/`defmacrop`/`defguard`/`defguardp`,
`defdelegate`, `defstruct`/`defexception` + `%Struct{}` `REFERENCES`, `&fun/n` /
`&Mod.fun/n` `REFERENCES`, `ExUnit.Case` `test`/`setup`/`setup_all` entities +
`ExUnit.Assertions` expression walking, and closed open/filtered/`only:` `import`
plus alias/`__MODULE__` remote calls across visible `.ex` units. The following
areas remain outside coverage:

- Third-party or custom `use` directives (`Phoenix.*`, `Ecto.*`, `Plug.*`,
  `TypedStruct`, project `__using__/1` macros) withdraw `Kernel` meaning for the
  enclosing module.
- Open `import Mod` when `Mod` is unindexed (such as external `deps/` packages)
  or has `elixir.exports = "open"`, plus `import Kernel, except: [...]`, keep
  affected unqualified calls unresolved or withdraw `Kernel` meaning.
- `Record.defrecord`/`defrecordp` and `defoverridable` are unsupported.
- Multi-target list `defimpl Proto, for: [TypeA, TypeB]` stays
  `unsupported_construct`, and `Proto.fun(x)` resolves strictly to the
  `defprotocol` signature without guessing which `defimpl` executes at runtime.
- Behaviours/callbacks as graph relationships, templates (`.eex`, `.heex`,
  `.leex`), and cross-umbrella `in_umbrella: true` dependencies in `mix.exs`
  remain unsupported or unrecorded.

## Deferral Reason

Arbitrary `__using__/1` macros can redefine `def` or inject `@before_compile`
callbacks without local syntactic evidence; multi-target `defimpl ..., for:
[...]` expands one source clause into multiple BEAM modules; runtime protocol
dispatch depends on dynamic value types; and cross-umbrella visibility requires
reading `mix.exs` dependency declarations. Third-party `use`, `Record`, `import
Kernel, except:`, and cross-umbrella `mix.exs` were explicitly kept out of Plan
023 by operator scope choice.

## Acceptance Direction

A future ADR and plan may admit one or more of these slices under compiler-tested
rules:

- curated framework `use` allowlists or project-local `__using__/1` inspection
  where `Kernel` preservation is provable;
- `import Kernel, except: [...]` tracking against the pinned `Kernel` table;
- multi-target `defimpl` representation or behaviour `@behaviour` `REFERENCES`;
  or
- `mix.exs` `in_umbrella: true` dependency visibility across `apps/<app>`.

## Required Tests

- Positive and negative `Elixir 1.19.5`-verified twins for any newly admitted
  `use`, `Kernel` `except:`, multi-target `defimpl`, behaviour, or umbrella
  dependency rule.
- Proof that unknown third-party `use` macros still fail closed rather than
  emitting guessed `CALLS` facts.
- Incremental `Upkeep` tests when an umbrella dependency or behaviour provider
  changes.
