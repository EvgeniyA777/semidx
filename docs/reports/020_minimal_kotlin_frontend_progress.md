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
