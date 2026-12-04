---
title: "Java package indexing can crash sync recovery after an allocation failure"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-04"
---

# Java Package Indexing Can Crash Sync Recovery After An Allocation Failure

## Classification

`bug` (P2)

## Source

[Plan 026 Stage 1 fix cycle 1](../reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md#stage-1-fix-cycle-1-2026-12-04)
identified the crash. An independent probe reproduced it on `24d6837`, before
Stage 1, and on `5dc47f0`, with default MCP options on both revisions.

## Current Behavior

Start a server with a Kotlin-only source tree, add the first Java source of a
package, and inject allocation failures during `semidx_sync`. The review used
`src/main/java/b/Added.java` containing `package b; public class Added {}`.
When package key allocation fails after a new map slot has been inserted,
`Packages.note` can return with that slot's list uninitialized. Recovery
crashes while freeing the retired index in `Packages.deinit`. The same
insertion ordering is present in `Packages.noteImports`.

## Deferral

The default MCP probe reproduced the crash before the Kotlin changes. Track
the Java fix separately from the accepted Stage 1 corrections. The scoped
Kotlin recovery fixture uses a Java package already present at startup.

## Acceptance Direction

Keep the package provider and importer maps safe to read and destroy at every
fallible insertion step. After an interrupted sync, the server should preserve
the prior published state and converge to a fresh index on a successful retry.

## Required Tests

- On default MCP options, add the first provider of a Java package and inject
  one-shot and sticky allocation failures during sync.
- Add the first single-type import from an unseen Java package to exercise
  `noteImports` independently of first-provider insertion.
- Check clean teardown, preserved published state on failure, and fresh-index
  parity on retry. Keep an ordinary successful sync as a positive control.
