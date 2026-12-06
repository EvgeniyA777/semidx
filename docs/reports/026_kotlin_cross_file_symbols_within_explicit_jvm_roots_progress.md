---
title: "Kotlin cross-file symbols within explicit JVM roots progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-05"
---

# 026: Kotlin Cross-File Symbols Within Explicit JVM Roots Progress

Progress log for [Plan 026](../plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
and proposed [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md).

## Preconditions And Plan Readiness Gate, 2026-12-03

- **Plan 020 P1 closure:** both P1 findings from the Plan 020 call-soundness
  review are closed, including receiver refinement on `this` across open
  classes, external contracts, final classes, and objects (`8242414`) and the
  follow-up local-annotation regression P2 (`0e15729`; see
  [Plan 020 progress log](020_minimal_kotlin_frontend_progress.md#receiver-refinement-p1-closure-2026-12-03)).
- **Kotlin toolchain pin check:** `./scripts/check-kotlin-release.sh --latest`
  reported pinned and local `kotlinc-jvm 2.4.21` and upstream `2.5.0`. All
  Stage 0 probes use the pinned `2.4.21` compiler (JRE 25.0.4.1) and pinned
  `tree-sitter-kotlin` v1.1.0 grammar.
- **Gate status:** Stage 0 (compiler oracle, reproducible JVM fixtures, labeled
  queries, and MCP baseline) is completed below. **Stage 1 stays blocked** until
  the operator reviews the Stage 0 Rule 3 narrowing and accepts ADR 023 (with
  its register row updated in `docs/adr/README.md`).

## Stage 0: Compiler Oracle And Baseline

Status: **completed** (Stage 1 gated on ADR 023 acceptance).

### Reproducible JVM Fixtures

Created zero-dependency Kotlin/JVM fixtures under
[`fixtures/kotlin-cross-file/`](../../fixtures/kotlin-cross-file/README.md):

- `fixtures/kotlin-cross-file/compilation_a/` (6 Kotlin files) — primary
  independent compilation covering `sample.lib` and `sample.app` declarations,
  explicit imports, import aliases, a dedicated wildcard-import file
  (`WildcardCallers.kt`), extension/visibility/applicability counterexamples,
  and parameter-refinement probes.
- `fixtures/kotlin-cross-file/compilation_b/` (4 Kotlin files) — second
  independent compilation reusing the exact same packages (`sample.lib`,
  `sample.app`) and symbol names (`Token`, `top`, `value`, `PeerFinal`,
  `peerTop`) with distinct runtime values (`lib-b-*`, `peer-b-*`) to prove
  cross-compilation isolation.
- `fixtures/kotlin-cross-file/labeled_queries.json` — 48 labeled queries across
  all three ADR 023 rules (17 closed-root eligible positive targets and 31
  nearby negative/fallback cases), naming source path, callable, line, written
  symbol, `kotlinc-jvm 2.4.21` oracle target, and expected ADR 023 outcome.

Compilation assumptions recorded for both roots: source-only Kotlin/JVM
compilations with stdlib and JDK only, no external dependencies, no Java source
inputs, no generated sources, no compiler plugins, and no custom implicit
imports.

### Compiler Oracle Table (`kotlinc-jvm 2.4.21` + `javap -c -p`)

Both `compilation_a` and `compilation_b` compiled independently with exit code 0
and ran cleanly via `java -cp`. `kotlinc` warned only on the intentional
impossible cast `token as AltI` in `rule3ParamCastRefinement`.

| Query / Case | Rule | `kotlinc 2.4.21` (`javap -c` / runtime) | Expected ADR 023 outcome |
| --- | --- | --- | --- |
| `rule1ImportedAlias(t: Alias): Alias` (`compilation_a`) | Rule 1 | `(Lsample/lib/Token;)Lsample/lib/Token;` | `fact` -> `compilation_a/.../Library.kt:3 Token` |
| `rule1ImportedAlias(t: Alias): Alias` (`compilation_b`) | Rule 1 | `(Lsample/lib/Token;)Lsample/lib/Token;` (independent JAR) | `fact` -> `compilation_b/.../Library.kt:3 Token` |
| `rule1SamePackage(p: PeerFinal): PeerFinal` | Rule 1 | `(Lsample/app/PeerFinal;)Lsample/app/PeerFinal;` | `fact` -> `compilation_a/.../Peer.kt:3 PeerFinal` |
| `rule1InterfaceAndObject(s: ServiceIface, c: ConfigObj): ExplicitFinal` | Rule 1 | `(Lsample/lib/ServiceIface;Lsample/lib/ConfigObj;)Lsample/lib/ExplicitFinal;` | `fact` -> `Library.kt:25,29,17` |
| `internal fun rule1Internal(i: InternalToken): InternalToken` | Rule 1 | `(Lsample/lib/InternalToken;)Lsample/lib/InternalToken;` | `fact` -> `Library.kt:21 InternalToken` |
| `fun <Alias> rule1TypeParamShadow(x: Alias): Alias` | Rule 1 neg | Generic `<Alias>(Alias)Alias` (not `Token`) | `unresolved` (type parameter shadows import) |
| `rule1TypeAlias(a: AliasType): AliasType` | Rule 1 neg | Expands to `sample.lib.Token` | `unresolved` (`typealias` excluded) |
| `rule1Stdlib(s: String): Int` | Rule 1 neg | `(Ljava/lang/String;)I` | `unresolved` (stdlib/classpath outside closed root) |
| `wildcardTypeRef(t: Token): Token` (`import sample.lib.*`) | Rule 1 neg | `(Lsample/lib/Token;)Lsample/lib/Token;` | `unresolved` (wildcard import) |
| `rule2ImportAlias()` (`work()`) (`compilation_a` / `compilation_b`) | Rule 2 | `invokestatic LibraryKt.top`, prints `lib-a-top` / `lib-b-top` | `fact` -> root-local `Library.kt` `top` |
| `rule2SamePackage()` (`peerTop()`) (`compilation_a` / `compilation_b`) | Rule 2 | `invokestatic PeerKt.peerTop`, prints `peer-a-top` / `peer-b-top` | `fact` -> root-local `Peer.kt:7 peerTop` |
| `rule2Internal()` (`internalTop()`) | Rule 2 | `invokestatic LibraryKt.internalTop`, prints `lib-a-internal-top` | `fact` -> `Library.kt:67 internalTop` |
| `rule2ExplicitBeatsSamePackage()` (`shared()`) | Rule 2 | `invokestatic LibraryKt.shared`, prints `lib-a-shared` (beats `sample.app.shared`) | `fact` -> `Library.kt:92 shared` |
| `rule2LocalShadow()` (`val work = ...; work()`) | Rule 2 neg | `Function0.invoke`, prints `local-work` | `unresolved` (local binding shadows import) |
| `rule2HiddenDeprecated()` (`import sample.lib.hiddenTop`) | Rule 2 neg | `invokestatic sample/app/PeerKt.hiddenTop`, prints `app-a-visible-hidden-fallback` | `unresolved` (annotated `HIDDEN` skips import and falls back to same-package) |
| `rule2WithDefault()` / `rule2WithVararg()` | Rule 2 neg | `withDefaultTop$default` / `withVarargTop([I)`, prints `lib-a-default-top-1` / `lib-a-vararg-top-0` | `unresolved` (callee declares parameters) |
| `rule2Overloaded()` / `rule2CompetingProp()` / `rule2ConstructorCall()` | Rule 2 neg | `overloadedTop()` / `compProp()` / `CompCtor.<init>` | `unresolved` (competing overload / property / constructor blocker) |
| `rule2NestedLambda()` / `wildcardTopCall()` | Rule 2 neg | `invokestatic LibraryKt.top` | `unresolved` (nested lambda / wildcard import) |
| `rule3AliasFinalParam(token: Alias)` (`compilation_a` / `compilation_b`) | Rule 3 | `invokevirtual Token.value`, prints `lib-a-token` / `lib-b-token` | `fact` -> root-local `Library.kt:4 Token.value` |
| `rule3SamePackageFinalParam(peer: PeerFinal)` (`compilation_a` / `compilation_b`) | Rule 3 | `invokevirtual PeerFinal.ping`, prints `peer-a-ping` / `peer-b-ping` | `fact` -> root-local `Peer.kt:4 PeerFinal.ping` |
| `rule3ExplicitFinalParam(ef: ExplicitFinal)` / `rule3InternalFinalParam(itok: InternalToken)` | Rule 3 | `invokevirtual ExplicitFinal.ping` / `InternalToken.internalValue$main`, prints `lib-a-explicit-final` / `lib-a-internal-member` | `fact` -> `Library.kt:18` / `Library.kt:22` |
| `rule3ExtensionWinsOverIntMember(token: Alias)` (`token.pick("x")`) | Rule 3 neg | `invokestatic ExtensionsKt.pick`, prints `ext-pick-x` | `unresolved` (argument applicability; extension wins) |
| `rule3PrivateMemberLostToExt(token: Alias)` (`token.secret()`) | Rule 3 neg | `invokestatic ExtensionsKt.secret`, prints `ext-secret` | `unresolved` (private member inaccessible; `Any.secret` wins) |
| `rule3TypeArgLostToExt` (`token.value<String>()`) / `rule3TrailingLambdaLostToExt` (`token.value() {}`) / `rule3HiddenMemberLostToExt` | Rule 3 neg | `invokestatic ExtensionsKt.value` / `ExtensionsKt.hiddenMember`, prints `ext-gen-value` / `ext-lambda-value` / `ext-hidden-member` | `unresolved` (type arg / trailing lambda / annotated `HIDDEN` member) |
| `rule3OpenClassParam` / `rule3InterfaceParam` / `rule3DataClassParam` / `rule3WithSuperParam` / `rule3WithCompanionParam` / `rule3WithNestedParam` / `rule3NullableParam` / `rule3OverloadedMember` / `wildcardParamCall` | Rule 3 neg | `OpenBox.value` / `ServiceIface.value` / `DataBox.value` / `WithSuper.value` / `WithCompanion.value` / `WithNested.value` / null-guarded `Token.value` / `Token.dup` / `Token.value` | `unresolved` (excluded receiver type or member shape) |
| `rule3ShadowedParam(token: Alias)` (`val token = OpenBox(); token.value()`) | Rule 3 neg | `invokevirtual sample/lib/OpenBox.value`, prints `lib-a-open` | `unresolved` (local `val` shadows parameter) |
| **`rule3ParamCastRefinement`** (`token as AltI; return token.value()`) | **Rule 3 narrowing** | **`invokeinterface sample/lib/AltI.value`** (not `Token.value`) | **`unresolved` (parameter receiver refined before call)** |
| **`rule3ParamContractRefinement`** (`token.ensureAltI(); return token.value()`) | **Rule 3 narrowing** | **`invokeinterface sample/lib/AltI.value`** (zero compiler warnings!) | **`unresolved` (parameter receiver refined by external contract)** |
| **`rule3ParamEqualityRefinement`** (`if (token == alt) return token.value()`) | **Rule 3 narrowing** | **`invokeinterface sample/lib/AltI.value`** (zero compiler warnings!) | **`unresolved` (parameter receiver refined by equality check)** |

### ADR 023 Rule Narrowing From Stage 0 Probes

Compiler probes surfaced one soundness gap in proposed ADR 023 Rule 3 before
implementation started:

- Even when parameter `r` has an ordinary `final class` type (`sample.lib.Token`,
  with no supertypes, companion, nested classifier, `data`, or `value`),
  `kotlinc-jvm 2.4.21` statically redirects `r.value()` to
  `invokeinterface sample/lib/AltI.value` after `r as AltI`, after an external
  contract `r.ensureAltI()` (zero warnings), or inside `if (r == alt)` (zero
  warnings).
- **Revision applied to proposed ADR 023:** Rule 3 now requires that parameter
  `r` remain proven unrefined along every execution path from the start of the
  caller's `function_body` to `r.m()` (paralleling ADR 017 Condition 7 for
  `this`), leaving `r.m()` unresolved after casts, type/equality checks,
  external/unresolved calls, non-local property reads, `object_literal`
  initialization, or loops.

### Pinned Grammar & Live MCP Baseline

Ran `zig-out/bin/semidx-mcp --root fixtures/kotlin-cross-file` over stdio with
default options (ADR 017 behavior, no `--kotlin-closed-root` yet):

- **Sync and parse verification (`tree-sitter-kotlin` v1.1.0):**
  `working_copy.status = "in_sync"`, `source_state_id = e95e20f06fabe3b958a205902f50f46fbaf3e14f759a005e3c6c67b68a10e786`,
  **10/10 Kotlin units `current`**, `pending = 0`, `stale = 0`,
  `analysis_failed = 0`, `unsupported_construct = 6` (expected uncovered forms:
  `companion_object`, nested `class_declaration`, `type_alias`,
  `property_declaration`, `extension function`, `annotated_expression`).
- **Graph totals (`semidx_health detail="full"`):** 110 definitions, 370
  recorded assertions (**241 `fact`** — existence, `CONTAINS`, and `DEFINES`
  only; **129 `unresolved`** `CALLS`; **0 `approximate`**).
- **Labeled query baseline (48 queries in `labeled_queries.json`):**

| Rule | Slice | Queries | Source def found | Baseline `fact` | Baseline `unresolved` | Baseline absent |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Rule 1 (`REFERENCES`) | Eligible positives | 5 | 5 | 0 | 0 | 5 |
| Rule 1 (`REFERENCES`) | Negative fallbacks | 4 | 4 | 0 | 0 | 4 |
| Rule 2 (top-level `CALLS`) | Eligible positives | 6 | 6 | 0 | 6 | 0 |
| Rule 2 (top-level `CALLS`) | Negative fallbacks | 9 | 9 | 0 | 9 | 0 |
| Rule 3 (typed-param `CALLS`) | Eligible positives | 6 | 6 | 0 | 6 | 0 |
| Rule 3 (typed-param `CALLS`) | Negative fallbacks | 18 | 18 | 0 | 18 | 0 |
| **Total** | | **48** | **48** | **0** | **39** | **9** |

- **Shared-symbol incoming `semidx_references` baseline (across both compilations):**
  - `Token`: 2 targets, 0 relationships, 2 `unresolved_mentions`
  - `top`: 2 targets, 0 relationships, 1 `unresolved_mentions` (aliased `work()` calls do not match target name `top`)
  - `value`: 11 targets, 0 relationships, 16 `unresolved_mentions`
  - `PeerFinal`: 2 targets, 0 relationships, 2 `unresolved_mentions`
  - `peerTop`: 2 targets, 0 relationships, 2 `unresolved_mentions`
  - `ping`: 3 targets, 0 relationships, 3 `unresolved_mentions`

### Pinned External Kotlin/JVM Corpus & Separate Baselines

#### Pinned Pure-JVM Corpus: `pinterest/ktlint`

- **Repository and revision:** `https://github.com/pinterest/ktlint` pinned at
  commit `a6d2533acb1836e1010af3f7842731f32133ec72`.
- **Composition:** **417 `.kt` files, 0 `.java` files**, and 0 multiplatform
  source sets, organized across 20 Gradle subprojects (`build-logic` + 19
  `ktlint-*` modules; 38 Kotlin source/resource directories).
- **Screened alternatives rejected before selection:**
  - `square/kotlinpoet` (`4a62bdeae052bb535830c4e1c238e65714af483a`): rejected
    because `kotlinpoet/build.gradle.kts` now uses `kotlin("multiplatform")`
    rather than pure single-target Kotlin/JVM.
  - `cbeust/klaxon` (`1173bdc568a6d339b45cf24a6a9c5c2f6847f42d`): rejected
    because `klaxon/src/main/java` mixes Java source input (`1 .java`) and the
    repository has 0 shared top-level type or function names across packages or
    subprojects.

#### Compilation Boundaries & Closed-Root Assumptions Audit

- **Compilation roots:** `build-logic/src/main/kotlin` (6 `.kt`) plus 19
  `ktlint-*` Gradle subprojects whose `src/main/kotlin` and `src/test/kotlin`
  source sets compile separately, plus 6 `.kt` test fixture files under
  `ktlint-cli/src/test/resources` (`2 .kt`) and
  `ktlint-rule-engine/src/test/resources` (`4 .kt`).
- **Shared names across separate compilations:** **17 shared top-level type
  names** (`ASTNodeExtensionTest`, `AutocorrectDecision`, `CodeStyleValue`,
  `Color`, `CommaSeparatedListValueParser`,
  `DeprecatedEditorConfigPropertyException`, `DummyRule`, `EditorConfig`,
  `EditorConfigProperty`, `ElementType`, `IdNamingPolicy`,
  `MetaInfServicesTest`, `NoVarRule`, `RuleExecution`, `RuleId`, `RuleSetId`,
  `SafeEnumValueParser`) and **40 shared top-level function names**
  (`afterCodeSibling`, `beforeCodeSibling`, `betweenCodeSiblings`, `cast`,
  `color`, `createDummyKtFile`, `createRuleExecutionEditorConfigProperty`,
  `createRuleSetExecutionEditorConfigProperty`, `defaultValue`,
  `dropTrailingEolComment`, `dummyPsiElement`, `findChildByTypeRecursively`,
  `findParentByType`, `hasModifier`, `hasNewLineInClosedRange`,
  `indentInternal`, `isPartOf`, `isPsiType`, `ktLintRuleExecutionPropertyName`,
  `ktLintRuleSetExecutionPropertyName`, etc.) — notably duplicated between
  `ktlint-rule-engine-core` and
  `ktlint-com-pinterest-backward-compatibility`, and between
  `ktlint-cli-reporter-plain` and `ktlint-cli-reporter-format`.
- **Closed-root assumptions audit (against ADR 023 build-input contract):**
  - *Compiler plugin:* `build-logic/src/main/kotlin/KotlinCommonPlugin.kt`
    applies `org.jetbrains.kotlin.jvm` and the `dev.drewhamilton.poko` compiler
    plugin across subprojects; `@Poko` appears in 11 `.kt` files across
    `ktlint-cli-reporter-core`, `ktlint-rule-engine-core`,
    `ktlint-com-pinterest-backward-compatibility`, `ktlint-rule-engine`, and
    `ktlint-test`.
  - *External and inter-project classpath dependencies:* 18 of 19 `ktlint-*`
    modules declare inter-project (`projects.ktlint*`) and/or Maven classpath
    dependencies (`kotlin-analysis-api`, `ec4j`, `clikt`, `slf4j`/`kotlin-logging`,
    `sarif4k`, `junit5`, `assertj`, `janino`, `jimfs`). Only
    `ktlint-cli-reporter-core/src/main/kotlin` (`4 .kt`) has zero Maven/project
    dependencies, and it uses `@Poko` on `KtlintCliError`.
  - *Parser closure (`tree-sitter-kotlin` v1.1.0):* 31 of 38 directories parse
    100% `current`; 7 directories contain `analysis_failed` units
    (`build-logic/src/main/kotlin` 4/6, `ktlint-cli/src/main/kotlin` 2/15,
    `ktlint-rule-engine-core/src/main/kotlin` 1/27,
    `ktlint-rule-engine/src/main/kotlin` 2/29,
    `ktlint-ruleset-standard/src/main/kotlin` 1/112,
    `ktlint-ruleset-standard/src/test/kotlin` 11/114,
    `ktlint-test/src/main/kotlin` 1/5 — e.g. Kotlin 2.2 `context(...)`
    parameters and multi-dollar `$$` string interpolation).
  - *Eligibility verdict:* **0/19 labeled queries in `pinterest/ktlint`**
    satisfy ADR 023's strict closed-root build-input contract (stdlib and JDK
    only, no compiler plugins, no external/inter-project classpath
    dependencies). Stage 0 therefore pairs `fixtures/kotlin-cross-file/`
    (strict closed-root oracle: 17 eligible positives + 31 nearby negatives)
    with `pinterest/ktlint@a6d2533acb1836e1010af3f7842731f32133ec72`
    (real-world multi-module JVM corpus exercising cross-compilation shared
    names, external classpath shadowing, parser gaps, and ADR 023 fallback
    boundaries for Stage 5 comparison).

#### Live MCP Baseline on `pinterest/ktlint`

Ran `zig-out/bin/semidx-mcp` against the pinned `pinterest/ktlint` checkout
with default options (ADR 017 behavior):

- **Sync and parse verification (`tree-sitter-kotlin` v1.1.0):**
  `working_copy.status = "in_sync"`, `snapshot.revision = 418`,
  `source_state_id = 316fbbe03c6848b6392db11d729d20d4427f2a570d595f83f1f7e05c8fd95b22`,
  **417 total units** (`417` Kotlin, `0` Java), **395 `current`**, **22
  `pending`**, **0 `stale`**.
- **Diagnostics:** `analysis_unavailable = 0`, `analysis_failed = 22`,
  `unsupported_construct = 732`, `confirmed_absence = 37`.
- **Graph totals (`semidx_health detail="full"`):** **2,094 definitions**,
  **15,122 recorded assertions** (**5,023 `fact`**, **10,099 `unresolved`**,
  **0 `approximate`**).

#### Labeled Query Set & Baseline Results on `pinterest/ktlint` (19 Queries)

| ID | Rule | Source location (`path:line`, callable, written symbol) | Expected target or fallback | Closed-root eligible? | Observed MCP baseline |
| --- | --- | --- | --- | --- | --- |
| Q01 | Rule 1 | `ktlint-cli-reporter-core/.../ReporterV2.kt:26`, `onLintError`, `KtlintCliError` | `ktlint-cli-reporter-core/.../KtlintCliError.kt:16` | No (`poko` plugin; `@Poko` on provider) | `absent` (def `onLintError` L24–27 found, 0 `fact`, 0 `unresolved`) |
| Q02 | Rule 1 | `ktlint-cli-reporter-plain/.../PlainReporterProvider.kt:12`, `get`, `PlainReporter` | `ktlint-cli-reporter-plain/.../PlainReporter.kt:20` | No (`projects.ktlintCliReporterCore` + `poko`) | `absent` (def `get` L9–19 found, 0 `fact`, 0 `unresolved`) |
| Q03 | Rule 1 | `ktlint-cli-reporter-plain/.../PlainReporterProvider.kt:23`, `getColor`, `Color` (shared #1) | `ktlint-cli-reporter-plain/.../Color.kt:7` (`enum class`) | No (`projects.ktlintCliReporterCore` + `poko`; `enum class` uncovered) | `absent` (def `getColor` L23–24 found, 0 `fact`, 0 `unresolved`) |
| Q04 | Rule 1 | `ktlint-cli-reporter-format/.../FormatReporterProvider.kt:22`, `getColor`, `Color` (shared #2) | `ktlint-cli-reporter-format/.../Color.kt:7` (`enum class`) | No (`projects.ktlintCliReporterCore` + `poko`; `enum class` uncovered) | `absent` (def `getColor` L22–23 found, 0 `fact`, 0 `unresolved`) |
| Q05 | Rule 1 | `ktlint-com-pinterest-backward-compatibility/.../Rule.kt:93`, `beforeFirstNode`, `EditorConfig` (shared #1) | `ktlint-com-pinterest-backward-compatibility/.../EditorConfig.kt:20` | No (external deps + `poko`; `@Poko` on provider) | `absent` (def `beforeFirstNode` L93 found, 0 `fact`, 0 `unresolved`) |
| Q06 | Rule 1 | `ktlint-rule-engine-core/.../Rule.kt:99`, `beforeFirstNode`, `EditorConfig` (shared #2) | `ktlint-rule-engine-core/.../EditorConfig.kt:17` | No (external deps + `poko` + 1/27 `analysis_failed` in root; `@Poko` on provider) | `absent` (def `beforeFirstNode` L99 found, 0 `fact`, 0 `unresolved`) |
| Q07 | Rule 1 | `ktlint-com-pinterest-backward-compatibility/.../Rule.kt:332`, `beforeFirstNode`, `EditorConfigIoGithubKtlint` | Cross-module `ktlint-rule-engine-core/.../EditorConfig.kt:17` (import alias) | No (cross-module dep + `poko`; inside `object_literal`, `@Poko` on provider) | `absent` (no enclosing def inside `object_literal`) |
| Q08 | Rule 1 | `ktlint-rule-engine/.../CodeFormatter.kt:30`, `format`, `Code` | `ktlint-rule-engine/.../Code.kt:17` | No (external deps + `poko` + 2/29 `analysis_failed` in root) | `absent` (def `format` L29–90 found, 0 `fact`, 0 `unresolved`) |
| Q09 | Rule 1 | `ktlint-rule-engine/.../ThreadSafeEditorConfigCache.kt:29`, `get`, `EditorConfigLoader` | External `org.ec4j.core.EditorConfigLoader` (explicit import shadows same-package `internal/EditorConfigLoader.kt:39`) | No (external `ec4j` dep + `poko` + 2/29 `analysis_failed` in root) | `absent` (def `get` L27–46 found, 0 `fact`, 0 `unresolved`) |
| Q10 | Rule 2 | `ktlint-cli/.../GitHookCliktCommand.kt:28`, `installGitHook`, `exitKtLintProcess(...)` | `ktlint-cli/.../ExitCode.kt:5` (1 parameter; member caller) | No (external deps + `poko` + 2/15 `analysis_failed` in root) | `unresolved` (`Kotlin call passes value arguments whose types are unverified`) |
| Q11 | Rule 2 | `ktlint-cli/.../KtlintCommandLine.kt:324`, `ruleProviders` initializer, `loadRuleProviders(...)` | `ktlint-cli/.../LoadRuleProviders.kt:17` (1 parameter; property initializer) | No (external deps + `poko` + 2/15 `analysis_failed` in root) | `absent` (property initializer uncovered; enclosing def is `KtlintCommandLine`) |
| Q12 | Rule 2 | `ktlint-cli/.../ReporterAggregator.kt:58`, `aggregatedReporter`, `loadReporters(it)` | `ktlint-cli/.../LoadReporterProviders.kt:7` (1 parameter; nested lambda) | No (external deps + `poko` + 2/15 `analysis_failed` in root) | `unresolved` (`Kotlin call is inside a lambda, anonymous function, or local function declaration`) |
| Q13 | Rule 2 | `ktlint-ruleset-standard/.../ImportOrderingRule.kt:242`, `companion object` property, `parseImportsLayout(value)` | `ktlint-ruleset-standard/.../ImportLayoutParser.kt:10` (1 parameter; `companion object`) | No (external deps + `poko` + 1/112 `analysis_failed` in root) | `absent` (`companion object` uncovered; enclosing def is `ImportOrderingRule`) |
| Q14 | Rule 2 | `ktlint-rule-engine/.../RuleExecutionContext.kt:274`, `createRuleExecutionContext`, `buildPositionInTextLocator(normalizedText)` | `ktlint-rule-engine/.../PositionInTextLocator.kt:8` (1 parameter; caller unit failed parse) | No (external deps + `poko` + caller `analysis_failed`) | `absent` (`RuleExecutionContext.kt` is `pending` / `analysis_failed`, 0 defs) |
| Q15 | Rule 2 | `ktlint-ruleset-standard/.../WrappingRule.kt:157`, `beforeVisitBlock`, `hasNewLineInClosedRange(...)` (shared fn) | Cross-module `ktlint-rule-engine-core/.../ASTNodeExtension.kt:472` (distinct from backward-compat L707) | No (cross-module dep + `poko` + 1/112 `analysis_failed`; extension caller, 2 params) | `absent` (extension method uncovered; enclosing def is `WrappingRule`) |
| Q16 | Rule 3 | `ktlint-rule-engine/.../CodeFormatter.kt:35`, `format`, `code.fileNameOrStdin()` (`code: Code`) | `ktlint-rule-engine/.../Code.kt:24` (`Code` has companion; lambda in member fn) | No (external deps + `poko` + 2/29 `analysis_failed`) | `unresolved` (`Kotlin navigation or safe call has an unestablished receiver`) |
| Q17 | Rule 3 | `ktlint-rule-engine/.../CodeFormatter.kt:61`, `format`, `code.filePathOrStdin()` (`code: Code`) | `ktlint-rule-engine/.../Code.kt:31` (`Code` has companion; lambda + loop) | No (external deps + `poko` + 2/29 `analysis_failed`) | `unresolved` (`Kotlin navigation or safe call has an unestablished receiver`) |
| Q18 | Rule 3 | `ktlint-rule-engine/.../CodeFormatter.kt:117`, `hasLintErrorsThatCanBeAutocorrectedAfterFormat`, `noAutocorrectHandler.autocorrectDecision(...)` | `ktlint-rule-engine/.../AutocorrectHandler.kt:20` (extension caller; supertype `AutocorrectHandler`; 1 param) | No (external deps + `poko` + 2/29 `analysis_failed`) | `absent` (extension method uncovered; enclosing def is `CodeFormatter`) |
| Q19 | Rule 3 | `ktlint-rule-engine/.../ThreadSafeEditorConfigCache.kt:57`, `reloadIfExists`, `cacheValue.editorConfigLoader.load(resource)` | External `org.ec4j.core.EditorConfigLoader.load` (chained property in nested lambdas, 1 param) | No (external `ec4j` dep + `poko` + 2/29 `analysis_failed`) | `unresolved` (`Kotlin navigation or safe call has an unestablished receiver`) |

Baseline summary across the 19 `ktlint` queries:

| Rule | Queries | Closed-root eligible | Baseline `fact` | Baseline `unresolved` | Baseline `absent` (`analysis_failed`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rule 1 (`REFERENCES`) | 9 | 0 | 0 | 0 | 9 (0) |
| Rule 2 (top-level `CALLS`) | 6 | 0 | 0 | 2 | 4 (1) |
| Rule 3 (typed-param `CALLS`) | 4 | 0 | 0 | 3 | 1 (0) |
| **Total** | **19** | **0** | **0** | **5** | **14 (1)** |

#### Shared-Symbol Incoming `semidx_references` Baseline (`pinterest/ktlint`)

- `EditorConfig`: 2 targets, 0 relationships, 36 `unresolved_mentions`
- `EditorConfigProperty`: 2 targets, 0 relationships, 2 `unresolved_mentions`
- `ElementType`: 2 targets, 0 relationships, 0 `unresolved_mentions`
- `RuleId`: 2 targets, 0 relationships, 3 `unresolved_mentions`
- `RuleSetId`: 2 targets, 0 relationships, 0 `unresolved_mentions`
- `AutocorrectDecision`: 0 targets (`enum class` uncovered), 0 relationships, 0 `unresolved_mentions`
- `Color`: 0 targets (`enum class` uncovered), 0 relationships, 0 `unresolved_mentions`
- `NoVarRule`: 2 targets, 0 relationships, 3 `unresolved_mentions`
- `hasNewLineInClosedRange`: 2 targets, 0 relationships, 2 `unresolved_mentions`
- `Code`: 1 target, 0 relationships, 0 `unresolved_mentions`
- `EditorConfigLoader`: 1 target
  (`io.github.ktlint.core.rule.engine.internal.EditorConfigLoader`, distinct
  from external `org.ec4j.core.EditorConfigLoader`), 0 relationships, 2
  `unresolved_mentions`

#### Retained Plan 020 Multiplatform Baseline

- **Retained Plan 020 multiplatform baseline (`kotlinx.coroutines` 1.10.2,
  111 common files under `kotlinx-coroutines-core/common/src`):** 109 current +
  2 parse failures (`Channel.kt`, `Semaphore.kt`), 916 definitions, 1,868
  unresolved calls, 0 call facts
  ([Plan 020 log](020_minimal_kotlin_frontend_progress.md#computed-call-fix-2026-12-01)).
  Retained separately because common multiplatform sources do not satisfy
  ADR 023's source-only JVM closed-root assumptions.

### Stage 0 Verification & Handoff

- Compiler oracle: both `compilation_a` and `compilation_b` compiled with
  `kotlinc-jvm 2.4.21`, executed via `java -cp`, and inspected with `javap -c -p`.
- Live MCP baseline (fixtures): `zig-out/bin/semidx-mcp --root fixtures/kotlin-cross-file`
  served `semidx_sync`, `semidx_health`, `semidx_find_definitions`,
  `semidx_context`, and `semidx_references` over all 48 queries and exited 0.
- Live MCP baseline (external JVM corpus): `zig-out/bin/semidx-mcp` indexed the
  pinned `pinterest/ktlint@a6d2533acb1836e1010af3f7842731f32133ec72` checkout
  and served `semidx_sync`, `semidx_health`, `semidx_repo_map`,
  `semidx_find_definitions`, `semidx_context`, and `semidx_references` over all
  19 labeled queries; no third-party repository files were added to this
  workspace.
- Full repository lanes with the new committed fixtures in place:
  - `zig fmt --check build.zig src tests` — passed.
  - `zig build test test-mcp preview-gate --summary all` — passed, 37/37 steps,
    457/459 tests (2 skipped), with dogfood recovery exercising all 116 units
    (including the 10 new Kotlin fixture files: 32 one-shot / 27 rebuilds,
    32 sticky / 28 rebuilds).
  - `./scripts/check-plan-status.sh` — Plan 026 and this progress log agree
    (`blocked`); `./scripts/check-register-status.sh` — register drift: none;
    `./scripts/check-readme-stewardship.sh --all` — passed.
- **Next:** Operator review of the Stage 0 oracle table and narrowed Rule 3 in
  [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md),
  then acceptance of ADR 023 (updating both frontmatter and `docs/adr/README.md`)
  before starting Stage 1.

### Independent review of the `ktlint` baseline, 2026-12-03

- **P2, open: the real-project baseline does not exercise admission of the new
  facts.** All 19 labeled queries are outside ADR 023's build-input contract.
  The new option takes the caller's assertion that the configured source root
  describes a closed compilation. It does not read Gradle or discover `poko`
  and classpath inputs. Keep `ktlint` under default options as a compatibility
  and parser baseline. Do not interpret zero new facts there as a test that the
  resolver rejects unsupported Gradle compilations with the option enabled.
  Before enabling new fact rules, select a positive real Kotlin/JVM sample
  inside the contract or explicitly approve fixture-only evidence for positive
  admission at Stage 5. This evidence gap does not block work on scope and
  declaration inventory after ADR 023 is accepted.
- Independently checked the clean `ktlint` checkout at
  `a6d2533acb1836e1010af3f7842731f32133ec72` and re-ran MCP under default
  options. The source-state ID, 417 units (395 current and 22 pending), 2,094
  definitions, 5,023 facts, and 10,099 unresolved assertions matched. Checked
  the 19 labeled source occurrences with `semidx_find_definitions` and
  `semidx_context`: zero facts, five unresolved calls, and 14 absent claims.
  The `poko` application in the common Kotlin build plugin is present in the
  pinned source. This review covers the new `ktlint` evidence in `12528e6`.

### Independent Stage 1 working-copy review, 2026-12-03

Reviewed the uncommitted Stage 1 implementation over `24d6837`, including the
untracked `src/frontends/kotlin_scope.zig`. The snapshot adds explicit roots,
declaration inventory, reader hints, and MCP startup and recovery plumbing.

- **P2, confirmed, open: the Stage 1 closure test fails.** In
  `tests/vertical_slice_test.zig`, adding `package a\nclass Broken {\n` keeps
  its own root open. The test expects `unclosed_unit`, but `Scope.closureStatus`
  returns `pending_or_stale_unit` first for the pending graph unit. Align the
  reason and its assertion deliberately. An isolated copy with only that
  expectation adjusted passed the later repair, scan blocker, and availability
  cases in the same test.
- **P2, confirmed, open: a moved reader is reanalyzed by its former root.**
  `kotlin_scope.Scope.moveUnit` updates membership and inventory and leaves
  the old reader hints in place. `Upkeep.collectKotlinOwed` consumes them
  without checking the reader's current scope. In an isolated vertical-slice
  probe, registered `a/Reader.kt` for `demo.work`, moved it into `b`, then
  added a parameter to `a/Provider.kt`. The normal rescan invoked the frontend
  twice, once for the edited provider and once for the moved reader. Stages
  with active reader registration would violate the disjoint-root reanalysis
  boundary. Filter hints by current root or remove obsolete hints on moves.
- **P2, confirmed, open: partial aspect allocation leaks.** In
  `kotlin_scope.upsertAspect`, the cleanup starts after all owned fields have
  been copied. An isolated `checkAllAllocationFailures` probe failed the name
  allocation after duplicating `demo` and reported 4 bytes allocated and 0
  freed. Give each allocation an owner before the next fallible step.
  Exercise the scoped path under failure injection alongside default recovery.
- Live MCP on the Stage 0 fixtures accepted two disjoint roots and rejected a
  missing or overlapping root. The source-state ID and graph totals matched
  with the option omitted and enabled (110 definitions, 241 facts and 129
  unresolved). `zig fmt --check build.zig src tests` passed. The combined
  `zig build test test-mcp preview-gate --summary all` exited 1, with 35/37
  steps succeeded, 464 tests passed, two skipped and one failed. Both dogfood
  recovery modes and `preview-gate` passed.
- **Review disposition:** `blocked` for Stage 1. Implementation 5/8 (6.6/10):
  semantic correctness 2, supported coverage 2, incremental equivalence 1,
  failure handling 0. No fix score applies to this implementation review.

### Stage 1 fix cycle 1, 2026-12-04

Fixes for the three P2 findings of the Stage 1 working-copy review, made on
`d45e3d6` (the checkpoint commit of the reviewed working copy). Stage 2 has not
started. This is fix cycle 1; it awaits an independent review.

- **P2 closure reason, fixed.** A Kotlin unit that does not parse is never
  marked analyzed, so the graph holds it `pending` (or `stale`, if it was
  current before the edit). `Scope.closureStatus` checks the graph's freshness
  before the unit's inventory, and that order is kept on purpose: the
  inventory is only consulted for a current unit. The test now expects
  `pending_or_stale_unit` for the broken file, asserts the unit is `pending`
  and that its inventory still records `!parse_clean` and `opens_scope`, and
  adds the `stale` case by breaking the repaired file again. A new unit test,
  `Scope reports a unit's graph freshness before its inventory`, pins both
  reasons: `pending_or_stale_unit` for a never-analyzed unit whose inventory
  opens the root, and `unclosed_unit` once the same unit is current with an
  opening inventory or with none. Files: `src/frontends/kotlin_scope.zig`,
  `tests/vertical_slice_test.zig`.
- **P2 moved reader, fixed.** Root cause confirmed: a move cleared membership
  and inventory and kept the reader's hints under its former root, which
  `Upkeep.collectKotlinOwed` reads without checking membership. A unit that
  leaves a root, by move, retrack, or removal, now leaves that root's scope,
  name and member reader lists (`Scope.leaveScope`). An emptied list stays in
  its map until `deinit`, so the removal cannot fail. Before the fix the new
  vertical-slice test, `a Kotlin reader moved to another closed root is no
  longer reanalyzed for its former root's providers`, failed with
  `expected 1, found 2` frontend invocations for a provider edit in the former
  root after the reader moved through an ordinary rescan. After the fix it
  passes. Its positive control (two invocations while the reader is still in
  `a`) passes on both revisions. The test also checks that a removed reader
  leaves no hint. Stage 1 registers no hints from the frontend, so the test
  notes them directly through `Scope`. File: `src/frontends/kotlin_scope.zig`.
- **P2 partial aspect allocation, fixed.** `upsertAspect` now gives each copied
  string to the aspect before the next copy or the append, and one errdefer
  frees exactly the copies made. The new failure-injection test
  `Kotlin closed-root bookkeeping that fails at any allocation leaks nothing`
  (`src/frontends/root.zig`) runs `checkAllAllocationFailures` over inventory
  extraction, scope tracking, reader hints, `aspectsOf`, and a move between
  roots. With the old `upsertAspect` body restored it failed at
  `fail_index: 63/78` with 63 allocations and 62 frees, on the `name` copy after
  the `package` copy, which matches the review's reproduction. It passes with
  the fix.
- **Same defect class found by the new failure-injection test, fixed.** The
  first run of that test failed earlier, at `fail_index: 19/78`, in
  `kotlin.extractUnitInventory`: a signature string was lost when
  `getOrPut` failed. Reading the function found the same pattern at every
  append of a freshly copied name in `extractUnitInventory` and
  `extractClassInventory`, a lost class name when `toOwnedSlice` failed, and
  lost slices when a later `toOwnedSlice` failed. Each append now reserves
  capacity before copying, and the final slices move into the returned
  inventory one by one under its errdefer. `Scope.noteNameReader` and
  `noteMemberReader` freed no key when `getOrPut` failed. They now share
  `noteReader`, which owns the key. All of these are covered by the
  failure-injection test above. `Upkeep.noteChangedKotlinName` and
  `noteChangedKotlinMember` (`src/root.zig`) had the same key leak and were
  fixed the same way. That fix comes from reading the code. No leak-detecting
  test covers it, because the MCP recovery harness allocates through
  `std.heap.c_allocator`. Files: `src/frontends/kotlin.zig`,
  `src/frontends/kotlin_scope.zig`, `src/root.zig`.
- **Scoped recovery under failure injection.** `src/mcp/root.zig` adds
  `KotlinRootsTree`, which has two closed roots and units outside them. The
  refresh edits a provider's surface, moves a reader between roots, removes a
  unit, adds a broken unit, and adds Java input to a root. It runs through the
  same `expectRecovery` harness as the default `SmallTree`, failing every
  allocation in turn, one-shot and sticky. The recovery projection now also
  covers each root's closure verdict and the root of every tracked unit
  (`projectServer`). For a tree without closed roots it is unchanged. Server
  options come from the tree (`treeOptions`). The id-stability check allows the
  moves a tree declares (`pathAfter`), because a moved unit keeps its entity
  ids at a new path. Both scoped tests pass.
- **New finding, P2, pre-existing, open, outside Plan 026: a new Java package
  crashes the rebuild after a failed refresh.** In
  `java_packages.Packages.note` and `noteImports`, a failure of the key copy
  after a successful `getOrPut` leaves the entry's list undefined. The
  retired index then segfaults in `Packages.deinit` at `0xaaaaaaaaaaaaaaaa`
  (`src/mcp/sync.zig` `retired.deinit()`). It was reproduced with
  `KotlinRootsTree` whose refresh adds `comp_a/src/Interop.java` as the first
  unit of Java package `demo`, and again with the tree's closed roots removed,
  so it does not depend on ADR 023. The default `SmallTree` never introduces a
  new Java package, so its recovery tests missed it. `KotlinRootsTree` now
  keeps `outside/Legacy.java` in package `demo` on both sides, so the scoped
  tests exercise Kotlin state. The Java defect is left for the operator to
  schedule. It is a follow-up candidate, and this fix cycle does not touch it.
- **Verification.**
  - `./scripts/check-zig-version.sh`: Zig 0.16.0 matches.
  - `zig fmt --check build.zig src tests`: passed.
  - `zig build test --summary all` before any fix: 459/463 passed, 2 skipped,
    with 2 failures (the moved-reader test and the failure-injection test).
  - `zig build test-mcp --summary all` after the fixes: 11/11 steps, 88/89
    tests passed, 1 skipped.
  - `zig build test test-mcp preview-gate --summary all`: exit 0, 37/37 steps,
    470/472 tests passed (2 skipped). Dogfood recovery over 117 units had 32
    one-shot failure points with 27 rebuilds and 32 sticky failure points with
    28 rebuilds. `preview-gate` recorded 48 hard passes and no failures.
- **Fix rubric (self-assessed, pending independent review).** Root cause 2:
  the original reproductions identify each cause. Before and after 2: the
  moved-reader and aspect-leak reproductions fail before their fixes and pass
  after them. The closure reason fix changes no behavior, so its evidence is
  the updated assertions. Neighboring counterexample 2: a stale unit gives the
  same reason, a current unit with an opening inventory gives `unclosed_unit`,
  and a removed reader drops its hints. Positive control 2: the reader is
  reanalyzed while it stays in its root, and every closure and recovery case
  converges to a fresh index.
- **Residual risk.** No frontend registers reader hints until Stage 2, so the
  hint removal is proven only through hints noted directly. The `Upkeep` key
  fix has no leak-detecting test. Stage 1 stays `blocked` until a review of
  this fix cycle.

### Stage 1 fix cycle 1 acceptance review, 2026-12-04

- **Accepted revision:** `5dc47f0`. Stage 1 required one completed fix cycle.
  All three P2 findings from the working-copy review are closed. The closure
  reason mismatch came from the original test, and the moved-reader and
  partial-allocation defects were present in the original implementation.
- Broken pending and stale units preserve the `pending_or_stale_unit`
  reason. The unit test separately checks an analyzed unit with unavailable
  inventory yields `unclosed_unit`. The focused review probes from the prior
  round now pass for partial aspect allocation and moving across roots. An
  additional probe confirms re-registration in the destination root survives
  a same-root rename and is cleared when the unit leaves that root. Frontend
  registration of these hints is still future Stage 2 work.
- In an isolated test, `checkAllAllocationFailures` passed for the `Upkeep`
  changed-name and changed-member keys, including repeated insertion. The
  checked-in scoped recovery tests also passed in both failure modes.
- Independently ran `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all`. The latter passed
  37/37 steps, with 470 tests passed and two skipped.
- **Java P2, confirmed, pre-existing, open.** The first-provider refresh
  probe reproduced the crash during `Packages.deinit` on both `24d6837` and
  `5dc47f0` with default MCP options. [Follow-up 028](../followups/028_java_new_package_refresh_allocation_failure.md)
  tracks it separately from Stage 1.
- **Implementation: 8/8 (10/10).** Semantic correctness 2, supported coverage
  2, incremental equivalence 2, failure handling 2 within the Stage 1 scope.
  **Fix: 8/8 (10/10).** Root cause 2, before and after 2, neighboring
  counterexamples 2, positive controls 2.
- Stage 2 is the next implementation stage. Before new facts are enabled,
  the Stage 0 real-project evidence gap still needs either an eligible JVM
  sample or an explicit decision to use the closed-root fixtures for positive
  admission evidence.

### Real-project evidence for rule 1, 2026-12-04

- **Operator decision, 2026-12-04:** select a real Kotlin/JVM module inside
  the ADR 023 build-input contract before new facts are enabled, rather than
  accept fixture-only positive admission evidence.
- **Selected corpus:** `stan-roelofs/Kotlin-Gameboy-Emulator` at commit
  `902ff72ce1dd47e1f669514b431a49c2ef5d2434` (GPL-3.0), closed root
  `gameboy-lib/src/main/kotlin`: 183 `.kt` files, 0 `.java` files, in packages
  under `nl.stanroelofs.gameboy`. No third-party file was added to this
  workspace.
- **Build-input audit.** The root `build.gradle` applies
  `org.jetbrains.kotlin.jvm` 1.4.31 to every subproject and declares
  `kotlin-stdlib` and `kotlin-reflect`. `gameboy-lib/build.gradle` adds
  `java-library`, `dokka`, `maven-publish` and `signing`, none of which is a
  compiler plugin, and a test-only `junit` dependency. The main source set
  imports nothing from outside the project except `kotlin.random.Random`, so
  `kotlin-reflect` is declared but unused.
- **Compilation assumption, stated as a narrowing.** The evidence compilation
  is not the Gradle build. It is the pinned compiler over the 183 main files
  with the stdlib and the JDK only:
  `kotlinc-jvm -no-reflect -d <out> @<list of gameboy-lib/src/main/**/*.kt>`.
  With `kotlinc-jvm 2.4.21` it exited 0 with no warnings and wrote 220 classes.
  Results apply to that compilation. The Gradle build also puts the unused
  `kotlin-reflect` on the classpath.
- **Reproduction.** `git clone --filter=blob:none --no-checkout
  https://github.com/stan-roelofs/Kotlin-Gameboy-Emulator.git`, then
  `git sparse-checkout set gameboy-lib/src/main gameboy-lib/build.gradle
  build.gradle settings.gradle` and `git checkout 902ff72`. Compile as above,
  then run `javap -s -p` on the classes named in the oracle column below.
  `semidx-mcp --root <clone> [--kotlin-closed-root gameboy-lib/src/main/kotlin]`
  serves the MCP baseline.
- **Parser closure and Stage 1 verdict.** The pinned `tree-sitter-kotlin`
  v1.1.0 left all 183 units `current`, with no `analysis_failed` unit and no
  scan diagnostic. A temporary, uncommitted vertical-slice probe against
  `5dc47f0`/`67fd058` reported `closed` for the root and closed packages
  `cpu`, `cpu.instructions`, `memory`, `memory.cartridge` and
  `memory.io.graphics`. No unit inventory opened its package.
- **Live MCP baseline.** With the option omitted and enabled the results are
  identical: `source_state_id = aa8391b9284f573f8983e332fbee776657c71edd779fba364018c9af4fd98bef`,
  183/183 units `current`, `unsupported_construct = 360`,
  `confirmed_absence = 3`, 698 definitions and 3,015 assertions (1,766 `fact`,
  1,249 `unresolved`, 0 `approximate`). `semidx_find_definitions` found every
  labeled caller below as a covered `method`. `semidx_references` reported 0
  incoming relationships for `Instruction`, `SpritePosition`,
  `VSyncListener`, `Color`, `Pixel`, `Register` and `Buffer`, so every rule 1
  query below is `absent` at baseline.

#### Labeled rule 1 queries on `gameboy-lib`

Paths are relative to `gameboy-lib/src/main/kotlin/nl/stanroelofs/gameboy/`.
Oracle descriptors come from `javap -s -p` on the `kotlinc-jvm 2.4.21`
output.

| ID | Source (`path:line`, callable, written type) | Lookup | Expected ADR 023 outcome | Oracle |
| --- | --- | --- | --- | --- |
| G01 | `cpu/InstructionsPool.kt:6`, `InstructionsPool.getInstruction`, return `Instruction` | explicit import, other package | `fact` -> `cpu/instructions/Instruction.kt:9` (`abstract class`) | `(I)Lnl/stanroelofs/gameboy/cpu/instructions/Instruction;` |
| G02 | `cpu/InstructionsPoolImpl.kt:836`, `InstructionsPoolImpl.getInstruction`, return `Instruction` | explicit import beside eight wildcard imports of other packages | `fact` -> `Instruction.kt:9` | same descriptor |
| G03 | `memory/io/graphics/Fetcher.kt:167`, `Fetcher.startFetchingSprite`, `SpritePosition` | same package | `fact` -> `memory/io/graphics/SpritePosition.kt:3` (final class) | `(Lnl/stanroelofs/gameboy/memory/io/graphics/SpritePosition;I)V` |
| G04 | `memory/io/graphics/Lcd.kt:39`, `Lcd.addListener`, `VSyncListener` | same package | `fact` -> `memory/io/graphics/VSyncListener.kt:4` (interface) | `(Lnl/stanroelofs/gameboy/memory/io/graphics/VSyncListener;)V` |
| G05 | `memory/io/graphics/Palette.kt:24`, `Palette.getColor`, return `Color` | same package | `fact` -> `memory/io/graphics/Color.kt:3` | `(I)Lnl/stanroelofs/gameboy/memory/io/graphics/Color;` |
| G06 | `memory/io/graphics/Palette.kt:32`, abstract `Palette.applyPalette`, return `Color` | same package | `fact` -> `Color.kt:3` | same descriptor |
| G07 | `memory/io/graphics/Palette.kt:45`, `PaletteDMG.applyPalette`, return `Color` | same package | `fact` -> `Color.kt:3` | same descriptor |
| G08 | `memory/io/graphics/Palette.kt:60`, `PaletteCGB.applyPalette`, return `Color` | same package | `fact` -> `Color.kt:3` | same descriptor |
| G09 | `memory/io/graphics/PixelRenderer.kt:4`, `PixelRenderer.renderPixel`, `bgPixel: Pixel` | same package | `fact` -> `memory/io/graphics/Pixel.kt:3` (`abstract class`) | `(Lnl/stanroelofs/gameboy/memory/io/graphics/Pixel;Lnl/stanroelofs/gameboy/memory/io/graphics/Pixel;)V` |
| G10 | `memory/io/graphics/PixelRenderer.kt:16`, `PixelRendererCGB.renderPixel`, `bgPixel: Pixel` | same package | `fact` -> `Pixel.kt:3` | same descriptor |
| G11 | `memory/io/graphics/PixelRenderer.kt:35`, `PixelRendererDMG.renderPixel`, `bgPixel: Pixel` | same package | `fact` -> `Pixel.kt:3` | same descriptor |
| G12 | `memory/Register.kt:11`, `Register.inc`, return `Register` | same file | `fact` -> `memory/Register.kt:5` (`open class`) | `()Lnl/stanroelofs/gameboy/memory/Register;` |
| G13 | `memory/io/graphics/PixelRenderer.kt:4`, `:16`, `:35`, `oamPixel: Pixel?` | nullable written type, same package | `fact` -> `Pixel.kt:3` after the [rule 1 amendment](#adr-023-rule-1-amendment-2026-12-04); `unresolved` before it | second parameter `Lnl/stanroelofs/gameboy/memory/io/graphics/Pixel;` |
| G14 | `cpu/InstructionsPool.kt:6`, `getInstruction`, `opcode: Int` | stdlib | `unresolved` (classpath type outside the closed root) | `(I)...` |
| G15 | `memory/io/graphics/Ppu.kt:142`, `Ppu.getMode`, return `ModeEnum` | nested `enum class` in `Ppu` | `unresolved` (nested classifier; enum uncovered) | `()Lnl/stanroelofs/gameboy/memory/io/graphics/Ppu$ModeEnum;` |
| G16 | `memory/cartridge/MBC.kt:15`, `MBC.loadRom`, `Buffer<Byte>` | explicit import, type arguments | `absent`: no claim, type arguments are outside rule 1 (corrected from `unresolved` after the Stage 2 review P3) | `(Lnl/stanroelofs/gameboy/utils/Buffer;)V` |
| G17 | `memory/io/graphics/mode/PixelTransfer.kt:22`, `PixelTransfer.start`, `Array<SpritePosition?>` | project type only as a type argument | `absent`: no claim, type arguments are outside rule 1 | `([Lnl/stanroelofs/gameboy/memory/io/graphics/SpritePosition;)V` |

- **Totals:** 12 eligible positive occurrences: 11 cross-file and 1
  same-file. Two are cross-package through an explicit import and ten are
  same-package. Their providers are an abstract class, an open class, final
  classes and an interface. There are 3 nullable occurrences awaiting a
  decision and 4 nearby negatives. The baseline is `absent` for all of them.
- **Rules 2 and 3 in this module: no callers.** Both rules apply only inside
  an ordinary covered top-level function, and `gameboy-lib` declares none. Its
  only top-level functions are extension functions in `utils/`. Real-project
  evidence for Stages 3 and 4 is still open. A rough text count found 10
  possible rule 2 occurrences in `y9san9/kotlin-simple-json`
  (`bc25b4548c9da0d655fe8ac1001321aa85bf1ad2`, default package, 35 units
  `current`, compiles with the stdlib only). That count is unverified.
- **Open question for Stage 2: nullable signature types.** ADR 023 rule 1
  admits "a simple written type name" and does not mention nullability, while
  rule 3 explicitly requires a non-null type. A nullable type such as `Pixel?`
  names the same classifier, and the compiler emits `Pixel` in the
  descriptor. Until the operator decides, G13 is counted outside acceptance
  and the conservative reading (unresolved) applies. **Resolved** by the
  operator on 2026-12-04; see the next section.

#### Candidate screening

The screening used a GitHub repository search by topic (`lox`, `interpreter`,
`compiler`, `emulator`, `raytracer` and others) and by keyword
(`interpreter`, `advent of code`, `parser combinator`, `solver`, `chess`,
`json parser` and others), restricted to Kotlin. Topic search contributed 173
repositories, screened from 10 stars up, and keyword search 252 more with at
least 5 stars. Of these, 297 were 60 MB or smaller and readable, and
25 had only Kotlin sources and build files with no multiplatform, Android,
`kapt`, KSP, serialization, Compose, `allopen`, `noarg`, Spring, JPA or ANTLR
plugin and no main dependency other than the Kotlin stdlib or reflect.
Maven `pom.xml` dependencies were checked by hand. Candidates rejected after
inspection:

- `sekwiatkowski/komputation`, `iamgio/pikt`: external main dependencies in
  `pom.xml` (`jblas`, `jcuda`, `commons-io`; `zip4j`, `snakeyaml`,
  `log4j-core`).
- `searles/parsing` (`6e25f29`): imports `kotlin.reflect.jvm.jvmErasure`,
  which needs `kotlin-reflect`; the repository has no license.
- `pin3da/CraftingInterpreters` (`85dc527`): does not compile with
  `kotlinc-jvm 2.4.21` (`Parser.kt:239`, non-exhaustive `when`).
- `zogar1993/jsonkraken` (`94d600d`): 2 of 50 units `pending` under the
  pinned grammar, so the root cannot close.
- `tginsberg/advent-2023-kotlin`, `tginsberg/advent-2024-kotlin`: closed and
  compiling, but every rule 1 candidate (5 and 6) targets one class,
  `Point2D`.
- `sargunv/cakeparse`, `d-plaindoux/parsec.kotlin`: closed and compiling,
  with one rule 1 candidate each.
- `y9san9/kotlin-simple-json`: closed and compiling. Its 5 rule 1 candidates
  all target one interface, `Consumer`.
- `aurelilia/klox`, `ixionlang/ixion`, `ReevaJS/reeva`, `CASC-Lang/Yakou`,
  `moirai-lang/moirai-kt`, `mrjameshamilton/klox`, `korlibs/ktcc`,
  `Rhovas/Interpreter`: compiler plugins, multiplatform targets, ANTLR
  generation or external dependencies.

### ADR 023 rule 1 amendment, 2026-12-04

- **Operator decision:** admit nullable signature types under rule 1 (option
  A). `T` and `T?` use the same lookup and guards, the `REFERENCES` target is
  the declaration of `T`, and the evidence keeps the written `T?`. Rule 3 keeps
  its non-null receiver; admitting nullable receivers for `CALLS` is a separate
  decision this step does not need. The operator's rationale: Kotlin Symbol
  Processing models a resolved type as a declaration plus a nullability flag,
  and keeps the written type reference separately. Acceptance: `Pixel` and
  `Pixel?` reach one declaration under the same visibility conditions, and a
  `T?` whose `T` is a type parameter shadowing a same-name class does not.
  `Buffer<Byte>` and `Array<SpritePosition?>` stay outside current coverage.
- **Compiler probes before the amendment.** `kotlinc-jvm 2.4.21` probes,
  read with `javap -s -p`, checked the lookup order rule 1 relies on. They
  found a gap in the accepted text. Inside a subclass method, a nested
  classifier of any class in the superclass chain takes precedence over a
  same-package class and over an explicit import, even when it is `private`.
  A JDK superclass does the same: under `Thread`, `State` is
  `Thread$State`. The type's own companion contributes its nested classifiers;
  a superclass's companion and implemented interfaces contribute none.
  [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md#rule-1-amendment-2026-12-04)
  records the probe table, and rule 1 now names these sources and leaves a
  lookup in a type whose superclass is outside the root unresolved.
- **Fixture twins.** `compilation_a/src/sample/app/Callers.kt` gains, after
  its last existing line so no labeled line moves,
  `rule1SamePackageNullable(p: PeerFinal?)`,
  `<PeerFinal> rule1TypeParamShadowNullable(x: PeerFinal?)`, a superclass
  `NestedHolder` with nested `PeerFinal` and `ConfigObj`, a subclass
  `InheritsNested` with an inherited-shadow method, an
  inherited-beats-explicit-import method and a chain positive
  (`t: Alias?` -> `Token`, return `ExplicitFinal`), and
  `OutsideSuper : Exception()`. The existing `rule1Nullable(t: Alias?)` is the
  explicit-import nullable twin. All compile with the pinned compiler; the
  only warning is the existing `this cast can never succeed` at line 134.
  `labeled_queries.json` gains seven rule 1 queries (55 in all) with their
  descriptors: `r1-nullable-import-alias`, `r1-nullable-same-package`,
  `r1-neg-type-param-shadow-nullable`, `r1-neg-inherited-nested`,
  `r1-neg-inherited-nested-beats-import`, `r1-inherited-chain-positive` and
  `r1-neg-outside-superclass`. The last is a conservative fallback: the
  compiler selects `sample.app.PeerFinal` there.
- **Real-project labels.** G13 becomes 3 eligible positives, so `gameboy-lib`
  has 15 eligible rule 1 positives. The superclass chains of the labeled
  callers stay inside the root: `PaletteDMG` and `PaletteCGB` extend the
  same-package `Palette`, which declares no nested classifier, and the
  other callers implement interfaces or declare no supertype.

## Stage 2: Inter-File Type References And Provider Invalidation, 2026-12-04

Status: implemented on `dev` and awaiting review. Base `59ef7eb` (rule 1
amendment).

### What changed

- **Rule 1 resolver.** The new `src/frontends/kotlin_types.zig` answers each
  simple written signature type of a unit in an explicit closed root before
  the frontend runs, in this order:
  1. **Root closure.** The verdict is computed as the reader sees it: its own
     fresh inventory replaces its unsettled graph freshness, and a fixed
     blocker precedence keeps the verdict independent of membership order.
  2. **Inherited nested classifiers (methods only).** The walk follows the
     enclosing type's superclass chain through the inventories of the units
     that declare each class. A superclass outside the root, an ambiguous
     import of a superclass name, or a qualified superclass name leaves the
     lookup unresolved. Interfaces end a branch.
  3. **Explicit import.** An import that cannot be settled stays unresolved:
     a competing import, a package the root does not declare, or a path
     whose parent is a top-level type of the root (a possible nested
     classifier).
  4. **Same package.** No match falls back to a wildcard or library reason.

  A unique, eligible match becomes `.local` for the reader's own unit, or an
  `.external` target with a provider dependency. That target is the current
  `frontend.kotlin` definition of the provider unit. Every lookup first
  records a name hint (`scope/package/name`), and a unit with any signature
  type registers as a scope reader.
- **Frontend.** `kotlin.analyze` now takes a `Context`. A unit outside a root
  gets `Context.empty` and records no signature claim, so ADR 017 behavior is
  unchanged. The frontend settles callable and owner type parameters, and
  classifiers nested in the owner or its companion, before it reads the
  context. It accepts `user_type` with one identifier, or a `nullable_type`
  wrapping one. Evidence spans the whole written type, so `Pixel?` keeps its
  `?`. Generic, qualified, function, annotated and `T??` types record nothing.
  Signature references are emitted after all of the unit's definitions, so
  definition order is unchanged. `capabilities` now lists `.references` and
  describes rule 1 coverage.
- **Inventory and invalidation.** Each top-level type records its nested
  classifier names (its companion object included) and its superclass
  candidates with their import binding. `aspectsOf` adds `type_nested` and
  `type_super` aspects and puts the type kind and chain completeness in
  `top_type`. `Upkeep` maps the new kinds to name keys.
- **A dependency removed during the work.** I first made a reader depend on
  the unit that kept its root open. A mutation run showed it redundant: a
  changed unit is stale only during its own analysis, and analyzing,
  removing or repairing a blocking unit changes root aspects that wake every
  scope reader. The dependency would only have reanalyzed readers when a
  still-broken unit was edited, so it was dropped.

Files: `src/frontends/{kotlin,kotlin_scope,kotlin_types,root}.zig`,
`src/root.zig`, `tests/vertical_slice_test.zig`, `MEMORY.md`.

### Tests

- `kotlin.zig`:
  - "Kotlin signature types resolve T and T? alike and leave shadowing names
    to local syntax" covers:
    - `Pixel`, `Pixel?` and a method return all reaching one external target;
    - `<Pixel> shadowed(p: Pixel?)`, an owner type parameter, and a nested
      or companion classifier overriding a context answer;
    - a same-unit local target;
    - no claim for generic, qualified, `??` and function types, or outside a
      root.
  - "Kotlin inventory records nested classifiers and the superclass
    candidates a subclass inherits from" covers alias-bound, bare
    secondary-constructor, ambiguous-import and qualified superclasses, and
    shows that a companion's nested classifiers are not inherited.
- `vertical_slice_test.zig`:
  - "Kotlin rule 1 signature references agree with every compiler-labeled
    fixture query" reads `labeled_queries.json` and checks all 16 rule 1
    labels. For each written symbol it checks the target path, role, name
    and line, or the designator and reason fragment. It also checks that
    each root's reader depends on its own provider and not on the other
    root's.
  - "Kotlin signature references match a fresh index across provider,
    closure, chain and root edits" compares every Kotlin `REFERENCES` claim
    with a fresh index after each step. The comparison covers source and
    target by path and name, resolution, reason, freshness, and evidence
    range and text. The steps are:
    - a provider body edit, with the provider's identity preserved;
    - a nested classifier added to a superclass in its own file, and removed;
    - a provider renamed away, then renamed back in place, which only the
      name hint can wake;
    - the provider removed and added back;
    - a competing declaration in the package;
    - a broken sibling and its repair;
    - the reader and its provider edited in one scan;
    - the provider moved to the other root and back;
    - an import edit, with the superclass changed to `Exception()`.
  - The Stage 1 fixture test now requires ADR 017 calls unchanged, zero
    references without roots, and some rule 1 facts with them.
  - The moved-reader test now notes that the provider, which writes `Int`,
    remains a reader of its own root.
- `frontends/root.zig`: the `checkAllAllocationFailures` probe now also covers
  chain data, chain aspects and `Resolver.context` (4 answers) at every
  allocation.
- Mutation checks, each run and reverted:
  - skipping the inherited-classifier walk fails both new vertical-slice
    tests;
  - dropping name hints fails the parity test;
  - dropping `type_nested` aspects fails the parity test.

### Verification

- `./scripts/check-zig-version.sh`: 0.16.0.
- `zig fmt --check build.zig src tests`: clean.
- `zig build test --summary all`: 22/22 steps, 467/469 tests passed
  (2 skipped).
- `zig build test-mcp preview-gate --summary all`: 25/25 steps, 95/96 tests
  passed (1 skipped). The scoped MCP recovery tests on `KotlinRootsTree`
  (one-shot and sticky) now exercise a cross-file rule 1 fact and pass
  against the fresh-index oracle.

### Real-project labels on `gameboy-lib`

`semidx-mcp --root <clone> --kotlin-closed-root gameboy-lib/src/main/kotlin`
(ReleaseSafe build) with outgoing `semidx_references` from each labeled
caller:

- **G01–G12:** each is a `fact` on the expected declaration (`Instruction`,
  `SpritePosition`, `VSyncListener`, `Color` ×4, `Pixel` ×3, `Register`).
  G07 and G08 pass through the walk over `Palette`.
- **G13:** each `renderPixel` has a second `Pixel` fact. Its evidence spans
  columns 46–52, the six characters of `Pixel?`. That makes 15 of 15
  eligible positives.
- **G14 (`Int`):** `unresolved`. The reason is the library fallback in
  `InstructionsPool.kt`, and the wildcard reason in `InstructionsPoolImpl.kt`,
  which has wildcard imports.
- **G15 (`ModeEnum`):** `unresolved` (a classifier nested in the enclosing
  type).
- **G16 and G17:** no claim (`Buffer<Byte>` and `Array<SpritePosition?>` are
  outside coverage). The callers resolve as methods.
- **First-scan cost.** The first sync analyzes 260 times for 183 units: 77
  readers analyzed before later units are read again once. Startup to the
  first sync response takes 0.09 s with the option and 0.05 s without it.

### Exit criteria and remaining scope

- Explicit-import (`Alias`, `Alias?`) and same-package (`PeerFinal`,
  `PeerFinal?`) fixtures resolve to the compiler-confirmed providers. The
  type-parameter, nested-classifier and out-of-root-superclass negatives stay
  unresolved. `compilation_b` resolves to its own `Token` and does not depend
  on `compilation_a`.
- **Conservative outcomes, recorded as residual coverage gaps:**
  - in a type whose superclass is outside the root (for example
    `Exception()`), every name stays unresolved;
  - a private same-file provider stays unresolved;
  - `T??` records no claim.
- **Deferred to Stage 5 per the plan:** the capability matrix, `SPEC.md` and
  corpus totals. `MEMORY.md` gained one line for the opt-in behavior.
- **Not started:** Stage 3.

### Independent Stage 2 review of `b0090f0`, 2026-12-04

- **P1, confirmed, open: a same-file import alias can publish a false type
  reference.** Put `import demo.Pixel as Alias`, `class Pixel`, `class Alias`,
  and `fun aliased(x: Alias?): Alias? = x` in one file in package `demo` under
  an explicit closed root. `kotlinc-jvm 2.4.21` compiles it and `javap -s -p`
  shows `(Ldemo/Pixel;)Ldemo/Pixel;`. Both recorded MCP `REFERENCES` facts
  target `demo.Alias`. Removing `class Alias` makes both occurrences unresolved,
  although `kotlinc` still selects `Pixel`. Moving `Pixel` to a separate file
  in the same compilation restores both correct facts. In
  `kotlin_types.Resolver.admit`, the payload-free `.local` discards the
  resolved classifier name. `kotlin.recordSignatureTypes` then looks up the
  spelling at the use site in `type_indices`. Retain the resolved declaration
  through local references and use the written alias only as evidence. Cover
  same-file aliases with and without a collision, the existing cross-file
  positive, and a transfer back and forth with `sync` and a fresh index.
- **P3, confirmed, open: the G16 expected outcome is inconsistent.** The
  real-project table labels `Buffer<Byte>` `unresolved`. The Stage 2 results
  and MCP omit the occurrence because its type has arguments. Use `absent`
  for G16 and G17 in the Stage 5 comparison oracle so a skipped occurrence
  cannot be counted as a recorded unresolved claim.
- A live transfer of `Pixel` into the reader's file and back kept the callable
  ID and matched a fresh MCP index on all three source states. The two claims
  followed `Pixel -> Alias -> Pixel`; the middle target is wrong in both the
  incremental and fresh indexes.
- Independently compiled the pinned 183-file `gameboy-lib` scope with
  `kotlinc-jvm 2.4.21` and rechecked the `renderPixel` descriptors. Live MCP
  matched all 15 labeled positive targets. The cold scoped run also reproduced
  260 analyses for 183 units. `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all` passed (37/37 steps,
  474 tests passed, two skipped).
- **Stage 2 acceptance: `blocked`.** Implementation 6/8 (7.8/10): semantic
  correctness 0, supported coverage 2, incremental equivalence 2, failure
  handling 2. The P1 was introduced by the initial Stage 2 implementation.
  Keep Stage 3 pending until the Stage 2 correction is independently reviewed.

### Stage 2 fix cycle 1, 2026-12-04

Fixes on top of `090f4e5` for the review of `b0090f0`. Fix cycle count: 1.

- **P1: fixed.** `kotlin.TypeAnswer.local` now carries the name of the
  declaration the lookup selected. `kotlin_types.Resolver.admit` copies
  `match.type.name` into the context allocator, and
  `kotlin.recordSignatureTypes` finds the local target by that name, never by
  the written spelling. The written type, `Alias?` included, stays the
  evidence. External answers already carried the selected entity, and the
  context is still keyed by the written name, which is the query.
  - **Oracle.** `kotlinc-jvm 2.4.21` with `javap -s -p` gives
    `(Ldemo/Pixel;)Ldemo/Pixel;` for the review's file, both with and
    without `class Alias`.
  - **Tests.**
    - `kotlin.zig` "Kotlin records a same-unit alias target by the selected
      declaration, not by the spelling": both `Alias?` occurrences are facts
      on the local index of `Pixel` while `class Alias` is present.
    - `vertical_slice_test.zig` "a Kotlin import alias resolves to the
      selected class in the reader's file or another, as a fresh index does"
      covers four states: the same-file alias with the colliding
      `class Alias`, the same-file alias without it, `Pixel` moved to its own
      file, and `Pixel` moved back with the collision. In each state both
      claims are `fact` on the expected `Pixel` with evidence `'Alias?'`, and
      every Kotlin reference matches a fresh index.
    - Mutation: restoring the lookup by the written name fails both tests.
  - **Live MCP.** A `ReleaseSafe` `semidx-mcp` with the closed root `mod`,
    synced across the three states of the review's transfer, reports
    `Pixel -> Pixel -> Pixel`. The target is in `Same.kt`, then `Pixel.kt`,
    then `Same.kt`. Each evidence spans the six columns of `Alias?`. The
    callable keeps id 4 throughout.
  - **Origin.** The initial Stage 2 implementation introduced this regression;
    no earlier revision recorded same-file references.
- **P3: fixed.** In the `gameboy-lib` table, G16 and G17 now expect
  `absent`: type arguments are outside rule 1, so no claim is recorded. G16
  was labeled `unresolved` before. The Stage 5 comparison must not count
  either as an unresolved claim.
- **Verification:**
  - `./scripts/check-zig-version.sh`: 0.16.0.
  - `zig fmt --check build.zig src tests`: clean.
  - `zig build test test-mcp preview-gate --summary all`: 37/37 steps,
    476/478 tests passed (2 skipped).
- **Status:** awaiting an independent review of the correction. Stage 3 is
  not started.

### Independent review of Stage 2 fix cycle 1, 2026-12-04

- **Same-file alias P1 and G16/G17 P3: fixed in `4dcfe8b`.** The local answer
  retains the selected declaration name. An independent live MCP probe
  checked four states: same-file `Pixel` alongside `class Alias`, removal
  of the colliding class, move of `Pixel` to another file, and return to the
  original file. Both claims target `Pixel` in every state. Byte offsets
  delimit `Alias?`, the callable ID survives, and each state matches a fresh
  MCP process. Both generic corpus queries now expect `absent`.
- **P1, confirmed, open: an imported hidden superclass can select the wrong
  signature type.** This is a previously missed defect in `b0090f0`, also
  reproduced in `4dcfe8b`. In one closed root, `other.Base` is an open class
  marked `@Deprecated("hidden", level = DeprecationLevel.HIDDEN)`. Package
  `demo` has its own top-level `Token` and `open class Base { class Token }`.
  In a `demo` file with `import other.Base`, write
  `class Derived : Base() { fun chosen(x: Token?): Token? = x }`.
  Use multiline class bodies in the fixture. `kotlinc-jvm 2.4.21` compiles
  `Derived` extending `demo.Base`, with descriptor
  `(Ldemo/Base$Token;)Ldemo/Base$Token;`. Live MCP emits two facts on the
  top-level `demo.Token`. `kotlin_types.Resolver.inheritedShadow` walks the
  matching imported classifier without proving it is available for the
  superclass binding. Treat an unproven superclass binding as unresolved
  before using its inventory or skipping it as an interface.
- The same false fact appears with `import other.HiddenBase as Base` when
  `HiddenBase` is a hidden interface. As a positive control, removing the
  annotation from the imported open class makes kotlinc select `other.Base`
  and the top-level `demo.Token`, matching MCP. A live add/remove annotation
  edit preserved the reader ID and matched a fresh MCP index at each step.
  Both indexes retained the wrong fact at the hidden step.
- `zig fmt --check build.zig src tests` passed. The independent
  `zig build test test-mcp preview-gate --summary all` passed 37/37 steps,
  with 476 tests passed and two skipped.
- **Stage 2 acceptance: `blocked` on the newly found P1.** Fix cycle 1
  scores 8/8 (10/10) for the alias correction: root cause 2, before and after
  2, neighboring counterexamples 2, positive controls 2. Stage 2 implementation
  remains 6/8 (7.8/10): semantic correctness 0, supported coverage 2,
  incremental equivalence 2, failure handling 2. Stage 3 remains pending.

### Stage 2 fix cycle 2, 2026-12-04

Fixes for the review of fix cycle 1 (`c30789a`). Completed fix cycles: 2.

- **P1 (hidden superclass binding): fixed.**
  `kotlin_types.Resolver.inheritedShadow` now accepts a superclass name's
  match only when the matched declaration is `eligible`: a unique, public or
  internal, unannotated class or interface without `expect`, `actual` or
  `external`. Any other match returns `unresolved` before the walk reads
  the match's nested classifiers or skips it as an interface. An annotation
  such as `@Deprecated(level = HIDDEN)`, or a visibility that hides the
  declaration, can make the compiler pass it over, so the inventory cannot
  prove that binding. The same rule applies when the name has no import and
  matches in the same package.
  - **Oracle (`kotlinc-jvm 2.4.21`, no warnings).** With a hidden imported
    `other.Base`, and with a hidden interface imported `as Base`, both
    `chosen` descriptors are `(Ldemo/Base$Token;)Ldemo/Base$Token;`. When
    the annotation is removed from `other.Base` only, `Derived.chosen`
    becomes `(Ldemo/Token;)Ldemo/Token;`.
  - **ADR 023 rule 1** now says so explicitly. The amendment's probe table
    gains this case. The change only narrows the rule.
  - **Test.** `vertical_slice_test.zig` "a Kotlin superclass name bound to a
    hidden declaration leaves inherited lookups unresolved, as a fresh index
    does" edits the annotation from hidden to removed and back to hidden.
    `Derived` is unresolved, then a `fact` on the top-level `demo.Token`,
    then unresolved again. `ViaAlias` stays unresolved throughout. Each
    state matches a fresh index. Mutation: dropping the eligibility check
    fails this test.
  - **Origin.** A defect of the initial Stage 2 implementation (`b0090f0`),
    as the review recorded.
  - **Real project.** Re-running `gameboy-lib` keeps 15 of 15 positive
    facts, because `Palette`, the superclass that G07 and G08 walk through,
    is eligible.
- **Verification.**
  - `./scripts/check-zig-version.sh`: 0.16.0.
  - `zig fmt --check build.zig src tests`: clean.
  - `zig build test test-mcp preview-gate --summary all`: 37/37 steps,
    477/479 tests passed (2 skipped).
  - `./scripts/check-register-status.sh`: no drift.
- **Status.** Awaiting independent review. Stage 3 is not started.

### Stage 2 fix cycle 2 acceptance review, 2026-12-04

- **Accepted revision:** `3b79db7`. Stage 2 required two completed fix cycles.
  Both P1 findings were in the initial Stage 2 implementation and discovered
  in separate reviews. The two corrections and the G16/G17 expectation
  correction are independently verified.
- In a live MCP edit, adding and removing `HIDDEN` on `other.Base` produced
  `fact → unresolved → fact` for both signature occurrences, kept the reader
  ID and `Token?` evidence, and matched a fresh index at each state. The same
  guard declined the hidden interface imported under an alias. In an
  additional compiler probe without an explicit import, kotlinc selects
  `java.lang.Thread$State` after passing over the hidden same-package
  `Thread`; MCP now leaves the signature type unresolved. A visible
  same-package superclass still reports the nested-classifier reason.
- Rechecked the earlier alias correction through live MCP with the type in
  the reader, a colliding class added or removed, a separate provider file,
  and the provider returned to the reader. Both references target `Pixel`
  in every state and preserve `Alias?`. All 15 labeled positive occurrences
  on pinned `gameboy-lib` still resolve to their expected declarations.
- Independent verification passed: `zig fmt --check build.zig src tests`,
  `zig build test test-mcp preview-gate --summary all` (37/37 steps, 477 tests
  passed, two skipped), and `./scripts/check-register-status.sh`.
- **Stage 2 acceptance: `accepted`.** Implementation 8/8 (10/10): semantic
  correctness 2, supported coverage 2, incremental equivalence 2, failure
  handling 2 in the reviewed rule 1 slice. Fix cycle 2 scores 8/8 (10/10):
  root cause 2, before and after 2, neighboring counterexamples 2, positive
  controls 2.
- Stage 3 is the next implementation stage. `gameboy-lib` validates rule 1;
  rule 2 still needs its own real-project sample or an explicit decision to
  use the labeled fixtures for positive admission evidence.

## Stage 3: Top-Level Calls, 2026-12-04

Status: implemented on `dev` and awaiting independent review. Base `9efeee9`.
The concurrent commits `7e4fdeb`, `5ff7672` and `a7ab87f` touch only Plan 032,
ADR 027 and the ADR register. Toolchain: Zig 0.17.1 (`.zigversion`),
`kotlinc-jvm 2.4.21` (`./scripts/check-kotlin-release.sh`: pinned and local
2.4.21).

### What changed

- **Rule 2 resolver.** `kotlin_types.Resolver.resolveCall` answers each bare
  call name written in a top-level function of a unit in an explicit closed
  root, before the frontend runs. It runs in this order:
  1. **Root closure.** The rule 1 verdict applies.
  2. **Explicit import.** If an import binds the written name, only that
     import is consulted, at its package and original name. An ambiguous import,
     a package the root does not declare, or a path whose parent is a top-level
     type of the root (a possible member import) stays unresolved.
  3. **Same package.** Otherwise the reader's package is consulted. No match
     gives the wildcard reason or the library reason.

  `Scope.lookupCallable` counts every top-level declaration a bare call can
  reach: functions, properties, extensions, unclassified declarations, and the
  constructor or `invoke` entry each classifier and type alias already records
  in the inventory. Exactly one eligible function is admitted: public or
  internal, unannotated, no value or type parameters, not `suspend`, `expect`,
  `actual` or `external`. Every other match keeps a specific reason. A reader
  unit gets `.local` with the selected function's name. Any other unit gets
  `.external` on its current `frontend.kotlin` definition, with a provider
  dependency.
- **Hints.** Every call lookup records a name hint (`scope/package/name`).
  A unit with any top-level call query registers as a reader of its root, even
  without a signature type. The existing `top_callable`, `top_type` and
  `package_surface` aspects wake those readers. No new aspect kind was needed.
- **Frontend.** `Context` gains `calls`. In a covered top-level function of a
  scoped unit, `resolveTopLevelCall` admits only a bare call directly in the
  body. Explicit type arguments, a trailing lambda, value arguments, a local
  binding of the name (parameters and local functions included) and nested
  callables keep their own reasons. The context is consulted only after those
  checks. A local answer is found by the selected name, never the spelling, so
  an alias of a same-file function cannot pick the function named like the
  alias. Outside a root, every top-level call keeps the ADR 017 reason.
  `capabilities` describes rule 2.

Files: `src/frontends/{kotlin,kotlin_scope,kotlin_types,root}.zig`,
`src/mcp/root.zig`, `tests/vertical_slice_test.zig`, `MEMORY.md`.

### Wildcard imports: interpretation

ADR 023 rule 2 lists wildcard imports among the rejections, in the same terms
rule 1 uses. The accepted Stage 2 resolver rejects a name only a wildcard
import could supply, and admits a same-package or explicitly imported
declaration beside a wildcard import (G02). Stage 3 applies the same reading
to calls. Star imports rank below the package level, and a package level with
an applicable candidate ends resolution. Compiler evidence:

- the probe `fun viaWildcard() = pick()` in package `app` with
  `import other.*`, where both `app` and `other` declare `pick()`, compiles to
  `invokestatic app/PickKt.pick`;
- in `kotlin-simple-json`, `JsonBooleanParser.kt` imports `parser.base.*` and
  its same-file calls compile to `invokestatic jsonTrueParser` and
  `jsonFalseParser`.

A name no higher level declares stays unresolved with the wildcard reason
(`r2-neg-wildcard-import`). **This reading needs operator confirmation.** The
stricter alternative rejects every call in a file with a wildcard import, and
would turn the two `kotlin-simple-json` same-file facts below into unresolved
claims. The [Stage 3 review](#independent-stage-3-review-of-b66acc5-2026-12-04)
confirmed the lookup-level reading, and
[fix cycle 1](#stage-3-fix-cycle-1-2026-12-04) recorded it in ADR 023.

### Compiler oracle (`kotlinc-jvm 2.4.21`, `javap -c -p`)

- Both fixture compilations compile with exit 0. The only warning is the
  existing `this cast can never succeed` at `Callers.kt:134`. All 15 rule 2
  labels reproduce their Stage 0 bytecode: six `invokestatic` positives, and
  nine negatives that compile to `Function0.invoke`, `$default`, a vararg
  `([I)`, the zero-parameter overload, the function beside a same-name
  property, `CompCtor.<init>`, the same-package fallback past `HIDDEN`, a call
  inside a lambda, and the wildcard-imported `top`.
- `main` in each compilation makes 13 (A) and 2 (B) zero-argument calls to
  same-package functions. All compile to `invokestatic sample/app/CallersKt.*`
  or `WildcardCallersKt.*`, and all 15 are rule 2 facts.
- Additional Stage 3 probes:
  - same-package beats wildcard (above);
  - a same-file callee and recursion (`invokestatic helper`, `recurse`);
  - a same-package `println()` beats `kotlin.io.println`;
  - a same-package `object invoked` with `operator fun invoke()` takes
    `invoked()` (`invokevirtual app/invoked.invoke`), which is why
    classifiers stay blockers;
  - a default-package cross-file call (`invokestatic AKt.defaultTop`);
  - `import app.helper as h` in a file that also declares `fun h()` selects
    `helper`, both with and without `fun h()` (`invokestatic helper`).

### Tests

- `vertical_slice_test.zig`:
  - "Kotlin rule 2 top-level calls agree with every compiler-labeled fixture
    query" checks all 15 rule 2 labels: target path, role, name and line, or
    the designator and the reason fragment. It also checks each root's provider
    dependency, isolation from the other root, and the incoming `CALLS` of
    `top` per compilation. The rule 1 label check now shares the
    `KotlinLabeledFixture` helper.
  - "Kotlin top-level calls match a fresh index across provider, competitor,
    closure, import and root edits" compares every current Kotlin `CALLS` and
    `REFERENCES` claim with a fresh index after each step. The reader writes no
    signature type, so only rule 2 registers it. The steps are:
    - a provider body edit, with the provider's identity preserved;
    - three competitors added and removed: a property in another file, an
      overload beside the provider, and an `object` of the name;
    - three provider shapes, each restored: a parameter, `HIDDEN`, and
      `private`;
    - a provider that does not parse, then its repair;
    - a provider renamed away and back, which only the name hint can wake;
    - removal and re-addition;
    - a move to the other root and back;
    - the same-file target moved to another file and back;
    - a local binding over the import, a wildcard-only name, and a
      same-package name beside a wildcard import;
    - an unscoped caller.
  - "a Kotlin provider edit in one closed root reanalyzes no top-level caller
    of the other" counts frontend invocations. The positive control is 2 in
    root `a`; the same change in `b` is also 2, with `a`'s caller untouched.
  - "a Kotlin import alias resolves a top-level call to the selected function
    in the reader's file or another, as a fresh index does" covers the four
    alias states probed above.
  - "Kotlin closed roots isolate compilations…" now expects the baseline's
    call facts plus 21 and an unchanged call count.
  - `expectKotlinParity` compares both relationship kinds, current claims
    only. An incremental index keeps the claims of a unit whose new contents
    fail to parse and marks them stale; a fresh index never saw them. Each
    stale claim must belong to a unit whose analysis is not current. A rule 1
    `REFERENCES` claim of a broken provider showed this difference first.
- `kotlin.zig` "Kotlin top-level calls take a context answer only for a bare
  zero-argument call in the function body" covers explicit type arguments, a
  trailing lambda, value arguments, a lambda, a local function, a function-typed
  parameter, a same-unit target, an unsettled name, and a method under ADR 017.
  Without a context, every case keeps the ADR 017 reason.
- `frontends/root.zig`: the `checkAllAllocationFailures` probe now also runs
  two call lookups, one imported and one same-file.
- `mcp/root.zig`: `KotlinRootsTree` gains `comp_a/src/Caller.kt`, whose rule 2
  fact the change withdraws, in both recovery modes. A new positive control
  checks that the tree starts with the rule 1 and rule 2 cross-file facts.
- Mutation checks, each run and reverted:

  | Mutation | Failing tests |
  | --- | --- |
  | no call name hint | parity |
  | scope reader only with type queries | parity, fixture count |
  | package level before the explicit import | labels, fixture count |
  | eligibility ignored | labels, parity, isolation, fixture count |
  | local bindings ignored | labels, parity, fixture count |
  | local answer looked up by the spelling | alias |

### Live MCP on the fixture

ReleaseSafe `semidx-mcp --root <copy of fixtures/kotlin-cross-file>
--kotlin-closed-root compilation_a --kotlin-closed-root compilation_b`, driven
over stdio. A fresh process on the same files is compared at every state by
every Kotlin definition's outgoing `CALLS` (target path, name and line,
resolution and reason, freshness, evidence position).

- **Options omitted vs enabled.** Both report the same
  `source_state_id = 49712fa56f0c6156…`, 10/10 units `current`, 119
  definitions and 130 calls. Without the option: 259 facts, 130 unresolved,
  0 call facts. With it: 396 facts, 214 unresolved, 21 call facts.
- **Outgoing.** In both compilations `rule2ImportAlias -> Library.kt:top`
  (A line 65, B line 7) and `rule2SamePackage -> Peer.kt:peerTop` (line 7).
- **Incoming.** `top` and `peerTop` each have one incoming fact per
  compilation, from that compilation's `Callers.kt`. `rule2SamePackage` has one
  from `Main.kt:main`.
- **Competing declaration.** `val top: () -> String` added to
  `compilation_a/src/sample/lib/Compete.kt`:
  - `work()` becomes `unresolved: more than one top-level Kotlin declaration in
    the package uses this name`;
  - incoming `top` in A drops to none, and B keeps its fact;
  - removing it restores 21 facts.
- **Broken provider.** `compilation_a/.../Peer.kt` no longer parses:
  - root A opens, and every A call is `unresolved: a unit of the explicit
    Kotlin closed root is pending or stale…`;
  - B keeps its 4 facts;
  - the repair restores 21.
- All five states matched the fresh process. Each process exited 0 with no
  trailing stdout.

### Real project: `y9san9/kotlin-simple-json` (rule 2)

- **Pin and audit.** Commit `bc25b4548c9da0d655fe8ac1001321aa85bf1ad2`, MIT,
  35 `.kt` and 0 `.java` files. Closed root `src/main/kotlin`, packages
  `parser`, `parser.base`, `parser.dsl`, `ast` and the default package
  (`Main.kt`). `build.gradle.kts` applies `kotlin("jvm") 1.8.21` and
  `application` and declares no dependency. Neither plugin is a compiler
  plugin. No third-party file was added to this workspace.
- **Evidence compilation.** `kotlinc-jvm -no-reflect -d <out> @<all 35 files>`
  with 2.4.21 exits 0, without warnings, and writes 54 classes.
- **MCP.** The option omitted and enabled give the same `source_state_id
  6ae0f4aa…`, 35/35 units `current`, no `analysis_failed`, 50 definitions and
  166 calls. Call facts go from 0 to 7. The first sync analyzes 58 times for
  35 units with the option and 35 times without it.
- **Labels.** These cover every bare zero-argument call naming one of the
  project's own top-level functions. Paths are relative to `src/main/kotlin`.

  | ID | Caller (`path:line`) | Callee | Outcome | Oracle |
  | --- | --- | --- | --- | --- |
  | K01–K02 | `parser/JsonBooleanParser.kt:8` `jsonBooleanParser` | `jsonTrueParser`, `jsonFalseParser` (same file, beside `import parser.base.*`) | `fact` -> lines 10, 11 | `invokestatic jsonTrueParser`, `jsonFalseParser` |
  | K03–K07 | `parser/JsonPrimitiveParser.kt:7` `jsonPrimitiveParser` | `jsonNullParser`, `jsonBooleanParser`, `jsonFloatParser`, `jsonIntegerParser`, `jsonStringParser` (same package) | `fact` -> each provider file | `invokestatic parser/Json*ParserKt.*` |
  | K08 | `Main.kt:12` `main` | `jsonNodeParser()` | `unresolved`: declares value parameters | `jsonNodeParser$default` |
  | K09–K15 | `JsonArrayParser`, `JsonObjectParser`, `JsonStringParser` | `commaConsumer` ×2, `pairParser`, `specialCharacters`, `unescapedString`, `unicodeCharacter`, `jsonNodeParser` | `unresolved`: inside a lambda | (not needed for a fallback) |

  Rule 2 admits 7 of 7 occurrences in its scope with no incorrect target:
  2 same-file and 5 cross-file. Six eligible callees are reached only from
  lambdas (`parser { … }`), which rule 2 excludes. They are recorded as a
  coverage gap for Stage 5.
- With the option, 21 trailing-lambda calls and 13 value-argument calls also
  change their reason from ADR 017's member-receiver wording to the rule 2
  guard, still unresolved.

### Verification

- `./scripts/check-zig-version.sh`: Zig 0.17.1 matches.
- `zig fmt --check build.zig src tests`: clean.
- `zig build test --summary all` before the change: 23/23 steps.
- `zig build test test-mcp preview-gate --summary all` with a cold
  `ZIG_LOCAL_CACHE_DIR`: exit 0, 38/38 steps, 483/485 tests passed (2
  skipped).
  - `preview-gate`: 48 hard passes, no failures.
  - Dogfood recovery over 118 units: 32 one-shot failure points with 28
    rebuilds, and 32 sticky failure points with 28 rebuilds.
- `./scripts/check-plan-status.sh`: no drift. `./scripts/check-register-status.sh`:
  no drift.

### Residual scope and risk

- **Conservative outcomes.** These remain unresolved:
  - a private same-file callee;
  - a call inside a lambda, local function or annotation;
  - a callee with default or vararg parameters;
  - any name shared with a property, classifier, type alias or extension of
    the selected level.
- **Wildcard reading.** It awaits operator confirmation; see above.
- **Not started:** Stage 4.

### Independent Stage 3 review of `b66acc5`, 2026-12-04

**Stage 3 is `blocked`.** The first review found an incorrect call fact and
unnecessary provider invalidation. Stage 4 remains pending. The fix-cycle count
starts at zero.

- **P1, confirmed, fixed in [fix cycle 1](#stage-3-fix-cycle-1-2026-12-04). A same-package alias hides the original spelling.**
  [`ImportSet.binding`](../../src/frontends/kotlin.zig#L258) searches by visible
  name. [`resolveCall`](../../src/frontends/kotlin_types.zig#L179) then falls
  back to an unfiltered package lookup at line 202. In a closed root,
  `Local.kt` defines `app.pick()` and `Stars.kt` defines `stars.pick()`.
  `Reader.kt` is in `app` with `import app.pick as renamed` and `import stars.*`.
  The compiler emits `invokestatic stars/StarsKt.pick` for `pick()` and
  `invokestatic app/LocalKt.pick` for `renamed()`. MCP emits `fact` targeting
  `Local.kt` for both. Moving the `app.pick` declaration into the reader
  reproduces the miss on the local path too. Adding and removing the alias in
  a live session gives the same results as a fresh index at each step. Both
  indexes select the wrong declaration while the alias is present. The parent
  `a7ab87f` publishes this call as unresolved. Without
  the alias the same-package fact is correct. Rule 2 should leave the original
  spelling unresolved after the rename because the remaining candidate comes
  from a wildcard import. Retain explicit resolution for the alias. Filter the
  package fallback by the reader's renaming imports and add this compiler-backed
  control and edit replay. The positive alias test in Stage 3 checks the alias
  spelling alone.

  The same gap exists in rule 1's package fallback at
  [`Resolver.resolve`](../../src/frontends/kotlin_types.zig#L117). With
  `import app.Token as Alias` and
  `import stars.*`, the compiler gives `fun read(t: Token): Token = t`
  the JVM signature `(Lstars/Token;)Lstars/Token;`. MCP publishes two references
  to `app.Token` on both the reviewed revision and its parent. Include a type
  control in the shared import correction.

- **P2, confirmed, fixed in [fix cycle 1](#stage-3-fix-cycle-1-2026-12-04). Rejected call sites create provider dependencies.**
  [`topLevelCallQueries`](../../src/frontends/kotlin.zig#L1088) collects names
  under lambdas and other excluded shapes. The context resolves them and
  registers provider dependencies before the frontend applies its call-site
  guards ([query loop](../../src/frontends/kotlin_types.zig#L81),
  [dependency](../../src/frontends/kotlin_types.zig#L227)). In one root with
  41 current files, 20 callers only write `run { pick() }`, which leaves
  `pick()` unresolved as a nested call. Another 20 control readers write
  `run { "control" }`. Changing only the body of `pick()` reanalyzes 21
  units and invalidates the 20 excluded readers. The same edit on `a7ab87f`
  analyzes only the provider. The emitted reasons stay the same. Collect names
  only for sites eligible to consult rule 2, with
  shared syntax guards where possible. Keep name hints for eligible calls
  that cannot resolve. Add a provider-body edit test covering both an excluded
  reader and a direct-call positive control.

**Wildcard decision.** Apply rejection at the lookup level. An eligible
explicit or same-package binding can coexist with a star import. A remaining
star-only candidate stays unresolved. The
[Kotlin lookup order](https://kotlinlang.org/spec/overload-resolution.html#call-without-an-explicit-receiver)
and separate same-package and explicit import control probes agree with this
reading. The [renaming import rule](https://kotlinlang.org/spec/packages-and-imports.html#importing)
explains the counterexample above. Clarify the scope of the wildcard exclusion
in ADR 023 with the correction and keep both positive controls.

**Independent verification.** The Zig version guard confirmed 0.17.1 and the
Kotlin release check confirmed 2.4.21. `zig fmt --check build.zig src tests`
passed. A warmed `zig build test test-mcp preview-gate
-Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter --summary all` exited 0 with
38/38 steps and 48 hard passes. Cached suites were reused. The source, test and
build files in the tested `HEAD` match `b66acc5`. Both documentation status
checks passed. The fresh MCP fixture comparison used five states, from initial
through competitor addition/removal and parse failure/repair, and kept
compilation B's incoming and outgoing call facts unchanged. A fresh checkout
of `kotlin-simple-json` at `bc25b4548c9da0d655fe8ac1001321aa85bf1ad2` compiled
all 35 files. The seven K01–K07 call targets matched `javap -c -p` and MCP.

**Review rubric, 6/8.** Semantic correctness **0** (the P1 false target).
Supported coverage **2** (the seven corpus positives and two lookup-level
controls). Incremental equivalence **2** (fresh parity over the five fixture
states and alias edit replay, with the extra work separately recorded under
P2). Failure handling **2** (preview gate, 32 one-shot and 32 sticky recovery
points, and the independent provider break/repair check).

### Stage 3 fix cycle 1, 2026-12-04

Fixes on top of `54eca78` for the review of `b66acc5`. Fix cycle count: 1.
Toolchain: Zig 0.17.1 and `kotlinc-jvm 2.4.21`.

- **P1: fixed.** The fix applies to rule 2, rule 1 and the rule 1 superclass
  chain.
  - **Change.** `kotlin.ImportSet.hides(package, name)` reports a renaming
    import `import package.name as other`.
    - `kotlin_types.Resolver.resolve` (rule 1) and `resolveCall` (rule 2)
      check it after the explicit binding and before the package lookup. A
      hidden name gets the new reason "a renaming Kotlin import hides the
      package's declaration of this name, so a wildcard import or the
      Kotlin/JVM library may supply it".
    - `kotlin.extractChainData` takes the unit's package. It marks the
      superclasses unknown when a renaming import hides an unbound superclass
      name there. The reason reads "a superclass of the enclosing Kotlin
      type is not a simple name its unit binds to an explicit import or a
      package declaration". The flag is already part of the `top_type`
      aspect, so an import edit in the superclass's unit wakes its readers.
    - The alias spelling keeps its explicit binding.
  - **Oracle.** `kotlinc-jvm 2.4.21` with `javap -c -p -s` gives:
    - the review's `pick()` and `Token` resolve to `stars`, and `renamed()`
      to `app.pick`;
    - the same holds for a renamed function in the reader's own file;
    - without the star import, `pick()` and `Token` are compile errors
      (`unresolved reference`);
    - a renaming import of `stars.pick` leaves the package's `app.pick`
      visible;
    - `class Derived : Base()` with `import app.Base as B` extends
      `stars.Base`.

    The [ADR 023 amendment](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md#rules-1-and-2-amendment-wildcard-scope-and-renaming-imports-2026-12-04)
    records the probe table.
  - **Fixture.** `compilation_a` gains `sample/stars/Stars.kt` and
    `sample/app/RenamedCallers.kt`, compiled with the rest of the root
    (`main` output unchanged). Seven labels in `labeled_queries.json` check
    `javap` targets:
    - `r1-neg-renamed-import-hides-package-type`: `PeerFinal` resolves to
      `sample.stars.PeerFinal`;
    - `r1-renamed-import-alias`: `RenamedPeer` resolves to
      `sample.app.PeerFinal`;
    - `r1-neg-renamed-import-hides-superclass`: `RenamedHolder extends
      sample.stars.Shell`, and `Mark` resolves to `Shell$Mark`;
    - `r2-neg-renamed-import-hides-package-function`: `peerTop()` resolves to
      `StarsKt.peerTop`;
    - `r2-renamed-import-alias`: `renamedTop()` resolves to `PeerKt.peerTop`;
    - `r2-neg-renamed-import-hides-same-file-function`: `renamedLocal()`
      resolves to `StarsKt.renamedLocal`;
    - `r2-renamed-import-alias-same-file`: `localAlias()` resolves to the
      same-file `renamedLocal`.
  - **Tests.**
    - The labeled-fixture tests now check 19 rule 1 and 19 rule 2 labels.
      The isolation test expects 12 units and baseline + 23 call facts: the
      two new alias positives join the earlier 21.
    - The new `vertical_slice_test.zig` test "a Kotlin renaming import hides
      its original name from the package level, as a fresh index does" walks
      five states: no renaming import, adding it, moving the renamed
      declarations into the reader, removing the import, and restoring the
      provider with the import. In each state it checks the call and both
      references of the original spelling, and the alias call and
      references. It also requires call and reference parity with a fresh
      index.
    - On the pre-fix resolver, with only the fixture and tests changed, the
      labeled tests fail on `r1-neg-renamed-import-hides-package-type` and
      `r2-neg-renamed-import-hides-package-function`.
  - **Origin.**
    - The rule 2 false fact is new in `b66acc5`.
    - The rule 1 package fallback was already wrong on its parent; the review
      shows it on `a7ab87f`.
    - The superclass variant is a previously unrecorded defect of the Stage 2
      superclass chain. It was found while fixing P1, and mutant M2 below
      restores it.
- **P2: fixed.** `kotlin.topLevelCallQueries` now collects only the calls
  that consult the context.
  - **Change.**
    - The walk skips what `recordCalls` leaves unresolved on its own: lambdas,
      anonymous functions, local functions, class and object bodies,
      annotations and type aliases.
    - It treats a trailing-lambda fragment as part of its outer call.
    - It admits a call only if the new shared `topLevelCallBlocker` passes
      (type arguments, trailing lambda, value arguments) and no local binding
      of the caller takes the name.
    - `resolveTopLevelCall` uses the same blocker.
    - Every remaining name still records its reader hints, including names
      that do not resolve.
  - **Tests.**
    - The new `kotlin.zig` test "Kotlin top-level call queries name only the
      calls rule 2 consults" pins the exact set: `work`, `maker`, `inner`,
      `tagged` and `helper` out of every call its source writes. It then answers only those
      names and requires that no covered call falls back to "did not
      settle". That check guards against under-collection.
    - The new `vertical_slice_test.zig` test "a Kotlin provider body edit
      reanalyzes no reader that rule 2 leaves unresolved on its own" covers a
      lambda reader, an object-literal reader, a local-binding reader and a
      direct caller. Only the direct caller depends on the provider. A body
      edit of the provider analyzes 2 units, and every call matches a fresh
      index.
  - **Live MCP** (`ReleaseSafe` `semidx-mcp`, the review's shape). One closed
    root holds `Pick.kt`, 20 readers writing `run { pick() }` and 20 controls.
    - A body-only edit of `pick()` reports `analyzed: 1, invalidated: 0`. The
      review measured 21 before the fix.
    - With a direct caller added, the same edit reports `analyzed: 2,
      invalidated: 1`.
    - Calls match a fresh process.
  - **Origin.** New in `b66acc5`.
- **Live MCP for P1.** The live server replays the review's `Reader.kt`
  through alias, plain and alias again, and matches a fresh process for calls
  and references at every step.
  - With the alias, `viaOriginal -> ?pick` and both `read -> ?Token` carry the
    renaming reason, and `viaAlias -> Local.kt pick` is a fact.
  - Without it, all three are facts on `Local.kt`.
- **`kotlin-simple-json`.** The live corpus run still yields exactly the seven
  K01–K07 facts.
- **Mutations.** Each mutant ran the full `zig build test`, and every one was
  killed:
  - M1, the old query walk: the query unit test and the provider-body test.
  - M2, the superclass ignores renaming imports: the rule 1 labels.
  - M3, rule 2 ignores renaming imports: the rule 2 labels, isolation and
    renaming replay.
  - M4, rule 1 ignores renaming imports: the rule 1 labels and renaming
    replay.
  - M5, queries ignore locals: the query unit test and the provider-body test.
  - M6, queries enter annotations: the query unit test.
  - M7, queries enter lambdas: the query unit test and the provider-body test.
  - M8, queries skip the syntax guard: the query unit test.
  - M10, the fragment is treated as a call: the query unit test.

  The first draft also skipped the head of a trailing-lambda fragment, and
  mutant M9, which visits it, survived. Adding `maker()() { }` to the unit
  test showed that `recordCalls` does consult `maker`, so the skip itself
  caused a "did not settle" fallback. The skip was removed, and the test now
  expects `maker`.
- **ADR 023.** Rules 1 and 2 now reject "a name only a wildcard import could
  supply" and a name a renaming import hides. A dated amendment records the
  wildcard decision of the review and the renaming-import probes. The fixture
  README lists the new files and their compile command.
- **Verification:**
  - `./scripts/check-zig-version.sh`: 0.17.1. `zig fmt --check build.zig src
    tests`: clean.
  - `zig build test test-mcp preview-gate --summary all` (warm cache): exit
    0, 38/38 steps.
    - The summary counts 360/361 tests passed, 1 skipped, over the test steps
      that ran. Three unchanged test binaries were reused from the cache and
      are not counted.
    - The two changed suites ran in full: frontends 110/110 and vertical
      slice 154/154.
    - `preview-gate`: 48 hard passes, no failures.
    - Dogfood recovery over 120 units: 32 one-shot failure points with 28
      rebuilds, and 32 sticky failure points with 28 rebuilds. There are two
      more units than before, the new fixture files.
  - `./scripts/check-plan-status.sh` and `./scripts/check-register-status.sh`:
    no drift.
- **Status:** awaiting an independent review of fix cycle 1. Stage 4 is not
  started.

### Independent Review Of Stage 3 Fix Cycle 1, 2026-12-05

**Stage 3 acceptance is blocked.** Reviewed `134043f` on `8afca5d`. The
Kotlin frontend, analyzer, index integration, labeled fixtures and vertical
slice tests match the fix revision. The two original reproductions now pass.
The neighboring invalidation case below still fails. One fix cycle is complete.

- **P2, confirmed, open. Signature collisions still create provider
  dependencies.** [`topLevelCallQueries`](../../src/frontends/kotlin.zig#L1111)
  walks each non-extension function body before
  [`analyzeScope`](../../src/frontends/kotlin.zig#L1497) withholds definitions
  whose normalized signatures collide. The
  [resolver](../../src/frontends/kotlin_types.zig#L85) nevertheless resolves the
  collected call name and registers the provider dependency. The source unit
  is reanalyzed when that provider changes, even if it has no covered caller.
  This was already present in `b66acc5` and survives `134043f`.

  In one explicit closed root, put `fun pick(): String = "one"` in
  `Pick.kt` and the following in `Reader.kt`, with `package app` in both:

  ```kotlin
  open class Left
  open class Right

  fun <T : Left> routed(value: T): String = pick()
  fun <T : Right> routed(value: T): String = pick()
  ```

  `kotlinc-jvm 2.4.21` compiles both overloads. `javap -c -p -s` reports
  separate `Left` and `Right` JVM descriptors and calls to `PickKt.pick`.
  semidx reports a signature collision and exposes no `routed` definition.
  After an unchanged sync, change only `"one"` to `"two"` in `Pick.kt`.
  Both revisions report `analyzed: 2, invalidated: 1`. Expect
  `analyzed: 1, invalidated: 0` while the callers are withheld. Adding
  `fun direct(): String = pick()` to the same reader is the positive control.
  It emits the actual call fact and correctly requires `2, 1` on the same edit.
  Exclude withheld callables using the same signature-collision rule as
  definition publication, and preserve reader hints for the admissible
  caller in the same file.

**Original reproductions and controls.**

- P1 is fixed. Replayed the same named-package rename on both executables.
  With `import app.pick as renamed` and `import stars.*`, the original
  revision emitted a fact to `Local.kt` for `pick()`. The fixed revision
  leaves the original call and both `Token` occurrences unresolved while
  `renamed()` remains a fact to `Local.kt`. Removing and restoring the
  renames restores and withdraws the package facts. An alias of a declaration
  in `stars` retains the local package binding. Named-package and
  default-package controls compile with the pinned compiler.
- An indirect superclass control also passed. In a three-file inheritance
  chain, edit the intermediate superclass unit so its unqualified `Shell`
  binds through a star import after renaming the package declaration. The
  leaf's written `Mark` changes from an `app.Mark` fact to unresolved
  and returns to the same fact when the base is made explicit via the alias.
  The compiler selects `stars.Shell$Mark` during the middle state. The
  edited and fresh servers agree in each state.
- The original P2 lambda probe is fixed. A body edit with 20 excluded
  readers and 20 controls moved from `21, 20` to `1, 0`
  (analyzed, invalidated). With an eligible direct reader the fixed result
  is `2, 1`; changing it to call only within a lambda returns to `1, 0`.
  Call observations match fresh processes. A separate eligible unresolved
  reader wakes on provider addition, parse breakage and repair and agrees
  with a fresh index at each step.

**Verification.** `./scripts/check-zig-version.sh` and
`./scripts/check-kotlin-release.sh` confirmed Zig 0.17.1 and Kotlin 2.4.21.
The before and after live probes used `zig build mcp -Doptimize=safe --
--version` with the prepared parser inputs. The before binary was built
from an isolated archive of `b66acc5`. Cases were checked through
`semidx_find_definitions`, `semidx_references`, `semidx_context`, and
`semidx_sync`. `zig fmt --check build.zig src tests` passed.
`zig build test test-mcp preview-gate --cache-dir <empty-cache>
-Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
passed 41 steps and 510 of 512 cases with two expected skips (Debug external
scale and repository-only dogfood in the ordinary MCP test lane). All three
preview profiles and 32 one-shot plus 32 sticky failure points passed.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Renaming and superclass cases match the compiler boundary. Collision callers remain withheld. |
| Supported coverage | 2 | Package fallback, explicit alias, indirect chain repair and the direct-call control produce their expected facts. |
| Incremental equivalence | 2 | Alias, inherited-classifier and provider-failure histories match fresh processes. |
| Failure handling | 2 | Provider parse break and repair, plus the preview recovery lanes, pass. |
| Fix root cause | 2 | The import guard and AST pruning address the original alias and lambda causes. The collision guard runs later than dependency collection. |
| Fix before and after | 2 | Both original reproductions fail on `b66acc5` and pass on the reviewed fix. |
| Fix neighboring counterexample | 0 | Legal overloads withheld by the frontend still register a provider dependency. |
| Fix positive control | 2 | Direct reads still invalidate, including in the same file as the withheld declarations. |

Keep Stage 4 pending until the collision case reports `1, 0` and the
same-file direct-call control still reports `2, 1`.

### Stage 3 fix cycle 2, 2026-12-05

Fix for the open P2 of the independent review of `134043f`, on top of
`7a851a2`. Fix cycle count: 2. Toolchain: Zig 0.17.1.

- **P2: fixed.** Context queries now skip every callable the frontend
  withholds.
  - **Change.** `kotlin.signatureKey` computes the normalized signature that
    `analyzeScope` compares, and `signature` delegates to it, so both use one
    rule. The new `kotlin.CoveredFunctions` holds the non-extension functions
    of one scope whose key no other function there shares.
    - `topLevelCallQueries` walks only covered top-level functions, so
      colliding overloads no longer ask about their calls (rule 2).
    - `signatureTypeQueries` asks only for covered top-level functions and,
      inside a top-level type whose name no other top-level type of the unit
      shares, only for covered methods (rule 1).
    - The rule 1 variant is a neighboring case of the same root cause. It is
      present since `b0090f0` (Stage 2): colliding overloads with a written
      `Token` parameter made the unit depend on the provider of `Token`.
  - **Tests.**
    - The new `kotlin.zig` test "Kotlin context queries skip the callables a
      collision withholds" pins the call queries to the covered caller and
      requires no type query from colliding top-level overloads, colliding
      methods, or the methods of a type whose name collides. The covered
      neighbors' queries remain.
    - The new `vertical_slice_test.zig` test "a Kotlin provider body edit
      reanalyzes no unit whose only callers and signatures a collision
      withholds" holds the review's colliding `routed` overloads, colliding
      top-level and member overloads with a `Token` parameter, and a unit
      that adds a covered `direct()` caller next to colliding overloads. Only
      that unit depends on the provider. A body edit of the provider
      analyzes 2 units, the direct call stays a fact, and calls match a fresh
      index.
    - Both tests failed before the change: the unit test on the
      `withheldCall` query, the vertical slice test on `Routed.kt`.
  - **Mutations.** Each mutant ran the full `zig build test` and was killed:
    - type queries ignore signature collisions: the unit test, and the
      vertical slice test on `Typed.kt`;
    - call queries ignore signature collisions: both new tests and the
      earlier query unit test;
    - type queries ignore type name collisions: the unit test.
  - **Live MCP** (`ReleaseSafe` `semidx-mcp`, the review's shape, one closed
    root `src` with `Pick.kt` and `Reader.kt`):
    - after an unchanged sync, a body-only edit of `pick()` reports
      `analyzed: 1, invalidated: 0`;
    - with `fun direct(): String = pick()` added to `Reader.kt`, the next
      body edit reports `analyzed: 2, invalidated: 1`.
- **Verification:**
  - `./scripts/check-zig-version.sh`: 0.17.1. `zig fmt --check build.zig src
    tests`: clean.
  - `zig build test test-mcp preview-gate --summary all` (warm cache): exit
    0, 41/41 steps, 385/386 tests passed with 1 skipped over the steps that
    ran.
  - `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6
    steps.
- **Status:** awaiting an independent review of fix cycle 2. Stage 4 is not
  started.

### Independent Review Of Stage 3 Fix Cycle 2, 2026-12-05

Reviewed `6658a4f` against the collision finding and ADR 023 rules 1 and 2.
The correction shares the normalized signature with definition publication.
The query collector also uses the publication rule for same-file type name
collisions before visiting methods. The opt-out frontend does not build a
closed-root context, and the published signature key format is unchanged.
The rule 1 changes belong in this fix because they remove context reads
from the same category of withheld declarations.

**P2 is fixed.** Used the previous review's ReleaseSafe `8afca5d` executable
(Kotlin source equal to `134043f`) and rebuilt `6658a4f` with
`zig build mcp -Doptimize=safe -- --version`. Both probes used the same
prepared parser inputs, paths, and explicit closed-root options. Counts
below are `analyzed, invalidated` for a body-only provider edit following
a synchronized reader state.

| Reader shape | Before | Review revision |
| --- | --- | --- |
| Only the original colliding `routed` overloads | `2, 1` | `1, 0` |
| Original overloads and a covered direct caller in the same file | `2, 1` | `2, 1` |
| Only colliding top-level signatures containing `Token` | `2, 1` | `1, 0` |
| Only colliding member signatures containing `Token` | `2, 1` | `1, 0` |
| Either signature fixture with a covered `Token?` parameter and return type in the same file | `2, 1` | `2, 1` |
| Withheld methods of a same-file duplicate type, with no covered `Token` user | `1, 0` | `1, 0` |

The duplicate type case already stopped before reading the external
`Token` provider. The new query unit test proves those methods now contribute
no query. The graphs for the covered direct caller and nullable signature
controls agree with fresh servers, including declaration paths, resolution,
source ranges, and freshness.

Replayed collision, unique signature, restored collision, and unique
signature again for both the original call case and a member signature with
`Token?`. Provider body edits reported `1, 0`, `2, 1`, `1, 0`, and
`2, 1`, respectively. The call fact and the nullable type facts return when
the signatures become unique and agree with a fresh index. The callable
type parameter remains unresolved with its shadowing reason. Pinned
`kotlinc-jvm 2.4.21` and `javap -c -p -s` independently confirmed distinct
JVM descriptors for the generic call and member overloads.
With the option omitted, both executables retain the same unresolved bare
call and omit the cross-file signature reference on the opt-out control.

**Verification.** `./scripts/check-zig-version.sh`,
`./scripts/check-kotlin-release.sh` and `zig fmt --check build.zig src tests`
passed. With an empty local cache,
`zig build test-core -Dgrammars-dir=/nonexistent
-Dtree-sitter-prefix=/nonexistent --cache-dir <core-cache> --summary all`
passed 115 of 116 cases, with the expected Debug scale skip.
`zig build test test-mcp preview-gate --cache-dir <full-cache>
-Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all` exited
0 with 41 steps and 512 of 514 cases passed. The ordinary MCP artifact
skipped repository-only dogfood and the core skipped the Debug external
scale case. All three preview profiles and the separate 32 one-shot plus
32 sticky recovery points passed.

| Criterion | Score | Independent evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Withheld declarations stay absent; admissible calls and nullable signature types retain the exact targets. |
| Supported coverage | 2 | Covered callable and method controls use the same scopes as collided declarations. The opt-out response is stable. |
| Incremental equivalence | 2 | Both collision transitions restore and withdraw reads and agree with fresh servers. |
| Failure handling | 2 | The full test lanes include the scoped Kotlin failed-refresh and recovery tests. The repository-copy recovery gate also passed. |
| Fix root cause | 2 | The same normalized signature determines whether a declaration publishes and whether its context queries run. |
| Fix before and after | 2 | The original live call probe and the top-level and member signature probes drop from `2, 1` to `1, 0`. |
| Fix neighboring counterexample | 2 | The duplicate type stays withheld without a context query, and the neighboring rule 1 cases pass. |
| Fix positive control | 2 | Covered call and type users in the same file still invalidate with `2, 1`. |

**Decision: Stage 3 accepted at `6658a4f` after two fix cycles.** No blocking
finding remains. Stage 4 is the next stage of Plan 026.

## Stage 4: Calls On Explicitly Typed Parameters, 2026-12-05

Status: implemented on `dev` and awaiting independent review. Base `fe63831`.
The concurrent commit `b338d28` touches only `README.md`. Toolchain: Zig
0.17.1 (`.zigversion`), `kotlinc-jvm 2.4.21`
(`./scripts/check-kotlin-release.sh`: pinned and local 2.4.21).

### What changed

- **Rule 3 resolver.** `kotlin_types.Resolver.resolveReceiverCall` answers a
  query `(type name, member)` for a call `r.m()`:
  1. The written type is looked up exactly as rule 1 does for a top-level
     function, through `select` and `admit`. `resolve` now delegates to the
     same two steps, so the two rules cannot drift. Any rule 1 reason is
     returned unchanged.
  2. The reader is recorded under the member key `scope/package/type/member`
     (`noteMemberReader`) before any shape check.
  3. The type must be a class whose inventory marks it an ordinary final
     class: complete member surface, no supertypes, companion or nested
     classifier, and none of `open`, `abstract`, `sealed`, `data`, `value`,
     `inline`, `inner`, `expect`, `actual` or `external`. Each refusal names
     its cause.
  4. Exactly one direct member may use the name, and it must be an eligible
     method: public or internal, unannotated, no value or type parameters, not
     `suspend`. A property, member extension, unclassified member or second
     declaration of the name keeps the call unresolved.
  5. A class in the reader's unit gives `.local` with the declared class and
     member names. Any other unit gives `.external` on the member's current
     `frontend.kotlin` definition (`container_path = [type]`, role `method`),
     with a provider dependency.
- **Frontend.**
  - `ReceiverParams` admits a parameter of a covered top-level function as a
    receiver when its type is a non-null `user_type` with one simple name. The
    parameter also needs no modifier or annotation (so no `vararg`), must not
    be a type parameter of the function, and no other binding in the
    declaration may use its name. A function with any default parameter value
    admits none, because the default is evaluated before the body.
  - `Callee` keeps the receiver name of `r.m` written with a plain `.`. A
    receiver call is considered only directly in the body: not nested, not in
    an annotation, and not with type arguments, a trailing lambda or value
    arguments.
  - The ADR 017 flow walk that proves `this` unrefined now also proves the
    parameters unrefined in such a function. In a top-level function the
    parameters are not safe locals, so any read of a parameter ends the proof:
    `r == other`, `r as T`, `f(r)` and the receiver of an earlier `r.m()`. So
    does every bare call, including one rule 2 settled, and every construct
    the walk already treats as refining. A refined call keeps "the Kotlin
    parameter receiver may be refined or read before this call".
  - `receiverCallQueries` runs the same walk in a collecting mode. A scratch
    batch is discarded, and a query is recorded exactly where the emitting
    walk reads an answer. The walk's control flow never depends on an answer,
    because a settled rule 2 call ends the proof as an unresolved one does and
    a settled receiver call is walked as the unresolved navigation it replaces.
    So the query set is exactly the set of consulted calls.
  - `MethodIndex` maps the covered methods of the unit's own types to their
    indexes for `.local` answers. The types are analyzed before the file
    scope.
  - `capabilities.coverage_note` describes rule 3.

Files: `src/frontends/{kotlin,kotlin_types,root}.zig`,
`tests/vertical_slice_test.zig`, `MEMORY.md`.

### Compiler oracle (`kotlinc-jvm 2.4.21`, `javap -c -p`)

- The 24 Stage 0 rule 3 labels are unchanged. Their bytecode was recorded in
  the [oracle table](#compiler-oracle-table-kotlinc-jvm-2421--javap--c--p).
- An additional probe compiled `t.value()` on a parameter of another file's
  final `lib.Token` to `invokevirtual lib/Token.value`, and `l.ping()` on a
  final class declared in the caller's own file to `invokevirtual
  app/Local.ping`.
- The same probe also compiles `t.first() + t.second()` and `helper(); return
  t.value()` to `invokevirtual` of the written `Token` members. Rule 3 leaves
  the second call and the call after `helper()` unresolved. Both are
  conservative outcomes of the proof above, not compiler disagreements.

### Tests

- `vertical_slice_test.zig`:
  - "Kotlin rule 3 calls on typed parameters agree with every compiler-labeled
    fixture query" checks all 24 labels. The fixture check now also compares
    a member target's container. It checks the target path, role, container,
    name and line of the 6 positives, and the designator and reason fragment
    of the 18 negatives. It also checks each compilation's provider dependency
    and isolation, and the single incoming typed-parameter call of each
    compilation's `Token.value`.
  - "Kotlin calls on typed parameters match a fresh index across member,
    class, closure and root edits" compares every current Kotlin `CALLS` claim
    with a fresh index after each step:
    - a member body edit, which preserves the member's identity;
    - ten same-file provider edits, each undone: a competing property, an
      overload, `private`, `HIDDEN`, a default parameter, a rename, `open`, a
      companion, a supertype, and the class turned into an interface;
    - the reader's own class losing its member;
    - the reader refining its parameter;
    - a provider parse break and repair;
    - removal and re-addition;
    - a move into the other root, where it competes, and back.
  - "a Kotlin member edit in one closed root reanalyzes no typed-parameter
    caller of the other" counts 2 frontend invocations for a member-only edit
    in root `b` and checks that root `a`'s reader keeps its fact.
  - "Kotlin closed roots isolate compilations…" now expects the baseline's
    call facts plus 29 (23 rule 2, 6 rule 3), with the total call count
    unchanged.
- `kotlin.zig` "Kotlin rule 3 asks about and settles a call only on an
  unrefined typed parameter":
  - It pins the query set to `Token.value`, `Local.ping`, `Token.first` and
    `Token.safe` out of 20 cases: nullable, shadowed, generic, `vararg`,
    annotated and defaulted parameters; cast, equality, second-call,
    after-call, branch-condition and loop refinement; lambda, type arguments,
    trailing lambda and value arguments; and an unrefined branch join.
  - It then answers only those queries, with `helper()` settled under rule 2,
    and requires that no call on a parameter falls back to "did not settle".
    It checks the external, local and unresolved answers and every other
    case's reason.
  - Without a closed root, the calls keep the ADR 017 reason.
- `frontends/root.zig`: the `checkAllAllocationFailures` probe now also runs
  two receiver lookups: one refused at the receiver type, and one settled
  `.local` with its member hint.
- Mutation checks, each run with the full `zig build test` and reverted:

  | Mutation | Failing tests |
  | --- | --- |
  | parameter reads do not end the proof | rule 3 unit, labels, fixture count |
  | a rule 2 answer keeps the proof | rule 3 unit |
  | refinement check removed | rule 3 unit, labels, parity, fixture count |
  | member eligibility ignored | labels, parity, fixture count |
  | class shape ignored | labels, parity, fixture count |
  | competing members ignored | labels, parity |
  | default values ignored | rule 3 unit |
  | shadowing ignored | rule 3 unit, labels |
  | no member hint | No failure in the initial run. The final commit's direct check fails in the independent review below. |

  The member hint survives because it is recorded only after rule 1 admitted
  the receiver type. That type is then the reader's own unit or an external
  provider with a dependency, so any member or class change already wakes the
  reader. ADR 023 asks for the owner/member key, so it is kept. The
  independent review checks registration directly in the final commit.

### Live MCP on the fixture

ReleaseSafe `semidx-mcp --root <copy of fixtures/kotlin-cross-file>
--kotlin-closed-root compilation_a --kotlin-closed-root compilation_b`, driven
over stdio. At every state a fresh process on the same files is compared by
every Kotlin definition's outgoing `CALLS`, with ids and byte offsets removed.

- **Options omitted vs enabled.** Both report 135 definitions. Without the
  option there are 0 rule 2 and 0 rule 3 call facts. With it there are 23 rule
  2 and 6 rule 3 facts out of 134 calls.
- **Outgoing.** `rule3AliasFinalParam -> Library.kt:value` (line 4) in each
  compilation, on that compilation's `Library.kt`.
- **Same-file member edits of `compilation_a/.../Library.kt`.** Each sync
  analyzed 3 units and invalidated 2:
  - a body edit of `Token.value` keeps all 6 facts;
  - adding `fun value(n: Int)` turns A's call into `unresolved: more than one
    member of the Kotlin receiver class uses this name` while B keeps its fact;
  - `open class Token` gives the ordinary-final-class reason in A only;
  - each restore brings back 6 facts.
- All six states matched the fresh process, and every process exited 0 with
  no trailing stdout.

### Verification

- `./scripts/check-zig-version.sh`: Zig 0.17.1 matches.
- `zig fmt --check build.zig src tests`: clean.
- `zig build test test-mcp preview-gate --cache-dir <empty-cache> -j5
  --summary all`: exit 0, 41/41 steps, 516/518 tests passed. The 2 skips are
  the expected Debug external-scale and repository-only dogfood cases.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps.

### Residual scope and risk

- **Conservative outcomes.** These remain unresolved although the compiler
  selects the written member:
  - a second call on any parameter after the first;
  - a call after any other call, or after any read of a parameter;
  - a call in a function with a default parameter value;
  - a call inside a lambda or local function. Such a call keeps ADR 017's
    navigation reason, because nested walks carry no rule 3 context.
- **Unchanged neighbor.** `receiverCallQueries` asks nothing for a unit that
  `analyze` rejects for a context clause. The older type and call collectors
  were not changed for that case and were not re-examined here.
- **Not started:** Stage 5.

### Independent Stage 4 Review Of `c75b2a8`, 2026-12-05

**Stage 4 acceptance is blocked.** The independent compiler and MCP checks
support the rule 3 facts and the tested refinement boundaries. The review
found an indexing regression on the default configuration. Fix-cycle
count is zero.

- **P2, confirmed, open. Building the same-file method index introduces
  quadratic work even when closed Kotlin roots are disabled.**
  [`analyze`](../../src/frontends/kotlin.zig#L1659) constructs a method index
  for every Kotlin unit. [`analyzeScope`](../../src/frontends/kotlin.zig#L1744)
  enters every method of every covered owner before it checks
  `context.scoped`. [`MethodIndex.add`](../../src/frontends/kotlin.zig#L1355)
  scans all earlier entries on each call, including entries for different
  owners. With `n` distinct owner and method pairs, construction performs
  `n(n-1)/2` pair checks. The unscoped frontend never reads this index.
  The regression was introduced by `c75b2a8`.

  A standalone Kotlin file declares `package app` and classes
  `C0000`, `C0001`, and so on. Each class has 100 zero-parameter methods
  `m000` through `m099` returning literal integers 0 through 99. Both
  ReleaseSafe servers run `semidx-mcp --root <temp-root>` with empty stdin
  and no closed-root option. Measured child user CPU is from two fresh
  launches per size in seconds on macOS arm64. The baseline is
  `6658a4f`, whose code matches the pre-Stage 4 README-only revision
  `b338d28`.

  | Methods in one file | Stage 3 user CPU seconds | Stage 4 user CPU seconds |
  | ---: | ---: | ---: |
  | 3,000 | 0.203–0.205 | 0.229–0.234 |
  | 12,000 | 0.806–0.816 | 1.251–1.252 |
  | 24,000 | 1.606–1.628 | 3.232–3.292 |

  At 24,000 methods the file is 601,693 bytes. Both versions publish one
  current unit, 24,240 definitions, and 48,483 current facts without
  diagnostics. In a warm process after an unchanged sync, edit the first
  method's body value from 0 to 1000 and restore it. Each sync analyzes one
  unit and invalidates zero readers. Wall times were 1.408–1.530 s before
  Stage 4 and 2.834–3.919 s on the reviewed revision. The timings describe
  the probe. The pair count follows directly from the indexing loop.

  Build the lookup only where a scoped same-file answer can need it and
  index by owner and member so construction does not scan earlier owners
  or members. Keep collision withholding and the same-file positive case.
  For verification, exercise a large default-mode source and a scoped
  same-file target with a deterministic bound on index work.

- **P3, confirmed, fixed here. The mutation summary did not reflect the
  final commit's registration check.** In an isolated `c75b2a8` archive,
  removing only the resolver's call to `noteMemberReader` fails the focused
  frontend test `Kotlin closed-root bookkeeping that fails at any allocation
  leaks nothing`. The [direct check](../../src/frontends/root.zig#L5987)
  reports `expected 1, found 0` for `Mine.ping`. The unmodified test passed
  with the same `zig test --test-filter` and build module inputs. The
  progress log now distinguishes the initial mutation observation from
  the check present in `c75b2a8`.

**Independent semantic checks.** With `kotlinc-jvm 2.4.21` and
`javap -c -p -s`, a cross-file receiver selects `app/Token.ping` and
a same-file receiver selects `app/Local.ping`. A scoped ReleaseSafe
server reports both exact targets. An unnecessarily safe call on a
non-null parameter, a locally shadowed receiver, and a call following a
branch that invokes a helper stay unresolved. A clean branch preserves
its call fact. Adding and removing a provider overload withdraws and
restores only the affected `Token` facts. All three states agree with a
fresh server by target path and name or designator, resolution, evidence
range, and freshness.

The conservative receiver and prefix exclusions fit the Stage 4 scope.
The owner/member hint is wired as ADR 023 requires. Provider-unit
dependencies also wake the tested external readers.

**Verification.** The Zig and Kotlin version guards confirmed 0.17.1 and
2.4.21. `zig fmt --check build.zig src tests` passed. The parser-free
`zig build test-core -Dgrammars-dir=/nonexistent
-Dtree-sitter-prefix=/nonexistent --cache-dir <core-cache> --summary all`
passed 115 of 116 cases. The full
`zig build test test-mcp preview-gate --cache-dir <full-cache>
-Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
exited 0 with 41 steps and 516 of 518 cases passed. Both commands used empty
local caches. The full lane skipped the Debug external-scale case and
repository-only dogfood in the ordinary MCP artifact. All three preview
profiles and 32 one-shot plus 32 sticky recovery points passed.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | The exact compiler-confirmed targets and the safe, shadowed and branch prefix refusals agree. |
| Supported coverage | 2 | Same-file and cross-file candidates both produce the intended declaration edges. The 24 labeled rule 3 queries pass in the full lane. |
| Incremental equivalence | 2 | Overload addition and removal agree with independent fresh servers. The broader member, class, parse and root edit-history tests pass. |
| Failure handling | 2 | Scoped Kotlin allocation and refresh recovery tests and the repository-copy recovery gate pass. |
| Fix criteria | N/A | This is the initial implementation review of Stage 4. |

**Decision: Stage 4 blocked on P2.** Repeat the opt-out scale and scoped
same-file controls after correction. Stage 5 remains pending.

### Stage 4 fix cycle 1, 2026-12-05

Fix for the open P2 of the independent review of `c75b2a8`, on top of
`1c6d023`. Fix cycle count: 1. Toolchain: Zig 0.17.1.

- **P2: fixed.** The same-file method index is built only when a call can
  read it, and it is keyed by owner and member.
  - **Change.**
    - `kotlin.MethodIndex` is a hash map keyed by owner and member. `add`
      performs one insertion per method and maps a name that a second
      method of the same owner reuses to null. `find` is one lookup.
    - The new `MethodIndex.enabled` flag is false by default; when it is
      false, `add` enters nothing. `analyze` sets it from the new
      `Context.hasLocalReceiverAnswer`, which holds only for a scoped
      context where some rule 3 answer names a member of a class the unit
      declares. Default indexing and a closed-root unit whose answers all
      name other units never fill the index.
    - Collision withholding and the same-file positive case are unchanged.
  - **Tests.** The new `kotlin.zig` test "the Kotlin method index is built
    only for a same-file answer and costs one entry per method" covers:
    - the gating predicate: false for the empty context, a scoped context
      with only external answers, and an unscoped context with a local
      answer; true for a scoped context with a local answer;
    - a disabled index after 24,000 additions: count 0, capacity 0;
    - an enabled index after the same additions, 240 owners by 100
      members: exactly 24,000 entries, correct indices across owners, no
      match for an absent owner or a split of `owner`/`member` bytes, and a
      same-owner repeat that clears only that name.
  - **Mutation.** Disabling the index unconditionally fails the rule 3
    unit test and the vertical slice test "Kotlin calls on typed parameters
    match a fresh index across member, class, closure and root edits", both
    on the same-file `Local.ping` target.
  - **Scale probe** (the review's shape: `package app`, classes
    `C0000`, ... with 100 methods `m000(): Int` each; the 24,000-method file is
    601,453 bytes). The ReleaseSafe `semidx-mcp` ran with empty stdin.
    Each cell is the child user CPU of two fresh launches, in seconds, on
    one macOS arm64 machine.

    | Probe | `6658a4f` | `c75b2a8` | fix |
    | --- | ---: | ---: | ---: |
    | default, 3,000 methods | 0.149 | — | 0.147–0.148 |
    | default, 12,000 methods | 0.589–0.591 | 0.905–0.906 | 0.589–0.591 |
    | default, 24,000 methods | 1.185–1.189 | 2.427–2.428 | 1.179–1.185 |
    | closed root, same-file answer, 12,000 methods | 1.495 | 1.807–1.809 | 1.504–1.505 |
    | closed root, same-file answer, 24,000 methods | 4.551–4.559 | 5.801–5.802 | 4.585–4.589 |

    The closed-root probe appends `fun use(c: C0000): Int = c.m000()` to
    the file in root `a`, so the unit has a local answer and the index is
    built. With the index built, the fix's cost matches the pre-Stage 4
    baseline, which has no rule 3 at all.
- **Residual, not changed.** Scoped indexing of this file grows faster
  than linearly already at `6658a4f`: 1.50 s for 12,000 methods and 4.56 s
  for 24,000. This fix did not investigate the cause. `Context` answer
  lookups and the collect-mode query deduplication remain linear scans per
  call, as in Stages 2 and 3; they are scoped-only.
- **Verification:**
  - `./scripts/check-zig-version.sh`: 0.17.1. `zig fmt --check build.zig src
    tests`: clean.
  - `zig build test test-mcp preview-gate --cache-dir <empty> -j5 --summary
    all`: exit 0, 41/41 steps, 517/519 tests passed with 2 expected skips.
  - `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6
    steps.
- **Status:** awaiting an independent review of fix cycle 1. Stage 5 is not
  started.

### Independent Review Of Stage 4 Fix Cycle 1, 2026-12-05

Reviewed `7402ea7` against `c75b2a8` and the Stage 3 baseline `6658a4f`.

- **P2: fixed.** `analyze` [enables the index](../../src/frontends/kotlin.zig#L1682)
  only when a scoped rule 3 answer is local. Insertion into the
  [owner/member map](../../src/frontends/kotlin.zig#L1364) replaces the
  previous scan over all earlier entries. Equal owner/member pairs withhold
  the target on the second entry. External answers still go directly to
  their resolved entity. The Stage 4 P3 documentation correction was
  completed in `1c6d023`.

**Independent scale reproduction.** Two fresh ReleaseSafe processes per
configuration on macOS arm64, interleaved by revision, with the original
100-method-per-class shape. The scoped file adds `fun use(c: C0000): Int =
c.m000()`. Each process indexed one source unit and exited 0 with empty
stdout. Values are child user CPU seconds.

| Probe | `6658a4f` | `c75b2a8` | `7402ea7` |
| --- | ---: | ---: | ---: |
| Default, 12,000 methods | 0.801–0.814 | 1.247–1.250 | 0.798–0.800 |
| Default, 24,000 methods | 1.596–1.603 | 3.028–3.387 | 1.430–1.605 |
| Closed root, same-file answer, 24,000 methods | 5.365–5.730 | 5.845–7.181 | 4.563–5.535 |

The original warm-sync reproduction at 24,000 methods also returned to
baseline. Editing one method body and restoring it took 1.332 and 1.346 s
on `6658a4f`, 2.620 and 2.630 s on `c75b2a8`, and 1.330 and 1.319 s on
`7402ea7` (wall time). Each edit reported `analyzed: 1, invalidated: 0`.

**Independent ReleaseSafe MCP check.** Same-file `Local.ping` and
`Other.ping` and cross-file `Far.ping` each resolved to the expected owner
and file. Adding a `Local.ping(Int)` overload withdrew only the `Local`
fact and reported the member-name ambiguity. Removing both same-file call
sites preserved `Far.ping` in the external-only state. Restoring the
initial file recovered both local facts. Both Stage 4 binaries agreed in
all four states. After each sync, the long-lived and fresh servers agreed
by owner, file, resolution or unresolved reason, evidence range, and
freshness.

**Verification.** Zig 0.17.1, `zig fmt --check build.zig src tests`, and
the parser-free `zig build test-core -Dgrammars-dir=/nonexistent
-Dtree-sitter-prefix=/nonexistent --cache-dir <core-cache> --summary all`
passed. The last command used an empty local cache and passed 115 of 116
tests with one expected skip. In a temporary archive, the targeted
`zig test --test-filter 'review same-file Kotlin method map survives allocation failures'`
injected failure at each allocation in `kotlin.analyze` with a local rule
3 answer and a test-owned batch. The success case emitted the expected
call. Every injected failure unwound cleanly.

`zig build test test-mcp preview-gate --cache-dir <full-cache>
-Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
exited 0 with an empty local cache and 41 of 41 steps. It passed 517 of
519 tests, with the expected Debug external-scale and ordinary MCP
repository-only skips. The `fixture`, `sync-trust`, and `repository-copy`
preview profiles passed.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | The scoped MCP check found the exact declaration for each same-name owner and reported the overload boundary as unresolved. |
| Supported coverage | 2 | Same-file, mixed and external-only cases retained their exact targets. The method index test checks zero capacity without a local answer and 24,000 distinct pairs when enabled. |
| Incremental equivalence | 2 | The overload, external-only and restore edits agreed with fresh servers. Each warm scale edit reanalyzed only the changed unit. |
| Failure handling | 2 | The isolated `kotlin.analyze` allocation sweep ran with the local map enabled and detected no leaks. |
| Root cause | 2 | The default analysis allocated an unused index and scanned all prior entries on insertion. The gate skips those allocations and the keyed map removes the scan. |
| Before and after | 2 | Both original default scale and warm-sync probes reproduced on `c75b2a8` and returned to Stage 3 cost on `7402ea7`. |
| Neighboring counterexample | 2 | Ambiguity in one owner spared the same-name method in the other. The external-only case passed with an empty local index. |
| Positive control | 2 | Scoped analysis of the large fixture stayed at baseline cost and the small live case retained the exact same-file facts. |

**Decision: Stage 4 accepted at `7402ea7` after one fix cycle.** P2 is
closed. The pre-existing closed-root scaling issue remains recorded in
the fix log. Stage 5 corpus comparison is next.

## Stage 5: Corpus Comparison And Closure, 2026-12-06

Status: completed. Base `539c232`.

### Rule 3 evidence corpus and impact questions, recorded before replay

**Operator decision, 2026-12-06.** Keep the pinned corpora at their
revisions and re-run their labeled queries with one fresh `semidx-mcp` built
with Zig 0.17.1. Keep earlier results as the historical baseline and record
any delta with its run conditions; a version difference alone does not
establish a cause. Add one real Kotlin/JVM compilation inside the ADR 023
build-input contract that contains rule 3 call shapes, pin it, and record the
impact questions before replay. `gameboy-lib` and `kotlin-simple-json` have 0
rule 3 call shapes, so the rule 3 gap rate on them stays unmeasured. `ktlint`
remains a default-mode compatibility check.

**Screening.** A `gh search repos` sweep restricted to Kotlin, at least 3
stars and at most 3 MB, over 30 topic queries (interpreters, puzzles, games,
simulations, algorithms, katas and others) gave 592 repositories after
excluding Android, Compose, multiplatform, Spring and Ktor names. Each was
cloned at depth 1. A build-file screen rejected compiler plugins, Java
sources and main dependencies other than the Kotlin stdlib or reflect, and
`semidx-mcp` ran with `--kotlin-closed-root src/main/kotlin` (`src` for a
flat layout without `src/test` or `src/main`). Results:

- 66 + 19 candidates were clean and closed, 131 + 35 failed the build-file
  screen, 6 + 4 left a pending unit, and 331 had no Kotlin source root.
- Only one rule 3 fact appeared, in a Kotlin/Wasm multiplatform project
  outside the contract. Every clean candidate that reached a rule 3 call
  shape left it unresolved, almost always with "the Kotlin parameter
  receiver may be refined or read before this call".
- Selected: `LeoBrasileo/HOPPL-Interpreter`, the candidate with the most
  rule 3 call shapes (16 refinement refusals, 2 receiver-shape refusals) on
  receivers of its own classes. The runner-up, `alluhemanth/chess-core`
  (MIT, 13 shapes), passes its receivers through a class annotated
  `@Suppress`, which ADR 023 excludes as a provider.

**Pin and audit.** `https://github.com/LeoBrasileo/HOPPL-Interpreter` at
`b161aa7807bafb870c4523fea1c7823da40955d5`, an interpreter for a Lisp-like
probabilistic language. The repository has no license file; no third-party
file was added to this workspace. Closed root `src/main/kotlin`: 11 `.kt`
files and 0 `.java` files in packages under `hoppl`. `build.gradle.kts`
applies `kotlin("jvm") 2.0.21` and `application` and declares only
`testImplementation(kotlin("test"))`. The main sources import only the
stdlib and `java.util`. The evidence compilation is
`kotlinc-jvm -no-reflect -d <out> @<the 11 main files>`; with
`kotlinc-jvm 2.4.21` it exits 0 with no warning and writes 53 classes.

**Impact questions.** Each asks whether the caller reaches the callee, on
an index started with `--kotlin-closed-root src/main/kotlin` and
synchronized. Paths are relative to `src/main/kotlin/hoppl/`. "Any" means no
hop bound. The questions were chosen from the source before any
`semidx_call_path` call; the expected static route is checked with the
compiler afterwards.

| ID | Caller | Callee | Hop bound |
| --- | --- | --- | --- |
| H01 | `interpreter/Interpreter.kt` `resume(m: M)` | `interpreter/Machine.kt` `M.popC` | 1 |
| H02 | `interpreter/Interpreter.kt` `resume(m: M)` | `M.peekV` | 1 |
| H03 | `interpreter/Interpreter.kt` `stepLet(m: M, f: LetK)` | `M.popV` | 1 |
| H04 | `interpreter/Interpreter.kt` `stepCall(m: M, f: CallK)` | `M.popV` | 1 |
| H05 | `interpreter/Interpreter.kt` `send(m: M, value: HVal)` | `M.pushV` | 1 |
| H06 | `controllers/SMC.kt` `advance(m: M)` | `M.popC` | any |
| H07 | `controllers/Runner.kt` `run(m: M, x0, cache)` | `M.peekV` | any |
| H08 | `Main.kt` `main(args)` | `interpreter/Interpreter.kt` `initialMachine` | 1 |
| H09 | `controllers/LW.kt` `likelihoodWeighting(m: M)` | `interpreter/Interpreter.kt` `resume` | any |
| H10 | `controllers/SMC.kt` `runSMC(program, rngs, n)` | `controllers/SMC.kt` `advance` | 1 |

### Run conditions

Every Stage 5 number below comes from one ReleaseSafe `semidx-mcp` built with
Zig 0.17.1 from `5f068b0`, whose `src/` and `build.zig` equal the accepted
`7402ea7`. Each run is a fresh process over stdio on macOS arm64. It
synchronizes once, pages `semidx_find_definitions` over every current Kotlin
definition, and pages each definition's outgoing `semidx_references` with
`detail: "full"`. Claims are counted once by assertion id, and a fact is
assigned to a rule by its resolution method. The corpora are clean
checkouts at their recorded revisions, outside this workspace.

### Corpus comparison

"Off" omits the option and "on" passes the listed roots. Units are
total/current/pending. Fact and unresolved totals are `semidx_health`
current assertions, existence and containment included. The last two
columns count CALLS and REFERENCES claims of Kotlin definitions.

| Corpus and revision | Mode | Units | Definitions | Facts / unresolved | Facts by rule | Unresolved by rule |
| --- | --- | --- | ---: | --- | --- | --- |
| fixture `kotlin-cross-file` (`compilation_a`, `compilation_b`) | off | 12/12/0 | 135 | 295 / 134 | none | ADR 017: 134 calls |
| | on | 12/12/0 | 135 | 500 / 221 | rule 1: 48, rule 2: 23, rule 3: 6 | rule 1: 116 refs; top-level calls: 89; rule 3: 15; methods: 1 |
| `gameboy-lib` `902ff72` (`gameboy-lib/src/main/kotlin`) | off | 183/183/0 | 698 | 1,766 / 1,249 | ADR 017: 3 | ADR 017: 1,249 calls |
| | on | 183/183/0 | 698 | 2,239 / 1,560 | rule 1: 15, ADR 017: 3 | rule 1: 311 refs; ADR 017: 1,249 calls |
| `kotlin-simple-json` `bc25b45` (`src/main/kotlin`) | off | 35/35/0 | 50 | 171 / 166 | none | ADR 017: 166 calls |
| | on | 35/35/0 | 50 | 201 / 175 | rule 2: 7 | rule 1: 16 refs; top-level calls: 158; methods: 1 |
| `HOPPL-Interpreter` `b161aa7` (`src/main/kotlin`) | off | 16/16/0 | 286 | 605 / 1,107 | none | ADR 017: 1,107 calls |
| | on | 16/16/0 | 286 | 793 / 1,240 | rule 1: 41 | rule 1: 133 refs; top-level calls: 331; rule 3: 18; methods: 758 |
| `ktlint` `a6d2533` | off | 417/395/22 | 2,094 | 5,023 / 10,099 | none | ADR 017: 10,099 calls |
| `kotlinx.coroutines` 1.10.2 common sources `5f89004` | off | 111/109/2 | 916 | 2,055 / 1,793 | none | ADR 017: 1,793 calls |

- **Same scan identity.** Each corpus run in both modes reports the same
  `source_state_id` with the option omitted and enabled, as ADR 023 requires.
- **Fixture.** The fixture grew from 10 to 12 units and from 110 to 135
  definitions after Stage 0, when the rule 1 amendment twins and the
  wildcard and renaming-import controls were added. Without the option a
  top-level function's calls keep "Kotlin call in a top-level function has
  no established member receiver" (104) and ADR 017's navigation reason.
  With it they carry the rule 2 and rule 3 guards; the call count stays
  134.
- **`gameboy-lib`, `kotlin-simple-json`, `ktlint`.** These equal their
  recorded baselines: the same `source_state_id`, unit counts, definitions,
  and health totals as Stage 0 for `ktlint` and `gameboy-lib`, and as Stage 3
  for `kotlin-simple-json`.
- **`kotlinx.coroutines`, delta recorded.** Plan 020's closure run reported
  1,868 unresolved calls; this run reports 1,793 with the same 916
  definitions and 109 current plus 2 failing units. The delta is -75 calls.
  A ReleaseSafe build of `08bb814`, the last revision before Plan 026's
  first code commit, built with that revision's pinned Zig 0.16.0, publishes
  the same `source_state_id` and the identical set of 1,793 call claims and
  916 definitions (compared by source, target, resolution, reason and
  evidence line). So Plan 026 did not change this corpus. The delta arose
  between Plan 020's closure measurement (`df15256`) and `08bb814`. This
  comparison does not establish which commit caused it.

### Labeled query replay

| Corpus | Rule | Eligible positives: correct / incorrect / missed | Fallbacks unresolved or no claim | Parser failures |
| --- | --- | --- | --- | --- |
| fixture, on | rule 1 | 9 / 0 / 0 | 10 of 10 | 0 |
| fixture, on | rule 2 | 8 / 0 / 0 | 11 of 11 | 0 |
| fixture, on | rule 3 | 6 / 0 / 0 | 18 of 18 | 0 |
| fixture, off | all | 0 / 0 / 23 (no claim for rule 1, ADR 017 reasons for calls) | 39 of 39 | 0 |
| `gameboy-lib` G01–G17, on | rule 1 | 15 / 0 / 0 | G14, G15 unresolved; G16, G17 no claim | 0 |
| `kotlin-simple-json` K01–K15, on | rule 2 | 7 / 0 / 0 | K08 unresolved (value parameters); K09–K15 unresolved (inside a lambda) | 0 |
| `ktlint` Q01–Q19, off | all | not eligible | 5 unresolved and 14 absent, each as at Stage 0 | 22 pending units, as at Stage 0 |

- A fixture label counts as correct when the fact targets on its source line
  match the expected target set. Multiple occurrences can name the same
  target, for example in both a parameter and a return type. The fixture
  queries add the rule 1 amendment and import controls (62 in all).
- The only facts each real corpus gains are the labeled ones: 15 in
  `gameboy-lib` and 7 in `kotlin-simple-json`.
- `HOPPL-Interpreter`'s 41 rule 1 facts were checked against `javap -s -p`:
  each target's internal name appears in the descriptor of the source
  callable's name in its class (41 of 41). The check matches by name, so an
  overload could hide a mismatch; the corpus declares none on these
  callables.

### Impact question replay

All 16 `HOPPL-Interpreter` units were current at the replay, and the closed
root parsed completely. Each question used ids from one
`semidx_find_definitions` snapshot. Every answer was a completed
`no_path`: no candidate budget was reached (3 to 21 candidates inspected
out of 100,000) and no analysis was unavailable. `javap -c -p -l` on the
evidence compilation confirms each route below: every call is an
`invokevirtual` or `invokestatic` of the named declaration, at the source
line given. Calls inside `repeat` and `map` appear in the caller because
those functions are inline.

| ID | Compiler-confirmed route | First missing call | semidx reason | Further blockers on the route |
| --- | --- | --- | --- | --- |
| H01 | `resume` → `M.popC` | `Interpreter.kt:54` `m.popC()` | parameter receiver may be refined or read | none |
| H02 | `resume` → `M.peekV` | `Interpreter.kt:71` `m.peekV()` | parameter receiver may be refined or read | the call is also an argument of `StepResult.Done(...)` |
| H03 | `stepLet` → `M.popV` | `Interpreter.kt:132` `m.popV()` | parameter receiver may be refined or read | the call is also an argument of `to` |
| H04 | `stepCall` → `M.popV` | `Interpreter.kt:144` `m.popV()` in `repeat(f.n) { … }` | navigation in a lambda has an unestablished receiver | the second site, line 146, follows calls and parameter reads |
| H05 | `send` → `M.pushV` | `Interpreter.kt:74` `m.pushV(value)` | call passes value arguments | none |
| H06 | `advance` → `resume` → `M.popC` | `SMC.kt:13` `resume(m)` | call passes value arguments | H01 |
| H07 | `run` → `resume` → `M.peekV` | `Runner.kt:16` `resume(m)` | call passes value arguments | H02 |
| H08 | `main` → `initialMachine` | `Main.kt:18` `initialMachine(program)` (compiled as `initialMachine$default`) | call passes value arguments | the callee declares a default parameter value |
| H09 | `likelihoodWeighting` → `run` → `resume` | `LW.kt:19` `run(m)` (compiled as `run$default`) | call passes value arguments | `Runner.kt:16` `resume(m)`, value arguments |
| H10 | `runSMC(program, rngs, n)` → `advance` | `SMC.kt:41` `advance(it)` in `map { … }` | call is inside a lambda | value argument |

- **Rule 3 cases of the first missing call** (10 questions checked, none
  with an unverified target): a parameter read before the call, 3 (H01 and
  H02 read `m.C` in the `while` condition at line 53, H03 reads the other
  parameter `f` at line 131); a nested lambda, 1 (H04); a second call on the
  same parameter, an earlier unrelated call, and a default parameter value,
  0. The other 6 first missing calls pass value arguments, which no rule
  covers.
- **Receiver shape probe.** A scratch copy of the root with one added file,
  `fun probePopC(m: M): Frame = m.popC()` and the same for `peekV` and
  `popV`, compiles to `invokevirtual hoppl/interpreter/M.popC` and so on,
  and semidx records three rule 3 facts on `Machine.kt` lines 57, 66 and 63.
  The probe confirms that `M` and these members are eligible as targets in
  a clean caller. H01 and H02 also have a prior call in the loop condition.
  H04 is independently blocked by the lambda boundary. Nothing from the
  probe was kept.
- **Screening observation, outside the question set.** In
  `alluhemanth/chess-core`, `println("\n${game.getBoard()}")` evaluates
  `game.getBoard()` before `println`, but the flow walk records the outer
  call first and so leaves the inner one unresolved. This adds a sixth case,
  a call nested in another call's arguments, which H02 and H03 also
  contain after their first blocker.
- **Prioritization.** A second call on the same parameter blocked none of
  the 10 questions, so Follow-up 024 does not move it first. Its order now
  follows the observed gaps: reads that cannot refine a parameter, argument
  applicability, inline lambdas, and calls nested in arguments.

### Documentation closure

- `docs/spec/capability_matrix.md`: the Kotlin section names ADR 023, adds
  a "Closed JVM roots (opt-in facts)" row, the closed-root unresolved
  reasons, the remaining false negatives, and an evidence row.
- `SPEC.md`: an implemented-slice row for ADR 023 and Plan 026.
- `docs/mcp/local_preview.md`: the `--kotlin-closed-root` launch option,
  its validation and exit status, and the note that `source_state_id` does
  not identify analysis options.
- ADR 017 links ADR 023 as its opt-in successor.
- Follow-up 024 and its index row record the narrowed scope and the
  priority order above. The follow-up stays open.
- `MEMORY.md`: the Plan 026 status and one Kotlin known-gap line.
- Drift check: the constitution, `CORE.md` and `CONFORMANCE.md` need no
  change. No new relationship kind, contract, persistence or runtime
  dependency was added, and the existing `REFERENCES` and `CALLS` meanings
  hold. `GLOSSARY.md` needs no new term: "closed root" is defined by
  ADR 023.

### Verification

No source, test or build file changed in Stage 5.

- `./scripts/check-zig-version.sh`: 0.17.1. `zig fmt --check build.zig src
  tests`: clean.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps.
- `zig build test test-mcp preview-gate --cache-dir <empty> -j5 --summary
  all`: exit 0, 41/41 steps, 517/519 tests passed with the 2 expected skips;
  48 preview-gate hard passes; dogfood recovery over 130 units with 32
  one-shot and 32 sticky failure points.
- `./scripts/check-plan-status.sh`: no drift. `./scripts/check-register-status.sh`:
  no drift.

### Independent Stage 5 Closure Review, 2026-12-06

Reviewed the pre-registered questions at `1161593` and their replay and
documentation at `c1e3ce9`. The runtime and build files equal those reviewed
at `7402ea7`.

- **P3, fixed in closure.** The scratch receiver probe confirmed declaration
  eligibility. It did not establish that relaxing the read guard alone would
  restore each real route. The H01 and H02 prefixes also call `isNotEmpty`,
  and the first H04 call is inside a lambda. The log and Follow-up 024 now
  retain those boundaries. Seven invalid launch configurations reproduced
  exit 1 with a specific error on stderr. A paired run reproduced equal scan
  identities, so the preview reference says the graphs can differ with the
  same scan identity.
- **Fixture replay.** ReleaseSafe `semidx-mcp` independently matched all 62
  labels with closed roots, including all 23 expected target sets and 39
  unresolved cases. Without the option the same 62 labels yielded 43
  unresolved calls and 19 signature type occurrences without a claim. Both
  runs indexed 12 current units with the same `source_state_id`.
- **External replay.** A clean checkout of `b161aa7` contained 11 source
  files in the closed root and five test files outside it. Compiling the
  11 files with `kotlinc-jvm 2.4.21 -no-reflect` succeeded. The bytecode and
  line tables confirmed all 10 routes, including the Kotlin default-argument
  wrappers. The live replay reproduced all 10 `no_path` answers with 3 to
  21 candidates inspected and the recorded refusals at the first missing
  sites. Paging the full graph found 41 reference facts and zero call facts
  with the option enabled, and zero of either family with it omitted. The
  scan identity matched across modes. The external revision stays a
  reference in the evidence. The Stage 5 commits contain no corpus files.
- **Checks.** Zig 0.17.1, formatting, the parser-free `test-core` lane, and
  `zig build test test-mcp preview-gate -Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
  passed. The latter reported 41 of 41 steps, 10 tests executed, and reused
  cached results for the unchanged lanes. This review relies on the recorded
  fresh-cache Stage 5 run for the 517/519 count and on its replay for the
  other pinned corpora and the historical `kotlinx.coroutines` comparison.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | The independent fixture labels match exact declaration targets and reject the negative twins. The external bytecode and graph replays confirm the documented misses. |
| Supported coverage | 2 | The fixture proves all three specified fact families. Real replays cover rules 1 and 2 and expose a rule 3 coverage limit for the selected inputs. |
| Incremental equivalence | 2 | The accepted Stage 2–4 edit-history proofs still apply to the unchanged runtime. The test and preview gates pass on the closure revision. |
| Failure handling | 2 | Invalid closed-root launch options exit 1, and the preview gate passes refresh recovery. The reported no-path results complete within budget. |

**Decision: Stage 5 accepted at `c1e3ce9` with the documentation clarification
in this closure commit. Plan 026 is complete.** Stage 5 needed no implementation
fix cycle. Stage 4 closed after one. Real-project applicability remains limited
by the reported sample. Keep the candidate expansions in Follow-up 024.
