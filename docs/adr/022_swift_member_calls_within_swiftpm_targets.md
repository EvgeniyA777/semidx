---
title: "Resolve Swift member calls within one SwiftPM target"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# 022: Resolve Swift Member Calls Within One SwiftPM Target

## Feature Or Dependency

[ADR 018](018_add_minimal_swift_frontend.md) records a Swift call as a fact
only inside a closed `private` or `fileprivate` `class` or `struct`, decided
from one source unit. Every call in an `internal`, `public`, `package`, or
`open` type stays unresolved, because any file of the module can extend the
type. [Follow-up 026](../followups/026_swift_module_and_extension_resolution.md)
asks for module scope from explicit evidence and same-module extension merging.

This record takes the part of Follow-up 026 that explicit evidence can settle:
- calls from methods of a `class` or `struct` to that type's own methods;
- across every file of one Swift Package Manager (SwiftPM) target;
- with the type's same-target extensions merged into its member lookup.

It also closes a gap in ADR 018 condition 2 that the evidence below exposed:
an attached macro on any other member of the type can add a member of the
callee's name.

No dependency is added. The plan is
[025: Swift Member Calls Within SwiftPM Targets](../plans/025_swift_member_calls_within_swiftpm_targets.md).

## Decision

### 1. Target scope

A Swift source unit `U` has a **target scope** only when all of these hold:
- the nearest ancestor directory of `U` that contains a `Package.swift` source
  unit is `P`. The nearest manifest decides even when it establishes nothing,
  so a further ancestor never applies;
- `U`'s path below `P` is `Sources/<X>/...` or `Tests/<X>/...`, where `<X>` is
  one path segment and `...` is at least the file name. The scope is the pair
  (`P`, `Sources/<X>` or `Tests/<X>`), and every unit under it is in it,
  subdirectories included;
- the manifest at `P` records a `package` entity whose `swift.target_layout`
  is `conventional` (below).

Any other unit has no target scope, and only ADR 018 applies to it. That
covers:
- Xcode projects;
- files outside `Sources/` and `Tests/`;
- the other SwiftPM source roots (`Source`, `src`, `srcs`, `Plugins`);
- every unit of a package whose manifest is custom or does not parse.

**Manifest reading.** The Swift frontend records a `Package.swift` unit's
`let package = Package(name: "<literal>", ...)` as a definition, role
`package`, named by the literal. It also records the label
`swift.target_layout`:
- `conventional` when the manifest:
  - parses;
  - has exactly one top-level `let package = Package(...)`;
  - contains no `#if`;
  - outside `.package(...)` dependency calls, has no argument labelled `path`,
    `sources`, or `exclude`;
- `custom` otherwise.

`path:` can point a target anywhere, `sources:` can split a directory, and
`exclude:` can remove a file. Each one breaks "directory equals module", so
any of them turns the whole package off. A manifest with no such `package`
binding records no entity, and its package has no target scope.

The scope is read from paths and the manifest entity alone. Neither `swift
build` nor `swift package describe` runs, and no target name has to match the
manifest. An undeclared directory under `Sources/` is grouped like a target.
SwiftPM does not compile it, so facts in it describe code that is never built.
That is a coverage oddity, not a false fact about compiled code.

### 2. What a unit records about its module surface

The Swift frontend adds three definition roles and five labels. Everything the
target-scope rule reads is a current graph fact or label, never a re-parse of
another unit. That is the same discipline as `java_members` and
`elixir_modules`.

- **`extension`** — a file-scope `extension` declaration. It is named by its
  extended type as written, with whitespace removed. Blocks of one unit with the
  same normalized header merge into one entity. The header is the extended type,
  its inheritance clause, and its `where` clause. The entity's evidence is the
  first block. So several `extension Box { ... }` blocks in one file are one
  entity, not a signature collision.
  - Direct `func` members are `method` definitions contained by the extension.
    They are named, signed, and labelled as type members are.
  - Labels: `swift.extended` (every type identifier in the extended type, sorted)
    and `swift.supertypes`.
- **`typealias`** — a file-scope or direct type-member `typealias`, with
  `swift.aliased` listing every type identifier on its right-hand side.
- **`package`** — the manifest binding above.

New labels on `class`, `struct`, `enum`, `actor`, `protocol`, and `extension`
entities:
- `swift.members` — sorted base names of every member that is not a recorded
  method:
  - properties, with `_x` and `$x` for a property carrying an attribute;
  - enum cases, nested types, and typealiases;
  - callables withheld for a collision;
  - every declaration between `#if` and `#endif` in the body;
  - and, on a type, its generic parameters.
- `swift.member_scope` — `closed`, or `open` when the declaration carries an
  attribute, its body contains a freestanding macro expansion, or any member
  carries an attribute outside the **built-in attribute allowlist**.

On every Swift entity of a unit:
- `swift.file_scope` — `closed`, or `open` when the unit has:
  - a file-scope `#if` region that contains a declaration;
  - a file-scope freestanding macro expansion;
  - or a file-scope declaration carrying an attribute outside the allowlist.

A unit that records no Swift entity reports `confirmed_absence` only when its
file scope would read `closed`. When the file scope would read `open` and
nothing records it, the unit has no entity to carry the label. So the unit
reports no `confirmed_absence`, and it counts as unknown.

The **built-in attribute allowlist** holds attribute names that compile as the
compiler's own attribute even when a macro of that name is declared (Probe Q):
`available`, `discardableResult`, `inlinable`, `usableFromInline`. A name joins
it only with the same probe recorded. `MainActor` is not on it, because a
declared macro named `MainActor` wins.

### 3. ADR 018 condition 2, amended

Condition 2 also requires `swift.member_scope = closed`: no member of `T`
carries an attribute outside the allowlist. Probe R shows that an attached
`peer` macro on a member may introduce arbitrary names into the type. Such a
macro on another member of a closed `private` struct can add an overload of
`m`, and ADR 018 condition 5 checks attributes only on `m` and the caller.

This applies to the single-unit path too, so some ADR 018 facts become
unresolved. That direction is permitted.

The operator had this amendment applied on 2026-12-02, ahead of this record's
acceptance. ADR 018 condition 2 carries it with Probes Q and R. Under this
record it only gains the `swift.member_scope` label that the target-scope rule
reads.

### 4. Calls resolved within a target scope

A call inside a covered method is a `CALLS` fact for the target-scope rule
when all of these hold. The method sits either in the body of a top-level
`class` or `struct` `T`, or in an `extension` whose extended type is exactly
the bare identifier `T`. The call's unit has target scope `S`.

1. **The scope is closed.** Every Swift unit in `S` is current, and each one
   either records a Swift entity with `swift.file_scope = closed` or reports
   `confirmed_absence` with no entity. The manifest's `package` entity is
   current and reads `conventional`.
2. **`T` is declared exactly once in `S`.**
   - That is one current `class` or `struct` definition named `T`, at file
     scope, outside `#if`.
   - `enum` and `actor` stay out, because of ADR 018 rule 3.
   - `T` has `swift.supertypes = none` and `swift.member_scope = closed`.
3. **Every extension that may extend `T` is closed.** In `S`, these
   extensions may extend `T`:
   - every `extension` whose `swift.extended` contains `T`;
   - every `extension` whose `swift.extended` contains an alias name that
     reaches `T`.

   An alias name reaches `T` when some `typealias` anywhere in `S`, file-scope
   or nested, has that name and its `swift.aliased` reaches `T` transitively.
   That is an over-approximation that never misses an alias.

   Each of these extensions has `swift.supertypes = none` and
   `swift.member_scope = closed`. An extension declaring a conformance brings
   that protocol's extension members into lookup (ADR 018 Probe C), so it
   opens `T`.
4. **There is exactly one member named `m`.** Across `T`'s body and those
   extensions, `m` is the base name of exactly one recorded method and of no
   `swift.members` entry. Generic parameters count as members here, as in
   ADR 018.
5. **The target is visible.** If the target is `private` or `fileprivate`, it
   is in the caller's unit. A `private` member of another file's extension is
   invisible, and lookup moves on to a global (Probe O), so it is never a
   target.
6. **The ADR 018 call conditions hold.** These are:
   - the callee form: bare, `self.m`, or `Self.m`;
   - static and instance context;
   - no attribute on the caller or the target;
   - no closure, macro argument, `#if` around the call, or local binding of
     `m`.

   A call between `#if` and `#endif` inside a body is unresolved, because its
   compilation condition is not evaluated.

When the target sits in another unit, the fact's target is `.external`.
`swiftc` stops unqualified and `self.` lookup at a member of the enclosing type,
even when the argument does not fit (Probes J and J2), so a global function of
the same name in any file or imported module never competes.

An imported module cannot add members to `T` either:
- it cannot name an `internal` type;
- it cannot be imported back into the module that declares a `public` one;
- the only protocols that `class` and `struct` conform to implicitly cannot
  be extended (Sendable, Copyable, Escapable, BitwiseCopyable) or do not win
  lookup (AnyObject) (ADR 018 Probes E and I).

Probe N shows an extension of a public type in a dependent target leaving the
declaring target's call unchanged.

In a unit with a target scope, a call is a fact when either the ADR 018 rule
or this rule establishes it. Each fact's method text names its rule. Every
other call stays unresolved with a reason. New reasons name the missing
evidence:
- no target scope;
- a custom manifest;
- an unknown, open, or not-current unit, which the reason names;
- `T` declared twice;
- an open or conforming extension;
- several members named `m`;
- a member invisible from this file;
- an extended type that the target does not declare.

### 5. Dependencies and invalidation

An analyzer-side projection, `src/frontends/swift_modules.zig`, reads current
facts and labels to answer, for a scope and a type name:
- the scope's closure;
- `T`'s declaration;
- the extensions that may extend `T`;
- the merged members.

The analysis context hands the Swift frontend those answers with entity ids and
provider units, as `elixir.Context` does.

A caller declares a `DraftDependency` on these units:
- every unit that supplies `T`'s declaration;
- every unit with an extension it inspected;
- every unit with a typealias it inspected;
- the manifest unit.

It records the reader hints (`S`, `T`) and (`S`, `""`). `Upkeep` compares
`swift_modules` aspects before and after every unit addition, edit, removal,
and directory move. It reanalyzes hinted readers when any of these changes:
- a scope's unit set, closure inputs, or manifest layout;
- a type's declarations;
- the extensions that may extend it;
- their labels or methods.

A move changes target scope, so `recordRenames` marks every aspect of the
moved units' old and new scopes. The projection keeps only superset hints
between analyses.

### Not covered

These remain in Follow-up 026:
- calls inside `enum` and `actor`;
- top-level functions and global overload resolution;
- receiver calls (`x.m()`, `Other.m()`);
- `init` and property calls;
- protocol members and protocol extensions;
- extensions of imported types;
- calls across targets (`import Core`);
- custom manifests, Xcode projects, and other source roots;
- `#if` evaluation and macro expansion.

The `Package.swift` manifest's own calls stay uncovered top-level forms.

## Rationale

Swift's unit of name lookup is the module, and the module is what one target
compiles. Probe N builds a SwiftPM package. In it, a file under
`Sources/Core/sub/` extends a type declared in `Sources/Core/`, and the call
inside the type resolves to that extension. An extension of the same public
type in a dependent target does not change the call.

So the module surface of a conventional target is fully written in the files
under its directory. Once each of those files says, in the graph, everything
that can change a type's members, one target's member calls are as decidable
as ADR 018's closed private types. Each file says this through its extensions,
typealiases, member names, attributes, macros, and `#if`.

Every rule errs toward fewer facts:
- unknown units, file-scope `#if`, and macro hazards close nothing;
- aliases are over-approximated;
- conditional members count as competitors and are never targets.

The cost is coverage, which follows Follow-up 026's acceptance direction:
- modules with `@MainActor` or other custom attributes at file scope have no
  target-scope facts;
- so do modules with file-scope `#if` around declarations;
- so do modules with an undecodable unit.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Preserved.
   - The projection reads only current facts and labels.
   - `frontend.swift` checks every condition before it records a fact.
   - `reconcile` re-validates every `ExternalTarget`.
   - No text match or file listing outside the graph creates a relationship.
2. **Nodes as entities, not chunks.** Preserved.
   - `extension`, `typealias`, and `package` are declarations written in
     source.
   - Merging same-header extension blocks of one unit follows the declared
     header, not a text window.
   - Target scopes are analysis context, not nodes.
3. **Facts, unresolved, and approximate stay distinct.** Preserved. Every
   condition that fails yields an unresolved call with a reason naming the
   missing evidence. No approximate assertion is added.
4. **Stable semantic identity.** Preserved.
   - Extension identity is its unit and normalized header, so editing a body or
     reordering blocks keeps it, and changing the header is an observable loss.
   - Methods keep ADR 018 signatures.
5. **Incrementality and consistent observation.** Preserved. Provider
   dependencies and scope and type aspects reanalyze only hinted readers when
   a unit, a manifest, or a move changes what they read. Snapshots stay
   atomic.
6. **Language frontends preserve meaning.** Preserved.
   - Target layout, extension, alias, member-scope, and file-scope meaning stay
     in `swift.*` labels.
   - No shared-core `module`, `IMPORTS`, or kind is admitted.
7. **Consumers do not define the model.** Preserved. MCP renders the new roles
   and calls with no schema change.
8. **Local operation without mandatory source-data transmission.** Preserved.
   No SwiftPM, Xcode, or compiler process runs during indexing, and nothing
   leaves the machine. The probes ran locally once.

## Consequences

- Calls between methods of `internal`, `public`, `package`, and `open` classes
  and structs become facts within conventional SwiftPM targets. Calls from their
  same-target extension methods become facts too.
- Each new role adds a capability role, and its own identities:
  - `extension` and `typealias` are recorded where they previously appeared as
    `unsupported_construct`;
  - `Package.swift` units record a `package` entity instead of
    `confirmed_absence`.
- Some ADR 018 facts become unresolved under amended condition 2.
- Swift units read other units through the projection for the first time, so a
  Swift edit can reanalyze other Swift units of its target.
- The scan policy and identity vectors do not change. There is no shared-core
  kind, persistence, or semantic contract version.

## Verification Evidence And Planned Checks

### Evidence before proposal

All probes ran on 2026-12-01 with `Apple Swift version 6.4.2`
(`swiftlang-6.4.2.1.9`). The `Package.swift` build used the same toolchain's
SwiftPM, offline.

- **Probe J:** Three files of one module:
  - `struct Box { func run() -> String { pick() } }`;
  - `extension Box { func pick() -> Int }` in a second file;
  - `func pick() -> String` in a third.

  It failed with `cannot convert return expression of type 'Int' to return
  type 'String'`. The extension member shadowed the global in another file.
- **Probe J2:** `struct Crate { func pick(_ n: Int) -> Int; func run() -> String { pick("x") } }`
  beside `func pick(_ s: String) -> String` failed to typecheck. Lookup
  stopped at the member of an `internal` type.
- **Probe O:** `struct Box { func run() -> String { pick() } }` with a global
  `func pick() -> String`, and another file's
  `extension Box { private func pick() -> Int }`, compiled and printed
  `global`. The other file's `private` member was invisible.
- **Probe M:** `extension Probe.Box` in another file of module `Probe`
  typechecked and supplied `Box`'s member. A module-qualified extended type
  names the type.
- **Probe N:** A SwiftPM package with targets `Core` and `Tool`, where `Tool`
  depends on `Core`:
  - `Sources/Core/Box.swift` holds `public struct Box` calling `pick()`;
  - `Sources/Core/sub/More.swift` holds `extension Box { func pick() -> Int { 41 } }`;
  - `Sources/Tool/main.swift` holds `extension Box { public func pick() -> String }`.

  It built and printed `41 tool-ext`. A subdirectory file belongs to its
  target, and a dependent target's extension does not change the declaring
  target's call.
- **Probe Q:** In one file, a declared
  `@attached(peer, names: arbitrary) macro <name>()` sat beside a member
  `@<name> func f()`.
  - For `discardableResult`, `available`, `inlinable`, and
    `usableFromInline`, compiling raised no macro-expansion error, so the
    built-in attribute won.
  - For `MainActor` and `Custom`, compiling failed with `external macro
    implementation type ... could not be found`, so the macro was bound.
- **Probe R:** The same `peer` macro with `names: arbitrary` failed on a
  file-scope function with `'peer' macros are not allowed to introduce
  arbitrary names at global scope`. On a struct member it raised only the
  missing-plugin error. So a member macro may add arbitrary member names.

### Not probed

- Whether a file-scope freestanding or `peer` macro can expand to an
  `extension` was not probed: no macro implementation can be built offline.
  The compiler's diagnostic table contains `macro expansion cannot introduce
  %kindonly0`, but the kinds it covers were not confirmed. Section 2 treats
  both as file-scope hazards, so the answer cannot create a fact.
- SwiftPM's treatment of an undeclared directory under `Sources/` was not
  probed. Section 1 does not depend on it.

### Planned checks

Plan 025 must add tests proving:
- manifest reading:
  - `conventional` and `custom` (`path:`, `sources:`, `exclude:`, `#if`, two
    bindings, no literal name);
  - `.package(path:)` stays conventional;
  - the nearest manifest decides;
- target scopes: `Sources/<X>` and `Tests/<X>` with subdirectories; no scope
  for other roots, Xcode-shaped trees, and custom manifests;
- `extension`, `typealias`, and `package` entities, labels, and identities:
  - merged same-header blocks;
  - a header edit as identity loss, and a body edit or block reorder as
    preserved;
- amended condition 2: a member with `@Custom` or `@MainActor` opens a private
  type, and allowlisted attributes do not;
- positive facts across files:
  - a type and its extension in another file;
  - a module-qualified extension;
  - `self.` and `Self.` forms;
  - calls from an extension method;
  - a target in a subdirectory;
- every negative case stays unresolved with its reason:
  - each closure input (an unknown, open, or not-current unit, a custom
    manifest);
  - `T` declared twice;
  - a conforming or attributed extension;
  - an alias chain reaching `T`;
  - an overload in another file's extension;
  - a conditional member;
  - an invisible `private` target;
  - `enum` and `actor`;
  - extensions of undeclared types;
  - calls across two targets;
- incremental results equal a fresh index after:
  - provider extension addition, edit, and removal;
  - manifest edits;
  - hazard appearance and removal;
  - moves between targets.

The end-to-end fixture package is compiled once with `swift build` offline.
Its result is recorded in the plan's progress log, and indexing never runs the
toolchain.
