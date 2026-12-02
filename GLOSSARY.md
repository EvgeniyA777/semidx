---
title: "Project glossary"
doc_type: "reference"
lifecycle: "active"
status: "active"
agent_action: "reference_for_context"
updated: "2026-12-01"
---

# semidx Glossary

The canonical vocabulary of the project: one term, one meaning, used the same
way in documentation and in the implementation.

## What This File Is Not

This file is not normative. It has no version, no amendment procedure, and no
authority over architecture. It records what words mean so that the documents
which *do* constrain the architecture can be read precisely. It is expected to
grow and change as the project learns.

Five terms are deliberately absent. `entity`, `node`, `relationship`,
`assertion`, and `fact` are defined in
[ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md) under Defined
Terms, because the distinctions they draw are themselves architectural
constraints. Repeating them here would give them two owners. Look them up
there.

## Terms

**analysis context** — Frontend input built from current graph facts and other
analysis-side evidence so a frontend can decide whether a source construct
resolves exactly, stays unresolved, or is outside coverage. Analysis context is
not itself graph authority: only assertions emitted and reconciled into the
graph become observable graph claims.

**aspect** — One separately comparable part of what a unit exposes to others,
recorded in a projection so that a change reaches only the units whose answers
may depend on that part. Java's class-shape projection keeps a class-level
aspect and one aspect per method name, so editing one method owes work to that
method's readers rather than to every reader of the class. *Class shape* says
what is exposed; the aspect is the grain at which a change to it is noticed.

**candidate card** — The bounded description of one graph candidate that a
*ranking projection* sends to its provider, built from the current snapshot
under the data categories the operator consented to. It carries no source text
and no process-local id
([ADR 013](docs/adr/013_optional_jev_ranking_projection.md)).

**capability matrix** — The published statement of what `semidx` can and cannot
analyze, per language, producer version, and entity or relationship kind,
including identity limitations of frontends and source ingestion. It exists so
partial coverage is visible to consumers rather than hidden behind a
uniform-looking graph.

**class shape** — The part of a covered type other units' analysis depends on,
as distinct from the type's existence: its current declared member set, the
access of those members within a frontend's covered rules, and whether it
declares supertypes. It is not a graph kind and not an inheritance model; it
names which provider changes oblige a dependent unit to be reanalyzed. What
counts as class shape for a given language is owned by that language's ADR and
reported in the [capability matrix](docs/spec/capability_matrix.md); this entry
records the concept, not the roster.

**clause run** — In the Elixir frontend, the consecutive `def`, `defp`,
`defmacro`, `defmacrop`, `defguard`, or `defguardp` clauses of one name, arity,
and construct, recorded as one definition. Clauses of the same name and arity
separated from an earlier run are *split or conflicting*, and calls to them are
not facts ([ADR 016](docs/adr/016_add_minimal_elixir_frontend.md),
[ADR 020](docs/adr/020_elixir_exunit_open_imports_captures_and_protocols.md)).

**code position** — A place in Elixir source whose meaning as evaluated code
the frontend has established. A macro receives syntax and may return it as data,
so calls are recorded only in code positions and nothing else is walked
([ADR 016](docs/adr/016_add_minimal_elixir_frontend.md)).

**confirmed absence** — A diagnostic stating that analysis ran, its coverage
applies, and the thing is not there. It differs from an *unsupported construct*
and from unavailable or failed analysis, none of which supports a claim that
anything is absent.

**consumer** — Anything that reads the graph rather than producing it: search,
AI agents, IDE integration, impact analysis, documentation linkage, or future
compilation tooling. The direction is the point: consumers depend on the graph,
never the reverse.

**containment** — A direct parent-child claim that one entity is immediately
inside another source or program container. It describes source organization or
program nesting, not by itself the introduction of a program definition. For
example, a repository containing a file is containment.

**content identity** — Evidence that two observed source-unit contents are the
same bytes, currently recorded as a SHA-256 value. It is evidence used by
source-unit correspondence; it is not a semantic identity by itself.

**continuation cursor** — A preview-tool token that resumes a truncated list.
It is bound to the process, tool, arguments, and snapshot revision that issued
it, so it is refused rather than applied to a different state of the graph.

**covered** — Inside a producer's currently implemented exact rules. A covered
construct, shape, or rule is one the producer can decide exactly today; anything
outside it stays unsupported or unresolved, and those answers stay
distinguishable from each other. Covered is therefore a claim about a producer's
present reach rather than about the language, it changes as frontends grow, and
what it currently reaches per language is reported in the
[capability matrix](docs/spec/capability_matrix.md).

**dependency declaration** — A record that one source unit's analysis read
something about another source unit. A change to the provider obliges the
dependent to be reanalyzed. The record says nothing by itself about import
semantics, module membership, or program availability.

**dependent source unit** — A source unit whose analysis result declared that it
read information supplied by another source unit. When the provider changes, the
dependent is a candidate for reanalysis even if its own bytes did not change.

**definition introduction** — A narrower claim that a container directly
introduces a program definition. For example, a file may introduce a class,
namespace, function, or variable definition, and a class may introduce a method.
This is intentionally distinct from containment: a repository containing a file
does not by itself introduce the file as a program definition. Relationship
names and admission status are owned by [CORE.md](CORE.md).

**designator** — The target of an unresolved relationship: a name read from
source that no entity was established for. It is a structured name, the
identifier the producer read plus a *qualifier* only where the producer knows
the prefix the source wrote names a scope. It never becomes a node, and equal
designator names are not evidence of one target
([ADR 010](docs/adr/010_designator_is_a_structured_name.md)).

**detail level** — A preview-tool output mode that controls how much graph
detail a consumer asks for. Detail levels may change the shape and size of an
experimental consumer response, but they do not change the semantic model or the
resolution of any assertion.

**diagnostic** — A recorded, attributed statement about analysis itself rather
than about the program: analysis was unavailable, analysis failed, a construct
is unsupported, or an absence is confirmed. The four stay distinct because each
supports a different conclusion about a missing claim.

**dogfood** — Evidence gathered by running `semidx` on this repository or a
temporary copy of it. Dogfood checks are useful because they exercise real
project patterns, but they are still evidence for the current implementation,
not a broad language-support claim.

**edge** — The graph's representation of a relationship. Use it only where the
representation itself is the subject; the relationship is the thing being
modeled, the edge is how it is stored.

**evidence text** — Bounded source text recorded with an assertion as evidence
for what the producer observed, such as a name or callee. MCP output omits it by
default; enabling it is separate from returning arbitrary source bodies.

**extension label** — A language-specific key and value a frontend attaches to
an entity or assertion it establishes, such as a construct kind or a package
name. A label is part of what the producer recorded, so it is graph content a
later analysis may read back — unlike a *projection*, which carries no
authority. Labels are how language-specific meaning stays out of the shared
core; the per-language roster is reported in the
[capability matrix](docs/spec/capability_matrix.md), and the catalogue itself is
owned by [SPEC.md](SPEC.md).

**external target** — A relationship target entity that was established outside
the source unit currently being analyzed and supplied to the frontend through
analysis context. Reconciliation must still validate that the target is current,
compatible with the relationship kind, and backed by a dependency declaration.

**fail closed** — To return an error and no answer when the condition an answer
depends on cannot be confirmed, instead of answering from what is at hand. The
*sync preflight* is the main instance.

**false fact** — A claim presented as a fact that the program does not bear
out, such as a call edge to a function that call can never reach. It is a
defect of a different kind from a *false negative*: a producer may decline a
claim it cannot establish, but must not guess one.

**false negative** — A relationship the program has that the graph does not
record as a fact, because it is unresolved, unsupported, or not recorded. Known
false negatives are limits of coverage, reported in the
[capability matrix](docs/spec/capability_matrix.md).

**fingerprint** — One possible mechanism for recognizing that some aspect of an
entity's meaning changed. A future design may use semantic revisions,
dependency generations, change epochs, or another mechanism instead. The
requirement is the semantic ability to distinguish changes that matter
differently, not this word.

**freshness** — Whether an assertion was established about the current contents
of the source unit it was observed in. It is a separate axis from *resolution
level*, and collapsing the two loses information in both directions: a fully
resolved fact about source that has since changed is still a fact about what its
producer read and still not current, while an unresolved assertion about the
contents on disk right now is current and still unresolved.

**frontend** — A language-specific component that produces assertions about
source code for the model: a parser, a Tree-sitter grammar, a SCIP indexer, a
compiler API, a language server, a static analyzer, or a custom extractor.
Frontends differ in coverage and in how much they resolve. They do not define
the model they feed.

**habit loop** — The repeatable local agent workflow for using the MCP preview:
start with graph-backed orientation, follow focused definition or context calls,
read exact files only where needed, and refresh after edits before trusting new
graph answers.

**identity correspondence** — Evidence that an entity or source unit observed
before and after a change is the same semantic thing. Exact correspondence may
be recorded as established; heuristic evidence may be recorded only without
pretending it is a fact.

**identity event** — A recorded outcome of reconciliation for an entity or
source unit, such as preserved, created, removed, or lost. It makes identity
preservation or identity loss observable instead of hiding it as an unrelated
delete/create sequence.

**identity loss** — The outcome of reconciliation when correspondence cannot be
established for something that existed before: its id does not carry over. It is
recorded as an *identity event* so the break is visible as a break.

**import alias** — Frontend-local evidence that a source-language alias refers
to an imported source unit or package under a frontend's covered rules. An
import alias is not a graph relationship by itself and does not admit `IMPORTS`
or `module`; those candidates are owned by [CORE.md](CORE.md).

**invalidation** — The process of deciding which source units must be
reanalyzed because a source change may affect assertions they previously
produced. Invalidation is driven by changed contents, dependency declarations,
and producer-specific channels, of which Java package exports are the first. A
producer-specific channel is needed exactly where an earlier answer was
unresolved and so declared no dependency to propagate along; the roster of
channels therefore grows with the producers that need one, and which channels
are specified is owned by [SPEC.md](SPEC.md). *Reader hints* are how a channel
finds the units it owes.

**Kernel meaning** — The Elixir frontend's precondition that `def`, `if`, `|>`,
and the other `Kernel` forms mean what `Kernel` defines in a given scope. A form
that may redefine, replace, or shadow them withdraws it, and the frontend then
withholds the claims that relied on it
([ADR 016](docs/adr/016_add_minimal_elixir_frontend.md)).

**local MCP preview** — The experimental local stdio MCP consumer over published
graph snapshots. It is a preview tool surface, not a published semantic
contract, and it does not define graph semantics.

**narrowing hint** — Usage guidance on a truncated preview result naming the
declared arguments that would make the next query narrower. It is not a claim
about the program.

**producer** — The named and versioned component that made an assertion or a
diagnostic, such as `source-ingestion` or `frontend.java`. The *provenance* of
a claim names its producer; a changed producer version may yield different
claims from the same source.

**projection** — A derived view that is not a source of truth: a lexical index,
a vector index, an embedding window, a rendered snippet, a rendered subgraph, or
an analyzer-side candidate table such as a package, member, or hint lookup. A
projection may be derived from the graph or built directly from source text.
Either way it can be rebuilt or discarded without losing graph meaning, and
either way it may discover, rank, or render — never establish a program
relationship. *Analysis context* is what a projection hands one frontend for one
source unit: the projection is the table, the context is the answer read out of
it, and neither carries authority.

**provenance** — The record of what produced an assertion: source ingestion, a
frontend, an analyzer, exact system resolution, or another recorded method.

**provider source unit** — A source unit whose current graph facts were read by
another unit's analysis. Provider changes can invalidate dependents through
dependency declarations or producer-specific export tracking.

**qualifier** — The part of a *designator* naming the scope the source wrote in
front of the name, such as an import alias, a namespace, or a type. It is absent
where the prefix is a value expression or the producer cannot tell
([ADR 010](docs/adr/010_designator_is_a_structured_name.md)).

**ranking projection** — An optional consumer-side *projection* that only
reorders graph-selected candidates. It cannot create, resolve, or change a graph
claim, its output is recorded apart from resolution and producer, and sending
data to its provider needs explicit operator consent
([ADR 013](docs/adr/013_optional_jev_ranking_projection.md)).

**reader hint** — A conservative record of which source units may read some
piece of another unit's evidence, kept by a projection so that a change to that
evidence can reach a unit whose earlier answer declared no dependency, because
an unresolved answer read no provider. A hint may be a superset: reanalyzing a
unit that no longer reads the evidence costs a pass and changes no claim.
Under-inclusion is a freshness defect, over-inclusion is only a cost, and the
asymmetry is deliberate.

**reason family** — The class an explanation of a negative answer belongs to,
such as no source, out of scope, ambiguous, overloaded, or outside covered
shapes. Tests and measurements assert the family so that the wording of an
explanation can improve without reading as a regression, while a change of
family stays a change of meaning.

**reconciliation** — Applying one frontend's account of one source unit to the
existing graph: deciding from identity evidence what corresponds to what was
there, and recording the rest as created, removed, or lost. It is the only path
into the graph for frontend output, on a first build and on every edit.

**release candidate** — A repository state that has passed the named local gate
for a planned release but has not necessarily been tagged or distributed.

**release gate** — The documented set of verification commands, runtime smoke
checks, documentation checks, and residual-risk review required before a release
or preview handoff may be considered ready.

**resolution level** — How far an assertion's semantic claim was established.
The categories are constitutionally distinct; the concrete enumerated values and
their encoding are schema requirements owned by [SPEC.md](SPEC.md).

**response budget** — A preview-tool constraint on response size or shape,
expressed through item limits, detail levels, include flags, and explicit
metadata rather than by cutting JSON bytes. Response budgets keep consumer
context usable without changing graph authority.

**semantic contract** — A future published promise about the semantic model,
schema shape, capability matrix, and migration behavior exposed to consumers.
The current preview reports `semantic_contract_version: null`; publication and
migration procedures are owned by [SPEC.md](SPEC.md).

**snapshot** — One consistent state of the graph: the state a query is answered
against. A consumer never observes a graph assembled from more than one
snapshot.

**source root** — For a Java unit, what remains of its path once the directories
its declared package spells and the file name are removed from the end. It is
derived from the unit alone, with no build descriptor, and a unit whose path
does not spell its package has none
([ADR 008](docs/adr/008_java_visibility_boundaries.md)).

**source-derived graph values** — Paths, names, designators, ranges, ids,
diagnostic messages, and other values returned from the graph that are derived
from local source without being source text. A designator is a name in parts —
the identifier a producer read, plus the scope the source wrote in front of it
where the producer knows there is one — and never a run of source text
([ADR 010](docs/adr/010_designator_is_a_structured_name.md)). Sending them to a hosted consumer is
still outbound source-derived data and requires the user's configured
destination and consent boundary.

**source ingestion** — The producer path that discovers source units and records
source-organization facts such as repository/file entities and containment. It
does not by itself establish program relationships.

**source-state identity** — A deterministic value over one complete source
discovery scan's visible input: its scan policy, every scanned unit's path,
language, and content identity, and every scan diagnostic, in a fixed
normalized order. It identifies what discovery observed, not graph semantics:
two processes scanning the same visible source state under the same policy
produce the same identity, and the same identity under another producer
version may still yield different assertions. It is not a semantic identity
and never replaces *snapshot* revision, which keeps its own process-local
ordering meaning
([Follow-up 021](docs/followups/021_snapshot_revision_is_not_a_content_identity.md),
[ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).

**source text** — The literal contents of source files or snippets from them.
Source text is distinct from source-derived graph values and from bounded
evidence text.

**source unit** — An independently addressable source input presented to
analysis, such as a discovered file. Its identity is allocated by the graph and
is not its path; path is a property that can change.

**source-unit registry** — The graph-maintained table of known source units,
their allocated ids, current paths, language, content identity, tombstone state,
and correspondence evidence across rescans.

**stale** — The state of a source unit whose contents changed without a
successful reanalysis, and of the assertions that describe its earlier contents.
A stale unit is not an empty one: withdrawing its assertions would claim an
absence nothing observed, and presenting them as current would claim they
describe source that is no longer there. They stay recorded, stay attributed,
and stop answering queries that did not ask for them.

**supertype chain closure** — The condition that every supertype reachable from a
Java type is a current fact naming a current indexed type inside the visibility
scope. A closed chain is used only to rule a member name out, never to select an
inherited member; an open chain leaves the answer unresolved
([ADR 011](docs/adr/011_java_hierarchy_from_indexed_source.md)).

**symbol** — A named entity, one a frontend can address by a stable name. A
symbol is a subset of entities: anonymous constructs are entities but not
symbols.

**sync preflight** — The source discovery scan and source-state identity
comparison a local MCP consumer runs immediately before answering a
graph-reading tool call or performing synchronization. A match permits the
read; a mismatch or scan failure fails the call closed and names
synchronization as the next action, rather than answering from a snapshot the
preflight could not confirm still matches the working copy
([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).

**tool schema** — A consumer-interface schema that advertises the accepted
arguments for an experimental tool surface such as MCP. Tool schemas describe
how to ask for graph projections; they are not semantic schemas and do not
define graph meaning.

**truncation** — An explicit report that a bounded result omitted additional
items. Truncation must say which result set was bounded and preserve enough
metadata for the consumer to decide whether to make a narrower or more detailed
follow-up query.

**unresolved mention** — A recorded assertion whose producer could not resolve
it and whose designator name equals a definition's name exactly, in that
definition's language, rendered beside that definition so the claim can be found
from the name it wrote. A mention is a name match over unresolved claims, never
a relationship to the definition it is shown beside: it keeps its own
resolution, reason, producer, freshness and evidence, and names no target. It
establishes nothing, which is why it does not contradict
[ADR 003](docs/adr/003_reject_name_match_assertions.md); the designator it
matches on is the structured name
[ADR 010](docs/adr/010_designator_is_a_structured_name.md) defines.

**unsupported construct** — Source that exists but lies outside a producer's
*covered* rules, reported by a diagnostic. Nothing is claimed about it, which is
not the same as claiming it contains nothing.

**visibility scope** — The set of units whose definitions a referring unit may
resolve names to. It bounds exact resolution and is decided by each language's
rules; for Java it follows from the *source root*
([ADR 008](docs/adr/008_java_visibility_boundaries.md)), and for Elixir from the
Mix application and `main`/`test` tree
([ADR 019](docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md)).

**work bound** — A deterministic assertion about how much work an operation
inspects — candidates, records, or propagation rounds — committed as a test
rather than as a wall-clock threshold. It is chosen because it fails under the
access path it replaced and stays reliable on any machine, which a timing
threshold does not. Wall-clock measurements remain useful as observations of
what users feel; they are not the committed bound.

**working-copy status** — Whether a source discovery scan run immediately
before an MCP result matches the source-state identity paired with the
published snapshot: `in_sync`, `out_of_date`, or `scan_failed`. It is a
separate axis from snapshot-relative *freshness* (`pending`/`current`/`stale`):
a unit reported `current` still describes only what the published snapshot
holds, not whether the configured root still has those bytes
([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).

## Document Ownership

The [documentation policy](docs/agent-policy/documentation.md#canonical-ownership)
maps the constitutional document roles to their current files. The rationale is
in [ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md); the core roster is in
[CORE.md](CORE.md); requirements and schema vocabulary are in [SPEC.md](SPEC.md);
and conformance scenario families are in [CONFORMANCE.md](CONFORMANCE.md).
Conceptual vocabulary stays here.

Some vocabulary is owned by the document that defines it and is deliberately not
repeated here: *hard gate*, *observation*, and *gate profile* belong to the
[habit loop gate](docs/mcp/habit_loop_gate.md), and delivery process terms to the
[documentation policy](docs/agent-policy/documentation.md).
