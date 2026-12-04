---
title: "Plan 029: Python Level 4 — .pyi Stubs, PEP 420, TYPE_CHECKING, Generics/Protocol/TypeAlias, Decorator Refs, and Coverage"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-03"
---

# Plan 029: Python Level 4 — `.pyi` Stubs, PEP 420, `TYPE_CHECKING`, Generics/`Protocol`/`TypeAlias`, Decorator Refs, and Coverage

Implements [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md).

[Progress log](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md)

**Outcome, 2026-12-03.** Accepted at `04144eb` after ten fix cycles.
[Round 11](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-round-11-2026-12-03)
records the verification and remaining coverage limits.

## Stage 1 — `.pyi` Stub Discovery, PEP 484 Precedence, and PEP 420 Namespace Packages

- Enable `.pyi` extension in `src/source/languages.zig` and update discovery tests.
- Extend `src/frontends/python_modules.zig` with `is_stub` and independent type
  and runtime provider selection under ADR 026 decision 1.

## Stage 2 — `if TYPE_CHECKING:`, `Protocol`/`ABC`/`Generic[T]`/`TypeAlias`, and Decorator `REFERENCES`

- Extend `src/frontends/python.zig`:
  - Parse top-level `if TYPE_CHECKING:` / `if typing.TYPE_CHECKING:` imports as
    type-only bindings (included in `referencedModules`, allowed in type
    annotations/bases, blocked in runtime `CALLS` with explicit reason).
  - Recognize stdlib `Protocol`, `ABC`, `Generic[...]` base classes without
    opening MRO; unwrap generic applications `Box[int]` -> `Box`.
  - Resolve PEP 695 `type X = T` and `X: TypeAlias = T` with cycle guard.
  - Emit `REFERENCES` from decorated definitions to resolved local/imported
    decorators (`@dec`, `@mod.dec`, `@dec(...)`).

## Stage 3 — Coverage Tool, Tests, Gate, and Closure

- Add `src/python_coverage.zig` and expose it in `src/root.zig`.
- Add comprehensive Level 4 tests in `src/frontends/root.zig` and
  `src/python_coverage.zig`.
- Update `docs/spec/capability_matrix.md`, `MEMORY.md`, and close
  `docs/followups/022_python_cross_unit_and_attribute_calls.md`.
- Run `zig build test`, `zig build test-mcp`, and `zig build preview-gate`.

### Final Acceptance Boundary

Agreed on 2026-12-03 after [review round 9](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-round-9-2026-12-03).
Close the three recorded findings by enforcing the evidence required for the
covered relationships. [Constitution §3](../../ARCHITECTURE_CONSTITUTION.md#3-exact-unresolved-and-approximate-knowledge-stay-distinct)
and ADRs [025](../adr/025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved)
and [026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision)
own the fact and coverage rules.

1. **Name binding.** Publish a fact only when the identifier has a unique
   established binding in the relevant lexical or package scope. Consider
   Python's NFKC normalization and class-private mangling when deciding whether
   spellings can collide. If the frontend cannot rule out a collision among
   relevant bindings, withhold the fact. An ASCII call spelling alone is
   insufficient evidence because a parameter, module binding, or package member
   can use an equivalent non-ASCII spelling.
2. **Runtime imports.** Verify the full runtime load path before relying on a
   binding introduced by a dotted import, including `pkg.ping()` after
   `import pkg.sub`. Use `.py` evidence and source-established implicit namespace
   packages for the load path. Check the package member bindings that the alias
   or call actually traverses. For `from pkg.sub import ping`, read `ping` from
   the loaded `pkg.sub` module. Track the providers and availability changes
   that can affect each result.
3. **`Optional` annotations.** Apply the stdlib shortcut only when lexical lookup
   establishes that the wrapper comes from `typing`. Check local and enclosing
   bindings, including class-scope bindings and type parameters, for both
   `Optional[A]` and `typing.Optional[A]`. If the wrapper is shadowed or
   unresolved, withhold the type fact inferred by that shortcut.

When call evidence is insufficient, keep one `CALLS unresolved` at the written
site with its designator and reason. Keep written spellings and ranges in source
evidence. Full Unicode-aware resolution, additional annotation and import
forms, and dynamic method target inference are separate coverage work.

| Check | Expected fallback | Positive control and edit check |
| --- | --- | --- |
| Name binding | Withhold the false targets for `K` and `K` in a parameter, duplicate module definitions, and the two dotted package import forms from round 9. Recheck both spellings of the round 8 private-name shadow and the attribute receiver. | Preserve the facts for an unshadowed ASCII function and a private name with an established mangled global binding. Add and remove the competing binding. |
| Dotted import | A stub-only `pkg.sub` leaves `pkg.ping()` unresolved when the package binding depends on `import pkg.sub`. Both round 8 package member shadowing cases stay unresolved. | Add and remove the runtime provider. Check the runtime `.py` and implicit namespace paths, the explicit `from pkg.sub import ping` control, and the `.pyi` type reference. |
| Annotation scope | Withhold the shortcut's type fact when the wrapper is shadowed by a class binding or a type parameter, including a shadowed `typing` receiver. | Both unshadowed forms keep the type reference to `A`. Add and remove the shadowing binding. |
| Existing method boundary | A dynamic method call keeps its reason and written name in `unresolved_mentions`, with zero `CALLS fact` edges to methods in the control fixture. | A constructor and a proven module-qualified function still have their expected facts. |

Run the round 9 reproductions on `e60acd8` and the fix revision.
Use local CPython 3.12 and 3.14 on the focused fixtures and record the exact
versions. Compare fresh indexing and `sync` after each listed edit by source
site, resolution, and target or designator. Verify the toolchain with
`./scripts/check-zig-version.sh` before running Zig. Run
`zig fmt --check build.zig src tests` and
`zig build test test-mcp preview-gate --summary all` after the focused checks.
Update ADR 026 and the capability matrix with the verified coverage boundary
if the fix changes documented behavior.

Perform one independent acceptance review against this matrix and the existing
ADR guarantees. A failed required check or a confirmed false fact within the
agreed coverage blocks acceptance. Record the reproduction and target the
next fix at the failing rule. Record out-of-scope coverage opportunities in
the progress log and route accepted deferred work through the project
follow-up process. Once the checks pass and the in-scope blockers are closed,
record the accepted revision and total fix-cycle count in the progress log
and mark the plan and log `completed` together.
