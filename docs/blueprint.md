# Blueprint Mode — Designing an Architecture Before Writing Code

Verbinal Code reads a repository into 3-D shapes; **Blueprint Mode** is the inverse. You design a system as a chain of typed roles on the board, describe what each part must do, and compile that single canonical file (`.verbinal-code/architecture.json`) into framework-neutral **[PSL](https://github.com/szautkin/psl)** specifications, `ARCHITECTURE.md`, `IMPLEMENTATION_PLAN.md`, live dependency rules, a playable walk-through, and structured **build packets** any AI assistant can later implement in any stack.

---

## 1. Starting a Blueprint Project

- **By hand:** **File ▸ New Architecture Project… (`⇧⌘N`)** — choose a name, a one-line purpose, and either a blank canvas or the starter Sign-Up chain (`△ → ▭ → ⌭ → ◇`), then pick where to create it.
- **By assistant:** `init_architecture_project(path, name, summary?, starter?: "blank" | "signup", why)`.
- **In the repository that is open, by hand:** **File ▸ Add Architecture to This Repository…** — the same name, purpose and blank-or-example choices, but no new folder: the plan is saved in that repository's `.verbinal-code/architecture.json`, and no git repository or commit is made. The name starts as the repository's folder name. A repository that already has the file keeps it, even when it can't be read.
- **Starting again:** **File ▸ Clear Architecture…** (also at the foot of the Blueprint pill's list) removes every part, wire, foundation and flow, and keeps the name and purpose, so the empty blueprint's cue comes back, with its suggestion. It asks first, and Edit ▸ Undo brings it all back.
- **A group at a time:** right-click a foundation (or open its Customize panel) for **Remove Foundation (Keep Pieces)** or **Delete … and Its Pieces**, which takes its parts, their wires and the flows they start with it. Undo brings them back.
- **Suggested from the code:** in a repository with code, an empty blueprint's cue offers **Suggest from This Repository's Code…**. Each island becomes a part bound to its folder, with a role guessed from its name and files (UI files → View; “api”, “controllers” → Entry; “db”, “migrations” → Store; “infrastructure”, “clients” → External; “rules”, “workflow” → Decision; otherwise Process). Each link between two kept islands becomes a wire the way the code depends: the heavier of two opposite links, three per part at most. The parts stand on foundations by role: View on Frontend, Store on Data, External on Integrations, and Entry, Process and Decision on Backend (only the foundations used, and none when every part would stand on the same one; a toggle turns them off). Tests, docs and the loose root files are left out, and at most the 24 largest islands are offered. A review window lets you untick parts and change roles; nothing is saved until **Add**, and only into an empty blueprint.
- **In the repository that is open, by assistant:** `update_blueprint` (or `add_blueprint_node`, `add_blueprint_container`) starts the blueprint when there is none.

Verbinal Code creates the folder, writes `.gitignore`, `.verbinal-code/architecture.json`, `.verbinal-code/overlay.json` (skipping compiled `spec/` files from the code islands), compiles the initial specs, and runs `git init -b main` + `git add -A` + an initial commit (using `user.useConfigOnly=true` so git never invents an author; if no git identity is configured, the files stay staged and ready for your commit).

---

## 2. The Six Built-In Roles (and Adding Your Own)

Each role fixes a 3-D silhouette, an elevation tier, a color, its PSL constructs, a lint policy, and a **dedicated System Prompt** that tells an implementing assistant what that part owns and what it must never depend on:

| Role | Shape | Tier | Color | PSL Constructs | Core Discipline |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **`entry`** | △ Cone | Top (`y = 20`) | Amber `#F59E0B` | `TRIGGER`, `ROUTE`, Input `COMPONENT`, `RECORD` | Boundary intake & syntactic normalization only; never business policy or DB calls. |
| **`process`** | ▭ Box | Middle (`y = 10`) | Blue `#3B82F6` | `FUNCTION`, `SERVICE`, `MIDDLEWARE`, `EXCEPTION` | Business rules, validation, authorization, Design by Contract (`REQUIRES`/`ENSURES`). |
| **`store`** | ⌭ Cylinder | Ground (`y = 0`) | Emerald `#10B981` | `ENTITY`, `REPOSITORY`, `CONFIG`, `INVARIANT` | Schema, primary keys, uniqueness/consistency invariants; never imports UI or entry. |
| **`decision`** | ◇ Octahedron | Middle (`y = 10`) | Cyan `#06B6D4` | `STATE MACHINE`, `MATCH`, Branching `FLOW` | Exhaustive routing across named branches/states; no hidden side effects. |
| **`view`** | ▯ Screen Panel | Top (`y = 20`) | Violet `#8B5CF6` | `COMPONENT` (`STATE`, `DERIVED`, `RENDER`, `HANDLER`) | Reactive UI surface with explicit loading/empty/success/error states. |
| **`external`** | ⬭ Sky Capsule | Top (`y = 20`) | Magenta `#EC4899` | External `SERVICE`, `STREAM`, `INTERFACE` | Third-party API/webhook/broker boundary behind a mockable interface + `CONFIG`. |

### Adding Custom Roles
Drop a JSON role definition into `.verbinal-code/shapes/<id>.json` (shared with the repo) or call `register_shape_type(definition, scope?: "project" | "global", why)`. Every custom shape reuses the renderer's existing 3-D meshes (`cone`, `box`, `cylinder`, `octahedron`, `panel`, `capsule`, `frustum`, `sphere`, `icosahedron`, `pyramid`, `torus`, `strata`, `capped`). A malformed shape file never vanishes — `list_shape_catalog` and the UI list it with its exact problem so you can fix it.

---

## 3. Authoring, Compiling & Watching Code Converge

### By Hand on the Board
- **Bottom Shape Dock:** click any role to add a part right of the chain and open its card; switch layers (**Blueprint · Both · Code**); click **Compile** (showing the live lint count).
- **Part Card:** edit its name, **What to build** (always open), **Contracts** (inputs, outputs, `REQUIRES`, `ENSURES`, `INVARIANT`, `THROWS`, `ENTITY` fields, `STATES`), view or extend its **Role System Prompt**, inspect its live **PSL**, or click **Connect →**, **Play**, **Open .psl**, or **Delete**.
- **Blueprint Status Pill** (top center): `Blueprint · N parts · M built · ✓` (or broken-rule / gap count). Clicking opens the list of gaps (with suggestions) and parts; clicking any row opens that part’s card.

### Lifecycle (Derived from the Repository — Never Faked)
Every part’s lifecycle is recomputed live from the repository on every analysis and file-watcher update:
1. **`PLANNED`** *(translucent ghost)* — no files on the part’s slab yet.
2. **`BUILDING`** *(breathing ghost)* — an assistant claimed the part (`update_blueprint_node(id, status: "building")`). Automatically clears once code lands in the part’s bound folder.
3. **`IMPLEMENTED`** *(solid buildings)* — code stands on the slab, with remaining spec gaps or broken dependency rules.
4. **`VERIFIED`** *(solid buildings)* — code stands on the slab, zero lint findings on the part or its wires, and zero dependency rule breaks into or out of it.

Each part’s card and `verify_blueprint` report live **file count**, **test count** (colocated or referencing test files), and every **broken rule** with exact `from.swift → to.swift` file pairs.

---

## 4. Agent Recipe — Building a Project from Packets in Plan Order

Verbinal Code never calls an LLM internally; external MCP assistants author or build blueprints through the app's tools. When the person asks you to implement a compiled blueprint in their chosen stack:

1. **Read the build order and check for gaps:**
   - Call `get_build_plan()`.
   - If `lint` reports `error` findings (`BP-E*`), fix or ask the person to fix them and run `compile_blueprint()` before writing code.
   - Confirm each part has `boundPaths` so new files land on its slab.
2. **Walk `order` one part at a time (foundation first):**
   - Call `get_build_packet(nodeId: id)`.
   - Read and follow `roleSystemPrompt` (its MUST / MUST NOT discipline), `userIntent`, `pslSpec`, `upstreamContracts`, `downstreamContracts`, `dependencyRules`, and `acceptanceCriteria`.
   - Call `update_blueprint_node(id: id, status: "building", why: "Starting implementation of <name>")` — the ghost breathes live on the board while you work.
   - Implement the part’s source files inside `boundPaths` and write unit/contract tests covering every item in `acceptanceCriteria`.
   - As soon as the files save, Verbinal Code’s watcher re-analyzes, clears `building`, and turns the ghost solid.
3. **Verify convergence after every part (and at the end):**
   - Call `verify_blueprint()`.
   - Confirm the part reached `verified` (or resolve any reported `breaks` naming `fileA → fileB` or lint `gaps`).
   - Optionally call `play_code_flow` (or let the person press **Play** on any part’s card) to watch data animate across the newly built implementation.

---

## 5. Video Tour Chapter — Blueprint Mode (~60s Script)

Use this chapter to demonstrate Blueprint Mode end to end:

| Beat | Time | Action on Screen | Narration Point |
| :-: | :--- | :--- | :--- |
| **1** | 0:00–0:10 | `File ▸ New Architecture Project…` → pick **Sign-Up Example** → Create. | *"Start from zero: one action creates a git repo and projects four typed roles across three elevation tiers — translucent ghosts, zero code yet."* |
| **2** | 0:10–0:22 | Click **Account Store** (`⌭`) to open its **Blueprint Card**; show **What to build**, **Contracts**, and its dedicated **Role System Prompt**. | *"Every shape carries both a fixed engineering discipline and your plain-English intent — separating role from requirements."* |
| **3** | 0:22–0:32 | Click **Compile** on the bottom dock → click **Open .psl** to show `spec/modules/account_store.psl` and `spec/IMPLEMENTATION_PLAN.md` in the Code tab. | *"One click compiles `.verbinal-code/architecture.json` into stack-agnostic PSL specs, an AI build plan, dependency rules, and a playable walk-through."* |
| **4** | 0:32–0:44 | Mark `entry_signup` as `building` (ghost breathes) → write files into `src/entry/` and `src/validate/` + `Tests/SignupTests.swift`. | *"As an AI assistant builds from the MCP build packets, ghosts solidify into real 3-D buildings with live file and test counts."* |
| **5** | 0:44–0:54 | Introduce an illegal call from `account_store` → `entry_signup`. Link flashes **red**; **Blueprint Pill** and `Account Store` card show `⛔︎ account_store → entry_signup`. | *"Architecture rules stay alive: an illegal dependency from a store back to an entry lights red and names the exact file pair."* |
| **6** | 0:54–1:00 | Remove the illegal call → click **Play** on the card to animate data beads through the verified chain. | *"Fix the leak, watch every part turn verified, and replay the live flow right on the board."* |
