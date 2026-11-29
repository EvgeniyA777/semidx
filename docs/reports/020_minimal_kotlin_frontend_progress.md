---
title: "Minimal Kotlin frontend progress"
doc_type: "progress_log"
lifecycle: "active"
status: "blocked"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 020: Minimal Kotlin Frontend Progress

## Pre-implementation review, 2026-11-29

Reviewed [Plan 020](../plans/020_minimal_kotlin_frontend.md) and proposed [ADR 017](../adr/017_add_minimal_kotlin_frontend.md) at `12264dc`. Stage 1 has not started. All findings below remain open. Compiler probes used kotlinc-jvm 2.2.21.

- **P1, Rule A (Stage 2).** A private class with `pick(Int)` calls `this.pick("x")`. A second file declares `fun Any.pick(x: String)`. Kotlin selected that extension. Positional arity alone would publish the wrong target. Require evidence of member applicability or leave the call unresolved.
- **P1, Rule B (Stage 2).** With a non-generic member `ping()`, `this.ping<String>()` selected the generic extension. With a member annotated `@Deprecated("compat", level = DeprecationLevel.HIDDEN)`, `this.hidden()` selected an extension on Any. Add both two-file negative cases and narrow the rule to demonstrably visible, applicable members.
- **P1, identity (Stage 1).** Both `f(x: Int)` and `f(vararg x: Int)` compile and are independently callable. The proposed key gives both `f(Int)`. Encode vararg in the signature and verify distinct identities survive an independent body edit.

Resume after the ADR and plan address these counterexamples, the readiness review passes, and the operator accepts the revised ADR.

## ADR and plan revision, 2026-11-29

ADR 017 and Plan 020 were revised for the findings above and for an independent review of the same revision. Stage 1 has not started, and the plan stays blocked until the operator accepts the revised ADR.

- **P1, Rule A: addressed.** Rule A was removed. Every call with a value argument stays unresolved whatever the type's visibility, and the `this.pick("x")` shape is a required negative test.
- **P1, Rule B: addressed.** The rule now also requires no type arguments, and a member with no type parameters, no annotations (an aliased import defeats name matching), no `context(...)` clause, and no `suspend`. It also rules out `data` types. Both counterexamples are named negative tests.
- **P1, identity: addressed.** The signature carries `vararg`, and two same-signature callables in one container produce one collision diagnostic and no definition.
- **Independent review, object expressions: addressed.** Calls inside `object : I { ... }` were walked, and the object's own members shadow the enclosing type's. Object expressions are now reported and not walked.
- **Independent review, `build` exclusion: addressed.** Stage 3 first counts the source units the exclusion would hide in each locally available external corpus, and stops for an operator decision if any count is nonzero.
- **Independent review, sequencing: addressed.** Plan 020 runs before Plan 021, which edits the same files.
- **Open.** No `kotlinc` was available for this revision. ADR 017 now lists the compiler run required before acceptance. Resume after that run is recorded here, the Plan Readiness Gate passes, and the operator accepts ADR 017.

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

Stage 1 has still not started. Resume after the Plan Readiness Gate passes and the operator accepts ADR 017.
