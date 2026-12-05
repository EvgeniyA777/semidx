---
title: "Add a minimal Swift frontend"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-02"
---

# 018: Add A Minimal Swift Frontend

## Feature Or Dependency

The operator asked on 2026-11-28 to plan Swift onboarding in the shape of the
minimal Python, Elixir, and Kotlin slices
([ADR 015](015_add_minimal_python_frontend.md),
[ADR 016](016_add_minimal_elixir_frontend.md),
[ADR 017](017_add_minimal_kotlin_frontend.md)): top-level types and functions,
direct methods, `DEFINES` containment, and exact single-unit `CALLS` facts, with
everything else reported as unsupported or unresolved. semidx has no Swift
frontend today, so every `.swift` file is invisible: it is not a source unit,
produces no diagnostic, and no tool can say anything about it.

This record adopts that slice and its dependency: the pinned
`alex-pinkus/tree-sitter-swift` grammar at release tag
`0.7.4-with-generated-files` (commit
`82bb3a533e0801fd2bbaa11dc49676e10bf41948`), compiled from local C sources under
[ADR 002](002_local_tree_sitter_parser_dependency.md). Upstream `main` does not
commit `src/parser.c`; pinning the `-with-generated-files` release commit gives
pre-generated `src/parser.c` (ABI 14, accepted by the local runtime ABI 13–15)
and a C-only external scanner (`src/scanner.c`, including only
`tree_sitter/parser.h`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`, and
`<wctype.h>`), which `build.zig` already compiles offline with no Node.js or
`tree-sitter` CLI build dependency.

The implementation plan is
[021: Minimal Swift Frontend](../plans/021_minimal_swift_frontend.md).

## Decision

### Source units and parsing

- A file whose name ends in `.swift` is a Swift source unit (including
  `Package.swift`, whose top-level manifest calls are reported as uncovered
  forms like any other top-level expression). Interface files
  (`.swiftinterface`) and Objective-C files (`.m`, `.mm`, `.h`) are not source
  units in this slice.
- The parser is `alex-pinkus/tree-sitter-swift` pinned by full commit id from
  `0.7.4-with-generated-files` in `scripts/setup-tree-sitter-grammars.sh`,
  listed in `build.zig`'s `grammar_checkouts`, compiled with its external
  scanner, and reached only through `src/frontend/tree_sitter.zig`. Build and
  index never fetch it.
- The scan's default excluded directories gain Swift Package Manager's `.build`
  and `.swiftpm` directories and Xcode's `DerivedData`. This is scan policy, not
  degradation, and changes every `source_state_id` computed under the default
  policy once.

### Definitions

The Swift frontend (producer `frontend.swift`) records, as `definition` facts:

- top-level `class`, `struct`, `enum`, and `actor` declarations directly in
  `source_file`, roles `class`, `struct`, `enum`, and `actor`;
- top-level `protocol` declarations directly in `source_file`, role `protocol`;
- top-level `func` declarations directly in `source_file`, role `function`;
- direct `func` declarations inside the body of a covered top-level `class`,
  `struct`, `enum`, or `actor` (`class_body` / `enum_class_body`), and direct
  `protocol_function_declaration` requirements inside a covered top-level
  `protocol` (`protocol_body`), role `method` with `container_path` naming the
  enclosing type.

In `tree-sitter-swift`, `class`, `struct`, `enum`, `actor`, and `extension` all
parse as `class_declaration`, distinguished by their anonymous declaration
keyword token via `childAt`. Top-level `extension` declarations do not introduce
a new type — they augment an existing type that may live in another file or
module — so they are reported as `unsupported_construct` rather than recorded as
type definitions.

**Identity and signatures.** Swift overloads functions and methods by:
- external argument labels;
- parameter count and parameter types;
- return type;
- `async`;
- `static`/`class` versus instance.

`func decode() -> Int` and `func decode() -> String`, and `static func n()` and
`func n()`, compile side by side in one type. Every covered `function` and
`method` carries a normalized signature in `identity.signature` with these
parts, in order:
- a `static ` prefix for `static` and `class` methods;
- the function name;
- the external parameter labels and written parameter types;
- ` async` when the function is `async`;
- `->` and the written return type, omitted when there is none.

Examples: `greet(to:String)->String`, `helper(_:String)`, `open()`,
`static make()->Self`, `load() async->Data`. Editing a body or internal
parameter name preserves identity. Changing an argument label, parameter type,
count, return type, `async`, or `static` is identity loss. If two covered
callables of one container still produce the same name and signature (for
example overloads that differ only in generic constraints), neither becomes a
definition. Both are reported in one `unsupported_construct` diagnostic that
names the collision, so the graph never holds two entities with the same
identity. Two covered types of one name in one file are withheld the same way,
together with their methods, because a method's identity carries only its
type's name. Type
identity (`class`, `struct`, `enum`, `actor`, `protocol`) carries no signature;
renaming a type loses identity for the type and its direct methods via the
existing same-slot/same-name-elsewhere reporting.

Swift vocabulary stays in the `swift` extension namespace:

- `swift.construct` — `class`, `struct`, `enum`, `actor`, `protocol`, `func`;
- `swift.access` — `open`, `public`, `package`, `internal` (default when
  omitted), `fileprivate`, or `private`;
- `swift.supertypes` — `none` or `declared` (whether any
  `inheritance_specifier` is present on a covered type);
- `swift.static` — `true` on `static` or `class` methods;
- `swift.async` — `true` on `async` functions/methods;
- `swift.throws` — `true` on `throws`/`rethrows` functions/methods.

No shared-core kind is admitted, and no `IMPORTS` is recorded.

Relationships: `file DEFINES class|struct|enum|actor|protocol|function`, and
`class|struct|enum|actor|protocol DEFINES method`.

### Calls

Every `call_expression` inside the `function_body` of a covered top-level
function or direct method is recorded as a `CALLS` relationship, except calls
inside nested type declarations (`class_declaration`, `protocol_declaration`)
inside a function body, which are reported as unsupported constructs and not
walked.

Swift has three language rules that make single-unit call resolution strictly
narrower than Python or Elixir (verified below with `swiftc 6.4.2`):

1. **Module-wide extensions and return-type overloading.** All `.swift` files
   in one module share a namespace with no `import`, and any other file in the
   module (or an imported module for `public`/`open` types) can add
   `extension T` introducing overloaded methods with a different return type or
   defaulted parameter that win overload resolution depending on call-site type
   context. Top-level functions in other files of the same module can likewise
   overload even a `private func` in the current file by return type or
   argument labels.
2. **Closed visibility of `private` / `fileprivate` types.** No other file can
   write `extension T` for a `private` or `fileprivate` top-level type `T`, and
   `swiftc` enforces that a member on `self` completely shadows module-level
   global functions of the same name, even when the caller expects a different
   return type or passes an argument the member cannot accept.
3. **Implicit conformances.** Some types conform to a protocol that no
   inheritance clause names. A payload-free `enum` conforms to `Equatable` and
   `Hashable`, and every `actor` conforms to `Actor`. Another file can extend
   those protocols, and the extension's members join the type's member lookup.
   A `private` enum or actor is therefore not closed. The implicit conformances
   of a `struct` or `class` are not a gap:
   - `Sendable`, `Copyable`, `Escapable`, and `BitwiseCopyable` cannot be
     extended;
   - with an `extension AnyObject` in another file, the member still shadows
     it.

Under those rules, a `call_expression` inside a covered method of a covered
top-level `class` or `struct` `T` is a `CALLS` **fact** targeting `T`'s covered
method `m` **only when all of the following hold**:

1. `T` is a `class` or `struct` declared `private` or `fileprivate` (so no other
   file or module can extend `T`). Calls in an `enum` or `actor` are never facts
   in this slice, because of rule 3 above.
2. `T` declares no inheritance or protocol conformances
   (`inheritance_specifier` absent), carries no attributes (`@` attached macros,
   `@dynamicMemberLookup`, `@dynamicCallable`, `@resultBuilder`), and its body
   contains no freestanding macro expansion (`#name(...)`), which could add
   members. No member of `T`, conditional members included, carries an
   attribute other than `@available`, `@discardableResult`, `@inlinable`, or
   `@usableFromInline`, which compile as built-in attributes even beside a
   macro of the same name (Probe Q). Any other attribute may name an attached
   `peer` macro, which may add members of any name to `T` (Probe R). This
   clause was added on 2026-12-02; it narrows facts only. The unit contains
   no `extension` naming `T` and no `#if`
   conditional compilation directive. If the unit declares any `typealias`, at
   top level or nested, the unit contains no `extension` at all. An
   `extension B` of a `typealias B = T` extends `T` itself (Probe H), and
   this slice does not resolve alias chains. The unit contains no top-level
   freestanding macro expansion either. That exclusion is conservative and
   unprobed.
3. The enclosing method and target method share the same instance vs type
   context (both instance methods, or both `static`/`class` methods).
4. The callee is either:
   - a bare `simple_identifier` `m`, or
   - `self.m` (for instance methods) or `Self.m` (for `static`/`class` methods).
5. `T` declares **exactly one** covered method with base name `m` (no overloads
   of `m` in `T`, ruling out parameter-type, label, and return-type overload
   ambiguity inside `T`), and `T` declares no property, enum case, subscript,
   nested type, or uncovered member of name `m` (including callables dropped
   for a signature collision). Neither `m` nor the enclosing caller method
   carries an attribute (`@available`, `@objc`, `@_disfavoredOverload`, ...).
   On the caller, an `@attached(body)` function-body macro (SE-0415) can
   replace the body that contains the call. On `m`, the exclusion is
   conservative and unprobed.
6. The call does not sit inside a closure (`lambda_literal`). For a bare call
   `m(...)`, no local binding anywhere in the enclosing method is named `m`.
   That covers parameters, `let`/`var` bindings, `if let`/`guard let`/
   `while let`, `for` patterns, `catch` bindings, `switch` value bindings, and
   nested `func` declarations.

A call inside a closure is unresolved even when nothing in the unit seems to
shadow `m`. A closure parameter or capture list can bind `m`, and a closure
passed to a function from another file can be a result builder or carry another
`self`. This slice does not model either case. A call in the arguments of a
freestanding macro expansion is unresolved for the same reason: the macro may
rewrite it. Conditions 5 and 6 over-approximate the names in play. A generic
parameter of `T` counts as a member of `T`, and a generic parameter of the
calling method counts as a local binding, because `m()` may construct it. A
wrapped property `x` also counts as `_x` and `$x`.

A fact names the declaration selected by static resolution, as the Java
frontend's call facts do. Overriding in a subclass and dynamic dispatch are not
recorded.

Every other call is recorded as an **unresolved** `CALLS` relationship with its
structured designator ([ADR 010](010_designator_is_a_structured_name.md)) and
specific explanation:

- a bare or `self.`/`Self.` call inside a non-private (`internal`, `public`,
  `open`, `package`) type (another file or module may extend the type);
- a bare or `self.`/`Self.` call inside an `enum` or `actor` of any access level
  (an implicit conformance may bring in members from another file's protocol
  extension);
- a bare or `self.`/`Self.` call inside a closure;
- a bare call inside a top-level `func` (another file in the same module may
  declare or overload the function without `import`);
- a call inside a type with inheritance/conformances, attributes, a
  freestanding macro expansion in its body, `#if`, a same-file `extension`
  naming it, or any same-file `extension` when the unit declares a
  `typealias`;
- an overloaded member base name in `T`, an attributed target member or caller
  method,
  static/instance context mismatch, or locally shadowed bare name;
- a member call `receiver.m(...)` (other than covered `self.m`/`Self.m`),
  recorded with `name = "m"` and `qualifier = null` because nothing in one unit
  establishes whether `receiver` is a value, type, enum, or module;
- a computed callee (`make()()`), implicit member expression (`.foo()`), or
  macro invocation (`#macro(...)`), recorded with an empty designator name
  (or `foo` with no qualifier for `.foo()`, unresolved as implicit member).

### Not covered

`extension` declarations, `init`/`deinit`/`subscript`, stored and computed
properties (`property_declaration`), `typealias`, `associatedtype`, `operator`,
`precedencegroup`, nested types, Swift macros (`#...` / `@...`), `#if`
conditional compilation blocks, `REFERENCES`, cross-file module and extension
merging, `Package.swift` target discovery, and Xcode project files. Uncovered
top-level and type-body declarations are reported per kind as
`unsupported_construct` diagnostics; comments are skipped silently.
Declarations between `#if` and `#endif` are not recorded, because their
compilation condition is not evaluated. A unit with
parse errors yields `analysis_failed`, and a unit with no covered definition
yields `confirmed_absence`.

### The boundary of exactness

Every `CALLS` fact under conditions 1–6 is decided solely from one `.swift`
unit. Its evidence is the compiler probe set below, which is not a proof of
Swift's lookup rules. The first proposal of this record claimed airtightness.
Review refuted that with implicit conformances, the one gap found so far, and
this revision closes it by excluding `enum` and `actor`. A type that carries a
Swift attached macro (`@Observable`, `@MainActor`, etc.) or contains a
freestanding macro expansion has no facts. A unit with `#if` conditional
compilation has none either. Neither macro expansions nor active compilation
conditions are guessed.

## Rationale

Swift's compilation unit is the **module** (multiple `.swift` files merged
without `import`, including `extension` declarations spread across files) plus
return-type overloading. As `swiftc 6.4.2` Probes 1–4 demonstrated, resolving
calls inside an `internal` or `public` type — or between top-level functions —
from one `.swift` file alone can fabricate false facts whenever another file in
the module adds an extension or overload. Probes C and D show that the same
holds for a `private` enum or actor, through an extension of a protocol the type
conforms to implicitly. Keeping single-unit facts strictly within
`private`/`fileprivate` closed classes and structs gives every Swift repository full
definition discovery, outlines, and unresolved-mention lookup immediately with
zero false facts, while motivating a clean follow-up ADR for Swift
target/module-scoped indexing (reading `Package.swift` target roots or explicit
module boundaries to merge extensions and resolve `internal` calls with unit
dependencies).

Pinning `0.7.4-with-generated-files` satisfies ADR 002's offline C-source
requirement without adding Node.js or `tree-sitter generate` to the build.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Preserved. Facts come only from
   `frontend.swift` under the rules above; no text search or cross-file name
   matching creates relationships.
2. **Nodes as entities, not chunks.** Preserved. Types, protocols, functions,
   and methods are `definition` entities; ranges are evidence.
3. **Facts, unresolved, and approximate stay distinct.** Preserved. Only
   calls in closed `private` classes and structs become facts; all open-world module and
   extension calls stay unresolved with explicit reasons; uncovered forms yield
   diagnostics; no approximate assertions are emitted.
4. **Stable semantic identity.** Preserved. Identity uses unit scope, language,
   role, name, normalized signature (for callables), and
   containment, never ranges or parse node ids.
5. **Incrementality and consistent observation.** Preserved. Every fact is
   decided from one unit with no declared dependencies; edits reanalyze one
   unit through reconciliation and publish consistent snapshots.
6. **Language frontends preserve meaning.** Preserved. Swift constructs
   (`struct`, `enum`, `actor`, `protocol`) and modifiers (`swift.access`,
   `swift.static`, `swift.async`, `swift.throws`, `swift.supertypes`) stay in
   the `swift` extension namespace; the core gains only a language enum arm.
7. **Consumers do not define the model.** Preserved. MCP tools derive `swift`
   from `model.Language`.
8. **Local operation without mandatory source-data transmission.** Preserved.
   The `-with-generated-files` grammar commit is fetched once by the setup
   script; all builds, scans, and queries stay local.

## Consequences

- `.swift` files under `--root` become source units and MCP `language` filters
  accept `swift`.
- Adding `.build`, `.swiftpm`, and `DerivedData` to
  `default_excluded_directories` changes every `source_state_id` computed under
  the default policy once; pinned vectors are recomputed in Stage 3. All three
  names are Swift/Xcode-specific.
- `tree-sitter-swift/src/parser.c` is ~23.1 MB of generated C, adding one-time
  cold C compile cost (cached thereafter by `zig build`).
- Calls inside `internal`/`public`/`open`/`package` types, inside any `enum` or
  `actor`, inside closures, and in top-level functions stay unresolved in this
  first slice (still queryable as unresolved
  mentions via `semidx_references`); a follow-up tracks Swift module/target and
  extension resolution.
- This decision does not admit `extension` merging, `init`/properties as
  entities, `REFERENCES`, `module`, `IMPORTS`, `Package.swift` parsing,
  persistence, or a semantic contract version.

## Verification Evidence And Planned Checks

### Evidence before acceptance

Checked on 2026-11-28 against:

1. `alex-pinkus/tree-sitter-swift` tag `0.7.4-with-generated-files`
   (`82bb3a533e0801fd2bbaa11dc49676e10bf41948`):
   - `src/parser.c` declares `#define LANGUAGE_VERSION 14`, compatible with the
     local runtime (ABI 13–15).
   - `src/scanner.c` is C-only (`tree_sitter/parser.h`, `<stdio.h>`,
     `<stdlib.h>`, `<string.h>`, `<wctype.h>`).
   - Parsed a representative Swift sample through the local `tree-sitter` CLI
     and confirmed exact node shapes: `class_declaration` covers `class`,
     `struct`, `enum` (`enum_class_body`), `actor`, and `extension`
     (`user_type` name); `protocol_declaration` uses `protocol_body` and
     `protocol_function_declaration`; `function_declaration` reuses the `name`
     field for both its `simple_identifier` name and its `user_type` return
     type (so the frontend must read the `simple_identifier` child directly);
     `parameter` carries optional `external_name` and `name`; `call_expression`
     wraps `simple_identifier` or `navigation_expression` plus `call_suffix`.

2. `Apple Swift version 6.4.2` (`swiftc -typecheck` two-file module probes):
   - **Probe 1:** `struct Box { func helper() -> Int; func run() -> Int { helper() } }`
     with another file `extension Box { func helper(x: Int = 0) -> Int }`
     typechecked with zero errors.
   - **Probe 2:** `struct Box { func helper() -> Int }` with another file
     `extension Box { func helper() -> String }` typechecked with zero errors
     (cross-file return-type overloading on a non-private type).
   - **Probes 3 & 4:** `private func ghelper() -> Int` in file 1 with
     `func ghelper() -> String` in file 2 and `func grun() -> String { ghelper() }`
     in file 1 typechecked with zero errors — the call resolved to file 2's
     function past file 1's `private func`.
   - **Probe A:** `private struct PBox { func helper() -> Int; func run() -> String { helper() } }`
     with another file `func helper() -> String` failed to compile (`cannot
     convert return expression of type 'Int' to return type 'String'`), proving
     that a member of a `private` type completely shadows module-level globals
     even on return-type mismatch.
   - **Probe B:** `private func helper() -> Int` inside `struct Box` with
     `extension Box { func helper() -> Int }` in another file failed with
     `invalid redeclaration of 'helper()'`.

3. Pre-implementation review, 2026-11-29, same compiler. The first proposal
   allowed `enum` and `actor` and called conditions 1–6 airtight; Probes C and
   D refute that
   ([progress log](../reports/021_minimal_swift_frontend_progress.md)):
   - **Probe C:** `private enum E { case a; func m() -> Int; func run() -> String { m() } }`
     with another file `extension Hashable { func m() -> String { "ext" } }`
     compiled, and `E.a.run()` printed `ext`. The same holds for `Equatable`.
     A second reviewer saw the same with `self.pick("x")` against a member
     `pick(_ n: Int)` and `extension Hashable { func pick(_ s: String) }`.
   - **Probe D:** `private actor A { func m() -> Int; func run() -> String { m() } }`
     with another file `extension Actor { func m() -> String }` typechecked,
     so the member did not shadow the extension.
   - **Probe E:** For the same `private struct`, `extension Sendable`,
     `extension Copyable`, `extension Escapable`, and
     `extension BitwiseCopyable` in another file each failed with
     `cannot extend protocol`. For a `private class`, `extension AnyObject` did
     not shadow the member: the call still failed on the member's return type.
   - **Probe F:** A `private struct` and a `private class` with
     `pick(_ n: Int)` calling `pick("y")` and `self.pick("x")`, against another
     file's `func pick(_ s: String)`, failed to typecheck. Unqualified and
     `self.` lookup stop at the member even when the argument does not fit.
   - **Probe G:** One type with `func decode() -> Int` and
     `func decode() -> String`, and one with `static func n()` and `func n()`,
     typechecked. Both pairs collided under the first proposal's signature, so
     the signature now carries return type and `static`.

4. Second pre-implementation review, 2026-11-29, same compiler
   ([progress log](../reports/021_minimal_swift_frontend_progress.md)):
   - **Probe H:** One file declared
     `private struct Box { func pick(_ n: Int) -> String; func run() -> String { self.pick("x") + "|" + pick("y") } }`,
     `private typealias B = Box`, and
     `extension B { func pick(_ s: String) -> String { "alias-ext" } }`. It
     compiled and printed `alias-ext|alias-ext`, and a rerun reproduced it.
     Condition 2 as first written looked only for `extension Box`, so it
     missed this case.
   - **Probe I:** A `private class C` calling `self.pick("x")` against
     another file's `extension AnyObject { func pick(_ s: String) }` failed
     to typecheck. `extension AnyObject` does not win even when the member's
     argument does not fit.
   - The review also noted that condition 5 checked attributes on `m` but not
     on the caller. An `@attached(body)` macro on the caller can replace its
     body. Condition 5 now covers the caller. No body-macro probe was run.

5. Post-closure review, 2026-12-02, same compiler. The probes were run for
   [ADR 022](022_swift_member_calls_within_swiftpm_targets.md), which records
   them in full:
   - **Probe Q:** a declared
     `@attached(peer, names: arbitrary) macro <name>()` sat beside a member
     `@<name> func f()`. The member compiled with no expansion error for
     `available`, `discardableResult`, `inlinable`, and `usableFromInline`,
     so the built-in attribute won. For `MainActor` and `Custom`, compiling
     failed with `external macro implementation type ... could not be found`,
     so the macro was bound.
   - **Probe R:** the same macro on a file-scope function failed with
     `'peer' macros are not allowed to introduce arbitrary names at global
     scope`. On a struct member it raised only the missing-plugin error. So a
     macro on another member of a closed type may add an overload of `m`,
     which condition 5's attribute checks on `m` and the caller did not cover.
     Condition 2 now covers every member.

### Planned checks

Plan 021 must add tests proving:

- `.swift` maps to Swift and `.swiftinterface`/`.m`/`.h` do not; `.build`,
  `.swiftpm`, and `DerivedData` are excluded;
- `tree-sitter-swift` loads at runtime ABI and parses external-scanner syntax
  (multiline strings, nested block comments, trailing closures, node shapes);
- top-level `class`, `struct`, `enum`, `actor`, `protocol`, `function`, and
  direct `method` definitions, roles, normalized signatures (labels, types,
  `static`, `async`, return type), `DEFINES`, and `swift.*` labels.
  `extension`, `init`, properties, and `#if` are reported as unsupported.
  `decode()->Int` and `decode()->String`, and `static n()` and `n()`, are
  distinct entities. A same-signature pair produces one collision diagnostic
  and no definition;
- bare and `self.`/`Self.` calls inside a closed `private`/`fileprivate`
  `class` or `struct` resolve as `CALLS` facts, including calls with
  arguments;
- every negative case stays unresolved with its own reason:
  - non-private types;
  - `private` `enum` and `actor` types, including the Probe C shape;
  - calls inside closures;
  - top-level functions;
  - types with inheritance or conformances, `@` attributes, or a freestanding
    macro expansion in the body;
  - units with `#if` or a same-file `extension` of the type;
  - the Probe H shape (`typealias B = Box` plus `extension B`), and any
    `extension` in a unit that declares a `typealias`;
  - overloaded member base names, including a callable dropped for a
    signature collision;
  - attributed target members and attributed caller methods;
  - static/instance mismatch;
  - local bindings and nested `func`;
  - arbitrary member calls (`receiver.m()` with `qualifier = null`);
  - computed callees (empty name);
- body and internal parameter-name edits preserve identity. Label,
  parameter-type, return-type, `async`, and `static` changes and type renames
  lose identity. Broken parses leave prior claims stale. Two `.swift` files
  never resolve calls across each other.
