---
title: "Bounded call paths for impact analysis progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-05"
---

# 032: Bounded Call Paths For Impact Analysis Progress

Log for [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md).

## Stage 1: Review The Preview Decision, 2026-12-05

Status: complete.

| Item | State |
| --- | --- |
| Starting commit | `ec91684` on `dev`, clean working tree |
| ADR 027 | `accepted` in its frontmatter and in the [register](../adr/README.md), by the operator in `ec91684` |
| Readiness review | [032 readiness review](032_bounded_call_paths_plan_review.md), fix cycle 1: all three findings fixed at plan level in `d4fc254` |
| Overlapping edits | None in the working tree. Plans 015 and 026 remain `in_progress`; neither has uncommitted edits here |
| Toolchain | `./scripts/check-zig-version.sh`: Zig 0.17.1 matches the pin |
| Stage 3 corpus | Apache Dubbo at `df9c5e13bc014ef492ec20824f8623a5e092a5b1`, the Plan 017 pin, is available locally |

### Plan Readiness Gate

No hard fail remains. The amended plan states the request and result contract,
the snapshot token derivation, the eligibility rules, the work and byte bounds,
the stage order, the qualification rule with its stop condition, and the
verification commands.

One execution detail is decided here, inside the plan's boundary. Stage 3 asks
for "an isolated development build" that keeps the query unavailable in preview
builds. The server takes an optional call-path configuration in its options.
When it is absent, which is the only state `src/mcp/main.zig` produces before
Stage 4, the tool is neither listed nor callable, and `semidx_find_definitions`
carries no token, in the same way the ranking projection is gated. The Stage 3
measurement driver constructs the server with the configuration and supplies
candidate budgets. Stage 4 adds the qualified default and the startup override
to `src/mcp/main.zig`.

### Drift Check

ADR 027 owns the decision and is accepted. `CONFORMANCE.md` supplies the graph
authority, honest degradation and consistent observation scenarios. `SPEC.md`,
`CORE.md`, the capability matrix and `GLOSSARY.md` need no change for a consumer
query that adds no kind, contract, language claim or vocabulary.
[Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md)
stays open and outside this plan. `./scripts/check-plan-status.sh` and
`./scripts/check-register-status.sh` reported no drift before this log was
opened.

## Stage 2: Prove Bounded Search, 2026-12-05

Status: complete.

### Changes

- `src/mcp/call_path.zig` owns the traversal: `search`, `eligibleDefinition`,
  and the tagged `Result`. It imports the snapshot model only. A FIFO queue
  with level boundaries and a sparse `EntityId -> u32` predecessor map hold
  the snapshot position of the first call that reached each definition, so
  the state is proportional to reached definitions. Paths are reconstructed
  from the end and filled in call order.
- `src/core/graph.zig` gains the narrow iterator seam on
  `Snapshot.RelationshipIterator`: `remainingCandidates`, a constant-time raw
  count of unread candidates, and `lastPosition`, the snapshot position of the
  candidate read last. The second method is needed to keep the predecessor
  map at four bytes per definition instead of a copied assertion. The CSR
  layout and filtered `next` behavior are unchanged.
- `src/mcp/root.zig` imports the module so its tests run in `test-mcp`. The
  module is not reachable from any tool yet.

### Behavior Proven On Synthetic Snapshots

| Requirement | Test in `src/mcp/call_path.zig` |
| --- | --- |
| Shortest route over a longer one read first | "the route with fewest calls wins over a longer one read first" |
| Equal routes, duplicate call sites, determinism | "the first discovery wins among equal routes and duplicate call sites, deterministically" |
| Cycle and reverse query | "a cycle is expanded once and the reverse direction has no path" |
| Authority and freshness: reference, approximate, partially resolved and unresolved calls; stale call; call evidence in a pending unit; call into a stale or pending target unit; stale call to a removed target | "only current fact calls between current definitions become steps" |
| Unresolved example: prefix to the owner, written target name links nothing, stale and unvisited calls skipped, deterministic, no extra reads | "a negative answer cites the first current unresolved call read, with its proven prefix" |
| Direct unresolved call from the start | "an unresolved call in the start itself has a one-definition prefix" |
| No example on success or work-limit stop | "a found path and a work-limit stop carry no unresolved example" |
| Hop boundary included, past it, nonempty, empty and entirely ineligible skipped buckets | "the hop bound includes its boundary and reports whether deeper candidates exist" |
| Target at the last allowed candidate | "the candidate budget is exact: the last allowed candidate can find the target" |
| Exactly drained frontier versus one more candidate | "an exactly drained frontier is a completed search, and one more candidate is not" |
| Filtered noise charged; a 2,000-definition disconnected component leaves the count unchanged (52 and 52) | "filtered candidates are charged and a disconnected component costs nothing" |
| No leak under any allocation failure | "search releases everything when any allocation fails" |

Every traversal test asserts that `inspected` equals the core's test-only
`work.candidates` counter, so the charged count is the count of raw candidates
the iterator examined and the boundary check reads none. The core seam has its
own test, "an anchored iterator reports its raw remaining candidates without
reading them".

### Verification

- `./scripts/check-zig-version.sh`: Zig 0.17.1 matches the pin.
- `zig build test-core --summary all`: 115 of 116 passed, one skipped.
- `zig build test-mcp --summary all`: 101 of 102 passed, one skipped. A
  temporary failing probe test in `call_path.zig` failed in this lane,
  confirming the module's tests run there. The probe was removed.
- `zig fmt --check build.zig src tests`: clean.
