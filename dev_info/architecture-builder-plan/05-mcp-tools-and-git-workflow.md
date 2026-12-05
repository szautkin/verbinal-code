# 05 — MCP Tool Surface & Sandboxed Git Bootstrap

> Previous: [04 — Worked Example](./04-worked-example-signup-chain.md) · Back to [Plan Index](./README.md) · Next: [06 — 3D Rendering & Authoring UI](./06-3d-rendering-and-authoring-ui.md)

Architecture Mode follows Verbinal Code’s core parity rule ([`docs/agent-ui-parity.md`](../../docs/agent-ui-parity.md)): **everything a human can do in the Blueprint UI, an AI agent can do via MCP tools — governed by the exact same `AgentSession`, `SessionApprovals`, `Proposals`, and `SessionLog` safety rails.**

---

## 1. Sandboxed Git Project Bootstrap (`Git/GitInit.swift`)

### Reusing `SystemGitRunner` (DRY & App Sandbox Safe)
Per `native/Sources/VerbinalCode/Git/GitRunner.swift`, Verbinal Code **must never** execute `/usr/bin/git` (the Xcode CLT shim fails inside the macOS App Sandbox and triggers CLT install dialogs on clean Macs).

`GitInit` therefore reuses `SystemGitRunner.gitPath` and `SystemGitRunner.hardening` (`-c core.fsmonitor=false`):

```swift
enum GitInit {
    struct Result: Sendable {
        let root: String
        let gitInitialized: Bool
        let initialCommitSHA: String?
        let warning: String?        // e.g. if git binary unavailable, project still opens cleanly
    }

    static func createProject(
        at directory: String,
        name: String,
        summary: String,
        runner: any GitRunning = SystemGitRunner.shared
    ) throws -> Result
}
```

### Bootstrap Sequence (Atomic & Reversible)
1. **Validate destination:** Target directory must either not exist or be empty (never overwrite an existing repo).
2. **Write initial scaffold via `RepoPaths.write`:**
   - `.gitignore` (`.DS_Store`, `*.swp`, build artifacts, keeping `.verbinal-code/` and `spec/` tracked!)
   - `.verbinal-code/architecture.json` (initial empty `BlueprintGraph` with `project.name` and `project.summary`)
   - `.verbinal-code/shapes/.gitkeep`
   - `spec/ARCHITECTURE.md` (starter header)
3. **Initialize Git (when `SystemGitRunner.isAvailable`):**
   - `git -C <dir> init -b main`
   - `git -C <dir> add .gitignore .verbinal-code/architecture.json spec/ARCHITECTURE.md`
   - `git -C <dir> -c user.name="Verbinal Code" -c user.email="blueprint@verbinal.local" commit -m "chore: initialize Verbinal architecture project"` *(falls back to user’s configured git identity when present; local fallback only when global git user.name/email is unset so first-run never fails!)*.
4. **Degrade gracefully if Git is absent:** Still creates the folder, `.verbinal-code/architecture.json`, and opens Blueprint Mode, returning `gitInitialized: false` + a clear `warning` (Norman: honest feedback, never a silent crash).

---

## 2. Complete MCP Tool Inventory (`MCP/BlueprintTools.swift`)

All new tools register under a dedicated MCP area `"blueprint"` (`list_apps` → `"Blueprint & architecture"`), reusing Verbinal Code’s existing `ToolClass`, `SessionApprovals`, and `Proposals` gates:

| Tool | Approval Class | Input Schema Summary | Validation & Atomic Behavior |
| :--- | :--- | :--- | :--- |
| `init_architecture_project` | Open / switch projects *(waits for user)* | `{ path, name, summary?, globalInvariants?, why }` | Refuses non-empty target folders; creates folder + `git init` + initial commit + opens project in Blueprint Mode. |
| `list_shape_catalog` | Read *(always allowed)* | `{}` | Returns all built-in V1 + global + project shapes (`id`, `displayName`, `geometry`, `color`, `pslConstructs`, `ports`, `systemPrompt`) plus any malformed custom shape files with their `problem` string. |
| `register_shape_type` | Layout & islands | `{ definition: ShapeArchetypeJSON, scope?: "project" \| "global", why }` | Validates `geometry` against supported Metal meshes, validates hex color and port names, writes `.verbinal-code/shapes/<id>.json` deterministically. |
| `get_blueprint` | Read | `{}` | Returns the current `BlueprintGraph` + live `BlueprintLinter` diagnostics. |
| `add_blueprint_node` | Layout & islands | `{ shapeID, id?, name, intent, customSystemPrompt?, contracts?, x?, y?, z?, why }` | Validates `shapeID` exists in `ShapeCatalog`; auto-places at collision-free `(x, y, z)` if omitted; returns created node `id` + live lint summary. |
| `update_blueprint_node` | Layout & islands | `{ id, name?, intent?, customSystemPrompt?, contracts?, x?, y?, z?, status?, boundPaths?, why }` | Partial patch; validates node exists and every `boundPaths` entry is repo-relative. |
| `remove_blueprint_node` | Remove *(always waits)* | `{ id, why }` | Removes node and incident edges atomically; undoable. |
| `connect_blueprint_nodes` | Layout & islands | `{ from, to, label, fromPort?, toPort?, payloadType?, errorPolicy?, cancelPolicy?, why }` | Validates both endpoints exist and checks for accidental cycles (warns/rejects per `BP-E04`). |
| `lint_blueprint` | Read | `{}` | Runs `BlueprintLinter` (`BP-E01`..`BP-W07`) and returns structured diagnostics with suggested fixes. |
| `compile_blueprint` | New / overwrite spec files | `{ generateCodeFlow?: true, updateDependencyRules?: true, why }` | Refuses if `BlueprintLinter` has `error`-severity issues (lists them cleanly); deterministically writes `spec/ARCHITECTURE.md`, `spec/IMPLEMENTATION_PLAN.md`, `spec/interfaces/contracts.psl`, `spec/modules/*.psl`, `spec/flows/*.psl`, updates `DependencyRuleSet`, and optionally saves a playable `CodeFlow`. |
| `get_build_plan` | Read | `{}` | Returns topologically sorted node IDs, dependency edges, global invariants, and lint status — the master roadmap an external AI coding agent reads first. |
| `get_build_packet` | Read | `{ nodeId }` | Returns the complete compiled `BuildPacket` for one node (`roleSystemPrompt`, `userIntent`, `pslSpec`, `upstreamContracts`, `downstreamContracts`, `dependencyRules`, `acceptanceTests`). |
| `verify_blueprint` | Read | `{}` | Cross-checks `BlueprintGraph` against the live parsed `CodeGraph` + `check_dependencies`: reports unimplemented nodes, bound file coverage, and any dependency rule violations. |

---

## 3. Atomic Batch Authoring (`apply_changes` Reuse!)

Verbinal Code **already has** `apply_changes` (*"Run several layout tools IN ORDER AS ONE CHANGE — one approval, one undo step, all or nothing"*).
By making `add_blueprint_node`, `update_blueprint_node`, and `connect_blueprint_nodes` composable inside `apply_changes`, an AI agent can translate a user’s sketch or verbal description into a complete 4-to-10-shape blueprint chain in **ONE atomic transaction** — with full all-or-nothing rollback if any node ID or shape name is invalid.

---

## 4. External AI Agent Consumption Protocol (Later Build Phase)

Because Verbinal Code does **not** run an internal LLM, any external MCP client (Antigravity, Claude Code, Codex, Cursor) follows this clean, deterministic loop when the user later says *"implement this architecture in Python/TypeScript/Swift"*:

```mermaid
sequenceDiagram
    participant Human
    participant Agent as External AI Agent
    participant VC as Verbinal Code (MCP Server)
    participant Git as Local Git Repo

    Human->>Agent: "Implement this blueprint in FastAPI"
    Agent->>VC: get_build_plan()
    VC-->>Agent: Ordered steps [entry_signup, validate_access, account_store, route_dashboard]
    loop For each node in topological order
        Agent->>VC: get_build_packet(nodeId)
        VC-->>Agent: roleSystemPrompt + userIntent + PSL spec + neighbor INTERFACEs + acceptance tests
        Agent->>VC: update_blueprint_node(id, status: "inProgress")
        Note over VC: Ghost shape pulses live on 3D board!
        Agent->>Git: Write source files + contract tests (via guarded edits)
        Agent->>VC: update_blueprint_node(id, status: "implemented", boundPaths: [...])
        Note over VC: WatchController + GitGlow morph Ghost -> Solid 3D building!
    end
    Agent->>VC: verify_blueprint()
    VC-->>Agent: All nodes implemented · 0 DependencyRule breaks · Ready to commit!
```
