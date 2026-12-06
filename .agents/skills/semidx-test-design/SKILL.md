---
name: semidx-test-design
description: "Design the smallest sufficient risk-based test matrix for semidx changes. Use when choosing unit, integration, contract, fixture/golden, language-coverage, runtime smoke, or gate verification."
---

# semidx Test Design

Read `docs/agent-policy/testing.md` and the accepted requirement, plan, ADR,
contract, fixture, or progress log that owns the behavior.

## Workflow

1. Build the risk matrix:

   | Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
   | --- | --- | --- | --- | --- | --- |

2. Choose the lowest level that proves each risk:
   - pure parser, normalizer, key, policy, ranker, or aggregator -> unit test;
   - storage, multi-module runtime interaction, or language frontend interplay
     -> focused integration test;
   - schemas, examples, and public surface payloads -> contract validation;
   - language coverage, semantic identity, resolution levels, stale artifacts,
     and semantic-quality regressions -> fixture/golden test;
   - CLI, server surfaces, process runners, persistence backends, or external
     analysis toolchains -> runtime smoke.
3. Cover only applicable positive, boundary, malformed, stale, unavailable,
   fallback, must-merge, must-not-merge, and regression cases. State why a risk
   category is not applicable instead of silently skipping it.
   For a fix to frontend resolution, use the same resolution rule to select
   the neighboring counterexample and positive control in the
   [review quality rubric](../../../docs/agent-policy/testing.md#review-quality-rubric).
   Cite the language specification or official documentation for expectations
   that depend on language semantics. Record a minimal runtime example and
   the version when execution decides the expected result.
4. Avoid tests that only prove mechanical delegation. Focus on custom semantics,
   identity stability, contract shape, diagnostics, fallback, and failure risk.
5. Run focused checks first, then required lanes. Retain exact command evidence
   and disclose environment limitations.
   During a suite audit or a test move, trace the build target through its
   test roots, imports, filters, and skip conditions. Separate source
   inventory, executed cases, and instrumented coverage in the evidence.
   For a move, compare the executed case names and skip outcomes before and
   after, allowing for module name changes. If case-level execution evidence
   is unavailable, identify what the comparison could verify.
   For a reproducible defect, run the smallest regression case before fixing
   it. Check which assertion failed, then repeat the same case after the fix.
   For example, if an edit incorrectly preserves a resolved call, assert the
   call's resolution after the edit. A parser setup failure tells you nothing
   about that regression. If the original behavior cannot be reproduced,
   identify which side of the comparison you actually observed.
   For an incremental discrepancy, reduce both the files and the ordered
   edits while preserving the mismatch. Replay that history, then index the
   same final bytes from scratch. Identify each call by source location and
   destination path/name or unresolved designator, and compare its resolution.
   Look up entities separately in each index because their numeric IDs are local.
6. Update the progress log with the matrix, commands, results, omissions, and
   residual risk when the task is plan-driven.

Do not use an easier mock or hand-built artifact as proof of a live frontend,
toolchain, database, or transport signal unless the plan explicitly scopes the
check to pure logic.
