# Problem Definition: The Living Software Map — a Command Center for the Agent Era

> Status: Keystone draft · Date: 2026-06-12 · **This document reframes the problem; docs [01](01-vision-code-editor-tree-nav.md)–[05](05-vision-execution-flow-dx.md) become lenses of the map defined here.**
> Research base: two web sweeps 2026-06-12 (agent-era evidence + supervision landscape; RTS UX + software-city evolution + tier detection). Sources inline.
> Visual language: [07-vision-visual-grammar-strata.md](07-vision-visual-grammar-strata.md) — three strata (sky/surface/underground) and the building vocabulary.

---

## 1. The problem

**In the agent era, code production no longer produces comprehension.** Writing code was never just output — it was how developers built their mental model. That act is now delegated to AI agents that change the codebase faster than humans can read it. The evidence that this is *the* bottleneck:

1. **METR's randomized controlled trial (2025)**: 16 experienced devs, 246 real tasks on repos they knew deeply — AI-allowed tasks took **19% longer**, while developers *believed* they were 20% faster. In high-context codebases, verification overhead exceeds generation savings — and developers cannot feel it happening. ([arXiv:2507.09089](https://arxiv.org/abs/2507.09089))
2. **GitClear's refactoring collapse** (211M lines, 2020–2024): refactored/moved lines fell from ~25% to **under 10%**; copy-paste overtook refactoring for the first time; 2-week churn nearly doubled (3.1%→5.7%). The activities that *require understanding* are vanishing from commits. ([GitClear 2025](https://www.gitclear.com/ai_assistant_code_quality_2025_research))
3. **The review stage absorbs the gains** (Faros AI, 10k+ devs): +98% PRs merged, +154% PR size, +91% review time — **org-level delivery flat**. ([Faros](https://www.faros.ai/blog/key-takeaways-from-the-dora-report-2025))
4. **Stack Overflow 2025** (49k respondents): 84% AI usage, trust down to 29%; #1 frustration (45%): "almost right, but not quite"; **66% spend more time fixing almost-right AI code**. ([SO 2025](https://survey.stackoverflow.co/2025/ai))
5. **DORA 2025**: AI now raises throughput but **still degrades delivery stability** — "AI is an amplifier" of weak control systems. Karpathy himself retired "vibe coding" for "agentic engineering… with more oversight and scrutiny." ([DORA](https://dora.dev/dora-report-2025/), [The New Stack](https://thenewstack.io/vibe-coding-is-passe/))

Addy Osmani named the condition **comprehension debt**: "the growing gap between how much code exists in your system and how much of it any human genuinely understands" — and unlike technical debt, it breeds false confidence: tests green, dashboards green, understanding hollowed out. ([addyosmani.com](https://addyosmani.com/blog/comprehension-debt/))

**And the supervision tooling makes it worse, not better.** Every agent-supervision surface shipped in 2025–26 — Cursor's agent sidebar, Devin's sessions, Codex's inbox, Copilot Mission Control, Conductor/Crystal/claude-squad/vibe-kanban — converges on the same information architecture: **a list of conversations** (sessions, statuses, logs, per-session diffs). None of them shows the **territory**: which parts of the system are being modified concurrently, whether two agents' work overlaps coupled code, what the combined blast radius is, where growth is happening, what no human has looked at. Conflicts are discovered at merge time, not when two agents start editing coupled files.

### Problem statement

> Developers supervising AI agents have lost **situational awareness** over their own codebases. In Endsley's terms ([SA model](https://www.researchgate.net/figure/The-Three-Level-Model-of-Situation-Awareness-Adapted-from-Endsley-1995a_fig1_220956417)): they cannot **perceive** what is changing where (L1), cannot **comprehend** what changes mean to the system's structure (L2), and cannot **project** where instability, drift, or conflict is developing (L3). Review — the last remaining comprehension activity — is absorbing all throughput gains. The unit of awareness everywhere is the conversation; it must become **the territory**.

### Product thesis

> An editor whose primary surface is a **live, spatially stable, zoomable map of the software** — a settlement that visibly grows as agents build — where comprehension state is rendered explicitly (fog of war), attention is managed by a budgeted RTS-grade alert system, agent activity is visible *in place*, and any point on the map zooms continuously down to a function in a real code editor. The developer's role it serves is the role that's actually emerging: **not author — director.**

---

## 2. The settlement: metaphor → mechanics

The Age-of-Empires framing is not decoration; RTS is the genre that solved *supervising many autonomous workers on a map under attention scarcity*. Each mapping below is backed by a real data model:

| RTS element | Software meaning | Data source |
|---|---|---|
| **Terrain / map** | The codebase's **permanently stable** spatial layout | EvoStreets-style append-only layout (§3) |
| **Districts** | Architectural tiers: UI quarter, business-logic center, data granary, I/O harbor, test fields, infra walls | Tier detection (§4) |
| **Roads between districts** | Dependencies / data flow (Mode 3 + Mode 2 of [01](01-vision-code-editor-tree-nav.md)) | Symbol index, import graph |
| **Buildings** | Modules/files; footprint = size, height = complexity, condition = health (coverage, lint, churn) | Symbol index + CodeScene-style git mining |
| **Villagers / workers** | AI agents (and human teammates), visible **where they work**, with construction animation on buildings being edited | Claude Code hooks (`PostToolUse` → `file_path`, `agent_id`), FS watchers, git worktrees, PR webhooks (§5) |
| **Construction / growth** | New modules rising at district edges, renovations (refactors), ruins (deletions — history made visible) | Same event feed |
| **Fog of war** | **Comprehension state** — the explicit rendering of comprehension debt (§6) | Review events, time-since-last-human-read, test coverage, change-since-review |
| **Minimap** | Persistent corner overview: viewport rectangle, click-to-jump, pings | Validated for software cities ([ExplorViz studies, arXiv 2510.00003](https://arxiv.org/abs/2510.00003)) |
| **"Town under attack!" pings** | Budgeted alerts: CI failure (red), agent needs decision (yellow), boundary violation (orange), activity (white) | CI webhooks, hooks, reflexion checks |
| **Spacebar — jump to last event** | The event queue is **spatial**: alerts are places you visit, not log lines you read | Event feed + camera |
| **Idle villager button** | **Idle-agent key**: cycle through blocked / awaiting-review / finished agents | Hooks (`TeammateIdle`, `Stop`), session APIs |
| **Border incursions** | An agent's change crossing a declared tier boundary = reflexion-model **divergence**, rendered at the border it crosses | Boundary configs + import diff |
| **Control groups / camera bookmarks** | Pinned module-sets and saved viewpoints ("my service", "auth district") on number keys | UI state |
| **Scouting** | Reviewing/reading code clears fog; agents can be *sent to scout* (explain a region) | Review tracking + agent tasks |
| **Camera** | Fixed-angle **2.5D** with semantic zoom, bird's-eye → district → building → file → **function in the real editor** | §7 |

**What we deliberately do NOT map:** combat, enemies, resource scarcity, win conditions. The defensible core is the *command-and-control grammar* — workers, construction, scouting, fog, alerts — not the war. Forcing combat ("attack tech debt!") is kitsch and the fastest route to toy status.

---

## 3. The map must not move: layout stability is the load-bearing constraint

The mental map *is* the product; one global re-layout destroys it. This problem is solved in the literature:

- **EvoStreets** ([Steinbrückner & Lewerentz](https://www.researchgate.net/publication/220955860_Representing_development_history_in_software_cities)): module hierarchy = street network; files = buildings along their street; **new elements get the next free lot at the end of their street; existing elements never move**. The layout takes development history as input — the city *is* the history; growth visibly accretes at the frontier. This is the template.
- Where space-filling districts are needed: **stable treemaps via local moves** ([Sondag et al., TVCG 2018](https://ieeexplore.ieee.org/document/8019841/)), regression-tested with the [Vernier et al. benchmark](https://onlinelibrary.wiley.com/doi/10.1111/cgf.13989) metrics (location drift, distance change).
- The procedural-city game literature independently converges on the same recipe (road skeleton + append-only frontier lots + zoning) — game-feel and layout algorithm will agree.
- Deletions leave **vacant lots/ruins** that fade slowly — visible history, and layout stability for free.
- Global re-layout is a rare, user-initiated **"urban renewal"** event with an animated transition. Never automatic.
- CodeCity's +24% comprehension result came from exactly this property (stable layout → landmarks → habitability) ([ICSE 2011](https://wettel.github.io/download/Wettel11a-icse.pdf)); Gource is the cautionary opposite — gorgeous live activity, zero layout stability → screensaver, not tool.

---

## 4. Districts: how code gets assigned to tiers

Four-layer fallback, most-trusted first (never unsupervised clustering — 30 years of architecture-recovery research caps automatic accuracy at 38–59% MoJoFM, [ICSE 2015](https://www.cs.purdue.edu/homes/lintan/publications/archrec-icse15.pdf)):

1. **Declared boundaries** — thousands of repos already encode their district map as config: Nx tags + `enforce-module-boundaries` depConstraints (`type:ui`, `scope:checkout`), [eslint-plugin-boundaries](https://github.com/javierbrea/eslint-plugin-boundaries) element types, dependency-cruiser rules, ArchUnit layers, monorepo project graphs. When present, these *are* the zoning law; violations render as border incursions.
2. **Framework-aware heuristics** — routes/controllers → API district; React/Vue components → UI; ORM models/migrations → data; queue/cron/HTTP clients → I/O harbor. High precision, cheap; reuses the sink/entry classification already designed in [05](05-vision-execution-flow-dx.md).
3. **Dependency-direction layering** — topological layering of the import graph (UI at sources, data/IO at sinks) as structural fallback.
4. **Human-confirmed reflexion loop** ([Murphy/Notkin, FSE '95](https://www.semanticscholar.org/paper/Software-Reflexion-Models:-Bridging-the-Gap-between-Murphy-Notkin/0f52fa7e6c48d0e747ce498d577b658793c49be3)) — present the inferred map once for confirmation; persist as zoning; thereafter compute convergences/divergences/absences live. Drag a building to another district = a persistent override and an implicit architecture decision.

The C4 model's ladder (Context → Container → Component → Code) gives the canonical altitudes the camera moves through.

---

## 5. The living layer: what the map subscribes to

The real-time feed exists **today**, with a convenient trust gradient:

| Source | Granularity | What it gives |
|---|---|---|
| **Claude Code hooks** | per tool-call, real-time | `PostToolUse` matched on `Edit\|Write` → JSON with `tool_input.file_path`, `tool_name`, `session_id`, `agent_id`/`agent_type`; plus `SubagentStart/Stop`, `TaskCreated/Completed`, `TeammateIdle`, `WorktreeCreate/Remove`. **The richest "which agent is editing which file right now" feed in existence.** ([hooks docs](https://code.claude.com/docs/en/hooks)) |
| **Claude Code OpenTelemetry** | session/fleet | OTLP metrics/events/traces — token spend, tool calls, session spans ([monitoring](https://code.claude.com/docs/en/monitoring-usage)) |
| **FS watchers + git** | per save, universal | catches every local tool (Cursor, Aider, humans); worktree enumeration = fleet topology; diffstat = the lingua-franca fallback |
| **GitHub/GitLab webhooks** | PR-granularity | the only feed for cloud agents (Codex, Copilot agent, Devin) — push, PR, check runs |
| **CI events** | per run | pass/fail per agent branch — the cheapest trust overlay |
| **Derived layers** | minutes–days | CodeScene-style hotspots & **change coupling** over recent history = the terrain's risk texture; coupling computed *live* against in-flight agent edits = conflict prediction **before merge** — something no tool does |

Update cadence: buildings/activity ~1–10s (ExplorViz settled on ~10s; per-keystroke shimmer is meaningless), terrain/health layers minutes, fog on review events.

**Replay is the same renderer running on history** (the Gource/gource-live architecture): one time-scrubber, the world morphs, alerts replay spatially. This gives the killer agent-era feature almost free: **the Morning Briefing** — "play me what my agents built overnight," camera touring construction sites in significance order, fog marking what still needs human eyes. No spatial catch-up product exists anywhere today.

---

## 6. Fog of war: comprehension debt, rendered

The strongest single idea in the metaphor — RTS fog is a **three-state knowledge model** ([fog of war](https://en.wikipedia.org/wiki/Fog_of_war)), and it maps exactly:

| RTS state | Code state | Rendering |
|---|---|---|
| **Black shroud** (unexplored) | No human has ever meaningfully read this (e.g., agent-generated, merged unreviewed) | Dark; structure barely visible |
| **Grey fog** (explored, not observed) | Reviewed at commit X, **changed since** — the map renders the *last-reviewed snapshot* frozen under fog, staleness-tinted | The literal "last known intel" mechanic |
| **Visible** | Recently read/reviewed/tested by a human; agent-explanation fresh | Full color + live activity |

Visibility **decays with time-since-last-human-look** and resets on review/read events. "Scouting" = reviewing, or dispatching an agent to produce an explanation pass (which lightens, never fully clears, fog — agent explanations are intel reports, not eyes-on).

This makes comprehension debt — today invisible and "breeding false confidence" — a **spatial, glanceable, actionable quantity**: the team's fog percentage is the codebase's bus-factor dashboard. The fog requires a real data model (review events, coverage, read-tracking from the editor itself, change-since-review) — rendered without one it's a pretty shader that actively misleads. We own the editor, so we *have* read-tracking.

---

## 7. The camera: bird's-eye → function

- **Fixed-angle 2.5D** (isometric flavor), never first-person — the commander needs legibility, not immersion; consistent with our 2D-beats-static-3D evidence ([04](04-research-visualizer-and-native-vs-browser.md)) and the RTS convention's reason for existing.
- **Semantic zoom** (Pad++ lineage): district color-blocks → building icons → buildings with worker/activity sprites → file structure → **the actual source in the right-panel editor**. The final zoom step *is* the editor — the map and the code workspace are one continuous surface (the fullscreen-visualizer ⇄ panel gesture from [01 §3](01-vision-code-editor-tree-nav.md) becomes a camera altitude change).
- Altitudes ≈ C4: Context (solution + external systems at the horizon) → Container (districts) → Component (buildings) → Code (editor).
- Rendering stack unchanged from [04](04-research-visualizer-and-native-vs-browser.md): three.js/TSL instanced rendering, troika labels with top-N LOD, GPU picking — a 2.5D settlement at 10k buildings is *lighter* than the 500k-node graphs already budgeted for.

---

## 8. How docs 01–05 slot in (nothing is thrown away)

| Prior work | Role in the settlement |
|---|---|
| [01] Three nav modes (disk / execution / dependency) | **Lenses** over the same map: disk = the cadastre; dependency = roads/trade routes; execution = a flow traced through the city. The indented tree remains the keyboard-first "boring mode" — every question answerable without the map (the grep test) |
| [01 §5] Symbol index (functions & variables) | The land registry — what buildings exist, their size/health; powers all lenses |
| [02] Lessons of dead tools | All still binding: in-editor not standalone, passive, zero custom indexers, default-on |
| [03]/[04] Tech stack & pure-web decision | Unchanged; the settlement is another consumer of the same GPU canvas + worker-resident graph service |
| [05] Entry→sink flow, sink inventory, chop queries | A flow lights up as a **route through the city** (entry gate → buildings → harbor sinks); border-crossing flows are the L2/L3 awareness payload |
| [05] Values-on-edges, confidence styling | Carried into the map: solid/dashed/glowing roads |

**What is genuinely new in this document:** the problem statement (§1), the activity layer (agents visible in place), fog of war as comprehension model, layout stability as a hard requirement, district zoning + border alerts, the spatial event queue + idle-agent key, and the Morning Briefing.

---

## 9. Where the metaphor must stop (honest caveats)

1. **The grep test**: if a question is answered faster by search or a PR list, the city must not be the only path. Every map element click-resolves to file/PR/agent-session (actionability is what separates tool from screensaver — the Gource lesson).
2. **Alarm budget**: SA/SIEM literature is unambiguous — over-pinging destroys awareness. Few, distinct, prioritized alert types, budgeted from day one.
3. **Evaluation discipline**: CodeCity's +24% held for *spatial/structural* tasks; most city tools died unevaluated. Define the success metrics (§10) before building.
4. **Scale**: cities demo at hundreds of buildings; 10k+ files require district-level aggregation + semantic LOD (the ExplorViz minimap exists because large landscapes overwhelmed the base view).
5. **No combat/scarcity kitsch** (§2).
6. **Update shimmer**: ~1–10s cadence for activity; never per-keystroke.

---

## 10. Success metrics (the problem, measured)

- **Time-to-orientation**: minutes from opening the project to correctly answering "what changed while I was away, and what does it affect?" (vs reading a PR list).
- **Fog percentage**: share of code (weighted by importance/PageRank) outside human comprehension; trend over time. *The* comprehension-debt KPI.
- **Conflict lead time**: overlapping/coupled agent edits surfaced *before* merge vs at merge.
- **Boundary-violation latency**: time from an agent crossing a declared tier boundary to a human seeing it.
- **Review throughput**: changes reviewed per hour with map-guided triage vs diff-list baseline.
- **Mental-map persistence**: layout location drift ≈ 0 across weeks of growth (Vernier metrics, regression-tested).

## 11. Open questions

- Read-tracking granularity for fog (file open? scroll-dwell? per-function cursor time?) and its privacy story for teams.
- Multi-worktree rendering: agents work on *branches* — is the map HEAD + ghost overlays of in-flight worktrees, or per-branch cities? (Ghost-construction overlay on the mainline city is the working hypothesis.)
- Fleet scale: at 50+ agents, does the activity layer need its own aggregation (squads = control groups)?
- How much building-level detail (height/condition encodings) is signal vs noise — needs the §10 evaluation harness early.
- Cross-repo solutions (microservices): one city per repo with a region map, or one federated settlement?
