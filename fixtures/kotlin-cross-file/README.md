# Kotlin Cross-File JVM Fixtures (Plan 026 Stage 0)

Zero-dependency Kotlin/JVM fixture roots owned by
[Plan 026](../../docs/plans/026_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)
and recorded in
[026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md](../../docs/reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md).

## Layout And Compilation Assumptions

- `compilation_a/` — primary independent Kotlin/JVM compilation containing
  `sample.lib` and `sample.app` declarations, explicit imports, import aliases,
  wildcard-import file isolation, extension/visibility/applicability
  counterexamples, and parameter-refinement probes. `sample/stars/` and
  `sample/app/RenamedCallers.kt` add the renaming-import controls of the
  Stage 3 review: `import p.N as M` hides `p.N` from the file's package
  level, so the original spelling reaches the `sample.stars.*` star import.
- `compilation_b/` — second independent Kotlin/JVM compilation reusing the same
  packages (`sample.lib`, `sample.app`) and symbol names (`Token`, `top`,
  `value`, `PeerFinal`, `peerTop`) with distinct runtime values to test
  cross-compilation isolation.
- `labeled_queries.json` — machine-readable labeled query manifest (schema
  version 1) mapping each query id to its root, ADR 023 rule, source file/line,
  closed-root eligibility, `kotlinc-jvm 2.4.21` oracle observation, and expected
  ADR 023 outcome (`fact` target path/role/name/line or `unresolved` fallback).

Both roots satisfy ADR 023's closed source-only JVM assumptions: Kotlin/JVM
stdlib and JDK only, no external dependencies, no Java source inputs, no
generated sources, no compiler plugins, and no custom implicit imports.

## Reproducing The Compiler Oracle

Compile and run each root independently with pinned `kotlinc-jvm 2.4.21`:

```sh
kotlinc \
  fixtures/kotlin-cross-file/compilation_a/src/sample/lib/Library.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/lib/Extensions.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/app/Peer.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/app/Callers.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/app/WildcardCallers.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/app/RenamedCallers.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/stars/Stars.kt \
  fixtures/kotlin-cross-file/compilation_a/src/sample/app/Main.kt \
  -include-runtime -d /tmp/comp_a.jar
java -cp /tmp/comp_a.jar sample.app.MainKt
javap -c -p -s -cp /tmp/comp_a.jar sample.app.CallersKt sample.app.WildcardCallersKt \
  sample.app.RenamedCallersKt sample.app.RenamedHolder

kotlinc \
  fixtures/kotlin-cross-file/compilation_b/src/sample/lib/Library.kt \
  fixtures/kotlin-cross-file/compilation_b/src/sample/app/Peer.kt \
  fixtures/kotlin-cross-file/compilation_b/src/sample/app/Callers.kt \
  fixtures/kotlin-cross-file/compilation_b/src/sample/app/Main.kt \
  -include-runtime -d /tmp/comp_b.jar
java -cp /tmp/comp_b.jar sample.app.MainKt
javap -c -p -cp /tmp/comp_b.jar sample.app.CallersKt
```
