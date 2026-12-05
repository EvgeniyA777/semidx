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

Accepted. **Method-call resolution withdrawn on 2026-12-02**: see
[Method calls stay unresolved](#method-calls-stay-unresolved). Decision 1 keeps
the C3 order for type evidence only, and decision 2 keeps type `REFERENCES`.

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
   - The closed MRO serves type lookups: whether `Box[int]` in an annotation
     names `Box`. It selects no call target.

2. **Type-annotation `REFERENCES`**:
   - Emit `REFERENCES` for type annotations on parameters, return types,
     variable annotations, and class attributes, unwrapping `Optional[T]` and
     `T | None` (when `Optional` is unshadowed).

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

## Method Calls Stay Unresolved

Revised 2026-12-02 by operator decision. Every Python method call is an
unresolved `CALLS` with a dynamic-dispatch reason: `x.m()`, `self.m()`, `cls.m()`,
`C.m()`, `mod.C.m()`, and `super(...).m()`. A decorator written as `@C.m` records
no reference.

- **Why.** The target depends on the receiver's runtime class and attributes, and
  any code that reaches the object or its class can change them. Seven
  [review rounds](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-iteration-history)
  found false facts next to each fixed case. An exact rule (constitution §3)
  would have to follow every object through arbitrary code.
- **What it costs.** On two corpora of 1,334 files, the withdrawal and the fixes
  beside it removed 93 of 96,416 facts.
- **What remains.** Method definitions, `DEFINES`, type `REFERENCES`, `C()`, and
  proven function calls, including `mod.f()`. The unresolved call keeps its
  written name, so `semidx_references` lists it under `unresolved_mentions` of a
  method with the same name.

The [constitutional decision test](../../ARCHITECTURE_CONSTITUTION.md#11-architectural-decision-test)
is unaffected except question 3, which this strengthens: an assertion that
cannot be fully established is no longer presented as a fact.

## Consequences

- `Upkeep` invalidates dependent readers when a provider's re-exports,
  `__all__`, base classes, or method table change.
- `pyproject.toml`, PEP 420 implicit namespace packages, `.pyi` stubs,
  `Protocol`/`Generic`/`TypeAlias`, `if TYPE_CHECKING:`, nested `def` calls,
  and coverage tooling remain scoped for Level 4.
