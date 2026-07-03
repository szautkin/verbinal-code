# IDE toolbar — investigation + plan (2026-07-03)

## Investigation — what "the toolbar" is today

- The window is a plain titled `NSWindow` (AppDelegate) with **no NSToolbar** — the titlebar is an
  empty 28px strip holding only the traffic lights and the static title "Verbinal Code".
- The visible "toolbar" is `ContentView.viewToggle`: a **floating SwiftUI HStack overlaid on the 3-D
  scene** (top-right). It mixes two kinds of things:
  - CONTEXTUAL buttons that appear/disappear (layout jumps): `Group (n)` + `Move files` when a
    selection exists; `Move`/`Rotate`(/`Resize` for slabs) when a plate is active; `Scatter` menu or
    `Reset plates` depending on state.
  - FIXED controls: camera-export, a 20-item kitchen-sink **View** menu (tiers, links, 3D, watch,
    people, plates, paradigm, galaxy, bases, skip-dirs, noise, plate shape, background, material,
    lighting), **Lights** popover, **Edit** toggle, the **Files | Functions** segmented picker.
- Separate floating chrome: the "?" help button (top-left), HUD pills (selection count / mode,
  top-center), the MCP activity badge — all overlaid on the scene.
- Consequences: buttons reflow as context changes; chrome collides with the anchored cards (we
  literally added toolbar avoid-rects to the card placement solver); the titlebar wastes space; poor
  discoverability; visually not an IDE.
- Right panel: a 7-tab icon-only segmented picker (Files/Code/Legend/Selection/Bases/Slabs/History)
  in an `HSplitView` — always visible, no inspector toggle.

## Plan

### P1 — A real native unified toolbar (the IDE chassis)
- Attach a genuine `NSToolbar` in AppDelegate: `window.toolbar`, `toolbarStyle = .unified`,
  `window.subtitle = <repo folder name>` (document-style, updates on load — like Xcode's
  project-in-titlebar). Items host small SwiftUI views where convenient (NSHostingView).
- FIXED item set, never reflows; contextual items are ENABLED/DISABLED via toolbar validation backed
  by pure AppModel state (unit-testable):
  - Leading nav: **Back** (camera history = B) · **Frame/Home** (= F).
  - **Files | Functions** segmented view-mode control.
  - **Tool mode** segmented control — Select · Move files · Move · Rotate · Resize — the RTS tool
    palette as ONE fixed control (the modes are already mutually exclusive in AppModel; segments
    disable when inapplicable, e.g. Resize without a slab). Replaces the pop-in toggle buttons.
  - **Arrange** menu item: Group from selection, Scatter/Gather, Onion layout, Reset layout, Reset
    plates — enabled per state.
  - Trailing: **Snapshot** · **Lights** (popover) · **Edit** toggle · **View** menu ·
    **Inspector toggle** (show/hide the right panel — the classic IDE button) · **Help**.
- DELETE the floating `viewToggle` strip + floating help button. Keep the HUD pills + MCP badge
  (genuine in-scene HUD). Shrink the card-placement avoid-rect top strip (chrome no longer overlays
  the scene → cards gain the top of the viewport).

### P1b — Project actions in the toolbar + a real File story
- **Project switcher** as the LEADING toolbar item (VS Code-style): a popup titled with the open
  repo's name → the ProjectStore's recent projects (it already tracks them — the MCP `open_project`
  uses the same list) + "Open Folder…". One click to hop repos.
- Menu bar grows to full IDE shape (`buildMenu`):
  - **File**: Open Folder… (⌘O) · **Open Recent ▸** (from ProjectStore, with Clear Menu) · **Close
    Repository** (⌘W closes the repo back to the empty state, not the window) · Save (⌘S) ·
    **Save As…** (⇧⌘S, the editor buffer via NSSavePanel) · Export Board Image… (⇧⌘E) ·
    Re-analyze (⌘R).
  - **View**: mirrors the toolbar's View menu (Layout/Overlays/Appearance/Data submenus below).
  - **Navigate**: Back (B) · Frame Selection (F) · Home · Reveal in CodeWorld (from the Files tab).
  - **Window**: the standard AppKit window menu (currently MISSING — no Minimize/Zoom items).
  - **Help**: the controls sheet (what the "?" popover shows today).

### P2 — Structure the View menu like an IDE
Submenus instead of one flat list: **Layout** (Islands, Plates, Galaxy, Default plate shape, Skip
directories), **Overlays** (Tiers, Links + declutter, Paradigm hue, Little developers), **Appearance**
(Background, Material, Lighting), **Data** (Watch repo, Lock/generated files display). Every existing
action stays reachable; MCP tools untouched.

### P3 — Parity + polish
- Menu-bar equivalents for every toolbar action (HIG), with key equivalents shown (B, F, ⇧⌘E…).
- Inspector visibility persisted (@Persisted).
- Tests: pure toolbar-state helpers (`canGroup`, `toolMode`, enablement per state) + launch smoke +
  eyeball screenshot.

Risks: NSToolbar on a hand-made NSWindow is standard plumbing; Metal content stays below the titlebar
(no fullSizeContentView) so no under-toolbar compositing surprises. The tool-mode segmented control
changes no semantics — AppModel already enforces mode exclusivity.
