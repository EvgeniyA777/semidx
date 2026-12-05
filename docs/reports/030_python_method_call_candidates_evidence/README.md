# Plan 030 Evaluation Evidence

Owned by the [Plan 030 progress log](../030_python_method_call_candidates_progress.md),
which describes the selection rule, the labels, and the results.

| File | Content |
| --- | --- |
| `click.json`, `rich.json` | Frozen query sets, schema `plan-030-queries-1` |
| `baseline.txt` | Output of `semidx-method-eval run` on both sets at the baseline revision |
| `dispatch.py` | Synthetic dispatch scenarios for CPython. It imports only the standard library |

A query set names its `corpus`, `repository`, `revision`, and `package` prefix, and
holds `anchors`. An anchor is one method declaration: `id`, `path`, `container`,
`name`, `line`, `stratum` (`frequent` or `less_frequent`), `role` (`positive` or
`control`), `sites`, and `outside` (confirmed callers the name bucket lacks).
`id` gives the corpus, the stratum, and the zero-based position in hash order.

A site is one unresolved Python claim that wrote the anchor's name: `path`, `line`,
`start_byte` and `end_byte` of its evidence, `label` (`reachable`, `refuted`, or
`unknown`), and `why`. The labels were written by reading the two repositories at
the recorded revisions. No code from those repositories was executed, and the query
sets hold no source text from them.
