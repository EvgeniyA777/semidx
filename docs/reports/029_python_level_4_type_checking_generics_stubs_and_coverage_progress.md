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

## Review round 2, 2026-12-02

Reviewed `7a7115c`, the follow-up to the eight P1 findings above. The original
probes now avoid the false facts. Seven findings remain open in related cases.

### First-round retest

| Finding | Result at `7a7115c` |
| --- | --- |
| 1. Intermediate re-export edit | Fixed. Editing `bridge.py` invalidates the reader and changes the target from `pkg.first.ping` to `pkg.second.ping`. A fresh index agrees. |
| 2. Same-directory rename | Fixed. Sync resolves a newly available provider and withholds the fact when the rename introduces a second provider. Both outcomes match a fresh index. |
| 3. Repeated re-exports | Fixed for the original probe. The duplicate binding stays `unresolved`. |
| 4. Class and instance overrides | Fixed for the original probes. The class assignment, instance assignment, and dataclass initializer each block the former call fact. |
| 5. `super()` receiver | The original arbitrary-receiver and cooperative-inheritance probes stay `unresolved`. The fix leaves two false-fact paths open under `@typing.final`, documented below. |
| 6. `TYPE_CHECKING` runtime branch | The original `else` rebinding stays `unresolved` because the name has two recorded bindings. The fix introduces a false fact for an inactive `elif`, documented below. |
| 7. Constructor shadowing | Fixed for the original probe. The shadowed constructor and resulting member call both stay `unresolved`. |
| 8. Type unwrapping | Fixed for the original custom `Optional` and `__class_getitem__` probes. A valid same-unit generic field loses coverage, documented below. |

### Open findings

1. **P1 — `super()` still uses the wrong MRO under `@typing.final`.** With
   `Owner(Anchor, Left)` marked `@final`, a `staticmethod` passing its first
   parameter `receiver` to `super(Anchor, receiver).pick()` gets a fact to
   `Left.pick`. Pass `Other(Anchor, Right)()` and CPython calls `Right.pick`.
   The parameter check accepts a static method's arbitrary first argument as
   the enclosing class receiver. Separately, adding `@final` to the original
   `Caller(Base)` example restores the false fact to `Base.pick`. CPython
   permits `Child(Caller, Mixin)` and selects `Mixin.pick`. Both variants were
   unresolved on `7e13e95`. Validate the receiver binding and require runtime
   evidence for the MRO. [Parameter check](../../src/frontends/python.zig#L2625) ·
   [Final check](../../src/frontends/python.zig#L2651)
2. **P1 — A declared receiver type is treated as its exact runtime class.**
   With a subtype `Child(Base)` overriding `pick`, `run(p: Base)` calling
   `p.pick()` records a fact to `Base.pick`. `run(Child())` calls
   `Child.pick` in CPython and satisfies the annotation. Likewise,
   `Child().run_self()` calls `Child.pick` from an inherited method whose
   `self.pick()` has a fact to `Base.pick`. Both paths predate the fix.
   Keep the annotation reference and require proof of a unique runtime
   target before emitting a call fact.
   [`self` resolution](../../src/frontends/python.zig#L2679) ·
   [Annotated receivers](../../src/frontends/python.zig#L2720)
3. **P1 — Custom attribute lookup bypasses the method table.** In `Box`,
   define `__getattribute__` to return a lambda for `pick` and delegate
   other names to `object.__getattribute__`. `self.pick()` runs that lambda
   in CPython. Both revisions record a fact to the declared `Box.pick`.
   Treat custom attribute lookup in the MRO as a resolution barrier unless
   the lookup can be established. [Instance lookup](../../src/frontends/python.zig#L2526)
4. **P1 — Submodule fallback ignores a package attribute.** Set
   `sub = Other()` in `pkg/__init__.py` and add `pkg/sub.py` with its own
   `ping()`. After `from pkg import sub`, `sub.ping()` calls `Other.ping`.
   Both revisions report a fact to `pkg/sub.py`. Track whether a package
   binds the name and use submodule fallback only when the attribute is
   established absent. [Submodule fallback](../../src/frontends/python.zig#L2783)
5. **P1 — An inactive `elif` contributes a runtime import.** After a verified
   `if TYPE_CHECKING: pass`, put `from provider import ping` under `elif False`.
   A later `ping()` inside `try` raises `NameError` and the `except` branch
   returns the fallback. The fix publishes a fact to `provider.ping` where
   `7e13e95` returned `unresolved`. Analyze `elif` import bindings as
   conditional unless the branch is established to execute.
   [Alternative branch collection](../../src/frontends/python.zig#L717)
6. **P2 — Allocation failure frees both class attribute lists twice.** An
   isolated `std.testing.checkAllAllocationFailures` probe indexed a class
   with `flag = True` and a method assigning `self.item = 1`. Failing an
   allocation during member definition reported `Double free detected` for
   both lists. The initial `errdefer` handlers still own the same buffers
   after copying them into `LocalClass`, whose `errdefer` also frees them.
   Transfer ownership once and retain the allocation-failure regression case.
   [Initial cleanup](../../src/frontends/python.zig#L810) ·
   [Class cleanup](../../src/frontends/python.zig#L863)
7. **P2 — Same-unit generic class fields lose resolution.** A `View` class
   with `field: Box[int]` and `self.field.pick()` loses the field type
   reference and leaves `pick` unresolved when `Box(Generic[T])` is in the
   same unit. Moving `Box` to an imported module restores both facts. The
   original revision also resolved the same-file call. The new safety
   check runs during class-field collection with an empty local class graph.
   Collect field types after the local class graph and bases are available.
   [Analysis order](../../src/frontends/python.zig#L945) ·
   [Generic safety check](../../src/frontends/python.zig#L1906)

### Round 2 verification

- `zig build test test-mcp -Dgrammars-dir=<local-grammar-dir> --summary all`
  passed on an isolated copy of `7a7115c` using Zig 0.16.0. The run completed
  23/23 steps with 417 tests passed and 2 skipped.
- Re-ran the eight first-round reproductions with the MCP binary built from
  `7a7115c`. The edit and rename comparisons used a fresh MCP process over the
  same final files. Verified the new runtime cases with CPython 3.14.3 and
  compared their graph output against `7e13e95`.
- A separate `zig build test` with the temporary allocation-failure probe
  failed on the isolated copy and reported two double frees in `python.analyze`.

### Historical quality assessment

This example applies the [review quality rubric](../agent-policy/testing.md#review-quality-rubric)
to the `TYPE_CHECKING` runtime import change at `7a7115c`. It uses the
recorded round 2 evidence and covers only that change. Acceptance is
`blocked` because the inactive `elif` emits a false call fact.

| Assessment | Criterion | Score | Evidence |
| --- | --- | --- | --- |
| Implementation | Semantic correctness | 0 | [Round 2 finding 5](#open-findings) records a call fact for an import that CPython does not execute. |
| Implementation | Supported coverage | 0 | The round 2 log has no positive check that a supported runtime import still resolves through the changed branch handling. |
| Implementation | Incremental equivalence | N/A | The assessed change concerns branch classification in one analysis. |
| Implementation | Failure handling | N/A | The assessed change concerns import semantics, with no failure-handling behavior in scope. |
| Fix | Root cause | 1 | The [original finding](#implementation-review-2026-12-02) identifies the omitted runtime binding. The fix collects the original binding, with incomplete classification of alternative branches. |
| Fix | Before and after | 2 | The original `else` probe produced a false fact at `7e13e95` and became unresolved at `7a7115c`. See the [first-round retest](#first-round-retest). |
| Fix | Neighboring counterexample | 0 | The inactive `elif False` probe failed as described in [round 2 finding 5](#open-findings). |
| Fix | Positive control | 0 | The round 2 log records no positive control for the changed rule. |
