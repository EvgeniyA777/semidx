---
name: semidx-progress-log
description: "Create and maintain semidx staged-plan progress logs and clean handoffs. Use when executing a documented plan, recording stage results, commits, verification, review findings, blockers, residual risk, or preparing a short handoff."
---

# semidx Progress Log

Use this skill when a task executes or updates a documented staged plan.

## Durable Logs

- Follow the Progress Logs and Frontmatter sections of
  `docs/agent-policy/documentation.md` for location, frontmatter, lifecycle,
  status, plan/log status agreement, and English-only committed text.
- Create or update the companion log before or during the first implementation
  stage.
- Keep log updates in the same coherent commit as the implementation or
  documentation change when practical.

## What To Record

- stage name, status, and meaningful outcome;
- changed files and commit hash when available;
- exact verification commands and results, including skipped checks;
- review findings and disposition: accepted, fixed, rejected, deferred, or
  unresolved;
- blockers, environment limitations, and residual risk;
- next-stage handoff, including executor/model recommendation only when the plan
  requires one.

Do not paste chat transcripts, hidden reasoning, raw tool traces, secrets,
credentials, or unbounded logs.

When a long task needs a fresh context, use the nearest natural stopping
point, such as a reproduced failure or a verified stage. In the existing
handoff, name the last observation, the question still open, and the next
command or file that can answer it. If a plausible approach was ruled out,
include the evidence so the next session can skip that investigation. On
resume, compare the recorded revision and relevant working files with the
current checkout before reusing the result.

## Closure

When a plan or stage finishes, mark completed work as historical instead of
leaving stale checklists. Update `MEMORY.md` when runtime behavior,
constitutional properties, conformance requirements, active assumptions, known
gaps, or priorities materially changed.

For a temporary clean-context handoff, use root `progress.txt` only when needed:

```text
## Done
- <completed work and commits>

## In progress
- <current coherent task>

## Remaining
- <next steps>

## Current problems
- <blockers and exact evidence>
```

Remove `progress.txt` after it is consumed; durable state belongs in reports and
`MEMORY.md`.
