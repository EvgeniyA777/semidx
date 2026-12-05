---
title: "Test specification completeness with an independent implementation"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
summary: "Use a small Python or Go implementation of source-state identity and working-copy sync to find observable behavior that the documents and fixtures leave ambiguous."
origin: "conversation"
claims: "none"
related: ["CONFORMANCE.md", "docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md", "fixtures/working_copy_sync/identity_vectors.md"]
conflicts: "None."
promote_when: "A maintainer selects working-copy sync for a portability trial and identifies the encoding version, discovery policy, and fixture inputs to use."
---

# 006: Test specification completeness with an independent implementation

Could a second implementer reproduce one semidx feature using only the written
requirements and shared fixtures? Start with working-copy synchronization.
[ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
defines the observable behavior, and the [identity vectors](../../fixtures/working_copy_sync/identity_vectors.md)
provide a starting set of inputs.

1. Assemble a language-neutral fixture with exact input bytes, paths, policy
   and expected digests. Include a sequence of reads and syncs around an
   unchanged tree, a content edit and a rename.
2. Give those materials and the linked specifications to a Python or Go
   implementer. Record each decision that required guessing or consulting Zig.
3. Run both implementations on the same inputs. Compare exact digests, refusal
   of a stale read, and whether each sync publishes a new snapshot. Process-local
   revision numbers can differ across implementations.

The trial succeeds when the independent implementation reproduces the specified
observations using the documents and fixtures alone. Each ambiguity belongs
with the existing owner of that requirement or expected result. Use the trial
to decide whether further slices warrant portable conformance fixtures.
