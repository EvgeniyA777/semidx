---
title: "Physical Performance Headroom"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
summary: "Candidate physical-representation work: parallel frontend analysis with serial integration, incremental snapshot publication, compact assertions using string-pool ids, cheaper working-copy sync, and keyed unit lookup by path."
origin: "review"
claims: "none"
related: ["src/core/graph.zig", "src/core/model.zig", "src/core/relationship_index.zig", "docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md", "docs/plans/016_trustworthy_working_copy_sync.md", "docs/design/001_project_roadmap.md"]
conflicts: "Candidate 4's metadata prefilter would weaken the content-identity sync preflight that ADR 014 and Plan 016 require, so it needs its own decision."
promote_when: "Measurement on an external repository such as apache/dubbo splits cold indexing into scan, parse, integrate, and publish, and times sync per read and publish after a one-file edit, naming which candidate dominates."
---

# 005: Physical Performance Headroom

## Context

A review compared the implementation with common data-oriented Zig practice
for graph-shaped code analyzers. Several practices are already in place;
others are absent. This document records the absent ones as candidates for
future plans. None of them is a decision, and none is backed by a measurement
taken at external scale yet.

Everything here concerns physical representation, parallelism, and access
paths. ARCHITECTURE_CONSTITUTION.md section 10 places storage layout, snapshot
mechanics, and the implementation stack outside the constitution, so these
candidates do not change architectural direction. Each one must still keep
facts, unresolved and approximate assertions distinct, and must keep one
consistent graph state per query (section 5).

## Already In Place

- **Tree-sitter compiled from C sources** through `build.zig`, with no binding
  layer ([ADR 002](../adr/002_local_tree_sitter_parser_dependency.md)).
- **Typed 32-bit ids instead of pointers**: `EntityId`, `SourceUnitId`, and
  `AssertionId` are `enum(u32)` ([model.zig](../../src/core/model.zig)), and
  `Graph.IdFloor` keeps ids from being reissued across graph rebuilds
  ([graph.zig](../../src/core/graph.zig)).
- **Flat arrays**: compressed-sparse-row adjacency over `[]u32` offsets and
  positions ([relationship_index.zig](../../src/core/relationship_index.zig)),
  dense id-to-position tables, and per-unit assertion buckets.
- **Arenas**: one arena per analyzed unit in `BatchBuilder`
  ([contract.zig](../../src/core/contract.zig)), released after integration,
  and an arena-backed `StringPool` ([strings.zig](../../src/core/strings.zig)).

## Not In Place

- No `std.MultiArrayList`; the graph stores array-of-structs `ArrayList`s.
- No threads, locks, or worker pools; scanning and analysis are sequential.
- No persistence, serialization, or memory mapping. Storage and snapshot
  representation remain SPEC-owned open questions (see `MEMORY.md`).
- Strings are stored as 16-byte slices, not as pool ids. Measured on Zig
  0.16.0 on 2026-11-29: `@sizeOf(Assertion) == 192` and
  `@sizeOf(Entity) == 208`. `Producer` alone is 32 bytes (two slices).

Graph frameworks, query engines (Datalog, Cypher), and dominator or cycle
algorithms are outside the physical optimizations below.
[Idea 009](009_when_scc_pagerank_and_simd_pay_off.md) records the workloads that
could justify SCC, PageRank, or manual SIMD.

## Candidates

Ordered by expected impact. The first step for any of them is a measurement;
see [Measure First](#measure-first).

### 1. Parallel Frontend Analysis With Serial Integration

Each frontend already produces a self-contained `FrontendBatch` for one unit
in its own arena. Parsing could therefore run on a worker pool, with one
tree-sitter parser per worker, while integration into the graph stays serial
and in a deterministic order. Cross-unit resolution happens during
integration, so exactness and ordering are unaffected.

Expected gain: cold indexing and large resyncs on repositories with thousands
of units. Open points: the correct concurrency API in Zig 0.16.0 (`std.Io` or
threads) must be checked against the 0.16.0 sources before design, and
deterministic snapshot order must be proven unchanged.

### 2. Incremental Snapshot Publication

`Graph.publish` copies every live entity, assertion, diagnostic, and identity
event into a new snapshot and rebuilds the relationship index on every
revision. Publication cost therefore grows with the repository, not with the
edit. At the Dubbo probe size (about 230,000 assertions) that is roughly 44 MB
of copying per publish before the index is rebuilt (an estimate from the
measured struct size, not a timing).

Direction: let a snapshot reference immutable per-unit segments and rebuild
only the segments whose unit changed, together with the index slices derived
from them. Any design must keep each published snapshot immutable and
complete.

### 3. Compact Assertion Representation

Replace string slices inside `Assertion` and `Entity` with `u32` pool ids,
and `Producer` with a small index into a producer table. Estimated reduction
is 3-4x in graph memory, which matters for sustained local sessions and for
the early memory screening in the
[roadmap](../design/001_project_roadmap.md#adoption-levels).

A struct-of-arrays layout (`MultiArrayList`) is a secondary step at most.
Queries reach assertions through CSR positions, which is random access, and
Plan 011 already removed the full scans where struct-of-arrays layout pays
off most.

### 4. Cheaper Working-Copy Sync

Every graph read rescans and rehashes the source state, at about 8-10 ms per
call on 93 units (`MEMORY.md`). Extrapolated linearly, 4,000 units would cost
about 0.4 s per call; this is an extrapolation, not a measurement.

Options:

- Parallel hashing, which keeps the current guarantee.
- A metadata prefilter (size, modification time, inode) before hashing. This
  is faster but weakens the fail-closed sync guarantee of
  [Plan 016](../plans/016_trustworthy_working_copy_sync.md) and
  [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
  so it needs its own decision.

### 5. Keyed Unit Lookup By Path In Snapshots

`Snapshot.unitByPath` is a linear scan over units. A path-keyed table built at
publication would make it constant time. Small change, small gain.

## Measure First

Before choosing among these candidates, measure on an external repository such
as apache/dubbo:

- cold indexing time, split into scan, parse, integrate, and publish;
- sync time per graph read;
- publish time and peak memory after a one-file edit.

If parsing dominates cold indexing, candidate 1 comes first. If publication
dominates edits, candidate 2 comes first. Candidate 3 follows memory
screening results.
