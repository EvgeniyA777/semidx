---
title: "ADR 025: Python C3 MRO, super(), Typed Receivers, Re-exports, and Stdlib Decorators"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# ADR 025: Python C3 MRO, `super()`, Typed Receivers, Re-exports, and Stdlib Decorators

## Status

Accepted.

## Context

[ADR 024](024_python_cross_unit_imports_closed_classes_and_module_calls.md)
brought `frontend.python` to **Level 2**: cross-unit imports via
`python_modules`, closed-class `self.m()`/`cls.m()`/`ClassName.m()` calls,
module-level `CALLS`, and base-class `REFERENCES`.

Typical object-oriented and library Python code relies on four additional
static patterns that can be resolved without speculation under
[`ARCHITECTURE_CONSTITUTION.md`](../../ARCHITECTURE_CONSTITUTION.md) §1–§8, §11:
inherited method dispatch via C3 MRO and `super()`, explicitly typed value
receivers and type-annotation `REFERENCES`, explicit `__init__.py` re-exports
with static `__all__`, and a narrow allowlist of standard-library decorators
that preserve callable/class identity.

## Decision

Raise `frontend.python` to **Level 3** with no shared-core kind additions:

1. **C3 MRO & `super()` (`src/frontends/python_hierarchy.zig`)**:
   - Compute Python's exact C3 linearization (`merge([L(B1), ..., L(Bn), [B1, ..., Bn]])`)
     across local and indexed cross-unit classes using existing `class`
     definitions, `method` definitions, and base-class `REFERENCES` facts.
   - A class hierarchy is **closed** only when every class in the ancestor graph
     is covered, undecorated (or decorated exclusively by allowlisted stdlib
     class decorators), and has every base class resolved to a covered class
     with no cycle and a consistent C3 merge.
   - Resolve `self.m(...)`, `cls.m(...)`, `ClassName.m(...)`, `super().m(...)`,
     and `super(ClassName, self).m(...)` against the closed MRO, declaring
     `DraftDependency` edges to every ancestor provider unit so base-class
     method edits invalidate subclasses.
   - Any open, cyclic, ambiguous, or C3-inconsistent hierarchy stays
     `unresolved` with an explicit reason.

2. **Type-annotation `REFERENCES` and typed value receivers**:
   - Emit `REFERENCES` for type annotations on parameters, return types,
     variable annotations, and class attributes, unwrapping `Optional[T]` and
     `T | None` (when `Optional` is unshadowed).
   - Resolve `obj.m(...)` when `obj` is:
     - a parameter with an explicit annotation `p: Cls` that is never rebound
       in the body; or
     - a local variable bound exactly once via an explicit annotation
       `x: Cls = ...` or direct constructor call `x = Cls(...)` where `Cls`
       resolves to a covered class with a closed MRO; or
     - `self.attr` where `self` is not rebound and the enclosing class declares
       a single annotated class attribute `attr: Cls` (including `@dataclass`
       fields).
   - Rebound variables, union types with multiple classes, or open hierarchies
     remain `unresolved` with a specific reason.

3. **Explicit `__init__.py` re-exports and static `__all__`**:
   - Allow `python_modules` to follow explicit re-exports
     (`from .sub import Foo [as Bar]`) through package `__init__.py` modules
     with a visited-set cycle guard (no `import *`, no dynamic `importlib` or
     `__getattr__`).
   - Respect static `__all__ = ["Foo", ...]` / `("Foo", ...)` as an export
     filter; dynamic mutation of `__all__` (`__all__.append(...)`, `__all__ += ...`)
     marks the module's export surface open/fail-closed with an explicit reason.

4. **Expanded stdlib decorator allowlist**:
   - In addition to `@staticmethod` and `@classmethod`, allow unshadowed
     `@property`, `@abstractmethod` / `@abc.abstractmethod`,
     `@cache` / `@lru_cache` / `@functools.cache` / `@functools.lru_cache`,
     `@override` / `@typing.override`, and `@dataclass` /
     `@dataclasses.dataclass` (with optional call arguments such as
     `@dataclass(frozen=True)` or `@lru_cache(maxsize=128)`), provided the
     decorator name is not shadowed by a local/module rebinding or `import *`.

## Consequences

- `Upkeep` invalidates dependent readers when a provider's re-exports,
  `__all__`, base classes, or method table change.
- `pyproject.toml`, PEP 420 implicit namespace packages, `.pyi` stubs,
  `Protocol`/`Generic`/`TypeAlias`, `if TYPE_CHECKING:`, nested `def` calls,
  and coverage tooling remain scoped for Level 4.
