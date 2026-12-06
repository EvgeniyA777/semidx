---
title: "Kotlin package and receiver coverage"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-06"
---

# Kotlin Package And Receiver Coverage

## Classification

`coverage_gap`

## Source

[ADR 017](../adr/017_add_minimal_kotlin_frontend.md) and
[Plan 020 progress log](../reports/020_minimal_kotlin_frontend_progress.md).
Narrowed by [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
and [Plan 026](../reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md#stage-5-corpus-comparison-and-closure-2026-12-06).

## Current Behavior

Without `--kotlin-closed-root`, the Kotlin frontend resolves calls only to a
zero-parameter member in the same type and source unit under the ADR 017 rule.
Inside an explicit closed source-only JVM root, ADR 023 adds signature type
references and two zero-argument call families: a bare top-level call and a
call on a typed parameter that no parameter read or other call precedes.
Calls that require argument applicability, extension lookup, type hierarchy,
implicit receiver scopes, receivers other than such a parameter, calls inside
lambdas, and compilations that need build-file or classpath evidence remain
unresolved. The pinned grammar rejects modern
context clauses and can misparse some legacy context syntax. It also rejects
valid one-line class bodies with functions or properties and one-line interface
bodies with methods. These failures withhold analysis for the entire file. See
the [Plan 020 review](../reports/020_minimal_kotlin_frontend_progress.md#post-closure-implementation-review-2026-12-02)
for the compiler checks and the detached-annotation diagnostic finding.

## Deferral

A package declaration alone gives insufficient evidence of a compilation
boundary. Candidate order also depends on declaration applicability and on
which receivers the compiler makes available at the call site.

## Acceptance Direction

Explicit closed roots (ADR 023) settled compilation scope for source-only JVM
compilations. Use Kotlin compiler evidence to determine which argument,
overload, extension and receiver forms the frontend can establish next. Keep
unresolved cases visible with reasons specific to the missing evidence.

Plan 026 Stage 5 replayed 10 impact questions on a real compilation inside
the contract. Each compiler-confirmed route stayed unconnected. The first
missing call was a call with value arguments in 6 questions and a rule 3
call in 4: a parameter read before it in 3 (`m.C.isNotEmpty()` before
`m.popC()`) and a nested lambda in 1. A second call on the same parameter
blocked none, so it is not the next priority. In order of the observed
gaps: zero-argument calls on a parameter after reads of it that cannot
refine it (property reads and the parameter's own unrefined member calls);
argument applicability for calls whose arguments are parameters or
literals of written types; calls in inline lambdas such as `repeat` and
`map`; and calls nested in another call's arguments, which the flow walk
orders after the outer call. Any such rule expansion needs its own ADR
amendment and plan.

## Required Tests

Use compiler-verified multi-file positive and negative twins with the same
package name across distinct build roots. Cover explicit and wildcard imports,
competing members and extensions, named/default/vararg arguments, implicit
receivers, and provider edits, removals, and renames. Compare incremental
results with a fresh index.

For a grammar change, compare the old and new pins on the same fixtures and
corpus. Check one-line type bodies against multiline twins and confirm that
annotations retain their declaration association or produce accurate diagnostics.
