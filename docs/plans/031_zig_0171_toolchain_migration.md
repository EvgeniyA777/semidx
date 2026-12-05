---
title: "Migrate the semidx toolchain to Zig 0.17.1"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-04"
---

# 031: Migrate The Semidx Toolchain To Zig 0.17.1

[Progress log](../reports/031_zig_0171_toolchain_migration_progress.md)

Completed on macOS arm64. The local runtime header and archive feed the
offline binding build. The progress log records the qualification.

## Scope

Update the compiler pin, adapt compiler and standard-library calls, and replace
tree-sitter's removed `@cImport`. Keep the C ABI inside the existing parser
adapter. Preserve graph semantics, fixture expectations, MCP behavior and the
current tree-sitter grammar pins. This plan does not qualify early Zig 0.18
builds or change supported source-language coverage.

[ADR 001](../adr/001_choose_zig_implementation_language.md) owns the language
choice. [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md) owns the
local parser boundary and the binding input requirements. The
[tooling policy](../agent-policy/tooling.md#zig-addendum) owns future compiler
upgrade procedure.

## Ordered Stages

1. **Baseline and toolchain.** Record the clean branch and 0.16 core baseline.
   Obtain the official 0.17.1 archive, verify its published SHA-256, and run it
   via an isolated PATH. Probe the old tree with it to expose actual compiler
   breaks. If the target compiler cannot run, record the failing command and
   retry with the matching official distribution before changing the pin.
2. **Port and isolate binding generation.** Change `.zigversion` and
   `build.zig.zon`. Port build and source APIs against the pinned compiler.
   Bootstrap a pinned official `translate-c` during explicit tree-sitter
   setup. Invoke its local executable at build time, with the target and the
   exact `api.h` resolved from the same installation prefix as the archive.
   Keep generated Zig in the build cache and import it only in the adapter.
   Reject absent or incomplete explicit inputs, and keep core tests independent
   of the runtime, grammars and generator.
3. **Qualify and document.** Run the risk-based checks below. Align the current
   build docs, toolchain policy, Zig skill, ADR and memory. Document the next
   upgrade procedure and report the checks, uncovered platforms and any
   unrelated failures. Finish when required lanes are green on the development
   host, generated inputs are local and related documentation agrees.

## Verification

| Requirement | Failure risk | Level | Boundary proof | Negative case | Evidence |
| --- | --- | --- | --- | --- | --- |
| Exact compiler pin | Wrong compiler or inconsistent manifest | Smoke | Version guard with 0.17.1 | Guard with 0.16.0 | `./scripts/check-zig-version.sh` |
| Parser-free core | Full parser toolchain becomes a core prerequisite | Integration | Core and ingestion suites | Missing grammar directory and runtime prefix | `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` |
| Matching parser inputs | Header is picked up from a different installation than the archive | Integration | Native build with an explicit tree-sitter prefix | A prefix with only the header or only the archive must fail even when default installations exist | `zig build test -Dtree-sitter-prefix=… --summary all` |
| Offline binding generation | Build requires a download or reuses stale host bindings | Integration | Generate with fresh build caches, an empty package cache and a prepared local translator | Missing translator produces an actionable failure | Full test lane and build summary |
| Existing graph and MCP behavior | Zig changes silently alter parser output, identity or wire behavior | Fixture and smoke | Existing graph, parser, edit and stdio tests | Existing unavailable-analysis and sync scenarios | `zig build test`, `zig build test-mcp`, `zig build preview-gate` |
| Mechanical source changes | Style or shell regressions hide migration edits | Static | Format and syntax checks | Historical invalid fixture sources stay outside the format lane | `zig fmt --check build.zig src tests`, `bash -n scripts/setup-tree-sitter-grammars.sh`, `git diff --check` |

Historical release notes retain their recorded toolchains. Unrelated plans
follow their own status. A future Zig upgrade starts from the tooling policy
and this plan's progress evidence.
