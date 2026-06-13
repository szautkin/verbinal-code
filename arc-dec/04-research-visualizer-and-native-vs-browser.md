# Research: The Visualizer (three.js-class) & Pure-Native macOS vs Browser — No Wrappers

> Companion to [01-vision-code-editor-tree-nav.md](01-vision-code-editor-tree-nav.md) · Researched 2026-06-12 (web sources)
> Constraint set: high-quality GPU visualizer (three.js or similar) in the left panel, expandable to fullscreen; right panel = code workspace; functions **and variables** indexed; **no wrappers** (no Electron, no Tauri/webview shells) — so the platform choice is *pure web (PWA)* vs *pure native macOS*.

---

## Part I — GPU visualizer technology (10k–500k nodes)

### three.js ecosystem (2026 state)

- **three.js core:** MIT, monthly releases. **WebGPURenderer** is the strategic direction with automatic WebGL2 fallback; usable in production in 2026 but not yet at full parity — plan the WebGL2 fallback regardless. **TSL** (Three.js Shading Language) compiles one shader source to both WGSL and GLSL — custom node/edge shaders written once run on both backends. `InstancedMesh`/`BatchedMesh` handle 100k–1M simple instances in a single draw call at 60fps; **rendering is never the bottleneck for graphs — layout, picking, and labels are.** https://threejs.org/manual/en/webgpurenderer.html
- **3d-force-graph / react-force-graph (vasturiano):** MIT, lovely DX, but CPU d3-force layout — degrades ~5k nodes/7k links; a 117k-node attempt crashed WebGL. **Prototype-only; not viable at our scale.** https://github.com/vasturiano/3d-force-graph
- **react-three-fiber v9:** mature, React 19, perf parity with vanilla three.js; keep the hot render loop outside React state.
- **anvaka / Software Galaxies / ngraph:** rendered npm's ~1M packages in-browser as 3D point sprites. Lessons: **precompute layout offline** (`ngraph.offline.layout`; C++ `ngraph.native` for huge graphs), render points/instances not meshes, search/indexing degrades before rendering does. Million-node browser graphs are proven (also the Carina paper, WWW'17). https://anvaka.github.io/pm/

### GPU-native layout + render

- **cosmos.gl** (formerly @cosmograph/cosmos) — **the standout.** Entire force simulation **and** rendering run in GPU shaders, no CPU layout. Demonstrated **475,448 nodes / 1,014,134 edges** interactive (CPU force libs choke ~100k). v3.0 (2025) moved regl → luma.gl (WebGL2); built-in GPU picking/hover; **OpenJS Foundation incubation project** (governance/longevity signal). **MIT.** Caveats: 2D layout only; WebGL2-only today (luma.gl gives a WebGPU path); bounded layout space artifacts past ~1M nodes. https://github.com/cosmosgl/graph
  - ⚠️ **Cosmograph the app/components is CC BY-NC** (commercial license required) — use MIT cosmos.gl directly, not Cosmograph components. https://cosmograph.app/licensing/
- **deck.gl:** MIT, millions of points proven, excellent GPU picking; graph support is the community `@deck.gl-community/graph-layers` (less momentum). Better as a substrate than a graph solution.
- **PixiJS v8:** MIT, dual WebGL/WebGPU, strictly 2D, no layout — cosmos.gl already did the work.
- **Sigma.js v3:** MIT, fine to ~10k nodes / 100k edges, CPU ForceAtlas2 falls off past ~50k edges — **below our ceiling** (revises the earlier Stack-A suggestion in [03](03-research-tech-stack.md)).
- **WebGPU compute future:** GraphWaGu (research) ran Fruchterman-Reingold + Barnes-Hut fully in WebGPU compute; expect cosmos-class engines to migrate. Nothing production ships it yet.

### Code-visualization prior art & 2D-vs-3D evidence

- **CodeCity (software-city metaphor):** the rare rigorous *positive* 3D result — ICSE 2011 controlled experiment: **+24% task correctness, ~12% faster** vs Eclipse+Excel. Why it worked: **stable spatial layout, landmarks, locality**. Caveat: comprehension/metric tasks vs a weak baseline, not daily navigation.
- **Ware & Mitchell:** 3D's order-of-magnitude path-tracing advantage requires **stereo and/or kinetic depth (motion)** — *static monoscopic 3D on a flat monitor performs no better than 2D* and pays occlusion/depth-ambiguity/text-legibility/disorientation taxes. Navigation-precision tasks favor 2D; practitioners converge on 2D hierarchical idioms (speedscope icicles, GitHub Next circle packing).
- **speedscope:** custom WebGL flame/icicle layer, 60fps on 100MB+ profiles (Figma uses it). For **hierarchical** data (file trees, call trees), GPU-rendered icicle/treemap views scale further and read better than node-link: millions of rectangles, zero occlusion, perfect text placement. https://jamie-wong.com/post/speedscope/
- **Verdict:** default the daily-driver visualizer to **2D with semantic zoom**; ship the **3D "galaxy" view as a secondary overview mode** with deterministic layouts (landmark stability — the CodeCity lesson) and slow auto-rotation (kinetic depth — the Ware lesson). three.js remains the engine for both.

### Interaction at scale (all solved in the browser)

- **Picking/hover at 100k+:** GPU color-ID picking (cosmos.gl built-in; deck.gl framework-level; three.js color-buffer or three-mesh-bvh). Never CPU-raycast per mousemove.
- **Labels:** **troika-three-text** (MIT) — SDF atlas, worker layout, thousands of simultaneous labels; at 100k nodes show top-N labels per zoom (importance-ranked). Nobody renders 100k legible labels; the answer is LOD, not throughput. https://protectwise.github.io/troika/troika-three-text/
- **Semantic zoom/LOD:** cluster-aggregate at low zoom (directories/communities as super-nodes), fade edges by density, sprite→mesh swap near camera.
- **Expand-to-fullscreen panel:** trivial — CSS transition + `renderer.setSize()` on transition end. Not a deciding factor on any platform.

---

## Part II — Pure native macOS: what it actually takes (2025–2026)

### The Swift/AppKit text stack is shakier than it looks

- **TextKit 2:** four-plus years in, still problematic for editor-grade use — unstable document-height estimation, jittery scrolling, viewport bugs; STTextView's author has filed 23+ radars and concludes it "might not be the best tool for text layout." `NSTextView` silently falls back to TextKit 1 when touched wrong. **Nobody serious trusts it raw.** https://blog.krzyzanowskim.com/2025/08/14/textkit-2-the-promised-land/
- **STTextView** (krzyzanowskim): the best living TextKit 2 code view — very active (v2.3.10 Apr 2026) — but **dual-licensed GPLv3 / paid commercial**. https://github.com/krzyzanowskim/STTextView
- **CodeEdit stack** (MIT, active): CodeEditSourceEditor + CodeEditTextView (which **bypasses TextKit 2 entirely** with its own layout engine — telling) + CodeEditLanguages. The strongest open-source Swift editor effort: 22.9k stars, ~32 contributors — **still alpha after 4 years**. https://github.com/CodeEditApp
- **Runestone:** iOS-first, Catalyst-untested — not a real macOS option.
- **ChimeHQ glue** (SwiftTreeSitter, Neon highlighting, LanguageClient/LanguageServerProtocol): canonical but essentially **single-maintainer**; the LSP lib doesn't implement the full 3.x spec.
- **Proof points:** **Nova** (Panic) — shipped, commercial, alive but slow-cadence, 1–2 devs, public "is it dead?" anxiety. **Chime** 3.0 rewrite by an experienced solo dev: "mostly non-functional." **CotEditor**: healthy, but plain-text on the classic Cocoa text system. **Floor estimate: ~2 experienced Mac engineers × 18 months for a credible editor core alone.**

### Native 3D: the visualizer has no home

- **SceneKit: deprecated at WWDC 2025** — docs marked deprecated, critical-bug-only maintenance, migrate-to-RealityKit session. Starting new work on it in 2026 = starting on a dead framework. https://developer.apple.com/videos/play/wwdc2025/288/
- **RealityKit:** Apple's only supported high-level 3D engine now; AR/spatial-shaped — no graph/data-viz idioms, no SDF-text-at-scale, no 500k-instance picking framework; on macOS you even write your own orbit camera. Simultaneously overkill and underpowered.
- **Metal directly:** instanced rendering is easy; *everything else* is bespoke (GPU Barnes-Hut layout in Metal compute, color-ID picking, Core Text → SDF atlas, camera/LOD, a11y). **No notable open-source graph-viz-on-Metal library exists** (verified).
- **The one comparable native project — GraphPU** (Rust + wgpu, million-node 3D graphs): **18 GPGPU kernels, a team of 4, a custom wgpu fork** for missing float atomics; GPU debugging was the dominant pain. That is the realistic floor for a native cosmos.gl equivalent. https://latentcat.com/en/blog/building-graphpu
- **Verified: there is no native three.js equivalent on macOS.** The three.js-class developer experience does not exist outside the browser.

### Rust-native (no webview — still "no wrapper")

- **Zed hit 1.0 April 29, 2026** (macOS/Windows/Linux) — but the timeline is the lesson: the Atom/tree-sitter founders took **~3 years to a macOS preview, ~6 years + $42M to 1.0**.
- **GPUI:** Apache-2.0, still pre-1.0, git-dependency-only, breaking changes, roadmap serves Zed. **Accessibility: editing still unusable with VoiceOver; AccessKit integration is "far beyond 1.0."**
- **gpui-component** (Longbridge, Apache-2.0, 11.7k★, v0.5.1 Feb 2026): 60+ components incl. a **code editor with LSP + tree-sitter, stable to ~200k lines**, docking, virtualized tables — ships in production at Longbridge. The 2026 shortcut that makes Rust-native plausible for a small team. https://github.com/longbridge/gpui-component
- **wgpu:** production-ready (ships in Firefox/Servo/Deno; backs Bevy). Strategic property: **one visualizer codebase runs native (Metal) and in-browser (WebGPU/WebGL2)** — the only path where visualizer code is portable between native and web.
- **Makepad** 1.0 (May 2025, MIT): native+wasm from one codebase, but undocumented DSL, no a11y, tiny team — too risky. Slint/Iced/egui: **no production code editor exists on any of them** (Lapce built its own framework, Floem — itself the signal).

### Distribution & economics (native)

Direct distribution (Developer ID + notarization, $99/yr) is the norm for dev tools — **no sandbox** (critical: an editor spawns LSP servers/shells and watches arbitrary dirs; the Mac App Store requires sandboxing and takes 15–30%). Sparkle 2 for updates. Nova proves macOS-only paid editors are viable-but-niche; Zed treated macOS-only as a launch stage and was pulled to Linux/Windows within ~2 years.

### Pure web PWA (the no-wrapper browser path)

- **vscode.dev is the existence proof** of an installable editor-grade PWA: File System Access API for local folders (**Chromium-only** for directory pickers; Safari/Firefox have OPFS only), Window Controls Overlay for native-feeling chrome, dock icon, offline.
- **What a PWA cannot do:** spawn local processes — so **no local language servers**; language intelligence = WASM/worker-hosted (the full TS language service runs in a worker today — vscode.dev/TS Playground), pre-built SCIP indexes shipped to the client, or an *optional* local helper daemon over WebSocket (an add-on, not a wrapper). Native file-watching/IO performance is also lower.

---

## Part III — Effort comparison & synthesis

| Path | Team × time to credible v1 | Visualizer | Editor core | Gives up |
|---|---|---|---|---|
| **(a) Pure Swift/AppKit + Metal** | **3–5 engineers (incl. 1 graphics specialist) × 18–30 months** | Hand-rolled Metal (GraphPU = 4-person floor); SceneKit dead | TextKit 2 untrustworthy; CodeEdit alpha after 4 yrs; STTextView GPL/commercial | All non-Mac users, web distribution, the entire three.js/cosmos ecosystem, hiring pool |
| **(b) Rust/GPUI (+ wgpu viz)** | **2–4 Rust engineers × 12–24 months** (derisked by gpui-component) | wgpu custom build — hard but portable to web later | gpui-component editor (LSP+tree-sitter, ~200k lines) | Screen-reader a11y (none, "far beyond 1.0"), framework stability, AppKit conventions |
| **(c) Pure web PWA** | **1–3 engineers × 3–6 months** | three.js WebGPU + cosmos.gl + troika + custom WebGL icicle — all MIT, all solved | CodeMirror 6 | Local process spawning (LSP → WASM/worker/SCIP/optional daemon), non-Chromium folder access, last 10–20% of native feel |

**Bottom line:** the two stated differentiators — the GPU visualizer and the indexed nav trees — live overwhelmingly in the web ecosystem. The browser's two hardest problems (GPU force layout at 500k nodes, SDF text at scale) are **solved MIT libraries**; natively they are multi-engineer-year rebuilds on top of a deprecated (SceneKit) or wrong-shaped (RealityKit) stack, and the Swift text story is independently shaky. A pure web PWA is an order of magnitude cheaper to a strong v1 and is not a wrapper. If native ever becomes mandatory, the **wgpu/Rust route preserves optionality** (one visualizer codebase, native + web) — the Swift route does not.
