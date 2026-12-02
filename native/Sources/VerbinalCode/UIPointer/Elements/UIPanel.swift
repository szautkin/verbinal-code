// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A panel the person shows and hides — what `open_ui` / `close_ui` open by name when it is hidden (Verbinal's UIPanel,
/// for Verbinal Code's panels).
enum UIPanel: String, CaseIterable, Sendable {
    /// The inspector: the right panel's tabs (Files, Code, Legend, Selection, History…), shown and hidden from the
    /// toolbar.
    case inspector

    var id: String { "panel.\(rawValue)" }

    var name: String {
        switch self {
        case .inspector: String(localized: "Inspector")
        }
    }

    /// The panel `target` names — by its id, its name, or its toggle's words.
    static func named(_ target: String) -> UIPanel? {
        let wanted = UIPointerMatcher.normalise(target)
        guard !wanted.isEmpty else { return nil }
        return allCases.first { panel in
            [panel.id, panel.rawValue, panel.name, "Show \(panel.name)", "Hide \(panel.name)"]
                .map(UIPointerMatcher.normalise).contains(wanted)
        }
    }
}

extension AppModel {
    func isShown(_ panel: UIPanel) -> Bool {
        switch panel {
        case .inspector: inspectorVisible
        }
    }

    func setShown(_ panel: UIPanel, _ shown: Bool) {
        switch panel {
        case .inspector: inspectorVisible = shown
        }
    }
}
