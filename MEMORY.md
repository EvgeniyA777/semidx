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

- [ADR 001](docs/adr/001_choose_zig_implementation_language.md) chooses Zig
  0.16.0 exactly; run `./scripts/check-zig-version.sh` before source/build work.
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
- [ADR 015](docs/adr/015_add_minimal_python_frontend.md) admits a minimal Python
  frontend (Plan 018) and excludes `.venv`, `venv`, `.tox`, `.nox` from scans.
- [ADR 016](docs/adr/016_add_minimal_elixir_frontend.md) admits a minimal Elixir
  frontend (Plan 019) and excludes Mix's `deps` and `_build` from scans.
- [ADR 017](docs/adr/017_add_minimal_kotlin_frontend.md) admits a minimal Kotlin
  frontend (Plan 020) and excludes `.gradle` and `build` by directory name.

## Implementation Reality

- The source tree contains the rebuilt first vertical slice: an in-memory graph
  over Java, Clojure, Zig, Python, Elixir, and Kotlin source units under `src/`, `tests/`,
  and `fixtures/`.
- Main commands: `zig build test-core`, `zig build test`,
  `zig fmt --check build.zig src tests`, `zig build run -- <files>`,
  `zig build mcp -- --root <dir>`, `zig build test-mcp`, `zig build dogfood`,
  and `zig build preview-gate`. The format check names its paths because
  `zig fmt --check .` can never pass: `fixtures/` holds source that is
  deliberately unparsable. `zig build test-core -Doptimize=ReleaseFast` also
  runs the query work-bound proof at external scale, which a debug build skips.
- `zig build preview-gate` is the one canonical local habit-loop gate
  ([specification](docs/mcp/habit_loop_gate.md)): the dogfood proofs as its
  `repository-copy` profile plus a `fixture` profile over a temporary root that
  proves honest degradation. Named hard gates fail it; latency and sizes are
  printed observations only. It is not a release and not part of
  `zig build test`.
- Build prerequisites are local files: pinned tree-sitter grammar sources and a
  local tree-sitter runtime exposing `tree_sitter/api.h` and
  `libtree-sitter.a`. `build.zig.zon` declares no fetched dependencies.
  `./scripts/setup-tree-sitter-grammars.sh` fetches only the grammars
  `build.zig` compiles, each at a pinned commit, and fails if its list disagrees
  with `grammar_checkouts`; a rerun with the commits present needs no network.
- `src/core/` is parser-free Zig core: model, strings, source registry,
  frontend contract, graph, dependencies, reconcile, and index orchestration.
  `zig build test-core` must pass with `-Dgrammars-dir=/nonexistent`.
- `src/frontend/tree_sitter.zig` is the only C ABI adapter.
  `src/frontends/{java,clojure,zig,python,elixir,kotlin}.zig` translate language syntax
  into shared core assertions plus extension payloads.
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
- Java cross-unit references are graph facts only when ADR 004's exact rule
  holds, the provider unit dependency is declared, and ADR 008's visibility
  boundary permits it. A unit's scope is its **Java source root**: what remains
  of its path once the directories its declared package spells and the file name
  are removed from the end. Two units see each other when their source roots are
  equal, or when the referring root is `<base>/src/test/<lang>` and the provider
  is `<base>/src/main/<lang>` — that direction only. A unit whose path does not
  spell its declared package has no source root, resolves nothing beyond itself,
  and is a candidate for nothing. Single-type imports (`import a.b.C;`) resolve
  inside that same boundary and are asked before the unit's own package;
  on-demand and static imports never resolve. An import the frontend records is
  consumed evidence, not an unsupported construct: only a non-static on-demand
  import, which records nothing, carries an `unsupported_construct` diagnostic.
  A name declared out of the unit's
  scope is unresolved for its own stated reason, distinct from a name nothing
  declares. Provider removal, rename, or relevant export change reanalyzes
  dependents, and a package's importers are reanalyzed with its declarers.
- Zig covers top-level `fn` definitions, top-level container declarations bound
  directly to struct/enum/union/opaque expressions, and named `fn` members
  directly inside them (`container_path` = container name). In every covered
  body, a bare call resolves to the unit's one top-level function of that name,
  and `alias.foo(...)` resolves to the one `zig.export = callable` top-level
  `pub fn foo` of the unit a top-level `const alias = @import("relative.zig")`
  names, with a provider dependency. Receivers, values, package imports, nested
  namespaces, and container-member targets stay unresolved
  ([capability matrix](docs/spec/capability_matrix.md#zig)).
- Python covers module-level `def`/`class` and their direct methods; a bare call
  is a fact only under ADR 015's four scoping rules, with bindings
  over-approximated ([capability matrix](docs/spec/capability_matrix.md#python)).
- Elixir covers `defmodule` and consecutive `def`/`defp`/`defmacro`/`defmacrop`
  clause runs (`name/arity`), plus same-module local calls in established code
  positions when `Kernel` meaning is established; untrusted definition macros
  withhold declarations (including `Kernel` imported through an atom or alias),
  required atoms guard remote arguments, and in-clause macro expansion withdraws
  `Kernel`/remote argument walking for that clause, including when an unresolved receiver may expand to `Kernel`
  ([capability matrix](docs/spec/capability_matrix.md#elixir); post-closure
  review findings are fixed in the
  [Plan 019 log](docs/reports/019_minimal_elixir_frontend_progress.md)).
- Kotlin covers top-level classes, interfaces, objects and non-extension
  functions plus direct non-extension methods. Exact calls require the
  same-unit, zero-parameter member rule in
  [ADR 017](docs/adr/017_add_minimal_kotlin_frontend.md). See the
  [capability matrix](docs/spec/capability_matrix.md#kotlin) for the grammar and
  compiler-plugin boundaries.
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
- MCP results return graph values only by default: ids, paths, ranges, kinds,
  relationships, and per-claim resolution, freshness, and producer.
  `semantic_contract_version` is still `null`. Every result also carries
  `snapshot.source_state_id` (a deterministic identity over what a scan run
  immediately before it saw) and `working_copy.status`
  (`in_sync`/`out_of_date`/`scan_failed`), a separate axis from
  snapshot-relative `current`/`stale`/`pending`
  ([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
  [Plan 016](docs/plans/016_trustworthy_working_copy_sync.md)). `semidx_sync`
  and `semidx_refresh` always report `in_sync` (that is their own
  post-operation state); every other graph-reading tool, including
  `semidx_rank_context`, runs the same comparison as a fail-closed preflight
  and refuses to answer (`isError: true`, no graph data, no state change) on
  a mismatch or scan failure, naming `semidx_sync` as the next step;
  `semidx_health` runs it too but always answers, reporting whichever status
  it found instead of failing.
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
- Fixture coverage for Java, Clojure, Zig, Python, Elixir, and Kotlin is
  scoped in the [preview capability matrix](docs/spec/capability_matrix.md).
- No Python imports, cross-unit names, attribute or `self` calls, decorator
  semantics, or module-level call analysis ([Follow-up 022](docs/followups/022_python_cross_unit_and_attribute_calls.md)).
- No Elixir `use` expansion, aliases, imports, remote/cross-unit calls,
  `defdelegate`, protocols, behaviours, or templates ([Follow-up 023](docs/followups/023_elixir_cross_unit_and_macro_surface.md)).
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
  External baseline on apache/dubbo `df9c5e1`: 92,637 facts, 138,222 unresolved
  ([Plan 013 Stage 0](docs/reports/013_unresolved_mentions_from_the_callee_anchor_progress.md)).
- `snapshot.source_state_id` (Plan 016, closing
  [021](docs/followups/021_snapshot_revision_is_not_a_content_identity.md)) is
  comparable across processes; `current` is snapshot-relative while
  `working_copy.status` reflects the live working copy, and every graph read
  fails closed on mismatch (ADR 014).
- Known implementation risks live in progress-log residual-risk sections and
  [docs/followups/README.md](docs/followups/README.md). The load-bearing ones:
  Java coverage, not its boundary, is what limits it — receiver-qualified and
  class-name-qualified calls dominate what stays unresolved, and a supertype with
  no indexed source keeps every simple type name in that class body unresolved
  ([020](docs/followups/020_java_external_supertype_leaves_the_chain_open.md));
  definition renames
  are identity loss; a file moved and changed in one rescan loses identity;
  dependency invalidation is intentionally coarse and
  transitive; a Zig importer of a relative file that did not exist when it was
  analyzed is not reanalyzed when it appears (unresolved, never false); unit ids
  and interned strings are not reclaimed while the graph lives;
  `Snapshot` string borrowing and default-current query discipline are
  conventions rather than type-enforced boundaries.

## Near-Term Priorities

- `v0.1.0-preview.4` is the current source-built preview; Plan 009 remains the
  preview.3 release boundary and Plans 010-014 are published in preview.4.
- The project is on the adoption track: work is chosen because it moves semidx
  toward the audience named in
  [the adoption strategy](docs/design/002_product_adoption_strategy.md), not
  because it improves semidx's view of itself. Dogfood-only coverage such as
  [006](docs/followups/006_zig_cross_unit_and_member_calls.md) sits behind that.
- [Plan 018](docs/plans/018_minimal_python_frontend.md) (Python) and
  [Plan 019](docs/plans/019_minimal_elixir_frontend.md) (Elixir) completed ahead
  of Plan 017; all post-closure Elixir review findings are fixed
  ([019 log](docs/reports/019_minimal_elixir_frontend_progress.md)).
- [Plan 020](docs/plans/020_minimal_kotlin_frontend.md) (Kotlin) delivered
  [ADR 017](docs/adr/017_add_minimal_kotlin_frontend.md)
  ([020 log](docs/reports/020_minimal_kotlin_frontend_progress.md)).
  [Plan 021](docs/plans/021_minimal_swift_frontend.md) (Swift) remains
  blocked on its own [readiness and acceptance requirements](docs/reports/021_minimal_swift_frontend_progress.md).
- [Roadmap adoption levels](docs/design/001_project_roadmap.md#adoption-levels)
  prioritize task value, context cost, Java relationships, installation, and
  sustained local sessions, with early memory screening.
- Active work: [Plan 015](docs/plans/015_optional_jev_ranking_projection.md)
  Stages 4A-4C (loopback local models, rebuilt fixture, 3-model evaluation;
  hosted 4D blocked; ADR 013 proposed; [Idea 003](docs/ideas/003_graph_decision_model.md)
  keeps graph edges out), followed by
  [Plan 017](docs/plans/017_adoption_baseline_and_priority_selection.md)
  (paired evaluation on Petclinic/Dubbo, Hadoop replay, Camel boundary probe).
- [Plan 016](docs/plans/016_trustworthy_working_copy_sync.md) delivered fail-closed
  sync (~8-10 ms/call on 93 units; [log](docs/reports/016_trustworthy_working_copy_sync_progress.md)).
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

- Plans 001-014 history lives in one progress log per plan under
  [docs/reports/](docs/reports/), with preview notes in
  [docs/releases/](docs/releases/); current preview:
  [v0.1.0-preview.4](docs/releases/v0.1.0-preview.4.md).
- Active follow-ups: [docs/followups/README.md](docs/followups/README.md).
- Product direction: [docs/design/001_project_roadmap.md](docs/design/001_project_roadmap.md),
  [docs/design/002_product_adoption_strategy.md](docs/design/002_product_adoption_strategy.md).
