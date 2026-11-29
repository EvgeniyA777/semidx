---
title: "Minimal Kotlin frontend"
doc_type: "plan"
lifecycle: "active"
status: "blocked"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 020: Minimal Kotlin Frontend

## Goal

Make Kotlin source in an indexed repository visible to the graph: `.kt` files
become source units, top-level classes/interfaces/objects/functions and direct
methods become definitions with parameter-type signatures, and single-unit
member calls become `CALLS` facts only where
[ADR 017](../adr/017_add_minimal_kotlin_frontend.md) Rules A and B guarantee one
target. Everything else is reported as unsupported or unresolved, never
approximated.

Pre-implementation review blocked Stage 1. See the [progress log](../reports/020_minimal_kotlin_frontend_progress.md).

## Start Rule

The operator requested Kotlin planning on 2026-11-28.

- **Do not start Stage 1 until the operator has accepted ADR 017**, recorded by
  its frontmatter reading `lifecycle: "accepted"` and `status: "accepted"`. If
  review changes any rule (for example admitting `.kts` or adding package-level
  cross-file resolution), revise ADR 017 and this plan first and reapply the
  Plan Readiness Gate.
- This plan runs independently of Plans 015 and 017 and touches neither plan's
  files.

## Scope

- Pinned `tree-sitter-grammars/tree-sitter-kotlin` grammar (`v1.1.0`, commit
  `77dd60ea0a9003ce062c9728a513ffe1aaff8c82`) in
  `scripts/setup-tree-sitter-grammars.sh` and `build.zig`; the existing
  per-checkout `scanner.c` rule compiles its external scanner.
- `model.Language.kotlin`, `tree_sitter.Grammar.kotlin`, the `.kt` mapping, and
  Kotlin arms in every exhaustive language switch.
- `src/frontends/kotlin.zig`: definitions, parameter-type signatures, `DEFINES`,
  `kotlin.*` labels, uncovered-form diagnostics, and Rules A/B call resolution.
- `.gradle` and `build` in `default_excluded_directories`, with pinned
  source-state identity vectors recomputed.
- Capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md` language list,
  `docs/mcp/local_preview.md`, `README.md`, and one follow-up for Kotlin
  package-level, import, extension, and receiver call coverage.

## Non-Scope

- `.kts` script files (`build.gradle.kts`, `settings.gradle.kts`).
- `enum class`, `annotation class`, `companion object`, nested classes/objects,
  extension functions/properties, properties/constructors/`init` blocks as
  definitions, `typealias`, infix/operator calls, callable references (`::foo`).
- Cross-unit same-package resolution, `import` resolution, `REFERENCES`,
  Gradle/Maven build descriptors, `.jar`/`.class`/`.klib` reading.
- New shared-core kinds, `module`, `IMPORTS`, persistence, schemas, a semantic
  contract version, or a release.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §3, §4, §6.
- [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md),
  [ADR 003](../adr/003_reject_name_match_assertions.md),
  [ADR 010](../adr/010_designator_is_a_structured_name.md),
  [ADR 017](../adr/017_add_minimal_kotlin_frontend.md).
- [MEMORY.md](../../MEMORY.md), [SPEC.md](../../SPEC.md),
  [CORE.md](../../CORE.md), [capability matrix](../spec/capability_matrix.md).
- `src/frontends/python.zig` and `src/frontends/elixir.zig` are the structural
  models for explicit-stack walks, per-kind diagnostics, and zero-dependency
  single-unit frontends; `src/frontends/java.zig` is the precedent for
  parameter-type signatures.

## Plan-Level Decisions

- **Grammar pin.** `tree-sitter-grammars/tree-sitter-kotlin` tag `v1.1.0`,
  commit `77dd60ea0a9003ce062c9728a513ffe1aaff8c82`, ABI 14 (local runtime
  accepts 13–15), with C-only `src/scanner.c`.
- **Grammar stop rule.** If the pinned checkout fails to compile, link, or load
  at runtime ABI, stop and record the failure in the progress log. Do not switch
  to an unpinned ref or patch the grammar without an operator decision recorded
  here.
- **Producer version.** `frontend.kotlin` at `plan-020+ts-abi<N>`.
- **No dependencies declared.** Every Kotlin fact is decided from one unit, so
  the analyzer declares no providers.
- **Verified node shapes (from `v1.1.0`).** Root is `source_file`; package is
  `package_header` with `qualified_identifier`; imports are `import` (wildcard
  `.*` detected via anonymous token children); both `class` and `interface` are
  `class_declaration` (distinguished by anonymous keyword tokens `class` vs
  `interface` and `enum`/`annotation` inside `modifiers`); `object` is
  `object_declaration`; companion is `companion_object`; supertypes sit in
  `delegation_specifiers`; members sit in `class_body`; functions are
  `function_declaration` with `name` field, `function_value_parameters` (each
  `parameter` holding name, type, optional default), and `function_body` (block
  or expression); extension functions carry a receiver type node before `name`;
  calls are `call_expression` with `identifier` or `navigation_expression`
  target and `value_arguments` / trailing `lambda_literal`. Stage 1 pins each
  shape with an adapter parse test.
- **Explicit stack walks.** All binding and call walks use an explicit stack
  with no recursion depth cutoff.
- **Designator shape.** `src/designator_shape.zig` gains a Kotlin arm: ASCII
  alphanumerics and `_` (backtick-escaped identifiers stay classified by their
  existing bytes), separator `.`.
- **Exclusions change identities.** Recompute `pinned_empty_vector` and
  `pinned_one_unit_vector` in `src/source/identity.zig` from the implementation
  and note the update in `fixtures/working_copy_sync/identity_vectors.md`.
- **Setup needs the network once.** Stage 1 reruns
  `./scripts/setup-tree-sitter-grammars.sh` to clone `tree-sitter-kotlin`; all
  subsequent builds and tests are offline.

## Drift Control

Readiness check, 2026-11-28:

- Constitution §3, §4, §6, §11: answered in ADR 017; no clause reinterpreted.
- `CORE.md`: no shared-core kind admitted.
- `SPEC.md`: owns target languages as an open requirement; Stage 4 updates only
  the implementation paragraph.
- `GLOSSARY.md`: no new durable vocabulary.
- Capability matrix, `MEMORY.md`, `RULES.md`, `docs/mcp/local_preview.md`,
  `README.md`, follow-ups: aligned at Stage 4 closure.

## Stages

### Stage 1: Grammar And Kotlin Definitions

Purpose: `.kt` units parse through the adapter and record covered definitions.

Outputs:

- `scripts/setup-tree-sitter-grammars.sh` (`PRODUCT_GRAMMARS`) and `build.zig`
  (`grammar_checkouts`) pin and compile `tree-sitter-kotlin` in matching order;
- `Language.kotlin`, `Grammar.kotlin`, `.kt` mapping (`.kts` unmapped), and
  Kotlin arms in `src/frontends/root.zig`, `src/designator_shape.zig`,
  `src/claim_sample.zig`, and `tests/vertical_slice_test.zig`;
- `src/frontends/kotlin.zig` recording top-level `class`, `interface`, `object`,
  non-extension `function`, and direct non-extension `method` definitions with
  parameter-type signatures, `DEFINES`, `kotlin.*` labels, uncovered-form
  diagnostics per kind, `analysis_failed`, `confirmed_absence`, and a Stage 1
  diagnostic noting function/method bodies are not analyzed for calls yet;
- tests: `.kt` vs `.kts` mapping; ABI check and external-scanner parse test
  (multiline strings, string templates, node shapes); covered definitions,
  roles, signatures, `DEFINES`, labels; `enum class`, `annotation class`,
  `companion object`, extension functions, and properties reported as
  unsupported; broken parse stale; empty/comment-only unit `confirmed_absence`;
  identity preserved on body/parameter-name/default edits and lost on
  parameter-type change or type rename.

DoD: `zig fmt --check build.zig src tests`, `zig build test-core
-Dgrammars-dir=/nonexistent --summary all`, and `zig build test --summary all`
pass; `zig build run -- <sample.kt>` prints Kotlin definitions.

### Stage 2: Exact Single-Unit Call Facts

Purpose: record every `call_expression` in covered bodies, resolving facts only
under ADR 017 Rules A and B.

Outputs:

- unit-level import/wildcard/top-level-name scanning and per-type member/
  supertype/companion/property/extension scanning;
- explicit-stack local-binding collector (`parameter`, `property_declaration`,
  `multi_variable_declaration`, `for_statement`, `catch_block`, `when_subject`,
  local `function_declaration`) and call walker tracking `in_lambda` state;
- Rules A and B resolution, structured designators, distinct unresolved
  explanations, and updated `capabilities` declaring `.calls`;
- tests covering every positive and negative case named in ADR 017: Rule A
  (`private` class/object bare and `this.m` with exact arity and defaults),
  Rule B (zero-arg bare and `this.m` in non-private types), negatives for
  lambdas, non-private 1+-arg calls, top-level calls, supertypes, companion
  objects, overloads, `vararg`/named/spread/trailing-lambda calls, local
  bindings and local `fun`, wildcard/explicit/aliased imports, `this@Outer.m`,
  navigation/safe calls (`name` with no qualifier), computed callees (empty
  name), and nested local classes/objects reported and not walked.

DoD: Stage 1 verification commands pass with every ADR 017 call case tested.

### Stage 3: Scan Policy For Gradle Projects

Purpose: exclude Gradle build and cache trees from default scans.

Outputs: `.gradle` and `build` added to `default_excluded_directories` in
`src/source/scan.zig`; pinned vectors in `src/source/identity.zig` and note in
`fixtures/working_copy_sync/identity_vectors.md` updated; discovery test in
`src/source/discovery.zig` proving `src/Main.kt` is indexed while `.kts`,
`.gradle/`, and `build/` are skipped without diagnostics.

DoD: `zig build test-core -Dgrammars-dir=/nonexistent --summary all`,
`zig build test --summary all`, and `zig build test-mcp --summary all` pass.

### Stage 4: End-To-End Proof, Documentation, Closure

Purpose: prove the Kotlin slice through `Index` and `semidx-mcp`, and align all
owning documents.

Outputs:

- index-level test in `tests/vertical_slice_test.zig` over a multi-file Kotlin
  package tree (same-package files never resolve across each other, single-file
  edit is one frontend invocation, broken parse leaves prior claims stale,
  `build/` excluded);
- manual `semidx-mcp` run over a temporary Gradle-shaped root (`src/main/kotlin`,
  `build/`, `build.gradle.kts`) recorded in the progress log (`semidx_sync`,
  `semidx_outline`, `semidx_repo_map language=kotlin`, `semidx_references`);
- aligned capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md` (<= 200 lines),
  `README.md`, `docs/mcp/local_preview.md`, and a new follow-up under
  `docs/followups/` for Kotlin package/import/extension/receiver coverage;
- progress log and this plan marked completed.

DoD: `zig fmt --check build.zig src tests`, `zig build test-core
-Dgrammars-dir=/nonexistent --summary all`, `zig build test --summary all`,
`zig build test-mcp --summary all`, `zig build preview-gate`,
`./scripts/check-readme-stewardship.sh --all`, and
`./scripts/check-plan-status.sh` pass; `wc -l RULES.md` <= 200.

## Verification Strategy

| Risk | Check |
| --- | --- |
| `class` vs `interface` vs `enum class` misclassified | keyword-token distinction tests in Stage 1 |
| Extension function misrecorded as plain function | `fun String.ext()` unsupported-construct test |
| Lambda receiver shadows enclosing method | `apply { helper() }` negative test in Stage 2 |
| Cross-file same-package overload/extension produces false fact | non-private 1+-arg call and top-level call negative tests, plus two-file same-package index test in Stage 4 |
| Local `val` with `invoke` or local `fun` shadows member | local-binding and local-`fun` negative tests |
| `vararg` / named / spread / trailing-lambda arity mismatch | dedicated unresolved tests in Stage 2 |
| External scanner not linked | multiline string and template parse test in `tree_sitter.zig` |
| Core gains parser dependency | `zig build test-core -Dgrammars-dir=/nonexistent` |
| Identity vectors drift silently | recomputed pinned vectors in Stage 3 |
| `build` exclusion hides unexpected paths | discovery test plus explicit consequence in ADR 017 and capability matrix |

## Definition Of Done

- ADR 017 accepted before Stage 1; Stages 1–4 committed with progress log
  evidence.
- `.kt` units indexed under ADR 017; every positive, negative, unsupported, and
  unresolved rule tested.
- All closure commands (`zig fmt`, `test-core` offline, `test`, `test-mcp`,
  `preview-gate`, README and plan-status checks) pass.
- All owning documents agree and make no Kotlin support claim beyond ADR 017.
