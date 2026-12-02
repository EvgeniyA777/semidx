---
title: "Minimal Swift frontend progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-02"
---

# 021: Minimal Swift Frontend Progress

## Pre-implementation review, 2026-11-29

Reviewed [Plan 021](../plans/021_minimal_swift_frontend.md) and proposed [ADR 018](../adr/018_add_minimal_swift_frontend.md) at `12264dc`. The two findings below were open at that revision. The ADR and plan changes in `fa56bd3` address them; Stage 1 verification remains pending. Compiler probes used swiftc 6.4.2.

- **P1, closed-type calls (Stage 2).** A private enum with one payload-free case and a member `pick(_ n: Int)` called `self.pick("x")`. A second file extended Hashable with `pick(_ s: String)`; Swift selected that extension through implicit conformance. The proposed rule would select the enum member. Add the two-file negative case and require proof of applicability before emitting a fact.
- **P1, identity (Stage 1).** Both `func decode() -> Int` and `func decode() -> String` compiled and returned their respective values in typed contexts. Both currently map to the proposed key `decode()`. Distinguish return-type overloads or diagnose unsupported collisions. Test separate ranges and stable identities across a body edit.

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

## Second pre-implementation review, 2026-11-29

Reviewed revised [ADR 018](../adr/018_add_minimal_swift_frontend.md) and [Plan 021](../plans/021_minimal_swift_frontend.md) at `6869477` with Apple Swift 6.4.2 (`swiftc`). One extra cross-file probe held on the member: `private class C { func pick(_ n: Int) -> String { "member" }; func run() -> String { self.pick("x") } }` paired with another file's `extension AnyObject { func pick(_ s: String) -> String { "anyobj-ext" } }` failed to typecheck (`cannot convert value of type 'String' to expected argument type 'Int'`), confirming `extension AnyObject` does not win even when the member's argument type mismatches.

Two findings remain open and keep Stage 1 blocked before ADR 018 acceptance:

- **P1, same-file `typealias` + `extension` (Stage 2).** In one `.swift` file, `private struct Box { func pick(_ n: Int) -> String { "member" }; func run() -> String { self.pick("x") + "|" + pick("y") } }` followed by `private typealias B = Box` and `extension B { func pick(_ s: String) -> String { "alias-ext" } }` compiled on `swiftc 6.4.2` and printed `alias-ext|alias-ext` (and an aliased `extension B: SomeProtocol` can likewise add conformances). Condition 2 ("unit contains no `extension` targeting `T`") and Plan 021 Stage 2 ("unit-level scan for `extension` targets") miss `extension B` without resolving `typealias` chains. Withdraw call facts in `T` when the unit contains an `extension` naming `T`, or contains both a `typealias` and an `extension` (or any `extension`), and add this negative test.
- **P2, attributes on the enclosing method (Stage 2).** Conditions 2 and 5 forbid `@` attributes on `T` and on the target member `m`, but not on the enclosing caller method. In Swift 6, an `@attached(body)` function-body macro (SE-0415) on the caller method can replace or discard its body AST at compile time without calling `m()`. Forbid `@` attributes on the enclosing method as well.

Stage 1 has not started. Revise ADR 018 and Plan 021 for the two findings above, pass the Plan Readiness Gate, and obtain operator acceptance of ADR 018 before starting Stage 1 (sequenced after Plan 020).

## Second review revision, 2026-11-29

ADR 018 and Plan 021 were revised for both open findings of the second review.

- **P1, same-file `typealias` plus `extension`: addressed.** Condition 2 now withdraws facts in `T` in two cases: when the unit contains an `extension` naming `T`, and when the unit declares any `typealias` together with any `extension`. Alias chains are not resolved. A rerun with swiftc 6.4.2 reproduced the finding, printing `alias-ext|alias-ext` for `private typealias B = Box` with `extension B`. ADR 018 records this as Probe H. A top-level freestanding macro expansion also withdraws facts; that exclusion is conservative and unprobed. Plan 021 Stage 2 scans for `typealias` and adds the Probe H negative test.
- **P2, attributes on the enclosing method: addressed.** Condition 5 now forbids attributes on the caller method as well as on `m`, because an `@attached(body)` macro (SE-0415) can replace the caller's body. No body-macro probe was run. Stage 2 adds an attributed-caller negative test.

ADR 018 also records the review's `extension AnyObject` argument-mismatch probe (Probe I). Stage 1 has not started. Resume after Plan 020 is `completed` or `cancelled`, the Plan Readiness Gate passes, and the operator accepts ADR 018.

## Acceptance and readiness, 2026-11-29

The operator accepted ADR 018 on 2026-11-29 and assigned Plans 020 and 021 to
separate agents working in parallel. Plan 021's start rule records the change:
this plan runs on branch `swift` in its own worktree, from `dev` at `0d8b2a6`
(Plan 020 Stage 1), and integrates into `dev` on operator command.

The Plan Readiness Gate was reapplied against the accepted ADR 018, the
constitution, `MEMORY.md`, and the Plan 020 Stage 1 code it builds on. It found
no hard fail. Every ADR 018 condition maps to a Stage 2 test. The parallel
start replaces the only stop rule that no longer held, and Stage 3 names who
recomputes the pinned vectors. The constitution, `CORE.md`, and `SPEC.md` need
no change before Stage 1.

| Guarantee | Risk | Level | Boundary / negative | Evidence |
| --- | --- | --- | --- | --- |
| Local parser and scanner | Missing link or AST drift | Adapter | ABI 14, multiline strings, nested comments, trailing closures, node shapes | Adapter tests and full lane |
| Definition identity | Overloads merge or edits lose identity | Frontend / index | Label, return-type, `static` pairs; collision; edit history | Frontend and index tests |
| Exact single-unit calls | Extension, conformance, macro, or overload wins | Frontend / index | ADR 018 positives and every named negative | Frontend test matrix and two-file index test |
| Working-copy freshness | Broken parse appears current | Index | Edit then parse failure | Vertical slice test |
| Source discovery | Interface files or build artifacts appear | Discovery | SwiftPM layout and pinned vectors | Discovery and parser-independent core tests |
| Preview plumbing | Swift facts fail to surface | Runtime smoke | Swift map and references through stdio | Manual run and preview gate |

## Stage 1: Grammar and definitions

Completed. The product grammar setup installed the pinned
`0.7.4-with-generated-files` checkout (`82bb3a5`, ABI 14, C-only scanner).
The adapter test pins every shape the plan names:
- the `declaration_kind` token for `struct`, `extension`, `enum`, and
  `actor`;
- `enum_class_body`, `protocol_body`, and `protocol_function_declaration`;
- the function identifier as the first `name` field;
- the `->` return type, `async`, `static` (a `property_modifier`), and the
  `class` token of `class func`;
- attributes and visibility in `modifiers`, and `inheritance_specifier`;
- parameter `external_name` and `name`;
- `navigation_expression`/`navigation_suffix` calls, a multiline string with
  interpolation, a nested block comment, and a trailing `lambda_literal`.

Three grammar behaviours shape the frontend:

- **Macros in a type body.** A freestanding macro expansion in a type body
  (`#member(1)`, `#warning`) is a parse error with this pin. Such a unit yields
  `analysis_failed` and no definitions. A test pins this.
- **`#if` in a declaration list.** `#if`, `#else`, and `#endif` parse as flat
  `directive` siblings, not as a wrapping node. The frontend tracks their depth
  in each declaration list. A declaration between `#if` and `#endif` is not
  recorded, and the unit reports `#if conditional compilation` and
  `declaration inside #if`.
- **Operator functions.** An operator function (`static func ==`) has a token
  where its identifier would be, so it is reported as `operator function`.

The Swift frontend records:
- top-level `class`, `struct`, `enum`, `actor`, `protocol`, and `func`;
- direct methods and protocol requirements;
- signatures in the ADR 018 form, for example
  `static make(_:Int,label:String)->Self` and `run() async->[String:Int]?`;
- `DEFINES` and the `swift.*` labels.

Each uncovered form gets one diagnostic per unit: import, extension, property,
init, deinit, subscript, typealias, nested type, enum case, operator, and
others. Two callables with one signature in one container are both withheld
with one collision diagnostic. So are two types with one name, because methods
are contained by type name. A unit with only `Package.swift`-style statements
yields `confirmed_absence`.

The index test preserves all seven entities across body and internal
parameter-name edits. These include the `decode()->Int`/`decode()->String` and
`static n()`/`n()` pairs. Label, parameter-type, return-type, `async`, and
`static` changes each lose one identity, and a type rename loses all seven. A
broken parse is not applied and reports `analysis_failed`.

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  111/112 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 380/382 tests with
  two skips.
- `zig build run -- <temporary>/Sample.swift` printed the Swift struct, its
  methods, and the top-level function, with the `import` and Stage 1
  call-coverage diagnostics.

Builds in this worktree read grammars from the main checkout through
`SEMIDX_TREE_SITTER_GRAMMARS_DIR`. Stage 2 follows.

## Stage 2: Exact closed-type call facts

Completed. Every `call_expression` in the body of a covered function or
method is recorded as `CALLS`, and `capabilities` declares `.calls`. A call
in a nested `func` belongs to the enclosing callable. A nested type is
reported as `nested type in a function body` and is not walked.

A bare, `self.`, or `Self.` call is a fact only under ADR 018 conditions 1–6.
Each failed check records its own explanation. The checks are:
- the type is an `enum`, an `actor`, or not `private`/`fileprivate`;
- the type has inheritance, an attribute, or a body macro;
- the unit has `#if`, an `extension` naming the type, a `typealias` together
  with an `extension`, or a top-level macro;
- the caller or target carries an attribute;
- the type has no member, a non-method member, or more than one member of
  that name;
- the static and instance contexts mismatch;
- a local binding shadows the name;
- the call is inside a closure or a macro argument.

The other callee forms keep their designators, all with `qualifier = null`:
- receiver calls keep their name;
- implicit members keep their name;
- computed callees record an empty name;
- a freestanding macro expansion is an unresolved call with an empty name.

Member and binding collection over-approximates in four ways:
- Members of a type include properties, wrapped-property `_x`/`$x`, nested
  types, typealiases, generic parameters, and callables withheld for a
  collision.
- Bindings of a caller cover its parameters and labels, every pattern
  identifier, every identifier beside a `value_binding_pattern` (`if`,
  `guard`, `while`, and `case` conditions), closure parameters and captures,
  nested `func` names, local type and typealias names, generic parameters,
  and the implicit `error` of a bare `catch`.
- A local wrapped property also binds its `_x` and `$x`.
- The callable's own name is not a binding, so `again()` inside `again`
  resolves to the member.

Two grammar behaviours bear on the evidence:

- **Additive operators.** The pinned grammar parses `a + m()` as a call of
  `a + m`. Such a call is recorded unresolved with an empty name and never
  becomes a fact. A test pins this. `==`, `&&`, assignment, and argument
  positions parse correctly.
- **Body macros.** A freestanding macro expansion in a type body cannot be
  tested as an unresolved call. The unit fails to parse, as Stage 1 pinned,
  so it has no facts at all. The `body_macro` check stays in place for a
  grammar that parses it.

The tests cover the following:
- Positives: bare and `self.`/`Self.` calls, with and without arguments, in a
  `private struct` and a `fileprivate class`, including `class func` and
  recursion.
- Thirty-two negatives, one per ADR 018 shape, including:
  - the Probe C and D shapes;
  - all four non-private access levels;
  - the Probe H alias extension;
  - a generic parameter named `m`;
  - closures and macro arguments.
- Twenty-one shadowing forms.
- Receiver, implicit-member, computed, additive, and macro designators, and
  a nested local type that is not walked.

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  111/112 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 384/386 tests with
  two skips.
- `zig build run -- <temporary>/Sample.swift` printed one fact,
  `greet -> helper` in a `private struct`. It printed unresolved calls with
  their reasons for a receiver call, an internal type, and a top-level
  function.

Stage 3 follows.

## Stage 3: Scan policy for SwiftPM and Xcode projects

Completed. The branch was first rebased onto `dev` at `2ff64b9`, where Plan 020
is completed. The only conflict was the ADR index row pair, and both rows now
read `accepted`. The full lane passed on the rebased base before this stage.

`default_excluded_directories` gained `.build`, `.swiftpm`, and `DerivedData`
after Plan 020's `.gradle` and `build`. Under the plan's parallel-delivery
rule, this plan landed second, so both pinned default-policy vectors in
`src/source/identity.zig` were recomputed from the implementation against the
combined list:
- empty `6e6c4a8a…`;
- one unit `ebac958f…`.

`fixtures/working_copy_sync/identity_vectors.md` records the update, and the
encoding is still `semidx-source-state-v1`. The discovery test indexes
`Package.swift` and `Sources/App/Main.swift` and skips
`App.swiftinterface`, `.build/`, `.swiftpm/`, and `DerivedData/` without
diagnostics.

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  113/114 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 392/394 tests with
  two skips.
- `zig build test-mcp --summary all` passed, 11/11 steps and 85/86 tests with
  one skip.

Stage 4 follows.

## Stage 4: End-to-end proof, documentation, closure

Completed. The index test in `tests/vertical_slice_test.zig` indexes a
SwiftPM-shaped tree. `Package.swift`, `Sources/Demo/Main.swift`, and
`Sources/Demo/Peer.swift` are units, and `.build/`, `.swiftpm/`, and
`DerivedData/` are skipped. The test checks:
- `run` holds two facts to `Box.pick`, and the tree holds no other call
  fact;
- `Peer.swift`'s global `pick` and `peer` receive no call relationships;
- `top -> peer` is unresolved, and so is `Open.go -> helper`, even though
  `Peer.swift` extends `Open`;
- `Package.swift` is `confirmed_absence`;
- an edit to `Peer.swift` is one frontend invocation that keeps `peer`'s id;
- a broken `Main.swift` reports `analysis_failed` and leaves both facts
  stale.

The manual `semidx-mcp` run used a temporary SwiftPM root with
`Package.swift`, `Sources/Demo/`, `Tests/DemoTests/`, and
`.build/debug/Generated.swift`:
- **`semidx_sync`:** 4 Swift units, `.build` excluded, 1 `confirmed_absence`
  (the manifest), and 3 `unsupported_construct`.
- **`semidx_outline`:** `Sources/` holds 2 units with 4 top-level
  definitions, and `Tests/` holds 1.
- **`semidx_repo_map language=swift`:** `Box` and `top` in `Main.swift`, `pick`
  and `peer` in `Peer.swift`, and `DemoTests` in the test file.
- **`semidx_references name=pick`:** two `CALLS` facts from `run` to
  `Box.pick` (id 6). The global `pick` (id 9) has no relationships. The test's
  `pick("x")` appears once in `unresolved_mentions`, with the reason "the
  enclosing type is not private or fileprivate".

Documents aligned at closure:
- capability matrix (source units, exclusions, and a `## Swift` section);
- `SPEC.md` implemented-slices row;
- `MEMORY.md`, compressed back to 349 lines from the 355 it had reached;
- `RULES.md` (171 lines), `README.md`, and `docs/mcp/local_preview.md`;
- ADR 018, which now records three implementation decisions: type-name
  collisions, declarations inside `#if`, and the over-approximations for
  macro arguments, generic parameters, and wrapped properties;
- new [Follow-up 026](../followups/026_swift_module_and_extension_resolution.md)
  and its index row.

No shared-core kind, `GLOSSARY.md` term, or `CORE.md` entry was needed.

- `zig fmt --check build.zig src tests` passed.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all` passed,
  113/114 tests with one skip.
- `zig build test --summary all` passed, 22/22 steps and 393/395 tests with
  two skips.
- `zig build test-mcp --summary all` passed, 11/11 steps and 85/86 tests with
  one skip.
- `zig build preview-gate` exited 0, and every gate line reads `hard pass`.
  The build runner also prints `failed command:` lines beside the gate steps'
  stderr observations. Why was not established; the exit status and the gate
  lines are the evidence.
- `./scripts/check-readme-stewardship.sh --all`,
  `./scripts/check-plan-status.sh`, and `./scripts/check-register-status.sh`
  passed.
- `wc -l RULES.md` gives 171.

Residual risk:
- The pinned grammar's additive-operator parse loses facts such as
  `x + m()`, but never creates one.
- The `body_macro` condition cannot be exercised while the grammar rejects
  body macros.
- Member and binding collection is a fixed list of grammar shapes. A binding
  form this list misses would let a shadowed bare call resolve to the member.
  The 21 tested shadowing forms are the current evidence.

The branch `swift` holds this plan's commits in its own worktree. It reaches
`dev` on operator command.

## Note, 2026-11-30: `failed command:` lines in the preview gate

The `failed command:` lines from the Stage 4 `preview-gate` run do not report a
failure. The Zig 0.16.0 build runner prints them after a successful step too:

- After every step, whatever its result, `compiler/build_runner.zig` prints the
  step's messages when the step wrote anything to stderr.
- `std/Build/Step/Run.zig` stores the child's command line in
  `result_failed_command` before it spawns the child, and does not clear it when
  the child succeeds.
- Under the default `verbose` error style, that printout ends with
  `failed command: <cmd>` whenever the field is set.

The gate's test steps write their `gate:`, `observation`, and `dogfood` lines
to stderr on purpose. So each such step ends with the step tree and this line,
while the build exits 0. A failed step makes the build exit 1. The `minimal`
error styles leave the line out, but they also drop the command for a real
failure, so the gate keeps the default.

## Post-completion review, 2026-12-02

The review reproduced five findings in the Swift frontend at `d217cc0`,
under [ADR 018](../adr/018_add_minimal_swift_frontend.md). All five were
open at the end of the review.

1. **P1 — A comment hides an overload and fabricates a call target.** In a
   private struct with `pick() -> Int`, `pick() -> String`, and
   `func run() -> String { pick() }`, insert `/* comment */` between `func`
   and the String overload's name. Swift still calls the String overload.
   After `semidx_sync`, that definition disappears and `run` changes from
   `unresolved` to a `CALLS` fact targeting the Int overload. Skip comment
   nodes between `func` and the declared name.
   [Function name extraction](../../src/frontends/swift.zig#L77)
2. **P1 — Locally bound `self` and `Self` resolve to the enclosing type.**
   After ``let `self` = Other()`` in an instance method, `self.pick()` calls
   `Other.pick()`. After ``let `Self` = Other.self`` in a static method,
   `Self.pick()` calls `Other.pick()` on that metatype. The graph records
   each call as a fact to the enclosing type's own `pick`. Check for local
   receiver bindings before treating `self` or `Self` as the enclosing type.
   [Receiver classification](../../src/frontends/swift.zig#L805) ·
   [Shadowing check](../../src/frontends/swift.zig#L907)
3. **P1 — Accessor and observer parameters are missed as local bindings.**
   For a local variable of type `() -> String`, `newValue()` in a `set`
   block and `oldValue()` in `didSet` invoke the parameter closures. A call
   to `replacement()` inside `willSet(replacement)` behaves the same way.
   When the enclosing type has methods of those names, the graph records
   three `CALLS` facts to those methods. Include explicit and implicit
   accessor and observer parameters in local binding collection.
   [Binding collection](../../src/frontends/swift.zig#L710)
4. **P2 — Return-type modifiers truncate signatures.** Swift accepts
   overloads returning `sending Int` and `sending String`. Both produce
   `pick()->sending`, so the graph drops both definitions as a collision.
   Likewise, overloads returning `@Sendable () -> Int` and
   `@Sendable () -> String` collide on `make()->@Sendable`. Editing a lone
   method's result from `sending Int` to `sending String` also keeps its
   `EntityId` after `semidx_sync`. Include the complete written result type
   in the signature so these overloads stay distinct and the type edit
   records identity loss. [Signature extraction](../../src/frontends/swift.zig#L194) ·
   [ADR 018 identity rules](../adr/018_add_minimal_swift_frontend.md#definitions)
5. **P3 — A typed throwing method loses `swift.throws`.** A method declared
   `throws(ReviewError)` that throws `.invalid` is indexed without the
   label. The pinned grammar represents the typed form as `throws_clause`,
   and the label check only reads `throws`. Recognize both node forms.
   [Throwing label](../../src/frontends/swift.zig#L628)

### Review verification

- Apple Swift 6.4.2 compiled the reproduction sources. The local MCP
  preview of `d217cc0` reproduced the graph results on temporary roots
  with `semidx_sync`, `semidx_find_definitions`, and `semidx_context`.
- `zig build test test-mcp -Dgrammars-dir=<local-grammar-dir> --summary all`
  passed on an isolated copy of `d217cc0` with Zig 0.16.0. The run completed
  23/23 steps with 412 tests passed and 2 skipped.
