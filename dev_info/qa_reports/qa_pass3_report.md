# Verbinal Code — QA Pass #3 Report, Comprehension Eval & Slab Card Spec

**Tested Build:** `VerbinalCode` Debug (`2026-12-04T12:56:12Z`)  
**Tested Repo:** `verbinal-code` (643 files · 188 MCP tools)  

![3-Tier Clean Architecture CodeFlow — Step 1 with Slabs Only, animated flows, and fixed Code header](./qa_pass3_clean_arch.png)
![8-Step 5W+1H Story — Step 6 showing 12 slabs across 3 elevation tiers and beaded GPU pipeline flows](./qa_pass3_story_step6.png)
![Decal clipping & elevation bleed — HUMAN UI SHELL clipped to IUMAN UI SHELI and bleeding onto golden App Orchestrator slab](./qa_pass3_decal_clip_bleed.jpg)

---

## 1. Pass #2 Tickets — All 7 Verified Fixed

| Ticket | Status | Verification Notes |
| :--- | :---: | :--- |
| **QA2-01** Code tab `Ln 1, Col 1` vertical wrap | **PASS** | Single clean line (`</> …pp/AppModel.swift  Ln 40, Col 1  f(x) 316 ⌄`). |
| **QA2-02** Ephemeral `lens.slabs` priority | **PASS** | `lens.slabs` cleanly replaces saved slabs with zero empty plates. |
| **QA2-03** `links: "flowOnly"` ego-arc noise | **PASS** | Background & selection ego-arcs suppressed; only animated beaded `CodeFlow` arcs render. |
| **QA2-04** Single-node `focus` cutting off `flow` | **PASS** | Steps auto-frame the full flow arcs and floating pills without manual camera moves. |
| **QA2-05** `highlight` multi-select & `openCode.line` | **PASS** | `2 selected` / `3 selected` lit up all highlighted nodes; `openCode.line: 40` scrolled straight to line 40. |
| **QA2-06** `set_git_glow` `skipped` + custom colors | **PASS** | Verified `skipped: true` and custom hex colors (`#FF6B1A`, `#FACC15`, `#38BDF8`); top badge updated live to `🔵 1 new`. |
| **QA2-07** 3D slab elevation (`set_island` `x, y, z`) | **PASS** | Real 3-tier vertical Clean Architecture (`y=0`, `y=12`, `y=24`) + `Slabs only` hiding unmatched default islands. |

---

## 2. New Bugs & Polish Issues Found in Pass #3

### P1 — High Priority

#### QA3-01 [CodeFlow]: `lens.changes` Name Resolution Collides with Shadowed Saved Slabs
- **Observed:** Calling `set_island(id: "Analysis", ...)` inside `present_code_flow.lens.changes` failed with `island name “Analysis” is ambiguous` because it matched both the hidden saved slab and the new ephemeral slab. *(Note: atomic rollback worked cleanly.)*
- **Fix:** Resolve island names inside `lens.changes` against the ephemeral lens’s own slabs first, ignoring shadowed saved slabs.

#### QA3-02 [Render / Decals]: Elevated Slab Floor Labels Stay at `y = 0` & Bleed Onto Lower Slabs
- **Observed:** When a slab is elevated (`y = 16`), its floor label (`HUMAN UI SHELL` / caption `PANELS, EDITO...`) renders below the plate and stamps directly across the face of a different slab underneath (`App Orchestrator`), misleading the user.
- **Fix:** Anchor each slab’s label to its own `y` elevation (or replace elevated floor decals with crisp 2D/HUD billboard pills anchored to the slab’s top/rim).

#### QA3-05 [Render / Camera]: Underground Package Discs Block Lower Tiers & Aren’t Dimmed by `spotlight`
- **Observed:** Stepping `1 → 6 → 1` in a 3-tier `CodeFlow` swung the camera directly behind a giant black underground package cylinder hanging beneath an elevated dimmed slab (`Human UI Shell`), completely blocking the Step 1 target (`AppDelegate.swift` / `AppModel.swift`).
- **Fix:**
  1. Fade/hide `underground` (and `sky`) tiers of dimmed slabs when `spotlight: true` is active (or default `underground` off during multi-tier `CodeFlow` unless explicitly requested).
  2. Check for occluding upper slabs/cylinders when computing `code_flow_step` camera pose.

#### QA3-06 [Render / Decals]: Floor Decal Quad Horizontally Clips Long Slab Names
- **Observed:** `HUMAN UI SHELL` clips on both ends inside its decal quad (`H` → `I`, final `L` → `I` = `IUMAN UI SHELI`), and small floor captions alias into jagged lines at shallow angles.
- **Fix:** Size the decal texture/quad dynamically to measured text bounds with margin, or switch to crisp vector HUD slab pills (see Part 3).

---

### P2 — Polish & Authoring Improvements

#### QA3-03 [Architecture Rules]: `check_dependencies` Repeats Identical File Pairs
- **Observed:** `check_dependencies` caught 5 real Clean Architecture rule breaks, but listed duplicate `fileA → fileB` entries (one per call edge, e.g., repeated 12×).
- **Fix:** Deduplicate file pairs with an edge count (`Analyzer.swift → AgentActivityHistory.swift (×3)`).

#### QA3-04 [CodeFlow Player]: Title Truncation & Plain-Text Backticks in Captions
- Long titles truncate early on the bottom player bar despite spare canvas width.
- Backticks in step captions render literally (`` `VerbinalCode mcp` ``) instead of inline monospace styling.

#### QA3-07 [Slabs]: Support Multi-Prefix `under` Rules
- `lens.slabs` / `create_slab` currently accepts a single `under` path prefix per slab. Supporting an array (`under: [".../Scene", ".../Render"]`) lets authors combine closely related folders onto one architectural slab.

---

## 3. Product Spec — Instant Human Comprehension Upgrades (Slab Pill, Slab Card & Interactive HUD)

### A. Crisp Floating Slab Header Pill (Replaces Fragile Floor Decals)
Render a crisp, non-clipping HUD billboard pill anchored to each slab’s true `(x, y, z)` edge:
- Format: **`● App Orchestrator · 15 files · 5.4k LOC`** (color dot matches slab; optional tiny git/violation indicator dot).
- Solves file-count visibility, relative scale, slab identity, `QA3-02` elevation bleed, and `QA3-06` clipping simultaneously.

### B. Rich "Explain This Slab" Hover / Click Popover Card
Hovering or clicking a slab pill (or focusing a slab during a `CodeFlow`) opens a scannable **Slab Card**:
- **Header:** Slab name, color badge, and architecture tag (`domain` / `controller` / `outer`).
- **Purpose:** 1–2 line summary (`caption` or saved description).
- **Stats Strip:** `15 files · 412 functions · 5,383 LOC` · `1 new` · `0 cycles / 2 rule breaks`.
- **Top 3 Landmark Files:** Sorted by centrality/LOC; clicking opens the file straight in the `Code` tab.
- **Connections:** `← In: Git Layer, MCP Adapter` · `→ Out: Scene Builder, UI Shell`.
- **Quick Actions:** `Focus` · `Expand Files` · `Explain this slab`.

### C. Interactive Top HUD Pills (`3 selected`, `1 new`, `Slabs only`)
- **Click `3 selected` →** popover listing the selected files/functions (click any to frame + open code, or `Clear`).
- **Click `1 new` (Git pill) →** popover listing changed/staged/new/skipped files with their glow colors (click to fly to any dirty file).
- **Visible scope on `Slabs only` →** show both shown and hidden counts: `Slabs only · 12 slabs (310 files) · 333 hidden [Show all]`.

### D. Contextual Mini-Legend Chip
A collapsible corner key showing only what is active in the current view (e.g., elevation tier meanings, active `Git Glow` colors, and `Dependency Rules` red/cool arrow key).
