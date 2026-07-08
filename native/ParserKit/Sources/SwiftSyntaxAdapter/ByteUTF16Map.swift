import Foundation

/// Converts SwiftSyntax's UTF-8 byte offsets to the UTF-16 `NSRange` offsets `NSTextStorage` uses.
/// This is the single most bug-prone spot in highlighting (multibyte characters in strings/comments
/// shift the two coordinate systems apart), so it lives in one tested place.
///
/// Fast path: a string whose UTF-8 and UTF-16 counts match is pure ASCII, so byte offset == UTF-16
/// offset and no map is built. Otherwise a scalar-boundary map is built once (token/diagnostic
/// offsets always land on scalar boundaries).
struct ByteUTF16Map {
    private let identity: Bool
    private let byteBounds: [Int32]
    private let utf16Offs: [Int32]

    init(_ s: String) {
        if s.utf8.count == s.utf16.count {
            identity = true
            byteBounds = []; utf16Offs = []
            return
        }
        identity = false
        // Strictly-monotonic boundary tables (a [Int:Int] dict was tens of MB + hashed lookups for a
        // large non-ASCII file). One pass builds both; lookup is a binary search.
        var bounds: [Int32] = [0]
        var offs: [Int32] = [0]
        bounds.reserveCapacity(s.unicodeScalars.count + 1)
        offs.reserveCapacity(s.unicodeScalars.count + 1)
        var byte = 0, utf16 = 0
        for scalar in s.unicodeScalars {
            let v = scalar.value
            byte += v < 0x80 ? 1 : v < 0x800 ? 2 : v < 0x10000 ? 3 : 4
            utf16 += v < 0x10000 ? 1 : 2
            bounds.append(Int32(byte)); offs.append(Int32(utf16))
        }
        byteBounds = bounds; utf16Offs = offs
    }

    /// UTF-16 offset for a byte offset, or nil if it isn't a scalar boundary (shouldn't happen for
    /// token/diagnostic positions, but nil is a safe "skip this span").
    func utf16(_ byteOffset: Int) -> Int? {
        if identity { return byteOffset }
        // Binary search for the exact byte boundary (positions are always scalar boundaries).
        var lo = 0, hi = byteBounds.count - 1
        let target = Int32(byteOffset)
        while lo <= hi {
            let m = (lo + hi) / 2
            if byteBounds[m] == target { return Int(utf16Offs[m]) }
            if byteBounds[m] < target { lo = m + 1 } else { hi = m - 1 }
        }
        return nil
    }

    /// Convert a UTF-8 byte range to a UTF-16 `NSRange`, or nil if either endpoint is off a boundary.
    func nsRange(_ lowerByte: Int, _ upperByte: Int) -> NSRange? {
        guard let lo = utf16(lowerByte), let hi = utf16(upperByte), hi >= lo else { return nil }
        return NSRange(location: lo, length: hi - lo)
    }
}
