---
title: "Python method call candidates progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-03"
---

# 030: Python Method Call Candidates Progress

Log for [Plan 030](../plans/030_python_method_call_candidates.md).

## Start, 2026-12-03

| Item | State |
| --- | --- |
| Baseline revision | `95bbd52`, the last commit that changed source |
| Plan 029 independent review | Not done. [Fix cycle 7](029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-7-2026-12-02) is "fixed, pending review", and its author is the executor of this plan |
| Operator decision | Start now and waive the review condition. A review that changes Python frontend behavior invalidates the baseline below |
| Corpora | No suitable local Git repository was found, so the operator approved cloning two public ones. Their code is read and indexed, never executed |

### Corpora

| Corpus | Source | Revision | Python files |
| --- | --- | --- | --- |
| click | `https://github.com/pallets/click` | `08b803cf32ceb2ae6a772c62d5da42757a897d44` | 91 |
| rich | `https://github.com/Textualize/rich` | `3a109ccdffe5b2d0e30684a304fbd388e99ce57b` | 212 |

Neither holds a `.pyi` file. Neither was part of the Plan 029 method counts.

### Plan Readiness Gate

No hard fail remains. Scope and non-scope, the result contract, stage order,
thresholds, the stop rule after a missed threshold, and the verification commands
are explicit. The two open preconditions, independent review and the corpora, were
settled by the operator as recorded above.

Drift check at the start: ADR 003, ADR 010, and ADR 025 permit approximate
candidate evidence that establishes no relationship. The ADR register still lacks
rows for ADR 024–026, and Plans 027 and 028 carry the invalid status `active`. Both
were there before this plan and are recorded here as existing drift.

### Risk matrix

| Guarantee | Failure risk | Lowest sufficient level | Negative case |
| --- | --- | --- | --- |
| One unresolved `CALLS` per method call site | A candidate becomes a relationship or changes a count | Frontend and core tests | Candidate producer on and off over the same input |
| A candidate rests on receiver evidence and lookup | Same-name noise | Frontend table tests | Unrelated same name, override, earlier data binding, rebound receiver, stub-only target |
| Candidates follow edits | Stale evidence after a provider changes | Incremental and fresh comparison | Provider deleted, restored, and made ambiguous |
| Default indexing does no candidate work | Cost or output changes for every user | MCP tests and timings | No option given |
| The measured result is not tuned to the producer | Queries chosen to pass | Frozen queries and labels, committed before the producer exists | Controls without confirmed callers |
