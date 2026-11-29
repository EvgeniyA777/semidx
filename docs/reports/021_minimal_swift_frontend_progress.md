---
title: "Minimal Swift frontend progress"
doc_type: "progress_log"
lifecycle: "active"
status: "blocked"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 021: Minimal Swift Frontend Progress

## Pre-implementation review, 2026-11-29

Reviewed [Plan 021](../plans/021_minimal_swift_frontend.md) and proposed [ADR 018](../adr/018_add_minimal_swift_frontend.md) at `12264dc`. The two findings below were open at that revision. The ADR and plan changes in `fa56bd3` address them; Stage 1 verification remains pending. Compiler probes used swiftc 6.4.2.

- **P1, closed-type calls (Stage 2).** A private enum with one payload-free case and a member `pick(_ n: Int)` called `self.pick("x")`. A second file extended Hashable with `pick(_ s: String)`; Swift selected that extension through implicit conformance. The proposed rule would select the enum member. Add the two-file negative case and require proof of applicability before emitting a fact.
- **P1, identity (Stage 1).** Both `func decode() -> Int` and `func decode() -> String` compiled and returned their respective values in typed contexts. Both currently map to the proposed key `decode()`. Distinguish return-type overloads or diagnose unsupported collisions. Test separate ranges and stable identities across a body edit.

## ADR and plan revision, 2026-11-29

ADR 018 and Plan 021 were revised for the findings above and for an independent review of the same revision. Stage 1 has not started, and the plan stays blocked until the operator accepts the revised ADR.

- **P1, closed-type calls: addressed.** Implicit conformances (`Equatable`/`Hashable` for payload-free enums, `Actor` for actors) let another file's protocol extension join member lookup. Calls in an `enum` or `actor` are therefore never facts. The independent review reproduced the bare-call shape: `E.a.run()` printed `ext` with `extension Hashable` or `Equatable`, and `extension Actor` typechecked for a `private actor`. The record now names `struct` and `class` as the closed kinds. Reruns with swiftc 6.4.2 confirmed both:
  - `Sendable`, `Copyable`, `Escapable`, and `BitwiseCopyable` cannot be extended;
  - `extension AnyObject` and a global `func pick(_ s: String)` do not reach past the member.

  ADR 018 records these as Probes C–F, and the "airtight" claim is withdrawn.
- **P1, identity: addressed.** The signature carries `static`, `async`, and return type. Two callables that still collide produce one collision diagnostic and no definition. The static/instance pair (Probe G) is a named test.
- **Independent review, condition 6: addressed.** The hedged parenthetical was replaced by one rule: no call inside a closure becomes a fact.
- **Independent review, sequencing: addressed.** Plan 020 runs first, and this plan starts after it is `completed` or `cancelled`.
- **Added conservatively.** A freestanding macro expansion in a type body, or any attribute on the target member, withdraws the fact. Neither has been probed.

## Second pre-implementation review, 2026-11-29

Reviewed revised [ADR 018](../adr/018_add_minimal_swift_frontend.md) and [Plan 021](../plans/021_minimal_swift_frontend.md) at `6869477` with Apple Swift 6.4.2 (`swiftc`). One extra cross-file probe held on the member: `private class C { func pick(_ n: Int) -> String { "member" }; func run() -> String { self.pick("x") } }` paired with another file's `extension AnyObject { func pick(_ s: String) -> String { "anyobj-ext" } }` failed to typecheck (`cannot convert value of type 'String' to expected argument type 'Int'`), confirming `extension AnyObject` does not win even when the member's argument type mismatches.

Two findings remain open and keep Stage 1 blocked before ADR 018 acceptance:

- **P1, same-file `typealias` + `extension` (Stage 2).** In one `.swift` file, `private struct Box { func pick(_ n: Int) -> String { "member" }; func run() -> String { self.pick("x") + "|" + pick("y") } }` followed by `private typealias B = Box` and `extension B { func pick(_ s: String) -> String { "alias-ext" } }` compiled on `swiftc 6.4.2` and printed `alias-ext|alias-ext` (and an aliased `extension B: SomeProtocol` can likewise add conformances). Condition 2 ("unit contains no `extension` targeting `T`") and Plan 021 Stage 2 ("unit-level scan for `extension` targets") miss `extension B` without resolving `typealias` chains. Withdraw call facts in `T` when the unit contains an `extension` naming `T`, or contains both a `typealias` and an `extension` (or any `extension`), and add this negative test.
- **P2, attributes on the enclosing method (Stage 2).** Conditions 2 and 5 forbid `@` attributes on `T` and on the target member `m`, but not on the enclosing caller method. In Swift 6, an `@attached(body)` function-body macro (SE-0415) on the caller method can replace or discard its body AST at compile time without calling `m()`. Forbid `@` attributes on the enclosing method as well.

Stage 1 has not started. Revise ADR 018 and Plan 021 for the two findings above, pass the Plan Readiness Gate, and obtain operator acceptance of ADR 018 before starting Stage 1 (sequenced after Plan 020).

## Second review revision, 2026-11-29

ADR 018 and Plan 021 were revised for both open findings of the second review.

- **P1, same-file `typealias` plus `extension`: addressed.** Condition 2 now withdraws facts in `T` in two cases: when the unit contains an `extension` naming `T`, and when the unit declares any `typealias` together with any `extension`. Alias chains are not resolved. A rerun with swiftc 6.4.2 reproduced the finding, printing `alias-ext|alias-ext` for `private typealias B = Box` with `extension B`. ADR 018 records this as Probe H. A top-level freestanding macro expansion also withdraws facts; that exclusion is conservative and unprobed. Plan 021 Stage 2 scans for `typealias` and adds the Probe H negative test.
- **P2, attributes on the enclosing method: addressed.** Condition 5 now forbids attributes on the caller method as well as on `m`, because an `@attached(body)` macro (SE-0415) can replace the caller's body. No body-macro probe was run. Stage 2 adds an attributed-caller negative test.

ADR 018 also records the review's `extension AnyObject` argument-mismatch probe (Probe I). Stage 1 has not started. Resume after Plan 020 is `completed` or `cancelled`, the Plan Readiness Gate passes, and the operator accepts ADR 018.
