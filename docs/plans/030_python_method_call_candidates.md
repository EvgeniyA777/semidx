---
title: "Plan 030: Python method call candidates"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-03"
---

# Plan 030 — Python Method Call Candidates

**Outcome, 2026-12-03:** closed after Stage 0 by the operator. A perfect shortlist
reaches a 0% median reduction on the frozen queries, against the 30% threshold.
Stages 1 and 2 were not started, so no candidate producer or MCP option exists and
the precision and coverage of a producer were not measured. See the
[closure](../reports/030_python_method_call_candidates_progress.md#closure-2026-12-03).

## Goal

Starting at a Python method declaration, help a user or agent open fewer
unrelated same-name calls before finding a real caller. Keep the runtime target
of Python method dispatch unresolved and offer possible targets with evidence
from the receiver and method lookup. Evaluate against the full
`unresolved_mentions` workflow on the same revision and queries.

The Plan 029 counts motivate the comparison. The 52 count measures distinct
facts per unit, receiver kind, and method name. The 93 count is the total
reduction in fact occurrences across the two corpora after withdrawal and the
accompanying fixes. Neither count measures navigation quality.
[Plan 029 evidence](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#implementation-of-the-decision)

Sourcegraph exposes indexed symbol references and same-name search. Pyright
filters incoming calls by name and then checks the declaration its evaluator
selects. PyCG measures both precision and recall of the possible targets it
finds. These are precedents for a navigation feature with an independently
measured coverage boundary.
[Sourcegraph navigation](https://sourcegraph.com/docs/code-navigation#navigation-types) ·
[Pyright call hierarchy](https://github.com/microsoft/pyright/blob/main/packages/pyright-internal/src/languageService/callHierarchyProvider.ts#L504) ·
[PyCG evaluation](https://arxiv.org/abs/2103.00587)

## Scope And Result Contract

- Keep a single unresolved `CALLS` per method call site with its written name,
  range, and reason. Keep existing exact-name `unresolved_mentions`, graph
  counts, `resolution=fact`, traversal, and proven function calls intact.
  [ADR 025](../adr/025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved) ·
  [MCP reference behavior](../mcp/local_preview.md#unresolved-mentions)
- The Python frontend may attach one approximate candidate to that call
  assertion. It records a target declaration, the receiver evidence, the
  static lookup basis and supporting source locations, and uses the enclosing
  assertion's producer and freshness. The candidate is graph-owned evidence
  and contributes zero relationships or traversable edges. Use a descriptive
  basis. Reserve numeric scores for a future calibrated model.
- Start with `x.m()` where `x` is either a simply annotated parameter `x: C`
  with no assignment to that binding in its function, or a local assigned
  by a plain `x = C()` immediately before the call in the same block. Resolve
  `C` to a single class in `.py` using existing local and runtime module
  lookup. For annotations, require that the runtime lookup agrees with the
  type lookup. Use the first declaration of `m` in a closed C3 MRO. Require an
  ordinary undecorated method with the same written name and usable evidence
  for the first binding. A duplicate, an earlier non-method binding, or
  uncertainty about class-body bindings on that lookup path leaves the call
  with its unresolved assertion.
- Leave `self`, `cls`, `super`, `C.m()`, computed callees, private names,
  generic or union receivers, stub-only providers and `TYPE_CHECKING`-only
  receivers for later evaluation. This slice also leaves escape analysis,
  runtime tracing in the product, external analyzers, and other languages
  out of scope. Even a plain constructor or annotation is static evidence
  about the receiver. The actual object and callable can differ at runtime.
- In the opt-in MCP preview, `semidx_references` accepts
  `include_method_candidates=true` for incoming queries. Return a separate
  `method_candidates` list from the same published snapshot, keyed by the
  chosen declaration's identity. Each item has an explicit `approximate`
  category, the original assertion ID, call-site range, target, producer,
  freshness and basis even in compact output. Use the existing Python
  designator bucket and filter by candidate target. Deduplicate by assertion
  ID. Return up to 20 items in deterministic path and source-offset order,
  with total and truncation even when the byte budget cuts the results. The
  list requires `resolution=any` or `resolution=approximate` and is absent from
  existing requests and fact-only output. Only current candidate evidence is
  eligible for the preview. An explicit candidate request on a server without
  the experimental option returns an invalid-parameters error with the reason.
  Existing visits via `unresolved_mentions` remain available independently.

## Stages

### 0 — Establish The Baseline

Start after the coverage change in [Plan 029](029_python_level_4_type_checking_generics_stubs_and_coverage.md)
passes independent review. On 2026-12-03 the operator waived this condition and
asked to start on the unreviewed revision. If that review later changes Python
frontend behavior, take the baseline again before using its results. Link the
revision and create the
[progress log](../reports/030_python_method_call_candidates_progress.md) when
work starts. Use two locally available real Python repositories at pinned
revisions. Use at least 24 method anchors with confirmed callers, split
between frequent written names (at least ten mentions) and less frequent
names (two to nine mentions), across both repositories. Add at least six
anchors with ambiguous same-name calls or no confirmed callers as controls.
Freeze the queries, path scope, selection rule, response budgets and baseline
result order before running the candidate producer. Use the same source state
in both variants. Collect the full name bucket for labeling when the preview
list is truncated. Measure navigation effort with the lists and caps the
preview would return.

Label each call-site and target pair reachable, refuted, or unknown. A
reachable label requires a witnessed call or code evidence for a feasible
execution. A refuted label requires code evidence ruling the target out
within the assessed scope. Label reachable pairs outside the same-name result
where independent inspection or runtime evidence finds them. Exercise
dedicated synthetic dispatch fixtures on CPython 3.12 and 3.14 and record the
exact versions. Trace results establish only the calls observed in those
runs. Keep execution in the local evaluation harness. Use the version idea
for the fixture procedure.
[Version evidence proposal](../ideas/007_python_target_versions_and_cross_version_conformance.md)

Deliver the frozen query set, labels, an evaluation command and baseline
results in the progress log and its report-owned evidence. Report the number
of sites to inspect before the first verified caller and how many confirmed
callers the baseline exposes overall. If the corpora yield too few labeled
queries, record the gap and resume after collecting enough queries at a
recorded revision.

### 1 — Produce Candidates In A Local Experiment

Record the candidate shape and all eight answers to the constitutional
decision test in a new ADR before changing the graph. Keep the syntax call
in `emitCall`, Python-specific evidence and lookup in the Python frontend,
and validation and snapshot lifetime in the core. Start from
`src/frontends/python.zig`, `python_modules.zig`, and `python_hierarchy.zig`
(`computeMro`). Extend `src/core/contract.zig`, `model.zig`, and `reconcile.zig`
only as needed to carry and validate the candidate against the same snapshot.
Preserve the source and declaration identity model. Declare dependencies for
every external provider actually consulted, including a base-class provider
or a provider with no accepted target. Replay provider addition, loss, and
ambiguity through existing invalidation. Keep the producer gated by a local
experimental option, with default indexing free of candidate work.
[Constitution §§1, 3–8, 11](../../ARCHITECTURE_CONSTITUTION.md#11-architectural-decision-test)

Deliver tests and the local comparison of name-only results against up to 20
candidate sites followed by the remaining baseline sites, with each site
counted once. Use these initial pilot thresholds before seeing pilot results.

- Zero new method `fact` edges. The baseline call locations, names, reasons,
  declarations and exact graph results match on the same input.
- At least 90% precision among adjudicated candidate pairs, with at least 20
  adjudicated pairs and at most 20% of all suggested pairs unadjudicated.
  Report recall of the shortlist against all confirmed caller sites in the
  labeled set, including those absent from the name-only output.
- At least 30% median reduction in sites opened before finding the first
  verified caller across positive anchors. Measure the one-based rank of the
  first verified site and calculate the reduction against that anchor's
  baseline. A query with no verified result costs the full list plus one.
  Report frequent and less frequent names separately and verify that the
  fallback retains all verified baseline sites.

If the producer misses these thresholds, record the failed metric and close
the pilot with the feature disabled. Resume with a new hypothesis and a fresh
held-out query set. If it passes, proceed to the preview projection.

### 2 — Opt-In MCP Preview And Review

Expose the producer through the local MCP server option
`--python-method-candidates` and the explicit query option above. Extend
`src/mcp/tools.zig` at `references` and `docs/mcp/local_preview.md` with the
result shape and a paired baseline and candidate example. Restrict the
projection to recorded candidate evidence. Compare no-flag startup, normal
requests with the flag enabled, and explicit candidate requests. Freeze the
same queries, interleave baseline and candidate runs on the same machine,
and report three cold-index runs and p95 of at least 100 warm requests per
variant. For the pilot, the median cold-index time may increase by at most
10% and warm p95 by at most 20% on each evaluation repository. Keep the
projection local to the experiment if either budget is exceeded. Record
candidate counts, timings and any skipped checks in the progress log.

Review both the graph changes and the measured result before closing the
plan. Publish the scoped preview behavior in the capability matrix and
`MEMORY.md` once it ships, add the new ADR to the ADR register, and cross-link
it from ADR 025, which owns the unresolved dispatch decision.

## Acceptance Checks

| Risk | Verification |
| --- | --- |
| Same-name noise or speculative dispatch | Two unrelated same-name methods, inherited and overridden definitions, an earlier data binding, an unknown or rebound receiver, and a stub-only target. Verify both positive candidates and abstention. Replay the Plan 029 round 7 mutation and private-name probes. Every method call remains unresolved. |
| Stale or incorrectly reused evidence | Edit the receiver annotation, base list, or provider method, then delete and restore the provider and add a competing import provider. Compare `sync` to fresh indexing by source positions, declaration identities and basis. Existing identities survive unchanged declarations. |
| Mixed categories or counts | MCP tests for opt-in, compact basis, separate counts, fact-only queries, bounded responses and traversal. Verify that the same occurrence can be found through the candidate list and exact-name fallback while it remains one graph call assertion. |
| Regression in proven behavior | Replay direct and module-qualified calls, `.py` and `.pyi` separation, PEP 420 and established re-exports. |

Before Zig edits run `./scripts/check-zig-version.sh` for Zig 0.16.0. Run
focused frontend and MCP table cases first, then
`zig fmt --check build.zig src tests` and
`zig build test test-mcp preview-gate --summary all`. Record the exact
reproduction commands, revisions, benchmark data, review dispositions and
residual limits. Close with either an accepted opt-in preview and passing
evidence or a disabled experiment and the recorded gate that failed.
