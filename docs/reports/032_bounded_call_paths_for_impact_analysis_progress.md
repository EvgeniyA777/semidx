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
