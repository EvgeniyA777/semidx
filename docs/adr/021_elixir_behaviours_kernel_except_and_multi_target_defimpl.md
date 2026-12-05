---
title: "Allow Elixir @behaviour references, import Kernel except:, and multi-target defimpl"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-01"
---

# ADR 021: Allow Elixir `@behaviour` References, `import Kernel, except:`, And Multi-Target `defimpl`

## Context

[ADR 016](016_add_minimal_elixir_frontend.md),
[ADR 019](019_elixir_cross_unit_calls_and_module_narrowings.md), and
[ADR 020](020_elixir_exunit_open_imports_captures_and_protocols.md) brought the
Elixir frontend to broad standard-Elixir and OTP coverage. Three compact
standard-Elixir constructs tracked in
[Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md)
remain outside that slice while fitting cleanly onto the existing
`definition`, `DEFINES`, `CALLS`, and `REFERENCES` shared-core model
([CORE.md](../../CORE.md)) and `Upkeep` projection:

1. **`@behaviour Target` references:** Elixir/OTP libraries declare explicit
   `@behaviour MyApp.Adapter` (and `@behaviour :gen_server` / `GenServer`)
   attributes, which currently emit `module_attribute` unsupported diagnostics
   and leave behaviour-to-implementer navigation empty.
2. **`import Kernel, except: [...]`:** Modules that override or import names
   colliding with `Kernel` (such as `length/1`, `to_string/1`, or custom
   operators) use `import Kernel, except: [...]`, which currently withdraws
   `Kernel` meaning across the entire module.
3. **Multi-target `defimpl Proto, for: [TypeA, TypeB]`:** Protocol
   implementations shared across several types currently fall through as
   `unsupported_construct`, leaving their `REFERENCES` and `CALLS` unrecorded.

The operator authorized this focused polish slice while keeping framework `use`
(`Phoenix.*`, `Ecto.*`, `Plug.*`, custom `__using__/1`), `Record`, runtime
protocol dispatch, templates (`.eex`/`.heex`), and cross-umbrella `mix.exs`
dependency reading recorded in Follow-up 025. Every rule below was verified
live against local Elixir 1.19.5 (OTP 28).

## Applicable Constitutional Clauses

- **§1 Semantic Graph Is The Product** and **§3 Exact, Unresolved, And
  Approximate Knowledge Stay Distinct:** `@behaviour` emits exact `REFERENCES`
  facts only to a unique visible `defmodule` or `defprotocol` (and unresolved
  `REFERENCES` with structured designators otherwise); `import Kernel, except:`
  withdraws `Kernel` meaning immediately whenever any structural definition or
  container macro is excluded; zero approximate assertions are introduced.
- **§2 Nodes Are Entities, Not Chunks** and **§4 Semantic Identity Survives
  Edits:** multi-target `defimpl Proto, for: [A, B]` emits one `defimpl` entity
  per target (`Proto.A`, `Proto.B`), matching the BEAM modules Elixir compiles,
  so reordering or appending targets preserves existing `defimpl` and member
  identities.
- **§5 Incrementality Is Core:** `@behaviour` targets and every target in
  multi-target `defimpl` register `(module, "")` reader hints in `Upkeep` and
  `DraftDependency` on resolved cross-unit providers.
- **§6 Language Frontends Preserve Meaning:** reuses accepted shared-core
  `definition`, `DEFINES`, `CALLS`, and `REFERENCES` kinds; no shared-core
  `module` or `IMPORTS` is admitted.
- **§7 Consumers Do Not Define The Model** and **§8 Local Operation Is
  Required:** local tree-sitter C parsing and in-memory graph projection only.

## Decision

Extend `frontend.elixir` (pinned to **Elixir 1.19.5**) with three exact rules:

### 1. `@behaviour Target` `REFERENCES`

Directly inside a covered `defmodule` or `defimpl` `do` block whose `Kernel`
meaning stays established:

- `@behaviour Target` (a `@` unary attribute whose operand is a 1-argument
  `behaviour` call with no `do` block) is consumed without an
  `unsupported_construct` diagnostic and emits a `REFERENCES` claim from the
  enclosing container entity:
  - When `Target` resolves through lexical `LexScope.resolveModuleNode` (aliases,
    `__MODULE__`, `__MODULE__.Sub`) to a non-`Kernel` canonical module name:
    - Resolves to the unique visible `defmodule` or `defprotocol` in the unit or
      in a visible `.ex` unit within Mix `main`/`test` and umbrella boundaries
      (verified on Elixir 1.19.5: `defprotocol` exports `behaviour_info/1` and
      is a valid behaviour target; `defimpl` is rejected). Cross-unit targets
      declare `DraftDependency` and register `(module, "")` reader hints in
      `referencedPairs`.
    - Ambiguous, out-of-scope, wrong-container (`defimpl`), or unindexed targets
      (including standard-library behaviours like `GenServer` or `Access`) emit
      an `unresolved` `REFERENCES` with the structured module designator.
  - Plain Erlang atoms (such as `@behaviour :gen_server`) and dynamic/unresolvable
    expressions emit an `unresolved` `REFERENCES` (`designator.name` = atom name
    or empty string for expressions).

### 2. `import Kernel, except: [...]` And Sequential `except:` Accumulation

- **Covered `import Kernel, except: [...]`:** At top level or directly inside a
  covered container `do` block, `import Kernel, except: [name: arity, ...]`
  (including `Elixir.Kernel` and optional `warn: true | false`, with no `only:`)
  is accepted when the target module is established as `"Kernel"`:
  - If any `(name, arity)` in `except:` is a structural `Kernel` macro relied on
    by the frontend (`def/1,2`, `defp/1,2`, `defmacro/1,2`, `defmacrop/1,2`,
    `defguard/1`, `defguardp/1`, `defdelegate/2`, `defstruct/1`,
    `defexception/1`, `defmodule/2`, `defprotocol/2`, `defimpl/2,3`,
    `defoverridable/1`, `use/1,2`, `@/1`), `Kernel` meaning is withdrawn
    (`untrusted_form = "import Kernel, except:"`).
  - Otherwise, `Kernel` meaning stays established, the excluded pairs are
    accumulated into `LexScope.kernel_except` (verified on Elixir 1.19.5:
    multiple `import Kernel, except:` directives accumulate rather than replace),
    and bare `import Kernel` (or `import Kernel, warn: ...`) clears
    `kernel_except`.
  - Any `import Kernel, only: [...]`, non-literal options, or options on a
    module that merely *may* denote `Kernel` still withdraws `Kernel` meaning.
- **Effects of `LexScope.kernel_except`:**
  - Excluded `(name, arity)` pairs are no longer treated as active `Kernel`
    exports, so an imported callable of the same `(name, arity)` (e.g.
    `import Helpers` providing `length/1` or `to_string/1`) resolves cleanly
    without a `Kernel` collision.
  - Rule 4 (`allowsRule4WithState` and `allowsRule4ForPairScan`) and
    expansion-free `Kernel` checks return `false` for excluded `(name, arity)`
    pairs (disabling Rule 4 walking on excluded operators/macros such as `|>/2`,
    `if/2`, `unless/2`, `+/2`, `==/2`, `in/2`, `not/1`, and preventing isolated
    `if`/`unless` module regions when `if/2` or `unless/2` is excluded).
  - When `|>/2` is excluded, `collectInClauseDirectives` treats `|>` as
    potentially directive-expanding rather than assuming `Kernel.|>/2`.
- **Non-`Kernel` `except:` accumulation (Elixir 1.19.5 verified):** A subsequent
  `import Mod, except: [...]` (without `only:`) refines an already-active
  `import Mod` entry by excluding the additional `(name, arity)` pairs rather
  than resetting earlier exclusions or `:functions`/`:macros`/`:sigils` filters;
  bare `import Mod` or `import Mod, only: ...` replaces the prior entry.

### 3. Multi-Target `defimpl Proto, for: [TypeA, TypeB]`

- At top level or directly inside a covered `defmodule`, `defimpl Proto, for:
  [T1, T2, ...] do ... end` (and keyword `do:` form) is covered when:
  - the `for:` list contains at least one element (`for: []` stays
    `unsupported_construct`);
  - every element is a static module reference (`alias`, `__MODULE__`, or
    `__MODULE__.Sub`); and
  - no two elements in the list share the same normalized written target name
    or establish the same canonical target name in scope (duplicate targets in
    one list stay `unsupported_construct`).
- Each element `Ti` emits one `defimpl` container entity (`role = "defimpl"`,
  `name = "<written_proto>.<written_ti>"`, `elixir.module =
  "<canonical_proto>.<canonical_ti>"`), matching the separate BEAM modules
  Elixir compiles (`Proto.T1`, `Proto.T2`, never double-prefixed by an
  enclosing `defmodule`).
- Each emitted `defimpl` carries its own `REFERENCES` to `Proto` and `Ti`
  (skipping the 12 built-in BEAM protocol types for `Ti`), its own `DEFINES`
  member callables (`def`, `defp`, `defmacro`, `defmacrop`, `defguard`,
  `defguardp`, `defdelegate`), and its own `enclosing_module =
  "<canonical_proto>.<canonical_ti>"` so `__MODULE__` inside the body resolves
  within each implementation.

## Section 11 Architectural Decision Test

1. **Does it keep the semantic graph as the source of truth?**
   Yes. `@behaviour` and multi-target `defimpl` emit reconciled graph entities
   and `REFERENCES`/`CALLS` facts with explicit provenance.
2. **Does it keep nodes as semantic entities rather than retrieval chunks?**
   Yes. Each target in `defimpl Proto, for: [A, B]` corresponds 1:1 to a
   compiler-generated BEAM module (`Proto.A`, `Proto.B`).
3. **Does it keep facts, unresolved assertions, and approximate assertions
   distinct and attributable?**
   Yes. Unindexed/ambiguous/out-of-scope/Erlang `@behaviour` targets stay
   unresolved; structural `import Kernel, except:` withdraws `Kernel` meaning;
   zero approximate assertions are emitted.
4. **Does it preserve stable semantic identity across edits?**
   Yes. Each multi-target `defimpl` entity is keyed by `"<proto>.<target>"`, so
   adding or reordering targets preserves entity IDs for unchanged targets and
   their members.
5. **Does it preserve incremental maintenance and consistent observation?**
   Yes. `@behaviour` and every target in multi-target `defimpl` emit `(module,
   "")` reader hints in `referencedPairs` and declare `DraftDependency` on
   cross-unit providers.
6. **Does it preserve language-specific meaning while contributing to the common
   core?**
   Yes. Reuses accepted `definition`, `DEFINES`, `CALLS`, and `REFERENCES`;
   shared-core `module` and `IMPORTS` remain unadmitted.
7. **Does it keep consumers, projections, and protocols from defining the
   model?**
   Yes. No consumer or MCP tool schema changes are required.
8. **Does it preserve local operation without mandatory source-data
   transmission?**
   Yes. Parsing and resolution remain 100% local and network-free.

## Consequences

- `semidx_references` on a behaviour module now returns incoming `REFERENCES`
  from every covered implementing module across the unit and visible `.ex` Mix
  units.
- Modules using `import Kernel, except: [length: 1, ...]` retain full coverage
  and resolve overridden local or imported names cleanly without false `Kernel`
  collisions or unsafe Rule 4 walking on excluded macros/operators.
- Multi-target `defimpl Proto, for: [A, B]` modules are fully indexed with
  per-target `defimpl` entities, `REFERENCES`, and member `CALLS`, while empty
  or duplicate target lists still fail closed as `unsupported_construct`.

## Verification

- Frontend unit/integration tests in `src/frontends/root.zig` covering
  `@behaviour` (alias, `defmodule`, `defprotocol`, `defimpl` rejection,
  unindexed/Erlang atom, dynamic), `import Kernel, except:` (accumulating
  exclusions, bare `import Kernel` reset, imported & capture resolution without
  `Kernel` collision, Rule 4 disabling on excluded `|>`/`if`/`+`, structural
  exclusion withdrawal, and non-`Kernel` `except:` accumulation), and
  multi-target `defimpl` (`for: [A, B, Atom]`, nested inside `defmodule`,
  `__MODULE__` inside body, identity preservation on list edit/reorder, and
  empty/duplicate/dynamic `for:` rejection).
- Cross-unit and `Upkeep` invalidation tests in `tests/vertical_slice_test.zig`
  for `@behaviour` and multi-target `defimpl` across `.ex` units and Mix
  visibility boundaries.
- Full verification lane (`zig build test-core -Dgrammars-dir=/nonexistent`,
  `zig build test`, `zig build test-mcp`, `zig build preview-gate`, and
  repository status guards).
