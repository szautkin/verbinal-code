# File marking UX — review + plan (2026-07-02)

Scope: FILES only (functions keep the Edit-mode editor). Marking = spray, color, shape, and what
selecting a file offers. Requested: review first, then execute on sign-off.

## Review — what exists today, and where it breaks

| Capability | Today | Verdict |
|---|---|---|
| **Spray** (initials decal, 7 colors) | `SpraySection` on the file hover card (`ScreenCard`); live-debounced; decal on the box top face | ✅ works, but reachable ONLY via the hover-dwell card; no bulk spray for a selection; **persisted app-side only** (`sprays` shard — NOT in `.verbinal-code/overlay.json`, unlike slabs/pins) |
| **File color** | `legend.instanceOverrides[path].color` via **Edit mode** → click → `ShapeEditPopover` | ⚠️ works but hidden behind a mode toggle; not on the file card; no bulk "color selected files"; persisted in the legend shard (app-side only) |
| **File shape** | `PrimitiveStyle.shape` exists, the Edit popover OFFERS a Shape picker for files… | ❌ **silently dead**: `BoardScene` hard-emits `.prism` for every file (`fileBox`, `emitFileStripes`, the empty-file slab). Functions honor shape (line ~306); files never do. |
| **On select** | Cyan Fresnel rim + Selection tab row (name/path/island badge, Move to/Group) | ⚠️ no marking action is reachable from selection — you must hover-dwell (card) or enter Edit mode |

The four surfaces don't compose: spray lives on the card, color/shape in Edit mode, bulk actions in
the Selection tab — three different doors for one intent ("mark this file").

## Plan

### P1 — One marking surface: the file card, pinned on select
- **Click a file → its card PINS** (like islands do; `pinnedFile` beside `pinnedPlate`). Click empty /
  Esc unpins. Double-click still opens code; ⇧-click adds silently (no card). Hover keeps the dwell
  card as today. → marking is one click away, no dwell, no Edit mode.
- **ScreenCard gains a MARK section** (above SPRAY): a color swatch row (spray palette + a custom
  `ColorPicker`) writing `instanceOverrides[path].color`, and a compact SHAPE row (Box · Cylinder ·
  Capsule · Cone · Pyramid · Shard + Default) writing `.shape`. Clear buttons per row.
- **Selection tab bulk "Mark" menu** (files in selection): spray color+initials-from-filename, set
  color, clear marks — one command over N files.

### P2 — File shapes actually render
- `BoardScene`: resolve(.file).shape ≠ nil/prism → emit `shapeInstance` of that class (height ∝ LOC,
  solid file color — stripes only exist on the prism) in BOTH view modes; nil/prism keeps today's
  striped box. Pick AABBs from the shape instance.
- Tests: shape override changes the emitted class; determinism golden unaffected; picks still resolve.

### P3 — Marks are shareable (the `.verbinal-code` story)
- Sprays + the legend's FILE instance overrides join the committable repo metadata: extend
  `RepoOverlayStore` to a per-shard folder (`overlay.json` + `marks.json` = sprays + file overrides),
  same rules (deterministic bytes, repo-wins on load, dual-write, echo guard). Team-mates pull your
  sprays/colors/shapes with the layout.

### P4 (optional) — Findability
- A "Marked files" strip in the Selection tab (or Legend tab): all sprayed/colored/shaped files,
  click to jump. Cheap once P1 lands.

Recommended cut: **P1 + P2 + P3** (P2 fixes a silent lie in the UI; P1 is the UX ask; P3 keeps the
new repo-metadata story honest). P4 on demand.
