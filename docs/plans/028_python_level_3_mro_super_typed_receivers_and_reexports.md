---
title: "Plan 028: Python Level 3 — C3 MRO, super(), Typed Receivers, Re-exports, and Stdlib Decorators"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-04"
---

# Plan 028: Python Level 3 — C3 MRO, `super()`, Typed Receivers, Re-exports, and Stdlib Decorators

[Progress log](../reports/028_python_level_3_mro_super_typed_receivers_and_reexports_progress.md)

Implements [ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md).

## Stage 1 — C3 MRO Projection (`python_hierarchy.zig`) & `__init__.py` Re-exports

- Add `src/frontends/python_hierarchy.zig`:
  - Read class definitions, `python.bases_closed`, base-class `REFERENCES`, and
    direct `method` definitions (with `python.method_kind`) from the graph.
  - Compute C3 linearization across local and cross-unit classes, reporting
    closed MROs vs open/cyclic/inconsistent reasons.
- Extend `src/frontends/python_modules.zig`:
  - Track explicit re-exports (`from .sub import Foo [as Bar]`) and static
    `__all__` (plus dynamic-`__all__` open flag) per module.
  - Resolve transitive re-exports with cycle detection and include class method
    / base-class / re-export changes in `Aspect` for `Upkeep`.

## Stage 2 — MRO / `super()`, Typed Receivers, Type `REFERENCES`, and Stdlib Decorators

- Extend `src/frontends/python.zig`:
  - Emit `python.bases_closed` on classes and `python.method_kind` on methods;
    allow stdlib decorators (`@property`, `@abstractmethod`, `@cache`/`@lru_cache`,
    `@override`, `@dataclass`) when unshadowed.
  - Resolve `self.m()`, `cls.m()`, `ClassName.m()`, `super().m()`, and
    `super(Cls, self).m()` through C3 MRO (both same-unit and cross-unit).
  - Emit `REFERENCES` for parameter, return, variable, and class-attribute type
    annotations (unwrapping `Optional[T]` / `T | None`).
  - Resolve `p.m()`, `x.m()`, and `self.attr.m()` for uniquely typed, non-rebound
    receivers.

## Stage 3 — Verification, Documentation, and Checkpoint Commit

- Add tests for C3 diamond MRO, `super()`, cross-unit inheritance + `Upkeep`
  invalidation, typed receivers (`p: Cls`, `x = Cls()`, `self.attr`),
  `Optional[T]` / `T | None` `REFERENCES`, `__init__.py` re-exports + static/dynamic
  `__all__`, and stdlib decorators.
- Verify C3 MRO cases against live `python3`.
- Update `docs/spec/capability_matrix.md` and `MEMORY.md`.
- Run `zig build test` and commit Level 3.
