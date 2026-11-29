---
title: "Elixir cross-unit, alias, import, and macro-expansion coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
---

# Elixir Cross-Unit, Alias, Import, And Macro-Expansion Coverage

## Classification

`coverage_gap`

## Source

Left out on purpose by [ADR 016](../adr/016_add_minimal_elixir_frontend.md),
the operator's choice of a minimal first Elixir slice, and recorded as residual
risk in the
[Plan 019 progress log](../reports/019_minimal_elixir_frontend_progress.md).

## Current Behavior

The Elixir frontend resolves only same-module local calls in established code
positions of modules whose `Kernel` meaning is established. Honest but
incomplete:

- Any module containing `use` (every `GenServer`, `Supervisor`, `Application`,
  `ExUnit.Case`, and Phoenix module) withholds subsequent declarations, records zero `CALLS`, and emits
  one `unsupported_construct` diagnostic, because `use` invokes an external
  macro that may alter `Kernel`, imports, or definitions.
- Every remote call `Alias.fun(...)` stays unresolved with `qualifier = Alias`
  even when the repository indexes a module defining `Alias` (or the target of
  an `alias Foo.Bar` directive), so `semidx_references` lists no cross-module
  or cross-unit callers.
- Imported calls (`import Helper, only: [f: 1]`), `defdelegate`, `defguard`,
  `defstruct`, `defprotocol`, and `defimpl` are unsupported or unresolved.
- Function captures (`&foo/1`, `&Mod.foo/1`) emit no `REFERENCES`.

## Deferral Reason

Resolving remote calls across modules and units needs a repository-level Elixir
module index, alias-resolution scoping, and unit-to-unit dependency
declarations (keeping cross-unit facts invalidated when a provider changes or
moves, as Java and Zig do), without prematurely admitting shared-core `module`
or `IMPORTS`. Admitting calls inside modules with `use` requires an explicit,
versioned rule for what a `use` target can and cannot rewrite, rather than
assuming arbitrary macros preserve `Kernel`.

## Acceptance Direction

A future ADR and plan may admit, each under exact evidence:

- cross-unit remote calls `Mod.fun(args)` where `Mod` resolves through an
  explicit module-name and `alias` scoping rule to exactly one indexed Elixir
  module exporting one non-split public run covering the arity, with a provider
  dependency;
- explicit `import Mod, only: [fun: arity]` resolution under the same provider
  dependency boundary;
- `defdelegate` definitions and targets; and
- a narrowly scoped, verified policy for standard OTP/ExUnit `use` forms or
  compile-time-attested macro boundaries that preserves the exactness contract
  of ADR 016.

## Required Tests

- Cross-unit remote calls resolve only when one indexed module matches the
  resolved alias and arity, declare a provider dependency, and invalidate on
  provider edits or renames.
- Duplicate module names across units, unresolved aliases, private `defp`
  targets, and macro targets stay unresolved with their own reasons.
- Any relaxation of the `use` guard proves that arbitrary unknown macros still
  withhold facts rather than fabricating calls.
