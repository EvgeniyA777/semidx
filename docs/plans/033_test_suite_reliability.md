---
title: "Test suite reliability and incremental regression coverage"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-05"
---

# 033 Test Suite Reliability And Incremental Regression Coverage

Use the [progress log](../reports/033_test_suite_reliability_progress.md) from
the first implementation stage. The review input inventories tests in source.
Use a named revision and executed test evidence for lane results. Use
instrumented runs for line or branch coverage and fixture assertions for
semantic coverage.

## Scope And Order

1. Establish a reproducible baseline for the existing lanes.
2. Run that baseline on GitHub Actions for pull requests and the default branch.
3. Add a deterministic Python edit-history pilot to the full lane.
4. Move one coherent group in each oversized suite and verify discovery.
5. Qualify a bounded parser-input fuzz pilot in a separate lane.

The scope is verification and test organization for existing behavior. Keep
semantic expectations, the parser ABI boundary and local operation as defined
by [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md) and
[ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md).
Public contracts, language capability expansion, release automation, and
repository-wide coverage targets are outside this plan.

## Baseline Evidence

| Observation | Evidence |
| --- | --- |
| GitHub Actions checks attribution. The test lanes have no workflow. | [Existing workflow](../../.github/workflows/agent-attribution.yml) |
| `test-core` registers the core and source tests. `test` also registers the parser adapter, frontends, integration tests, MCP unit tests and MCP stdio smoke. `test-mcp` runs that same MCP pair. | [Build graph](../../build.zig) |
| `preview-gate` runs dogfood, including allocation-failure recovery, plus the fixture and sync-trust profiles. | [Build graph](../../build.zig), [habit loop gate](../mcp/habit_loop_gate.md) |
| The external-scale case skips in Debug. The ordinary MCP unit artifact skips the repository-root-only dogfood case. Several symlink cases can skip when symlinks are unavailable. | [Core scale test](../../src/core/scale_test.zig), [MCP tests](../../src/mcp/root.zig), [discovery tests](../../src/source/discovery.zig), [integration tests](../../tests/vertical_slice_test.zig) |
| Existing edit histories give focused fresh-index evidence. Kotlin's comparator observes calls and references. A Python pilot can build on the existing re-export and package edit histories. | [Integration tests](../../tests/vertical_slice_test.zig) |
| The existing baseline qualified Zig 0.17.1, tree-sitter 0.26.3 and the pinned translator on arm64 macOS, including a cold-cache build after toolchain setup with network denied. Linux qualification is pending. | [Plan 031 evidence](../reports/031_zig_0171_toolchain_migration_progress.md#verification) |

During planning, `zig build test preview-gate -j5 --summary all` with explicit
local parser paths passed 37 build steps and 499 of 501 registered cases on
an isolated copy of `4fccf8e` on arm64 macOS. All three preview profiles passed.
The two skips were the Debug external-scale case and the repository-root-only
MCP case, which ran under dogfood. Formatting and the parser-free core passed.
The full lane returned status 1 with the parser setup diagnostic when both
parser paths pointed at `/nonexistent`. Stage 0 repeats the baseline on the
revision selected for implementation and captures the named test cases.

## Risk Matrix

| Guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| Parser-free core and reproducible full tests | Runner defaults or cache hide a missing dependency | Build integration | Run parser-free core and a cold full Linux job using the exact Zig pin and a matching parser prefix | Point core and full at nonexistent parser inputs. Core succeeds and full reports setup requirements | `test-core`, `test`, workflow logs |
| Preview process and synchronization remain trustworthy | CI omits the real stdio process or hides a gate failure | Runtime smoke | All three existing preview profiles complete on the pushed default branch or by dispatch | A failing step reports failure. Existing pre-sync rejection and recovery checks still run | `test`, `preview-gate` |
| Edits maintain current Python call assertions | Invalidated providers leave stale facts or wrong targets visible | Fixture integration | Compare current call assertions after each edit to a cold index. Assert the expected call transitions independently | Missing provider, competing local binding, failed parse, and repair | Fixed-seed replay and labeled control in `test` |
| Moving tests preserves executable coverage | Missing import silently drops a group | Build integration | Compare the executed case names and outcomes before and after each move | Every moved named case appears in the full and relevant focused lane | Runtime case inventories |
| Parser adapter handles malformed input within a bounded budget | Native parse crashes, leaks, hangs or returns an invalid tree shape | Adapter integration | Real Python grammar with valid and malformed seed inputs under the testing allocator | Syntax error is visible on the tree. The existing large-input case exercises cancellation | Ordinary corpus replay, adapter budget test and bounded local fuzz command |

## Stage 0 Establish The Execution Baseline

- Use an isolated copy of the tracked revision, the compiler from
  [`.zigversion`](../../.zigversion), and the existing parser setup. Record host,
  toolchain pins, cache state, elapsed time, summarized counts, and the
  rationale for each observed skip. Include the exact build commands.
- Run `./scripts/check-zig-version.sh`,
  `zig fmt --check build.zig build.zig.zon src tests`,
  `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all`,
  `zig build test --summary all`, and `zig build preview-gate --summary all`.
  Capture named integration and frontend test cases from the built test
  executables with their output redirected off the terminal. Save sorted case
  names and outcomes in the log or a log-owned artifact. Repeat the inventory
  on the actual pre-move revision in Stage 3.
- Keep the optimized scale command `zig build test-core -Doptimize=fast`
  visible in the log. Default CI uses the Debug workload. Run the optimized
  lane separately when scale behavior changes. See the
  [Plan 011 scale evidence](../reports/011_external_scale_graph_query_indexes_progress.md).
- Exit when the intended lanes pass on an identified tracked revision. If a
  pre-existing failure blocks the baseline, record the reduced reproduction
  and owner. Resume the affected stage after the baseline is green. Preserve
  the reproducer from [Follow-up 028](../followups/028_java_new_package_refresh_allocation_failure.md)
  for its Java recovery fix.

## Stage 1 Add CI

- Add `.github/workflows/verification.yml` on pull requests and pushes to
  `main`, the current default branch. Use `ubuntu-24.04` on x86-64 for the
  initial configuration. Read the Zig version from `.zigversion` and verify
  the downloaded distribution checksum. The core job runs formatting and the
  parser-free core command from Stage 0.
- The full job provisions tree-sitter 0.26.3 and the existing pinned grammars
  and translator in an explicit setup step. Pass a single local runtime prefix
  containing the matching header and static archive. Run `zig build test
  --summary all` against the prepared inputs. Reuse the existing setup script
  and qualify it from cold caches before relying on any cache. Keep network
  fetches in setup. Use read-only repository permissions and no credentials
  beyond checkout.
- Run a separate `preview-gate` job on default-branch pushes and manual
  dispatch, with the same preparation inputs. A successful full job covers
  `test-mcp`. A successful preview job covers dogfood. Keep both narrower
  commands available for local diagnosis. Report failures through the actual
  job result. Keep branch-protection settings outside workflow delivery.
- Exit when an actual cold Linux Actions run passes full and core, a preview
  job passes all three profiles, and qualification logs show the missing-input
  check from the matrix. If the pinned Linux toolchain fails to provision,
  record the failing input and keep the lane unqualified until that same
  configuration passes. Update [testing policy](../agent-policy/testing.md)
  and [memory](../../MEMORY.md) with the qualified lane schedule.

## Stage 2 Generate And Replay Python Edit Histories

- Add a test-only suite under `tests/`, reached by the existing `test` target.
  Reuse the temporary tree, scan and publish paths in
  [`vertical_slice_test.zig`](../../tests/vertical_slice_test.zig). Extract
  only the test helpers needed by both callers.
- Use a three-file package with a caller, a re-export and a provider. Generate
  histories from a checked-in set of 16 seeds, with at most 12 edits per history.
  Cover provider addition, exact move and removal, a function body edit, a
  local binding that shadows the call, and a syntax break and repair. Use one
  labeled sequence to prove the expected fact, unresolved fallback, and
  restoration on actual source.
- After each edit, compare source-state identity and the sorted multiset of
  current `CALLS` assertions at the tracked call sites against a fresh index
  from the same bytes and options. Match by source path, owner and occurrence,
  and by destination path and declaration or unresolved designator. Include
  resolution category and reason. Require the parse-failure diagnostic for
  broken input and test exclusion of stale claims from current queries. Check
  entity identity within the incremental history for a body edit and a
  supported exact file move. A fresh index can have different numeric IDs,
  identity events and analysis history (for example `pending` versus `stale`).
- Each failure prints the seed and ordered edits. Save one focused failing
  history as a deterministic regression when the pilot exposes a defect.
  Exit when repeated ordinary runs replay the same histories, at least one
  history exercises every edit family, and the labeled control detects a
  deliberately wrong expected target or resolution.

## Stage 3 Pilot The Suite Split

- Move the existing Python integration cases to
  `tests/integration/python_test.zig` and the Python frontend cases to
  `src/frontends/tests/python_test.zig` in separate commits. Keep the two
  existing build test roots reachable from `test`. Register the extracted
  cases explicitly. Keep language-neutral and mixed-language cases in their
  existing suites. Leave tests that need private implementation details near
  those details. Share only test helpers with confirmed cross-file callers.
- Add focused execution via `zig build test-python` using the same moved
  sources. Confirm this runs the intended cases by name. Keep production
  visibility and fixture paths as before. Compare the before/after default
  lane's case inventory as a multiset, allowing for changed module qualifiers.
  Preserve assertions, skip conditions, and fixture inputs.
- Coordinate this move with the owners of
  [Plan 025](025_swift_member_calls_within_swiftpm_targets.md) and
  [Plan 026](026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md) if
  they are editing the same files. Pause the overlapping move while those
  files are being changed, then capture the baseline again and recheck
  each case. Update any live plan's file references affected by the move.
- Exit when both focused groups and all original cases run with their expected
  outcomes. Use the result to inform later moves by language or scenario.

## Stage 4 Qualify Parser Fuzzing

- Add one adapter test using `std.testing.fuzz` with the real Python grammar.
  Seed it with valid, empty, truncated, and malformed local source. Bound
  parser input to 4 KiB, apply the adapter byte budget, and give the fuzz
  run a process timeout. Check valid and malformed controls through
  `root.hasError()` and check returned root byte ranges against the input.
  Test byte-budget cancellation with the existing large-input adapter case.
  Use the test allocator for Zig allocations and clean up the native parser
  and tree for every input.
- Run the committed corpus in `zig build test`. Put active fuzzing in a
  dedicated `zig build fuzz-parser --fuzz=1000` target. Qualify the exact
  compiler's command on the chosen host. If the build runner or linked C
  adapter cannot run it, keep the deterministic corpus test and log the
  reproducer. Resume active fuzz qualification once that failure is resolved.
- Exit when the corpus runs in the full lane, the bounded fuzz command exits
  successfully, and an input from the same harness can be replayed as a
  standalone regression. Report the host and input budget. Consider a
  scheduled lane after measuring runtime and reproducibility.

## Priority And Closure

Complete [Plan 032](032_bounded_call_paths_for_impact_analysis.md) in its
current priority. Stage 0 and CI qualification need no edits to its source.
Treat the generator and the two file moves as smaller checkpoints. Expand
language coverage only where a language plan or a reproduced defect justifies
it. Add tests to developer measurement tools when their output is used as
decision evidence. Instrumented line or branch coverage can follow where a
specific coverage question warrants the toolchain work.

At closure, compare the evidence with the
[constitutional scenario families](../../CONFORMANCE.md#required-scenario-families)
and keep it fixture-scoped. [SPEC](../../SPEC.md#coverage-and-conformance),
[CORE](../../CORE.md#entity-definitions), and the
[capability matrix](../spec/capability_matrix.md) retain ownership of semantics
and coverage claims. The [testing policy](../agent-policy/testing.md) owns the
verification lanes and [memory](../../MEMORY.md) records the qualified state.
Record exact commands, case outcomes, and any residual risk in the progress log.
