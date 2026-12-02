# Verbinal Code — MCP tools QA test plan

> **This is the COVERAGE plan** (every tool once, sane result, restore). For the **robustness** pass —
> latency budgets, an adversarial input matrix, a liveness-cross-checked hang protocol, concurrency, and
> full-state restoration — see [`mcp-tools-hard-test-plan.md`](mcp-tools-hard-test-plan.md) +
> [`run_mcp_hard.py`](run_mcp_hard.py). The 2026-06-25 "hang report" resolution is in
> [`FINDINGS-2026-06-25.md`](FINDINGS-2026-06-25.md).

Exercise **every MCP tool** against **any repository**, confirming each returns a sane result with no error, light semantic checks pass, and every mutation is restored. Repo-agnostic: all inputs are *derived from the repo under test* (first file, first base, first commit, …), so the plan runs unchanged on any checkout.

- **Surface under test:** **99 always-on tools + 2 edit-gated** (`apply_edit`, `save_file`, always listed since 2026-12-01; they wait for the person unless allowed — see below; formerly gated by an environment variable) = **101 total**. Authoritative list in [§Appendix A](#appendix-a--full-tool-checklist).
- **Automation:** [`run_mcp_tools.py`](run_mcp_tools.py) implements the automatable phases; this doc is the spec + the manual/guided checklist.
- **Owner/date:** fill on each run (see [§Results template](#results-template)).

---

## 0. Prerequisites

1. **A build that has the current tools.** The MCP catalog is compiled in, so test the *freshly-built* binary, not a stale one. Either:
   - SwiftPM build: `swift build --package-path native` → `native/.build/debug/VerbinalCode`, or
   - the Xcode app build (rebuild + relaunch so the running instance has the latest tools).
   - ⚠️ A previously-running instance may pre-date new tools (e.g. `set_bases`, `focus_base`) — `tools/list` count in Phase 1 catches this.
2. **A git repository to test against.** Any repo. Either already open in the app, or pass its path to `load_repo` (Phase 12) / the harness `--repo` flag.
3. **(Optional) editing:** to test `apply_edit`/`save_file` unattended, run the dev binary with `VERBINAL_MCP_AUTOAPPROVE=1` (changes then apply without asking; the session log says so). `VERBINAL_MCP_ALLOW_EDIT` no longer exists. The plan edits only a dedicated throwaway file it creates and deletes.

---

## 1. Connect & framing

The app hosts the MCP server; a `VerbinalCode mcp` subprocess **bridges stdio↔the running app's unix socket** (discovered via the App-Group sidecar). It speaks **newline-delimited JSON-RPC** (ndjson) on stdin/stdout.

```bash
BIN="…/VerbinalCode"          # the freshly-built binary (see Prereqs)
# One-shot probe (handshake + a read-only call). For many calls, keep one bridge process open (the harness does).
{ printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"qa","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  ; sleep 3 ; } | "$BIN" mcp
```

**Framing rules:** ndjson on the bridge's stdin (one JSON object per line, **no** `Content-Length` headers); responses come back ndjson on stdout; keep stdin open long enough for the socket round-trip (the harness blocks on the matching response id). Most tool results are a `content[]` array with a `text` block (JSON or prose); `capture_scene` returns an `image` block (+ a text note).

**Reading a result:** for a `tools/call`, the JSON payload is `result.content[0].text` (parse as JSON where the tool returns JSON; otherwise it's a status string).

---

## 2. Methodology

- **Derive inputs from the repo** (don't hardcode): `FILE = list_files[0]`, `FUNC = find_nodes(kind:function)[0].id`, `DIR = find_nodes(kind:folder)[0].path`, `PKG = find_nodes(kind:module)[0].id`, `BASE = list_bases[0].id`, `COMMIT = list_commits[0].sha`, `CATEGORY = "file"`.
- **Per tool, assert:** (a) no JSON-RPC `error`; (b) `result` is present and shaped as expected (the "Expect" column); (c) for read tools, a non-empty/typed payload; (d) for mutating tools, the follow-up read reflects the change.
- **Mutations are restored** at the end of each phase (see the "Undo" column + [§Cleanup](#9-cleanup--restore-matrix)). Capture the **initial state** first (`get_current_view`) so toggles return to baseline.
- **Idempotency/determinism spot-checks:** `cluster_into_bases`/`list_bases` twice → identical; `get_structure` twice → identical.
- **Pass/Fail/Skip** recorded per tool (Skip = not applicable, e.g. a single-commit repo for history, or edit tools when ungated).

---

## 3. Phase 1 — Connect & sanity (read-only)

| # | Tool | Invocation | Expect |
|---|---|---|---|
| 1 | *(handshake)* | `initialize` → `notifications/initialized` | `serverInfo.name == "verbinal-code"` |
| 2 | *(catalog)* | `tools/list` | **≥ 99** tools (101 if edit-gated); every Appendix-A name present |
| 3 | `describe_app` | `{}` | prose tour mentioning Structure / Bases / Layout / Legend categories |
| 4 | `get_current_view` | `{}` | `repo` path, `viewMode`, `tab`, `camera{azimuthDeg,elevationDeg,distance}`, `people`, `watching` → **record as baseline** |
| 5 | `get_repo_summary` | `{}` | `{files, functions, packages}` all ≥ 0 |

**Gate:** if a repo isn't open, run `load_repo` (Phase 12) first, or pass `--repo <path>` to the harness.

---

## 4. Phase 2 — Query & structure (read-only)

| Tool | Invocation | Expect |
|---|---|---|
| `list_files` | `{limit:5}` | array of repo-relative paths → set `FILE = [0]` |
| `list_functions` | `{file: FILE}` | functions for FILE (or a file→count map with no arg) |
| `read_file` | `{path: FILE}` | source text (≤ ~400 KB) |
| `get_structure` | `{depth:3}` | nested folders→files→functions tree |
| `get_node` | `{id: "file:"+FILE}` | node kind/name/loc + child ids + in/out edges |
| `find_nodes` | `{kind:"function", limit:5}` | matches + total → set `FUNC = matches[0].id`; repeat `{kind:"folder"}`→`DIR`, `{kind:"module"}`→`PKG` |
| `get_dependencies` | `{id: FUNC, direction:"both"}` | imports/calls/external edges touching FUNC |
| `classify_node` | `{node: FUNC}` | recovered construct + confidence + shape |
| `list_paradigms` | `{}` | per-module paradigm list |
| `list_files`/`get_structure` **twice** | — | identical output (determinism) |

---

## 5. Phase 3 — Selection, navigation, info (mutating → restore)

| Tool | Invocation | Expect / Undo |
|---|---|---|
| `select_file` | `{path: FILE}` | "selected" / glow |
| `select_function` | `{id: FUNC}` | selects + switches to Code tab |
| `select_node` | `{id: "file:"+FILE}` | spotlights by NodeID |
| `select_nodes` | `{ids: [FUNC, "file:"+FILE]}` | multi-select |
| `deselect_node` | `{id: FUNC}` | one removed from the set |
| `clear_selection` | `{}` | selection empty |
| `open_file` | `{path: FILE}` | Code tab on FILE |
| `set_view_mode` | `{mode:"file"}` then `{mode:"function"}` | granularity flips → **restore to baseline `viewMode`** |
| `set_panel_tab` | `{tab:"bases"}` … cycle `files/code/legend/selection/bases/history` | tab switches → **restore baseline `tab`** |
| `show_info` | `{text:"QA run"}` | banner shown |
| `hide_info` | `{}` | banner hidden |

---

## 6. Phase 4 — Camera (mutating → reset)

| Tool | Invocation | Expect |
|---|---|---|
| `camera_orbit` | `{azimuth:30, elevation:10}` | pose changes (re-check via `get_current_view`) |
| `camera_pan` | `{dx:0.1, dy:0.1}` | target shifts |
| `camera_zoom` | `{delta:10}` | distance changes |
| `camera_set_projection` | `{orthographic:true}` then `false` | projection flips |
| `camera_frame` | `{id:"file:"+FILE}` | centers on FILE |
| `camera_reset` | `{}` | **back to home framing (the reset/undo)** |

---

## 7. Phase 5 — Layout, appearance & input modes (persisted → restore)

Record baseline from Phase 1; restore at end (see Cleanup).

| Tool | Invocation | Expect |
|---|---|---|
| `set_view_3d` | `{on:false}` then `{on:true}` | top-down ↔ 3D |
| `set_people` | `{on:true}` / `{on:false}` | minifigs toggle |
| `set_paradigm_hue` | `{on:true}` / `{on:false}` | tint by paradigm |
| `set_noise_display` | `{mode:"hidden"}`→`{mode:"shrunk"}`→`{mode:"real"}` | low-signal sizing |
| `set_background` | each of studio/light/dark/neutral | backdrop changes |
| `set_material` | matte/satin/glossy | finish changes |
| `set_lighting` | headlight/studio/flat | key light changes |
| `set_light_param` | `{param:"glow", value:0.9}` (+ key/ambient/azimuth/elevation) | value applies |
| `reset_lights` | `{}` | **lights back to defaults** |
| `set_plates` | `{on:true}` | per-module plates |
| `set_plate_shape` | `{shape:"circle", module: DIR}` then `{shape:"octagon", all:true}` | per-plate then all-plates (overrides cleared) |
| `move_plate` | `{module: DIR, dx:3, dz:-2, dy:1}` | plate nudged |
| `rotate_plate` | `{module: DIR, degrees:30, pitch_degrees:10}` | plate tumbled |
| `focus_plate` | `{module: DIR}` | plate pops + camera centers |
| `reset_plates` | `{}` | **moves/spins cleared** |
| `set_galaxy` | `{on:true}` then `{on:false}` | volatility rings (wins over plates) |
| `set_move_mode` / `set_rotate_mode` / `set_edit_mode` | `{on:true}` each then `{on:false}` | board input modes toggle (mutually exclusive move/rotate) |
| `set_link_visibility` | `{kind:"calls", on:false}` … each of imports/calls/external/base/all; then `on:true` | per-kind declutter |
| `set_tier_visibility` | `{tier:"underground", on:false}` … sky/surface/underground; then `on:true` | tier hide/show |
| `set_plates` | `{on:false}` | **plates off (restore)** |
| `set_watch` | read baseline; `{on:!baseline}` then restore | watcher on/off |
| `reanalyze` | `{}` | re-extraction; summary unchanged on a static repo |

---

## 8. Phase 6 — Bases / archipelago (persisted → restore)

| Tool | Invocation | Expect |
|---|---|---|
| `set_bases` | `{on:true}` | archipelago on |
| `list_bases` | `{}` | bases (id/name/files/loc/hub) + links → set `BASE = [0].id`; **run twice → identical (determinism)** |
| `cluster_into_bases` | `{}` | materializes "Base: …" groups; idempotent (re-run → same count) |
| `focus_base` | `{base: BASE}` | island framed + files selected |
| `set_base_collapsed` | `{base: BASE, collapsed:true}` then `false` | LOD slab ↔ expanded |
| `collapse_all_bases` | `{on:true}` then `{on:false}` | all islands collapse/expand |
| `set_dir_excluded` | `{dir: DIR, excluded:true}` | DIR drops from `list_bases`/`get_structure` |
| `list_skipped` | `{}` | DIR present |
| `set_dir_excluded` | `{dir: DIR, excluded:false}` | **un-skip (restore)** |
| `set_bases` | `{on:false}` | **archipelago off (restore)** |

---

## 9. Phase 7 — Groups (mutating → delete)

| Tool | Invocation | Expect / Undo |
|---|---|---|
| `create_group` | `{name:"QA", under: DIR}` | group id → `GID` |
| `list_groups` | `{}` | GID listed with member count |
| `select_group` | `{id: GID}` | members glow |
| `create_group_from_selection` | (after a `select_nodes`) `{name:"QA2"}` | group id → `GID2` |
| `add_to_group` | `{id: GID, ids:[FUNC]}` | member added |
| `remove_from_group` | `{id: GID, ids:[FUNC]}` | member removed |
| `rename_group` | `{id: GID, name:"QA-renamed"}` | renamed |
| `move_group` | `{id: GID, dx:5, dz:5}` | offset applied |
| `scatter_group` | `{id: GID, amount:0.5}` | spread applied |
| `apply_onion_layout` | `{spacing:6}` | all groups → rings |
| `reset_layout` | `{}` | offsets cleared |
| `delete_group` | `{id: GID}`, `{id: GID2}` | **groups deleted (cleanup)**; also delete any "Base: …" from Phase 6 |

---

## 10. Phase 8 — Legend & grammar (persisted → reset)

| Tool | Invocation | Expect |
|---|---|---|
| `promote_directory` | `{dir: DIR, promoted:true}` then `false` | dir platform on/off |
| `set_category_style` | `{category:"file", shape:"sphere", colorHex:"#88aaff"}` | category restyled |
| `set_category_color` | `{category:"file", on:false}` then `true` | colour override off/on |
| `clear_category_style` | `{category:"file"}` | inherits default |
| `set_instance_override` | `{id:"file:"+FILE, shape:"cylinder"}` | one element restyled |
| `clear_override` | `{id:"file:"+FILE}` | override dropped |
| `set_function_type_style` | `{type:"pure", colorHex:"#33cc88"}` | function-kind restyle |
| `set_construct` | `{node: FUNC, construct:"service"}` | pins construct/shape |
| `reset_legend` | `{}` | **legend back to defaults (restore)** |

---

## 11. Phase 9–11 — Notes, spray, history, diagnostics

**Notes (mutating → delete):**
| Tool | Invocation | Expect |
|---|---|---|
| `add_note` | `{target:"file:"+FILE, body:"QA note"}` | note id → `NID` |
| `list_notes` | `{target:"file:"+FILE}` | NID present |
| `update_note` | `{id: NID, body:"QA note 2"}` | body updated |
| `delete_note` | `{id: NID}` | **deleted (cleanup)** |

**Spray (mutating → clear):**
| `set_spray` | `{path: FILE, text:"QA", color:1}` | tag painted (`color` = palette index 0–6, **not** a hex string) |
| `clear_spray` | `{path: FILE}` | **cleared (cleanup)** |

**History (mutating → return_to_live).** *Skip the time-travel rows on a 0/1-commit repo.*
| `list_commits` | `{limit:5}` | commits → `COMMIT = [0].sha` |
| `get_commit` | `{sha: COMMIT}` | metadata + changed files |
| `highlight_commit` | `{sha: COMMIT}` | History tab + amber outlines |
| `clear_commit_highlight` | `{}` | outlines cleared |
| `view_repo_at_commit` | `{sha: COMMIT}` | board reconstructed at COMMIT |
| `return_to_live` | `{}` | **back to working tree (restore)** |

**Diagnostics:**
| `find_cycles` | `{}` | cycle list (possibly empty) |
| `highlight_cycles` | `{on:true}` then `{on:false}` | magenta overlay on/off |

---

## 12. Phase 12 — Projects & repo loading (careful)

| Tool | Invocation | Expect |
|---|---|---|
| `list_projects` | `{}` | projects; mark which is current |
| `get_current_project` | `{}` | current project id/name/root → `ROOT` |
| `open_project` | `{id: <current id>}` | re-opens the SAME project (no-op-ish) |
| `load_repo` | `{path: ROOT}` | **reloads the same repo** (re-analyze; safe). Test a *different* path only if you have a second repo + intend to switch. |

> `load_repo`/`open_project` change global state — testing with the **current** repo's root makes them safe re-loads. Switching to a different repo is a deliberate, separate test.

---

## 13. Phase 13 — Capture

| `capture_scene` | `{width:1280, height:800}` | inline `image` block (base64 PNG) + text note. With `{path:"qa_capture.png"}` → also saved **inside the repo** (delete after). |

---

## 14. Phase 14 — Edit (gated; opt-in)

Always listed; unattended runs use `VERBINAL_MCP_AUTOAPPROVE=1` (dev binary). Only on a **throwaway** file.

1. Create `qa_scratch.txt` in the repo (outside MCP, or via `apply_edit` on a new path).
2. `apply_edit` `{path:"qa_scratch.txt", content:"hello\n"}` → file written; `read_file` confirms.
3. `save_file` `{}` → saves the open editor doc (open `qa_scratch.txt` first via `open_file`).
4. **Cleanup:** delete `qa_scratch.txt`.

> If ungated, mark both **Skip** (expected — they're absent from `tools/list`).

---

## 15. End-to-end — "explain the architecture" workflow

A single ordered run proving the tools compose (the real agent target):

```
load_repo(ROOT) → get_repo_summary → set_bases(on) → cluster_into_bases
→ list_bases (note the hub) → set_link_visibility(base,on) → collapse_all_bases(on)
→ camera_frame(whole) → capture_scene → focus_base(hub) → set_base_collapsed(hub,false)
→ show_info("Store is the hub every feature depends on")
→ (cleanup) set_bases(off), delete "Base:" groups, hide_info, reset_layout
```
**Pass:** every step returns without error; the capture shows the archipelago; the hub base is flagged.

---

## 9. Cleanup / restore matrix

Run at the end (the harness does this in a `finally`):

| State touched | Restore |
|---|---|
| Selection | `clear_selection` |
| View mode / tab / 3D / people / watch | set back to Phase-1 baseline |
| Plates / galaxy / bases | `set_plates off`, `set_galaxy off`, `set_bases off` |
| Plate moves/spins/shapes | `reset_plates`; `set_plate_shape octagon all:true` |
| Group offsets / groups | `reset_layout`; `delete_group` each created + each "Base: …" |
| Legend | `reset_legend` |
| Lights | `reset_lights` |
| Links / tiers | `set_link_visibility all on`; `set_tier_visibility <each> on` |
| Skipped dirs | `set_dir_excluded <dir> false` for each in `list_skipped` |
| Notes / spray | `delete_note`; `clear_spray` |
| Time-travel | `return_to_live` |
| Info banner / modes | `hide_info`; `set_move_mode/rotate/edit off` |
| Capture PNG / scratch | delete `qa_capture.png`, `qa_scratch.txt` |

---

## Pass/fail criteria

- **PASS:** no JSON-RPC error; `result` shaped per the Expect column; mutation verified by a follow-up read; state restored.
- **FAIL:** error returned, missing/ill-shaped result, or a mutation that didn't take / couldn't be undone.
- **SKIP (expected):** not applicable to this repo (e.g. history on a single-commit repo; edit tools when ungated; `set_construct` on a repo with no classifiable functions).
- **Run is GREEN** when every tool is PASS or an explained SKIP, the determinism spot-checks match, and the final `get_current_view` equals the recorded baseline.

## Results template

```
Repo: <path>        Build: <commit/sha>        Date: <…>        Edit-gated: y/n
tools/list count: <N>  (expected ≥ 99, or 101 with edit)
Phase 1  ▢ pass   notes:
Phase 2  ▢ pass   notes:
…
Failures: <tool: symptom>
Skips:    <tool: reason>
Baseline restored: ▢ yes
```

---

## Appendix A — full tool checklist

Tick each as PASS / FAIL / SKIP. **Always-on (99):**

`describe_app` ▢ · `get_current_view` ▢ · `get_repo_summary` ▢ · `list_files` ▢ · `list_functions` ▢ · `read_file` ▢ · `get_structure` ▢ · `get_node` ▢ · `find_nodes` ▢ · `get_dependencies` ▢ · `select_node` ▢ · `camera_orbit` ▢ · `camera_pan` ▢ · `camera_zoom` ▢ · `camera_reset` ▢ · `camera_set_projection` ▢ · `camera_frame` ▢ · `select_function` ▢ · `select_file` ▢ · `clear_selection` ▢ · `deselect_node` ▢ · `select_nodes` ▢ · `open_file` ▢ · `set_view_mode` ▢ · `set_panel_tab` ▢ · `show_info` ▢ · `hide_info` ▢ · `set_link_visibility` ▢ · `set_tier_visibility` ▢ · `set_move_mode` ▢ · `set_rotate_mode` ▢ · `set_edit_mode` ▢ · `set_watch` ▢ · `set_people` ▢ · `set_plates` ▢ · `set_galaxy` ▢ · `set_noise_display` ▢ · `set_background` ▢ · `set_material` ▢ · `set_lighting` ▢ · `set_light_param` ▢ · `reset_lights` ▢ · `set_plate_shape` ▢ · `move_plate` ▢ · `reset_plates` ▢ · `reanalyze` ▢ · `rotate_plate` ▢ · `focus_plate` ▢ · `load_repo` ▢ · `set_view_3d` ▢ · `capture_scene` ▢ · `promote_directory` ▢ · `set_category_style` ▢ · `clear_category_style` ▢ · `set_category_color` ▢ · `set_instance_override` ▢ · `set_function_type_style` ▢ · `clear_override` ▢ · `reset_legend` ▢ · `create_group` ▢ · `create_group_from_selection` ▢ · `list_groups` ▢ · `select_group` ▢ · `move_group` ▢ · `apply_onion_layout` ▢ · `reset_layout` ▢ · `scatter_group` ▢ · `add_to_group` ▢ · `remove_from_group` ▢ · `rename_group` ▢ · `delete_group` ▢ · `list_bases` ▢ · `cluster_into_bases` ▢ · `set_bases` ▢ · `set_base_collapsed` ▢ · `collapse_all_bases` ▢ · `set_dir_excluded` ▢ · `list_skipped` ▢ · `focus_base` ▢ · `list_commits` ▢ · `get_commit` ▢ · `highlight_commit` ▢ · `clear_commit_highlight` ▢ · `view_repo_at_commit` ▢ · `return_to_live` ▢ · `set_spray` ▢ · `clear_spray` ▢ · `add_note` ▢ · `list_notes` ▢ · `update_note` ▢ · `delete_note` ▢ · `find_cycles` ▢ · `highlight_cycles` ▢ · `classify_node` ▢ · `set_construct` ▢ · `list_paradigms` ▢ · `set_paradigm_hue` ▢ · `list_projects` ▢ · `get_current_project` ▢ · `open_project` ▢

**Edit (2, always listed; "Edit code" asks the person by default):** `apply_edit` ▢ · `save_file` ▢
