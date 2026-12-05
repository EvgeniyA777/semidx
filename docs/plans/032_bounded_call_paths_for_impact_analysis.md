---
title: "Bounded call paths for impact analysis"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-04"
---

# 032: Bounded Call Paths For Impact Analysis

[Decision](../adr/027_explain_impact_with_bounded_call_paths.md)

Create and link `docs/reports/032_bounded_call_paths_for_impact_analysis_progress.md`
when implementation starts.

## Goal And Scope

Let an agent answer whether one known definition reaches another through a
chain of statically established calls, and show the source location behind each
hop. Start with one pair and one shortest path. For a change in `parseCurrency`
that may affect `handleInvoice`, search **from** `handleInvoice` **to**
`parseCurrency`. The order follows the calls in the code. For open-ended
exploration of callers, use `semidx_context` with `direction: "incoming"`.

This feature is a local MCP preview query. Its scope is current `CALLS` facts
between live, current definitions with current source-unit analysis. The path
represents static declaration reachability. Runtime execution and dispatch,
reflection, callback registration, data flow, type references, cycle reports,
all alternative routes and blast-radius enumeration are outside the query's
scope. Unresolved calls, approximate candidates, stale claims, ordinary
`REFERENCES` and guessed name matches cannot supply path steps. Coverage can
differ by language and construct. Kotlin paths can use calls as soon as their
frontend establishes them. This plan has no frontend-stage dependency.

## Preview Behavior

The agent calls `semidx_sync`, resolves both definitions with
`semidx_find_definitions` using exact name/path and fact resolution, and then
explicitly calls `semidx_call_path`. If a lookup returns multiple definitions,
the caller needs to disambiguate before sending the query. The tool appears in
local preview discovery and follows the existing fail-closed preflight. It
executes no traversal until preflight and input validation succeed.

```json
{
  "from_entity_id": 123,
  "to_entity_id": 456,
  "snapshot_revision": 27
}
```

- Endpoint IDs and the snapshot revision are required. Use the revision from
  the same server session and snapshot as the two lookups. The revision guard
  detects an intervening publication in that process. Look up IDs again after
  reconnecting or when the revision changes. Equal endpoint IDs are invalid for
  this query. For each endpoint, validate a live definition, source evidence,
  entity freshness, and the introducing unit's current analysis via the
  snapshot's ID lookups. An absent or ineligible ID reports which endpoint
  failed. An out-of-date or unreadable working copy uses the existing preflight
  errors, with their usual sync or recovery instructions.
- Use optional `max_hops` when the caller has a hop bound. Accept a positive
  unsigned 32-bit integer, including the requested boundary in the search.
  Omission searches without a hop bound, subject to the server work budget.
- The server enforces a per-request candidate budget selected during
  qualification. Charge every outgoing relationship candidate inspected,
  including those discarded by filtering or deduplication. Allow an operator
  to lower the qualified budget with `--call-path-max-candidates`. Reaching the
  budget exactly is sufficient when the target is found or the permitted
  frontier is drained.
- Optional `max_response_bytes` uses the existing MCP byte-budget range and
  default. For this tool it bounds the encoded `path` object. The small result
  envelope is outside this budget. The complete path is one item. The query
  returns its regular snapshot and working-copy metadata, applied `max_hops`
  (null when omitted), candidate budget, inspected count and one outcome below.
  No response includes source text. The path's ranges and producers establish
  the evidence locations.

| Outcome | Meaning |
| --- | --- |
| `found` | Return `path` with hop count, ordered definitions (ID, name, path, declaration range), and ordered steps (assertion ID, source and target IDs, `calls`, `fact`, `current`, producer and call-site path/range). The chosen route has the fewest eligible calls. |
| `no_path` | The eligible recorded graph yielded no route and the search finished. If `max_hops` was provided, this result applies through that depth. Unknown program behavior remains open. |
| `search_limit_reached` | The work limit prevented inspecting a further candidate in the requested scope. Reachability remains undetermined. |
| `response_limit_reached` | A route was found but its encoded proof exceeded `max_response_bytes`. Return the required path bytes and a retry hint when they fit the allowed maximum. |

Only `found` carries a path. Endpoint, revision, argument, preflight and
allocation failures use tool errors. None returns a partial path. Reject
unknown fields using the same declaration and validator as the existing tools.

## Boundaries And Algorithm

- `src/mcp/call_path.zig` owns the traversal. Its inputs are a read-only
  `Snapshot`, two endpoint IDs, bounds and request allocator. Its outputs are a
  tagged result and the selected graph records for rendering. Keep traversal
  independent of JSON, filesystem access, server state and frontend code.
- Use a FIFO queue with a head index and a sparse predecessor map keyed by
  `EntityId`. Mark a definition on discovery and retain the real call assertion
  used to reach it. At first discovery of the target, reconstruct the path by
  following predecessors and reverse the result once. When `max_hops` is set,
  stop expanding a node at that depth. Follow the snapshot's outgoing assertion
  order. The first discovery wins for equal-length routes and duplicate call sites, so repeated
  queries on one snapshot are deterministic. Across snapshots, another equal
  shortest path may win. Keep the map and queue proportional to reached
  definitions, including when IDs are sparse after many edits.
- Reuse `Snapshot.relationships` with a source anchor and freshness filtering
  disabled, and apply the eligibility checks after charging the raw candidate
  to the budget. The indexed outgoing bucket contains only relationships from
  that source. If an iterator seam is needed, add a remaining-candidates check
  in `src/core/graph.zig` so the last allowed candidate can be distinguished
  from an interrupted search without reading another candidate. Keep the CSR
  layout and ordinary filtered iterator behavior intact. Check the assertion's
  freshness and its evidence unit's current analysis, and require a live,
  current definition and source unit at each target. Read endpoint and evidence
  metadata by ID. A global entity, assertion or existence scan would defeat the
  work bound. The bound applies to traversal, separately from the server's
  working-copy preflight.
- `src/mcp/tools.zig` owns arguments, evidence rendering and the atomic path
  byte budget. Extend the schema and validator for required fields and a
  revision integer. Reuse compact range and producer renderers and check the
  complete encoded path before emission. `src/mcp/root.zig` owns registration,
  dispatch and inclusion in the existing graph-read preflight. Pass the effective
  candidate budget from local server options. Parse its optional lower override
  in `src/mcp/main.zig` and reject zero or values above the qualified budget.
  Existing tools retain their argument and response behavior. The optional
  ranking projection, `Upkeep`, and snapshot publication are outside the
  execution path of BFS.

## Stages

1. **Review the preview decision.** Confirm the proposed ADR and register state
   and run the [Plan Readiness Gate](../agent-policy/documentation.md#plan-readiness-gate).
   At execution start open the progress log and record the starting commit,
   ruling on the proposed ADR, and any overlapping edits. Begin traversal work
   once the ADR is accepted. If review changes a contract decision, update the
   ADR and this plan together before executing the affected stage.
2. **Prove bounded search.** Implement the traversal and the narrow iterator
   support if needed. Exercise graph shape, eligibility, shortest length,
   duplicates, cycles and work bounds on synthetic snapshots. Include a graph
   with a large disconnected component and compare candidate counts with and
   without that component. Finish with allocator-checked focused tests.
3. **Qualify the candidate budget.** Wire the sync gate, validation and
   rendering in an isolated development build. Supply candidate budgets from
   the measurement driver and keep the query unavailable in preview builds.
   Run against a warm, optimized build on the pinned Apache Dubbo checkout
   from [Plan 017](017_adoption_baseline_and_priority_selection.md) and the
   synthetic graph from Stage 2. Record the endpoint selectors and expected
   result for a direct call, a multi-hop path and an exhausted search with no
   path on Dubbo. Sweep candidate budgets on those requests and on a synthetic
   high-fan-out case that will hit the cap. Record raw candidate counts,
   traversal time, end-to-end p95, and peak process RSS. Record existing
   graph-read timings and process RSS as a control. Choose the smallest tested
   budget that completes the labeled Dubbo requests and keeps all cases within
   Plan 017's graph-read p95 threshold and server RSS ceiling on the
   qualification host. Use the measured value as the preview default and
   document the evidence. If the corpus is unavailable or no tested value
   qualifies, keep the tool unavailable in preview builds, record the gap in
   the log and resume after restoring the corpus or correcting the cost.
4. **Expose and verify the preview.** Enable discovery and invocation with the
   qualified default and wire the startup override. Extend the stdio fixture
   with a uniquely shortest cross-file `A -> B -> C`
   Zig path using already covered call forms. Replay a call edit that breaks
   and restores the path, compare with a fresh server after each sync, and
   verify every reported call site. Update `docs/mcp/local_preview.md` with the
   new query, examples, outcome meanings and scope. Update `MEMORY.md` with the
   implemented preview behavior, then review the result and close the plan and
   progress log together after acceptance.

## Verification And Exit

| Requirement | Risk | Level | Boundary proof and negative | Evidence |
| --- | --- | --- | --- | --- |
| Shortest directed chain | First seen route is longer, reversed or repeatedly expanded | Unit | One shorter and one longer route, two equal shortest routes, duplicate call sites, cycle and reverse query. Match expected assertion and hop sequence. | Traversal tests |
| Graph authority and freshness | False reachability | Unit | A current fact route succeeds. A route requiring an unresolved, approximate, non-call, stale or missing-target assertion fails. Include unchanged call evidence pointing into a stale or pending target unit. | Traversal tests |
| Bounded work | Large or filtered bucket hides expensive traversal | Unit | Path at hop boundary and past it, target at last allowed candidate, exhausted versus exactly drained bucket, heavily filtered and disconnected noise. Assert raw counts and no work beyond the budget. | Traversal tests and core iterator test if changed |
| Qualified budget | Arbitrary cutoff truncates ordinary requests or blocks the local server | Measurement | Replay the labeled Dubbo requests and the high-fan-out case at the selected budget. Record searched candidates, timings, RSS and the exact stop outcome. | Stage 3 evidence in the progress log |
| Preview arguments and output | Wrong endpoints or incomplete proof | Contract and stdio | Hop limit present and omitted, missing required inputs, stale revision, unknown argument, absent or invalid endpoint, equal endpoints, and tiny response budget. Verify the lower startup override and invalid overrides, tool discovery and complete provenance with evidence text excluded. | `zig build test-mcp` |
| Working-copy behavior | Old path survives an edit or diverges from a fresh index | Integration | Edit outside the server, require preflight rejection, sync, check break and restoration, and compare status and ordered location/producer evidence with each corresponding fresh index. Resolve process-local IDs independently. | Fixture MCP test and `zig build preview-gate` |

Before modifying Zig, run `./scripts/check-zig-version.sh`. Run the focused test
lane, `zig build test-core --summary all` for shared iterator changes,
`zig fmt --check build.zig src tests`, `zig build test test-mcp --summary all`,
and `zig build preview-gate`. Use the prepared local parser toolchain. Record
exact commands and evidence, including any environment limitation. A failing
behavior, missing work-budget qualification or an unverified sync/fresh-index
comparison keeps the relevant stage open. Use `./scripts/check-plan-status.sh` and
`./scripts/check-register-status.sh` before closing.

The ADR owns the durable preview decision. `CONFORMANCE.md` supplies the graph
authority, honest degradation and consistent observation scenarios used above.
`SPEC.md`, `CORE.md`, the capability matrix and `GLOSSARY.md` need no new
contract, kind, language claim or vocabulary for this consumer query. Verify
those boundaries again at closure. Preserve the task sequence and the existing
impact measurement in Plan 017 so its paired baseline remains comparable.
