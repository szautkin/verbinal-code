# glaciarius-client — concrete base decomposition + live MCP demo

Companion to [`isolated-octagonal-bases-plan.md`](isolated-octagonal-bases-plan.md). Applies the "isolated octagonal bases" design to the repo currently open in the running app (`/Users/szautkin/projects/glaciarius-client`). All NodeIDs/paths/LOC below are **verified against the live board** (PID 17003) via MCP `find_nodes`/`get_dependencies`, 2026-06-24.

---

## 1. The repo at a glance (live + review)

- **Product:** "Icetra" — figure-skating training/assessment SPA. Standalone client; backends are sibling repos (`glaciarius` :3001, `glaciarius-assessment` :3002).
- **Stack:** React 18.2 · TypeScript 5.2 (strict) · **Redux Toolkit + redux-saga + redux-persist** · react-router 6 · MUI v7 (1,139 import sites) · raw `fetch()` in sagas (105 sites) + two `services/*` clients · Vite 7. **No path aliases — all relative imports** (import depth encodes layer distance). 33 barrels, only 2 top-level (`store/index.ts`, `i18n/index.ts`).
- **Size (src):** 511 `.ts/.tsx`, ~133.8k LOC. **On the board:** 855 files / 5,364 functions / 853 packages (includes `tests/`, `scripts/`, config).
- **Live view at inspection:** repo open, `viewMode=function`, people on, watching on; selection `src/services/proxyApi.transforms.ts#fromProxyAssessment`; camera az 107° / el 24.7° / dist 64.9. Two ad-hoc groups present ("Group 1" 42 members, "Group 2" 1) — **clear these before the demo** (`delete_group` or `reset_layout`).
- **Current picture:** one big (already ~octagonal) central plate holds *all* of `src/` as code towers; package satellites float around it. This is the monolith to split.

---

## 2. The two giants (why top-level clustering fails, why we descend + extract a hub)

| Dir | LOC | Verdict |
|---|---|---|
| `dir:src/store` | **35,817** | **God-module / hub.** `slices` 18.6k + `sagas` 15.5k + `selectors` 1.2k. Imported by 128/289 components (301 import refs in the review). → **extract as the central "sun" base**, don't let it merge everyone. |
| `dir:src/components/roles` | **24,956** | **Splittable.** Children (`guardian` 12.4k, `coach` 2.9k, `admin` 0.8k, `skater`, `supporter`) have **zero cross-imports between each other** → ideal isolated islands. → **descend into per-role bases.** |

Everything else under `src` (`pages`, `hooks`, `services`, `utils`, `types`, `theme`, the non-role `components/*`) is smaller and clusters cleanly by directory.

---

## 3. The recommended bases (≈8 islands + 1 hub)

Default decomposition (Tier-1 adaptive-depth directory + hub extraction). "Primary dir" = the `under:` rule that defines the base today; "also" = directories an authored base would union in (multi-dir bases need explicit members or a richer rule — see §5 note).

| # | Base | Primary dir (verified NodeID) | LOC | Also (union) | Rationale |
|---|---|---|---|---|---|
| H | **Store (hub / sun)** | `dir:src/store` | 35,817 | — | God-module; every island links in. Central placement; not part of the "decouple" objective. |
| 1 | **Guardian** | `dir:src/components/roles/guardian` | 12,379 | `guardianSlice/saga`, guardian hooks | Biggest role island; parent-of-skater, store/coins, onboarding. |
| 2 | **Coach** | `dir:src/components/roles/coach` | 2,935 | `components/coach`, `components/coaching`, `services/coachingApi`, coaching/coachInvite/trainingPlan slices+sagas, `useCoachData` | Coaching workspace; the one role leaning on `services/`. |
| 3 | **Skater** | `dir:src/components/roles/skater` | ~3,900 | `components/skater`, skaterAuth/skaterStore/skaterAchievement slices+sagas | Separate skater login/dashboard/store/achievements. |
| 4 | **Supporter** | `dir:src/components/roles/supporter` | — | `components/subscription`, supporter/supporterInvite/subscription slices+sagas | Sponsor dashboards, invites, subscriptions. |
| 5 | **Admin** | `dir:src/components/roles/admin` | 805 | adminSlice/saga, announcement/encouragement, `discovery` | Smallest role island. |
| 6 | **Training content** | `dir:src/components/assessments` | ~7,900 | `components/skills`, `components/sessions`, assessment/skillLevel/elements/exercise/session/template slices+sagas, `services/proxyApi`, `store/selectors/assessment*` | Core training domain; hits the `:3002` assessment microservice. |
| 7 | **Auth & onboarding funnel** | `dir:src/components/auth` | — | `components/onboarding`, `components/account`, `pages/*` auth flows, auth/user/userLevel slices, `routes/` guards | Entry funnel everyone passes through; distinct subtree. |
| 8 | **Shared-UI platform** | `dir:src/components/common` | — | `components/roles/shared`, `components/forms`, `components/dialogs`, `theme/` | Reused leaf UI; a *sink* (low outgoing coupling). |

Cross-cutting sinks (`utils` 68 in, `types` 45, `theme` 15) and `pages` (0 incoming — top of tree) either fold into the funnel/shared bases or become thin satellite bases. `services/` is a low-fan-in leaf (28 in) bridging to the backends.

**Hue (secondary to structure):** Redux/state-heavy bases (Store, and the slice+saga halves) read as **MVU/orchid** per the shape grammar; UI role islands can take a per-role tint via group color (`set_category_style` / group color), independent of the auto paradigm hue.

---

## 4. Inter-base links (what wires the islands)

Directed bundles, weight ∝ ref count:

- **Every island → Store (hub).** The dominant edge set; the inbound fan is what makes Store read as the sun.
- **App.tsx → every island.** The composition root (lazy route imports) — one "spoke" set; optionally drawn faint or as a dedicated root marker.
- **pages → feature islands → Shared-UI.** UI composition (pages has 0 incoming).
- **components → hooks → store.** Hooks are the store-facing façade layer.
- **Coach → services/coachingApi**, **Training content → services/proxyApi**; sagas → `fetch()` → Vite proxy → sibling backends (data egress).
- **All → utils/types/theme** (cross-cutting sinks).

**Implementation nuance (verified on the live graph):** `get_dependencies(dir:src/store, in)` → **0 edges**. Directory nodes carry only `contains`; dependency edges exist at **file** (`file→module`) and **function** (`fn→fn`) level. So base-level bundles must be **lifted**:
- **Calls (reliable):** `callEdges`, lift each end `fn→file` (`SymbolID.file(of:)`) → `file→base`; keep cross-base, sum weight. Use this as the primary inter-base signal.
- **Imports (needs care):** glaciarius imports are **relative** (no aliases), so `file→module` edges may model intra-repo targets as internal modules rather than clean `file→file`. Verify relative-import → target-file resolution before relying on import bundles; until then, lean on calls + the structural review for the Store-hub evidence.

---

## 5. Live MCP demo — build the archipelago **today** (no code shipped yet)

Tier-2 (authored rule-groups) already approximates the target picture using shipped tools. Run against the open repo. (Framing: newline-delimited JSON-RPC piped to `VerbinalCode mcp`; the bridge attaches to PID 17003 via the App-Group sidecar `~/Library/Group Containers/A4ABW5VD88.com.codebg.VerbinalCode/mcp.sock-path`.)

```
BIN="/Users/szautkin/Library/Developer/Xcode/DerivedData/native-dzgjnxjouorzbygqblbnswyonuau/Build/Products/Debug/VerbinalCode"
```

Sequence (one `tools/call` per step; ids elided):
1. **Clean slate:** `delete_group {id:"group:…1"}`, `delete_group {id:"group:…2"}` (or `reset_layout`).
2. **Octagon foundation:** `set_plate_shape {shape:"octagon"}` → default for all plates.
3. **Define the bases (rule-groups):**
   - `create_group {name:"Store (hub)", rule:{under:"src/store"}}`
   - `create_group {name:"Guardian",  rule:{under:"src/components/roles/guardian"}}`
   - `create_group {name:"Coach",     rule:{under:"src/components/roles/coach"}}`
   - `create_group {name:"Skater",    rule:{under:"src/components/roles/skater"}}`
   - `create_group {name:"Supporter", rule:{under:"src/components/roles/supporter"}}`
   - `create_group {name:"Admin",     rule:{under:"src/components/roles/admin"}}`
   - `create_group {name:"Training",  rule:{under:"src/components/assessments"}}`
   - `create_group {name:"Shared-UI", rule:{under:"src/components/common"}}`
4. **Enable plates + spread:** `set_plates {on:true}` then `apply_onion_layout {spacing:…}` (today's closest separation; true archipelago placement is Phase C).
5. **Show wiring, declutter:** `set_link_visibility {kind:"calls", on:true}` (+ dim ambient); optionally `set_tier_visibility` to focus the surface.
6. **Frame + capture:** `camera_frame {}` (whole board) → `capture_scene {width:1600,height:1100}` (inline PNG; add `path:"…"` only to save *inside* the repo).

> This is the **same workflow** the design's MCP verbs formalize (§8 of the plan); once Phases B–C land, steps 3–4 collapse to `cluster_into_bases {strategy:"auto"}` + `apply_archipelago_layout {}`, and step 2's octagon is the default.

---

## 6. Validation

- **Before/after capture** via `capture_scene` (already exercised live this session; the temp PNG was cleaned up).
- **Decoupling check:** with the role-island groups defined, `get_dependencies` on members should show role↔role call edges ≈ 0 and role→store edges dominant — confirming the islands are genuinely isolated and Store is the hub.
- **Determinism:** re-running `cluster_into_bases` (once built) must yield the identical partition (sorted output) — covered by the planned `BaseClusteringTests`.

---

## 7. One-line summary

A layered React/Redux SPA where **`src/store` (35.8k LOC) is the central sun** and the natural **octagonal islands** are the five mutually-decoupled role subtrees (`components/roles/{guardian,coach,skater,supporter,admin}`) plus a **training-content** base, an **auth/onboarding funnel**, and a **shared-UI platform** — all wired primarily *into the store hub*, with a thin split data layer bridging to the sibling backends.
