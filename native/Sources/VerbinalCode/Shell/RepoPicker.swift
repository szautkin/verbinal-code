import AppKit

// Folder chooser used when no repo is resolvable from cwd/args/env — e.g. when run from
// Xcode, whose working directory is DerivedData, not your repo. A first sliver of the
// RepoPicker from the roadmap; lets "open in Xcode → Cmd-R" work with zero scheme config.
@MainActor func promptForRepoRoot() -> String? {
    guard let url = runRepoPanel(message: "Choose a git repository to visualize", at: nil) else { return nil }
    let root = RepoLoader.gitToplevel(of: url.path) ?? url.path
    var grantURL = url
    if root != url.path {
        // The sandbox grant covers only the folder the user PICKED — but git reads, the FSEvents watcher,
        // and the committable `.verbinal-code/` writes all happen at the repo TOPLEVEL. A sandboxed app
        // cannot mint a bookmark for a folder the user didn't pick, so when they chose a SUBFOLDER,
        // re-prompt once, pre-targeted at the toplevel. Declining falls back to the subfolder grant
        // (degraded under sandbox — identical to the old behaviour).
        if let topURL = runRepoPanel(message: "Grant access to the repository root “\((root as NSString).lastPathComponent)” — the folder containing .git",
                                     at: URL(fileURLWithPath: root, isDirectory: true)),
           topURL.path == root || RepoLoader.gitToplevel(of: topURL.path) == root {
            grantURL = topURL
        }
    }
    // Persist a security-scoped bookmark so the live watcher + in-repo writes hold access in the
    // sandboxed build across relaunches.
    RepoAccess.rememberBookmark(for: grantURL, root: root)
    return root
}

@MainActor private func runRepoPanel(message: String, at dir: URL?) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Open Repo"
    panel.message = message
    if let dir { panel.directoryURL = dir }
    guard panel.runModal() == .OK else { return nil }
    return panel.url
}
