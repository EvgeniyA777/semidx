---
title: "Evaluate semidx impact reports for GitHub pull requests"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-05"
summary: "Test whether a short report of affected callers and verified call paths helps pull request reviewers find what to inspect."
origin: "conversation"
claims: "none"
related: ["docs/adr/027_explain_impact_with_bounded_call_paths.md", "docs/plans/017_adoption_baseline_and_priority_selection.md", "docs/followups/005_mcp_source_derived_consent_boundary.md"]
promote_when: "A replay of real pull requests shows which review questions the report answers and establishes the data reviewers would share."
---

# 011: Evaluate semidx Impact Reports For GitHub Pull Requests

## Review Question

When a pull request changes a definition, which callers outside the diff
should the reviewer inspect? Generate a short local report with changed
definitions, affected callers, and selected established call paths. Anchor
the evidence to the exact base and head commits. Analyze complete local
source trees so unchanged callers can contribute evidence. Distinguish
missing call facts, unavailable analysis, and exhausted query budgets.
[Bounded call paths](../adr/027_explain_impact_with_bounded_call_paths.md)

## Ways To Deliver The Report

- **GitHub Action.** Evaluate a repository-configured check that runs on the
  selected revision and publishes one concise summary. A pilot can start with
  local report generation and compare it with diff-only review on past pull
  requests.
- **GitHub App.** Evaluate an event-driven integration if several repositories
  need the same workflow or reviewers need on-demand feedback. A companion
  could update a check or comment for the current head commit as the pull
  request changes.

Both would consume the local graph through a companion process. Any report
sent to GitHub needs opt-in for its destination and source-derived fields.
For a replay, record relevant callers found, misleading or missing findings,
and the time needed to answer the review question with and without the report.
[Local operation](../../ARCHITECTURE_CONSTITUTION.md#8-local-operation-is-required)
