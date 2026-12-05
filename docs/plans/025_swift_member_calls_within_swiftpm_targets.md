---
title: "Swift member calls within SwiftPM targets"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# 025: Swift Member Calls Within SwiftPM Targets

## Goal

Deliver [ADR 022](../adr/022_swift_member_calls_within_swiftpm_targets.md):
- calls between methods of a `class` or `struct` become `CALLS` facts across
  every file of one conventional SwiftPM target, with the type's same-target
  extensions merged into member lookup;
- ADR 018 condition 2 is amended so that an attribute-macro on another member
  of a type closes nothing.

Everything ADR 022 leaves out stays unresolved with a reason that names the
missing evidence.

Progress log: created at Stage 1 as
`docs/reports/025_swift_member_calls_within_swiftpm_targets_progress.md`.

## Start Rule

- **Do not start Stage 1 until the operator has accepted ADR 022.** Acceptance
  is recorded by its frontmatter reading `lifecycle: "accepted"` and
  `status: "accepted"`, with its index row changed in the same commit.
- If review changes a rule, revise ADR 022 and this plan first and reapply the
  Plan Readiness Gate. Examples of such a change:
  - a wider target-scope rule;
  - a different allowlist;
  - covering `enum` or top-level functions.
- The plan touches no file of an unfinished plan. If another agent is editing
  `src/root.zig` `Upkeep`, `src/frontends/root.zig`, or
  `tests/vertical_slice_test.zig` at the same time, keep both arms on shared
  lines, as Plans 020 and 021 did, and rebase before integrating.

## Scope

- `src/frontends/swift.zig`, producer version `plan-025+ts-abi{N}`:
  - the `swift.member_scope` label over the already-shipped amended
    condition 2 (D1);
  - `extension`, `typealias`, and `package` definitions;
  - the `swift.extended`, `swift.aliased`, `swift.members`,
    `swift.member_scope`, `swift.file_scope`, and `swift.target_layout`
    labels;
  - the `confirmed_absence` rule of ADR 022 section 2;
  - the target-scope call rule over an analysis context.
- `src/frontends/swift_modules.zig` (new): the target-scope projection, its
  aspects, and its reader hints.
- `src/frontends/root.zig`: the Swift analysis context, wired as
  `elixir.Context` is.
- `src/root.zig` `Upkeep`: Swift aspect capture, comparison, and the
  `recordRenames` arm.
- `src/core/graph.zig`: one read-only accessor for a unit's current
  diagnostics, if none exists by then (decision D3).
- Tests in `src/frontends/root.zig` and `tests/vertical_slice_test.zig`, and a
  SwiftPM fixture under `fixtures/`.
- Documentation:
  - `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`, `GLOSSARY.md`;
  - Follow-up 026 and its index row;
  - the ADR 022 and ADR 018 cross-reference.

## Non-Scope

These belong to [Follow-up 026](../followups/026_swift_module_and_extension_resolution.md):
- `enum` and `actor` calls;
- top-level function calls and global overload resolution;
- receiver calls;
- `init` and properties;
- protocol members and protocol extensions;
- extensions of imported types;
- cross-target calls;
- custom manifests, Xcode projects, and the `Source`, `src`, `srcs`, and
  `Plugins` roots;
- `#if` evaluation and macro expansion.

Also out of scope:
- shared-core kinds, `IMPORTS`, persistence, and a semantic contract version;
- running SwiftPM, Xcode, or `swiftc` during indexing;
- scan policy changes;
- unrelated refactoring of the Java or Elixir projections.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §1–§8 and
  §11.
- [ADR 018](../adr/018_add_minimal_swift_frontend.md) and
  [ADR 022](../adr/022_swift_member_calls_within_swiftpm_targets.md).
- [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md) §6,
  the pattern for the projection, context, hints, and `Upkeep`.
- [CORE.md](../../CORE.md), [SPEC.md](../../SPEC.md),
  [MEMORY.md](../../MEMORY.md), and the
  [capability matrix](../spec/capability_matrix.md#swift).
- [Plan 021 progress log](../reports/021_minimal_swift_frontend_progress.md)
  for the grammar quirks:
  - `a + m()` parses as a call of `a + m`;
  - a freestanding macro in a type body fails to parse;
  - `#if` parses as flat `directive` siblings.

## Plan-Level Decisions

- **D1. Amended condition 2 is already shipped.** It went in on 2026-12-02 at
  the operator's request, ahead of this plan: `member_macro` in
  `src/frontends/swift.zig`, with ADR 018 condition 2 revised. Stage 1 only
  exposes it as the `swift.member_scope` label and keeps its tests passing.
- **D2. Surface before rule.** Stage 1 records the module surface and Stage 2
  reads it. The target-scope rule never parses another unit. A
  surface-recording test failing in Stage 2 is a Stage 1 defect.
- **D3. Reading `confirmed_absence`.** The projection must read whether a unit
  with no Swift entity reported `confirmed_absence` in its current analysis.
  - If `Graph` has no public read of a unit's diagnostics, Stage 2 adds one
    read-only accessor. It adds no kind, field, or write path.
  - If adding it touches anything beyond a read, stop. Treat every unit with
    no Swift entity as unknown, which closes fewer scopes, record the change in
    ADR 022, and continue.
- **D4. The allowlist only grows by probe.** A name joins the built-in
  attribute allowlist only with ADR 022's Probe Q run for that name and
  recorded in the progress log. Without `swiftc`, the list stays as ADR 022
  has it.
- **D5. Fixture compilation is evidence, not a test lane.**
  - Stage 4 compiles the fixture package once with
    `swift build --disable-sandbox` offline and records the output.
  - No `zig build` step needs a Swift toolchain.
  - If `swift` is unavailable, record that and keep the fixture to shapes
    already proven by ADR 018 and ADR 022 probes.

## Risk-Based Test Matrix

| Guarantee | Failure risk | Level | Positive proof | Negative or bypass case |
| --- | --- | --- | --- | --- |
| Amended condition 2 | A peer macro on another member adds an overload | Frontend (shipped 2026-12-02; keep passing) | Allowlisted attributes keep a private-type fact | `@Custom` or `@MainActor` on another member, a property, or a nested type makes the call unresolved |
| Manifest layout | A custom layout read as conventional | Frontend | Minimal manifest, and manifest with `.package(path:)`, read `conventional` | `path:`, `sources:`, `exclude:`, `#if`, two bindings, a non-literal name, and a parse error read `custom` or record no entity |
| Target scope | Wrong grouping of units into a module | Projection | `Sources/X`, `Sources/X/sub`, and `Tests/X` | Nearest manifest custom while an outer one is conventional; `src/X`; a file directly in `Sources/`; no manifest |
| Surface entities | Lost extension members, or unstable identity | Frontend and index | Merged same-header blocks; methods under an extension; typealias; body edit and block reorder preserve identity | A header edit records identity loss; a collision inside merged blocks is withheld and listed in `swift.members` |
| File-scope closure | A hazard unit invisible to the projection | Frontend and projection | `confirmed_absence` only for hazard-free units | A file-scope `#if` with a declaration, a top-level macro, or `@MainActor` at file scope opens the scope; so do a zero-entity hazard unit, a pending unit, and a broken parse |
| Cross-file facts | A false fact from a missed competitor | Index | Type plus extension in another file; module-qualified extension; `self.` and `Self.`; a caller in an extension; a subdirectory target; `.external` target and provider dependency | `T` declared twice; a conforming or attributed extension; an alias chain to `T`; an overload in another file; a conditional member; an invisible `private` target; `enum` and `actor`; an undeclared extended type; another target |
| Incrementality | Stale facts after a provider change | Index (`Upkeep`) | Reanalysis results equal a fresh index | Extension added, edited, and removed; manifest flipped custom and back; hazard added and removed; a unit moved between targets; a provider unit's parse broken |

## Drift Control

Checked at planning time:
- the constitution, ADR 018, ADR 019 §6, and `CORE.md` (no kind is admitted);
- `SPEC.md` and the capability matrix's Swift section;
- `MEMORY.md`'s Swift bullets;
- Follow-up 026.

None needs a change before execution.

At closure, Stage 4 updates, or records why it leaves alone:
- the capability matrix Swift section;
- the `SPEC.md` slice row;
- the `MEMORY.md` Swift bullets, which stay under 350 lines;
- the `GLOSSARY.md` term "target scope";
- Follow-up 026 narrowed to its remaining items, with its index row;
- ADR 018's "Consequences", linking to ADR 022.

## Stages

### Stage 1: Amended Condition 2 And Module Surface Recording

Purpose: make every unit record, in graph facts and labels, everything that
can change a type's members, and close the attribute-macro gap.

Outputs:
- `swift.zig`:
  - `swift.member_scope`, read from the shipped `member_macro` flag;
  - `extension` entities with merged same-header blocks, and their methods;
  - `typealias` entities;
  - the `package` entity and `swift.target_layout`;
  - `swift.members`, `swift.extended`, `swift.aliased`, and
    `swift.file_scope`;
  - the narrowed `confirmed_absence`;
  - capabilities roles and producer version.
- Tests in `src/frontends/root.zig` for the first five matrix rows' frontend
  parts, and the identity edits.
- The progress log, created with Plan 025 and the log marked `in_progress`.

Stop rule: if the grammar cannot distinguish a construct the labels need, do
not guess. Examples are an extension header's `where` clause and a manifest
argument label. Treat the construct as a hazard (`open`), or as `custom`,
record the shape in the log, and continue.

Verification:
- `./scripts/check-zig-version.sh`
- `zig fmt --check build.zig src tests`
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`
- `zig build test --summary all`

### Stage 2: Target-Scope Projection And Cross-File Facts

Purpose: resolve calls under ADR 022 section 4 from current facts only.

Outputs:
- `swift_modules.zig`: scope derivation, closure, type and extension lookup
  with alias over-approximation, and merged members;
- the Swift context in `src/frontends/root.zig`;
- the call rule in `swift.zig`, with `.external` targets and dependencies;
- the D3 accessor if needed;
- tests for the "Target scope" and "Cross-file facts" rows.

Verification: Stage 1 commands.

### Stage 3: Invalidation

Purpose: keep incremental results equal to a fresh index.

Outputs:
- `swift_modules.aspectsOf` and the reader hints;
- `Upkeep` capture, comparison, and the `recordRenames` arm in `src/root.zig`;
- `tests/vertical_slice_test.zig` cases for the "Incrementality" row. Each
  case compares facts and unresolved calls after the change against a fresh
  index of the same tree.

Verification: Stage 1 commands, plus `zig build test-mcp --summary all`.

### Stage 4: End-To-End Proof, Documentation, And Closure

Purpose: prove the slice on a SwiftPM-shaped tree and close the plan.

Outputs:
- a fixture package with targets `Core` and `Tool` and test target
  `CoreTests`. It holds positive and negative twins from the matrix and
  compiles offline (D5);
- an end-to-end vertical-slice test over it;
- a manual `semidx-mcp` run recorded in the log;
- the Drift Control closure updates;
- plan and log `completed` / `historical_reference_only`.

Verification:
- the Stage 3 commands;
- `zig build preview-gate`;
- `./scripts/check-plan-status.sh`, `./scripts/check-register-status.sh`, and
  `./scripts/check-readme-stewardship.sh --all`;
- `wc -l RULES.md MEMORY.md`.

## Definition Of Done

1. ADR 022 is accepted, and Plan 025 and its log are `completed` with no
   status or register drift.
2. Every matrix row has a named passing test in `zig build test`.
   `test-core -Dgrammars-dir=/nonexistent`, `test-mcp`, and `preview-gate`
   pass.
3. The fixture's `swift build` output, or the recorded reason it could not
   run, is in the log.
4. No approximate assertion, shared-core kind, scan-policy change, or non-null
   `semantic_contract_version` is introduced.
5. Follow-up 026 lists exactly what remains, and `MEMORY.md` stays under 350
   lines and `RULES.md` at or under 200.
