---
title: "Python Level 4 frontend progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# 029: Python Level 4 Frontend Progress

Companion log for
[Plan 029](../plans/029_python_level_4_type_checking_generics_stubs_and_coverage.md)
and [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md).

## Implementation checkpoint

Commit `7e13e95` delivered `.pyi` discovery and stub precedence, namespace
package lookup, `TYPE_CHECKING` import collection, generic and type-alias
handling, decorator references, and coverage classification. It also added
frontend and coverage tests. Closure remains pending after the review below.

## Implementation review, 2026-12-02

The review reproduced eight open P1 findings on `7e13e95`, including defects in
the import and MRO rules carried forward from
[ADR 024](../adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md)
and [ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md).

1. **P1 — An edit to an intermediate re-export leaves a current fact at the
   old target.** Let a consumer import `ping` from `pkg`. In `pkg/__init__.py`,
   re-export `ping` from `.bridge`, which in turn re-exports it from `.first`.
   Edit only `bridge.py` to re-export from `.second`. `semidx_sync` reanalyzes
   the bridge and reports zero invalidations. The consumer still has a current
   `CALLS` fact to `pkg.first.ping`. A fresh index points to `pkg.second.ping`.
   Track every module consulted along the re-export chain and include changes
   to the export surface in invalidation.
   [Export surface comparison](../../src/frontends/python_modules.zig#L181) ·
   [Recursive resolution](../../src/frontends/python_modules.zig#L429)
2. **P1 — A same-directory rename leaves the Python module mapping stale.**
   Start with `src/provider.py`, `old_provider.py`, and a reader of `provider`.
   Rename `old_provider.py` to `provider.py`. Sync reports one rename and zero
   reanalyses, preserving the prior `CALLS` fact. A fresh index finds two
   providers and returns `unresolved`. Without `src/provider.py`, the same
   rename leaves a previously missing import unresolved until a fresh index.
   Compare the old and new dotted module names and invalidate readers of both.
   [Rename path](../../src/root.zig#L255) ·
   [Relocation check](../../src/root.zig#L409)
3. **P1 — Repeated re-exports select the first binding.** With consecutive
   `from .first import ping` and `from .second import ping` in `pkg/__init__.py`,
   CPython calls `pkg.second.ping` and the graph reports a fact to
   `pkg.first.ping`. Apply Python binding order or withhold the fact when the
   final binding cannot be established.
   [Re-export deduplication](../../src/frontends/python_modules.zig#L495)
4. **P1 — Method lookup ignores overrides that are absent from the method
   table.** In `class Child(Base)`, `pick = replacement` overrides
   `Base.pick`. The graph resolves `self.pick()` to the base method.
   A separate probe assigned `self.pick = lambda: ...` in `__init__` and got
   a fact to the instance's class method. A `@dataclass` subclass with a
   generated initializer likewise records a fact to `Base.__init__` for
   `self.__init__()`. Account for class and instance bindings and generated
   members before falling through to inherited definitions.
   [Member collection](../../src/frontends/python.zig#L746) ·
   [Method lookup](../../src/frontends/python.zig#L2070)
5. **P1 — `super()` uses the MRO of the enclosing class for other receivers.**
   With `Owner(Anchor, Left)` and `Other(Anchor, Right)`,
   `super(Anchor, receiver).pick()` in `Owner` selects `Left.pick` in the
   graph when `receiver` is an `Other` instance. CPython selects `Right.pick`.
   In a separate probe with `Caller(Base)`, `Mixin(Base)`, and
   `Child(Caller, Mixin)`, `super().pick()` in `Caller` selects `Mixin.pick`
   when invoked on a `Child`. The graph targets `Base.pick`. Require
   evidence for the receiver's MRO before resolving either form.
   [`super` resolution](../../src/frontends/python.zig#L2114)
6. **P1 — The runtime branch of `TYPE_CHECKING` is omitted.** Import
   `origin.ping`, then bind `ping` from `replacement` in the `else` branch
   of `if TYPE_CHECKING` using the real `typing.TYPE_CHECKING`. CPython calls
   `replacement.ping`. The graph records a fact to `origin.ping`. Establish
   the origin of the guard and analyze the runtime branch's bindings.
   [Guard recognition](../../src/frontends/python.zig#L433) ·
   [Import collection](../../src/frontends/python.zig#L610)
7. **P1 — Constructor inference bypasses local shadowing.** With a global
   class `Factory`, analyze `def run(Factory): obj = Factory(); return obj.pick()`.
   Passing another class selects its `pick` in CPython. The graph leaves
   `Factory()` unresolved and emits a `CALLS` fact from `run` to the global
   `Factory.pick`. Use the same scope-aware callee resolution for
   constructor calls and inferred receiver types.
   [Local receiver inference](../../src/frontends/python.zig#L1704)
8. **P1 — Unwrapping parameterized types can pick a different class.** A
   local generic `Optional[T]` with its own `pick` is interpreted as `Item`
   when used as `Optional[Item]`. The graph emits a type `REFERENCES` fact
   to `Item` and a `CALLS` fact to `Item.pick` for a receiver of the local
   `Optional` type. Separately, if `Template.__class_getitem__` returns
   `Replacement`, the graph records `Template` as the base of
   `class Child(Template[int])` and targets `Template.pick`. CPython uses
   `Replacement` and its method. Check the provenance of `Optional` and
   establish the behavior of a parameterized base before including it in MRO.
   [Type unwrapping](../../src/frontends/python.zig#L1625) ·
   [Base classes](../../src/frontends/python.zig#L1771)

## Review verification

- CPython 3.14.3 ran the runtime probes. A local MCP build from `7e13e95`
  reproduced the graph results on temporary roots with `semidx_sync` and
  `semidx_context`. The rename and re-export probes compared the updated
  snapshot with a fresh process over the same files.
- `zig build test test-mcp -Dgrammars-dir=<local-grammar-dir> --summary all`
  passed on an isolated copy of `7e13e95` using Zig 0.16.0. The run completed
  23/23 steps with 415 tests passed and 2 skipped.
- `zig build preview-gate -Dgrammars-dir=<local-grammar-dir> --summary all`
  passed on the same copy with 19/19 steps and 7/7 tests.
