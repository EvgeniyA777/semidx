---
title: "Determine Python target versions and verify behavior across releases"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-02"
summary: "Pilot cross-version Python fixtures and use their results to decide how semidx should record project version constraints and handle version-dependent assertions."
origin: "conversation"
claims: "checked"
claims_as_of: "2026-12-02"
related: ["CONFORMANCE.md", "docs/spec/capability_matrix.md", "docs/adr/026_python_type_checking_generics_stubs_and_coverage.md", "docs/reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md"]
promote_when: "Shared fixtures run on CPython 3.12 and 3.14 with recorded syntax, runtime, and graph outcomes, and a maintainer selects the version differences that require analysis changes."
---

# 007: Determine Python target versions and verify behavior across releases

The [capability matrix](../spec/capability_matrix.md#python) describes coverage
by construct. [Plan 029's third review](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#round-3-verification)
used CPython 3.14.3 as the runtime reference. The proposal distinguishes the
project's declared range, the version selected for analysis when available,
and the exact interpreter and grammar revision used to verify a fixture.

## Proposed version inputs

- Use an explicitly selected target for the analysis. Report a conflict if it
  falls outside the project's declared range.
- Look for static `[project].requires-python` in the applicable
  `pyproject.toml`. Retain the full specifier and its source. A repository
  containing several Python projects can expose a different constraint for
  each project root. [Python Packaging specification](https://packaging.python.org/en/latest/specifications/pyproject-toml/#requires-python)
- Treat `.python-version` and CI entries as evidence about development or test
  environments. Leave the target unknown when the available evidence does not
  establish one. A version range can constrain possible targets without
  selecting a single interpreter.

The current Python slice lists `pyproject.toml` evaluation outside its coverage.
Any future proposal should start with static version metadata and keep CPython
execution in the fixture harness. If a version input changes the graph, replay
an edit to that input and check that affected units are reanalyzed and the
result agrees with a fresh index. For an assertion whose target differs across
the remaining possible versions, retain an unresolved result with the reason.
[Constitution §§3, 5, 6, and 8](../../ARCHITECTURE_CONSTITUTION.md#3-exact-unresolved-and-approximate-knowledge-stay-distinct)

## First fixture run

Start with the locally available CPython 3.12.12 and 3.14.3. Record the source
fixture and analysis settings, whether each interpreter compiles it, the
observed runtime behavior for the cases that execute, and semidx's assertion
category and target or unresolved reason. These two runs provide evidence for
the tested versions and constructs. [Conformance evidence](../../CONFORMANCE.md#source-of-expected-results)

| Case | Evidence to collect |
| --- | --- |
| Syntax availability | Compile `type Alias = int` at the Python 3.12 boundary. Use an older interpreter for a rejection control when available. Compare syntax acceptance with the pinned tree-sitter grammar. [PEP 695](https://peps.python.org/pep-0695/) |
| Annotation evaluation | Compare a function annotated with a class defined later, with and without `from __future__ import annotations`. The local probe raised `NameError` at definition on 3.12.12 without the future import. On 3.14.3 it defined the function and resolved the annotation to the class when read. With the future import, both versions stored the annotation as a string. Compare the static type reference and any assertion based on runtime evaluation. [Python annotation semantics](https://docs.python.org/3.14/library/annotationlib.html#annotation-semantics) |
| Version- and typing-guarded imports | Exercise `sys.version_info`, `TYPE_CHECKING`, and a companion `.pyi` whose declarations differ from runtime bindings. Compare the type reference and runtime call target independently. |
| Dispatch and package regressions | Replay the same constructor-order, `super()`, and package-attribute cases from [round 3](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#round-3-open-findings) on both interpreters. Record whether a graph discrepancy follows a change in runtime behavior or occurs on both versions. |
