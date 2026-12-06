---
title: "Plan 032 readiness review"
doc_type: "review"
lifecycle: "completed"
status: "final"
agent_action: "historical_reference_only"
updated: "2026-12-05"
---

# 032 Plan Readiness Review

Reviewed revision `9c8a60d`, covering [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md),
[ADR 027](../adr/027_explain_impact_with_bounded_call_paths.md), and their
integration with the current local MCP server. Readiness is blocked on the
endpoint identity guard. This is fix cycle 0.

## Findings

### P1 — The revision guard allows endpoint IDs from a previous process

**Open.** [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md#preview-behavior)
requires the client to look up both IDs again after reconnecting. The proposed
request validates only the revision and the live definitions at the given IDs.
An automatic reconnect or a replay of cached arguments can pass both checks
for a different pair of functions and return a valid-looking proof for it.
Pagination already accounts for repeating revisions with a per-process key.
[Server process key](../../src/mcp/root.zig#L85) · [Cursor behavior](../mcp/local_preview.md#cursors)

Confirmed the input collision with two sequential stdio processes over one
temporary Zig root. The first indexed `pub fn oldA() void { oldB(); }` and
`pub fn oldB() void {}` in `pair.zig`. After it exited, the same file was
replaced with the corresponding `newA` and `newB` definitions. In each process
`semidx_sync` reported revision `2`, `semidx_find_definitions` returned IDs `2`
and `3`, and `semidx_references` confirmed a current fact call between that
process's pair. The source-state identities differed. This proves the collision
in the proposed arguments against the current server. The planned tool is
unimplemented.

Carry a process-bound snapshot token from the endpoint lookup into the path
request and validate it before interpreting IDs. Alternatively, make a client
connection-generation guard an explicit requirement with a reconnect test for
the consuming application. A negative test should replay arguments from the
first process against the second and require rejection at the promised layer.

### P2 — A small response limit can still require a large allocation

**Open.** The plan requires checking the complete JSON proof and reporting its
exact encoded size. This permits rendering the whole proof into scratch memory
before applying the byte limit. With a long chain or long names and paths, a
small client budget can still increase peak RSS and the capacity retained by
the server's request arena. The capped high-fan-out qualification case does
not exercise proof rendering if it stops at the candidate limit.
[Rendering and qualification](../plans/032_bounded_call_paths_for_impact_analysis.md#boundaries-and-algorithm) · [Request arena](../../src/mcp/root.zig#L214)

Specify a bounded buffer or counting writer for the encoded proof. Continue
counting after the buffer fills when the exact size is required. Add a long
or metadata-heavy found path to qualification and verify the exact byte count,
atomic omission, and RSS after repeated requests. Apply the same bounded
buffer rule to the unresolved example.

### P2 — Combining route segments can lose the requested depth bound

**Open.** The `inspect_callers` guidance requires matching the intermediate
definition and snapshot when combining segments, but it omits the original
hop bound. A work-limited request with `max_hops = 2` can be followed by two
successful segment queries of two hops each. The resulting four-hop route
establishes reachability outside the original scope. The caller could
misreport it as an answer to the bounded question.
[Caller guidance](../plans/032_bounded_call_paths_for_impact_analysis.md#next-steps-for-the-caller)

Require the caller to compare the sum of segment hops with the original
`max_hops` before giving an affirmative answer within that scope. Add a
guidance example with a combined length that exceeds the bound.

## Verification

- Compared the planned outgoing candidate charge with the indexed source
  bucket and unfiltered iteration in [Snapshot.relationships](../../src/core/graph.zig#L1450).
- Synchronized semantic source queries at revision `162` and inspected
  `Server.callTool` and `Snapshot.relationships`. Read the existing serialization
  and cursor code for behavior outside the indexed call coverage.
- The two-process stdio probe confirmed the endpoint ID and revision collision.
  Both processes exited cleanly.
- `./scripts/check-plan-status.sh` and `./scripts/check-register-status.sh`
  reported no drift.
- Implementation scores are outside this plan-only review. The plan contains
  meaningful shortest-path, freshness, and sync/fresh-index acceptance cases.
  Runtime tests and budget qualification remain implementation-stage evidence.

## Follow-Up — Plan Amendments

Fix cycle 1 reviewed the amendments to [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md)
and [ADR 027](../adr/027_explain_impact_with_bounded_call_paths.md) against the
three findings above. All three are fixed at the plan level.

- **Endpoint identity.** A required process-bound token replaces the revision
  argument. The existing collision fixture is now an explicit stdio acceptance
  case, with a successful query after fresh lookups and an unchanged-sync
  positive control.
- **Response memory.** The rendering design caps encoded scratch storage,
  counts overflow bytes for found paths, and adds exact-byte boundary tests
  and a repeated oversized-proof qualification case.
- **Segment scope.** Guidance requires the original snapshot token and the
  original hop bound. The four-hop example exercises an original bound of two.

The documentation checks covered the JSON request example, local links,
and plan and register status. The old stdio probe establishes the failure
condition for the original design. The amended runtime behavior remains an
implementation-stage acceptance check. Stage 1 owns the ADR acceptance decision.
