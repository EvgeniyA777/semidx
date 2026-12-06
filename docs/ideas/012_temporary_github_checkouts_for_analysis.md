---
title: "Evaluate temporary GitHub checkouts for local analysis"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-05"
summary: "Try a companion command that prepares a pinned temporary checkout for semidx queries about an external repository."
origin: "conversation"
claims: "none"
related: ["docs/mcp/local_preview.md", "docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md", "docs/plans/017_adoption_baseline_and_priority_selection.md"]
promote_when: "Repeated dependency investigation tasks show that preparing and identifying external checkouts costs enough time to justify a companion command."
---

# 012: Evaluate Temporary GitHub Checkouts For Local Analysis

An agent investigating a dependency often needs to find a declaration or
trace a call in the version the project actually uses. Try a companion
command that accepts a GitHub repository and a ref, records the resolved
commit, and prepares an isolated local checkout. It can then launch the
existing semidx process with that checkout as its root. The companion owns
retrieval, any credentials, and cleanup. The commit remains visible so the
user can cite or reproduce the result.
[Local MCP setup](../mcp/local_preview.md)

Compare the command with a manual checkout and the same local queries on a
few public dependency tasks. Measure time to the first useful answer and
whether a second run can reproduce the same commit and evidence. Record any
analysis limits caused by generated files or incomplete build inputs.
