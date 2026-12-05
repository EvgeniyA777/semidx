# Architectural Decision Records

Durable technical decisions and their reasoning, one file per decision.

The sequence starts at `001` and numbers are never reassigned. Name a new record
`NNN_slug.md`, choosing `NNN` by taking the highest existing prefix in this
directory and incrementing it. A superseded record stays here with its
frontmatter updated; it is not deleted or renumbered.

[docs/agent-policy/documentation.md](../agent-policy/documentation.md#architectural-decision-records)
owns the procedure: what a record must answer, when one is required, and how it
is linked from the change it explains. Every record answers the eight questions
of `ARCHITECTURE_CONSTITUTION.md` §11, and none may reinterpret or override the
ratified constitution.

## Records

The status column repeats each record's frontmatter `status`;
`scripts/check-register-status.sh` fails when they disagree.

| ID | Status | Decision |
| --- | --- | --- |
| [001](001_choose_zig_implementation_language.md) | accepted | Choose Zig As The Implementation Language |
| [002](002_local_tree_sitter_parser_dependency.md) | accepted | Use Local Tree-sitter C Sources For Language Frontends |
| [003](003_reject_name_match_assertions.md) | accepted | Reject Repository-Wide Name Matching As Graph Assertions |
| [004](004_allow_java_same_package_type_resolution.md) | accepted | Allow Java Same-Package Type Resolution |
| [005](005_add_zig_frontend_and_local_mcp_preview.md) | accepted | Add Zig Frontend And Local MCP Preview |
| [006](006_allow_narrow_zig_member_definitions_and_local_import_calls.md) | accepted | Allow Narrow Zig Member Definitions And Local-Import Calls |
| [007](007_text_fallback_migration_flag.md) | proposed | Keep The MCP Text Fallback And Add A Diagnostic Probe Flag |
| [008](008_java_visibility_boundaries.md) | accepted | Bound Java Same-Package Resolution To A Derived Source Root |
| [009](009_java_static_calls.md) | accepted | Allow Java Static Calls Through A Class-Name Receiver |
| [010](010_designator_is_a_structured_name.md) | accepted | Record A Designator As A Structured Name |
| [011](011_java_hierarchy_from_indexed_source.md) | accepted | Establish The Java Type Hierarchy From Indexed Source |
| [012](012_java_value_receiver_calls.md) | accepted | Resolve A Java Call On A Receiver Whose Declared Type Is Known |
| [013](013_optional_jev_ranking_projection.md) | proposed | Add An Optional Decision-Model Ranking Projection |
| [014](014_distinguish_snapshot_analysis_from_working_copy_sync.md) | accepted | Distinguish Snapshot Analysis From Working-Copy Synchronization |
| [015](015_add_minimal_python_frontend.md) | accepted | Add A Minimal Python Frontend |
| [016](016_add_minimal_elixir_frontend.md) | accepted | Add A Minimal Elixir Frontend |
| [017](017_add_minimal_kotlin_frontend.md) | accepted | Add A Minimal Kotlin Frontend |
| [018](018_add_minimal_swift_frontend.md) | accepted | Add A Minimal Swift Frontend |
| [019](019_elixir_cross_unit_calls_and_module_narrowings.md) | accepted | Allow Elixir Cross-Unit Calls, `defdelegate`, OTP/ExUnit `use`, And Module Narrowings |
| [020](020_elixir_exunit_open_imports_captures_and_protocols.md) | accepted | Allow Elixir ExUnit Test Entities, Closed Open-Imports, Captures, Structs, Guards, And Protocols |
| [021](021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md) | accepted | Allow Elixir `@behaviour` References, `import Kernel, except:`, And Multi-Target `defimpl` |
| [022](022_swift_member_calls_within_swiftpm_targets.md) | proposed | Resolve Swift Member Calls Within One SwiftPM Target |
| [023](023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md) | accepted | Resolve Kotlin Cross-File Symbols Within Explicit JVM Roots |
| [024](024_python_cross_unit_imports_closed_classes_and_module_calls.md) | accepted | Python Cross-Unit Imports, Closed-Class Calls, and Module-Level Calls |
| [025](025_python_mro_super_typed_receivers_and_reexports.md) | accepted | Python C3 MRO, `super()`, Typed Receivers, Re-exports, and Stdlib Decorators |
| [026](026_python_type_checking_generics_stubs_and_coverage.md) | accepted | Python Level 4 Type Checking, Generics, Stubs, and Coverage |
| [027](027_explain_impact_with_bounded_call_paths.md) | proposed | Explain Impact With Bounded Call Paths |
