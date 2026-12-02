// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

extension EnvironmentValues {
    /// The screen's prefix for its controls' ids (plan 69 D4): a view two
    /// screens show — the spectrum chart, a source's facts, its marks — says
    /// `spec.fit` in Spec Viewer and `analysis.fit` in Remote Analysis. Each
    /// screen sets it once, at its root.
    @Entry var controlIDPrefix = ""
}
