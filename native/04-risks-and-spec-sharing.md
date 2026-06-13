# 04 · Risks, Tradeoffs & Spec-Sharing

> An honest ledger for the **pure Swift + Metal** choice (over the recommended Rust-core path), plus the mechanism that keeps native and the future web build identical despite sharing no rendering code.

---

## 1. What we knowingly traded

Doc [`04`](../arc-dec/04-research-visualizer-and-native-vs-browser.md) recommended a Rust+wgpu core so the visualizer would be **portable between native and web**. Choosing pure Swift forgoes that. The accepted costs, with mitigations:

| Risk | Severity | Mitigation |
|---|---|---|
| **No rendering code shared with web** — two renderers to build & keep in sync | High | Share the **spec, not the code** (§3): one `glossary/` of geometry params + color tokens + data-model schema both renderers consume. Native ships first; web reuses the spec, not the Swift. |
| **GPU force-directed layout has no easy native home** (the galaxy / living-map mode) | High — *but deferred* | Not in the frozen-treemap wedge. When scheduled, prefer **offline CPU layout + instanced point render** (option 1, [`02 §10`](02-metal-renderer.md)); fall back to Metal compute or a single embedded wgpu module for that one view. |
| **Native text-editing stack is shaky** (TextKit 2; doc 04) | Medium — *deferred* | Drydock is read-only; a source *view* is highlighted `Text`. The risk only bites if the full editor vision returns; revisit CodeEditTextView / a custom layout engine then. |
| **Solo bandwidth** — one person across layout, Metal, analysis, git, UI | Medium | Thin demoable slices ([`03`](03-roadmap-solo.md)); lean on Apple frameworks + MIT crates; each slice shippable; Claude pairs on the Metal-heavy parts. |
| **libgit2 licensing** (GPL-with-linking-exception) | Low | Compatible for an app that links it; or shell to `git` via `Process` (no link) for history. Confirm before any closed-source distribution. |
| **libavoid licensing** (LGPL) for routing | Low | Dynamic-link to satisfy LGPL, or use the Swift grid-A* fallback. Only relevant at [N7+](03-roadmap-solo.md). |
| **Two-renderer visual drift** | Medium | Render-snapshot baselines on *both* sides generated from the same `glossary/` fixtures; a shared "reference scene" JSON both render and diff against. |

The single biggest deferred risk — GPU layout — is **structurally avoided** by the product's own "layout must never move" constraint (doc 06 / EvoStreets). A map we *want* frozen doesn't need a live force simulation. That alignment is why the pure-Swift wedge is viable.

## 2. What we gained by going native

Not just costs — the choice buys things the web PWA and the GPUI path cannot:

- **Real accessibility for free** — SwiftUI chrome + the `NSOutlineView` boring mode give a genuine screen-reader floor. (GPUI has none — "far beyond 1.0"; the browser needs bespoke ARIA work.)
- **Local-first, no tokens, no rate limits** — read any repo's `.git` directly; history is `git log`, not a metered GitHub API. The web plan spends real effort on API cost strategy; native deletes that line item.
- **The superpower track** ([`03`](03-roadmap-solo.md)) — FSEvents, **real LSP servers**, Claude Code hooks, fog-of-war on your actual working repo. This is literally doc 04's "what a PWA cannot do" list, and it's the path to the doc-06 living map.
- **Native tooling is better than its WASM twin** — tree-sitter, oxc, libgit2 run as native libraries; GCD/Swift Concurrency replaces the Web-Worker + SharedArrayBuffer + COOP/COEP machinery.
- **No webview, no wrapper** — a native app with a Metal engine, honoring the project's long-standing "no wrappers" stance.

## 3. The bridge: share the spec, not the code

Pure Swift means the Swift renderer and the (future) three.js renderer share zero rendering code. To stop them drifting into two different-looking products, factor the **design contract** into an implementation-neutral folder both consume:

```
glossary/                         # implementation-neutral, version-controlled
  glyphs.json        # per code-element: shape class, base dims, material, ports, badges
  colors.json        # token palette: Okabe-Ito kinds, APWA utility lines, Blueprint hues
  strata.json        # sky/surface/underground rules, section-view depths
  data-model.schema.json   # RepoModel, FileMeta, FunctionRow, Commit, Delta, PRDiff
  reference-scenes/  # canonical JSON scenes → snapshot-tested by BOTH renderers
```

- **Native** decodes `glossary/*.json` into `Core/glossary` types and renders from them. **Web** imports the same JSON into TS types.
- The numbers that define the look — prism height-per-LOC, region padding, hue tokens, edge-line weight, dash periods — live here, **not** hard-coded in either renderer.
- `reference-scenes/` are the cross-renderer truth: each is a fixed `RepoModel`+camera; both renderers produce a snapshot; a visual-diff job flags divergence. This is the only practical guard against "the Mac app and the web app slowly stopped matching."

The glossary content is a direct transcription of [`../arc-dec/visual-spec-react-express/07–09`](../arc-dec/visual-spec-react-express/) into parameters. Build `glossary/glyphs.json` + `colors.json` alongside [N2/N4](03-roadmap-solo.md) (you're encoding those numbers anyway); the rest follows when web starts.

## 4. Proposed addition to the decisions ledger

For consistency with [`../SESSION.md`](../SESSION.md)'s ledger, when this plan is accepted, append:

| # | Decision | Where |
|---|----------|-------|
| 12 | Native track = **pure Swift + Metal**, native-first/visual-first, solo build; web becomes a separate sibling | native/ |
| 13 | The hard GPU-force-layout mode is **deferred**; the frozen-treemap wedge needs no GPU layout, making pure Metal solo-tractable | native/02 |
| 14 | Native & web share the **spec** (`glossary/` + data-model + reference scenes), not rendering code | native/04 |

(I'll make that edit to `SESSION.md` only on your say-so — leaving the narrative log untouched by default.)
