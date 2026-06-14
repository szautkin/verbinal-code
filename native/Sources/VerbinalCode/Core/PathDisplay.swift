import Foundation

// Shared display helpers for repo-relative, "/"-separated paths — used by the hover cards so the
// "·root" convention can't drift between them.
extension String {
    /// Last "/"-separated component (the bare filename).
    var pathFileName: String {
        String(split(separator: "/").last ?? Substring(self))
    }

    /// The directory containing the file, or "·root" at the repository top level.
    var pathParentOrRoot: String {
        guard let slash = lastIndex(of: "/") else { return "·root" }
        let dir = self[..<slash]
        return dir.isEmpty ? "·root" : String(dir)
    }
}
