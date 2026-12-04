---
title: "Python Level 4 frontend progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-03"
---

# 029: Python Level 4 Frontend Progress

Companion log for
[Plan 029](../plans/029_python_level_4_type_checking_generics_stubs_and_coverage.md)
and [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md).

## Implementation checkpoint

Commit `7e13e95` delivered `.pyi` discovery and stub precedence, namespace
package lookup, `TYPE_CHECKING` import collection, generic and type-alias
handling, decorator references, and coverage classification. It also added
frontend and coverage tests. [Round 11](#review-round-11-2026-12-03) records
final acceptance.

## Review iteration history

Acceptance is `accepted` at `04144eb` after eleven review rounds and ten fix cycles.
A fix cycle is a set of corrections followed by a review.
A finding can remain open when its original
reproduction passes and a neighboring case still violates the same rule.

| Review and revision | Previously reported issue that remained | Regression introduced by the fix | Issue first detected in this review |
| --- | --- | --- | --- |
| [Round 1](#implementation-review-2026-12-02), initial implementation `7e13e95` | — | — | The initial review recorded eight P1 findings across re-exports, rename invalidation, attribute overrides, `super`, runtime imports, constructor shadowing, and type unwrapping. |
| [Round 2](#review-round-2-2026-12-02), fix cycle 1 at `7a7115c` | — | The fix introduced false facts under `@typing.final` and after an inactive `elif`, a double-free in class member analysis, and a loss of same-file generic field resolution. | Declared receiver types and inherited `self` gave false call facts. Custom `__getattribute__` and package attributes competing with submodules also reproduced on the previous revision. [Round 2 findings](#open-findings) |
| [Round 3](#review-round-3-2026-12-02), fix cycle 2 at `effb7eb` | Package runtime checks still missed `__getattr__`, a conflicting runtime initializer behind a stub, and a plain module blocking a submodule. | Two-argument `super` began trusting a constructor assignment after the call site. The fix also introduced a package-aspect allocation leak and lost the fact for an explicit submodule re-export. | Ordinary calls before a later constructor assignment and instance writes through a `self` alias already produced false facts. The class form of `super` with an explicit instance was unresolved on both revisions. [Round 3 findings](#round-3-open-findings) |
| [Round 4](#review-round-4-2026-12-02), fix cycle 3 at `04264b5` | Runtime package checks still miss stub-exported classes and blocking ancestor modules. Instance override detection still misses aliases bound by `for` or `match`. | A write to an unrelated object and a read-only `vars(self)` lookup now suppress otherwise exact instance calls. | Instance-form `super` still uses the constructor class after the initializer changes `__class__`. This false fact reproduced on both revisions. [Round 4 findings](#round-4-open-findings) |
| [Round 5](#review-round-5-2026-12-02), fix cycle 4 at `7b660ea` | Paired stubs still supply incorrect runtime targets when exports share a name and role. A star-expanded setter can still invalidate exact class evidence for `super`. | Paired-stub re-export cycles now abort indexing and sync. Ordinary assignment to `_`, star-expanded writes, and a rebound `len` used with `vars(self)` can now emit false call facts. | The paired-stub probes exposed mismatched re-export targets and constructor behavior that already produced false facts on the previous revision. The loop probe with `_` also reproduced on both revisions. [Round 5 findings](#round-5-open-findings) |
| [Round 6](#review-round-6-2026-12-02), fix cycle 5 at `9ff6690` | The cycle crash is fixed. Round 5 findings 2–5 remain open while the next resolution rules are under review. | The shared module-only guard now withholds a previously correct call fact when runtime confirmation revisits a module for an already bound name. | An implicit receiver passed to a descriptor through `super` and a same-unit class mutation both reproduce false facts on both revisions. [Round 6 findings](#round-6-findings) |
| [Round 7](#review-round-7-2026-12-02), fix cycle 6 at `7312f96` | Same-unit class confinement misses a bound class method escape. Stub metadata still affects runtime submodule fallback. The revisit case stays unresolved under the accepted initialization boundary. | — | Hidden receiver uses in nested annotations, inherited bound method reads, and private method name lookup still produce false facts. These probes also fail on the baseline. [Round 7 findings](#round-7-findings) |
| [Round 8](#review-round-8-2026-12-03), fix cycle 7 at `95bbd52` | Round 7 findings 1–5 are fixed. The private-name correction still misses lexical shadowing when bindings use different spellings. | A private spelling can now resolve to a mangled module name even when an explicitly spelled local parameter shadows it. | The reverse spelling mismatch and dotted imports through a package member shadowed by another module both produced false facts on `7312f96`. |
| [Round 9](#review-round-9-2026-12-03), fix cycle 8 at `e60acd8` | Both round 8 reproductions pass. The cycle's annotation-scope repair still bypasses local bindings when it unwraps `Optional`. | — | NFKC-equivalent bindings publish wrong call targets. A stub-only dotted import can authorize a call through its package root. Both reproduce on `b1dc596`. |
| [Round 10](#review-round-10-2026-12-03), fix cycle 9 at `aa095be` | All three round 9 reproductions pass. Full runtime load validation still misses an unparseable ancestor on `from` imports and re-exports. | — | The unparseable ancestor case already produced the same false fact on `e60acd8`. |
| [Round 11](#review-round-11-2026-12-03), fix cycle 10 at `04144eb` | The round 10 reproduction passes for direct imports and re-exports, including edits and independent stub lookup. | — | No new in-scope blocker. Accepted under the final boundary. |

The [round 2 retest](#first-round-retest) cleared the false facts in all
eight original scenarios. Its next fix cycle was driven by the regressions
and newly detected defects.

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

## Review round 3, 2026-12-02

Reviewed the round 2 fixes at `effb7eb` against `7a7115c`. **Acceptance is
`blocked`.** The original probes improved, but the changed rules still
publish false call facts and introduce one loss of import coverage and one
allocation-failure leak.

### Round 3 open findings

1. **P1 — A later constructor assignment determines an earlier `super()`
   receiver.** Define `First(Anchor, Left)` and `Second(Anchor, Right)`, with
   independent `Left.pick` and `Right.pick` methods. In `probe(x)`, evaluate
   `result = super(Anchor, x).pick()`, then assign `x = First()` and return
   `result`. CPython calls `Right.pick` for `probe(Second())`. The graph
   publishes a fact to `Left.pick`. This call was unresolved on `7a7115c`.
   An ordinary `x.pick()` before the same assignment also selects
   `Left.pick` in both revisions. Keep the constructor evidence attached to
   its assignment and use it only where it determines the receiver at the call
   site. A body-wide binding count cannot establish that ordering.
   [Constructor inference](../../src/frontends/python.zig#L2235) ·
   [Receiver selection](../../src/frontends/python.zig#L2743) ·
   [Python `super` semantics](https://docs.python.org/3.14/builtins/functions.html#super)
2. **P1 — Submodule fallback still asserts a fact without establishing the
   runtime provider.** With `pkg/sub.py` defining `ping`, both revisions index
   `from pkg import sub; sub.ping()` as a fact to `pkg/sub.py` in three
   cases. A package `__getattr__` can return an `Other()` instance for
   `sub`. An empty `pkg/__init__.pyi` can hide a `sub = Other()` binding
   in `pkg/__init__.py`. An ordinary `pkg.py` can take precedence over the
   namespace directory `pkg/`. CPython calls `Other.ping` in the first two
   cases and raises `ImportError` in the third. Require evidence that the
   runtime provider permits submodule lookup and has no competing attribute.
   [Fallback](../../src/frontends/python.zig#L2893) ·
   [Stub selection](../../src/frontends/python_modules.zig#L459) ·
   [Python imports](https://docs.python.org/3.14/reference/simple_stmts.html#the-import-statement) ·
   [Module attribute lookup](https://docs.python.org/3.14/reference/datamodel.html#customizing-module-attribute-access)
3. **P1 — An assignment through an alias of `self` bypasses the instance
   override check.** In `Cls.__init__`, assign `alias = self` and
   `alias.pick = other`, where `other` is a top-level function. Both
   revisions publish `Cls.pick` for `c = Cls(); c.pick()`. CPython calls
   `other`. Carry the simple receiver alias into the override check or
   withhold the fact when the initialization path can set that attribute.
   [Attribute write collection](../../src/frontends/python.zig#L1431) ·
   [Instance method lookup](../../src/frontends/python.zig#L2607)
4. **P2 — A package aspect leaks on allocation failure.** In an isolated
   test, index `pkg/__init__.py` containing `sub = 1`. Fail allocation
   index 3 in `aspectsOf` while copying `sub` for its bound-name aspect.
   Cleanup frees 147 of 150 allocated bytes. The copy of `pkg` allocated for
   the same aspect was never appended to the list. This code is new in
   `effb7eb`. Retain ownership of each copy until the aspect is appended.
   [Aspect allocation](../../src/frontends/python_modules.zig#L264) ·
   [Incremental caller](../../src/root.zig#L588)
5. **P2 — A package's explicit import of its own submodule suppresses a
   valid downstream call fact.** Put only `from . import sub` in
   `pkg/__init__.py` and define `ping` in `pkg/sub.py`. A separate
   reader uses `from pkg import sub; sub.ping()`. CPython and `7a7115c`
   select `pkg/sub.py::ping`. At `effb7eb`, the bound-name check treats
   `sub` as a competing attribute and returns unresolved. Distinguish an
   explicit binding to the same submodule from a competing binding.
   [Binding collection](../../src/frontends/python.zig#L326) ·
   [Fallback guard](../../src/frontends/python.zig#L2906)
6. **P2 — The advertised class form of two-argument `super` misses an
   instance method supplied with an explicit instance.** In the hierarchy
   from finding 1, CPython resolves `super(Anchor, First).pick(First())`
   to `Left.pick`. Both revisions leave it unresolved. The new path says
   that the instance is missing and rejects the target based solely on the
   class used in `super`. Model the unbound method target or document the
   coverage boundary.
   [Class receiver](../../src/frontends/python.zig#L2751) ·
   [Method guard](../../src/frontends/python.zig#L2665)

### Implementation quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Round 3 findings 1–3 reproduce false call facts on `effb7eb`. |
| Supported coverage | 0 | Round 3 finding 5 loses a fact for a supported submodule import. Direct imports from an empty package still resolve. |
| Incremental equivalence | 2 | Adding an initializer that binds `sub` and then removing that binding matched fresh indexing. Adding and removing a base class's `__new__` also matched fresh indexing at an exact constructor call site. |
| Failure handling | 0 | The original double-free probe passes. The separate module-aspect failure probe leaks as described in finding 4. |

### Round 2 fix assessment

Scores apply to the fixes at `effb7eb`. The four score columns correspond
to the [fix criteria](../agent-policy/testing.md#review-quality-rubric).

| Round 2 finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and evidence |
| --- | --- | --- | --- | --- | --- |
| 1. `super` receivers | 1 | 2 | 0 | 2 | Open. The original static method and `@final` probes now stay unresolved. A `First()` assignment before use correctly resolves to `Left.pick`. Round 3 finding 1 shows that assignment after use is still accepted. |
| 2. Dynamic receiver type | 1 | 2 | 0 | 2 | Open. An annotated parameter and inherited `self` now stay unresolved. The annotation reference remains and an exact `Base()` local resolves. The ordinary call before assignment in round 3 finding 1 still uses the wrong target. |
| 3. `__getattribute__` interception | 2 | 2 | 2 | 2 | Fixed for the reported interception. A constructor local with an inherited hook remains unresolved. Lookup on the class still resolves its declared method. Round 3 finding 3 covers a separate instance assignment path. |
| 4. Package attribute vs submodule | 1 | 2 | 0 | 0 | Open. The original direct assignment now blocks the fallback and a plain submodule still resolves. The additional false facts and the lost explicit re-export are in round 3 findings 2 and 5. |
| 5. Inactive `elif` import | 2 | 2 | 2 | 2 | Fixed. `elif False` and `else` following `elif True` both stay unresolved. A direct `else` on a verified `TYPE_CHECKING` guard still resolves its runtime import. |
| 6. Double-free during class member analysis | 2 | 2 | 0 | 2 | Fixed for class-list ownership. The same fault-injection probe reported two double frees before the patch and passed afterward. Normal package analysis emitted the expected graph. Round 3 finding 4 fails the neighboring fault-injection check for package metadata added by this patch. |
| 7. Same-unit generic field reference | 2 | 2 | 2 | 2 | Fixed for field type references. Both local and imported generic fields emit their expected `REFERENCES`. A plain local field annotation remains resolved. Calls through instances held by fields have the documented dynamic-dispatch boundary. |

### Round 3 scores

For this summary, weight each applicable rubric criterion equally and round
`1 + 9 × earned points / possible points` to the nearest integer.

| Assessment | Rubric points | Score |
| --- | --- | --- |
| Reviewed implementation | 2 / 8 | 3 / 10 |
| Round 2 fixes reviewed in this round | 43 / 56 | 8 / 10 |

All seven before-and-after checks earned full points. Four fixes earned zero
on the neighboring counterexample. Acceptance remains `blocked` by the open
P1 findings.

### Round 3 verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig build test test-mcp preview-gate --summary all` exited 0 with 37/37
  steps, 426 tests passed and 2 skipped.
- `zig build --summary failures` and a build from an isolated archive of
  `7a7115c` produced the two MCP binaries. CPython 3.14.3 ran the same
  temporary sources used for the MCP probes. Compared relationship category,
  source occurrence, target path, and target container. Compared sync and
  fresh indexes after the package and constructor-provider edits.
- Ran `zig build test -Dgrammars-dir=<local-grammars>` on isolated archives
  with the same temporary class attribute allocation probe. The baseline
  reported two double frees and the reviewed revision passed. A separate copy
  of `effb7eb` with the package aspect allocation probe failed and reported
  the three-byte leak. The added probes were local to the isolated archives.

## Review round 4, 2026-12-02

Reviewed `04264b5` against `effb7eb`. **Acceptance is `blocked`.** The six
original round 3 reproductions pass. The neighboring probes exposed four
soundness findings and one coverage regression. Runtime results agreed across
CPython 3.12.12 and 3.14.3 for these probes.

### Round 4 open findings

1. **P1 — Instance-form `super` uses the constructor class after
   `__class__` changes.** Define `First(Anchor, Left)` and
   `Second(Anchor, Right)` with distinct `pick` methods. In
   `First.__init__`, assign `self.__class__ = Second`. After
   `x = First()`, CPython calls `Right.pick` for
   `super(Anchor, x).pick()`. Both revisions publish a fact to
   `Left.pick`. At `04264b5`, ordinary `x.pick()` on the same object
   is unresolved because the class mutation is recorded. Require that the
   exact-class evidence also holds for an instance supplied to `super`.
   [Class mutation tracking](../../src/frontends/python.zig#L1639) ·
   [Constructor proof](../../src/frontends/python.zig#L2348) ·
   [Instance-form resolution](../../src/frontends/python.zig#L3007)
2. **P1 — A stub-exported class bypasses the runtime package binding check.**
   In `pkg/__init__.pyi`, declare `class sub` with a static method
   `ping`. In the companion `pkg/__init__.py`, define `Other.ping`
   and bind `sub = Other()`. For `from pkg import sub; sub.ping()`,
   CPython calls `Other.ping`. Both revisions publish a fact to the stub
   method. The exported-class path returns before the runtime binding guard.
   Keep stub type evidence and check for competing runtime bindings before
   publishing a call fact.
   [Export selection](../../src/frontends/python_modules.zig#L600) ·
   [Early class resolution](../../src/frontends/python.zig#L3113)
3. **P1 — Submodule fallback misses a blocking ancestor module.** Index
   ordinary `pkg.py`, `pkg/nested/__init__.py`, and
   `pkg/nested/sub.py` with `ping`. With
   `from pkg.nested import sub; sub.ping()`, both revisions report a fact
   to `pkg/nested/sub.py::ping`. CPython raises `ImportError` because
   `pkg.py` prevents `pkg` from serving as a package. Validate each
   ancestor of the selected package and track provider changes that can
   affect that result.
   [Module requests](../../src/frontends/python.zig#L597) ·
   [Immediate package guard](../../src/frontends/python.zig#L3137)
4. **P1 — Local aliases bound by `for` or `match` bypass the override
   check.** In `Cls.__init__`, use
   `for alias in (self,): alias.pick = other`, or capture the receiver
   with `match self: case alias: alias.pick = other`. Give `Cls` its
   own `pick` method. Both revisions report `Cls.pick` for
   `x = Cls(); x.pick()`. CPython calls the assigned module function
   `other`. Include these binding forms in alias evidence or withhold
   the call fact when they can carry the receiver to an attribute write.
   [Alias collection](../../src/frontends/python.zig#L1538) ·
   [Override guard](../../src/frontends/python.zig#L2841)
5. **P2 — Unrelated writes and read-only dictionary access suppress exact
   instance calls.** Construct an unrelated `Target()` in `Cls.__init__`
   and call `setattr(other, "seen", True)`. Separately, let an initializer
   only read `vars(self).get("seen")`. CPython calls each class's declared
   `pick` on the constructed instance and `effb7eb` recorded both facts.
   At `04264b5` both calls become unresolved with an instance-mutation
   reason. Tie the guard to aliases of the receiver and distinguish a
   read-only access from a write or an escape.
   [Dynamic mutation classification](../../src/frontends/python.zig#L1589)

### Implementation quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Round 4 findings 1–4 reproduce false call facts. |
| Supported coverage | 0 | Round 4 finding 5 loses two previously exact instance calls. |
| Incremental equivalence | 2 | Runtime initializer edits behind a stable stub matched a fresh index at each step, including a competing binding and an explicit re-export. |
| Failure handling | 2 | The revised package-aspect path passed the committed fault-injection test and a wildcard stub variant. |

### Round 3 fix assessment

| Round 3 finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and evidence |
| --- | --- | --- | --- | --- | --- |
| 1. Constructor assignment order | 2 | 2 | 2 | 2 | Fixed for ordering. The original parameter probes and a non-parameter read before assignment are unresolved. Ordinary and `super` calls after a stable assignment still resolve. Round 4 finding 1 concerns whether the constructor class remains exact. |
| 2. Runtime package provider | 1 | 2 | 0 | 2 | Open. Direct `__getattr__`, the empty stub with a competing runtime companion, and an immediate non-package parent now block fallback. An empty package still resolves its child. Round 4 findings 2 and 3 show the remaining gaps. |
| 3. Instance alias assignment | 1 | 2 | 0 | 2 | Open. Direct assignment through `alias = self` blocks the affected fact and retains the `keep` method fact. Dynamic writes are also blocked. The alias forms in round 4 finding 4 still bypass the guard. |
| 4. Package aspect allocation leak | 2 | 2 | 2 | 2 | Fixed. The committed fault-injection test leaks on the baseline and passes on the reviewed revision. The wildcard stub variant also passes, and the package edit sequence still updates readers. |
| 5. Explicit submodule re-export | 2 | 2 | 2 | 2 | Fixed. The original `from . import sub` case again resolves. Reassignment and a competing runtime companion still block fallback. Direct lookup in an empty package remains resolved. |
| 6. Class-form `super` | 2 | 2 | 2 | 2 | Fixed. The explicit-instance call now resolves to `Left.pick`. The zero-argument control remains unresolved and ordinary exact instance-form calls still resolve. |

### Round 4 scores

Using the same weighting and rounding as [round 3](#round-3-scores).

| Assessment | Rubric points | Score |
| --- | --- | --- |
| Reviewed implementation | 4 / 8 | 6 / 10 |
| Round 3 fixes reviewed in this round | 42 / 48 | 9 / 10 |

Acceptance remains `blocked` by the open P1 findings.

### Round 4 verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all` exited 0 with
  37/37 build steps, 428 tests passed and 2 skipped.
- Built local MCP binaries for both revisions. Replayed the temporary
  fixtures against each binary and ran the same Python probes on CPython
  3.12.12 and 3.14.3. Compared source occurrence, resolution, target path,
  and target container. The two interpreter runs agreed on these probes.
- Ran `zig build test -Dgrammars-dir=<local-grammars> --summary all` in
  isolated archives. The new `aspectsOf` regression failed with a leak
  when copied to `effb7eb`, and passed in the regular `04264b5` suite.
  The reviewed revision also passed a temporary wildcard stub variation.

## Review round 5, 2026-12-02

Reviewed `7b660ea` against `04264b5`. **Acceptance is `blocked`.** The
five original round 4 reproductions pass. Neighboring cases exposed a
process crash and four ways to publish false call facts. The main runtime
probes agreed across CPython 3.12.12 and 3.14.3.

### Round 5 open findings

1. **P1 — Paired-stub re-export cycles abort startup and sync.** Let both
   `a.pyi` and `b.pyi` declare `def ping() -> int: ...`. Let `a.py`
   re-export `ping` from `b` and `b.py` re-export `ping` from `a`.
   A reader imports `a.ping`. CPython reports `ImportError`, and
   `04264b5` answers `semidx_sync`. On `7b660ea`, the server aborts
   before returning a response. Starting with a direct definition in
   `b.py` and editing it into the cycle also aborts an already initialized
   server. The trace alternates between `runtimeConfirmsExport` and
   `resolveExportedSymbol`. Runtime confirmation starts a fresh
   `visited` list, bypassing the resolver's cycle and depth checks.
   Share cycle detection across the two paths and keep the export unresolved
   when confirmation encounters a cycle.
   [Fresh visit list](../../src/frontends/python_modules.zig#L580) ·
   [Resolver guard](../../src/frontends/python_modules.zig#L608) ·
   [Callback into runtime confirmation](../../src/frontends/python_modules.zig#L646)
2. **P1 — A matching export name and role can still authorize the wrong
   runtime target.** With `from .expected import ping as ping` in
   `pkg/__init__.pyi` and `from .actual import ping as ping` in
   `pkg/__init__.py`, CPython calls `pkg.actual.ping`. Both revisions
   report a fact to `pkg.expected.ping`. Separately, declare `C.pick`
   in a stub and give the companion's `C.__init__` a
   `self.__class__ = D` assignment. For `x = C(); x.pick()`,
   CPython calls `D.pick`. Both revisions report the stub's `C.pick`.
   Resolve runtime targets from implementation bindings and use runtime
   class evidence for constructor inference. Keep stub declarations as
   type evidence.
   [Direct role check](../../src/frontends/python_modules.zig#L572) ·
   [Re-export role check](../../src/frontends/python_modules.zig#L591) ·
   [Constructor MRO guard](../../src/frontends/python.zig#L2724)
3. **P1 — Star-expanded setter arguments bypass the receiver write guard.**
   In `C.__init__`, call `setattr(*(self, "pick", other))`. CPython
   calls `other` for `C().pick()`. With a local `x = C()` followed by
   `x.pick()`, `04264b5` returns unresolved and `7b660ea` emits
   a fact to `C.pick`. Expanding `(self, "__class__", Second)` also
   bypasses the exact-class guard. In the round 4 hierarchy, CPython calls
   `Right.pick`. The revised graph records `Left.pick` for both
   `x.pick()` and `super(Anchor, x).pick()`. The older revision already
   emitted the false `super` fact and kept `x.pick()` unresolved.
   Account for the expanded target and attribute, with conservative handling
   when the expanded arguments cannot be established.
   [Setter argument check](../../src/frontends/python.zig#L1917)
4. **P1 — Rebinding a builtin name bypasses the dictionary escape check.**
   Define a module-level `len(mapping)` that assigns
   `mapping["pick"] = other`. In `C.__init__`, call
   `len(vars(self))`. CPython calls `other` for the constructed
   instance. `04264b5` returns unresolved and `7b660ea` emits a fact
   to `C.pick`. The read-only check accepts the callee by spelling.
   Confirm the builtin binding before treating a call as read-only.
   [Builtin allowlist](../../src/frontends/python.zig#L1781)
5. **P1 — The ordinary variable `_` is discarded from receiver aliases.**
   In `C.__init__`, assign `_ = self` and then `_.pick = other`.
   CPython calls the module function `other` and `04264b5` withholds
   a call fact. `7b660ea` emits a fact to `C.pick`. The same false fact
   occurs on both revisions with `for _ in (self,): _.pick = other`.
   Keep `_` as a normal binding for assignment and loop targets. The
   wildcard rule applies within match patterns.
   [Ordinary binder](../../src/frontends/python.zig#L1588) ·
   [Pattern binder](../../src/frontends/python.zig#L1617)

### Implementation quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Round 5 findings 2–5 emit false call facts. |
| Supported coverage | 2 | Read-only `vars` access, unrelated writes, unchanged methods, and matching stub companions retain or regain their expected facts in the tested controls. |
| Incremental equivalence | 0 | The ancestor and companion edit sequences match fresh indexing. The paired-stub cycle aborts sync on a working root before it can publish the revised graph. |
| Failure handling | 0 | The paired-stub cycle aborts the process. The committed allocation-failure tests passed. |

### Round 4 fix assessment

| Round 4 finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and evidence |
| --- | --- | --- | --- | --- | --- |
| 1. Class mutation before instance-form `super` | 1 | 2 | 0 | 2 | Open. Direct `__class__` assignment in the initializer or caller now withholds the fact. A stable receiver still resolves. A star-expanded setter bypasses the guard in round 5 finding 3. |
| 2. Stub export vs runtime binding | 1 | 2 | 0 | 2 | Open. A stub class shadowed by a runtime instance now withholds the call fact. A valid companion retains the type reference and supported call. Equal roles still hide competing targets and constructor behavior in round 5 finding 2. |
| 3. Non-package ancestor | 2 | 2 | 2 | 2 | Fixed. The original nested package probe and dotted, named, and re-exported variants with a blocking ancestor all stay unresolved. With the ancestor removed, resolution agrees with a fresh index and restores the submodule fact. |
| 4. Aliases bound by `for` or `match` | 1 | 2 | 0 | 2 | Open. The original named targets now block the wrong call fact and a separate unaffected method still resolves. The loop target `_` remains unsafe and ordinary assignment to `_` regressed in round 5 finding 5. |
| 5. Unrelated setter and read-only `vars` | 1 | 2 | 0 | 2 | Open. Both original correct calls are restored. A direct literal setter still blocks only the affected method. Star expansion and a rebound `len` invalidate the new proof in round 5 findings 3 and 4. |

### Round 5 scores

Using the weighting and rounding recorded in [round 3](#round-3-scores).

| Assessment | Rubric points | Score |
| --- | --- | --- |
| Reviewed implementation | 2 / 8 | 3 / 10 |
| Round 4 fixes reviewed in this round | 28 / 40 | 7 / 10 |

Through this review, the work has completed five review rounds and four fix
cycles. [Iteration history](#review-iteration-history) records the unresolved
findings, regressions, and prior defects that drive the next cycle.

### Round 5 verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` and
  `zig build --prefix <temp-prefix> test test-mcp preview-gate --summary all`
  exited 0. The build reported 37/37 steps, 429 tests passed and 2 skipped.
- Compared local MCP builds of `04264b5` and `7b660ea` on temporary
  fixtures. Replayed the round 4 probes and the main round 5 probes on
  CPython 3.12.12 and 3.14.3. The additional class mutation and import
  spelling controls and the live cycle replay ran on CPython 3.14.3.
- Companion and ancestor edits matched fresh indexing in the covered
  noncyclic cases. The reviewed server exited on SIGABRT after a
  segmentation-fault report both on cold indexing and when introducing the
  cycle with `semidx_sync`. The baseline answered both requests.

## Fix cycle 5, 2026-12-02

In progress, split into two steps with a review stop between them. A new
executor took over after round 5. The cycle counts once its fixes are reviewed.

### Step 1: paired-stub re-export cycles

Addresses [round 5 finding 1](#round-5-open-findings). The
[round 6 review](#review-round-6-2026-12-02) confirms the crash is fixed and
records a coverage regression.

- **Cause.** `runtimeConfirmsExport` started a new `visited` list each time it
  followed a companion re-export, so the cycle and depth checks in
  `resolveExportedSymbol` never saw the modules already on the path.
- **Fix.** The whole resolution shares one module path.
  `runtimeConfirmsExport` extends the caller's `visited`, which already ends in
  the module being confirmed (`src/frontends/python_modules.zig`). A companion
  that re-exports back into the path leaves the export unconfirmed.
- **Regression test.** "python paired-stub re-export cycles terminate on cold
  index and sync, and stay unresolved" in `tests/vertical_slice_test.zig`. It
  covers two-module and three-module cycles, an entry outside the cycle, and an
  edit into the cycle and back. Before the fix it aborted with the alternating
  trace from the finding.

| Check over MCP stdio | `6cb4418` | With the fix |
| --- | --- | --- |
| Cold index of the reported cycle | SIGABRT | `ping()` unresolved, exit 0 |
| Sync that edits a working re-export into the cycle, then back | SIGABRT | unresolved, then the fact returns. Both match a fresh index |
| Neighbors: three modules, 20 modules, entry outside the cycle, aliased names, a package, a class | SIGABRT | calls unresolved, exit 0 |
| Plain `.py` cycle, self-import behind a stub, stub re-export into a cycle | unresolved | unchanged |
| Controls: plain re-export, paired re-export, three-hop package chain, paired chains of 8, 12, and 14 hops | fact | same fact and target |

- **Behavior change.** The path is keyed by module, as before. A companion that
  returns to a module already on the path for another name is now unconfirmed.
  In the probe (`outer.py` imports `ping` from `a`, and `a.py` imports
  `outer.helper` as `ping`), `6cb4418` reported a fact to `a.pyi::ping`, while
  CPython called `outer.helper`, or raised `ImportError` when `outer.py`
  imports before it defines. Without the stub, the same shape was already
  unresolved.
- **Unchanged.** In the class cycle, a type annotation still has a `REFERENCES`
  fact to the stub class, which is type evidence. The reason text for its
  `K.m()` call describes the submodule fallback instead of the cycle.
- **Verification.** `zig fmt --check build.zig src tests` passed.
  `zig build test test-mcp preview-gate --summary all` exited 0 with 37/37
  steps, 430 tests passed and 2 skipped. Zig 0.16.0.

### Step 2: proposed fact conditions

Proposal reviewed in [round 6](#step-2-review-decisions). It covers
[round 5 findings 2–5](#round-5-open-findings), which stay open.

**Shared cause.** Both rules start from a fact and subtract known
counterexamples: equal name and role for stubs, and listed ways to write
through `self` for instances. Anything unlisted passes. The proposal reverses
the burden: emit a fact only when every condition holds, and treat any form the
rule does not recognize as unresolved.

#### Rule A: target of an imported call

Runtime lookups are calls, constructors, base classes, decorators, and `super`
arguments. Type lookups are annotations and `TYPE_CHECKING` imports. They
resolve separately and never authorize each other. A runtime lookup gives a
fact only when:

1. every module on the path has exactly one live `.py` provider, and the
   ancestor-package check passes;
2. each hop is read from that `.py` surface and binds the name once, as an
   explicit re-export or an exportable `def` or `class`, with no `import *`,
   dynamic `__all__`, or cycle on the path;
3. the path ends in that `.py` definition, which is the target. Class evidence
   (MRO, methods, overrides) comes from `.py` classes too.

Stubs keep type `REFERENCES`. The name-and-role comparison in
`runtimeConfirmsExport` is removed, and with it the mutual recursion of step 1.

#### Rule B: target of `x.m()` on a constructed instance

1. **Exact class.** `x = C(...)` is the only binding of `x` and precedes the
   call. `C` satisfies rule A or is local, its MRO is closed, and the existing
   `__new__`, `__getattribute__`, and override checks hold.
2. **Confined in the class.** In every method of every class in the MRO, each
   occurrence of the receiver parameter, nested functions, lambdas, and
   comprehensions included, is one of:
   - `self.a` read, written, or deleted, where `a` is not a dunder name. A
     written or deleted `a` counts as overridden;
   - `self.h(...)`, where `h` is a plain method in the MRO. Reading `self.h`
     without calling it is an escape, as is calling a decorated `h` outside the
     stdlib allowlist;
   - `vars(self)` or `self.__dict__` used only for `.get`, a subscript read, or
     `in`, or as the sole argument of `len`, with `vars` and `len` confirmed
     unshadowed;
   - a literal `setattr(self, "a", v)` or `delattr(self, "a")`, with no star or
     keyword arguments, the builtin confirmed unshadowed, and `a` not a dunder
     name. `a` counts as overridden;
   - `self` as the second argument of an unshadowed two-argument `super`.
     `super(...)` in either form is allowed only as the receiver of a direct
     call whose name is not `__setattr__`, `__delattr__`, or
     `__getattribute__`.

   Accessing a class attribute bound outside `def` is an escape unless its value
   is a literal, because a descriptor receives the instance. `locals()`, `eval`,
   `exec`, and zero-argument `vars()` in a method are escapes.
3. **Confined in the caller.** The same list applies to `x` in the calling
   body. An escape counts when it precedes the call, shares a loop with it, or
   sits in a nested function. A later `return x` does not count.
4. **Selected member.** `m` is not overridden, and the first MRO class that
   binds it has one plain `def`.

An escape opens the instance for every method and for `super(Anchor, x)`.

**Boundary.** Changes made through other modules, frame or garbage-collector
introspection, and rebinding of the `builtins` module stay outside, as in
[ADR 015](../adr/015_add_minimal_python_frontend.md#the-boundary-of-exactness).

#### Evidence

CPython 3.12.2 and 3.14.3 agreed on every probe. `6cb4418` and the step 1 build
gave the same graph results, so none of these is a step 1 regression. Besides
the round 5 reproductions, the probes found false facts of the same two kinds.
Their disposition is open, priority P1.

| Probe | CPython calls | Graph today | Expected under the rules |
| --- | --- | --- | --- |
| Round 5: mismatched re-export, runtime `__class__` change behind a stub | `actual.ping`, `D.pick` | fact to `expected.ping`, stub `C.pick` | fact to `actual.ping`; unresolved |
| Stub `def`, companion re-exports from `b` | `b.ping` | fact to `a.pyi::ping` | fact to `b.py::ping` |
| New: stub declares `C.pick`, runtime `C` inherits it from `B` | `B.pick` | fact to stub `C.pick` | fact to `B.pick` |
| New: runtime metaclass intercepts `C.pick` behind a stub | the metaclass result | fact to stub `C.pick` | unresolved |
| Round 5: star `setattr`, rebound `len`, `_ = self`, `for _` | `other` | fact to `C.pick` | unresolved |
| New: in `__init__`, `patch(self)`, `patch(o=self)`, `box.append(self)`, a local function taking `self`, or `self.h(self)` | `other` | fact to `C.pick` | unresolved |
| New: `s = setattr` or `f = object.__setattr__`, then a call with `self` | `other` | fact to `C.pick` | unresolved |
| New: `patch(self.h)` through `__self__`, `self == E()`, `locals()['self']`, a decorated `self.h()`, or a descriptor read | `other` | fact to `C.pick` | unresolved |
| New: `type(self).pick = ...` or `self.__class__.pick = ...` | the new function | fact to `C.pick` | unresolved |
| New: `patch(x)` in the caller before `x.pick()`, or in the same loop | `other` | fact to `C.pick` | unresolved |
| Controls: matching stub and companion, for a function and a class | the `.py` definition | fact to the stub definition | fact to the `.py` definition |
| Controls: no `__init__`, `self.v = 1`, `self.h()`, `print(self.v)`, `super().__init__()`, unrelated `__getattr__`, `patch(x)` after the call | `C.pick` | fact | same fact |

The conditions on two-argument `super` in a method, `eval`, `exec`, and
zero-argument `vars()` were not probed.

#### Decisions for the reviewer

1. **Call target behind a stub.** Rule A moves `CALLS` facts from the stub to
   the `.py` definition. That changes decision 1 of
   [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md),
   existing test expectations, and the capability matrix. Recommended.
2. **Stub without a `.py` companion.** The graph reports a fact to the stub,
   while CPython raised `ModuleNotFoundError` in the probe. A native module
   could provide it, but nothing indexed establishes that. Recommended:
   unresolved, with its own reason.
3. **Class changed by its own unit.** `setattr(C, "pick", ...)` and `patch(C)`
   at module level also give a false fact today. The source states the change,
   so the ADR 015 boundary does not clearly cover it. Recommended: apply the
   confinement idea to local class objects as a separate change.
4. **Coverage cost.** Any bare `self`, such as `return self` or
   `registry.add(self)`, in any MRO method opens the class even if that method
   never runs. Recommended for this step. Limiting the check to methods
   reachable from construction and the caller can follow with its own evidence.

#### Review stop

Review asks whether the conditions are sufficient on the original scenario, a
neighboring counterexample, and a working positive case for each rule. Code for
step 2 starts after the reviewer accepts or amends them. The probe table becomes
the regression tests.

## Review round 6, 2026-12-02

Reviewed the crash fix at `9ff6690` against `7b660ea` and the proposed
resolution conditions at `324a64d`. **Plan acceptance is `blocked`.**
The reported crash is fixed. Cold indexing and live sync return an unresolved
call for the cycle. Reverting the edit restores the previous noncyclic fact
and agrees with a fresh index at each state. Round 5 findings 2–5 remain open.

### Round 6 findings

1. **P1 — A call through `super` can deliver the receiver to a descriptor.**
   Define `Base.hook = Descriptor()`, with `Descriptor.__get__` assigning
   `instance.pick = replacement` and returning a callable.
   Let `C(Base).__init__` call `super().hook()`. CPython calls
   `replacement` for `x = C(); x.pick()`, while both revisions emit a
   fact to `C.pick`. Rule B's allowance for a direct call on `super`
   needs the same descriptor and callable checks as `self.h()`. Require
   a proven safe target for the implicit receiver, including any covered
   built-in exception such as a verified `object.__init__`.
   [Current method resolution](../../src/frontends/python.zig#L3219) ·
   [Proposed instance rule](#rule-b-target-of-xm-on-a-constructed-instance)
2. **P1 — A class mutation in its own module invalidates the method table.**
   After declaring `C.pick`, execute `setattr(C, "pick", replacement)`
   at module level. CPython calls `replacement` for
   `x = C(); x.pick()` and both revisions emit a fact to `C.pick`.
   The proposal already identifies this gap. Include in-unit class writes
   and escapes in the proof for exact class and instance calls, including
   `patch(C)` and mutations through `type(self)`.
   [Constructor proof](../../src/frontends/python.zig#L2709) ·
   [Proposed class-mutation decision](#decisions-for-the-reviewer)
3. **P2 — The shared visited path loses a valid re-export through an
   already initialized binding.** Define `leaf.actual` in `leaf.py`.
   In `outer.py`, first import `leaf.actual` as `helper`, then import
   `bridge.ping`. Let `bridge.py` import `outer.helper` as `ping`,
   and let `bridge.pyi` import `leaf.actual` as `ping`. A reader imports
   `outer.ping`. CPython and `7b660ea` both select `leaf.actual`.
   `9ff6690` returns unresolved because the path revisits `outer` for
   `helper`. Reversing the two imports in `outer.py` raises
   `ImportError` in CPython. Keep the shared path guard for the crash fix.
   The runtime resolver can recover coverage when it proves the export
   and its binding is available at module initialization.
   [Module-only visit check](../../src/frontends/python_modules.zig#L610)

### Step 2 review decisions

1. **Use the implementation for runtime call targets.** Accept the
   direction of Rule A. Revise or supersede ADR 026 decision 1 and update
   the capability matrix and affected tests with the new behavior. Preserve
   stub definitions and type references. Follow runtime bindings to their
   definition and use runtime classes for MRO and constructor evidence.
   Distinguish an implicit PEP 420 namespace ancestor from a missing
   implementation for the actual target. Retain a single active path and
   a depth bound. If tracking individual bindings permits a repeated
   module, prove initialization order or keep the result unresolved.
   Include both import orders from finding 3 in the acceptance fixtures.
   [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision)
2. **Keep a stub-only call unresolved when runtime evidence is unavailable.**
   Record a reason for that gap and retain the stub's type reference.
   The local stub-only fixture raises `ModuleNotFoundError`, while
   both graphs currently publish the call to a stub class.
3. **Include same-unit class mutation in the acceptance boundary.**
   It can be implemented as a separate change. A path that cannot
   establish the class binding or exclude a mutation must leave the
   call unresolved during the transition. Test direct reassignment,
   `setattr(C, ...)`, and passing the class to another callable.
4. **Accept whole-MRO confinement as the initial coverage boundary.**
   An unused method containing `return self` currently permits exact
   `C.pick` in the fixture. Record its proposed loss as a deliberate
   limitation and keep a matching unaffected class as a positive control.
   Tighten Rule B's call allowance before implementation. Validate the
   selected callable and its receiver behavior for both `self` and
   `super`, including descriptors, custom hooks, and overridden members.
   Persistent exactness gaps still block Plan 029 acceptance.

### Implementation quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Round 5 findings 2–5 remain open. The descriptor and class mutation probes still publish false facts. |
| Supported coverage | 0 | The valid re-export in round 6 finding 3 loses its exact target. |
| Incremental equivalence | 2 | A noncyclic export, the edit into a cycle, and the recovery edit all match a fresh index. |
| Failure handling | 2 | The two-, three-, and twenty-module cycle probes complete on the reviewed revision. The baseline aborts on the reported two-module case. |

### Round 5 fix assessment

| Round 5 finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and evidence |
| --- | --- | --- | --- | --- | --- |
| 1. Paired-stub cycle crash | 2 | 2 | 0 | 2 | Fixed for startup and sync. One bounded path prevents the recursive restart. A normal paired re-export still resolves. A legitimate revisit for a different binding loses coverage in round 6 finding 3. |

### Round 6 scores

Using the weighting and rounding recorded in [round 3](#round-3-scores).

| Assessment | Rubric points | Score |
| --- | --- | --- |
| Reviewed implementation | 4 / 8 | 6 / 10 |
| Implemented crash fix | 6 / 8 | 8 / 10 |

The fix score covers the implemented change. The Rule A and Rule B
proposal has review decisions above and awaits revised acceptance fixtures.
The [iteration history](#review-iteration-history) records six reviews and
five completed fix cycles, with acceptance blocked.

### Round 6 verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all` exited 0, with
  37/37 build steps, 430 tests passed and 2 skipped.
- Ran isolated MCP probes on `7b660ea` and `9ff6690`, and compared
  runtime cases with local CPython 3.12.12 and 3.14.3. The outcomes used
  in this review agreed across these interpreter versions.
- The baseline process aborted during the reported cold cycle. On the
  reviewed revision, live sync entered and recovered from the cycle,
  matching fresh indexing. CPython confirmed both import orders in
  finding 3. The namespace package control still resolved its submodule.

## Fix cycle 6, 2026-12-02

Reviewed in [round 7](#review-round-7-2026-12-02), with acceptance blocked.
The operator accepted the [step 2 recommendations](#decisions-for-the-reviewer)
and the work follows the [round 6 decisions](#step-2-review-decisions). The
table records the scope reported at handoff.

| Finding | Disposition | Commit |
| --- | --- | --- |
| [Round 5](#round-5-open-findings) 2, runtime target behind a stub | Fixed by rule A, and by rule B for the `__class__` change | `92e363b`, `7312f96` |
| Round 5 findings 3–5, star setter, rebound `len`, `_` | Fixed by rule B | `7312f96` |
| [Round 6](#round-6-findings) 1, descriptor through `super` | Fixed by rule B | `7312f96` |
| Round 6 finding 2, class changed by its own module | Fixed by rule B | `7312f96` |
| Round 6 finding 3, revisited module | Kept unresolved, as decision 1 permits. Initialization order is not proved. Both import orders are fixtures | `92e363b` |

### Rule A as implemented

`python_modules` resolves each import twice, through type surfaces and through
`.py` surfaces, and neither result authorizes the other. The name-and-role
comparison is gone. A stub's own bases and decorators resolve as types. A call
into a stub without an indexed `.py` states that reason. ADR 026 decision 1 is
revised.

**Also fixed.** Testing found a false fact for a class with a class keyword. A
class with `metaclass=M` counted as open in its own unit and as closed in every
other one, because the keyword leaves no base claim. `python.bases_closed` now
records it.

### Rule B as implemented

`src/frontends/python_confinement.zig` classifies each occurrence of a receiver
parameter, a constructed local, or a class by its syntactic position. A position
it does not recognize is an escape. It replaces the alias, `setattr`, and
`__dict__` passes. Differences from the proposal:

- **Stricter.** Any write to a class opens it, since a stored function or
  descriptor receives instances. A class attribute that is not a literal opens
  the class through `__set_name__` or `__get__`, except
  `dataclasses.field(...)` without `default` in a dataclass. So does a method
  decorator outside the allowlist, except a property accessor. `C.m()` needs the
  same confinement as `x.m()`.
- **Added.** A unit that changes or leaks a class it does not name
  (`type(y).pick = ...`, `o.__class__.pick = ...`, `S.__mro__[1].pick = ...`)
  opens its classes and its own method calls. The added probes produced false
  facts without it.
- **Wider.** `cls(...)`, rebinding the receiver (`self = None`), and a fixed list
  of dunder calls such as `self.__repr__()` are neutral.
- **Grammar.** The pinned grammar reads `type(x).a = v` as a PEP 695 alias, so
  that shape is an explicit escape.

The labels `python.dynamic_instance_attrs` and `python.mutates_class` are
replaced by `python.receiver_open` and `python.receiver_reads`.

### Coverage changes

- Six assertions in the round 3 and round 4 tests changed. Four `keep()` calls on
  classes that alias `self` are now unresolved, under decision 4. Two
  already-unresolved calls have a new reason.
- On 594 files of the CPython 3.14 standard library (tests, `site-packages`, and
  `idlelib` excluded), current facts went from 53,636 at `9ff6690` to 53,444. The
  total stayed at 102,574 assertions. Cold indexing took 132 s before and 141 s
  after, in one run each of a Debug build. No process failed.

### Verification

- `zig fmt --check build.zig src tests` passed.
  `zig build test test-mcp preview-gate --summary all` exited 0 with 37/37
  steps, 435 tests passed and 2 skipped. Zig 0.16.0. Afterwards only the
  allocation-failure fixture and ADR text changed, and `zig build test` passed
  22/22 steps with 428 tests passed and 2 skipped.
- The fixtures of the new table tests ran on CPython 3.12 and 3.14. Every
  expected target was called. In five withheld cases CPython did call the
  declared method: a metaclass with no effect, the first pass of a loop, an unused
  `return self`, and an instance or class given only to `print`. The withheld
  module revisit calls `leaf.actual` in one import order and raises
  `ImportError` in the other.
- The step 1 cycle scenarios, including the edit into and out of the cycle, still
  answer and match a fresh index where they edit files. An edit that opens or
  closes a provider class updates its reader.
- The allocation-failure test now covers the new summaries.

### Residual risk

- Changes made by another unit, `globals()["C"]`, frame and closure-cell
  introspection, and `builtins` rebinding stay outside the rule. A probe with
  `globals()['C'].pick = ...` still gives a fact, which ADR 015 names as its
  boundary.
- The confinement list is sound only as far as each neutral position is. Review
  should attack `classify`, `classifyClass`, and `callable_dunders`.

## Review round 7, 2026-12-02

Reviewed `92e363b` and `7312f96` against `9ff6690`.
**Acceptance is `blocked`.** The original round 5 probes and the two P1
examples from round 6 pass. The permitted module-revisit case remains
unresolved and paired re-export cycles still terminate. The findings below
reproduced on both builds. The runtime outcomes agree on CPython 3.12.12 and
3.14.3.

### Round 7 findings

1. **P1 — A nested parameter annotation can leak the enclosing receiver.**
   In `C.__init__(self)`, define `def nested(self: patch(self)): pass`
   and then read `nested.__annotations__`. Let `patch(o)` assign
   `o.pick = replacement` and return `int`. CPython evaluates the
   annotation using the enclosing `self`, at definition in 3.12 and on
   the annotation read in 3.14. For `x = C(); x.pick()`, CPython calls
   `replacement` and the graph reports `C.pick`. The walk skips the
   nested body when a parameter shadows the receiver and descends only
   into defaults. Visit parameter and return annotations in their
   enclosing scope as well.
   [Nested scope skip](../../src/frontends/python_confinement.zig#L465) ·
   [Default-only walk](../../src/frontends/python_confinement.zig#L135)
2. **P1 — Reading a classmethod can pass its class to an unknown
   callable.** Let `C` define `@classmethod def expose(cls)` and an
   instance method `pick`. At module level, call `patch(C.expose)`;
   in `patch(bound)`, assign `bound.__self__.pick = replacement`.
   CPython selects `replacement` for `x = C(); x.pick()`, while the
   graph publishes `C.pick`. Class-leak collection discards the read of
   `C` and tries to resolve the outer `C.expose` expression as a class
   directly. Carry evidence of the class exposed by the bound method and
   open that class when the method escapes.
   [Class read handling](../../src/frontends/python_confinement.zig#L652) ·
   [Leak target resolution](../../src/frontends/python.zig#L1118)
3. **P1 — A write later in a method erases evidence of an inherited bound
   method read.** Let `Base` define `hook(self)`. In
   `C(Base).__init__`, call `patch(self.hook)` and then assign
   `self.hook = 0`. The helper assigns
   `bound.__self__.pick = replacement` and `C` defines its own
   `pick`. CPython calls `replacement`; the graph reports `C.pick`.
   The summary drops a read if the class assigns the name and declares
   no method with that name in its own body. Preserve the read until MRO
   lookup and binding order establish that it refers to plain data.
   [Read filtering](../../src/frontends/python_confinement.zig#L431) ·
   [Class summary](../../src/frontends/python.zig#L1517)
4. **P1 — Method lookup compares an unmangled private definition with an
   externally written attribute.** With `class C` declaring
   `def __pick(self)`, CPython raises `AttributeError` for
   `x.__pick()` in a module-level function, while the graph emits a
   fact to `C.__pick`. The runtime spelling `x._C__pick()` calls
   the declared method and is unresolved on the reviewed revision.
   Use the declaring class and lexical access scope to compare runtime
   spellings while retaining the declaration's source name and identity.
   [Exact method name comparison](../../src/frontends/python.zig#L2881)
5. **P2 — A type-only package hook suppresses a real runtime submodule.**
   In `pkg/__init__.pyi`, declare `__getattr__`. Leave the paired
   `pkg/__init__.py` empty, or omit it for an implicit namespace package.
   With `pkg/sub.py` defining `ping`, CPython resolves
   `from pkg import sub; sub.ping()` to the real submodule. The graph
   returns unresolved because the fallback checks the union of stub and
   runtime bindings. Editing only the stub changes the graph's runtime
   result and leaves the CPython result constant. Take fallback metadata
   from the selected lookup mode and preserve the runtime hook as a
   negative control.
   [Merged package bindings](../../src/frontends/python_modules.zig#L762) ·
   [Fallback hook check](../../src/frontends/python.zig#L3176)

### Implementation quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Round 7 findings 1–4 reproduce false call facts. |
| Supported coverage | 0 | Round 7 finding 5 loses an exact runtime submodule call because of a type-only declaration. |
| Incremental equivalence | 2 | The paired cycle, the stub-only edit, and edits that open and restore a runtime provider class matched fresh indexing at each state. |
| Failure handling | 2 | Paired cycles terminate during cold indexing and sync. The full suite including the allocation-failure tests passed. |

### Fix assessment

| Earlier finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and evidence |
| --- | --- | --- | --- | --- | --- |
| Round 5 finding 2, runtime target behind a stub | 2 | 2 | 0 | 2 | The original mismatched re-export now points to the implementation and runtime class mutation blocks the instance call. Stub-only calls retain their type reference. Round 7 finding 5 shows that submodule fallback still mixes the lookup modes. |
| Round 5 finding 3, star-expanded setter | 2 | 2 | 2 | 2 | Fixed. Both a star-expanded method replacement and a star-expanded `__class__` write withhold the old call fact. Unaffected direct instance calls still resolve. |
| Round 5 finding 4, rebound `len` | 2 | 2 | 2 | 2 | Fixed. Both the module-level and local binding of `len` block the false fact. Read-only `vars` with the builtin retains the call fact. |
| Round 5 finding 5, receiver aliased as `_` | 2 | 2 | 2 | 2 | Fixed. Assignment and loop target variants now block the fact. Assignment to an unrelated object named `_` still permits the correct call. |
| Round 6 finding 1, descriptor reached through `super` | 2 | 2 | 2 | 2 | Fixed. Both implicit and two-argument `super` descriptor calls block exact dispatch. An ordinary `super().__init__()` path still resolves the inherited method. |
| Round 6 finding 2, same-unit class mutation | 1 | 2 | 0 | 2 | Open for the wider confinement rule. Direct `setattr(C, ...)` now blocks the old fact, and a confined class still resolves. A bound classmethod can still expose `C` under round 7 finding 2. |
| Round 6 finding 3, module revisit | N/A | N/A | N/A | N/A | Accepted coverage boundary. Both import orders stay unresolved, as documented in ADR 026 and agreed in round 6. |

### Round 7 scores

Using the weighting and rounding recorded in [round 3](#round-3-scores).

| Assessment | Rubric points | Score |
| --- | --- | --- |
| Reviewed implementation | 4 / 8 | 6 / 10 |
| Fixes reviewed in this round | 43 / 48 | 9 / 10 |

The work has completed seven reviews and six fix cycles. Plan acceptance is
`blocked` by the four confirmed false call facts above.

### Round 7 verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all` exited 0 with
  37/37 build steps, 435 tests passed and 2 skipped.
- Compared local MCP builds of `9ff6690` and `7312f96`. The round 7
  findings and neutral-position controls were run on CPython 3.12.12
  and 3.14.3. Replayed round 5 and 6 controls and edit sequences against
  the reviewed binary. Noncyclic paired imports now target `.py`,
  while the stub-only annotation still resolves to `.pyi`.
- The standard library count and timings in [cycle 6](#coverage-changes)
  are the recorded single-run Debug measurements. The review reproduced
  the fixture results and full test lane.

## Fix cycle 7, 2026-12-02

Status: reviewed in [round 8](#review-round-8-2026-12-03).

For round 7 finding 5, type and runtime lookups now
choose providers independently, so a stub can neither provide nor block a
runtime module. Tests cover a stub hook beside an empty package, a namespace
package, and a plain stub module, with a runtime hook as the negative control.

**Found and fixed, P1.** Inside `class C`, a bare `__f()` means `_C__f` in
CPython, and the graph recorded a fact to the module's `__f`. Names written in a
class body now resolve under their mangled spelling.

### Self-review of method calls

Before patching round 7 findings 1–4, eight neighboring probes were run on
`7312f96` with CPython 3.14.3. Six more gave a false fact to `C.pick`, all P1 and
open:

| Probe | Why the rule misses it |
| --- | --- |
| A dataclass base has a field `pick`, and the caller passes a function for it | The generated `__init__` writes `self.pick` |
| `patch(C.mro())` | `mro` comes from the metaclass, not the MRO |
| `patch(C[int])`, which holds `C` in `__origin__` | A subscripted class counts as confined |
| A decorator reads `f.__annotations__["v"]` of `def f(v: C)` | An annotation stores the class |
| A function imports `C` again as `K` and assigns `K.pick` | Only module-level imports are tracked |
| `patch(type(y).expose)` for a classmethod `expose` | Same cause as finding 2, through an unnamed class |

The seventh false fact was the private global above. The eighth probe, a local
`functools.py`, matched CPython.

### What the method-call facts are worth

Distinct facts per unit, receiver kind, and method name that the method lookup
established on `1e2fb2e`:

| Corpus | Files | Current facts | `C.m()` | `x.m()` | Two-argument `super` |
| --- | --- | --- | --- | --- | --- |
| CPython 3.14 standard library | 594 | 53,444 | 10 | 15 | 0 |
| 11 installed packages, including pydantic, langchain_core, and urllib3 | 740 | 42,972 | 6 | 21 | 0 |

These 52 facts are about 0.05% of the facts in both corpora. The second corpus is
a local selection, and neither is a random sample of Python code.
`python_confinement.zig` exists only for them, and they account for round 7
findings 1–4 and the six probes above.

### Decision for this cycle: withhold Python method targets

The operator selected `CALLS unresolved` for Python method dispatch in
Plan 029. Apply it to instance and class calls, including `self.m()`,
`cls.m()`, `C.m()`, `super().m()`, and `super(A, x).m()`. Record the call
site, the written method name, and a reason that states the coverage
boundary. The four method findings from round 7 and the six self-review
probes above remain open until this change is implemented and reviewed.

Keep method definitions, type and base-class references, and established
calls to functions in runtime `.py` modules, including `mod.f()` and
functions reached through a PEP 420 namespace package. Retain any
hierarchy analysis needed by those results. Remove confinement code and
metadata whose only use was to authorize method-call facts, after
checking their callers. Revise the method-call decisions in
[ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md#decision)
and [ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision),
and update the Python capability matrix with the new boundary.

#### Rationale

A call occurrence and its runtime target are separate claims. A false `fact`
makes impact analysis report a caller of the wrong definition and can lead a
consumer to edit the wrong code. An `unresolved` call retains the occurrence
and gives a reader a place to inspect. `semidx_references` can surface it as an
exact written-name match in the same language. Consumers use those mentions
as lookup leads and use established edges for verified incoming calls.
[Constitution §3](../../ARCHITECTURE_CONSTITUTION.md#3-exact-unresolved-and-approximate-knowledge-stay-distinct) ·
[MCP preview behavior](../mcp/local_preview.md#unresolved-mentions)

The confinement checks took roughly 740 lines on the reviewed revision.
Even after earlier regression tests passed, round 7 and self-review found
ten more cases that produced false method-call facts. Some follow directly
from code the index can see. Reading `C.expose` makes `C` accessible through
the bound classmethod's `__self__`. Excluding runtime mutation would still
leave the false target for an external `x.__pick()`, which raises
`AttributeError` because Python mangles the declared name. Continuing to add
checks means modeling more of Python's binding and dispatch semantics to
maintain the `fact` guarantee.
[Round 7 findings](#round-7-findings) · [Self-review](#self-review-of-method-calls)

Withholding method targets removes exact caller navigation for the methods
the graph previously resolved. The two local corpora yielded 52 emitted
method facts out of 96,416 total. That share describes the sampled graphs.
The value of these calls in a method-specific workflow and the fraction of
method call sites resolved correctly require separate measurements.
[Corpus counts](#what-the-method-call-facts-are-worth)

Other call-graph tools explicitly represent uncertainty about dispatch.
LLVM's basic call graph uses an external node for indirect calls without a
known callee. CodeQL's Java API distinguishes the statically selected
callee from possible runtime targets. PyCG computes sets of possible Python
callees and evaluates their precision and recall.
[LLVM call graph](https://llvm.org/doxygen/CallGraph_8cpp_source.html) ·
[CodeQL call graph](https://codeql.github.com/docs/codeql-language-guides/navigating-the-call-graph/) ·
[PyCG](https://arxiv.org/abs/2103.00587)

If a method navigation or impact-analysis workflow needs more coverage,
evaluate a separate `approximate` result for possible callees. Each candidate
needs evidence tied to the call site, such as a receiver type and lookup
through its MRO. Measure precision and recall on representative Python
method call sites and check whether candidates help users complete that
workflow. Any future `fact` still requires an established runtime target.

**Acceptance checks**

- Replay the open method probes and a formerly resolved example of each
  dispatch form. Check that each retains an unresolved call occurrence
  with its reason and has no fact edge to a method.
- Verify the existing `unresolved_mentions` behavior using a matching
  written method name. The occurrence appears as an unresolved mention
  and contributes no incoming call relationship to the method.
  [MCP preview behavior](../mcp/local_preview.md#unresolved-mentions)
- Verify that direct and module-qualified functions, explicit re-exports,
  method declarations, and type and base-class references still resolve
  where supported. The runtime package lookup fix in `2509357` remains
  independently reviewable. Preserve its stub-only and runtime
  `__getattr__` controls and the bare private-name mangling regression test.
- Compare incremental and fresh results on a changed method-call fixture,
  then run the Plan 029 test, MCP, and preview-gate checks.

### Implementation of the decision

[ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved)
owns the rule. ADR 024, ADR 026, the capability matrix, and `MEMORY.md` follow it.

| Finding | Disposition | Commit |
| --- | --- | --- |
| [Round 7](#round-7-findings) 1–4 and the six method probes above | Fixed by withdrawal: the call has no target | `471c939`, `95bbd52` |
| Round 7 finding 5, stub hook blocks a real submodule | Fixed separately, as a rule A defect | `2509357` |
| Private global inside a class body | Fixed | `2509357` |

- **Removed.** `python_confinement.zig`, constructor and `super` receiver
  inference, method lookup, and the labels `python.instance_assigned`,
  `python.receiver_reads`, and `python.receiver_open`. `471c939` removes 1,806
  lines and adds 217. The C3 order remains for type references such as `Box[int]`.
- **Also changed.** A decorator written as `@C.m` no longer records a reference,
  because it used the same lookup.

| Acceptance check | Evidence |
| --- | --- |
| Open probes and each dispatch form stay unresolved with a reason | The method-call table tests, and "python method dispatch forms keep a call, a name, and a reason across edits". Every table case also checks that no call fact targets a method. All 79 probe programs from cycles 5–7, replayed on the tree committed as `471c939`, gave no method fact |
| Matching names appear in `unresolved_mentions` | Replayed over MCP: 76 of 78 unresolved table cases. The two module-revisit cases have no definition named `ping` to match |
| Functions, re-exports, declarations, and type references still resolve | Ten positive table cases. CPython 3.12 and 3.14 called the nine function targets. `C()` has no Python frame to observe. The controls from `2509357` pass |
| Incremental and fresh results agree | The dispatch-form test removes and restores the provider's method and checks both indexes. The step 1 cycle scenarios match too |
| Plan lanes | `zig fmt --check build.zig src tests` passed. `zig build test test-mcp preview-gate --summary all`: 37/37 steps, 436 tests passed and 2 skipped. Zig 0.16.0 |

On the two corpora, facts went from 53,444 to 53,410 and from 42,972 to 42,913,
with the same number of assertions. The 93 lost facts are occurrences, while the
52 above are distinct names per unit. The difference was not itemized. Timings
varied too much between runs to compare.

**For review.** Rule A now carries every cross-unit Python call fact. Useful
targets are the independent type and runtime provider lookup, package fallback to
submodules, and private-name mangling. Module attributes changed at run time
(`mod.f = other`) stay outside, as in ADR 015.

## Review round 8, 2026-12-03

**Acceptance is `blocked`.** Independently reviewed fix cycle 7 (`2509357`,
`471c939`, `95bbd52`) against `7312f96`. Built the current checkout at
`28de63d`, which has the same frontend and fixture source as `95bbd52`.
The method-call withdrawal and the split of package metadata by lookup mode
pass their original reproductions. Two P1 false call facts remain open.

### Round 8 findings

1. **P1 — Private-name lookup checks local shadowing before mangling.**
   In `reader.py`, give the module `def _C__f(): return "GLOBAL"` and
   class `C` the method `def run(self, _C__f): return __f()`. Calling
   `C().run(lambda: "PARAM")` returns `PARAM` on both tested CPython
   versions. `semidx_context` on `C.run` shows a `calls` fact targeting
   the module definition `reader.py:_C__f`. With this exact input,
   `7312f96` returned unresolved. The same regression establishes a wrong
   cross-unit target with `import provider as _C__mod` at module scope and
   `def run(self, _C__mod): return __mod.ping()` against an argument
   with its own `ping`. The opposite spelling (`__f` as the parameter,
   `_C__f()` at the call) was already wrong at `7312f96`. Renaming the
   parameter out of the way makes the module fact correct, and restoring it
   leaves the same false fact in both synced and fresh indexes. Compare
   normalized call and local binding names in the declaring lexical scope,
   for both bare calls and attribute roots. Preserve written spellings in
   the evidence and retain an unshadowed positive control.
   [Bare name](../../src/frontends/python.zig#L2330) ·
   [Attribute receiver](../../src/frontends/python.zig#L2397) ·
   [CPython private-name mangling](https://docs.python.org/3.14/reference/expressions.html#private-name-mangling)
2. **P1 — Dotted imports use the indexed module even if a package init
   binds that member to another module.** With both `pkg/sub.py` and
   `pkg/other.py` defining `ping`, put `from . import sub` followed by
   `from . import other as sub` in `pkg/__init__.py`. In `reader.py`, use
   `import pkg.sub as alias` and `import pkg.sub` and call `alias.ping()`
   and `pkg.sub.ping()` from separate functions. CPython runs
   `pkg/other.py::ping` for both. `semidx_context` reports `calls` facts
   targeting `pkg/sub.py::ping` on both revisions. An empty initializer
   is the positive control. Restoring the conflicting imports changes
   CPython's target and both the synced and fresh graphs still report
   `pkg/sub.py::ping`. Dotted lookup checks whether each ancestor is a package, then
   uses the imported dotted spelling as a provider key. Check that the
   runtime package bindings along that path permit the observed object,
   withhold the fact on a competing binding, and retain reader dependencies
   on each consulted initializer. Apply the check to both dotted import forms.
   [Dotted lookup](../../src/frontends/python.zig#L2431) ·
   [Ancestor validation](../../src/frontends/python.zig#L2230) ·
   [Existing package-member guard](../../src/frontends/python.zig#L2464)

### Implementation and fix quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Both findings publish a `calls` fact to a definition CPython does not call. |
| Supported coverage | 2 | Exact same-file and cross-unit function controls, `.pyi` annotation targets, and PEP 420 `from pkg import sub` pass. Method designators remain available to `unresolved_mentions`. |
| Incremental equivalence | 2 | Fresh and synced contexts agree after stub edits, provider removal and restoration, paired re-export cycle and recovery, local parameter edits, package binding edits, and method provider edits. The two findings also reproduce on a fresh index. |
| Failure handling | 2 | The paired-stub import cycle terminates on sync, yields unresolved, and recovers to the exact target. The full lane, including allocation-failure and preview recovery tests, passes. |

| Earlier finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and independent evidence |
| --- | --- | --- | --- | --- | --- |
| Round 7 findings 1–4 (scored per finding) | 2 | 2 | 2 | 2 | Fixed by withdrawal. The nested annotation, bound classmethod, inherited bound method, and external private attribute reproduced the old method facts. Each now emits one unresolved call matching the written method name through MCP. Instance, imported class, and module-qualified class dispatch all stay unresolved together while `C()` retains its class fact. |
| Round 7 finding 5, stub hook blocks runtime submodule | 2 | 2 | 2 | 2 | Fixed. Changing the stub hook to a competing stub member leaves the runtime target intact. A runtime hook blocks fallback. A namespace package beside `pkg.pyi` still reaches the real submodule. |
| Cycle 7 private global correction | 1 | 2 | 0 | 2 | Original reproduction fixed. With only the unmangled global `__f`, the method no longer publishes the old fact. A real `_C__f` stays exact without a local shadow. Finding 1 shows the local name check still uses written forms. |

Using the [round 3 weighting](#round-3-scores), the implementation scores
6 / 8 (**8 / 10**) and the fixes score 45 / 48 (**9 / 10**). Plan acceptance
remains blocked after seven completed fix cycles. The next cycle is driven
by the private-name regression and the previously unrecorded dotted-import
defect. The implementation score describes the reviewed scope only.

### Verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` passed.
  `zig build test test-mcp preview-gate --summary all` exited 0 with
  37/37 build steps, 436 tests passed and 2 skipped.
- Ran the two local MCP binaries over independent temporary fixture roots.
  Compared `semidx_context` and `semidx_references` after `semidx_sync`,
  with fresh server processes as the edit oracle. Checked runtime outcomes
  with `python3.12 -I -B` (3.12.12) and `python3.14 -I -B` (3.14.3).
  A paired stub retains its type reference when the runtime provider is
  removed. A paired re-export chain switched targets after a runtime-only
  edit. A plain `pkg.py` blocks fallback and removing it restores the
  namespace target.
- The corpus counts and timings in cycle 7 were outside this verification.
  The approved dynamic-dispatch boundary and the module-initialization
  revisit boundary remain the acceptance criteria for those cases.

## Fix cycle 8, 2026-12-03

Status: reviewed in [round 9](#review-round-9-2026-12-03), commit `e60acd8`.

Both findings were first reproduced with CPython 3.12.2 and 3.14.3 beside the graph.
Neighboring probes on the same build then showed more false facts with the same
causes, so the fixes are rules and not cases.

### Findings and rules

| Finding | Cause | Rule now | Disposition |
| --- | --- | --- | --- |
| [Round 8](#round-8-findings) 1, private names | Locals were compared in written spelling and module names in runtime spelling | Every binding and every use is compared in runtime spelling, in the scope it is written in | Fixed |
| [Round 8](#round-8-findings) 2, dotted imports | The dotted spelling was used as a provider key | Each package initializer on the path must leave the attribute to its submodule | Fixed |
| Self-review, P1: references ignored enclosing scopes | Decorators and annotations looked only at module names | They read the class scope and type parameters first | Found and fixed |
| Self-review, P1: package name and submodule share a name | `def sub()` in `pkg/__init__.py` was exported although importing `pkg.sub` rebinds it | Such a name is withheld, unless the initializer binds it by importing from that submodule | Found and fixed |

[ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision)
owns the rules.

False facts the neighboring probes found on `b1dc596`, all covered by a test that
fails there:

- **Private names.** `global __f` inside a class rebinds `_C__f`, also in a nested
  class and in a provider. `(__f := x)` and a local `def __f` hide `_C__f()`. In class
  `C`, `pkg.__sub.ping()` reads `pkg._C__sub`.
- **Enclosing scopes.** `@dec` and an annotation resolved to the module name when the
  class binds it. So did `T` in `def run[T]` and a call to a class type parameter.
- **Package attributes.** `import *` or a rebound middle segment of `a.b.c` left the
  same false target. `from .sub import sub` did so for `import pkg.sub as s`.
- **Contested names.** `import pkg.sub` and then `pkg.sub()` raises `TypeError` when
  the initializer defines `sub`. The graph gave a fact, also through a re-export, a
  chain, and a namespace subdirectory.

### Invalidation

An initializer reads a hint key for each name it binds, and a `.py` unit carries one
key for each package member on its path. Adding, removing, or moving a submodule
therefore reanalyzes only initializers that bind that name, and their changed exports
reach the readers. The edit tests compare every step with a fresh index, including a
namespace subdirectory and both directions of a move.

### Coverage changes

Withheld now, although one runtime order would be correct:

- `import pkg.sub as s` when the initializer binds `sub` to a value first. Loading the
  submodule later replaces that value.
- A function in an initializer beside a same-named submodule that nothing imports.
- `import pkg.sub as sub` inside `pkg/__init__.py`, then a call through `sub`.

Every outgoing relationship of every definition was compared between `b1dc596` and
`e60acd8` on four corpora.

| Corpus | Relationships | Facts among them | Lost | New |
| --- | --- | --- | --- | --- |
| click | 6,228 | 1,913 | 0 | 0 |
| rich | 8,172 | 2,253 | 0 | 0 |
| Installed packages, 740 files | 45,898 | 9,440 | 1 | 0 |
| CPython 3.14 standard library, 594 files | 55,113 | 7,606 | 0 | 0 |

The lost one is `def _config(self) -> _config.ConfigWrapper` in pydantic. In a
minimal copy, CPython 3.12 reads the module `_config` and 3.14 reads the method and
raises `AttributeError`.

Calls written at module level start from the file and are outside this comparison.
The unresolved totals over both large corpora did not change. The recorded fact total
rose by 18 and 81 there, and the relationships above show no new fact. The published
revision also rose, from 892 to 903 on the standard library. The likely source is
bookkeeping for definitions in initializers analyzed a second time, which was not
itemized.

Cold indexing with a release build took 1.66 s before and 1.99 s after on the
installed packages, and 1.73 s and 1.86 s on the standard library. Each is a single
run.

### Verification

| Check | Result |
| --- | --- |
| New tests on the `b1dc596` source | All six integration tests fail, each in its first case or step that depends on a fix |
| `zig fmt --check build.zig src tests` | Passed |
| `zig build test test-mcp preview-gate --summary all` | Exit 0, 37/37 steps, 443 tests passed, 2 skipped. Zig 0.16.0 |
| CPython 3.12.2 and 3.14.3 beside the graph | In every probe the graph either names the function CPython called or stays unresolved |
| Re-export cycle scenarios from cycle 5 | No failure and no difference from a fresh index |
| [Plan 030 baseline](030_python_method_call_candidates_progress.md#results) | Both query sets give the same output as before the change |

### For review

- The submodule check covers attributes that a package initializer binds in source.
  Attributes set from other modules stay outside, as in ADR 015.
- Identifiers are compared as bytes. CPython also applies NFKC normalization, so two
  spellings of one non-ASCII name are not matched. This was noted at submission.
  [Round 9](#round-9-findings) records the runtime evidence.

## Review round 9, 2026-12-03

**Acceptance is `blocked`.** Independently compared the Python source at
`e60acd8` (checkout `c795f57`) with `b1dc596`. Both round 8 P1 reproductions
pass on the new source. The findings below reproduce on both revisions.

### Round 9 findings

1. **P1 — NFKC-equivalent bindings publish false call targets.** With
   `def K(): return "GLOBAL"` and `def run(K): return K()`, call
   `run(lambda: "PARAM")`. CPython normalizes U+212A KELVIN SIGN to `K`
   and returns `PARAM`. `semidx_context` on `run` publishes a `calls`
   fact to the module's `reader.py:K`. Two module definitions `def K()`
   and `def K()` also yield a fact to the first although CPython calls
   the second. The package guard has the same gap. With `from . import K`
   and `from . import other as K` in `pkg/__init__.py`, both
   `import pkg.K as alias; alias.ping()` and
   `import pkg.K; pkg.K.ping()` call `pkg/other.py:ping`, while the graph
   targets `pkg/K.py:ping`. The fix-cycle note identified the byte
   comparison. These probes establish false facts even when the call
   site is entirely ASCII. Compare semantic identifier keys after NFKC
   and then private-name mangling, or withhold facts where a normalization
   collision is possible. Preserve the spelling and range of source
   evidence. Normalize identifiers as syntax, with separate handling of
   literal strings and physical source paths.
   [Local and module matching](../../src/frontends/python.zig#L2460) ·
   [Package member comparison](../../src/frontends/python.zig#L2376) ·
   [Python lexical normalization](https://docs.python.org/3.14/reference/lexical_analysis.html#non-ascii-characters-in-names)
2. **P1 — `Optional` unwrapping skips the enclosing annotation scope.**
   Import `Optional` from `typing`, define classes `A` and `B`, and let
   `Hook.__class_getitem__` return `B`. In class `C`, put
   `Optional = Hook` and `def run(self) -> Optional[A]: pass`.
   On both CPython versions, `C.run.__annotations__["return"] is B`.
   The graph emits a type `references` fact to `A` by treating the
   expression as stdlib `Optional`. Removing the class binding gives the
   intended `Optional[A]` and retains the correct fact to `A`. Restoring
   the binding leaves the false fact in both synced and fresh graphs.
   `def run[Optional](x: Optional[A]): pass` shows the same bypass with a
   type parameter. CPython raises `TypeError` when evaluating that annotation.
   Check the same normalized lexical scope for the wrapper or its receiver
   before recognizing the stdlib shortcut. Keep the unshadowed wrapper as
   a positive control. This is a remaining gap in the cycle's annotation
   scope fix.
   [Wrapper recognition](../../src/frontends/python.zig#L1878) ·
   [Unwrapping](../../src/frontends/python.zig#L2042) ·
   [Python annotation scopes](https://docs.python.org/3.14/reference/executionmodel.html#annotation-scopes)
3. **P2 — A stub-only dotted import authorizes a fact through the root
   package.** With `pkg/__init__.py` defining `ping`, `pkg/sub.pyi` as the
   only `sub` provider, and `import pkg.sub` followed by
   `def run(): return pkg.ping()`, CPython raises `ModuleNotFoundError`
   before the reader binds `pkg`. Both graph builds publish a `calls`
   fact to the initializer's `ping`. Adding `pkg/sub.py` makes the fact
   correct. Removing the file leaves the same fact in synced and fresh
   graphs. The import stores the root module and full dotted target, and
   the root-only receiver branch inspects just the root. Validate the
   import path before treating its root as bound and keep a dependency on
   its runtime availability. Test a runtime submodule, an implicit
   namespace package, and the stub-only case.
   [Import binding](../../src/frontends/python.zig#L1481) ·
   [Root receiver branch](../../src/frontends/python.zig#L2561)

### Implementation and fix quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | The new reproductions publish false call or type facts. |
| Supported coverage | 2 | Unshadowed private globals and dotted calls still resolve; `from pkg.sub import ping` reads the runtime module; and the `.pyi`/PEP 420 and ordinary `Optional[A]` controls pass. |
| Incremental equivalence | 2 | Fresh and synced results matched at each checked edit. This includes replacing and restoring a package binding, adding and removing a submodule, Unicode parameter changes, and adding or removing the class binding of `Optional`. The findings reproduce in a fresh index. |
| Failure handling | 2 | Full suite passes including allocation-failure coverage for contested names and preview recovery. The runtime hook and stub-only leaf controls still withhold their targets. |

| Earlier finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and independent evidence |
| --- | --- | --- | --- | --- | --- |
| Round 8 P1 1, private names | 2 | 2 | 2 | 2 | Fixed for the reported ASCII normalization. Both spellings of a local parameter and the attribute receiver remain unresolved. A private local function shadows the global, and an unshadowed mangled global remains a fact. Finding 1 identifies a distinct lexical normalization step. |
| Round 8 P1 2, dotted imports | 2 | 2 | 2 | 2 | Fixed for the reported package binding. Alias and non-alias calls both withhold their targets with an explicit competing binding, including a rebound intermediate segment. An empty initializer restores both facts. Finding 3 is on the root-only receiver branch. |
| Cycle 8 self-review, enclosing scopes | 1 | 2 | 0 | 2 | The plain method decorator and bare annotation no longer name the shadowed module functions or classes. The stdlib wrapper shortcut still bypasses that lookup under finding 2. An ordinary `Optional[A]` retains the type fact. |
| Cycle 8 self-review, contested package names | 2 | 2 | 2 | 2 | Fixed. `pkg.sub()` after `import pkg.sub` no longer targets the initializer's same-named function. The contested coverage guard follows adding and removing `pkg/sub.py`, and re-exporting the function from that same submodule preserves the exact target. |

Using the [round 3 weighting](#round-3-scores), the implementation scores
6 / 8 (**8 / 10**) and the fixes score 29 / 32 (**9 / 10**). Eight fix cycles
have now been reviewed. The next cycle is driven by the remaining annotation
scope gap and the newly confirmed Unicode and import-path defects. The review
found no regression relative to `b1dc596` in these probes.

### Verification

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0 and
  `zig fmt --check build.zig src tests` passed.
  `zig build install test test-mcp preview-gate --summary all` exited 0
  with 49/49 build steps, 443 tests passed and 2 skipped.
- Replayed temporary fixtures through `semidx_context` and
  `semidx_references` on local builds of both revisions, with `semidx_sync`
  followed by a new server process as the fresh-index oracle.
  Runtime observations used `python3.12 -I -B` (3.12.12) and
  `python3.14 -I -B` (3.14.3). The method-call controls retained
  `unresolved_mentions` and the constructor fact.
- The corpus relationship counts, single-run timings, and Plan 030 baseline
  comparison in cycle 8 were outside this verification.

## Acceptance boundary agreed, 2026-12-03

After nine reviews and eight reviewed fix cycles, the operator agreed to set
the [final acceptance boundary](../plans/029_python_level_4_type_checking_generics_stubs_and_coverage.md#final-acceptance-boundary)
before the next correction. Both round 8 reproductions pass. The three
[round 9 findings](#round-9-findings) reproduced on the earlier revision and
remain open for the next fix cycle. The plan now names the evidence required
to publish a fact, paired positive controls, edit checks, and the stop rule
for the independent acceptance review. Acceptance remains `blocked` pending
that evidence.

## Fix cycle 9, 2026-12-03

Status: reviewed in [round 10](#review-round-10-2026-12-03). Commits `d78c36d` and `aa095be`. `34cc176`
belongs to the [3.15.2 check](#cpython-3152-check-2026-12-03).

The [acceptance boundary](#acceptance-boundary-agreed-2026-12-03) was committed while this
cycle was under way and was read only after `52118f1`. `aa095be` aligns the work with it.
The numbers below are for `aa095be`, unless a row says otherwise.

Each finding was reproduced with CPython 3.12.2 and 3.14.3 beside the graph, in a set of
81 probes with neighbors and controls. The round 9 reproductions ran on the `e60acd8`
source and on the fixed build. They showed more false facts on `c71182b` with the same causes.

### Findings and rules

| Finding | Cause | Rule now | Disposition |
| --- | --- | --- | --- |
| [Round 9](#round-9-findings) 1, NFKC | Identifiers are compared as bytes | A unit with an identifier that NFKC may change has open names, like a unit with `import *` | Fixed by withholding |
| [Round 9](#round-9-findings) 2, `Optional` | The stdlib shortcuts looked only at module bindings | `KnownNames` answers every stdlib and builtin shortcut from the scope that reads the name | Fixed |
| [Round 9](#round-9-findings) 3, dotted import | The root was treated as bound whatever the path held | `import a.b` binds `a` only if each module on the path parses and `a.b` is a `.py` module or a namespace package with a `.py` unit below it | Fixed |
| Self-review, P1: path over two source roots | `pkg/__init__.py` at the root and `src/pkg/sub.py` counted as one package, while CPython raises `ModuleNotFoundError` | A path through a regular package stays in its source root. This also covers `from pkg.sub import f`, aliases, and re-exports | Found and fixed |
| Self-review, P1: indexed module with a stdlib name | `typing.py`, `dataclasses.py`, or `functools.py` in the index was taken for the stdlib | The shortcuts need the name to be absent from the index | Found and fixed |
| Self-review, P1: `A \| None` with a metaclass `__or__` | The wrapper was removed without asking the class | The class hierarchy must be closed | Found and fixed |
| Self-review, P1: wrapper around an alias | `X: TypeAlias = Box` and then `X[int]` recorded the reference before the check | The check runs where the reference is recorded, with the wrappers of every alias on the way | Found and fixed |
| Self-review, P1: package name beside a non-ASCII submodule or a directory of stubs | Neither counted as a member in the cycle 8 rule | Both count, and a non-ASCII path segment that NFKC keeps is a module name | Found and fixed |

[ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision) owns
the rules. An accepted test expected a fact for `type MyBox = Box` and `MyBox[int]`.
CPython 3.12 and 3.14 raise `TypeError` there, so the fixture now subscripts the
`TypeAlias` form instead and uses the `type` statement for the plain alias.

### Invalidation

`import a.b` also reads the member key `a.b/`, which the units at or below the member
carry. Adding, removing, or moving a module or a directory reaches the readers. Every
edit test compares `sync` with a fresh index after each step. They cover the load path,
a `functools.py` that appears and leaves, a parameter, a duplicate definition, and a
package member under an equivalent spelling, and the bindings that shadow `Optional` and
`typing`.

### Two defects of this cycle, fixed before the commit

The first two builds read freed memory: a context pointer into a by-value parameter,
and a slice of the binding list taken before the list grew. Indexing the standard
library crashed. With the second defect put back, every other test still passes and a
new one, which has enough classes for the list to grow, fails. The first has no test of
its own, because the context is now stored by value.

### Coverage changes

Every outgoing relationship of every file and definition was compared between
`e60acd8` and the new source. Unlike in cycle 8, this includes module-level calls.

| Corpus | Relationships before | Facts among them | Lost | New |
| --- | --- | --- | --- | --- |
| click | 6,405 | 1,947 | 1 | 0 |
| rich | 9,854 | 2,700 | 4 | 0 |
| Installed packages, 740 files | 47,071 | 9,741 | 268 | 0 |
| CPython 3.14 standard library, 594 files | 57,313 | 8,149 | 105 | 6 |

- **287 of the lost facts are `X | None` annotations** whose class has an open hierarchy.
  They were not checked one by one. `Optional[X]` and plain `X` are not affected. In the
  installed packages, 200 of the 268 name a `TypedDict` and 32 a `NamedTuple`. Their
  stdlib metaclasses could be recognized like `Protocol` and `ABC`, which would return
  most of these facts. That is coverage work and was not added here.
- **90 are in the standard library corpus**, where `dataclasses.py`, `functools.py`,
  `typing.py`, and `abc.py` are ordinary indexed modules. Six base classes now resolve
  to `abc.py`.
- **1 is `import collections.abc`**, which CPython serves from `sys.modules`.

No identifier that NFKC changes was found in about 37,000 local Python files, except in
two of CPython's own tests.

Cold indexing, five runs each, median: 1.99 s before and 2.04 s after on the installed
packages, 1.86 s and 1.93 s on the standard library.

The table was taken before `aa095be`. That commit changed no relationship on click and rich
and no fact or unresolved total on the two large corpora.

### Verification

| Check | Result |
| --- | --- |
| New tests on the `c71182b` source | The four integration tests of `d78c36d` fail. The tests added later were not run there |
| `zig fmt --check build.zig src tests` | Passed |
| `zig build test test-mcp preview-gate --summary all` | Exit 0, 37/37 steps, 450 tests passed, 2 skipped. Zig 0.16.0 |
| The stable character table against `unicodedata` 15.0.0 and 16.0.0 | 27 ranges, about 83,000 identifier characters, none unstable. NFKC changed none of 300,000 random strings |
| ReleaseSafe build over the four corpora | Exit 0 |
| Cycle 8 probes on both builds | Same output, except the wording of one reason |
| [Plan 030 baseline](030_python_method_call_candidates_progress.md#results) | Both query sets give the same output as before |

### Against the acceptance boundary

| Check | Evidence in `tests/vertical_slice_test.zig` |
| --- | --- |
| Name binding | "python names that Unicode normalization may change are never facts", with edits of all three places. The round 8 private-name shadows and the attribute receiver are in "python names bound in an enclosing scope hide module bindings under their runtime spelling" |
| Dotted import | "python import of a dotted module binds its root only when the module is there", with `from pkg.sub import ping`, the namespace path, and edits. Both round 8 package cases are in "python dotted imports follow the attributes package initializers leave" |
| Annotation scope | "python type wrappers mean the stdlib name only where the annotation reads it" and "python edits that shadow Optional remove the type reference and match a fresh index" |
| Existing method boundary | "python method calls stay unresolved in every known counterexample and control" and "python method dispatch forms keep a call, a name, and a reason across edits", both unchanged |

### For review

- A changeable identifier anywhere in a unit withholds all of its module names, also
  names that it cannot spell. ADR 026 gives the reason.
- A directory that holds only stubs is importable in CPython, and `pkg.ping()` after
  `import pkg.sub` would be correct there. It is withheld, because the boundary and ADR 026
  accept no stub as runtime evidence. The same directory does contest a package name.
- Three changes go past the boundary's minimum. A non-ASCII module path that NFKC keeps now
  resolves, which the contested-name rule needed. `X | None` asks the class hierarchy.
  Wrappers are checked through aliases. Each closes a false fact reproduced on CPython.
- A submodule that raises while it runs also leaves `a` unbound. Source evidence does
  not settle that in general, and it is not checked.
- Source in an encoding other than UTF-8 was not probed.

## CPython 3.15.2 check, 2026-12-03

The operator asked to recheck the coverage on Python 3.15 and to pin the release.
python.org lists 3.15.2 as the latest stable release. The schedule in PEP 790 places
3.15.3 on 2026-12-08. 3.15.2 was built from the python.org source archive, whose SHA-256
matched the published one, outside the repository. The locally installed 3.15.0 was not
used.

### Runs

| Scenario set | Result |
| --- | --- |
| Tables in `tests/vertical_slice_test.zig` at `aa095be`: 171 cases, 69 states of the edit tests, 20 wrapper annotations, 8 scope annotations | 3.14.3 and 3.15.2 give the same calls, exceptions, and annotations in 267 of 268. The difference is the `__lazy_modules__` case below, which the graph withholds. Each recorded call target that a Python frame can show was called, 69 on each of 3.12.2, 3.14.3, and 3.15.2. A class without `__init__` has no frame, and one edit state has no reader yet |
| 143 probes of cycles 8 and 9 | Same outcome. Four differ in text: import machinery frames, the `repr` of an alias, an error hint, and a fake `functools.py` that breaks other stdlib imports earlier on 3.15. The graph withholds that call |
| Stable identifier ranges against `unicodedata` 17.0.0 | No unstable character in 27 ranges |
| Standard library of 3.15.2 without its tests, 694 files | 27 files end as `analysis_failed`. All 27 use `lazy import` or `lazy from`. On 3.14.3 none of 656 files fails |

The unit tests in `src/frontends/root.zig` were not run through an interpreter.

### New syntax and the pinned grammar (tree-sitter-python v0.25.0)

| Construct | Grammar |
| --- | --- |
| `lazy import m`, `lazy from m import n` (PEP 810) | Does not parse. The unit is `analysis_failed` and has no Python assertion |
| `{**d for d in ds}` (PEP 798) | Does not parse, same outcome |
| `[*x for x in xs]`, `{*x for x in xs}`, `(*x for x in xs)` (PEP 798) | Parses |
| `lazy` as an ordinary name | Parses |
| `__lazy_modules__ = [...]` with ordinary imports | Parses |

The grammar's `master` branch has no `lazy` either, so there is no release to move to.
Any unit that uses the keyword loses all its Python facts until the grammar covers it.

### Finding

**P1 — `__lazy_modules__` made a package re-export a false fact on 3.15.** With
`__lazy_modules__ = ["pkg.sub"]` and `from .sub import sub` in `pkg/__init__.py`, and
`import pkg.sub` before `from pkg import sub` in the reader, `sub()` raises `TypeError` on
3.15.2. It calls the function on 3.12 and 3.14, which ignore the list. The graph gave a
fact. Fixed in `34cc176`: an initializer with `__lazy_modules__` no longer counts as
loading the submodule first, so the name is contested. The same re-export without
`import pkg.sub` is correct on 3.15 and is withheld too. No file in the four corpora uses
`__lazy_modules__`.

### Not established

- The global modes `-X lazy_imports=all`, `PYTHON_LAZY_IMPORTS`, and
  `sys.set_lazy_imports` are not visible in source. One re-export scenario under
  `-X lazy_imports=all` behaved like the default mode. Nothing else was tried.
- With a deferred `from p import f`, another module can replace `p.f` before the first
  use. That is the run-time rebinding boundary of
  [ADR 015](../adr/015_add_minimal_python_frontend.md).

### Pin

`pinned_python_version` is `3.15.2`. `scripts/check-python-release.sh` reports it, and
[tooling.md](../agent-policy/tooling.md#python-frontend-addendum) owns the rule for
moving it. No build lane, hook, or index step calls the script. Its exit codes were
exercised for a match (0), a difference (2), an unreachable network (1), and a wrong
argument (1).

## Review round 10, 2026-12-03

**Acceptance is `blocked`.** Reviewed `aa095be` at checkout `3ba7d4b` against
`e60acd8` using the [final acceptance matrix](../plans/029_python_level_4_type_checking_generics_stubs_and_coverage.md#final-acceptance-boundary).
The three original round 9 reproductions pass. The remaining blocker concerns
runtime load validation for an already covered import form.

### Acceptance finding

**P2 — A `from` import or re-export can give a call fact through an
unparseable package initializer.** In `pkg/__init__.py`, put `x = = 1`.
Define `ping` in `pkg/sub.py`. In `reader.py`, write
`from pkg.sub import ping` and `def run(): return ping()`. All three tested
CPython versions raise `SyntaxError` before the import binds `ping`, while
`semidx_context` on `run` publishes a current `calls` fact to
`pkg/sub.py::ping`. The same fact survives when `top.py` re-exports `ping`
and the reader imports from `top`. Both paths reproduce on `e60acd8` and
`aa095be`. Starting with a valid initializer, breaking it and repairing it
gives the same target in fresh and synced indexes at every step. The fact
is correct only when the initializer is valid.

The root-binding path checks `unparsed` in `checkImportLoads`. Direct `from`
lookups and re-export traversal check ancestor package shape, availability,
and source root without checking this known parse result. Carry the runtime
parse gate into both ancestor walks, withhold the target on an unparseable
initializer, and verify removal and restoration after `sync`. Retain the
positive `from pkg.sub import ping` control with a valid initializer that
binds `sub` to another object. That import takes the actual module. Preserve
independent `.pyi` type lookup.
[Direct ancestor check](../../src/frontends/python.zig#L2322) ·
[Existing load check](../../src/frontends/python.zig#L2354) ·
[Re-export ancestor check](../../src/frontends/python_modules.zig#L734)

### Implementation and fix quality

| Criterion | Score | Independent evidence |
| --- | --- | --- |
| Semantic correctness | 0 | The acceptance finding records a runtime fact through a statically failed load path. |
| Supported coverage | 2 | Ordinary and private calls, both unshadowed `Optional` forms, namespace and dotted imports, `.pyi` annotations, and the method boundary matched the matrix. |
| Incremental equivalence | 2 | Fresh and synced results matched for Unicode, package attributes, provider availability, annotation scope, and method edits. The acceptance finding also reproduces from scratch. |
| Failure handling | 1 | The preview gate passed, an unparseable leaf withholds the target, and 3.15 grammar failures publish diagnostics or keep edited claims stale. The direct and relayed `from` path still publishes a current fact through an unparseable ancestor. |

| Round 9 finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition and independent evidence |
| --- | --- | --- | --- | --- | --- |
| NFKC-equivalent names | 2 | 2 | 2 | 2 | Fixed. The Kelvin-sign parameter, duplicate definition, and package rebinding with both dotted import forms withhold the false targets. Removing the competing binding restores the ordinary fact. |
| Shadowed `Optional` | 2 | 2 | 2 | 2 | Fixed. Class and type-parameter shadowing withhold the shortcut's type fact. A shadowed `typing` receiver also withholds it. Both unshadowed spellings keep the type fact. |
| Stub-only dotted import root | 2 | 2 | 0 | 2 | Original reproduction fixed. Adding and removing a runtime submodule restores and withdraws the fact. A same-root implicit namespace keeps the fact, and a cross-root namespace under a regular package withholds it. The related `from` path still misses the parse guard. |

Using the [round 3 weighting](#round-3-scores), the implementation scores
5 / 8 (**7 / 10**) and the three reviewed fixes score 22 / 24 (**9 / 10**).
Nine fix cycles have been reviewed. The next cycle is limited to the one
runtime load blocker under the existing acceptance boundary. Its original
cause predates cycle 9.

### Verification and scope

- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` passed.
  `zig build install test test-mcp preview-gate --summary all` exited 0 with
  49/49 build steps, 450 tests passed and 2 skipped.
- Compared local MCP builds of both revisions using temporary fixtures.
  Runtime controls used CPython 3.12.12, 3.14.3, and the separately built
  3.15.2. The `__lazy_modules__` reproduction called the function on 3.12 and
  3.14 and raised `TypeError` on 3.15.2. The new build withholds that fact and
  restores it when the lazy declaration is removed. `sync` and fresh indexing
  agree in both states.
- CPython 3.15.2 compiles `lazy import`, `lazy from`, and dict-comprehension
  unpacking. The pinned grammar reports `analysis_failed` on cold indexing
  and keeps prior claims stale after the edit. `check-python-release.sh --latest`
  exited 0 and reported the 3.15.2 pin equal to upstream. The coverage matrix
  describes this partial grammar coverage.
- The corpus totals, timings, and complete 268-case interpreter run remain
  executor evidence. Recovering `X | None` facts for `TypedDict` and
  `NamedTuple` is coverage work outside the agreed Plan 029 acceptance scope.

## Fix cycle 10, 2026-12-03

Status: fixed in `04144eb` and accepted in [round 11](#review-round-11-2026-12-03).
The operator limited this
cycle to the [round 10 finding](#acceptance-finding). The recovery of `X | None` facts for
`TypedDict` and `NamedTuple` became
[follow-up 027](../followups/027_python_union_annotations_on_typeddict_and_namedtuple.md).

### Finding and rule

| Finding | Cause | Rule now | Disposition |
| --- | --- | --- | --- |
| [Round 10](#acceptance-finding), P2: a `from` import or re-export through a package that does not parse | Only `checkImportLoads` read the parse result, and only for `import a.b`. The ancestor walks of `from` lookups (`checkAncestorPackages`) and of re-exports (`checkAncestorsPermitted`) checked package shape, providers, and source root | Both walks withhold the target when the unit that the lookup reads for an ancestor does not parse. `checkImportLoads` now checks only the imported module itself, because its ancestors pass through the same walk | Fixed |

[ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision) owns
the rule. A runtime lookup reads the `.py` initializer and a type lookup the paired
stub, so neither blocks the other.

### Tests

"python from imports and re-exports give no fact through a package that does not
parse" in `tests/vertical_slice_test.zig`:

- **Withheld.** A direct `from pkg.sub import ping`, a re-export, a re-export of a
  re-export, and both forms below a middle package that does not parse.
- **Positive controls.** A valid initializer that binds `sub = object()` keeps the
  fact for the direct and the relayed reader, because `from` takes the loaded module.
  A stub initializer that does not parse keeps the call.
- **Independent stub lookup.** A `.py` initializer that does not parse keeps the type
  reference through the paired stub and withholds the call. A stub initializer that
  does not parse does the reverse.
- **Edits.** Valid, then a syntax error, then valid again, for the direct and the
  relayed reader, with `sync` compared against a fresh index after each step.

On the unfixed source the test fails at its first case. With the check disabled in
`checkAncestorPackages`, the direct case fails, and so does the existing "unparsable
middle package" case, which now relies on the same walk. With the check disabled in
`checkAncestorsPermitted`, the re-export case fails.

### MCP and CPython

A ReleaseSafe `semidx-mcp` served a root that was edited in place, with `semidx_sync`
after each step. A fresh server indexed a copy at each step. For the direct and the
relayed reader, all six steps gave the same calls in both. CPython 3.12.2, 3.14.3, and
3.15.2 raised `SyntaxError` at the broken step and called `pkg/sub.py::ping` at both
valid steps. The graph published that fact at the valid steps and an unresolved call at
the broken step. The relayed reader's reason is the generic "module `top` does not
export ...", because re-export traversal returns no reason of its own.

### Coverage changes

Every outgoing relationship of every file and definition was compared between
`ce79ec1`, whose source is that of `aa095be`, and `04144eb`.

| Corpus | Relationships | Facts among them | Lost | New | Reason changed only |
| --- | --- | --- | --- | --- | --- |
| click | 6,404 | 1,946 | 0 | 0 | 0 |
| rich | 9,850 | 2,696 | 0 | 0 | 0 |
| Installed packages | 46,803 | 9,473 | 0 | 0 | 0 |
| CPython 3.14 standard library | 57,290 | 8,050 | 0 | 0 | 0 |
| CPython 3.15.2 standard library, 694 files | 60,045 | 7,326 | 1 | 0 | 34 |

In 3.15.2 the initializers of `collections`, `ctypes`, `pathlib`, and
`concurrent.futures` use `lazy import`, which the pinned grammar does not parse. The lost
fact is a call to `ctypes/wintypes.py::_COORD` from `_pyrepl/windows_console.py`. CPython
3.15 parses that initializer, so this fact was true and is lost to the grammar, not
corrected. The 34 other relationships were already unresolved and now give the parse
reason.

The [Plan 030 baseline](030_python_method_call_candidates_progress.md#results) gives the
same output on `04144eb`.

### Verification

| Check | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.16.0 |
| `zig fmt --check build.zig src tests` | Passed |
| `zig build test test-mcp preview-gate --summary all` | Exit 0, 37/37 steps, 451 tests passed, 2 skipped |

### For review

- An initializer that parses but raises while it runs still leaves the fact in place.
  Source evidence does not settle that in general, as noted in fix cycle 9.
- In a codebase written for CPython 3.15, a package initializer with `lazy import` now
  withholds every import of the modules below it, until the pinned grammar parses
  `lazy`.

## Review round 11, 2026-12-03

**Acceptance is `accepted`.** The accepted source revision is `04144eb`, checked
at `fd2c9e2` against the previous source at `ce79ec1`. The
[final acceptance matrix](../plans/029_python_level_4_type_checking_generics_stubs_and_coverage.md#final-acceptance-boundary)
passed with no in-scope blocker. Closure follows eleven review rounds and
ten completed fix cycles.

### Independent verification

- The round 10 reproduction on `ce79ec1` gives a current call fact through a
  syntactically invalid package initializer in both the direct and re-export
  readers. On `04144eb`, both readers give `fact → unresolved → fact` across a
  valid initializer, a syntax error, and the restored initializer. Cold and
  synced results agree at each step. A second probe gives the same outcome for
  a broken middle package and a two-hop re-export. A valid initializer that
  binds a competing package attribute preserves the `from` target.
- Separately edited `pkg/__init__.py` and `pkg/__init__.pyi` across valid and
  malformed states. With the `.py` initializer broken, the call becomes
  unresolved and the annotation keeps its `.pyi` target. With the `.pyi`
  initializer broken, the annotation has no type fact and the call still
  targets `.py`. Fresh indexing and `semidx_sync` agree throughout.
- Replayed the NFKC package shadow, private-name, `typing.Optional`, stub-only
  dotted import, and method-designator controls. Removing a shadow or adding a
  runtime provider restores the expected fact. Re-adding a shadow or removing
  the provider withholds it. Unresolved method sites still appear in
  `unresolved_mentions`. Constructors and module-qualified function controls
  keep their facts.
- CPython 3.12.12, 3.14.3, and 3.15.2 agree on the original import reproduction
  and valid controls. The `__lazy_modules__` control still withholds the call
  whose binding differs on 3.15.2. The 3.15 grammar exclusions are recorded in
  the [capability matrix](../spec/capability_matrix.md#python).
- `./scripts/check-zig-version.sh` confirmed Zig 0.16.0.
  `zig fmt --check build.zig src tests` passed.
  `zig build install test test-mcp preview-gate --summary all` exited 0 with
  49/49 steps and 451 tests passed, 2 skipped. The corpus counts and Plan 030
  baseline comparison in cycle 10 remain execution evidence.

### Implementation and fix quality

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Both import paths withhold the call fact when any checked ancestor fails to parse, with independent type lookup. |
| Supported coverage | 2 | Valid direct and relayed imports retain their exact target. Package attribute and method-boundary controls pass. |
| Incremental equivalence | 2 | Direct imports, nested re-exports, and independent `.py` and `.pyi` edits match fresh indexing. |
| Failure handling | 2 | A parse failure withholds the affected call without publishing stale or partial results. The preview recovery gate passes. |

| Finding | Root cause | Before and after | Neighboring counterexample | Positive control | Disposition |
| --- | --- | --- | --- | --- | --- |
| Round 10 P2 | 2 | 2 | 2 | 2 | Fixed in both ancestor walks. Reproduced on `ce79ec1`, verified on `04144eb`. Broken middle packages and separate stub failures exercise the same rule. Valid `from` imports through a competing package attribute still resolve. |

Using the [round 3 weighting](#round-3-scores), the reviewed implementation
and the fix score 8 / 8 each (**10 / 10**) for this acceptance scope.

The re-export fallback still uses a general unresolved reason. Recovery of
`X | None` coverage for `TypedDict` and `NamedTuple` remains in
[follow-up 027](../followups/027_python_union_annotations_on_typeddict_and_namedtuple.md).
This review closes [follow-up 022](../followups/022_python_cross_unit_and_attribute_calls.md)
under the method-dispatch boundary in ADR 025.

`scripts/check-register-status.sh` passes after reconciling the Python ADR and
follow-up entries. `scripts/check-plan-status.sh` still reports the pre-existing
`active` values on Plans 027 and 028.
