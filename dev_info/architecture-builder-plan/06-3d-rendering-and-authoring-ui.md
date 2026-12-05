# 06 — 3D Ghost Rendering & Authoring UI (Strict DRY Reuse)

> Previous: [05 — MCP Tools & Git Workflow](./05-mcp-tools-and-git-workflow.md) · Back to [Plan Index](./README.md) · Next: [07 — Roadmap & Verification](./07-roadmap-and-verification.md)

To uphold **DRY** and avoid building a second visualizer inside Verbinal Code, Architecture / Blueprint Mode renders directly inside the **existing Metal 3D pipeline** (`Scene/` + `Render/`) and reuses the **existing SwiftUI overlay infrastructure** (`Shell/`).

---

## 1. DRY Reuse Inventory Across `verbinal-code`

| Layer | Existing File(s) Reused | Exact Minimal Extension |
| :--- | :--- | :--- |
| **Meshes** | `Render/Geometry/` (`cone`, `box`, `cylinder`, `octahedron`, `panel`, `capsule`, `frustum`, …) | **Zero new meshes needed for V1.** All 6 V1 shapes + expansion shapes map directly onto existing geometry buffers. |
| **Scene Builder** | `Scene/BoardScene.swift` | Accept optional `blueprint: BlueprintGraph?` in `BoardBuildRequest`; emit blueprint node instances (ghosted when `planned`/`inProgress`, solid container when `implemented`/`verified`), port dots, and blueprint chain arcs. |
| **Shaders** | `Render/Shaders.swift`, `Render/BloomPass.swift` | Add a 1-bit/float `ghostFactor` (and pulse phase for `inProgress`) in instance vertex/fragment data to render translucent holographic wireframe + crisp rim lighting for unbuilt blueprint shapes. |
| **Edges & Beads** | `Render/EdgePass.swift` | Reuse the exact `CodeFlow` beaded-arc renderer for blueprint wires (`A → B`), colored by source shape hue (or red/green for `decision` branches) with floating pill labels (`→ SignupRequest`). |
| **Picking** | `Render/ScenePicker.swift` | Extend pickable IDs with `bp:<nodeId>` and `bp-port:<nodeId>:<portName>` so clicking a shape opens its `BlueprintCard` and clicking/dragging a port wires an edge. |
| **Card Overlay** | `Shell/` (existing Island Card from `bbc6165` + viewport clamping from `QA4-04`) | Reuse the exact card chrome, leader-line clamping, and safe-area positioning for `BlueprintCard`. |
| **Board Key** | `Shell/` (existing `KEY` from `d6bd1e1`) | Automatically add `Ghost = planned`, `Pulsing = building`, `Solid = implemented` rows to `KEY` whenever Blueprint Mode is active. |
| **UI Pointer** | `UIPointer/Pointable.swift` | Tag `ShapeDock` buttons, `BlueprintCard` fields, and `Compile` button as `Pointable` so AI assistants can guide humans visually through Architecture Mode. |

---

## 2. Visual Lifecycle: Ghost → Pulsing → Solid → Verified

```text
  [1. PLANNED]             [2. IN PROGRESS]          [3. IMPLEMENTED]           [4. VERIFIED]
  Translucent wireframe    Pulsing rim + shimmer     Real code buildings        Solid + subtle check badge
  + glowing port beads     + animated flow pulse     rising inside footprint    + cool green/cyan rule links
  (zero files on disk)     (agent building now)      + GitGlow highlights       (0 lint, 0 rule breaks)
```

- **No abrupt mode switch:** When a project has both `.verbinal-code/architecture.json` AND real source files on disk, Verbinal Code renders them in the **same coordinate space**:
  - Unimplemented nodes stay translucent ghosts so the user immediately sees **what remains to be built**.
  - Implemented nodes bind their `boundPaths` files as a slab/footprint so real 3D file/function buildings literally grow inside the blueprint shape!
  - A subtle top toggle (`Blueprint | Code | Both`) lets the user view pure blueprint shapes, pure implemented code, or the converged overlay.

---

## 3. Authoring UI Components (`Shell/`)

### 3.1 `NewArchitectureSheet.swift` (`File ▸ New Architecture Project…`)
Clean, focused 3-field sheet (Norman: low cognitive load):
1. **Project Name** (e.g., `account-onboarding`)
2. **Location** (folder picker; defaults to user’s projects directory)
3. **One-line Purpose** (populates `project.summary` in `architecture.json`)
4. **Optional Starter:** `Blank Canvas` *(default)* or `Starter Chain: User Sign-Up (△ → ▭ → ⌭ → ◇)` so first-time users can see a complete working example immediately.
- Button: **`Create & Initialize Git`** → runs `GitInit.createProject`, opens the project, and reveals the **Shape Dock**.

### 3.2 `ShapeDock.swift` (Bottom Floating Palette)
- Centered at the bottom of the 3D canvas (automatically yields cleanly when `CodeFlowPlayer` is open).
- Displays the **6 V1 core shapes** as crisp icons with short labels (`△ Entry`, `▭ Process`, `⌭ Store`, `◇ Decision`, `▯ View`, `⬭ External`), plus any custom shapes loaded from `.verbinal-code/shapes/`, plus a **`+ Custom`** button (opens a quick JSON shape creator/inspector) and a **`Compile Spec`** button with a live lint badge (`✓ Ready` or `⚠ 2 gaps`).
- **Interaction (zero hidden gestures):**
  - Click a shape in the dock → places it neatly to the right of the last selected node (auto-spaced along X, elevated to its archetype’s default `y` tier) and opens its **Blueprint Card**.
  - Drag a shape from the dock → drop anywhere on the 3D ground plane.
  - Click an outgoing port bead → click any target shape’s incoming socket → wires a directed edge and prompts inline for the edge `label` (e.g., `SignupRequest`).

### 3.3 `BlueprintCard.swift` (The "Shape Inspector & Prompt Editor" Popover)
Anchored snugly beside the selected 3D shape (reusing `QA4-04` clamped viewport safe-area positioning):
1. **Header:** Shape glyph + color dot + editable **Name** + status pill (`PLANNED` / `BUILDING` / `IMPLEMENTED` / `VERIFIED`) + PSL construct chips (`ENTITY`, `REPOSITORY`).
2. **What to Build (Primary Field — Always Expanded):** Multi-line plain-English intent editor (e.g., *"Create an account with a unique name"*).
3. **Contracts (Collapsible Section):** Quick structured rows for `REQUIRES`, `ENSURES`, `INVARIANT`, `THROWS / ERROR AT`, and (for `store`) `ENTITY` fields — with `+ Add` buttons.
4. **Role System Prompt (Collapsible Disclosure):** Shows the shape archetype’s dedicated system prompt (read-only badge: *"Default for `store`"*), plus an optional **"Add node-specific prompt instructions"** box (`customSystemPrompt`).
5. **Live PSL Preview + Footer Actions:**
   - 1-click **`Open .psl`** (jumps right-hand `Code` tab to `spec/modules/<nn>-<id>.psl`)
   - **`Compile`** / **`Connect →`** / **`Delete`**
   - Inline lint warnings for this specific node (e.g., *"Missing `ERROR AT` handling — click to add"*).

### 3.4 Top HUD Status Pills (Extending `d6bd1e1` Consistently)
- When a blueprint is present, add one compact interactive pill alongside `N selected ⌄` and `Git Glow`:
  - **`Blueprint · 4 shapes (0/4 built) · ⚠ 1 gap ⌄`** — clicking opens the `BlueprintLinter` checklist (click any item to fly directly to that shape and open its `BlueprintCard`).
- Bottom-right **Center & Fit** button (`QA4-05`) frames the blueprint chain cleanly from any zoom or orbit.
