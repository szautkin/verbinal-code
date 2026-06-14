import SwiftUI

// Repo-viewer shell: the 3D visualizer is the main area; the tree/code tabs are the right
// panel. The board's smallest unit is the function; hovering shows a function (or file) card.
struct ContentView: View {
    @ObservedObject private var model = AppModel.shared
    @State private var hoveredTarget: HoverTarget?
    @State private var hoverPoint: CGPoint = .zero
    @State private var hoveredID: String?
    @State private var hoverClearWork: DispatchWorkItem?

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
                              sprays: model.sprays,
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
                                  if let target {
                                      cancelHoverClear()
                                      // Anchor the card only when the hovered shape changes (not per pixel).
                                      if target.hoverID == hoveredID { return }
                                      hoveredID = target.hoverID
                                      hoveredTarget = target
                                      hoverPoint = point
                                  } else {
                                      // Left all shapes: keep the card briefly so the mouse can reach it.
                                      scheduleHoverClear()
                                  }
                              })
                    .ignoresSafeArea()
                hoverCard
                hud
                if model.repo != nil { viewToggle }
                if model.repo == nil { emptyState }
            }
            .frame(minWidth: 480, minHeight: 400)

            RightPanel(model: model)
        }
        .frame(minWidth: 960, minHeight: 600)
    }

    // The single card. File cards carry the interactive Spray section, so they're hit-testable
    // and held open by a short grace timer that lets the mouse travel from the box onto the card
    // (and stay while you hover it). Other cards are transient, click-through previews.
    @ViewBuilder private var hoverCard: some View {
        if let target = hoveredTarget {
            let isFile = isFileTarget(target)
            cardView(for: target)
                .allowsHitTesting(isFile)
                .onHover { inside in
                    guard isFile else { return }
                    if inside { cancelHoverClear() } else { scheduleHoverClear() }
                }
                .position(x: hoverPoint.x, y: max(90, hoverPoint.y - 70))
        }
    }

    private func isFileTarget(_ t: HoverTarget) -> Bool {
        if case .file = t { return true }
        return false
    }

    private func scheduleHoverClear() {
        guard hoverClearWork == nil else { return }   // idempotent: don't keep pushing the deadline
        let work = DispatchWorkItem {
            hoveredTarget = nil
            hoveredID = nil
            hoverClearWork = nil
        }
        hoverClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func cancelHoverClear() {
        hoverClearWork?.cancel()
        hoverClearWork = nil
    }

    @ViewBuilder private func cardView(for target: HoverTarget) -> some View {
        switch target {
        case .function(let f):
            FunctionCard(symbol: f)
        case .file(let p):
            if let repo = model.repo { ScreenCard(path: p, repo: repo, model: model) }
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
