---
title: "Add a minimal Kotlin frontend"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-11-28"
---

# 017: Add A Minimal Kotlin Frontend

## Feature Or Dependency

The operator asked on 2026-11-28 to plan Kotlin onboarding in the shape of the
minimal Python and Elixir slices
([ADR 015](015_add_minimal_python_frontend.md),
[ADR 016](016_add_minimal_elixir_frontend.md)): top-level types and functions,
direct methods, `DEFINES` containment, and exact single-unit `CALLS` facts, with
everything else reported as unsupported or unresolved. semidx has no Kotlin
frontend today, so every `.kt` file is invisible: it is not a source unit,
produces no diagnostic, and no tool can say anything about it.

This record proposes that slice and its dependency: the pinned
`tree-sitter-grammars/tree-sitter-kotlin` grammar (`v1.1.0`, commit
`77dd60ea0a9003ce062c9728a513ffe1aaff8c82`), compiled from local C sources under
[ADR 002](002_local_tree_sitter_parser_dependency.md). The checkout ships
generated `src/parser.c` (ABI 14, accepted by the local runtime ABI 13–15) and a
C-only external scanner (`src/scanner.c`, including only `tree_sitter/parser.h`,
`<string.h>`, and `<wctype.h>`), which `build.zig` already compiles whenever a
pinned checkout provides one.

The implementation plan is
[020: Minimal Kotlin Frontend](../plans/020_minimal_kotlin_frontend.md).

## Decision

### Source units and parsing

- A file whose name ends in `.kt` is a Kotlin source unit. Kotlin script files
  (`.kts`, such as `build.gradle.kts` and `settings.gradle.kts`) are not source
  units in this slice: script files carry implicit Gradle/script receiver scopes
  and top-level executable statements outside the slice's model.
- The parser is `tree-sitter-grammars/tree-sitter-kotlin` pinned by full commit
  id in `scripts/setup-tree-sitter-grammars.sh`, listed in `build.zig`'s
  `grammar_checkouts`, compiled with its external scanner, and reached only
  through `src/frontend/tree_sitter.zig`. Build and index never fetch it.
- The scan's default excluded directories gain Gradle's `.gradle` and `build`
  directories (`target` for Maven is already excluded). This is scan policy, not
  degradation, as `.venv` and `_build` already are. It changes every
  `source_state_id` computed under the default policy once, and because
  exclusion is by directory name, it also skips a directory named `build` in a
  non-Gradle repository.

### Definitions

The Kotlin frontend (producer `frontend.kotlin`) records, as `definition` facts:

- top-level `class` and `interface` declarations directly in `source_file`
  (excluding `enum class` and `annotation class`, which stay unsupported in this
  slice like Java's enums and annotations), roles `class` and `interface`;
- top-level `object` declarations directly in `source_file`, role `object`;
- top-level non-extension `fun` declarations directly in `source_file` (those
  with no receiver type before the function name), role `function`;
- direct non-extension `fun` declarations inside the `class_body` of a covered
  top-level `class`, `interface`, or `object`, role `method` with
  `container_path` naming the enclosing type.

Because `tree-sitter-kotlin` parses both `class` and `interface` as
`class_declaration`, the frontend distinguishes them from the declaration's
anonymous keyword tokens (`class` vs `interface`, and `enum` / `annotation`
modifiers). An extension function (`fun String.ext()`) has a receiver type
before its name and is reported as an unsupported construct rather than
flattened into an ordinary function or method.

**Identity and signatures.** Kotlin allows overloading functions and methods by
parameter types. Following the Java frontend, every covered `function` and
`method` carries a normalized parameter-type signature in `identity.signature`
(`name(Type1,Type2)` from the written parameter type text, excluding parameter
names and default expressions). Changing a parameter type or count is identity
loss; editing a body, parameter name, or default expression preserves identity.
Type identity (`class`, `interface`, `object`) carries no signature; renaming a
type loses identity for the type and its direct methods via the existing
same-slot/same-name-elsewhere reporting.

Kotlin vocabulary stays in the `kotlin` extension namespace:

- `kotlin.construct` — `class`, `interface`, `object`, `function`;
- `kotlin.package` — the declared `package` path when `package_header` is
  present;
- `kotlin.visibility` — `public` (default when omitted), `private`, `protected`,
  or `internal`;
- `kotlin.supertypes` — `none` or `declared` on covered types;
- `kotlin.suspend` — `true` on `suspend fun` declarations.

No shared-core kind is admitted, and no `IMPORTS` is recorded.

Relationships: `file DEFINES class|interface|object|function`, and
`class|interface|object DEFINES method`.

### Calls

Every `call_expression` inside the `function_body` (block body or `= expr`
expression body) of a covered top-level function or direct method is recorded as
a `CALLS` relationship, except calls inside nested `class_declaration`,
`object_declaration`, or `companion_object` bodies inside a function, which are
reported as unsupported constructs and not walked.

Kotlin has three features that can make a naive single-unit bare-call rule
unsound:

1. **Implicit receivers in lambdas.** Any `lambda_literal` (`{ ... }`) or
   anonymous function with receiver may be passed to a function whose parameter
   type is `R.() -> T` (such as `apply`, `with`, `run`, or DSL builders),
   making `R`'s members shadow enclosing and top-level names. Therefore, no call
   inside a `lambda_literal` or anonymous function resolves as a fact in this
   slice.
2. **Same-package visibility across files.** In Kotlin, every `.kt` file in the
   same `package` shares a namespace without `import`. Another file in the same
   package can declare top-level functions, overloads, or extension functions on
   any non-private type.
3. **Extension functions and `operator fun invoke`.** A local `val`/`var`,
   parameter, or property may be invoked via `invoke`, and an extension
   function `fun T.foo(OtherType)` in another file of the same package can win
   overload resolution over a member `fun foo(Int)` when the call passes
   `OtherType`. By contrast, the Kotlin Language Specification guarantees that
   an applicable member function always beats an extension function of the same
   applicable signature, and no other file can declare an extension on a
   `private` top-level type.

Under those rules, a call inside a covered method of a covered top-level type
`T` is a `CALLS` **fact** targeting `T`'s covered method `m` **only when all of
the following hold**:

1. The callee is either a bare identifier `m` or `this.m` (explicit `this`
   without a label, not `this@Outer.m`), and the call does not sit inside any
   `lambda_literal` or anonymous function.
2. `T` declares no supertypes (`delegation_specifiers` absent), no
   `companion_object`, no `inner` or nested class/object, and no property,
   primary-constructor `val`/`var`, or extension method of name `m` inside `T`.
3. `T` declares **exactly one** covered method named `m` (no overloads in `T`),
   and that method is not `vararg`.
4. For a bare call `m(...)`: no local binding anywhere in the enclosing method
   (parameters, `val`/`var` properties, destructuring declarations, `for`
   variables, `catch` parameters, `when` subject variables, or local `fun`
   declarations) has name `m`, the unit has no wildcard import (`import a.*`),
   no explicit or aliased import introduces `m`, and the unit declares no
   top-level function, property, extension, class, or object named `m`.
5. Either:
   - **Rule A (`private` type):** `T` is declared `private` (so no other file
     can declare an extension on `T`), and the call's positional argument count
     falls within `m`'s parameter arity range (with no named arguments, no
     spread `*`, and no trailing lambda), **or**
   - **Rule B (zero-argument member call):** `m` declares zero parameters and
     the call passes zero arguments (no trailing lambda), so Kotlin's
     member-over-extension precedence guarantees `T.m()` is selected over any
     external extension or outer-scope declaration.

Every other call is recorded as an **unresolved** `CALLS` relationship with its
structured designator ([ADR 010](010_designator_is_a_structured_name.md)) and
specific explanation:

- a bare call in a top-level function (same-package cross-file overloads and
  default `kotlin.*` imports are outside this single-unit slice);
- a bare or `this.` call inside a `lambda_literal` or anonymous function;
- a bare or `this.` call in a non-private type with one or more arguments, a
  type with supertypes or a `companion object`, an overloaded method name, a
  `vararg`/spread/named-arg/trailing-lambda call, a locally shadowed name, or a
  unit with a matching or wildcard import;
- a navigation call `a.b(...)` or safe call `a?.b(...)` (other than covered
  `this.m`), recorded with `name = "b"` and `qualifier = null` because nothing
  here establishes whether `a` is a value, companion, object, or package;
- a computed or chained callee (`make()()`, `arr[i]()`), recorded with an empty
  designator name.

### Not covered

`enum class`, `annotation class`, `companion object`, nested classes/objects,
extension functions and properties, `property_declaration` as graph entities,
primary/secondary constructors and `init` blocks as definitions, `typealias`,
delegated properties (`by`), infix calls (`a to b`), operator overloading
(`+`, `[]`), callable references (`::foo`), `REFERENCES`, cross-unit package
and import resolution, Kotlin scripts (`.kts`), and Gradle/Maven build
descriptors. Uncovered top-level and class-body declarations are reported per
kind as `unsupported_construct` diagnostics; comments are skipped silently. A
unit with parse errors yields `analysis_failed`, and a unit with no covered
definition yields `confirmed_absence`.

### The boundary of exactness

Every `CALLS` fact under Rules A and B is decided solely from one `.kt` unit
without assuming the absence of other files in the same package. What stays
outside static single-unit observation is compiler plugins (such as Compose,
AllOpen, or custom FIR/IR plugins) that rewrite call targets or synthesize
members at compile time; capability documentation must state that boundary.

## Rationale

Kotlin's grammar is rich, and Kotlin repositories commonly split packages and
extension functions across files. Resolving non-private 1+-argument member calls
or top-level bare calls from a single file would risk false facts whenever
another file in the same package declares an overload or extension function.
Restricting single-unit facts to Rules A (`private` types) and B (zero-argument
member calls on supertype-free types) makes every `.kt` file immediately
navigable for definitions, outlines, and unresolved mentions while keeping
Constitution §3 intact until a follow-up ADR adds Kotlin package-root and
import resolution (mirroring Java's ADR 004 and ADR 008).

Using `tree-sitter-grammars/tree-sitter-kotlin` `v1.1.0` instead of the older
`fwcd/tree-sitter-kotlin` (`0.3.8`) provides maintained Kotlin 1.9/2.0 syntax
coverage, ABI 14 compatibility with the local runtime, and a clean C-only
scanner with zero changes to `build.zig`'s scanner compilation rule.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Preserved. Facts come only from
   `frontend.kotlin` reading covered syntax under the rules above; no text
   search or cross-unit name matching creates a relationship.
2. **Nodes as entities, not chunks.** Preserved. Types, functions, and methods
   are `definition` entities; source ranges are evidence, not identity.
3. **Facts, unresolved, and approximate stay distinct.** Preserved. Only calls
   satisfying Rules A or B become facts; every other call stays unresolved with
   its reason; uncovered forms become diagnostics; no approximate assertion is
   emitted.
4. **Stable semantic identity.** Preserved. Identity uses unit scope, language,
   role, name, parameter-type signature (for callables), and containment, never
   byte ranges or parse node ids.
5. **Incrementality and consistent observation.** Preserved. Every fact is
   decided from one unit with no declared dependencies; edits reanalyze one
   unit through reconciliation and publish consistent snapshots.
6. **Language frontends preserve meaning.** Preserved. Kotlin roles (`object`)
   and modifiers (`kotlin.package`, `kotlin.visibility`, `kotlin.suspend`,
   `kotlin.supertypes`) stay in the `kotlin` extension namespace; the shared
   core gains a language enum arm, not a new core kind.
7. **Consumers do not define the model.** Preserved. MCP tools derive `kotlin`
   from `model.Language`; no consumer shape constrains graph semantics.
8. **Local operation without mandatory source-data transmission.** Preserved.
   The grammar is fetched once by `scripts/setup-tree-sitter-grammars.sh`; all
   builds, scans, and queries stay local.

## Consequences

- `.kt` files under `--root` become source units and MCP `language` filters
  accept `kotlin`. `.kts` files stay unindexed.
- Adding `.gradle` and `build` to `default_excluded_directories` changes every
  `source_state_id` computed under the default policy once; pinned vectors are
  recomputed with Stage 3. Any non-Gradle directory named `build` is also
  excluded under the default policy.
- `tree-sitter-kotlin/src/parser.c` is ~22.4 MB of generated C, which adds
  one-time cold C compilation time (cached thereafter by `zig build`).
- Non-private multi-argument member calls, top-level calls, extension calls,
  and cross-file package calls stay unresolved in this first slice; a follow-up
  tracks Kotlin package-root and extension resolution.
- This decision does not admit `REFERENCES`, `module`, `IMPORTS`, `.kts`,
  Gradle/Maven descriptors, persistence, or a semantic contract version.

## Verification Evidence And Planned Checks

### Evidence before acceptance

Checked on 2026-11-28 against `tree-sitter-grammars/tree-sitter-kotlin` tag
`v1.1.0` (`77dd60ea0a9003ce062c9728a513ffe1aaff8c82`):

- `src/parser.c` declares `#define LANGUAGE_VERSION 14`, compatible with the
  local runtime (`TREE_SITTER_LANGUAGE_VERSION = 15`, minimum `13`).
- `src/scanner.c` is C-only (`tree_sitter/parser.h`, `<string.h>`, `<wctype.h>`).
- Parsed a representative Kotlin sample through the local `tree-sitter` CLI and
  confirmed exact node shapes: `source_file`, `package_header`, `import`,
  `class_declaration` (for both `class` and `interface`), `object_declaration`,
  `companion_object`, `delegation_specifiers`, `class_body`,
  `function_declaration` (with leading receiver type on extension functions),
  `function_value_parameters`, `function_body`, `call_expression`,
  `navigation_expression`, `property_declaration`.
- **Environment limitation:** `kotlinc` is not installed on this machine, so
  Rules A and B were verified against the Kotlin Language Specification's
  overload-resolution precedence (members over extensions) rather than by local
  `kotlinc` probe scripts. If `kotlinc` is available before acceptance, run
  two-file same-package probes confirming Rules A and B.

### Planned checks

Plan 020 must add tests proving:

- `.kt` maps to Kotlin and `.kts` does not; `.gradle` and `build` are excluded;
- `tree-sitter-kotlin` loads at runtime ABI and parses external-scanner syntax
  (multiline strings, string templates, newline-terminated statements);
- top-level `class`, `interface`, `object`, `function`, and direct `method`
  definitions, roles, parameter-type signatures, `DEFINES`, and `kotlin.*`
  labels; `enum class`, `annotation class`, `companion object`, and extension
  functions reported as unsupported;
- Rule A (`private` class/object method calls with positional arity match,
  bare and `this.m`) and Rule B (zero-arg member calls in non-private types)
  become facts;
- every negative case stays unresolved with its own reason: calls inside
  lambdas, non-private 1+-arg calls, top-level calls, types with supertypes or
  companion objects, overloaded methods, `vararg`/named/spread/trailing-lambda
  calls, local bindings/local `fun`, explicit/wildcard imports, navigation and
  safe calls, computed callees;
- body/parameter-name edits preserve identity, parameter-type/arity changes and
  type renames lose identity, broken parses leave prior claims stale, and
  two `.kt` files in the same package never resolve calls across each other.
