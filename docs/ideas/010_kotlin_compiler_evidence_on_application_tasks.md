---
title: "Evaluate Kotlin compiler evidence on application tasks"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-05"
summary: "Compare native semidx with a small standalone Kotlin Analysis API probe on real application questions before choosing an integration or extending the native resolver."
origin: "conversation"
claims: "checked"
claims_as_of: "2026-12-05"
related: ["docs/adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md", "docs/plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md", "docs/followups/024_kotlin_package_and_receiver_coverage.md", "docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md", "docs/plans/017_adoption_baseline_and_priority_selection.md"]
promote_when: "A pinned application compilation and independently labeled tasks expose a repeated navigation gap, and a local probe can be reproduced with versioned inputs."
---

# 010: Evaluate Kotlin Compiler Evidence On Application Tasks

## Question

Which missing answers cost time when working on the Kotlin application, and
which can a local compiler-backed probe recover reliably? Use the results to
choose a targeted native fix, an optional source of language evidence, or the
existing editor as the practical answer for that workflow.

[Plan 026](../plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
provides the native baseline. The [closed-root input premise](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md#compilation-scope)
admits complete source-only JVM compilations with only the standard library
and JDK outside that root. The application's build configuration determines
whether that premise holds for the measured inputs.

## First Experiment

1. Pin one relevant compilation and its source, compiler, JDK, source set,
   classpath, build inputs and generated inputs where applicable. Take real
   examples from application work, such as navigating an imported extension,
   confirming an overload, or rechecking a call after a signature edit. A
   closed-root fixture can qualify the harness while the application is
   unavailable. Application coverage needs application evidence.
2. Freeze expected source locations or expected uncertainty before comparing
   tools. Separate parser failures, unsupported compilation inputs, correct
   targets, wrong targets and unresolved occurrences. Compare the same
   eligible calls first and preserve the counts for additional coverage. Track
   manual source lookups on actual tasks if workflow benefit is part of the
   experiment.
3. Use native semidx and a small developer-only Kotlin Analysis API Standalone
   program in an isolated local workspace. Start with a selected call site
   and report its resolved declaration, source location and relevant inputs.
   Verify that the pinned API and its dependencies can be prepared and run
   reproducibly. The official API describes Standalone support and documents
   API instability. [Analysis API](https://analysis-api.kotlinlang.org/) ·
   [API reference](https://kotlin.github.io/analysis-api/api/analysis-api/org.jetbrains.kotlin.analysis.api/)
4. Change a source file and compare the edited state with fresh analysis.
   Exercise a change of compilation inputs with unchanged source bytes. Record
   setup effort, cold startup, time to answer after an edit and peak RSS. A
   future integration needs provenance and a binding to source contents and
   the effective compilation inputs. Provider symbols are evidence for local
   reconciliation under the graph's own identity rules. [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)

## When To Compare Other Tools

- The official Kotlin LSP is an editor-workflow comparison if navigation on the
  actual build is the problem. Its documentation lists JVM Gradle and Maven
  support and describes Android Gradle Plugin support as experimental.
  [Kotlin Language Server](https://kotlinlang.org/docs/kotlin-lsp.html)
- SCIP is a batch symbol and occurrence format. Compare it when project-wide
  navigation or artifact exchange matters. The indexer's build support and the
  output's call-site evidence need verification on the chosen compiler and
  build. `scip-java` documents automatic Kotlin Gradle indexing and lists
  Android as unsupported in its automatic Gradle integration.
  [SCIP schema](https://github.com/scip-code/scip/blob/main/scip.proto) ·
  [Indexer documentation](https://github.com/scip-code/scip-java/blob/main/docs/getting-started.md)

Reuse evidence from past provider prototypes as context. Any runtime admission
of compiler evidence requires its own decision and incremental verification.
Keep the probe local and opt-in under the [constitution](../../ARCHITECTURE_CONSTITUTION.md#8-local-operation-is-required).
