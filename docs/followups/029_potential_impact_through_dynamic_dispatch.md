---
title: "Potential impact through dynamic dispatch"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-04"
---

# Potential Impact Through Dynamic Dispatch

## Classification

`semantic_limitation`

## Source

The design discussion for [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md)
identified the difference between finding a proven chain to a declaration and
asking which implementations runtime dispatch could reach after a change.

## Current Behavior

Confirmed `CALLS` identify declarations under each frontend's rules.
[Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md#goal-and-scope)
uses those facts to explain one path. Its unresolved example locates a place
where the index lacks a target. This still leaves questions such as whether a
call through `Base.run` could dispatch to `Child.run` unanswered by the path
query. Python method targets currently remain unresolved under
[ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved).

## Expected Benefit

Possible dispatch targets, with evidence for each candidate, can help reviewers
spot callers a change might affect and choose tests that exercise those call
sites. Which target actually runs still needs separate verification.

## Why Deferred

Possible dispatch targets need language-specific evidence and maintenance
across edits. First establish which real impact tasks remain unanswered after
Plan 032. [Plan 030's Python baseline](../reports/030_python_method_call_candidates_progress.md#closure-2026-12-03)
also shows why candidate work needs a targeted evaluation. Its candidate
producer did not reach implementation after the selected ranking metric missed
the admission threshold.

## Acceptance Direction

- Start evaluation with JVM virtual calls where the statically selected member
  and indexed hierarchy provide evidence for applicable overrides. Keep open
  or external hierarchies visible when they limit coverage. Qualify Java and
  Kotlin against their own rules and scopes. Java hierarchy evidence is
  described in [ADR 011](../adr/011_java_hierarchy_from_indexed_source.md),
  and Kotlin call coverage is described in
  [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md).
- Measure manually verified impact questions that an established path leaves
  unanswered. Record useful candidates, false positives, remaining unknowns,
  query cost and reanalysis after an override changes. If the evidence warrants
  a separate query, keep each candidate attributable to its producer, call site
  and dispatch evidence. Preserve the exact path contract and the name-match
  boundary in [ADR 003](../adr/003_reject_name_match_assertions.md).
- Treat Python as a separate evidence track. A written receiver annotation alone
  leaves override, rebinding and attribute lookup open. Reopen candidate design
  only with a new targeted evaluation of the impact task, using the existing
  Python dispatch cases as negative and positive controls.

## Required Tests

- Include compiler-confirmed virtual dispatch to an override and a stable
  static, private or final target. Keep same-name overloads, unrelated classes
  and out-of-scope providers from supplying unsupported candidates.
- Include open hierarchy and unavailable analysis cases. Their results must
  communicate incomplete coverage.
- Edit, add and remove an override, then compare candidate evidence after
  synchronization with a fresh index. Verify the established path result and
  its provenance for the same inputs.
- For any future Python producer, cover overridden and rebound receivers,
  instance attributes and lookup hooks alongside a verified positive case.
