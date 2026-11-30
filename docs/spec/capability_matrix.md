---
title: "Preview capability matrix"
doc_type: "specification"
lifecycle: "active"
status: "active"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# Preview Capability Matrix

What the `0.1.0-preview.4` implementation records, per producer, and what it
does not. Owned by [SPEC.md](../../SPEC.md#coverage-and-conformance).

This is an **unversioned preview matrix**. It describes current implementation
behavior so users and agents can tell what to trust. It is not the published
coverage matrix of a semantic contract, not a supported-language roster, and not
an accuracy claim: no semantic contract version exists, and every result reports
`semantic_contract_version: null`. It changes whenever the implementation does.

## How To Read It

Every claim the graph returns carries one of these outcomes, and they stay
distinct on every surface:

| Outcome | Meaning | Where it appears |
| --- | --- | --- |
| Fact | Fully established by the producer's rule below | `resolution.category = "fact"` |
| Unresolved | Part of the claim is established, the target is not; the explanation says why | `resolution.category = "unresolved"`, target is a `designator` |
| Approximate | Heuristic or confidence-based | `resolution.category = "approximate"`. **No current producer emits one.** |
| Unsupported construct | The construct exists but is outside the producer's coverage; nothing is claimed about it | `unsupported_construct` diagnostic |
| Analysis unavailable | Analysis could not run (no parser, unreadable input, budget) | `analysis_unavailable` diagnostic |
| Analysis failed | Analysis ran and the source did not parse | `analysis_failed` diagnostic |
| Confirmed absence | Analysis ran, the coverage applies, and nothing is there | `confirmed_absence` diagnostic |
| Stale | Recorded against contents the unit no longer has | `freshness = "stale"`; excluded from default queries |

"Not recorded" in the tables below means no claim and no diagnostic is
produced for that construct: absence of a claim there says nothing.

## Source Ingestion

Producer `source-ingestion`.

| Aspect | Current behavior |
| --- | --- |
| Source units | Files under `--root` ending in `.java`, `.clj`, `.cljc`, `.zig`, `.py`, `.ex`, `.exs`, `.kt`, or `.swift`. Python stubs (`.pyi`), Elixir templates (`.eex`, `.heex`, `.leex`), Kotlin scripts (`.kts`), Swift interfaces (`.swiftinterface`), and Objective-C sources and headers (`.m`, `.mm`, `.h`) are not source units. Other files are not source units and produce no diagnostic. |
| Facts | The repository entity, one `file` entity per unit, and `repository CONTAINS file`. |
| Excluded directories (policy, no diagnostic) | `.git`, `.zig-cache`, `zig-out`, `.cache`, `.cpcache`, `node_modules`, `target`, `.tree-sitter-grammars`, `.jdtls-toolchain`, `.lsp-toolchain`, `.scip-toolchain`, `.scip-java-toolchain`, the Python environment directories `.venv`, `venv`, `.tox`, `.nox`, Mix's `deps` and `_build`, Gradle's `.gradle` and `build`, Swift Package Manager's `.build` and `.swiftpm`, and Xcode's `DerivedData`. The names apply to directories across all languages. Ignore files such as `.gitignore` are not read. |
| Unsupported | Symbolic links are reported and never followed. |
| Unavailable | A file at or above 4 MiB, a directory deeper than 64 levels, units beyond 20,000, and unreadable files or directories are reported and not ingested. |
| Identity | A unit's identity is not its path. A path present in two scans is the same unit; a unit that disappeared corresponds to exactly one new unit with identical content and language (a move). A file that moved and changed in one rescan is a removal plus an addition; ambiguous moves are reported, not resolved. |
| Not covered | Generated or virtual source origins, multiple roots, and file watching: edits are observed only on refresh. |

## Java

Producer `frontend.java`. Fixture-scoped coverage, not a Java support claim.

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | Named top-level `class` and `interface` declarations (roles `class` and `interface`) and the methods declared directly in them (role `method`). An interface method with no access modifier is recorded as `public`, as Java defines it. Java vocabulary stays in extension labels: `java.construct`, `java.package`, `java.return_type`, `java.supertype_names`, member and field name lists, and the shape a reader cannot see from its own source — `java.supertypes` (`none`/`declared`) on a covered top-level type, `java.access` (`public`/`protected`/`package_private`/`private`) and `java.static` (`true`/`false`) on a method ([ADR 009](../adr/009_java_static_calls.md), [ADR 011](../adr/011_java_hierarchy_from_indexed_source.md), [ADR 012](../adr/012_java_value_receiver_calls.md)). A definition carrying no such label is `unknown` to a reader, which declines rather than assuming the permissive case. |
| Relationships (facts) | `file DEFINES class/interface`, `class/interface DEFINES method`. `REFERENCES` from a class or interface for field types, method return types, and declared supertypes to the one current top-level class or interface that resolves in the declaring unit's visibility scope. A cross-unit target records a dependency on the unit read. `CALLS` for an unqualified invocation when the enclosing type declares exactly one method of that name, the call is not inside a class body declared in the method, and any declared supertype chain is closed in indexed source and declares no method of that name. `CALLS` for `this.m()` and for a covered value receiver when the receiver's declared simple type resolves, the target type declares exactly one accessible method of that name, and a closed target chain declares no method of that name ([ADR 012](../adr/012_java_value_receiver_calls.md)). `CALLS` for an invocation qualified by a simple class name — `StringUtils.isNotEmpty(value)` — only when no binding, on-demand static import, or inherited field can obscure the receiver name; the name resolves as a type inside the visibility scope; the target declares exactly one accessible `static` method; and any required enclosing or target chain is closed. The fact names the declared method selected under these rules; inherited targets, dispatch, hiding, and overload selection are not recorded. |
| Visibility scope | A unit's scope is its **Java source root**: what remains of its path once the directories its declared package spells and the file name are removed from the end ([ADR 008](../adr/008_java_visibility_boundaries.md)). `a/b/src/main/java/demo/X.java` declaring `package demo` has source root `a/b/src/main/java`. Two units see each other when their source roots are equal, or when the referring unit's root is `<base>/src/test/<lang>` and the provider's is `<base>/src/main/<lang>` — that direction only, because main sources compile without test sources. Nothing else crosses. A unit whose path does not spell its declared package has no source root: it resolves nothing beyond itself and is a candidate for nothing. A unit that moves to another directory is reanalyzed and its readers with it, because the move changes what it may see and what may see it; a rename inside one directory changes neither and re-reads nothing. |
| Unresolved | Qualified type names; type parameters; names a member type, field, or supertype chain may claim; units without a package; ambiguous names; invocations qualified by `super`, a literal, a field access, a chained call, `new T()`, or `a.b.C.m()`; value receivers whose declared type is generic, array, wildcard, inferred, qualified, or not covered by the current binding list; uncovered binding introducers; every simple-name receiver in a unit with an on-demand static import; a target method whose `java.static` label is absent for a class-qualified call; a receiver name that reaches no current top-level covered type, or one outside the visibility scope, each keeping the type rule's own explanation; an open or name-declaring target chain; a target method that is overloaded, non-static for class-qualified calls, or outside the covered access — each with its own reason family. Each import form has its own reason: an on-demand import (`import a.b.*;`) names a scope, a static import names a member, and a single-type import no indexed unit declares says exactly that. A name the package or the imported package declares only outside the unit's visibility scope is unresolved and says so, which is a different answer from a name nothing declares. |
| Dependency edge | A reference to a type with no source under `--root` — every JDK type, and everything from a dependency not checked out here — is unresolved with its designator intact. On [one external repository](../reports/010_java_resolution_boundaries_progress.md), 87% of unresolved references were of this kind, led by `String`, `boolean`, `int`, `Map`, and `List`. semidx reads no `.jar`, no class file, and no build descriptor, so this will not change by configuration. |
| Unsupported | Top-level enums, records, and annotation types; class or interface members other than methods (fields as definitions, constructors, nested types, initializers, interface constants); unnamed classes; bodies nested deeper than 64 levels. |
| Not recorded | Parameter and local-variable types except as receiver bindings for the covered value-receiver rule, constructor calls (`new X()`), field reads and writes, inherited target selection, method hiding, virtual dispatch, overload selection by argument type, static imports used as bare names, scoped receivers (`a.b.C.m()`), and build/classpath semantics. Declared supertypes are recorded as references, and the chain is walked only to rule out hidden members; no relationship records that a type inherits another type's members. |
| Identity | Method identity includes the parameter types: changing a parameter type or renaming a class or method is identity loss. |
| Known false negatives | Non-simple value receivers, `super.m()`, inherited method targets, generic/array/wildcard/inferred receiver types, overloads, qualified type names, member types, fields as definitions, constructors, enum/record/annotation declarations, interface constants, and cross-module references a build tool would permit. semidx does not read build descriptors, jars, class files, or modules, so classpath-only symbols stay unresolved ([follow-up 011](../followups/011_java_cross_module_visibility.md)). |
| Evidence | Measured against a repository semidx does not own: apache/dubbo at `df9c5e1`, 119 Maven modules, 4,050 Java source units. One repository is evidence, not a coverage claim. The boundary numbers come from [Plan 010](../reports/010_java_resolution_boundaries_progress.md); static class-qualified calls from [Plan 012](../reports/012_java_semantic_quality_without_query_regression_progress.md#stage-7-external-remeasurement-documentation-and-closure); hierarchy and value-receiver coverage from [Plan 014](../reports/014_java_receiver_coverage_progress.md). Plan 014 added 617 interface declarations and 2,405 interface methods as definitions, recorded declared supertypes, converted 1,690 guard-blocked claims, then converted 3,294 value-receiver calls. Across the plan, Java call facts went from 5,028 to 9,518 and reference facts from 1,740 to 3,920 on the external clone; ingestion remained within the Plan 011 work bounds. |

## Clojure

Producer `frontend.clojure`. Fixture-scoped coverage, not a Clojure support claim.

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | The unit's first `ns` form (role `namespace`), and top-level `def`, `defn`, and `defn-` forms (roles `def`, `defn`). Vocabulary in labels `clojure.form`, `clojure.namespace`, `clojure.var`. |
| Relationships (facts) | `file DEFINES namespace`, `namespace DEFINES def` (or `file DEFINES def` without `ns`). A symbol in a definition body is a `REFERENCES` fact, or a `CALLS` fact in head position, only when it names the unit's one top-level `def`-like declaration of that name, is not a parameter of the enclosing definition, sits in a definition with a single parameter vector, and every enclosing form is known to bind nothing: the body itself, `do`, `if`, collection literals, calls of the unit's own definitions, and applications whose head is not a symbol. |
| Unresolved | Every symbol under any other form — `let`, `fn`, `loop`, `for`, threading macros, `clojure.core` functions such as `str`, and macros from other namespaces — because such a form may bind the name locally. Parameters, names declared more than once (including by `defmacro`), symbols in multi-arity definitions, namespaced symbols, and names nothing in the unit defines. **Clojure calls are narrow: most real references are unresolved** ([follow-up 008](../followups/008_clojure_lexical_scope_coverage.md)). |
| Unsupported | Top-level forms other than `ns`, `def`, `defn`, `defn-` (for example `defmacro`, `defonce`, `require`); top-level forms that are not lists or whose head is not a symbol; unnamed definitions; top-level forms with 4,096 or more values; forms nested deeper than 64 levels. |
| Confirmed absence | A unit with no `ns` form, or with no `def`/`defn`. |
| Not recorded | Namespace aliases and `require`, cross-unit resolution, anonymous functions (`#(...)`), quoted and syntax-quoted forms, reader conditionals. A second `ns` form in a unit is ignored without a diagnostic. |
| Identity | A `defn` signature includes its arity: changing the arity or renaming is identity loss. |

## Zig

Producer `frontend.zig`. Dogfood coverage for this repository, not a Zig support
claim.

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | Named top-level `fn` declarations, including `extern` and `inline` (role `function`), top-level `const` declarations bound directly to a `struct`, `enum`, `union`, or `opaque` expression (role `container`), and named `fn` declarations directly inside such a container (role `function`, `container_path` naming the container, label `zig.placement = container_member`; [ADR 006](../adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)). Labels `zig.construct`, `zig.container`, `zig.placement`, and `zig.export = callable` on a top-level `pub fn` whose name the unit's top level declares once, in a unit without `usingnamespace`. |
| Local import aliases | A top-level `[pub] const alias = @import("relative/path.zig");` with one plain string literal, resolved lexically from the importing unit's directory (`.` and `..` allowed), staying under the root, and naming an indexed Zig unit by exact root-relative path bytes, is analysis context: not an entity, not a relationship, no `module` or `IMPORTS`. It is established only when the alias name is declared once at the top level, the path is not the unit itself, and the unit has no `usingnamespace`; an established alias always declares a dependency on the unit it names. |
| Relationships (facts) | `file DEFINES function|container`, `container DEFINES function` for its direct members. In the body of every covered function, top-level or member: a bare call `foo(...)` is a `CALLS` fact only when the unit's top level declares `foo` exactly once, as a covered function, and no parameter, local binding, capture, member of the enclosing container, or `usingnamespace` could give it another meaning; a qualified call `alias.foo(...)` is a cross-unit `CALLS` fact only when `alias` is an established local import alias not shadowed by a parameter, local binding, or container member, the imported unit's analysis is current, and it exports exactly one function `foo`. No `REFERENCES` are emitted. |
| Unresolved | Calls through values and receivers (`self.x()`, a parameter or local qualifier); longer or computed callees (`std.debug.print`, `alias.Container.foo()`); qualifiers that are not local import aliases, including package imports such as `std`; calls through a declined import (root escape, absolute or malformed path, no indexed unit at the exact path, duplicate alias name, self-import) or through an alias whose unit is stale or exports no single `pub fn` of that name; bare calls naming a member of the enclosing container; shadowed, duplicated, or aliased names; every call in a unit or container with `usingnamespace`; calls under logical negation such as `!helper()`, which the pinned grammar parses as a type-shaped callee ([follow-up 001](../followups/001_zig_logical_negation_calls.md)). |
| Unsupported | Every other top-level declaration (`var`, aliases, `@import` bindings, error sets, `test`, `comptime`, `usingnamespace`), reported per kind per unit; a `.zig` import that establishes no alias, reported with its reason; container members other than named `fn` declarations (fields, nested containers and their members, constants, tests), reported per kind; container expressions inside function bodies; nesting deeper than 64 levels. |
| Analysis failed | A unit containing an empty container body such as `struct {}`, which the pinned grammar parses as an error ([follow-up 002](../followups/002_zig_empty_container_grammar.md)). |
| Not recorded | Builtin calls (`@as(...)`) themselves (their arguments are walked); calls inside `test` blocks, `comptime` blocks, and nested containers; `@import` graph semantics. |
| Identity | No signature in identity: a parameter edit keeps the definition; a rename is identity loss. A member's identity includes its container's name: renaming the container is identity loss for the container and for each member, reported with the renamed member as replacement. |
| Known false negatives | Cross-unit calls are recorded only through a local relative `@import` alias; calls through receivers (`self.x()`), values, package imports, nested namespaces (`alias.Container.foo()`), and container members stay unresolved, so `semidx_references` still misses those callers ([follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md)). **Missing provider file:** if a unit imports a relative file that does not exist yet (or is not at that exact path), no dependency is declared, so adding or moving the file there later does not reanalyze the importer until the importer changes or is otherwise reanalyzed; its calls through that alias stay unresolved meanwhile, never false facts. Adding units one at a time outside a scan (the developer command given individual files) has the same effect when an importer is added before its provider. |

## Python

Producer `frontend.python`. The minimal slice of
[ADR 015](../adr/015_add_minimal_python_frontend.md), not a Python support
claim.

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | `def` and `async def` statements directly in the module (role `function`), `class` statements directly in the module (role `class`), and `def`/`async def` statements directly in such a class's body (role `method`, `container_path` naming the class); decorated or not. Labels `python.construct` (`function`/`class`), `python.async = true`, `python.decorated = true`. |
| Relationships (facts) | `file DEFINES function|class`, `class DEFINES method`. In the body of every covered function and method, a bare call `name(...)` is a `CALLS` fact only when: no binding anywhere in the enclosing definition (parameters, assignment targets, `for`/comprehension targets, `with`/`except ... as`, `:=`, `import`, `del`, `global`, `nonlocal`, `match` patterns, `type`, nested `def`/`class`/`lambda`) has that name; the unit has no `from ... import *`; the module binds the name exactly once — counting every binding at module level, including inside module-level `if`/`try`/`for`/`with`/`match` blocks, and every `global` declaration and `:=` of it anywhere in the unit; and that binding is an undecorated covered `def` or `class`. A class's own names are never consulted, as Python does not make them visible inside its methods. Calls in nested `def` and `lambda` bodies belong to the enclosing covered definition. No `REFERENCES` are emitted. |
| Unresolved | Bare calls whose name is a parameter or local binding, is bound more than once at module level, is bound only by an import or other non-definition statement, names a decorated definition, is bound by nothing in the unit (builtins such as `print`), or sits in a unit with `import *`; every attribute call (`self.m()`, `os.path.join()`, `obj.a.b()`), recorded with its last name and no qualifier; every computed callee (`make()()`, `table[k]()`), recorded with an empty name. Each keeps its own reason. |
| Unsupported | Every module-level statement other than a covered definition (imports, assignments, expression statements, `if __name__ == "__main__":` and every other block, definitions nested inside blocks), every class body statement other than a method (attributes, nested classes), and classes nested inside covered bodies, each reported per kind per unit. Docstrings, `pass`, and comments are skipped without a diagnostic. |
| Analysis failed | A unit that does not parse cleanly. |
| Confirmed absence | A unit that parses and declares no module-level function or class. |
| Not recorded | Calls in module-level code and class bodies, and in the decorators, default values, and base-class lists of covered definitions, which run at module level; imports and every cross-unit name; inheritance and dispatch. |
| Identity | No signature in identity: a parameter edit keeps the definition; a rename is identity loss. A method's identity includes its class's name. Two definitions with the same identity (a property getter and setter) correspond in source order. |
| Known false negatives | Every call to another module (`from x import f; f()` and `x.f()`), every method call through `self` or a value, every call to a decorated function, and everything at module level. **Run-time rebinding boundary:** a fact means the analyzed unit's source binds the name once; another module's `mod.name = ...`, `globals()[...]`, `exec`, or `setattr` on the module can rebind it at run time, and no static reading of one unit observes that. |

## Elixir

Producer `frontend.elixir`. The minimal slice of
[ADR 016](../adr/016_add_minimal_elixir_frontend.md), not an Elixir support
claim.

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | `defmodule` calls with an alias head directly at top level or directly in a covered module's `do` block (role `defmodule`), and consecutive clause runs of `def`/`defp` (role `function`) and `defmacro`/`defmacrop` (role `macro`) with identifier heads directly in a covered module's `do` block (`signature` = `name/arity`, range spanning the first to last clause; only comments and module attributes may sit between clauses). Labels in `elixir`: `elixir.construct`, `elixir.module` (present only where established by the unit's source: `Elixir.`-prefixed aliases absolutely, nested modules under an established parent, and top-level modules with no prior aliasing top-level form), and `elixir.min_arity` when defaults exist. |
| Relationships (facts) | `file DEFINES defmodule`, `defmodule DEFINES defmodule`, `defmodule DEFINES function\|macro`. In modules whose `Kernel` meaning is established, local calls in established code positions (clause guards, default expressions, bodies, special-form arguments other than `quote`/`alias`/`import`/`require`, `fn`/`&` capture bodies, local function arguments, `Kernel` function and allowlisted macro arguments when not blocked by an open or matching `only:` `import`, and remote calls through a variable, `__MODULE__`, or literal atom/alias without a `require` or `import` in scope; a clause that calls `use`, a local macro, a callee that can only be an imported macro, a non-variable remote receiver under a `require` or `import`, or a qualified `Kernel` call other than a `Kernel` function or allowlisted macro (`Kernel.use`, `:"Elixir.Kernel".use`, a `Kernel` alias, or an unresolved compile-time receiver such as a module attribute) loses the `Kernel`-argument and remote-argument positions) become `CALLS` facts when the innermost covered module has exactly one non-split clause run covering the call's arity (including `|>`, keyword lists, `do` blocks, and default ranges). No `REFERENCES` are emitted. |
| Unresolved | Local calls with no covering run in the innermost module (including `Kernel` calls such as `is_nil/1`, imported calls, and `defdelegate`), calls to a split/conflicting run or overlapping default ranges, `super(...)`, remote calls through an alias (qualified by the written alias), remote calls through a variable/atom/`__MODULE__` with parens/args (no qualifier), anonymous calls `f.(x)` and non-identifier callees (empty name). |
| Unsupported | Forms in a module's `do` block other than covered definitions and nested modules (`use`, `import`, `alias`, `require`, `defstruct`, `defexception`, `defdelegate`, `defguard`, `defoverridable`, non-documentation module attributes, unknown macro calls), split/conflicting clauses, operator and `unquote` heads, top-level forms other than covered `defmodule` (`defprotocol`, `defimpl`, scripts), `quote` bodies inside clauses, and modules whose `Kernel` meaning is withdrawn by `use`, `import` with options of a module that may be `Kernel` (written directly, as an atom or other non-alias expression, or through an `alias`/`require ... as:` binding in scope), `@before_compile`, or an unknown module-level call (declarations in untrusted scope withheld, calls not analyzed, one diagnostic naming the form). `@moduledoc`, `@doc`, and `@typedoc` are skipped without a diagnostic. |
| Analysis failed | A unit that does not parse cleanly. |
| Confirmed absence | A unit that parses and declares no covered `defmodule`. |
| Not recorded | Map field reads `value.name` without parens/args on non-aliases, bracket access `opts[:key]`, sigils, bitstring type specifiers after `::` (`integer`, `size`, `unit`, ...; only the segment value and the arguments of `size(...)`/`unit(...)` are walked), `&foo/1` captures, bare identifiers outside pipe RHS, arguments of macros and unknown/required calls, `alias`/`import`/`require`/`use` expansion, remote and cross-unit resolution, protocols, behaviours, templates (`.eex`/`.heex`/`.leex`), `mix.exs` as a build descriptor, and `.beam` files. |
| Identity | Functions and macros carry `name/arity` in identity: body edits, clause additions, and `def`/`defp` switches keep identity; arity changes and renames lose it. Module identity is its written alias and enclosing modules' written names. |
| Known false negatives | Every module with `use` (GenServer, Supervisor, ExUnit cases, Phoenix modules) omits declarations after the directive and skips call analysis; every remote/aliased/imported/cross-unit call stays unresolved ([follow-up 023](../followups/023_elixir_cross_unit_and_macro_surface.md)). **Macro-expansion and reflection boundary:** calls inside macro arguments are withheld rather than guessed, and compile-time reflection through `Module` or `Code` APIs (`Module.eval_quoted`, `Code.eval_quoted`, `Module.put_attribute` for `:before_compile`) is outside what static reading of one unit observes. |

## Kotlin

Producer `frontend.kotlin`. Coverage is scoped by
[ADR 017](../adr/017_add_minimal_kotlin_frontend.md) and verified in the
[Plan 020 progress log](../reports/020_minimal_kotlin_frontend_progress.md).

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | Top-level classes, interfaces, objects and non-extension functions, plus direct non-extension methods of covered types. The `kotlin` extension carries `construct`, `package`, `visibility`, `supertypes`, and `suspend` labels where applicable. |
| Relationships (facts) | The `DEFINES` edges connect the file to covered top-level declarations and covered types to their direct methods. A bare or unlabelled `this.m()` call in a covered method body can resolve to an applicable zero-parameter method of that same type and source unit. [ADR 017](../adr/017_add_minimal_kotlin_frontend.md#calls) specifies the full applicability, receiver, and shadowing rule. |
| Unresolved | Every other parsed call in covered bodies, including calls with arguments, top-level calls, same-package cross-file calls, navigation and safe calls, and calls inside lambdas or local functions. A navigation or safe call carries its final name without a qualifier. A computed callee can carry an empty name. |
| Unsupported | Enum and annotation classes, companion objects, nested types, extension declarations, properties, constructors, `init` blocks, type aliases, and other uncovered declarations. Object literals and local type bodies are skipped for calls. Duplicate normalized callable signatures in one scope and covered types with colliding names are withheld with a diagnostic. |
| Analysis failed | Parser errors, including context clauses rejected by the pinned parser. A legacy file-scope `context(Receiver)` shape also fails analysis when parsed as a separate expression. |
| Confirmed absence | A parsed unit with no covered definition. |
| Identity | A callable key uses its name and normalized written parameter types, including `vararg`. Body, parameter-name and default-expression edits preserve identity. Type, arity, vararg and owner changes break correspondence. |
| Known false negatives | [Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md) covers package, applicability, extensions, and receiver semantics. Static resolution names a declaration. Runtime dispatch and compiler-plugin rewrites or synthesis are outside the slice. |

## Swift

Producer `frontend.swift`. Coverage is scoped by
[ADR 018](../adr/018_add_minimal_swift_frontend.md) and verified in the
[Plan 021 progress log](../reports/021_minimal_swift_frontend_progress.md).

| Aspect | Current behavior |
| --- | --- |
| Definitions (facts) | Top-level `class`, `struct`, `enum`, `actor`, `protocol`, and `func` declarations, plus direct methods of covered types and protocol requirements. The `swift` extension carries `construct`, `access`, `supertypes`, `static`, `async`, and `throws` labels where applicable. |
| Relationships (facts) | The `DEFINES` edges connect the file to covered top-level declarations and covered types to their direct methods. A bare, `self.`, or `Self.` call in a covered method of a `private` or `fileprivate` `class` or `struct` resolves to that type's one covered method of that name only under [ADR 018](../adr/018_add_minimal_swift_frontend.md#calls)'s six conditions. The type must be closed: no inheritance, attributes, or body macro. The unit must have no `#if`, no `extension` naming it, no `typealias` with an `extension`, and no top-level macro. Neither method may carry an attribute, and the static and instance context must match. The call must not be shadowed by a local binding and must not sit inside a closure or macro argument. |
| Unresolved | Every other call in covered bodies, each with its own reason: calls in `enum`, `actor`, and non-private types, in top-level functions, in closures, and in macro arguments, plus overloaded or shadowed names and attribute or context mismatches. Receiver calls (`obj.m()`) and implicit members (`.m()`) carry their final name without a qualifier. Computed callees and freestanding macro expansions carry an empty name. The pinned grammar parses `a + m()` as a call of `a + m`, so such a call has an empty name. |
| Unsupported | `extension`, `import`, properties, `init`, `deinit`, `subscript`, `typealias`, `associatedtype`, operators and operator functions, enum cases, nested types (in a type body or a function body), freestanding macros at file scope, and `#if` conditional compilation. Declarations between `#if` and `#endif` are not recorded. Duplicate signatures in one type and covered types with colliding names are withheld with a diagnostic. |
| Analysis failed | Parser errors, including a freestanding macro expansion in a type body, which the pinned grammar does not parse. |
| Confirmed absence | A parsed unit with no covered definition, such as a `Package.swift` manifest. |
| Identity | A callable key is `[static ]name(label:Type,...)[ async][->Return]`. Body and internal parameter-name edits preserve identity. Label, parameter-type, return-type, `async`, `static`, and type-name changes break correspondence. |
| Known false negatives | [Follow-up 025](../followups/025_swift_module_and_extension_resolution.md) covers module-scoped extensions, cross-file and `internal` calls, `enum` and `actor` member lookup, and macros. Static resolution names a declaration; subclass overriding and dynamic dispatch are not recorded. |

## MCP Output (`semidx-mcp`)

| Aspect | Current behavior |
| --- | --- |
| Transport | Local stdio only, one process per `--root`. No HTTP, no network access. |
| Protocol | `2026-07-28` per-request `_meta` with `server/discover`, and `2025-06-18` after `initialize`; `tools/list` and `tools/call` in both. |
| Tools | `semidx_health`, `semidx_outline`, `semidx_repo_map`, `semidx_find_definitions`, `semidx_references`, `semidx_context` read the published snapshot; `semidx_refresh` rescans and publishes the next one. No resources, prompts, or subscriptions. |
| Authority | Tools render recorded graph values and select them by exact name, path, language, or role. They resolve nothing and never change a claim's resolution. |
| Per claim | Resolution, freshness, producer, revision, and evidence location (unit, path, range). |
| Bounds | Every list has a limit and reports its total and whether it was truncated; list tools report the applied limits in `budget`. `semidx_repo_map`, `semidx_references`, and `semidx_context` default to a compact detail level. Compact context and references keep each relationship's and focus or target existence claim's resolution category, producer name, freshness, and evidence location; `detail: "full"` renders every field. The repository map is orientation at both levels: its definitions carry freshness and location but no existence resolution or producer, and `detail: "full"` restores its pre-detail fields only; `semidx_find_definitions`, `semidx_references`, and `semidx_context` return existence provenance. `semidx_outline` returns counts per directory and file and no definitions. |
| Response budget | Every list tool stops appending whole items once the structured result would pass `max_response_bytes` (32000 by default), always returns at least one item, and reports `budget_exhausted` and `omitted_by_budget`; the fixed closing fields are not counted. Each result repeats its structured object as JSON text. |
| Continuation | Cut lists carry `narrowing_hints` naming declared arguments; hints are usage guidance, not claims. `semidx_outline`, `semidx_repo_map`, `semidx_find_definitions`, and `semidx_references` return `next_cursor`, which carries the call's tool, snapshot revision, position, and canonical arguments under a tag keyed by a per-process secret: an altered cursor, or one from another process, does not verify and is refused; a verified one is used only for the same tool and revision and for arguments equal byte for byte, and a cursor from before a refresh that published a new revision is a tool error. |
| Traversal | `semidx_context` with `depth` 2 or 3 and a `direction` lists further relationships step by step, renders each entity once and names it by id afterwards, never expands an entity twice or follows a designator, and keeps each edge's resolution, producer, and freshness. |
| Unresolved mentions | `semidx_references` also returns `unresolved_mentions`: recorded claims whose producer could not resolve them and whose designator name equals the target definition's name byte for byte, in that definition's language. Each keeps its own resolution, reason, producer, freshness and evidence and names no target, so a mention is a name match over unresolved claims and never a relationship to the definition ([ADR 003](../adr/003_reject_name_match_assertions.md)). Bounded by its own `mention_limit` (50, max 500), never paged by cursor, never merged into `relationships`, and present and empty when nothing named the definition. |
| Source text | Off by default for unit contents: no file is ever read back. `--allow-evidence-text` adds each claim's recorded evidence text, at most 400 bytes. A producer records there what the source wrote around the claim — the invocation for a Java call, the callee for a Zig call, the symbol for a Clojure one — which is where expression text lives and the only place it appears ([ADR 010](../adr/010_designator_is_a_structured_name.md)). |
| Source-derived values | Always returned: root and unit paths, entity names, designators, ranges, ids, and diagnostic messages. They are derived from the indexed source and go to the client process that launched the server. A designator is a name and, where the producer knows the prefix names a scope, that scope — `print` qualified by `std.debug`, never `config.load(secret, 42)`. Text the source wrote around a name is evidence text and stays behind the opt-in ([ADR 010](../adr/010_designator_is_a_structured_name.md)). |
| Versions | Product version `0.1.0-preview.4` in `--version`, `serverInfo.version`, and `semidx_health`; `semantic_contract_version` is always `null`. |
| Refresh | Publishes a new snapshot only on success. A failure after reconciliation started never publishes a partly updated graph: the index is rebuilt from the same scan and published by the next refresh, which then reports `entity_ids_preserved: false`; ids from earlier snapshots name nothing in the rebuilt index. |

The full tool and field reference is [docs/mcp/local_preview.md](../mcp/local_preview.md).
