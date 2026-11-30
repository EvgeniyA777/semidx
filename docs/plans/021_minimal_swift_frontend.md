---
title: "Minimal Swift frontend"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-11-29"
---

# 021: Minimal Swift Frontend

## Goal

Make Swift source in an indexed repository visible to the graph: `.swift` files
become source units, top-level types/protocols/functions and direct methods
become definitions with normalized signatures (labels, parameter types, `static`, `async`, return type), and
single-unit closed-type calls become `CALLS` facts only where
[ADR 018](../adr/018_add_minimal_swift_frontend.md) guarantees one target.
Everything else is reported as unsupported or unresolved, never approximated.

Implementation evidence is recorded in the [progress log](../reports/021_minimal_swift_frontend_progress.md).

## Start Rule

The operator requested Swift planning on 2026-11-28.

- **Do not start Stage 1 until the operator has accepted ADR 018**, recorded by
  its frontmatter reading `lifecycle: "accepted"` and `status: "accepted"`. If
  review changes any rule (for example widening call resolution via module
  indexing or covering `extension` declarations), revise ADR 018 and this plan
  first and reapply the Plan Readiness Gate.
- This plan touches none of Plan 015's or Plan 017's files.
- **Sequencing with Plan 020.** This plan and Plan 020 edit the same files:
  - `scripts/setup-tree-sitter-grammars.sh` and `build.zig`;
  - `model.Language`, `src/designator_shape.zig`, and `src/claim_sample.zig`;
  - `src/frontends/root.zig` and `tests/vertical_slice_test.zig`;
  - `default_excluded_directories` and the pinned identity vectors;
  - the capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md`, `README.md`,
    and `docs/mcp/local_preview.md`.

  On 2026-11-29 the operator accepted ADR 017 and ADR 018 and assigned the two
  plans to separate agents working in parallel. That replaces the earlier
  sequence, under which this plan waited for Plan 020. This plan runs on
  branch `swift`, in its own worktree, started from `dev` at `0d8b2a6`, which
  includes Plan 020 Stage 1. It reaches `dev` only on operator command. Before
  each integration, the branch is rebased onto `dev`. Where both plans edit
  one line (language enums, exhaustive switches, grammar lists,
  `default_excluded_directories`), both arms are kept. Whichever plan's
  Stage 3 lands second recomputes the pinned vectors against the combined
  exclusion list.

## Scope

- Pinned `alex-pinkus/tree-sitter-swift` grammar (`0.7.4-with-generated-files`,
  commit `82bb3a533e0801fd2bbaa11dc49676e10bf41948`) in
  `scripts/setup-tree-sitter-grammars.sh` and `build.zig`; the existing
  per-checkout `scanner.c` rule compiles its external scanner.
- `model.Language.swift`, `tree_sitter.Grammar.swift`, the `.swift` mapping,
  and Swift arms in every exhaustive language switch.
- `src/frontends/swift.zig`: definitions, normalized signatures, `DEFINES`,
  `swift.*` labels, uncovered-form diagnostics, and ADR 018 closed-type call
  resolution.
- `.build`, `.swiftpm`, and `DerivedData` in `default_excluded_directories`,
  with pinned source-state identity vectors recomputed.
- Capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md` language list,
  `docs/mcp/local_preview.md`, `README.md`, and one follow-up for Swift
  module/target-scoped extension and cross-file call resolution.

## Non-Scope

- `extension` merging or recording `extension` blocks as type definitions.
- `init`, `deinit`, `subscript`, properties (`property_declaration`),
  `typealias`, `associatedtype`, custom operators, nested types, Swift macros
  (`#...` / `@...`), `#if` conditional compilation evaluation.
- Cross-file same-module resolution, `import` resolution, `REFERENCES`,
  `Package.swift` manifest parsing, `.swiftinterface` / Objective-C / Xcode
  project parsing.
- New shared-core kinds, `module`, `IMPORTS`, persistence, schemas, a semantic
  contract version, or a release.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §3, §4, §6.
- [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md),
  [ADR 003](../adr/003_reject_name_match_assertions.md),
  [ADR 010](../adr/010_designator_is_a_structured_name.md),
  [ADR 018](../adr/018_add_minimal_swift_frontend.md).
- [MEMORY.md](../../MEMORY.md), [SPEC.md](../../SPEC.md),
  [CORE.md](../../CORE.md), [capability matrix](../spec/capability_matrix.md).
- `src/frontends/python.zig` and `src/frontends/elixir.zig` are the structural
  models for explicit-stack walks, per-kind diagnostics, and zero-dependency
  single-unit frontends; `src/frontends/java.zig` is the precedent for
  parameter-type signatures.

## Plan-Level Decisions

- **Grammar pin.** `alex-pinkus/tree-sitter-swift` tag
  `0.7.4-with-generated-files`, commit
  `82bb3a533e0801fd2bbaa11dc49676e10bf41948`, ABI 14 (local runtime accepts
  13–15), shipping pre-generated `src/parser.c` and C-only `src/scanner.c`. Do
  not pin `main` or non-generated tags (they lack `src/parser.c`).
- **Grammar stop rule.** If the pinned checkout fails to compile, link, or load
  at runtime ABI, stop and record the failure in the progress log. Do not switch
  to an unpinned ref or patch the grammar without an operator decision recorded
  here.
- **Producer version.** `frontend.swift` at `plan-021+ts-abi<N>`.
- **No dependencies declared.** Every Swift fact is decided from one unit, so
  the analyzer declares no providers.
- **Verified node shapes (from `0.7.4-with-generated-files`).** Root is
  `source_file`; `class`, `struct`, `enum`, `actor`, and `extension` all parse
  as `class_declaration` (distinguished by anonymous keyword token via
  `childAt`: `class`, `struct`, `enum`, `actor`, `extension`); `enum` uses
  `enum_class_body` while `class`/`struct`/`actor` use `class_body`;
  `protocol` is `protocol_declaration` with `protocol_body` and
  `protocol_function_declaration`; supertypes/conformances sit in
  `inheritance_specifier`; `function_declaration` reuses field name `name` on
  both the function's `simple_identifier` and its return `user_type`, so the
  frontend reads the `simple_identifier` child directly rather than trusting
  `childByFieldName("name")` alone; `parameter` holds optional `external_name`
  and internal `name`; calls are `call_expression` wrapping `simple_identifier`
  or `navigation_expression` (`target`, `suffix` -> `navigation_suffix` ->
  `simple_identifier`) and `call_suffix`. Stage 1 pins each shape with an
  adapter parse test. It also pins the shapes this table does not name yet:
  the return type, `async`, and `static`/`class` modifiers on functions,
  attributes on functions and types, freestanding macro expansions in a type
  body, and `lambda_literal`.
- **Signatures and collisions.** The signature is `[static ]name(label:Type,...)`,
  followed by ` async` and `->Return` when present (ADR 018). Two covered
  callables with one name and signature in one container produce one collision
  diagnostic and no definition.
- **Explicit stack walks.** All binding and call walks use an explicit stack
  with no recursion depth cutoff.
- **Designator shape.** `src/designator_shape.zig` gains a Swift arm: ASCII
  alphanumerics and `_`, separator `.`.
- **Exclusions change identities.** Recompute `pinned_empty_vector` and
  `pinned_one_unit_vector` in `src/source/identity.zig` from the implementation
  and note the update in `fixtures/working_copy_sync/identity_vectors.md`.
- **Setup needs the network once.** Stage 1 reruns
  `./scripts/setup-tree-sitter-grammars.sh` to clone `tree-sitter-swift`; all
  subsequent builds and tests are offline.

## Drift Control

Readiness check, 2026-11-28:

- Constitution §3, §4, §6, §11: answered in ADR 018 with `swiftc 6.4.2` probe
  evidence; no clause reinterpreted.
- `CORE.md`: no shared-core kind admitted.
- `SPEC.md`: owns target languages as an open requirement; Stage 4 adds only
  its row to the implemented-slices table.
- `GLOSSARY.md`: no new durable vocabulary.
- Capability matrix, `MEMORY.md`, `RULES.md`, `docs/mcp/local_preview.md`,
  `README.md`, follow-ups: aligned at Stage 4 closure.

Revision, 2026-11-29: ADR 018 and this plan now answer the pre-implementation
review findings recorded in the progress log:
- `enum` and `actor` calls are never facts (implicit conformances);
- the signature carries `static`, `async`, and return type, and collisions are
  diagnosed;
- condition 6 is decided: no fact inside a closure;
- freestanding macros in a type body and attributed members withdraw facts;
- sequencing with Plan 020 is explicit.

The Plan Readiness Gate was reapplied on 2026-11-29 after ADR 018 acceptance;
see the progress log.

## Stages

### Stage 1: Grammar And Swift Definitions

Purpose: `.swift` units parse through the adapter and record covered
definitions.

Outputs:

- `scripts/setup-tree-sitter-grammars.sh` (`PRODUCT_GRAMMARS`) and `build.zig`
  (`grammar_checkouts`) pin and compile `tree-sitter-swift` in matching order;
- `Language.swift`, `Grammar.swift`, `.swift` mapping (`.swiftinterface`/`.m`/
  `.h` unmapped), and Swift arms in `src/frontends/root.zig`,
  `src/designator_shape.zig`, `src/claim_sample.zig`, and
  `tests/vertical_slice_test.zig`;
- `src/frontends/swift.zig` recording top-level `class`, `struct`, `enum`,
  `actor`, `protocol`, `function`, and direct `method` definitions with
  normalized signatures (ADR 018), `DEFINES`,
  `swift.*` labels, uncovered-form diagnostics per kind (`extension`, `init`,
  properties, `#if`, nested types, etc.), `analysis_failed`,
  `confirmed_absence`, and a Stage 1 diagnostic noting bodies are not analyzed
  for calls yet;
- tests: `.swift` vs `.swiftinterface`/`.m`/`.h` mapping; ABI check and
  external-scanner parse test (multiline strings, nested `/* /* */ */` comments,
  trailing closures, node shapes including `function_declaration` name vs
  return type); covered definitions, roles, signatures, `DEFINES`, labels;
  `extension`, `init`, properties, and `#if` reported as unsupported; broken
  parse stale; script/manifest-only unit `confirmed_absence`; identity
  preserved on body and internal-parameter-name edits and lost on argument
  label, parameter-type, return-type, `async`, or `static` change or type
  rename. Two pairs are distinct entities that keep their identities across a
  body edit to either member: `decode()->Int` and `decode()->String`, and
  `static n()` and `n()`. A same-signature pair (generic-constraint-only
  overloads) produces one collision diagnostic and no definition.

DoD: `zig fmt --check build.zig src tests`, `zig build test-core
-Dgrammars-dir=/nonexistent --summary all`, and `zig build test --summary all`
pass; `zig build run -- <sample.swift>` prints Swift definitions.

### Stage 2: Exact Closed-Type Call Facts

Purpose: record every `call_expression` in covered bodies, resolving facts only
under ADR 018 conditions 1–6.

Outputs:

- unit-level scan for `extension` targets, any `typealias` (top-level or
  nested), top-level freestanding macro expansions, and `#if` directives;
- per-type scan for:
  - the declaration keyword (only `class` and `struct` can yield facts);
  - access level (`private`/`fileprivate`);
  - `inheritance_specifier` and `@` attributes;
  - freestanding macro expansions in the body;
  - member names (properties, enum cases, nested types, methods);
  - attributes on methods, read for both the target and the caller;
- explicit-stack local-binding collector (`parameter`, `property_declaration`,
  `for_statement`, `if_statement`/`guard_statement` optional bindings,
  `catch_block`, `switch_entry`, nested `function_declaration`). The call
  walker tracks `in_closure` state, and no call inside a `lambda_literal`
  becomes a fact;
- ADR 018 conditions 1–6 resolution, structured designators, distinct
  unresolved explanations, and updated `capabilities` declaring `.calls`;
- tests covering every positive and negative case named in ADR 018:
  - positives: bare and `self.`/`Self.` calls in `private` and `fileprivate`
    closed `class`/`struct` types resolve as facts, including calls with
    arguments;
  - unresolved negatives, each with its own reason:
    - `private` and `fileprivate` `enum` and `actor` types (the Probe C and D
      shapes);
    - calls inside closures;
    - `internal`/`public`/`open`/`package` types;
    - top-level functions;
    - types with inheritance or protocol conformances, `@` attributes, or a
      freestanding macro expansion in the body;
    - units with `#if` or a same-file `extension` targeting the type;
    - overloaded member base names, including return-type-only and
      static/instance pairs;
    - attributed target members and attributed caller methods;
    - the Probe H shape (`private typealias B = Box` plus `extension B`),
      and any `extension` in a unit that declares a `typealias`;
    - static/instance context mismatch;
    - local bindings and nested `func`;
    - arbitrary receiver calls (`obj.m()` -> `name = "m"`,
      `qualifier = null`);
    - implicit member expressions;
    - computed callees (empty name);
  - nested local types reported and not walked.

DoD: Stage 1 verification commands pass with every ADR 018 call case tested.

### Stage 3: Scan Policy For SwiftPM And Xcode Projects

Purpose: exclude Swift build artifacts and caches from default scans.

Outputs: `.build`, `.swiftpm`, and `DerivedData` added to
`default_excluded_directories` in `src/source/scan.zig`; pinned vectors in
`src/source/identity.zig` and note in
`fixtures/working_copy_sync/identity_vectors.md` updated; discovery test in
`src/source/discovery.zig` proving `Sources/App/Main.swift` and `Package.swift`
are indexed while `.swiftinterface`, `.build/`, `.swiftpm/`, and `DerivedData/`
are skipped without diagnostics.

DoD: `zig build test-core -Dgrammars-dir=/nonexistent --summary all`,
`zig build test --summary all`, and `zig build test-mcp --summary all` pass.

### Stage 4: End-To-End Proof, Documentation, Closure

Purpose: prove the Swift slice through `Index` and `semidx-mcp`, and align all
owning documents.

Outputs:

- index-level test in `tests/vertical_slice_test.zig` over a multi-file SwiftPM
  tree (two `.swift` files never resolve calls across each other, single-file
  edit is one frontend invocation, broken parse leaves prior claims stale,
  `.build/` excluded);
- manual `semidx-mcp` run over a temporary SwiftPM-shaped root (`Package.swift`,
  `Sources/Demo/`, `Tests/DemoTests/`, `.build/`) recorded in the progress log
  (`semidx_sync`, `semidx_outline`, `semidx_repo_map language=swift`,
  `semidx_references`);
- aligned capability matrix, `SPEC.md`, `MEMORY.md`, `RULES.md` (<= 200 lines),
  `README.md`, `docs/mcp/local_preview.md`, and a new follow-up under
  `docs/followups/` for Swift module/target-scoped extension and cross-file
  resolution;
- progress log and this plan marked completed.

DoD: `zig fmt --check build.zig src tests`, `zig build test-core
-Dgrammars-dir=/nonexistent --summary all`, `zig build test --summary all`,
`zig build test-mcp --summary all`, `zig build preview-gate`,
`./scripts/check-readme-stewardship.sh --all`, and
`./scripts/check-plan-status.sh` pass; `wc -l RULES.md` <= 200.

## Verification Strategy

| Risk | Check |
| --- | --- |
| `class`/`struct`/`enum`/`actor`/`extension` misclassified | keyword-token distinction tests and `extension` unsupported test in Stage 1 |
| `function_declaration` `name` field picks return type | return-typed function and method parse/definition tests in Stage 1 |
| Argument-label overload collides in identity | `greet(to:String)` vs `greet(from:String)` distinct-entity test |
| Return-type or static/instance overload collides in identity | `decode()->Int` vs `decode()->String` and `static n()` vs `n()` distinct-entity tests, plus collision diagnostic test in Stage 1 |
| Implicit conformance brings in another file's protocol extension | `private enum` and `private actor` negative tests in Stage 2 (ADR 018 Probes C and D) |
| Closure binds or rebinds the callee | call-inside-closure negative test in Stage 2 |
| Non-private type extended in another file yields false fact | `internal`/`public` type negative test + two-file index test in Stage 4 |
| Top-level call overloaded in another file yields false fact | top-level call negative test (matching `swiftc` Probes 3–4) |
| Attached macro (`@Observable`) or `#if` alters members | attribute and `#if` negative tests in Stage 2 |
| `typealias` hides an `extension` of `T` | Probe H negative test in Stage 2 |
| Body macro on the caller replaces the call | attributed-caller negative test in Stage 2 |
| `static` vs instance call mismatch | static/instance context mismatch test in Stage 2 |
| External scanner not linked | nested block comments and multiline strings parse test in `tree_sitter.zig` |
| Core gains parser dependency | `zig build test-core -Dgrammars-dir=/nonexistent` |
| Identity vectors drift silently | recomputed pinned vectors in Stage 3 |

## Definition Of Done

- ADR 018 accepted before Stage 1; Stages 1–4 committed with progress log
  evidence.
- `.swift` units indexed under ADR 018; every positive, negative, unsupported,
  and unresolved rule tested.
- All closure commands (`zig fmt`, `test-core` offline, `test`, `test-mcp`,
  `preview-gate`, README and plan-status checks) pass.
- All owning documents agree and make no Swift support claim beyond ADR 018.
