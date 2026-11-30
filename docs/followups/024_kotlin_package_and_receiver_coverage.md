---
title: "Kotlin package and receiver coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
---

# Kotlin Package And Receiver Coverage

## Classification

`coverage_gap`

## Source

[ADR 017](../adr/017_add_minimal_kotlin_frontend.md) and
[Plan 020 progress log](../reports/020_minimal_kotlin_frontend_progress.md).

## Current Behavior

The Kotlin frontend resolves calls only to a zero-parameter member in the same
type and source unit under the ADR 017 rule. Calls that require argument
applicability, extension lookup, type hierarchy, implicit receiver scopes, or
package and import lookup remain unresolved. The pinned grammar rejects modern
context clauses and can misparse some legacy context syntax.

## Deferral

A package declaration alone gives insufficient evidence of a compilation
boundary. Candidate order also depends on declaration applicability and on
which receivers the compiler makes available at the call site.

## Acceptance Direction

Establish compilation scope and provider selection with an explicit dependency
model. Use Kotlin compiler evidence to determine which argument, overload,
extension and receiver forms the frontend can establish. Keep unresolved cases
visible with reasons specific to the missing evidence.

## Required Tests

Use compiler-verified multi-file positive and negative twins with the same
package name across distinct build roots. Cover explicit and wildcard imports,
competing members and extensions, named/default/vararg arguments, implicit
receivers, and provider edits, removals, and renames. Compare incremental
results with a fresh index.
