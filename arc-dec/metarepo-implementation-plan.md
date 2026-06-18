# MetaRepo — implementation plan (the "git 3.0 / repo metaverse" layer)

A persistent, annotatable, manipulable **meta-representation** of a repository, organized into
**projects**, that drives and is driven by the 3D CodeWorld via the shape grammar
(`repo-to-3d-shape-grammar.md`), with MCP as the manipulation API.

Opening a repo folder creates a **project**; its representation persists in an app-managed folder; the
board composes from it; agents and the user annotate and reshape it; the changes stick.

## Commitments (locked with the user)

- **Storage location:** the App-managed App Group container (sandbox-clean, invisible, matches the MCP
  sidecar). *Not* a visible folder, *not* in-repo `.verbinal/`.
- **On-disk format:** Codable JSON, gzip (framed zlib) for the bulky derived shards, behind a
  `MetaRepoStore` protocol so a future swap to SQLite never touches the app.
- **First deliverable:** the persistence foundation (done — Batch 1).

## The load-bearing distinction: derived vs authored

- **Derived** = a *cache*, re-computable from source (graph, classification, layout, diagnostics).
  Losing it forces a re-analysis. Stored compactly, no backup.
- **Authored** = *precious*, not re-computable (notes, label/grammar overrides, plate assignments,
  groups, legend). Atomic writes + a `.bak` before each overwrite + recover-from-`.bak` on a corrupt
  read + schema-versioned tolerant decode. This split *is* the robustness model.

## Architecture

```
AppContainer            single source of the App Group id + managed base dir
MetaRepoStore (proto)   listProjects / createOrActivate / delete / load+save shard bytes
  FileMetaRepoStore     JSON files under <container>/Projects/<uuid>/, index.json maps root→id
  Shard                 .snapshot (derived, gz, no bak) | .overlay/.legend/.sprays (authored, bak)
RepoSnapshot            derived representation (files+functions+imports+call/effect edges) + isValid()
ProjectStore (@Main)    project lifecycle + authored-shard load/save + one-time UserDefaults migration
```

On-disk per project:
```
Projects/index.json                  root → ProjectMeta
Projects/<uuid>/ project.json  analysis.json.gz  overlay.json(+.bak)  legend.json(+.bak)  sprays.json(+.bak)
                 (future: classification, layout, plates, notes, overrides)
```

## Batches (each: build + full test + Swift-6 clean + commit; review subagent on IO/security/concurrency)

- [x] **1 — Foundation.** MetaRepo layer; AppModel wires open-folder → project; snapshot persisted +
      warm fast-path reopen (skips parse, refills line-cache by plain read); authored state relocated
      from UserDefaults with one-time migration. (`f7de540`)
- [x] **2 — Notes.** Note/NoteBook (precious `notes` shard) + MCP add/list/update/delete + Selection-panel
      section + `focusedNodeID` canonical-focus bridge. (`3643950`)  *Deferred polish: a dedicated Notes
      tab + a 3D billboard badge on annotated nodes.*
- [x] **3a — Cycle diagnostics.** Iterative-Tarjan SCC over the call graph → function + file cycles; MCP
      `find_cycles`. (`fff203a`)
- [ ] **3b — Diagnostics rendering + rest.** Render cycles in the 3D scene (amber/red EdgePass, reuse the
      highlight path) + persist a `diagnostics` shard; edge-direction classification (inward/lateral/
      outward/cycle); god-object / fan-in flags; the broader feature-extraction vector.
- [ ] **4 — Shape grammar.** +9 procedural meshes; deterministic construct classifier (confidence→opacity);
      grammar table (shape/hue/scale=√(loc·fanIn)/finish); legend integration; MCP set_construct pin;
      PNG harness + known-repo oracle (run on verbinal-code itself).
- [ ] **5 — Multiple plates.** Plate model + partition (by module default) + per-plate treemap + 3D plate
      origin applied at the BoardScene `offsets` seam (extend SIMD2→3D) + cross-plate edge coloring +
      MCP create/assign/move. Selection/highlight/walkers are position-driven → plate-aware for free.
- [ ] **6 — Paradigm + Volatility Galaxy (research tail, gated on validation).** Paradigm fingerprints
      (default neutral) + band-radial plate arrangement.

## Integration seams (verified in the codebase)

- **Layout/positions:** `BoardScene.build(offsets: [String: SIMD2<Float>])` bakes positions into each
  instance's `model` matrix at `BoardScene.swift:66-69`; `AppModel.memberFileOffsets()` already does
  per-member displacement (dx/dz + scatter-about-centroid). Generalize the offset to a 3D plate origin →
  `Renderer.pickAABB()` (the one spatial cache the highlight/selection cages read) follows automatically.
- **Shapes:** `ShapeClass` (6 today: prism/panel/cappedPrism/cylinder/frustum/capsule) meshed via
  `ShapeMesh.*` / `MetalContext.meshes`. Adding the grammar's ~15 is mechanical.
- **Lifecycle:** `load → finishLoading → setRepo → analyze`; authored state loads in `setRepo`, the heavy
  analysis runs off-main in `analyze`, the watcher patches incrementally via `applyRepoChanges`.
- **MCP:** `MCP/VerbinalTools.swift` (tool defs) + `MCP/AppActions.swift` (handlers, path-confined via
  `confinedURL`). New manipulation tools persist through ProjectStore.
