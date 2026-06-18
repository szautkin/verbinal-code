import AppKit

// Folder chooser used when no repo is resolvable from cwd/args/env — e.g. when run from
// Xcode, whose working directory is DerivedData, not your repo. A first sliver of the
// RepoPicker from the roadmap; lets "open in Xcode → Cmd-R" work with zero scheme config.
@MainActor func promptForRepoRoot() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Open Repo"
    panel.message = "Choose a git repository to visualize"
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    let root = RepoLoader.gitToplevel(of: url.path) ?? url.path
    // Persist a security-scoped bookmark so the live watcher can hold access in the sandboxed build.
    // (Best for sandbox correctness when the picked folder IS the repo root, the common case.)
    RepoAccess.rememberBookmark(for: url, root: root)
    return root
}
