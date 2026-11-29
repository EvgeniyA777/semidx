---
title: "Add a minimal Swift frontend"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-11-28"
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

This record proposes that slice and its dependency: the pinned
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

**Identity and signatures.** Swift overloads functions and methods by external
argument labels, parameter count, parameter types, and return type. Every
covered `function` and `method` carries a normalized signature in
`identity.signature` encoding the function name, external parameter labels, and
written parameter types (for example `greet(to:String)`, `helper(_:String)`,
`open()`). Editing a body or internal parameter name preserves identity;
changing an argument label, parameter type, or count is identity loss. Type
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

Swift has two language rules that make single-unit call resolution strictly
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
   global functions of the same name — even when the caller expects a different
   return type.

Under those rules, a `call_expression` inside a covered method of a covered
top-level `class`, `struct`, `enum`, or `actor` `T` is a `CALLS` **fact**
targeting `T`'s covered method `m` **only when all of the following hold**:

1. `T` is declared `private` or `fileprivate` (so no other file or module can
   extend `T`).
2. `T` declares no inheritance or protocol conformances
   (`inheritance_specifier` absent), carries no attributes (`@` attached macros,
   `@dynamicMemberLookup`, `@dynamicCallable`, `@resultBuilder`), and the unit
   contains no `extension` targeting `T` and no `#if` conditional compilation
   directive.
3. The enclosing method and target method share the same instance vs type
   context (both instance methods, or both `static`/`class` methods).
4. The callee is either:
   - a bare `simple_identifier` `m`, or
   - `self.m` (for instance methods) or `Self.m` (for `static`/`class` methods).
5. `T` declares **exactly one** covered method with base name `m` (no overloads
   of `m` in `T`, ruling out parameter-type, label, and return-type overload
   ambiguity inside `T`), and `T` declares no property, enum case, subscript,
   nested type, or uncovered member of name `m`.
6. For a bare call `m(...)`: no local binding anywhere in the enclosing method
   (parameters, `let`/`var` bindings, `if let`/`guard let`/`while let`, `for`
   patterns, `catch` bindings, `switch` value bindings, closure parameters, or
   nested `func` declarations) has name `m`, and the call does not sit inside a
   closure (`lambda_literal`) whose capture or builder context could introduce
   a shadow (actually: local binding collection covers closure parameters, and
   Swift closures do not carry implicit receiver `self` from external DSL types
   except via `@resultBuilder`, which is excluded by condition 2 — still,
   skipping calls inside closures that shadow `self` or tracking closure
   parameters conservatively keeps this airtight).

Every other call is recorded as an **unresolved** `CALLS` relationship with its
structured designator ([ADR 010](010_designator_is_a_structured_name.md)) and
specific explanation:

- a bare or `self.`/`Self.` call inside a non-private (`internal`, `public`,
  `open`, `package`) type (another file or module may extend the type);
- a bare call inside a top-level `func` (another file in the same module may
  declare or overload the function without `import`);
- a call inside a type with inheritance/conformances, attributes, `#if`, or a
  same-file `extension`;
- an overloaded member base name in `T`, static/instance context mismatch, or
  locally shadowed bare name;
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
`unsupported_construct` diagnostics; comments are skipped silently. A unit with
parse errors yields `analysis_failed`, and a unit with no covered definition
yields `confirmed_absence`.

### The boundary of exactness

Every `CALLS` fact under conditions 1–6 is decided solely from one `.swift`
unit and proved airtight against Swift's compiler lookup rules. Any unit using
Swift attached macros (`@Observable`, `@MainActor`, etc.) on a type or `#if`
conditional compilation withdraws facts on that type rather than guessing macro
expansions or active compilation conditions.

## Rationale

Swift's compilation unit is the **module** (multiple `.swift` files merged
without `import`, including `extension` declarations spread across files) plus
return-type overloading. As `swiftc 6.4.2` Probes 1–4 demonstrated, resolving
calls inside an `internal` or `public` type — or between top-level functions —
from one `.swift` file alone can fabricate false facts whenever another file in
the module adds an extension or overload. Keeping single-unit facts strictly
within `private`/`fileprivate` closed types gives every Swift repository full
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
   compiler-verified closed-type calls become facts; all open-world module and
   extension calls stay unresolved with explicit reasons; uncovered forms yield
   diagnostics; no approximate assertions are emitted.
4. **Stable semantic identity.** Preserved. Identity uses unit scope, language,
   role, name, normalized label+type signature (for callables), and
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
- Calls inside `internal`/`public`/`open`/`package` types and top-level
  functions stay unresolved in this first slice (still queryable as unresolved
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

### Planned checks

Plan 021 must add tests proving:

- `.swift` maps to Swift and `.swiftinterface`/`.m`/`.h` do not; `.build`,
  `.swiftpm`, and `DerivedData` are excluded;
- `tree-sitter-swift` loads at runtime ABI and parses external-scanner syntax
  (multiline strings, nested block comments, trailing closures, node shapes);
- top-level `class`, `struct`, `enum`, `actor`, `protocol`, `function`, and
  direct `method` definitions, roles, normalized label+type signatures,
  `DEFINES`, and `swift.*` labels; `extension`, `init`, properties, and `#if`
  reported as unsupported;
- bare and `self.`/`Self.` calls inside a closed `private`/`fileprivate` type
  resolve as `CALLS` facts;
- every negative case stays unresolved with its own reason: non-private types,
  top-level functions, types with inheritance/conformances, types with `@`
  attributes, units with `#if` or a same-file `extension` of the type,
  overloaded member base names, static/instance mismatch, local bindings and
  nested `func`, arbitrary member calls (`receiver.m()` with `qualifier = null`),
  and computed callees (empty name);
- body and internal parameter-name edits preserve identity, label/parameter-type
  changes and type renames lose identity, broken parses leave prior claims
  stale, and two `.swift` files never resolve calls across each other.
