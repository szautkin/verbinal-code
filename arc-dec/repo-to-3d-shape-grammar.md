# From Repository to 3D: A Shape Grammar and Method for Visualizing Software Architecture

*A computer-science specification. It defines (1) how to dissect a repository into an analyzable graph of files, functions, and dependencies; (2) how to classify each element into an architectural construct; and (3) a **shape grammar** that assigns every construct a 3D form, with the reasoning for each. No source code — pseudocode and method only. This document is the design layer beneath the field guide (recognition criteria) and the Volatility Galaxy (one reference layout).*

---

## 0. Thesis and scope

The system specified here is an **architecture-reconstruction pipeline with a visual codomain**. It takes a repository, recovers an approximate model of its architecture, and renders that model as 3D geometry in which **shape carries meaning**. Reading the scene is recognition; specifying the scene is generation. The two are inverse.

Three commitments shape everything below:

1. **Channel separation.** Each independent property of an element is carried by exactly one visual variable. Shape encodes *what kind of construct it is*; hue encodes *which paradigm*; radial position encodes *volatility* (the stable↔volatile spine from the field guide); scale encodes *magnitude*; surface finish encodes *purity/effectfulness*; orientation encodes *dependency direction*; small badges encode *special properties*; opacity encodes *classification confidence*. No variable does double duty. This is what makes a scene *readable* rather than decorative.

2. **Role-isomorphism.** The same architectural *role* gets the same *base shape* across all paradigms; only the hue changes. A Port (Onion), a Msg/Action contract (MVU), a GenServer's callback face (OTP), and a HAL (embedded) are all the **same role** — a boundary contract — so they are all the same shape (a ring), differing only in colour. This is the central insight of the field guide made visible: a viewer learns ~15 shapes once and then reads any codebase, in any language, at a glance.

3. **Heuristic honesty.** Construct recognition from source is *approximate* — it is program comprehension, not ground truth. Every classification therefore carries a **confidence**, surfaced as opacity, and the pipeline is **deterministic and stable** (same repo → same scene; small code change → small visual change) so the scene is usable as a longitudinal diagnostic.

Granularity is multi-scale: a **function** is the atomic glyph; a **file** is a container whose shape aggregates the functions inside it; a **module/directory** is a platform whose tint is its dominant paradigm. The grammar is defined at all three scales (§4.6).

---

## 1. The program model (the input)

Parse the repository into a **typed property graph** `G = (V, E)`. This is the only object the rest of the pipeline consumes; producing it is the language-specific part (one parser/AST + import resolver per language), and everything downstream is language-agnostic.

**Node kinds** `V`, each with a stable `id` and a `scale`:

```
Module      (a package / top-level directory)         scale = 2
File        (a compilation/source unit)               scale = 1
Type        (class / struct / record / interface /
             behaviour / protocol / trait / enum)     scale = 0.5
Function    (function / method / closure of note)     scale = 0
```

**Edge kinds** `E` (directed unless noted):

```
CONTAINS        module ▸ file ▸ type ▸ function     (the hierarchy)
IMPORTS         file/module → file/module            (static dependency)
CALLS           function → function                  (call graph)
IMPLEMENTS      type → interface/behaviour/protocol  (realises a contract)
EXTENDS         type → type                          (inheritance)
REFERENCES      function/type → type                 (uses as a parameter/field/return)
EMITS / HANDLES function → message/event symbol       (async coupling)
```

**Why a property graph.** Constructs are not lexical tokens; they are *patterns over this graph*. "Adapter" = a `Type` that `IMPLEMENTS` an interface defined in the core **and** `IMPORTS` a vendor package. "Cyclic executive" = a `Function` containing an unbounded loop that `CALLS` a fixed set of task functions each iteration. Recognition is therefore **subgraph pattern matching plus node-feature predicates** — classical, tractable, and explainable.

Annotate each edge later (§6) as **inward**, **lateral**, or **back-edge** relative to the volatility field, because edge direction relative to the core is itself diagnostic.

---

## 2. Feature extraction (the dissection)

For every node, compute a **feature vector** `f(v)`. Features fall into five families. None of these requires understanding program *semantics* — they are structural, name-based, and effect-heuristic, which is exactly why they generalise across languages.

**Structural (from the graph + AST):**
```
loc(v)            lines of code
cc(v)             cyclomatic complexity (functions)
fanIn(v)          # incoming CALLS/REFERENCES/IMPORTS
fanOut(v)         # outgoing CALLS/REFERENCES/IMPORTS
depth(v)          distance in CONTAINS tree
arity(v)          parameter count (functions)
visibility(v)     public | internal | private
childKinds(v)     histogram of contained construct labels (files/modules)
```

**Dependency-shape (the field guide's decisive signal):**
```
importsInfra(v)   imports a DB driver / ORM / HTTP client / broker / vendor SDK / register map
importedByCore(v) is depended upon by domain/core nodes
isInterfaceLike(v) declares an interface/behaviour/protocol/abstract type with no impl
hasImpl(v)        implements an interface-like node
crossesBoundary(v) imports across a module boundary
```

**Purity / effect (heuristic; tune the effect-token set per language):**
```
doesIO(v)         contains file/network/db/console/device calls
mutatesShared(v)  writes to fields/globals/static/peripheral registers
isPure(v)         ¬doesIO ∧ ¬mutatesShared ∧ returns a value derived only from inputs
isImmutable(v)    type with no setters/mutators; fields final/readonly
hasTimingIntent(v) references timers, deadlines, WCET, ticks, sleeps, priorities
```

**Role-signal (names, annotations, location — weak individually, strong in combination):**
```
nameHits(v, lexicon)   matches against role lexicons:
                       { repository, service, controller, handler, adapter,
                         port, gateway, usecase, interactor, reducer, store,
                         supervisor, genserver, isr, hal, dto, mapper, saga, … }
annotations(v)         decorators/attributes/macros (@Entity, @Component, use GenServer, __interrupt__, …)
folderRole(v)          segment of the path (domain/, infrastructure/, web/, drivers/, …)
```

**Temporal / concurrency:**
```
isLoopForever(v)  contains an unbounded loop (while true / for(;;) / receive-loop)
isAsyncEntry(v)   subscriber/consumer/callback/interrupt entry point
holdsState(v)     long-lived mutable state owned by this unit (actor/store/static)
```

```
pseudocode  extractFeatures(v):
    f ← {}
    f.structural   ← measureGraphAndAst(v)
    f.dependency   ← analyseImportsAndImpls(v)
    f.purity       ← heuristicEffectScan(v)        # token + call-target scan
    f.roleSignal   ← { nameHits(v), annotations(v), folderRole(v) }
    f.temporal     ← scanLoopsAndEntries(v)
    return f
```

> **Effect scanning is a heuristic, not a proof.** A function that calls only pure functions and touches no I/O tokens is *presumed* pure; the presumption is recorded with a confidence so that purity-dependent shape choices degrade gracefully (§8).

---

## 3. The classification layer (which construct is this?)

Recognition is **multi-label scoring with argmax**, not hard rules — code is messy and constructs overlap. For each construct `k` define a scoring function `score_k(v) ∈ [0,1]` over the features. The label is the argmax; the runner-up gap is the confidence.

```
pseudocode  classify(v):
    scores ← { k : score_k(f(v)) for k in CONSTRUCTS }
    best   ← argmax(scores)
    second ← secondMax(scores)
    confidence ← clamp(scores[best] - second, 0, 1)
    if scores[best] < τ_min:        # nothing fits well
        return (UNCLASSIFIED, scores[best])
    return (best, confidence)
```

Each `score_k` is a small weighted sum of feature predicates. The predicates *are* the field guide's identification criteria, expressed numerically. Examples (illustrative weights):

```
pseudocode  score_Port(v):
    return w·[ isInterfaceLike(v),
               folderRole(v) ∈ {domain, application, core},
               ¬importsInfra(v),
               capabilityNamed(v),          # named for a capability, not a tech
               hasImpl-elsewhere(v) ]

pseudocode  score_Adapter(v):
    return w·[ hasImpl(v) ∧ implementsCoreInterface(v),
               importsInfra(v),
               folderRole(v) ∈ {infrastructure, adapters, drivers, web} ]

pseudocode  score_Entity(v):
    return w·[ holdsIdentityField(v),
               hasInvariantMethods(v),      # methods that guard state
               ¬isPure(v) ∧ ¬doesIO(v),
               folderRole(v) ∈ {domain, model} ]

pseudocode  score_Reducer(v):
    return w·[ isPure(v),
               signatureMatches(v, "(state, msg) → state"),
               exhaustiveMatchOnUnion(v) ]

pseudocode  score_CyclicExecutive(v):
    return w·[ isLoopForever(v),
               callsFixedTaskSetEachIteration(v),
               hasTimingIntent(v),
               ¬allocatesInLoop(v) ]

pseudocode  score_ISR(v):
    return w·[ annotations(v) ⊇ {interrupt},
               isAsyncEntry(v),
               loc(v) small,
               defersWork(v) ]            # sets a flag / posts to a queue

pseudocode  score_HAL(v):
    return w·[ isInterfaceLike(v),
               touchesRegisters(v) ∨ wrapsRegisterAccess(v),
               importedByCore(v) ]
```

**Resolution order** when scores tie: prefer the **more specific** construct (Aggregate > Entity; Adapter > generic File; Supervisor > generic Function). Encode as a partial order and break argmax ties by it.

**The two driving axes** are computed as their own functions, because position depends on them, not on the construct label directly:

```
pseudocode  paradigm(v):
    # cluster by the technology + idiom fingerprint of the node and its module
    return argmax over {ONION, MVU, OTP, REALTIME, DATAFLOW, NEUTRAL} of
           paradigmAffinity(f(v), moduleContext(v))

pseudocode  band(v):                      # volatility ∈ {0 core, 1 boundary, 2 edge}
    if isInterfaceLike(v) ∨ isContract(v):           return 1
    if importsInfra(v) ∨ doesIO(v) ∨ isAsyncEntry(v): return 2
    if isPure(v) ∨ holdsDomainInvariants(v):          return 0
    return interpolateFromDependencyDepth(v)          # fallback: how far from leaves of the inward graph
```

`band` is the spine. It is computed primarily from *dependency direction and effectfulness*, **not** from folder names — folders are a weak `roleSignal`, deliberately, because folders lie (field guide, Part 2).

---

## 4. The shape grammar (the core artifact)

### 4.1 The visual channels and what each encodes

| Channel | Encodes | Range |
|---|---|---|
| **Base shape** | construct *role* | the lexicon in §4.2 (~15 forms) |
| **Hue** | paradigm | indigo Onion · orchid MVU · aqua OTP · amber Real-time · lime Dataflow · grey Neutral/Unclassified |
| **Radial position / layer** | volatility band | 0 core (centre) → 1 boundary → 2 edge (rim) |
| **Scale** | magnitude | ∝ `√(loc · max(fanIn,1))` (size = how much code × how depended-upon) |
| **Surface finish** | purity / nature | translucent-smooth = pure · matte-opaque = stateful/encapsulated · metallic-rough = effectful/I-O · **wireframe = abstract/interface** · emissive-glow = high `fanIn` (load-bearing) |
| **Orientation** | dependency direction | directional shapes point *along the dependency*, i.e. **inward** toward the core |
| **Badges** | special properties | ◷ timing/deadline · ⌷ transactional boundary · ✦ "let it crash"/supervised · ⚠ smell |
| **Opacity** | classification confidence | faint = low-confidence guess; solid = high confidence |

Because the channels are orthogonal, a single glyph states up to eight facts at once, and a viewer decodes them independently.

### 4.2 The base-shape lexicon

Each base solid is chosen so its geometry *echoes the construct's structural nature*. This is the part to learn once.

| # | Shape | Geometric reading | Roles it denotes |
|---|---|---|---|
| 1 | **Sphere** | isotropic, self-contained, no preferred direction | identity-bearing state: **Entity**, **Model**, **Aggregate root** (large sphere + orbiting satellites) |
| 2 | **Faceted crystal** (icosahedron) | rigid, fixed, many flat faces | immutable value: **Value Object** |
| 3 | **Octahedron** (sharp bipyramid) | crisp, deterministic, two-pointed | **pure decision/computation**: Domain Service, **Reducer/update**, **pure Filter**, OTP business logic |
| 4 | **Cylinder** (flow along axis) | a conduit; work passes through | **orchestration / pass-through**: Use Case/Interactor, **Pipeline stage**, RTOS Task |
| 5 | **Ring / annulus** (wireframe) | a membrane; a socket; a contract face | **boundary contract**: Port (driven & driving), **Msg/Action**, **GenServer callback face**, **HAL** |
| 6 | **Cone / funnel** (oriented) | adapts a wide outer shape to a narrow inner one | **adaptation / translation**: Adapter (primary & secondary), **DTO/Mapper/ACL**, Source/Sink |
| 7 | **Torus** (closed loop) | a literal cycle | **loops**: Cyclic executive / control loop, **MVU Runtime/event loop**, message Bus, Backpressure valve (constricted torus) |
| 8 | **Pyramid / apex** (branching root) | one top, many descendants | **hierarchical root**: Composition Root, **Supervision tree** |
| 9 | **Capsule / sealed pod** (opaque) | sealed; state hidden inside | **encapsulated stateful process**: Actor/GenServer, **Store** |
| 10 | **Jagged shard** (asymmetric spike) | abrupt, asynchronous | **interrupt / burst**: ISR, emitted Event |
| 11 | **Slab / platform** (flat, wide) | a surface others rest on | **a layer**: module platforms, layered HAL at module scale |
| 12 | **Cube / box** (neutral) | plain container; dense matter | **File container** (default), **Registers/peripherals** (metallic cube) |
| 13 | **Helix / coil** (sequence over time) | a coiled progression | **temporal multi-step**: Saga / process manager, long stream |
| 14 | **Strata / stacked column** | sediment; append-only accretion | **Event store** (immutable log) feeding projection discs |
| 15 | **Spiked sphere** (bristling) | a hotspot with too many connections | **diagnostic only**: God object / hub anti-pattern |

### 4.3 Modifier semantics (applied on top of the base shape)

```
finish(v):
    if isInterfaceLike(v):                 return WIREFRAME       # abstraction has no body
    else if isPure(v):                     return TRANSLUCENT     # nothing hidden, no effects
    else if holdsState(v):                 return MATTE_OPAQUE    # sealed state
    else if doesIO(v) ∨ touchesRegisters(v): return METALLIC_ROUGH # touches the world
    else:                                  return SOLID
    # independently: if fanIn(v) is high → add EMISSIVE glow (load-bearing)

orientation(v):
    if shapeOf(v) is directional (cone, cylinder, edge):
        align principal axis with the dependency direction (point inward toward band 0)

badges(v):
    if hasTimingIntent(v):       add ◷
    if isTransactionBoundary(v): add ⌷       # e.g. a Use Case
    if isSupervised(v):          add ✦
    if smellFlags(v) ≠ ∅:        add ⚠

opacity(v) = lerp(0.35, 1.0, confidence(v))
```

### 4.4 The master mapping (construct → shape → why)

Grouped by paradigm. Band is the default; the pipeline overrides it from §3 when the evidence says so. Full criteria-and-shape table consolidated in **Appendix A**.

**Onion / Hexagonal / DDD** (hue: indigo)
- **Entity** → sphere, matte. *A self-contained identity with no inherent flow direction.*
- **Value Object** → faceted crystal, translucent. *Immutable and rigid; faces = fixed fields.*
- **Aggregate root** → large sphere with orbiting satellite spheres inside a faint shell. *One access point gating a bounded cluster.*
- **Domain Service** → octahedron, translucent. *Pure logic; sharp deterministic facets.*
- **Use Case / Interactor** → cylinder, oriented inward, badge ⌷. *Orchestration flows through it; the transaction boundary.*
- **Port** → ring, wireframe. *A socket/membrane; abstract, so no body.*
- **Adapter** → cone/funnel, metallic-rough, oriented inward. *Adapts the outer world to the port; rough = touches I/O.*
- **Repository** → ring (when clean) or cone (when it leaks ORM/SQL types), badge for "store". *Encodes clean-port vs leaky-adapter visually.*
- **DTO / Mapper / ACL** → thin hollow cone. *Pure translation between shapes.*
- **Composition Root** → pyramid with edges fanning to many nodes, at the rim. *The apex from which the graph hangs.*

**MVU / Redux** (hue: orchid)
- **Reducer / update** → octahedron, translucent. *Same shape as Domain Service — the same pure-decision role.*
- **Model** → sphere, translucent. *The single immutable state.*
- **Msg / Action** → ring, wireframe. *Same shape as Port — a contract.*
- **Cmd / Effect** → a directed connector leaving the core. *An effect expressed as data, departing for the runtime.*
- **View** → cone oriented **outward**, translucent. *Projects core state out to the UI (the inverse of an adapter).*
- **Runtime / Store** → torus (loop) with a state-core, or capsule for a pure store. *The cyclic shell that runs effects and feeds messages back.*
- **Middleware / Interceptor** → concentric sleeves around a connector. *Wraps a call; `next()` chaining.*

**Actor / OTP** (hue: aqua)
- **Actor / GenServer** → capsule, matte-opaque. *Sealed; state reachable only by messages.*
- **GenServer callbacks** → ring on the capsule face, wireframe. *The message contract — same shape as Port.*
- **Supervision tree** → pyramid + branches, badge ✦. *Hierarchical root; restart = let it crash.*
- **Event / Bus** → jagged shard (the emission) routed through a torus (the bus). *A burst on a routing loop.*
- **Saga / Process manager** → helix with a compensation branch. *A coiled multi-step workflow over time.*

**Real-time / Embedded** (hue: amber)
- **Control law / Task** → cylinder, badge ◷. *The stable, analysable work.*
- **Scheduler / Cyclic executive** → torus, prominent, badge ◷. *A literal control loop.*
- **HAL** → ring, wireframe. *Same shape as Port — the embedded boundary between logic and registers.*
- **ISR** → jagged shard, badges ◷ + bolt, at the rim. *An abrupt asynchronous spike.*
- **Registers / peripherals** → metallic cube, opaque-rough. *The volatile metal, touched only through the HAL.*

**Dataflow / Pipeline** (hue: lime)
- **Transform / Filter** → cylinder along the flow axis, translucent if pure. *A pipe segment.*
- **Backpressure / window** → a constriction ring on the pipe. *A valve controlling flow.*
- **Source / Sink** → funnel (in / out), rough. *I/O at the pipeline's ends.*

**The unifying surface**
- **Functional core / Imperative shell boundary** → not a node but a faint translucent **shell** at the band-0/1 interface, separating the inner pure volume from the outer effectful volume. *The membrane that the whole scene is organised around — the spine made literal.*

### 4.5 The role-isomorphism, stated explicitly

The grammar makes equivalences *visible*:

```
ring        ≡ "boundary contract"   :  Port ≡ Msg/Action ≡ GenServer-callbacks ≡ HAL
octahedron  ≡ "pure decision"       :  Domain Service ≡ Reducer ≡ pure Filter ≡ OTP logic
pyramid     ≡ "hierarchical root"   :  Composition Root ≡ Supervision tree
torus       ≡ "loop"                :  Cyclic executive ≡ MVU Runtime ≡ Bus
capsule     ≡ "sealed state"        :  Actor/GenServer ≡ Store
sphere      ≡ "identity/state"      :  Entity ≡ Model ≡ Aggregate root
```

A scene therefore teaches the field guide's thesis without words: *every architecture is the same handful of roles, recoloured per paradigm.*

### 4.6 Multi-scale aggregation

```
shapeOfFunction(fn)  = grammar(classify(fn), axes(fn))     # the atomic glyph

shapeOfFile(file):
    members ← functions/types CONTAINS-ed by file
    if members all share one construct:  emit that construct's shape, sized by Σloc
    else:                                emit a cube (container) holding member glyphs
    finish ← dominant finish of members ;  hue ← dominant paradigm of members
    band   ← min band over members        # a file is as "core" as its most-core member

platformOfModule(mod):
    emit a slab (shape #11)
    tint     ← dominant paradigm of contained files
    height   ← median band of contents (core modules sit lower/inner)
    label    ← module name + recovered role (e.g. "infrastructure", "domain")
```

This lets the same scene be explored at function granularity (dense, precise) or collapsed to file/module granularity (legible overview) — the analogue of zoom.

---

## 5. The synthesis pipeline (end to end)

```
pseudocode  repoTo3D(repo):
    # 1. Ingest — language-specific front end, language-agnostic output
    G ← buildGraph(repo)                       # §1: files, functions, types, edges

    # 2. Dissect — measure every node
    for each v in G.nodes:
        v.features ← extractFeatures(v)         # §2

    # 3. Recognise — label constructs + axes, with confidence
    for each v in G.nodes:
        (v.construct, v.confidence) ← classify(v)   # §3
        v.paradigm ← paradigm(v)
        v.band     ← band(v)
        v.magnitude ← sqrt(loc(v) · max(fanIn(v),1))

    # 4. Propagate axes up the hierarchy (functions → files → modules)
    aggregateScales(G)                          # §4.6

    # 5. Synthesise geometry from the grammar
    for each v in G.nodes:
        v.shape   ← baseShape(v.construct)      # §4.2
        v.finish  ← finish(v)                   # §4.3
        v.hue     ← paletteOf(v.paradigm)
        v.badges  ← badges(v)
        v.opacity ← lerp(0.35, 1.0, v.confidence)

    # 6. Place — layout in 3D from (band, paradigm, magnitude)
    positions ← layout(G)                       # §6

    # 7. Connect — dependency edges, classified & coloured
    drawEdges(G, positions)                     # §6

    # 8. Diagnose — overlay smells
    annotateSmells(G)                           # §7

    return Scene(shapes=G.nodes, edges=G.edges, layout=positions)
```

`baseShape`, `finish`, `paletteOf`, `badges` are pure table lookups + the modifier rules of §4. The only non-trivial steps are `classify` (§3) and `layout` (§6).

---

## 6. Layout and edges

### 6.1 Position from the axes
Position is a function of `(band, paradigm, magnitude)`, **not** of the construct label — so the spatial story is always "volatility × paradigm," regardless of what each node turns out to be.

**Canonical layout — the Volatility Galaxy** (one of three offered):
```
pseudocode  layoutGalaxy(G):
    assign each paradigm an angular sector  θ_p
    for each node v:
        targetRadius(v) ← R(v.band)          # band 0 inner … band 2 rim
        targetAngle(v)  ← θ_{v.paradigm} ± spread(v)
    relax with a deterministic force model:
        F_radial  : pull v toward its band radius          (the spine)
        F_sector  : keep v within its paradigm wedge
        F_repel   : node–node repulsion (∝ magnitude)      (no overlap)
        F_spring  : CALLS/IMPORTS edges as soft springs    (cohesion)
    seed the RNG from a hash of the repo  →  stable layout across runs
```

Alternative layouts the same data supports, selectable by intent:
- **Onion** — concentric spherical shells by band; best for teaching one system's layering.
- **Reflexion / tree** — mirror the module hierarchy as nested platforms (§4.6); best for "where does this live."

### 6.2 Edge classification (the diagnostic payload)
Every dependency edge is coloured by its relation to the spine:
```
classifyEdge(u → v):
    if band(v) < band(u):   return INWARD   (healthy; toward the core)   → cool/neutral
    if band(v) = band(u):   return LATERAL  (peer)                       → faint
    if band(v) > band(u):   return OUTWARD  (a layering violation)       → red, dashed
    edges within a strongly-connected component → CYCLE                  → red, drawn as a closed loop
```
Directional shapes (§4.3) already point inward; a field of arrows all converging on the core is the visual proof of dependency inversion, and any red arrow pointing the wrong way is an instantly-visible defect.

### 6.3 Determinism & stability
- Seed layout from a content hash → identical scenes for identical repos.
- Use **incremental layout**: on re-analysis, warm-start from prior positions so a small code change moves few shapes. This makes the visualization a *time-lapse instrument* for architectural drift.

---

## 7. Diagnostic overlays (the scene as a review tool)

The grammar reserves specific shapes/colours for anti-patterns from the field guide, so review findings *appear* rather than being read out:

```
God object            → spiked sphere (#15), emissive red    when fanIn(v) AND fanOut(v) high, cohesion low
Anemic entity         → hollow wireframe sphere, pale         Entity with only getters/setters; logic lives in services
Dependency cycle      → red closed-loop edges                 each SCC of size > 1 in the dependency graph
Layering violation    → red dashed OUTWARD arrow              §6.2
Leaky port            → Repository drawn as a cone, not a ring exposes ORM/SQL types in its signature
Distributed monolith  → separate module slabs joined by thick synchronous edges + a shared store node
Speculative port      → a ring with exactly one implementer and no test fake, drawn faint
```

Reading the scene then *is* running Part 5 of the field guide.

---

## 8. Ambiguity, confidence, and limits

- **Heuristic, not exact.** Effect-purity and role detection are token/structure heuristics. Wrong guesses are *expected*; the system fails safe by lowering opacity, never by asserting falsely.
- **Confidence → opacity.** A faint octahedron means "probably a pure decision, but unsure." A viewer's eye is drawn to the solid, high-confidence structure first.
- **Unclassified nodes.** Below `τ_min`, a node is a plain grey cube (#12). A scene full of grey cubes is itself a finding: the codebase has weak/implicit architecture (a big-ball-of-mud signal).
- **Multi-role nodes.** A file that is both a controller and a mapper is rendered at file scale as a container holding both glyphs (§4.6); forcing one label would lie.
- **Hybrids.** Most real systems are hybrids (Hexagonal core + event-driven edge + CQRS read side). The galaxy shows this natively: different sectors light up; the scene names the hybrid by its silhouette.
- **Human-in-the-loop.** Treat the output as a *first pass*. The pipeline should accept overrides (a confirmed label pins a node to full opacity and locks its shape), turning the tool into assisted reverse-architecting rather than an oracle.

---

## 9. Validation (how to trust the mapping)

1. **Round-trip / reflexion test.** From a node's recovered `(construct, band, paradigm)` regenerate its shape; the regenerated scene must equal the rendered one. (The mapping is a deterministic function, so this checks implementation, not luck.)
2. **Known-repo oracle.** Run on canonical exemplars (a textbook Clean-Architecture sample, an Elm app, an OTP umbrella, a FreeRTOS firmware) and assert the expected silhouette: Clean sample → indigo, ports as rings at band 1, adapters as cones at the rim, one composition-root pyramid; firmware → amber, a dominant control torus, ISR shards, a HAL ring.
3. **Stability test.** A whitespace-only change must produce a pixel-near-identical scene (determinism). A single new adapter must add exactly one cone and one inward edge, nothing else (locality).
4. **Confidence calibration.** On a labelled set, opacity should correlate with correctness — high-opacity classifications should be right far more often than low-opacity ones.

---

## 10. Summary

The method is four moves, each a well-defined function:

```
buildGraph        : repo                      → typed property graph        (§1)
extractFeatures   : node                      → feature vector              (§2)
classify / axes   : feature vector            → (construct, band, paradigm) (§3)
grammar           : (construct, band, paradigm, finish, …) → 3D glyph       (§4)
                    then layout + edges + diagnostics                       (§6–§7)
```

Hold the channel rules in mind and the rest follows: **shape = role, hue = paradigm, position = volatility, scale = magnitude, finish = purity, orientation = dependency direction, badges = special properties, opacity = confidence** — with the deliberate consequence that *the same role wears the same shape in every language*, so a single learned vocabulary reads embedded firmware, an Elixir umbrella, a React store, and an enterprise core alike.

---

## Appendix A — Consolidated construct → criteria → shape table

| Construct | Paradigm | Identification criteria (condensed) | Base shape | Finish | Band |
|---|---|---|---|---|---|
| Entity | Onion | identity field + invariant-guarding methods; no infra import | sphere | matte | 0 |
| Value Object | Onion | immutable, equality-by-value, validating ctor | faceted crystal | translucent | 0 |
| Aggregate root | Onion | gatekeeps a cluster; per-aggregate repository | sphere + satellites | matte | 0 |
| Domain Service | Onion | stateless logic spanning entities; no I/O | octahedron | translucent | 0 |
| Use Case / Interactor | Onion | one scenario; depends on ports+domain; tx boundary | cylinder (inward) | translucent | 1 |
| Port (driven/driving) | Onion | core-defined interface; capability-named; no vendor types | ring | wireframe | 1 |
| Adapter (primary/secondary) | Onion | implements a core interface + imports a vendor SDK | cone (inward) | metallic | 2 |
| Repository | Onion | collection-like over aggregates (cone if it leaks ORM/SQL) | ring / cone | wireframe / metallic | 1 / 2 |
| DTO / Mapper / ACL | Onion | behaviourless records + toDomain/toDto translation | hollow cone | translucent | 2 |
| Composition Root | Onion | only place infra is constructed/wired | pyramid (fan-out) | solid | 2 |
| Reducer / update | MVU | pure (state,msg)→state; exhaustive match | octahedron | translucent | 0 |
| Model | MVU | single immutable state value | sphere | translucent | 0 |
| Msg / Action | MVU | closed union the reducer matches on | ring | wireframe | 1 |
| Cmd / Effect | MVU | side effect expressed as a value for the runtime | directed connector | — | 1→2 |
| View | MVU | pure state→UI; emits messages | cone (outward) | translucent | 2 |
| Runtime / Store | MVU | runs effects, feeds messages back / holds state | torus / capsule | matte | 2 |
| Middleware / Interceptor | MVU | next()-chaining around a handler | concentric sleeves | solid | 1–2 |
| Actor / GenServer | OTP | encapsulated state; handle_call/cast/info | capsule | matte-opaque | 0–1 |
| GenServer callbacks | OTP | the message-handling contract face | ring | wireframe | 1 |
| Supervision tree | OTP | declares children + restart strategy | pyramid (+✦) | solid | 2 |
| Message / Event + Bus | OTP | pub/sub; broker; EventListener | jagged shard + torus | rough | 1–2 |
| Saga / Process manager | OTP | reacts to events, emits commands, compensations | helix | matte | 1–2 |
| CQRS split | OTP | separate command/query handlers; separate stores | bifurcating cylinders | — | 1 |
| Event store + projection | OTP | append-only log; apply(state,event); snapshots | strata + discs | matte | varies |
| Transform / Filter | Dataflow | typed in→out; no shared state | cylinder (axial) | translucent | 0 |
| Backpressure / window | Dataflow | bounded queue; window/watermark | constriction ring | solid | 1 |
| Source / Sink | Dataflow | data entry/exit | funnel | metallic | 2 |
| Control law / Task | Real-time | the stable computed work; timing intent | cylinder (◷) | solid | 0 |
| Scheduler / Cyclic executive | Real-time | unbounded loop calling a fixed task set per tick | torus (◷) | solid | 1 |
| HAL | Real-time | interface over registers; only HAL touches metal | ring | wireframe | 1 |
| ISR | Real-time | interrupt attribute; minimal; defers work | jagged shard (◷) | rough | 2 |
| Registers / peripherals | Real-time | memory-mapped I/O; reached only via HAL | cube | metallic | 2 |
| Functional core / shell boundary | any | the surface between pure and effectful regions | translucent shell | — | 0/1 interface |
| God object | diagnostic | high fanIn ∧ high fanOut; low cohesion | spiked sphere (⚠) | emissive red | any |
| Anemic entity | diagnostic | entity with only getters/setters | hollow wireframe sphere | pale | 0 |
| Dependency cycle | diagnostic | SCC of size > 1 in dependency graph | red closed-loop edges | — | — |
| Layering violation | diagnostic | edge pointing band-outward | red dashed arrow | — | — |

## Appendix B — Visual channel glossary

- **Base shape** — the construct's *role*; the one thing to learn (§4.2). Same role ⇒ same shape across languages.
- **Hue** — paradigm/family. Indigo, orchid, aqua, amber, lime, grey(neutral).
- **Radial position / layer** — volatility band 0→2 (the stable↔volatile spine).
- **Scale** — magnitude ≈ `√(loc · fanIn)`.
- **Finish** — wireframe (abstract) · translucent (pure) · matte-opaque (sealed state) · metallic-rough (effectful) · emissive (load-bearing, high fan-in).
- **Orientation** — directional shapes point inward (the dependency direction).
- **Badges** — ◷ timing · ⌷ transactional · ✦ supervised · ⚠ smell.
- **Opacity** — classification confidence (faint = low).
