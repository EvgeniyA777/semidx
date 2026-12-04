---
title: "Resolve Kotlin cross-file symbols within explicit JVM roots"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-12-03"
---

# 023: Resolve Kotlin Cross-File Symbols Within Explicit JVM Roots

## Feature Or Dependency

[ADR 017](017_add_minimal_kotlin_frontend.md) establishes declarations and a
narrow same-file call rule. [Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md)
asks how to establish compilation scope, then resolve types and calls across
units. This decision covers explicit source-only JVM compilations and uses
existing `REFERENCES` and `CALLS` kinds. The
[Plan 020 corpus run](../reports/020_minimal_kotlin_frontend_progress.md#computed-call-fix-2026-12-01)
found 916 definitions and 1,868 unresolved calls in the common sources of
kotlinx.coroutines 1.10.2. That corpus supplies a baseline for the existing
frontend and contains multiplatform inputs outside the admission rule below.

Implementation is [Plan 026](../plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md).

## Decision

### Compilation scope

The MVP adds a repeatable preview launch option
`--kotlin-closed-root <root-relative-directory>` and a matching immutable
option on `Index`. Each directory declares a separate, independent Kotlin/JVM
compilation, including its descendants. Configuration is optional. An empty
list uses ADR 017 behavior.

The option is an explicit assertion about build inputs. The supplied directory
contains every participating Kotlin source for that compilation. The only
additional symbols come from the standard Kotlin/JVM library and JDK, and the
packages declared by the input sources contain no library or JDK declarations.
The compilation has no generated sources, Java source inputs, friend modules,
compiler plugins, or custom implicit imports. A Gradle directory convention,
package name, or common ancestor gives no such evidence. Repositories that
need a richer description of the build fall outside this option's contract.
The tree-sitter grammar remains pinned independently of the compiler used for
verification.

Normalize each directory as a slash-separated path relative to the scan root.
Allow `.` as the whole root. Reject absolute paths, parent segments, overlaps,
duplicates after normalization, output or otherwise excluded directories, and
configured symlink paths. Compare membership by path segment. Files outside
the configured roots retain ADR 017 behavior. Startup and sync recovery use
the same validated options. A configured directory must exist and be
readable at startup. If it is missing, unsafe or unreadable on a later scan,
its scope loses closure until a complete scan succeeds. Changing configuration
takes a new index instance.
`source_state_id` continues to identify the discovery input and scan policy.
Its equality across two instances does not establish equal compilation options.

### Declaration surface and freshness

Use each configured root as the outer lookup boundary and `package` as a name
lookup level within it. The frontend inventories declarations that could
compete for a name, including uncovered top-level callables, classifiers,
type aliases, properties, extension declarations, and signature collisions.
Track visibility and distinguish blockers from eligible graph targets.
A covered target is always an actual current graph definition from the
visible scope. Reader lookups use known declarations from their own parse
and a projection of the other units' current observations. Inventory and
indexes carry analysis context without minting entities.

A pending, stale, unreadable, unclassified, or incompletely inventoried unit
can conceal a competitor. When it cannot be ruled out of the lookup, leave
the result unresolved. Start by treating an unknown unit or a scan diagnostic
that can hide input under the scope as a scope-wide blocker, including
repository-wide discovery limits when their effect cannot be localized.
A clean package-only or comment-only
file can explicitly establish an empty surface. Unknown declarations with
recoverable names can block just those names. Java input inside a configured
root opens that scope. Restrict covered providers to unannotated, ordinary
`public` or `internal` declarations. Private or otherwise unsupported shapes
remain blockers when their relevance or precedence is uncertain.

### Fact admission

Look up the exact written name after checking higher-priority lexical
bindings. If an explicit import introduces that name, require a unique,
visible, inventoried top-level declaration under that import's package and
original name. If that import cannot be settled, keep the lookup unresolved.
Use the caller's package when there is no explicit import of the written name.
Filter providers by the declared compilation first. Restrict both lookup
paths to the scope-local declarations under the source ownership premise above.

1. **Signature type references.** A simple written type name in a parameter or
   return type of a covered Kotlin callable may resolve to a top-level
   class, interface, or object in the configured scope. Admit an explicit
   import, including an alias, or a same-package declaration. Reject a
   competing import, wildcard imports, type parameters or nested classifiers
   of the same name, type aliases, and incomplete visibility evidence.
   The `REFERENCES` source is the callable and its evidence is the type use.
2. **Top-level calls.** In an ordinary covered top-level function, admit bare
   `f()` when explicit imports or the caller's package establish one eligible
   top-level non-extension function. The callee has no parameters or type
   parameters, annotations, context clause, or `suspend`. Reject explicit
   type arguments, trailing lambdas, local bindings of the same name,
   calls inside nested callable scopes, wildcard imports, and competing
   declarations in the selected or a higher-priority lookup level.
   Same-name properties, constructors, extensions and uncovered overloads
   enter the blocker inventory as applicable to their lookup level.
3. **Calls on explicitly typed parameters.** In the same caller subset,
   admit `r.m()` when `r` is an unshadowed parameter with a non-null, simple,
   explicitly written type settled by rule 1, and `r` remains proven unrefined
   along every execution path from the start of the caller's `function_body` to
   `r.m()` (paralleling ADR 017 condition 7: any cast, type check, equality
   check, external/unresolved call, non-local property read, `object_literal`
   initialization, or loop that can refine `r` leaves `r.m()` unresolved). The
   target type is an ordinary final class (implicit finality or explicit `final`)
   with a complete member surface, no declared supertypes, companion, nested
   classifier, or synthesized-member feature such as `data` or `value`. Exactly
   one direct, visible member of that name is eligible and satisfies the same
   zero-parameter applicability guards. A competing member declaration of that
   name opens the case. The fact identifies the selected declaration and carries
   no runtime dispatch claim.

Every recorded occurrence outside these guards keeps a specific unresolved
reason. Supported facts from ADR 017 remain on their existing path. The MVP
does not determine argument types, infer receiver types, resolve safe calls,
extensions, implicit receivers, wildcard imports, general overloads,
inheritance, or symbols supplied by the classpath. Gradle, Android,
multiplatform visibility, interop and parser upgrades remain separate work.

### Incrementality

Record proven cross-file targets through `.external` with a provider
dependency. Track reader lookups independently of successful targets using
scope and package/name keys and the owner/member key for calls on a typed
parameter. Observe changes in lookup candidates, shadowing or visibility,
compilation membership, and closure. Invalidate the corresponding readers,
including ones with unresolved lookups. A failed parse or unreadable input
can open a scope, and recovery can close it. Imports, declarations, or source
moves can affect more than one key. Use the existing analyzer context and
`Upkeep` paths for propagation and compare the reconciled snapshot to a
fresh index. A body-only change may preserve a target's identity. The
projection's keys never become entity identities.

## Rationale

Explicit compilation membership provides a narrow source boundary with a
usable opt-in. Default package and import rules require Kotlin-specific
applicability and shadowing checks. Existing Java and Elixir provider and
invalidation patterns can be reused without using their visibility rules.
The pinned compiler verifies admission cases through local probes. The
frontend still operates with the existing parser and Zig toolchain.

## Constitutional Decision Test

1. The graph owns all established definitions and relationships. The lookup
   projection selects candidates and the frontend and reconciler validate facts.
2. The new observations refer to existing source declarations and call sites.
   Compilation scope remains analysis context.
3. Positive edges have producer, location, and fact resolution. Uncertain
   targets stay unresolved with reasons.
4. The ADR 017 declaration keys still determine identity and correspondence.
5. Scope, lookup and provider changes invalidate affected readers before one
   consistent snapshot is published.
6. Kotlin visibility and scoping stay in its frontend. Shared relationship
   kinds keep their existing meanings.
7. MCP projects published results. Launch options supply source context to
   the index.
8. Indexing stays local and offline. The compiler is an optional verification
   tool used separately from the runtime. No new runtime dependency is added.

## Consequences And Verification

One opt-in JVM scope can gain type links and two families of call targets.
The same source scan can yield more Kotlin facts with a declared scope.
Configuration and fact provenance must be covered in preview documentation.
Plan 026 tests positive and negative cases with separate compilations that
reuse package and declaration names, then tests candidate growth, loss,
rename, ambiguity and stale input with fresh-index parity. Its closure
reports corpus results separately from compiler-backed correctness cases.

Planning probes used `kotlinc-jvm 2.4.21`. In one compilation, a caller in
`sample.app` imported `sample.lib.Token as Alias` and `sample.lib.top as work`.
The caller accepted an `Alias` parameter and called both `work()` and
`token.value()`. It printed `top|member`. A second compilation defining its
own `sample.lib.Token` and `sample.lib.top` compiled independently. A valid
`Base().pick("x")` selected a `Base.pick(String)` extension and printed
`extension` when the member took `Int`. That case illustrates the need for
applicability guards.

Stage 0 expanded these into reproducible two-compilation fixtures under
`fixtures/kotlin-cross-file/` with 48 labeled queries and `javap -c -p`
verification ([Plan 026 progress log](../reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md#stage-0-compiler-oracle-and-baseline)).
Stage 0 probes also showed that even on a final class parameter `token: Alias`
(`sample.lib.Token`), `kotlinc-jvm 2.4.21` emits `invokeinterface AltI.value`
after `token as AltI`, after an external contract `token.ensureAltI()` (with
zero compiler warnings), and inside `if (token == alt)` (with zero compiler
warnings). Rule 3 above was narrowed accordingly before acceptance. The
[Kotlin specification](https://kotlinlang.org/spec/overload-resolution.html)
describes the order of applicable candidate sets.
