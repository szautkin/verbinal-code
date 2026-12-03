# Verbinal Code — QA Report, Dev Tasks & CodeFlow Spec

**Tested Build:** `VerbinalCode` Debug (`2026-12-03T03:28:38Z`)  
**Tested Repo:** `verbinal-code` (569 files · 4,337 functions · 72 packages · 20,243 call edges)  
**Visual Evidence:** [visual_qa_evaluation.md](./visual_qa_evaluation.md)

---

## Part 1 — QA Backlog for the Dev Team

### P0 — Critical Visual Comprehension Blockers

#### QA-01: Default Global Call Edges Create "White Fog" Over Large Islands
- **Observed:** In `Functions` mode with default link visibility, 20,243 overlapping call edges form an opaque white glare over `SOURCES`, hiding glyph shapes, colors, and selection rims.
- **Expected:** Global call links should default to **ego-only** (show calls for selected/hovered nodes or active flow) or apply aggressive density alpha-attenuation when zoomed out.
- **Likely Areas:** [EdgePass.swift](../../native/Sources/VerbinalCode/Render/EdgePass.swift), [AppModel.swift](../../native/Sources/VerbinalCode/App/AppModel.swift)
- **Acceptance Criteria:** Opening a 500+ file repo in `Functions` mode keeps buildings, shapes, and colors clearly legible without manually toggling links off.

#### QA-02: Close-Up Link Ribbons & Cycle Wireframes Scale Into Giant Bars
- **Observed:** Calling `reveal_node` on `AppModel.swift` with `highlight_cycles(on: true)` renders massive thick light-blue dependency bars and chunky neon-pink cycle wireframes that completely obscure the target file and neighbors.
- **Expected:** Clamp screen-space stroke width (with distance attenuation) for links and cycle wireframes so zooming in reveals detail instead of blocking the camera.
- **Likely Areas:** [EdgePass.swift](../../native/Sources/VerbinalCode/Render/EdgePass.swift), [RegionLinePass.swift](../../native/Sources/VerbinalCode/Render/RegionLinePass.swift)
- **Acceptance Criteria:** Zooming into a hub file with cycles highlighted keeps all wireframe lines ≤ 3 px visually and never obscures adjacent buildings.

#### QA-03: Multi-Slab Auto-Layout Causes Overlapping Islands
- **Observed:** Creating 7 custom slabs (`App State`, `Analysis`, `Scene`, `Render`, `Shell UI`, `MCP & Agent`, `Core`) causes plates to intersect each other and neighboring auto-islands (visible both in 3D and in the minimap).
- **Expected:** Run a collision-free bounding-circle / box repulsion pass whenever slabs are added, resized, or toggled.
- **Likely Areas:** [BoardScene.swift](../../native/Sources/VerbinalCode/Scene/BoardScene.swift), [PlateTransformer.swift](../../native/Sources/VerbinalCode/Scene/PlateTransformer.swift), [BaseClustering.swift](../../native/Sources/VerbinalCode/Analysis/BaseClustering.swift)
- **Acceptance Criteria:** Zero overlapping island footprints after creating 7+ custom slabs; minimap footprints have positive margin between all islands.

#### QA-04: Custom Slab Floor Labels Render Underneath Buildings
- **Observed:** On custom slabs (`MCP & AGENT`, `SCENE`), the 3D text decal sits across the center of the plate, buried directly underneath glyphs. Auto-islands (`TESTS`, `SOURCES`) place labels cleanly outside the cluster.
- **Expected:** Anchor custom slab labels on the front outer rim/margin of the plate (or lift as a crisp front-edge placard).
- **Likely Areas:** [DecalPass.swift](../../native/Sources/VerbinalCode/Render/DecalPass.swift), [BoardScene.swift](../../native/Sources/VerbinalCode/Scene/BoardScene.swift)
- **Acceptance Criteria:** Slab names are 100% unobstructed by glyphs at overview and focused camera angles.

---

### P1 — High-Impact UX & Readability Fixes

#### QA-05: Semantic & Custom Glyph Colors Render Too Dark Under Default Lighting
- **Observed:** Assigning bright hex colors via `set_function_type_style` and `set_instance_override` (`#FDE047`, `#10B981`, `#EC4899`, `#EF4444`, `#8B5CF6`) still leaves most glyphs looking near-black charcoal with only faint edge highlights.
- **Expected:** Custom/role colors should clearly tint the glyph body (higher diffuse albedo / subtle self-illumination, or a "Semantic" material preset) so shape + color grammar reads immediately.
- **Likely Areas:** [Shaders.swift](../../native/Sources/VerbinalCode/Render/Shaders.swift), [Renderer.swift](../../native/Sources/VerbinalCode/Render/Renderer.swift)
- **Acceptance Criteria:** Each of the 5 role colors is unmistakably distinguishable from mid-zoom in `Functions` mode.

#### QA-06: Missing In-Scene Labels (Files, Floating Capsules, External Discs)
- **Observed:** Floating colored capsules above islands have zero labels; bottom external-package discs have tiny floor text clipped behind the cylinders; landmark files have no hover/LOD name labels unless manually spray-tagged.
- **Expected:** Add LOD billboard labels on hover and mid-zoom for top files, floating capsules (with type badge), and external discs.
- **Likely Areas:** [DecalPass.swift](../../native/Sources/VerbinalCode/Render/DecalPass.swift), [OverlayController.swift](../../native/Sources/VerbinalCode/App/OverlayController.swift), [ScenePicker.swift](../../native/Sources/VerbinalCode/Render/ScenePicker.swift)
- **Acceptance Criteria:** Hovering any 3D element shows its name + role/kind; mid-zoom shows non-overlapping labels for capsules and top-centrality nodes.

#### QA-07: `reveal_node` Over-Zooms on Large Monolith Files
- **Observed:** `reveal_node` on `AppModel.swift` (3,368 LOC) flies so close that the block fills the entire viewport and clips under the top HUD.
- **Expected:** Compute framing distance from the target node's actual 3D bounding box + top HUD safe-area padding.
- **Likely Areas:** [Camera.swift](../../native/Sources/VerbinalCode/Render/Camera.swift), [AppActions.swift](../../native/Sources/VerbinalCode/MCP/AppActions.swift)
- **Acceptance Criteria:** Framing any file (from 30 LOC to 5,000+ LOC) keeps the full block comfortably within 50–65% of viewport height below the top HUD.

#### QA-08: Selection Lost When Switching `Functions` ↔ `Files` Mode
- **Observed:** Selecting 5 `file:` nodes in `Functions` mode and toggling to `Files` mode clears the selection entirely.
- **Expected:** Preserve file-level selection across `Functions` ↔ `Files` toggles (and map selected functions to their parent files when switching to `Files` mode).
- **Likely Areas:** [AppModel.swift](../../native/Sources/VerbinalCode/App/AppModel.swift)
- **Acceptance Criteria:** Toggling `Functions` ↔ `Files` retains the `N selected` count and highlights the corresponding nodes.

#### QA-09: `Slabs` Sidebar UI Clipping (Swatch Overlaps Title & Truncated Path)
- **Observed:** In the right `Slabs` tab, the color swatch overlaps the first character of the slab name (`Render` → `ender`, `Shell UI` → `hell UI`, `MCP & Agent` → `CP & Agent`). All `under` fields truncate identically to `native/Sourc...`.
- **Expected:** Fix HStack spacing/padding between color picker swatch and slab title; use head-truncation (`…/VerbinalCode/MCP`) or tooltip for `under` path inputs.
- **Likely Areas:** `native/Sources/VerbinalCode/Shell/` (Slabs panel view)
- **Acceptance Criteria:** Full slab names never collide with swatches; leaf directory names are readable in every `under` field.

---

### P2 — Polish & Consistency Fixes

#### QA-10: `show_info` Banner Overlaps `N selected` Pill
- **Observed:** Top-center `show_info` banner overlaps the bottom edge of the green `N selected` pill.
- **Expected:** Stack the info banner and selection pill in a single vertical top-overlay container with consistent spacing.
- **Likely Areas:** [OverlayController.swift](../../native/Sources/VerbinalCode/App/OverlayController.swift), [ContentView.swift](../../native/Sources/VerbinalCode/App/ContentView.swift)

#### QA-11: Duplicate Island Names & `0 links` Mismatch in `Bases` Panel
- **Observed:** `Isolated bases` displays `Sources` twice and `Tests` twice without parent prefixes (`ParserKit/Sources` vs `native/Sources`). Header says `12 islands · 0 links` while ego arcs visibly span islands.
- **Expected:** Disambiguate colliding base names with parent folder prefix; clarify `0 inter-base links` vs active selection arcs (or populate inter-base bundled links properly).
- **Likely Areas:** [BaseClustering.swift](../../native/Sources/VerbinalCode/Analysis/BaseClustering.swift), `Shell/` (Bases panel)

#### QA-12: Code Tab Header Middle-Truncates Filename & Floating People Avatars
- **Observed:** Code tab header displays `native/So...odel.swift` (truncating `AppModel.swift` itself). One `people` avatar floats in mid-air between `App State` and `TESTS`.
- **Expected:** Head-truncate directory prefix (`…/App/AppModel.swift`) so the filename stays intact; clamp `PeopleSystem` avatar positions to valid island surfaces.
- **Likely Areas:** `Shell/` (Code editor header), [PeopleSystem.swift](../../native/Sources/VerbinalCode/Render/PeopleSystem.swift)

#### QA-13: `apply_edit` Fails When Parent Subdirectory Does Not Exist
- **Observed:** Calling `apply_edit` on `dev_info/qa_reports/qa_report_and_codeflow_spec.md` failed with `write failed: The folder “qa_report_and_codeflow_spec.md” doesn’t exist.` when `dev_info/qa_reports/` hadn't been created yet.
- **Expected:** Create missing parent directories (`withIntermediateDirectories: true`) before writing new files in the repo.
- **Likely Areas:** [AppActions.swift](../../native/Sources/VerbinalCode/MCP/AppActions.swift)

---

## Part 2 — Missing Piece: Animated Data Flow & Transformations

Right now CodeWorld shows **static structure** (where files live and what calls what), which answers *"where are things?"* — not *"how does data move and transform when the app runs?"*

### What to Build: `DataFlowPass` (Animated Interaction & Transform Overlay)

1. **Directional Packet Pulses Along Edges (`EdgePass` / new `DataFlowPass`)**
   - Render glowing, directional light packets (comets/beads) traveling along ordered edges `A → B → C → D` at configurable speed (e.g., 1 hop/sec, looping or stepped).
   - Color-code packet **payload type** as it changes along the pipeline (e.g., raw text/source = yellow → AST = green → `CodeGraph` = cyan → `Metal` draw calls = blue).
2. **In-Scene Transform Callouts at Each Hop**
   - At each active node or edge midpoint, show a compact floating pill:
     - **Edge label:** what travels (`"Source files"` → `"SyntaxTree"` → `"CodeGraph"` → `"SceneGeometry"`).
     - **Node transform badge:** what the node does (`"ParserKit: parse()"`, `"Analyzer: classify + cluster"`, `"BoardScene: layout"`).
3. **Spotlight Dimming**
   - When a data flow is active, dim all non-participating buildings and hide unrelated links (e.g., 15% opacity) so the user's eye follows the animated pipeline effortlessly.
4. **Interactive Scrub / Play Controls**
   - Small bottom-center HUD pill: `◀ Prev` · `▶ Play / Pause` · `Step 2 of 5` · `Speed 1×` · `✕ Exit Flow`.

---

## Part 3 — `CodeFlow`: Bundling MCP Tools into One Comprehension Tool

### Why This Makes Complete Sense
During our live QA session, explaining `verbinal-code` visually required **~25–30 sequential MCP calls** (`create_slab` × 7, `set_instance_override` × 5, `set_function_type_style` × 5, `set_spray` × 5, `add_note` × 4, plus camera/link/panel calls). That causes:
- Multiple off-main-thread scene rebuilds and slow turn-around.
- Permanent mutation of the user's saved layout/slabs even when they just asked *"explain how this feature works."*
- No built-in narrative sequence or animated data flow for the user to step through at their own pace.

### The Concept: `CodeFlow` (In-App Storyboard + Single-Call MCP Tool)

```mermaid
flowchart LR
    User["User asks: Explain this code / feature"] --> Agent["AI Assistant analyzes repo"]
    Agent -->|"1 atomic MCP call: present_code_flow"| App["Verbinal Code App"]
    App --> Lens["Apply temporary visual lens: slabs, colors, dim others"]
    App --> Player["Launch CodeFlow Player HUD: Step 1..N"]
    Player --> Anim["Fly camera + Animate data-flow packets + Open Code tab"]
    Player -->|"Optional 1-click"| Keep["Keep slabs/notes permanently OR Exit cleanly"]
```

### Proposed High-Level MCP Tool: `present_code_flow`

One declarative MCP tool replaces dozens of low-level calls for both **"Explain this repo (high level)"** and **"Explain this feature / request flow"**:

```json
{
  "name": "present_code_flow",
  "title": "How Verbinal Code Renders a Repo",
  "mode": "ephemeral",
  "lens": {
    "viewMode": "file",
    "links": "flowOnly",
    "dimOthers": true,
    "slabs": [
      { "name": "ParserKit", "under": "native/ParserKit/Sources", "color": "#F59E0B", "shape": "circle" },
      { "name": "Analysis",  "under": "native/Sources/VerbinalCode/Analysis", "color": "#10B981", "shape": "circle" },
      { "name": "Scene",     "under": "native/Sources/VerbinalCode/Scene", "color": "#06B6D4", "shape": "rect" },
      { "name": "Render",    "under": "native/Sources/VerbinalCode/Render", "color": "#3B82F6", "shape": "rect" }
    ]
  },
  "steps": [
    {
      "title": "1. Parse Source Files",
      "caption": "ParserKit parses Swift (SwiftSyntax) and 8 other languages (Tree-sitter) into a unified AST.",
      "focus": "slab:ParserKit",
      "highlight": ["file:native/ParserKit/Sources/ParserKit/ParserKit.swift"],
      "openCode": { "path": "native/ParserKit/Sources/ParserKit/ParserKit.swift", "line": 1 },
      "flow": []
    },
    {
      "title": "2. Build Canonical CodeGraph",
      "caption": "Analyzer extracts functions, call edges, construct shapes, and clusters directories into bases.",
      "focus": "file:native/Sources/VerbinalCode/Analysis/Analyzer.swift",
      "highlight": [
        "file:native/Sources/VerbinalCode/Analysis/Analyzer.swift",
        "file:native/Sources/VerbinalCode/Analysis/CodeGraph.swift"
      ],
      "flow": [
        {
          "from": "dir:native/ParserKit/Sources",
          "to": "file:native/Sources/VerbinalCode/Analysis/Analyzer.swift",
          "label": "SyntaxTree",
          "color": "#F59E0B"
        },
        {
          "from": "file:native/Sources/VerbinalCode/Analysis/Analyzer.swift",
          "to": "file:native/Sources/VerbinalCode/Scene/BoardScene.swift",
          "label": "CodeGraph",
          "color": "#10B981"
        }
      ]
    }
  ]
}
```

### Dev Tasks to Ship `CodeFlow` (Phased Rollout)

| Task | Scope | Key Engineering Work |
| :--- | :--- | :--- |
| **CF-01: Ephemeral Visual Lens** | `AppModel`, `BoardScene` | Allow a temporary overlay of slabs/colors/dimming that snapshots and cleanly restores the user's saved layout on exit (with a **"Save to Project"** button). |
| **CF-02: Animated `DataFlowPass`** | `Render/EdgePass.swift`, `DecalPass.swift` | Add animated traveling pulse shader on directed edges + floating transform pill labels (`from → to: label`). |
| **CF-03: In-App `CodeFlow` Player HUD** | `Shell/`, `OverlayController.swift` | Bottom/top non-overlapping storyboard bar (`Prev`, `Play/Pause`, step progress dots, caption, `Keep Layout`, `Exit`). Auto-syncs camera framing and `Code` tab per step. |
| **CF-04: `present_code_flow` MCP Tool** | `MCP/VerbinalTools.swift`, `AppActions.swift` | Single atomic MCP endpoint accepting `title`, `mode` (`ephemeral` \| `persist`), `lens`, and `steps[]`, triggering one batched scene rebuild and starting Step 1 immediately. |
| **CF-05: Saved Flows in MetaRepo** | `MetaRepo/` | Optionally persist generated CodeFlows (e.g., *"Onboarding Tour"*, *"Auth Request Flow"*) so teammates can replay them inside Verbinal Code without re-running an AI agent. |

---

## Part 4 — Customizable Git Changes, Staging & History Glow Overlay

Make live Git state and commit diffs immediately readable in 3D across both **files** and **individual modified functions**, using temperature-coded emissive glows that users can customize.

### Visual Grammar (Default Palette — Fully Customizable)

| Git State | Default Glow | Meaning |
| :--- | :--- | :--- |
| **Unstaged / Working Changes** | **Hot Orange Glow** (`#FF6B1A`) | Active, in-flight edits in the working tree (lights up both the file box and specific modified function glyphs in `Functions` mode). |
| **Staged (Index / Ready to Commit)** | **Golden Glow** (`#FACC15`) | Reviewed and staged changes ready to ship. |
| **Skipped / Omitted / Excluded** | **Cold Blue Glow** (`#38BDF8`) | Untracked, ignored, `skip-worktree`, or explicitly excluded/omitted from staging/commit. |
| **Partially Staged (Mixed)** | **Dual-band / Split Rim** (Gold + Hot Orange) | File has both staged hunks and remaining unstaged edits. |
| **Historical Commit Diff** *(History tab)* | Same glow shader driven by selected commit | Highlights exactly which files/functions a past commit touched, using the same visual language. |

### Customization Controls (Settings / Legend + Persistence)
- Per-state **color picker**, **glow intensity slider** (`0–100%`), **pulse animation toggle** (steady rim vs. breathing glow), and **per-state visibility toggle** (e.g., hide skipped cold-blue glow when focusing only on staged vs. unstaged).
- Persisted per-user (with optional per-repo override in `MetaRepo`).
- Exposed cleanly in the `History` / `Git` panel and via MCP (so an agent or `CodeFlow` can highlight working-tree vs. staged blast radius).

### Dev Tasks to Ship Git Glow Overlay

| Task | Scope | Key Engineering Work |
| :--- | :--- | :--- |
| **GIT-01: Live Git Status & Function-Level Diff Index** | `Git/`, `Analysis/IncrementalAnalysis.swift` | Parse `git status --porcelain=v2` + diff hunk line ranges (`git diff` & `git diff --cached`) and map changed line ranges to both `file:` and `fn:` NodeIDs (reacting live to `WatchController`). |
| **GIT-02: Emissive Rim / Glow Shader Channel** | `Render/Shaders.swift`, `Render/BloomPass.swift`, `Render/PlateGlowPass.swift` | Add a per-instance git-state glow attribute (color + intensity + optional pulse phase) that feeds cleanly into `BloomPass` so hot orange, gold, and cold blue glows read crisply without washing out glyph shapes. |
| **GIT-03: Customizable Git Glow Settings & Legend UI** | `Shell/`, `App/Persisted.swift` | Add a **Git Glow** section in Settings / Legend with color pickers, intensity sliders, pulse toggles, and a one-click reset to defaults (`Hot Orange` / `Gold` / `Cold Blue`). |
| **GIT-04: History & Staging Integration + MCP Control** | `App/HistoryController.swift`, `MCP/VerbinalTools.swift` | Reuse the same glow overlay when scrubbing commits in `History`, allow toggling/customizing git glow via MCP, and surface a mini legend badge when Git Glow mode is active. |
