# Follow-up Register

Concrete deferred findings live here when they are worth preserving as inputs
for future plans but are not themselves implementation plans.

Use this register for accepted deferred defects, coverage gaps, semantic
limitations, upstream limitations, and process defects. Do not use it as a broad
wishlist: each entry should name current behavior, why it was deferred, and what
evidence would make it ready to implement or close.

## Classification

- `bug`: behavior known to be wrong.
- `coverage_gap`: honest but incomplete semantic coverage.
- `semantic_limitation`: exact current behavior with a known boundary that can
  produce incomplete or overbroad answers.
- `performance_gap`: exact current behavior whose physical access path or
  runtime cost blocks expected product use at measured scale.
- `upstream_limitation`: behavior blocked or distorted by an external parser or
  tool source.
- `process_defect`: project workflow or verification behavior that let a defect
  through or made evidence ambiguous.
- `release_readiness`: packaging, versioning, distribution, or release-gate work
  needed before publishing an installable product.

## Open Follow-ups

| ID | Status | Classification | Source | Summary |
| --- | --- | --- | --- | --- |
| [001](001_zig_logical_negation_calls.md) | open | `coverage_gap` | [Plan 004 report](../reports/004_zig_frontend_and_mcp_preview_progress.md#stage-35-graph-owned-relationship-designators) | Zig calls under logical negation stay unresolved as `!callee`. |
| [002](002_zig_empty_container_grammar.md) | open | `upstream_limitation` | [Plan 004 report](../reports/004_zig_frontend_and_mcp_preview_progress.md#stage-2-zig-definition-facts) | The pinned Zig grammar reports empty container bodies as parse errors. |
| [006](006_zig_cross_unit_and_member_calls.md) | open | `coverage_gap` | [Plan 004 report](../reports/004_zig_frontend_and_mcp_preview_progress.md#residual-risk) | Zig calls through receivers, values, nested namespaces, container members, and package imports stay unresolved; local-import calls were resolved by Plan 006. |
| [008](008_clojure_lexical_scope_coverage.md) | open | `coverage_gap` | [Plan 005 report](../reports/005_mcp_preview_release_readiness_progress.md#stage-25-same-unit-name-resolution-facts-java-and-clojure) | Clojure symbols under forms that may bind names stay unresolved until lexical scope is modeled. |
| [010](010_mcp_text_fallback_client_measurement.md) | open | `release_readiness` | [Plan 009 report](../reports/009_mcp_progressive_discovery_and_budgets_progress.md#payload-copies) | Measure how real MCP clients expose the duplicated text fallback before changing it. |
| [011](011_java_cross_module_visibility.md) | open | `coverage_gap` | [Plan 010 report](../reports/010_java_resolution_boundaries_progress.md) | Java cross-module same-package references stay unresolved, because no build descriptor is read. |
| [017](017_plan_012_external_evidence_reproducibility.md) | open | `process_defect` | [Plan 012 review](../reports/012_java_semantic_quality_without_query_regression_progress.md#post-closure-review-2026-09-20) | Narrowed by [Plan 013 Stage 0](../reports/013_unresolved_mentions_from_the_callee_anchor_progress.md#stage-0-reproducible-baseline), which recorded a new baseline on a named clone and reproduced Plan 012's whole-graph families to the unit. One check remains: nobody has drawn the sample from the written selection rule alone. |
| [020](020_java_external_supertype_leaves_the_chain_open.md) | open | `coverage_gap` | Preview review of an external Java repository, 2026-09-25 | A supertype with no indexed source keeps the chain open, so a simple type name in that class body stays unresolved and a repository-local receiver call is lost; closing it needs external type shape, which needs an ADR. |
| [018](018_unexplained_assertion_delta.md) | open | `process_defect` | [Plan 012 Stage 6](../reports/012_java_semantic_quality_without_query_regression_progress.md#one-delta-this-stage-did-not-explain) | 106 assertion records appeared that were not conversions of existing ones; it does not show at module scale, so it is tied to batch-wide reanalysis rather than to the resolution rule. |
| [024](024_kotlin_package_and_receiver_coverage.md) | open | `coverage_gap` | [ADR 017](../adr/017_add_minimal_kotlin_frontend.md), [Plan 020 report](../reports/020_minimal_kotlin_frontend_progress.md) | Kotlin package resolution, extension calls, receiver scopes, and argument applicability remain outside the zero-argument member rule. |
| [025](025_elixir_remaining_macro_and_protocol_surface.md) | open | `coverage_gap` | [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md), [ADR 020](../adr/020_elixir_exunit_open_imports_captures_and_protocols.md), [ADR 021](../adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md), [Plan 024 report](../reports/024_elixir_behaviours_kernel_except_and_multi_target_defimpl_progress.md) | Narrowed by [Plan 024](../plans/024_elixir_behaviours_kernel_except_and_multi_target_defimpl.md): framework/custom `use` (`Phoenix.*`, `Ecto.*`, `Plug.*`, `__using__/1`), `import Kernel, only:`, `Record`, `defoverridable`, `@callback` entities, runtime `defimpl` dispatch, `.eex`/`.heex` templates, and cross-umbrella `mix.exs` dependencies remain outside the ADR 021 Elixir slice. |
| [026](026_swift_module_and_extension_resolution.md) | open | `coverage_gap` | [ADR 018](../adr/018_add_minimal_swift_frontend.md), [Plan 021 report](../reports/021_minimal_swift_frontend_progress.md) | Swift module-scoped extensions, `internal` and cross-file calls, `enum` and `actor` member lookup, macros, and `#if` remain outside the closed-type rule. |
| [027](027_python_union_annotations_on_typeddict_and_namedtuple.md) | open | `coverage_gap` | [Plan 029 fix cycle 9](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#coverage-changes) | `X \| None` withholds the type reference when `X` is a `TypedDict` or `NamedTuple` class, 232 facts in the installed-packages corpus; recover them only where the stdlib metaclass is confirmed and `__or__` cannot be replaced. |
| [028](028_java_new_package_refresh_allocation_failure.md) | open | `bug` | [Plan 026 Stage 1 fix cycle 1](../reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md#stage-1-fix-cycle-1-2026-12-04) | Adding the first provider of a Java package can crash MCP sync recovery after allocation failure. Reproduced with default options before Kotlin Stage 1. |
| [029](029_potential_impact_through_dynamic_dispatch.md) | open | `semantic_limitation` | [Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md) | Evaluate potential impact through language-derived dispatch candidates, starting with statically selected JVM targets and indexed overrides. |

## Completed Follow-ups

| ID | Status | Classification | Resolution | Summary |
| --- | --- | --- | --- | --- |
| [022](022_python_cross_unit_and_attribute_calls.md) | completed | `coverage_gap` | [Plan 029 acceptance](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-round-11-2026-12-03) | Python Levels 2–4 deliver covered cross-unit and module-level calls. Method call sites stay unresolved and are discoverable by name under ADR 025. |
| [023](023_elixir_cross_unit_and_macro_surface.md) | completed | `coverage_gap` | [ADR 019](../adr/019_elixir_cross_unit_calls_and_module_narrowings.md), [Plan 022](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md) | [Plan 022](../plans/022_elixir_cross_unit_calls_and_module_narrowings.md) delivered source-ordered `alias`/`require`/`import ..., only:`, narrowed Rule 5, isolated `if`/`unless`/`for` regions, the 6-module OTP/`ExUnit.Case` `use` allowlist, `defdelegate`, and Mix-scoped `.ex` cross-unit call resolution with `Upkeep` invalidation; remaining macro/protocol gaps are split into [025](025_elixir_remaining_macro_and_protocol_surface.md). |
| [013](013_java_supertype_guard_relaxation.md) | fixed | `coverage_gap` | [Plan 014](../plans/014_java_receiver_coverage.md) | A type with supertypes resolved no simple name beyond its unit. [Plan 014](../plans/014_java_receiver_coverage.md) records the hierarchy and lifts the guard on a closed chain: 1,690 claims converted, both reason families to zero. |
| [014](014_java_instance_receiver_calls.md) | fixed | `coverage_gap` | [ADR 012](../adr/012_java_value_receiver_calls.md), [Plan 014](../plans/014_java_receiver_coverage.md) | [Plan 014](../plans/014_java_receiver_coverage.md) admits covered simple value receivers and `this.m()` under ADR 012: 3,294 calls converted, `receiver_bound` 55,565 → 0, and the remaining cases split into named non-scope families. |
| [021](021_snapshot_revision_is_not_a_content_identity.md) | fixed | `process_defect` | [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md), [Plan 016](../plans/016_trustworthy_working_copy_sync.md) | A snapshot revision orders one server's refreshes and identifies no content; [Plan 016](../plans/016_trustworthy_working_copy_sync.md) delivered `source_state_id`, published beside `revision` in every normal MCP result, with cross-process identity tests passing. |
| [019](019_designator_may_carry_source_expression.md) | fixed | `bug` | [ADR 010](../adr/010_designator_is_a_structured_name.md), [Plan 013](../plans/013_unresolved_mentions_from_the_callee_anchor.md) | A designator is a name and an optional qualifier, the written form is evidence, and default MCP output carries no expression text: all 118,471 unresolved Java call designators on the measured clone are names, where 99,103 were invocation text. |
| [012](012_external_scale_query_latency.md) | completed | `performance_gap` | [Plan 011](../plans/011_external_scale_graph_query_indexes.md) | Snapshot identity lookups and anchored relationship queries are indexed projections of the snapshot's own assertions; a work bound at 244,559 assertions replaced the proposed latency gate, and the Java write path was measured and left unchanged. |
| [004](004_release_discipline_for_mcp_preview.md) | completed | `release_readiness` | [Plan 005](../plans/005_mcp_preview_release_readiness.md) | Preview release discipline, source-built release notes, and release gate were completed for `v0.1.0-preview.1`. |
| [005](005_mcp_source_derived_consent_boundary.md) | completed | `release_readiness` | [Plan 005](../plans/005_mcp_preview_release_readiness.md) | Hosted-client consent wording and default no-source-text evidence were completed for the preview release. |
| [009](009_mcp_progressive_discovery_and_response_budgets.md) | completed | `release_readiness` | [Plan 009](../plans/009_mcp_progressive_discovery_and_budgets.md) | Outline, compact references, truncation hints, whole-response budgets, snapshot-bound cursors, and bounded traversal were delivered; text fallback measurement split into 010. |
| [003](003_java_classpath_boundaries.md) | completed | `semantic_limitation` | [ADR 008](../adr/008_java_visibility_boundaries.md), [Plan 010](../plans/010_java_resolution_boundaries.md) | Java visibility is now the derived source root; the cross-module part is split into 011. |
| [015](015_unit_path_change_does_not_reanalyze.md) | fixed | `bug` | [Follow-up 015 resolution](015_unit_path_change_does_not_reanalyze.md#resolution) | A unit that moves to another directory is reanalyzed and marks everything it exposes as changed, so a cross-unit fact no longer survives a visibility boundary the reader can no longer cross. |
| [016](016_java_static_call_rule_narrow_gaps.md) | fixed | `bug` | [Follow-up 016 resolution](016_java_static_call_rule_narrow_gaps.md#resolution) | An on-demand static import now declines every simple-name receiver, a missing `java.static` label reads back as unrecorded, and the two unreachable declines are pinned by a lookup-order test. |
| [007](007_grammar_setup_fetches_unused_unpinned_sources.md) | fixed | `release_readiness` | [Follow-up 007 resolution](007_grammar_setup_fetches_unused_unpinned_sources.md#resolution) | The grammar setup script fetches only the pinned grammars `build.zig` compiles and checks its list against `build.zig`. |
