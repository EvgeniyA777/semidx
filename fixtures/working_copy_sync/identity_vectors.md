# Source-State Identity Vectors — Frozen Inputs

Frozen by [Plan 016](../../docs/plans/016_trustworthy_working_copy_sync.md)
Stage 0, for [ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
D2 and Plan 016's "Source-State Identity Encoding" contract, ahead of Stage 1
implementing `semidx-source-state-v1`; this file fixes the *inputs* first, so
the encoding is built to match a frozen case rather than a case invented next
to convenient code.

**Stage 1 update:** implemented in `src/source/identity.zig`. The seven cases
below are proven as unit tests there, built directly against small in-memory
`ScannedUnit`/`ScanDiagnostic` values with the same shape as this file
describes, rather than against `units/unit_01.zig`..`unit_09.zig` file by
file — the nine-unit fixture stays the shared input for the Stage 5 gate
regression test and is not duplicated here. The two-independent-processes
property is proven at two levels: `discovery.scanDir` called twice over the
same temporary tree (Stage 1), and two real `semidx-mcp` subprocesses over
the same content reporting the same `source_state_id` (Stage 6,
`tests/mcp_smoke_test.zig`).

**Stage 6 update (review finding):** cases 1 (Empty) and 2 (One Unit) now also
pin the literal 64-hex output, not only equality/inequality between computed
values — `pinned_empty_vector` and `pinned_one_unit_vector` in `identity.zig`.
Proving only that two computed values agree or disagree cannot catch an
encoding change that both a test's "before" and "after" run would still agree
on internally (a reordered field, a flipped endianness, a changed separator)
but that silently changes what every other process computes against the same
tree. A first version of this fix pinned two values computed from an *empty*
exclusion policy and a synthetic unit, not from this file's actual "default
policy" and `units/unit_01.zig`; a follow-up review caught the mismatch
between what the comment claimed and what was actually hashed. The pinned
values now are computed from exactly what cases 1 and 2 above specify:
`scan_mod.default_excluded_directories` (unsorted as declared — `calculate`
sorts its own copy, so passing it unsorted still proves the real default
policy hashes correctly) and `units/unit_01.zig`'s real bytes, read at test
time through a `semidx_working_copy_sync_fixtures` build-option module
(`build.zig`) rather than embedded, so the pinned test and this committed
fixture file cannot silently drift apart. The remaining five cases (reordered,
byte-change, path-change, diagnostic-change, policy-change) are still proven
by equality/inequality only, since their point is specifically the
*relationship* between two scans (same input in a different order; one input
changed against a baseline), not one output value in isolation.

**Plan 018 update:** the default exclusion policy gained `.venv`, `venv`,
`.tox`, and `.nox` ([Plan 018](../../docs/plans/018_minimal_python_frontend.md)
Stage 3). Cases 1 and 2 are "default policy", and the policy is hashed, so both
pinned values in `identity.zig` were recomputed from the implementation and
recommitted with that change. The encoding itself did not change.

**Plan 019 update:** the default exclusion policy gained Mix's `deps` and
`_build` directories ([Plan 019](../../docs/plans/019_minimal_elixir_frontend.md)
Stage 3). Both pinned values in `identity.zig` were recomputed from the
implementation and recommitted with that change. The encoding itself did not
change.

**Plan 020 update:** the default exclusion policy gained Gradle's `.gradle`
and `build` directories ([Plan 020](../../docs/plans/020_minimal_kotlin_frontend.md)
Stage 3). Both default-policy vectors were recomputed from the implementation.
The encoding remains `semidx-source-state-v1`.

**Plan 021 update:** the default exclusion policy gained Swift Package
Manager's `.build` and `.swiftpm` and Xcode's `DerivedData`
([Plan 021](../../docs/plans/021_minimal_swift_frontend.md) Stage 3), after
Plan 020's Gradle entries. Both default-policy vectors were recomputed from the
implementation against the combined list. The encoding remains
`semidx-source-state-v1`.

Every case names: the discovery budgets and exclusion policy in force, the
scanned units (path, language, content), and the scan diagnostics (kind, path,
message), in the order Stage 1's `SourceScan` will hold them before
normalization. "Default policy" means the discovery budgets and excluded
directories `src/source/discovery.zig` already applies with no fixture-local
override.

## 1. Empty

- Policy: default.
- Units: none.
- Diagnostics: none.

## 2. One Unit

- Policy: default.
- Units: `units/unit_01.zig` (Zig, content = the file's current bytes).
- Diagnostics: none.

## 3. Reordered Input

Same visible source state as the nine-unit set below, discovered in two
different host directory-iteration orders (for example, forward and reverse
`readdir` order simulated by feeding the scanner the same unit set built in
each order). The identity must be identical in both orders — this is the
input-order independence Stage 1 proves, not a second distinct source state.

- Policy: default.
- Units: `units/unit_01.zig` .. `units/unit_09.zig`, presented to the hasher
  in two different pre-sort orders.
- Diagnostics: none.

## 4. Byte Change

The nine-unit set with `units/unit_03.zig`'s bytes replaced by
`units/unit_03_edited.zig`'s bytes at the same path. Must differ from the
unedited nine-unit identity.

- Policy: default.
- Units: `units/unit_01.zig`, `units/unit_02.zig`,
  `units/unit_03_edited.zig` (presented at path `unit_03.zig`),
  `units/unit_04.zig` .. `units/unit_09.zig`.
- Diagnostics: none.

## 5. Path Change

The nine-unit set with `units/unit_03.zig`'s unedited content presented under
path `renamed_unit_03.zig` instead of `unit_03.zig`. Must differ from the
unedited nine-unit identity even though every unit's language and content
digest is otherwise identical.

- Policy: default.
- Units: `units/unit_01.zig`, `units/unit_02.zig`,
  `units/unit_03.zig`'s content at path `renamed_unit_03.zig`,
  `units/unit_04.zig` .. `units/unit_09.zig`.
- Diagnostics: none.

## 6. Diagnostic Change

The nine-unit set with one added scan diagnostic that carries no unit content
change. Must differ from the unedited nine-unit identity.

- Policy: default.
- Units: `units/unit_01.zig` .. `units/unit_09.zig`, unchanged.
- Diagnostics: one, `kind: unsupported_construct`,
  `path: unit_03.zig`, `message: "synthetic fixture diagnostic for Stage 1
  vector 6"`. This exact diagnostic is fabricated for the vector; it does not
  need to be one `unit_03.zig`'s real content produces, because this vector
  proves diagnostic inclusion, not diagnostic accuracy.

## 7. Policy Change

The nine-unit set scanned under a different, still-valid discovery policy
(Stage 1 must pick one concrete difference when it implements this vector —
for example an additional excluded directory name that matches nothing under
this fixture, so the visible unit set stays identical while the recorded
policy differs). Must differ from the unedited nine-unit identity because the
policy is hashed, even though no unit or diagnostic changed.

- Policy: default plus one additional excluded-directory entry not present
  under `units/` (Stage 1 names the exact entry when it implements this
  vector).
- Units: `units/unit_01.zig` .. `units/unit_09.zig`, unchanged.
- Diagnostics: none.
