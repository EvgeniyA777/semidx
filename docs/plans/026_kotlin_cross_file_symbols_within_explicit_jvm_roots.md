---
title: "Kotlin cross-file symbols within explicit JVM roots"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-06"
---

# 026: Kotlin Cross-File Symbols Within Explicit JVM Roots

Completed on 2026-12-06. See the [closure review](../reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md#independent-stage-5-closure-review-2026-12-06).

## Goal And Start Rule

Deliver [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
in independently verifiable slices. A Kotlin/JVM compilation with an explicitly
declared closed root gains inter-file navigation for written signature types,
simple top-level calls, and calls on explicitly typed parameters. A different
compilation can reuse the same package and symbol names.

Implementation starts after ADR 023 is accepted and its register row agrees.
The [Plan 020 call-soundness review](../reports/020_minimal_kotlin_frontend_progress.md#post-closure-implementation-review-2026-12-02)
must also close both P1 findings before Stage 0. The receiver check must cover
compiler-selected targets after casts and contract-based refinement, including
the final-class and object examples in the follow-up review.
If the compiler probes contradict a rule, revise the ADR and plan before
enabling that rule. Missing compiler evidence stops admission of the affected
rule. Resume when the relevant probe is reproducible with the repository's
pinned compiler. The progress log will be created when Stage 0 starts at
`docs/reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md`.

Plan 025 also touches `src/root.zig`, `src/frontends/root.zig` and the
vertical-slice tests. Check the active working tree before each integration
stage and integrate overlapping edits in sequence. Kotlin compiler probes
and frontend-specific work can proceed independently.

## Scope And Decisions

- Start with an opt-in closed source-only JVM compilation as defined by
  ADR 023. Roots are immutable per index instance. Each is one independent
  compilation. Use the same configuration at initial scan and after recovery.
- Work in `src/frontends/kotlin.zig`, a Kotlin scope/projection module under
  `src/frontends/`, the analyzer in `src/frontends/root.zig` and `Index` /
  `Upkeep` in `src/root.zig`. Thread the opt-in through the preview startup
  and rebuild code in `src/mcp/{main,root,sync}.zig`.
- Mirror the existing Java and Elixir analyzer/projection patterns. Lookup
  uses reader-local syntax and previously inventoried provider surfaces.
  Only current graph definitions can supply positive external targets.
  Collect closure and blocker evidence from all relevant units, including
  units with no eligible graph definition.
- Each relationship stage includes invalidation before publishing new
  facts. A failed or newly discovered provider can change a previously
  unresolved or resolved result. The source scan and its identity encoding
  keep their existing meaning.
- Defer Gradle execution, implicit compilation discovery, multiplatform and
  Android source sets, classpath symbols, general Kotlin type inference,
  overloads, extension resolution and grammar changes to Follow-up 024. The
  current toolchain pair is the repository's pinned tree-sitter grammar and
  the compiler version reported by `check-kotlin-release.sh`. The compiler
  is needed only to verify rule admission.

## Risk-Based Test Matrix

| Guarantee | Failure risk | Level | Positive case | Negative or parity case |
| --- | --- | --- | --- | --- |
| Scope and launch input | File from another compilation supplies a target | Scope and MCP | Two disjoint explicit roots, including subdirectories | Omitted option, overlap, duplicate, invalid path, symlink, segment-prefix twin, same names in another root |
| Complete declaration surface | Hidden competitor makes a fact unsound | Frontend and index | Current provider and clean package-only unit | Pending, broken or unreadable sibling, unclassified declaration, type alias, uncovered overload, source root becomes unavailable |
| Signature type references | Import, type parameter or nested classifier resolves to the wrong type | Index and compiler | Explicit import alias and same-package lookup across files, each written as `T` and as `T?` with one target, and a subclass method whose in-root superclass chain declares no nested classifier of the name | Wildcard, alias/type-parameter collision (also as `T?`), nested classifier of the type, its companion or its superclass chain (also over an explicit import), superclass outside the root, private provider, repeated visible name, unsupported classpath type |
| Top-level call facts | Scope precedence or applicability yields a wrong callee | Index and compiler | Explicit import alias and same-package zero-parameter call | Local binding, higher-priority import, property or constructor competitor, hidden annotation, default/vararg overload, value or type arguments, nested callable |
| Calls on typed parameters | Extension, type inference or inheritance changes the target | Index and compiler | Visible zero-parameter member of a final class in another file | Nullable, inferred or shadowed receiver, open hierarchy, competing members, inapplicable member and applicable extension |
| Freshness and reader wake-up | An old fact persists or a new provider stays invisible | Index and MCP | Add a provider for an unresolved reader, preserve identity after a body edit | Removal, rename, move between roots, import edit, overload added/removed, break and repair parse, recovery with the same scope options |
| Refresh no-op and isolation | Option changes leak across instances or an unrelated root is reanalyzed | MCP and index | Repeated sync publishes nothing new | Compare different configs over the same source, edit a provider in a disjoint root and verify no Kotlin reader from the other root is reanalyzed |

## Stages

### Stage 0: Compiler Oracle And Baseline

- Verify the pin with `./scripts/check-kotlin-release.sh --latest` as a
  manual check. Compile paired fixtures with the pinned `kotlinc-jvm`.
  Keep two independent compilations with the same package and symbol names.
- Create a small JVM fixture under `fixtures/kotlin-cross-file/` with
  no external dependencies. Its expected targets identify declaration paths,
  names and source locations. The fixture includes examples for each enabled
  rule and a nearby negative that changes one applicability or visibility
  condition.
- Record the existing MCP baseline on this fixture and retain the Plan 020
  kotlinx.coroutines baseline separately. Verify parsing of the required
  signature, import alias, and receiver shapes with the pinned grammar.
- Select a pinned JVM corpus and record its compilation assumptions before
  enabling new rules. Label a small set of signature-type, top-level-call and
  typed-receiver navigation queries by target declaration or expected fallback.
  Include common names shared by separate packages or compilations. Identify
  which queries satisfy the closed-root assumptions.
- Exit when the expected compiler-selected targets and all unsupported
  patterns have explicit observations. Narrow any disputed case and update
  the ADR before continuing.

### Stage 1: Compilation Roots And Declaration Inventory

- Validate the launch and index options and thread them through recovery.
  Check root membership, including opt-out and filesystem exclusions, before
  using any Kotlin provider beyond its own file.
- Build the Kotlin top-level and member inventory and invalidation inputs.
  Track known blockers, empty surfaces, incomplete scans and unit closure.
  Publish existing ADR 017 behavior until Stage 2 establishes the new edges.
- Exit when the scope and declaration-surface matrix cases pass. A parser
  shape that cannot establish closure leaves the candidate unresolved.

### Stage 2: Inter-File Type References And Provider Invalidation

- Add signature `REFERENCES` under ADR 023 rule 1, including reasoned
  unresolved claims when a written simple type occurrence is eligible for
  analysis. `T` and `T?` share the lookup; generic, qualified, function and
  annotated types stay outside it and record no claim. Integrate provider
  dependencies and lookup hints for type names, including the classes a
  superclass chain walk reads.
- The vertical-slice test compares the incremental graph with a fresh index
  after provider addition, edit, rename, removal, closure loss and movement
  between configured roots. Compare by definition identity, path and source
  location, resolution, reason and freshness.
- Exit when both explicit import and same-package fixtures, each as `T` and
  `T?`, resolve to the compiler-confirmed provider, the type-parameter and
  nested-classifier negatives stay unresolved, and the same-name neighboring
  compilation stays isolated. Re-run the `gameboy-lib` rule 1 labels.

### Stage 3: Top-Level Calls

- Add the guarded zero-parameter `f()` rule, its blocker inventory, and
  name-level invalidation for unresolved and resolved readers. Check both
  explicit import aliases and bare same-package calls.
- Exit when the fixture exposes cross-file incoming and outgoing `CALLS`
  through MCP. Adding a competing declaration or breaking a provider
  invalidates affected relationships and matches a fresh index.

### Stage 4: Calls On Explicitly Typed Parameters

- Add the `r.m()` rule using the Stage 2 type resolver and direct member
  inventory. Track member visibility and completeness even when the
  type definition's identity remains stable.
- Exit when the qualifier and applicability twins pass and a same-file edit
  to a provider class's members agrees with a fresh index. Count targets
  by declaration and never infer a runtime dispatch target.

### Stage 5: Corpus Comparison And Closure

- Run `semidx_sync`, `semidx_find_definitions` and `semidx_references` on
  the full fixture with the option both omitted and enabled. Record counts
  of current and pending units, definitions, facts and unresolved reasons
  by rule. Compare the unchanged Plan 020 corpus under default options.
  Re-run the labeled JVM corpus queries. Report incorrect targets, found
  targets, unresolved occurrences and parser failures by rule. Separate the
  acceptance results for eligible queries from the remaining coverage gaps.
- Before replay, record a small set of impact questions from real Kotlin/JVM
  code in the pinned corpus or application. Record the revision, compilation
  options, caller, callee and any hop bound. Use `semidx_call_path` on the
  synchronized index. For a completed negative with an independently verified
  static call path, record the first missing call site, the declaration
  selected by the pinned compiler, and any additional blockers on that route.
  Record search or response limits, unavailable analysis and incomplete build
  inputs separately from missing call facts.
- In the progress log, count questions whose first missing call falls into
  each rule 3 case. Distinguish a second call on the same parameter, an
  earlier unrelated call, a parameter read, a default parameter value, and a
  nested lambda.
  Keep the number of questions checked and identify any unverified target.
  Use repeated, compiler-confirmed gaps to prioritize updates to
  [Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md).
  Evaluate a second call on the same parameter first if it repeatedly blocks
  a task. Any rule expansion goes through a subsequent plan.
- Update the Kotlin capability-matrix section, implemented-slice row in
  `SPEC.md`, `MEMORY.md`, preview launch and source-state documentation,
  and remaining scope in Follow-up 024 and its index entry. Link ADR 017 to
  the opt-in successor. Record closure review and mark the plan and log
  completed.

## Verification And Definition Of Done

- Before Zig changes run `./scripts/check-zig-version.sh`. For each
  implementation stage run focused tests, `zig fmt --check build.zig src tests`,
  and `zig build test --summary all`.
- At closure run `zig build test-core -Dgrammars-dir=/nonexistent --summary all`,
  `zig build test-mcp --summary all`, `zig build preview-gate`,
  `./scripts/check-plan-status.sh` and `./scripts/check-register-status.sh`.
  Keep the Zig test lanes independent of the Kotlin compiler and network.
- Each added fact family has a compiler-confirmed multi-file example, a
  blocking counterexample and an incremental-versus-fresh proof. The default
  scan identity vectors and ADR 017 behavior pass regression tests. The
  repository contains no new shared-core relationship kind or mandatory
  runtime dependency.

## Drift Control

Checked at planning against ADR 017, the Plan 020 corpus and fix log,
Follow-up 024, Java ADR 004, Elixir ADR 019's provider pattern, ADR 014,
`SPEC.md`, `CORE.md`, `CONFORMANCE.md`, `MEMORY.md`, the capability matrix
and the current analyzer and sync recovery entry points. The constitution
and shared-core requirements already cover this slice. The future
documentation changes are listed in Stage 5.
