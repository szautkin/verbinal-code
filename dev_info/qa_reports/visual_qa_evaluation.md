# Verbinal Code — Live Visual QA Evaluation

Below are live captures of what is visible in **Verbinal Code** (`verbinal-code` repo, `Functions` mode, focused on the magenta **`MCP & Agent`** custom slab with global call links hidden).

![Full Verbinal Code window — 3D CodeWorld board, minimap, toolbar, and Slabs right panel](./verbinal_window.png)

![High-resolution 3D CodeWorld board capture (1600×1437) — MCP & Agent slab in foreground, Scene/Render/Sources/Tests behind](./verbinal_scene.png)

---

## Overall Visual Assessment

| Dimension | Rating | Summary |
| :--- | :---: | :--- |
| **Aesthetic & Polish** | **Strong** | Crisp lighting, soft shadows on colored plates, clean macOS dark chrome, helpful bottom-left minimap. |
| **Macro Architecture Clarity** | **Good (with slabs)** | Splitting `Sources` into colored, shape-coded slabs (`MCP & Agent`, `Scene`, `Render`, `Shell UI`) immediately separates subsystems visually. |
| **Micro Code Comprehension** | **Needs Work** | Hard to tell *which* file/function/capsule/disc you are looking at without clicking through panels; glyph colors are too dark to read semantic roles at a glance. |
| **Layout & UI Precision** | **Needs Fixes** | Slab auto-placement overlaps plates, slab labels sit under buildings, and the `Slabs` inspector clips slab names and filter paths. |

---

## What Works Well in These Captures

1. **Color + Shape Slab Separation:** The magenta circle (`MCP & Agent`), cyan rectangle (`Scene`), blue rectangle (`Render`), and violet octagon (`Shell UI`) make subsystem boundaries unmistakable even in peripheral vision.
2. **Silhouette & Density Signal:** In `MCP & Agent`, large files (`MCPServer.swift`, `AppActions.swift`) read as dense downtown clusters with tall cylinders, while small helper files sit as tiny peripheral clusters.
3. **Decluttered Ray Bundles:** With global call links hidden, the fine rays from the floating capsules down into `MCP & Agent` and the gold rays down to external discs underneath look clean and legible without creating a white fog.
4. **Expanded File List in `Slabs` Panel:** Having the `MCP & Agent` slab highlighted in blue on the right with its 24 claimed files listed gives immediate context alongside the 3D view.

---

## Specific Issues Visible in the Captures

### 1. Slab Labels Buried Under Buildings (3D Scene)
- On the magenta **`MCP & AGENT`** slab, the floor text runs right through the middle of the glyph cluster, so buildings obscure `MCP` and `AGENT`.
- On the cyan **`Scene`** slab, the floor text is partially obscured and collides with adjacent island geometry.
- **Fix:** Anchor custom slab labels along the front outer margin of the plate (matching how `TESTS` sits cleanly outside the cluster on the right).

### 2. Overlapping Plates & Intersecting Geometry
- The cyan `Scene` plate, blue `Render` plate, and adjacent grey auto-islands clip into each other (also clearly visible as stacked rectangles in the bottom-left minimap).
- **Fix:** Run a post-slab repulsion / bounding-circle packing pass whenever slabs are created or resized so islands never intersect.

### 3. Semantic Glyph Colors Are Too Dark to Distinguish
- Even after assigning bright role colors (`#10B981` pure spheres, `#EC4899` handler octahedra, `#EF4444` spiked god objects, `#FDE047` entry cones, `#8B5CF6` UI panels), almost all glyphs render as **near-black charcoal/slate** with only tiny tinted flecks.
- **Fix:** Increase base albedo/saturation (or add a "Semantic / High-Contrast" material mode) so user- and role-assigned colors tint the full glyph body clearly.

### 4. Unlabeled Floating Capsules, Bottom Discs, and Floating Avatars
- **Floating capsules** above the islands (blue, tan, purple, green) have no labels — a user cannot tell what they represent.
- **Bottom package discs** (visible under `TESTS`) have tiny white floor letters clipped/hidden behind the cylinders.
- **People avatars** look fun, but one is floating in mid-air between `App State` and `TESTS` with no name or context.
- **Fix:** Add crisp LOD billboard labels on hover and at mid-zoom for capsules, top files, and bottom discs; keep avatars anchored to island surfaces.

### 5. `Slabs` Inspector Panel UI Clipping (Right Sidebar)
- The color swatch overlaps the first character of each slab title (`Render` → `ender`, `Shell UI` → `hell UI`, `MCP & Agent` → `CP & Agent`).
- Every `under` filter box truncates identically to `native/Sourc...`, hiding the actual distinguishing folder name (`App`, `Analysis`, `Scene`, `Render`, `Shell`, `MCP`).
- **Fix:** Add leading padding between the color swatch and title, and middle- or head-truncate `under` paths (`…/VerbinalCode/MCP`) so the leaf folder is always visible.
