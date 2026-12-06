---
title: "Bounded call paths for impact analysis"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-05"
---

# 032: Bounded Call Paths For Impact Analysis

[Decision](../adr/027_explain_impact_with_bounded_call_paths.md)

[Progress log](../reports/032_bounded_call_paths_for_impact_analysis_progress.md)

Stages 1–4 were accepted at `2b92b08` with a 100,000-candidate preview
default. The progress log records the independent review and qualification.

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
[Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md)
tracks potential impact through language-derived dispatch candidates.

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
  "snapshot_token": "0123456789abcdef0123456789abcdef"
}
```

- Endpoint IDs and `snapshot_token` are required. In builds that expose the
  query, successful `semidx_find_definitions` and `semidx_call_path` results
  include `snapshot.token`. Pass the identical opaque token from both endpoint
  lookups. If the tokens differ, resolve both endpoints again before calling
  the path tool. The token is stable within one published snapshot, including
  across an unchanged sync, and changes on a subsequent publication or server
  restart. `snapshot.revision` remains result metadata.
- After the usual fail-closed preflight and argument validation, verify the
  token for the current published snapshot before interpreting either ID. A
  stale, foreign, malformed or altered token string returns the tool error
  `semidx_snapshot_token_mismatch`, with instructions to sync and look up both
  IDs again. Equal endpoint IDs are invalid for this query. For each endpoint,
  validate a live definition, source evidence, entity freshness, and the
  introducing unit's current analysis via the snapshot's ID lookups. An absent
  or ineligible ID reports which endpoint failed. An out-of-date or unreadable
  working copy uses the existing preflight errors and recovery instructions.
- Use optional `max_hops` when the caller has a hop bound. Accept a positive
  unsigned 32-bit integer, including the requested boundary in the search.
  Omission searches without a hop bound, subject to the server work budget.
  Explain the choice in the tool description and the argument schema. Omit the
  argument for any path, use `1` for a direct call, and use `2` for at most one
  intermediate definition. For a question with an explicit bound, use that
  bound. With no bound in the question, omission is the recommended first call.
- The server enforces a per-request candidate budget selected during
  qualification. Charge every outgoing relationship candidate inspected,
  including those discarded by filtering or deduplication. Allow an operator
  to lower the qualified budget with `--call-path-max-candidates`. Reaching the
  budget exactly is sufficient when the target is found or the permitted
  frontier is drained.
- Optional `max_response_bytes` uses the existing MCP byte-budget range and
  default. For this tool it bounds the UTF-8 JSON bytes of the encoded `path`
  or `unresolved_example` value, including its braces and escaping. The field
  name and response envelope are outside this budget. The query returns
  its regular snapshot and working-copy metadata, applied `max_hops` (null when
  omitted), candidate budget, inspected count and one outcome below. Each
  evidence object is atomic and carries ranges and producers. Responses omit
  source text.

| Outcome | Meaning |
| --- | --- |
| `found` | Return `path` with hop count, ordered definitions (ID, name, path, declaration range), and ordered steps (assertion ID, source and target IDs, `calls`, `fact`, `current`, producer and call-site path/range). The chosen route has the fewest eligible calls. |
| `no_path` | The eligible recorded graph yielded no route and the search finished. If `max_hops` was provided, this result applies through that depth. Return one optional `unresolved_example` from the inspected calls. Unknown program behavior remains open. |
| `search_limit_reached` | The work limit prevented inspecting a further candidate in the requested scope. Reachability remains undetermined. |
| `response_limit_reached` | A route was found but its encoded proof exceeded `max_response_bytes`. Return `required_path_bytes` and a next-step hint. |

Only `found` carries a `path` to the requested endpoint. Endpoint, token,
argument, preflight and allocation failures use tool errors. Reject unknown
fields using the same declaration and validator as the existing tools.

### Unresolved Call Example

On `no_path`, use the first current, unresolved `CALLS` assertion with a
designator and a current evidence unit that the search inspected from a reached
definition. Use its snapshot order of inspection. Return it as
`unresolved_example` with two fields:

- `prefix` uses the proven path format from the start to the owner of the call.
  When that owner is the start itself, the prefix has one definition and zero
  hops.
- `call` carries the recorded assertion ID, source ID, designator, resolution
  and explanation, freshness, producer and call-site path and range.

For example, the result can show `A -> B` and an unresolved `x.m()` in `B`.
Present it as a call encountered from `A`. The example carries no link to the
requested endpoint, even when the written name matches. A `no_path` result can
also carry its existing depth hint. When the encoded example exceeds the byte
budget, omit the whole object and return `unresolved_example_omitted: true`.
Keep the `no_path` outcome and its next-step behavior. Omit both fields when
the search found no eligible example or returned another outcome.

### Next Steps For The Caller

Use an optional structured `next_step` on incomplete searches or proofs. Its
`action` tells the caller what can address the specific limit. The action is
guidance for a later request and carries no reachability claim.

| Result | `next_step` and caller behavior |
| --- | --- |
| `no_path`, with unexamined outgoing candidates at the requested hop boundary | `retry_without_max_hops`. Keep the endpoints and other arguments. Retry only if the original question allows a longer path. The hint means deeper candidates exist to inspect, regardless of whether they will yield eligible calls. |
| `no_path`, with no remaining candidates at the boundary or with no hop bound | Omit `next_step`. Report the completed negative within the searched facts and scope. If present, show the unresolved example as a place to inspect. `semidx_references` and `semidx_health` can supply more detail on unresolved evidence or unavailable analysis. |
| `search_limit_reached` | `inspect_callers`, with `entity_id` set to `to_entity_id`. Use `semidx_context` with that ID and `direction: "incoming"` to locate a grounded intermediate definition and ask about a smaller segment. An identical retry on the same snapshot with the same budget repeats the same work. |
| `response_limit_reached`, with `required_path_bytes` within the existing maximum | `increase_max_response_bytes`, with `max_response_bytes` set to `required_path_bytes`. Keep the endpoints and search scope. |
| `response_limit_reached`, with `required_path_bytes` above the maximum | `inspect_callers`, with `entity_id` set to `to_entity_id`. Inspect smaller segments. |
| `found` | Omit `next_step`. The proof is complete. |

Interpret `inspect_callers` as local navigation. If the caller joins proofs
for two segments, require the same intermediate definition and the original
`snapshot.token` in both proofs. To answer within an original `max_hops`,
require the sum of both segment hop counts to fit that bound. Two segments of
two hops each establish a four-hop route. With an original `max_hops: 2`, the
bounded question stays undetermined after a work-limit stop. To claim a shortest
path, require a `found` result for the original pair. For a stale working copy
or mismatched token, follow the tool error, synchronize and resolve both IDs
again. For an unavailable endpoint, use the lookup and analysis diagnostics
before retrying.

## Boundaries And Algorithm

- `src/mcp/call_path.zig` owns the traversal. Its inputs are a read-only
  `Snapshot`, two endpoint IDs, bounds and request allocator. Its outputs are a
  tagged result and the selected graph records for rendering. Keep traversal
  independent of JSON, filesystem access, server state and frontend code.
- Use a FIFO queue with a head index and a sparse predecessor map keyed by
  `EntityId`. Mark a definition on discovery and retain the real call assertion
  used to reach it. At first discovery of the target, reconstruct the path by
  following predecessors and reverse the result once. When `max_hops` is set,
  stop expanding a node at that depth. Check whether its indexed outgoing
  bucket is nonempty without reading or filtering its contents. On `no_path`, a
  nonempty skipped bucket enables the depth hint. Follow the snapshot's outgoing
  assertion order. The first discovery wins for equal-length routes and duplicate
  call sites, so repeated queries on one snapshot are deterministic. Across
  snapshots, another equal shortest path may win. Keep the map and queue
  proportional to reached definitions, including when IDs are sparse after many
  edits.
- While inspecting charged candidates, retain the first eligible unresolved
  assertion and its source. Leave the frontier unchanged for that assertion.
  If the outcome is `no_path`, use the same predecessor map to construct the
  example's prefix. Selection examines no additional candidates or skipped
  buckets and requires constant extra state before reconstruction.
- Reuse `Snapshot.relationships` with a source anchor and freshness filtering
  disabled, and apply the eligibility checks after charging the raw candidate
  to the budget. The indexed outgoing bucket contains only relationships from
  that source. Use a constant-time remaining-candidates check, adding the narrow
  iterator seam in `src/core/graph.zig` if needed. It distinguishes an empty
  depth boundary and an exactly drained work budget without reading another
  candidate. Keep the CSR layout and ordinary filtered iterator behavior intact.
  Check the assertion's freshness and its evidence unit's current analysis,
  and require a live, current definition and source unit at each target. Read
  endpoint and evidence metadata by ID. A global entity, assertion or existence scan would defeat the
  work bound. The bound applies to traversal, separately from the server's
  working-copy preflight.
- `src/mcp/tools.zig` owns arguments, snapshot-token validation, next-step
  hints, evidence rendering and the atomic byte budget. Extend the schema and
  validator for required fields. Derive the token as the lowercase hex
  encoding of a 128-bit authentication tag over a fixed call-path token domain
  and the published revision encoded as little-endian `u64`. Reuse the
  existing per-process cursor key and MAC primitive, with a domain distinct
  from cursor messages. Compare the fixed-size token to the expected value
  and keep token issuance and validation in the MCP layer.
- Render the proof once using the compact range and producer renderers and a
  sink that buffers at most `max_response_bytes` of encoded data. On overflow,
  count the remaining path bytes without buffering them so `required_path_bytes`
  is exact. An overflowing unresolved example may stop encoding immediately.
  Emit the buffered object only after it fits in full. Keep temporary JSON
  storage bounded by the response budget, including while escaping strings.
- `src/mcp/root.zig` owns registration, dispatch and inclusion in the existing
  graph-read preflight. Pass the effective candidate budget from local server
  options. Parse its optional lower override in `src/mcp/main.zig` and reject
  zero or values above the qualified budget. The only change to existing tool
  results is the additive token on `semidx_find_definitions` when the path
  tool is available. The optional ranking projection, `Upkeep`, and snapshot
  publication are outside the execution path of BFS.

## Stages

1. **Review the preview decision.** Verify ADR 027's acceptance and register entry
   and run the [Plan Readiness Gate](../agent-policy/documentation.md#plan-readiness-gate).
   At execution start open the progress log and record the starting commit,
   ADR acceptance, and any overlapping edits. If review changes a contract
   decision, update the ADR and this plan together before the affected stage.
2. **Prove bounded search.** Implement the traversal and the narrow iterator
   support if needed. Exercise graph shape, eligibility, shortest length,
   duplicates, cycles and work bounds on synthetic snapshots. Include a graph
   with a large disconnected component and compare candidate counts with and
   without that component. Finish with allocator-checked focused tests.
3. **Qualify the candidate budget.** Wire the sync gate, snapshot token and
   bounded rendering in an isolated development build. Supply candidate budgets
   from the measurement driver and keep the query unavailable in preview builds.
   Run against a warm, optimized build on the pinned Apache Dubbo checkout
   from [Plan 017](017_adoption_baseline_and_priority_selection.md) and the
   synthetic graph from Stage 2. Record the endpoint selectors and expected
   result for a direct call, a multi-hop path and an exhausted search with no
   path on Dubbo. Sweep candidate budgets on those requests and on a synthetic
   high-fan-out case that will hit the cap. Add a synthetic long or metadata-heavy
   proof whose route can be found within a qualifying candidate budget. With a
   small response budget, require `response_limit_reached` and verify its
   byte count against an independently encoded proof. Repeat that request in
   one warm process to measure retained memory as well as the peak. For all
   cases record raw candidate counts, traversal time, end-to-end p95, and peak
   process RSS. For the final replay use the unchanged graph-read block
   structure and repetition counts in [Plan 017's canonical replay](017_adoption_baseline_and_priority_selection.md#canonical-replay).
   Record RSS before and after the repeated
   proof requests and existing graph-read timings and process RSS as a control.
   Choose the smallest tested budget that completes the labeled Dubbo requests,
   finds the synthetic proof and a labeled reachable path behind a wide frontier
   that requires more than 10,000 inspected candidates, and keeps all cases
   within Plan 017's graph-read p95 threshold and server RSS ceiling on the
   qualification host. Pair the wide-frontier success with a capped search
   that discovers distinct definitions as it goes. Repeat both using the same
   block structure. Use the
   measured value as the preview default and document the evidence. If the
   corpus is unavailable or no tested value
   qualifies, keep the tool unavailable in preview builds, record the gap in
   the log and resume after restoring the corpus or correcting the cost.
4. **Expose and verify the preview.** Enable discovery, invocation and token
   issuance with the qualified default and wire the startup override. Extend
   the stdio fixture with a uniquely shortest cross-file `A -> B -> C` Zig
   path using already covered call forms. Replay a call edit that breaks
   and restores the path, compare with a fresh server after each sync, and
   verify every reported call site. Replay a request after restarting over a
   fixture that reuses the same IDs and revision for a different pair. Require
   rejection, then look up the new pair and verify a successful query. Include
   a no-path case that renders an unresolved call from the reached prefix.
   Update `docs/mcp/local_preview.md` with the query, token lifecycle, evidence
   examples, depth guidance, next-step hints and scope. It owns the preview
   token field and client workflow after implementation.
   Update `MEMORY.md` with the implemented preview behavior, then review the
   result and close the plan and progress log together after acceptance.

## Verification And Exit

| Requirement | Risk | Level | Boundary proof and negative | Evidence |
| --- | --- | --- | --- | --- |
| Shortest directed chain | First seen route is longer, reversed or repeatedly expanded | Unit | One shorter and one longer route, two equal shortest routes, duplicate call sites, cycle and reverse query. Match expected assertion and hop sequence. | Traversal tests |
| Graph authority and freshness | False reachability | Unit | A current fact route succeeds. A route requiring an unresolved, approximate, non-call, stale or missing-target assertion fails. Include unchanged call evidence pointing into a stale or pending target unit. | Traversal tests |
| Unresolved example | Negative answer loses useful evidence or implies a link to the target | Unit and stdio | `A -> B` with an unresolved call in `B` that names the requested target yields `no_path` and a prefix ending at `B`. Check a direct unresolved call from `A`, deterministic selection, stale and unvisited cases, no extra candidate work, and atomic omission under a tiny response budget. A successful path or work-cap stop omits the example. | Traversal tests and `zig build test-mcp` |
| Bounded work | Large or filtered bucket hides expensive traversal | Unit | Path at hop boundary and past it, target at last allowed candidate, exhausted versus exactly drained bucket, heavily filtered and disconnected noise. Assert raw counts and no work beyond the budget. | Traversal tests and core iterator test if changed |
| Qualified budget | Arbitrary cutoff truncates ordinary requests or blocks the local server | Measurement | Replay the labeled Dubbo requests, capped high-fan-out case and repeated oversized proof at the selected budget. Record searched candidates, timings, peak and retained RSS, and exact outcomes. | Stage 3 evidence in the progress log |
| Snapshot token | Old IDs pass validation in a different publication or process | Contract and stdio | Use matching lookup tokens, including after an unchanged sync. Reject a token after a changed sync, an altered token, and a previous process's token against the same revision and live IDs. Confirm token rejection precedes endpoint validation. Look up both IDs again and prove the new pair succeeds. | `zig build test-mcp` |
| Atomic evidence byte limit | Oversized or partial proof, byte count drift, or unbounded scratch | Unit and stdio | Use a proof with escaped and multibyte metadata. Verify success at the exact encoded byte count and `response_limit_reached` one byte below it with that exact count. Verify the scratch buffer respects the byte cap and the unresolved example is emitted whole or omitted. | `zig build test-mcp` |
| Preview arguments and output | Wrong endpoints or incomplete proof | Contract and stdio | Hop limit present and omitted, missing required inputs, unknown argument, absent or invalid endpoint, and equal endpoints. Verify the lower startup override and invalid overrides, tool discovery and complete provenance with evidence text excluded. | `zig build test-mcp` |
| Next-step guidance | Retry repeats the same search or overstates the graph evidence | Unit and contract | Verify the depth hint on nonempty, empty and entirely ineligible skipped buckets, the candidate-limit hint, both response-budget hints, and omission on success or completed search. Confirm hint generation inspects no extra candidates. Check the documented `inspect_callers` example where combined segment length exceeds the original hop bound. | Traversal tests, `zig build test-mcp`, and the local preview reference |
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
