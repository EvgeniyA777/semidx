# Plan 032 Stage 3 Evidence

Raw measurement data for the candidate budget qualification in
[the Plan 032 progress log](../032_bounded_call_paths_for_impact_analysis_progress.md#stage-3-qualify-the-candidate-budget-2026-12-05).
That report owns the interpretation; these files are its inputs and outputs.

## Inputs

Request files read by `semidx-call-path-measure replay` (`src/call_path_measure.zig`):

- `dubbo_requests.json`: the three labeled Apache Dubbo requests and the
  control definition, written by `semidx-call-path-measure select` over
  Dubbo `df9c5e13bc014ef492ec20824f8623a5e092a5b1` before any budget was run.
- `chain_requests.json`: the 600-hop synthetic chain, once at the default
  response budget (byte count verified) and once at 2,000,000 bytes.
- `fanout_requests.json`: the synthetic high-fan-out request whose reachable
  candidates exceed every tested budget.

Each request names its endpoints by root-relative `path` and `name`, resolved
fresh in every process, and the `expected` outcome (and `expected_hops` for a
found path).

## Results

`results/<root>_<budget>_<block>.json`, one per server process: root `dubbo`,
`chain`, or `fanout`; budget 1000, 10000, 100000, or 1000000 candidates;
block 1 or 2. Absolute roots are replaced by placeholders.

| Field | Meaning |
| --- | --- |
| `budget`, `snapshot_revision`, `units`, `assertions` | The server's candidate budget and the published snapshot it answered from |
| `startup_ns`, `rss_before_startup_bytes`, `rss_after_startup_bytes` | Wall time of `Server.init` and resident size around it |
| `control` | Plan 017's Impact card (sync, find_definitions, references, context depth 2) on the control definition: five warmups, fifteen measured repetitions; per-call and whole-sequence timings |
| `requests[]` | Per request: outcome, `matches_expected`, `consistent_across_repetitions`, `inspected_candidates`, `hops`, `required_path_bytes`, `independent_path_bytes` (the found proof re-encoded from its parsed JSON), `next_step`, RSS before and after its repetitions, and `traversal` (the search alone on the snapshot) and `end_to_end` (one JSON-RPC line through `Server.handleLine`, preflight included) timings |
| timings | `n`, nearest-rank `p50_ns` and `p95_ns` (index `ceil(p*n)-1`), `max_ns`, and the first and last five measured durations |
| `peak_rss_bytes`, `rss_at_end_bytes` | `getrusage` peak and Mach resident size at the end of the process |

RSS is the measuring process's own, which holds the server in process; macOS
reports both values in bytes.

## Acceptance Replay

[`acceptance_blocks.json`](acceptance_blocks.json) records the two independent
blocks per root and budget at review. It carries the driver revision, executable
hash, block numbers, control measurements, request outcomes, p50/p95 timings
with the first and last five durations, and peak and resident memory. The
driver compares complete structured results within each block and requires an
independently encoded size match when requested.

Build with `zig build call-path-measure -Doptimize=fast -- synth --kind chain
--hops 600 --out <chain>`. Use the installed `semidx-call-path-measure`
executable for each block. Create the original fanout with `synth --kind fanout
--files 12 --functions 3000 --calls 40 --out <fanout>`. Replay the pinned
Dubbo, original chain, and original fanout at 100,000 candidates using their
committed requests.

Reconstruct the two supplemental Zig roots as follows.

- **Frontier.** Write `branch000.zig` through `branch101.zig`. Each file has
  one `pub fn branch() void` whose body calls `leaf0()` through
  `leaf1023()` in order, then 1,024 empty top-level `fn leafN() void {}`
  declarations. In `entry.zig`, import all files as `b0` through `b101`.
  `pub fn startSmall() void` calls the first 16 branches and then
  `hop()`. `pub fn startWide() void` calls all 102 branches and then
  `hop()`. Define `hop -> bridge -> finish` and an isolated `island` as
  local functions in `entry.zig`. Use `startSmall` as the Impact control.
  Query `startSmall -> finish` with expected outcome `search_limit_reached`
  at 1,000 and 10,000, and `found` in three hops at 100,000. Query
  `startWide -> island` with expected outcome `search_limit_reached` at
  all three budgets. The reachable path costs 17 candidates at the start,
  16,384 from the branch bodies, and one each from `hop` and `bridge`.
- **Deep chain.** Write `chain000.zig` through `chain099.zig`, each with
  `pub fn step_0() void` through `pub fn step_999() void`. Each step calls
  the next local step. The last step in each file calls the first step in
  the next file through the import alias `next`. The last file imports
  `finish.zig` instead and calls its empty `pub fn finish() void {}`.
  Use `chain000.zig:step_0` as the control. Query the first step to
  `finish.zig:finish` at 100,000 candidates. Expect
  `response_limit_reached` with the default proof budget and
  `next_step.action = "inspect_callers"`.

Build the request JSON using the structure of [`chain_requests.json`](chain_requests.json)
and the selectors and outcomes above. Run `replay --root <root>
--requests <request-file> --budget <budget> --warmups 5 --repetitions 15`
twice in separate processes per root and budget. Run one block at a time.
