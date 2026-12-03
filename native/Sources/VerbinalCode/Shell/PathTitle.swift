// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// A repo path as a title: the FILE NAME whole, always — it's what the person is looking for — and its folder before
/// it, dimmed, giving up its START when room runs out (`…/App/AppModel.swift`). (QA-12: a middle-truncated path cut the
/// name itself — `native/So…odel.swift`.) The full path is the tooltip.
struct PathTitle: View {
    let path: String
    var font: Font = .cadBody

    private var folder: String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir.isEmpty ? "" : dir + "/"
    }
    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        HStack(spacing: 0) {
            if !folder.isEmpty {
                Text(folder)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Text(name)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .font(font)
        .help(path)
    }
}
