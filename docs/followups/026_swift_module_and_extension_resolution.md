---
title: "Swift module and extension resolution"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
---

# Swift Module And Extension Resolution

## Classification

`coverage_gap`

## Source

[ADR 018](../adr/018_add_minimal_swift_frontend.md) and the
[Plan 021 progress log](../reports/021_minimal_swift_frontend_progress.md).

## Current Behavior

The Swift frontend resolves a call only inside a closed `private` or
`fileprivate` `class` or `struct`, from one source unit. These stay unresolved,
each with its own reason:
- calls in `internal`, `public`, `open`, and `package` types;
- calls in every `enum` and `actor`;
- calls in top-level functions;
- calls through receivers;
- calls inside closures and macro arguments.

`extension` declarations, properties, `init`, and nested types are not
definitions. A unit with `#if`, an `extension` of the enclosing type, a
`typealias` together with an `extension`, or a freestanding macro has no call
facts. The pinned grammar does not parse a freestanding macro expansion in a
type body. It also parses `a + m()` as a call of `a + m`, so such a call is
unresolved with an empty name.

## Deferral

Swift's compilation unit is the module. Every file of a module can extend a
type or overload a function without an `import`, and overload resolution
depends on the call site's expected type. So one unit cannot establish these
targets:
- a member of a non-private type;
- a global function;
- a member that an implicit conformance's protocol extension supplies.

Resolving them needs module or target boundaries, extension merging, and
cross-unit dependencies. Macro expansion and `#if` evaluation need build
configuration that static reading of one unit does not have.

## Acceptance Direction

Establish module scope from explicit evidence, such as `Package.swift` target
roots or a declared module boundary. Merge same-module extensions into their
types with provider dependencies. Decide only the overload and conformance
cases that `swiftc` probes show to be single-target. Keep every case that
depends on the call site's expected type, a macro, or a compilation condition
unresolved, with a reason that names the missing evidence.

## Required Tests

Use compiler-verified multi-file positive and negative twins in one module and
across two targets. Cover:
- same-module extensions with label, return-type, and default-argument
  overloads;
- implicit `Equatable`, `Hashable`, and `Actor` conformances;
- `typealias` chains;
- attached and freestanding macros;
- `#if` branches.

Also cover provider edits, removals, and renames, with incremental results
compared against a fresh index.
