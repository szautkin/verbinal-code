// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

#if os(macOS)
import ApplicationServices

/// What a slow read of the screen says of itself (QA 76, 76-A-2): its time,
/// and the element slowest to answer.
extension AXElementSource {
    /// An element by what it is and says — `AXGroup storage.list "Home"` —
    /// for the note on a slow read; or how it failed to answer.
    static func described(_ list: [AnyObject]?, _ answer: AXError) -> String {
        guard let list, list.count == 13 else { return "an element that answered \(answer.rawValue)" }
        let words = [list[2], list[3], list[4]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        return ([(list[0] as? String) ?? "AXUnknown"] + words.prefix(2).map { "\"\($0)\"" }).joined(separator: " ")
    }

    /// A duration in seconds.
    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
#endif
