# Verbinal Code — QA Pass #2 Report & MVC CodeFlow Demo

**Tested Build:** `VerbinalCode` Debug (`2026-12-03T13:35:26Z`)  
**Tested Repo:** `verbinal-code` (608 files · 180 MCP tools)  
**MVC CodeFlow Capture:** ![MVC Architecture View — Step 2 with animated Agent Commands and Published State flows](./qa_pass2_mvc_codeflow.png)  
**Clean Architecture Attempt Capture:** ![3-tier Clean Architecture attempt — clutter collapsed, but move_plate dy elevation ignored on slabs](./qa_pass2_clean_arch_attempt.png)

---

## 1. Pass #1 Tickets Verified Fixed

| Ticket | Status | Verification Notes |
| :--- | :---: | :--- |
| **QA-01** White fog in `Functions` mode | **PASS** | Global call edges now render as soft translucent hairlines; slabs and glyphs remain readable. |
| **QA-02** Close-up link & cycle bar explosion | **PASS** | `reveal_node` + `highlight_cycles` renders crisp thin hairlines and delicate pink cycle wireframes in both `Functions` and `Files` modes. |
| **QA-03** Multi-slab auto-layout collisions | **PASS** | All 7 custom slabs + auto-islands are spaced with positive margins in both 3D and the minimap. |
| **QA-04** Custom slab labels under buildings | **PASS** | Custom slab labels (`SHELL UI`, `ANALYSIS`, `MCP & AGENT`, `CORE`, `RENDER`) now sit cleanly outside the island rim. |
| **QA-05** Dark semantic glyph colors | **PASS** | Emerald spheres (`pure`), red spiked `godObject`, violet panels, and colored cylinders read clearly. |
| **QA-06** Missing in-scene labels | **PASS** | Floating pill labels now render for files, channels (`Console / Log`, `Network`, `Timer`, `User / Events`), and external packages (`Foundation`, `SwiftUI`, `SyntaxCore`, `XCTest`). |
| **QA-07** `reveal_node` over-zoom on monoliths | **PASS** | `AppModel.swift` frames comfortably below the top HUD. |
| **QA-08** Selection lost on `Functions` ↔ `Files` | **PASS** | `1 selected` and the mint-cyan highlight persisted cleanly across mode switches. |
| **QA-09** `Slabs` sidebar swatch overlap & paths | **PASS** | Clean spacing between swatches and titles; `under` paths head-truncate cleanly (`…erbinalCode/App`, `…rbinalCode/MCP`). |
| **QA-10** `show_info` vs `N selected` overlap | **PASS** | Clean vertical gap between `1 selected` and the info banner. |
| **QA-11** Duplicate base names & `0 links` | **PASS** | `Isolated bases` disambiguates `ParserKit/Sources`, `native/Sources`, `native/Tests`, `ParserKit/Tests` and reports `12 islands · 21 island links`. |

---

## 2. New Bugs & Regressions Found in Pass #2

### P1 — High Priority

#### QA2-01 [Regression]: Code Tab Header `Ln 1, Col 1` Wraps Vertically (1 Char Wide)
- **Observed:** Fixing QA-12 head-truncated the path (`…alCode/App/AppModel.swift`), but squeezed `Ln 1, Col 1` into a 1-character-wide vertical stack (`L / n / 1 / , / C / o / l / 1`), expanding the editor header bar to ~8 lines tall.
- **Fix:** Add `.fixedSize(horizontal: true, vertical: false)` + `.lineLimit(1)` to the cursor-position label and lower `.layoutPriority(-1)` on the file path text.

#### QA2-02 [CodeFlow]: Ephemeral `lens.slabs` Appends Behind Saved Slabs Instead of Replacing Them
- **Observed:** Running the MVC `CodeFlow` demo (`lens.slabs` = `Model`, `Controller`, `View`, `MCP Adapter`) while the repo already had 7 saved slabs (`Analysis`, `App State`, `Shell UI`, `MCP & Agent`, etc.) caused the saved slabs to claim all files first — leaving the 4 new MVC slabs as **empty colored plates** off to the side.
- **Expected:** In `mode: "ephemeral"`, `lens.slabs` should **shadow/replace** the project's saved slabs for the duration of the walkthrough (and restore them on `Exit`).

#### QA2-03 [CodeFlow]: `lens.links: "flowOnly"` Still Draws Selection Ego-Arcs
- **Observed:** With `links: "flowOnly"` active, selecting the step's focused file still renders dozens of pale-blue selection arcs across islands, competing visually with the animated beaded `CodeFlow` arcs (`→ Published State`, `→ Agent Commands`).
- **Expected:** Suppress standard selection ego-arcs while `links == "flowOnly"` so only the declared `flow` arcs animate.

#### QA2-04 [CodeFlow]: Single-Node `focus` Zooms Too Close to See Animated `flow` Arcs
- **Observed:** When a step specifies both `focus: "file:..."` (or `slab:...`) and `flow: [{from, to, ...}]`, the camera zooms tightly onto the target so the `from`/`to` arc and its floating pill label are off-screen until the user manually zooms out (`camera_reset`).
- **Expected:** When a step contains `flow` edges, frame the bounding union of `focus` + `flow` endpoints (or support `focus: "flow"`).

#### QA2-07 [Layout / Slabs]: `move_plate` (`dy` Elevation) Silently Ignored on `slab:` IDs in Archipelago Mode
- **Observed:** Calling `move_plate(module: "slab:...", dy: 10)` and `dy: 20` on 5 slabs returned success (`moved plate 'slab:...' by (dx 0.0, dz 0.0, dy 20.0)`), yet every slab remained **completely flat on the ground (`y = 0`)**.
- **Expected:** `move_plate` (`dx`, `dy`, `dz`) should actually reposition and elevate `slab:` islands in Archipelago (`bases: true`) mode as documented by `create_slab`, enabling stepped 3D Clean Architecture tiers.

---

### P2 — Polish & Feature Gaps

#### QA2-05 [CodeFlow]: `highlight` Multi-Select & `openCode.line` Scroll
- Passing 2 node IDs in `highlight` only selected `1 selected` on Step 1.
- Passing `openCode: { path: ".../AppModel.swift", line: 40 }` opened the file at `Ln 1, Col 1` instead of scrolling to line 40.

#### QA2-06 [Git Glow]: Missing `skipped` State & Per-State Custom Colors in `set_git_glow`
- `get_git_status` and `set_git_glow` work cleanly (`on`, `intensity`, `breathe`, `unstaged`, `staged`, `new`, `reset`), and the top **`3 new`** Git Glow badge works live — but `set_git_glow` does not yet expose the `skipped / omitted` (cold blue) state or per-state custom hex colors via MCP.

---

## 3. Requirements for True Clean Architecture / Pattern Views (MVC, Onion, Layered)

Trying to sculpt a clean 3-tier architecture using today's built-in tools showed three concrete capabilities needed to make Architectural Pattern Views look genuinely clean instead of an archipelago scatter:

1. **Working 3D Slab Positioning & Elevation (`QA2-07`):**
   - Apply `move_plate(dx, dy, dz)` cleanly to `slab:` IDs in Archipelago mode so layers can sit on stepped elevation tiers (`Domain` at `y = 0`, `Controller` at `y = +10`, `Presentation & Adapters` at `y = +20`).
2. **`hideUnmatched` / "Focus Slabs Only" Lens Option:**
   - Collapsing non-core islands (`Tests`, `docs`, `qa_test`, `dev_info`, `publishing`, `arc-dec`) hides their buildings, but still leaves 11 grey bare octagons scattered between the architectural slabs.
   - Add `hideUnmatched: true` (in `present_code_flow.lens` and the `Slabs` panel) to completely hide non-slab islands during an architectural presentation.
3. **Built-in Architectural Layout Presets (`layout: "tiers" | "onion" | "mvc" | "pipeline"`):**
   - Automatically arrange slabs into clean parallel rows/tiers, concentric onion rings (with optional stepped elevation), or a left-to-right pipeline — plus an **Architecture Violation Overlay** that highlights illegal cross-layer edges in red (e.g. *Model importing View*, *Domain calling UI*).
