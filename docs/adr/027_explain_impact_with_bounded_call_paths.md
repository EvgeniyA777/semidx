---
title: "Explain impact with bounded call paths"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-05"
---

# 027: Explain Impact With Bounded Call Paths

## Context

`semidx_context` shows a bounded neighborhood around one or more entities. An
impact question with two known definitions needs a chain of call sites that an
agent can inspect and cite. A direct search over the published snapshot can find
that chain without depending on the neighborhood response budget or asking the
agent to join separately fetched edges.

## Decision

Add an explicit, local, read-only MCP preview query for one shortest directed
path from a caller definition to a callee definition. Use breadth-first search
over current `CALLS` facts with current definition endpoints in one published
snapshot. Every hop preserves its recorded assertion, producer and call site.
Shortest means fewest calls in the searched graph. The producer's recorded
target may be a declaration. A chain establishes static graph reachability.
Execution order, runtime dispatch and the observed effect of a change require
other evidence.

Use the synchronization boundary from [ADR 014](014_distinguish_snapshot_analysis_from_working_copy_sync.md).
Bind the endpoint IDs to the server process and published snapshot with an
opaque token from the definition lookups. Verify the token before interpreting
either endpoint ID. Snapshot revisions and numeric IDs can repeat across
server processes.
Bound search by inspected candidates using a qualified server budget. Qualify
it with a known reachable path behind a wide frontier, alongside the capped
search and oversized-proof measurements. Accept an optional hop bound from
the caller. Distinguish a completed search with no path
in scope from one stopped by its work limit. A negative answer is scoped to
eligible recorded facts and any requested depth. It may cite an unresolved
call encountered from a reachable definition, with its evidence and a proven
prefix to its source. That example makes no claim about the requested target.
A path that exceeds the response budget has an explicit outcome and no
partial proof. Keep temporary JSON storage for evidence within the same byte
budget. Combined segment proofs answer a bounded question only when their
total hop count fits the caller's original bound.

One-to-many navigation remains available through `semidx_context`. The path
projection depends on the existing snapshot query surface. It carries no
language resolution policy, graph mutations or new shared relationship kind.
Operational limits, preview examples, integration details and verification are
in [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md).

## Rationale And Consequences

Each eligible step costs one hop, so a FIFO frontier and one predecessor per
discovered definition suffice. The existing outgoing relationship index gives
access local to the frontier. A measured work budget and the response bound
keep this query suitable for interactive use when callers have many outgoing
assertions. The strength and coverage of the result depend on the indexed
frontends.

## Constitutional Decision Test

1. The snapshot owns every call assertion. The path derives reachability from
   those assertions and carries their provenance.
2. Vertices in a path are existing semantic definitions.
3. Only current fact calls with entity targets participate. Negative and limited
   outcomes preserve the distinction between coverage and established facts.
4. The query reads existing identities. It allocates no graph identifiers.
5. All steps come from one synchronized snapshot. The token rejects endpoint
   arguments from older publications or another server process. Verification
   compares a synchronized edit with a fresh index of the same files.
6. Frontend-specific call semantics and coverage determine which steps exist.
   The traversal consumes the shared call kind without adding language rules.
7. MCP validates and renders the query. The traversal reads the snapshot and
   has no dependency on the protocol.
8. Traversal and rendering run entirely in the local preview process. The
   feature introduces no service, provider or outbound data transfer.

## Planned Evidence

Test shortest paths, ties, cycles and exclusion of stale or non-fact calls on
synthetic snapshots. Exercise a cross-file Zig path over stdio with live
frontend assertions, an edited call site, and a fresh-index comparison. Test
work and output limits, a restarted process that reuses endpoint IDs, and
the working-copy preflight through the existing MCP harnesses. The plan
specifies the acceptance checks.
