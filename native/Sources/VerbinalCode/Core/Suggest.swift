// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// "Did you mean …?" — the nearest of some candidates to what was typed (NN/g #9: help recover from an error by
/// saying what would have worked).
enum Suggest {
    /// The candidate closest to `typed` (case-insensitive edit distance), when it is close enough to be a typo of it:
    /// at most a third of its length away. A candidate ending in what was typed (the folder's leaf) also counts.
    static func nearest(_ typed: String, in candidates: [String]) -> String? {
        let t = typed.lowercased()
        guard !t.isEmpty else { return nil }
        if let leaf = candidates.first(where: { $0.lowercased().hasSuffix("/" + t) }) { return leaf }
        var best: (String, Int)?
        for c in candidates {
            let d = distance(t, c.lowercased())
            if d < (best?.1 ?? .max) { best = (c, d) }
        }
        guard let (c, d) = best, d <= max(2, t.count / 3) else { return nil }
        return c
    }

    /// Levenshtein distance.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
