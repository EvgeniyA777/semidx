---
title: "Plan 027: Python Level 2 — Cross-Unit Imports, Closed-Class Calls, and Module-Level Calls"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-04"
---

# Plan 027: Python Level 2 — Cross-Unit Imports, Closed-Class Calls, and Module-Level Calls

[Progress log](../reports/027_python_level_2_imports_closed_classes_and_module_calls_progress.md)

Implements [ADR 024](../adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md)
and addresses the Level 2 portion of
[Follow-up 022](../followups/022_python_cross_unit_and_attribute_calls.md).

## Stage 1 — Python Module Projection & Cross-Unit Import Calls

- Add `src/frontends/python_modules.zig`:
  - Deterministic path-to-module mapping (repo root and `src/` layout, `__init__.py` packages).
  - Export table for undecorated single-binding top-level `def`/`async def`/`class`.
  - Ambiguous provider detection (with provider count) and `(module, symbol)` reader tracking.
  - `Aspect` snapshot comparison for `Upkeep` invalidation.
- Wire `python_modules` into `src/frontends/root.zig` (`Analyzer`) and `src/root.zig` (`Upkeep`).
- Extend `src/frontends/python.zig` to parse and resolve module-level `import`, `from ... import`, and relative imports for `CALLS`, preserving all ADR 015 fail-closed invariants with explicit `unresolved` reasons.

## Stage 2 — Closed-Class Calls, Module-Level Calls, and Base-Class `REFERENCES`

- Resolve `self.m(...)`, `cls.m(...)`, and `ClassName.m(...)` on closed top-level classes (no bases, no class decorators), including bare `@staticmethod` / `@classmethod` when unshadowed.
- Walk module-level executable statements/blocks and emit `CALLS` attributed to the `file` entity.
- Emit `REFERENCES` (or `unresolved` with reason) for `class Sub(Base):` / `class Sub(mod.Base):` base-class expressions.
- Update `python.capabilities` (`relationship_kinds`, `version`, `coverage_note`).

## Stage 3 — Verification, Documentation, and Gate

- Add unit, cross-unit `Upkeep` invalidation, and OOM (`checkAllAllocationFailures`) tests in `src/frontends/root.zig` and `src/root.zig`.
- Verify representative cases against live `python3`.
- Update `docs/spec/capability_matrix.md`, `MEMORY.md`, and narrow `docs/followups/022_python_cross_unit_and_attribute_calls.md` to Level 3+.
- Run `zig build test`, `zig build test-mcp`, and `zig build preview-gate`.
