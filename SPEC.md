---
title: "Companion requirements"
doc_type: "specification"
lifecycle: "active"
status: "draft"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# semidx Requirements

The companion requirements document named by role in
[ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md). This is a draft
requirements entry point, not a complete implementation specification or a
published runtime contract. Document ownership is recorded in the
[documentation policy](docs/agent-policy/documentation.md). The architecture
rationale lives in [ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md), and
reviewable checks live in [CONFORMANCE.md](CONFORMANCE.md).

## Core Contract Lifecycle

[CORE.md](CORE.md) owns the kinds, definitions, and admission evidence. A
candidate has no published-contract status: it may be edited, replaced, or
rejected. Acceptance requires all constitutional admission requirements,
resolved transitive dependencies, declared frontend coverage, and conformance
fixtures. An accepted definition is not evidence of implemented support.

A published roster has an explicit version identifying the accepted definitions
and a published coverage matrix. Every snapshot and query contract must identify
the semantic contract version it uses. Historical definitions remain available
so old assertions retain their original interpretation.

Corrections to membership or meaning require a new contract version and a
migration record. That record names the affected kinds and consumers, explains
the defect and replacement, and specifies conversion or reanalysis, identity
handling, deprecation, compatibility, and retirement conditions. A conversion
must not claim semantic equivalence it cannot establish. Version mismatches and
unsupported versions produce explicit results, never silent reinterpretation.

An erroneous kind may be absent from a corrected roster; consumers using that
roster must be able to observe the change. Retiring support for an old version
does not erase its definition or silently relabel its assertions. Exact version
encoding and compatibility windows remain requirements to settle before the
first contract publication.

## Core Admission Criteria

[CORE.md](CORE.md) assesses every candidate against the five criteria below.
They were constitutional text before the constitution was distilled to product
identity. Admission mechanics are changeable requirements, so they live here; the
constitutional boundary they serve is
[section 6](ARCHITECTURE_CONSTITUTION.md#6-language-frontends-preserve-meaning).

**Adequacy.** The core must be sufficient for a consumer to ask, across
languages, what entities exist and what refers to what. A core that cannot carry
existence and reference does not make frontends comparable, which is the only
reason it exists. This is a floor on the accepted roster, not on any one
candidate: a candidate carrying it may be replaced by a better definition, but it
cannot simply be rejected and leave the floor unmet.

**Identical meaning.** A kind may be core only if it means the same thing in
every supported language. This is a test of meaning, not of presence. A kind may
satisfy it even where some language has no instances of that kind; it must also
satisfy the other criteria.

**Honest absence.** A frontend produces a core kind only where its language
actually has one. Confirmed absence, absence of the construct from the language,
and inability of the frontend to analyze that construct must remain
distinguishable to consumers. A frontend must never substitute an approximation
for a core kind it cannot produce. A language whose frontend cannot produce some
core kind is supported with that coverage reported unavailable, not excluded.

**Subsidiarity.** A kind may be core only when the cross-language question it
answers is well-posed for every supported language and belongs to the guaranteed
common model. A question confined to particular languages is answered by a
declared mapping between those languages' extensions. The ability to map one
pair does not disqualify a kind the common model needs. Requiring every language
to map toward one common target is a core kind in disguise and is governed as
one.

**Common cost.** Adding a core kind obliges every existing frontend to conform to
its definition when producing it and to declare its coverage. It does not require
a frontend to extract an unsupported construct. The core therefore does not grow
casually: each addition requires a conformance and coverage assessment across
frontends, with limitations exposed through the capability matrix.

A candidate is accepted only when all five criteria are assessed, its transitive
dependencies are resolved, its frontend coverage is declared, and its conformance
fixtures exist.

## Coverage And Conformance

The capability matrix identifies language, producer version, entity and
relationship coverage, and identity limitations, including source ingestion.
It distinguishes a construct
absent from a language, unavailable frontend analysis, and confirmed absence in
an analyzed source snapshot. Analysis failures are reported separately.

For each supported kind, fixtures must establish admission meaning and expected
facts, partially resolved assertions, and approximate assertions. Reference
query fixtures include specialized relationships such as calls without counting
the same occurrence twice. Resolution evidence and mapping provenance remain
visible through every public surface.

Conformance scenario families are owned by
[CONFORMANCE.md](CONFORMANCE.md#required-scenario-families). Requirements that
adopt one of those checks specify concrete fixtures, commands, expected results,
and publication gates here or in subordinate specifications.

The current implementation's coverage, per producer and per outcome, is stated
in the [preview capability matrix](docs/spec/capability_matrix.md). That matrix
is unversioned implementation guidance for the local preview, not the published
coverage matrix this section requires of a semantic contract.

There is still no published coverage matrix, no executable conformance suite,
and no published coverage. The requirements above remain requirements for later
verification, not claims of passing results.

### Implemented Slices

The table says where the decision and evidence for each implemented slice live.
It does not restate what a slice covers: that is stated once, per producer and
per outcome, in the [preview capability matrix](docs/spec/capability_matrix.md).
Every slice is implementation guidance, not a language coverage claim. None
publishes a contract, and none admits a shared-core `module` or `IMPORTS`.

| Slice | Decisions | Plans | Evidence |
| --- | --- | --- | --- |
| First in-memory graph | — | [001](docs/plans/001_zig_vertical_slice.md) | [001](docs/reports/001_zig_vertical_slice_progress.md) |
| Source-unit identity, exact moves, dependency propagation | — | [002](docs/plans/002_repository_scale_ingestion.md) | [002](docs/reports/002_consolidated_progress.md#005-repository-scale-ingestion-progress) |
| Java same-package types within a derived source root | [004](docs/adr/004_allow_java_same_package_type_resolution.md), [008](docs/adr/008_java_visibility_boundaries.md) | [003](docs/plans/003_java_package_type_resolution.md), [010](docs/plans/010_java_resolution_boundaries.md) | [003](docs/reports/003_java_package_type_resolution_progress.md), [010](docs/reports/010_java_resolution_boundaries_progress.md) |
| Java static calls through a class-name receiver | [009](docs/adr/009_java_static_calls.md) | [012](docs/plans/012_java_semantic_quality_without_query_regression.md) | [012](docs/reports/012_java_semantic_quality_without_query_regression_progress.md) |
| Java hierarchy and value-receiver calls | [011](docs/adr/011_java_hierarchy_from_indexed_source.md), [012](docs/adr/012_java_value_receiver_calls.md) | [014](docs/plans/014_java_receiver_coverage.md) | [014](docs/reports/014_java_receiver_coverage_progress.md) |
| Zig frontend and local MCP preview | [005](docs/adr/005_add_zig_frontend_and_local_mcp_preview.md), [006](docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md) | [004](docs/plans/004_zig_frontend_and_mcp_preview.md), [006](docs/plans/006_zig_dogfood_semantic_coverage.md) | [004](docs/reports/004_zig_frontend_and_mcp_preview_progress.md), [006](docs/reports/006_zig_dogfood_semantic_coverage_progress.md) |
| Minimal Python frontend | [015](docs/adr/015_add_minimal_python_frontend.md) | [018](docs/plans/018_minimal_python_frontend.md) | [018](docs/reports/018_minimal_python_frontend_progress.md) |
| Minimal Elixir frontend | [016](docs/adr/016_add_minimal_elixir_frontend.md) | [019](docs/plans/019_minimal_elixir_frontend.md) | [019](docs/reports/019_minimal_elixir_frontend_progress.md) |
| Elixir cross-unit calls and module narrowings | [019](docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md) | [022](docs/plans/022_elixir_cross_unit_calls_and_module_narrowings.md) | [022](docs/reports/022_elixir_cross_unit_calls_and_module_narrowings_progress.md) |
| Elixir ExUnit entities, closed open-imports, captures, structs, guards, and protocols | [020](docs/adr/020_elixir_exunit_open_imports_captures_and_protocols.md) | [023](docs/plans/023_elixir_exunit_open_imports_captures_and_protocols.md) | [023](docs/reports/023_elixir_exunit_open_imports_captures_and_protocols_progress.md) |
| Elixir `@behaviour` references, `import Kernel, except:`, and multi-target `defimpl` | [021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md) | [024](docs/plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md) | [024](docs/reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md) |
| Minimal Kotlin frontend | [017](docs/adr/017_add_minimal_kotlin_frontend.md) | [020](docs/plans/020_minimal_kotlin_frontend.md) | [020](docs/reports/020_minimal_kotlin_frontend_progress.md) |
| Kotlin cross-file symbols within explicit closed JVM roots (opt-in) | [023](docs/adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md) | [026](docs/plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md) | [026](docs/reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md) |
| Minimal Swift frontend | [018](docs/adr/018_add_minimal_swift_frontend.md) | [021](docs/plans/021_minimal_swift_frontend.md) | [021](docs/reports/021_minimal_swift_frontend_progress.md) |

A new slice adds one row here and states its coverage in the capability matrix.

`semidx-mcp` is an experimental local stdio consumer over published snapshots
([reference](docs/mcp/local_preview.md)). Its tool schemas are not a public
contract, its results report `semantic_contract_version: null`, and source text
is excluded unless the server is started with an explicit evidence-text opt-in.

## Requirements Still To Specify

| Area | Work needed before the dependent implementation or publication |
| --- | --- |
| Implementation stack | Settled for the first slice: Zig ([ADR 001](docs/adr/001_choose_zig_implementation_language.md)), `zig build`, and local tree-sitter C sources ([ADR 002](docs/adr/002_local_tree_sitter_parser_dependency.md)). Packaging, distribution, product versioning, and any long-running process mode remain to specify ([follow-up 004](docs/followups/004_release_discipline_for_mcp_preview.md)) |
| Initial coverage | Target languages, producer versions, admission fixtures, and measured limitations |
| Core roster | Resolve the blocked candidates and admission evidence in CORE.md |
| Extensions and mappings | Per-language definitions, declared mapping semantics, and evidence preservation |
| Source identity | Discovered roots, source-unit identity, path-as-property, tombstones, and exact move correspondence are implemented for the in-memory slice. Still to specify: generated or virtual source origins, multi-root identity, and stronger evidence for move-plus-edit refactors |
| Storage and snapshots | Representation, atomic publication, persistence, and contract-version encoding |
| Public contracts | Schemas, resolution encoding, errors, ordering, pagination, and transport parity. The MCP preview's tool shapes are experimental consumer choices, not answers to these |
| Invalidation | A source change reanalyzes the units it may affect: units that declared a dependency on it, and, through producer-specific channels, units whose earlier answer was unresolved and so declared none. A unit that moves to another directory or changes extension is reanalyzed with everything it exposes marked changed, because where a unit lives can decide what may resolve to it. Implemented for the Java frontend — package exports ([ADR 004](docs/adr/004_allow_java_same_package_type_resolution.md)), aspect-grained class shape ([ADR 009](docs/adr/009_java_static_calls.md), [Plan 012](docs/plans/012_java_semantic_quality_without_query_regression.md)), and moved units ([ADR 008](docs/adr/008_java_visibility_boundaries.md), [Follow-up 015](docs/followups/015_unit_path_change_does_not_reanalyze.md)) — and for the Elixir frontend via `(module, callable)` and module-level `(module, "")` reader hints, module/protocol/struct/callable aspects, and Mix visibility moves ([ADR 019](docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md), [Plan 022](docs/plans/022_elixir_cross_unit_calls_and_module_narrowings.md), [ADR 020](docs/adr/020_elixir_exunit_open_imports_captures_and_protocols.md), [Plan 023](docs/plans/023_elixir_exunit_open_imports_captures_and_protocols.md), [ADR 021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md), [Plan 024](docs/plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)). Still to specify: further language-correct producers, whether a hint should narrow to a resolved provider rather than a simple name, and build-module or classpath boundaries for package/umbrella scope |
| Local budgets | Discovery has initial file-size, unit-count, and depth budgets with diagnostics; repository-scale tests guard affected-region work. Still to specify: benchmark repositories, memory/startup budgets, and publish/query cost budgets |
| Optional outbound data | An optional consumer projection may transmit source-derived data only when the operator supplies complete startup consent naming an explicit HTTPS destination (or an IP-literal loopback destination, which transmits nothing off the machine and additionally requires an operator-attested weight digest), a versioned (non-aliased) model or service identifier, and an exact, closed set of data categories; any missing, partial, or invalid element fails startup before indexing or serving, and no such transmission is on by default. The projection remains consumer-only: it cannot create, resolve, promote, or invalidate a graph entity, relationship, or assertion, and its output is recorded under separate projection provenance, never as graph `resolution` or `producer` fields. Provider failure falls back visibly to the graph's own order or answer with no silent substitution. [ADR 013](docs/adr/013_optional_jev_ranking_projection.md) and [Plan 015](docs/plans/015_optional_jev_ranking_projection.md) apply this rule to one ranking projection over the MCP preview; still to specify: any outbound data category or destination beyond that one integration |
| Working-copy synchronization | Snapshot-relative analysis state and working-copy synchronization state are separate axes: a unit analyzed against a snapshot does not imply the working copy still has those bytes. A consumer reading the graph for the working copy must be able to tell which source state an answer describes, through a deterministic identity of what source discovery observed, kept beside the process-local snapshot revision and never replacing it. A read that cannot confirm the working copy matches the snapshot fails closed instead of answering, and synchronizing an unchanged working copy publishes nothing. [ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md) and [Plan 016](docs/plans/016_trustworthy_working_copy_sync.md) apply this to the local MCP preview and own its mechanism. Still to specify: any comparable identity for a future persistence or multi-process design, and any optimization of the exact preflight scan that keeps the same content-identity authority |

## Proposed Delivery Direction

Delivery can progress from structural entities and program relationships to
finer dependency and impact analysis, then compilation-related consumers. This
is a proposal, not a mandated sequence or an authorization to implement it.
Incremental maintenance, consistent snapshots, identity, and the other
constitutional properties apply to the first working graph; they are not a later
phase.

Search, agents, MCP, documentation linkage, and IDE integrations may develop
alongside that work. A concrete execution plan must first satisfy the repository
Plan Readiness Gate.
