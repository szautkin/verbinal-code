// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A walk-through's words as the person reads them (QA3-04): `code` shows as code, **bold** and *italic* as such —
/// match the real world (NN/g #2): a caption that says `VerbinalCode mcp` names a command, and should look like one.
///
/// A flow comes from a file in a repository — someone else's words — so a markdown link is shown as its text and is
/// never clickable: a caption can't send the person to a page they didn't choose.
enum FlowText {
    static func styled(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                               failurePolicy: .returnPartiallyParsedIfPossible)
        guard var a = try? AttributedString(markdown: s, options: options) else { return AttributedString(s) }
        for run in a.runs where run.link != nil { a[run.range].link = nil }
        return a
    }

    /// The words alone, without the marks — what the accessibility label and a tooltip say.
    static func plain(_ s: String) -> String { String(styled(s).characters) }
}
