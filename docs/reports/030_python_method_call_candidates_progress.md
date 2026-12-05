---
title: "Python method call candidates progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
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

## Stage 0: baseline, 2026-12-03

Status: complete. The operator closed the plan on its result, see
[Closure](#closure-2026-12-03).

### Frozen query sets

[Evidence directory](030_python_method_call_candidates_evidence/README.md). The
sets were labeled before any candidate producer existed.

- **Path scope.** The whole repository is indexed with default discovery, so call
  sites include tests and examples. Anchors come from `src/click/` and `rich/`.
- **Eligible declarations.** Python entities with role `method`, a name without a
  leading `__`, and at least two unresolved Python claims with that exact name.
  A name bucket of ten or more is `frequent`, two to nine is `less_frequent`.
  click has 21 and 80 eligible names, rich has 64 and 169.
- **Order.** SHA-256 of `plan-030:<corpus>:<path>:<container>:<name>`, ascending.
  Only the first declaration of each written name is kept.
- **Positives.** In each corpus and stratum, the first six declarations with a
  confirmed caller. That gives 24.
- **Controls.** In each corpus, over both strata, the first three unused
  declarations with no confirmed caller or with more than half of the bucket not
  reachable. That gives six. The three from click are ambiguous same-name buckets,
  the three from rich have no confirmed caller.
- **Response budget.** `semidx_references` by `entity_id` with default arguments:
  `mention_limit` 50 and `max_response_bytes` 32000. The byte budget cut
  `Group.invoke` to 48 of 508 mentions.

All 1,140 sites of the 30 buckets carry a label. `reachable` means the code shows
an execution in which the site runs this declaration's body, including one that
needs a Windows console or an optional subclass. The order and the sets are
reproducible with `semidx-method-eval anchors` and `sites`.

An AST pass over both corpora listed every non-call read of an anchor name. None
leads to a caller outside the name bucket, so every `outside` list is empty. Calls
made by the standard library or by other projects were not examined.

### Results

```text
zig build -Doptimize=ReleaseFast
zig-out/bin/semidx-method-eval run --root <clone> \
  --queries docs/reports/030_python_method_call_candidates_evidence/<corpus>.json
```

Two runs per corpus gave the same output. The cost is the one-based rank of the
first reachable site, or the list length plus one when the list holds none.

| Positive anchors | Count | Cost is already 1 | Median cost | Median reduction with a perfect shortlist |
| --- | --- | --- | --- | --- |
| Frequent names | 12 | 2 | 4 | 75.0% |
| Less frequent names | 12 | 11 | 1 | 0.0% |
| All | 24 | 13 | 1 | **0.0%** |

The baseline lists 119 of the 121 confirmed caller sites of the positive anchors.
The two it misses are callers of `Lines.append`, after 50 other `append` calls. The
largest costs are `Lines.append` (51), `RichHandler.render` (16), and
`MarkdownElement.on_text` (11).

The perfect shortlist is an upper bound. It puts a confirmed caller first whenever
the bucket holds one, and no producer can do better.

### Synthetic dispatch scenarios

[`dispatch.py`](030_python_method_call_candidates_evidence/dispatch.py) ran with
`-I -B` on CPython 3.12.2 and 3.14.3. The 16 scenarios gave the same calls on both.
They confirm the plan's boundary: an annotated parameter reached an override and an
unrelated object. `x = C()` followed by `x.m()` ran another class's method through
`__new__`, a metaclass `__call__`, an instance attribute, `__getattribute__`, or a
patched class.

### Verification

| Check | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.16.0 |
| `zig fmt --check build.zig src tests` | Passed |
| `zig build test test-mcp preview-gate --summary all` | Exit 0, 37/37 steps, 436 tests passed, 2 skipped |

Source behavior is unchanged from `95bbd52`. The only source additions are the
developer command `src/method_candidate_eval.zig` and its build step, which no lane
depends on.

### Limits

- One person labeled the sites, and the same person would write the producer. The
  labels were not checked independently.
- The selection uses two repositories and one hash order.
- The ceiling depends on 13 of 24 anchors having cost 1. If one of those labels were
  wrong the ceiling could reach 25%, still below the threshold. With two wrong it
  could reach 50%.

## Stop before Stage 1

Stage 1 requires at least a 30% median reduction across positive anchors. On the
frozen set a perfect shortlist reaches 0%, because 13 of the 24 baselines already
start with a confirmed caller. Any producer would miss this threshold, so building
one, with its ADR and its changes to the core contract, cannot pass the gate.

Changing the threshold, the anchors, or the metric after seeing the baseline is the
operator's decision. The frequent stratum alone leaves room for improvement, with a
75% ceiling over 12 anchors, and a gate limited to it would answer a narrower
question than the plan asks.

## Closure, 2026-12-03

The operator closed Plan 030 after Stage 0.

**Failed gate.** Even a perfect ranking gives a 0% improvement on the selected
metric, the median reduction in sites opened before the first verified caller. In
13 of the 24 positive queries the first result is already correct. The threshold
was 30%.

**Not measured.** The precision and coverage of a candidate producer remain
unknown, because Stage 1 was not reached. No producer, ADR, core contract change,
or MCP option was written, and indexing behaves as it did at `95bbd52`.

By reading the labels, the plan's initial receiver rule (`x: C`, or `x = C()` right
before the call) covers a confirmed caller for one of the ten frequent anchors
that had room to improve, `Layout.split`. This is an estimate from source, not a
producer result.

**Kept.** The evaluation command `semidx-method-eval`, the query sets with their
labels, the baseline output, and the dispatch scenarios stay in the repository, see
the [evidence directory](030_python_method_call_candidates_evidence/README.md).

**Next hypothesis.** [Idea 008](../ideas/008_rank_same_module_python_calls_first.md)
records a future experiment on long lists with a new query set. It does not
authorize work.

### Residual limits

- The labels were not checked independently. The ceiling sensitivity is under
  [Limits](#limits).
- Plan 029 fix cycle 7 still waits for independent review. If that review changes
  Python frontend behavior, take the baseline again before reusing these results.
  **Update, 2026-12-03:** that review blocked cycle 7, and
  [fix cycle 8](029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-8-2026-12-03)
  changed the frontend in `e60acd8`. Both query sets were run again on it and gave the
  same output, and so they did after
  [fix cycle 9](029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-9-2026-12-03)
  in `d78c36d`.

### Drift check at closure

`MEMORY.md` names the closed pilot. ADR 025, the capability matrix, and the MCP
reference stay as they are, because no behavior changed. `GLOSSARY.md` needs no
entry. The ADR register rows and the status of Plans 027 and 028, noted at the
start, remain open and belong to other plans.

### Verification

Documentation only since the recorded Stage 0 lanes. `scripts/check-plan-status.sh`
lists no drift for Plan 030.
