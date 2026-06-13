import SwiftUI
import AppKit

// Shared app state both the board and the tree read. A singleton so the menu (⌘O) and
// the empty-state button can reach the same instance the views observe.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var repo: RepoModel?
    @Published var tree: [FileTreeNode] = []
    @Published var selectedPath: String?
    @Published var selectedFunction: FunctionSymbol?

    // Functions per file (filled asynchronously after a repo loads); `sceneVersion` bumps
    // whenever the board needs rebuilding (new repo, or extraction finished).
    @Published var functionsByFile: [String: [FunctionSymbol]] = [:]
    @Published var sceneVersion = 0

    private let lastRepoKey = "VerbinalLastRepo"

    private init() {
        if let root = RepoLoader.resolveRepoRoot() ?? lastSavedRoot(),
           let r = RepoLoader.load(root: root) {
            setRepo(r)
        }
    }

    /// Show the folder chooser and load the picked repository.
    func promptAndLoad() {
        NSApp.activate(ignoringOtherApps: true)
        if let root = promptForRepoRoot(), let r = RepoLoader.load(root: root) {
            setRepo(r)
        }
    }

    private func lastSavedRoot() -> String? {
        guard let p = UserDefaults.standard.string(forKey: lastRepoKey) else { return nil }
        return RepoLoader.gitToplevel(of: p)
    }

    private func setRepo(_ r: RepoModel) {
        repo = r
        tree = FileTree.build(from: r.files)
        selectedPath = nil
        selectedFunction = nil
        functionsByFile = [:]
        sceneVersion += 1
        UserDefaults.standard.set(r.root, forKey: lastRepoKey)
        extractFunctions(r)
    }

    private func extractFunctions(_ r: RepoModel) {
        Task.detached(priority: .userInitiated) {
            var map: [String: [FunctionSymbol]] = [:]
            for f in r.files {
                let full = r.root + "/" + f.path
                guard let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
                      let content = String(data: data, encoding: .utf8) else { continue }
                let syms = FunctionExtractor.extract(path: f.path, content: content)
                if !syms.isEmpty { map[f.path] = syms }
            }
            let result = map
            await MainActor.run {
                guard self.repo?.root == r.root else { return }   // ignore stale results
                self.functionsByFile = result
                self.sceneVersion += 1
            }
        }
    }
}
