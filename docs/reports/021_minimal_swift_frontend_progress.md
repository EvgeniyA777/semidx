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

Reviewed [Plan 021](../plans/021_minimal_swift_frontend.md) and proposed [ADR 018](../adr/018_add_minimal_swift_frontend.md) at `12264dc`. Stage 1 has not started. All findings below remain open. Compiler probes used swiftc 6.4.2.

- **P1, closed-type calls (Stage 2).** A private enum with one payload-free case and a member `pick(_ n: Int)` called `self.pick("x")`. A second file extended Hashable with `pick(_ s: String)`; Swift selected that extension through implicit conformance. The proposed rule would select the enum member. Add the two-file negative case and require proof of applicability before emitting a fact.
- **P1, identity (Stage 1).** Both `func decode() -> Int` and `func decode() -> String` compiled and returned their respective values in typed contexts. Both currently map to the proposed key `decode()`. Distinguish return-type overloads or diagnose unsupported collisions. Test separate ranges and stable identities across a body edit.

Resume after the ADR and plan address these counterexamples, the readiness review passes, and the operator accepts the revised ADR.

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
- **Open.** Resume after the Plan Readiness Gate passes and the operator accepts ADR 018.
