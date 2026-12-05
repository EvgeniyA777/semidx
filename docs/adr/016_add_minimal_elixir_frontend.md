---
title: "Add a minimal Elixir frontend"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-11-29"
---

# 016: Add A Minimal Elixir Frontend

## Feature Or Dependency

The operator asked on 2026-10-27 for Elixir onboarding and chose a minimal
first slice in the shape of the Python slice
([ADR 015](015_add_minimal_python_frontend.md)): modules, function and macro
definitions, containment, and same-module local calls, with everything else
reported as unsupported or unresolved. semidx has no Elixir frontend today, so
every `.ex` and `.exs` file is invisible: it is not a source unit, produces no
diagnostic, and no tool can say anything about it.

This record decides that slice and its dependency: the pinned
`elixir-lang/tree-sitter-elixir` grammar, compiled from local C sources under
[ADR 002](002_local_tree_sitter_parser_dependency.md). The grammar ships an
external scanner (`src/scanner.c`, C only), which the build already compiles for
any checkout that has one since Plan 018.

The implementation plan is
[019: Minimal Elixir Frontend](../plans/019_minimal_elixir_frontend.md).

## Decision

### Source units and parsing

- A file whose name ends in `.ex` or `.exs` is an Elixir source unit. Templates
  (`.eex`, `.heex`, `.leex`) and files without those extensions are not. Build
  scripts, configuration, and tests written as `.exs` (`mix.exs`,
  `config/*.exs`, `test/**/*_test.exs`) are ordinary units; what they contain
  outside a module is reported like any other uncovered form.
- The parser is `tree-sitter-elixir` pinned by full commit id in
  `scripts/setup-tree-sitter-grammars.sh`, listed in `build.zig`'s
  `grammar_checkouts`, compiled with its external scanner, and reached only
  through `src/frontend/tree_sitter.zig`. Build and index never fetch it.
- The scan's default excluded directories gain the two directories a Mix
  project fills with code that is not the repository's own: `deps` (fetched
  dependency source) and `_build` (compilation output). This is scan policy,
  not degradation, exactly as `node_modules`, `target`, and `.venv` already
  are. It changes every source-state identity computed under the default
  policy, and, because exclusion is by directory name, it also hides a
  directory named `deps` in a repository that is not a Mix project.

### Definitions

The Elixir frontend (producer `frontend.elixir`) records, as `definition`
facts:

- a `defmodule` call whose first argument is an alias (`defmodule Foo.Bar do
  ... end`), placed directly at the top level of the unit or directly in the
  `do` block of another covered module (role `defmodule`);
- a run of clauses of one function or macro placed directly in the `do` block
  of a covered module (role `function` for `def` and `defp`, role `macro` for
  `defmacro` and `defmacrop`).

The module role is named after the form, `defmodule`, so that nobody reads it
as the shared-core `module` kind, which stays a blocked candidate in
[CORE.md](../../CORE.md). Function and macro roles reuse the role vocabulary
the Python and Zig frontends already use for callables.

A function clause is covered when its head is a call whose target is an
identifier (`foo(a, b)` or `foo a, b`) or a bare identifier (`foo`), optionally
followed by a `when` guard. Its body is a `do` block, a `do:` keyword, or absent
(a bodiless head that declares defaults). Any other head — an operator
definition (`def a + b`), a name produced by `unquote`, a pattern that is not a
call — is unsupported.

The **arity** of a clause is the number of its head arguments. A head argument
written `arg \\ default` declares a default, and the clause group then also
answers every arity from the count of arguments without defaults up to the
full arity.

**Clause runs.** Elixir defines one function per module, name, and arity, from
all clauses with that name and arity. The frontend records one entity per
*run*: consecutive clauses in the module's `do` block with the same name, arity,
and construct, where only module attributes and comments may sit between them.
The entity's range spans the run from its first clause to its last. When the
same name and arity appear again later in the module, with the same construct
(a split run, which Elixir warns about) or another one (which it rejects), the
first run stays the definition, every later clause is reported as an
unsupported construct, and no call to that name and arity in the module becomes
a fact. Two runs whose arity ranges overlap through defaults, which Elixir also
rejects, are both recorded, and calls in the overlap are not facts.

Identity is unit scope, language, role, name, signature, and containment. The
signature is `name/arity`, as the Clojure frontend already records for `defn`,
because an Elixir function is its name and arity: `foo/1` and `foo/2` are two
entities, and changing a function's arity is identity loss. Switching `def` to
`defp` keeps identity, because visibility is a label, not a role. A module's
identity is its name as written and its enclosing modules' names; renaming a
module is identity loss for the module and for each definition in it, reported
through the existing same-slot fallback.

Elixir vocabulary stays in the `elixir` extension namespace:

- `elixir.construct` — `defmodule`, `def`, `defp`, `defmacro`, `defmacrop`;
- `elixir.module` — the full module name, present only where the unit's source
  establishes it:
  - an alias written with the `Elixir.` prefix names its module absolutely, at
    any nesting: the alias without the prefix (`defmodule Elixir.Foo` inside
    `Outer` defines `Foo`);
  - a module nested directly in a covered module whose full name is
    established: that full name, a dot, and the alias as written (`Outer.A.B`);
  - a top-level module: the alias as written, unless an earlier top-level form
    may have made its first segment an alias (`alias Some.Thing` before
    `defmodule Thing.Child` defines `Some.Thing.Child`); any earlier top-level
    `alias`, `require ... as:`, `use`, or other macro call leaves the label
    absent for that module and every module nested in it;
  - on a function or macro, the full name of its module, absent when that is;
- `elixir.min_arity` — on a function or macro whose head declares defaults, the
  smallest arity it answers.

No shared-core kind is admitted, and no `IMPORTS` is recorded.

Relationships: `file DEFINES defmodule` for a top-level module,
`defmodule DEFINES defmodule` for a nested one, and
`defmodule DEFINES function|macro` for its clause runs.

### Calls

#### Code positions

A macro receives its arguments as syntax and may return them as data: with
`defmacro render(ast), do: Macro.to_string(ast)`, `render(helper())` returns the
string `"helper()"` and never calls `helper`. A call written inside a macro's
arguments is therefore a call only when the macro is known to evaluate it. The
frontend records calls only in **code positions**, places whose meaning as
evaluated code is established, and descends into nothing else:

1. the guard, default-value expressions, and body of each covered clause, in a
   module whose `Kernel` meaning is established (below);
2. the arguments of a special form identified by name **and arity**, as
   `Macro.special_form?/2` does (`case/2` is a special form, `case/1` is not):
   `fn` and `&` capture bodies, `case`, `cond` (including each branch predicate), `with`, `for`, `try`, `receive`,
   `super`, and the data constructors `{}`, `%{}`, `%`, `<<>>`, `=`, `^`;
   except `quote`, whose body is not walked and is reported as an unsupported
   construct, and `alias`, `import`, and `require`, whose arguments are not
   code. In a bitstring segment `value::type_spec` only the value and the
   arguments of `size(...)` and `unit(...)` are code: the type specifier's
   names (`integer`, `binary`, `size`, `unit`, `little`, ...) are modifiers,
   not calls, so `<<b::size(8)>>` never calls a local `size/1`, while
   `<<b::size(helper())>>` evaluates `helper()`;
3. the arguments of a local call that is a fact to a `def` or `defp` run, and of
   an anonymous call `f.(...)`, because a function evaluates its arguments;
4. the arguments and operands of a `Kernel` function, or of a `Kernel` macro in
   a fixed list whose expansion evaluates them as code (`if`, `unless`, `&&`,
   `||`, `!`, `and`, `or`, `in`, `|>`, `..`, `<>`, `raise`, `reraise`, `then`,
   `tap`, `to_string`, `to_charlist`), matched by name and arity, only when no
   open `import` is in scope (below);
5. the arguments of a remote call through a variable or `__MODULE__`, and
   of a remote call through a literal atom or alias when no `require` and no
   `import` is in scope: a remote macro call needs one of them, and without it
   Elixir compiles the call as a function call. `Kernel` is the exception: it
   is always required, so `Kernel.use(...)` expands with no `require` in scope.
   A remote call through a module that may be `Kernel` is handled by the clause
   rule below, unless it calls a `Kernel` function or an allowlisted macro.

The arguments of every other call are not walked: a call to a local macro, to
a name the module does not define and `Kernel` does not provide, to an operator
`Kernel` does not define (`~>`), or to a module that may be required. The call
itself is still recorded under the rules below. Operators are never recorded as
calls; rule 4 decides only whether their operands are walked.

**`Kernel` meaning.** A module's clauses are walked only when what `def`, `if`,
`|>`, and the other `Kernel` forms mean is established. It is not when the
module's own `do` block, an enclosing module's, or the unit's top level before
the module contains `use` (a macro from another module that may import,
require, or replace anything), `import Kernel` with any options,
`@before_compile`, or any call other than the forms this frontend knows at that
level (`defmodule`, the four definition forms, `alias`, `require`, `import`,
module attributes, `defstruct`, `defexception`, `defdelegate`, `defguard`,
`defguardp`, `defoverridable`), because such a call may be a macro that does the
same. Withhold clause runs, nested modules and their `DEFINES` edges in a scope
where the defining macros have lost their established meaning. Preserve declarations
already established before the directive. Skip call analysis throughout the
affected module and diagnose the first form responsible. A top-level module
declaration in an untrusted scope is unsupported; its omission cannot establish
confirmed absence.

`import Kernel` with options covers every `import` with options whose module
may be `Kernel`:
- `Kernel` or `Elixir.Kernel` written directly;
- any non-alias module expression (`:"Elixir.Kernel"`, `@mod`, `__MODULE__`);
- an alias that an earlier `alias ..., as:` or `require ..., as:` in the same
  scope, an enclosing module, or the unit's top level may have bound to
  `Kernel`, including through a chain (`alias Kernel, as: K` then
  `alias K, as: J`).

If an `as:` value is not a literal alias, the bound name is unknown. Every
aliased `import` with options in that scope then counts as `import Kernel` with
options.

**Open imports.** An `import` cannot shadow a `Kernel` name that exists in the
Elixir version compiling the project: the call is a compile error for ambiguity.
This frontend does not know that version, and a name a later `Kernel` gained
could be an imported macro on an earlier one. An `import` without an `only:`
keyword list is **open**. An open import in the unit's top level, an enclosing
module, or the module disables rule 4 there, and an `only:` list disables it for
the names and arities it lists. Rule 4's `Kernel` function list is the one
Elixir 1.19.5 exports, pinned in source.

**Directives inside a clause.** `use`, `require`, and `import` are lexical and
take effect inside a `def` body too. A clause's own `require` and `import`
restrict rules 4 and 5 for that clause as they do at module level. A clause
also loses rules 4 and 5 entirely when it contains a call whose expansion may
add such directives:
- `use`;
- a call to a local macro;
- a local callee that is not a special form, not a `Kernel` function or
  allowlisted macro, and not a covered `def` or `defp` run for its arity. Such
  a callee can only be an imported macro;
- a remote call through a non-variable receiver while a `require` or `import` is in
  scope;
- a remote call through a module that may be `Kernel` to anything other than a
  `Kernel` function or allowlisted macro, whether or not anything is required.
  That module may be `Kernel` or `Elixir.Kernel`, an alias bound to `Kernel`,
  or an unresolved receiver expression such as a module attribute or quoted atom. An `alias ..., as:` or
  `require ..., as:` inside the clause is not tracked by name, so with one
  present this covers every alias-qualified call.

Rules 1–3 still apply in that clause.

Calls in code positions inside anonymous functions (`fn ... end`) and captures
(`&foo(&1, 2)`) are attributed to the enclosing definition, whose source
contains them.

#### Call rules

Every rule here applies only to a call in a code position.

A **local call** is a call whose target is an identifier: `foo(a)`, `foo a`,
`foo a do ... end`, or the right side of a pipe that rule 4 walks. Its arity is
the number of arguments, where a trailing keyword list counts as one, a `do`
block (with any `else`, `after`, `rescue`, or `catch`) counts as one, and a pipe
adds one for the value piped in. A bare identifier on the right side of `|>`
is a local call of arity 1. A bare identifier anywhere else is not recorded: Elixir reads it as
a variable when one is bound, and this slice does not track bindings.

A local call is a `CALLS` fact when the innermost covered module enclosing it
has exactly one recorded clause run whose arity range covers the call's arity,
and that name and arity is not split. Elixir decides local calls this way: a
local definition takes precedence, and an import of the same name and arity,
including from `Kernel`, is a compile-time conflict rather than another meaning.
A variable cannot be called by writing `foo(...)`, so no local binding can
shadow the name, and no binding analysis is needed.

A special form is not a call of the module, and is recognized by name and
arity, never by name alone: `case(123)` in a module that defines `case/1` calls
that function, while `case(x, do: ...)` is the special form even when the module
defines `case/2`. `super(...)` is an unresolved call with its own reason. Other
special forms are not recorded; rule 2 decides which of their arguments are
walked.

Every other call is recorded as an unresolved `CALLS` relationship with its
reason:

- a local call with no recorded run covering its arity in the enclosing module
  (it may be imported, including from `Kernel`, or defined by a construct this
  slice does not cover, such as `defdelegate`);
- a local call whose name and arity is split, or covered by more than one run;
- a remote call `Alias.fun(...)`, whose designator is `fun` qualified by the
  alias as written, because an alias always names a module but this slice
  resolves no aliases and no other units
  ([ADR 010](010_designator_is_a_structured_name.md));
- a remote call through anything else (`mod.fun()`, `:erlang.fun()`,
  `__MODULE__.fun()`), written with parentheses or arguments, whose designator
  is `fun` with no qualifier;
- an anonymous call `f.(x)` or a callee that is not an identifier, whose
  designator has an empty name.

`value.name` written with no parentheses and no arguments, on anything other
than an alias, is not recorded at all. Elixir writes a map field read and a
zero-arity remote call identically there, and only the run-time value decides
which it is, so recording it as a call would claim a call that usually does not
exist. `Alias.fun` without parentheses is a remote call, because an alias is
never a map. Bracket access (`opts[:key]`) and sigils (`~c"..."`) are not calls
and are not recorded.

### Not covered

Forms in a module's `do` block other than covered definitions and nested
modules — `use`, `import`, `alias`, `require`, `defstruct`, `defexception`,
`defdelegate`, `defguard`, `defoverridable`, module attributes other than
documentation, and any other macro call — are reported as unsupported constructs
per kind and are not walked; some of them also withdraw the module's `Kernel`
meaning, as stated above. `@moduledoc`, `@doc`, and `@typedoc` carry nothing
this frontend could claim and are skipped without a diagnostic, as Python
docstrings are. Top-level forms other than covered modules (`defprotocol`,
`defimpl`, scripts, configuration calls) and modules nested anywhere but
directly in a covered module's `do` block are unsupported. A unit that parses
with errors yields `analysis_failed`, and a unit that parses and has no covered
module yields `confirmed_absence`.

Nothing in this slice resolves aliases, imports, `use`, remote calls,
protocols, behaviours, or cross-unit names. No `REFERENCES` are recorded:
captures such as `&foo/1` and names that are read but not called are not
recorded.

### The boundary of exactness

A local-call fact means the call sits in a code position, the analyzed module's
own source defines a function or macro with that name and an arity range
covering the call, and Elixir's local-call rule sends the call there. Every
visible form that could change those meanings — `use`, `import Kernel`,
`@before_compile`, an unknown module-level call, a macro around the call —
withholds the fact rather than being assumed harmless.

What remains outside is reflection: compile-time code that registers hooks or
defines functions through the `Module` or `Code` API (`Module.put_attribute`
with `:before_compile`, `Module.eval_quoted`, `Code.eval_quoted`) from a module
attribute's value. Like Python's run-time rebinding under
[ADR 015](015_add_minimal_python_frontend.md), it is not a construct whose
effect the source states, and capability documentation must say that it is
outside what this frontend observes.

## Rationale

The smallest slice that makes an Elixir repository navigable is the one the
Python and Zig frontends started from: what is defined where, and the calls the
language itself decides from one unit. Elixir's local-call rule is simpler than
Python's scoping, because a variable can never stand in a call position, so the
target is decided by name and arity alone.

What is harder in Elixir is knowing that a written call is a call at all: any
macro may treat its arguments as data, and `use` or a module-level macro can
change what even `def` and `if` mean. Walking only established code positions
over-approximates in the safe direction, as Python's binding rules do: a form
the frontend cannot classify withholds facts and never creates one. On the
sample project below, it withholds about one local-call fact in seven, mostly in
modules with `use`.

Arity belongs in identity because it is part of the function's name in Elixir:
the language, its tooling, and its documentation all write `foo/2`. Treating
arities as one entity would merge functions Elixir keeps apart, and calls of
one arity would be reported as calls of the other.

A split run is reported instead of merged because the frontend would otherwise
have to choose which run is "the" entity and which range is its evidence; the
first-run rule keeps identity stable and the call rule stays exact by declining
every call of that name and arity.

Leaving aliases, imports, and remote calls out keeps this slice from becoming an
implicit `module` or `IMPORTS` admission and from needing a cross-unit module
model, which deserves its own decision, as it did for Python.

The two directory exclusions are what make a Mix project indexable at all:
`deps` holds the full source of every dependency and would outnumber the
repository's own units.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Preserved. Facts come only from the
   Elixir frontend reading covered syntax under the rules above; no text search
   or name matching across units establishes a relationship.
2. **Nodes as entities, not chunks.** Preserved. Modules, functions, and macros
   are `definition` entities; a clause run's range is evidence, not identity.
3. **Facts, unresolved, and approximate stay distinct.** Preserved. A call is a
   fact only in an established code position and under the local-call rule;
   every other recorded call is unresolved with its reason, syntax a macro may
   treat as data is not recorded at all, uncovered forms are diagnostics, and
   no approximate assertion is created. The reflection boundary is stated
   rather than hidden.
4. **Stable semantic identity.** Preserved. Identity is unit scope, language,
   role, name, `name/arity`, and containment, never ranges or parse node ids.
   Body edits, clause additions, and `def`/`defp` switches keep identity; an
   arity change or a rename is observable identity loss.
5. **Incrementality and consistent observation.** Preserved. Every fact is
   decided from the analyzed unit alone, so the frontend declares no
   dependencies, and an edit reanalyzes only that unit through the existing
   reconcile path. Consumers keep reading published snapshots.
6. **Language frontends preserve meaning.** Preserved. Elixir's constructs,
   module names, and default-argument arities stay in the `elixir` extension
   namespace; the shared core gains a language, not a kind.
7. **Consumers do not define the model.** Preserved. The MCP tools gain a
   language value derived from the model enum; no tool shape decides what the
   graph records.
8. **Local operation without mandatory source-data transmission.** Preserved.
   The grammar is fetched once by the setup script, like every other grammar;
   build, index, and query stay local.

## Consequences

- `.ex` and `.exs` files under the root become source units in every scan, and
  MCP `language` filters accept `elixir`.
- The default exclusion list changes, so every source-state identity computed
  under the default policy changes once; the pinned identity vectors are
  recomputed and recommitted with that change. A non-Mix repository's own
  `deps` directory is no longer scanned.
- Building requires the Elixir grammar checkout: a machine that has not rerun
  `./scripts/setup-tree-sitter-grammars.sh` gets the build's existing "parser
  dependencies were not found" message, not a silent Elixir-less build.
- Capability documentation states the Elixir subset, its unresolved cases, the
  modules whose calls are not analyzed and why, and the reflection boundary.
- A module with `use` (every GenServer, Supervisor, Application, and ExUnit
  case) omits subsequent declarations and all calls in this slice.
- This decision does not admit aliases, imports, `use` expansion, remote or
  cross-unit calls, protocols, behaviours, `REFERENCES`, `module`, `IMPORTS`,
  templates, persistence, stable schemas, or a semantic contract version.

## Verification Evidence And Planned Checks

### Evidence before acceptance

The local-call rule was checked on 2026-10-27 against Elixir 1.19.5 (OTP 28)
with one-module probe scripts:

- a local definition plus an import of the same name and arity, from another
  module or from `Kernel` (`is_nil/1`), is a compile error ("imported ...
  conflicts with local function"); with `import Kernel, except: [...]` the call
  reaches the local definition;
- a function `def case(a, b)` compiles, yet `case(x, do: ...)` still reaches
  the special form; `def case(a)` with `case(123)` calls the function and
  returns `123`, and `Macro.special_form?/2` is `true` for `case/2` and `false`
  for `case/1`;
- an import cannot shadow a `Kernel` name: `is_nil(1)` and `if(...)` with an
  imported `is_nil/1` or `if/2` are compile errors ("imported from both ...
  and Kernel, call is ambiguous");
- macros treat arguments as data: a local `defmacro render(ast)` returning
  `Macro.to_string(ast)` makes `render(helper())` the string `"helper()"`, and
  an imported custom operator macro does the same to its operands;
- a remote call `A.render(helper())` to a macro of a module that is not
  required compiles as a function call and evaluates `helper()`, also when `A`
  is nested in the caller's module;
- `defmodule Elixir.Foo` inside `Outer` defines `Foo`; `defmodule A.B` inside
  `Outer` defines `Outer.A.B`; a top-level `alias Some.Thing` before
  `defmodule Thing.Child` defines `Some.Thing.Child`, while the same alias
  inside `Outer` before a nested `defmodule Thing.Child` gives
  `Outer.Thing.Child`;
- `use GenServer`, `Supervisor`, `Application`, `Agent`, `Task`,
  `DynamicSupervisor`, and `Mix.Task` leave the `Kernel` imports unchanged but
  add requires and imports (`Supervisor.Spec`), and `use GenServer` registers
  a `@before_compile` hook that injects `init/1` when the module defines none;
  the rule above withdraws `Kernel` meaning for every `use` rather than keep a
  version-bound list of harmless ones, which on the sample below would have
  kept three more facts;
- in a nested module, a call to a function only the enclosing module defines is
  a compile error ("undefined function"), and the nested module is named
  `Outer.Inner`;
- a split run compiles with a warning and the later clause is part of the same
  function; `def` then `defp` of one name and arity, and a definition whose
  arity overlaps another's defaults, are compile errors;
- a local macro invoked before its definition is a compile error;
- a bare identifier with no binding is a compile error ("undefined variable"),
  not a zero-arity call; `1 |> inc` calls `inc/1`;
- after `use GenServer`, the module's own `child_spec/1` replaces the injected
  one and a local call reaches it.

A post-acceptance probe on 2026-11-29 (Elixir 1.19.5) corrected rule 2 for
`::`. The accepted text listed `::` among the data constructors whose children
are all code. A module defining `size/1` and `unit/1` that builds
`<<b::size(8)>>` and `<<b::integer-size(16)-unit(1)>>` never calls either
function, so the frontend's `CALLS` facts to them were false. In the same probe,
`<<b::size(helper())>>` called `helper`.

A second post-acceptance review on 2026-11-29 (Elixir 1.19.5) found two more
false facts, recorded in the
[Plan 019 progress log](../reports/019_minimal_elixir_frontend_progress.md):
- **In-clause expansion.** A function body that called `use Provider` compiled
  and discarded `helper()` unevaluated. So did one that called a same-module
  macro expanding to `require DropMacro`, `import Kernel, except: [if: 2]`, and
  `import DropMacro, only: [if: 2]`. In both, `if(helper(), ...)` and
  `DropMacro.discard(helper())` discarded `helper()`, yet the frontend recorded
  `CALLS` facts.
- **Kernel import through another spelling.** `import :"Elixir.Kernel",
  except: [def: 2]` and `alias Kernel, as: K` followed by
  `import K, except: [def: 2]` both left the module with no exported
  functions once a replacement `def/2` was imported. The frontend still
  recorded the definitions.

The two clarifications above close these gaps. A follow-up probe confirmed the
chained form (`require Elixir.Kernel, as: K` then `alias K, as: J`) and an alias
inherited by a nested module: both also exported no functions.

A corrective review of these fixes on 2026-11-29 found one more false fact.
The qualified spelling `Kernel.use(Provider)` inside a function expanded to
`require DropMacro` with nothing required in scope. `DropMacro.discard(helper())`
then returned `:dropped` without running `helper/0`, yet the frontend recorded
`run CALLS helper` as a fact. A follow-up probe showed the same for
`:"Elixir.Kernel".use(Provider)` and an alias `K.use(Provider)`. In the same
probe, `Kernel.inspect(helper())` and `Kernel.if(helper(), do: :ok)` evaluated
`helper/0`, and `Kernel.SpecialForms.require(DropMacro)` raised
`UndefinedFunctionError`, so a special form cannot be reached remotely.

A read-only estimate over one external Mix project (31 `.ex`/`.exs` files, 22
modules, no dependencies, edited while it was measured), made by walking the
Elixir AST:

- with calls walked everywhere except `quote`, about 185 local calls resolve to
  a run of their module; about 75 no-parenthesis field reads would have been
  recorded as calls, which is why they are not;
- with the code-position and `Kernel`-meaning rules above, 10 of the 22 modules
  get no call analysis, every one because of `use`, and about 160 local-call
  facts remain; the remaining recorded calls are mostly unresolved `Kernel`
  calls (`if`, `is_binary`, `is_list`, `is_map`, `is_nil`) and remote calls,
  about 60 of them to the project's own modules.

The estimate is not a frontend measurement; Plan 019 measures the
implementation.

### Planned checks

Plan 019 must add tests proving:

- `.ex` and `.exs` map to Elixir and `.eex`/`.heex` do not; `deps` and
  `_build` are not entered;
- the grammar loads through the adapter at the runtime's ABI and parses source
  that exercises the external scanner (heredocs, sigils);
- covered modules (top-level and nested), functions, and macros become
  `definition` facts with the stated roles, `name/arity` signatures,
  containment, labels, and `DEFINES`; multi-clause functions are one entity;
  defaults set `elixir.min_arity`; uncovered forms become diagnostics rather
  than silence;
- a local call resolves to the one run covering its arity in the innermost
  module, including through a pipe, a `do` block, a keyword list, an anonymous
  function, a capture body, and a default-argument range; and stays unresolved,
  with its own reason, when no run covers the arity, the run is split, or two
  runs cover it;
- a call in a nested module resolves inside that module and never to a
  same-named function of the enclosing one;
- `elixir.module` is `Foo` for `defmodule Elixir.Foo` nested in `Outer`,
  `Outer.Inner` for a sibling `defmodule Inner`, and absent for a top-level
  module after a top-level `alias`;
- no call inside the arguments of a local macro (`render(helper())`), of an
  unknown local callee, of a custom operator, or of a remote call to a module
  in a unit with `require` or `import` becomes a fact or an unresolved claim,
  while the same calls inside a local function's arguments, a `Kernel`
  function's or allowlisted macro's arguments, and an unrequired remote call's
  arguments are recorded;
- a module with `use`, `import Kernel`, `@before_compile`, or an unknown
  module-level call omits subsequent declarations, records no calls, and emits one
  diagnostic naming the form; an open `import` stops rule 4 while an `only:`
  import stops it only for the names it lists;
- `import` with options through an atom, a direct alias, a chained alias, or an
  alias inherited from an enclosing module withholds later declarations, while
  an alias of another module does not;
- a clause that calls any of these records no call inside `Kernel` arguments
  or remote arguments:
  - `use`, a local macro, or an imported-only callee;
  - a remote macro candidate under `require`;
  - `Kernel.use`, `:"Elixir.Kernel".use`, `K.use` through a `Kernel` alias, or
    an alias bound inside the clause.

  A sibling clause without such a call keeps them, and so does a clause
  calling a local function, a variable remote, a piped local function, or a
  qualified `Kernel` function or allowlisted macro;
- `case(123)` with a local `case/1` is a fact, and `case(x, do: ...)` with a
  local `case/2` is not recorded;
- bitstring modifiers (`size(8)`, `unit(1)`) never become calls to a local
  `size/1` or `unit/1`, while a call inside `size(...)` and a call as the
  segment value are recorded;
- `quote` bodies are not walked; `super` is unresolved; other special forms are
  not recorded; remote, value, and anonymous callees stay unresolved with the
  designators above; `value.name` without parentheses, bracket access, and
  sigils are not recorded, while `Alias.fun` without parentheses is;
- body edits and clause additions preserve identity, arity changes and renames
  report identity loss, a broken parse leaves previous claims stale, and an edit
  reanalyzes one unit; and
- no result introduces `module`, `IMPORTS`, `REFERENCES` from Elixir,
  approximate assertions, or a non-null semantic contract version.
