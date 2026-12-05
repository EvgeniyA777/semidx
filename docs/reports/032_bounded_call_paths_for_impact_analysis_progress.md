---
title: "Bounded call paths for impact analysis progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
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

## Stage 3: Qualify The Candidate Budget, 2026-12-05

The original qualification selected 1,000 candidates. The acceptance replay
below supplies the final setting.

### Wiring In The Isolated Development Build

- `src/mcp/tools.zig` declares `semidx_call_path` with three required
  arguments (`from_entity_id`, `to_entity_id`, `snapshot_token`), the optional
  `max_hops` bound, and the shared `max_response_bytes` range and default. A
  `Param.required` flag adds the schema's `required` list, and a `bound`
  parameter type is a positive `u32` with no default. Every given argument's
  type is checked before a missing required one is refused.
- `snapshotToken` is the lowercase hex of a SipHash-128 tag, under the
  per-process cursor key, over the domain `semidx/call-path/snapshot-token/v1`
  and the little-endian revision. It is compared in constant time before
  either id is read. `semidx_find_definitions` and `semidx_call_path` render it
  as `snapshot.token` only when the server offers the tool.
- `BoundedSink` stages through a 256-byte buffer into storage of exactly
  `max_response_bytes`. A found path keeps counting past the storage, so
  `required_path_bytes` is exact; an unresolved example stops at the first
  byte that does not fit and is omitted whole. A failed allocation is the
  tool error `semidx_call_path_allocation_failed`.
- `src/mcp/root.zig` adds `Options.call_path` (`tools.CallPathLimits`). With it
  null, which is all `src/mcp/main.zig` produces, the tool is neither listed
  nor callable. The tool is in the fail-closed preflight set.

Contract tests in `src/mcp/root.zig`: "semidx_call_path and the snapshot token
exist only with a call-path configuration"; "a found call path renders every
hop's call site and producer and never source text" (with evidence text opted
in); "a negative call path is scoped, cites an unresolved call it reached, and
says what to do next" (depth hint, unresolved example and its atomic omission,
`inspect_callers` after a work-limit stop); "the snapshot token binds endpoint
ids to one publication of one server process" (unchanged sync keeps it, altered
and malformed tokens are refused before ids are read, preflight rejects an
unsynced edit, a changed sync invalidates it, fresh lookups succeed, and a
second process at the same revision with the same ids refuses the first
process's token); "call path endpoints are required, distinct, live
definitions"; "a proof is emitted whole at its exact encoded size and refused
one byte below it" (escaped and multibyte unit path, compared with an
independent re-encoding of the parsed proof). The schema sweep covers the new
tool. Unit tests in `src/mcp/tools.zig` cover the sink's byte cap and both
response-limit hints.

Verification: `zig build test-mcp --summary all` passed 109 of 110 with one
skipped; `zig fmt --check build.zig src tests` is clean.

### Measurement Driver

`src/call_path_measure.zig` (`zig build call-path-measure`, committed in
`837d6d0`) is developer-only: no lane depends on it. It runs `Server` in
process with `Options.call_path` set, which is the only way the tool was
reachable before Stage 4, and sends whole JSON-RPC lines through
`Server.handleLine`. `select` chooses Dubbo pairs by a fixed rule over snapshot
order and labels them with a separate unbounded BFS oracle; `synth` writes the
synthetic roots; `replay` runs one server block. The measured binary was built
with `-Doptimize=ReleaseFast` at `837d6d0` (SHA-256
`526101fcb3dca36cce1423310a2b08daf9054b6b3089823c736214055faaeda8`).

Raw inputs and outputs are in
[032_bounded_call_paths_evidence](032_bounded_call_paths_evidence/README.md).

### Host And Limits

Apple M4, 10 cores, 16 GiB, macOS 27.2.1, Zig 0.17.1, warm OS cache. Plan 017
limits: graph-read p95 at most 1 s; server RSS ceiling
`H = min(25% of 16 GiB, 8 GiB) = 4 GiB`.

### Requests, Fixed Before Any Budget Was Run

| Label | Endpoints | Expected |
| --- | --- | --- |
| Dubbo `direct` | `dubbo-cluster/.../CacheableRouterFactory.java` `getRouter` to `createRouter` | `found`, 1 hop |
| Dubbo `multi_hop` | `dubbo-cluster/.../SingleRouterChain.java` `route` to `dubbo-cluster/.../router/RouterSnapshotSwitcher.java` `setSnapshot` | `found`, 3 hops |
| Dubbo `exhausted_no_path` | the multi-hop pair reversed | `no_path` |
| `fanout_capped` | synthetic `fanout_0.zig` `f0` to `target.zig` `target`: 12 files of 3000 functions with 40 local calls and one import call each, 1,471,036 reachable candidates, and a disconnected `island.zig` that calls the target | `search_limit_reached` at every tested budget |
| `chain_response_limited` | synthetic 600-hop chain of long names under the directory `chain/dür "q" \ ☃`, default `max_response_bytes` | `response_limit_reached`, byte count equal to an independent re-encoding |
| `chain_found` | the same pair at `max_response_bytes` 2,000,000 | `found`, 600 hops |

The rule in `select`: `direct` is the first definition in snapshot order with an
eligible fact call to another definition; `multi_hop` is the first definition
with a definition at oracle distance exactly three; every selector is unique by
path and name. The tested budgets, 1000, 10000, 100000 and 1000000, were fixed
before the sweep started.

### Results

Every run matched its expected outcome. Each request retained the same outcome
and inspected count across its 20 repetitions. Two blocks per budget and root,
five warmups and 15 measured repetitions each, as in Plan 017's canonical
replay. Times are
p50 / p95 over 15 measured repetitions; ranges cover both blocks.

| Root, request | Budget | Inspected | Traversal ms | End-to-end ms |
| --- | ---: | ---: | --- | --- |
| Dubbo `direct` | all four | 4 | < 0.01 | 99.0-100.0 / 100.0-112.6 |
| Dubbo `multi_hop` | all four | 73 | < 0.01 | 98.7-99.8 / 99.6-101.3 |
| Dubbo `exhausted_no_path` | all four | 2 | < 0.01 | 98.9-100.0 / 99.4-113.8 |
| `fanout_capped` | 1,000 | 1,000 | 0.02 / 0.03 | 8.6-8.7 / 9.0-9.1 |
| `fanout_capped` | 10,000 | 10,000 | 0.17 / 0.19-0.20 | 8.8-8.9 / 9.1-9.2 |
| `fanout_capped` | 100,000 | 100,000 | 1.86-1.87 / 1.94-2.22 | 11.0-11.1 / 11.5-12.2 |
| `fanout_capped` | 1,000,000 | 1,000,000 | 22.6-22.7 / 22.9-23.1 | 32.1-32.2 / 32.4-33.6 |
| `chain_response_limited` | all four | 600 | 0.03 / 0.03-0.05 | 0.5 / 0.5 |
| `chain_found` | all four | 600 | 0.03 / 0.03-0.05 | 2.1-2.2 / 2.2 |

`chain_response_limited` reported `required_path_bytes` 333,593 with
`next_step` `increase_max_response_bytes`, and the proof found at 2,000,000
bytes re-encoded to exactly 333,593 bytes in every run. `fanout_capped` carried
`next_step` `inspect_callers`.

Control (Plan 017 Impact card, sequence p95 over four calls): Dubbo 400.9-428.9
ms, about 100 ms per call; fanout 51.7-59.2 ms; chain 0.8-0.9 ms. The Dubbo
call-path end-to-end time matches one control call: the working-copy preflight
over 4,050 units dominates it, and the traversal is below 0.01 ms.

Memory: peak RSS was 224-226 MiB for Dubbo, 1,235-1,236 MiB for fanout (its
1.7 million assertions, after startup at 1,234 MiB), and 15 MiB for chain, all
under H. Resident size around a request's 20 repetitions did not grow, except
`chain_found`, from 13 to 15 MiB once, with the same value in every block and
budget. The repeated oversized proof (`chain_response_limited`) stayed at 8 MiB
before and after.

### Initial Qualification

The smallest tested budget, 1000, completes the three labeled Dubbo requests
(at most 73 candidates), finds the synthetic proof (600 candidates), and keeps
every case far inside the 1 s graph-read p95 and the 4 GiB ceiling. This was the
initial setting in Stages 3–4. See the acceptance decision below.

Residual risk, for the operator: the rule selects the smallest qualifying
budget, and the labeled Dubbo requests needed few candidates, so the default is
small. The measured cost of larger budgets is low: a capped search of 1,000,000
candidates took 23 ms of traversal and 33 ms end to end. Ordinary requests with
large frontiers will report `search_limit_reached` at 1000 where a larger budget
would have answered. Changing the default needs a plan or decision change, not
a different reading of this rule.

## Stage 4: Expose And Verify The Preview, 2026-12-05

The initial preview was implemented and verified before independent review.

### Changes

- `src/mcp/main.zig` starts the server with the qualified budget, which makes
  `semidx_call_path` and `snapshot.token` part of the preview.
  `--call-path-max-candidates <n>` lowers the budget; zero, a non-number, or a
  value above the default is a usage error (exit 2).
- `fixtures/call_path/` holds the stdio fixture: `start.zig:begin` reaches
  `finish.zig:arrive` in two calls through `middle.zig:relay` and in three
  through `detour.zig`, all cross-file calls through local `@import` aliases;
  `arrive` makes the unresolved call `vanish()`. An edit file breaks the
  shorter route; `restart/before` and `restart/after` hold different pairs at
  the same positions.
- `tests/mcp_call_path_test.zig` (in `zig build test-mcp` and `zig build test`):
  - "semidx_call_path over stdio follows edits and agrees with a fresh index
    after each sync": the uniquely shortest path, every call site checked
    against the line in the file, the unresolved example from the reached
    prefix, preflight rejection of an unsynced edit, token rejection after the
    changed sync, the three-hop route after the break, the two-hop route after
    the restore, and, after the first query and after each sync, the same
    outcome, names, lines, kinds, resolutions, freshness, producers, and call
    sites from a fresh server process over the same files;
  - "a token from a previous process is refused although revision and ids
    repeat": the second process reaches the first's revision and ids for a
    different pair, refuses the replayed request, and answers after fresh
    lookups;
  - "the candidate budget can be lowered at startup and never raised".
- `tests/mcp_smoke_test.zig` lists the new tool.
- `docs/mcp/local_preview.md` documents the tool, token lifecycle, scope,
  depth guidance, outcomes, an evidence example, the unresolved example,
  next-step hints, segment joining, the startup option, and the new errors.
- `MEMORY.md` records the implemented preview behavior.

### Verification

- `zig fmt --check build.zig src tests`: clean.
- `zig build test-mcp --summary all`: all 15 steps succeeded, including the
  three stdio call-path tests and the ten smoke tests.
- `zig build test --summary all`: all 26 steps succeeded.
- `zig build test-core --summary all` and
  `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: succeeded.
- `zig build preview-gate --summary all`: 20 of 20 steps and 7 of 7 tests
  succeeded; a repeated run exited 0.

Several runs were served partly from the build cache of an earlier run at the
same source, so their summaries count only the tests rerun.

## Executor Review, 2026-12-05

Self-review by the executor of the Stage 1-4 diff from `168492a` to `b591b32`
plus the documentation fix below. It is not the independent review the plan's
closure needs; the plan stays `in_progress` until the operator accepts.

### Findings

| # | Severity | Finding | Disposition |
| --- | --- | --- | --- |
| 1 | Low | `docs/agent-policy/tooling.md` listed the MCP tools and the developer-tool inventory without `semidx_call_path` and `semidx-call-path-measure`, and `MEMORY.md` did not name the new measurement command. | Fixed in this commit: both lists and `MEMORY.md` updated. |
| 2 | Open question | The qualification rule yields a 1000-candidate default because the labeled Dubbo requests needed at most 73 candidates; larger budgets measured cheap (23 ms traversal at 1,000,000). | Recorded as residual risk in Stage 3 for the operator; not changed, because the plan's rule is explicit. |
| 3 | Rejected | The root README habit loop does not name the new tool. | README stewardship limits the README to positioning and onboarding; `docs/mcp/local_preview.md` owns the client workflow and now carries it. |

No defect was found in the traversal, token, argument, or rendering code.

### Review Quality Rubric

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Shortest-route, tie, duplicate, cycle, eligibility, and unresolved-example traversal tests in `src/mcp/call_path.zig`; the stdio path with every call site checked against its file line |
| Supported coverage | 2 | Same-file Zig (`src/mcp/root.zig` contract tests), cross-file Zig through import aliases (`tests/mcp_call_path_test.zig`), and Java on Dubbo (Stage 3 labeled requests matching an independent oracle) |
| Incremental equivalence | 2 | "semidx_call_path over stdio follows edits and agrees with a fresh index after each sync": live and fresh signatures equal after the first query, the break, and the restore |
| Failure handling | 2 | "search releases everything when any allocation fails"; token, preflight, endpoint, and argument errors are tool errors with no partial result; the bounded sink never holds more than the budget |
| Fix criteria | N/A | Finding 1 is a documentation omission with no runtime reproduction |

Decision: no blocking finding from this review. Acceptance is the operator's.

## Independent Review, 2026-12-05

Reviewed `0362617` against ADR 027, Plan 032 and the Stage 3 evidence.
The initial acceptance decision is blocked pending the fixes and qualification
below.

| Severity | Finding | Disposition |
| --- | --- | --- |
| P2 | The Stage 3 driver compares only `outcome` and `inspected_candidates` across repetitions in `src/call_path_measure.zig`. The recorded consistency flag cannot detect a changed proof, scope hint, or exact byte count with the same two fields. Its expected-result flag also omits the independent byte comparison. | Fixed in `1e406f4`. The driver fingerprints the complete structured result within each block, outside the timed call, and requires the independent proof size to match when requested. The acceptance replay verifies both. |
| P3 | `renderBounded` in `src/mcp/tools.zig` adds an independent 256-byte JSON staging buffer to storage already sized at `max_response_bytes`. ADR 027 requires temporary proof storage within that budget. | Fixed in `1e406f4`. Sink writes go directly into capped storage. The focused invariant failed before the change (4 extra writable bytes in the test) and passed after it, alongside exact-size and unresolved-example controls in `test-mcp`. |
| Decision | The original Dubbo labels need at most 73 candidates and the chain needs 600. The capped fanout request stops at every tested budget. The sweep measures cost but leaves the useful effect of a larger default unproven. | Resolved by the acceptance replay under the amended Stage 3 rule. |

`zig build test-mcp --summary all` passed 112 of 113 cases (dogfood skipped)
after the sink fix. The optimized measurement driver compiled with
`zig build call-path-measure -Doptimize=fast -- synth --kind chain --hops 600 --out <chain>`.

### Default Budget Qualification

Select **100,000 candidates**. ADR 027 and Stage 3 now require a positive
large-frontier result as well as capped work and oversize-proof evidence.
100,000 is the smallest tested budget that meets the revised rule.
`--call-path-max-candidates` continues to accept values from 1 through the
default. The stdio test fixes the exact default and checks a lower override
and rejection above it.

Two sequential blocks per root and budget used five warmups and 15 timed
requests each on the same 16 GiB Apple M4 and pinned Zig 0.17.1 toolchain.
The [replay inputs, generation procedure and block data](032_bounded_call_paths_evidence/README.md#acceptance-replay)
record the executable hash, outcomes, comparisons, and control timings.
All accepted blocks matched their labels and repeated the complete structured
results within each process.

| Case | Budget | Inspected candidates | Result | Traversal p95 (ms) | End-to-end p95 (ms) |
| --- | ---: | ---: | --- | ---: | ---: |
| Wide frontier with a reachable end | 1,000 | 1,000 | Search limit | 0.02–0.03 | 2.48–2.65 |
| Wide frontier with a reachable end | 10,000 | 10,000 | Search limit | 0.26 | 2.81–2.88 |
| Wide frontier with a reachable end | 100,000 | 16,403 | Found, 3 hops | 0.53–0.55 | 3.06–3.16 |
| Distinct-definition frontier, isolated target | 100,000 | 100,000 | Search limit | 3.05–3.16 | 5.60–5.76 |
| Original synthetic fanout, isolated target | 100,000 | 100,000 | Search limit | 1.91–1.93 | 11.12–16.36 |
| Original 600-hop proof, default byte budget | 100,000 | 600 | Response limit, exactly 333,593 bytes | 0.03–0.04 | 0.66–0.70 |
| Exact 100,000-hop chain, default byte budget | 100,000 | 100,000 | Response limit, 33,715,450 bytes reported | 8.42–9.05 | 67.46–68.03 |
| Three original Dubbo labels | 100,000 | 4, 73, 2 | Found (1 and 3 hops), no path | <0.01 | 98.83–115.62 |

The original fanout process peaked at 1,237 MiB, below the 4 GiB ceiling.
The long-chain process was about 245 MiB before and 326 MiB after its
repetitions. That increase is observable allocator retention at the tested
budget. The 600-hop response-limit proof stayed within 0.07 MiB of its initial
resident size and its independent encoding matched the reported byte count.
The exact-budget chain reaches the target even though a complete proof does
not fit; it returns `inspect_callers` with the response limit.

An exploratory chain used names such as `f16` that the pinned Zig grammar
treats as builtin types. This stopped the path after 16 candidates.
The canonical deep-chain fixture uses `step_N` names, with 100,000 established
calls. The rejected input is excluded from qualification. The synthetic
frontiers establish useful headroom at 100,000. Real task samples are still
needed to measure how often that headroom helps application workflows.

### Acceptance Verification

- `./scripts/check-zig-version.sh` and `zig fmt --check build.zig src tests`
  passed.
- `zig build test-mcp --summary all` passed 112 of 113 cases with the
  repository-copy recovery test skipped in this lane.
- `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent
  --cache-dir <empty-core-cache> --summary all` passed 115 of 116 cases, with
  the Debug external-scale test skipped.
- `zig build test test-mcp preview-gate --cache-dir <empty-full-cache> -j5
  --summary all` exited 0. It passed 41 build steps and 510 of 512 cases,
  with the two expected skips above. All three preview profiles and the
  repository-copy failure-injection cases passed.
- The driver byte-verification control required a size comparison on an
  otherwise successful 600-hop proof without a reported overflow size.
  The original `837d6d0` executable accepted it. The fixed driver reported
  `matches_expected: false` with the same outcome, hop count and size fields.
  The 600-hop overflow control matched the independent encoding.

### Acceptance

Decision: **accepted** at `2b92b08`, after one independent review fix cycle
from `0362617`. Both findings are fixed. Stages 1–4 are complete.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Traversal tests assert shortest order, provenance eligibility and unresolved boundaries. The exact candidate limit succeeds when the frontier finds the target, including the 100,000-hop replay. |
| Supported coverage | 2 | Same-file and cross-file Zig with asserted call-site evidence, plus direct, multi-hop and completed-negative Dubbo probes. |
| Incremental equivalence | 2 | The stdio break and repair agree with a fresh server at each synchronized state. A previous process's token is rejected even when revision and IDs repeat. |
| Failure handling | 2 | Allocator failure paths, byte-count and atomic omission tests, the operator override bounds, and all three preview profiles passed. |
| Root cause | 2 | The proof writer staged encoded bytes in a second buffer. The replay retained too little information to compare entire replies and omitted the independent size check from its verdict. |
| Before and after | 2 | The same sink-capacity assertion failed on the original writer and passed on the fixed writer. The missing-size control passed the original driver and failed qualification on the fixed driver. |
| Neighboring counterexample | 2 | An oversized unresolved example is omitted whole. A proof one byte over its budget still reports its exact size. |
| Positive control | 2 | The exact-fit proof succeeds, the 600-hop overflow agrees with an independent encoding, and all labels match across both acceptance blocks. |

ADR 027 and the preview reference agree on graph authority, work and response
bounds, and snapshot scope. The acceptance evidence applies the relevant
scenario families in `CONFORMANCE.md`. `SPEC.md`, `CORE.md`, the capability
matrix and `GLOSSARY.md` retain their existing scope. Plan 017's task sequence
and Impact control remain comparable. Follow-up 029 remains open for dynamic
dispatch. The next product priority is the first end-to-end application
workflow for explaining a call path.
