---
title: "Zig 0.17.1 toolchain migration progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-04"
---

# 031: Zig 0.17.1 Toolchain Migration Progress

[Plan](../plans/031_zig_0171_toolchain_migration.md)

## Baseline

- Branch `chore/zig-0.17.1` starts at `8bd07bd` with a clean working tree.
- `./scripts/check-zig-version.sh` passed for Zig 0.16.0.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed
  with 114 tests passed and one scale test skipped.
- The upstream macOS arm64 archive passed its published SHA-256 check and
  reported Zig 0.17.1.
- The plan status check reported pre-existing status drift in Plans 027 and 028.
  Those plans are unrelated to the toolchain migration.
- Semantic snapshot 206 records `build` calling `resolveParserDeps` and
  `addParserDeps`. Targeted source inspection established the `@cImport` site,
  the header and archive path selection, the adapter tests, and the parser-free
  core entry point. Build flags and C header resolution require direct
  inspection because the graph does not establish their filesystem effects.

The unchanged 0.16.0 tree also passed `zig build test --summary all` in
a temporary checkout (470 passed, two skipped). With Zig 0.17.1, its
build script failed on `Build.pathFromRoot` before reaching source compilation.

## Port

- Changed the compiler pins together. Migrated removed build and reflection
  APIs, replaced array repetition and applied the pinned compiler's rewrites
  for deprecated Zig builtins. The default install compiled all developer
  binaries, and `zig build run -- fixtures/vertical-slice/java/Greeter.java`
  exercised the new argument passthrough.
- The setup script installed `translate-c` 2.0.2 at
  `cfac21f3199b2b02ce3fd7db652aa456421fe4ab`. The build resolves one runtime
  prefix, links its archive and translates its exact header into a generated
  dependency of the adapter. It tracks the tool, header and transitive
  includes as inputs. The adapter test checks the supported ABI range and
  parser initialization for each registered grammar.
- The two allocation-failure recovery tests for Kotlin initially failed
  after Zig 0.17 stopped exposing private declarations through `@hasDecl`.
  The scenario's move list and closed-root configuration are now public
  within the private test type, so the tests exercise the intended paths.
- Registering missing-file metadata caused Zig 0.17 configuration failures.
  The build tracks the parent directory when it exists and skips
  configuration caching when the parent is absent. This keeps the missing
  parser diagnostic actionable and allows setup to repair it.
- A header-only prefix and an archive-only prefix each failed the full lane
  with the expected diagnostic. A grammar directory without the translator
  failed the default install. Existing global installations supplied no
  missing files to any explicit incomplete prefix.
- The same `zig build -l -Dtree-sitter-prefix=…` configuration cache first
  omitted full parser targets for each incomplete prefix, then exposed
  `test-mcp` after the missing local file was restored.
- The compiler guard passed with 0.17.1 and rejected 0.16.0.
- Parser-free debug core passed with non-existent grammar and runtime paths.
  Its `-Doptimize=fast` run passed all 115 tests, including the external-scale
  work-bound test.

## Verification

- Host: macOS arm64. Compiler: Zig 0.17.1. Runtime: tree-sitter 0.26.3 from
  one install prefix. `zig fmt --check build.zig build.zig.zon src tests`,
  `bash -n scripts/setup-tree-sitter-grammars.sh`, `git diff --check` and the
  ADR register check passed.
- The warmed setup script ran with macOS network access denied. Initial
  preparation populated the pinned translator and its Aro dependency.
- With fresh `ZIG_LOCAL_CACHE_DIR` and `ZIG_GLOBAL_CACHE_DIR` and network
  access denied, `zig build test test-mcp preview-gate install
  -Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
  passed 50 build steps and 477 tests, with two expected skips. The build
  emitted the generated Zig module and its depfile. The preview gate
  exercised the repository, fixture, and working-copy sync scenarios.
  The allocation-failure dogfood replay used 32 points each for one-shot
  and sticky failures.
- After retaining the runtime include path for C scanners, the same lanes
  passed again with network access denied, including all 50 build steps.
- The standalone inspection run produced a graph for the Java fixture, and
  the installed MCP executable reported `semidx-mcp 0.1.0-preview.4`.

## Review

Accepted on the migration branch. No open findings in the migration scope.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | The Java fixture, seven parser ABI checks, full fixture suite, and gate resolution checks retained their expectations. |
| Supported coverage | 2 | The cold full, MCP and install lanes cover parser, fixture, stdio and developer entry points on the development host. |
| Incremental equivalence | 2 | The working-copy sync gate and recovery tests compare published results across edits and against a fresh index. |
| Failure handling | 2 | Incomplete prefixes, absent translator, and the Kotlin and repository allocation-failure cases exercise failure and recovery. |
| Fix root cause | 2 | The generated module replaces the removed builtin and the Kotlin recovery scenario declares the values the generic helpers discover. |
| Fix before and after | 2 | The old build fails on `Build.pathFromRoot` under 0.17.1 and both Kotlin tests fail before the visibility fix. The port passes the same lanes. |
| Neighboring counterexample | 2 | A header-only and an archive-only prefix both fail with valid defaults installed, and the unrelated small-tree recovery tests pass. |
| Positive control | 2 | The complete explicit installation produces bindings and the full suite passes with all grammar ABIs accepted. |

The Linux lane and Zig 0.18 were outside this qualification. The plan-status
check has the same unrelated findings for Plans 027 and 028 as on the
baseline commit.
