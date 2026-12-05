# 03 — Data Model, Persistence, Linter & PSL Compiler

> Previous: [02 — Shape Catalog & Prompts](./02-shape-catalog-and-prompts.md) · Back to [Plan Index](./README.md) · Next: [04 — Worked Example: Sign-Up Chain](./04-worked-example-signup-chain.md)

This chapter specifies the **single source of truth** (`.verbinal-code/architecture.json`), its Swift types inside `Core/` and `MetaRepo/`, the **No Broken Windows** `BlueprintLinter`, and the deterministic compilers that project one canonical graph into PSL specs, architecture docs, AI build plans, `DependencyRuleSet`s, and playable `CodeFlow`s.

---

## 1. Single Source of Truth (DRY Principle)

```text
  .verbinal-code/architecture.json   ◄── ONLY hand/UI/MCP-mutated architecture file
          │
          ├──▶ BlueprintLinter       ──▶ [BlueprintDiagnostic] (warnings & errors)
          ├──▶ PSLCompiler           ──▶ spec/flows/*.psl
          │                          ──▶ spec/interfaces/contracts.psl
          │                          ──▶ spec/modules/*.psl
          ├──▶ PlanCompiler          ──▶ spec/ARCHITECTURE.md
          │                          ──▶ spec/IMPLEMENTATION_PLAN.md
          │                          ──▶ MCP BuildPlan & BuildPacket JSON
          ├──▶ RuleDeriver           ──▶ Core/DependencyRuleSet (reused verbatim!)
          └──▶ FlowDeriver           ──▶ Core/CodeFlowSpec (saved via CodeFlowStore!)
```

**Deterministic Encoding Rule (matching `CodeFlowStore.swift`):**
Every JSON and markdown/PSL file written by `BlueprintStore`, `PSLCompiler`, and `PlanCompiler` MUST be **byte-deterministic** (sorted JSON keys, deterministic topological ordering with lexicographical tie-breakers, LF line endings, trailing newline). Running `compile_blueprint` twice without edits produces **zero `git diff`**.

---

## 2. Core Swift Data Model (`Core/BlueprintModel.swift` & `Core/ShapeCatalog.swift`)

### 2.1 `BlueprintGraph` (`Core/BlueprintModel.swift`)
```swift
struct BlueprintGraph: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var project: BlueprintProjectMeta
    var nodes: [BlueprintNode] = []
    var edges: [BlueprintEdge] = []
    var flows: [BlueprintFlowMeta] = []
}

struct BlueprintProjectMeta: Codable, Equatable, Sendable {
    var name: String
    var summary: String
    var globalInvariants: [String] = []   // System-wide PSL INVARIANTs
    var targetNotes: String?              // Optional non-binding stack notes (e.g., "stack-agnostic")
}

struct BlueprintNode: Codable, Equatable, Sendable {
    var id: String                        // Stable slug, e.g. "validate_access" (unique, [a-z0-9_])
    var shapeID: String                   // References ShapeCatalog archetype ("entry", "process", "store", ...)
    var name: String                      // Human display title, e.g. "Validate & Grant Access"
    var intent: String                    // User / MCP plain-English specification ("what to build")
    var customSystemPrompt: String?       // Optional per-node addendum/override to archetype systemPrompt
    var contracts: BlueprintContracts = .init()
    var position: BlueprintPosition       // (x, y, z) on the 3D Blueprint Canvas
    var status: BlueprintStatus = .planned
    var boundPaths: [String] = []         // Repo-relative paths bound once real code is implemented
}

struct BlueprintContracts: Codable, Equatable, Sendable {
    var inputs: [BlueprintField] = []     // Typed incoming RECORD fields
    var outputs: [BlueprintField] = []    // Typed outgoing RECORD fields
    var requires: [String] = []           // PSL REQUIRES preconditions
    var ensures: [String] = []            // PSL ENSURES postconditions
    var invariants: [String] = []         // PSL INVARIANT guarantees
    var throwsErrors: [BlueprintErrorSpec] = []  // PSL THROWS / EXCEPTION cases
    var entityFields: [BlueprintField] = []      // For `store` shapes (PRIMARY KEY, INDEX, unique)
    var states: [String] = []                    // For `decision` / STATE MACHINE shapes
}

struct BlueprintField: Codable, Equatable, Sendable {
    var name: String
    var type: String                      // PSL type ("Text", "Number", "Boolean", "UUID", "Text?", "List of ...")
    var constraints: [String] = []        // e.g. ["primary_key", "unique", "non_empty", "email"]
}

struct BlueprintErrorSpec: Codable, Equatable, Sendable {
    var name: String                      // e.g. "DuplicateAccountError"
    var when: String                      // e.g. "username or email already exists"
    var handling: String?                 // Maps to PSL `ERROR AT step N: ...`
}

struct BlueprintEdge: Codable, Equatable, Sendable {
    var id: String                        // e.g. "e_entry_to_validate"
    var from: String                      // Source BlueprintNode.id
    var to: String                        // Target BlueprintNode.id
    var fromPort: String?                 // Optional named port / decision branch ("granted", "denied")
    var toPort: String?
    var label: String                     // What travels ("Credentials", "ValidatedUser", "AccountRecord")
    var payloadType: String?              // Optional PSL RECORD name
    var errorPolicy: String?              // What happens if this hop fails
    var cancelPolicy: String?             // Optional PSL `CANCEL AT` behavior
}

struct BlueprintPosition: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var z: Double
}

enum BlueprintStatus: String, Codable, Equatable, Sendable {
    case planned      // Ghost wireframe
    case inProgress   // Pulsing wireframe (agent/user actively implementing)
    case implemented  // Solid geometry (bound source files exist)
    case verified     // Solid + zero lint errors + zero dependency rule breaks
}
```

---

## 3. Persistence (`MetaRepo/BlueprintStore.swift`) — Reusing `RepoPaths`

Follows the exact confined-write pattern of `MetaRepo/CodeFlowStore.swift`:
- Canonical file path: `.verbinal-code/architecture.json`.
- Written exclusively through **`RepoPaths.write(_:to:root:)`** (confining all writes strictly inside the repository root; symlink-safe).
- Encoded with `JSONEncoder` using `[.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]` + trailing `\n`.
- **Norman error visibility:** `BlueprintStore.load(root:)` returns an `Entry(graph: BlueprintGraph?, problem: String?)` so a hand-edited JSON syntax error never silently drops the user’s blueprint — it surfaces the exact parse error in the Blueprint UI so it can be fixed.

---

## 4. `BlueprintLinter` (`Analysis/BlueprintLinter.swift`) — No Broken Windows

Runs purely in-memory on `(BlueprintGraph, ShapeCatalog)` in < 1 ms on every edit and before compilation. Each diagnostic carries `severity` (`error` | `warning`), `ruleID`, `nodeID`/`edgeID`, `message`, and `suggestion`:

| Rule ID | Severity | Condition Checked | Pragmatic / Norman Rationale |
| :--- | :---: | :--- | :--- |
| `BP-E01` | Error | Unknown `shapeID` not present in `ShapeCatalog` | Prevents broken references if a custom shape file is missing. |
| `BP-E02` | Error | Edge references nonexistent `from` or `to` node ID | Referential integrity. |
| `BP-E03` | Error | Duplicate node `id` or invalid slug characters | Guarantees deterministic PSL file names & module identifiers. |
| `BP-E04` | Error | Cycle detected in blueprint chain without explicit `STATE MACHINE` / feedback marker | Ensures topological build ordering is well-defined. |
| `BP-W01` | Warning | Node `intent` is empty or < 10 characters | Prevents empty shells from reaching an AI builder. |
| `BP-W02` | Warning | Chain has no `entry` trigger node | Every executable flow needs a clear `TRIGGER`. |
| `BP-W03` | Warning | `decision` (`◇`) node has `< 2` outgoing branches or unnamed `fromPort` branches | Forces exhaustive branching (Design by Contract). |
| `BP-W04` | Warning | `process`, `store`, or `external` node has zero `throwsErrors` / `errorPolicy` | Norman forcing function: never leave failure paths unspecified. |
| `BP-W05` | Warning | Disconnected / orphan node (no incoming and no outgoing edges) | Flags forgotten islands in the architecture. |
| `BP-W06` | Warning | Edge `label` is empty | Every wire must name what data or event travels across it. |
| `BP-W07` | Warning | `store` (`⌭`) node has no `entityFields` or no `primary_key` / `unique` invariant | Ensures data models define identity cleanly before coding. |

---

## 5. Deterministic Compilers (`Analysis/PSLCompiler.swift` & `Analysis/PlanCompiler.swift`)

### 5.1 `PSLCompiler` — Emitting Clean, Idiomatic PSL Files
1. **Topological Sort (Kahn’s algorithm with lexicographical `id` tie-breaker):** Produces stable step numbering (`01-`, `02-`, `03-`, ...).
2. **Emits `spec/interfaces/contracts.psl`:**
   - For every connected edge `A → B`, derives an explicit `INTERFACE` block naming the capability `B` exposes to `A` (with input `RECORD`, output `RECORD`, and `ENSURES` / `THROWS` clauses).
3. **Emits `spec/modules/<nn>-<node.id>.psl`:**
   - Header: `MODULE <id>`, `LAYER: <archetype.defaultTag>`, `USES: <downstream interfaces>`, `EXPORTS: <capability>`, `IMPLEMENTS: <upstream interface>`.
   - Metadata comment block: Shape archetype (`△ entry`, `▭ process`, etc.), `INTENT`, and `ROLE_PROMPT_REF` (so both humans and agents reading the `.psl` file see the full discipline).
   - Body: Archetype-appropriate PSL blocks (`ROUTE`/`TRIGGER` for `entry`; `SERVICE`/`FUNCTION` with `REQUIRES`/`ENSURES`/`THROWS` for `process`; `ENTITY` + `REPOSITORY` for `store`; `STATE MACHINE` / `MATCH` for `decision`; `COMPONENT` for `view`; External `SERVICE` for `external`).
4. **Emits `spec/flows/<flow-slug>.psl`:**
   - Full Phase-5 PSL `FLOW ... END FLOW` with `TRIGGER`, numbered `STEPS`, every `ERROR AT step N:`, and every `CANCEL AT step N:`.

### 5.2 `PlanCompiler` — Emitting Docs & MCP Build Packets
1. **Emits `spec/ARCHITECTURE.md`:**
   - Auto-generated 5W+1H architectural summary, Mermaid `flowchart LR` matching the 3D chain, shape inventory table, global `INVARIANT`s, and dependency boundary rules.
2. **Emits `spec/IMPLEMENTATION_PLAN.md`:**
   - Phased, topologically ordered checklist (one section per shape node, ordered from lowest-dependency foundation/contracts upward or flow-ordered with explicit interface stubs first):
     - Role discipline summary (from archetype System Prompt)
     - User intent & PSL contract link
     - Required upstream/downstream `INTERFACE`s
     - Derived contract test checklist (`REQUIRES`, `ENSURES`, `INVARIANT`, `ERROR AT`)
3. **Builds In-Memory `BuildPacket`s for MCP (`get_build_plan`, `get_build_packet`):**
   - Pure function of `(BlueprintGraph, ShapeCatalog, nodeID)` — zero stale cache files!

### 5.3 Auto-Derived `DependencyRuleSet` & `CodeFlowSpec` (100% DRY Reuse!)
- **Reusing `Core/DependencyRules.swift`:**
  - Each shape node maps to a slab/tag (`tag:<node.id>` and `tag:<archetype.defaultTag>`).
  - For every blueprint edge `A → B`, `RuleDeriver` emits `DependencyRule(from: "tag:\(A)", to: "tag:\(B)", allow: true, why: "Blueprint chain: \(edge.label)")`.
  - Sets `defaultAllow = false` (or explicit `allow: false` back-edges from `store → entry/view` and `domain → outer`), so the moment real code is written, `check_dependencies` flags any architecture bypass in red!
- **Reusing `MetaRepo/CodeFlowStore.swift`:**
  - `FlowDeriver` compiles the blueprint chain directly into a valid `CodeFlowSpec` (one step per node in topological order, with animated beaded `flow` arcs matching the blueprint edges) and saves it to `.verbinal-code/flows/<slug>.json` so the user can hit **`▶` (Play)** to watch their planned architecture animate immediately!
