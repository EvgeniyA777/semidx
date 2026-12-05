---
title: "ADR 026: Python Level 4 — .pyi Stubs, PEP 420, TYPE_CHECKING, Generics/Protocol/TypeAlias, Decorator Refs, and Coverage"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-03"
---

# ADR 026: Python Level 4 — `.pyi` Stubs, PEP 420, `TYPE_CHECKING`, Generics/`Protocol`/`TypeAlias`, Decorator Refs, and Coverage

## Status

Accepted.

## Context

[ADR 025](025_python_mro_super_typed_receivers_and_reexports.md) brought
`frontend.python` to **Level 3** (C3 MRO, `super()`, typed receivers,
`__init__.py` re-exports & static `__all__`, stdlib decorators).

Real-world typed Python repositories additionally rely on `.pyi` type stubs
(PEP 484), implicit namespace packages without `__init__.py` (PEP 420),
`if TYPE_CHECKING:` import guards, `Protocol`/`ABC`/`Generic[T]`/`TypeAlias`
(`type X = ...`), custom decorator references (`@dec`), and measurable coverage
classification.

## Decision

Raise `frontend.python` to **Level 4** while preserving all constitutional
fail-closed guarantees:

1. **`.pyi` stub discovery and PEP 484 precedence**:
   - Discover `.pyi` files as `.python` source units in `src/source/languages.zig`.
   - Map `.pyi` paths identically to `.py` paths in `python_modules.moduleNameForPath`
     with an `is_stub: bool` flag.
   - When exactly one `.pyi` stub and one `.py` implementation share a dotted
     module name (e.g. `pkg/mod.pyi` and `pkg/mod.py`), the pair is not ambiguous;
     multiple `.pyi` or multiple `.py` providers remain `.ambiguous` with provider
     count. **Revised 2026-12-02** after
     [review round 6](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#step-2-review-decisions):
     the stub takes precedence for type lookups only (annotations,
     `TYPE_CHECKING` imports, and bases and decorators written in a stub).
     Runtime lookups (calls, constructors, bases, and decorators in `.py` code)
     follow `.py` bindings to the `.py` definition. The two lookups choose their
     providers independently, so a stub neither provides nor blocks a runtime
     module. Method calls carry no target
     ([ADR 025](025_python_mro_super_typed_receivers_and_reexports.md#method-calls-stay-unresolved)).
     A stub without an indexed `.py` gives type evidence and no
     call target. A path that returns to a module already on it stays unresolved,
     because module initialization order is not proved.
   - **Package attributes** (added 2026-12-03,
     [fix cycle 8](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-8-2026-12-03)).
     `import a.b.c` and `import a.b.c as x` read `b` from `a` and `c` from `a.b`, so
     they resolve only when each package initializer on the path leaves that
     attribute to the submodule. An initializer that binds the name another way than
     `from . import b`, or whose names are open (item 7), leaves the call unresolved.
     `from a.b import f` takes the module itself and needs no such check.
     A name that a `.py` initializer binds while the package has an indexed `.py`
     submodule or a subdirectory of the same name has no single runtime object,
     because importing the submodule rebinds it. It is neither exported nor called
     as a fact, unless the initializer binds it by importing from that submodule and
     has no `__lazy_modules__`, which lets CPython 3.15 defer that import.
   - **Dotted imports bind their root last** (added 2026-12-03,
     [fix cycle 9](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-9-2026-12-03)).
     `import a.b` binds `a` only after it has loaded `a.b`, so `a.f()` resolves only
     when every indexed module on the path parses and `a.b` is an indexed `.py`
     module or a namespace package with an indexed `.py` unit below it. Stubs are not
     evidence for a runtime load path, also not a directory of stubs. A regular
     package has its submodules in its own directory, so a path that crosses from a
     package at the repository root to a module under `src/`, or back, is withheld.
     A module that reaches `sys.modules`
     another way, such as `collections.abc`, stays unresolved here.
   - **Package initializers run first** (added 2026-12-03,
     [fix cycle 10](../reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#fix-cycle-10-2026-12-03)).
     Every import of `a.b.c`, also `from a.b.c import f` and each re-export on the
     way to a definition, runs the initializers of `a` and `a.b` first. When the unit
     that the lookup reads for one of them does not parse, the target is withheld.
     A runtime lookup reads the `.py` initializer and a type lookup the paired stub,
     so a `.py` initializer that does not parse leaves type references through its
     stub in place, and a stub that does not parse leaves calls in place. A CPython
     3.15 initializer with `lazy import`, which the pinned grammar does not parse,
     withholds its submodules the same way.
2. **PEP 420 implicit namespace packages**:
   - Submodules under directories without `__init__.py` resolve via their
     dotted paths (`import ns.sub`, `from ns.sub import f`, and relative
     `from . import b` / `from .b import f` between siblings).
3. **`if TYPE_CHECKING:` blocks**:
   - Collect `import` / `from ... import` inside top-level `if TYPE_CHECKING:`
     or `if typing.TYPE_CHECKING:` (when `TYPE_CHECKING` / `typing` is imported
     from `typing` and unshadowed) as **type-only** bindings.
   - Type-only bindings resolve type-annotation `REFERENCES` and base
     classes, while runtime `CALLS` to a `TYPE_CHECKING`-only
     name remain `unresolved` with an explicit reason.
4. **`Protocol`, `ABC`, `Generic[T]`, and `TypeAlias`**:
   - Recognize unshadowed stdlib `typing.Protocol`, `abc.ABC`, and
     `typing.Generic[...]` in class base lists so they do not force
     `bases_closed = false` on otherwise closed hierarchies.
   - Unwrap parameterized generic types (`Box[int]` -> `Box`) in type
     annotations and base lists when the outer name resolves to a covered class.
   - Resolve PEP 695 `type Alias = Target` and `Alias: TypeAlias = Target`
     in type annotations with a cycle guard. A wrapper around an alias is checked
     against the class behind it, and `X[int]` on `type X = Target` is withheld
     because CPython raises.
   - `T | None` asks the metaclass of `T` for `__or__`, so it names `T` only when
     the class hierarchy is closed. `Optional[T]` asks nothing of `T`.
   - A stdlib or builtin name has its own meaning (`Optional`, `Generic`,
     `TYPE_CHECKING`, `@dataclass`, `@cache`, `@staticmethod`) only when the scope
     that reads it reaches the module's import or the builtin, and no indexed module
     has the stdlib module's name.
5. **Decorator `REFERENCES`**:
   - Emit `REFERENCES` from decorated `function`, `class`, and `method`
     definitions to resolved local or imported decorator callables (`@dec`,
     `@mod.dec`, `@dec(...)`).
   - Decorators and annotations read the names their class body binds and the type
     parameters of the class and function before the module's names. Names are
     compared in runtime spelling, so `__f` in class `C` is `_C__f` wherever it is
     bound or read.
6. **Coverage diagnostics (`src/python_coverage.zig`)**:
   - Provide a snapshot-level coverage classifier categorizing Python `CALLS`
     and `REFERENCES` into `fact`, `ambiguous`, `open_hierarchy`,
     `external_or_builtin`, `dynamic_or_shadowed`, and `other_unresolved`.
7. **Open names and Unicode** (added 2026-12-03, fix cycle 9):
   - CPython compares identifiers after NFKC normalization, and this frontend
     compares bytes. The two agree for ASCII and for the characters listed in
     `src/frontends/python_identifiers.zig`, which normalization never changes,
     reorders, or composes.
   - A unit with any other identifier has open names, as with `import *` or a
     syntax error. None of its module names is resolved or exported.
   - The whole unit is withheld because one such identifier can be another spelling
     of any name. A full NFKC table would keep those units. It was not added because
     in about 37,000 local Python files (installed packages, a package cache, and
     the standard library) only two of CPython's own tests have an identifier that
     NFKC changes.
   - Module paths follow the same rule. A path segment that NFKC changes is not a
     module name, because CPython looks for the normalized spelling on disk.

## Consequences

- No shared-core entity or relationship kinds are added (`CORE.md` unchanged).
- All 4 levels of the Python onboarding roadmap are complete.
