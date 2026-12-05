---
title: "Python X | None annotations on TypedDict and NamedTuple classes"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-03"
---

# Python `X | None` Annotations On `TypedDict` And `NamedTuple` Classes

## Classification

`coverage_gap`

## Source

[Plan 029 fix cycle 9](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#coverage-changes)
measured the loss, and
[review round 10](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#verification-and-scope)
placed its recovery outside Plan 029. On 2026-12-03 the operator made it a separate
coverage task.

## Current Behavior

`T | None` calls `__or__` on the metaclass of `T`. So
[ADR 026](../adr/026_python_type_checking_generics_stubs_and_coverage.md#decision)
names `T` in such an annotation only when the class hierarchy of `T` is closed. A
class with a `TypedDict` or `NamedTuple` base has an open hierarchy, and the type
reference is withheld with a reason. `Optional[T]` and a plain `T` still give the
fact.

In the corpus of installed packages, fix cycle 9 withheld 268 facts. 200 name a
`TypedDict` class and 32 name a `NamedTuple` class. The other corpora are not broken
down this way.

## Deferral

Recognizing these bases adds coverage. It does not fix a false fact, and the final
acceptance boundary of Plan 029 leaves new annotation coverage to separate work.

## Evidence So Far

One script was run on CPython 3.12.2, 3.14.3, and 3.15.2 on 2026-12-03. It is not a
test and has not been reviewed. On all three versions:

- A class with a `typing.TypedDict` base has the metaclass `typing._TypedDictMeta`.
  That metaclass defines no `__or__` of its own and inherits the one from `type`.
- A class with a `typing.NamedTuple` base has the metaclass `type`.
- A subclass of a `NamedTuple` class can name its own metaclass, as in
  `class Q(P, metaclass=M)`, and then `Q | None` calls `M.__or__`.

The run did not cover `typing_extensions` or a `metaclass` keyword on a `TypedDict`
subclass.

## Acceptance Direction

- Before relying on either base, confirm its metaclass on the pinned CPython and on
  the other versions the tests compare against.
- Treat a `TypedDict` or `NamedTuple` base the way `Protocol` and `ABC` are treated
  now, as a base that keeps the hierarchy closed. Apply this only where `KnownNames`
  establishes that the scope reading the name reaches the `typing` import, and only
  when no indexed module is named `typing`.
- Keep the fact withheld whenever `__or__` may be replaced:
  - a `metaclass` keyword anywhere in the hierarchy;
  - a base name that is shadowed, or bound to a class from another module, such as
    `typing_extensions`, until that module's metaclass is confirmed on its own;
  - any other open base.
- Changes made at run time, such as assigning `typing._TypedDictMeta.__or__`, stay
  under the run-time rebinding boundary of
  [ADR 015](../adr/015_add_minimal_python_frontend.md).
- Measure the recovered facts on the corpora of fix cycle 9. Report the facts that
  remain withheld, with their reasons.

## Required Tests

Run every case on CPython beside the graph.

- **Recovered.** `A | None`, with `A` a `TypedDict` class, a `NamedTuple` class, or a
  subclass of either, gives the fact.
- **`__or__` replaced, so withheld:**
  - `class Q(P, metaclass=M)`, where `M` defines `__or__`;
  - `TypedDict` or `NamedTuple` bound to a local class whose metaclass defines
    `__or__`;
  - the name imported from a module other than the stdlib `typing`, including an
    indexed `typing.py`;
  - each shadowing scope that the round 9 `Optional` cases cover.
- **Edits.** Add and remove the `metaclass` keyword, and add and remove the shadowing
  binding. Compare `sync` with a fresh index after each step.
