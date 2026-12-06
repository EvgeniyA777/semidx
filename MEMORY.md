# Project Memory

Current implementation reality and near-term operating context. This file is a
bounded index, not a changelog: prefer concise current facts plus links to the
documents that own history, rationale, and evidence.

## Orientation

- `semidx` is defined by
  [ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md): an incrementally
  maintained semantic graph of a codebase that provides exact program
  relationships for search, AI context, navigation, impact analysis, and future
  incremental analysis and compilation tooling.
- The constitution is **RATIFIED - 2026-09-13** and frozen by §18. Do not edit,
  clarify, relax, strengthen, or reinterpret it in place. A contradiction means
  fork, not local exception.
- The constitution owns exactly five terms: entity, node, relationship,
  assertion, and fact. Detailed mechanisms, schemas, fixture shapes, delivery
  plans, and verification procedures live in companion documents.
- [ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md) owns explanatory design
  reasoning, [CONFORMANCE.md](CONFORMANCE.md) owns constitutional scenario
  families, [SPEC.md](SPEC.md) owns changing requirements and semantic contract
  lifecycle, and [CORE.md](CORE.md) owns the shared-core roster.
- [RULES.md](RULES.md) is the always-loaded agent rule kernel. Detailed process
  lives in [docs/agent-policy/](docs/agent-policy/), and task procedures live in
  [.agents/skills/](.agents/skills/).

## Current Decisions

- [ADR 001](docs/adr/001_choose_zig_implementation_language.md) chooses Zig.
  The exact compiler version is in [`.zigversion`](.zigversion). See
  [tooling policy](docs/agent-policy/tooling.md#zig-addendum) for the preflight
  and upgrade procedure.
- [ADR 002](docs/adr/002_local_tree_sitter_parser_dependency.md) owns the local
  tree-sitter C adapter and pinned grammar setup; build/index never fetch.
- [ADR 003](docs/adr/003_reject_name_match_assertions.md) forbids unique-name
  matching as semantic authority. [ADR 004](docs/adr/004_allow_java_same_package_type_resolution.md)
  admits narrow same-package Java type resolution, bounded by
  [ADR 008](docs/adr/008_java_visibility_boundaries.md)'s derived source roots.
- [ADR 005](docs/adr/005_add_zig_frontend_and_local_mcp_preview.md) admits the
  Zig frontend and experimental MCP consumer.
  [ADR 006](docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
  admits direct container-member definitions and exact relative-import calls,
  not general member lookup, dispatch, package imports, or shared-core imports.
- Minimal frontends: [ADR 015](docs/adr/015_add_minimal_python_frontend.md)
  Python, [ADR 016](docs/adr/016_add_minimal_elixir_frontend.md) Elixir,
  [ADR 017](docs/adr/017_add_minimal_kotlin_frontend.md) Kotlin, and
  [ADR 018](docs/adr/018_add_minimal_swift_frontend.md) Swift. Each also excludes
  its toolchain's build directories from default scans
  ([capability matrix](docs/spec/capability_matrix.md#source-ingestion)).
  [ADR 019](docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md)
  (Plan 022),
  [ADR 020](docs/adr/020_elixir_exunit_open_imports_captures_and_protocols.md)
  (Plan 023), and
  [ADR 021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)
  (Plan 024) extend Elixir with lexical `alias`/`require`/`import Kernel, except:`/closed
  `import`, narrowed Rule 5, isolated `if`/`unless`/`for` regions, OTP/`ExUnit.Case`
  `use` + test/callback entities, `defdelegate`, `defguard`, structs/protocols/multi-target
  `defimpl`, `@behaviour` & `&fun/n` `REFERENCES`, and Mix-scoped `.ex` `Upkeep` invalidation.

## Implementation Reality

- The source tree contains the rebuilt first vertical slice: an in-memory graph
  over Java, Clojure, Zig, Python, Elixir, Kotlin, and Swift source units under
  `src/`, `tests/`, and `fixtures/`.
- Main commands: `zig build test-core`, `zig build test`,
  `zig fmt --check build.zig src tests`, `zig build run -- <files>`,
  `zig build mcp -- --root <dir>`, `zig build test-mcp`, `zig build dogfood`,
  and `zig build preview-gate`. The format check names its paths because
  `zig fmt --check .` can never pass: `fixtures/` holds source that is
  deliberately unparsable. `zig build test-core -Doptimize=fast` also
  runs the query work-bound proof at external scale, which a debug build skips.
- `zig build preview-gate` is the one canonical local habit-loop gate
  ([specification](docs/mcp/habit_loop_gate.md)): the dogfood proofs as its
  `repository-copy` profile plus a `fixture` profile over a temporary root that
  proves honest degradation. Named hard gates fail it; latency and sizes are
  printed observations only. It is not a release and not part of
  `zig build test`.
- Full build prerequisites are local. `./scripts/setup-tree-sitter-grammars.sh`
  prepares the pinned grammars and `translate-c` for the pinned compiler.
  The build generates bindings from the tree-sitter installation selected
  according to [ADR 002](docs/adr/002_local_tree_sitter_parser_dependency.md).
  `build.zig.zon` declares no fetched dependencies.
- `src/core/` is parser-free Zig core: model, strings, source registry,
  frontend contract, graph, dependencies, reconcile, and index orchestration.
  `zig build test-core` must pass with `-Dgrammars-dir=/nonexistent`.
- `src/frontend/tree_sitter.zig` is the only C ABI adapter.
  `src/frontends/{java,clojure,zig,python,elixir,kotlin,swift}.zig` translate
  language syntax into shared core assertions plus extension payloads.
- `src/root.zig` assembles the `Index`; `src/main.zig` is a developer inspection
  command whose output is not a contract.
- Source-unit identity is not path identity. The source registry preserves a
  unit across path-stable edits and exact single-file moves; a move plus content
  change remains removal plus addition until stronger evidence exists.
- Reconciliation is the write path for first build and every edit. Entity
  identity comes from semantic evidence, never from byte ranges, frontend-local
  ids, or tree-sitter node ids.
- Assertions carry producer and resolution (`fact`, `unresolved`, or
  `approximate`). Constructors reject unresolved targets presented as facts.
- Freshness is independent of resolution. A failed analysis leaves previous
  claims stale, not current and not silently withdrawn.
- `Graph` is mutable; `Snapshot` is the immutable published state observed by
  consumers. `publish` still walks the graph and is acceptable for edit batches,
  not for per-query publication.
- A designator — the target of every unresolved relationship — is a **structured
  name**: `name` is the identifier a producer read, and `qualifier` is present
  only where the frontend knows the prefix the source wrote names a scope (an
  `@import` alias path, a Clojure namespace, a Java class established as one),
  absent where it is a value ([ADR 010](docs/adr/010_designator_is_a_structured_name.md)).
  The written form is `SourceEvidence.text`, so default MCP output carries names
  and qualifiers only and expression text needs `--allow-evidence-text`. A
  producer that read no identifier records an empty name, which is not bucketed.
- `semidx_references` answers with relationships **and** `unresolved_mentions`:
  recorded claims whose producer could not resolve them and whose designator
  name equals the target's name byte for byte in the target's language. A
  mention keeps its own resolution, reason, producer, freshness and evidence,
  names no target, has its own `mention_limit` (50, max 500), totals, truncation
  flag, budget share and hint, and is never merged into `relationships`. It
  establishes nothing, so [ADR 003](docs/adr/003_reject_name_match_assertions.md)
  stands.
- A published snapshot carries its own read indexes, derived in `publish` and
  nowhere else: dense id-to-position tables behind `Snapshot.unit` and
  `Snapshot.entityById`, and compressed-sparse-row adjacency by source entity,
  by target entity, and by `designator.name` behind `Snapshot.relationships`. They are
  projections of that snapshot's own assertions, rebuildable from them with
  nothing lost, and no answer exists only in an index. An anchor the index does
  not hold returns empty rather than falling back to a scan; `kind`,
  `reference_query`, `resolution`, and `freshness` stay post-filters
  ([Plan 011](docs/plans/011_external_scale_graph_query_indexes.md)).
- Java cross-unit references are graph facts only when [ADR 004](docs/adr/004_allow_java_same_package_type_resolution.md)'s
  rule holds, the provider dependency is declared, and [ADR 008](docs/adr/008_java_visibility_boundaries.md)'s
  **Java source root** visibility permits it (`main` to `main`, or `test` to
  `main`/`test` in one root). Single-type imports (`import a.b.C;`) resolve
  inside that boundary before the unit's own package; on-demand and static
  imports never resolve (only non-static on-demand imports emit
  `unsupported_construct`). Out-of-scope candidates stay unresolved with their
  own reason, and `Upkeep` reanalyzes package declarers, importers, and
  `Class.method` / hierarchy readers on provider edits, removals, or moves
  ([capability matrix](docs/spec/capability_matrix.md#java)).
- Zig covers top-level `fn` definitions, top-level container declarations bound
  directly to struct/enum/union/opaque expressions, and named `fn` members
  directly inside them (`container_path` = container name). In every covered
  body, a bare call resolves to the unit's one top-level function of that name,
  and `alias.foo(...)` resolves to the one `zig.export = callable` top-level
  `pub fn foo` of the unit a top-level `const alias = @import("relative.zig")`
  names, with a provider dependency. Receivers, values, package imports, nested
  namespaces, and container-member targets stay unresolved
  ([capability matrix](docs/spec/capability_matrix.md#zig)).
- Python (Level 4, [ADR 024](docs/adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md), [ADR 025](docs/adr/025_python_mro_super_typed_receivers_and_reexports.md), [ADR 026](docs/adr/026_python_type_checking_generics_stubs_and_coverage.md)):
  `.pyi` as type evidence and `.py` as runtime evidence, PEP 420, `python_modules` + `python_hierarchy`
  (type evidence only; method calls stay unresolved as dynamic dispatch, ADR 025; the candidate pilot,
  [Plan 030](docs/plans/030_python_method_call_candidates.md), closed after its baseline with no producer),
  `if TYPE_CHECKING:`, `TypeAlias`, type/base/decorator `REFERENCES`, `python_coverage`, rules checked on the
  [pinned CPython](docs/agent-policy/tooling.md#python-frontend-addendum) ([capability matrix](docs/spec/capability_matrix.md#python)).
  [Plan 029 acceptance](docs/reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-round-11-2026-12-03)
  records the accepted source and coverage limits.
- Elixir covers `defmodule`, `defprotocol`, single/inline/multi-target `defimpl`,
  `def`/`defp`/`defmacro`/`defmacrop`/`defguard`/`defguardp`, `defdelegate`,
  `defstruct`/`defexception`, and `ExUnit.Case` `test`/`setup`/`setup_all`
  entities, with local, `import Kernel, except:`, closed `import`, `defdelegate`,
  and alias/`__MODULE__` `CALLS` plus capture/`%Struct{}`/`defimpl`/`@behaviour`
  `REFERENCES` across visible `.ex` Mix units and `Upkeep` reader hints/aspects,
  pinned to Elixir 1.20.5 ([tooling.md](docs/agent-policy/tooling.md#elixir-frontend-addendum);
  [ADR 016](docs/adr/016_add_minimal_elixir_frontend.md)–[ADR 021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md);
  [matrix](docs/spec/capability_matrix.md#elixir)).
- Kotlin covers top-level classes, interfaces, objects, and non-extension
  functions plus direct non-extension methods; call facts follow ADR 017's
  same-unit, zero-parameter member and unrefined-`this` prefix rule (Condition 7),
  checked with the [pinned compiler](docs/agent-policy/tooling.md#kotlin-frontend-addendum)
  ([matrix](docs/spec/capability_matrix.md#kotlin);
  [P1 closure](docs/reports/020_minimal_kotlin_frontend_progress.md#receiver-refinement-p1-closure-2026-12-03)).
  With the opt-in `--kotlin-closed-root` ([Plan 026](docs/plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md),
  Stage 5 awaiting closure review), `T` and `T?` signature types of
  covered callables also gain `REFERENCES` to top-level classifiers of the same
  root under
  [ADR 023](docs/adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
  rule 1, a bare zero-argument `f()` in a top-level function gains `CALLS`
  to the one eligible top-level function its explicit import or package selects
  (rule 2), and a zero-argument `r.m()` on a parameter written with a simple
  non-null type gains `CALLS` to the one eligible member of the ordinary final
  class that type selects (rule 3), only while no read of a parameter and no
  call precedes it on any path.
- Swift covers top-level types, protocols, and functions plus direct methods; a
  call is a fact only inside a closed `private`/`fileprivate` class or struct
  with no possible macro attribute on any member, under ADR 018's six
  conditions ([matrix](docs/spec/capability_matrix.md#swift)).
- `Index.applyScan` registers every added unit before analyzing any, and
  `Upkeep` reanalyzes a unit that read a provider analyzed later in the same
  batch; scan renames and `Index.renameUnit` seed dependency propagation. So a
  scan's graph does not depend on path order. `Index.addUnit` one unit at a time
  still does for Zig importers added before their providers.
- Reconciliation reports a renamed container's members as identity loss with a
  same-name replacement under the new container (`sameNameElsewhere`), for
  every frontend, instead of removal plus creation.
- `semidx-mcp` is the experimental local stdio preview. It scans one local root,
  publishes one snapshot, serves both the current `2026-07-28` stateless MCP
  shape and the legacy initialized `2025-06-18` shape, and exposes
  `semidx_sync` (the recommended first call), `semidx_health`,
  `semidx_outline`, `semidx_repo_map`, `semidx_find_definitions`,
  `semidx_references`, `semidx_context`, `semidx_refresh` (a compatibility
  alias sharing `semidx_sync`'s coordinator and result shape), and, only under
  complete Jev ranking consent, the experimental `semidx_rank_context`
  ([ADR 013](docs/adr/013_optional_jev_ranking_projection.md),
  [Plan 015](docs/plans/015_optional_jev_ranking_projection.md)).
- `semidx_call_path` returns one shortest chain of current fact `CALLS` between
  two live, current definitions, with each hop's call site and producer, by a
  BFS in `src/mcp/call_path.zig` charged per raw outgoing candidate
  ([ADR 027](docs/adr/027_explain_impact_with_bounded_call_paths.md),
  [Plan 032](docs/plans/032_bounded_call_paths_for_impact_analysis.md)).
  Outcomes are `found`, a scoped `no_path` that may cite one reached unresolved
  call, `search_limit_reached`, and `response_limit_reached` with the exact
  proof size; `next_step` guides the retry. Endpoint ids need the
  `snapshot.token` that `semidx_find_definitions` returns: a per-process MAC of
  the revision, refused after a publication or restart. The qualified candidate
  budget is 100,000. `--call-path-max-candidates` can only lower it. No result
  carries source text.
- MCP results return graph values only by default: ids, paths, ranges, kinds,
  relationships, and per-claim resolution, freshness, and producer
  (`semantic_contract_version: null`). Every result also carries
  `snapshot.source_state_id` (comparable across processes; ~8-10 ms/call on 93
  units) and `working_copy.status` (`in_sync`/`out_of_date`/`scan_failed`),
  distinct from snapshot-relative `current`/`stale`/`pending`
  ([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
  [Plan 016](docs/plans/016_trustworthy_working_copy_sync.md),
  [log](docs/reports/016_trustworthy_working_copy_sync_progress.md)).
  `semidx_sync` and `semidx_refresh` report `in_sync`; every other graph-reading
  tool (including `semidx_rank_context`) fails closed on mismatch or scan
  failure, while `semidx_health` always answers and reports the observed status.
- Tool schemas and validation share declarations in `src/mcp/tools.zig`.
  Map, references, context, and health default to compact with explicit full
  detail. Claim categories and freshness remain visible; map does not include
  existence provenance. Full health adds graph counts and coverage details.
- Plan 009 provides progressive outline/map discovery, whole-item response
  budgets (32000 structured bytes by default), narrowing hints, authenticated
  snapshot-bound cursors, and context traversal to depth 3. These are consumer
  mechanics, not graph semantics; exact fields and limits belong to the
  [MCP reference](docs/mcp/local_preview.md#detail-levels-and-budgets).
- `semidx_sync`/`semidx_refresh` keep the previous snapshot and source-state
  identity paired on failure. If reconciliation starts and fails, the server
  discards that index and rebuilds from the same scan to avoid publishing
  partial state (`src/mcp/sync.zig`). An unchanged identity (and no pending
  rebuild) skips reconciliation entirely: revision, entity ids, and cursors
  stay untouched, which is what makes repeating the call at the start of
  every session and after every edit cheap when nothing changed.
  [Follow-up 028](docs/followups/028_java_new_package_refresh_allocation_failure.md)
  records a pre-existing recovery crash when allocation fails while a refresh
  introduces the first provider of a Java package.
- `scripts/semidx-mcp.sh` is the stable local launcher for agents. The older
  `scripts/start-mcp-server.sh` and `scripts/mcp-stdio.sh` remain compatibility
  aliases.
- Product `0.1.0-preview.4` is tagged and pushed at `e095d95`, without a GitHub
  release; history belongs to the [release notes](docs/releases/v0.1.0-preview.4.md).

## What Does Not Exist

- No persistence, HTTP, gRPC, stable CLI contract, `contracts/` schemas,
  resources, prompts, subscriptions, file watching, package-manager
  distribution, binary release, remote service dependency, vectors, embeddings,
  RAG, or retrieval pipeline.
- No published semantic contract version. Current core admissions are
  unversioned implementation guidance only.
- No admitted shared-core `module` or `IMPORTS`.
- Fixture coverage for Java, Clojure, Zig, Python, Elixir, Kotlin, and Swift is
  scoped in the [preview capability matrix](docs/spec/capability_matrix.md).
- Python intentional non-scope: runtime-mutating decorators, untyped value receivers, dynamic
  `importlib`/`__getattr__`, `.venv` packages. Open gap: `X | None` on `TypedDict`/`NamedTuple` ([Follow-up 027](docs/followups/027_python_union_annotations_on_typeddict_and_namedtuple.md)).
- No Elixir framework/custom `use` (`Phoenix.*`, `Ecto.*`, `Plug.*`, `__using__/1`),
  `import Kernel, only:`, `Record`, `defoverridable`, `@callback` entities,
  runtime `defimpl` dispatch on `Proto.fun(x)`, templates, or cross-umbrella
  `mix.exs` dependencies ([Follow-up 025](docs/followups/025_elixir_remaining_macro_and_protocol_surface.md)).
- No Swift `extension` merging, module or cross-file calls, `init`/properties, or
  macro and `#if` evaluation ([Follow-up 026](docs/followups/026_swift_module_and_extension_resolution.md)).
- No Kotlin call facts for calls with arguments, calls after a parameter read or in
  lambdas, extensions, or build-file inputs, even in closed roots ([Follow-up 024](docs/followups/024_kotlin_package_and_receiver_coverage.md)).
- No Java on-demand or static import resolution, qualified names, nested classes,
  inherited target selection, classpath symbols, enum/record/annotation targets,
  interface constants, or build descriptors: cross-module visibility a build
  tool would permit stays unresolved
  ([Follow-up 011](docs/followups/011_java_cross_module_visibility.md)).
- No Clojure namespace or lexical-scope model beyond the current conservative
  same-unit rules.
- No Zig package imports, namespace/container/member lookup beyond ADR 006's
  implemented subset, receiver dispatch, fields, locals, comptime semantics,
  generics, or nested-container semantics.
- No executable conformance suite yet; conformance remains documented scenario
  material unless a requirement adopts a specific check.

## Active Constraints And Risks

- The graph-authority boundary is load-bearing: approximate and text-derived
  mechanisms may discover, rank, and render, but only graph-established evidence
  may create program relationships.
- Unsupported constructs, unavailable analysis, unresolved assertions,
  approximate evidence, stale claims, and confirmed absence must stay visible and
  distinguishable.
- Local operation remains mandatory. Source-derived outbound data requires
  explicit opt-in for the destination and data involved.
- Documentation drift is controlled by
  [docs/agent-policy/documentation.md](docs/agent-policy/documentation.md):
  source-of-truth edits, ADRs, staged plans, release handoffs, and plan closure
  must check the relevant owners and either align them or record residual risk.
- The root README is the public project presentation and routing entry point.
  Proof workflows, release gates, stage evidence, and plan-specific checklists
  stay in their owning references, plans, reports, releases, or policies.
  `scripts/check-readme-stewardship.sh` guards the obvious drift markers in
  pre-commit and pre-push.
- `MEMORY.md` is intentionally bounded. Compress stale detail into links to
  ADRs, reports, plans, follow-ups, specs, or implementation files instead of
  appending history.
- Constitution freeze enforcement is cryptographic via
  `scripts/check-constitution-freeze.sh` and
  `scripts/constitution.freeze.sha256`.
- Pre-push enforces memory freshness (`scripts/check-memory-freshness.sh`),
  plan/progress-log status agreement (`scripts/check-plan-status.sh`), and
  ADR/follow-up register agreement with frontmatter
  (`scripts/check-register-status.sh`).
- External Java measurement has two developer-only harnesses:
  `zig build claim-sample` (`src/claim_sample.zig`) and `zig build designator-shape`
  (`src/designator_shape.zig`), written in Zig ([tooling.md](docs/agent-policy/tooling.md);
  [017](docs/followups/017_plan_012_external_evidence_reproducibility.md)).
  `zig build call-path-measure` (`src/call_path_measure.zig`) measures
  `semidx_call_path` budgets in process ([Plan 032 Stage 3](docs/reports/032_bounded_call_paths_for_impact_analysis_progress.md#stage-3-qualify-the-candidate-budget-2026-12-05)).
  External baseline on apache/dubbo `df9c5e1`: 92,637 facts, 138,222 unresolved
  ([Plan 013 Stage 0](docs/reports/013_unresolved_mentions_from_the_callee_anchor_progress.md)).
- Known implementation risks live in progress-log residual-risk sections and
  [docs/followups/README.md](docs/followups/README.md). The load-bearing ones:
  Java coverage, not its boundary, is what limits it — receiver-qualified and
  class-name-qualified calls dominate what stays unresolved, and a supertype with
  no indexed source keeps every simple type name in that class body unresolved
  ([020](docs/followups/020_java_external_supertype_leaves_the_chain_open.md));
  definition renames are identity loss; a file moved and changed in one rescan
  loses identity; dependency invalidation is intentionally coarse and
  transitive; a Zig importer of a relative file that did not exist when it was
  analyzed is not reanalyzed when it appears (unresolved, never false); unit ids
  and interned strings are not reclaimed while the graph lives;
  `Snapshot` string borrowing and default-current query discipline are
  conventions rather than type-enforced boundaries.

## Near-Term Priorities

- Build the application's first end-to-end workflow for explaining a call path
  using the preview query delivered by
  [Plan 032](docs/plans/032_bounded_call_paths_for_impact_analysis.md).
  Prioritize indexer improvements by gaps that repeatedly block real work in
  that workflow. Follow [the adoption strategy](docs/design/002_product_adoption_strategy.md)
  and keep dogfood-only coverage such as [006](docs/followups/006_zig_cross_unit_and_member_calls.md) behind application needs.
- [Plan 018](docs/plans/018_minimal_python_frontend.md) (Python),
  [Plans 019](docs/plans/019_minimal_elixir_frontend.md)/[022](docs/plans/022_elixir_cross_unit_calls_and_module_narrowings.md)/[023](docs/plans/023_elixir_exunit_open_imports_captures_and_protocols.md)/[024](docs/plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)
  (Elixir; [024 log](docs/reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md)),
  [Plan 020](docs/plans/020_minimal_kotlin_frontend.md) (Kotlin), and
  [Plan 021](docs/plans/021_minimal_swift_frontend.md) (Swift) completed ahead of
  Plan 017.
- [Roadmap adoption levels](docs/design/001_project_roadmap.md#adoption-levels)
  prioritize task value, context cost, Java relationships, installation, and
  sustained local sessions, with early memory screening.
- Active work: [Plan 015](docs/plans/015_optional_jev_ranking_projection.md)
  Stages 4A-4C (loopback local models, rebuilt fixture, 3-model evaluation;
  hosted 4D blocked; ADR 013 proposed; [Idea 003](docs/ideas/003_graph_decision_model.md)
  keeps graph edges out), followed by
  [Plan 017](docs/plans/017_adoption_baseline_and_priority_selection.md)
  (paired evaluation on Petclinic/Dubbo, Hadoop replay, Camel boundary probe).
- Text fallback duplication is kept in `v0.1.0-preview.4` for compatibility.
  [Follow-up 010](docs/followups/010_mcp_text_fallback_client_measurement.md)
  remains open; proposed
  [ADR 007](docs/adr/007_text_fallback_migration_flag.md) is an input, not an
  accepted decision.
- Source identity needs stronger evidence for move-plus-edit refactors: prefer
  VCS or IDE move events over similarity presented as fact.
- Storage and snapshot representation remain SPEC-owned unresolved areas: any
  persistence design changes the current snapshot story.
- Keep frontend coverage tied to stated risk and report it through the
  [capability matrix](docs/spec/capability_matrix.md), never as broad
  language-support claims.
- Remove the inert `scripts/git-hooks/pre-push` block for the removed Clojure
  `docs/code-context.md` flow once the stack has a replacement.

## Current Evidence Pointers

- Each plan's history lives in its progress log under [docs/reports/](docs/reports/),
  with preview notes in [docs/releases/](docs/releases/) (current:
  [v0.1.0-preview.4](docs/releases/v0.1.0-preview.4.md)).
- Active follow-ups: [docs/followups/README.md](docs/followups/README.md).
- Product direction: [docs/design/001_project_roadmap.md](docs/design/001_project_roadmap.md),
  [docs/design/002_product_adoption_strategy.md](docs/design/002_product_adoption_strategy.md).
