# Hierarchical C4 Architecture & Visual Masterpiece Plan

## Problem Statement (Live Visual Audit of `blogpost-v3`)
1. **Flat 1-level graph with no visual architecture boundaries:** Parts floated in empty gray fog with no containers separating Frontend (React), Backend (ASP.NET Core), and Data/Security (EF Core & Crypto).
2. **Wire-pill clutter drowning out the architecture:** 11 bright colored wire capsules floated over 3D silhouettes, hiding components and making the board read as label soup instead of clean architecture.
3. **Generic 6-shape vocabulary hid real engineering concepts:** Needed first-class `route` (React URL routes), `middleware` (ASP.NET Core pipeline stages), `endpoint` (HTTP API endpoints), and `client_state` (frontend auth/API context).
4. **Incremental additions escaped the screen viewport:** Adding part #4 placed it below the bottom edge while the camera stayed frozen zoomed in on parts 1–3.

## Design Pillars
1. **First-Class Containers (`BlueprintContainer` + `node.container`):**
   - `BlueprintGraph.containers`: ordered architectural districts (`Frontend`, `Backend`, `Data`) with `name`, `subtitle`, `color`, `elevation`, `order`, `collapsed`.
   - **C4 Level 1 (Overview / Collapsed):** Each container renders as a bold 3D architectural monolith with its title, stack subtitle, part count, and clean aggregated inter-container boundary arrows (`HTTPS / JSON`, `EF Core / SQL`).
   - **C4 Level 2 (Detailed / Expanded):** Each container renders as a tinted 3D architectural platform floor with crisp perimeter trim and a bold District Header badge (click to collapse/expand), with its internal parts seated cleanly on its terrace (`y = container.elevation + 0.5`).
   - **C4 Level 3 (Contracts):** Clicking any part opens its full Design-by-Contract `BlueprintCard` and PSL spec.
2. **Quiet Overview Wires:**
   - Wire labels (`bpwire:*`) stay hidden in default overview so containers and components own the canvas; hovering/selecting any part reveals its attached wire labels immediately, while Level-1 container boundary arrows (`bpcontainerwire:*`) remain cleanly labeled.
3. **Web Full-Stack Shape Pack (`ShapeCatalog.webFullStackPack`):**
   - Keeps the 6 universal core roles in `ShapeCatalog.builtIn` untouched, and provides a 1-click / 1-MCP-call `web_fullstack` pack registering `route`, `middleware`, `endpoint`, and `client_state` into `.verbinal-code/shapes/`.
4. **Always-In-Viewport Framing Invariant:**
   - Every blueprint mutation (add part, add container, expand/collapse, move) checks whether any corner of `shownBox()` falls outside `blueprintFramingRect` and smoothly eases the camera so the full architecture stays 100% inside the viewport.
