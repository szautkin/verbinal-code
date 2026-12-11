import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var window: NSWindow!
    /// "An assistant wants to start a session" — shown whenever one asks (agent transparency, A2).
    private var sessionApprovalWindow: SessionApprovalWindow?
    /// "Pending Changes" — an assistant's changes waiting for the person (agent transparency, B).
    private(set) var pendingChangesWindow: PendingChangesWindow?
    private var helpWindow: NSWindow?
    private var recentMenu: NSMenu?
    private var viewBarMenu: NSMenu?
    private var subs = Set<AnyCancellable>()

    /// Finder "Open With", a folder dropped on the DOCK icon, or `open -a VerbinalCode <path>` — all
    /// deliver URLs here once the bundled app declares `public.folder` in CFBundleDocumentTypes
    /// (Packaging/Info.plist; the bare SwiftPM dev binary has no Info.plist, so only the
    /// in-window drop works there). Routes through the same guarded open as a window drop.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        AppModel.shared.openDroppedFolder(url)
    }

    /// Back from the terminal or another editor: a stage or a commit there changes what the git glow shows.
    func applicationDidBecomeActive(_ notification: Notification) { AppModel.shared.scheduleGitRefresh() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ActivityFeeds.shared.start(model: AppModel.shared)   // first: the activity bar hears the launch load too
        buildMenu()
        // Decide (and log) git availability off the main thread now, not on the first repo open.
        Task.detached(priority: .utility) { _ = SystemGitRunner.isAvailable }
        // Expose the app's actions over MCP — opt-in, persisted (starts only if the user enabled it). Assistants must
        // ask for a session first; the approval window answers for the person.
        sessionApprovalWindow = SessionApprovalWindow(approvals: .shared)
        pendingChangesWindow = PendingChangesWindow(queue: .shared)
        // Session logs: closed ones past 10 days (or past 10 MB in all) go; an open session's never does.
        SessionLogStore.shared.applyRetention(isOpen: { SessionApprovals.shared.approval(for: $0) != nil })
        AppModel.shared.startMCPIfEnabled()

        // The Terms gate (Verbinal's) covers the app until the person accepts the current Terms of Use.
        let content = NSHostingView(rootView: TermsGated(legal: .shared) { ContentView() })
        window = NSWindow(
            // Generous first canvas (fits a 1440×900 laptop with margin): the 3-D board is the product —
            // at 1100×720 minus the right panel it opened as a ~760pt squarish porthole. Autosaved frame
            // (below) still wins for anyone who has resized.
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 850),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Verbinal Code"
        window.identifier = NSUserInterfaceItemIdentifier(PointableID.Window.main.identifier)   // the pointer's main window
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = content
        // The IDE chassis: a real unified NSToolbar (fixed items that disable, never reflow) and a
        // document-style subtitle carrying the open repo's name.
        window.toolbar = AppToolbarController.shared.makeToolbar()
        window.toolbarStyle = .unified
        // The toolbar is AppKit's, outside the gate: hidden while the Terms wait, back once they are accepted.
        TermsGateChrome.apply(accepted: LegalAgreementService.shared.hasAcceptedCurrent, to: window)
        LegalAgreementService.shared.$acceptedVersion
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in TermsGateChrome.apply(accepted: LegalAgreementService.shared.hasAcceptedCurrent, to: self?.window) }
            .store(in: &subs)
        AppModel.shared.$repo
            .receive(on: RunLoop.main)
            .sink { [weak self] r in self?.window?.subtitle = r.map { ($0.root as NSString).lastPathComponent } ?? "" }
            .store(in: &subs)
        window.center()
        window.setFrameAutosaveName("VerbinalMainWindow")   // restore size/position across launches (else re-centers every time)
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

    @MainActor @objc private func showSettings() { SettingsWindowController.shared.show() }

    @MainActor @objc private func newArchitectureProject() { NewArchitectureWindow.shared.show() }
    @MainActor @objc private func addArchitectureToRepository() { AddArchitectureWindow.shared.show() }
    @MainActor @objc private func clearArchitecture() { ClearArchitecturePrompt.show() }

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
    // Edit items validate themselves through the responder chain on the text view). Close Repository
    // only applies to the MAIN window with a repo open — a reflexive ⌘W inside Settings/Help must not
    // tear down the session. Save As needs an open file. Add Architecture needs an open repository without one.
    @MainActor @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(addArchitectureToRepository) { return AppModel.shared.canAddArchitectureToRepository }
        if item.action == #selector(clearArchitecture) { return AppModel.shared.canClearBlueprint }
        if item.action == #selector(saveFile) { return AppModel.shared.document.isDirty }
        if item.action == #selector(saveFileAs) { return AppModel.shared.document.path != nil }
        if item.action == #selector(exportBoardImage) { return AppModel.shared.repo != nil }
        if item.action == #selector(closeRepository) {
            return AppModel.shared.repo != nil && (NSApp.keyWindow === window || NSApp.keyWindow == nil)
        }
        return true
    }

    @MainActor private func buildMenu() { NSApp.mainMenu = makeMainMenu() }

    /// The app's menu bar, built — what `buildMenu` installs, and what InteractionMatrixTests walks: every item must be
    /// in docs/agent-ui-parity.md's matrix, with its tool or why it is the person's alone.
    @MainActor func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        let about = NSMenuItem(title: "About Verbinal Code", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        // The rest of the standard app menu — what Verbinal (a SwiftUI app) gets from macOS, so both feel the same.
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp?.servicesMenu = services.submenu   // NSApp is nil when a test builds the menu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Verbinal Code", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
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
        let newArch = NSMenuItem(title: "New Architecture Project…", action: #selector(newArchitectureProject), keyEquivalent: "N")
        newArch.target = self
        fileMenu.addItem(newArch)
        // The same plan for the repository that is open, saved in it: no new folder, no new project.
        let addArch = NSMenuItem(title: "Add Architecture to This Repository…", action: #selector(addArchitectureToRepository), keyEquivalent: "")
        addArch.target = self
        fileMenu.addItem(addArch)
        // Empties it (parts, wires, foundations, flows), to start again; asks first, and Undo brings it back.
        let clearArch = NSMenuItem(title: "Clear Architecture…", action: #selector(clearArchitecture), keyEquivalent: "")
        clearArch.target = self
        fileMenu.addItem(clearArch)
        // Open Recent ▸ — populated fresh from the ProjectStore each time it opens (menuNeedsUpdate).
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recents = NSMenu(title: "Open Recent")
        recents.delegate = self
        recents.autoenablesItems = false   // else AppKit re-enables the disabled placeholder (ClosureMenuItem always responds)
        recentItem.submenu = recents
        recentMenu = recents
        fileMenu.addItem(recentItem)
        let close = NSMenuItem(title: "Close Repository", action: #selector(closeRepository), keyEquivalent: "w")
        close.target = self
        fileMenu.addItem(close)
        // Close the KEY window (Settings/Help) — without this, cmd-W in Settings closed the repo session.
        let closeWin = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "W")
        fileMenu.addItem(closeWin)
        fileMenu.addItem(.separator())
        let save = NSMenuItem(title: "Save", action: #selector(saveFile), keyEquivalent: "s")
        save.target = self
        fileMenu.addItem(save)
        let saveAs = NSMenuItem(title: "Save As…", action: #selector(saveFileAs), keyEquivalent: "S")
        saveAs.target = self
        fileMenu.addItem(saveAs)
        // Auto-save: raw idle-writes of the code buffer (⌘S stays the format-and-save). Checkmark
        // reflects the persisted pref; ClosureMenuItem re-reads state each time the menu opens.
        fileMenu.addItem(ClosureMenuItem("Auto-Save Code Edits",
                                         state: { AppModel.shared.autosaveCodeEdits ? .on : .off }) {
            AppModel.shared.autosaveCodeEdits.toggle()
        })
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
        // Delete: the standard Edit item (⌫ is the key). On the board it removes the selected slab — never a file.
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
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
        let replace = NSMenuItem(title: "Find and Replace…", action: findSel, keyEquivalent: "f")
        replace.keyEquivalentModifierMask = [.command, .option]
        replace.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        editMenu.addItem(replace)
        let useSel = NSMenuItem(title: "Use Selection for Find", action: findSel, keyEquivalent: "e")
        useSel.tag = NSTextFinder.Action.setSearchString.rawValue
        editMenu.addItem(useSel)
        // Project-wide search (the Search tab) — ⇧⌘F, the muscle-memory shortcut everywhere else.
        let findAll = ClosureMenuItem("Find in Project…") { AppModel.shared.openProjectSearch() }
        findAll.keyEquivalent = "f"
        findAll.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(findAll)

        // Structure editing — routed through the responder chain to the Code panel's EditorTextView
        // (items validate/disable when the editor isn't focused or the language has no line comments).
        editMenu.addItem(.separator())
        func editorItem(_ title: String, _ action: Selector, _ key: String,
                        _ mods: NSEvent.ModifierFlags = [.command]) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            editMenu.addItem(item)   // nil target → responder chain (the focused EditorTextView)
        }
        editorItem("Toggle Comment", #selector(EditorTextView.toggleComment(_:)), "/")
        editorItem("Shift Right", #selector(EditorTextView.shiftRight(_:)), "]")
        editorItem("Shift Left", #selector(EditorTextView.shiftLeft(_:)), "[")
        editorItem("Move Line Up", #selector(EditorTextView.moveLineUp(_:)), "[", [.command, .option])
        editorItem("Move Line Down", #selector(EditorTextView.moveLineDown(_:)), "]", [.command, .option])
        editorItem("Duplicate Line", #selector(EditorTextView.duplicateLine(_:)), "d")
        editorItem("Delete Line", #selector(EditorTextView.deleteLine(_:)), "k", [.control, .shift])
        editorItem("Go to Line…", #selector(EditorTextView.goToLine(_:)), "l")
        editorItem("Expand Selection", #selector(EditorTextView.expandSelection(_:)), "\u{F700}", [.option])   // ⌥↑
        editorItem("Shrink Selection", #selector(EditorTextView.shrinkSelection(_:)), "\u{F701}", [.option])   // ⌥↓
        editorItem("Add Next Occurrence", #selector(EditorTextView.addNextOccurrence(_:)), "g", [.control])            // ⌃G (WebStorm)
        editorItem("Select All Occurrences", #selector(EditorTextView.selectAllOccurrences(_:)), "g", [.control, .command])   // ⌃⌘G
        editorItem("Complete", #selector(NSTextView.complete(_:)), " ", [.control])                            // ⌃Space
        editMenu.addItem(.separator())
        // Navigation by the ANALYZER's graph — definition + callers of the identifier at the caret.
        editorItem("Jump to Definition", #selector(EditorTextView.jumpToDefinition(_:)), "j", [.command, .control])
        editorItem("Find Callers", #selector(EditorTextView.findCallers(_:)), "k", [.command, .control])
        editorItem("Rename Symbol…", #selector(EditorTextView.renameSymbol(_:)), "\u{F709}", [.shift])   // ⇧F6
        editorItem("Extract Function…", #selector(EditorTextView.extractFunction(_:)), "m", [.command, .option])   // ⌥⌘M (IntelliJ)

        // View menu — mirrors the toolbar's key toggles; rebuilt fresh on every open (menuNeedsUpdate)
        // so checkmarks always match the model without state-sync plumbing.
        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.delegate = self
        viewItem.submenu = viewMenu
        viewBarMenu = viewMenu

        // Go menu — Verbinal's name and keys: Home on ⌘0 (Verbinal's Landing), the areas on ⌘1…, then the camera verbs.
        let navItem = NSMenuItem()
        mainMenu.addItem(navItem)
        let navMenu = NSMenu(title: "Go")
        navItem.submenu = navMenu
        let homeItem = NSMenuItem(title: "Center & Fit", action: #selector(goHome), keyEquivalent: "0")
        homeItem.target = self
        navMenu.addItem(homeItem)
        navMenu.addItem(.separator())
        for (i, area) in Self.goAreas.enumerated() {
            let item = NSMenuItem(title: area.title, action: #selector(goToArea(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.tag = i
            navMenu.addItem(item)
        }
        navMenu.addItem(.separator())
        // ⌃⌘← like Xcode's Back — ⌘[ belongs to Shift Left, ⌥⌘F to Find and Replace (both above).
        let back = NSMenuItem(title: "Back", action: #selector(navigateBack),
                              keyEquivalent: String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!))
        back.keyEquivalentModifierMask = [.command, .control]
        back.target = self
        navMenu.addItem(back)
        let frame = NSMenuItem(title: "Frame Selection", action: #selector(frameSelection), keyEquivalent: "j")
        frame.target = self
        navMenu.addItem(frame)
        // Zoom the board's camera with the Mac's keys (C1) — sent to what has focus, like ⌘Z, so the board answers.
        navMenu.addItem(withTitle: "Zoom In", action: #selector(BoardMTKView.zoomIn(_:)), keyEquivalent: "+")
        navMenu.addItem(withTitle: "Zoom Out", action: #selector(BoardMTKView.zoomOut(_:)), keyEquivalent: "-")

        // Window menu — the standard one (was missing entirely: no Minimize/Zoom).
        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp?.windowsMenu = windowMenu

        // Help menu — Verbinal's: in-app discovery first (the controls reference the toolbar's "?" shows, and setting
        // up an AI agent), then the web help and a way to report an issue. macOS adds its search field on top.
        let helpItem = NSMenuItem()
        mainMenu.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpItem.submenu = helpMenu
        let controls = NSMenuItem(title: "What Verbinal Code Can Do…", action: #selector(showControlsHelp), keyEquivalent: "")
        controls.target = self
        helpMenu.addItem(controls)
        let connect = NSMenuItem(title: "Connect an AI Agent…", action: #selector(connectAnAgent), keyEquivalent: "")
        connect.target = self
        helpMenu.addItem(connect)
        helpMenu.addItem(.separator())
        let webHelp = NSMenuItem(title: "Verbinal Code Help", action: #selector(openWebHelp), keyEquivalent: "?")
        webHelp.target = self
        helpMenu.addItem(webHelp)
        let report = NSMenuItem(title: "Report an Issue", action: #selector(reportIssue), keyEquivalent: "")
        report.target = self
        helpMenu.addItem(report)
        NSApp?.helpMenu = helpMenu

        return mainMenu
    }

    // Rebuild dynamic menus fresh each time they open — recents from the ProjectStore, View toggles
    // with checkmarks straight off the model (no stale state to sync).
    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
        let m = AppModel.shared
        if menu === recentMenu {
            menu.removeAllItems()
            let titles = RecentProjects.titles(m.recentProjects)   // the toolbar switcher's names, so the two menus agree
            for p in m.recentProjects {
                let item = ClosureMenuItem(titles[p.id] ?? p.name) { AppModel.shared.openRepoFromUI(root: p.repoRoot) }
                item.toolTip = (p.repoRoot as NSString).abbreviatingWithTildeInPath
                menu.addItem(item)
            }
            if m.recentProjects.isEmpty {
                let none = ClosureMenuItem("No Recent Projects") {}
                none.isEnabled = false
                menu.addItem(none)
            }
        } else if menu === viewBarMenu {
            menu.removeAllItems()
            menu.addItem(ClosureMenuItem("Files View", checked: m.viewMode == .file) { if AppModel.shared.viewMode != .file { AppModel.shared.toggleViewMode() } })
            menu.addItem(ClosureMenuItem("Functions View", checked: m.viewMode == .function) { if AppModel.shared.viewMode != .function { AppModel.shared.toggleViewMode() } })
            menu.addItem(.separator())
            for t in [BoardToggle.islands, .plates, .galaxy, .threeD] { menu.addItem(t.menuItem(m)) }
            menu.addItem(.separator())
            for t in [BoardToggle.paradigmHue, .people, .watch] { menu.addItem(t.menuItem(m)) }
            if let root = m.repo?.root {
                let fast = ClosureMenuItem("Faster Git for This Repository", checked: m.fasterGit(root)) {
                    AppModel.shared.setFasterGit(!AppModel.shared.fasterGit(root), for: root)
                }
                fast.toolTip = "Turns on git's untracked cache and its file watcher for this repository — git status in a fraction of the time on a big tree"
                menu.addItem(fast)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Show Inspector", checked: m.inspectorVisible) { AppModel.shared.inspectorVisible.toggle() })
            // The standard View items Verbinal has (macOS adds them to a SwiftUI app's View menu).
            menu.addItem(.separator())
            menu.addItem(withTitle: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "t")
                .keyEquivalentModifierMask = [.command, .option]
            menu.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
                .keyEquivalentModifierMask = [.command, .control]
        }
    }

    /// The right panel's areas, in the Go menu on ⌘1… — as Verbinal puts its areas on ⌘1….
    static let goAreas: [(title: String, tab: AppModel.RightTab)] = [
        ("Files", .files), ("Code", .code), ("Search", .search), ("Legend", .legend),
        ("Selection", .selection), ("History", .history), ("Bases", .bases), ("Slabs", .slabs), ("Flows", .flows),
    ]
    @MainActor @objc private func goToArea(_ sender: NSMenuItem) {
        guard Self.goAreas.indices.contains(sender.tag) else { return }
        let m = AppModel.shared
        if !m.inspectorVisible { m.inspectorVisible = true }
        m.rightTab = Self.goAreas[sender.tag].tab
    }
    @MainActor @objc private func connectAnAgent() { AgentSetupWindow.shared.show() }   // Verbinal's guided setup
    @MainActor @objc private func openWebHelp() { NSWorkspace.shared.open(AppLinks.help) }
    @MainActor @objc private func reportIssue() { NSWorkspace.shared.open(AppLinks.reportIssue) }

    @MainActor @objc private func navigateBack() { AppModel.shared.navigateBack() }
    @MainActor @objc private func frameSelection() { AppModel.shared.frameSelectionOrHome() }
    @MainActor @objc private func goHome() { AppModel.shared.fitWhatIsShown() }   // QA4-05: what is shown, not the load's framing
    @MainActor @objc private func closeRepository() { AppModel.shared.closeRepository() }

    @MainActor @objc private func saveFileAs() {
        let doc = AppModel.shared.document
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.path.map { ($0 as NSString).lastPathComponent } ?? "Untitled.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try SourceFormatter.normalize(doc.text).write(to: url, atomically: true, encoding: .utf8) }   // same bytes cmd-S would write
        catch {
            let a = NSAlert(); a.messageText = "Couldn't save"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }

    /// The standard About panel, fed explicitly (a bare SPM binary has no bundle plist to read): name,
    /// "Version 0.0.1 (build)" from `AppInfo.current` (the packaged app's own stamped plist), the commit it was
    /// built from, the family icon, and the legal notices — MPL-2.0 + the AS-IS/no-liability terms.
    @MainActor @objc func showAbout() {
        let credits = NSMutableAttributedString()
        credits.append(NSAttributedString(
            string: "A live 3-D map of your repository — files, functions, dependencies — with an MCP surface for AI agents.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]))
        if let commit = AppInfo.current.commit {
            credits.append(NSAttributedString(
                string: "Built from commit \(commit)\n\n",
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: 9, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        credits.append(NSAttributedString(
            string: AppInfo.licenseLine + "\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.labelColor]))
        credits.append(NSAttributedString(
            string: AppInfo.asIsNotice + "\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]))
        credits.append(NSAttributedString(
            string: AppInfo.acknowledgements,
            attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.tertiaryLabelColor]))
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: AppInfo.name,
            .applicationVersion: AppInfo.current.marketing,
            .version: AppInfo.current.build,                  // the panel shows "Version 0.0.1 (build)"
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): AppInfo.copyright,
        ]
        if let icon = NSApp.applicationIconImage { options[.applicationIcon] = icon }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    @MainActor @objc private func showControlsHelp() {
        if helpWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),   // the sheet's width; its height follows it
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Verbinal Code Controls"
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: HelpSheet())
            w.isReleasedWhenClosed = false
            w.center()
            helpWindow = w
        }
        helpWindow?.makeKeyAndOrderFront(nil)
    }
}
