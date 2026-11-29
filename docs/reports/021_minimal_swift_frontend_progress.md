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
