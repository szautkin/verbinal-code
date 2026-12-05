// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin
import AppKit
import QuartzCore
import Foundation

// Showing the person — Verbinal's UI pointer (canfar-mac MCP/Tools/UIPointerTools.swift and
// AppState+UIPointerTools.swift), for Verbinal Code: an assistant lists what is on screen, points at it, puts hints up,
// selects a tab or a list's entry, opens a folded section, a hidden panel or a window, and opens Settings where
// something is set. It shows and navigates; it never presses a button that acts. Plan: verbinal-tools-parity-plan, D.

/// One element as the tools answer it.
struct UITargetView: Encodable, Sendable, Equatable {
    let id: String
    /// A hand tag: the same across runs, languages and redesigns.
    let stable: Bool
    let kind: String
    let name: String?
    var help: String?
    let screen: String
    var area: String?
    /// The list item it belongs to, by name.
    var item: String?
    let enabled: Bool
    /// A folded section or a menu, shut — or a control whose sheet or popover is not shown: `open_ui` opens it.
    var closed: Bool?
    /// The sheet or popover it opens, by name.
    var opens: String?
    /// A menu's item ticked ✓: the one chosen.
    var checked: Bool?
    /// False when it is scrolled out of sight: a hint brings it into view.
    var inSight: Bool?
    /// x, y, width, height in its window's points — where it lies, for one out of sight.
    let at: [Int]
    /// In sight, but only in part: its window or a scrolling area cuts some of it off (`at` is the part in sight).
    var clipped: Bool?

    init(_ element: UIElement) {
        id = element.id
        stable = element.stable
        kind = element.kind.rawValue
        name = element.name
        help = element.help
        screen = element.screen
        area = element.area
        item = element.item
        enabled = element.enabled
        closed = element.closed ? true : nil
        opens = element.presents
        checked = element.checked ? true : nil
        inSight = element.inSight ? nil : false
        let v = element.inSight ? element.visible : element.frame
        at = [v.minX, v.minY, v.width, v.height].map { Int($0.rounded()) }
        clipped = element.inSight && (element.visible.width < element.frame.width - 1 || element.visible.height < element.frame.height - 1) ? true : nil
    }
}

/// Which elements a call means.
enum UITargetScope {
    enum Kind: String, Codable, Sendable {
        /// The controls a person acts on.
        case interactive
        case text
        /// Everything the person can see.
        case all
    }

    /// The window in front — a sheet over its window, Settings over the app — or every window.
    static func elements(_ snapshot: UISnapshot, window: String?) -> [UIElement] {
        guard window != "all", let front = snapshot.front else { return snapshot.elements }
        return snapshot.elements(in: front.index)
    }

    static func filter(_ elements: [UIElement], kind: Kind, screen: String?, contains: String?) -> [UIElement] {
        let prefix = screen?.lowercased()
        let words = contains.map(UIPointerMatcher.normalise).flatMap { $0.isEmpty ? nil : $0 }
        return elements.filter { element in
            let kindFits = switch kind {
            case .interactive: element.kind.isControl
            case .text: element.kind == .text
            case .all: true
            }
            return kindFits
                && prefix.map(element.screen.lowercased().hasPrefix) ?? true
                && words.map { UIPointerMatcher.normalise(element.id + " " + (element.name ?? "")).contains($0) } ?? true
        }
    }

    enum Match {
        case found(UIElement)
        /// None, or two equally (`several`): what there is, and the closed things it may be behind.
        case missing(candidates: [UIElement], closed: [UIElement], several: Bool)
    }

    /// The one element `target` names — by its id, its name, or words of them — in the window in front, else anywhere
    /// on screen; one scrolled out of sight counts as much as one in sight, and is brought into view. Two equal matches
    /// is a question, not an answer. `preferring`: what the call acts on — sections and menus to open, a list's entries
    /// to select — tried first.
    static func match(_ target: String, in snapshot: UISnapshot, preferring kinds: Set<UIElementKind> = []) -> Match {
        let front = elements(snapshot, window: nil)
        let frontAway = snapshot.front.map { snapshot.outOfSight(in: $0.index) } ?? []
        let everywhere = snapshot.elements + snapshot.outOfSight
        let preferred = kinds.isEmpty ? nil
            : best(target, in: (front + frontAway).filter { kinds.contains($0.kind) })
                ?? best(target, in: everywhere.filter { kinds.contains($0.kind) })
        if let found = preferred ?? best(target, in: front + frontAway) ?? best(target, in: everywhere) {
            return .found(found)
        }
        let targets = front.map(Self.target)
        let candidates = UIPointerMatcher.candidates(targets, for: target).compactMap { t in front.first { $0.id == t.id } }
        let several = [front + frontAway, everywhere].contains { UIPointerMatcher.matches($0.map(Self.target), for: target).count > 1 }
        return .missing(candidates: candidates, closed: Array(front.filter(\.closed).prefix(8)), several: several)
    }

    private static func best(_ target: String, in elements: [UIElement]) -> UIElement? {
        UIPointerMatcher.best(elements.map(Self.target), for: target).flatMap { t in elements.first { $0.id == t.id } }
    }

    /// A control in a list item answers to its words with the item's: "Remove — glaciarius".
    private static func target(_ element: UIElement) -> UIPointerMatcher.Target {
        let words = [element.name, element.item].compactMap { $0 }.joined(separator: " ")
        return .init(id: element.id, label: words, screen: element.screen, control: element.kind.isControl)
    }
}

/// The pointer's state — the hints up, what draws them — and the tools' work. One per app.
@MainActor
final class UIPointerService {
    static let shared = UIPointerService()

    let hints = UIHintStore()
    private(set) lazy var presenter = UIHintPresenter(
        store: hints,
        source: AXElementSource(screenName: { kind, parent, title in UIPointerService.screenName(kind, parent: parent, title: title) }),
        screenSignature: {
            "\(AppModel.shared.rightTab.rawValue)|\(SettingsWindowController.shared.currentSection?.rawValue ?? "")|\(UIPresentations.shared.shown.last?.name ?? "")"
        })

    private init() {
        registerOpenables()
        // A set of hints gone — the person read it, closed it, or the screen moved on: what list_events tells.
        hints.dismissed.observe { d in
            Task { @MainActor in AgentEventLog.shared.append("hintsDismissed", ["hintSet": d.set, "how": d.how.rawValue]) }
        }
    }

    /// A window's place on screen: the main window by its right-panel tab (`main.files`), Settings by its tab
    /// (`settings.agent`), a sheet by its window, another window by its title (`window.session-logs`).
    static func screenName(_ kind: UIWindowRef.Kind, parent: String?, title: String) -> String {
        switch kind {
        case .main: return "main.\(AppModel.shared.rightTab.rawValue)"
        case .settings: return "settings.\(SettingsWindowController.shared.currentSection?.rawValue ?? SettingsSection.general.rawValue)"
        case .sheet: return "\(parent ?? "window").sheet"
        case .other:
            let words = title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return words.isEmpty ? "window" : "window." + words.joined(separator: "-")
        }
    }

    /// What open_ui opens by its name — windows that need nothing chosen first.
    private func registerOpenables() {
        let presentations = UIPresentations.shared
        presentations.register(openable: .init(name: "Main Window", screen: nil) {
            NSApp.unhide(nil)
            if let main = NSApp.windows.first(where: { UIWindowPlaces.shared.place(of: $0) == .main }) {
                if main.isMiniaturized { main.deminiaturize(nil) }
                main.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        })
        presentations.register(openable: .init(name: "Session Logs", screen: nil) { SessionLogsWindow.shared.show() })
        presentations.register(openable: .init(name: "Pending Changes", screen: nil) {
            (NSApp.delegate as? AppDelegate)?.pendingChangesWindow?.show()
        })
        presentations.register(openable: .init(name: "AI Guide", screen: nil) { AIGuideWindow.shared.show() })
        presentations.register(openable: .init(name: "Connect an AI Agent", screen: nil) { AgentSetupWindow.shared.show() })
        presentations.register(openable: .init(name: "About Verbinal Code", screen: nil) {
            (NSApp.delegate as? AppDelegate)?.showAbout()
        })
    }

    static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // MARK: list_ui_targets

    struct WindowView: Encodable, Sendable { let kind: String; let title: String; let screen: String }
    struct PanelView: Encodable, Sendable { let id: String; let name: String }
    struct PresentedView: Encodable, Sendable { let name: String; let kind: String }
    struct ListOutput: Encodable, Sendable {
        let window: WindowView?
        let count: Int
        let targets: [UITargetView]
        /// Controls with no name to call them by.
        let unnamed: Int
        let next: String?
        var problem: String? = nil
        var slowRead: String? = nil
        /// Panels the person has hidden: open_ui shows one.
        var hiddenPanels: [PanelView] = []
        /// What is shown over the screen, the front one last: close_ui closes one by its name.
        var presented: [PresentedView] = []
        /// What open_ui opens by its name.
        var opensByName: [String] = []
    }

    func listTargets(_ a: [String: Any]) async -> String {
        if a["kind"] as? String == "menu" { return MenuTargets.json(contains: a["contains"] as? String) }   // the menu bar (E)
        await presenter.ready()
        let snapshot = presenter.snapshot()
        let window = a["window"] as? String
        var scoped = UITargetScope.elements(snapshot, window: window)
        if a["includeScrolled"] as? Bool == true {
            scoped += window == "all" ? snapshot.outOfSight : snapshot.front.map { snapshot.outOfSight(in: $0.index) } ?? []
        }
        let kind = (a["kind"] as? String).flatMap(UITargetScope.Kind.init(rawValue:)) ?? .interactive
        let listed = UITargetScope.filter(scoped, kind: kind, screen: a["screen"] as? String, contains: a["contains"] as? String)
        let limit = min(max((a["limit"] as? NSNumber)?.intValue ?? 200, 1), 500)
        let start = min(max(Int(a["cursor"] as? String ?? "") ?? 0, 0), listed.count)
        let end = min(start + limit, listed.count)
        let front = window == "all" ? nil : snapshot.front
        let output = ListOutput(
            window: front.map { WindowView(kind: $0.kind.rawValue, title: $0.title, screen: $0.screen) },
            count: listed.count,
            targets: listed[start..<end].map(UITargetView.init),
            unnamed: scoped.filter { $0.kind.isControl && $0.name == nil }.count,
            next: end < listed.count ? String(end) : nil,
            problem: snapshot.problem,
            slowRead: snapshot.slowRead,
            hiddenPanels: UIPanel.allCases.filter { !AppModel.shared.isShown($0) }.map { PanelView(id: $0.id, name: $0.name) },
            presented: UIPresentations.shared.shown.map { PresentedView(name: $0.name, kind: $0.kind.rawValue) },
            opensByName: UIPresentations.shared.openable.map(\.name))
        let text = Self.json(output)
        return snapshot.problem != nil && snapshot.elements.isEmpty ? ToolOutcome.fail(text) : text
    }

    // MARK: show_ui_hints · point_at_ui · clear_ui_hints

    struct HintAsk { let target: String; var text: String?; var title: String?; var style: UIHint.Style? }
    struct Shown: Encodable, Sendable, Equatable {
        let target: String
        let id: String
        /// `bubble` beside it, `ring` alone, or `list`: its words in the hint list, its element badged with its number.
        let `as`: String
        var number: Int?
    }
    struct Missing: Encodable, Sendable {
        let target: String
        let candidates: [UITargetView]
        /// Closed things on screen it may be behind: open_ui opens one.
        let closed: [UITargetView]
        var reason: String? = nil
        /// True when two or more are called so equally: a name to make plainer.
        var several: Bool? = nil
    }
    struct HintsOutput: Encodable, Sendable {
        var set: String?
        var shown: [Shown] = []
        var missing: [Missing] = []
        var listed = 0
        var dropped = 0
        var message: String?
    }

    static let maxHints = 100, maxRings = 300, maxText = 280, maxTitle = 60
    static let noneShown = "no hint could be shown: see `missing`, and list_ui_targets for what is on screen"

    static func clipped(_ text: String?, to max: Int) -> String? {
        guard let text, text.count > max else { return text }
        return String(text.prefix(max - 1)) + "…"
    }

    func showHints(_ asks: [HintAsk], all: [String: Any]?, mode: String?, numbered: Bool, dim: Bool, seconds: Double?,
                   untilClosed: Bool) async -> HintsOutput {
        await presenter.ready()
        var snapshot = presenter.snapshot()
        let matched = asks.prefix(Self.maxHints).compactMap { hint -> (String, UIElement)? in
            if case .found(let element) = UITargetScope.match(hint.target, in: snapshot) { return (hint.target, element) }
            return nil
        }
        var now: [String: UIElement] = [:]
        var wasInSight: [String: Bool] = [:]
        if matched.contains(where: { !$0.1.inSight }) {
            let found = await presenter.bringIntoView(matched.map(\.1))
            snapshot = presenter.lastSnapshot
            for (target, element) in matched {
                now[target] = found[element.id]
                wasInSight[target] = element.inSight
            }
        }
        var output = HintsOutput()
        var requests: [UIHintPresenter.Request] = []
        var asked: [String: String] = [:]
        if let all {
            let kind = (all["kind"] as? String).flatMap(UITargetScope.Kind.init(rawValue:)) ?? .interactive
            let scoped = UITargetScope.filter(UITargetScope.elements(snapshot, window: nil), kind: kind,
                                              screen: all["screen"] as? String, contains: all["contains"] as? String)
            requests += scoped.prefix(Self.maxRings).map { .init(element: $0, title: nil, text: nil, style: .ring) }
            output.dropped = max(0, scoped.count - Self.maxRings)
        }
        for hint in asks.prefix(Self.maxHints) {
            let match = now[hint.target].map(UITargetScope.Match.found) ?? UITargetScope.match(hint.target, in: snapshot)
            switch match {
            case .found(let element) where !element.inSight:
                let reason = wasInSight[hint.target] == true
                    ? "went out of sight to bring the others into view: they do not fit in sight together — show it on its own"
                    : "is scrolled out of sight and could not be brought into view"
                output.missing.append(.init(target: hint.target, candidates: [], closed: [], reason: reason))
                output.message = "\(hint.target) \(reason)"
            case .found(let element):
                let words = hint.text != nil || hint.title != nil
                requests.removeAll { $0.element.id == element.id }
                requests.append(.init(element: element, title: Self.clipped(hint.title, to: Self.maxTitle),
                                      text: Self.clipped(hint.text, to: Self.maxText), style: hint.style ?? (words ? .bubble : .ring)))
                asked[element.id] = hint.target
            case .missing(let candidates, let closed, let several):
                output.missing.append(.init(target: hint.target, candidates: candidates.map(UITargetView.init),
                                            closed: closed.map(UITargetView.init), several: several ? true : nil))
            }
        }
        output.dropped += max(0, asks.count - Self.maxHints)
        guard !requests.isEmpty else {
            output.message = output.message ?? snapshot.problem ?? (snapshot.elements.isEmpty
                ? "nothing on screen to hint — open_settings or open_ui \"Main Window\" first" : Self.noneShown)
            return output
        }
        let set = presenter.show(requests, numbered: numbered, dim: dim,
                                 seconds: UIHintStore.seconds(asked: seconds, untilClosed: untilClosed,
                                                              bubbles: requests.contains { $0.style == .bubble }),
                                 replace: mode == "replace")
        presenter.render()
        output.set = set
        for hint in hints.hints(in: set) {
            let scene = presenter.scene(on: hint.window)
            let entry = scene?.entries.first { $0.id == hint.id }
            let drawn = scene?.bubbles.contains { $0.id == hint.id } == true ? "bubble" : entry != nil ? "list" : "ring"
            output.shown.append(.init(target: asked[hint.id] ?? hint.id, id: hint.id, as: drawn, number: entry?.number ?? hint.number))
        }
        output.listed = output.shown.filter { $0.as == "list" }.count
        return output
    }

    func showHintsTool(_ a: [String: Any]) async -> String {
        let asks = ((a["hints"] as? [[String: Any]]) ?? []).map { h in
            HintAsk(target: h["target"] as? String ?? "", text: h["text"] as? String, title: h["title"] as? String,
                    style: (h["style"] as? String).flatMap(UIHint.Style.init(rawValue:)))
        }
        let all = a["all"] as? [String: Any]
        guard !asks.isEmpty || all != nil else { return ToolOutcome.fail("give `hints`, `all`, or both") }
        let out = await showHints(asks, all: all, mode: a["mode"] as? String, numbered: a["numbered"] as? Bool ?? false,
                                  dim: a["dim"] as? Bool ?? false, seconds: (a["seconds"] as? NSNumber)?.doubleValue,
                                  untilClosed: a["untilClosed"] as? Bool ?? false)
        let text = Self.json(out)
        return out.shown.isEmpty ? ToolOutcome.fail(text) : text
    }

    struct PointOutput: Encodable, Sendable {
        let pointed: Bool
        var target: String?
        var id: String?
        var set: String?
        var `as`: String?
        var candidates: [UITargetView] = []
        var closed: [UITargetView] = []
        var message: String?
    }

    func pointAt(_ a: [String: Any]) async -> String {
        let target = a["target"] as? String ?? ""
        let message = a["message"] as? String, title = a["title"] as? String
        let shown = await showHints([HintAsk(target: target, text: message, title: title,
                                             style: message == nil && title == nil ? .ring : .bubble)],
                                    all: nil, mode: "add", numbered: false, dim: false,
                                    seconds: (a["seconds"] as? NSNumber)?.doubleValue, untilClosed: a["untilClosed"] as? Bool ?? false)
        if let first = shown.shown.first {
            return Self.json(PointOutput(pointed: true, target: first.target, id: first.id, set: shown.set, as: first.as))
        }
        let missing = shown.missing.first
        let own = missing?.several == true
            ? "no single element is called \"\(target)\"; these are on screen, and list_ui_targets lists them all"
            : "nothing on screen is called \"\(target)\": list_ui_targets lists what is, and set_panel_tab, open_settings or open_ui goes elsewhere"
        return ToolOutcome.fail(Self.json(PointOutput(pointed: false, candidates: missing?.candidates ?? [], closed: missing?.closed ?? [],
                                                      message: shown.message == Self.noneShown ? own : shown.message ?? own)))
    }

    struct ClearOutput: Encodable, Sendable { let cleared: Int; let left: Int }

    func clearHints(_ a: [String: Any]) -> String {
        let before = hints.hints.count
        if let set = a["set"] as? String {
            hints.clear(set: set)
        } else if let targets = a["targets"] as? [String] {
            let up = hints.hints.map { UIPointerMatcher.Target(id: $0.id, label: $0.id, screen: $0.screen) }
            hints.clear(ids: Set(targets.compactMap { UIPointerMatcher.best(up, for: $0)?.id }))
        } else {
            hints.clearAll()
        }
        return Self.json(ClearOutput(cleared: before - hints.hints.count, left: hints.hints.count))
    }

    // MARK: select_ui

    struct SelectOutput: Encodable, Sendable {
        let selected: Bool
        var target: String?
        var id: String?
        var message: String?
        var candidates: [UITargetView] = []
    }

    func select(_ a: [String: Any]) async -> String {
        let target = a["target"] as? String ?? ""
        await presenter.ready()
        let snapshot = presenter.snapshot()
        switch UITargetScope.match(target, in: snapshot, preferring: Set(UIElementKind.allCases.filter(\.selects))) {
        case .missing(let candidates, _, _):
            return ToolOutcome.fail(Self.json(SelectOutput(selected: false, target: target,
                                                           message: snapshot.problem ?? "no single entry is called \"\(target)\"",
                                                           candidates: candidates.map(UITargetView.init))))
        case .found(let element):
            guard element.kind.selects else {
                return ToolOutcome.fail(Self.json(SelectOutput(selected: false, target: target, id: element.id,
                    message: "\(element.id) is a \(element.kind.rawValue): select_ui selects a list's entry, a tab or a segment, never presses a button")))
            }
            let (now, selected) = await presenter.select(element)
            let out = SelectOutput(selected: selected, target: target, id: now.id,
                                   message: selected ? nil : "this list's entries do not select — they act through their buttons; point at the button you mean")
            return selected ? Self.json(out) : ToolOutcome.fail(Self.json(out))
        }
    }

    // MARK: open_ui · close_ui

    struct OpenOutput: Encodable, Sendable {
        let done: Bool
        var target: String?
        var id: String?
        var kind: String?
        /// The menu or panel waits for the person.
        var waiting: Bool?
        /// What appeared, for an open.
        var inside: [UITargetView] = []
        var message: String?
        var candidates: [UITargetView] = []
    }

    func setOpen(_ a: [String: Any], open: Bool) async -> String {
        let out = await setOpenOutput(a["target"] as? String ?? "", open: open)
        return out.done ? Self.json(out) : ToolOutcome.fail(Self.json(out))
    }

    private func setOpenOutput(_ target: String, open: Bool) async -> OpenOutput {
        await presenter.ready()
        let before = Set(presenter.snapshot().elements.map(\.id))
        let presentations = UIPresentations.shared
        if !open, let shown = presentations.shown(named: target) {
            presentations.close(shown)
            return .init(done: true, target: target, id: "presented:\(shown.name)", kind: shown.kind.rawValue)
        }
        if !open, target.lowercased() == "settings" || target.lowercased().hasPrefix("settings") {
            SettingsWindowController.shared.close()
            return .init(done: true, target: target, id: "window:settings", kind: "window")
        }
        if open, let openable = presentations.openable(named: target) {
            if let front = presentations.shown(named: "front") {
                return .init(done: false, target: target, id: "presented:\(openable.name)", kind: "presentation",
                             message: "\(front.name) is open in front, and \(openable.name) cannot open over it: close_ui \"\(front.name)\" first, or ask the person")
            }
            openable.open()
            try? await Task.sleep(for: .milliseconds(600))
            let now = presenter.snapshot()
            if now.problem == UISnapshot.notShowing {
                return .init(done: false, target: target, id: "presented:\(openable.name)", kind: "presentation",
                             message: "\(openable.name) is not in sight: no Verbinal Code window shows here. Ask the person to click Verbinal Code in the Dock, or to bring its window to this desktop.")
            }
            return .init(done: true, target: target, id: "presented:\(openable.name)", kind: "window",
                         inside: now.elements.filter { !before.contains($0.id) }.prefix(60).map(UITargetView.init))
        }
        if let panel = UIPanel.named(target) {
            let was = AppModel.shared.isShown(panel)
            AppModel.shared.setShown(panel, open)
            var inside: [UIElement] = []
            if open, !was {
                try? await Task.sleep(for: .milliseconds(400))
                inside = presenter.snapshot().elements.filter { !before.contains($0.id) }
            }
            return .init(done: true, target: target, id: panel.id, kind: "panel", inside: inside.prefix(60).map(UITargetView.init),
                         message: was == open ? "\(panel.name) was already \(open ? "shown" : "hidden")" : nil)
        }
        // A popover or sheet opens from its control: the one control on screen that opens it, by its name (`opens`) —
        // the robot's "AI Agent", "Lights" (Verbinal's openers, plan 30 T2).
        let wanted = target.trimmingCharacters(in: .whitespaces).lowercased()
        let openers = presenter.lastSnapshot.elements.filter { $0.presents?.lowercased() == wanted }
        if open, openers.count > 1 {
            return .init(done: false, target: target, message: "\(openers.count) controls open \(target): name the one you mean",
                         candidates: openers.map(UITargetView.init))
        }
        let match = openers.count == 1 && open ? UITargetScope.Match.found(openers[0])
            : UITargetScope.match(target, in: presenter.lastSnapshot, preferring: Set(UIElementKind.allCases.filter(\.opens)))
        switch match {
        case .missing(let candidates, _, _):
            return .init(done: false, target: target,
                         message: presenter.lastSnapshot.problem ?? "no single closed section, panel, menu or window is called \"\(target)\" (open_ui also opens: \(presentations.openable.map(\.name).joined(separator: ", ")))",
                         candidates: candidates.map(UITargetView.init))
        case .found(let element) where element.presents != nil:
            return await openOrClose(element, presenting: element.presents ?? "", open: open, target: target)
        case .found(let element):
            guard element.kind.opens else {
                let navigate = element.kind == .tab || element.kind == .segment
                    ? "a tab is navigated to, never opened: set_panel_tab, open_settings or select_ui"
                    : "open_ui opens a folded section, a hidden panel, a menu, what a control opens (its `opens`), or a window by its name; a right-click menu is the person's"
                return .init(done: false, target: target, id: element.id, kind: element.kind.rawValue,
                             message: "\(element.id) is a \(element.kind.rawValue): \(navigate)")
            }
            guard element.closed == open else {
                return .init(done: true, target: target, id: element.id, kind: element.kind.rawValue,
                             message: "\(element.id) was already \(open ? "open" : "closed")")
            }
            var current = element
            if !element.inSight, let moved = await presenter.bringIntoView([element])[element.id] { current = moved }
            let (done, appeared) = await presenter.setOpen(current, open)
            let menu = current.kind != .disclosure
            return .init(done: done, target: target, id: current.id, kind: current.kind.rawValue,
                         waiting: open && menu && done ? true : nil, inside: appeared.map(UITargetView.init),
                         message: !done ? "\(current.id) did not \(open ? "open" : "close")"
                             : open && menu ? "the menu waits for the person: they choose from it or press Esc" : nil)
        }
    }

    /// Opens what a control opens, pressing it once as the person's click would — nothing inside is chosen — or
    /// closes it, as Esc would. Verbinal's openOrClose.
    private func openOrClose(_ element: UIElement, presenting name: String, open: Bool, target: String) async -> OpenOutput {
        let presentations = UIPresentations.shared
        let id = "presented:\(name)"
        if let shown = presentations.shown(named: name), shown.name.lowercased() == name.lowercased() {
            guard !open else { return .init(done: true, target: target, id: id, kind: shown.kind.rawValue, message: "\(name) was already open") }
            presentations.close(shown)
            return .init(done: true, target: target, id: id, kind: shown.kind.rawValue)
        }
        guard open else { return .init(done: true, target: target, id: id, message: "\(name) was already closed") }
        // A disabled control does nothing when pressed: say so, as the person would see it.
        guard element.enabled else {
            return .init(done: false, target: target, id: element.id, kind: element.kind.rawValue,
                         message: "\(element.id) is disabled now, so it cannot open \(name) — open a repository first, or wait until it is enabled")
        }
        var current = element
        if !element.inSight, let moved = await presenter.bringIntoView([element])[element.id] { current = moved }
        let (pressed, appeared) = await presenter.setOpen(current, true)
        guard pressed, let shown = presentations.shown(named: name) else {
            return .init(done: false, target: target, id: current.id, kind: current.kind.rawValue,
                         message: pressed ? "pressed \(current.id), and \(name) has not shown yet: list_ui_targets' `presented` says when it has"
                             : "\(current.id) could not be pressed")
        }
        let panel = shown.kind == .filePanel
        return .init(done: true, target: target, id: id, kind: shown.kind.rawValue, waiting: panel ? true : nil,
                     inside: appeared.map(UITargetView.init),
                     message: panel ? "the panel waits for the person: they choose, or close_ui closes it as Cancel" : nil)
    }

    // MARK: navigate_to · copy_to_clipboard

    func navigate(_ a: [String: Any]) -> String {
        let wanted = UIPointerMatcher.normalise(a["area"] as? String ?? "")
        let m = AppModel.shared
        if wanted == "home" {   // Go ▸ Center & Fit's own (QA4-05): what is shown, clear of the board's controls
            m.fitWhatIsShown()
            return "home — Center & Fit: what is shown, framed from the home angle"
        }
        guard let area = AppDelegate.goAreas.first(where: { UIPointerMatcher.normalise($0.title) == wanted || $0.tab.rawValue == wanted }) else {
            return ToolOutcome.fail("no area \"\(a["area"] as? String ?? "")\" — home, " + AppDelegate.goAreas.map(\.tab.rawValue).joined(separator: ", "))
        }
        if !m.inspectorVisible { m.inspectorVisible = true }
        m.rightTab = area.tab
        return "\(area.title) — the right panel shows it (screen main.\(area.tab.rawValue))"
    }

    struct CopyOutput: Encodable, Sendable { let copied: Bool; let text: String }

    func copy(_ a: [String: Any]) -> String {
        let text = a["text"] as? String ?? ""
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        let out = Self.json(CopyOutput(copied: copied, text: text.count > 200 ? String(text.prefix(199)) + "…" : text))
        return copied ? out : ToolOutcome.fail(out)
    }

    // MARK: open_settings · close_settings

    func openSettings(_ a: [String: Any]) -> String {
        var section: SettingsSection?
        if let raw = a["section"] as? String {
            guard let known = SettingsSection(rawValue: raw) else {
                return ToolOutcome.fail("no Settings section \"\(raw)\" (\(SettingsSection.allCases.map(\.rawValue).joined(separator: " | ")))")
            }
            section = known
        }
        SettingsWindowController.shared.show(section)
        return "Settings open at \(SettingsWindowController.shared.currentSection?.title ?? "its last tab") — point_at_ui shows where something is; changing a setting is the person's"
    }

    func closeSettings() -> String {
        SettingsWindowController.shared.close()
        return "Settings closed"
    }
}
