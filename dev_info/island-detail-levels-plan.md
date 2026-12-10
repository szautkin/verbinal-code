# Per-island detail: Functions · Files · Slab — plan (2026-12-10)

**Status: PLAN — waiting for the user's decisions (section 6). Nothing implemented.**

## 1. What was asked

- "let's set default view Files, not functions, will it be faster?"
- "can we set individually per slab if we need to see it in functions view or file view? or even just no files and one
  thick slab with labels... plan this first..."

## 2. What we measured (before planning)

Files and Functions are the same cost today: both views hold **the same number of instances**.

| Repo (Detailed, whole board) | Functions | Files | Files on the board |
|---|---|---|---|
| verbinal-code | 6,825 | 6,825 | ~780 |
| Chromium, 6,000-file cap | 9,293 | 9,293 | 6,000 |
| Chromium, Show all, chrome dissected | 104,551 | 104,551 | 88,783 |

Why: in Files view a file is a box **striped by its functions**, and every stripe is its own instance
(`BoardScene.emitFileStripes`). So Files costs one instance per function, the same as Functions. Islands that haven't
been read yet (a federation) draw plain file boxes in both views.

What would be cheaper:
- **Plain file boxes** (one instance per file): about 8× fewer instances on verbinal-code and 1.5× fewer on Chromium at
  the 6,000-file cap.
- **A slab** (no buildings): a handful of instances per island.

So making Files the default would not, by itself, make the board faster. The speed comes from steps 3 and 5 below.

## 3. The proposal: one detail level per island, plus a board-wide default

Each island gets a **detail level**. An island with no level of its own follows the board's default, which is today's
Files | Functions switch in the toolbar.

| Level | What you see | Instances |
|---|---|---|
| **Functions** | Each function is its own glyph (today's Functions view) | one per function |
| **Files** | Each file is one building. Up close it is striped by its functions; from afar it is one plain box. | one per function up close, one per file from afar |
| **Slab** | No buildings: the island as one thick slab, with its name and its biggest folders' names on top | a few per island |

Why the Files level has no separate "plain files" option: the plain box is the far half of Files. The GPU already picks
each building's mesh by its size on screen, so the same mechanism can pick stripes or the plain box. That gives the speed
without a fourth choice (Hick's law: fewer, clearer options).

### Where it is set (Norman: put the control by what it changes; NN/g #6: recognition rather than recall)
- **Island card:** a three-segment control (Functions · Files · Slab) next to Focus / Dissect / Explode.
- **Island context menu:** "Show as ▸ Functions / Files / Slab", plus "Follow the board default".
- **Slabs panel:**
  - Each island row shows a small level badge when it differs from the default.
  - A multi-selection can set the level for many islands at once.
- **Toolbar Files | Functions:** this becomes the board default and its tooltip says so. Islands with their own level
  keep it, and a short note says how many do (NN/g #1: visibility of system status).
- **MCP:**
  - New `set_island_detail(islands, level | "default")`.
  - `list_islands` and `get_current_view` report each island's level.
  - `set_view_mode` stays the default switch.

### Saved where
- Per-island levels go in the repo overlay as `islandDetail: [islandKey: level]`, alongside `plateShapes`,
  `baseColors` and `hiddenIslands`.
  - Written only when at least one island has a level, so existing layout files stay byte-identical.
  - They travel with "Store layout in repo".
- The board default is an app setting, saved between launches. Today `viewMode` resets to Functions at every launch.

## 4. Rules (they hold at every level)

1. **The topology does not move.**
   - A level changes what stands on an island, never where the island or its files are: same plate rect, same file
     cells. The Slab level keeps the plate's footprint exactly.
   - A test asserts plate rects and file offsets are identical across all three levels.
   - Changing the *default* to Files does change the pinned fingerprint, because pick boxes become files instead of
     functions. That is a deliberate re-pin, stated in its commit (see topology-set-in-stone).
2. **Detail only on the stage, in Optimized** (the user, 2026-12-09):
   - Optimized's simplified world stays as it is. In Optimized, an island's level applies when it is the stage.
   - This keeps "never one detailed island among simplified ones".
   - In Detailed, levels apply everywhere.
3. **The stage shows detail.**
   - A Slab island, when dissected, opens at Files: a stage with nothing on it has nothing to dissect.
   - Stepping out returns it to Slab.
4. **Same verbs everywhere.** A Slab island still focuses, dissects, explodes, moves and takes dropped files. Its card,
   rules and links work as before; links anchor to the slab.

## 5. Phases

- **P1, model + save + MCP**
  - `IslandDetail` enum; effective level = the island's own level, else the board default.
  - The build request carries the per-island levels; `BoardScene` emits each island at its level.
  - Overlay field and MCP tools.
  - Tests:
    - a mixed build (three islands, three levels);
    - topology identical across levels;
    - the overlay is byte-identical when unused.
- **P2, the Slab look**
  - A thick slab on the island's own footprint (height by lines of code, capped) with its name.
  - Its biggest folders are named on top, as district labels, clickable to focus.
  - Snapshot test plus a live capture on Chromium.
- **P3, the UI**
  - The card's segmented control, the context menu, the Slabs panel badge and multi-select.
  - The toolbar becomes the default, with a tooltip and a note.
  - Accessibility labels.
- **P4, Files: stripes near, plain box far**
  - The cull picks stripes or the box by the file's size on screen, as it picks the detailed or plain mesh now.
  - Measure on Chromium in both modes: resident, drawn, GPU before and after.
- **P5, default = Files** (the user's request)
  - Save the default between launches.
  - Re-pin the topology fingerprint deliberately.
  - Update the tests that assume Functions.
- **P6, verify like the user**
  - Show all on Chromium, both modes, with mixed levels.
  - The brutal pass (explode / move / pan / zoom / step out), and look at the captures.

Each phase is one commit, locally and green.

## 6. Decisions for the user

1. **Optimized:** apply the per-island level only on the stage (keeps your "no detailed island among simplified ones"
   rule; **recommended**), or everywhere?
2. **Dissecting a Slab island:** open it at Files (**recommended**) or at Functions?
3. **Files level:** stripes near and a plain box far, automatically (**recommended**), or a separate "Plain files"
   choice?
4. **Slab thickness:** taller for more code, capped (**recommended**: it reads as size at a glance), or all the same?
5. **Default = Files:** go ahead (it re-pins the topology fingerprint once, on purpose)?
