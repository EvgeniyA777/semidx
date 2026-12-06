# Backlog

For the current queues, run `./scripts/docs-active.sh` from the repository root.
The command lists unfinished plans, proposed ADRs, open follow-ups, and ideas.
The delivery order is Plan 032, the first end-to-end application workflow,
then indexer improvements driven by that workflow.
[Current priorities](../MEMORY.md#near-term-priorities)

| Looking for | Open |
| --- | --- |
| A stage to resume | [Implementation plans](plans/) and each plan's progress log |
| A confirmed gap or deferred fix | [Follow-up register](followups/README.md) |
| A hypothesis to evaluate | [Research ideas](ideas/) |
| A decision to review | [ADR register](adr/README.md) |

## Entry Points

- **Kotlin application work.** Start with [Plan 026's progress log](reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md) for stage acceptance and [Follow-up 024](followups/024_kotlin_package_and_receiver_coverage.md) for remaining language gaps. [Idea 010](ideas/010_kotlin_compiler_evidence_on_application_tasks.md) proposes comparing local compiler evidence with native semidx on actual application tasks.
- **Impact analysis.** [Plan 032](plans/032_bounded_call_paths_for_impact_analysis.md) covers established call paths. [Follow-up 029](followups/029_potential_impact_through_dynamic_dispatch.md) tracks possible runtime dispatch targets.
- **Adoption and reliability.** [Plan 017](plans/017_adoption_baseline_and_priority_selection.md) owns the paired adoption baseline. [Follow-up 028](followups/028_java_new_package_refresh_allocation_failure.md) tracks the Java sync recovery crash.
