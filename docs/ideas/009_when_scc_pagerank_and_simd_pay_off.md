---
title: "Evaluate SCC, PageRank, and SIMD against specific semidx workloads"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-05"
summary: "Record the concrete cycle-reporting, candidate-ranking, and performance questions that would justify evaluating SCC, PageRank, or manual SIMD."
origin: "conversation"
claims: "checked"
claims_as_of: "2026-12-05"
related: ["CORE.md", "docs/plans/032_bounded_call_paths_for_impact_analysis.md", "docs/plans/015_optional_jev_ranking_projection.md", "docs/ideas/005_physical_performance_headroom.md", "docs/reports/011_external_scale_graph_query_indexes_progress.md", "docs/reports/012_java_semantic_quality_without_query_regression_progress.md"]
promote_when: "A concrete cycle-reporting task identifies its dependency graph, labeled MCP queries show a ranking gap over simple baselines, or a representative profile isolates a costly SIMD-suitable loop."
---

# 009: When SCC, PageRank, And SIMD Pay Off

[Plan 032](../plans/032_bounded_call_paths_for_impact_analysis.md#goal-and-scope)
answers whether one definition reaches another through established calls. The
three ideas below address different questions and require different evidence.

## Strongly Connected Components For Dependency Cycles

In `A → B → C → A`, `A`, `B`, and `C` form a strongly connected component.
Each can reach the other two. Tarjan's algorithm finds these components in time
linear in vertices and edges. A review can use the result to identify groups
that are coupled in both directions and inspect the relationships that keep
them coupled. [Tarjan, 1972](https://epubs.siam.org/doi/abs/10.1137/0201010)

Choose the nodes and relationship meaning before choosing the algorithm.
Definition-level `CALLS` can reveal mutual recursion. Grouping those calls by
file can reveal cyclic coupling through calls from different functions.
Build-module import cycles require evidence for
module boundaries and import dependencies. Shared `module` and `IMPORTS` are
still candidates in [CORE.md](../../CORE.md#module).

**When to evaluate.** Start with a specific review task. One possible first
query would group files by cycles of current `CALLS` facts and cite the call
sites behind an example cycle. Choose a language-specific module projection
only when the task and available evidence call for it. Keep the result a
consumer projection over the selected graph relationships.

## PageRank For Choosing Which Candidates To Show First

Global PageRank estimates a node's structural importance from its incoming
links and the importance of their sources. In a caller-to-callee graph, a
widely used helper such as `trim` could rank highly across the repository. A
question about how `handleInvoice` reaches `parseCurrency` needs the specific
chain, which may run through a rarely used `normalizeCurrency`.
Topic-sensitive and personalized PageRank can bias scores toward a question or
starting region. [Haveliwala, 2002](https://ilpubs.stanford.edu/573/1/2002-6.pdf#page=1)

**When to evaluate.** Use labeled MCP queries where useful candidates compete
for a limited response budget. Compare any PageRank feature with current graph
order, distance from the focus, and counts of confirmed incoming links. Keep
the candidate set and labels fixed when comparing order. Use the ranking
measures from [Plan 015](../plans/015_optional_jev_ranking_projection.md),
including Recall@k and NDCG, and measure the cost of computing or refreshing
scores when the snapshot changes. Scores can order material for a reader.
Established paths and relationships retain their graph evidence under
[constitution §1](../../ARCHITECTURE_CONSTITUTION.md#1-semantic-graph-is-the-product).

## Manual SIMD For A Profiled Inner Loop

SIMD applies the same operation to several elements together. In semidx, CSR
already puts relationship positions in contiguous arrays. Traversal uses those
positions to read assertion records, check kind and freshness, and update
visited state. Variable bucket lengths, indexed reads, and early exits make the
benefit of manual vectorization workload- and target-dependent. LLVM's
vectorization cost model accounts for the cost of gather and scatter.
[CSR layout](../../src/core/relationship_index.zig#L21) ·
[Current traversal](../../src/mcp/tools.zig#L1954) ·
[LLVM vectorization](https://llvm.org/docs/Vectorizers.html#scatter-gather)

The existing measurements support reducing work first. For one depth-two
query on a synthetic graph with 244,559 assertions, the CSR index reduced
candidate inspections from 1,222,795 to 16. In a historical Apache Dubbo run,
one-file edits reanalyzed 73 to 363 units and took 0.46 to 1.00 seconds. These
measurements motivate separating working-copy verification, reanalysis and
publication before optimizing the traversal loop. A profile is still needed
to attribute time to individual kernels.
[Index work counts](../reports/011_external_scale_graph_query_indexes_progress.md#external-scale) ·
[Dubbo edit measurements](../reports/012_java_semantic_quality_without_query_regression_progress.md#stage-7-external-remeasurement-documentation-and-closure)

**When to evaluate.** Profile a representative workload following
[Idea 005](005_physical_performance_headroom.md#measure-first). If a dense loop
accounts for a material share of request time, compare scalar and vector
versions on the same corpus and snapshot with identical results. Intersecting
large sorted neighbor lists is one possible kernel if a future query needs it.
Measure both the loop and the full MCP operation. For example, doubling the
speed of a kernel that accounts for 10% of the original request time reduces
total time by 5%.
