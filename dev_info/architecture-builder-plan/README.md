# Verbinal Code — Visual Architecture Builder Plan (PSL + Shape Chains)

> *"Reading the scene is recognition; specifying the scene is generation. The two are inverse."*  
> — Verbinal Code Shape Grammar Thesis ([`arc-dec/repo-to-3d-shape-grammar.md`](../../arc-dec/repo-to-3d-shape-grammar.md))

**Status:** Design & Architecture Specification (Pre-Implementation)  
**Scope:** Detailed multi-page engineering & UX plan for building **Architecture / Blueprint Mode** directly inside `verbinal-code`.  
**External Grammar Reference:** [PSL — Pseudo-Specification Language (`szautkin/psl`)](https://github.com/szautkin/psl)

---

## Executive Summary

Today, **Verbinal Code** reads an existing Git repository and projects it into a 3D spatial map (`Code → ParserKit → CodeGraph → 3D Shapes`).  
**Architecture / Blueprint Mode** completes the inverse half of that thesis: starting from a **brand-new empty project** (or adding a new feature to an existing repo), a human or AI assistant arranges **connected 3D architectural shapes into a chain**, where:

1. **Each shape archetype** carries a **dedicated System Prompt** defining its architectural discipline (grounded in **PSL** constructs such as `TRIGGER`, `ROUTE`, `FUNCTION`, `SERVICE`, `ENTITY`, `REPOSITORY`, `STATE MACHINE`, `COMPONENT`).
2. **Each placed shape instance** carries the **user’s or MCP agent’s specific intent** (*what* should be built) plus explicit **Design by Contract** clauses (`REQUIRES`, `ENSURES`, `INVARIANT`, `ERROR AT`).
3. **Connecting shapes into a chain** compiles deterministically — from a **single canonical JSON source of truth** (`.verbinal-code/architecture.json`) — into:
   - Human-readable, git-tracked **PSL specification files** (`spec/flows/*.psl`, `spec/interfaces/contracts.psl`, `spec/modules/*.psl`)
   - Executive architecture docs & a topologically ordered **AI Implementation Plan** (`spec/ARCHITECTURE.md`, `spec/IMPLEMENTATION_PLAN.md`)
   - Live Verbinal Code **`DependencyRuleSet`** guardrails and a playable **`CodeFlow`** walkthrough
   - Structured **MCP Build Packets** (`get_build_plan`, `get_build_packet`) that any external AI coding agent can later consume to build the project in *any* stack.

![Original Sign-Up Chain Concept — Triangle (Entry) → Rectangle (Validate) → Cylinder (Account Store) → Diamond (Load Dashboard)](./sketch-signup-chain.jpg)

---

## Locked Architectural Decisions

| # | Decision | Rationale |
| :-: | :--- | :--- |
| **1** | **Built directly inside `verbinal-code` (Strict DRY Reuse)** | Reuse `BoardScene`, `Shaders`, `EdgePass`, `IslandCard`, `CodeFlowPlayer`, `CodeFlowStore`, `DependencyRuleSet`, `SystemGitRunner`, `RepoPaths`, and `MCPServer`. Zero parallel 3D engines or duplicate stores. |
| **2** | **Framework-neutral PSL pseudo-architecture & plan output** | The deliverable of Architecture Mode is a detailed, reviewable, stack-independent pseudo-architecture (`spec/*.psl` + `IMPLEMENTATION_PLAN.md` + MCP Build Packets) — never locked to React, Swift, or Python at design time. |
| **3** | **100% MCP-driven agent execution (No in-app LLM runner)** | Verbinal Code stays a fast, local-first macOS workbench with zero API keys or model lock-in. External AI agents (Antigravity, Claude Code, Codex, etc.) author or consume blueprints through Verbinal Code’s existing session-approved MCP pipeline. |
| **4** | **Extensible Data-Driven Shape Catalog** | Ship **6 core V1 silhouettes** (honoring Verbinal’s `≤ 6 silhouettes` cognitive ceiling), while loading custom project/global shapes from `.verbinal-code/shapes/*.json` and `~/.config/verbinal-code/shapes/*.json`. |
| **5** | **Don Norman + Pragmatic Programmer by Construction** | Affordances, signifiers, natural mappings, forcing-function constraints, DRY single source of truth, orthogonality, Design by Contract, tracer bullets, plain text in Git, and automated broken-window linting are non-negotiable acceptance criteria across every phase. |

---

## Document Map (Multi-Page Plan)

Read in order for full context, or jump straight to a subsystem spec:

| Page | Document | What It Specifies |
| :---: | :--- | :--- |
| **01** | [01-principles-and-ux.md](./01-principles-and-ux.md) | **UX & Engineering Philosophy:** Don Norman’s 7 principles and The Pragmatic Programmer tenets translated into concrete UI rules, failure modes, and acceptance gates. |
| **02** | [02-shape-catalog-and-prompts.md](./02-shape-catalog-and-prompts.md) | **Shape Language & System Prompts:** Exact JSON schema for `ShapeCatalog`, full V1 6-shape palette with production-ready dedicated System Prompts, PSL mappings, port rules, and custom shape extension guide. |
| **03** | [03-data-model-and-psl-compiler.md](./03-data-model-and-psl-compiler.md) | **Data Model, Linter & Compilers:** Canonical `architecture.json` schema, Swift types (`BlueprintModel`, `ShapeCatalog`, `BlueprintStore`), `BlueprintLinter` rules, deterministic `PSLCompiler`, `PlanCompiler`, and `DependencyRuleSet` derivation. |
| **04** | [04-worked-example-signup-chain.md](./04-worked-example-signup-chain.md) | **Worked End-to-End Example:** Your hand-drawn Sign-Up chain (`△ → ▭ → ⌭ → ◇`) traced from `architecture.json` to compiled `.psl` specs, `IMPLEMENTATION_PLAN.md`, and exact MCP `BuildPacket` payloads. |
| **05** | [05-mcp-tools-and-git-workflow.md](./05-mcp-tools-and-git-workflow.md) | **MCP Surface & Sandboxed Git Bootstrap:** Full JSON schemas, validation/rollback guarantees, permission classes, sandbox-safe `GitInit` (reusing `SystemGitRunner`), and the AI agent build consumption protocol. |
| **06** | [06-3d-rendering-and-authoring-ui.md](./06-3d-rendering-and-authoring-ui.md) | **3D Ghost Rendering & Authoring UI:** DRY reuse inventory across `Scene/`, `Render/`, and `Shell/`, ghost-to-solid visual lifecycle, `ShapeDock`, clamped `BlueprintCard`, `NewArchitectureSheet`, and keyboard/a11y ergonomics. |
| **07** | [07-roadmap-and-verification.md](./07-roadmap-and-verification.md) | **Phased Tracer-Bullet Roadmap:** Phases 1–4 task breakdown, file-by-file change manifest, unit/integration/visual QA test matrix, Definitions of Done, risks, and explicit non-goals. |

---

## High-Level System Loop

```mermaid
flowchart LR
    subgraph Create["1. Project Bootstrap"]
        Init["New Architecture Project / init_architecture_project"]
        Git["git init + .verbinal-code/ + initial commit"]
    end

    subgraph Design["2. Visual / MCP Authoring"]
        Canvas["3D Blueprint Canvas + ShapeDock"]
        AgentIn["MCP BlueprintTools"]
        Arch["architecture.json (Single Source of Truth)"]
    end

    subgraph Compile["3. Deterministic Compilation (DRY)"]
        Lint["BlueprintLinter (No Broken Windows)"]
        PSL["spec/*.psl + ARCHITECTURE.md + IMPLEMENTATION_PLAN.md"]
        Rules["DependencyRuleSet + Playable CodeFlow"]
    end

    subgraph Build["4. Later AI Implementation (External Agent)"]
        Packets["MCP: get_build_plan + get_build_packet"]
        Code["Agent writes code in any stack"]
        Converge["WatchController + GitGlow -> Ghost Solidifies + Rules Verified"]
    end

    Init --> Git --> Arch
    Canvas --> Arch
    AgentIn --> Arch
    Arch --> Lint --> PSL
    Arch --> Rules
    PSL --> Packets --> Code --> Converge
    Rules --> Converge
```
