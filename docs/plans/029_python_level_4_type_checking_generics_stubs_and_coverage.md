---
title: "Plan 029: Python Level 4 — .pyi Stubs, PEP 420, TYPE_CHECKING, Generics/Protocol/TypeAlias, Decorator Refs, and Coverage"
doc_type: "plan"
lifecycle: "active"
status: "in_progress"
agent_action: "execute_when_authorized"
updated: "2026-12-02"
---

# Plan 029: Python Level 4 — `.pyi` Stubs, PEP 420, `TYPE_CHECKING`, Generics/`Protocol`/`TypeAlias`, Decorator Refs, and Coverage

Implements [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md).

[Progress log](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md)

## Stage 1 — `.pyi` Stub Discovery, PEP 484 Precedence, and PEP 420 Namespace Packages

- Enable `.pyi` extension in `src/source/languages.zig` and update discovery tests.
- Extend `src/frontends/python_modules.zig` with `is_stub` and PEP 484 precedence
  (1 `.pyi` + 1 `.py` -> `.pyi` wins; 2+ `.pyi` or 2+ `.py` -> `.ambiguous`).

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
