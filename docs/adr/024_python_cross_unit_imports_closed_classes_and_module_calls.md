---
title: "ADR 024: Python Cross-Unit Imports, Closed-Class Calls, and Module-Level Calls"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# ADR 024: Python Cross-Unit Imports, Closed-Class Calls, and Module-Level Calls

## Status

Accepted. The closed-class `self.m()`, `cls.m()`, and `ClassName.m()` calls are
withdrawn by [ADR 025](025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved).

## Context

[ADR 015](015_add_minimal_python_frontend.md) established Python Level 1:
single-unit `DEFINES` for top-level `def`/`async def`, `class`, and direct
methods, plus same-unit bare `CALLS` inside covered bodies. Every import,
attribute call, module-level call, and base-class reference remained unresolved
or unsupported.

[Follow-up 022](../followups/022_python_cross_unit_and_attribute_calls.md)
recorded the next step: cross-unit import resolution, closed-class `self.m()`
calls, and module-level calls, all under the constitutional fail-closed
boundary ([`ARCHITECTURE_CONSTITUTION.md`](../../ARCHITECTURE_CONSTITUTION.md)
§1–§8, §11).

## Decision

Raise `frontend.python` to **Level 2** without adding `module` or `IMPORTS` to
the shared core:

1. **Deterministic Python module projection (`src/frontends/python_modules.zig`)**:
   - Map each indexed `.py` unit path to a dotted module name relative to an
     explicit import root: strip a leading `src/` segment when present, otherwise
     use the repository root. `pkg/__init__.py` maps to `pkg` (a package);
     `pkg/sub.py` maps to `pkg.sub`.
   - Each module publishes only its single, undecorated, non-shadowed top-level
     `def`/`async def` and `class` definitions (plus a `closed_exports` flag
     that becomes false if the unit has `from ... import *` or module-level
     rebinding of a name).
   - If more than one indexed `.py` unit maps to the same dotted module name
     (e.g. `pkg.py` and `pkg/__init__.py`, or `foo/bar.py` and `src/foo/bar.py`),
     the module lookup is **ambiguous** and resolves fail-closed as `unresolved`
     with an explicit reason stating the provider count.
   - `Upkeep` tracks module export shapes before and after each `.py` update and
     invalidates dependent readers via `(module_name, symbol_name)` reader hints
     plus `DraftDependency` edges.

2. **Cross-unit import `CALLS`**:
   - Cover module-level `import pkg.mod [as alias]`,
     `from pkg.mod import name [as alias]`, and relative
     `from . import mod`, `from .mod import name`, `from ..pkg import name`
     (relative traversal past the import root is fail-closed with a reason).
   - Resolve `alias.fn(...)` / `pkg.mod.fn(...)` and bare imported `fn(...)` /
     `alias(...)` to the unique visible provider's single undecorated top-level
     `function` or `class`.
   - Preserve all ADR 015 scoping invariants: local shadowing, module-level
     rebinding (`if`/`try`/`for`/`while`/`with`/`match`, `global`, `:=`),
     `from ... import *`, and decorated targets remain `unresolved` with a
     specific reason.

3. **Closed-class `self.m()`, `cls.m()`, and `ClassName.m()`**:
   - Inside a method of a covered top-level class with **no base classes** and
     **no class decorators** (a closed class), resolve `self.m(...)` (using the
     method's actual first parameter name, when not rebound in the body) to the
     class's unique undecorated method `m`.
   - Allow the bare built-in decorators `@staticmethod` and `@classmethod` (when
     the decorator name is not shadowed in the module): `@classmethod` enables
     `cls.m(...)`, and both allow `ClassName.m(...)` and `self.m(...)` on the
     closed class.
   - Classes with base classes, class decorators, duplicate method names, or
     other decorators remain `unresolved` with an explicit reason (deferred to
     Level 3 MRO).

4. **Module-level `CALLS` and base-class `REFERENCES`**:
   - Walk module-level expression statements and control-flow bodies (such as
     `if __name__ == "__main__":`) and attribute outgoing `CALLS` to the unit's
     `file` entity under the same visibility and shadowing rules.
   - Emit `REFERENCES` from a covered `class` definition to each resolved base
     class in `class Sub(Base):` / `class Sub(mod.Base):`; unresolved or
     ambiguous bases emit `unresolved` references with a reason.

## Consequences

- `frontend.python` gains `REFERENCES` in its `capabilities.relationship_kinds`.
- No shared-core entity or relationship kinds are added (`CORE.md` unchanged).
- MRO / `super()`, annotated value receivers, `__init__.py` re-exports,
  `pyproject.toml` / PEP 420 / `.pyi`, and broader stdlib decorators remain
  explicitly deferred to Level 3 and Level 4.
