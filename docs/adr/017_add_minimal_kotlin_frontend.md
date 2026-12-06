---
title: "Add a minimal Kotlin frontend"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 017: Add A Minimal Kotlin Frontend

> **Opt-in successor.** [ADR 023](023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
> adds cross-file signature types, top-level calls and calls on typed
> parameters inside explicit closed Kotlin/JVM roots. Without that option, and
> outside every configured root, this record still defines Kotlin behavior.

## Feature Or Dependency

The operator asked on 2026-11-28 to plan Kotlin onboarding in the shape of the
minimal Python and Elixir slices
([ADR 015](015_add_minimal_python_frontend.md),
[ADR 016](016_add_minimal_elixir_frontend.md)): top-level types and functions,
direct methods, `DEFINES` containment, and exact single-unit `CALLS` facts, with
everything else reported as unsupported or unresolved. semidx has no Kotlin
frontend today, so every `.kt` file is invisible: it is not a source unit,
produces no diagnostic, and no tool can say anything about it.

This record adopts that slice and its dependency: the pinned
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
names and default expressions). A `vararg` parameter is written with its
modifier (`f(vararg Int)`), because `f(x: Int)` and `f(vararg x: Int)` compile
side by side and are independently callable. Changing a parameter type, count,
or `vararg` modifier is identity loss. Editing a body, parameter name, or
default expression preserves identity. If two covered callables of one
container still produce the same name and signature, neither becomes a
definition. Both are reported in one `unsupported_construct` diagnostic that
names the collision, so the graph never holds two entities with the same
identity.
Type identity (`class`, `interface`, `object`) carries no signature; renaming a
type loses identity for the type and its direct methods via the existing
same-slot/same-name-elsewhere reporting. When multiple covered types use the
same name in one file, the frontend reports one collision and withholds their
definitions, methods, and body calls. A method key carries the owner name but
cannot distinguish those conflicting owner declarations.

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

Each call occurrence inside the `function_body` (block body or `= expr`
expression body) of a covered top-level function or direct method is recorded as
one `CALLS` relationship. When the grammar wraps `m(args)` in a second
`call_expression` for its trailing lambda, those two nodes represent one
occurrence spanning the complete call. Calls in the arguments or lambda body
are separate occurrences. Calls inside a nested
`class_declaration`, `object_declaration`, or `companion_object` body inside a
function are not recorded. Calls inside an object expression (`object : I { ... }`
or `object { ... }`) are not recorded either. Each such body is reported as an
unsupported construct and not walked. Inside an object expression, the object
itself and its supertypes are the nearest implicit receiver, so no call there
can be attributed to the enclosing type. Stage 1 pins the grammar's node name
for object expressions with a parse test.

Kotlin has four features that can make a naive single-unit bare-call rule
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
   `OtherType`. The Kotlin Language Specification guarantees that an applicable
   member function beats an extension function, and that the members of an
   implicit receiver beat top-level callables of the same package and the
   default imports.
4. **Applicability is not arity.** Overload resolution runs by levels. At
   each level only applicable candidates compete, and when no candidate at a
   level is applicable, resolution continues at the next level: extensions,
   then top-level and imported callables. A member can be inapplicable even
   when its parameter count matches the call: an argument type, an explicit
   type argument, or a hidden deprecation can rule it out, and the call then
   reaches a declaration in another file. A `private` type does not close this
   gap, because an extension on `Any` applies to it.

A single-unit frontend cannot decide argument-type applicability. A fact is
therefore admitted only where the member is applicable by construction. A call
inside a covered method of a covered top-level type `T` is a `CALLS` **fact**
targeting `T`'s covered method `m` **only when all of the following hold**:

1. The callee is either a bare identifier `m` or `this.m` (explicit `this`
   without a label, not `this@Outer.m`), and the call does not sit inside any
   `lambda_literal`, anonymous function, or local `function_declaration`. A
   local extension function (`fun Other.helper()`) makes `Other` the nearest
   receiver. A local `context(...)` function adds receivers. The receiver is
   already in scope for the declaration's default argument expressions, not
   only its body: `fun Other.helper(x: String = this.m() + "|" + m()) = x`
   selects `Other.m` too. The rule therefore excludes the whole local function
   declaration, both default arguments and body, rather than tell those cases
   apart.
2. `T` declares no supertypes (`delegation_specifiers` absent), no
   `companion_object`, no `inner` or nested class/object, and no property,
   primary-constructor `val`/`var`, or extension method of name `m` inside `T`.
   `T` is not a `data class`: synthesized `copy` and `componentN` members are
   outside this slice and unprobed.
3. `T`'s body declares **exactly one** `function_declaration` named `m`, and
   it is covered. Callables dropped for a signature collision, extension
   members, and every other uncovered declaration count. Overloads of `m` in
   `T` therefore always block the fact, even when only one of them is covered.
4. `m` declares no value parameters, no type parameters, and no annotations,
   has no `context(...)` clause, and is not `suspend`. The enclosing method has
   no `context(...)` clause.
5. The call passes no value arguments, no type arguments (`m<X>()`), and no
   trailing lambda.
6. For a bare call `m()`, all of these hold:
   - no local binding anywhere in the enclosing method is named `m`. This
     covers parameters, `val`/`var` properties, destructuring declarations,
     `for` variables, `catch` parameters, `when` subject variables, local
     `fun` declarations, local classifier names and local type aliases;
   - the unit has no wildcard import (`import a.*`);
   - no explicit or aliased import introduces `m`;
   - the unit declares no top-level function, property, extension, class, or
     object named `m`.
7. **Unrefined receiver `this`.** Along every execution path from the start of
   the enclosing method's `function_body` to the call site (in Kotlin
   evaluation order), the static type of `this` remains proven unrefined (`T`).
   This holds only across a closed allowlist of constructs that cannot refine
   `this` by type check, cast, equality, object-literal initialization, or
   Kotlin contract:
   - literals (`number_literal`, `float_literal`, `character_literal`,
     unbackticked `true`/`false`/`null`, and string literals whose
     `string_content` contains no `$` — because the pinned grammar can split
     `$ident` interpolations into raw `string_content` — and whose
     interpolations stay clean);
   - bare reads of lexically in-scope parameters and earlier non-delegated,
     non-destructured local `val`/`var` bindings (not class or external
     properties, whose getters may carry contracts);
   - calls that themselves resolve as facts under this rule targeting a covered
     method of `T` whose `function_body` does not begin with a
     `call_expression` (ruling out a member `contract { ... }` enabled via
     `-opt-in` or an aliased import);
   - `this` solely as the receiver of such an eligible `this.m()` call — any
     other `this_expression` immediately ends the unrefined prefix, ruling out
     `this is`, `this as`, `this ==`/`===`, `when (this)`, `val s = this`
     aliases, `f(this)`, `this infix x`, `!this`, `1 in this`, and `this()`;
   - grouping, plain `val`/`var` declarations, plain `=` assignments to
     in-scope locals, `binary_expression`, `unary_expression` (`+`/`-`/`!`/`!!`),
     `range_expression`, `if`/`when` (without `type_test` or `range_test`),
     `try`/`catch`/`finally`, `return`/`throw`, and unexecuted local
     declarations (`class`, `object`, `fun`, `typealias`, uninvoked lambdas).

   Any other construct (`is`, `as`, `in`, `infix`, `object_literal`,
   `navigation_expression` outside an eligible `this.m()`, unresolved calls,
   external or class property reads, loops, destructuring, delegated locals, or
   other `this_expression`) ends the unrefined prefix, so subsequent calls stay
   unresolved with `"the Kotlin receiver this may be refined before this call"`.

Each condition removes a known way for the call to leave `T.m`:

- Condition 4 makes the member applicable by construction. A call with no
  arguments matches no parameters, and a member with no type parameters cannot
  fail inference.
- Condition 7 prevents Kotlin smart casts and contracts from replacing `T` with
  an intersection type `T & X` (such as a subclass `Sub` in an open type or an
  interface `I` via `this as I`, `this == i`, an `object_literal` `init`, or an
  external function/property/operator contract even in a final class or object),
  which changes the statically selected declaration in `kotlinc`.
- Annotations are rejected wholesale, not just `@Deprecated`. Matching
  annotation names cannot tell which annotation an aliased import
  (`import kotlin.Deprecated as D`) denotes. How the compiler treats such an
  alias is not something this slice depends on: kotlinc 2.4.21 did not apply
  `HIDDEN` through one.
- Context clauses add receivers or parameters whose precedence this slice does
  not model.
- `suspend` is excluded until a probe shows that a non-suspending caller still
  selects the member.

With the member applicable, members beat extensions and the implicit
receiver's level comes before top-level callables. Static resolution therefore
selects `T.m` against any declaration in any other file.

A fact names the declaration selected by static resolution, as the Java
frontend's call facts do (capability matrix, Java). Overriding in a subclass
and runtime dispatch are not recorded: an `open` or interface `m` may be
overridden in another file, and the fact makes no claim about which body runs.

Every other call is recorded as an **unresolved** `CALLS` relationship with its
structured designator ([ADR 010](010_designator_is_a_structured_name.md)) and
specific explanation:

- a bare call in a top-level function (same-package cross-file overloads and
  default `kotlin.*` imports are outside this single-unit slice);
- a bare or `this.` call inside a `lambda_literal`, anonymous function, or local
  `function_declaration`;
- a bare or `this.` call that passes any value argument, type argument, or
  trailing lambda, or whose callee has parameters, type parameters,
  annotations, a context clause, or `suspend`. These calls stay unresolved
  whatever `T`'s visibility, because argument-type applicability is not
  decided;
- a bare or `this.` call in a type with supertypes, a `companion object`, or
  `data`, to an overloaded method name, to a locally shadowed name, or in a
  unit with a matching or wildcard import;
- a bare or `this.` call after a construct that may refine the receiver `this`
  (condition 7), including `this is`, `this as`, `this ==`/`===`, external
  function/property/operator contracts, `object_literal` initialization,
  unresolved calls, non-local property reads, or loops;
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
definition yields `confirmed_absence`. The pinned grammar rejects modern
context parameter clauses. It can read a file-scope legacy `context(Receiver)`
clause as an expression preceding a declaration. The frontend reports
`analysis_failed` for this ambiguous file-scope shape as well.

### The boundary of exactness

Every `CALLS` fact under the rule above is decided solely from one `.kt` unit
without assuming the absence of other files in the same package. What stays
outside static single-unit observation is compiler plugins (such as Compose,
AllOpen, or custom FIR/IR plugins) that rewrite call targets or synthesize
members at compile time; capability documentation must state that boundary.

## Rationale

Kotlin's grammar is rich, and Kotlin repositories commonly split packages and
extension functions across files. Resolving member calls with arguments, or
top-level bare calls, from a single file would risk false facts whenever
another file declares an overload or an extension. Arity alone cannot decide
applicability, and an extension on `Any` reaches even a `private` type. The
first proposal admitted `private`-type calls by positional arity. Review
refuted it with a compiler counterexample (Evidence below), so this record
keeps only zero-argument calls to zero-parameter, non-generic, unannotated
members of supertype-free types. That makes every `.kt` file immediately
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
   satisfying the zero-argument member rule become facts; every other call stays unresolved with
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
  excluded under the default policy, for every language. Before the list
  changes, Plan 020 Stage 3 counts the source units it would hide in each
  external corpus behind a capability-matrix Evidence row. If any count is
  nonzero, the stage stops for an operator decision.
- `tree-sitter-kotlin/src/parser.c` is ~22.4 MB of generated C, which adds
  one-time cold C compilation time (cached thereafter by `zig build`).
- Member calls with any argument, top-level calls, extension calls, and
  cross-file package calls stay unresolved in this first slice. A follow-up
  tracks Kotlin package-root, applicability, and extension resolution.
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
The first proposal checked its call rules only against the Kotlin Language
Specification's member-over-extension precedence, because `kotlinc` was not
installed. The pre-implementation review on 2026-11-29 used kotlinc-jvm 2.2.21
with two-file same-package programs and refuted three of them
([progress log](../reports/020_minimal_kotlin_frontend_progress.md)):

- a `private` class with `pick(Int)` calling `this.pick("x")` selected an
  extension `fun Any.pick(x: String)` declared in the other file, which refuted
  the former arity-based Rule A;
- with a non-generic member `ping()`, `this.ping<String>()` selected a generic
  extension. This is why condition 5 forbids type arguments;
- a member annotated `@Deprecated("compat", level = DeprecationLevel.HIDDEN)`
  lost `this.hidden()` to an extension on `Any`. This is why condition 4
  forbids annotations;
- `f(x: Int)` and `f(vararg x: Int)` compiled side by side and were
  independently callable, so the signature carries the `vararg` modifier.

### Required before acceptance

The operator does not accept this record until a `kotlinc` 2.2 or later run of
two-file same-package programs has been recorded in the progress log. Each
program prints which declaration ran. The run must show:

- for each positive shape, the bare and the `this.` call select `T.m`. The
  other file declares a top-level `fun m()`, an extension `fun Any.m()`, and,
  for a `public` `T`, an extension `fun T.m()`. A `private` `T` is not visible
  to the other file. Run it for a `public` and a `private` `class`,
  `interface`, and `object`;
- with the other file unchanged, each excluded shape selects something other
  than `T.m`, or is a compile error. The shapes are an argument, a type
  argument, a hidden deprecation, a generic member, a `suspend` member called
  from a non-suspending method, and an object expression.

If a positive shape selects anything but `T.m`, the record is revised before
acceptance. A probe that shows an excluded shape to be safe is evidence for a
later widening, not a reason to widen this record.

**Acceptance run, 2026-11-29.** kotlinc-jvm 2.4.21 (JRE 25.0.4.1) ran two-file
same-package programs
([progress log](../reports/020_minimal_kotlin_frontend_progress.md)):

- **Positive shapes.** All six positive shapes printed `member|member` for the
  bare and the `this.` call. The shapes were `public` and `private` `class`,
  `interface`, and `object`. For each public `T`, kotlinc warned that the
  extension `fun T.m()` was shadowed by the member.
- **Excluded shapes, against another file's `fun Any.m(...)` or top-level
  `fun m(...)`:**
  - a `private` class's `m(Int)` called with `"x"` and `"y"` printed
    `ext-any|ext-any`;
  - a public class's bare `m("y")` printed `toplevel`;
  - `this.m<String>()` and `m<String>()` printed `ext-any|ext-any`;
  - a member with `@Deprecated(level = HIDDEN)` printed `ext-any|ext-any`;
  - `fun <X> m()` called as `m()` failed with "cannot infer type for type
    parameter";
  - a `suspend` member called from a non-suspending method failed with "can
    only be called from a coroutine or another suspend function";
  - `m()` inside `object : I { ... }` selected `I.m`.
- **Identity.** `f(x: Int)` and `f(vararg x: Int)` printed
  `plain|vararg|vararg` for `f(1)`, `f(1, 2)`, and `f()`.
- **Not in the required list.** Two more shapes stayed on the member:
  - A `HIDDEN` deprecation written through `import kotlin.Deprecated as D`
    printed `member|member`, so kotlinc did not apply the hidden level
    through the alias. Condition 4 rejects any annotation, so this changes
    nothing here.
  - A `data class` member printed `member|member`. It stays excluded until a
    later record widens the rule.

No positive shape selected anything but `T.m`, and every excluded shape behaved
as required.

**Second review, 2026-11-29.** A second review with the same compiler found two
gaps that the shapes above did not cover:
- **Local extension function.** Inside
  `class T { fun m() = "T"; fun runExt(o: Other) { fun Other.helper() = this.m() + "|" + m(); ... } }`,
  with `class Other { fun m() = "OTHER-MEMBER" }` in the other file,
  `o.helper()` printed `OTHER-MEMBER|OTHER-MEMBER`. A plain local
  `fun helper() = m() + "|" + this.m()` printed `T|T`. Condition 1 now
  excludes every local function declaration, so neither shape yields a fact.
  A corrective review then found the same gap one step earlier. In the default
  argument `fun Other.helper(x: String = this.m() + "|" + m()) = x`, both calls
  selected `Other.m` and printed `OTHER|OTHER`. The exclusion therefore starts
  at the declaration, not at its body.
- **Collided overload.** Two `m(...)` overloads that collide on signature
  become no definition. A zero-parameter `m()` beside them was then the only
  covered `m`, and condition 3 as first written admitted it. Condition 3 now
  counts every `function_declaration` named `m`.

The same review also confirmed two shapes on the member. A non-suspend `T.m()`
called from a `suspend` caller won against another file's `suspend` top-level
and extension functions. A `T.m(): Int` used where `String` was expected failed
to compile instead of selecting an extension.

**Receiver-refinement revision, 2026-12-03.** Post-closure probes with
kotlinc-jvm 2.4.21 (`javap -c` and runtime execution) showed that receiver
refinement can redirect static resolution of `m()` and `this.m()` away from
`T.m` not only in `open`/`sealed`/`abstract`/`interface` types (`this is Sub`,
`this === s`, external contract `OpenBase.isSub()`), but also in `final`
classes and `object` declarations — even for a `public fun m(): Int` with the
same signature as `I.m(): Int` — via `this as I`, `this as? I`, `this == i`,
`when (this)`, `val self = this; self as I`, `object : Any() { init { this@T as I } }`,
external function contracts (`Any.isI()`, `Any.ensureI()`, `assertParam(this)`,
`infix fun Any.checkInfix`), external property getter contracts
(`val Any.propUncond` and `$propUncond`), operator contracts (`!this`, `this()`,
`1 in this`), and `-opt-in` member contracts. Condition 7 closes all of these
via an evaluation-order unrefined-`this` allowlist while preserving ordinary
`m()` and `this.m()` calls across covered owner roles
([progress log](../reports/020_minimal_kotlin_frontend_progress.md#receiver-refinement-p1-closure-2026-12-03)).

### Planned checks

Plan 020 must add tests proving:

- `.kt` maps to Kotlin and `.kts` does not; `.gradle` and `build` are excluded;
- `tree-sitter-kotlin` loads at runtime ABI and parses external-scanner syntax
  (multiline strings, string templates, newline-terminated statements);
- top-level `class`, `interface`, `object`, `function`, and direct `method`
  definitions, roles, parameter-type signatures (including `vararg`),
  `DEFINES`, and `kotlin.*` labels. `enum class`, `annotation class`,
  `companion object`, and extension functions are reported as unsupported. Two
  callables with one signature in one container produce one collision
  diagnostic and no definition;
- zero-argument bare and `this.m()` calls to a zero-parameter, non-generic,
  unannotated member become facts in `public` and `private` types;
- every negative case stays unresolved with its own reason:
  - calls inside lambdas and local functions, including the two-file
    `fun Other.helper()` shape, the same receiver reached from a default
    argument (`fun Other.helper(x: String = this.m() + "|" + m()) = x`), and
    a plain local `fun helper()`;
  - a zero-parameter `m()` beside overloads of `m` that are uncovered or
    collided;
  - calls passing any value argument, type argument, or trailing lambda,
    including the `private` arity-match shape `this.pick("x")` that refuted
    Rule A;
  - members with parameters, type parameters, annotations, a context clause,
    or `suspend`;
  - top-level calls;
  - types with supertypes, companion objects, or `data`;
  - overloaded methods;
  - local bindings and local `fun`;
  - explicit and wildcard imports;
  - navigation and safe calls;
  - computed callees;
- calls inside object expressions and local classes are reported as unsupported
  and not walked;
- body and parameter-name edits preserve identity. Parameter-type, arity, and
  `vararg` changes and type renames lose identity. Broken parses leave prior
  claims stale. Two `.kt` files in the same package never resolve calls across
  each other.
