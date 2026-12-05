---
title: "Test whether listing same-module Python calls first helps in long name lists"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-03"
summary: "Test, on a new query set with long same-name lists, whether putting unresolved Python calls from the declaration's own module first helps a reader find real callers."
origin: "conversation"
claims: "none"
related: ["docs/plans/030_python_method_call_candidates.md", "docs/reports/030_python_method_call_candidates_progress.md", "docs/reports/030_python_method_call_candidates_evidence/README.md", "docs/mcp/local_preview.md", "docs/adr/025_python_mro_super_typed_receivers_and_reexports.md"]
promote_when: "A maintainer selects this experiment for a plan that fixes the list-length cutoff, the success thresholds, and a new labeled query set before any result order is compared."
---

# 008: Test whether listing same-module Python calls first helps in long name lists

[Plan 030](../plans/030_python_method_call_candidates.md) closed after Stage 0. Most
of its queries had short lists, and 13 of 24 already started with a real caller.
Long lists leave more room for a better order.

## Hypothesis

For a Python method declaration whose `unresolved_mentions` list is long, listing
the calls written in the declaration's own module first helps a reader find real
callers.

## Experiment

- **Queries.** Build and label a new set with long lists only. Fix the cutoff first.
  More than 50 mentions is a natural choice, because 50 is the default
  `mention_limit`. The Plan 030 queries were already seen, so use them to check the
  tooling and not to accept the result.
- **Variants.** Compare the current order with the same list reordered so that
  same-module calls come first. Keep the current order within each group.
- **Measures.** Report how soon the first real call appears, and how many of all
  known calls fall in the first 50. Count known calls outside the name list too.
- **Tooling.** `semidx-method-eval` selects anchors, prints name buckets, and reports
  the first measure. It needs the reordered variant and the second measure.

## Boundaries

The order changes what a reader opens first. Every mention keeps its `unresolved`
category and names no target, and the order establishes no relationship
([constitution §1 and §3](../../ARCHITECTURE_CONSTITUTION.md#3-exact-unresolved-and-approximate-knowledge-stay-distinct)).

A caller may live in another module. Both labeled callers of `Lines.append` in rich
are in `rich/text.py`, while the method is declared in `rich/containers.py`. A
same-module call may also belong to another class with the same method name.
