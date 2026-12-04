---
title: "Kotlin cross-file symbols within explicit JVM roots progress"
doc_type: "progress_log"
lifecycle: "active"
status: "blocked"
agent_action: "reference_for_context"
updated: "2026-12-03"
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

### Separate Corpus Baselines & Open Corpus Note

- **Retained Plan 020 multiplatform baseline (`kotlinx.coroutines` 1.10.2,
  111 common files under `kotlinx-coroutines-core/common/src`):** 109 current +
  2 parse failures (`Channel.kt`, `Semaphore.kt`), 916 definitions, 1,868
  unresolved calls, 0 call facts
  ([Plan 020 log](020_minimal_kotlin_frontend_progress.md#computed-call-fix-2026-12-01)).
  Retained separately because common multiplatform sources do not satisfy
  ADR 023's source-only JVM closed-root assumptions.
- **External pinned JVM corpus:** No external pure-JVM Kotlin repository is
  checked out locally in this offline environment. The self-contained
  two-compilation `fixtures/kotlin-cross-file/` suite and its 48 labeled queries
  supply the reproducible Stage 0 JVM baseline. If an additional external
  pinned JVM repository is desired for Stage 5 comparison, operator approval of
  the external repo/revision can be recorded before Stage 5.

### Stage 0 Verification & Handoff

- Compiler oracle: both `compilation_a` and `compilation_b` compiled with
  `kotlinc-jvm 2.4.21`, executed via `java -cp`, and inspected with `javap -c -p`.
- Live MCP baseline: `zig-out/bin/semidx-mcp --root fixtures/kotlin-cross-file`
  served `semidx_sync`, `semidx_health`, `semidx_find_definitions`,
  `semidx_context`, and `semidx_references` over all 48 queries and exited 0.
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
