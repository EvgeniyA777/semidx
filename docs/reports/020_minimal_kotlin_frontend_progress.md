---
title: "Minimal Kotlin frontend progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-03"
---

# 020: Minimal Kotlin Frontend Progress

## Pre-implementation review, 2026-11-29

Reviewed [Plan 020](../plans/020_minimal_kotlin_frontend.md) and proposed [ADR 017](../adr/017_add_minimal_kotlin_frontend.md) at `12264dc`. The three findings below were open at that revision. The ADR and plan changes in `b3f0fe8` address them; Stage 1 verification remains pending. Compiler probes used kotlinc-jvm 2.2.21.

- **P1, Rule A (Stage 2).** A private class with `pick(Int)` calls `this.pick("x")`. A second file declares `fun Any.pick(x: String)`. Kotlin selected that extension. Positional arity alone would publish the wrong target. Require evidence of member applicability or leave the call unresolved.
- **P1, Rule B (Stage 2).** With a non-generic member `ping()`, `this.ping<String>()` selected the generic extension. With a member annotated `@Deprecated("compat", level = DeprecationLevel.HIDDEN)`, `this.hidden()` selected an extension on Any. Add both two-file negative cases and narrow the rule to demonstrably visible, applicable members.
- **P1, identity (Stage 1).** Both `f(x: Int)` and `f(vararg x: Int)` compile and are independently callable. The proposed key gives both `f(Int)`. Encode vararg in the signature and verify distinct identities survive an independent body edit.

## ADR and plan revision, 2026-11-29

ADR 017 and Plan 020 were revised for the findings above and for an independent review of the same revision. Stage 1 has not started, and the plan stays blocked until the operator accepts the revised ADR.

- **P1, Rule A: addressed.** Rule A was removed. Every call with a value argument stays unresolved whatever the type's visibility, and the `this.pick("x")` shape is a required negative test.
- **P1, Rule B: addressed.** The rule now also requires no type arguments, and a member with no type parameters, no annotations (an aliased import defeats name matching), no `context(...)` clause, and no `suspend`. It also rules out `data` types. Both counterexamples are named negative tests.
- **P1, identity: addressed.** The signature carries `vararg`, and two same-signature callables in one container produce one collision diagnostic and no definition.
- **Independent review, object expressions: addressed.** Calls inside `object : I { ... }` were walked, and the object's own members shadow the enclosing type's. Object expressions are now reported and not walked.
- **Independent review, `build` exclusion: addressed.** Stage 3 first counts the source units the exclusion would hide in each locally available external corpus, and stops for an operator decision if any count is nonzero.
- **Independent review, sequencing: addressed.** Plan 020 runs before Plan 021, which edits the same files.
- **Compiler check at revision time.** The subsequent acceptance run below records the required compiler evidence (commit `82a1bde`).

## Compiler acceptance run, 2026-11-29

This is the run required by ADR 017 "Required before acceptance". The operator installed Kotlin through Homebrew, and the run used kotlinc-jvm 2.4.21 (JRE 25.0.4.1). Programs were compiled with `kotlinc <files> -include-runtime -d <jar>` and run with `java -cp`. Sources were kept in the session scratchpad and are not committed. Each case was a same-package pair: file A declares `T`, and file B declares the competing callables.

| Case | File B | Printed |
| --- | --- | --- |
| `public`/`private` `class`, `interface`, `object`: `fun m()`, called as `m() + "\|" + this.m()` | `fun m()`, `fun Any.m()`, and `fun T.m()` for public `T` | `member\|member` in all six. For public `T`, kotlinc warned that the extension was shadowed by the member |
| `private class`: `m(x: Int)`, called as `this.m("x")` and `m("y")` | `fun Any.m(x: String)` | `ext-any\|ext-any` |
| `class`: `m(x: Int)`, called as `m("y")` | `fun m(x: String)` | `toplevel` |
| `class`: `fun m()`, called as `this.m<String>()` and `m<String>()` | `fun <X> Any.m()` | `ext-any\|ext-any` |
| `@Deprecated("x", level = HIDDEN) fun m()` | `fun Any.m()` | `ext-any\|ext-any` |
| the same member through `import kotlin.Deprecated as D` | `fun Any.m()` | `member\|member` (hidden level not applied through the alias) |
| `fun <X> m()`, called as `m()` | `fun Any.m()` | compile error: cannot infer type for type parameter `X` |
| `suspend fun m()` called from a non-suspending `run()` | `fun Any.m()` | compile error: can only be called from a coroutine or another suspend function |
| `m()` inside `object : I { fun go() = m() }` where `I.m()` exists | `fun Any.m()` | `I` |
| `f(x: Int)` and `f(vararg x: Int)`, called as `f(1)`, `f(1, 2)`, and `f()` | none | `plain\|vararg\|vararg` |
| `data class T(val a: Int = 0)`, member `fun m()` | `fun Any.m()` | `member\|member` |

Every positive shape selected `T.m`. Every excluded shape the ADR requires went elsewhere or failed to compile. The aliased annotation and `data` stayed on the member. Both remain excluded, because a probe that shows an excluded shape to be safe does not widen the record. ADR 017 now records this run, and its annotation rationale is corrected to match the alias result.

## Second pre-implementation review, 2026-11-29

Reviewed revised [ADR 017](../adr/017_add_minimal_kotlin_frontend.md) and [Plan 020](../plans/020_minimal_kotlin_frontend.md) at `6869477` with kotlinc-jvm 2.4.21 (JRE 25.0.4.1). Two extra probes held on `T.m`:

- calling non-suspend `T.m()` as `this.m()` and `m()` from `suspend fun run()` against another file's `suspend fun T.m()`, `suspend fun Any.m()`, and `suspend fun m()` printed `T-member|T-member` (with kotlinc warning that `suspend fun T.m()` was shadowed by the member);
- calling `this.m()` where `T.m(): Int` and the caller expected `String`, against another file's `fun T.m(): String`, `fun Any.m(): String`, and `fun m(): String`, failed to compile (`return type mismatch: expected 'String', actual 'Int'`) rather than selecting an extension or top-level function.

Two findings remain open and keep Stage 1 blocked before ADR 017 acceptance:

- **P1, local extension or context function (Stage 2).** Inside `class T { fun m(): String = "T"; fun run(o: Other): String { fun Other.helper(): String = this.m() + "|" + m(); return o.helper() } }`, with a second file in the same package declaring `class Other { fun m(): String = "OTHER-MEMBER" }`, kotlinc-jvm 2.4.21 compiled cleanly and printed `OTHER-MEMBER|OTHER-MEMBER`. Under ADR 017 as written, condition 1 excludes only `lambda_literal` and anonymous functions (`fun() { ... }`), not a named local `function_declaration` with an extension receiver (`fun Other.helper()`), and condition 4 checks `context(...)` only on `m` and the enclosing covered method, not on a nested local `fun`. Exclude calls inside any local `function_declaration` with a receiver type or `context(...)` clause (or treat all local `function_declaration` bodies as unresolved like lambdas), and add the two-file `fun Other.helper()` negative test.
- **P2, collided or uncovered `fun m` in `T` (Stage 2).** When two overloaded `fun m(...)` declarations in `T` collide on normalized signature, neither becomes a covered definition. If `T` also declares a zero-parameter `fun m()`, condition 3 ("declares **exactly one** covered method named `m`") still holds even though `T` declares overloads of `m`. Require no other `function_declaration` (covered or uncovered) named `m` in `T`.

Stage 1 has still not started. Revise ADR 017 and Plan 020 for the two findings above, record the `fun Other.helper()` negative probe, pass the Plan Readiness Gate, and obtain operator acceptance of ADR 017 before starting Stage 1.

## Second review revision, 2026-11-29

ADR 017 and Plan 020 were revised for both open findings of the second review.

- **P1, local extension or context function: addressed.** Condition 1 now excludes every local `function_declaration` body, as it does lambdas and anonymous functions, rather than telling receiver and context shapes apart. A rerun with kotlinc-jvm 2.4.21 reproduced the finding: `o.helper()` printed `OTHER-MEMBER|OTHER-MEMBER` for `fun Other.helper() = this.m() + "|" + m()` inside a method of `T`. A plain local `fun helper()` printed `T|T` and is excluded too. Plan 020 Stage 2 adds both as negative tests.
- **P2, collided or uncovered `fun m` in `T`: addressed.** Condition 3 now requires exactly one `function_declaration` named `m` in `T`'s body, counting collided, extension, and uncovered declarations. Stage 2 scans every function name in the type body and adds a collided-overload negative test.

Stage 1 has still not started. Resume after the Plan Readiness Gate passes and the operator accepts ADR 017.

## Corrective review of 7b19131

**P2, open Stage 2 instruction mismatch.** ADR 017 condition 1 excludes the
whole local function declaration, while the Stage 2 walker instructions set
the exclusion flag inside its body. Default argument expressions are outside
that body and already see the local extension receiver. In `T.run(o: Other)`,
the local declaration `fun Other.helper(x: String = this.m() + "|" + m()) = x`
followed by `return o.helper()` printed `OTHER|OTHER` with kotlinc, where
`T.m()` returns `"T"` and another file declares `Other.m()` returning
`"OTHER"`. Apply the exclusion on entry to the declaration and add this
default-expression case to the Stage 2 negatives.

**Addressed, 2026-11-29.** The finding was confirmed. A rerun with kotlinc-jvm 2.4.21 printed `OTHER|OTHER` for `fun Other.helper(x: String = this.m() + "|" + m()) = x` inside `T.run(o: Other)`. Plan 020 Stage 2 and the rationale sentence of ADR 017 condition 1 both still said "body". The changes:
- ADR 017 condition 1 now excludes the whole local function declaration, default argument expressions included. Its evidence and planned checks record the default-argument probe.
- Plan 020 Stage 2 sets the exclusion state on entry to a local `function_declaration`, before its parameters, and lists the default-argument shape among the negative tests and in the verification table.

Stage 1 has still not started. Resume after the Plan Readiness Gate passes and the operator accepts ADR 017.

## Acceptance and readiness, 2026-11-29

The operator authorized Kotlin implementation on 2026-11-29. ADR 017 is
accepted on the recorded compiler evidence. The revised Stage 2 walker covers
the full local declaration, including defaults. The constitution and current
specification retain the existing core kinds, graph authority, freshness, and
preview lifecycle. Plan 020 owns Kotlin coverage and the Stage 3 scan-policy
decision. Plan 021 follows it.

| Guarantee | Risk | Level | Boundary / negative | Evidence |
| --- | --- | --- | --- | --- |
| Local parser and scanner | Missing link or AST drift | Adapter | ABI 14, templates, multiline and unsupported forms | Adapter tests and full lane |
| Definition identity | Overloads merge or edits lose identity | Frontend / index | Vararg pair, duplicate key, edit history | Frontend and index tests |
| Exact single-unit calls | Implicit receiver or overload wins | Frontend / index | Positive twins and excluded shapes | Frontend test matrix and two-file index test |
| Working-copy freshness | Broken parse appears current | Index | Edit then parse failure | Vertical slice test |
| Source discovery | Script or build artifacts appear | Discovery | Gradle-shaped layout and pinned vectors | Discovery and parser-independent core tests |
| Preview plumbing | Kotlin facts fail to surface | Runtime smoke | Kotlin map and references through stdio | Manual run and preview gate |

## Stage 1: Grammar and definitions

Completed. The product grammar setup installed the pinned v1.1.0 checkout.
The adapter loaded ABI 14 with its C scanner and parsed a multiline string
with call interpolation. The adapter also confirmed that a modern
`context(a: Other)` clause produces a parse error with this pin; call
analysis must preserve that failure boundary. The Kotlin frontend emits
unit-local definitions and `DEFINES`, with normalized written parameter
types and distinct scalar and vararg keys. Collided keys are withheld. The
edit sequence preserves definitions across body, parameter-name, and default
changes and records identity loss across type, arity, vararg, and owner
changes.

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  111/112 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 375/377 tests with
  two skips.
- `zig build run -- <temporary>/Main.kt` printed the Kotlin class and
  method with the Stage 1 call-coverage diagnostic.

Stage 2 follows. The configured semidx preview identified the dispatch and
existing integration seam at revision 191. Its language schema predates
Kotlin, so parser internals and Kotlin AST evidence were read directly from
the pinned local checkout.

## Stage 2: Single-unit call evidence

Completed after Stage 1 (`0d8b2a6`). The Kotlin frontend emits one claim per
covered body call and uses the receiver, name, and applicability guards in
ADR 017. The walker sets the nested callable guard before traversing a local
function's default values. Object literals and nested local type bodies
produce diagnostics without contributing calls. Unit, type, and local
bindings are collected before deciding facts. The frontend emits no provider
dependencies.

- **Fixed during implementation review.** A local classifier can shadow a
  method in a bare call. With kotlinc-jvm 2.4.21, `class T { fun m() =
  "member"; fun run(): Any { class m; return m() } }` returned an instance
  of `T$run$m`. The rule now checks local classifier and alias names.
- **Grammar boundary.** Modern context parameters fail parsing at this pin.
  A legacy file-scope clause can appear as a separate `context(...)` call
  node. The frontend reports `analysis_failed` for that shape, preserving
  prior claims as stale. Tests cover caller, target, and file-scope cases.
- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  111/112 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 379/381 tests with
  two skips, including the positive twins and the unresolved-call matrix.

Stage 3 follows. The locally available external Evidence corpus is
`apache/dubbo` at `df9c5e1`. Tracked paths and a working-tree walk found
zero source units under a `build` or `.gradle` segment across all six
indexed languages. The working tree was clean.

## Stage 3: Gradle scan policy

Completed after Stage 2 (`6c66cc6`). The Apache Dubbo count above satisfied
the scan-policy precondition. Default discovery skips `.gradle` and `build`
by directory name across languages, including non-Gradle projects. The
discovery test proves that a Kotlin source unit is ingested, script and output
files are skipped without diagnostics, and a Java file under `build` is also
skipped. The empty and one-unit vectors were recomputed from the unchanged
`semidx-source-state-v1` encoding and pinned with the policy change.

- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  112/113 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 380/382 tests with
  two skips.
- `zig build test-mcp --summary all` passed, 11/11 steps and 85/86 tests
  with one skip.

Stage 4 follows. The ADR register now mirrors the accepted status.

## Stage 4: Gradle-shaped end-to-end proof and review

The vertical-slice test drives the file scan, frontend and published index
over two same-package files. Two zero-argument calls point to
`Main.m`. The argument-bearing `pick` call and the top-level `peer` call
remain unresolved. Editing `Peer.kt` invokes a frontend once, preserves
the peer definition identity, and leaves both facts current. Breaking
`Main.kt` makes both previous call facts stale and reports
`analysis_failed`. Gradle output, cache and script paths are absent.

The matching compiler probe with kotlinc-jvm 2.4.21 and a second-file
`Any.pick(String)` extension printed `3|22` for the same `run` and `top`
calls. The fresh `semidx-mcp` stdio process over the temporary project
answered six requests at revision 3 and exited 0. `semidx_sync` was
idempotent and reported two Kotlin units, `semidx_outline` listed only
`src`, and `semidx_repo_map language=kotlin` listed only the two current
Kotlin units. `semidx_references` reported two `frontend.kotlin` facts
to `Main.m` plus unresolved `pick` for `run`, and unresolved `peer` for
`top`. All six stdout lines were protocol responses.

- **Fixed during closure review.** Two covered classifiers with the same
  name in parseable invalid Kotlin previously produced duplicate type and
  member keys. The frontend now withholds the conflicting types and their
  method scopes. A regression covers an ordinary and backtick-spelled name.
- **Fixed during closure review.** An unresolved bare call now reports
  whether an import or a top-level declaration introduced the competing
  name, with separate tests for those outcomes.
- **Drift control.** The capability matrix owns frontend coverage. SPEC,
  MEMORY, RULES, README, the preview reference and Zig skill links reflect
  the implemented slice. Core admission, conformance families, graph
  authority, persistence, and the preview contract lifecycle are unaffected.
  [Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md)
  records package, applicability and receiver coverage still deferred.

### Closure verification

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  112/113 tests with the non-Debug scale test skipped.
- `zig build test --summary all` passed, 22/22 steps and 382/384 tests.
  The non-Debug scale test and opt-in MCP dogfood test were skipped.
- `zig build test-mcp --summary all` passed, 11/11 steps and 85/86 tests.
  The opt-in dogfood test was skipped in this lane.
- `zig build preview-gate --summary all` passed, 19/19 steps and 7/7 tests.
  All three profiles (repository-copy, fixture, sync-trust) reported six
  available parsers. Recovery exercised 32 one-shot and 32 sticky
  allocation-failure points.
- `zig build`, `./scripts/check-readme-stewardship.sh --all`,
  `./scripts/check-plan-status.sh` and `./scripts/check-register-status.sh`
  passed. `RULES.md` is 171 lines.

Plan 020 is completed. Stages 1–3 were committed as `0d8b2a6`,
`6c66cc6`, and `00cd00b`.

## Post-closure corpus check, 2026-12-01

**P1, confirmed and fixed below.** On `4adfa19`, a computed call inside a covered
function fails graph validation and can prevent a fresh index from starting.
A temporary root containing only this `Main.kt` reproduces it:

```kotlin
fun run(callbacks: List<() -> Unit>) {
    callbacks[0]()
}
```

`kotlinc Main.kt -d repro.jar` compiled the example. Running
`zig-out/bin/semidx-mcp --root <temporary-root>` exited 1 with
`could not index ...: MissingEvidenceText` before `semidx_sync` received a
reply. The frontend's computed callee has an empty designator and also an
empty written evidence value. The graph accepts an empty unresolved
designator, but its validator requires nonempty relationship evidence
(`src/frontends/kotlin.zig` and `src/core/model.zig`). The frontend needs
source text for computed callee evidence while keeping the unresolved name
empty. A regression should drive index publication and check the unresolved
relationship. The current frontend batch test covers the empty designator
without crossing graph validation.

The full `kotlinx-coroutines-core/common/src` tree from
[kotlinx.coroutines 1.10.2](https://github.com/Kotlin/kotlinx.coroutines/releases/tag/1.10.2)
(`5f8900478a8e20c073145b1608fbc71fe3d7378b`) hit the same startup error.
Running `zig-out/bin/semidx-dev <file>` independently for each of the 111
files found 26 with `MissingEvidenceText`. A temporary copy of the other 85
files let MCP report 83 current files, two parse failures (`Channel.kt` and
`Semaphore.kt`), 335 definitions, and 305 recorded calls. All 305 calls were
unresolved. Counts come from paged `semidx_find_definitions` and outgoing
`semidx_references` queries over the current definitions, with calls counted
once by assertion ID. The denominator omits constructs that produced no call
claim and the 26 files excluded from this second run. It describes this
filtered corpus, without estimating overall Kotlin recall or precision.

`zig build test --summary all` on `4adfa19` passed 22/22 steps and 408/410
tests with two skips. The corpus check leaves the Plan 020 stages historical.

### Computed call fix, 2026-12-01

The Kotlin frontend now records the written callee expression as evidence
for computed calls, with the full call text as a fallback when the parser
exposes no named callee node. The unresolved designator remains empty.
The vertical-slice regression scans and publishes a source unit containing
`callbacks[0]()` and `factory()()`, then checks both unresolved relationships,
their empty names and qualifiers, and their source evidence.

- The same one-file MCP root exited 1 with `MissingEvidenceText` before the
  change and exited 0 after `zig build`.
- `zig build test --summary all` passed 22/22 steps and 409/411 tests with
  two skips, including the publication regression.
- The full unfiltered 111-file `kotlinx.coroutines` tree published through
  `semidx-mcp`. The working copy was in sync with 109 current files and
  two pending parser failures (`Channel.kt` and `Semaphore.kt`). Paged MCP
  queries returned 916 definitions and 1,868 unresolved calls, including
  86 computed calls. The unresolved total matched the health report.
  The corpus had zero recorded call facts under the current resolution rule.

## Post-closure implementation review, 2026-12-02

Reviewed the Kotlin frontend at `892ff78` from an exported copy of that
revision, with kotlinc-jvm 2.4.21 and the pinned grammar. The probe sources
are not committed. No code changed, and all five findings are open. The
Plan 020 stages stay historical. Both P1 findings publish false facts, which
constitution §3 forbids.

- **P1, confirmed, open: a smart cast on `this` yields a false fact.** File A
  declares `open class T { private fun m() = "T"; fun bare() = if (this is Sub)
  m() else "n/a" }`, and file B declares `class Sub : T() { fun m() = "Sub" }`.
  `Sub().bare()` printed `Sub`, and so did the `this.m()` form. The frontend
  records both calls as facts targeting `T.m`, and `semidx_references` reports
  them as current facts.
  - With `open fun m(): Any` in `T` and `override fun m(): String` in `Sub`,
    `m().length` compiled inside the cast, and the bytecode calls `Sub.m`. A
    `sealed class` using `when (this) { is Add -> m().length }` also compiled.
  - Searching for a written `this is` is not enough. An extension in file B
    with the contract `returns(true) implies (this@isSub is Sub)` made
    `if (isSub()) m()` print `Sub`.
  - In a final class, `this is I` is a compile error. `this as I` (also in an
    `object`) and a contract still select `I.m`, but that code cannot run
    successfully: the cast throws, and the contract branch was not taken.
  - Smallest fix: admit facts only in final classes and objects, and leave calls
    in `open`, `abstract`, `sealed`, and `interface` types unresolved. Decide
    whether to exclude the remaining final-type shapes too. Either choice needs
    an [ADR 017](../adr/017_add_minimal_kotlin_frontend.md) revision, because
    the record and the frontend tests list `interface` as a positive shape.
- **P1, confirmed, open: `m() { }` yields a false fact.** The grammar parses
  `m() { }` as an outer `call_expression` holding the `annotated_lambda` around
  an inner `call_expression` for `m()`. `resolveCall` checks only the inner node
  for a lambda, so it admits the call, against ADR 017 condition 5. With
  `fun Any.m(b: () -> Unit)` in another file, `m() { }` and `this.m() { }`
  printed `ext|ext`, while the frontend recorded two facts targeting `T.m`. The
  existing negative test covers only `this.m {}`, without parentheses.
- **P2, confirmed, open: one call with arguments and a trailing lambda is
  recorded twice.** The same parse shape makes `m(1) { 2 }` one unresolved call
  to `m` and one computed call with an empty name.
  - In the 111-file `kotlinx-coroutines-core/common/src` tree used above, 141 of
    3,213 `call_expression` nodes have this split shape, and no node holds both
    the arguments and the lambda. These counts include bodies the frontend does
    not walk.
  - The 86 computed calls reported above may therefore include such duplicates.
    Their share was not measured.
  - Smallest fix for this finding and the previous one: treat a
    `call_expression` that has an `annotated_lambda`, no `value_arguments`, and
    a `call_expression` callee as one call with a trailing lambda. Add tests for
    `m() { }`, `this.m() { }`, and `m(1) { }`.
- **P2, confirmed, open: a type body on one line fails the whole unit.**
  `class A { fun m() = 0 }`, `class A { val x = 0 }`, and
  `interface A { fun m() }` each report `analysis_failed`. kotlinc compiled
  one-line class and interface bodies with a function in the probes. The failure
  is visible, but neither the
  [capability matrix](../spec/capability_matrix.md#kotlin) nor
  [follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md)
  names this limit. A `when` guard (`is String if x.length > 1 ->`) also fails
  to parse; it was not compiled. Document the limit and evaluate a grammar
  update.
- **P3, confirmed, open: the `annotated_expression` diagnostic is misleading.**
  The grammar can split an annotation such as `@Suppress("x")` from the
  top-level declaration after it. The diagnostic then reads as if the
  declaration was skipped. It appears for 30 of the 111 corpus files. In the
  spans inspected, only `annotation class` declarations, which are outside the
  slice, were swallowed.

Rejected after checks: a nested `typealias m` beside `fun m()` does not compile;
`suspend` and annotated parameter types keep distinct signatures; analysis time
grew about linearly up to 20,000 methods in one class (3.0 s, Debug build) and
40,000 arguments in one call (0.09 s).

The corpus recorded no call facts, so it contains no instance of either P1
finding. [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
keeps ADR 017 facts on their existing path, and its top-level call rule also
rejects trailing lambdas. Resolve both P1 findings before
[Plan 026](../plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
starts.

`zig build test --summary all` on `892ff78` passed 22/22 steps and 410/412 tests
with two skips. `zig build test-mcp` and `zig build preview-gate` were not run
separately.

Next: fix the trailing-lambda parse shape in `src/frontends/kotlin.zig`, then
revise ADR 017 for the smart cast.

## Post-closure call correction, 2026-12-03

The trailing-lambda P1 and duplicate-occurrence P2 persisted from the preceding
review. A regression check on the pre-fix frontend expected one call for
`m() {}` and found two. The frontend now treats the grammar's split call as one
occurrence, takes the designator from the inner callee, and records the outer
range. Traversal still visits calls inside the value arguments and lambda body.
`m() {}`, `this.m() {}`, and `m(1) {}` each produce one unresolved `m` call.
Ordinary `m()` and `this.m()` in the covered type still select its member.

With kotlinc-jvm 2.4.21, the two-file probe with same-package `Any.m`
extensions printed `Sub|Sub;final|final|ext|ext|ext1`. The first pair uses a
smart-cast receiver in an open class. The second pair is the positive control
in a final class. The last three calls pass a trailing lambda and select the
extension. The index edit test adds and removes a trailing lambda, compares
resolution, ranges, and reasons with a fresh index, and checks that the nested
lambda-body call remains independently recorded.

Verification on Zig 0.16.0: `zig fmt --check build.zig src tests` and
`zig build test test-mcp preview-gate --summary all` passed, with 37/37 steps,
453 tests passed, and two skipped. Dogfood recovery passed in both failure
modes. The trailing-lambda correction is accepted in this scope. Implementation
scores 8/8 (semantic correctness 2, supported coverage 2, incremental
equivalence 2, failure handling 2). Fix scores 8/8 (root cause 2, before and
after 2, neighboring counterexample 2, positive control 2). Both convert to
10/10. The remaining findings govern Kotlin frontend acceptance separately.

**P1, confirmed, open — finality alone does not prove the static target.**
This is a neighboring variant of the existing receiver-refinement P1, so the
finding remains open. With `interface I { fun m(): String }` and a final class
`C` or `object O` that declares `private fun m(): Any = 1`, compile a method
whose body executes `this as I` and then returns `m()` or `this.m()`. Write every
type body on multiple lines for the pinned grammar. Kotlinc-jvm 2.4.21 warns
that the cast cannot succeed, but `javap -c` shows `invokeinterface I.m` in both
methods. Live `semidx_context` on each method instead reports a current `fact`
targeting `C.m` or `O.m`, respectively. ADR 017 describes the static target, so
runtime reachability does not settle this check. Keep open-class smart casts,
external-contract refinements, and the final-class and object variants in the
same compiler-backed acceptance matrix. Confirm ordinary same-file member
calls as positive controls and measure any coverage loss before widening the
unresolved boundary.

The one-line-body parser failure and the annotation diagnostic remain open.
`check-kotlin-release.sh --latest` reported pinned and local 2.4.21 and upstream
2.5.0. The probe uses the current pin. Recheck the compiler and grammar as a
separate baseline before enabling new rules.

## Receiver-refinement P1 closure, 2026-12-03

**P1, fixed and accepted in this scope.** The open receiver-refinement P1 from
the 2026-12-02 review and 2026-12-03 follow-up is closed. Plan 020 stages stay
historical, and [Plan 026](../plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
has not started.

### Compiler reproduction (before fix vs after fix)

Two-file same-package probes were compiled with pinned `kotlinc-jvm 2.4.21`
(JRE 25.0.4.1), checked with `javap -c -p` and runtime execution where
reachable, and indexed with `semidx-dev` and live `semidx-mcp` before and after
the fix (probe sources kept outside the repository):

| Variant | Probe shape | `kotlinc 2.4.21` (`javap -c` / runtime) | Pre-fix `semidx` | Post-fix `semidx` |
| --- | --- | --- | --- | --- |
| Open class smart cast | `open class OpenBase`: `if (this is Sub) m()` and `this.m()` | `invokevirtual repro/Sub.m`, prints `Sub\|Sub` | false `fact` -> `OpenBase.m` | `unresolved` (`receiver this may be refined`) |
| External contract (open) | `OpenBase`: `if (isSub()) m()` and `if (this.isSub()) this.m()` via `OpenBase.isSub()` contract | `invokevirtual repro/Sub.m`, prints `Sub\|Sub` | false `fact` -> `OpenBase.m` | `unresolved` (`receiver this may be refined`) |
| External contract (final / object) | `class FinalClass` and `object Obj`: `if (isI()) m()`, `ensureI(); return m()`, `assertParam(this); return m()`, `this checkInfix 1; return m()` | `invokeinterface I.m` (zero compiler warnings, even for `public fun m(): Int` with identical signature) | false `fact` -> `FinalClass.m` / `Obj.m` | `unresolved` (`receiver this may be refined`) |
| Final class cast | `class FinalClass`: `this as I; return m()` and `this.m()` | `invokeinterface repro/I.m` (cast warning) | false `fact` -> `FinalClass.m` | `unresolved` (`receiver this may be refined`) |
| Object cast | `object Obj`: `this as I; return m()` and `this.m()` | `invokeinterface repro/I.m` (cast warning) | false `fact` -> `Obj.m` | `unresolved` (`receiver this may be refined`) |
| External property contract | `val Any.propUncond` getter contract: `if (propContract) return m()`, `val x = propUncond; return m()`, `"$propUncond${m()}"` | `invokeinterface IInt.m` (no call expression) | false `fact` -> `T.m` | `unresolved` (`receiver this may be refined`) |
| Operator contracts & equality | `!this`, `this()`, `1 in this`, `if (this == i) return m()`, `if (this === s) return m()`, `when (this) { i -> m() }` | `invokeinterface IInt.m` / `invokevirtual SubEq.m` | false `fact` -> `T.m` | `unresolved` (`receiver this may be refined`) |
| Aliases, `object_literal`, member contract | `val s = this; s as I; m()`, `val f = (this as? I) != null; if (f) m()`, `val o = object : Any() { init { this@T as I } }; m()`, `-opt-in` member `contract` in `m()` before `this.m()` | `invokeinterface IInt.m`; member contract compiles cleanly with `-opt-in` | false `fact` -> `T.m` | `unresolved` (`receiver this may be refined`; first `m()` before member contract remains `fact`) |
| Positive controls | Plain `m()` and `this.m()` in `class`, `open class`, `abstract class`, `sealed class`, `interface`, `object` (public and private), plus `m() + this.m() + this.pick("x")`, safe `if`/`when`/locals/`"${m()}\\|${this.m()}"` | `invokespecial`/`invokevirtual`/`invokeinterface` on `T.m` | `fact` -> `T.m` | `fact` -> `T.m` |

An additional parser edge was caught during verification: `tree-sitter-kotlin`
v1.1.0 splits `"$propUncond${m()}"` into `string_content("$")`,
`string_content("propUncond")`, and `interpolation(${m()})`. Any
`string_content` containing `$` therefore ends the unrefined prefix too, while
`"${m()}|${this.m()}"` stays clean.

### Verifiable boundary implemented

[ADR 017](../adr/017_add_minimal_kotlin_frontend.md#calls) now adds
**Condition 7 (Unrefined receiver `this`)**, implemented iteratively in
`src/frontends/kotlin.zig` (`recordCalls`, `resolveCall`, `SafeLocals`,
`memberMayHaveContract`):

- `this_unrefined` starts `true` at entry to a covered method's `function_body`,
  with the method's parameter names in lexically scoped `safe_locals`.
- Walking the body in Kotlin evaluation order preserves `this_unrefined = true`
  only across a closed allowlist: literals (and string content without `$`),
  lexically in-scope non-delegated local `val`/`var` reads, eligible same-type
  `fact` calls whose target method body does not start with a `call_expression`,
  `this` solely as the receiver of such an eligible `this.m()`, safe grouping,
  plain local `val`/`var` and plain `=` assignments to `safe_locals`,
  `binary_expression`, `unary_expression` (`+`/`-`/`!`/`!!`),
  `range_expression`, `if`/`when` (without `type_test`/`range_test`),
  `try`/`catch`/`finally`, `return`/`throw`, and unexecuted local declarations
  (`class`, `object`, `fun`, `typealias`, uninvoked lambdas).
- Any other construct (`this_expression` outside an eligible `this.m()`, `is`,
  `as`, `in`, `infix`, `object_literal`, unresolved calls, non-local property
  reads, navigation outside `this.m()`, loops, destructuring, delegated locals)
  sets `this_unrefined = false`, after which otherwise eligible calls stay
  `unresolved` with `"the Kotlin receiver this may be refined before this call"`.
- In `fun run() = m() + this.m() + this.pick("x")`, `m()` and `this.m()` remain
  facts because `this.pick("x")` runs afterward, whereas `this.pick("x") + m()`
  leaves `m()` unresolved (matching `kotlinc 2.4.21` bytecode).

### Coverage-loss assessment

- **External corpus baseline (`kotlinx.coroutines` 1.10.2, 111 common files):**
  recorded 0 call facts before this change and 0 after (0 facts lost).
- **Existing repository Kotlin tests:** 16 of 17 pre-fix call facts remain
  facts; the single removed fact (`this.m()` after `val o = object: I { ... }`
  in `src/frontends/kotlin.zig`) was proved unsound by `kotlinc` because
  `object_literal` `init` blocks execute immediately and can refine `this@T`.
- **14-shape benign benchmark (22 calls satisfying ADR 017 conditions 1–6):**
  17 of 22 calls stay facts (all plain `m()` and `this.m()` across `class`,
  `open class`, `interface`, `object`, paired calls, prefix before
  `this.pick("x")`, safe `if`/`when`/locals/arithmetic/templates, and after a
  local `class` declaration). Five benign shapes move to `unresolved`: calls
  after an unresolved external call (`log(); return m()`), after reading a
  non-local property (`val x = k; return x + m()`), nested inside an unresolved
  outer call (`wrap(m())`), inside loops (`while`/`for`), and after a benign
  `object_literal`. Single-unit analysis cannot separate these from external
  `Any` contracts or unwalked `object_literal` `init` casts without violating
  constitution §3.

### Incremental `sync` vs fresh index

- **Vertical-slice test (`tests/vertical_slice_test.zig`):**
  `Kotlin this-refinement edits withdraw facts across open, contract, final, and object forms and match a fresh index`
  starts with 12 plain `m()`/`this.m()` facts across `OpenBase`, `FinalClass`,
  and `Obj`, edits `A.kt` to introduce all four P1 variants plus property
  contract while keeping 4 plain controls, rescans incrementally (`changed = 1`,
  `unchanged = 1`, all 12 method entity IDs preserved), and verifies byte-for-byte
  equivalence of resolution, target/designator, ranges, and explanations against
  a fresh `Index` over the same final files, then restores plain calls and
  confirms all 12 facts return.
- **Live `semidx-mcp` stdio comparison:** ran `zig-out/bin/semidx-mcp` over a
  two-file temporary root (`A.kt`, `B.kt`), synced 17 plain call facts, edited
  `A.kt` to introduce all P1 variants plus 4 plain controls, called `semidx_sync`
  (`in_sync`, `entity_ids_preserved = true`, `changed = 1`, `unchanged = 1`),
  and compared normalized `semidx_context` (`detail = "full"`) across all 17
  methods against a second fresh `semidx-mcp` process over the final directory.
  Both processes produced identical `source_state_id` (`67ea7b929d5b3a5a...`) and
  identical outgoing relationships: 4 `fact` controls and 13 `unresolved` calls
  with `"the Kotlin receiver this may be refined before this call"`. Both
  processes exited 0.

### Verification

- `./scripts/check-zig-version.sh`: Zig `0.16.0` matched.
- `./scripts/check-kotlin-release.sh`: pinned and local `kotlinc` `2.4.21`.
- `zig fmt --check build.zig src tests`: passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: passed, 6/6
  steps, 113/114 tests (1 skipped: non-Debug scale test).
- `zig build test --summary all`: passed, 22/22 steps, 448/450 tests (2 skipped:
  non-Debug scale test and opt-in dogfood).
- `zig build test-mcp --summary all`: passed, 11/11 steps, 85/86 tests (1
  skipped).
- `zig build preview-gate --summary all`: passed, 19/19 steps, 7/7 tests
  (dogfood recovery over 106 units: 32 one-shot failure points / 27 rebuilds,
  32 sticky failure points / 28 rebuilds).

### Review quality rubric and drift control

- **Scope:** Receiver-refinement P1 closure in `src/frontends/kotlin.zig`,
  `tests/vertical_slice_test.zig`, [ADR 017](../adr/017_add_minimal_kotlin_frontend.md),
  [capability matrix](../spec/capability_matrix.md#kotlin), and
  [MEMORY.md](../../MEMORY.md).
- **Acceptance decision:** `accepted` (fix cycle 1 for receiver-refinement P1;
  separate non-blocking P2/P3 parser/diagnostic items remain open).
- **Implementation (8/8):**
  - Semantic correctness: **2** — `kotlinc-jvm 2.4.21` (`javap -c` + runtime)
    and unit matrix cover all four P1 variants plus property/operator/equality/alias/`object_literal`/member-contract boundaries.
  - Supported coverage: **2** — plain `m()` and `this.m()` preserved across all
    covered owner roles and visibilities, safe local/control-flow shapes, and
    prefix-before-external-call (`kotlin.zig` and `vertical_slice_test.zig`).
  - Incremental equivalence: **2** — `vertical_slice_test.zig` and live
    two-process `semidx-mcp` `semidx_sync` match fresh indexes identically.
  - Failure handling: **2** — iterative explicit stack with bounded `SafeLocals`
    deinit and `preview-gate` allocation-failure recovery (32 one-shot, 32 sticky).
- **Fix (8/8):**
  - Root cause: **2** — static receiver refinement via smart casts, casts,
    equality, `object_literal` `init`, and contracts was unchecked in `recordCalls`.
  - Before and after: **2** — pre-fix `semidx-dev` emitted false `fact`s on all
    four P1 variants; post-fix emits `unresolved` with specific reason.
  - Neighboring counterexample: **2** — property getter contracts, `$prop`
    grammar split, `!this`/`this()`/`1 in this`, `this == i`, `val s = this`,
    `object_literal` `init`, and `-opt-in` member contracts verified and covered.
  - Positive control: **2** — ordinary `m()` and `this.m()` across `class`,
    `open class`, `abstract class`, `sealed class`, `interface`, `object` and
    safe prefix/branching shapes remain facts.
- **Drift control:** Updated [ADR 017](../adr/017_add_minimal_kotlin_frontend.md),
  [capability matrix](../spec/capability_matrix.md#kotlin),
  [MEMORY.md](../../MEMORY.md), and this progress log. Core kinds, conformance
  families, README stewardship, and Plan 026 remain untouched. Remaining open
  items from the 2026-12-02 review: one-line type body parser failure (P2) and
  detached `annotated_expression` diagnostic (P3).

### Independent review of `8242414`, 2026-12-03

- **Receiver-refinement P1, fix cycle 1:** independently verified and closed.
  The open-class smart casts, external contracts, and final-class and object
  casts that selected a different declaration now produce `unresolved`.
  Ordinary member calls and unaffected sibling branches preserve their facts.

- **P2, confirmed, open: calls in local declaration annotations disappear.**
  `kotlinc-jvm 2.4.21` accepts `annotation class Marker(val labels: Array<String>)`
  with `@Marker(arrayOf("x")) val x = 1` in a method body and with
  `when (@Marker(arrayOf("x")) val x = 1)`. In both probes `868a697` recorded
  one unresolved `arrayOf` call, visible through live `semidx_context`.
  `8242414` omits the occurrence while preserving the subsequent `m()` fact.
  The plain local declaration and `when` subject paths in `recordCalls` visit
  only children after `=`. Preserve annotation argument call occurrences as
  unresolved without using them to change the state of `this` in the runtime
  body, or explicitly revise the covered occurrence rule in ADR 017.
- **Coverage observation:** `fun localInvoke(wrap: (Int) -> Int) = wrap(m())`
  changes the inner `m()` from fact to unresolved. `javap -p -c` shows the
  same member selected before `Function1.invoke`. The local parameter can be
  distinguished from a property getter, but the unresolved bare-callee path
  ends the unrefined prefix before inspecting the arguments. This is an
  instance of the documented conservative argument coverage boundary.
- Rechecked open smart casts, cross-file contracts, a fully qualified member
  contract, final/object casts, and a getter inside a string template using
  kotlinc bytecode and both archived-parent and current MCP binaries. The
  guarded `if` and `when` branches with an external contract lost the false
  target, and their unaffected sibling branches kept the fact. A two-file
  MCP edit from an ordinary branch to a contract branch and back preserved
  method identity and matched a fresh index at all three states. Compared
  source state, target name, range, resolution, explanation, and freshness.
- `zig build test test-mcp preview-gate --summary all` exited successfully.
  All 37 steps passed, with 455 tests passed and two skipped.
- **Implementation: 7/8 (8.9/10).** Semantic correctness 2, supported coverage
  1, incremental equivalence 2, failure handling 2. The open P2 is a coverage
  regression introduced by this fix cycle.
- **P1 fix: 8/8 (10/10).** Root cause 2, before and after 2, neighboring
  counterexamples 2, positive controls 2. This score covers the P1 correction
  in `8242414`.

### Local declaration annotation P2 fix, 2026-12-03

- **P2, fixed (fix cycle 2):** `recordCalls` in `src/frontends/kotlin.zig` now
  walks annotation and modifier subtrees of plain local `property_declaration`,
  `when_subject` (both `val x = expr` and expression-only subjects),
  `catch_block`, `type_alias`, and `annotated_expression` with
  `in_annotation = true`. Calls inside annotations are recorded as `unresolved`
  (never admitted as runtime `fact`s, even if a synthetic invalid annotation
  names `m()`), without mutating `this_unrefined` or `safe_locals`.
- **Before and after:** on `kotlinc-jvm 2.4.21`-verified `AnnotProbe.kt`
  (`@Marker(arrayOf("x")) val x = 1`, `when (@Marker(arrayOf("x")) val x = 1)`,
  and `catch (@Marker(arrayOf("x")) e: RuntimeException)`, each compiling `m()` /
  `this.m()` as `invokevirtual AnnotSample.m`), `semidx-dev` recorded 17 facts
  and 0 unresolved calls before the fix and 17 facts plus all 3 `unresolved`
  `arrayOf` calls (`"Kotlin call passes value arguments whose types are unverified"`)
  after it.
- **Tests added:**
  - `src/frontends/kotlin.zig`: `Kotlin preserves unresolved calls in local declaration annotations without tainting this`
    (covering local `val`, `when` subject, `catch` parameter, type-use
    annotation, `annotated_expression`, and synthetic `@Marker(m())` non-fact
    guard).
  - `tests/vertical_slice_test.zig`: `Kotlin local annotation edits preserve unresolved calls and match a fresh index`
    (proving entity-ID preservation, `arrayOf` unresolved restoration, `m()`
    fact continuity, and exact equivalence with a fresh index across add/remove
    edits).
- **Verification:** `zig fmt --check build.zig src tests` passed;
  `zig build test test-mcp preview-gate --summary all` passed 37/37 steps,
  457/459 tests (2 skipped), with dogfood recovery passing in both failure
  modes (32 one-shot / 27 rebuilds, 32 sticky / 28 rebuilds).
- **Drift control:** ADR 017, `docs/spec/capability_matrix.md`, and `MEMORY.md`
  already describe the intended occurrence rule and stay aligned with no edits
  required. Plan 026 remains unstarted.

### Independent review of `0e15729`, 2026-12-03

- **Local annotation P2, fix cycle 2:** independently verified and closed.
  Compared live MCP binaries built from `174b0d2` and `0e15729` on a fixture
  compiled with kotlinc-jvm 2.4.21. Local `val`, `when` subject, and `catch`
  changed from four member facts and zero `arrayOf` mentions to the same four
  facts plus three unresolved `arrayOf` calls. Type-use, expression, multiline,
  stacked, and commented annotations preserved the expected unresolved call
  and the ordinary member fact. A local type alias also passed with the
  compiler's `-Xlocal-type-aliases` option.
- Wrapping a receiver-refining `if` in a source-retained expression annotation
  kept the call whose bytecode targets the subclass unresolved. Adding and
  removing the three original annotations kept the method IDs, matched a fresh
  MCP process at every state, and changed the unresolved count `0 → 3 → 0`
  while retaining four member facts.
- **Existing parser finding, additional reproduction:** valid
  `@Marker(arrayOf("function")) fun helper() = 1` inside a method is parsed as
  an assignment with an annotated infix expression by the pinned grammar.
  Both revisions emit a phantom unresolved `helper()` and leave the following
  `this.m()` unresolved, even though kotlinc selects the enclosing member.
  This is a local form of the detached-annotation problem recorded in the
  post-closure review. The annotation traversal patch leaves it unchanged.
- `zig fmt --check build.zig src tests` and
  `zig build test test-mcp preview-gate --summary all` passed. All 37 steps
  succeeded, with 457 tests passed and two skipped. Both recovery modes
  passed their 32 failure points.
- **Acceptance:** `accepted` for the local annotation P2 correction.
  **Implementation: 8/8 (10/10).** Semantic correctness 2, supported coverage
  2, incremental equivalence 2, failure handling 2. **P2 fix: 8/8 (10/10).**
  Root cause 2, before and after 2, neighboring counterexamples 2, positive
  controls 2. These scores apply to `0e15729` in the reviewed scope.
