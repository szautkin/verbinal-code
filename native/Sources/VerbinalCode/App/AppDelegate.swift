import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        // Expose the app's actions over MCP — opt-in, persisted (starts only if the user enabled it).
        AppModel.shared.startMCPIfEnabled()

        let content = NSHostingView(rootView: ContentView())
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Verbinal Code"
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(content)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.flushOverlaySave()   // commit any debounced slab/overlay edit before quitting
        AppModel.shared.mcpService?.stop()
        AppModel.shared.stopWatching()
    }

    // Losing focus (e.g. switching to Xcode to ⌘R) flushes any pending overlay edit — so a debounced slab
    // change survives even an abrupt relaunch that never delivers applicationWillTerminate.
    func applicationDidResignActive(_ notification: Notification) {
        AppModel.shared.flushOverlaySave()
    }

    @MainActor @objc private func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Settings — AI Integration"
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: MCPSettingsView(model: .shared))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor @objc private func openFolder() {
        AppModel.shared.promptAndLoad()
    }

    @MainActor @objc private func saveFile() {
        switch AppModel.shared.document.save() {
        case .externalConflict:
            let alert = NSAlert()
            alert.messageText = "This file changed on disk"
            alert.informativeText = "It was modified outside the editor. Reload from disk (losing your edits) or keep editing?"
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Reload from Disk")
            if alert.runModal() == .alertSecondButtonReturn { AppModel.shared.document.reloadFromDisk() }
        case .failed(let message):
            let alert = NSAlert()
            alert.messageText = "Couldn't save"
            alert.informativeText = message
            alert.runModal()
        case .saved, .noChange, .noFile:
            break
        }
    }

    @MainActor @objc private func exportBoardImage() { AppModel.shared.exportBoardImage() }
    @MainActor @objc private func reanalyzeRepo() { AppModel.shared.reanalyze() }

    // Enable Save only when there are unsaved edits; Export only when a repo is loaded (the standard
    // Edit items validate themselves through the responder chain on the text view).
    @MainActor @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(saveFile) { return AppModel.shared.document.isDirty }
        if item.action == #selector(exportBoardImage) { return AppModel.shared.repo != nil }
        return true
    }

    @MainActor private func buildMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Verbinal Code",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File menu
        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileItem.submenu = fileMenu
        let open = NSMenuItem(title: "Open Folder…", action: #selector(openFolder), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)
        let save = NSMenuItem(title: "Save", action: #selector(saveFile), keyEquivalent: "s")
        save.target = self
        fileMenu.addItem(save)
        fileMenu.addItem(.separator())
        let export = NSMenuItem(title: "Export Board Image…", action: #selector(exportBoardImage), keyEquivalent: "e")
        export.keyEquivalentModifierMask = [.command, .shift]
        export.target = self
        fileMenu.addItem(export)
        fileMenu.addItem(.separator())
        // Re-analyze: re-extract from source, ignoring the cached snapshot — the fix when the board shows
        // stale/wrong functions after a source change or an analyzer update.
        let reanalyze = NSMenuItem(title: "Re-analyze Repo", action: #selector(reanalyzeRepo), keyEquivalent: "r")
        reanalyze.target = self
        fileMenu.addItem(reanalyze)

        // Edit menu — standard responder-chain editing actions reach the focused text view; ⌘Z/⌘⇧Z
        // drive NSTextView's native undo (the editor sets allowsUndo = true).
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        // Find — routes to the text view's NSTextFinder (the editor sets usesFindBar = true).
        let findSel = #selector(NSTextView.performTextFinderAction(_:))
        let find = NSMenuItem(title: "Find…", action: findSel, keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        editMenu.addItem(find)
        let findNext = NSMenuItem(title: "Find Next", action: findSel, keyEquivalent: "g")
        findNext.tag = NSTextFinder.Action.nextMatch.rawValue
        editMenu.addItem(findNext)
        let findPrev = NSMenuItem(title: "Find Previous", action: findSel, keyEquivalent: "G")
        findPrev.tag = NSTextFinder.Action.previousMatch.rawValue
        editMenu.addItem(findPrev)

        NSApp.mainMenu = mainMenu
    }
}
