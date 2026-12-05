// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit

/// `list_ui_targets(kind: "menu")` (QA pass 2, E): the app's menu bar as the person would find it — every item with its
/// key and whether it is available right now, validated exactly as AppKit validates it (against its target, or the
/// responder that has focus), so live titles show too ("Undo Move “Core”"). Read in process from the app's own
/// menu: no system permission, and nothing is pressed.
enum MenuTargets {
    struct Item: Encodable {
        let id: String
        let menu: String
        let name: String
        let key: String?
        let enabled: Bool
    }

    /// `menu` nil: the app's own menu bar (read here, on the main actor — a default argument is not).
    @MainActor static func list(_ menu: NSMenu? = nil, contains: String? = nil) -> [Item] {
        guard let mainMenu = menu ?? NSApp?.mainMenu else { return [] }
        var out: [Item] = []
        for top in mainMenu.items {
            guard let menu = top.submenu, !menu.title.isEmpty else { continue }
            menu.delegate?.menuNeedsUpdate?(menu)   // menus built when they open (View) are built now, as on opening
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                let enabled = validate(item)
                let entry = Item(id: "menu.\(menu.title).\(item.title)", menu: menu.title, name: item.title,
                                 key: keyText(item), enabled: enabled)
                if let contains, !entry.id.localizedCaseInsensitiveContains(contains) { continue }
                out.append(entry)
            }
        }
        return out
    }

    /// As AppKit decides it: no action → only if it opens a submenu; else the target (or the first responder that takes
    /// the action) answers validateMenuItem, and an item no one takes is off.
    @MainActor static func validate(_ item: NSMenuItem) -> Bool {
        if item.submenu != nil { return true }
        guard let action = item.action else { return item.isEnabled }
        guard let target = item.target ?? NSApp?.target(forAction: action, to: nil, from: item) else { return false }
        if let v = target as? NSMenuItemValidation { return v.validateMenuItem(item) }
        return (target as AnyObject).responds(to: action)
    }

    static func keyText(_ item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        var mods = item.keyEquivalentModifierMask
        var key = item.keyEquivalent
        if key.lowercased() != key { mods.insert(.shift); key = key.lowercased() }
        let names: [String: String] = ["\u{8}": "⌫", "\u{7F}": "⌫", "\r": "↩", "\u{1B}": "⎋",
                                       String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!): "←",
                                       String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!): "→"]
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        return s + (names[key] ?? key.uppercased())
    }

    @MainActor static func json(contains: String?) -> String {
        let items = list(contains: contains)
        struct Out: Encodable { let kind = "menu"; let count: Int; let targets: [Item] }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return (try? String(data: enc.encode(Out(count: items.count, targets: items)), encoding: .utf8)) ?? "{}"
    }
}
