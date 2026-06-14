import SwiftUI

// Repo-viewer shell: the 3D visualizer is the main area; the tree/code tabs are the right
// panel. The board's smallest unit is the function; hovering shows a function (or file) card.
struct ContentView: View {
    @ObservedObject private var model = AppModel.shared
    @State private var hoveredTarget: HoverTarget?
    @State private var hoverPoint: CGPoint = .zero
    @State private var hoveredID: String?

    var body: some View {
        HSplitView {
            ZStack(alignment: .topLeading) {
                BoardViewport(repo: model.repo,
                              functionsByFile: model.functionsByFile,
                              importsByFile: model.importsByFile,
                              callEdges: model.callEdges,
                              externalRefs: model.externalRefs,
                              version: model.sceneVersion,
                              selectedID: model.selectedFocusID,
                              viewMode: model.viewMode,
                              probe: model.probe,
                              onPick: { target in
                                  switch target {
                                  case .function(let f):
                                      model.selectedPath = f.filePath
                                      model.selectedFunction = f
                                      model.selectedFocusID = f.id
                                  case .file(let p):
                                      model.selectedPath = p
                                      model.selectedFunction = nil
                                      model.selectedFocusID = p
                                  case .package(let m, _, _):
                                      model.selectedFocusID = "pkg:\(m)"          // glow this package's import links
                                  case .channel(let c):
                                      model.selectedFocusID = "ch:\(c.rawValue)"  // glow this channel's beams
                                  case nil:
                                      model.selectedPath = nil
                                      model.selectedFunction = nil
                                      model.selectedFocusID = nil
                                  }
                              },
                              onHover: { target, point in
                                  // Coalesce: only publish when the hovered target changes,
                                  // not on every mouse-move pixel (the card anchors to the shape).
                                  let id = target?.hoverID
                                  if id == hoveredID { return }
                                  hoveredID = id
                                  hoveredTarget = target
                                  if target != nil { hoverPoint = point }
                              })
                    .ignoresSafeArea()
                sprayOverlay
                hoverCard
                selectedFileCard
                hud
                if model.repo != nil { viewToggle }
                if model.repo == nil { emptyState }
            }
            .frame(minWidth: 480, minHeight: 400)

            RightPanel(model: model)
        }
        .frame(minWidth: 960, minHeight: 600)
    }

    // The file shown in the pinned, interactive spray card — a file selected directly (clicking a
    // box/slab), not via one of its functions. This is the single card for that file.
    private var pinnedFilePath: String? {
        guard model.selectedFunction == nil, let p = model.selectedPath,
              model.repo?.files.contains(where: { $0.path == p }) == true else { return nil }
        return p
    }

    @ViewBuilder private var hoverCard: some View {
        // Don't float a hover card for the file the pinned spray card already shows (one card, not two).
        if let target = hoveredTarget, !isPinned(target) {
            cardView(for: target)
                .allowsHitTesting(false)
                .position(x: hoverPoint.x, y: max(70, hoverPoint.y - 60))
        }
    }

    private func isPinned(_ t: HoverTarget) -> Bool {
        if case .file(let p) = t { return p == pinnedFilePath }
        return false
    }

    // Graffiti spray tags rendered on each tagged file box. A TimelineView re-projects every
    // frame so labels track the boxes as the camera orbits/pans/zooms. Click-through.
    @ViewBuilder private var sprayOverlay: some View {
        if model.repo != nil, !model.sprays.isEmpty {
            GeometryReader { geo in
                TimelineView(.animation) { _ in
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(model.sprays.keys), id: \.self) { id in
                            if let tag = model.sprays[id], let p = model.probe.project(id, size: geo.size) {
                                SprayLabel(text: tag.text, colorIndex: tag.colorIndex)
                                    .position(p)
                            }
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    // Pinned, interactive card for the selected file — its Spray section lets you paint initials
    // + a color. Anchored bottom-leading so the text field keeps focus while you type.
    @ViewBuilder private var selectedFileCard: some View {
        if let path = pinnedFilePath, let repo = model.repo {
            VStack {
                Spacer()
                HStack {
                    ScreenCard(path: path, repo: repo, model: model)
                    Spacer()
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private func cardView(for target: HoverTarget) -> some View {
        switch target {
        case .function(let f):
            FunctionCard(symbol: f)
        case .file(let p):
            if let repo = model.repo { ScreenCard(path: p, repo: repo) }
        case .package(let m, let ext, let n):
            InfoCard.forPackage(module: m, external: ext, importers: n)
        case .channel(let c):
            InfoCard.forChannel(c)
        }
    }

    private var hud: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Verbinal Code — native macOS · repo viewer")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
            Text("drag: orbit · right-drag: pan · scroll: zoom · F: reset · P: ortho⇄persp · click: focus + spray")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .padding(12)
    }

    // Tools button in the scene: toggle function-level ↔ file-level granularity.
    private var viewToggle: some View {
        VStack {
            HStack {
                Spacer()
                Button {
                    model.toggleViewMode()
                } label: {
                    Label(model.viewMode == .function ? "Functions" : "Files",
                          systemImage: model.viewMode == .function ? "square.stack.3d.up.fill" : "doc.on.doc.fill")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Toggle function-level / file-level view")
            }
            Spacer()
        }
        .padding(12)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 40, weight: .thin))
                .foregroundStyle(.secondary)
            Text("No repository open")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
            Text("Open a git repository to render it as a CAD board.")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            Button {
                model.promptAndLoad()
            } label: {
                Label("Open Folder…", systemImage: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 6)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(28)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
