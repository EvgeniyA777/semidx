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
